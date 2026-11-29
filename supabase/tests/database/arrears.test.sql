-- Late, arrears and "Count for arrears" (20261129000000), with the team's
-- settings: a day is late after midnight and becomes arrears at 14:00 the next
-- day (missed_alert_offset 14 hours). One vehicle per case, 6,000 a day.
-- D is Wed 18 Nov 2026; D-1 Tue 17, D-3 Sun 15, D-5 Fri 13.
-- Run with: npx supabase@3.0.0 test db
begin;
create extension if not exists pgtap with schema extensions;
select * from no_plan();

truncate public.alerts, public.allocations, public.payments, public.dues, public.deposits,
  public.devices, public.vehicles, public.members, private.team, private.join_attempts cascade;
update public.settings set missed_alert_offset = '14 hours', deadline_time = '20:00';

create function pg_temp.v(n int) returns uuid language sql as $$
  select ('c1000000-0000-0000-0000-' || lpad(n::text, 12, '0'))::uuid $$;
create function pg_temp.pay(n int, amt int, at timestamptz, arrears boolean default false) returns uuid
language sql as $$
  insert into public.payments (vehicle_id, amount, paid_at, source, for_arrears)
  values (pg_temp.v(n), amt, at, 'cash', arrears) returning id $$;
create function pg_temp.paid(n int, day date) returns int language sql as $$
  select amount_paid from public.dues where vehicle_id = pg_temp.v(n) and due_date = day $$;
create function pg_temp.st(n int, day date) returns text language sql as $$
  select status from public.v_dues where vehicle_id = pg_temp.v(n) and due_date = day $$;
create function pg_temp.today(n int) returns public.v_vehicle_today language sql as $$
  select * from public.v_vehicle_today where vehicle_id = pg_temp.v(n) $$;

set local app.now = '2026-11-13 08:00+02';
insert into public.vehicles (id, driver_name, plate, amount, start_date, rest_weekdays)
select pg_temp.v(n), 'Driver ' || n, 'TB ' || n, 6000, s::date, '{}'
from (values
  (21, '2026-11-17'), (22, '2026-11-17'), (23, '2026-11-17'), (24, '2026-11-13'), (25, '2026-11-17'),
  (125, '2026-11-17'), (26, '2026-11-18'), (27, '2026-11-17'), (28, '2026-11-13'), (29, '2026-11-16'),
  (30, '2026-11-16'), (31, '2026-11-13')
) x(n, s);
select private.tick();

-- Before D, for 24, 28 and 31: D-4, D-2 and D-1 paid on their own day; D-5 and D-3 left unpaid.
-- A tick every morning creates each day's dues before its deadline, as cron does.
set local app.now = '2026-11-14 08:00+02';
select private.tick();
set local app.now = '2026-11-14 18:00+02';
select pg_temp.pay(n, 6000, '2026-11-14 18:00+02') from unnest(array[24, 28, 31]) n;
set local app.now = '2026-11-15 08:00+02';
select private.tick();
set local app.now = '2026-11-16 08:00+02';
select private.tick();
set local app.now = '2026-11-16 18:00+02';
select pg_temp.pay(n, 6000, '2026-11-16 18:00+02') from unnest(array[24, 28, 31]) n;
set local app.now = '2026-11-17 08:00+02';
select private.tick();
set local app.now = '2026-11-17 18:00+02';
select pg_temp.pay(n, 6000, '2026-11-17 18:00+02') from unnest(array[24, 28, 31]) n;

-- ------------------------------------------------------------ late starts at midnight
set local app.now = '2026-11-17 23:59+02';
-- Since 0.9.1 on time means by the 20:00 deadline (Settings), not by midnight.
select pg_temp.pay(23, 6000, '2026-11-17 20:00:00+02');
select is(pg_temp.st(23, '2026-11-17'), 'on_time', 'paid at exactly the 20:00:00 deadline: on time');
update public.payments set paid_at = '2026-11-17 20:00:01+02' where vehicle_id = pg_temp.v(23);
select is(pg_temp.st(23, '2026-11-17'), 'late', 'paid one second after the deadline: late');
update public.payments set paid_at = '2026-11-17 23:59:59+02' where vehicle_id = pg_temp.v(23);
select is(pg_temp.st(23, '2026-11-17'), 'late', 'paid at 23:59:59 on its own day: late');
update public.payments set paid_at = '2026-11-18 00:00:00+02' where vehicle_id = pg_temp.v(23);
select is(pg_temp.st(23, '2026-11-17'), 'late', 'paid at midnight: still late (before Day missed at)');
update public.payments set deleted_at = now() where vehicle_id = pg_temp.v(23);

