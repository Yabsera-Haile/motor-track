-- The manager role, approvals and team management (20261201000000).
-- Aline and Bob are owners, Kevin a member, Grace a manager; one phone is
-- signed in but on no team. One bike at 6,000 a day from Mon 16 Nov 2026.
-- Run with: npx supabase@3.0.0 test db
begin;
create extension if not exists pgtap with schema extensions;
select * from no_plan();

truncate public.alerts, public.allocations, public.payments, public.dues, public.deposits, public.excused_days,
  public.team_requests, public.team_log, public.devices, public.vehicles, public.members,
  private.team, private.join_attempts cascade;
update public.settings set missed_alert_offset = '14 hours', deadline_time = '20:00';

create function pg_temp.as_phone(n int) returns void language sql as $$
  select set_config('request.jwt.claims',
    '{"sub":"00000000-0000-0000-0000-0000000000c' || n || '","role":"authenticated"}', true) $$;
create function pg_temp.uid(n int) returns uuid language sql as $$
  select ('00000000-0000-0000-0000-0000000000c' || n)::uuid $$;
create function pg_temp.mid(nm text) returns uuid language sql as $$ select id from public.members where name = nm $$;
-- Rows a phone can read from a table or view, under the app's own database role.
create function pg_temp.visible(n int, rel text) returns int language plpgsql as $$
declare c int;
begin
  perform pg_temp.as_phone(n);
  set local role authenticated;
  execute format('select count(*) from %s', rel) into c;
  reset role;
  return c;
end $$;

set local app.now = '2026-11-16 08:00+02';
select private.set_team_code('test-team-code');
insert into auth.users (id) select pg_temp.uid(n) from generate_series(1, 9) n;
select pg_temp.as_phone(1); select public.join_team('test-team-code', 'Aline');
select pg_temp.as_phone(2); select public.join_team('test-team-code', 'Bob');
select pg_temp.as_phone(3); select public.join_team('test-team-code', 'Kevin');
select pg_temp.as_phone(4);
select is(public.join_team('test-team-code', 'Grace') -> 'member' ->> 'role', 'manager', '"I''m new" makes a manager');
select is((select count(*)::int from public.members where role <> 'manager'), 0, 'everyone who joins starts as a manager');

-- The owners are set once from the SQL editor (no signed-in user).
select set_config('request.jwt.claims', '', true);
update public.members set role = 'owner' where name in ('Aline', 'Bob');
update public.members set role = 'member' where name = 'Kevin';
update public.devices set fcm_token = 'tok-' || (select lower(name) from public.members m where m.id = member_id);

insert into public.vehicles (id, driver_name, plate, phone, amount, start_date)
values ('b1000000-0000-0000-0000-000000000001', 'Eric', 'RD 202 B', '+250788000318', 6000, '2026-11-16');
select private.tick();
select pg_temp.as_phone(3);
insert into public.payments (vehicle_id, amount, paid_at, source)
values ('b1000000-0000-0000-0000-000000000001', 6000, '2026-11-16 18:00+02', 'cash');
set local app.now = '2026-11-17 08:00+02';
select private.tick();
insert into public.payments (vehicle_id, amount, paid_at, source)
values ('b1000000-0000-0000-0000-000000000001', 3000, '2026-11-17 18:00+02', 'cash');
insert into public.deposits (member_id, amount, fee) values (pg_temp.mid('Kevin'), 5000, 0);
set local app.now = '2026-11-18 08:00+02';
select private.tick();
set local app.now = '2026-11-18 20:05+02';
select private.tick();

