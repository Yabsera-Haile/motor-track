-- 0.9.2: owner payment reports.
--
-- day_ledger: one row per bike and day, rebuilt by recompute_vehicle (so it
-- follows every payment, excuse, schedule change and Settings change). It
-- keeps the facts: what the day owed, what reached it, what reached it by
-- "Day missed at", when it was paid in full, and the excuse. On time, late,
-- partial and missed are worked out from those facts and the current Settings
-- in v_day_ledger, with the same rule as v_dues (20261203000000), so they never
-- go stale when a deadline passes or a setting changes.
--
-- Money: owners and members only (is_member()); managers get nothing here.

create table public.day_ledger (
  vehicle_id uuid not null references public.vehicles (id) on delete cascade,
  day date not null,
  kind text not null check (kind in ('due', 'rest', 'excused')),
  amount_due integer not null,          -- what the day owes (an excused day: 0)
  amount_paid integer not null,
  paid_by_cutoff integer not null,      -- what reached it before "Day missed at"
  fully_paid_at timestamptz,
  arrears_at timestamptz not null,      -- "Day missed at" for this day
  excuse_kind text check (excuse_kind is null or excuse_kind in ('forgiven', 'postponed')),
  excused_amount integer,               -- what an excused day would have owed
  updated_at timestamptz not null default now(),
  primary key (vehicle_id, day)
);
alter table public.day_ledger enable row level security;
create policy "team reads the ledger" on public.day_ledger for select to authenticated using ((select private.is_member()));
-- No write policies: only refresh_ledger() writes.