-- ------------------------------------------------- 03:00 on D (D-1 still in its grace window)
set local app.now = '2026-11-18 01:00+02';
select private.tick();
set local app.now = '2026-11-18 03:00+02';
select pg_temp.pay(21, 3000, '2026-11-18 03:00+02');
select is(array[pg_temp.paid(21, '2026-11-17'), pg_temp.paid(21, '2026-11-18')], array[3000, 0],
  'partial late: 3k at 03:00 with D-1 unpaid goes to D-1, not D');
select is(array[pg_temp.st(21, '2026-11-17'), pg_temp.st(21, '2026-11-18')], array['partial_open', 'open'],
  'partial late: D-1 is part paid and still open until 14:00; D untouched');

-- 29 and 30: D-2 is arrears (its 14:00 has passed), D-1 is not yet.
select pg_temp.pay(29, 6000, '2026-11-18 03:00+02', true);
select pg_temp.pay(30, 6000, '2026-11-18 03:00+02');
select is(array[pg_temp.paid(29, '2026-11-16'), pg_temp.paid(29, '2026-11-17')], array[6000, 0],
  'Count for arrears at 03:00: the arrears day D-2 first, not D-1 in its grace window');
select is(array[pg_temp.paid(30, '2026-11-16'), pg_temp.paid(30, '2026-11-17')], array[0, 6000],
  'the same payment placed automatically fills D-1 (grace) first');

-- -------------------------------------------------- the cutoff: exactly 14:00:00 on D
set local app.now = '2026-11-18 13:59:59+02';
select pg_temp.pay(23, 6000, '2026-11-18 13:59:59+02');
select is(array[pg_temp.paid(23, '2026-11-17'), pg_temp.paid(23, '2026-11-18')], array[6000, 0],
  'sent at 13:59:59: still inside the grace window, fills D-1 (late, not missed)');
select is(pg_temp.st(22, '2026-11-17'), 'open', 'at 13:59:59 an unpaid D-1 is still open');

set local app.now = '2026-11-18 14:00:00+02';
select is(pg_temp.st(22, '2026-11-17'), 'missed', 'at exactly 14:00:00 D-1 is arrears (missed)');
select pg_temp.pay(22, 6000, '2026-11-18 14:00:00+02');
select is(array[pg_temp.paid(22, '2026-11-17'), pg_temp.paid(22, '2026-11-18')], array[0, 6000],
  'sent at exactly 14:00:00: no grace, so it pays D and D-1 stays in arrears');
select is((select paid_by_cutoff from public.v_dues where vehicle_id = pg_temp.v(22) and due_date = '2026-11-17'),
  0, '... and D-1 counts as a missed day');
-- Paid in full at exactly 14:00:00 ("Day missed at"): too late, missed, cleared then.
update public.payments set for_date = '2026-11-17' where vehicle_id = pg_temp.v(22);
select is(array[(select status from public.v_dues where vehicle_id = pg_temp.v(22) and due_date = '2026-11-17'),
                (select arrears_cleared_at::text from public.v_dues where vehicle_id = pg_temp.v(22) and due_date = '2026-11-17')],
  array['missed', '2026-11-18 12:00:00+00'], 'paid in full at exactly 14:00:00: missed, arrears cleared at 14:00');
update public.payments set for_date = null where vehicle_id = pg_temp.v(22);
select is((select status from public.v_dues where vehicle_id = pg_temp.v(23) and due_date = '2026-11-17'), 'late',
  'paid in full at 13:59:59: late, not missed');
select private.tick();
select is((select count(*)::int from public.alerts where vehicle_id = pg_temp.v(22) and type = 'missed_day'), 1,
  'the Day missed alert can fire at exactly 14:00:00');
select is(pg_temp.st(21, '2026-11-17'), 'partial', 'partial late: at 14:00 the missing 3k of D-1 is arrears (partial, not missed)');
select is((select paid_by_cutoff from public.v_dues where vehicle_id = pg_temp.v(21) and due_date = '2026-11-17'),
  3000, 'partial late: D-1 is not a missed day, 3k reached it before 14:00');

-- ------------------------------------------- the arrears tag while D is unpaid
set local app.now = '2026-11-18 15:00+02';
select is(array[(pg_temp.today(27)).current_paid, (pg_temp.today(27)).overdue], array[0, 6000],
  'arrears tag: D unpaid, and 6k owed from earlier');
select is((pg_temp.today(27)).oldest_unpaid, '2026-11-17'::date, 'arrears tag: owed since D-1');

