-- Bikes and drivers apart (20261208000000): handover, a driver moving to another
-- bike, arrears paid later, a gap with no driver, overlaps refused, merging a
-- bike added twice, write-offs, the Reader, owners-only changes, the 0.10.0
-- app, and no amounts for managers.
--
-- Daily bikes at 6,000 with no rest days, from Mon 2 Nov 2026. Deadline 20:00,
-- Day missed time 14:00 the next day. Payments at 18:00.
--   bike 1 TD 918 S  Moses   misses 5, 6, 9, 10 Nov; moves to bike 2 on 12 Nov
--   bike 2 TD 912 S  Paul    pays every day, 9,000 on 9 Nov; Jean from 10 Nov
--   bike 3 TD 777    Tom     from 10 Nov (the real plate)
--   bike 4 TD 777-OLD Sam    the same bike added twice: misses 7, 8 Nov, off on 9 Nov
-- Run with: npx supabase@3.0.0 test db
begin;
create extension if not exists pgtap with schema extensions;
select * from no_plan();

truncate public.alerts, public.allocations, public.payments, public.dues, public.deposits, public.excused_days,
  public.team_requests, public.team_log, public.devices, public.vehicles, public.drivers, public.assignment_log,
  public.members, private.team, private.join_attempts cascade;
update public.settings set missed_alert_offset = '14 hours', deadline_time = '20:00', payment_push = true;

create function pg_temp.v(n int) returns uuid language sql as $$
  select ('d1000000-0000-0000-0000-' || lpad(n::text, 12, '0'))::uuid $$;
create function pg_temp.as_phone(n int) returns void language sql as $$
  select set_config('request.jwt.claims',
    '{"sub":"00000000-0000-0000-0000-0000000000c' || n || '","role":"authenticated"}', true) $$;
create function pg_temp.mid(nm text) returns uuid language sql as $$ select id from public.members where name = nm $$;
create function pg_temp.drv(nm text) returns uuid language sql as $$ select id from public.drivers where name = nm $$;
-- The assignment of a driver on a bike.
create function pg_temp.asg(nm text, n int) returns uuid language sql as $$
  select a.id from public.assignments a join public.drivers d on d.id = a.driver_id
  where d.name = nm and a.vehicle_id = pg_temp.v(n) $$;
create function pg_temp.at(day date, hhmm text) returns void language sql as $$
  select set_config('app.now', day::text || ' ' || hhmm || '+02', true) $$;
create function pg_temp.pay(n int, amt int, day date) returns uuid language sql as $$
  insert into public.payments (vehicle_id, amount, paid_at, source)
  values (pg_temp.v(n), amt, (day + time '18:00')::timestamp at time zone 'Africa/Kigali', 'cash') returning id $$;
create function pg_temp.status(n int, day date) returns text language sql as $$
  select status from public.v_dues where vehicle_id = pg_temp.v(n) and due_date = day $$;
create function pg_temp.visible(n int, rel text) returns int language plpgsql as $$
declare c int;
begin
  perform pg_temp.as_phone(n);
  set local role authenticated;
  execute format('select count(*) from %s', rel) into c;
  reset role;
  perform pg_temp.as_phone(1);
  return c;
end $$;
-- Every key in a JSON value, at any depth.
create function pg_temp.keys(j jsonb) returns setof text language sql as $$
  with recursive t(v) as (select j union all
    select e.value from t, lateral (select value from jsonb_each(case when jsonb_typeof(t.v) = 'object' then t.v end)
                                    union all
                                    select value from jsonb_array_elements(case when jsonb_typeof(t.v) = 'array' then t.v end)) e)
  select distinct k from t, lateral jsonb_object_keys(case when jsonb_typeof(t.v) = 'object' then t.v end) k $$;

select pg_temp.at('2026-11-02', '07:00');
select private.set_team_code('test-team-code');
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000c1'), ('00000000-0000-0000-0000-0000000000c2'),
                                   ('00000000-0000-0000-0000-0000000000c3');
select pg_temp.as_phone(1); select public.join_team('test-team-code', 'Aline');
select pg_temp.as_phone(2); select public.join_team('test-team-code', 'Kevin');
select pg_temp.as_phone(3); select public.join_team('test-team-code', 'Grace');
select set_config('request.jwt.claims', '', true);
update public.members set role = 'owner' where name = 'Aline';
select set_config('app.team_change', 'on', true);
update public.members set role = 'member' where name = 'Kevin';
select set_config('app.team_change', 'off', true);

