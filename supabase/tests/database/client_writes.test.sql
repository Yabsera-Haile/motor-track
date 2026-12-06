-- What a phone may write directly, column by column (20261206000000).
-- Aline (owner), Kevin (member), Grace (manager). Everything is tried as the
-- app's own database role, the way PostgREST runs it.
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
-- Runs sql as phone n under the app's role: 'ok', or the error code (42501 = not allowed).
create function pg_temp.try(n int, sql text) returns text language plpgsql as $$
begin
  perform pg_temp.as_phone(n);
  set local role authenticated;
  execute sql;
  reset role;
  return 'ok';
exception when others then
  return sqlstate;
end $$;
-- The same with only the publishable key (no session).
create function pg_temp.try_anon(sql text) returns text language plpgsql as $$
begin
  perform set_config('request.jwt.claims', '{"role":"anon"}', true);
  set local role anon;
  execute sql;
  reset role;
  return 'ok';
exception when others then
  return sqlstate;
end $$;

set local app.now = '2026-11-16 08:00+02';
select private.set_team_code('test-team-code');
insert into auth.users (id, is_anonymous) select pg_temp.phone(n), true from generate_series(1, 3) n;
select pg_temp.as_phone(1); select public.join_team('test-team-code', 'Aline');
select pg_temp.as_phone(2); select public.join_team('test-team-code', 'Kevin');
select pg_temp.as_phone(3); select public.join_team('test-team-code', 'Grace');
select set_config('request.jwt.claims', '', true);
update public.members set role = 'owner' where name = 'Aline';
update public.members set role = 'member' where name = 'Kevin';
insert into public.vehicles (id, driver_name, plate, phone, amount, start_date)
values ('b1000000-0000-0000-0000-000000000001', 'Eric', 'RD 202 B', '+250788000318', 6000, '2026-11-16');
select private.tick();
insert into public.message_templates (kind, english, kinyarwanda) values ('reminder', 'Hello {name}', 'Muraho {name}')
on conflict (kind) do nothing;

-- ---------------------------------------------------------------- members
select is(pg_temp.try(2, $$update public.members set momo_number = '0788000111' where name = 'Kevin'$$), 'ok',
  'members: a member sets a MoMo number (Settings → Team)');
select is(pg_temp.try(2, $$update public.members set name = 'Aline' where name = 'Kevin'$$), '42501',
  'members: no renaming (Kevin can''t make himself look like Aline)');
select is(pg_temp.try(2, $$update public.members set name = 'Nobody' where name = 'Aline'$$), '42501',
  'members: no renaming anyone else');
select is(pg_temp.try(2, $$update public.members set role = 'owner' where name = 'Kevin'$$), '42501',
  'members: no role changes');
select is(pg_temp.try(2, $$update public.members set removed_at = now() where name = 'Aline'$$), '42501',
  'members: no removing');
select is(pg_temp.try(2, $$update public.members set removed_by = id$$), '42501', 'members: no removed_by');
select is(pg_temp.try(2, $$update public.members set created_at = now()$$), '42501', 'members: no created_at');
select is(pg_temp.try(2, $$update public.members set id = gen_random_uuid() where name = 'Kevin'$$), '42501', 'members: no id');
select is(pg_temp.try(2, $$insert into public.members (name, role) values ('Mallory', 'owner')$$), '42501',
  'members: no adding people (only join_team and an owner)');
select is(pg_temp.try(2, $$delete from public.members where name = 'Grace'$$), '42501', 'members: no deleting');
select is(pg_temp.try(1, $$update public.members set name = 'Aline B' where name = 'Aline'$$), '42501',
  'members: an owner can''t rename by hand either');

-- --------------------------------------------------------------- payments
select is(pg_temp.try(2, format($$insert into public.payments (vehicle_id, amount, paid_at, source, recorded_by_member_id)
  values ('b1000000-0000-0000-0000-000000000001', 1000, '2026-11-16 07:00+02', 'cash', %L)$$, pg_temp.mid('Aline'))),
  '42501', 'payments: can''t record in someone else''s name');
select is(pg_temp.try(2, $$insert into public.payments (vehicle_id, amount, paid_at, source, held_by_member_id, note, tx_id)
  values ('b1000000-0000-0000-0000-000000000001', 6000, '2026-11-16 07:00+02', 'cash', null, 'hand', 'FT1')$$), 'ok',
  'payments: a member records a cash payment (every column the app sends)');
select is((select recorded_by_member_id from public.payments where note = 'hand'), pg_temp.mid('Kevin'),
  'payments: recorded by the one who did it');
