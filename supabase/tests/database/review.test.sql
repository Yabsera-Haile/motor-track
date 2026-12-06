-- FT Id on manual payments, "Maybe counted twice" alerts, and payments typed
-- in from SMS the Reader couldn't read. Run with: npx supabase@3.0.0 test db
begin;
create extension if not exists pgtap with schema extensions;
select * from no_plan();

truncate public.alerts, public.allocations, public.payments, public.dues, public.deposits,
  public.devices, public.vehicles, public.members, private.team, private.join_attempts cascade;

set local app.now = '2026-11-27 22:00+02';
select private.set_team_code('test-team-code');

insert into public.vehicles (id, driver_name, plate, phone, momo_usernames, amount, start_date) values
  ('00000000-0000-0000-0000-0000000000b1', 'Jean', 'RD 101 A', '0788000247', array['Jean HABIMANA'], 6000, '2026-11-20'),
  ('00000000-0000-0000-0000-0000000000b2', 'Eric', 'RD 202 B', '0788000318', array['Eric NSENGIYUMVA'], 6000, '2026-11-20');

insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000c1');
set local request.jwt.claims = '{"sub":"00000000-0000-0000-0000-0000000000c1","role":"authenticated"}';
select is(public.join_team('test-team-code', 'Aline') ->> 'ok', 'true', 'Aline joins');
-- Since 0.9.0 "I'm new" makes a manager; an owner promotes (here: straight in the database).
select set_config('app.team_change', 'on', true); update public.members set role = 'member' where name = 'Aline'; select set_config('app.team_change', 'off', true);
set local role authenticated;

-- ---- FT Id on manual payments ----

insert into public.payments (vehicle_id, amount, paid_at, source, tx_id)
values ('00000000-0000-0000-0000-0000000000b1', 6000, '2026-11-27 20:40+02', 'cash', '  48907645193 ');
select is((select tx_id from public.payments where amount = 6000 and source = 'cash'), '48907645193',
  'a manual payment keeps its FT Id, trimmed');

insert into public.payments (vehicle_id, amount, paid_at, source, tx_id)
values ('00000000-0000-0000-0000-0000000000b1', 2000, '2026-11-26 10:00+02', 'other', '   ');
select is((select tx_id from public.payments where amount = 2000), null, 'a blank FT Id is stored as none');

select is(public.ingest_momo_payment(6000, '2026-11-27 20:38:48+02', 'Jean HABIMANA', '*********247', '48907645193') ->> 'status',
  'duplicate', 'the Reader skips an SMS whose FT Id was typed in by hand');
select is((select count(*)::int from public.payments where vehicle_id = '00000000-0000-0000-0000-0000000000b1' and amount = 6000), 1,
  'so the money counts once');

select throws_ok(
  $$insert into public.payments (vehicle_id, amount, paid_at, source, tx_id)
    values ('00000000-0000-0000-0000-0000000000b2', 6000, '2026-11-27 21:00+02', 'cash', '48907645193')$$,
  '23505', null, 'an FT Id already recorded can''t be typed in again');

-- ---- Maybe counted twice ----

-- Cash typed in for Eric without FT Id, then the MoMo SMS arrives.
insert into public.payments (vehicle_id, amount, paid_at, source)
values ('00000000-0000-0000-0000-0000000000b2', 6000, '2026-11-27 20:30+02', 'cash');

create temp table r1 as
select public.ingest_momo_payment(6000, '2026-11-27 20:27:03+02', 'Eric NSENGIYUMVA', null, '48907312265') as res;
select is((select res ->> 'status' from r1), 'inserted', 'the MoMo payment is still stored');
select is((select (res ->> 'possible_duplicate')::uuid from r1),
  (select id from public.payments where vehicle_id = '00000000-0000-0000-0000-0000000000b2' and source = 'cash'),
  'ingest points at the cash payment it looks like');
select is((select count(*)::int from public.alerts where type = 'possible_duplicate' and resolved_at is null), 1,
  'a Maybe counted twice alert is raised');
select ok((select push from public.alerts where type = 'possible_duplicate'), 'a recent one notifies');
select matches((select body from public.alerts where type = 'possible_duplicate'),
  '^RD 202 B · Eric: MoMo 6,000 RWF at 20:27 looks like the cash payment Aline recorded for Fri 27 Nov 20:30',
  'the alert says which payments');

select is(public.ingest_momo_payment(6000, '2026-11-27 21:05+02', 'Eric NSENGIYUMVA', null, 'FT-E2') ->> 'possible_duplicate',
  null, 'a manual payment is only flagged once');
select is(public.ingest_momo_payment(5000, '2026-11-27 21:10+02', 'Eric NSENGIYUMVA', null, 'FT-E3') ->> 'possible_duplicate',
  null, 'a different amount is not flagged');

