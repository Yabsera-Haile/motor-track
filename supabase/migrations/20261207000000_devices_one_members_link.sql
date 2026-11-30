-- 0.10.0 fix: devices must have only one link to members.
--
-- reader_pause added devices.reader_allowed_by -> members. With two links the
-- database API can no longer tell which one `devices?select=..., members(*)`
-- means and refuses it (PGRST201). The phone app asks exactly that at start
-- (Repo.start), and the website asks it to check access (web_auth.dart), so
-- phones couldn't start and managers were shown "no access".
--
-- reader_allowed_by stays as a plain record of which owner allowed the Reader.
-- Members are never deleted (removed_at), so the link protected nothing.
-- supabase/tests/database/devices_links.test.sql keeps it at one link, and
-- supabase/tests/functions/app_lookups.test.mjs runs the app's own lookups.

alter table public.devices drop constraint devices_reader_allowed_by_fkey;
comment on column public.devices.reader_allowed_by is
  'The owner (members.id) who allowed this Reader. Deliberately not a foreign key: devices must have exactly one link to members (member_id) or the app''s members(*) lookups break.';

-- Make the database API forget the old link now, not at its next restart.
notify pgrst, 'reload schema';
