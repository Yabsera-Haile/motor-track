-- 0.10.0: a Reader stops when its person becomes a manager.
--
-- The Reader's background job signs in with its own key, not the phone's
-- session, so a role change never reached it: a member's phone demoted to
-- manager kept uploading MoMo payments. Now demoting someone to manager
-- pauses their phones' Readers and tells the owners. An owner can let a paused
-- Reader go on, deliberately (Manage team → Allow this phone's Reader).
--
-- Paused, the phone keeps its setup and key. The heartbeat answers
-- reader_paused (the app waits; nothing is thrown away) and uploads are
-- refused with an error, so the payments wait in the phone's queue and go up
-- once an owner allows it. Removing someone signs their phones out, as before.

alter table public.devices add column reader_paused_at timestamptz;
alter table public.devices add column reader_allowed_at timestamptz;
alter table public.devices add column reader_allowed_by uuid references public.members (id);
comment on column public.devices.reader_paused_at is 'The Reader stopped: its person was made a manager. An owner can allow it (allow_reader).';
comment on column public.devices.reader_allowed_at is 'An owner let this phone''s Reader run although its person is a manager.';

-- Readers that already belong to a manager keep running: recorded as allowed, so
-- the live Reader doesn't stop when this goes out. (Owners see it in Manage team.)
update public.devices d set reader_allowed_at = now()
from public.members m
where m.id = d.member_id and m.role = 'manager' and d.is_reader and d.kind = 'phone';

-- Role changes: demoting to manager pauses that person's Readers.
create or replace function private.apply_team_change(p_kind text, p_member uuid, p_role text) returns void
language plpgsql security definer set search_path = '' as $$
declare
  w uuid;
  d public.devices;
  m public.members;
begin
  perform set_config('app.team_change', 'on', true);
  if p_kind = 'remove' then
    update public.members set removed_at = now(), removed_by = private.my_member_id(), role = 'manager'
    where id = p_member;
    delete from public.devices where member_id = p_member and kind = 'phone';   -- signs every phone out
    for w in update public.devices set disabled_at = coalesce(disabled_at, now())
             where member_id = p_member and kind = 'web' returning id loop
      perform private.end_web_sessions(w);
    end loop;
    update public.team_requests set decision = 'cancelled', decided_at = now()
    where member_id = p_member and decided_at is null;
    perform private.log_team('removed', p_member);
  else
    select * into m from public.members where id = p_member;
    update public.members set role = p_role where id = p_member;
    perform private.log_team('role_changed', p_member, null, p_role);
    if p_role = 'manager' and m.role in ('owner', 'member') then
      for d in update public.devices set reader_paused_at = now(), reader_allowed_at = null, reader_allowed_by = null
               where member_id = p_member and kind = 'phone' and is_reader and reader_paused_at is null
               returning * loop
        perform private.log_team('reader_paused', p_member, d.id, 'made a manager');
        perform private.send_push_to('Reader paused',
          m.name || ' is now a manager, so their phone stopped uploading MoMo payments. They wait on the phone. '
            || 'To let it go on, open Settings → Manage team → Allow this phone''s Reader.',
          jsonb_build_object('type', 'team_request', 'device_id', d.id), null, 'owners');
      end loop;
    end if;
  end if;
  perform set_config('app.team_change', 'off', true);
end $$;

-- Owners: let a paused Reader go on.
create function public.allow_reader(p_device_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  d public.devices;
begin
  if not private.is_owner() then
    return jsonb_build_object('status', 'not_owner');
  end if;
  select * into d from public.devices where id = p_device_id and kind = 'phone' and is_reader for update;
  if not found then
    return jsonb_build_object('status', 'not_found');
  end if;
  if d.reader_paused_at is not null then
    update public.devices
    set reader_paused_at = null, reader_allowed_at = now(), reader_allowed_by = private.my_member_id()
    where id = d.id;
    perform private.log_team('reader_allowed', d.member_id, d.id);
  end if;
  return jsonb_build_object('status', 'ok');
end $$;
revoke all on function public.allow_reader(uuid) from public, anon;
grant execute on function public.allow_reader(uuid) to authenticated;

-- The heartbeat: a paused Reader still checks in (so no "Reader quiet" alerts),
-- but is told to wait. Apps before 0.10.0 simply wait too.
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
  if d.reader_paused_at is not null then
    return jsonb_build_object('ok', false, 'error', 'reader_paused');
  end if;
  return jsonb_build_object(
    'ok', true,
    'usernames', coalesce(
      (select jsonb_agg(distinct u) from public.vehicles v, unnest(v.momo_usernames) u where v.deleted_at is null),
      '[]'::jsonb),
    'rates', coalesce(
      (select jsonb_agg(distinct v.amount) from public.vehicles v where v.deleted_at is null and v.amount > 0),
      '[]'::jsonb));
end $$;

-- Uploads from a paused Reader fail (an HTTP error), so the phone keeps them queued.
create or replace function public.reader_ingest(
  p_key text, p_amount integer, p_paid_at timestamptz, p_sender_name text, p_sender_phone text, p_tx_id text
) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  d public.devices;
begin
  select * into d from public.devices where reader_key_hash = private.key_hash(p_key) and is_reader;
  if not found then
    return jsonb_build_object('status', 'bad_key');
  end if;
  if d.reader_paused_at is not null then
    raise exception 'reader_paused' using errcode = 'P0001',
      hint = 'An owner has to allow this phone''s Reader (Settings → Manage team).';
  end if;
  return private.ingest(d.member_id, d.id, p_amount, p_paid_at, p_sender_name, p_sender_phone, p_tx_id);
end $$;

-- The phone list shows a paused or allowed Reader.
create or replace function public.team_phones() returns jsonb
language sql stable security definer set search_path = '' as $$
  select case when private.is_owner() then coalesce(jsonb_agg(jsonb_build_object(
      'id', d.id, 'member_id', d.member_id, 'is_reader', d.is_reader, 'platform', d.platform,
      'created_at', d.created_at, 'updated_at', d.updated_at, 'last_checked_at', d.last_checked_at,
      'reader_paused_at', d.reader_paused_at, 'reader_allowed_at', d.reader_allowed_at,
      'this_phone', d.id = auth.uid()) order by d.created_at), '[]'::jsonb) end
  from public.devices d
  where d.kind = 'phone'
$$;