insert into public.payments (vehicle_id, amount, paid_at, source)
values ('00000000-0000-0000-0000-0000000000b1', 4000, '2026-11-26 07:00+02', 'cash');
select is(public.ingest_momo_payment(4000, '2026-11-27 07:30+02', 'Jean HABIMANA', '*********247', 'FT-J2') ->> 'possible_duplicate',
  null, 'more than 12 hours apart is not flagged');

-- An old SMS from a catch-up import is flagged without a notification.
insert into public.payments (vehicle_id, amount, paid_at, source)
values ('00000000-0000-0000-0000-0000000000b1', 3000, '2026-11-21 09:00+02', 'cash');
select isnt(public.ingest_momo_payment(3000, '2026-11-21 09:15+02', 'Jean HABIMANA', '*********247', 'FT-J3') ->> 'possible_duplicate',
  null, 'an old one is flagged too');
select ok(not (select push from public.alerts where data ->> 'tx_id' = 'FT-J3'), 'but quietly');

-- Removing either payment settles it; Both are real settles it too.
update public.payments set deleted_at = now()
where vehicle_id = '00000000-0000-0000-0000-0000000000b2' and source = 'cash';
select isnt((select resolved_at from public.alerts where data ->> 'tx_id' = '48907312265'), null,
  'removing the cash payment resolves the alert');

select public.keep_both_payments((select id from public.alerts where data ->> 'tx_id' = 'FT-J3'));
select isnt((select resolved_at from public.alerts where data ->> 'tx_id' = 'FT-J3'), null,
  'Both are real resolves the alert');

-- ---- Payments typed in from SMS the Reader couldn't read ----

-- The name in the SMS isn't one of the bike's usernames, so matching by name fails.
select is(public.ingest_momo_payment(6000, '2026-11-27 19:00+02', 'XXX NSENGIYUMVA', null, '48900000001') ->> 'status',
  'unmatched', 'an unknown name is not matched');
-- Adding the SMS name to the driver is for owners (0.11.0), checked here, not only in the app.
select is(public.ingest_reviewed_payment('00000000-0000-0000-0000-0000000000b2', 6000, '2026-11-27 19:00+02',
  'XXX NSENGIYUMVA', null, '48900000001', true) ->> 'status', 'not_owner', 'a member can''t add the SMS name');
select is((select count(*)::int from public.payments where tx_id = '48900000001'), 0, '... and nothing is stored');
reset role;
select set_config('app.team_change', 'on', true); update public.members set role = 'owner' where name = 'Aline'; select set_config('app.team_change', 'off', true);
set local role authenticated;
select is(public.ingest_reviewed_payment('00000000-0000-0000-0000-0000000000b2', 6000, '2026-11-27 19:00+02',
  'XXX NSENGIYUMVA', null, '48900000001', true) ->> 'status', 'inserted', 'the team picks the bike');
select is((select source::text from public.payments where tx_id = '48900000001'), 'momo', 'it is stored as MoMo');
select is((select momo_usernames from public.vehicles where id = '00000000-0000-0000-0000-0000000000b2'),
  array['Eric NSENGIYUMVA', 'XXX NSENGIYUMVA'], 'the SMS name is added as a username');
select is(public.ingest_momo_payment(6000, '2026-11-27 19:30+02', 'xxx nsengiyumva', null, '48900000002') ->> 'status',
  'inserted', 'next time the name matches by itself');
select is(public.ingest_reviewed_payment('00000000-0000-0000-0000-0000000000b2', 6000, '2026-11-27 19:00+02',
  'XXX NSENGIYUMVA', null, '48900000001', true) ->> 'status', 'duplicate', 'a reviewed SMS is only counted once');
select is(public.ingest_reviewed_payment('00000000-0000-0000-0000-0000000000b2', 6000, '2026-11-27 19:00+02',
  'XXX NSENGIYUMVA', null, '  ', false) ->> 'status', 'invalid', 'an FT Id is required');
select is(public.ingest_reviewed_payment('00000000-0000-0000-0000-0000000000b2', 6000, '2026-11-10 19:00+02',
  'XXX NSENGIYUMVA', null, '48900000003', false) ->> 'status', 'before_start', 'before the bike started is refused');
select is((select momo_usernames from public.vehicles where id = '00000000-0000-0000-0000-0000000000b2'),
  array['Eric NSENGIYUMVA', 'XXX NSENGIYUMVA'], 'a name is not added twice');

reset role;
set local role anon;
set local request.jwt.claims = '{"role":"anon"}';
select throws_ok(
  $$select public.ingest_reviewed_payment('00000000-0000-0000-0000-0000000000b2', 6000, '2026-11-27 19:00+02', 'X', null, 'FT-X')$$,
  '42501', null, 'the publishable key alone can''t upload reviewed payments');
reset role;

select * from finish();
rollback;