-- --------------------------------------------- a manager sees no money at all
select is(pg_temp.visible(4, 'public.payments'), 0, 'manager: no payments');
select is(pg_temp.visible(4, 'public.deposits'), 0, 'manager: no deposits');
select is(pg_temp.visible(4, 'public.dues'), 0, 'manager: no dues');
select is(pg_temp.visible(4, 'public.allocations'), 0, 'manager: no allocations');
select is(pg_temp.visible(4, 'public.alerts'), 0, 'manager: no alerts table (amounts in the text)');
select is(pg_temp.visible(4, 'public.vehicles'), 0, 'manager: no vehicles table (the rent is money)');
select is(pg_temp.visible(4, 'public.v_dues'), 0, 'manager: no v_dues');
select is(pg_temp.visible(4, 'public.v_vehicle_today'), 0, 'manager: no v_vehicle_today');
select is(pg_temp.visible(4, 'public.v_member_balances'), 0, 'manager: no balances');
select is(pg_temp.visible(4, 'public.excused_days'), 0, 'manager: no excused-days table');
select is(pg_temp.visible(4, 'public.team_requests'), 0, 'manager: no team requests');
select is(pg_temp.visible(4, 'public.team_log'), 0, 'manager: no team log');
select is(pg_temp.visible(4, 'public.members'), 1, 'manager: only her own member row');
select is(pg_temp.visible(4, 'public.devices'), 1, 'manager: only her own phone');
select is(pg_temp.visible(4, 'public.settings'), 1, 'manager: the settings (deadline, Day missed time)');
select is(pg_temp.visible(3, 'public.payments'), 2, '(a member still sees the payments)');
select is(pg_temp.visible(1, 'public.deposits'), 1, '(and an owner the deposits)');

-- ------------------------------------------- and changes nothing
select pg_temp.as_phone(4);
set local role authenticated;
select throws_ok($$insert into public.payments (vehicle_id, amount, paid_at, source)
  values ('b1000000-0000-0000-0000-000000000001', 6000, now(), 'cash')$$, '42501', null, 'manager: cannot record a payment');
select throws_ok($$insert into public.deposits (member_id, amount, fee) values ((select private.my_member_id()), 1, 0)$$,
  '42501', null, 'manager: cannot record a deposit');
select throws_ok($$insert into public.vehicles (driver_name, plate, amount) values ('X', 'RX 1', 6000)$$,
  '42501', null, 'manager: cannot add a bike');
update public.vehicles set amount = 1 where true;
update public.settings set deadline_time = '06:00' where true;
reset role;
select is((select amount from public.vehicles), 6000, 'manager: an update to a bike changes nothing');
select is((select deadline_time from public.settings), '20:00'::time, 'manager: nor the settings');
select is(public.ingest_momo_payment(6000, now(), 'Eric', null, 'FT-9') ->> 'status', 'not_a_member', 'manager: no MoMo import');
select is(public.excuse_days('b1000000-0000-0000-0000-000000000001', '2026-11-18', '2026-11-18', 'sick') ->> 'status',
  'not_owner', 'manager: cannot excuse a day');
select throws_ok($$select public.enable_reader('M-Money')$$, '42501', null, 'manager: cannot be the Reader');
select is(public.send_test_push() ->> 'error', 'not_a_member', 'manager: no test push (Settings)');
select is(public.set_member_role(pg_temp.mid('Grace'), 'owner') ->> 'status', 'not_owner', 'manager: cannot promote herself');
select is(public.team_phones(), null, 'manager: no list of phones');
select is(public.register_push('tok-grace') ->> 'ok', 'true', 'manager: does register for notifications');

-- --------------------------------------- what a manager reads: no amounts
select is(jsonb_array_length(public.manager_bikes()), 1, 'manager_bikes: the bike');
select is(public.manager_bikes() -> 0 -> 'owed', '[{"date": "2026-11-17", "status": "partial"}]'::jsonb,
  'manager_bikes: owes part of Tue 17, by date and status only');
select is(public.manager_bikes() -> 0 -> 'today' ->> 'status', 'open', 'manager_bikes: today is open');
-- (paid_later_at is a time, not an amount: its name is left out of the scan, its value is not.)
select ok(replace(public.manager_bikes()::text, '"paid_later_at"', '') !~ '(6000|3000|9000|amount|credit|paid|rwf)',
  'manager_bikes: no amount, credit or payment figure anywhere');
select is(jsonb_array_length(public.manager_calendar('b1000000-0000-0000-0000-000000000001', '2026-11-16', '2026-11-18')), 3,
  'manager_calendar: three days');
select ok(public.manager_calendar('b1000000-0000-0000-0000-000000000001', '2026-11-16', '2026-11-18')::text !~ '(6000|3000|amount|paid_by)',
  'manager_calendar: statuses only');
