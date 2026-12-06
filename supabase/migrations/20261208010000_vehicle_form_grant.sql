-- The vehicle form (0.10.0 app: insert/update on vehicles; 0.11.0 app: plate
-- and terms) runs private.vehicles_before() as the phone's own role, and it
-- tidies MoMo names with private.clean_usernames(). Without this grant a phone
-- gets "permission denied for function clean_usernames" on a fresh connection.
-- (pgTAP didn't see it: a plan cached by the superuser earlier in the same
-- session skips the check.) It only trims and de-duplicates text.
grant execute on function private.clean_usernames(text[]) to authenticated;
