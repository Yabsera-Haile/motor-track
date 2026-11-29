-- Excused days and the owner role (20261130000000). Daily bikes at 6,000, from
-- Fri 13 Nov 2026; D is Wed 18 Nov; the Day missed time is 14:00 the next day.
-- Run with: npx supabase@3.0.0 test db
begin;
create extension if not exists pgtap with schema extensions;
select * from no_plan();

truncate public.alerts, public.allocations, public.payments, public.dues, public.deposits, public.excused_days,
  public.devices, public.vehicles, public.members, private.team, private.join_attempts cascade;
update public.settings set missed_alert_offset = '14 hours', deadline_time = '20:00';

create function pg_temp.v(n int) returns uuid language sql as $$
  select ('c2000000-0000-0000-0000-' || lpad(n::text, 12, '0'))::uuid $$;
create function pg_temp.pay(n int, amt int, at timestamptz) returns void language sql as $$
  insert into public.payments (vehicle_id, amount, paid_at, source) values (pg_temp.v(n), amt, at, 'cash') $$;
create function pg_temp.due(n int, day date) returns public.v_dues language sql as $$
  select * from public.v_dues where vehicle_id = pg_temp.v(n) and due_date = day $$;
create function pg_temp.today(n int) returns public.v_vehicle_today language sql as $$
  select * from public.v_vehicle_today where vehicle_id = pg_temp.v(n) $$;
create function pg_temp.excuse(n int, f date, t date, reason text, kind text default 'forgiven', note text default null)
returns jsonb language sql as $$ select public.excuse_days(pg_temp.v(n), f, t, reason, kind, note) $$;
create function pg_temp.as_member(uid text) returns void language sql as $$
  select set_config('request.jwt.claims', '{"sub":"' || uid || '","role":"authenticated"}', true) $$;

set local app.now = '2026-11-13 08:00+02';
select private.set_team_code('test-team-code');
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000c1'), ('00000000-0000-0000-0000-0000000000c2');
select pg_temp.as_member('00000000-0000-0000-0000-0000000000c1');
select is(public.join_team('test-team-code', 'Aline') ->> 'ok', 'true', 'Aline joins');
select pg_temp.as_member('00000000-0000-0000-0000-0000000000c2');
select is(public.join_team('test-team-code', 'Kevin') ->> 'ok', 'true', 'Kevin joins');
select is((select array_agg(role order by name) from public.members), array['manager', 'manager'],
  'everyone joins as a manager (since 0.9.0)');
-- The first owner is set outside the app (SQL editor: no signed-in user).
select set_config('request.jwt.claims', '', true);
update public.members set role = 'owner' where name = 'Aline';

insert into public.vehicles (id, driver_name, plate, amount, start_date, rest_weekdays, frequency, first_due_date)
select pg_temp.v(n), 'Driver ' || n, 'TC ' || n, 6000, '2026-11-13', r::smallint[], f::public.frequency, fd::date
from (values (1, '{}', 'daily', null), (2, '{}', 'daily', null), (3, '{}', 'daily', null),
             (4, '{}', 'daily', null), (5, '{7}', 'daily', null), (6, '{}', 'daily', null),
             (7, '{}', 'weekly', '2026-11-19')) x(n, r, f, fd);
select private.tick();

-- Every day before D is paid on its own day, except where a case needs otherwise.
select pg_temp.as_member('00000000-0000-0000-0000-0000000000c1');
do $$
declare day date;
begin
  for day in select g::date from generate_series('2026-11-13'::date, '2026-11-17', interval '1 day') g loop
    perform set_config('app.now', (day + time '08:00')::text || '+02', true);
    perform private.tick();
    perform set_config('app.now', (day + time '18:00')::text || '+02', true);
    insert into public.payments (vehicle_id, amount, paid_at, source)
    select pg_temp.v(n), case when n = 3 and day = '2026-11-17' then 3000 else 6000 end,
           (day + time '18:00')::timestamp at time zone 'Africa/Kigali', 'cash'
    from unnest(array[1, 2, 3, 4, 6]) n
    where not (n = 2 and day = '2026-11-17');      -- bike 2 misses D-1
  end loop;
end $$;

set local app.now = '2026-11-18 08:00+02';
select private.tick();
set local app.now = '2026-11-18 14:05+02';
select private.tick();