-- Bikes as the 0.10.0 app adds them: each gets a driver and an assignment.
insert into public.vehicles (id, driver_name, plate, phone, momo_usernames, amount, start_date)
values (pg_temp.v(1), 'Moses', 'TD 918 S', '0788000111', array['Moses KAMANZI'], 6000, '2026-11-02'),
       (pg_temp.v(2), 'Paul', 'TD 912 S', '0788000222', array['Paul MUGISHA'], 6000, '2026-11-02'),
       (pg_temp.v(3), 'Tom', 'TD 777', '0788000333', array['Tom GASANA'], 6000, '2026-11-10'),
       (pg_temp.v(4), 'Sam', 'TD 777-OLD', '0788000444', array['Sam NKURUNZIZA'], 6000, '2026-11-02');
select is((select count(*)::int from public.drivers), 4, 'a new bike from the old app makes its driver');
select is((select count(*)::int from public.assignments where end_date is null), 4, '... and an open assignment');

select pg_temp.as_phone(1);
create temp table k as select public.enable_reader('M-Money') as reader_key;

do $$
declare day date;
begin
  for day in select g::date from generate_series('2026-11-02'::date, '2026-11-09', interval '1 day') g loop
    perform pg_temp.at(day, '08:00');
    if day = '2026-11-09' then
      update public.vehicles set is_active = false where id = pg_temp.v(4);   -- Sam stops; "TD 777-OLD" stays
    end if;
    perform private.tick();
    perform pg_temp.at(day, '18:00');
    if day not in ('2026-11-05', '2026-11-06', '2026-11-09') then perform pg_temp.pay(1, 6000, day); end if;
    perform pg_temp.pay(2, case when day = '2026-11-09' then 9000 else 6000 end, day);
    if day <= '2026-11-06' then perform pg_temp.pay(4, 6000, day); end if;
  end loop;
end $$;

-- ------------------------------------------------------------ handover
-- Jean takes bike 2 from Tue 10 Nov. Paul had 3,000 credit; Jean gets none of it.
select pg_temp.at('2026-11-10', '07:00');
select is(public.change_driver(pg_temp.v(2), '2026-11-10', p_name => 'Jean', p_phone => '0788000555',
                               p_usernames => array['Jean UWIMANA']) ->> 'status', 'ok', 'an owner changes the driver');
select is((select end_date from public.assignments where id = pg_temp.asg('Paul', 2)), '2026-11-09'::date,
  'the old assignment ends the day before');
select is((select start_date from public.assignments where id = pg_temp.asg('Jean', 2)), '2026-11-10'::date,
  'the handover day is the new driver''s');
select private.tick();
select is((select assignment_id from public.dues where vehicle_id = pg_temp.v(2) and due_date = '2026-11-10'),
  pg_temp.asg('Jean', 2), 'Tue 10 is owed by Jean');
select is((select (credit, overdue, driver_name) from public.v_vehicle_today where vehicle_id = pg_temp.v(2)),
  (0, 0, 'Jean'::text), 'the bike shows Jean only: no credit, no arrears from Paul');
select is((select credit from public.v_assignments where id = pg_temp.asg('Paul', 2)), 3000,
  'Paul''s 3,000 credit stays his');
select is((select driver_name from public.vehicles where id = pg_temp.v(2)), 'Jean',
  'the old app sees the new driver (mirrored)');
select is((select array_agg(action order by id) from public.assignment_log where vehicle_id = pg_temp.v(2)),
  array['added', 'ended', 'changed_driver'], 'the change is logged');

select pg_temp.at('2026-11-10', '18:00');
select pg_temp.pay(2, 6000, '2026-11-10');
select pg_temp.pay(3, 6000, '2026-11-10');
select pg_temp.at('2026-11-11', '08:00'); select private.tick();
select pg_temp.at('2026-11-11', '18:00');
select pg_temp.pay(1, 6000, '2026-11-11');
select pg_temp.pay(3, 6000, '2026-11-11');      -- Jean misses Wed 11

-- ------------------------------------------------------------ overlaps refused
select throws_ok(format($$insert into public.assignments (vehicle_id, driver_id, start_date, amount)
  values (%L, %L, '2026-11-11', 6000)$$, pg_temp.v(2), pg_temp.drv('Sam')), '23P01', null,
  'two drivers on one bike on the same day: refused');
select throws_ok(format($$insert into public.assignments (vehicle_id, driver_id, start_date, amount)
  values (%L, %L, '2026-11-05', 6000)$$, pg_temp.v(3), pg_temp.drv('Moses')), '23P01', null,
  'one driver on two bikes on the same day: refused');
select is(public.change_driver(pg_temp.v(2), '2026-11-10', p_name => 'Too Early') ->> 'status', 'too_early',
  'a change can''t start on or before the current driver''s first day');

