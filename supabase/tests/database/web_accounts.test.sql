-- Website accounts, the sign-up hook, and "I'm new" approvals (20261205000000).
-- Phones: Aline (owner), Kevin (member), Grace (manager). One bike with a payment.
-- Website users are auth users with an email; their sessions are rows in auth.sessions.
-- Run with: npx supabase@3.0.0 test db
begin;
create extension if not exists pgtap with schema extensions;
select * from no_plan();

truncate public.alerts, public.allocations, public.payments, public.dues, public.deposits, public.excused_days,
  public.team_requests, public.team_log, public.devices, public.vehicles, public.members,
  private.team, private.join_attempts cascade;
delete from auth.users where email like '%@example.test' or id::text like '00000000-0000-0000-0000-0000000000%';

-- Phones: ...c1.. ; website users: ...e1..
create function pg_temp.phone(n int) returns uuid language sql as $$
  select ('00000000-0000-0000-0000-0000000000c' || n)::uuid $$;
create function pg_temp.web(n int) returns uuid language sql as $$
  select ('00000000-0000-0000-0000-0000000000e' || n)::uuid $$;
create function pg_temp.sess(n int) returns uuid language sql as $$
  select ('00000000-0000-0000-0000-0000000005' || lpad(n::text, 2, '0'))::uuid $$;
create function pg_temp.mid(nm text) returns uuid language sql as $$ select id from public.members where name = nm $$;
create function pg_temp.as_user(u uuid, s uuid default null) returns void language sql as $$
  select set_config('request.jwt.claims', (jsonb_build_object('sub', u, 'role', 'authenticated')
    || case when s is null then '{}'::jsonb else jsonb_build_object('session_id', s) end)::text, true) $$;
create function pg_temp.as_phone(n int) returns void language sql as $$ select pg_temp.as_user(pg_temp.phone(n)) $$;
create function pg_temp.nobody() returns void language sql as $$ select set_config('request.jwt.claims', '', true) $$;
-- Rows a caller can read under the app's own database role.
create function pg_temp.visible(u uuid, s uuid, rel text) returns int language plpgsql as $$
declare c int;
begin
  perform pg_temp.as_user(u, s);
  set local role authenticated;
  execute format('select count(*) from %s', rel) into c;
  reset role;
  return c;
end $$;
-- What manager_bikes() returns for this caller (null: not on the team).
create function pg_temp.bikes(u uuid, s uuid) returns int language plpgsql as $$
declare j jsonb;
begin
  perform pg_temp.as_user(u, s);
  set local role authenticated;
  j := public.manager_bikes();
  reset role;
  return jsonb_array_length(j);
end $$;
create function pg_temp.hook(u jsonb) returns jsonb language sql as $$
  select public.hook_before_user_created(jsonb_build_object('metadata', '{}'::jsonb, 'user', u)) $$;

set local app.now = '2026-11-16 08:00+02';
select private.set_team_code('test-team-code');
insert into auth.users (id, is_anonymous) select pg_temp.phone(n), true from generate_series(1, 9) n;
select pg_temp.as_phone(1); select public.join_team('test-team-code', 'Aline');
select pg_temp.as_phone(2); select public.join_team('test-team-code', 'Kevin');
select pg_temp.as_phone(3); select public.join_team('test-team-code', 'Grace');
select pg_temp.nobody();
update public.members set role = 'owner' where name = 'Aline';
update public.members set role = 'member' where name = 'Kevin';

insert into public.vehicles (id, driver_name, plate, phone, amount, start_date)
values ('b1000000-0000-0000-0000-000000000001', 'Eric', 'RD 202 B', '+250788000318', 6000, '2026-11-16');
select private.tick();
select pg_temp.as_phone(2);
insert into public.payments (vehicle_id, amount, paid_at, source)
values ('b1000000-0000-0000-0000-000000000001', 6000, '2026-11-16 07:00+02', 'cash');
select pg_temp.nobody();

-- ------------------------------------------------------------- the hook
select is(pg_temp.hook('{"id":"00000000-0000-0000-0000-00000000aaaa","is_anonymous":true,"role":""}'), '{}'::jsonb,
  'hook: an anonymous sign-up (a new phone) is allowed');
select is(pg_temp.hook('{"is_anonymous":false,"email":"stranger@gmail.com","app_metadata":{"provider":"google","providers":["google"]}}')
  -> 'error' ->> 'http_code', '403', 'hook: a Google account nobody invited is refused');
