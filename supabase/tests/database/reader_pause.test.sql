-- A Reader pauses when its person is made a manager; an owner can allow it (20261206020000).
-- Aline and Bob are owners, Kevin and Grace members. Kevin's and Bob's phones are Readers.
-- Run with: npx supabase@3.0.0 test db
begin;
create extension if not exists pgtap with schema extensions;
select * from no_plan();

truncate public.alerts, public.allocations, public.payments, public.dues, public.deposits, public.excused_days,
  public.team_requests, public.team_log, public.devices, public.vehicles, public.members,
  private.team, private.join_attempts cascade;

create function pg_temp.phone(n int) returns uuid language sql as $$
  select ('00000000-0000-0000-0000-0000000000c' || n)::uuid $$;
create function pg_temp.mid(nm text) returns uuid language sql as $$ select id from public.members where name = nm $$;
create function pg_temp.as_phone(n int) returns void language sql as $$
  select set_config('request.jwt.claims',
    '{"sub":"00000000-0000-0000-0000-0000000000c' || n || '","role":"authenticated"}', true) $$;
create function pg_temp.nobody() returns void language sql as $$ select set_config('request.jwt.claims', '', true) $$;
-- An upload as the background job does it (publishable key only).
create function pg_temp.upload(k text, tx text) returns text language plpgsql as $$
begin
  perform pg_temp.nobody();
  return public.reader_ingest(k, 6000, '2026-11-16 07:00+02', 'ERIC NSENGIYUMVA', '+250788000318', tx) ->> 'status';
exception when others then
  return 'error ' || sqlstate || ': ' || sqlerrm;
end $$;
create temp table keys (who text primary key, k text);
grant all on keys to public;

set local app.now = '2026-11-16 08:00+02';
select private.set_team_code('test-team-code');
insert into auth.users (id, is_anonymous) select pg_temp.phone(n), true from generate_series(1, 4) n;
select pg_temp.as_phone(1); select public.join_team('test-team-code', 'Aline');
select pg_temp.as_phone(2); select public.join_team('test-team-code', 'Bob');
select pg_temp.as_phone(3); select public.join_team('test-team-code', 'Kevin');
select pg_temp.as_phone(4); select public.join_team('test-team-code', 'Grace');
select pg_temp.nobody();
update public.members set role = 'owner' where name in ('Aline', 'Bob');
update public.members set role = 'member' where name in ('Kevin', 'Grace');
insert into public.vehicles (id, driver_name, plate, phone, amount, start_date, momo_usernames)
values ('b1000000-0000-0000-0000-000000000001', 'Eric', 'RD 202 B', '+250788000318', 6000, '2026-11-16', '{ERIC NSENGIYUMVA}');
select private.tick();
select pg_temp.as_phone(3); insert into keys values ('kevin', public.enable_reader('M-Money'));
select pg_temp.as_phone(2); insert into keys values ('bob', public.enable_reader('M-Money'));
select pg_temp.as_phone(4); insert into keys values ('grace', public.enable_reader('M-Money'));
select pg_temp.nobody();

select is(pg_temp.upload((select k from keys where who = 'kevin'), 'FT001'), 'inserted', 'Kevin''s Reader uploads (he is a member)');

-- ----------------------------------------------------- made a manager: paused
select pg_temp.as_phone(1);
select is(public.set_member_role(pg_temp.mid('Kevin'), 'manager') ->> 'status', 'ok', 'Aline makes Kevin a manager');
select pg_temp.nobody();
select ok((select reader_paused_at is not null from public.devices where id = pg_temp.phone(3)), '... his phone''s Reader is paused');
select is((select is_reader from public.devices where id = pg_temp.phone(3)), true, '... but keeps its setup');
select is((select count(*)::int from public.team_log where action = 'reader_paused' and member_id = pg_temp.mid('Kevin')
           and device_id = pg_temp.phone(3)), 1, '... the owners see it in the team log');
select is(public.reader_sync((select k from keys where who = 'kevin')), '{"ok": false, "error": "reader_paused"}'::jsonb,
  'paused: the heartbeat says wait (not bad_key, so the phone keeps its setup)');
select ok((select last_checked_at is not null from public.devices where id = pg_temp.phone(3)), '... and still counts as a check-in');
select alike(pg_temp.upload((select k from keys where who = 'kevin'), 'FT002'), 'error P0001: reader_paused%',
  'paused: an upload fails with an error, so the phone keeps the payment queued');