-- ------------------------------------------------------------ a driver moves
-- Thu 12 Nov: Moses leaves bike 1 for bike 2 (Jean stops). Same action.
select pg_temp.at('2026-11-12', '07:00');
select is(public.change_driver(pg_temp.v(2), '2026-11-12', p_driver_id => pg_temp.drv('Moses')) ->> 'status', 'ok',
  'moving a driver is a change of driver');
select is((select end_date from public.assignments where id = pg_temp.asg('Moses', 1)), '2026-11-11'::date,
  'his assignment on bike 1 ends the day before');
select is((select end_date from public.assignments where id = pg_temp.asg('Jean', 2)), '2026-11-11'::date,
  'so does Jean''s on bike 2');
select is((select assignment_id from public.v_vehicle_today where vehicle_id = pg_temp.v(1)), null,
  'bike 1 has no driver');
select is((select is_active from public.vehicles where id = pg_temp.v(1)), false, '(the old app sees it switched off)');
select private.tick();
select is((select (owed, days_owed) from public.v_assignments where id = pg_temp.asg('Moses', 1)), (24000, 4),
  'his four unpaid days stay on bike 1');
select is((select overdue from public.v_vehicle_today where vehicle_id = pg_temp.v(2)), 0,
  'he starts on bike 2 owing nothing there');

-- A payment goes to his current bike only.
select pg_temp.at('2026-11-12', '18:00');
select is(public.reader_ingest((select reader_key from k), 6000, '2026-11-12 18:00+02', 'Moses KAMANZI', '*********111',
  'FT-M12') ->> 'assignment_id', pg_temp.asg('Moses', 2)::text, 'the Reader matches the driver, on his bike now');
select is(pg_temp.status(2, '2026-11-12'), 'on_time', 'it pays Thu 12 on bike 2');
select is((select owed from public.v_assignments where id = pg_temp.asg('Moses', 1)), 24000,
  'bike 1''s arrears are not touched without asking');

-- "Count for an earlier bike": bike 1's unpaid days first, oldest first.
select pg_temp.at('2026-11-13', '08:00'); select private.tick();
select pg_temp.at('2026-11-13', '18:00');
select public.reader_ingest((select reader_key from k), 18000, '2026-11-13 18:00+02', 'Moses KAMANZI', '*********111', 'FT-M13');
select is((select credit from public.v_assignments where id = pg_temp.asg('Moses', 2)), 12000,
  'on its own it pays Fri 13 and the rest is credit on bike 2');
select pg_temp.as_phone(2);
set local role authenticated;
update public.payments set for_assignment_id = pg_temp.asg('Moses', 1) where tx_id = 'FT-M13';
select throws_ok(format($$update public.payments set for_assignment_id = %L where tx_id = 'FT-M12'$$, pg_temp.asg('Paul', 2)),
  '23514', null, 'only for an earlier bike of the same driver');
reset role;
select pg_temp.as_phone(1);
select is((select array_agg(due_date order by due_date) from public.dues where assignment_id = pg_temp.asg('Moses', 1)
           and kind = 'due' and amount_paid < amount_due), array['2026-11-10'::date],
  'it paid Thu 5, Fri 6 and Mon 9 on bike 1, oldest first');
select is((select (status, arrears_cleared_at is not null) from public.v_dues where vehicle_id = pg_temp.v(1)
           and due_date = '2026-11-05'), ('missed'::text, true), 'those days stay missed, and show as paid later');
select is(pg_temp.status(2, '2026-11-13'), 'open', 'nothing was left for Fri 13 on bike 2');
select is((select sum(amount)::int from public.v_payment_parts where payment_id = (select id from public.payments where tx_id = 'FT-M13')
           and vehicle_id = pg_temp.v(1)), 18000, 'the money counts for bike 1');
select is((select collected from jsonb_to_recordset(public.owner_report('2026-11-09', '2026-11-15'))
             as x(plate text, collected int) where plate = 'TD 918 S'), 6000 + 6000,
  'bike 1''s report counts what reached its days that week (Mon 9 and Wed 11), though it has no driver now');

-- ------------------------------------------------------------ owners only
select pg_temp.as_phone(2);
select is(public.change_driver(pg_temp.v(3), '2026-11-14', p_name => 'X') ->> 'status', 'not_owner',
  'a member can''t change a driver');
select is(public.update_driver(pg_temp.drv('Tom'), 'Tom', '0788000333', array['Tom GASANA', 'X']) ->> 'status',
  'not_owner', 'nor edit a driver''s phone or MoMo names');
select throws_ok(format($$update public.vehicles set driver_name = 'Someone' where id = %L$$, pg_temp.v(3)),
  'P0001', 'Update the app to change a driver, their phone or MoMo names.', 'the old app is told to update');
select pg_temp.as_phone(1);
select is(public.update_driver(pg_temp.drv('Tom'), 'Tom', '0788 000 333', array['Tom GASANA', 'XXX GASANA']) ->> 'status',
  'ok', 'an owner edits a driver');