-- ------------------------------------------------------------------ 20:00 on D
set local app.now = '2026-11-18 20:00+02';
select pg_temp.pay(24, 12000, '2026-11-18 20:00+02');
select is(array[pg_temp.paid(24, '2026-11-13'), pg_temp.paid(24, '2026-11-15'), pg_temp.paid(24, '2026-11-18')],
  array[0, 6000, 6000], 'arrears on D-3 and D-5: after D, the newest (D-3) first');
select pg_temp.pay(24, 6000, '2026-11-18 20:30+02');
select is(pg_temp.paid(24, '2026-11-13'), 6000, '... and the next 6k pays D-5');

select pg_temp.pay(25, 12000, '2026-11-18 20:00+02');
select is(array[pg_temp.paid(25, '2026-11-17'), pg_temp.paid(25, '2026-11-18')], array[6000, 6000],
  'extra money while arrears exist pays the arrears');
select is((pg_temp.today(25)).credit, 0, '... not credit');
select pg_temp.pay(125, 18000, '2026-11-18 20:00+02');
select is((pg_temp.today(125)).credit, 6000, 'only what is left after the arrears is credit');

-- Count for arrears: all arrears, oldest first, then today, then credit.
select pg_temp.pay(28, 12000, '2026-11-18 20:00+02', true);
select is(array[pg_temp.paid(28, '2026-11-13'), pg_temp.paid(28, '2026-11-15'), pg_temp.paid(28, '2026-11-18')],
  array[6000, 6000, 0], 'Count for arrears, 12k: clears D-5 and D-3 (oldest first); D stays pending');
select is(pg_temp.st(28, '2026-11-18'), 'open', '... D is still open (due by 14:00 tomorrow)');
update public.payments set for_date = '2026-11-15' where vehicle_id = pg_temp.v(28) and paid_at = '2026-11-18 20:00+02';
select is(array[pg_temp.paid(28, '2026-11-13'), pg_temp.paid(28, '2026-11-15'), pg_temp.paid(28, '2026-11-18')],
  array[0, 6000, 6000], 'picking one arrears day (D-3) pays that day first');
select is((select for_arrears from public.payments where vehicle_id = pg_temp.v(28) and paid_at = '2026-11-18 20:00+02'),
  false, 'picking a day turns "oldest arrears first" off');
update public.payments set for_date = null, for_arrears = true
where vehicle_id = pg_temp.v(28) and paid_at = '2026-11-18 20:00+02';
select is(array[pg_temp.paid(28, '2026-11-13'), pg_temp.paid(28, '2026-11-15'), pg_temp.paid(28, '2026-11-18')],
  array[6000, 6000, 0], 'turning it back on: both arrears days again');
update public.payments set for_arrears = false where vehicle_id = pg_temp.v(28) and paid_at = '2026-11-18 20:00+02';
select is(array[pg_temp.paid(28, '2026-11-13'), pg_temp.paid(28, '2026-11-15')], array[0, 6000],
  'Place automatically: newest missed day (D-3) first again');

select pg_temp.pay(31, 3000, '2026-11-18 20:00+02', true);
select is(array[pg_temp.paid(31, '2026-11-13'), pg_temp.paid(31, '2026-11-18')], array[3000, 0],
  'Count for arrears with less than a day: all of it to the oldest arrears day');
select pg_temp.pay(31, 21000, '2026-11-18 20:30+02', true);
select is(array[pg_temp.paid(31, '2026-11-13'), pg_temp.paid(31, '2026-11-15'), pg_temp.paid(31, '2026-11-18')],
  array[6000, 6000, 6000], 'Count for arrears, 21k more: the rest of D-5, then D-3, then D');
select is((pg_temp.today(31)).credit, 6000, '... and what is left is credit');

-- 42k on top of a paid D: seven days of credit, paid off as the days come.
select pg_temp.pay(26, 6000, '2026-11-18 10:00+02');
select pg_temp.pay(26, 42000, '2026-11-18 20:00+02');
select is((pg_temp.today(26)).credit, 42000, '42k with D paid and nothing owed: 42k credit');

set local app.now = '2026-11-25 09:00+02';
select private.tick();
select is((select count(*)::int from public.v_dues where vehicle_id = pg_temp.v(26)
           and due_date between '2026-11-19' and '2026-11-25' and status = 'on_time'), 7,
  '... which pays the next 7 days (D+1 to D+7) on time');
select is((pg_temp.today(26)).credit, 0, '... and is then used up');

set local app.now = '2026-11-26 09:00+02';
select private.tick();
select is(pg_temp.st(26, '2026-11-26'), 'open', 'D+8 is due as normal');

select * from finish();
rollback;
