-- 0.10.0: the app may write only the columns it writes.
--
-- Row rules (RLS) decide which rows a phone may change, not which columns.
-- Supabase grants anon and authenticated every privilege on every table, so
-- an owner's or member's phone could, through the API, rewrite who recorded a
-- payment or deposit, turn a cash payment into a MoMo one, rename or
-- re-date members, and so on. From here on:
--   * anon (the publishable key alone) writes nothing directly;
--   * the app's role writes only the columns the app sends, and the "who"
--     columns are set by the database;
--   * tables the app never writes (devices, team_requests, team_log, alerts,
--     dues, allocations, day_ledger, excused_days) and the views take no
--     direct writes at all.
-- Security-definer functions (join_team, ingest, the team functions...) run as
-- their owner and are not affected. Nobody gets TRUNCATE (it skips row rules).

revoke insert, update, delete, truncate, references, trigger on all tables in schema public from anon;
revoke insert, update, delete, truncate, references, trigger on all tables in schema public from authenticated;
-- New tables start closed too: grant what the app needs explicitly.
alter default privileges for role postgres in schema public
  revoke insert, update, delete, truncate, references, trigger on tables from anon, authenticated;

-- Payments: record cash or other (the row rule refuses source = momo), pick a
-- day for it, count it for arrears, remove it. recorded_by is the recorder.
grant insert (vehicle_id, amount, paid_at, source, held_by_member_id, note, tx_id) on public.payments to authenticated;
grant update (for_date, for_arrears, deleted_at) on public.payments to authenticated;

-- Deposits: record (for any member: who took it to the bank) and remove.
grant insert (member_id, amount, fee, deposited_on, reference, note) on public.deposits to authenticated;
grant update (deleted_at) on public.deposits to authenticated;

-- Members: only the MoMo number (Settings → Team). Names, roles and removals
-- change only through join_team and the team functions.
grant update (momo_number) on public.members to authenticated;

-- Vehicles: the vehicle form, switch on/off, delete.
grant insert (driver_name, plate, phone, momo_usernames, amount, frequency, first_due_date, rest_weekdays,
              start_date, is_active, on_ownership_plan) on public.vehicles to authenticated;
grant update (driver_name, plate, phone, momo_usernames, amount, frequency, first_due_date, rest_weekdays,
              start_date, is_active, on_ownership_plan, deleted_at) on public.vehicles to authenticated;

-- Settings and message wording.
grant update (deadline_time, missed_alert_offset, overpay_alerts, reader_silence_hours, payment_push)
  on public.settings to authenticated;
grant update (english, kinyarwanda) on public.message_templates to authenticated;

-- SMS templates (Reader setup). Older apps send created_by_member_id, so the
-- column stays writable, but the database sets it to the caller.
grant insert (sender, pattern, sample, created_by_member_id) on public.sms_templates to authenticated;

create function private.sms_templates_before() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is not null then
    new.created_by_member_id := private.current_member_id();
  end if;
  return new;
end $$;
create trigger sms_templates_before before insert on public.sms_templates
for each row execute function private.sms_templates_before();

-- The hook is for Supabase Auth only (Supabase also grants new functions to service_role).
revoke all on function public.hook_before_user_created(jsonb) from public, anon, authenticated, service_role;
grant execute on function public.hook_before_user_created(jsonb) to supabase_auth_admin;
