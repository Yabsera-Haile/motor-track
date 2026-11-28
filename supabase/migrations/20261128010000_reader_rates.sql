-- 0.8.0: a Reader phone puts a payment from a name on no bike on Needs review
-- when the amount is a whole number of some bike's rate (or the surname is a
-- known username's). reader_sync now also sends the rates. Same signature and
-- the same keys as before, so Readers on 0.7 (which read only "usernames") keep
-- working; a second overload would make the call ambiguous, so none is added.

create or replace function public.reader_sync(p_key text, p_unreadable integer default 0) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  d public.devices;
begin
  select * into d from public.devices where reader_key_hash = private.key_hash(p_key) and is_reader;
  if not found then
    return jsonb_build_object('ok', false, 'error', 'bad_key');
  end if;
  update public.devices
  set last_checked_at = now(), unreadable_count = greatest(coalesce(p_unreadable, 0), 0)
  where id = d.id;
  update public.alerts set resolved_at = now()
  where type = 'reader_silent' and device_id = d.id and resolved_at is null;
  return jsonb_build_object(
    'ok', true,
    'usernames', coalesce(
      (select jsonb_agg(distinct u) from public.vehicles v, unnest(v.momo_usernames) u where v.deleted_at is null),
      '[]'::jsonb),
    'rates', coalesce(
      (select jsonb_agg(distinct v.amount) from public.vehicles v where v.deleted_at is null and v.amount > 0),
      '[]'::jsonb));
end $$;

-- create or replace keeps the existing grants; restated so this file stands alone.
revoke execute on function public.reader_sync(text, integer) from public;
grant execute on function public.reader_sync(text, integer) to anon, authenticated;