select is(pg_temp.hook('{"is_anonymous":false,"email":"x@example.test","app_metadata":{"provider":"email"}}')
  -> 'error' ->> 'http_code', '403', 'hook: an email sign-up is refused');
select is(pg_temp.hook('{"is_anonymous":false,"phone":"250788000000","app_metadata":{"provider":"phone"}}')
  -> 'error' ->> 'http_code', '403', 'hook: a phone-number sign-up is refused');
select is(pg_temp.hook('{"email":"y@example.test","app_metadata":{"provider":"keycloak"}}')
  -> 'error' ->> 'http_code', '403', 'hook: any other provider, or no is_anonymous at all, is refused');
select ok(pg_temp.hook('{"is_anonymous":false,"email":"x@example.test"}') -> 'error' ->> 'message' like '%invitation%',
  'hook: says why');
select ok(not has_function_privilege('authenticated', 'public.hook_before_user_created(jsonb)', 'execute')
      and not has_function_privilege('anon', 'public.hook_before_user_created(jsonb)', 'execute')
      and has_function_privilege('supabase_auth_admin', 'public.hook_before_user_created(jsonb)', 'execute'),
  'hook: only Supabase Auth may call it');

-- ----------------------------------------------- only owners create accounts
select ok(not has_function_privilege('authenticated', 'public.web_account_check(uuid, text, uuid, text, text)', 'execute')
      and not has_function_privilege('anon', 'public.web_account_check(uuid, text, uuid, text, text)', 'execute')
      and not has_function_privilege('authenticated', 'public.web_account_attach(uuid, uuid, text, uuid, text, text)', 'execute')
      and not has_function_privilege('authenticated', 'public.web_account_disable(uuid, uuid)', 'execute')
      and has_function_privilege('service_role', 'public.web_account_attach(uuid, uuid, text, uuid, text, text)', 'execute'),
  'the account functions are for the Edge Functions (service role) only');

select is(public.web_account_check(pg_temp.phone(2), 'web1@example.test', null, 'Webby', 'manager') ->> 'status',
  'not_owner', 'a member can''t create accounts');
select is(public.web_account_check(pg_temp.phone(3), 'web1@example.test', null, 'Webby', 'manager') ->> 'status',
  'not_owner', 'a manager can''t create accounts');
select is(public.web_account_check(pg_temp.phone(9), 'web1@example.test', null, 'Webby', 'manager') ->> 'status',
  'not_owner', 'a phone on no team can''t create accounts');
select is(public.web_account_check(pg_temp.phone(1), '  Web1@Example.TEST ', null, 'Webby', 'manager'),
  '{"status":"ok","email":"web1@example.test","user_id":null}'::jsonb, 'an owner can; the address is trimmed and lower-cased');

select is(public.web_account_check(pg_temp.phone(1), e, null, 'Webby', 'manager') ->> 'status', 'invalid_email',
  'refused: ' || coalesce(e, 'null'))
from unnest(array['', 'no-at-sign', 'a@b', 'a b@example.test', '@example.test', 'a@example.', null]) e;
select is(public.web_account_check(pg_temp.phone(1), 'web1@example.test', null, 'Webby', 'owner') ->> 'status',
  'invalid_role', 'refused: an owner account (owners use the phone app)');
select is(public.web_account_check(pg_temp.phone(1), 'web1@example.test', null, 'Webby', null) ->> 'status',
  'invalid_role', 'refused: a new person needs a role');
select is(public.web_account_check(pg_temp.phone(1), 'web1@example.test', null, '  ', 'manager') ->> 'status',
  'name_required', 'refused: a new person needs a name');
select is(public.web_account_check(pg_temp.phone(1), 'web1@example.test', null, 'grace', 'manager') ->> 'status',
  'name_taken', 'refused: a name already on the team');
select is(public.web_account_check(pg_temp.phone(1), 'web1@example.test', pg_temp.mid('Aline'), null, null) ->> 'status',
  'invalid_role', 'refused: a website account for an owner');
select is(public.web_account_check(pg_temp.phone(1), 'web1@example.test', 'b1000000-0000-0000-0000-000000000001', null, null) ->> 'status',
  'member_not_found', 'refused: a member that doesn''t exist');
select is(public.web_account_check(pg_temp.phone(1), 'web1@example.test', pg_temp.mid('Grace'), null, 'member') ->> 'status',
  'invalid_role', 'refused: a role that isn''t the member''s');