select is(pg_temp.try(2, $$insert into public.payments (vehicle_id, amount, paid_at, source)
  values ('b1000000-0000-0000-0000-000000000001', 6000, '2026-11-16 07:00+02', 'momo')$$), '42501',
  'payments: can''t add a MoMo payment by hand');
select is(pg_temp.try(2, $$update public.payments set source = 'momo'$$), '42501', 'payments: can''t turn cash into MoMo');
select is(pg_temp.try(2, format($$update public.payments set recorded_by_member_id = %L$$, pg_temp.mid('Aline'))), '42501',
  'payments: can''t change who recorded it');
select is(pg_temp.try(2, format($$update public.payments set held_by_member_id = %L$$, pg_temp.mid('Aline'))), '42501',
  'payments: can''t move the money to someone else afterwards');
select is(pg_temp.try(2, $$update public.payments set amount = 1$$), '42501', 'payments: no amount changes');
select is(pg_temp.try(2, $$update public.payments set paid_at = now()$$), '42501', 'payments: no time changes');
select is(pg_temp.try(2, $$update public.payments set tx_id = 'FT9', sender_name = 'X', sender_phone = '1'$$), '42501',
  'payments: no FT Id or sender changes');
select is(pg_temp.try(2, $$update public.payments set vehicle_id = vehicle_id$$), '42501', 'payments: no moving to another bike');
select is(pg_temp.try(2, $$update public.payments set for_date = '2026-11-16'$$), 'ok', 'payments: Count for a day');
select is(pg_temp.try(2, $$update public.payments set for_date = null, for_arrears = true$$), 'ok', 'payments: Count for arrears');
select is(pg_temp.try(2, $$update public.payments set deleted_at = now()$$), 'ok', 'payments: Remove payment');
select is(pg_temp.try(2, $$delete from public.payments$$), '42501', 'payments: no hard delete');

-- --------------------------------------------------------------- deposits
select is(pg_temp.try(2, format($$insert into public.deposits (member_id, amount, fee, recorded_by_member_id)
  values (%L, 1000, 0, %L)$$, pg_temp.mid('Kevin'), pg_temp.mid('Aline'))), '42501',
  'deposits: can''t record in someone else''s name');
select is(pg_temp.try(2, format($$insert into public.deposits (member_id, amount, fee, deposited_on, reference, note)
  values (%L, 5000, 100, '2026-11-16', 'REF', 'bank')$$, pg_temp.mid('Kevin'))), 'ok', 'deposits: a member records a deposit');
select is((select recorded_by_member_id from public.deposits where note = 'bank'), pg_temp.mid('Kevin'),
  'deposits: recorded by the one who did it');
select is(pg_temp.try(2, format($$update public.deposits set member_id = %L$$, pg_temp.mid('Aline'))), '42501',
  'deposits: can''t move a deposit to someone else');
select is(pg_temp.try(2, format($$update public.deposits set recorded_by_member_id = %L$$, pg_temp.mid('Aline'))), '42501',
  'deposits: can''t change who recorded it');
select is(pg_temp.try(2, $$update public.deposits set amount = 1, fee = 0$$), '42501', 'deposits: no amount changes');
select is(pg_temp.try(2, $$update public.deposits set deleted_at = now()$$), 'ok', 'deposits: Remove deposit');

-- ----------------------------------------------------- the rest the app writes
select is(pg_temp.try(2, format($$insert into public.sms_templates (sender, pattern, sample, created_by_member_id)
  values ('M-Money', '^x$', 'x', %L)$$, pg_temp.mid('Aline'))), 'ok', 'sms_templates: Reader setup saves a template');
select is((select created_by_member_id from public.sms_templates where pattern = '^x$'), pg_temp.mid('Kevin'),
  'sms_templates: made by the one who did it, whatever the app sent');
select is(pg_temp.try(2, $$update public.sms_templates set pattern = '.*'$$), '42501', 'sms_templates: no edits');
select is(pg_temp.try(2, $$update public.message_templates set english = english || ' ' where kind = 'reminder'$$), 'ok',
  'message_templates: a member edits the wording');
select is((select updated_by_member_id from public.message_templates where kind = 'reminder'), pg_temp.mid('Kevin'),
  'message_templates: edited by the one who did it');
select is(pg_temp.try(2, format($$update public.message_templates set updated_by_member_id = %L$$, pg_temp.mid('Aline'))),
  '42501', 'message_templates: can''t change who edited it');
select is(pg_temp.try(2, $$update public.message_templates set kind = kind$$), '42501', 'message_templates: no kind changes');
select is(pg_temp.try(2, $$update public.settings set deadline_time = '19:00', missed_alert_offset = '7 hours',
  overpay_alerts = true, reader_silence_hours = 6, payment_push = true$$), 'ok', 'settings: every setting the app changes');
