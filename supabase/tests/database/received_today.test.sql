-- Home's "Collected today" = v_vehicle_today.received_today (20261211000000): every
-- payment received today on the bike, from any driver, and the Payments page's
-- split of it (for today's days / for earlier days / extra) adds up to it.
--
-- Made-up data. Daily bikes at 6,000, no rest days, Day missed time 07:00 next day.
-- Today is Sun 6 Dec 2026.
--   bike 1 TD 101 A  Alice   from Sat 5 Dec: 6,000 at 03:00 (Sat's grace window),
--                            12,000 at 18:00 (Sun + 6,000 extra)
--   bike 2 TD 912 S  Didier  20–29 Nov, left owing; Bea from 30 Nov
--                            Bea 6,000 at 09:00 (Sun); Didier 6,000 at 10:00 (arrears)
--   bike 3 TD 300 C  Tom     deleted by mistake; a payment today isn't counted
-- Run with: npx supabase@3.0.0 test db
begin;
create extension if not exists pgtap with schema extensions;
select * from no_plan();

truncate public.alerts, public.allocations, public.payments, public.dues, public.deposits, public.excused_days,
  public.team_requests, public.team_log, public.devices, public.vehicles, public.drivers, public.assignment_log,
  public.members, private.team, private.join_attempts cascade;
update public.settings set missed_alert_offset = '7 hours', deadline_time = '20:00', payment_push = false;

create function pg_temp.v(n int) returns uuid language sql as $$
  select ('d2000000-0000-0000-0000-' || lpad(n::text, 12, '0'))::uuid $$;
create function pg_temp.at(ts text) returns void language sql as $$
  select set_config('app.now', ts || '+02', true) $$;
create function pg_temp.asg(nm text, n int) returns uuid language sql as $$
  select a.id from public.assignments a join public.drivers d on d.id = a.driver_id
  where d.name = nm and a.vehicle_id = pg_temp.v(n) $$;
create function pg_temp.pay(n int, amt int, ts text, asg uuid default null) returns uuid language sql as $$
  insert into public.payments (vehicle_id, amount, paid_at, source, assignment_id)
  values (pg_temp.v(n), amt, (ts || '+02')::timestamptz, 'cash', asg) returning id $$;

select pg_temp.at('2026-11-20 07:00');
select private.set_team_code('test-team-code');
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000c1');
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000c1","role":"authenticated"}', true);
select public.join_team('test-team-code', 'Aline');
select set_config('request.jwt.claims', '', true);
update public.members set role = 'owner' where name = 'Aline';
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000c1","role":"authenticated"}', true);

insert into public.vehicles (id, driver_name, plate, phone, momo_usernames, amount, start_date)
values (pg_temp.v(2), 'Didier', 'TD 912 S', '0788000222', array['Didier MUGISHA'], 6000, '2026-11-20'),
       (pg_temp.v(3), 'Tom', 'TD 300 C', '0788000333', array['Tom GASANA'], 6000, '2026-11-20');

select pg_temp.at('2026-11-30 07:00');
select is(public.change_driver(pg_temp.v(2), '2026-11-30', p_name => 'Bea', p_phone => '0788000444') ->> 'status', 'ok',
  'Bea takes TD 912 S from 30 Nov; Didier leaves owing his days');

select pg_temp.at('2026-12-05 07:00');
insert into public.vehicles (id, driver_name, plate, phone, momo_usernames, amount, start_date)
values (pg_temp.v(1), 'Alice', 'TD 101 A', '0788000111', array['Alice UWASE'], 6000, '2026-12-05');

-- Sunday's payments.
select pg_temp.at('2026-12-06 20:30');
select private.tick();
select pg_temp.pay(1, 6000, '2026-12-06 03:00');
select pg_temp.pay(2, 6000, '2026-12-06 09:00');
select pg_temp.pay(2, 6000, '2026-12-06 10:00', pg_temp.asg('Didier', 2));
select pg_temp.pay(1, 12000, '2026-12-06 18:00');
select pg_temp.pay(3, 6000, '2026-12-06 11:00');
-- Yesterday's money, which isn't today's.
select pg_temp.pay(2, 6000, '2026-12-05 18:00');
update public.vehicles set deleted_at = now(), is_active = false where id = pg_temp.v(3);

-- ------------------------------------------------------------ the card
select is((select received_today from public.v_vehicle_today where vehicle_id = pg_temp.v(1)), 18000,
  'TD 101 A received 18,000 today (the 03:00 payment for Saturday included)');
select is((select (sent_today, received_today) from public.v_vehicle_today where vehicle_id = pg_temp.v(2)),
  (6000, 12000), 'TD 912 S: Bea sent 6,000 and Didier paid back 6,000; received_today counts both');
select is(
  (select sum(t.received_today)::int from public.v_vehicle_today t
   join public.vehicles v on v.id = t.vehicle_id where v.deleted_at is null),
  (select sum(p.amount)::int from public.payments p join public.vehicles v on v.id = p.vehicle_id
   where v.deleted_at is null and p.deleted_at is null and private.local_date(p.paid_at) = '2026-12-06'),
  'Collected today = every payment received today on a bike that is not deleted (30,000)');
select is(
  (select sum(t.received_today)::int from public.v_vehicle_today t
   join public.vehicles v on v.id = t.vehicle_id where v.deleted_at is null), 30000, '... which is 30,000');

-- A removed payment leaves the card.
update public.payments set deleted_at = now() where amount = 12000;
select is((select received_today from public.v_vehicle_today where vehicle_id = pg_temp.v(1)), 6000,
  'a removed payment is no longer counted');
update public.payments set deleted_at = null where amount = 12000;

-- ------------------------------------------------------------ the page's split
-- The same rule as DayPayment in the app: a day whose period has today = for
-- today's days; an earlier day = for earlier days; the rest = extra.
create temp table split as
select p.id, p.amount, p.paid_at, p.assignment_id,
       coalesce(sum(al.amount) filter (where du.period_start <= '2026-12-06' and du.due_date >= '2026-12-06'), 0)::int
         as for_today,
       coalesce(sum(al.amount) filter (where du.due_date < '2026-12-06'), 0)::int as for_earlier,
       (p.amount - coalesce(sum(al.amount), 0) + coalesce(sum(al.amount) filter (where du.period_start > '2026-12-06'), 0))::int
         as extra
from public.payments p
join public.vehicles v on v.id = p.vehicle_id and v.deleted_at is null
left join public.allocations al on al.payment_id = p.id
left join public.dues du on du.id = al.due_id
where p.deleted_at is null and private.local_date(p.paid_at) = '2026-12-06'
group by p.id;

select is((select (sum(for_today), sum(for_earlier), sum(extra))::text from split), '(12000,12000,6000)',
  'for today''s days 12,000 · for earlier days 12,000 · extra 6,000');
select is((select sum(for_today + for_earlier + extra)::int from split),
  (select sum(t.received_today)::int from public.v_vehicle_today t
   join public.vehicles v on v.id = t.vehicle_id where v.deleted_at is null),
  'the three parts add up to the card''s Collected today');
select is((select count(*)::int from split where for_today + for_earlier + extra <> amount), 0,
  'and each payment''s parts add up to its amount');

-- The 03:00 payment: received Sunday, counted for Saturday (before Saturday's 07:00 cutoff).
select is((select array_agg(du.due_date) from public.allocations al join public.dues du on du.id = al.due_id
           join public.payments p on p.id = al.payment_id where p.paid_at = '2026-12-06 03:00+02'),
  array['2026-12-05'::date], 'the payment after midnight paid Saturday');
select ok((select p.paid_at < private.at_local('2026-12-06', time '00:00') + s.missed_alert_offset
           from public.payments p, public.settings s where p.paid_at = '2026-12-06 03:00+02'),
  '... inside Saturday''s grace window, so the page labels it "for Sat 5 Dec"');
select is((select private.local_date(paid_at) from public.payments where paid_at = '2026-12-06 03:00+02'),
  '2026-12-06'::date, '... and lists it on Sunday, the day it came');

-- Didier's payment: his own (ended) assignment, an earlier day, and he no longer drives the bike.
select is((select (a.end_date < '2026-12-06', du.due_date < '2026-12-06', du.assignment_id = a.id)::text
           from public.payments p join public.assignments a on a.id = p.assignment_id
           join public.allocations al on al.payment_id = p.id join public.dues du on du.id = al.due_id
           where p.paid_at = '2026-12-06 10:00+02'),
  '(t,t,t)', 'the former driver''s payment paid one of his own earlier days (shown with the former tag)');

select * from finish();
rollback;