select is((select momo_usernames from public.vehicles where id = pg_temp.v(3)), array['Tom GASANA', 'XXX GASANA'],
  '(mirrored to the old app)');
select is((select detail -> 'momo_usernames' -> 1 from public.assignment_log where action = 'edited_driver'),
  '["Tom GASANA", "XXX GASANA"]'::jsonb, 'and logged, before and after');
select is((select jsonb_agg(x ->> 'name') from jsonb_array_elements(public.driver_matches('+250 788 000 222')) x),
  '["Paul"]'::jsonb, 'the same phone finds the driver already known');
select is((select jsonb_agg(x ->> 'name') from jsonb_array_elements(public.driver_matches(null, array['moses  kamanzi'])) x),
  '["Moses"]'::jsonb, '... and so does a MoMo name');

-- ------------------------------------------------------------ the Reader and former drivers
-- Sat 14 Nov. Jean (former, owes Wed 11) and Paul (former, owes nothing).
select pg_temp.at('2026-11-14', '09:00'); select private.tick();
select is(public.reader_sync((select reader_key from k)) -> 'usernames',
  '["Moses KAMANZI", "Sam NKURUNZIZA", "Tom GASANA", "XXX GASANA"]'::jsonb,
  'Readers look for drivers on a bike now (Sam''s bike is only switched off)');
select is(public.reader_sync((select reader_key from k)) -> 'review_names', '["Jean UWIMANA"]'::jsonb,
  '... and send former drivers who still owe to Needs review');
select is(public.reader_ingest((select reader_key from k), 6000, '2026-11-14 09:00+02', 'Jean UWIMANA', '*********555', 'FT-J14')
  ->> 'status', 'needs_review', 'a former driver who owes: a person checks it');
select is((select count(*)::int from public.payments where tx_id = 'FT-J14'), 0, '... nothing stored yet');
select is(public.reader_ingest((select reader_key from k), 6000, '2026-11-14 09:00+02', 'Paul MUGISHA', '*********222', 'FT-P14')
  ->> 'status', 'unmatched', 'a former driver who owes nothing is not matched');
select is(public.reader_ingest((select reader_key from k), 6000, '2026-11-08 18:30+02', 'Paul MUGISHA', '*********222', 'FT-P8')
  ->> 'assignment_id', pg_temp.asg('Paul', 2)::text, 'an old SMS from his time on the bike is his (a catch-up)');

select is((select jsonb_agg(jsonb_build_object('name', x ->> 'name', 'days', x -> 'days_owed') order by x ->> 'name')
           from jsonb_array_elements(public.manager_former_drivers()) x),
  '[{"name": "Jean", "days": 1}, {"name": "Paul", "days": 0}]'::jsonb,
  'former drivers, and how many days each owes');

-- Arrears paid later: Needs review, Jean picked. With no bike now, his last assignment gets it.
select is(public.ingest_reviewed_payment(null, 9000, '2026-11-14 09:00+02', 'Jean UWIMANA', '*********555', 'FT-J14',
  false, pg_temp.drv('Jean')) ->> 'assignment_id', pg_temp.asg('Jean', 2)::text, 'a former driver pays his last assignment');
select is((select arrears_cleared_at from public.v_dues where vehicle_id = pg_temp.v(2) and due_date = '2026-11-11'),
  '2026-11-14 09:00+02'::timestamptz, 'it pays the day he owed');
select is((select (owed, credit) from public.v_assignments where id = pg_temp.asg('Jean', 2)), (0, 3000),
  'what is over shows as overpaid on that assignment');
select is((select credit from public.v_vehicle_today where vehicle_id = pg_temp.v(2)), 0,
  'and is not moved to the bike''s current driver');
select is(public.reader_sync((select reader_key from k)) -> 'review_names', '[]'::jsonb,
  'paid up: no longer sent to Needs review');

-- ------------------------------------------------------------ write-off
select pg_temp.as_phone(2);
select is(public.write_off_days(pg_temp.asg('Moses', 1), array['2026-11-10'::date], 'Left the bike') ->> 'status',
  'not_owner', 'a member can''t write off');
select pg_temp.as_phone(1);
select is(public.write_off_days(pg_temp.asg('Moses', 2), array['2026-11-13'::date], 'x') ->> 'status', 'not_ended',
  'only an ended assignment');
create temp table w as select public.write_off_days(pg_temp.asg('Moses', 1), array['2026-11-10'::date, '2026-11-02'::date],
  'Moved bikes; agreed') as r;
select is((select r from w) - 'write_off_id', '{"status": "ok", "days": 1, "amount": 6000}'::jsonb,
  'an owner writes off the chosen unpaid day (a paid one is skipped)');
