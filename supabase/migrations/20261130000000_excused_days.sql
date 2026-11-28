-- 0.8.3: Excused days, and member roles (owner only, for now).
--
-- The owner can excuse one day or a range for a (daily) bike, with a reason
-- and an optional note. An excused day owes nothing: it is never late, missed
-- or arrears, sends no "not paid" alerts, and money already paid on it moves
-- on by the usual rules. Undo puts the day back as it was. Every excuse is
-- kept (with who undid it, and when) as the log.
--
-- Two kinds, both owing nothing on the day:
--   forgiven  (default) the day is simply not charged;
--   postponed (bikes on an ownership plan only) the day is still owed at the
--             end of the plan. The plan itself isn't built yet; see PLAN.md.
--
-- How a due shows it: dues.kind = 'excused', amount_due = 0, and the amount
-- it had in dues.excused_amount (so undo restores it exactly, and phones on
-- older versions, which don't know 'excused', see a day that owes nothing).
-- recompute_vehicle keeps dues in step with excused_days before placing money.

-- ------------------------------------------------------------------ roles
alter table public.members add column role text not null default 'member'
  check (role in ('owner', 'manager', 'member'));
comment on column public.members.role is
  'owner: everything, incl. excused days and ownership plans. manager: reserved for the read-only manager role. member: the team.';

create function private.is_owner() returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.devices dv join public.members m on m.id = dv.member_id
    where dv.id = auth.uid() and m.role = 'owner')
$$;
revoke all on function private.is_owner() from public;
grant execute on function private.is_owner() to authenticated;

-- Members may edit each other's MoMo number (the existing policy), but only an
-- owner may change a role. Without a signed-in user (SQL editor, migrations) it is allowed.
create function private.members_role_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.role is distinct from old.role and auth.uid() is not null and not private.is_owner() then
    raise exception 'Only the owner can change roles' using errcode = '42501';
  end if;
  return new;
end $$;
create trigger members_role_guard before update of role on public.members
for each row execute function private.members_role_guard();

-- ----------------------------------------------------------- ownership plan
alter table public.vehicles add column on_ownership_plan boolean not null default false;
comment on column public.vehicles.on_ownership_plan is
  'The driver is buying the bike. Only then can excused days be "postponed" (still owed at the end of the plan).';

create function private.vehicles_plan_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is not null and not private.is_owner()
     and (case when tg_op = 'INSERT' then new.on_ownership_plan
               else new.on_ownership_plan is distinct from old.on_ownership_plan end) then
    raise exception 'Only the owner can put a bike on an ownership plan' using errcode = '42501';
  end if;
  return new;
end $$;
create trigger vehicles_plan_guard before insert or update of on_ownership_plan on public.vehicles
for each row execute function private.vehicles_plan_guard();

-- ------------------------------------------------------------- excused days
create table public.excused_days (
  id uuid primary key default gen_random_uuid(),
  vehicle_id uuid not null references public.vehicles (id) on delete cascade,
  day date not null,
  kind text not null default 'forgiven' check (kind in ('forgiven', 'postponed')),
  reason text not null check (reason in ('sick', 'bike_repair', 'accident', 'family_emergency', 'other')),
  note text check (note is null or length(note) <= 500),
  excused_by uuid references public.members (id),
  created_at timestamptz not null default now(),
  undone_at timestamptz,
  undone_by uuid references public.members (id)
);
-- One live excuse per bike and day; undone ones stay as the log.
create unique index excused_days_live on public.excused_days (vehicle_id, day) where undone_at is null;
create index on public.excused_days (vehicle_id, created_at);

alter table public.excused_days enable row level security;
create policy "team reads excused days" on public.excused_days for select to authenticated
  using ((select private.is_member()));
-- No insert/update/delete policies: only excuse_days() and undo_excuse() write.

alter publication supabase_realtime add table public.excused_days;

alter table public.dues drop constraint dues_kind_check;
alter table public.dues add constraint dues_kind_check check (kind in ('due', 'rest', 'excused'));
alter table public.dues add column excused_amount integer check (excused_amount is null or excused_amount >= 0);

-- Excuse [p_from, p_to] (Kigali dates, either order is fine as one day when equal).
-- Rest days, days before the bike started and days already excused are skipped.
create function public.excuse_days(
  p_vehicle_id uuid,
  p_from date,
  p_to date,
  p_reason text,
  p_kind text default 'forgiven',
  p_note text default null
) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v public.vehicles;
  made integer := 0;
  skipped integer := 0;
  d date;
  rc integer;