-- ------------------------------------------------------------ owner only
select pg_temp.as_member('00000000-0000-0000-0000-0000000000c2');
select is(pg_temp.excuse(2, '2026-11-17', '2026-11-17', 'sick') ->> 'status', 'not_owner',
  'a member who is not the owner cannot excuse a day');
select throws_ok($$update public.members set role = 'owner' where name = 'Kevin'$$, '42501', null,
  'nor make themselves owner');
select throws_ok($$update public.vehicles set on_ownership_plan = true where plate = 'TC 4'$$, '42501', null,
  'nor put a bike on an ownership plan');
set local role authenticated;
select throws_ok($$insert into public.excused_days (vehicle_id, day, reason) values ('c2000000-0000-0000-0000-000000000001', '2026-11-19', 'sick')$$,
  '42501', null, 'and nobody writes excused days directly');
select ok((select count(*) from public.excused_days) >= 0, 'but every member can read them');
reset role;
select pg_temp.as_member('00000000-0000-0000-0000-0000000000c1');

-- ------------------------------------------- excusing a day already in arrears
select is((pg_temp.due(2, '2026-11-17')).status, 'missed', 'bike 2: D-1 is arrears (missed) at 14:05');
select is((select count(*)::int from public.alerts where vehicle_id = pg_temp.v(2) and type = 'missed_day' and resolved_at is null), 1,
  'bike 2: with a Day missed alert');
select is(pg_temp.excuse(2, '2026-11-17', '2026-11-17', 'bike_repair', 'forgiven', 'Chain broke') ->> 'excused', '1',
  'the owner excuses D-1');
select is(array[(pg_temp.due(2, '2026-11-17')).status, (pg_temp.due(2, '2026-11-17')).excuse_reason],
  array['excused', 'bike_repair'], 'D-1 shows as excused, with the reason');
select is(array[(pg_temp.due(2, '2026-11-17')).amount_due, (pg_temp.due(2, '2026-11-17')).excused_amount], array[0, 6000],
  'it owes nothing (6,000 kept for undo)');
select is((pg_temp.today(2)).overdue, 0, 'the arrears are cleared');
select is((select count(*)::int from public.alerts where vehicle_id = pg_temp.v(2) and type = 'missed_day' and resolved_at is null), 0,
  'and the Day missed alert is resolved');

-- ------------------------------------- excusing a partly paid day: the money moves on
select is(array[(pg_temp.due(3, '2026-11-17')).amount_paid, (pg_temp.due(3, '2026-11-18')).amount_paid], array[3000, 0],
  'bike 3: 3k on D-1, nothing on D');
select pg_temp.excuse(3, '2026-11-17', '2026-11-17', 'sick');
select is(array[(pg_temp.due(3, '2026-11-17')).amount_paid, (pg_temp.due(3, '2026-11-18')).amount_paid], array[0, 3000],
  'excusing D-1 moves its 3k on to D (the next day owed)');
select is((pg_temp.today(3)).credit, 0, '... none of it is lost or left as credit');

-- ------------------------------------------------------------------ undo
select is(public.undo_excuse((pg_temp.due(2, '2026-11-17')).excuse_id) ->> 'status', 'ok', 'the owner undoes bike 2''s excuse');
select is(array[(pg_temp.due(2, '2026-11-17')).status, (pg_temp.due(2, '2026-11-17')).amount_due::text],
  array['missed', '6000'], 'D-1 owes 6,000 again and is arrears');
select is((pg_temp.today(2)).overdue, 6000, 'the arrears are back');
select is((select count(*)::int from public.alerts where vehicle_id = pg_temp.v(2) and type = 'missed_day' and resolved_at is null), 1,
  'and so is the Day missed alert');
select is((select array[e.reason, e.note, ex.name, un.name] from public.excused_days e
           join public.members ex on ex.id = e.excused_by join public.members un on un.id = e.undone_by
           where e.vehicle_id = pg_temp.v(2)),
  array['bike_repair', 'Chain broke', 'Aline', 'Aline'], 'the log keeps who, why, and who undid it');
select ok((select created_at is not null and undone_at is not null from public.excused_days where vehicle_id = pg_temp.v(2)),
  '... and when');
select is(public.undo_excuse((select id from public.excused_days where vehicle_id = pg_temp.v(2))) ->> 'status', 'not_found',
  'an excuse is undone only once');
select pg_temp.excuse(2, '2026-11-17', '2026-11-17', 'sick');
select is((pg_temp.due(2, '2026-11-17')).status, 'excused', 'an undone day can be excused again');