create function private.refresh_ledger(p_vehicle uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  grace interval := coalesce((select missed_alert_offset from public.settings), interval '7 hours');
begin
  delete from public.day_ledger where vehicle_id = p_vehicle;
  insert into public.day_ledger (vehicle_id, day, kind, amount_due, amount_paid, paid_by_cutoff, fully_paid_at,
                                 arrears_at, excuse_kind, excused_amount)
  select d.vehicle_id, d.due_date, d.kind, d.amount_due, d.amount_paid,
         coalesce((select sum(a.amount) from public.allocations a join public.payments p on p.id = a.payment_id
                   where a.due_id = d.id and p.paid_at < c.cut), 0),
         d.fully_paid_at, c.cut, e.kind, d.excused_amount
  from public.dues d
  cross join lateral (select private.day_end(d.due_date) + grace as cut) c
  left join public.excused_days e
    on d.kind = 'excused' and e.vehicle_id = d.vehicle_id and e.day = d.due_date and e.undone_at is null
  where d.vehicle_id = p_vehicle;
end $$;
revoke all on function private.refresh_ledger(uuid) from public;

-- recompute_vehicle: as in 20261130000000, then the ledger.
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

  -- The per-day ledger (reports) follows every recompute.
  perform private.refresh_ledger(p_vehicle);
end $$;

-- The ledger with outcomes (same rule as v_dues) and its arrears.
create view public.v_day_ledger with (security_invoker = true) as
select l.*, w.deadline_at,
  case
    when l.kind = 'rest' then 'rest'
    when l.kind = 'excused' then 'excused'
    when l.amount_paid >= l.amount_due and l.fully_paid_at <= w.deadline_at then 'on_time'
    when l.amount_paid >= l.amount_due and l.fully_paid_at < l.arrears_at then 'late'
    when private.now() < l.arrears_at then case when l.amount_paid > 0 then 'partial_open' else 'open' end
    when l.paid_by_cutoff > 0 then 'partial'
    else 'missed'
  end as outcome,
  -- Not paid in full by "Day missed at": it became arrears then, for what was still owed.
  case when l.kind = 'due' and l.arrears_at <= private.now()
            and (l.fully_paid_at is null or l.fully_paid_at >= l.arrears_at) then l.arrears_at end as became_arrears_at,
  case when l.kind = 'due' and l.arrears_at <= private.now()
            and (l.fully_paid_at is null or l.fully_paid_at >= l.arrears_at)
       then l.amount_due - l.paid_by_cutoff end as arrears_amount,
  case when l.kind = 'due' and l.fully_paid_at >= l.arrears_at then l.fully_paid_at end as arrears_cleared_at
from public.day_ledger l
cross join lateral (
  select private.at_local(l.day, coalesce((select deadline_time from public.settings), time '20:00')) as deadline_at
) w;

-- Arrears still owed by a bike at a moment: days whose "Day missed at" had
-- passed, less what reached them from payments made before that moment.
create function private.arrears_at_time(p_vehicle uuid, p_at timestamptz)
returns table (amount bigint, days bigint, oldest date)
language sql stable security definer set search_path = '' as $$
  select coalesce(sum(owed), 0)::bigint, count(*), min(day)
  from (
    select l.day, l.amount_due - coalesce((
      select sum(a.amount) from public.allocations a
      join public.dues du on du.id = a.due_id
      join public.payments p on p.id = a.payment_id
      where du.vehicle_id = l.vehicle_id and du.due_date = l.day and p.paid_at < p_at), 0) as owed
    from public.day_ledger l
    where l.vehicle_id = p_vehicle and l.kind = 'due' and l.arrears_at <= p_at
  ) x
  where owed > 0
$$;
revoke all on function private.arrears_at_time(uuid, timestamptz) from public;

-- Owner reports, per bike and per week (Monday first) or month, from p_from to p_to.
-- On time, late, partial and missed follow v_day_ledger; days still open, rest
-- days and excused days don't count in the on-time rate.
create function public.owner_report(p_from date, p_to date, p_grain text default 'week') returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  step interval := case when p_grain = 'month' then interval '1 month' else interval '1 week' end;
  result jsonb := '[]'::jsonb;
  v record;
  b date;
  bs date;
  be date;
  ee date;
  t0 timestamptz;
  t1 timestamptz;
  r jsonb;
  ar record;
  streak integer;
  o record;
begin
  if not private.is_member() then
    return null;
  end if;
  if p_grain not in ('week', 'month') or p_from is null or p_to is null or p_to < p_from then
    return '[]'::jsonb;
  end if;
  for v in select id, plate, driver_name, is_active from public.vehicles
           where deleted_at is null and start_date <= p_to order by is_active desc, plate loop
    for b in select g::date from generate_series(date_trunc(p_grain, p_from::timestamp), p_to::timestamp, step) g loop
      bs := greatest(b, p_from);
      be := least((b + step)::date - 1, p_to);
      ee := least(be, private.today());
      t0 := private.at_local(bs, time '00:00');
      t1 := least(private.at_local(be + 1, time '00:00'), private.now());
      select * into ar from private.arrears_at_time(v.id, t1);

      -- On-time streak at the period's end: on-time days in a row, skipping rest, excused and still-open days.
      streak := 0;
      for o in select outcome from public.v_day_ledger
               where vehicle_id = v.id and day <= ee and outcome not in ('rest', 'excused', 'open', 'partial_open')
               order by day desc loop
        exit when o.outcome <> 'on_time';
        streak := streak + 1;
      end loop;

      select jsonb_build_object(
        'vehicle_id', v.id, 'plate', v.plate, 'driver_name', v.driver_name, 'is_active', v.is_active,
        'period_start', bs, 'period_end', be,
        'days_due', count(*) filter (where l.kind = 'due'),
        'on_time', count(*) filter (where l.outcome = 'on_time'),
        'late', count(*) filter (where l.outcome = 'late'),
        'partial', count(*) filter (where l.outcome = 'partial'),
        'missed', count(*) filter (where l.outcome = 'missed'),
        'still_open', count(*) filter (where l.outcome in ('open', 'partial_open')),
        'on_time_pct', case when count(*) filter (where l.outcome in ('on_time', 'late', 'partial', 'missed')) > 0
          then round(100.0 * count(*) filter (where l.outcome = 'on_time')
                     / count(*) filter (where l.outcome in ('on_time', 'late', 'partial', 'missed')))::int end,
        'expected', coalesce(sum(l.amount_due) filter (where l.kind = 'due'), 0),
        'forgiven_days', count(*) filter (where l.kind = 'excused' and l.excuse_kind = 'forgiven'),
        'postponed_days', count(*) filter (where l.kind = 'excused' and l.excuse_kind = 'postponed'),
        'forgiven_amount', coalesce(sum(l.excused_amount) filter (where l.kind = 'excused' and l.excuse_kind = 'forgiven'), 0)
      ) into r
      from public.v_day_ledger l
      where l.vehicle_id = v.id and l.day between bs and ee;

      r := r || jsonb_build_object(
        'collected', coalesce((select sum(p.amount) from public.payments p
                               where p.vehicle_id = v.id and p.deleted_at is null
                                 and private.local_date(p.paid_at) between bs and ee), 0),
        -- Arrears added: days that became arrears in the period, and what they still owed then.
        'arrears_added_days', (select count(*) from public.v_day_ledger l
                               where l.vehicle_id = v.id and l.became_arrears_at >= t0 and l.became_arrears_at < t1),
        'arrears_added_amount', coalesce((select sum(l.arrears_amount) from public.v_day_ledger l
                               where l.vehicle_id = v.id and l.became_arrears_at >= t0 and l.became_arrears_at < t1), 0),
        -- Arrears paid off: money that reached days after they became arrears, from payments in the period;
        -- and the days that were cleared in full in the period.
        'arrears_paid_amount', coalesce((select sum(a.amount) from public.allocations a
                               join public.dues du on du.id = a.due_id
                               join public.payments p on p.id = a.payment_id
                               join public.day_ledger l on l.vehicle_id = du.vehicle_id and l.day = du.due_date
                               where du.vehicle_id = v.id and du.kind = 'due'
                                 and p.paid_at >= l.arrears_at and p.paid_at >= t0 and p.paid_at < t1), 0),
        'arrears_paid_days', (select count(*) from public.v_day_ledger l
                               where l.vehicle_id = v.id and l.arrears_cleared_at >= t0 and l.arrears_cleared_at < t1),
        'avg_days_to_clear', (select round((avg(extract(epoch from l.arrears_cleared_at - l.became_arrears_at)) / 86400)::numeric, 1)
                               from public.v_day_ledger l
                               where l.vehicle_id = v.id and l.arrears_cleared_at >= t0 and l.arrears_cleared_at < t1),
        'arrears_end_amount', ar.amount,
        'arrears_end_days', ar.days,
        'arrears_oldest_day', ar.oldest,
        'arrears_oldest_age_days', case when ar.oldest is not null then private.local_date(t1) - ar.oldest end,
        'on_time_streak', streak);
      r := r || jsonb_build_object('collection_pct',
        case when (r ->> 'expected')::int > 0 then round(100.0 * (r ->> 'collected')::int / (r ->> 'expected')::int)::int end);
      result := result || jsonb_build_array(r);
    end loop;
  end loop;
  return result;
end $$;

-- The arrears report: who owes, how much, since when, and what was paid back since p_since.
create function public.owner_arrears(p_since date default null) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  since timestamptz := private.at_local(coalesce(p_since, private.today() - 30), time '00:00');
  result jsonb := '[]'::jsonb;
  v record;
  ar record;
begin
  if not private.is_member() then
    return null;
  end if;
  for v in select id, plate, driver_name, phone, is_active from public.vehicles where deleted_at is null order by plate loop
    select * into ar from private.arrears_at_time(v.id, private.now());
    result := result || jsonb_build_array(jsonb_build_object(
      'vehicle_id', v.id, 'plate', v.plate, 'driver_name', v.driver_name, 'phone', v.phone, 'is_active', v.is_active,
      'owed', ar.amount, 'days_owed', ar.days, 'oldest_day', ar.oldest,
      'oldest_age_days', case when ar.oldest is not null then private.today() - ar.oldest end,
      'paid_back', coalesce((select sum(a.amount) from public.allocations a
                             join public.dues du on du.id = a.due_id
                             join public.payments p on p.id = a.payment_id
                             join public.day_ledger l on l.vehicle_id = du.vehicle_id and l.day = du.due_date
                             where du.vehicle_id = v.id and du.kind = 'due'
                               and p.paid_at >= l.arrears_at and p.paid_at >= since), 0),
      'days_cleared', (select count(*) from public.v_day_ledger l
                       where l.vehicle_id = v.id and l.arrears_cleared_at >= since)));
  end loop;
  return result;
end $$;

revoke execute on function public.owner_report(date, date, text), public.owner_arrears(date) from public, anon;
grant execute on function public.owner_report(date, date, text), public.owner_arrears(date) to authenticated;

-- "Missed · paid later": the manager's Home and calendar get when a missed day
-- was paid in full (a time, no amount), so it can look different from a missed
-- day still owed. As in 20261201000000 otherwise.
create or replace function public.manager_bikes() returns jsonb
language sql stable security definer set search_path = '' as $$
  select case when private.is_team() then coalesce(jsonb_agg(jsonb_build_object(
    'id', v.id, 'plate', v.plate, 'driver_name', v.driver_name, 'phone', v.phone,
    'frequency', v.frequency, 'rest_weekdays', v.rest_weekdays, 'start_date', v.start_date,
    'is_active', v.is_active,
    'today', (select jsonb_build_object('due_date', d.due_date, 'status', d.status,
                                        'excuse_reason', d.excuse_reason, 'excuse_kind', d.excuse_kind,
                                        'paid_later_at', case when d.status = 'missed' then d.arrears_cleared_at end)
              from public.v_dues d
              where d.vehicle_id = v.id and d.period_start <= private.today() and d.period_end >= private.today()
              order by d.due_date limit 1),
    -- Earlier days not fully paid, oldest first, with their status (open / partial_open: before the Day missed time).
    'owed', coalesce((select jsonb_agg(jsonb_build_object('date', d.due_date, 'status', d.status) order by d.due_date)
                      from public.v_dues d
                      where d.vehicle_id = v.id and d.kind = 'due' and d.due_date < private.today()
                        and d.amount_paid < d.amount_due), '[]'::jsonb),
    'last7', coalesce((select jsonb_agg(jsonb_build_object('date', d.due_date, 'status', d.status,
                                                           'paid_later_at', case when d.status = 'missed' then d.arrears_cleared_at end)
                                        order by d.due_date)
                       from public.v_dues d
                       where d.vehicle_id = v.id and d.due_date between private.today() - 6 and private.today()), '[]'::jsonb)
  ) order by v.is_active desc, v.plate), '[]'::jsonb) end
  from public.vehicles v where v.deleted_at is null
$$;

create or replace function public.manager_calendar(p_vehicle_id uuid, p_from date, p_to date) returns jsonb
language sql stable security definer set search_path = '' as $$
  select case when private.is_team() then coalesce(jsonb_agg(jsonb_build_object(
    'date', d.due_date, 'kind', d.kind, 'status', d.status,
    'excuse_reason', d.excuse_reason, 'excuse_kind', d.excuse_kind,
    'paid_later_at', case when d.status = 'missed' then d.arrears_cleared_at end) order by d.due_date), '[]'::jsonb) end
  from public.v_dues d
  where d.vehicle_id = p_vehicle_id and d.due_date between p_from and p_to
$$;

-- History: every bike again under the current rules and Settings (this fills the ledger).
do $$
declare
  r record;
begin
  for r in select id from public.vehicles where deleted_at is null loop
    perform private.recompute_vehicle(r.id);
  end loop;
end $$;