begin
  if not private.is_owner() then
    return jsonb_build_object('status', 'not_owner');
  end if;
  select * into v from public.vehicles where id = p_vehicle_id and deleted_at is null;
  if not found then
    return jsonb_build_object('status', 'not_found');
  end if;
  if v.frequency <> 'daily' then
    return jsonb_build_object('status', 'daily_only');
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 366
     or p_reason not in ('sick', 'bike_repair', 'accident', 'family_emergency', 'other')
     or p_kind not in ('forgiven', 'postponed') then
    return jsonb_build_object('status', 'invalid');
  end if;
  if p_kind = 'postponed' and not v.on_ownership_plan then
    return jsonb_build_object('status', 'not_on_plan');
  end if;

  for d in select g::date from generate_series(p_from, p_to, interval '1 day') g loop
    if d < v.start_date or extract(isodow from d)::smallint = any (v.rest_weekdays) then
      skipped := skipped + 1;
      continue;
    end if;
    insert into public.excused_days (vehicle_id, day, kind, reason, note, excused_by)
    values (v.id, d, p_kind, p_reason, nullif(btrim(p_note), ''), private.current_member_id())
    on conflict (vehicle_id, day) where undone_at is null do nothing;
    get diagnostics rc = row_count;
    made := made + rc;
    skipped := skipped + (1 - rc);
  end loop;

  perform private.recompute_vehicle(v.id);
  return jsonb_build_object('status', 'ok', 'excused', made, 'skipped', skipped);
end $$;