select is(jsonb_array_length(public.manager_payment_times('b1000000-0000-0000-0000-000000000001')), 2,
  'manager_payment_times: two payments');
select ok(public.manager_payment_times('b1000000-0000-0000-0000-000000000001')::text !~ '(6000|3000|amount)',
  'manager_payment_times: times only');
select is(public.manager_report('2026-11-16', '2026-11-18') -> 0 ->> 'collection_pct', '50', 'manager_report: 9k of 18k is 50%');
select is(public.manager_report('2026-11-16', '2026-11-18') -> 0 ->> 'on_time_pct', '33', 'manager_report: 1 of 3 days on time');
select ok(public.manager_report('2026-11-16', '2026-11-18')::text !~ '(6000|3000|9000|18000|amount|expected|collected)',
  'manager_report: percentages only');
select is((select array_agg(x ->> 'type' order by x ->> 'type') from jsonb_array_elements(public.manager_alerts()) x),
  array['missed_day', 'unpaid_deadline'], 'manager_alerts: only "not paid by 20:00" and Day missed');
select is((select x ->> 'body' from jsonb_array_elements(public.manager_alerts()) x where x ->> 'type' = 'missed_day'),
  'RD 202 B · Eric paid only part of Tue.', 'manager_alerts: in day wording (partly paid by its Day missed time)');
select ok((select string_agg((x ->> 'title') || ' ' || (x ->> 'body'), ' | ') from jsonb_array_elements(public.manager_alerts()) x)
  !~ '(RWF|6000|3000|0 of)', 'manager_alerts: no amounts');
select is((select x ->> 'body' from jsonb_array_elements(public.manager_alerts()) x where x ->> 'type' = 'unpaid_deadline'),
  'RD 202 B · Eric didn''t pay for Wed.', 'manager_alerts: "not paid" in day wording');

-- ----------------------------------------------- a phone on no team gets nothing
select pg_temp.as_phone(9);
select is(public.manager_bikes(), null, 'outsider: manager_bikes is empty');
select is(public.manager_calendar('b1000000-0000-0000-0000-000000000001', '2026-11-16', '2026-11-18'), null, 'outsider: no calendar');
select is(public.manager_payment_times('b1000000-0000-0000-0000-000000000001'), null, 'outsider: no payment times');
select is(public.manager_report('2026-11-16', '2026-11-18'), null, 'outsider: no report');
select is(public.manager_alerts(), null, 'outsider: no alerts');
select is(pg_temp.visible(9, 'public.settings') + pg_temp.visible(9, 'public.payments') + pg_temp.visible(9, 'public.members')
          + pg_temp.visible(9, 'public.devices') + pg_temp.visible(9, 'public.vehicles'), 0, 'outsider: no rows anywhere');

-- --------------------------------------------------------------- notifications
select is(private.push_tokens('managers'), '["tok-grace"]'::jsonb, 'day-wording notifications go to the manager only');
select is((select array_agg(t order by t) from jsonb_array_elements_text(private.push_tokens('money')) t),
  array['tok-aline', 'tok-bob', 'tok-kevin'], 'the ones with amounts go to owners and members only');
select is((select array_agg(t order by t) from jsonb_array_elements_text(private.push_tokens('owners')) t),
  array['tok-aline', 'tok-bob'], 'approval requests go to owners');

-- ------------------------------------- "I've joined before" needs an owner
select pg_temp.as_phone(5);
select is(public.join_team('test-team-code', null, pg_temp.mid('Kevin')) ->> 'error', 'approval_needed',
  'a new phone asking to be Kevin waits for approval');
select is(private.my_member_id(), null, '... with no access meanwhile');
select is(public.my_link_request() ->> 'status', 'pending', '... and can see it is pending');
select pg_temp.as_phone(1);
select is(public.decide_team_request((select id from public.team_requests where device_id = pg_temp.uid(5)), true) ->> 'status',
  'approved', 'an owner approves it');
select pg_temp.as_phone(5);
select is(private.current_member_id(), pg_temp.mid('Kevin'), 'the new phone is now Kevin');