select is((select (owed, written_off, written_off_days) from public.v_assignments where id = pg_temp.asg('Moses', 1)),
  (0, 6000, 1), 'he owes nothing more there');
select is(pg_temp.status(1, '2026-11-10'), 'written_off', 'the day shows as written off');
select is((select detail ->> 'reason' from public.assignment_log where action = 'wrote_off'), 'Moved bikes; agreed', 'logged');
select is(public.undo_write_off(((select r from w) ->> 'write_off_id')::uuid) ->> 'status', 'ok', 'and undone');
select is((select owed from public.v_assignments where id = pg_temp.asg('Moses', 1)), 6000, 'he owes it again');
select is(pg_temp.status(1, '2026-11-10'), 'missed', 'the day is missed again');

-- ------------------------------------------------------------ a bike added twice, merged
-- "TD 777-OLD" was Sam's row for bike TD 777; Tom is on the real plate. Totals must not change.
create temp table before_totals as
select a.driver_id, sum(x.amount)::int as money,
       (select sum(d.amount_paid)::int from public.dues d where d.assignment_id = a.id) as paid,
       (select owed from public.v_assignments where id = a.id) as owed
from public.assignments a left join public.v_payment_parts x on x.assignment_id = a.id
where a.vehicle_id in (pg_temp.v(3), pg_temp.v(4)) group by a.id, a.driver_id;
select is(private.merge_vehicle_into(pg_temp.v(4), pg_temp.v(3), '2026-11-08') ->> 'status', 'ok', 'merged');
select is((select array_agg(d.name || ' ' || a.start_date || '..' || coalesce(a.end_date::text, '') order by a.start_date)
           from public.assignments a join public.drivers d on d.id = a.driver_id where a.vehicle_id = pg_temp.v(3)),
  array['Sam 2026-11-02..2026-11-08', 'Tom 2026-11-10..'], 'TD 777 had Sam, then Tom');
select is((select deleted_at is not null from public.vehicles where id = pg_temp.v(4)), true, 'the extra bike is gone');
select is((select count(*)::int from public.payments where vehicle_id = pg_temp.v(4)), 0, 'its payments moved');
select results_eq(
  $$select a.driver_id, sum(x.amount)::int, (select sum(d.amount_paid)::int from public.dues d where d.assignment_id = a.id),
           (select owed from public.v_assignments where id = a.id)
    from public.assignments a left join public.v_payment_parts x on x.assignment_id = a.id
    where a.vehicle_id = pg_temp.v(3) group by a.id, a.driver_id order by 1$$,
  $$select * from before_totals order by 1$$,
  'each driver''s money, paid days and arrears are the same after the merge');
select is((select sum(amount)::int from public.v_payment_parts where vehicle_id = pg_temp.v(3)),
  (select sum(money)::int from before_totals), 'the bike''s total is both rows'' totals');
select is((select (overdue, driver_name) from public.v_vehicle_today where vehicle_id = pg_temp.v(3)), (12000, 'Tom'::text),
  'the bike''s card is Tom''s two days: Sam''s two are not added');

-- ------------------------------------------------------------ a gap
-- Bike 1 has had no driver since Thu 12. Eve starts Mon 16: the days between owe nothing.
select pg_temp.at('2026-11-15', '09:00');
select is(public.change_driver(pg_temp.v(1), '2026-11-16', p_name => 'Eve', p_usernames => array['Eve UWASE']) ->> 'status',
  'ok', 'a new driver after a gap');
select pg_temp.at('2026-11-16', '09:00'); select private.tick();
select is((select count(*)::int from public.dues where vehicle_id = pg_temp.v(1) and due_date between '2026-11-12' and '2026-11-15'),
  0, 'no days are owed while the bike had no driver');
select is((select assignment_id from public.dues where vehicle_id = pg_temp.v(1) and due_date = '2026-11-16'),
  pg_temp.asg('Eve', 1), 'Mon 16 is Eve''s');
select is((select (overdue, credit) from public.v_vehicle_today where vehicle_id = pg_temp.v(1)), (0, 0),
  'Eve inherits no days, credit or arrears');

-- ------------------------------------------------------------ the old app's payment
create temp table oldapp as select pg_temp.pay(1, 6000, '2026-11-16') as id;
select is((select assignment_id from public.payments where id = (select id from oldapp)), pg_temp.asg('Eve', 1),
  'a payment the old app records for the bike goes to its driver that day');

