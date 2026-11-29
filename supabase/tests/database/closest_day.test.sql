-- Payments fill the day closest to when they were sent (20261126000000).
-- One vehicle per case, all at 6,000 a day. D is Wed 18 Nov 2026, D-1 Tue 17.
-- The cutoff (Day missed time) is 14:00 the next day, as in the team's table.
-- Run with: npx supabase@3.0.0 test db
begin;
create extension if not exists pgtap with schema extensions;
select * from no_plan();

truncate public.alerts, public.allocations, public.payments, public.dues, public.deposits,
  public.devices, public.vehicles, public.members, private.team, private.join_attempts cascade;
update public.settings set missed_alert_offset = '14 hours', deadline_time = '20:00';

create function pg_temp.v(n int) returns uuid language sql as $$
  select ('c0000000-0000-0000-0000-' || lpad(n::text, 12, '0'))::uuid $$;
create function pg_temp.pay(n int, amt int, at timestamptz, for_d date default null) returns void language sql as $$
  insert into public.payments (vehicle_id, amount, paid_at, source, for_date) values (pg_temp.v(n), amt, at, 'cash', for_d) $$;
create function pg_temp.paid(n int, day date) returns int language sql as $$
  select amount_paid from public.dues where vehicle_id = pg_temp.v(n) and due_date = day $$;
create function pg_temp.st(n int, day date) returns text language sql as $$
  select status from public.v_dues where vehicle_id = pg_temp.v(n) and due_date = day $$;

set local app.now = '2026-11-15 08:00+02';
insert into public.vehicles (id, driver_name, plate, amount, start_date, rest_weekdays)
select pg_temp.v(n), 'Driver ' || n, 'TA ' || n, 6000, s::date, r::smallint[]
from (values
  (1, '2026-11-18', '{}'), (2, '2026-11-17', '{}'), (3, '2026-11-17', '{}'), (4, '2026-11-17', '{}'),
  (5, '2026-11-15', '{}'), (6, '2026-11-15', '{}'), (106, '2026-11-15', '{}'), (7, '2026-11-17', '{}'),
  (8, '2026-11-17', '{}'), (9, '2026-11-18', '{}'), (10, '2026-11-18', '{}'), (110, '2026-11-18', '{}'),
  (11, '2026-11-17', '{}'), (111, '2026-11-17', '{}'), (12, '2026-11-17', '{}'), (13, '2026-11-18', '{4}'),
  (14, '2026-11-15', '{}')
) x(n, s, r);
select private.tick();

-- Before D: days 15 and 17 paid where the cases need them.
set local app.now = '2026-11-15 18:00+02';
select pg_temp.pay(5, 6000, '2026-11-15 18:00+02');
select pg_temp.pay(6, 6000, '2026-11-15 18:00+02');
select pg_temp.pay(106, 6000, '2026-11-15 18:00+02');
set local app.now = '2026-11-16 08:00+02';
select private.tick();
set local app.now = '2026-11-17 08:00+02';
select private.tick();
set local app.now = '2026-11-17 18:00+02';
select pg_temp.pay(3, 6000, '2026-11-17 18:00+02');
set local app.now = '2026-11-18 01:00+02';
select private.tick();

-- ------------------------------------------------ 03:00 on D (grace window)
set local app.now = '2026-11-18 03:00+02';
select pg_temp.pay(2, 6000, '2026-11-18 03:00+02');
select pg_temp.pay(3, 6000, '2026-11-18 03:00+02');
select pg_temp.pay(4, 12000, '2026-11-18 03:00+02');
select pg_temp.pay(5, 6000, '2026-11-18 03:00+02');
select pg_temp.pay(6, 18000, '2026-11-18 03:00+02');
select pg_temp.pay(106, 12000, '2026-11-18 03:00+02');
select pg_temp.pay(11, 6000, '2026-11-18 03:00+02', '2026-11-18');
select pg_temp.pay(111, 6000, '2026-11-18 03:00+02');

