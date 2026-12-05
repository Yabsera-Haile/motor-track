-- Importing M-Money SMS again after a vehicle was deleted by mistake and
-- registered again. Run with: npx supabase@3.0.0 test db
begin;
create extension if not exists pgtap with schema extensions;
select * from no_plan();

truncate public.alerts, public.allocations, public.payments, public.dues, public.deposits,
  public.devices, public.vehicles, public.members, private.team, private.join_attempts cascade;

set local app.now = '2026-11-03 09:00+02';
select private.set_team_code('test-team-code');

insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000c1');
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000c1","role":"authenticated"}';
select is(public.join_team('test-team-code', 'Aline') ->> 'ok', 'true', 'Aline joins');
-- Since 0.9.0 "I'm new" makes a manager; an owner promotes (here: straight in the database).
select set_config('app.team_change', 'on', true); update public.members set role = 'member' where name = 'Aline'; select set_config('app.team_change', 'off', true);

-- The first registration, with two MoMo payments and one removed by hand.
insert into public.vehicles (id, driver_name, plate, phone, momo_usernames, amount, start_date)
values ('00000000-0000-0000-0000-0000000000a1', 'Jean', 'RA 100 A', '0788000111', array['Xxx HABIMANA'], 6000, '2026-11-01');

select is(public.ingest_momo_payment(6000, '2026-11-01 18:00+02', 'Xxx HABIMANA', '*********111', 'FT-1') ->> 'status',
  'inserted', 'first payment recorded');
select is(public.ingest_momo_payment(6000, '2026-11-02 18:00+02', 'Xxx HABIMANA', '*********111', 'FT-2') ->> 'status',
  'inserted', 'second payment recorded');
select is(public.ingest_momo_payment(500, '2026-11-02 19:00+02', 'Xxx HABIMANA', '*********111', 'FT-3') ->> 'status',
  'inserted', 'a third payment recorded');
update public.payments set deleted_at = now() where tx_id = 'FT-3';

-- Deleted by mistake.
update public.vehicles set deleted_at = now(), is_active = false where id = '00000000-0000-0000-0000-0000000000a1';
select is((select held from public.v_member_balances where name = 'Aline'), 0,
  'a deleted vehicle''s money leaves the held balance');

-- Registered again, first with today's date as the start.
insert into public.vehicles (id, driver_name, plate, phone, momo_usernames, amount, start_date)
values ('00000000-0000-0000-0000-0000000000a2', 'Jean', 'RA 100 A', '0788000111', array['Xxx HABIMANA'], 6000, '2026-11-03');

select is(public.ingest_momo_payment(6000, '2026-11-01 18:00+02', 'Xxx HABIMANA', '*********111', 'FT-1') ->> 'status',
  'before_start', 'a payment from before the new start date is still skipped');
select is((select vehicle_id from public.payments where tx_id = 'FT-1'), '00000000-0000-0000-0000-0000000000a1'::uuid,
  'and stays with the deleted vehicle');

update public.vehicles set start_date = '2026-11-01' where id = '00000000-0000-0000-0000-0000000000a2';

select is(public.ingest_momo_payment(6000, '2026-11-01 18:00+02', 'Xxx HABIMANA', '*********111', 'FT-1')
           - 'driver_id' - 'assignment_id',
  jsonb_build_object('status', 'inserted', 'moved', true,
                     'payment_id', (select id from public.payments where tx_id = 'FT-1'),
                     'vehicle_id', '00000000-0000-0000-0000-0000000000a2'::uuid, 'plate', 'RA 100 A',
                     'possible_duplicate', null),
  'importing it again moves it from the deleted vehicle');
select is(public.ingest_momo_payment(6000, '2026-11-02 18:00+02', 'Xxx HABIMANA', '*********111', 'FT-2') ->> 'status',
  'inserted', 'so does the second one');

select is((select count(*)::int from public.payments where tx_id in ('FT-1', 'FT-2')), 2, 'still one row per FT Id');
select is((select count(*)::int from public.payments where vehicle_id = '00000000-0000-0000-0000-0000000000a2'), 2,
  'both payments now belong to the new vehicle');
select is((select array_agg(due_date order by due_date) from public.dues
           where vehicle_id = '00000000-0000-0000-0000-0000000000a2' and amount_paid = amount_due),
  array['2026-11-01', '2026-11-02']::date[], 'they pay the new vehicle''s 1 and 2 Nov');
select is((select coalesce(sum(a.amount), 0)::int from public.allocations a join public.dues d on d.id = a.due_id
           where d.vehicle_id = '00000000-0000-0000-0000-0000000000a1'), 0, 'nothing is left allocated to the deleted vehicle');
select is((select held from public.v_member_balances where name = 'Aline'), 12000,
  'the money counts in the held balance again, still with the same member');
select is((select count(*)::int from public.alerts), 0, 'moving old payments sends no alert');

select is(public.ingest_momo_payment(6000, '2026-11-01 18:00+02', 'Xxx HABIMANA', '*********111', 'FT-1') ->> 'status',
  'duplicate', 'once on a live vehicle, the same SMS is a duplicate again');
select is(public.ingest_momo_payment(500, '2026-11-02 19:00+02', 'Xxx HABIMANA', '*********111', 'FT-3') ->> 'status',
  'duplicate', 'a payment removed by hand stays removed');
select ok((select deleted_at is not null and vehicle_id = '00000000-0000-0000-0000-0000000000a1'
           from public.payments where tx_id = 'FT-3'), 'and stays where it was');

-- A payment on another live vehicle is never taken.
insert into public.vehicles (id, driver_name, plate, phone, momo_usernames, amount, start_date)
values ('00000000-0000-0000-0000-0000000000a3', 'Eric', 'RB 200 B', '0788000222', array['Eric MUGISHA'], 6000, '2026-11-01');
select is(public.ingest_momo_payment(6000, '2026-11-02 15:00+02', 'Eric MUGISHA', '*********222', 'FT-9') ->> 'status',
  'inserted', 'another bike''s payment');
select is(public.ingest_momo_payment(6000, '2026-11-02 15:00+02', 'Xxx HABIMANA', '*********111', 'FT-9') ->> 'status',
  'duplicate', 'the same FT Id from another sender name does not move it');
select is((select vehicle_id from public.payments where tx_id = 'FT-9'), '00000000-0000-0000-0000-0000000000a3'::uuid,
  'it stays with its live vehicle');

select * from finish();
rollback;