-- An address that already has any account is refused (even in other letters).
insert into auth.users (id, email, is_anonymous) values (pg_temp.web(9), 'Taken@Example.test', false);
select is(public.web_account_check(pg_temp.phone(1), 'taken@example.test', null, 'Webby', 'manager') ->> 'status',
  'email_taken', 'refused: an address that already has an account');
select is(public.web_account_check(pg_temp.phone(1), 'TAKEN@example.test', null, 'Webby', 'manager') ->> 'status',
  'email_taken', 'refused: the same address in capitals');
insert into auth.identities (provider_id, user_id, identity_data, provider)   -- email is generated from identity_data
values ('g-123', pg_temp.web(9), '{"email":"linked@example.test","sub":"g-123"}', 'google');
select is(public.web_account_check(pg_temp.phone(1), 'linked@example.test', null, 'Webby', 'manager') ->> 'status',
  'email_taken', 'refused: an address only a linked sign-in (e.g. Google) uses');

-- ----------------------------------------------- creating (as the Edge Function does)
insert into auth.users (id, email, is_anonymous) values (pg_temp.web(1), 'web1@example.test', false);
select is(public.web_account_attach(pg_temp.phone(3), pg_temp.web(1), 'web1@example.test', null, 'Webby', 'manager') ->> 'status',
  'not_owner', 'attach checks the owner again');
select is(public.web_account_attach(pg_temp.phone(1), pg_temp.web(9), 'fresh@example.test', null, 'Webby', 'manager') ->> 'status',
  'user_not_found', 'attach: the auth user must be the one made for this address');
select is(public.web_account_attach(pg_temp.phone(1), pg_temp.web(1), 'web1@example.test', null, 'Webby', 'manager') ->> 'status',
  'ok', 'an owner creates a website account for a new manager');
select is((select role from public.members where name = 'Webby'), 'manager', 'the new person is a manager');
select is((select kind from public.devices where id = pg_temp.web(1)), 'web', 'the account is a website login, not a phone');
select is(public.web_account_check(pg_temp.phone(1), 'web1@example.test', null, 'Someone', 'manager') ->> 'status',
  'email_taken', 'the same address can''t be used twice');
select is((select count(*)::int from public.team_log where action = 'web_account_created' and actor = pg_temp.mid('Aline')
           and member_id = pg_temp.mid('Webby') and detail = 'web1@example.test'), 1, 'the team log says who made it, for whom');

-- Grace (manager, has a phone) also gets one.
insert into auth.users (id, email, is_anonymous) values (pg_temp.web(2), 'grace@example.test', false);
select is(public.web_account_attach(pg_temp.phone(1), pg_temp.web(2), 'grace@example.test', pg_temp.mid('Grace'), null, null) ->> 'status',
  'ok', 'an owner creates a website account for a manager already on the team');
select is(public.web_account_check(pg_temp.phone(1), 'grace2@example.test', pg_temp.mid('Grace'), null, null) ->> 'status',
  'has_web_account', 'one website account per person');

-- Sessions: s1 for Webby, s2 for Grace's website account, s9 a phone's own session.
insert into auth.sessions (id, user_id, created_at, updated_at) values
  (pg_temp.sess(1), pg_temp.web(1), '2026-11-16 07:30+02', '2026-11-16 07:30+02'),
  (pg_temp.sess(2), pg_temp.web(2), '2026-11-16 07:30+02', '2026-11-16 07:30+02'),
  (pg_temp.sess(9), pg_temp.phone(3), '2026-11-01 07:30+02', '2026-11-01 07:30+02');