select is(array[pg_temp.st(2, '2026-11-17'), pg_temp.st(2, '2026-11-18')], array['late', 'open'],
  '2. 03:00, 6k, D-1 unpaid: D-1 paid late; D pending');
select is(array[pg_temp.st(3, '2026-11-17'), pg_temp.st(3, '2026-11-18')], array['on_time', 'on_time'],
  '3. 03:00, 6k, D-1 already paid: D paid early');
select is(array[pg_temp.st(4, '2026-11-17'), pg_temp.st(4, '2026-11-18')], array['late', 'on_time'],
  '4. 03:00, 12k, D-1 unpaid: D-1 paid late, D paid');
select is(array[pg_temp.paid(5, '2026-11-16'), pg_temp.paid(5, '2026-11-17')], array[0, 6000],
  '5. 03:00, 6k, D-1 unpaid, older arrears: D-1 paid late; arrears unchanged');
select is(pg_temp.st(5, '2026-11-17'), 'late', '5. ... and D-1 counts as late');
select is(array[pg_temp.paid(6, '2026-11-16'), pg_temp.paid(6, '2026-11-17'), pg_temp.paid(6, '2026-11-18')],
  array[6000, 6000, 6000], '6. 03:00, 18k, D-1 unpaid, 6k arrears: D-1, D and arrears all cleared');
select is(array[pg_temp.paid(106, '2026-11-16'), pg_temp.paid(106, '2026-11-17'), pg_temp.paid(106, '2026-11-18')],
  array[0, 6000, 6000], '6b. 03:00, 12k, D-1 unpaid, 6k arrears: yesterday, then today, before older arrears');
select is(array[pg_temp.paid(11, '2026-11-17'), pg_temp.paid(11, '2026-11-18')], array[0, 6000],
  '11. 03:00, 6k, D-1 unpaid, picked "for today": D paid');
select is(pg_temp.st(11, '2026-11-17'), 'open', '11. ... and D-1 is still open until 14:00');

select is(array[pg_temp.paid(111, '2026-11-17'), pg_temp.paid(111, '2026-11-18')], array[6000, 0],
  'without a picked day the same payment fills D-1');
update public.payments set for_date = '2026-11-18' where vehicle_id = pg_temp.v(111);
select is(array[pg_temp.paid(111, '2026-11-17'), pg_temp.paid(111, '2026-11-18')], array[0, 6000],
  'picking a day afterwards moves it');
update public.payments set for_date = null where vehicle_id = pg_temp.v(111);
select is(pg_temp.paid(111, '2026-11-17'), 6000, 'and clearing it moves it back');

select is((select paid_by_cutoff from public.v_dues where vehicle_id = pg_temp.v(5) and due_date = '2026-11-17'),
  6000, 'D-1 paid inside its grace window is not a missed day (paid before its cutoff)');

-- --------------------------------------------- the cutoff: 14:00 on D
set local app.now = '2026-11-18 10:00+02';
select pg_temp.pay(9, 6000, '2026-11-18 10:00+02');

set local app.now = '2026-11-18 13:55+02';
select private.tick();
select is((select count(*)::int from public.alerts where vehicle_id = pg_temp.v(7) and type = 'missed_day'), 0,
  'no Day missed alert before the cutoff');
set local app.now = '2026-11-18 14:05+02';
select private.tick();
select is((select count(*)::int from public.alerts where vehicle_id = pg_temp.v(7) and type = 'missed_day'), 1,
  'at the cutoff D-1 becomes arrears and is flagged');
select is(pg_temp.st(11, '2026-11-17'), 'missed', '11. D-1 becomes arrears at 14:00 (missed)');

set local app.now = '2026-11-18 15:00+02';
select pg_temp.pay(12, 6000, '2026-11-18 15:00+02');
select is(array[pg_temp.paid(12, '2026-11-17'), pg_temp.paid(12, '2026-11-18')], array[0, 6000],
  '12. 15:00, 6k, D-1 unpaid (grace ended at 14:00): D paid; D-1 sits in arrears');
