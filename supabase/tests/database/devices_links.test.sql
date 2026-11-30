-- devices has exactly one link to members (20261207000000).
-- The phone app (Repo.start) and the website (web_auth.dart) both ask the
-- database API for `devices?select=..., members(*)`. A second foreign key from
-- devices to members makes that ambiguous and the API refuses it (PGRST201):
-- phones can't start and managers see "no access". Add a plain uuid column
-- instead, or name the link in both lookups first.
-- Run with: npx supabase@3.0.0 test db
begin;
create extension if not exists pgtap with schema extensions;
select plan(2);

select is(
  (select count(*)::int from pg_constraint
   where contype = 'f' and conrelid = 'public.devices'::regclass and confrelid = 'public.members'::regclass),
  1,
  'devices has exactly one foreign key to members');

select is(
  (select array_agg(a.attname::text) from pg_constraint c
   join pg_attribute a on a.attrelid = c.conrelid and a.attnum = any (c.conkey)
   where c.contype = 'f' and c.conrelid = 'public.devices'::regclass and c.confrelid = 'public.members'::regclass),
  array['member_id'],
  '... and it is member_id');

select * from finish();
rollback;