-- ------------------------------- an invited manager gets exactly the manager's data
select is(pg_temp.bikes(pg_temp.web(1), pg_temp.sess(1)), 1, 'website manager: sees the bike (manager_bikes)');
select ok(public.manager_bikes()::text !~ '6000|6,000|amount', 'website manager: and no amounts in it')
from (select pg_temp.as_user(pg_temp.web(1), pg_temp.sess(1))) x;
select is(pg_temp.visible(pg_temp.web(1), pg_temp.sess(1), 'public.payments'), 0, 'website manager: no payments');
select is(pg_temp.visible(pg_temp.web(1), pg_temp.sess(1), 'public.vehicles'), 0, 'website manager: no vehicles table');
select is(pg_temp.visible(pg_temp.web(1), pg_temp.sess(1), 'public.dues'), 0, 'website manager: no dues');
select is(pg_temp.visible(pg_temp.web(1), pg_temp.sess(1), 'public.v_dues'), 0, 'website manager: no v_dues');
select is(pg_temp.visible(pg_temp.web(1), pg_temp.sess(1), 'public.v_vehicle_today'), 0, 'website manager: no v_vehicle_today');
select is(pg_temp.visible(pg_temp.web(1), pg_temp.sess(1), 'public.v_member_balances'), 0, 'website manager: no balances');
select is(pg_temp.visible(pg_temp.web(1), pg_temp.sess(1), 'public.deposits'), 0, 'website manager: no deposits');
select is(pg_temp.visible(pg_temp.web(1), pg_temp.sess(1), 'public.alerts'), 0, 'website manager: no alerts table');
select is(pg_temp.visible(pg_temp.web(1), pg_temp.sess(1), 'public.team_log'), 0, 'website manager: no team log');
select is(pg_temp.visible(pg_temp.web(1), pg_temp.sess(1), 'public.team_requests'), 0, 'website manager: no team requests');
select is(pg_temp.visible(pg_temp.web(1), pg_temp.sess(1), 'public.members'), 1, 'website manager: only her own member row');
select is(pg_temp.visible(pg_temp.web(1), pg_temp.sess(1), 'public.devices'), 1, 'website manager: only her own login');
select is(pg_temp.visible(pg_temp.web(1), pg_temp.sess(1), 'public.settings'), 1, 'website manager: the settings');
select is((select public.web_accounts() from (select pg_temp.as_user(pg_temp.web(1), pg_temp.sess(1))) x), null,
  'website manager: no account list');

-- Without a live session of its own, a website account is nobody.
select is(pg_temp.bikes(pg_temp.web(1), null), null, 'website: a token with no session counts for nothing');
select is(pg_temp.bikes(pg_temp.web(1), pg_temp.sess(2)), null, 'website: someone else''s session counts for nothing');
select is(pg_temp.visible(pg_temp.web(1), null, 'public.devices'), 0, 'website: not even its own row');

-- 7 days without use: signed out. Using it (a token refresh) keeps it alive.
set local app.now = '2026-11-23 07:00+02';
select is(pg_temp.bikes(pg_temp.web(1), pg_temp.sess(1)), 1, 'website: still in after 6 days 23 hours');
update auth.sessions set refreshed_at = '2026-11-23 05:00:00' where id = pg_temp.sess(1);   -- UTC, no time zone
set local app.now = '2026-11-30 06:59+02';
select is(pg_temp.bikes(pg_temp.web(1), pg_temp.sess(1)), 1, 'website: a refresh counts as use (7 days from then)');
select is(pg_temp.bikes(pg_temp.web(2), pg_temp.sess(2)), null, 'website: unused for 7 days → nothing');
set local app.now = '2026-11-30 07:01+02';
select is(pg_temp.bikes(pg_temp.web(1), pg_temp.sess(1)), null, 'website: 7 days after the last use → nothing');
select is(private.end_idle_web_sessions(), 2, 'the hourly job deletes the idle website sessions');
select is((select count(*)::int from auth.sessions where id = pg_temp.sess(9)), 1, '... and never a phone''s session');
set local app.now = '2026-11-30 08:00+02';

-- Signing in again (a new session) works.
insert into auth.sessions (id, user_id, created_at, updated_at) values
  (pg_temp.sess(3), pg_temp.web(1), '2026-11-30 07:50+02', '2026-11-30 07:50+02'),
  (pg_temp.sess(4), pg_temp.web(2), '2026-11-30 07:50+02', '2026-11-30 07:50+02');
select is(pg_temp.bikes(pg_temp.web(1), pg_temp.sess(3)), 1, 'website: signing in again works');

-- --------------------------------------------- the owner's list and remote sign-out
select pg_temp.as_phone(1);
select is(jsonb_array_length(public.web_accounts()), 2, 'owner: lists both website accounts');
select is((select x ->> 'email' from jsonb_array_elements(public.web_accounts()) x where x ->> 'name' = 'Webby'),
  'web1@example.test', 'owner: with the address');
select is((select (x ->> 'signed_in')::boolean from jsonb_array_elements(public.web_accounts()) x where x ->> 'name' = 'Webby'),
  true, 'owner: and whether it is signed in');