-- Undo one excused day: it owes its amount again, as if never excused.
create function public.undo_excuse(p_excuse_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  e public.excused_days;
begin
  if not private.is_owner() then
    return jsonb_build_object('status', 'not_owner');
  end if;
  update public.excused_days
  set undone_at = now(), undone_by = private.current_member_id()
  where id = p_excuse_id and undone_at is null
  returning * into e;
  if not found then
    return jsonb_build_object('status', 'not_found');
  end if;
  perform private.recompute_vehicle(e.vehicle_id);
  return jsonb_build_object('status', 'ok', 'vehicle_id', e.vehicle_id, 'day', e.day);
end $$;

revoke execute on function public.excuse_days(uuid, date, date, text, text, text) from public, anon;
revoke execute on function public.undo_excuse(uuid) from public, anon;
grant execute on function public.excuse_days(uuid, date, date, text, text, text) to authenticated;
grant execute on function public.undo_excuse(uuid) to authenticated;

-- ------------------------------------------------------- recompute_vehicle
-- As in 20261129000000, plus: dues follow excused_days first (so excused days
-- take no money and money on them moves on), and alerts on excused days are
-- resolved (and never re-opened while excused).
create or replace function private.recompute_vehicle(p_vehicle uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  grace interval := coalesce((select missed_alert_offset from public.settings), interval '7 hours');
  p record;
  d record;
  pd date;
  arrears_first boolean;
  remaining integer;
  take integer;
begin
  perform private.ensure_dues(p_vehicle);
  perform 1 from public.vehicles where id = p_vehicle for update;

  -- Excused days owe nothing; undone ones owe their amount again.
  update public.dues du
  set kind = 'excused', excused_amount = du.amount_due, amount_due = 0
  where du.vehicle_id = p_vehicle and du.kind = 'due'
    and exists (select 1 from public.excused_days e
                where e.vehicle_id = du.vehicle_id and e.day = du.due_date and e.undone_at is null);
  update public.dues du
  set kind = 'due', amount_due = coalesce(du.excused_amount, du.amount_due), excused_amount = null
  where du.vehicle_id = p_vehicle and du.kind = 'excused'
    and not exists (select 1 from public.excused_days e
                    where e.vehicle_id = du.vehicle_id and e.day = du.due_date and e.undone_at is null);

  delete from public.allocations a using public.dues du
  where a.due_id = du.id and du.vehicle_id = p_vehicle;
  update public.dues set amount_paid = 0, fully_paid_at = null
  where vehicle_id = p_vehicle and (amount_paid <> 0 or fully_paid_at is not null);

  for p in
    select id, amount, paid_at, for_date, for_arrears from public.payments
    where vehicle_id = p_vehicle and deleted_at is null
    order by paid_at, created_at, id
  loop
    remaining := p.amount;
    pd := private.local_date(p.paid_at);
    -- "Count for arrears": every day whose Day missed time had passed when it was sent, oldest first.
    arrears_first := p.for_arrears and p.for_date is null;

    for d in
      select id, amount_due, amount_paid from public.dues
      where vehicle_id = p_vehicle and kind = 'due' and amount_paid < amount_due
      order by
        case
          when p.for_date between period_start and period_end then 0
          when arrears_first and due_date < pd and p.paid_at >= private.day_end(due_date) + grace then 0
          when due_date < pd and p.paid_at < private.day_end(due_date) + grace then 1
          when pd between period_start and period_end then 2
          when due_date < pd then 3
          else 4
        end,
        case when arrears_first and due_date < pd and p.paid_at >= private.day_end(due_date) + grace
             then due_date end asc nulls last,
        case when due_date < pd then due_date end desc nulls last,
        due_date
    loop
      exit when remaining = 0;
      take := least(remaining, d.amount_due - d.amount_paid);
      update public.dues
      set amount_paid = amount_paid + take,
          fully_paid_at = case when amount_paid + take >= amount_due then p.paid_at end
      where id = d.id;
      insert into public.allocations (payment_id, due_id, amount) values (p.id, d.id, take);
      remaining := remaining - take;
    end loop;
  end loop;

  -- Deadline and missed-day alerts resolve once their due is paid in full, or excused.
  update public.alerts a set resolved_at = du.fully_paid_at
  from public.dues du
  where a.due_id = du.id and du.vehicle_id = p_vehicle
    and a.type in ('unpaid_deadline', 'short_deadline', 'missed_day')
    and du.kind = 'due' and du.fully_paid_at is not null and a.resolved_at is null;
  update public.alerts a set resolved_at = private.now()
  from public.dues du
  where a.due_id = du.id and du.vehicle_id = p_vehicle
    and a.type in ('unpaid_deadline', 'short_deadline', 'missed_day')
    and du.kind = 'excused' and a.resolved_at is null;
  update public.alerts a set resolved_at = null
  from public.dues du
  where a.due_id = du.id and du.vehicle_id = p_vehicle
    and a.type in ('unpaid_deadline', 'short_deadline', 'missed_day')
    and du.kind = 'due' and du.fully_paid_at is null and a.resolved_at is not null;
end $$;

-- ------------------------------------------------------------------- views
-- v_dues: excused days get status 'excused' and their reason. New columns at the end
-- (the dues columns are listed, not d.*, so the new dues.excused_amount comes last too).
create or replace view public.v_dues with (security_invoker = true) as
select
  d.id, d.vehicle_id, d.kind, d.period_start, d.period_end, d.due_date,
  d.amount_due, d.amount_paid, d.fully_paid_at, d.created_at,
  case
    when d.kind = 'rest' then 'rest'
    when d.kind = 'excused' then 'excused'
    when d.amount_paid >= d.amount_due and d.fully_paid_at < private.day_end(d.due_date) then 'on_time'
    when d.amount_paid >= d.amount_due then 'late'
    when private.now() < private.day_end(d.due_date) + g.grace then
      case when d.amount_paid > 0 then 'partial_open' else 'open' end
    when d.amount_paid > 0 then 'partial'
    else 'unpaid'
  end as status,
  coalesce(s.sent, 0)::integer as sent_in_period,
  coalesce(c.paid, 0)::integer as paid_by_cutoff,
  e.id as excuse_id,
  e.kind as excuse_kind,
  e.reason as excuse_reason,
  e.note as excuse_note,
  d.excused_amount
from public.dues d
cross join lateral (
  select coalesce((select missed_alert_offset from public.settings), interval '7 hours') as grace
) g
left join lateral (
  select sum(p.amount) as sent from public.payments p
  where p.vehicle_id = d.vehicle_id and p.deleted_at is null
    and private.local_date(p.paid_at) between d.period_start and d.period_end
) s on true
left join lateral (
  select sum(a.amount) as paid from public.allocations a
  join public.payments p on p.id = a.payment_id
  where a.due_id = d.id and p.paid_at < private.day_end(d.due_date) + g.grace
) c on true
left join public.excused_days e
  on d.kind = 'excused' and e.vehicle_id = d.vehicle_id and e.day = d.due_date and e.undone_at is null;

-- v_vehicle_today: the current day's excuse, for the card. New columns at the end.
create or replace view public.v_vehicle_today with (security_invoker = true) as
select
  v.id as vehicle_id,
  cur.id as current_due_id,
  cur.kind as current_kind,
  cur.due_date as current_due_date,
  coalesce(cur.amount_due, 0) as current_due,
  coalesce(cur.amount_paid, 0) as current_paid,
  coalesce(sent.amount, 0)::integer as sent_today,
  coalesce(od.overdue, 0)::integer as overdue,
  od.oldest_unpaid,
  greatest(0, coalesce(pt.total, 0) - coalesce(dt.paid, 0))::integer as credit,
  pt.last_paid_at,
  ex.reason as current_excuse_reason,
  ex.kind as current_excuse_kind
from public.vehicles v
left join lateral (
  select d.* from public.dues d
  where d.vehicle_id = v.id and d.period_start <= private.today() and d.period_end >= private.today()
  order by d.due_date limit 1
) cur on true
left join lateral (
  select sum(p.amount) as amount from public.payments p
  where p.vehicle_id = v.id and p.deleted_at is null and private.local_date(p.paid_at) = private.today()
) sent on true
left join lateral (
  select sum(d.amount_due - d.amount_paid) as overdue,
         min(d.due_date) filter (where d.amount_paid < d.amount_due) as oldest_unpaid
  from public.dues d
  where d.vehicle_id = v.id and d.kind = 'due' and d.due_date < private.today()
) od on true
left join lateral (
  select sum(p.amount) as total, max(p.paid_at) as last_paid_at from public.payments p
  where p.vehicle_id = v.id and p.deleted_at is null
) pt on true
left join lateral (
  select sum(d.amount_paid) as paid from public.dues d where d.vehicle_id = v.id
) dt on true
left join public.excused_days ex
  on cur.kind = 'excused' and ex.vehicle_id = v.id and ex.day = cur.due_date and ex.undone_at is null;