-- An owner can't be taken over without the other owner.
select pg_temp.as_phone(6);
select public.join_team('test-team-code', null, pg_temp.mid('Aline'));
select pg_temp.as_phone(1);
select is(public.decide_team_request((select id from public.team_requests where device_id = pg_temp.uid(6)), true) ->> 'status',
  'not_allowed', 'Aline cannot approve a new phone claiming to be Aline');
select pg_temp.as_phone(3);
select is(public.decide_team_request((select id from public.team_requests where device_id = pg_temp.uid(6)), true) ->> 'status',
  'not_owner', 'nor can a member');
select pg_temp.as_phone(2);
select is(public.decide_team_request((select id from public.team_requests where device_id = pg_temp.uid(6)), false) ->> 'status',
  'rejected', 'the other owner rejects it');
select pg_temp.as_phone(6);
select is(public.my_link_request() ->> 'status', 'rejected', '... the phone is told');
select is(private.my_member_id(), null, '... and stays out');

-- Requests expire after 24 hours.
select pg_temp.as_phone(7);
select public.join_team('test-team-code', null, pg_temp.mid('Grace'));
update public.team_requests set expires_at = now() - interval '1 minute' where device_id = pg_temp.uid(7);
select is(public.my_link_request() ->> 'status', 'expired', 'an old request has expired');
select pg_temp.as_phone(1);
select is(public.decide_team_request((select id from public.team_requests where device_id = pg_temp.uid(7)), true) ->> 'status',
  'expired', '... and can no longer be approved');

-- -------------------------------------------- roles: owners only, with approval
select pg_temp.as_phone(1);
select throws_ok($$update public.members set role = 'manager' where name = 'Bob'$$, '42501', null,
  'not even an owner changes a role directly in the table');
select is(public.set_member_role(pg_temp.mid('Grace'), 'member') ->> 'status', 'ok', 'an owner promotes a manager at once');
select is(public.set_member_role(pg_temp.mid('Grace'), 'manager') ->> 'status', 'ok', '... and moves her back');
select is(public.set_member_role(pg_temp.mid('Bob'), 'member') ->> 'status', 'needs_approval',
  'demoting the other owner waits for approval');
select is((select role from public.members where name = 'Bob'), 'owner', '... Bob is still an owner');
select is(public.decide_team_request((select id from public.team_requests where kind = 'demote'), true) ->> 'status',
  'not_allowed', 'Aline cannot approve her own request');
select pg_temp.as_phone(2);
select is(public.decide_team_request((select id from public.team_requests where kind = 'demote'), true) ->> 'status',
  'approved', 'Bob approves it');
select is((select role from public.members where name = 'Bob'), 'member', '... and is a member now');
select pg_temp.as_phone(1);
select is(public.set_member_role(pg_temp.mid('Aline'), 'member') ->> 'status', 'last_owner', 'the last owner cannot be demoted');
select is(public.remove_member(pg_temp.mid('Aline')) ->> 'status', 'last_owner', 'nor removed');

-- ---------------------------------------- remove a member, sign out a phone
select is(public.remove_member(pg_temp.mid('Grace')) ->> 'status', 'ok', 'an owner removes Grace');
select is((select count(*)::int from public.devices where member_id = pg_temp.mid('Grace')), 0, '... all her phones are signed out');
select pg_temp.as_phone(4);
select is(public.manager_bikes(), null, '... and her phone gets nothing');
select is(jsonb_array_length(public.team_members('test-team-code') -> 'members'), 3, '... and she is off the "I''ve joined before" list');
select is((select count(*)::int from public.payments), 2, 'history stays');

select pg_temp.as_phone(1);
select is(public.sign_out_device(pg_temp.uid(5)) ->> 'status', 'ok', 'an owner signs out Kevin''s new phone, alone');
select pg_temp.as_phone(5);
select is(private.my_member_id(), null, '... it has no access any more');
select is((select count(*)::int from public.team_log where action in ('removed', 'signed_out', 'link_approved', 'link_rejected')), 4,
  'every change is in the team log');

-- Any phone can sign itself out (a manager's only setting).
select pg_temp.as_phone(3);
select is(public.leave_this_phone() ->> 'status', 'ok', 'Kevin signs his phone out');
select is(private.my_member_id(), null, '... and it has no access');
select is(public.leave_this_phone() ->> 'status', 'not_found', '... once');

select * from finish();
rollback;