select pg_temp.as_phone(2);
select is(public.web_accounts(), null, 'member: no account list');
select is(public.sign_out_web_account(pg_temp.web(1)) ->> 'status', 'not_owner', 'member: can''t sign a website account out');
select pg_temp.as_phone(1);
select is(public.sign_out_web_account(pg_temp.phone(3)) ->> 'status', 'not_found', 'owner: sign_out_web_account is for website accounts only');
select is(public.sign_out_web_account(pg_temp.web(1)) ->> 'status', 'ok', 'owner: signs Webby out of the website');
select is((select count(*)::int from auth.sessions where user_id = pg_temp.web(1)), 0, '... every session of it is gone');
select is(pg_temp.bikes(pg_temp.web(1), pg_temp.sess(3)), null, '... so the token she still holds gets nothing, at once');
select is(pg_temp.bikes(pg_temp.web(2), pg_temp.sess(4)), 1, '... Grace''s website account is untouched');
select pg_temp.nobody();

-- --------------------------------------------- a disabled account gets nothing
insert into auth.sessions (id, user_id, created_at, updated_at)
values (pg_temp.sess(5), pg_temp.web(1), '2026-11-30 07:55+02', '2026-11-30 07:55+02');
select is(public.web_account_disable(pg_temp.phone(2), pg_temp.web(1)) ->> 'status', 'not_owner', 'a member can''t disable');
select is(public.web_account_disable(pg_temp.phone(1), pg_temp.phone(3)) ->> 'status', 'not_found', 'disable is for website accounts only');
select is(public.web_account_disable(pg_temp.phone(1), pg_temp.web(1)) ->> 'status', 'ok', 'an owner disables Webby''s account');
insert into auth.sessions (id, user_id, created_at, updated_at)
values (pg_temp.sess(6), pg_temp.web(1), '2026-11-30 07:59+02', '2026-11-30 07:59+02');
select is(pg_temp.bikes(pg_temp.web(1), pg_temp.sess(6)), null, 'disabled: nothing, even with a new session');
select is(pg_temp.visible(pg_temp.web(1), pg_temp.sess(6), 'public.devices'), 0, 'disabled: not even its own row');
select is(pg_temp.visible(pg_temp.web(1), pg_temp.sess(6), 'public.members'), 0, 'disabled: no member row');
select is(pg_temp.visible(pg_temp.web(1), pg_temp.sess(6), 'public.settings'), 0, 'disabled: no settings');
select is((select count(*)::int from auth.sessions where id = pg_temp.sess(5)), 0, 'disabling ended its sessions');
select is((select count(*)::int from public.team_log where action = 'web_account_disabled' and actor = pg_temp.mid('Aline')), 1,
  'the team log has it');

-- An owner's role never reaches the website: promote Grace, and her website login stops.
select pg_temp.nobody();
update public.members set role = 'owner' where name = 'Grace';
select is(pg_temp.bikes(pg_temp.web(2), pg_temp.sess(4)), null, 'a website login of an owner counts for nothing');
select is(pg_temp.bikes(pg_temp.phone(3), null), 1, '... her phone works as before');
select pg_temp.nobody();
update public.members set role = 'manager' where name = 'Grace';
select is(pg_temp.bikes(pg_temp.web(2), pg_temp.sess(4)), 1, '... and back as a manager, the website works again');

-- Removing Grace signs out her phone and switches off her website account.
select pg_temp.as_phone(1);
select is(public.remove_member(pg_temp.mid('Grace')) ->> 'status', 'ok', 'owner removes Grace');
select is((select disabled_at is not null from public.devices where id = pg_temp.web(2)), true, '... her website account is switched off');
select is((select count(*)::int from auth.sessions where user_id = pg_temp.web(2)), 0, '... and signed out');
select is(pg_temp.bikes(pg_temp.web(2), pg_temp.sess(4)), null, '... it gets nothing');
select is((select count(*)::int from public.devices where id = pg_temp.phone(3)), 0, '... her phone is signed out');

-- Phones never touch website accounts: the phone list, Sign out.
select pg_temp.as_phone(1);
select is(jsonb_array_length(public.team_phones()), 2, 'team_phones: Aline''s and Kevin''s phones');
select is((select count(*)::int from jsonb_array_elements(public.team_phones()) p where (p ->> 'id')::uuid in (pg_temp.web(1), pg_temp.web(2))),
  0, 'team_phones lists phones only');
