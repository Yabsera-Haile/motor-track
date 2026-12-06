-- 0.11.0: a bike and its driver are separate.
--
-- Until now one vehicles row was both the bike and its driver, so a new driver
-- meant editing the old one in place (he inherited the old days, credit and
-- arrears) or adding the bike twice under a made-up plate.
--
--   vehicles      the bike (the moto). Plate stays unique among bikes not deleted.
--   drivers       a person: name, phone, MoMo names.
--   assignments   who drove which bike, from start_date to end_date (null: still
--                 driving), on what terms (amount, frequency, rest days, plan).
--                 The database refuses two assignments of one bike, or of one
--                 driver, on the same day.
--
-- Every owed day (dues), payment, excused day, written-off day and ledger row
-- belongs to an assignment. The payment engine works per driver
-- (recompute_driver): a payment pays its own assignment's days with the usual
-- rules (closest day first, grace, Count for a day / for arrears), and nothing
-- is inherited: a new driver starts with no days, credit or arrears. The one
-- way money crosses to another assignment is "Count for an earlier bike"
-- (payments.for_assignment_id, same driver): that bike's unpaid days first,
-- oldest first, then the rest as usual. Money left over is credit on the
-- payment's own assignment.
--
-- A bike's totals add up every assignment on it; a driver's add up every
-- assignment of his (v_payment_parts, v_assignments).
--
-- For one release the 0.10.0 app keeps working on vehicles: its driver
-- columns mirror the bike's current assignment, the terms it edits flow down
-- to that assignment, and a new vehicle gets a new driver and assignment. It
-- can no longer change a driver's name, phone or MoMo names ("Update the
-- app"): drivers change with change_driver() and update_driver(), owners only.
--
-- Money stays with owners and members (is_member()). Managers read nothing
-- here directly; their manager_* functions give names, dates and day counts,
-- never amounts.

create extension if not exists btree_gist with schema extensions;

-- ---------------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------------

create table public.drivers (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(btrim(name)) between 1 and 80),
  phone text not null default '',
  momo_usernames text[] not null default '{}',
  created_at timestamptz not null default now(),
  created_by uuid   -- members.id. Not a foreign key: keep members lookups unambiguous.
);
comment on table public.drivers is 'A person who drives (or drove) a bike. Changed by owners only (change_driver, update_driver).';

create table public.assignments (
  id uuid primary key default gen_random_uuid(),
  vehicle_id uuid not null references public.vehicles (id) on delete cascade,
  driver_id uuid not null references public.drivers (id),
  start_date date not null,
  end_date date,                       -- the last day he drove it; null: still driving
  amount integer not null check (amount > 0),
  frequency public.frequency not null default 'daily',
  first_due_date date,
  rest_weekdays smallint[] not null default '{}' check (rest_weekdays <@ '{1,2,3,4,5,6,7}'::smallint[]),
  on_ownership_plan boolean not null default false,
  is_active boolean not null default true,      -- false: switched off (paused)
  vehicle_deleted boolean not null default false,
  dues_through date,
  created_at timestamptz not null default now(),
  created_by uuid,
  check (end_date is null or end_date >= start_date),
  check (frequency = 'daily' or first_due_date is not null),
  unique (id, vehicle_id),
  constraint assignments_one_driver_per_bike exclude using gist
    (vehicle_id with =, daterange(start_date, end_date, '[]') with &&) where (not vehicle_deleted),
  constraint assignments_one_bike_per_driver exclude using gist
    (driver_id with =, daterange(start_date, end_date, '[]') with &&) where (not vehicle_deleted)
);
create index on public.assignments (driver_id);
comment on table public.assignments is 'Who drove which bike when, on what terms. No two on one bike, or for one driver, on the same day.';
comment on column public.assignments.vehicle_deleted is 'Its bike was deleted (added by mistake): it no longer counts anywhere.';

create table public.assignment_log (
  id bigint generated always as identity primary key,
  at timestamptz not null default now(),
  actor uuid,                          -- members.id
  action text not null check (action in ('set_up', 'added', 'changed_driver', 'ended', 'edited_driver',
                                         'wrote_off', 'undid_write_off', 'merged')),
  vehicle_id uuid,
  driver_id uuid,
  assignment_id uuid,
  detail jsonb not null default '{}'::jsonb
);
create index on public.assignment_log (at desc);
comment on table public.assignment_log is 'Every driver change, driver edit and write-off. Plain ids: the log outlives what it names.';

create table public.write_offs (
  id uuid primary key default gen_random_uuid(),
  assignment_id uuid not null references public.assignments (id) on delete cascade,
  reason text not null check (length(btrim(reason)) between 1 and 300),
  created_by uuid,
  created_at timestamptz not null default now(),
  undone_at timestamptz,
  undone_by uuid
);
create table public.write_off_days (
  write_off_id uuid not null references public.write_offs (id) on delete cascade,
  day date not null,
  amount integer not null check (amount > 0),   -- what the day still owed when it was written off
  primary key (write_off_id, day)
);
comment on table public.write_offs is 'An owner gave up on chosen unpaid days of an ended assignment. Undoable.';

alter table public.dues add column assignment_id uuid,
  add column written_off_amount integer check (written_off_amount is null or written_off_amount > 0);
alter table public.payments add column assignment_id uuid,
  add column for_assignment_id uuid references public.assignments (id);
alter table public.excused_days add column assignment_id uuid;
alter table public.day_ledger add column assignment_id uuid, add column written_off_amount integer;
comment on column public.payments.for_assignment_id is
  '"Count for an earlier bike": that assignment (same driver) gets this money first, oldest unpaid day first.';
comment on column public.dues.written_off_amount is 'Taken off amount_due by a write-off.';

-- ---------------------------------------------------------------------------
-- Backfill: one driver and one assignment per bike, from its own fields.
-- ---------------------------------------------------------------------------

create temporary table backfill_map as
select v.id as vehicle_id, gen_random_uuid() as driver_id, gen_random_uuid() as assignment_id from public.vehicles v;

insert into public.drivers (id, name, phone, momo_usernames, created_at)
select m.driver_id, v.driver_name, v.phone, v.momo_usernames, v.created_at
from backfill_map m join public.vehicles v on v.id = m.vehicle_id;

insert into public.assignments (id, vehicle_id, driver_id, start_date, amount, frequency, first_due_date, rest_weekdays,
                                on_ownership_plan, is_active, vehicle_deleted, dues_through, created_at)
select m.assignment_id, v.id, m.driver_id, v.start_date, v.amount, v.frequency, v.first_due_date, v.rest_weekdays,
       v.on_ownership_plan, v.is_active and v.deleted_at is null, v.deleted_at is not null, v.dues_through, v.created_at
from backfill_map m join public.vehicles v on v.id = m.vehicle_id;

update public.dues t set assignment_id = m.assignment_id from backfill_map m where m.vehicle_id = t.vehicle_id;
update public.payments t set assignment_id = m.assignment_id from backfill_map m where m.vehicle_id = t.vehicle_id;
update public.excused_days t set assignment_id = m.assignment_id from backfill_map m where m.vehicle_id = t.vehicle_id;
update public.day_ledger t set assignment_id = m.assignment_id from backfill_map m where m.vehicle_id = t.vehicle_id;

insert into public.assignment_log (action, vehicle_id, driver_id, assignment_id, detail)
select 'set_up', m.vehicle_id, m.driver_id, m.assignment_id, jsonb_build_object('from', 'vehicles')
from backfill_map m;

drop table backfill_map;

alter table public.dues alter column assignment_id set not null,
  add constraint dues_assignment_fkey foreign key (assignment_id, vehicle_id)
    references public.assignments (id, vehicle_id) on update cascade on delete cascade;
alter table public.payments alter column assignment_id set not null,
  add constraint payments_assignment_fkey foreign key (assignment_id, vehicle_id)
    references public.assignments (id, vehicle_id) on update cascade;
alter table public.excused_days alter column assignment_id set not null,
  add constraint excused_days_assignment_fkey foreign key (assignment_id, vehicle_id)
    references public.assignments (id, vehicle_id) on update cascade on delete cascade;
alter table public.day_ledger alter column assignment_id set not null,
  add constraint day_ledger_assignment_fkey foreign key (assignment_id, vehicle_id)
    references public.assignments (id, vehicle_id) on update cascade on delete cascade;
create index on public.dues (assignment_id);
create index on public.payments (assignment_id, paid_at);

-- ---------------------------------------------------------------------------
-- Who reads what. Everything new is for owners and members only.
-- ---------------------------------------------------------------------------

alter table public.drivers enable row level security;
alter table public.assignments enable row level security;
alter table public.assignment_log enable row level security;
alter table public.write_offs enable row level security;
alter table public.write_off_days enable row level security;
create policy "team reads drivers" on public.drivers for select to authenticated using ((select private.is_member()));
create policy "team reads assignments" on public.assignments for select to authenticated using ((select private.is_member()));
create policy "team reads the driver log" on public.assignment_log for select to authenticated using ((select private.is_member()));
create policy "team reads write-offs" on public.write_offs for select to authenticated using ((select private.is_member()));
create policy "team reads written-off days" on public.write_off_days for select to authenticated using ((select private.is_member()));
revoke all on public.drivers, public.assignments, public.assignment_log, public.write_offs, public.write_off_days
  from anon, authenticated;
grant select on public.drivers, public.assignments, public.assignment_log, public.write_offs, public.write_off_days
  to authenticated;
-- No write grants: only the functions below write them.

