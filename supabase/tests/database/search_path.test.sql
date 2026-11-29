-- The helpers keep working with their search path pinned (20261202000000).
-- Run with: npx supabase@3.0.0 test db
begin;
create extension if not exists pgtap with schema extensions;
select * from no_plan();

select is(
  (select count(*)::int from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'private'
     and p.proname in ('now', 'tz', 'local_date', 'today', 'at_local', 'day_end', 'norm_name', 'nth_due', 'rwf', 'short_date')
     and p.proconfig @> array['search_path=""']),
  10, 'all ten helpers have a pinned search path');

-- Same answers as before, even when the caller's search path is something else.
set local search_path = public, extensions;   -- not the private schema, and pgTAP stays reachable
set local app.now = '2026-11-18 23:30+02';
select is(private.now(), '2026-11-18 23:30+02'::timestamptz, 'now() follows app.now');
select is(private.tz(), 'Africa/Kigali', 'tz()');
select is(private.today(), '2026-11-18'::date, 'today() in Kigali, late in the evening');
select is(private.local_date('2026-11-18 22:30+00'), '2026-11-19'::date, 'local_date() crosses midnight in Kigali');
select is(private.at_local('2026-11-18', '20:00'), '2026-11-18 18:00+00'::timestamptz, 'at_local()');
select is(private.day_end('2026-11-18'), '2026-11-18 22:00+00'::timestamptz, 'day_end(): midnight in Kigali');
select is(private.norm_name('  xxx   Mugabo '), 'XXX MUGABO', 'norm_name()');
select is(private.nth_due('monthly', '2026-01-31', 1), '2026-02-28'::date, 'nth_due(): the 31st in a short month');
select is(private.nth_due('weekly', '2026-11-19', 2), '2026-12-03'::date, 'nth_due(): weekly');
select is(private.rwf(1234567), '1,234,567', 'rwf()');
select is(private.short_date('2026-11-18'), 'Wed 18 Nov', 'short_date()');

select * from finish();
rollback;