select is(public.sign_out_device(pg_temp.web(1)) ->> 'status', 'not_found', 'sign_out_device is for phones only');
select pg_temp.nobody();

-- --------------------------------------------- nobody edits their own devices row
create function pg_temp.try_as(u uuid, sql text) returns text language plpgsql as $$
begin
  perform pg_temp.as_user(u);
  set local role authenticated;
  execute sql;
  reset role;
  return 'ok';
exception when others then
  return sqlstate;
end $$;
select is(pg_temp.try_as(pg_temp.phone(2), format($q$update public.devices set member_id = %L where id = auth.uid()$q$,
  pg_temp.mid('Aline'))), '42501', 'updating your own devices row is refused');
select is(pg_temp.try_as(pg_temp.phone(2), format($q$update public.devices set kind = 'phone', disabled_at = null where id = %L$q$,
  pg_temp.web(1))), '42501', 'so is switching a website account back on by hand');
select pg_temp.nobody();
select is((select member_id from public.devices where id = pg_temp.phone(2)), pg_temp.mid('Kevin'),
  'a phone can''t point itself at another member (an owner)');
select is((select disabled_at is not null from public.devices where id = pg_temp.web(1)), true,
  'nobody switches a website account back on by hand');

-- --------------------------------------------- "I'm new" waits for an owner
select pg_temp.as_phone(5);
select is(public.join_team('test-team-code', 'Newbie') ->> 'error', 'approval_needed', '"I''m new" now waits for an owner');
select is(private.is_team(), false, '... the phone is not on the team yet');
select is(pg_temp.bikes(pg_temp.phone(5), null), null, '... and sees nothing');
select is((select count(*)::int from public.members where name = 'Newbie'), 0, '... no member is made yet');
select is(public.my_link_request() ->> 'status', 'pending', '... its request is pending');
select is(public.join_team('test-team-code', 'Newbie') ->> 'error', 'approval_needed', '... asking again is the same request');
select pg_temp.as_phone(6);
select is(public.join_team('test-team-code', 'newbie') ->> 'error', 'name_pending', 'another phone can''t ask for the same name');
select is(public.join_team('test-team-code', 'Kevin') ->> 'error', 'name_taken', 'nor a name already on the team');
select is(public.join_team('wrong-code', 'Other') ->> 'error', 'wrong_team_code', 'the team code is still needed');
select pg_temp.nobody();
select is(public.web_account_check(pg_temp.phone(1), 'newbie@example.test', null, 'Newbie', 'manager') ->> 'status',
  'name_taken', 'a website account can''t take a name that is waiting for approval');

select pg_temp.as_phone(2);
select is(public.decide_team_request((select id from public.team_requests where new_name = 'Newbie'), true) ->> 'status',
  'not_owner', 'a member can''t approve');
select pg_temp.as_phone(1);
select is(jsonb_array_length(public.team_phones()), 2, '(phones: Aline and Kevin)');
select is(public.decide_team_request((select id from public.team_requests where new_name = 'Newbie'), true) ->> 'status',
  'approved', 'an owner approves Newbie');
select is((select role from public.members where name = 'Newbie'), 'manager', '... Newbie is a manager');
select is((select member_id from public.devices where id = pg_temp.phone(5)), pg_temp.mid('Newbie'), '... on that phone');
select is((select member_id from public.team_requests where new_name = 'Newbie'), pg_temp.mid('Newbie'), '... the request points at her now');
select pg_temp.as_phone(5);
select is(public.my_link_request() ->> 'status', 'approved', '... the waiting phone sees it is approved');
select is(pg_temp.bikes(pg_temp.phone(5), null), 1, '... and is in');

select pg_temp.as_phone(7);
select is(public.join_team('test-team-code', 'Nope') ->> 'error', 'approval_needed', 'another new phone asks');
select pg_temp.as_phone(1);
select is(public.decide_team_request((select id from public.team_requests where new_name = 'Nope'), false) ->> 'status',
  'rejected', 'an owner turns it down');
select pg_temp.as_phone(7);
select is(public.my_link_request() ->> 'status', 'rejected', '... the phone sees it');
select is(private.is_team(), false, '... and is not on the team');
select pg_temp.nobody();
select is((select count(*)::int from public.members where name = 'Nope'), 0, '... no member was made');
select is((select array_agg(action order by id)::text from public.team_log where action ~ '^join_'),
  '{join_requested,join_approved,join_requested,join_rejected}', 'the team log has every step');


