-- Owner payment reports (20261204000000). One bike at 6,000 a day from Mon 2
-- Nov 2026, Sunday rest, deadline 20:00, Day missed at 14:00 the next day:
--   Mon 2  6,000 at 18:00                      on time
--   Tue 3  6,000 at 21:00                      late
--   Wed 4  3,000 at 18:00, the rest on Mon 9   partial (became arrears Thu 14:00, owing 3,000)
--   Thu 5  nothing until Mon 9                 missed  (became arrears Fri 14:00, owing 6,000)
--   Fri 6  6,000 at 15:00 (after Thu's 14:00)  on time
--   Sat 7  excused, forgiven (sick)
--   Sun 8  rest
--   Mon 9  15,000 at 18:00: Mon 9, then Thu 5, then Wed 4 (newest missed first)
--   Tue 10 nothing yet (now: Tue 10 15:00, still open)
-- Run with: npx supabase@3.0.0 test db
begin;
create extension if not exists pgtap with schema extensions;
select * from no_plan();

truncate public.alerts, public.allocations, public.payments, public.dues, public.deposits, public.excused_days,
  public.day_ledger, public.team_requests, public.team_log, public.devices, public.vehicles, public.members,
  private.team, private.join_attempts cascade;
update public.settings set missed_alert_offset = '14 hours', deadline_time = '20:00';

create function pg_temp.pay(amt int, at timestamptz) returns void language sql as $$
  insert into public.payments (vehicle_id, amount, paid_at, source)
  values ('b2000000-0000-0000-0000-000000000001', amt, at, 'cash') $$;
create function pg_temp.week(n int, key text) returns text language sql as $$
  select (public.owner_report('2026-11-02', '2026-11-15', 'week') -> n) ->> key $$;
create function pg_temp.day(d date) returns public.v_day_ledger language sql as $$
  select * from public.v_day_ledger where vehicle_id = 'b2000000-0000-0000-0000-000000000001' and day = d $$;

-- An owner is signed in (the reports are for owners and members).
select private.set_team_code('test-team-code');
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000d1'), ('00000000-0000-0000-0000-0000000000d2');
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000d1","role":"authenticated"}', true);
select public.join_team('test-team-code', 'Aline');
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000d2","role":"authenticated"}', true);
select public.join_team('test-team-code', 'Grace');              -- stays a manager
select set_config('request.jwt.claims', '', true);
update public.members set role = 'owner' where name = 'Aline';

set local app.now = '2026-11-02 08:00+02';
insert into public.vehicles (id, driver_name, plate, amount, start_date, rest_weekdays)
values ('b2000000-0000-0000-0000-000000000001', 'Eric', 'RT 1', 6000, '2026-11-02', '{7}');
insert into public.excused_days (vehicle_id, day, kind, reason) values ('b2000000-0000-0000-0000-000000000001', '2026-11-07', 'forgiven', 'sick');
select private.tick();
set local app.now = '2026-11-02 18:00+02'; select pg_temp.pay(6000, '2026-11-02 18:00+02');
set local app.now = '2026-11-03 21:00+02'; select pg_temp.pay(6000, '2026-11-03 21:00+02');
set local app.now = '2026-11-04 18:00+02'; select pg_temp.pay(3000, '2026-11-04 18:00+02');
set local app.now = '2026-11-06 15:00+02'; select pg_temp.pay(6000, '2026-11-06 15:00+02');  -- after Thu's 14:00, so it pays Fri
set local app.now = '2026-11-09 18:00+02'; select pg_temp.pay(15000, '2026-11-09 18:00+02');
set local app.now = '2026-11-10 15:00+02';
select private.tick();
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000d1","role":"authenticated"}', true);

-- ------------------------------------------------------------ the ledger
select is((select count(*)::int from public.day_ledger), 9, 'one ledger row per day, Mon 2 to Tue 10');
select is((select array_agg(outcome order by day) from public.v_day_ledger),
  array['on_time', 'late', 'partial', 'missed', 'on_time', 'excused', 'rest', 'on_time', 'open'],
  'outcomes follow the Settings-based rule');
select is(array[(pg_temp.day('2026-11-05')).amount_due, (pg_temp.day('2026-11-05')).paid_by_cutoff,
                (pg_temp.day('2026-11-05')).arrears_amount],
  array[6000, 0, 6000], 'Thu: owed 6,000, nothing by Day missed at, 6,000 became arrears');
select is(array[(pg_temp.day('2026-11-05')).became_arrears_at, (pg_temp.day('2026-11-05')).arrears_cleared_at],
  array['2026-11-06 14:00+02'::timestamptz, '2026-11-09 18:00+02'::timestamptz], 'Thu: became arrears Fri 14:00, cleared Mon 18:00');
select is((pg_temp.day('2026-11-04')).arrears_amount, 3000, 'Wed: 3,000 became arrears (the part not paid by Day missed at)');
select is(array[(pg_temp.day('2026-11-07')).excuse_kind, (pg_temp.day('2026-11-07')).excused_amount::text],
  array['forgiven', '6000'], 'Sat: excused, forgiven, 6,000 not charged');
select is((pg_temp.day('2026-11-02')).became_arrears_at, null, 'Mon 2: paid on time, never arrears');

-- The ledger follows recompute_vehicle: undoing the excuse makes Sat owe again.
update public.excused_days set undone_at = now() where day = '2026-11-07';
select private.recompute_vehicle('b2000000-0000-0000-0000-000000000001');
select is((pg_temp.day('2026-11-07')).kind, 'due', 'after a recompute the ledger shows Sat owing again');
update public.excused_days set undone_at = null where day = '2026-11-07';
select private.recompute_vehicle('b2000000-0000-0000-0000-000000000001');
select is((pg_temp.day('2026-11-07')).kind, 'excused', '... and excused again');

-- ----------------------------------------------------- week 1 (Mon 2 - Sun 8)
select is(pg_temp.week(0, 'days_due'), '5', 'week 1: 5 days due (Sat excused and Sun rest don''t count)');
select is(array[pg_temp.week(0, 'on_time'), pg_temp.week(0, 'late'), pg_temp.week(0, 'partial'), pg_temp.week(0, 'missed')],
  array['2', '1', '1', '1'], 'week 1: 2 on time, 1 late, 1 partial, 1 missed');
select is(pg_temp.week(0, 'on_time_pct'), '40', 'week 1: on-time rate 2 of 5 (the excused day doesn''t count against it)');
select is(array[pg_temp.week(0, 'arrears_added_days'), pg_temp.week(0, 'arrears_added_amount')], array['2', '9000'],
  'week 1: arrears added, 2 days, 9,000 (Wed 3,000 + Thu 6,000)');
select is(array[pg_temp.week(0, 'arrears_paid_days'), pg_temp.week(0, 'arrears_paid_amount')], array['0', '0'],
  'week 1: no arrears paid off yet');
select is(array[pg_temp.week(0, 'arrears_end_amount'), pg_temp.week(0, 'arrears_end_days'),
                pg_temp.week(0, 'arrears_oldest_day'), pg_temp.week(0, 'arrears_oldest_age_days')],
  array['9000', '2', '2026-11-04', '5'], 'week 1 ends owing 9,000 over 2 days, the oldest (Wed 4) 5 days old');
select is(array[pg_temp.week(0, 'collected'), pg_temp.week(0, 'expected'), pg_temp.week(0, 'collection_pct'), pg_temp.week(0, 'received')],
  array['30000', '30000', '100', '21000'], 'week 1: every day is paid now (Wed 4, Thu 5 by Mon 9''s money): 100%; 21,000 was sent that week');
select is(pg_temp.week(0, 'on_time_streak'), '1', 'week 1 ends on an on-time streak of 1 (Fri; Thu was missed)');
select is(array[pg_temp.week(0, 'forgiven_days'), pg_temp.week(0, 'postponed_days'), pg_temp.week(0, 'forgiven_amount')],
  array['1', '0', '6000'], 'week 1: 1 forgiven day (6,000), no postponed day');

-- --------------------------------------------------- week 2 (Mon 9 - now)
select is(array[pg_temp.week(1, 'days_due'), pg_temp.week(1, 'on_time'), pg_temp.week(1, 'still_open')], array['2', '1', '1'],
  'week 2 so far: 2 days due, Mon on time, Tue still open');
select is(pg_temp.week(1, 'on_time_pct'), '100', 'week 2: a day still open doesn''t count yet');
select is(array[pg_temp.week(1, 'arrears_paid_days'), pg_temp.week(1, 'arrears_paid_amount')], array['2', '9000'],
  'week 2: arrears paid off, 2 days, 9,000');
select is(pg_temp.week(1, 'avg_days_to_clear'), '3.7', 'week 2: arrears took 3.7 days on average to clear ((100 h + 76 h) / 2)');
select is(array[pg_temp.week(1, 'arrears_end_amount'), pg_temp.week(1, 'arrears_oldest_day')], array['0', null],
  'week 2 owes no arrears now');
select is(array[pg_temp.week(1, 'collected'), pg_temp.week(1, 'collection_pct'), pg_temp.week(1, 'received')], array['6000', '50', '15000'],
  'week 2: only Mon 9 of its two days is paid, 50%: the 9,000 for last week''s days doesn''t count');
select is(pg_temp.week(1, 'on_time_streak'), '2', 'the streak skips the excused Sat and the Sun rest day: Fri + Mon');

-- ------------------------------------------------------------------ month
select is(((public.owner_report('2026-11-01', '2026-11-30', 'month') -> 0) ->> 'on_time_pct'), '50',
  'November so far: 3 of 6 settled days on time');
select is(jsonb_array_length(public.owner_report('2026-11-01', '2026-11-30', 'month')), 1, 'one row per bike and month');

-- ---------------------------------------------------------------- arrears
select is((public.owner_arrears('2026-11-01') -> 0) - 'vehicle_id' - 'phone' - 'is_active' - 'plate' - 'driver_name'
           - 'assignment_id' - 'driver_id' - 'ended' - 'end_date',
  '{"owed": 0, "days_owed": 0, "oldest_day": null, "oldest_age_days": null, "paid_back": 9000, "days_cleared": 2}'::jsonb,
  'arrears report: nothing owed now; 9,000 paid back, 2 days cleared since 1 Nov');
set local app.now = '2026-11-11 15:00+02';
select is(((public.owner_arrears('2026-11-01') -> 0) ->> 'owed'), '6000', 'after Tue''s Day missed time it owes Tue''s 6,000');

-- ------------------------------------------------- managers get no money
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000d2","role":"authenticated"}', true);
select is(public.owner_report('2026-11-02', '2026-11-15', 'week'), null, 'a manager gets no owner report');
select is(public.owner_arrears(), null, 'nor the arrears report');
set local role authenticated;
select is((select count(*)::int from public.day_ledger), 0, 'nor any ledger row');
select is((select count(*)::int from public.v_day_ledger), 0, 'nor the ledger view');
reset role;

-- The manager's calendar shows "missed, paid later" by time, never by amount.
create function pg_temp.mcal(d date) returns jsonb language sql as $$
  select x from jsonb_array_elements(public.manager_calendar('b2000000-0000-0000-0000-000000000001', '2026-11-02', '2026-11-10')) x
  where x ->> 'date' = d::text $$;
select is(((pg_temp.mcal('2026-11-05')) ->> 'paid_later_at')::timestamptz, '2026-11-09 18:00+02'::timestamptz,
  'manager calendar: Thu missed, paid later on Mon 18:00');
select is((pg_temp.mcal('2026-11-04')) ->> 'paid_later_at', null, '... Wed was partial, not missed: no paid-later time');
select is((pg_temp.mcal('2026-11-02')) ->> 'paid_later_at', null, '... an on-time day has none');
select ok(public.manager_calendar('b2000000-0000-0000-0000-000000000001', '2026-11-02', '2026-11-10')::text !~ '(6000|3000|9000|15000|amount)',
  '... and still no amounts');
select is((select count(*)::int from jsonb_array_elements(public.manager_bikes() -> 0 -> 'last7') x where x ->> 'paid_later_at' is not null), 1,
  'the manager''s 7-day strip marks Thu as paid later');

select * from finish();
rollback;