-- ------------------------------------------------------------ managers: no amounts
select is(pg_temp.visible(3, 'public.drivers'), 0, 'manager: no drivers table');
select is(pg_temp.visible(3, 'public.assignments'), 0, 'manager: no assignments (the rent is money)');
select is(pg_temp.visible(3, 'public.assignment_log'), 0, 'manager: no driver log');
select is(pg_temp.visible(3, 'public.write_offs'), 0, 'manager: no write-offs');
select is(pg_temp.visible(3, 'public.write_off_days'), 0, 'manager: no written-off days');
select is(pg_temp.visible(3, 'public.v_assignments'), 0, 'manager: no v_assignments');
select is(pg_temp.visible(3, 'public.v_drivers'), 0, 'manager: no v_drivers');
select is(pg_temp.visible(3, 'public.v_payment_parts'), 0, 'manager: no v_payment_parts');
select is(pg_temp.visible(2, 'public.v_assignments'), 7, '(a member sees every assignment)');
select pg_temp.as_phone(3);
select is((select array_agg(k order by k) from pg_temp.keys(public.manager_bikes() || public.manager_former_drivers()
            || public.manager_calendar(pg_temp.v(3), '2026-11-01', '2026-11-16')) k
           where k ~ '(amount|credit|paid|expected|collected|sent|received|written|rate|rwf|owed_on)' and k <> 'paid_later_at'),
  null, 'manager functions: no amount anywhere');
select is((select jsonb_agg(jsonb_build_object('name', y ->> 'name', 'start', y ->> 'start_date', 'end', y ->> 'end_date',
                                    'days', y -> 'days_owed'))
           from jsonb_array_elements(public.manager_bikes()) x, jsonb_array_elements(x -> 'drivers') y
           where x ->> 'plate' = 'TD 777'),
  '[{"name": "Tom", "start": "2026-11-10", "end": null, "days": 4},
    {"name": "Sam", "start": "2026-11-02", "end": "2026-11-08", "days": 2}]'::jsonb,
  'a bike''s driver history: names, dates, days owed');

-- ------------------------------------------------------------ reports by driver (20261209000000)
-- Mon 16 Nov. TD 912 S: Paul 2–9, Jean 10–11, Moses from 12. Each driver's
-- days are shown under his own name, with his own percentages.
create function pg_temp.mrow(p_from date, p_to date, p_plate text) returns jsonb language sql as $$
  select x from jsonb_array_elements(public.manager_report(p_from, p_to)) x where x ->> 'plate' = p_plate $$;
select is((select jsonb_agg(jsonb_build_object('name', d ->> 'name', 'state', d ->> 'state',
                                               'from', d ->> 'shown_from', 'to', d ->> 'shown_to'))
           from jsonb_array_elements(pg_temp.mrow('2026-11-02', '2026-11-16', 'TD 912 S') -> 'drivers') d),
  '[{"name": "Moses", "state": "current", "from": "2026-11-12", "to": "2026-11-16"},
    {"name": "Jean", "state": "former", "from": "2026-11-10", "to": "2026-11-11"},
    {"name": "Paul", "state": "former", "from": "2026-11-02", "to": "2026-11-09"}]'::jsonb,
  'manager report: a bike lists each driver of the period, newest first, dates clipped to it');
select is((select jsonb_build_object('on_time', d -> 'on_time_pct', 'missed', d -> 'missed_pct', 'days', d -> 'days')
           from jsonb_array_elements(pg_temp.mrow('2026-11-02', '2026-11-16', 'TD 912 S') -> 'drivers') d
           where d ->> 'name' = 'Jean'),
  '{"on_time": 50, "missed": 50, "days": 2}'::jsonb, '... each with his own on-time and missed rates');
select is((select jsonb_build_object('on_time', d -> 'on_time_pct', 'missed', d -> 'missed_pct')
           from jsonb_array_elements(pg_temp.mrow('2026-11-02', '2026-11-16', 'TD 912 S') -> 'drivers') d
           where d ->> 'name' = 'Paul'),
  '{"on_time": 100, "missed": 0}'::jsonb, '... never mixed with the others''');
select is((select jsonb_build_object('only', r ->> 'driver_name', 'now', r ->> 'current_driver_name',
                                     'drivers', jsonb_array_length(r -> 'drivers'))
           from pg_temp.mrow('2026-11-02', '2026-11-08', 'TD 912 S') r),
  '{"only": "Paul", "now": "Moses", "drivers": 1}'::jsonb,
  'a period wholly before the handovers: one driver, the one who drove (the current one is named apart)');
select is((select jsonb_agg(d ->> 'name') from jsonb_array_elements(pg_temp.mrow('2026-11-12', '2026-11-16', 'TD 912 S') -> 'drivers') d),
  '["Moses", "Jean"]'::jsonb, 'a former driver who paid back in the period is listed (with no days in it)');
select is((select d ->> 'shown_from' from jsonb_array_elements(pg_temp.mrow('2026-11-12', '2026-11-16', 'TD 912 S') -> 'drivers') d
           where d ->> 'name' = 'Jean'), null, '... no days in the period');