select is(pg_temp.try(2, $$update public.settings set id = id$$), '42501', 'settings: nothing else');
select is(pg_temp.try(2, $$update public.vehicles set plate = 'RD 203 B', is_active = true,
  deleted_at = null$$), 'ok', 'vehicles: the vehicle form, switch, delete');
-- vehicles_before() runs as the phone: what it calls must be executable by it
-- (a plan cached earlier in this session by the superuser would hide it).
select ok(has_function_privilege('authenticated', 'private.clean_usernames(text[])', 'execute'),
  'vehicles: the form trigger can tidy MoMo names as the phone');
select is(pg_temp.try(2, $$update public.vehicles set momo_usernames = '{ERIC}'$$), 'P0001',
  'vehicles: a driver''s MoMo names change only with update_driver (0.11.0: the old app is told to update)');
select is(pg_temp.try(2, $$update public.vehicles set dues_through = '2020-01-01'$$), '42501', 'vehicles: no dues_through');
select is(pg_temp.try(2, $$update public.vehicles set created_at = now()$$), '42501', 'vehicles: no created_at');
select is(pg_temp.try(2, $$insert into public.vehicles (id, driver_name, plate, phone, amount, start_date)
  values (gen_random_uuid(), 'X', 'RX 1', '1', 1, '2026-11-16')$$), '42501', 'vehicles: no choosing the id');

-- ------------------------------------------- tables and views the app never writes
select is(pg_temp.try(1, format('insert into %s default values', t)), '42501', t || ': an owner can''t insert')
from unnest(array['public.devices', 'public.team_requests', 'public.team_log', 'public.alerts', 'public.dues',
                  'public.allocations', 'public.day_ledger', 'public.excused_days']) t;
select is(pg_temp.try(1, format('delete from %s', t)), '42501', t || ': an owner can''t delete')
from unnest(array['public.devices', 'public.team_requests', 'public.team_log', 'public.alerts', 'public.dues',
                  'public.allocations', 'public.day_ledger', 'public.excused_days', 'public.members',
                  'public.vehicles', 'public.deposits', 'public.settings']) t;
select is(pg_temp.try(1, format($$update public.devices set member_id = %L where id = %L$$,
  pg_temp.mid('Aline'), pg_temp.phone(2))), '42501', 'devices: an owner can''t re-point a phone by hand');
select is(pg_temp.try(2, $$update public.team_requests set decision = 'approved'$$), '42501',
  'team_requests: no approving by hand');
select is(pg_temp.try(2, $$update public.excused_days set undone_at = now()$$), '42501', 'excused_days: no edits by hand');
select isnt(pg_temp.try(1, format('update %s set vehicle_id = vehicle_id', v)), 'ok', v || ': no writes through the view')
from unnest(array['public.v_dues', 'public.v_vehicle_today', 'public.v_day_ledger']) v;
select is(pg_temp.try(1, 'truncate public.payments'), '42501', 'nobody truncates (it skips row rules)');

-- --------------------------------------------- managers and the publishable key
select is(pg_temp.try(3, $$update public.members set momo_number = '0700' where name = 'Kevin'$$), 'ok', '(no error...)');
select is((select momo_number from public.members where name = 'Kevin'), '0788000111', '... but a manager changes no row');
select is(pg_temp.try_anon($$insert into public.members (name) values ('Anon')$$), '42501', 'anon: no members');
select is(pg_temp.try_anon($$insert into public.payments (vehicle_id, amount, paid_at, source)
  values ('b1000000-0000-0000-0000-000000000001', 1, now(), 'cash')$$), '42501', 'anon: no payments');
select is(pg_temp.try_anon($$update public.settings set deadline_time = '01:00'$$), '42501', 'anon: no settings');
select is(pg_temp.try_anon('truncate public.members'), '42501', 'anon: no truncate');

-- ---------------------------------------------------------- the sign-up hook
select is(
  (select array_agg(coalesce(r.rolname, 'PUBLIC') order by 1)::text
   from pg_proc p cross join aclexplode(p.proacl) a left join pg_roles r on r.oid = a.grantee
   where p.oid = 'public.hook_before_user_created(jsonb)'::regprocedure and a.grantee <> p.proowner),
  '{supabase_auth_admin}', 'hook: supabase_auth_admin is the only role that may call it (not PUBLIC, anon, authenticated, service_role)');
select is(pg_temp.try(1, $$select public.hook_before_user_created('{"user":{"is_anonymous":true}}')$$), '42501',
  'hook: an owner''s phone can''t call it');
select is(pg_temp.try_anon($$select public.hook_before_user_created('{"user":{"is_anonymous":true}}')$$), '42501',
  'hook: the publishable key can''t call it');

select * from finish();
rollback;