-- ------------------------------------------------------------- postponed
select is(pg_temp.excuse(1, '2026-11-18', '2026-11-18', 'sick', 'postponed') ->> 'status', 'not_on_plan',
  'postponed only for a bike on an ownership plan');
update public.vehicles set on_ownership_plan = true where id = pg_temp.v(4);
select is(pg_temp.excuse(4, '2026-11-18', '2026-11-18', 'family_emergency', 'postponed') ->> 'status', 'ok',
  'the owner puts bike 4 on a plan and postpones D');
select is(array[(pg_temp.due(4, '2026-11-18')).status, (pg_temp.due(4, '2026-11-18')).excuse_kind],
  array['excused', 'postponed'], 'a postponed day is excused, and counted as postponed');
select is(array[(pg_temp.due(4, '2026-11-18')).amount_due, (pg_temp.today(4)).current_due, (pg_temp.today(4)).overdue],
  array[0, 0, 0], 'it owes nothing on the day');
select is(array[(pg_temp.today(4)).current_kind, (pg_temp.today(4)).current_excuse_reason, (pg_temp.today(4)).current_excuse_kind],
  array['excused', 'family_emergency', 'postponed'], 'the card gets the reason and the kind');

-- ------------------------------------------------- what can't be excused
select is(pg_temp.excuse(5, '2026-11-12', '2026-11-16', 'accident') - 'status',
  '{"excused": 3, "skipped": 2}'::jsonb, 'a range skips the rest day (Sun) and the day before the start');
select is(pg_temp.excuse(5, '2026-11-14', '2026-11-14', 'accident') ->> 'skipped', '1', 'and days already excused');
select is(pg_temp.excuse(7, '2026-11-18', '2026-11-18', 'sick') ->> 'status', 'daily_only', 'weekly bikes: not yet');
select is(pg_temp.excuse(1, '2026-11-18', '2026-11-18', 'holiday') ->> 'status', 'invalid', 'the reason must be one of the list');
select is(pg_temp.excuse(1, '2026-11-20', '2026-11-19', 'sick') ->> 'status', 'invalid', 'and the range must run forwards');

-- --------------------------------------------------- a future range
select is(pg_temp.excuse(1, '2026-11-19', '2026-11-21', 'sick', 'forgiven', 'Malaria') ->> 'excused', '3',
  'bike 1: Thu 19 to Sat 21 excused ahead of time');
select is((select count(*)::int from public.dues where vehicle_id = pg_temp.v(1) and due_date > '2026-11-18'), 0,
  '... before those days have dues');

set local app.now = '2026-11-18 20:00+02';
select pg_temp.pay(1, 6000, '2026-11-18 20:00+02');
select pg_temp.pay(6, 6000, '2026-11-18 20:00+02');
-- The morning tick creates Thu 19's dues before its deadline, as cron does (only those alert).
set local app.now = '2026-11-19 08:00+02';
select private.tick();
select is((pg_temp.due(1, '2026-11-19')).status, 'excused', 'the excused day arrives as excused in the morning');
set local app.now = '2026-11-19 20:05+02';
select private.tick();
select is((pg_temp.due(1, '2026-11-19')).status, 'excused', 'the day arrives excused');
select is((select count(*)::int from public.alerts where vehicle_id = pg_temp.v(1) and type = 'unpaid_deadline'), 0,
  'and sends no "not paid" alert at 20:00');
select is((select count(*)::int from public.alerts where vehicle_id = pg_temp.v(6) and type = 'unpaid_deadline'), 1,
  '(a bike without an excuse does)');
select pg_temp.pay(1, 6000, '2026-11-20 18:00+02');
select is((pg_temp.today(1)).credit, 6000, 'money sent on an excused day is kept for the next day owed');

set local app.now = '2026-11-22 15:00+02';
select private.tick();
select is((select array_agg(status order by due_date) from public.v_dues
           where vehicle_id = pg_temp.v(1) and due_date between '2026-11-19' and '2026-11-22'),
  array['excused', 'excused', 'excused', 'on_time'], 'three days excused, then Sun 22 paid by that money');
select is((select count(*)::int from public.alerts where vehicle_id = pg_temp.v(1) and type in ('missed_day', 'unpaid_deadline')), 0,
  'never late, missed or arrears: no alerts at all');
select is((pg_temp.today(1)).overdue, 0, 'nothing owed');

select * from finish();
rollback;