select is((select jsonb_build_object('only', r ->> 'driver_name', 'drivers',
                                     (select jsonb_agg(d ->> 'name') from jsonb_array_elements(r -> 'drivers') d
                                      where not (d ->> 'owes_only')::boolean))
           from pg_temp.mrow('2026-11-10', '2026-11-16', 'TD 777') r),
  '{"only": "Tom", "drivers": ["Tom"]}'::jsonb, 'one driver in the period: the bike reads as before');
-- (20261210000000) Sam left TD 777 on Sun 8 Nov owing 2 days: he is listed under it after
-- his time too, for what he still owes at the period's end. Managers: days, never amounts.
select is((select jsonb_build_object('name', d ->> 'name', 'state', d ->> 'state', 'owes_only', d -> 'owes_only',
                                     'days', d -> 'owes_days', 'oldest', d ->> 'owes_oldest',
                                     'payback_only', d -> 'payback_only', 'from', d ->> 'shown_from')
           from jsonb_array_elements(pg_temp.mrow('2026-11-10', '2026-11-16', 'TD 777') -> 'drivers') d
           where d ->> 'name' = 'Sam'),
  '{"name": "Sam", "state": "former", "owes_only": true, "days": 2, "oldest": "2026-11-07",
    "payback_only": false, "from": null}'::jsonb,
  'manager report: a former driver who still owes is listed after his time, with the days he owes');
select is((select jsonb_agg(d ->> 'name') from jsonb_array_elements(pg_temp.mrow('2026-11-16', '2026-11-16', 'TD 912 S') -> 'drivers') d),
  '["Moses"]'::jsonb, '... but not one who owes nothing (Paul, Jean)');
select is((select jsonb_agg(p -> 'assignment_id' order by o)
           from jsonb_array_elements(pg_temp.mrow('2026-11-02', '2026-11-16', 'TD 912 S') -> 'weekly') with ordinality w(x, n),
                jsonb_array_elements(w.x -> 'parts') with ordinality q(p, o)
           where w.x ->> 'week' = '2026-11-09'),
  jsonb_build_array(pg_temp.asg('Moses', 2), pg_temp.asg('Jean', 2), pg_temp.asg('Paul', 2)),
  'a week shared by drivers: one part of the bar each, newest first');
select is((select count(*)::int from jsonb_array_elements(pg_temp.mrow('2026-11-02', '2026-11-16', 'TD 777') -> 'weekly')),
  3, 'every week of the period has a bar, idle or not');

select pg_temp.as_phone(1);
-- Owners: each week's bike row splits into parts, and the parts add up to the bike.
select is((select count(*)::int from jsonb_array_elements(public.owner_report('2026-11-02', '2026-11-16', 'week')) r
           where (r ->> 'collected')::int <> (select coalesce(sum((p ->> 'collected')::int), 0) from jsonb_array_elements(r -> 'parts') p)
              or (r ->> 'expected')::int <> (select coalesce(sum((p ->> 'expected')::int), 0) from jsonb_array_elements(r -> 'parts') p)),
  0, 'owner report, by week: a bike''s money and days due are the sum of its drivers''');
select is((select count(*)::int from jsonb_array_elements(public.owner_report('2026-11-01', '2026-11-30', 'month')) r
           where (r ->> 'collected')::int <> (select coalesce(sum((p ->> 'collected')::int), 0) from jsonb_array_elements(r -> 'parts') p)),
  0, '... and by month');
select is((select jsonb_agg(p ->> 'driver_name') from jsonb_array_elements(public.owner_report('2026-11-02', '2026-11-08', 'week')) r,
                                                    jsonb_array_elements(r -> 'parts') p
           where r ->> 'plate' = 'TD 912 S'),
  '["Paul"]'::jsonb, 'owner report: the week before the handovers is Paul''s');
select is((select r ->> 'driver_name' from jsonb_array_elements(public.owner_report('2026-11-02', '2026-11-08', 'week')) r
           where r ->> 'plate' = 'TD 912 S'), 'Paul', '... and old apps see his name too');
select is((select jsonb_build_object('on_time', p -> 'on_time', 'missed', p -> 'missed')
           from jsonb_array_elements(public.owner_report('2026-11-09', '2026-11-15', 'week')) r, jsonb_array_elements(r -> 'parts') p
           where r ->> 'plate' = 'TD 912 S' and p ->> 'driver_name' = 'Jean'),
  '{"on_time": 1, "missed": 1}'::jsonb, 'owner report: a driver''s own days');