select is(pg_temp.st(12, '2026-11-17'), 'missed', '12. ... as missed');

-- ----------------------------------------------------------- 20:00 on D
set local app.now = '2026-11-18 20:00+02';
select pg_temp.pay(1, 6000, '2026-11-18 20:00+02');
select pg_temp.pay(7, 6000, '2026-11-18 20:00+02');
select pg_temp.pay(8, 12000, '2026-11-18 20:00+02');
select pg_temp.pay(9, 6000, '2026-11-18 20:00+02');
select pg_temp.pay(10, 3000, '2026-11-18 20:00+02');
select pg_temp.pay(110, 3000, '2026-11-18 20:00+02');
select pg_temp.pay(13, 12000, '2026-11-18 20:00+02');
select pg_temp.pay(14, 12000, '2026-11-18 20:00+02');

select is(pg_temp.st(1, '2026-11-18'), 'on_time', '1. 20:00, 6k, nothing owed: D paid');
select is(array[pg_temp.paid(7, '2026-11-17'), pg_temp.paid(7, '2026-11-18')], array[0, 6000],
  '7. 20:00, 6k, D-1 unpaid (now arrears): D paid; arrears stays at 6k');
select is((select paid_by_cutoff from public.v_dues where vehicle_id = pg_temp.v(7) and due_date = '2026-11-17'),
  0, '7. ... and D-1 counts as a missed day');
select is(array[pg_temp.st(8, '2026-11-17'), pg_temp.st(8, '2026-11-18')], array['missed', 'on_time'],
  '8. 20:00, 12k, D unpaid, 6k arrears: D paid; arrears cleared, D-1 stays missed (nothing by 14:00)');
select is((select credit from public.v_vehicle_today where vehicle_id = pg_temp.v(9)), 6000,
  '9. 20:00, 6k, D already paid: 6k credit');
select is(array[pg_temp.paid(10, '2026-11-18')], array[3000], '10. 20:00, 3k, D unpaid: D partly paid');
select is(array[pg_temp.paid(14, '2026-11-15'), pg_temp.paid(14, '2026-11-16'), pg_temp.paid(14, '2026-11-17'),
                 pg_temp.paid(14, '2026-11-18')],
  array[0, 0, 6000, 6000], 'extra money goes to the newest missed day first');

-- ---------------------------------------------------------------- D + 1
set local app.now = '2026-11-19 09:00+02';
select private.tick();
select is(pg_temp.st(9, '2026-11-19'), 'on_time', '9. ... applied to D+1');
select is(pg_temp.st(10, '2026-11-18'), 'partial_open', '10. the remaining 3k is not arrears yet at 09:00 on D+1');
select pg_temp.pay(110, 3000, '2026-11-19 10:00+02');
select is(array[pg_temp.st(110, '2026-11-18'), pg_temp.st(110, '2026-11-19')], array['late', 'open'],
  '10. 3k more before the cutoff completes D (late) before D+1');
set local app.now = '2026-11-19 14:00+02';
select is(pg_temp.st(10, '2026-11-18'), 'partial', '10. at 14:00 on D+1 the remaining 3k becomes arrears');

set local app.now = '2026-11-20 09:00+02';
select private.tick();
select is(array[pg_temp.st(13, '2026-11-19'), pg_temp.st(13, '2026-11-20')], array['rest', 'on_time'],
  'credit skips a rest day and goes to the first future day with a payment due');

-- ----------------------------------------------- moving the cutoff
update public.settings set missed_alert_offset = '0 hours';
select is(array[pg_temp.paid(2, '2026-11-17'), pg_temp.paid(2, '2026-11-18')], array[0, 6000],
  'with the cutoff at midnight there is no grace window: the 03:00 payment fills D');

select * from finish();
rollback;