-- --------------------------------------------- turn back on, and add again (20261206010000)
-- Here: Webby's account (web 1) is switched off; Grace's (web 2) too, because she was removed.
select pg_temp.nobody();
select ok(not has_function_privilege('authenticated', 'public.web_account_enable(uuid, uuid)', 'execute')
      and has_function_privilege('service_role', 'public.web_account_enable(uuid, uuid)', 'execute'),
  'web_account_enable is for the Edge Function (service role) only');
select is(public.web_account_enable(pg_temp.phone(2), pg_temp.web(1)) ->> 'status', 'not_owner', 'a member can''t turn one back on');
select is(public.web_account_enable(pg_temp.phone(1), pg_temp.phone(2)) ->> 'status', 'not_found', 'turn back on: website accounts only');
select is(public.web_account_enable(pg_temp.phone(1), pg_temp.web(2)) ->> 'status', 'member_removed',
  'turn back on: not for someone who left the team');
select is(public.web_account_enable(pg_temp.phone(1), pg_temp.web(1)) ->> 'status', 'ok', 'an owner turns Webby''s account back on');
insert into auth.sessions (id, user_id, created_at, updated_at)
values (pg_temp.sess(7), pg_temp.web(1), '2026-11-30 08:00+02', '2026-11-30 08:00+02');
select is(pg_temp.bikes(pg_temp.web(1), pg_temp.sess(7)), 1, '... she signs in again and sees the bikes');
select is(public.web_account_enable(pg_temp.phone(1), pg_temp.web(1)) ->> 'status', 'ok', '... turning it on twice is fine');
select is((select count(*)::int from public.team_log where action = 'web_account_enabled'), 1, '... logged once');
select is(public.web_account_check(pg_temp.phone(1), 'web1@example.test', null, 'Someone', 'manager') ->> 'status',
  'email_taken', 'an address in use (switched on) still can''t be added again');

-- Adding a switched-off address again reuses its account, for whoever the owner picks.
select is(public.web_account_disable(pg_temp.phone(1), pg_temp.web(1)) ->> 'status', 'ok', '(switched off again)');
select is(public.web_account_check(pg_temp.phone(2), 'web1@example.test', null, 'Webby Two', 'manager') ->> 'status',
  'not_owner', 'adding again: owners only');
select is(public.web_account_check(pg_temp.phone(1), 'WEB1@example.test', null, 'Webby Two', 'manager'),
  jsonb_build_object('status', 'ok', 'email', 'web1@example.test', 'user_id', pg_temp.web(1)),
  'a switched-off address may be added again: the check hands back its account');
select is(public.web_account_attach(pg_temp.phone(1), pg_temp.web(1), 'web1@example.test', null, 'Webby Two', 'manager') ->> 'readded',
  'true', 'it is linked again (to a new person here)');
select is((select member_id from public.devices where id = pg_temp.web(1)), pg_temp.mid('Webby Two'), '... to Webby Two');
select is((select disabled_at from public.devices where id = pg_temp.web(1)), null, '... and switched on');
select is((select count(*)::int from public.team_log where action = 'web_account_readded' and member_id = pg_temp.mid('Webby Two')),
  1, '... logged');
select is(public.web_account_attach(pg_temp.phone(1), pg_temp.web(1), 'web1@example.test', null, 'Webby Three', 'manager') ->> 'status',
  'email_taken', 'an account that is on can''t be taken over by "adding it again"');
select is(public.web_account_check(pg_temp.phone(1), 'grace@example.test', null, 'Grace B', 'manager') ->> 'user_id',
  pg_temp.web(2)::text, 'the address of someone who left may be added again too');

-- An address a phone (or anything that isn't a switched-off website account) uses stays refused.
update auth.users set email = 'phone@example.test' where id = pg_temp.phone(2);   -- Kevin's phone
select is(public.web_account_check(pg_temp.phone(1), 'phone@example.test', null, 'Phony', 'manager') ->> 'status',
  'email_taken', 'an address a phone added to itself can''t be added');
select is(public.web_account_attach(pg_temp.phone(1), pg_temp.phone(2), 'phone@example.test', null, 'Phony', 'manager') ->> 'status',
  'email_taken', '... nor linked by passing its id');

select * from finish();
rollback;