select is((select count(*)::int from public.payments where tx_id = 'FT002'), 0, '... and nothing is stored');
select is(public.reader_sync((select k from keys where who = 'grace')) ->> 'ok', 'true', 'Grace''s Reader (a member) is untouched');

-- He can't get round it, and only an owner can allow it.
select pg_temp.as_phone(3);
select throws_ok($$select public.enable_reader('M-Money')$$, '42501', 'not_a_member',
  'a manager can''t set the Reader up again to get round it');
select is(public.allow_reader(pg_temp.phone(3)) ->> 'status', 'not_owner', 'a manager can''t allow his own Reader');
select pg_temp.as_phone(4);
select is(public.allow_reader(pg_temp.phone(3)) ->> 'status', 'not_owner', 'a member can''t allow it');
select pg_temp.as_phone(1);
select is(public.allow_reader(pg_temp.phone(1)) ->> 'status', 'not_found', 'allow: only a phone that is a Reader');
select ok((select (p ->> 'reader_paused_at') is not null from jsonb_array_elements(public.team_phones()) p
           where (p ->> 'id')::uuid = pg_temp.phone(3)), 'Manage team shows the paused Reader');

-- ---------------------------------------------------------------- allowed
select is(public.allow_reader(pg_temp.phone(3)) ->> 'status', 'ok', 'Aline allows Kevin''s phone''s Reader');
select pg_temp.nobody();
select is((select reader_paused_at from public.devices where id = pg_temp.phone(3)), null, '... it runs again');
select is((select reader_allowed_by from public.devices where id = pg_temp.phone(3)), pg_temp.mid('Aline'), '... allowed by Aline');
select is((select count(*)::int from public.team_log where action = 'reader_allowed' and actor = pg_temp.mid('Aline')), 1, '... logged');
select is(public.reader_sync((select k from keys where who = 'kevin')) ->> 'ok', 'true', '... the heartbeat is fine');
select is(pg_temp.upload((select k from keys where who = 'kevin'), 'FT002'), 'inserted', '... and the waiting payment goes up');
select pg_temp.as_phone(1);
select is(public.allow_reader(pg_temp.phone(3)) ->> 'status', 'ok', 'allowing twice is fine');
select pg_temp.nobody();
select is((select count(*)::int from public.team_log where action = 'reader_allowed'), 1, '... logged once');

-- Made a member and then a manager again: paused again (the old allowance doesn't carry over).
select pg_temp.as_phone(1);
select public.set_member_role(pg_temp.mid('Kevin'), 'member');
select is((select reader_paused_at from public.devices where id = pg_temp.phone(3)), null, 'made a member: still running');
select public.set_member_role(pg_temp.mid('Kevin'), 'manager');
select pg_temp.nobody();
select ok((select reader_paused_at is not null and reader_allowed_at is null from public.devices where id = pg_temp.phone(3)),
  'a manager again: paused again');

-- ------------------------------------------------- owners: demoted to member or manager
select pg_temp.as_phone(1);
select is(public.set_member_role(pg_temp.mid('Bob'), 'member') ->> 'status', 'needs_approval', 'Aline asks to make Bob a member');
select pg_temp.as_phone(2);
select is(public.decide_team_request((select id from public.team_requests where member_id = pg_temp.mid('Bob') and decided_at is null), true) ->> 'status',
  'approved', 'Bob approves it');
select pg_temp.nobody();
select is((select reader_paused_at from public.devices where id = pg_temp.phone(2)), null,
  'owner → member: the Reader keeps running (members see the money anyway)');
select pg_temp.as_phone(1);
select is(public.set_member_role(pg_temp.mid('Bob'), 'manager') ->> 'status', 'ok', 'Aline makes Bob a manager');
select pg_temp.nobody();
select ok((select reader_paused_at is not null from public.devices where id = pg_temp.phone(2)), 'member → manager: paused');

-- ---------------------------------------------------- removal, as before
select pg_temp.as_phone(1);
select is(public.remove_member(pg_temp.mid('Grace')) ->> 'status', 'ok', 'Aline removes Grace');
select pg_temp.nobody();
select is(public.reader_sync((select k from keys where who = 'grace')) ->> 'error', 'bad_key',
  'removed: her phone is signed out and its Reader stops for good, as before');
select is(pg_temp.upload((select k from keys where who = 'grace'), 'FT003'), 'bad_key', '... uploads too');

select * from finish();
rollback;