-- The 0.11.0 app records a payment for an assignment (a former driver's too)
-- and can point one at an earlier bike.
grant insert (assignment_id) on public.payments to authenticated;
grant update (for_assignment_id) on public.payments to authenticated;

alter publication supabase_realtime add table public.drivers, public.assignments, public.write_offs;

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------

-- The bike's assignment on a day. Between two drivers, the one before; before
-- the first, the first.
create function private.assignment_on(p_vehicle uuid, p_day date) returns uuid
language sql stable set search_path = '' as $$
  select a.id from public.assignments a
  where a.vehicle_id = p_vehicle
  order by (a.start_date <= p_day and (a.end_date is null or a.end_date >= p_day)) desc,
           case when a.start_date <= p_day then a.start_date end desc nulls last,
           a.start_date
  limit 1
$$;

-- The driver's assignment on a day; with none that day, his most recent one
-- before it (a former driver's payment goes to his last bike); before his
-- first, the first.
create function private.driver_assignment_on(p_driver uuid, p_day date) returns uuid
language sql stable set search_path = '' as $$
  select a.id from public.assignments a
  where a.driver_id = p_driver and not a.vehicle_deleted
  order by (a.start_date <= p_day and (a.end_date is null or a.end_date >= p_day)) desc,
           case when a.start_date <= p_day then a.start_date end desc nulls last,
           a.start_date
  limit 1
$$;

-- The bike's current assignment: driving it today, else starting later. None: no driver.
create function private.current_assignment(p_vehicle uuid) returns uuid
language sql stable set search_path = '' as $$
  select a.id from public.assignments a
  where a.vehicle_id = p_vehicle and not a.vehicle_deleted
    and (a.end_date is null or a.end_date >= private.today())
  order by a.start_date
  limit 1
$$;

-- Money of this assignment's payments that no day used.
create function private.assignment_credit(p_assignment uuid) returns integer
language sql stable set search_path = '' as $$
  select greatest(0, coalesce(sum(p.amount - coalesce((select sum(al.amount) from public.allocations al
                                                       where al.payment_id = p.id), 0)), 0))::integer
  from public.payments p
  where p.assignment_id = p_assignment and p.deleted_at is null
$$;

-- What an assignment's days before today still owe, and how many.
create function private.assignment_owed(p_assignment uuid, out amount integer, out days integer, out oldest date)
language sql stable set search_path = '' as $$
  select coalesce(sum(d.amount_due - d.amount_paid), 0)::integer, count(*)::integer, min(d.due_date)
  from public.dues d
  where d.assignment_id = p_assignment and d.kind = 'due' and d.due_date < private.today()
    and d.amount_paid < d.amount_due
$$;

create function private.log_assignment(p_action text, p_vehicle uuid, p_driver uuid, p_assignment uuid,
                                       p_detail jsonb default '{}'::jsonb) returns void
language sql security definer set search_path = '' as $$
  insert into public.assignment_log (actor, action, vehicle_id, driver_id, assignment_id, detail)
  values (private.current_member_id(), p_action, p_vehicle, p_driver, p_assignment, coalesce(p_detail, '{}'::jsonb))
$$;

-- Normalised like vehicles' fields were: name and names trimmed, each MoMo name once.
create function private.clean_usernames(p text[]) returns text[]
language sql immutable set search_path = '' as $$
  select coalesce(
    (select array_agg(n order by ord)
     from (select distinct on (private.norm_name(u)) regexp_replace(btrim(u), '\s+', ' ', 'g') as n, ord
           from unnest(p) with ordinality as x(u, ord)
           where btrim(coalesce(u, '')) <> ''
           order by private.norm_name(u), ord) s),
    '{}')
$$;

create function private.drivers_before() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.name := regexp_replace(btrim(new.name), '\s+', ' ', 'g');
  new.phone := btrim(coalesce(new.phone, ''));
  new.momo_usernames := private.clean_usernames(new.momo_usernames);
  return new;
end $$;
create trigger drivers_before before insert or update on public.drivers
  for each row execute function private.drivers_before();

-- ---------------------------------------------------------------------------
-- Dues, per assignment
-- ---------------------------------------------------------------------------

drop function private.ensure_dues(uuid);

create function private.ensure_dues(p_assignment uuid) returns integer
language plpgsql security definer set search_path = '' as $$
declare
  a public.assignments;
  t date;
  from_d date;
  d date;
  k integer;
  dd date;
  ps date;
  is_rest boolean;
  rc integer;
  made integer := 0;
begin
  select * into a from public.assignments where id = p_assignment for update;
  if not found or a.vehicle_deleted or not a.is_active then
    return 0;
  end if;
  t := least(private.today(), coalesce(a.end_date, private.today()));
  from_d := greatest(a.start_date, coalesce(a.dues_through + 1, a.start_date));
  if from_d > t then
    return 0;
  end if;

  if a.frequency = 'daily' then
    for d in select g::date from generate_series(from_d, t, interval '1 day') g loop
      is_rest := extract(isodow from d)::smallint = any (a.rest_weekdays);
      insert into public.dues (vehicle_id, assignment_id, kind, period_start, period_end, due_date, amount_due)
      values (a.vehicle_id, a.id, case when is_rest then 'rest' else 'due' end, d, d, d,
              case when is_rest then 0 else a.amount end)
      on conflict (vehicle_id, due_date) do nothing;
      get diagnostics rc = row_count;
      made := made + rc;
    end loop;
  else
    -- A weekly / monthly due is created when its period starts. An assignment
    -- that ends mid-period owes that period on its last day.
    k := 0;
    loop
      dd := private.nth_due(a.frequency, a.first_due_date, k);
      ps := case when a.frequency = 'weekly' then dd - 6
                 else private.nth_due(a.frequency, a.first_due_date, k - 1) + 1 end;
      exit when ps > t or k > 5000;
      if dd >= from_d and dd >= a.start_date then
        insert into public.dues (vehicle_id, assignment_id, kind, period_start, period_end, due_date, amount_due)
        values (a.vehicle_id, a.id, 'due', greatest(ps, a.start_date), least(dd, coalesce(a.end_date, dd)),
                least(dd, coalesce(a.end_date, dd)), a.amount)
        on conflict (vehicle_id, due_date) do nothing;
        get diagnostics rc = row_count;
        made := made + rc;
      end if;
      k := k + 1;
    end loop;
  end if;

  update public.assignments set dues_through = t where id = a.id;
  return made;
end $$;
revoke all on function private.ensure_dues(uuid) from public;

-- ---------------------------------------------------------------------------
-- The payment engine, per driver
-- ---------------------------------------------------------------------------

create function private.refresh_assignment_ledger(p_assignment uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  grace interval := coalesce((select missed_alert_offset from public.settings), interval '7 hours');
begin
  delete from public.day_ledger where assignment_id = p_assignment;
  insert into public.day_ledger (vehicle_id, assignment_id, day, kind, amount_due, amount_paid, paid_by_cutoff,
                                 fully_paid_at, arrears_at, excuse_kind, excused_amount, written_off_amount)
  select d.vehicle_id, d.assignment_id, d.due_date, d.kind, d.amount_due, d.amount_paid,
         coalesce((select sum(a.amount) from public.allocations a join public.payments p on p.id = a.payment_id
                   where a.due_id = d.id and p.paid_at < c.cut), 0),
         d.fully_paid_at, c.cut, e.kind, d.excused_amount, d.written_off_amount
  from public.dues d
  cross join lateral (select private.day_end(d.due_date) + grace as cut) c
  left join public.excused_days e
    on d.kind = 'excused' and e.assignment_id = d.assignment_id and e.day = d.due_date and e.undone_at is null
  where d.assignment_id = p_assignment;
end $$;
revoke all on function private.refresh_assignment_ledger(uuid) from public;

-- The ledger of a whole bike (every assignment on it).
create or replace function private.refresh_ledger(p_vehicle uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.refresh_assignment_ledger(a.id) from public.assignments a where a.vehicle_id = p_vehicle;
end $$;

-- Rebuilds the days and allocations of every assignment of one driver, from
-- scratch: his payments, in the order they were sent.
create function private.recompute_driver(p_driver uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  grace interval := coalesce((select missed_alert_offset from public.settings), interval '7 hours');
  ids uuid[];
  p record;
  d record;
  pd date;
  arrears_first boolean;
  remaining integer;
  take integer;
begin
  perform 1 from public.drivers where id = p_driver for update;
  select coalesce(array_agg(id), '{}') into ids from public.assignments where driver_id = p_driver;
  perform private.ensure_dues(x) from unnest(ids) x;

  -- Excused days owe nothing; undone ones owe their amount again.
  update public.dues du
  set kind = 'excused', excused_amount = du.amount_due, amount_due = 0
  where du.assignment_id = any (ids) and du.kind = 'due'
    and exists (select 1 from public.excused_days e
                where e.assignment_id = du.assignment_id and e.day = du.due_date and e.undone_at is null);
  update public.dues du
  set kind = 'due', amount_due = coalesce(du.excused_amount, du.amount_due), excused_amount = null
  where du.assignment_id = any (ids) and du.kind = 'excused'
    and not exists (select 1 from public.excused_days e
                    where e.assignment_id = du.assignment_id and e.day = du.due_date and e.undone_at is null);

  -- Written-off parts come off the day (undone ones go back on).
  update public.dues du
  set amount_due = greatest(0, du.amount_due + coalesce(du.written_off_amount, 0) - coalesce(w.amt, 0)),
      written_off_amount = nullif(w.amt, 0)
  from (select du2.id,
               (select sum(wd.amount)::integer from public.write_off_days wd
                join public.write_offs wo on wo.id = wd.write_off_id
                where wo.assignment_id = du2.assignment_id and wd.day = du2.due_date and wo.undone_at is null) as amt
        from public.dues du2 where du2.assignment_id = any (ids) and du2.kind = 'due') w
  where du.id = w.id and coalesce(du.written_off_amount, 0) <> coalesce(w.amt, 0);

  delete from public.allocations a using public.dues du
  where a.due_id = du.id and du.assignment_id = any (ids);
  update public.dues set amount_paid = 0, fully_paid_at = null
  where assignment_id = any (ids) and (amount_paid <> 0 or fully_paid_at is not null);

  for p in
    select id, amount, paid_at, for_date, for_arrears, assignment_id, for_assignment_id from public.payments
    where assignment_id = any (ids) and deleted_at is null
    order by paid_at, created_at, id
  loop
    remaining := p.amount;
    pd := private.local_date(p.paid_at);

    -- "Count for an earlier bike": that assignment's unpaid days first, oldest first.
    if p.for_assignment_id is not null and p.for_assignment_id <> p.assignment_id
       and p.for_assignment_id = any (ids) then
      for d in
        select id, amount_due, amount_paid from public.dues
        where assignment_id = p.for_assignment_id and kind = 'due' and amount_paid < amount_due
        order by due_date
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
    end if;

    -- Its own assignment, closest day first (20261129000000), unchanged.
    arrears_first := p.for_arrears and p.for_date is null;
    for d in
      select id, amount_due, amount_paid from public.dues
      where assignment_id = p.assignment_id and kind = 'due' and amount_paid < amount_due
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

  -- Deadline and missed-day alerts resolve once their day is paid in full, excused or written off.
  update public.alerts a set resolved_at = du.fully_paid_at
  from public.dues du
  where a.due_id = du.id and du.assignment_id = any (ids)
    and a.type in ('unpaid_deadline', 'short_deadline', 'missed_day')
    and du.kind = 'due' and du.fully_paid_at is not null and a.resolved_at is null;
  update public.alerts a set resolved_at = private.now()
  from public.dues du
  where a.due_id = du.id and du.assignment_id = any (ids)
    and a.type in ('unpaid_deadline', 'short_deadline', 'missed_day')
    and (du.kind = 'excused' or (du.written_off_amount is not null and du.amount_paid >= du.amount_due))
    and a.resolved_at is null;
  update public.alerts a set resolved_at = null
  from public.dues du
  where a.due_id = du.id and du.assignment_id = any (ids)
    and a.type in ('unpaid_deadline', 'short_deadline', 'missed_day')
    and du.kind = 'due' and du.amount_paid < du.amount_due and a.resolved_at is not null;

  perform private.refresh_assignment_ledger(x) from unnest(ids) x;
end $$;
revoke all on function private.recompute_driver(uuid) from public;

-- Every driver who drove this bike (their other bikes too).
create or replace function private.recompute_vehicle(p_vehicle uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  dr uuid;
begin
  for dr in select distinct driver_id from public.assignments where vehicle_id = p_vehicle loop
    perform private.recompute_driver(dr);
  end loop;
end $$;

-- ---------------------------------------------------------------------------
-- Assignments: schedule changes, switch off/on, end
-- ---------------------------------------------------------------------------

create function private.assignments_before() returns trigger
language plpgsql set search_path = '' as $$
declare
  t date := private.today();
begin
  new.rest_weekdays := coalesce((select array_agg(distinct x order by x) from unnest(new.rest_weekdays) x), '{}');
  if new.frequency <> 'daily' then
    new.rest_weekdays := '{}';
  end if;
  if tg_op = 'UPDATE' then
    if (new.is_active and not new.vehicle_deleted) and not (old.is_active and not old.vehicle_deleted) then
      -- Switched back on: owes from today, not for the days it was off.
      new.dues_through := t - 1;
    elsif (new.amount, new.frequency, new.first_due_date, new.rest_weekdays, new.start_date)
          is distinct from (old.amount, old.frequency, old.first_due_date, old.rest_weekdays, old.start_date) then
      -- Schedule changes apply from today. Past days stay as they were.
      new.dues_through := case when new.start_date < old.start_date then new.start_date - 1
                               else least(coalesce(new.dues_through, t - 1), t - 1) end;
    end if;
  end if;
  return new;
end $$;
create trigger assignments_before before insert or update on public.assignments
  for each row execute function private.assignments_before();

create function private.assignments_after() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  t date := private.today();
begin
  if tg_op = 'INSERT' then
    perform private.recompute_driver(new.driver_id);
    return null;
  end if;
  if (new.vehicle_id, new.driver_id, new.start_date, new.end_date, new.amount, new.frequency, new.first_due_date,
      new.rest_weekdays, new.is_active, new.vehicle_deleted)
     is not distinct from (old.vehicle_id, old.driver_id, old.start_date, old.end_date, old.amount, old.frequency,
      old.first_due_date, old.rest_weekdays, old.is_active, old.vehicle_deleted) then
    return null;
  end if;
  if new.end_date is not null and new.end_date is distinct from old.end_date then
    delete from public.dues where assignment_id = new.id and due_date > new.end_date;
  end if;
  if (old.is_active and not old.vehicle_deleted) and not (new.is_active and not new.vehicle_deleted) then
    delete from public.dues where assignment_id = new.id and due_date >= t;
  elsif (new.amount, new.frequency, new.first_due_date, new.rest_weekdays, new.start_date)
        is distinct from (old.amount, old.frequency, old.first_due_date, old.rest_weekdays, old.start_date) then
    delete from public.dues where assignment_id = new.id and (due_date >= t or due_date < new.start_date);
  end if;
  perform private.recompute_driver(new.driver_id);
  if new.driver_id <> old.driver_id then
    perform private.recompute_driver(old.driver_id);
  end if;
  return null;
end $$;
-- Not on dues_through: ensure_dues() moves it on every recompute.
create trigger assignments_after after insert or update of vehicle_id, driver_id, start_date, end_date, amount, frequency,
  first_due_date, rest_weekdays, is_active, vehicle_deleted on public.assignments
  for each row execute function private.assignments_after();

-- The 0.10.0 app reads the driver and terms from vehicles: keep them equal to
-- the bike's current assignment. No current assignment: switched off.
create function private.mirror_vehicle(p_vehicle uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  a public.assignments;
  dr public.drivers;
begin
  select * into a from public.assignments where id = private.current_assignment(p_vehicle);
  perform set_config('app.mirror', 'on', true);
  if a.id is null then
    update public.vehicles set is_active = false where id = p_vehicle and is_active;
  else
    select * into dr from public.drivers where id = a.driver_id;
    update public.vehicles
    set driver_name = dr.name, phone = dr.phone, momo_usernames = dr.momo_usernames,
        amount = a.amount, frequency = a.frequency, first_due_date = a.first_due_date,
        rest_weekdays = a.rest_weekdays, start_date = a.start_date, is_active = a.is_active,
        on_ownership_plan = a.on_ownership_plan
    where id = p_vehicle;
  end if;
  perform set_config('app.mirror', 'off', true);
end $$;
revoke all on function private.mirror_vehicle(uuid) from public;

-- ---------------------------------------------------------------------------
-- Vehicles: the 0.10.0 app's way in
-- ---------------------------------------------------------------------------

create or replace function private.vehicles_before() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.plate := upper(regexp_replace(btrim(new.plate), '\s+', ' ', 'g'));
  new.driver_name := regexp_replace(btrim(new.driver_name), '\s+', ' ', 'g');
  new.phone := btrim(coalesce(new.phone, ''));
  new.momo_usernames := private.clean_usernames(new.momo_usernames);
  new.rest_weekdays := coalesce((select array_agg(distinct x order by x) from unnest(new.rest_weekdays) x), '{}');
  if new.frequency <> 'daily' then
    new.rest_weekdays := '{}';
  end if;
  -- Drivers change through change_driver() / update_driver() (owners) since 0.11.0.
  if tg_op = 'UPDATE' and auth.uid() is not null and current_setting('app.mirror', true) is distinct from 'on'
     and (new.driver_name, new.phone, new.momo_usernames) is distinct from (old.driver_name, old.phone, old.momo_usernames) then
    raise exception 'Update the app to change a driver, their phone or MoMo names.'
      using errcode = 'P0001', hint = 'update_the_app';
  end if;
  new.updated_at := now();
  return new;
end $$;

create or replace function private.vehicles_after() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  drv uuid := nullif(current_setting('app.new_driver_id', true), '')::uuid;
  ca uuid;
begin
  if tg_op = 'INSERT' then
    -- A new bike: its driver (a new one, unless add_vehicle picked one) and his assignment.
    if drv is null then
      insert into public.drivers (name, phone, momo_usernames, created_by)
      values (new.driver_name, new.phone, new.momo_usernames, private.current_member_id())
      returning id into drv;
    end if;
    insert into public.assignments (vehicle_id, driver_id, start_date, amount, frequency, first_due_date,
                                    rest_weekdays, on_ownership_plan, is_active, created_by)
    values (new.id, drv, new.start_date, new.amount, new.frequency, new.first_due_date,
            new.rest_weekdays, new.on_ownership_plan, new.is_active, private.current_member_id())
    returning id into ca;
    perform private.log_assignment('added', new.id, drv, ca, jsonb_build_object('plate', new.plate));
    if current_setting('app.new_driver_id', true) is not null then
      perform private.mirror_vehicle(new.id);
    end if;
    return null;
  end if;

  if current_setting('app.mirror', true) = 'on' then
    return null;
  end if;

  if new.deleted_at is not null and old.deleted_at is null then
    update public.assignments set vehicle_deleted = true where vehicle_id = new.id;
    return null;
  end if;

  -- Terms, start date and switch on/off edited on the bike go to its current assignment.
  ca := (select id from public.assignments
         where vehicle_id = new.id and not vehicle_deleted and end_date is null);
  if ca is not null and (new.amount, new.frequency, new.first_due_date, new.rest_weekdays, new.start_date,
                         new.is_active, new.on_ownership_plan)
                        is distinct from (old.amount, old.frequency, old.first_due_date, old.rest_weekdays,
                                          old.start_date, old.is_active, old.on_ownership_plan) then
    update public.assignments
    set amount = new.amount, frequency = new.frequency, first_due_date = new.first_due_date,
        rest_weekdays = new.rest_weekdays, start_date = new.start_date, is_active = new.is_active,
        on_ownership_plan = new.on_ownership_plan
    where id = ca;
  end if;
  return null;
end $$;

-- ---------------------------------------------------------------------------
-- Payments
-- ---------------------------------------------------------------------------

create or replace function private.payments_before() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  new.recorded_by_member_id := coalesce(new.recorded_by_member_id, private.current_member_id());
  new.held_by_member_id := coalesce(new.held_by_member_id, new.recorded_by_member_id);
  new.tx_id := nullif(btrim(new.tx_id), '');
  -- The 0.10.0 app names the bike: the payment goes to its assignment on that day.
  if new.assignment_id is null then
    new.assignment_id := private.assignment_on(new.vehicle_id, private.local_date(new.paid_at));
  else
    new.vehicle_id := (select vehicle_id from public.assignments where id = new.assignment_id);
  end if;
  return new;
end $$;

drop trigger payments_before_update on public.payments;
create or replace function private.payments_before_update() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  mine public.assignments;
  other public.assignments;
begin
  -- Moved to another bike (reimport): to that bike's assignment on the day.
  if new.vehicle_id is distinct from old.vehicle_id
     and (select vehicle_id from public.assignments where id = new.assignment_id) is distinct from new.vehicle_id then
    new.assignment_id := private.assignment_on(new.vehicle_id, private.local_date(new.paid_at));
  end if;
  if new.for_date is not null and new.for_date is distinct from old.for_date then
    new.for_arrears := false;
    new.for_assignment_id := null;
  end if;
  if new.for_arrears and not old.for_arrears then
    new.for_assignment_id := null;
  end if;
  if new.for_assignment_id is not null and new.for_assignment_id is distinct from old.for_assignment_id then
    select * into mine from public.assignments where id = new.assignment_id;
    select * into other from public.assignments where id = new.for_assignment_id;
    if other.driver_id is distinct from mine.driver_id or other.id = mine.id then
      raise exception 'A payment can only count for another bike of the same driver' using errcode = '23514';
    end if;
    new.for_date := null;
    new.for_arrears := false;
  end if;
  return new;
end $$;
create trigger payments_before_update before update of for_date, for_arrears, for_assignment_id, vehicle_id, assignment_id
  on public.payments for each row execute function private.payments_before_update();

create or replace function private.payments_after() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  left_over integer;
  owed integer;
  credit integer;
  v public.vehicles;
  a public.assignments;
  dr public.drivers;
  s public.settings;
  who text;
  status text;
begin
  -- merge_vehicle_into() moves whole assignments and recomputes once at the end.
  if current_setting('app.merging', true) = 'on' then
    return null;
  end if;
  if tg_op in ('UPDATE', 'DELETE') then
    perform private.recompute_driver((select driver_id from public.assignments where id = old.assignment_id));
  end if;
  if tg_op = 'INSERT' or (tg_op = 'UPDATE' and new.assignment_id <> old.assignment_id) then
    perform private.recompute_driver((select driver_id from public.assignments where id = new.assignment_id));
  end if;

  -- Only new money: a Reader catching up on old SMS stays quiet.
  if tg_op <> 'INSERT' or new.deleted_at is not null or new.paid_at <= private.now() - interval '2 days' then
    return null;
  end if;

  select * into s from public.settings;
  select * into v from public.vehicles where id = new.vehicle_id;
  select * into a from public.assignments where id = new.assignment_id;
  select * into dr from public.drivers where id = a.driver_id;
  select new.amount - coalesce(sum(al.amount), 0) into left_over
  from public.allocations al where al.payment_id = new.id;

  -- Overpayment: money left after every day so far is paid. Its alert is the
  -- one notification for this payment.
  if left_over > 0 and s.overpay_alerts then
    insert into public.alerts (type, vehicle_id, payment_id, title, body, data, dedupe_key)
    values ('overpayment', v.id, new.id, 'Overpayment',
            v.plate || ' · ' || dr.name || ' sent ' || private.rwf(new.amount)
              || ' RWF. ' || private.rwf(left_over) || ' kept as credit.',
            jsonb_build_object('plate', v.plate, 'driver', dr.name, 'phone', dr.phone,
                               'sent', new.amount, 'credit', left_over, 'expected', a.amount,
                               'assignment_id', a.id),
            'overpayment:' || new.id)
    on conflict (dedupe_key) do nothing;
    return null;
  end if;

  if not s.payment_push then
    return null;
  end if;

  -- What this driver still owes on this bike up to and including the current period.
  select coalesce(sum(d.amount_due - d.amount_paid), 0)::integer into owed
  from public.dues d
  where d.assignment_id = a.id and d.kind = 'due' and d.period_start <= private.today();
  credit := private.assignment_credit(a.id);
  status := case
    when owed > 0 then 'Still owes ' || private.rwf(owed) || ' RWF.'
    when credit > 0 then 'All paid up, ' || private.rwf(credit) || ' RWF credit.'
    else 'All paid up.'
  end;

  if new.source = 'momo' then
    perform private.send_push('Payment received',
      v.plate || ' · ' || dr.name || ' sent ' || private.rwf(new.amount) || ' RWF. ' || status,
      jsonb_build_object('type', 'payment', 'vehicle_id', v.id, 'payment_id', new.id));
  else
    select name into who from public.members where id = coalesce(new.recorded_by_member_id, new.held_by_member_id);
    perform private.send_push(
      case when new.source = 'cash' then 'Cash payment' else 'Payment recorded' end,
      coalesce(who, 'Someone') || ' recorded ' || private.rwf(new.amount) || ' RWF'
        || case when new.source = 'cash' then ' cash' else '' end
        || ' from ' || v.plate || ' · ' || dr.name || '. ' || status,
      jsonb_build_object('type', 'payment', 'vehicle_id', v.id, 'payment_id', new.id),
      auth.uid());
  end if;
  return null;
end $$;

-- ---------------------------------------------------------------------------
-- Views
-- ---------------------------------------------------------------------------

create or replace view public.v_dues with (security_invoker = true) as
select d.id, d.vehicle_id, d.kind, d.period_start, d.period_end, d.due_date, d.amount_due, d.amount_paid,
       d.fully_paid_at, d.created_at,
       case
         when d.kind = 'rest' then 'rest'
         when d.kind = 'excused' then 'excused'
         when d.written_off_amount is not null and d.amount_paid >= d.amount_due then 'written_off'
         when d.amount_paid >= d.amount_due and d.fully_paid_at <= w.deadline_at then 'on_time'
         when d.amount_paid >= d.amount_due and d.fully_paid_at < w.cutoff_at then 'late'
         when private.now() < w.cutoff_at then case when d.amount_paid > 0 then 'partial_open' else 'open' end
         when coalesce(c.paid, 0) > 0 then 'partial'
         else 'missed'
       end as status,
       coalesce(s.sent, 0)::integer as sent_in_period,
       coalesce(c.paid, 0)::integer as paid_by_cutoff,
       e.id as excuse_id, e.kind as excuse_kind, e.reason as excuse_reason, e.note as excuse_note,
       d.excused_amount, w.deadline_at, w.cutoff_at as arrears_at,
       case when d.kind = 'due' and d.amount_paid >= d.amount_due and d.fully_paid_at >= w.cutoff_at
            then d.fully_paid_at end as arrears_cleared_at,
       d.assignment_id,
       a.driver_id,
       d.written_off_amount
from public.dues d
join public.assignments a on a.id = d.assignment_id
cross join lateral (
  select private.at_local(d.due_date, coalesce((select deadline_time from public.settings), time '20:00')) as deadline_at,
         private.day_end(d.due_date) + coalesce((select missed_alert_offset from public.settings), interval '7 hours') as cutoff_at
) w
left join lateral (
  select sum(p.amount) as sent from public.payments p
  where p.assignment_id = d.assignment_id and p.deleted_at is null
    and private.local_date(p.paid_at) between d.period_start and d.period_end
) s on true
left join lateral (
  select sum(al.amount) as paid from public.allocations al join public.payments p on p.id = al.payment_id
  where al.due_id = d.id and p.paid_at < w.cutoff_at
) c on true
left join public.excused_days e
  on d.kind = 'excused' and e.assignment_id = d.assignment_id and e.day = d.due_date and e.undone_at is null;

create or replace view public.v_day_ledger with (security_invoker = true) as
select l.vehicle_id, l.day, l.kind, l.amount_due, l.amount_paid, l.paid_by_cutoff, l.fully_paid_at, l.arrears_at,
       l.excuse_kind, l.excused_amount, l.updated_at, w.deadline_at,
       case
         when l.kind = 'rest' then 'rest'
         when l.kind = 'excused' then 'excused'
         when l.written_off_amount is not null and l.amount_paid >= l.amount_due then 'written_off'
         when l.amount_paid >= l.amount_due and l.fully_paid_at <= w.deadline_at then 'on_time'
         when l.amount_paid >= l.amount_due and l.fully_paid_at < l.arrears_at then 'late'
         when private.now() < l.arrears_at then case when l.amount_paid > 0 then 'partial_open' else 'open' end
         when l.paid_by_cutoff > 0 then 'partial'
         else 'missed'
       end as outcome,
       case when l.kind = 'due' and l.arrears_at <= private.now()
                 and (l.fully_paid_at is null or l.fully_paid_at >= l.arrears_at) then l.arrears_at end as became_arrears_at,
       case when l.kind = 'due' and l.arrears_at <= private.now()
                 and (l.fully_paid_at is null or l.fully_paid_at >= l.arrears_at)
            then l.amount_due + coalesce(l.written_off_amount, 0) - l.paid_by_cutoff end as arrears_amount,
       case when l.kind = 'due' and l.fully_paid_at >= l.arrears_at then l.fully_paid_at end as arrears_cleared_at,
       l.assignment_id,
       l.written_off_amount
from public.day_ledger l
cross join lateral (
  select private.at_local(l.day, coalesce((select deadline_time from public.settings), time '20:00')) as deadline_at
) w;

-- One row per bike, about its current driver only: nothing from earlier drivers.
create or replace view public.v_vehicle_today with (security_invoker = true) as
select v.id as vehicle_id,
       cur.id as current_due_id, cur.kind as current_kind, cur.due_date as current_due_date,
       coalesce(cur.amount_due, 0) as current_due, coalesce(cur.amount_paid, 0) as current_paid,
       coalesce(sent.amount, 0)::integer as sent_today,
       coalesce(od.overdue, 0)::integer as overdue,
       od.oldest_unpaid,
       case when ca.id is null then 0 else private.assignment_credit(ca.id) end as credit,
       pt.last_paid_at,
       ex.reason as current_excuse_reason, ex.kind as current_excuse_kind,
       ca.id as assignment_id, ca.driver_id, dr.name as driver_name, dr.phone as driver_phone
from public.vehicles v
left join lateral (select a.* from public.assignments a where a.id = private.current_assignment(v.id)) ca on true
left join public.drivers dr on dr.id = ca.driver_id
left join lateral (
  select d.* from public.dues d
  where d.assignment_id = ca.id and d.period_start <= private.today() and d.period_end >= private.today()
  order by d.due_date limit 1
) cur on true
left join lateral (
  select sum(p.amount) as amount from public.payments p
  where p.assignment_id = ca.id and p.deleted_at is null and private.local_date(p.paid_at) = private.today()
) sent on true
left join lateral (
  select sum(d.amount_due - d.amount_paid) as overdue,
         min(d.due_date) filter (where d.amount_paid < d.amount_due) as oldest_unpaid
  from public.dues d
  where d.assignment_id = ca.id and d.kind = 'due' and d.due_date < private.today()
) od on true
left join lateral (
  select max(p.paid_at) as last_paid_at from public.payments p
  where p.assignment_id = ca.id and p.deleted_at is null
) pt on true
left join public.excused_days ex
  on cur.kind = 'excused' and ex.assignment_id = ca.id and ex.day = cur.due_date and ex.undone_at is null;

-- Each payment in parts: what paid days counts for that day's bike and
-- driver; what was left over counts for the payment's own assignment (credit).
-- A bike's or a driver's money is the sum of its parts, so moving money to an
-- earlier bike never counts it twice.
create view public.v_payment_parts with (security_invoker = true) as
select p.id as payment_id, p.paid_at, p.source, du.vehicle_id, du.assignment_id, a.driver_id, al.amount,
       false as is_credit, du.due_date
from public.payments p
join public.allocations al on al.payment_id = p.id
join public.dues du on du.id = al.due_id
join public.assignments a on a.id = du.assignment_id
where p.deleted_at is null
union all
select p.id, p.paid_at, p.source, p.vehicle_id, p.assignment_id, a.driver_id,
       p.amount - coalesce((select sum(al.amount) from public.allocations al where al.payment_id = p.id), 0)::integer,
       true, null
from public.payments p
join public.assignments a on a.id = p.assignment_id
where p.deleted_at is null
  and p.amount > coalesce((select sum(al.amount) from public.allocations al where al.payment_id = p.id), 0);

-- One row per assignment (bikes not deleted): who, when, terms, and its money.
create view public.v_assignments with (security_invoker = true) as
select a.id, a.vehicle_id, v.plate, a.driver_id, dr.name as driver_name, dr.phone as driver_phone,
       dr.momo_usernames, a.start_date, a.end_date, a.amount, a.frequency, a.first_due_date, a.rest_weekdays,
       a.on_ownership_plan, a.is_active, a.created_at,
       case when a.end_date is not null and a.end_date < private.today() then 'ended'
            when a.start_date > private.today() then 'upcoming'
            else 'current' end as state,
       o.amount as owed, o.days as days_owed, o.oldest as oldest_owed,
       coalesce(pp.paid, 0)::integer as paid_to_days,
       private.assignment_credit(a.id) as credit,
       coalesce(st.expected, 0)::integer as expected,
       coalesce(st.days_due, 0)::integer as days_due,
       coalesce(st.on_time, 0)::integer as on_time,
       coalesce(st.late, 0)::integer as late,
       coalesce(st.partial, 0)::integer as partial,
       coalesce(st.missed, 0)::integer as missed,
       coalesce(st.excused, 0)::integer as excused_days,
       coalesce(st.written_off_days, 0)::integer as written_off_days,
       coalesce(st.written_off, 0)::integer as written_off
from public.assignments a
join public.vehicles v on v.id = a.vehicle_id
join public.drivers dr on dr.id = a.driver_id
cross join lateral private.assignment_owed(a.id) o
left join lateral (
  select sum(al.amount) as paid from public.allocations al
  join public.dues du on du.id = al.due_id join public.payments p on p.id = al.payment_id
  where du.assignment_id = a.id and p.deleted_at is null
) pp on true
left join lateral (
  select sum(l.amount_due + coalesce(l.written_off_amount, 0)) filter (where l.kind = 'due') as expected,
         count(*) filter (where l.kind = 'due') as days_due,
         count(*) filter (where l.outcome = 'on_time') as on_time,
         count(*) filter (where l.outcome = 'late') as late,
         count(*) filter (where l.outcome = 'partial') as partial,
         count(*) filter (where l.outcome = 'missed') as missed,
         count(*) filter (where l.kind = 'excused') as excused,
         count(*) filter (where l.written_off_amount is not null) as written_off_days,
         sum(l.written_off_amount) as written_off
  from public.v_day_ledger l where l.assignment_id = a.id and l.day <= private.today()
) st on true
where not a.vehicle_deleted;

-- One row per driver (on bikes not deleted): his current bike, if any, and what he owes.
create view public.v_drivers with (security_invoker = true) as
select dr.id, dr.name, dr.phone, dr.momo_usernames, dr.created_at,
       cur.id as current_assignment_id, cur.vehicle_id as current_vehicle_id, cur.plate as current_plate,
       last.id as last_assignment_id, last.plate as last_plate, last.end_date as last_end_date,
       coalesce(tot.owed, 0)::integer as owed, coalesce(tot.days_owed, 0)::integer as days_owed,
       coalesce(tot.owed_former, 0)::integer as owed_on_ended,
       coalesce(tot.days_former, 0)::integer as days_owed_on_ended,
       coalesce(tot.credit, 0)::integer as credit
from public.drivers dr
left join lateral (select x.* from public.v_assignments x where x.driver_id = dr.id and x.state <> 'ended'
                   order by x.start_date limit 1) cur on true
left join lateral (select x.* from public.v_assignments x where x.driver_id = dr.id
                   order by x.start_date desc limit 1) last on true
left join lateral (
  select sum(x.owed) as owed, sum(x.days_owed) as days_owed,
         sum(x.owed) filter (where x.state = 'ended') as owed_former,
         sum(x.days_owed) filter (where x.state = 'ended') as days_former,
         sum(x.credit) as credit
  from public.v_assignments x where x.driver_id = dr.id
) tot on true
where last.id is not null;

grant select on public.v_payment_parts, public.v_assignments, public.v_drivers to authenticated;
revoke all on public.v_payment_parts, public.v_assignments, public.v_drivers from anon;

-- ---------------------------------------------------------------------------
-- Owner actions: change driver, end, edit a driver, write off
-- ---------------------------------------------------------------------------

-- Drivers already known by this phone number or a MoMo name: so the same
-- person isn't added twice.
create function public.driver_matches(p_phone text default null, p_usernames text[] default null,
                                      p_name text default null) returns jsonb
language sql stable security definer set search_path = '' as $$
  select case when private.is_member() then coalesce(jsonb_agg(jsonb_build_object(
    'id', d.id, 'name', d.name, 'phone', d.phone, 'momo_usernames', d.momo_usernames,
    'current_plate', d.current_plate, 'last_plate', d.last_plate, 'last_end_date', d.last_end_date,
    'owed', d.owed, 'days_owed', d.days_owed,
    'same_phone', length(regexp_replace(coalesce(p_phone, ''), '\D', '', 'g')) >= 9
                  and right(regexp_replace(d.phone, '\D', '', 'g'), 9) = right(regexp_replace(p_phone, '\D', '', 'g'), 9),
    'same_names', array(select u from unnest(d.momo_usernames) u
                        where private.norm_name(u) = any (array(select private.norm_name(x) from unnest(p_usernames) x))))
    order by d.name), '[]'::jsonb) end
  from public.v_drivers d
  where (length(regexp_replace(coalesce(p_phone, ''), '\D', '', 'g')) >= 9
         and right(regexp_replace(d.phone, '\D', '', 'g'), 9) = right(regexp_replace(p_phone, '\D', '', 'g'), 9))
     or exists (select 1 from unnest(d.momo_usernames) u
                where private.norm_name(u) = any (array(select private.norm_name(x) from unnest(p_usernames) x)))
     or (coalesce(btrim(p_name), '') <> '' and private.norm_name(d.name) = private.norm_name(p_name))
$$;

-- Change a bike's driver from p_start: the handover day is the new driver's,
-- the old assignment ends the day before. Owners only. An existing driver
-- (p_driver_id) who drives another bike moves: that assignment ends too.
-- Terms default to the bike's current ones.
create function public.change_driver(
  p_vehicle_id uuid, p_start date,
  p_driver_id uuid default null, p_name text default null, p_phone text default null, p_usernames text[] default null,
  p_amount integer default null, p_frequency text default null, p_first_due_date date default null,
  p_rest_weekdays smallint[] default null, p_on_ownership_plan boolean default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v public.vehicles;
  old public.assignments;
  moved public.assignments;
  drv uuid := p_driver_id;
  na uuid;
begin
  if not private.is_owner() then
    return jsonb_build_object('status', 'not_owner');
  end if;
  select * into v from public.vehicles where id = p_vehicle_id and deleted_at is null;
  if not found then
    return jsonb_build_object('status', 'not_found');
  end if;
  if p_start is null or p_start > private.today() + 31 then
    return jsonb_build_object('status', 'invalid');
  end if;
  select * into old from public.assignments
  where vehicle_id = v.id and not vehicle_deleted and (end_date is null or end_date >= p_start)
  order by start_date limit 1;
  if old.id is not null and (old.start_date >= p_start or old.end_date is not null) then
    -- Someone else's days from p_start already exist and can't be shortened to nothing.
    return jsonb_build_object('status', 'too_early', 'earliest', old.start_date + 1);
  end if;

  if drv is not null then
    if not exists (select 1 from public.drivers where id = drv) then
      return jsonb_build_object('status', 'not_found');
    end if;
    if old.driver_id = drv then
      return jsonb_build_object('status', 'same_driver');
    end if;
    select * into moved from public.assignments
    where driver_id = drv and not vehicle_deleted and (end_date is null or end_date >= p_start)
    order by start_date limit 1;
    if moved.id is not null and (moved.start_date >= p_start or moved.end_date is not null) then
      return jsonb_build_object('status', 'driver_busy', 'plate',
                                (select plate from public.vehicles where id = moved.vehicle_id));
    end if;
  elsif coalesce(btrim(p_name), '') = '' then
    return jsonb_build_object('status', 'invalid');
  end if;

  if old.id is not null then
    update public.assignments set end_date = p_start - 1 where id = old.id;
    perform private.log_assignment('ended', v.id, old.driver_id, old.id,
                                   jsonb_build_object('end_date', p_start - 1, 'plate', v.plate));
  end if;
  if moved.id is not null then
    update public.assignments set end_date = p_start - 1 where id = moved.id;
    perform private.log_assignment('ended', moved.vehicle_id, drv, moved.id,
                                   jsonb_build_object('end_date', p_start - 1, 'moved_to', v.plate));
    perform private.mirror_vehicle(moved.vehicle_id);
  end if;
  if drv is null then
    insert into public.drivers (name, phone, momo_usernames, created_by)
    values (p_name, coalesce(p_phone, ''), coalesce(p_usernames, '{}'), private.current_member_id())
    returning id into drv;
  end if;

  insert into public.assignments (vehicle_id, driver_id, start_date, amount, frequency, first_due_date,
                                  rest_weekdays, on_ownership_plan, created_by)
  values (v.id, drv, p_start,
          coalesce(p_amount, old.amount, v.amount),
          coalesce(p_frequency::public.frequency, old.frequency, v.frequency),
          coalesce(p_first_due_date, case when coalesce(p_frequency, old.frequency::text, v.frequency::text) = 'daily'
                                          then null else coalesce(old.first_due_date, v.first_due_date) end),
          coalesce(p_rest_weekdays, old.rest_weekdays, v.rest_weekdays),
          coalesce(p_on_ownership_plan, false),
          private.current_member_id())
  returning id into na;
  perform private.log_assignment('changed_driver', v.id, drv, na,
    jsonb_build_object('plate', v.plate, 'start_date', p_start, 'previous_driver_id', old.driver_id,
                       'previous_assignment_id', old.id, 'moved_from_assignment_id', moved.id));
  perform private.mirror_vehicle(v.id);
  return jsonb_build_object('status', 'ok', 'assignment_id', na, 'driver_id', drv);
exception when exclusion_violation then
  return jsonb_build_object('status', 'overlap');
end $$;

-- The bike has no driver after p_last_day. Owners only.
create function public.end_assignment(p_vehicle_id uuid, p_last_day date) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  a public.assignments;
begin
  if not private.is_owner() then
    return jsonb_build_object('status', 'not_owner');
  end if;
  select * into a from public.assignments
  where vehicle_id = p_vehicle_id and not vehicle_deleted and end_date is null;
  if not found then
    return jsonb_build_object('status', 'not_found');
  end if;
  if p_last_day is null or p_last_day < a.start_date or p_last_day > private.today() + 31 then
    return jsonb_build_object('status', 'invalid', 'earliest', a.start_date);
  end if;
  update public.assignments set end_date = p_last_day where id = a.id;
  perform private.log_assignment('ended', a.vehicle_id, a.driver_id, a.id, jsonb_build_object('end_date', p_last_day));
  perform private.mirror_vehicle(a.vehicle_id);
  return jsonb_build_object('status', 'ok');
end $$;

-- A driver's name, phone and MoMo names. Owners only; logged.
create function public.update_driver(p_driver_id uuid, p_name text, p_phone text, p_usernames text[]) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  before public.drivers;
  after public.drivers;
  a uuid;
begin
  if not private.is_owner() then
    return jsonb_build_object('status', 'not_owner');
  end if;
  select * into before from public.drivers where id = p_driver_id;
  if not found then
    return jsonb_build_object('status', 'not_found');
  end if;
  if coalesce(btrim(p_name), '') = '' then
    return jsonb_build_object('status', 'invalid');
  end if;
  update public.drivers set name = p_name, phone = coalesce(p_phone, ''), momo_usernames = coalesce(p_usernames, '{}')
  where id = p_driver_id returning * into after;
  if (before.name, before.phone, before.momo_usernames) is distinct from (after.name, after.phone, after.momo_usernames) then
    perform private.log_assignment('edited_driver', null, p_driver_id, null, jsonb_build_object(
      'name', jsonb_build_array(before.name, after.name), 'phone', jsonb_build_array(before.phone, after.phone),
      'momo_usernames', jsonb_build_array(to_jsonb(before.momo_usernames), to_jsonb(after.momo_usernames))));
  end if;
  for a in select vehicle_id from public.assignments where driver_id = p_driver_id and not vehicle_deleted loop
    perform private.mirror_vehicle(a);
  end loop;
  return jsonb_build_object('status', 'ok');
end $$;

-- Write off chosen unpaid days of an ended assignment. Owners only; undoable.
create function public.write_off_days(p_assignment_id uuid, p_days date[], p_reason text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  a public.assignments;
  w uuid;
  n integer;
  total integer;
begin
  if not private.is_owner() then
    return jsonb_build_object('status', 'not_owner');
  end if;
  select * into a from public.assignments where id = p_assignment_id and not vehicle_deleted;
  if not found then
    return jsonb_build_object('status', 'not_found');
  end if;
  if a.end_date is null or a.end_date >= private.today() then
    return jsonb_build_object('status', 'not_ended');
  end if;
  if coalesce(btrim(p_reason), '') = '' or coalesce(cardinality(p_days), 0) = 0 then
    return jsonb_build_object('status', 'invalid');
  end if;
  insert into public.write_offs (assignment_id, reason, created_by)
  values (a.id, btrim(p_reason), private.current_member_id()) returning id into w;
  insert into public.write_off_days (write_off_id, day, amount)
  select w, d.due_date, d.amount_due - d.amount_paid
  from public.dues d
  where d.assignment_id = a.id and d.kind = 'due' and d.amount_paid < d.amount_due
    and d.due_date = any (p_days);
  get diagnostics n = row_count;
  if n = 0 then
    delete from public.write_offs where id = w;
    return jsonb_build_object('status', 'nothing_owed');
  end if;
  select sum(amount)::integer into total from public.write_off_days where write_off_id = w;
  perform private.log_assignment('wrote_off', a.vehicle_id, a.driver_id, a.id,
    jsonb_build_object('write_off_id', w, 'days', n, 'amount', total, 'reason', btrim(p_reason)));
  perform private.recompute_driver(a.driver_id);
  return jsonb_build_object('status', 'ok', 'write_off_id', w, 'days', n, 'amount', total);
end $$;

create function public.undo_write_off(p_write_off_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  w public.write_offs;
  a public.assignments;
begin
  if not private.is_owner() then
    return jsonb_build_object('status', 'not_owner');
  end if;
  update public.write_offs set undone_at = now(), undone_by = private.current_member_id()
  where id = p_write_off_id and undone_at is null returning * into w;
  if not found then
    return jsonb_build_object('status', 'not_found');
  end if;
  select * into a from public.assignments where id = w.assignment_id;
  perform private.log_assignment('undid_write_off', a.vehicle_id, a.driver_id, a.id,
                                 jsonb_build_object('write_off_id', w.id));
  perform private.recompute_driver(a.driver_id);
  return jsonb_build_object('status', 'ok');
end $$;

-- A new bike with its first driver: a new one, or one already known
-- (p_driver_id). Moving a driver who drives another bike is an owner's
-- change, so for members such a driver is 'driver_busy'.
create function public.add_vehicle(
  p_plate text, p_start date, p_amount integer, p_frequency text default 'daily', p_first_due_date date default null,
  p_rest_weekdays smallint[] default '{}', p_on_ownership_plan boolean default false,
  p_driver_id uuid default null, p_name text default null, p_phone text default null, p_usernames text[] default null)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  dr public.drivers;
  busy public.assignments;
  vid uuid;
begin
  if not private.is_member() then
    return jsonb_build_object('status', 'not_a_member');
  end if;
  if p_on_ownership_plan and not private.is_owner() then
    return jsonb_build_object('status', 'not_owner');
  end if;
  if p_driver_id is not null then
    select * into dr from public.drivers where id = p_driver_id;
    if not found then
      return jsonb_build_object('status', 'not_found');
    end if;
    select * into busy from public.assignments
    where driver_id = dr.id and not vehicle_deleted and (end_date is null or end_date >= p_start)
    order by start_date limit 1;
    if busy.id is not null then
      if not private.is_owner() or busy.start_date >= p_start or busy.end_date is not null then
        return jsonb_build_object('status', 'driver_busy', 'plate',
                                  (select plate from public.vehicles where id = busy.vehicle_id));
      end if;
      update public.assignments set end_date = p_start - 1 where id = busy.id;
      perform private.log_assignment('ended', busy.vehicle_id, dr.id, busy.id,
                                     jsonb_build_object('end_date', p_start - 1, 'moved_to', upper(btrim(p_plate))));
      perform private.mirror_vehicle(busy.vehicle_id);
    end if;
    perform set_config('app.new_driver_id', dr.id::text, true);
  else
    dr.name := p_name;
    dr.phone := coalesce(p_phone, '');
    dr.momo_usernames := coalesce(p_usernames, '{}');
  end if;
  insert into public.vehicles (driver_name, plate, phone, momo_usernames, amount, frequency, first_due_date,
                               rest_weekdays, start_date, on_ownership_plan)
  values (dr.name, p_plate, dr.phone, dr.momo_usernames, p_amount, p_frequency::public.frequency, p_first_due_date,
          coalesce(p_rest_weekdays, '{}'), p_start, coalesce(p_on_ownership_plan, false))
  returning id into vid;
  perform set_config('app.new_driver_id', '', true);
  return jsonb_build_object('status', 'ok', 'vehicle_id', vid);
exception
  when unique_violation then
    return jsonb_build_object('status', 'plate_taken');
  when exclusion_violation then
    return jsonb_build_object('status', 'driver_busy');
  when check_violation then
    return jsonb_build_object('status', 'invalid');
end $$;

-- Bikes added twice to change a driver (a made-up plate like "RN1-B"): the
-- extra bike's driver becomes an ended assignment (to p_last_day) on the real
-- bike, with his days, payments and excused days; the extra bike is deleted.
-- Used once by hand, after a dry run; not callable from the app.
create function private.merge_vehicle_into(p_from uuid, p_into uuid, p_last_day date) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  a public.assignments;
  n integer;
begin
  select count(*) into n from public.assignments where vehicle_id = p_from;
  if n <> 1 then
    raise exception 'expected one assignment on the extra bike, found %', n;
  end if;
  select * into a from public.assignments where vehicle_id = p_from;
  if p_last_day < a.start_date then
    raise exception 'last day % is before its start %', p_last_day, a.start_date;
  end if;
  update public.assignments set end_date = p_last_day where id = a.id;
  update public.alerts set vehicle_id = p_into where vehicle_id = p_from;
  -- Days, payments, excused days and ledger rows follow (on update cascade).
  perform set_config('app.merging', 'on', true);
  update public.assignments set vehicle_id = p_into where id = a.id;
  perform set_config('app.merging', 'off', true);
  perform set_config('app.mirror', 'on', true);
  update public.vehicles set deleted_at = now(), is_active = false where id = p_from;
  perform set_config('app.mirror', 'off', true);
  perform private.log_assignment('merged', p_into, a.driver_id, a.id,
    jsonb_build_object('from_vehicle_id', p_from, 'end_date', p_last_day));
  perform private.recompute_vehicle(p_into);
  perform private.mirror_vehicle(p_into);
  return jsonb_build_object('status', 'ok', 'assignment_id', a.id);
end $$;
revoke all on function private.merge_vehicle_into(uuid, uuid, date) from public;

-- ---------------------------------------------------------------------------
-- Excused days: per assignment
-- ---------------------------------------------------------------------------

-- An excused day belongs to the bike's assignment on that day.
create function private.excused_days_before() returns trigger
language plpgsql set search_path = '' as $$
begin
  if new.assignment_id is null then
    new.assignment_id := private.assignment_on(new.vehicle_id, new.day);
  end if;
  return new;
end $$;
create trigger excused_days_before before insert on public.excused_days
  for each row execute function private.excused_days_before();

create or replace function public.excuse_days(p_vehicle_id uuid, p_from date, p_to date, p_reason text,
                                              p_kind text default 'forgiven', p_note text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v public.vehicles;
  a public.assignments;
  made integer := 0;
  skipped integer := 0;
  d date;
  rc integer;
  drivers uuid[] := '{}';
begin
  if not private.is_owner() then
    return jsonb_build_object('status', 'not_owner');
  end if;
  select * into v from public.vehicles where id = p_vehicle_id and deleted_at is null;
  if not found then
    return jsonb_build_object('status', 'not_found');
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 366
     or p_reason not in ('sick', 'bike_repair', 'accident', 'family_emergency', 'other')
     or p_kind not in ('forgiven', 'postponed') then
    return jsonb_build_object('status', 'invalid');
  end if;
  -- The checks follow the driver of each day.
  select * into a from public.assignments where id = private.assignment_on(v.id, p_from);
  if a.frequency <> 'daily' then
    return jsonb_build_object('status', 'daily_only');
  end if;
  if p_kind = 'postponed' and not exists (
       select 1 from public.assignments x where x.vehicle_id = v.id and x.on_ownership_plan
         and x.start_date <= p_to and (x.end_date is null or x.end_date >= p_from)) then
    return jsonb_build_object('status', 'not_on_plan');
  end if;

  for d in select g::date from generate_series(p_from, p_to, interval '1 day') g loop
    select * into a from public.assignments x
    where x.vehicle_id = v.id and not x.vehicle_deleted and x.start_date <= d and (x.end_date is null or x.end_date >= d);
    if a.id is null or a.frequency <> 'daily' or extract(isodow from d)::smallint = any (a.rest_weekdays)
       or (p_kind = 'postponed' and not a.on_ownership_plan)
       or exists (select 1 from public.dues du where du.assignment_id = a.id and du.due_date = d
                  and du.written_off_amount is not null) then
      skipped := skipped + 1;
      continue;
    end if;
    insert into public.excused_days (vehicle_id, assignment_id, day, kind, reason, note, excused_by)
    values (v.id, a.id, d, p_kind, p_reason, nullif(btrim(p_note), ''), private.current_member_id())
    on conflict (vehicle_id, day) where undone_at is null do nothing;
    get diagnostics rc = row_count;
    made := made + rc;
    skipped := skipped + (1 - rc);
    if not a.driver_id = any (drivers) then
      drivers := drivers || a.driver_id;
    end if;
  end loop;

  perform private.recompute_driver(x) from unnest(drivers) x;
  return jsonb_build_object('status', 'ok', 'excused', made, 'skipped', skipped);
end $$;

create or replace function public.undo_excuse(p_excuse_id uuid) returns jsonb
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
  perform private.recompute_driver((select driver_id from public.assignments where id = e.assignment_id));
  return jsonb_build_object('status', 'ok', 'vehicle_id', e.vehicle_id, 'day', e.day);
end $$;

-- ---------------------------------------------------------------------------
-- Reader: drivers, not bikes
-- ---------------------------------------------------------------------------

-- A sender's name: the drivers driving on the day it was sent come first. A
-- former driver who still owes is for a person to check (needs_review); one
-- who owes nothing is not matched.
create or replace function private.ingest(p_member uuid, p_device uuid, p_amount integer, p_paid_at timestamptz,
                                          p_sender_name text, p_sender_phone text, p_tx_id text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  pd date := private.local_date(p_paid_at);
  candidates uuid[];
  later uuid;
  former uuid[];
begin
  if coalesce(p_amount, 0) <= 0 or coalesce(btrim(p_tx_id), '') = '' or p_paid_at is null then
    return jsonb_build_object('status', 'invalid');
  end if;

  select array_agg(a.id) into candidates
  from public.assignments a join public.drivers dr on dr.id = a.driver_id
  where not a.vehicle_deleted and a.start_date <= pd and (a.end_date is null or a.end_date >= pd)
    and private.norm_name(p_sender_name) = any (array(select private.norm_name(u) from unnest(dr.momo_usernames) u));

  if candidates is null then
    -- Sent before his bike's start date.
    select a.id into later
    from public.assignments a join public.drivers dr on dr.id = a.driver_id
    where not a.vehicle_deleted and a.start_date > pd
      and private.norm_name(p_sender_name) = any (array(select private.norm_name(u) from unnest(dr.momo_usernames) u))
    order by a.start_date limit 1;
    if later is not null then
      return jsonb_build_object('status', 'before_start',
                                'vehicle_id', (select vehicle_id from public.assignments where id = later));
    end if;
    select array_agg(distinct d.id) into former
    from public.v_drivers d
    where d.current_assignment_id is null and d.owed > 0
      and private.norm_name(p_sender_name) = any (array(select private.norm_name(u) from unnest(d.momo_usernames) u));
    if former is not null then
      return jsonb_build_object('status', 'needs_review', 'reason', 'former_driver',
                                'driver_ids', to_jsonb(former));
    end if;
    return jsonb_build_object('status', 'unmatched');
  end if;

  if cardinality(candidates) > 1 then
    select array_agg(a.id) into candidates
    from public.assignments a join public.drivers dr on dr.id = a.driver_id
    where a.id = any (candidates)
      and right(regexp_replace(dr.phone, '\D', '', 'g'), 3) = right(regexp_replace(coalesce(p_sender_phone, ''), '\D', '', 'g'), 3);
    if candidates is null or cardinality(candidates) <> 1 then
      return jsonb_build_object('status', 'ambiguous');
    end if;
  end if;

  return private.ingest_to(p_member, p_device, candidates[1],
                           p_amount, p_paid_at, p_sender_name, p_sender_phone, p_tx_id);
end $$;

drop function public.ingest_reviewed_payment(uuid, integer, timestamptz, text, text, text, boolean);
drop function private.ingest_to(uuid, uuid, uuid, integer, timestamptz, text, text, text);

-- Stores a MoMo payment for an assignment (p_assignment).
create function private.ingest_to(p_member uuid, p_device uuid, p_assignment uuid, p_amount integer,
                                  p_paid_at timestamptz, p_sender_name text, p_sender_phone text, p_tx_id text)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  a public.assignments;
  v public.vehicles;
  dr public.drivers;
  pid uuid;
  moved boolean := false;
  dup public.payments;
  who text;
begin
  select * into a from public.assignments where id = p_assignment;
  select * into v from public.vehicles where id = a.vehicle_id;
  select * into dr from public.drivers where id = a.driver_id;
  if private.local_date(p_paid_at) < a.start_date then
    return jsonb_build_object('status', 'before_start', 'vehicle_id', v.id);
  end if;

  insert into public.payments (vehicle_id, assignment_id, amount, paid_at, source, sender_name, sender_phone, tx_id,
                               held_by_member_id, recorded_by_member_id)
  values (v.id, a.id, p_amount, p_paid_at, 'momo', p_sender_name, p_sender_phone, btrim(p_tx_id), p_member, p_member)
  on conflict (tx_id) do nothing
  returning id into pid;

  -- Already stored: take it back from a deleted bike.
  if pid is null then
    update public.payments p set vehicle_id = v.id, assignment_id = a.id
    from public.vehicles old
    where p.tx_id = btrim(p_tx_id) and p.deleted_at is null
      and old.id = p.vehicle_id and old.deleted_at is not null
    returning p.id into pid;
    moved := pid is not null;
  end if;

  -- A new MoMo payment that looks like one already typed in by hand without
  -- its FT Id. Each manual payment is flagged once, against the closest one.
  if pid is not null and not moved then
    select p.* into dup from public.payments p
    where p.assignment_id = a.id and p.id <> pid and p.deleted_at is null
      and p.source <> 'momo' and p.tx_id is null and p.amount = p_amount
      and p.paid_at between p_paid_at - interval '12 hours' and p_paid_at + interval '12 hours'
      and not exists (select 1 from public.alerts x where x.dedupe_key = 'duplicate:' || p.id)
    order by abs(extract(epoch from p.paid_at - p_paid_at)), p.created_at
    limit 1;
    if found then
      select name into who from public.members where id = dup.recorded_by_member_id;
      insert into public.alerts (type, vehicle_id, payment_id, title, body, data, push, dedupe_key)
      values ('possible_duplicate', v.id, pid, 'Maybe counted twice',
              v.plate || ' · ' || dr.name || ': MoMo ' || private.rwf(p_amount) || ' RWF at '
                || to_char(p_paid_at at time zone private.tz(), 'HH24:MI') || ' looks like the '
                || case when dup.source = 'cash' then 'cash ' else '' end || 'payment '
                || coalesce(who, 'someone') || ' recorded for '
                || to_char(dup.paid_at at time zone private.tz(), 'Dy DD Mon HH24:MI')
                || '. If it is the same money, remove one.',
              jsonb_build_object('plate', v.plate, 'driver', dr.name, 'amount', p_amount,
                                 'tx_id', btrim(p_tx_id), 'other_payment_id', dup.id,
                                 'other_source', dup.source, 'other_paid_at', dup.paid_at),
              p_paid_at > private.now() - interval '2 days',
              'duplicate:' || dup.id)
      on conflict (dedupe_key) do nothing;
    end if;
  end if;

  update public.devices set last_checked_at = now() where id = p_device;
  return jsonb_build_object('status', case when pid is null then 'duplicate' else 'inserted' end,
                            'moved', moved, 'payment_id', pid, 'vehicle_id', v.id, 'plate', v.plate,
                            'assignment_id', a.id, 'driver_id', dr.id,
                            'possible_duplicate', dup.id);
end $$;
revoke all on function private.ingest_to(uuid, uuid, uuid, integer, timestamptz, text, text, text) from public;

-- Needs review: a person picked the driver (p_driver_id, 0.11.0) or the bike
-- (0.10.0). A driver with no bike that day pays his most recent assignment.
-- Adding the SMS name to the driver is for owners only.
create function public.ingest_reviewed_payment(p_vehicle_id uuid, p_amount integer, p_paid_at timestamptz,
                                               p_sender_name text, p_sender_phone text, p_tx_id text,
                                               p_add_username boolean default false, p_driver_id uuid default null)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := private.current_member_id();
  pd date := private.local_date(p_paid_at);
  a uuid;
  dr public.drivers;
begin
  if me is null then
    return jsonb_build_object('status', 'not_a_member');
  end if;
  if coalesce(p_amount, 0) <= 0 or coalesce(btrim(p_tx_id), '') = '' or p_paid_at is null then
    return jsonb_build_object('status', 'invalid');
  end if;
  if p_add_username and coalesce(btrim(p_sender_name), '') <> '' and not private.is_owner() then
    return jsonb_build_object('status', 'not_owner');
  end if;
  if p_driver_id is not null then
    a := private.driver_assignment_on(p_driver_id, pd);
  elsif exists (select 1 from public.vehicles where id = p_vehicle_id and deleted_at is null) then
    a := private.assignment_on(p_vehicle_id, pd);
  end if;
  if a is null then
    return jsonb_build_object('status', 'unmatched');
  end if;
  select d.* into dr from public.drivers d join public.assignments x on x.driver_id = d.id where x.id = a;
  if p_add_username and coalesce(btrim(p_sender_name), '') <> ''
     and not private.norm_name(p_sender_name) = any (array(select private.norm_name(u) from unnest(dr.momo_usernames) u)) then
    update public.drivers set momo_usernames = momo_usernames || btrim(p_sender_name) where id = dr.id;
    perform private.log_assignment('edited_driver', null, dr.id, a,
      jsonb_build_object('added_momo_name', btrim(p_sender_name), 'from', 'needs_review'));
    perform private.mirror_vehicle(x.vehicle_id) from public.assignments x where x.driver_id = dr.id and not x.vehicle_deleted;
  end if;
  return private.ingest_to(me, auth.uid(), a, p_amount, p_paid_at, nullif(btrim(p_sender_name), ''),
                           p_sender_phone, p_tx_id);
end $$;
revoke execute on function public.ingest_reviewed_payment(uuid, integer, timestamptz, text, text, text, boolean, uuid)
  from public, anon;
grant execute on function public.ingest_reviewed_payment(uuid, integer, timestamptz, text, text, text, boolean, uuid)
  to authenticated;

-- usernames: names of drivers driving a bike now (or starting soon); a 0.10.0
-- Reader uploads only these. review_names (0.11.0 Readers): former drivers
-- who still owe; their SMS go to Needs review.
create or replace function public.reader_sync(p_key text, p_unreadable integer default 0) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  d public.devices;
  current_names jsonb;
begin
  select * into d from public.devices where reader_key_hash = private.key_hash(p_key) and is_reader;
  if not found then
    return jsonb_build_object('ok', false, 'error', 'bad_key');
  end if;
  update public.devices
  set last_checked_at = now(), unreadable_count = greatest(coalesce(p_unreadable, 0), 0)
  where id = d.id;
  update public.alerts set resolved_at = now()
  where type = 'reader_silent' and device_id = d.id and resolved_at is null;
  if d.reader_paused_at is not null then
    return jsonb_build_object('ok', false, 'error', 'reader_paused');
  end if;
  select coalesce(jsonb_agg(distinct u), '[]'::jsonb) into current_names
  from public.assignments a join public.drivers dr on dr.id = a.driver_id, unnest(dr.momo_usernames) u
  where not a.vehicle_deleted and (a.end_date is null or a.end_date >= private.today());
  return jsonb_build_object(
    'ok', true,
    'usernames', current_names,
    'review_names', coalesce(
      (select jsonb_agg(distinct u) from public.v_drivers x, unnest(x.momo_usernames) u
       where x.current_assignment_id is null and x.owed > 0 and not current_names ? u),
      '[]'::jsonb),
    'rates', coalesce(
      (select jsonb_agg(distinct a.amount) from public.assignments a
       where not a.vehicle_deleted and (a.end_date is null or a.end_date >= private.today())),
      '[]'::jsonb));
end $$;

-- ---------------------------------------------------------------------------
-- Alerts and settings
-- ---------------------------------------------------------------------------

create or replace function private.settings_after() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.deadline_time is distinct from old.deadline_time then
    delete from public.alerts a
    using public.dues d
    where a.due_id = d.id
      and a.type in ('unpaid_deadline', 'short_deadline')
      and d.due_date = private.today()
      and private.now() < private.at_local(d.due_date, new.deadline_time);
  end if;

  if new.missed_alert_offset is distinct from old.missed_alert_offset then
    delete from public.alerts a
    using public.dues d
    where a.due_id = d.id
      and a.type = 'missed_day'
      and private.now() < private.day_end(d.due_date) + new.missed_alert_offset;
    perform private.recompute_driver(dr.id) from public.drivers dr;
  end if;

  return null;
end $$;

create or replace function private.tick() returns void
language plpgsql security definer set search_path = '' as $$
declare
  s public.settings;
  t date := private.today();
  n timestamptz := private.now();
  r record;
  period text;
  missed_lines text[] := '{}'::text[];
  missed_plates text[] := '{}'::text[];
  missed_day date;
  rc integer;
begin
  select * into s from public.settings;

  -- 1. Days for today (and any days the tick missed while the project slept).
  for r in
    select distinct a.driver_id from public.assignments a
    where a.is_active and not a.vehicle_deleted and a.start_date <= t
      and coalesce(a.dues_through, a.start_date - 1) < least(t, coalesce(a.end_date, t))
  loop
    perform private.recompute_driver(r.driver_id);
  end loop;

  -- 2. Deadline check (default 20:00) on the due date.
  for r in
    select d.*, v.plate, dr.name as driver_name, dr.phone, a.frequency,
           coalesce((select sum(p.amount) from public.payments p
                     where p.assignment_id = d.assignment_id and p.deleted_at is null
                       and private.local_date(p.paid_at) between d.period_start and d.period_end), 0) as sent
    from public.dues d
    join public.assignments a on a.id = d.assignment_id
    join public.vehicles v on v.id = d.vehicle_id
    join public.drivers dr on dr.id = a.driver_id
    where d.kind = 'due' and d.due_date = t and d.amount_paid < d.amount_due
      and n > private.at_local(t, s.deadline_time)      -- paid exactly at the deadline is on time
      and d.created_at < private.at_local(t, s.deadline_time)
      and a.is_active and not a.vehicle_deleted and v.deleted_at is null
  loop
    period := case r.frequency when 'daily' then 'today' when 'weekly' then 'this week' else 'this month' end;
    insert into public.alerts (type, vehicle_id, due_id, title, body, data, dedupe_key)
    values (
      case when r.amount_paid = 0 then 'unpaid_deadline' else 'short_deadline' end::public.alert_type,
      r.vehicle_id, r.id,
      case when r.amount_paid = 0 then 'Not paid by ' else 'Short by ' end || to_char(s.deadline_time, 'HH24:MI'),
      r.plate || ' · ' || r.driver_name || ': ' || private.rwf(r.amount_paid) || ' of '
        || private.rwf(r.amount_due) || ' RWF ' || period || '.'
        || case when r.sent > r.amount_paid
                then ' The ' || private.rwf(r.sent) || ' sent ' || period || ' went to earlier days first.'
                else '' end,
      jsonb_build_object('plate', r.plate, 'driver', r.driver_name, 'phone', r.phone,
                         'due_date', r.due_date, 'expected', r.amount_due, 'received', r.amount_paid, 'sent', r.sent),
      'deadline:' || r.id)
    on conflict (dedupe_key) do nothing;
  end loop;

  -- 3. Day missed: nothing paid (missed) or part of it (partial). One summary push.
  for r in
    select d.*, v.plate, dr.name as driver_name, dr.phone
    from public.dues d
    join public.assignments a on a.id = d.assignment_id
    join public.vehicles v on v.id = d.vehicle_id
    join public.drivers dr on dr.id = a.driver_id
    where d.kind = 'due' and d.due_date between t - 3 and t and d.amount_paid < d.amount_due
      and n >= private.day_end(d.due_date) + s.missed_alert_offset
      and d.created_at < private.at_local(d.due_date, s.deadline_time)
      and v.deleted_at is null and not a.vehicle_deleted
    order by d.due_date, v.plate
  loop
    insert into public.alerts (type, vehicle_id, due_id, title, body, data, push, dedupe_key)
    values ('missed_day', r.vehicle_id, r.id, case when r.amount_paid = 0 then 'Day missed' else 'Partly paid' end,
            r.plate || ' · ' || r.driver_name || ' paid ' || private.rwf(r.amount_paid) || ' of '
              || private.rwf(r.amount_due) || ' RWF for ' || private.short_date(r.due_date) || '.',
            jsonb_build_object('plate', r.plate, 'driver', r.driver_name, 'phone', r.phone,
                               'due_date', r.due_date, 'expected', r.amount_due, 'received', r.amount_paid),
            false, 'missed:' || r.id)
    on conflict (dedupe_key) do nothing;
    get diagnostics rc = row_count;
    if rc > 0 then
      missed_lines := missed_lines || (r.plate || ' (' || private.rwf(r.amount_paid) || ')');
      missed_plates := missed_plates || r.plate;
      missed_day := r.due_date;
    end if;
  end loop;
  if cardinality(missed_lines) > 0 then
    perform private.send_push(
      cardinality(missed_lines) || case when cardinality(missed_lines) = 1 then ' bike' else ' bikes' end
        || ' didn''t pay in full for ' || private.short_date(missed_day),
      array_to_string(missed_lines, ', '),
      jsonb_build_object('type', 'missed_day'));
    perform private.send_push_to(
      cardinality(missed_plates) || case when cardinality(missed_plates) = 1 then ' bike' else ' bikes' end
        || ' didn''t pay in full for ' || private.day_word(missed_day),
      array_to_string(missed_plates, ', '),
      jsonb_build_object('type', 'missed_day'), null, 'managers');
  end if;

  -- 4. Readers that went quiet, in the daytime only. Resolved by reader_sync().
  if (n at time zone private.tz())::time between time '07:00' and time '21:00' then
    for r in
      select dv.id, dv.last_checked_at, m.name
      from public.devices dv join public.members m on m.id = dv.member_id
      where dv.is_reader and dv.last_checked_at is not null
        and dv.last_checked_at < n - make_interval(hours => s.reader_silence_hours)
    loop
      insert into public.alerts (type, device_id, title, body, data, dedupe_key)
      values ('reader_silent', r.id, 'Reader offline',
              r.name || '''s phone hasn''t checked SMS for ' || s.reader_silence_hours
                || ' hours. Payments to ' || r.name || '''s MoMo may be missing.',
              jsonb_build_object('member', r.name, 'last_checked_at', r.last_checked_at),
              'silent:' || r.id || ':' || r.last_checked_at)
      on conflict (dedupe_key) do nothing;
    end loop;
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- Owner reports: a bike sums every driver it had
-- ---------------------------------------------------------------------------

drop function private.arrears_at_time(uuid, timestamptz);
-- Arrears of a bike (every driver), or of one assignment, as they were at p_at.
create function private.arrears_at_time(p_vehicle uuid, p_at timestamptz, p_assignment uuid default null)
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
      and (p_assignment is null or l.assignment_id = p_assignment)
  ) x
  where owed > 0
$$;
revoke all on function private.arrears_at_time(uuid, timestamptz, uuid) from public;

-- One row per assignment that owes something or is current: former drivers'
-- debts stay with them and their bike, apart from the current driver.
create or replace function public.owner_arrears(p_since date default null) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  since timestamptz := private.at_local(coalesce(p_since, private.today() - 30), time '00:00');
  result jsonb := '[]'::jsonb;
  x record;
  ar record;
begin
  if not private.is_member() then
    return null;
  end if;
  for x in
    select a.id, a.vehicle_id, v.plate, dr.id as driver_id, dr.name, dr.phone, a.is_active, a.end_date, a.start_date,
           a.end_date is not null and a.end_date < private.today() as ended
    from public.assignments a join public.vehicles v on v.id = a.vehicle_id join public.drivers dr on dr.id = a.driver_id
    where not a.vehicle_deleted and v.deleted_at is null
    order by v.plate, a.start_date desc
  loop
    select * into ar from private.arrears_at_time(x.vehicle_id, private.now(), x.id);
    continue when x.ended and ar.amount = 0;
    result := result || jsonb_build_array(jsonb_build_object(
      'vehicle_id', x.vehicle_id, 'plate', x.plate, 'driver_name', x.name, 'phone', x.phone,
      'is_active', x.is_active and not x.ended,
      'assignment_id', x.id, 'driver_id', x.driver_id, 'ended', x.ended, 'end_date', x.end_date,
      'owed', ar.amount, 'days_owed', ar.days, 'oldest_day', ar.oldest,
      'oldest_age_days', case when ar.oldest is not null then private.today() - ar.oldest end,
      'paid_back', coalesce((select sum(a.amount) from public.allocations a
                             join public.dues du on du.id = a.due_id
                             join public.payments p on p.id = a.payment_id
                             join public.day_ledger l on l.assignment_id = du.assignment_id and l.day = du.due_date
                             where du.assignment_id = x.id and du.kind = 'due'
                               and p.paid_at >= l.arrears_at and p.paid_at >= since), 0),
      'days_cleared', (select count(*) from public.v_day_ledger l
                       where l.assignment_id = x.id and l.arrears_cleared_at >= since)));
  end loop;
  return result;
end $$;

create or replace function public.owner_report(p_from date, p_to date, p_grain text default 'week') returns jsonb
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
  for v in
    select x.id, x.plate, coalesce(dr.name, x.driver_name) as driver_name, ca.is_active is true as is_active
    from public.vehicles x
    left join public.assignments ca on ca.id = private.current_assignment(x.id)
    left join public.drivers dr on dr.id = ca.driver_id
    where x.deleted_at is null
      and exists (select 1 from public.assignments a where a.vehicle_id = x.id and a.start_date <= p_to)
    order by ca.is_active is true desc, x.plate
  loop
    for b in select g::date from generate_series(date_trunc(p_grain, p_from::timestamp), p_to::timestamp, step) g loop
      bs := greatest(b, p_from);
      be := least((b + step)::date - 1, p_to);
      ee := least(be, private.today());
      t0 := private.at_local(bs, time '00:00');
      t1 := least(private.at_local(be + 1, time '00:00'), private.now());
      select * into ar from private.arrears_at_time(v.id, t1);

      streak := 0;
      for o in select outcome from public.v_day_ledger
               where vehicle_id = v.id and day <= ee
                 and outcome not in ('rest', 'excused', 'written_off', 'open', 'partial_open')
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
        'expected', coalesce(sum(l.amount_due + coalesce(l.written_off_amount, 0)) filter (where l.kind = 'due'), 0),
        'forgiven_days', count(*) filter (where l.kind = 'excused' and l.excuse_kind = 'forgiven'),
        'postponed_days', count(*) filter (where l.kind = 'excused' and l.excuse_kind = 'postponed'),
        'forgiven_amount', coalesce(sum(l.excused_amount) filter (where l.kind = 'excused' and l.excuse_kind = 'forgiven'), 0),
        'written_off_days', count(*) filter (where l.written_off_amount is not null),
        'written_off_amount', coalesce(sum(l.written_off_amount), 0),
        'drivers', coalesce((select jsonb_agg(distinct dr.name) from public.assignments a
                             join public.drivers dr on dr.id = a.driver_id
                             where a.vehicle_id = v.id and a.start_date <= ee
                               and (a.end_date is null or a.end_date >= bs)), '[]'::jsonb)
      ) into r
      from public.v_day_ledger l
      where l.vehicle_id = v.id and l.day between bs and ee;

      r := r || jsonb_build_object(
        -- Money that reached this bike's days (any driver, any time it was sent) plus credit left on it.
        'collected', coalesce((select sum(x.amount) from public.v_payment_parts x
                               where x.vehicle_id = v.id and private.local_date(x.paid_at) between bs and ee), 0),
        'arrears_added_days', (select count(*) from public.v_day_ledger l
                               where l.vehicle_id = v.id and l.became_arrears_at >= t0 and l.became_arrears_at < t1),
        'arrears_added_amount', coalesce((select sum(l.arrears_amount) from public.v_day_ledger l
                               where l.vehicle_id = v.id and l.became_arrears_at >= t0 and l.became_arrears_at < t1), 0),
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

-- ---------------------------------------------------------------------------
-- Managers: names, dates and day counts; never amounts
-- ---------------------------------------------------------------------------

create or replace function public.manager_bikes() returns jsonb
language sql stable security definer set search_path = '' as $$
  select case when private.is_team() then coalesce(jsonb_agg(jsonb_build_object(
    'id', v.id, 'plate', v.plate,
    'driver_name', coalesce(dr.name, ''), 'phone', coalesce(dr.phone, ''), 'driver_id', dr.id,
    'frequency', coalesce(ca.frequency, v.frequency), 'rest_weekdays', coalesce(ca.rest_weekdays, '{}'),
    'start_date', coalesce(ca.start_date, v.start_date),
    'is_active', coalesce(ca.is_active, false),
    'today', (select jsonb_build_object('due_date', d.due_date, 'status', d.status,
                                        'excuse_reason', d.excuse_reason, 'excuse_kind', d.excuse_kind,
                                        'paid_later_at', case when d.status = 'missed' then d.arrears_cleared_at end)
              from public.v_dues d
              where d.assignment_id = ca.id and d.period_start <= private.today() and d.period_end >= private.today()
              order by d.due_date limit 1),
    -- The current driver's earlier days not fully paid, oldest first.
    'owed', coalesce((select jsonb_agg(jsonb_build_object('date', d.due_date, 'status', d.status) order by d.due_date)
                      from public.v_dues d
                      where d.assignment_id = ca.id and d.kind = 'due' and d.due_date < private.today()
                        and d.amount_paid < d.amount_due), '[]'::jsonb),
    'last7', coalesce((select jsonb_agg(jsonb_build_object('date', d.due_date, 'status', d.status,
                                                           'paid_later_at', case when d.status = 'missed' then d.arrears_cleared_at end)
                                        order by d.due_date)
                       from public.v_dues d
                       where d.vehicle_id = v.id and d.due_date between private.today() - 6 and private.today()), '[]'::jsonb),
    -- Everyone who drove this bike, newest first, and how many days each still owes.
    'drivers', coalesce((select jsonb_agg(jsonb_build_object(
                           'driver_id', x.driver_id, 'name', xd.name, 'start_date', x.start_date, 'end_date', x.end_date,
                           'days_owed', (private.assignment_owed(x.id)).days) order by x.start_date desc)
                         from public.assignments x join public.drivers xd on xd.id = x.driver_id
                         where x.vehicle_id = v.id and not x.vehicle_deleted), '[]'::jsonb)
  ) order by coalesce(ca.is_active, false) desc, v.plate), '[]'::jsonb) end
  from public.vehicles v
  left join public.assignments ca on ca.id = private.current_assignment(v.id)
  left join public.drivers dr on dr.id = ca.driver_id
  where v.deleted_at is null
$$;

-- Drivers with no bike now, the bike they last drove, and how many days they still owe.
create function public.manager_former_drivers() returns jsonb
language sql stable security definer set search_path = '' as $$
  select case when private.is_team() then coalesce(jsonb_agg(jsonb_build_object(
    'driver_id', d.id, 'name', d.name, 'phone', d.phone,
    'last_plate', d.last_plate, 'last_end_date', d.last_end_date, 'days_owed', d.days_owed_on_ended)
    order by d.last_end_date desc nulls last, d.name), '[]'::jsonb) end
  from public.v_drivers d
  where d.current_assignment_id is null
$$;
revoke execute on function public.manager_former_drivers() from public, anon;
grant execute on function public.manager_former_drivers() to authenticated;

create or replace function public.manager_calendar(p_vehicle_id uuid, p_from date, p_to date) returns jsonb
language sql stable security definer set search_path = '' as $$
  select case when private.is_team() then coalesce(jsonb_agg(jsonb_build_object(
    'date', d.due_date, 'kind', d.kind, 'status', d.status,
    'excuse_reason', d.excuse_reason, 'excuse_kind', d.excuse_kind,
    'paid_later_at', case when d.status = 'missed' then d.arrears_cleared_at end,
    'driver_id', d.driver_id, 'driver_name', dr.name) order by d.due_date), '[]'::jsonb) end
  from public.v_dues d join public.drivers dr on dr.id = d.driver_id
  where d.vehicle_id = p_vehicle_id and d.due_date between p_from and p_to
$$;

create or replace function public.manager_payment_times(p_vehicle_id uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select case when private.is_team() then coalesce(jsonb_agg(x.paid_at order by x.paid_at desc), '[]'::jsonb) end
  from (select p.paid_at from public.payments p
        where p.assignment_id = private.current_assignment(p_vehicle_id) and p.deleted_at is null
        order by p.paid_at desc limit 60) x
$$;

create or replace function public.manager_alerts() returns jsonb
language sql stable security definer set search_path = '' as $$
  select case when private.is_team() then coalesce(jsonb_agg(jsonb_build_object(
    'id', a.id, 'type', a.type, 'vehicle_id', a.vehicle_id, 'created_at', a.created_at,
    'resolved_at', a.resolved_at, 'due_date', d.due_date,
    'title', a.title,
    'body', v.plate || ' · ' || dr.name || case
              when a.type = 'unpaid_deadline' then ' didn''t pay for ' || private.day_word(d.due_date) || '.'
              when a.type = 'short_deadline' then ' paid only part of ' || private.day_word(d.due_date) || '.'
              when a.title = 'Partly paid' then ' paid only part of ' || private.day_word(d.due_date) || '.'
              else ' didn''t pay for ' || private.day_word(d.due_date) || '.' end
  ) order by a.created_at desc), '[]'::jsonb) end
  from (select * from public.alerts
        where type in ('unpaid_deadline', 'short_deadline', 'missed_day')
        order by created_at desc limit 100) a
  join public.vehicles v on v.id = a.vehicle_id
  join public.dues d on d.id = a.due_id
  join public.assignments x on x.id = d.assignment_id
  join public.drivers dr on dr.id = x.driver_id
$$;

create or replace function public.manager_report(p_from date, p_to date) returns jsonb
language sql stable security definer set search_path = '' as $$
  with days as (
    select d.vehicle_id, d.due_date, d.status, d.amount_due + coalesce(d.written_off_amount, 0) as amount_due
    from public.v_dues d
    where d.kind = 'due' and d.due_date between p_from and least(p_to, private.today())
  ), money as (
    select x.vehicle_id, private.local_date(x.paid_at) as day, x.amount
    from public.v_payment_parts x
    where private.local_date(x.paid_at) between p_from and least(p_to, private.today())
  ), per_bike as (
    select v.id, v.plate, coalesce(dr.name, v.driver_name) as driver_name, ca.is_active is true as is_active,
      (select count(*) from days where days.vehicle_id = v.id) as n,
      (select count(*) from days where days.vehicle_id = v.id and status = 'on_time') as on_time,
      (select count(*) from days where days.vehicle_id = v.id and status = 'late') as late,
      (select count(*) from days where days.vehicle_id = v.id and status = 'partial') as partial,
      (select count(*) from days where days.vehicle_id = v.id and status = 'missed') as missed,
      (select sum(amount_due) from days where days.vehicle_id = v.id) as expected,
      (select sum(amount) from money where money.vehicle_id = v.id) as collected
    from public.vehicles v
    left join public.assignments ca on ca.id = private.current_assignment(v.id)
    left join public.drivers dr on dr.id = ca.driver_id
    where v.deleted_at is null
      and exists (select 1 from public.assignments a where a.vehicle_id = v.id and a.start_date <= p_to)
  )
  select case when private.is_team() then coalesce(jsonb_agg(jsonb_build_object(
    'vehicle_id', b.id, 'plate', b.plate, 'driver_name', b.driver_name, 'is_active', b.is_active,
    'on_time_pct', case when b.n > 0 then round(100.0 * b.on_time / b.n)::int end,
    'late_pct', case when b.n > 0 then round(100.0 * b.late / b.n)::int end,
    'partial_pct', case when b.n > 0 then round(100.0 * b.partial / b.n)::int end,
    'missed_pct', case when b.n > 0 then round(100.0 * b.missed / b.n)::int end,
    'collection_pct', case when coalesce(b.expected, 0) > 0
                           then round(100.0 * coalesce(b.collected, 0) / b.expected)::int end,
    'weekly', coalesce((
      select jsonb_agg(jsonb_build_object('week', w.week, 'collection_pct',
               case when w.expected > 0 then round(100.0 * coalesce((
                 select sum(m.amount) from money m
                 where m.vehicle_id = b.id and date_trunc('week', m.day)::date = w.week), 0) / w.expected)::int end)
             order by w.week)
      from (select date_trunc('week', dd.due_date)::date as week, sum(dd.amount_due) as expected
            from days dd where dd.vehicle_id = b.id
            group by 1) w), '[]'::jsonb)
  ) order by b.is_active desc, b.plate), '[]'::jsonb) end
  from per_bike b
$$;

-- ---------------------------------------------------------------------------
-- Who may call what
-- ---------------------------------------------------------------------------

revoke all on function private.assignment_on(uuid, date), private.driver_assignment_on(uuid, date),
  private.current_assignment(uuid), private.assignment_credit(uuid), private.assignment_owed(uuid),
  private.log_assignment(text, uuid, uuid, uuid, jsonb), private.clean_usernames(text[]) from public;
-- The views (security invoker) call these for owners and members.
grant execute on function private.current_assignment(uuid), private.assignment_credit(uuid),
  private.assignment_owed(uuid) to authenticated;

revoke execute on function public.driver_matches(text, text[], text), public.change_driver(uuid, date, uuid, text, text, text[], integer, text, date, smallint[], boolean),
  public.end_assignment(uuid, date), public.update_driver(uuid, text, text, text[]),
  public.write_off_days(uuid, date[], text), public.undo_write_off(uuid),
  public.add_vehicle(text, date, integer, text, date, smallint[], boolean, uuid, text, text, text[])
  from public, anon;
grant execute on function public.driver_matches(text, text[], text), public.change_driver(uuid, date, uuid, text, text, text[], integer, text, date, smallint[], boolean),
  public.end_assignment(uuid, date), public.update_driver(uuid, text, text, text[]),
  public.write_off_days(uuid, date[], text), public.undo_write_off(uuid),
  public.add_vehicle(text, date, integer, text, date, smallint[], boolean, uuid, text, text, text[])
  to authenticated;

-- ---------------------------------------------------------------------------
-- Rebuild every day and allocation with the new engine (same results: until
-- a driver changes, each bike has one assignment).
-- ---------------------------------------------------------------------------

select private.recompute_driver(id) from public.drivers;

notify pgrst, 'reload schema';