select is((select jsonb_build_object('owes_only', p -> 'owes_only', 'amount', p -> 'owes_amount', 'days', p -> 'owes_days',
                                     'arrears_end', p -> 'arrears_end_amount')
           from jsonb_array_elements(public.owner_report('2026-11-09', '2026-11-15', 'week')) r, jsonb_array_elements(r -> 'parts') p
           where r ->> 'plate' = 'TD 777' and p ->> 'driver_name' = 'Sam'),
  (select jsonb_build_object('owes_only', true, 'amount', owed, 'days', days_owed, 'arrears_end', owed)
   from public.v_assignments where id = pg_temp.asg('Sam', 3)),
  'owner report: a former driver who still owes is a part of his bike after his time, with the amount');
select is((select count(*)::int from jsonb_array_elements(public.owner_report('2026-11-02', '2026-11-16', 'week')) r
           where jsonb_array_length(r -> 'parts') > 0
             and (r ->> 'arrears_end_amount')::int
                 <> (select sum((p ->> 'arrears_end_amount')::int) from jsonb_array_elements(r -> 'parts') p)),
  0, 'a bike''s arrears at the end of each week are the sum of its drivers''');
select is((select count(*)::int from jsonb_array_elements(public.owner_report('2026-11-01', '2026-11-30', 'month')) r
           where jsonb_array_length(r -> 'parts') > 0
             and (r ->> 'arrears_end_amount')::int
                 <> (select sum((p ->> 'arrears_end_amount')::int) from jsonb_array_elements(r -> 'parts') p)),
  0, '... and of the month');

-- Collected = paid for the period's days / what they owed. TD 918 S, week of 9 Nov:
-- Moses owed Mon 9, Tue 10, Wed 11 (18,000). FT-M13 (18,000, sent Fri 13) paid
-- Thu 5, Fri 6 (earlier days) and Mon 9; Wed 11 was paid; Tue 10 is still unpaid.
-- Money sent that week came to 24,000, but only 12,000 paid that week's days.
select is((select jsonb_build_object('collected', r -> 'collected', 'received', r -> 'received', 'pct', r -> 'collection_pct')
           from jsonb_array_elements(public.owner_report('2026-11-09', '2026-11-15')) r where r ->> 'plate' = 'TD 918 S'),
  '{"collected": 12000, "received": 24000, "pct": 67}'::jsonb,
  'owner report: an unpaid day in the period keeps Collected under 100% (money for earlier days doesn''t count)');
select is((select jsonb_build_object('pct', p -> 'collection_pct', 'collected', p -> 'collected')
           from jsonb_array_elements(public.owner_report('2026-11-09', '2026-11-15')) r, jsonb_array_elements(r -> 'parts') p
           where r ->> 'plate' = 'TD 918 S' and p ->> 'driver_name' = 'Moses'),
  '{"pct": 67, "collected": 12000}'::jsonb, '... and the same for the driver');
select is((select (r ->> 'collection_pct')::int from jsonb_array_elements(public.owner_report('2026-11-01', '2026-11-30', 'month')) r
           where r ->> 'plate' = 'TD 918 S') < 100, true, '... and for the month');
select is((select jsonb_build_object('bike', r -> 'collection_pct', 'moses', (select d -> 'collection_pct'
             from jsonb_array_elements(r -> 'drivers') d where d ->> 'name' = 'Moses'))
           from pg_temp.mrow('2026-11-09', '2026-11-15', 'TD 918 S') r),
  '{"bike": 67, "moses": 67}'::jsonb, 'manager report: the same Collected, bike and driver');
select is((select w -> 'collection_pct' from pg_temp.mrow('2026-11-09', '2026-11-15', 'TD 918 S') r,
             jsonb_array_elements(r -> 'weekly') w where w ->> 'week' = '2026-11-09'),
  '67'::jsonb, '... and its weekly bar');
select is((select count(*)::int from jsonb_array_elements(public.manager_report('2026-11-02', '2026-11-16')) r,
             jsonb_array_elements(r -> 'drivers') d where (d ->> 'collection_pct')::int > 100
                                                       or (r ->> 'collection_pct')::int > 100),
  0, 'Collected never goes over 100% (credit and earlier days don''t count)');
select is((select d -> 'payback_only' from jsonb_array_elements(pg_temp.mrow('2026-11-12', '2026-11-16', 'TD 912 S') -> 'drivers') d
           where d ->> 'name' = 'Jean'), 'true'::jsonb, 'a former driver listed for paying back is marked so');

select pg_temp.as_phone(3);
select is((select array_agg(k order by k) from pg_temp.keys(public.manager_report('2026-11-02', '2026-11-16')) k
           where k ~ '(amount|credit|paid|expected|collected|sent|received|written|rwf|owed)'),
  null, 'manager report: the new driver rows and bar parts carry no amounts');
select pg_temp.as_phone(1);

select * from finish();
rollback;
