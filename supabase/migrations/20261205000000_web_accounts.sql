-- 0.10.0: website accounts for managers, invite-only; "I'm new" waits for an owner.
--
-- Sign-ups: Supabase Auth still allows sign-ups (the phones sign in
-- anonymously), but the before_user_created hook below lets only anonymous
-- users through. Every other sign-up (Google, email, phone) is refused. An
-- owner creates website accounts with the create-account Edge Function
-- (admin API, which skips the hook); the person then signs in with Google
-- using the same address and Supabase links it to that account.
--
-- A website account is a devices row with kind = 'web' (the auth user's id),
-- linked to a manager or member. It counts only while:
--   * it is not disabled (disable-account, or the member was removed),
--   * the request carries a session that still exists in auth.sessions
--     (an owner's "Sign out" deletes them: access ends at once), and
--   * that session was used in the last 7 days.
-- An owner's web login never counts: owners use the phone app.

-- ------------------------------------------------------------- the hook
-- Dashboard: Authentication → Auth Hooks → Before User Created → this function.
create function public.hook_before_user_created(event jsonb) returns jsonb
language plpgsql stable set search_path = '' as $$
begin
  if coalesce((event -> 'user' ->> 'is_anonymous')::boolean, false) then
    return '{}'::jsonb;
  end if;
  return jsonb_build_object('error', jsonb_build_object(
    'http_code', 403,
    'message', 'Motor Track accounts are by invitation only. Ask an owner to add you.'));
end $$;
revoke all on function public.hook_before_user_created(jsonb) from public, anon, authenticated;
grant execute on function public.hook_before_user_created(jsonb) to supabase_auth_admin;

-- ------------------------------------------------------ website accounts
alter table public.devices add column kind text not null default 'phone' check (kind in ('phone', 'web'));
alter table public.devices add column disabled_at timestamptz;
comment on column public.devices.kind is
  'phone: an app install (anonymous user). web: a website account an owner created (create-account).';
comment on column public.devices.disabled_at is 'Website accounts only: switched off by an owner (disable-account).';

-- No phone or website changes its own devices row directly any more: every
-- write goes through a security-definer function (register_push, the Reader
-- functions...). The old policy let a phone point itself at another member,
-- an owner included.
drop policy "phone updates itself" on public.devices;
drop policy "phone reads itself" on public.devices;
create policy "phone reads itself" on public.devices for select to authenticated
  using (id = (select auth.uid()) and (select private.is_team()));

-- The session this request was made with still exists and was used in the last 7 days.
create function private.web_session_ok() returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from auth.sessions s
    where s.id = nullif(auth.jwt() ->> 'session_id', '')::uuid
      and s.user_id = auth.uid()
      and (s.not_after is null or s.not_after > private.now())
      and greatest(s.created_at, s.updated_at, s.refreshed_at at time zone 'UTC')
          > private.now() - interval '7 days')
$$;
revoke all on function private.web_session_ok() from public;

-- Every rule goes through these two, so they decide what a website account sees.
create or replace function private.my_member_id() returns uuid
language sql stable security definer set search_path = '' as $$
  select m.id from public.devices dv join public.members m on m.id = dv.member_id
  where dv.id = auth.uid() and m.removed_at is null
    and (dv.kind = 'phone'
         or (dv.disabled_at is null and m.role in ('manager', 'member') and private.web_session_ok()))
$$;

create or replace function private.my_role() returns text
language sql stable security definer set search_path = '' as $$
  select m.role from public.devices dv join public.members m on m.id = dv.member_id
  where dv.id = auth.uid() and m.removed_at is null
    and (dv.kind = 'phone'
         or (dv.disabled_at is null and m.role in ('manager', 'member') and private.web_session_ok()))
$$;

-- Ends a website account's sessions (signed out everywhere, at once).
create function private.end_web_sessions(p_user uuid) returns void
language sql security definer set search_path = '' as $$
  delete from auth.sessions where user_id = p_user
    and exists (select 1 from public.devices d where d.id = p_user and d.kind = 'web')
$$;
revoke all on function private.end_web_sessions(uuid) from public;

-- Hourly: delete website sessions unused for 7 days, so the browser is signed
-- out too (my_role already ignores them).
create function private.end_idle_web_sessions() returns integer
language plpgsql security definer set search_path = '' as $$
declare
  n integer;
begin
  delete from auth.sessions s using public.devices d
  where d.id = s.user_id and d.kind = 'web'
    and greatest(s.created_at, s.updated_at, s.refreshed_at at time zone 'UTC') <= private.now() - interval '7 days';
  get diagnostics n = row_count;
  return n;
end $$;
revoke all on function private.end_idle_web_sessions() from public;
select cron.schedule('motor-track-web-sessions', '17 * * * *', 'select private.end_idle_web_sessions()');

-- The owner behind an Edge Function call: the member id if p_caller is an
-- owner's phone, else null. (The functions verify the caller's token first.)
create function private.owner_member(p_caller uuid) returns uuid
language sql stable security definer set search_path = '' as $$
  select m.id from public.devices dv join public.members m on m.id = dv.member_id
  where dv.id = p_caller and dv.kind = 'phone' and m.role = 'owner' and m.removed_at is null
$$;
revoke all on function private.owner_member(uuid) from public;

create function private.norm_email(p text) returns text
language sql immutable set search_path = '' as $$
  select lower(btrim(coalesce(p, '')))
$$;

-- Why create-account must refuse, or null. p_new_user: the auth user just
-- created for this email (the second check, after it exists).
create function private.web_account_problem(
  p_caller uuid, p_email text, p_member_id uuid, p_name text, p_role text, p_new_user uuid default null
) returns text
language plpgsql stable security definer set search_path = '' as $$
declare
  owner_id uuid := private.owner_member(p_caller);
  e text := private.norm_email(p_email);
  m public.members;
begin
  if owner_id is null then
    return 'not_owner';
  end if;
  if length(e) > 254 or e !~ '^[^@\s]+@[^@\s]+\.[^@\s.]+$' then
    return 'invalid_email';
  end if;
  if exists (select 1 from auth.users u where lower(u.email) = e and u.id is distinct from p_new_user)
     or exists (select 1 from auth.identities i where lower(i.email) = e and i.user_id is distinct from p_new_user) then
    return 'email_taken';
  end if;
  if (select count(*) from public.team_log
      where action = 'web_account_created' and actor = owner_id and at > now() - interval '1 hour') >= 10 then
    return 'too_many';
  end if;
  if p_member_id is not null then
    select * into m from public.members where id = p_member_id and removed_at is null;
    if not found then
      return 'member_not_found';
    end if;
    if m.role not in ('manager', 'member') or (p_role is not null and p_role <> m.role) then
      return 'invalid_role';
    end if;
    if exists (select 1 from public.devices where member_id = m.id and kind = 'web' and disabled_at is null
               and id is distinct from p_new_user) then
      return 'has_web_account';
    end if;
  else
    if coalesce(p_role, '') not in ('manager', 'member') then
      return 'invalid_role';
    end if;
    if coalesce(btrim(p_name), '') = '' then
      return 'name_required';
    end if;
    if exists (select 1 from public.members where lower(btrim(name)) = lower(btrim(p_name)) and removed_at is null)
       or exists (select 1 from public.team_requests where kind = 'join' and decided_at is null
                  and expires_at > now() and lower(btrim(new_name)) = lower(btrim(p_name))) then
      return 'name_taken';
    end if;
  end if;
  return null;
end $$;
revoke all on function private.web_account_problem(uuid, text, uuid, text, text, uuid) from public;

-- create-account, step 1 (before the auth user exists). Service role only.
create function public.web_account_check(
  p_caller uuid, p_email text, p_member_id uuid default null, p_name text default null, p_role text default null
) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  problem text := private.web_account_problem(p_caller, p_email, p_member_id, p_name, p_role);
begin
  if problem is not null then
    return jsonb_build_object('status', problem);
  end if;
  return jsonb_build_object('status', 'ok', 'email', private.norm_email(p_email));
end $$;

-- create-account, step 2: the auth user exists; link it to the member (or a new one).
create function public.web_account_attach(
  p_caller uuid, p_user_id uuid, p_email text,
  p_member_id uuid default null, p_name text default null, p_role text default null
) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  problem text := private.web_account_problem(p_caller, p_email, p_member_id, p_name, p_role, p_user_id);
  e text := private.norm_email(p_email);
  m public.members;
begin
  if problem is not null then
    return jsonb_build_object('status', problem);
  end if;
  if not exists (select 1 from auth.users where id = p_user_id and lower(email) = e and not is_anonymous) then
    return jsonb_build_object('status', 'user_not_found');
  end if;
  if p_member_id is not null then
    select * into m from public.members where id = p_member_id;
  else
    insert into public.members (name, role) values (btrim(p_name), p_role) returning * into m;
    insert into public.team_log (actor, action, member_id, detail)
    values (private.owner_member(p_caller), 'joined', m.id, 'website account');
  end if;
  insert into public.devices (id, member_id, kind, platform) values (p_user_id, m.id, 'web', 'web');
  insert into public.team_log (actor, action, member_id, device_id, detail)
  values (private.owner_member(p_caller), 'web_account_created', m.id, p_user_id, e);
  return jsonb_build_object('status', 'ok', 'member_id', m.id, 'role', m.role);
end $$;

-- disable-account (before the ban). Service role only.
create function public.web_account_disable(p_caller uuid, p_user_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  owner_id uuid := private.owner_member(p_caller);
  d public.devices;
begin
  if owner_id is null then
    return jsonb_build_object('status', 'not_owner');
  end if;
  select * into d from public.devices where id = p_user_id and kind = 'web' for update;
  if not found then
    return jsonb_build_object('status', 'not_found');
  end if;
  if d.disabled_at is null then
    update public.devices set disabled_at = now() where id = d.id;
    insert into public.team_log (actor, action, member_id, device_id)
    values (owner_id, 'web_account_disabled', d.member_id, d.id);
  end if;
  perform private.end_web_sessions(d.id);
  return jsonb_build_object('status', 'ok');
end $$;

revoke all on function public.web_account_check(uuid, text, uuid, text, text),
  public.web_account_attach(uuid, uuid, text, uuid, text, text),
  public.web_account_disable(uuid, uuid) from public, anon, authenticated;
grant execute on function public.web_account_check(uuid, text, uuid, text, text),
  public.web_account_attach(uuid, uuid, text, uuid, text, text),
  public.web_account_disable(uuid, uuid) to service_role;

-- Owners (phone app): the website accounts.
create function public.web_accounts() returns jsonb
language sql stable security definer set search_path = '' as $$
  select case when private.is_owner() then coalesce(jsonb_agg(jsonb_build_object(
      'user_id', d.id, 'email', u.email, 'member_id', d.member_id, 'name', m.name, 'role', m.role,
      'member_removed', m.removed_at is not null, 'created_at', d.created_at, 'disabled_at', d.disabled_at,
      'last_used_at', s.last_used,
      'signed_in', s.last_used is not null and s.last_used > private.now() - interval '7 days'
    ) order by d.created_at), '[]'::jsonb) end
  from public.devices d
  join public.members m on m.id = d.member_id
  left join auth.users u on u.id = d.id
  left join lateral (
    select max(greatest(x.created_at, x.updated_at, x.refreshed_at at time zone 'UTC')) as last_used
    from auth.sessions x where x.user_id = d.id
  ) s on true
  where d.kind = 'web'
$$;

-- Owners: sign a website account out everywhere, now. It can sign in again.
create function public.sign_out_web_account(p_user_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  d public.devices;
begin
  if not private.is_owner() then
    return jsonb_build_object('status', 'not_owner');
  end if;
  select * into d from public.devices where id = p_user_id and kind = 'web';
  if not found then
    return jsonb_build_object('status', 'not_found');
  end if;
  perform private.end_web_sessions(d.id);
  perform private.log_team('web_signed_out', d.member_id, d.id);
  return jsonb_build_object('status', 'ok');
end $$;

revoke execute on function public.web_accounts(), public.sign_out_web_account(uuid) from public, anon;
grant execute on function public.web_accounts(), public.sign_out_web_account(uuid) to authenticated;

-- Phones only, from here on: the phone list, signing a phone out, "Sign out" on the phone.
create or replace function public.team_phones() returns jsonb
language sql stable security definer set search_path = '' as $$
  select case when private.is_owner() then coalesce(jsonb_agg(jsonb_build_object(
      'id', d.id, 'member_id', d.member_id, 'is_reader', d.is_reader, 'platform', d.platform,
      'created_at', d.created_at, 'updated_at', d.updated_at, 'last_checked_at', d.last_checked_at,
      'this_phone', d.id = auth.uid()) order by d.created_at), '[]'::jsonb) end
  from public.devices d
  where d.kind = 'phone'
$$;

create or replace function public.sign_out_device(p_device_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  d public.devices;
begin
  if not private.is_owner() then
    return jsonb_build_object('status', 'not_owner');
  end if;
  delete from public.devices where id = p_device_id and kind = 'phone' returning * into d;
  if not found then
    return jsonb_build_object('status', 'not_found');
  end if;
  perform private.log_team('signed_out', d.member_id, d.id);
  return jsonb_build_object('status', 'ok');
end $$;

create or replace function public.leave_this_phone() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  d public.devices;
begin
  delete from public.devices where id = auth.uid() and kind = 'phone' returning * into d;
  if not found then
    return jsonb_build_object('status', 'not_found');
  end if;
  perform private.log_team('signed_out', d.member_id, d.id, 'signed out on the phone itself');
  return jsonb_build_object('status', 'ok');
end $$;

-- Removing a member: phones signed out as before; website accounts switched off.
create or replace function private.apply_team_change(p_kind text, p_member uuid, p_role text) returns void
language plpgsql security definer set search_path = '' as $$
declare
  w uuid;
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
    update public.members set role = p_role where id = p_member;
    perform private.log_team('role_changed', p_member, null, p_role);
  end if;
  perform set_config('app.team_change', 'off', true);
end $$;

-- ------------------------------------------------ "I'm new" needs an owner
alter table public.team_requests alter column member_id drop not null;
alter table public.team_requests add column new_name text;
alter table public.team_requests drop constraint team_requests_kind_check;
alter table public.team_requests drop constraint team_requests_check;
alter table public.team_requests add constraint team_requests_kind_check
  check (kind in ('link', 'join', 'demote', 'remove'));
alter table public.team_requests add constraint team_requests_device_check
  check ((kind in ('link', 'join')) = (device_id is not null));
alter table public.team_requests add constraint team_requests_member_check
  check (kind = 'join' or member_id is not null);
alter table public.team_requests add constraint team_requests_new_name_check
  check ((kind = 'join') = (new_name is not null));
comment on column public.team_requests.new_name is 'join: the name typed under "I''m new". member_id is set once approved.';

-- "I'm new" no longer joins straight away (except the very first person, when
-- the team has no owner yet to approve anyone): it asks the owners, like
-- "I've joined before".
create or replace function public.join_team(p_code text, p_name text default null, p_member_id uuid default null)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  err text := private.team_code_error(p_code);
  nm text := btrim(coalesce(p_name, ''));
  m public.members;
  r public.team_requests;
begin
  if err is not null then
    return jsonb_build_object('ok', false, 'error', err);
  end if;
  if p_member_id is not null then
    select * into m from public.members where id = p_member_id and removed_at is null;
    if not found then
      return jsonb_build_object('ok', false, 'error', 'member_not_found');
    end if;
    if exists (select 1 from public.devices where id = auth.uid() and member_id = m.id) then
      return jsonb_build_object('ok', true, 'member', to_jsonb(m));
    end if;
    update public.team_requests set decision = 'expired', decided_at = now()
    where member_id = m.id and kind = 'link' and decided_at is null and expires_at <= now();
    select * into r from public.team_requests
    where kind = 'link' and member_id = m.id and device_id = auth.uid() and decided_at is null;
    if not found then
      if exists (select 1 from public.team_requests
                 where kind = 'link' and member_id = m.id and decided_at is null) then
        return jsonb_build_object('ok', false, 'error', 'request_pending_elsewhere');
      end if;
      update public.team_requests set decision = 'cancelled', decided_at = now()
      where kind = 'join' and device_id = auth.uid() and decided_at is null;
      insert into public.team_requests (kind, member_id, device_id) values ('link', m.id, auth.uid())
      returning * into r;
      perform private.log_team('link_requested', m.id, auth.uid());
      perform private.send_push_to('New phone wants to sign in',
        'A new phone asks to sign in as ' || m.name || '. Approve or reject it in Settings → Team.',
        jsonb_build_object('type', 'team_request', 'request_id', r.id), null, 'owners');
    end if;
    return jsonb_build_object('ok', false, 'error', 'approval_needed', 'request_id', r.id,
                              'expires_at', r.expires_at, 'member_name', m.name);
  end if;

  if nm = '' then
    return jsonb_build_object('ok', false, 'error', 'name_required');
  end if;
  if exists (select 1 from public.members where lower(btrim(name)) = lower(nm) and removed_at is null) then
    return jsonb_build_object('ok', false, 'error', 'name_taken');
  end if;
  if private.owner_count() = 0 then
    insert into public.members (name) values (nm) returning * into m;   -- role: manager
    insert into public.devices (id, member_id) values (auth.uid(), m.id)
    on conflict (id) do update set member_id = excluded.member_id, updated_at = now();
    perform private.log_team('joined', m.id, auth.uid());
    return jsonb_build_object('ok', true, 'member', to_jsonb(m));
  end if;

  update public.team_requests set decision = 'expired', decided_at = now()
  where kind = 'join' and decided_at is null and expires_at <= now();
  select * into r from public.team_requests
  where kind = 'join' and device_id = auth.uid() and decided_at is null and lower(new_name) = lower(nm);
  if not found then
    if exists (select 1 from public.team_requests
               where kind = 'join' and decided_at is null and lower(btrim(new_name)) = lower(nm)) then
      return jsonb_build_object('ok', false, 'error', 'name_pending');
    end if;
    update public.team_requests set decision = 'cancelled', decided_at = now()
    where kind in ('join', 'link') and device_id = auth.uid() and decided_at is null;
    insert into public.team_requests (kind, device_id, new_name) values ('join', auth.uid(), nm)
    returning * into r;
    perform private.log_team('join_requested', null, auth.uid(), nm);
    perform private.send_push_to('New person wants to join',
      nm || ' asks to join the team on a new phone. Approve or reject it in Settings → Team.',
      jsonb_build_object('type', 'team_request', 'request_id', r.id), null, 'owners');
  end if;
  return jsonb_build_object('ok', false, 'error', 'approval_needed', 'request_id', r.id,
                            'expires_at', r.expires_at, 'member_name', r.new_name);
end $$;

create or replace function public.my_link_request() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  r public.team_requests;
begin
  select * into r from public.team_requests where kind in ('link', 'join') and device_id = auth.uid()
  order by created_at desc limit 1;
  if not found then
    return jsonb_build_object('status', 'none');
  end if;
  return jsonb_build_object('status', case
      when r.decision is not null then r.decision
      when r.expires_at <= now() then 'expired'
      else 'pending' end,
    'request_id', r.id, 'expires_at', r.expires_at);
end $$;

create or replace function public.decide_team_request(p_request_id uuid, p_approve boolean, p_sign_out_old boolean default false)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  r public.team_requests;
  me uuid := private.my_member_id();
  m public.members;
begin
  if not private.is_owner() then
    return jsonb_build_object('status', 'not_owner');
  end if;
  select * into r from public.team_requests where id = p_request_id for update;
  if not found or r.decided_at is not null then
    return jsonb_build_object('status', 'not_found');
  end if;
  if r.expires_at <= now() then
    update public.team_requests set decision = 'expired', decided_at = now() where id = r.id;
    return jsonb_build_object('status', 'expired');
  end if;
  -- A new phone claiming to be me: someone else must approve it. My own demote/remove request: likewise.
  if r.member_id = me and r.kind = 'link' or r.requested_by = me then
    return jsonb_build_object('status', 'not_allowed');
  end if;

  if not p_approve then
    update public.team_requests set decision = 'rejected', decided_at = now(), decided_by = me where id = r.id;
    perform private.log_team(r.kind || '_rejected', r.member_id, r.device_id, r.new_name);
    return jsonb_build_object('status', 'rejected');
  end if;

  if r.kind = 'join' then
    if exists (select 1 from public.members where lower(btrim(name)) = lower(r.new_name) and removed_at is null) then
      return jsonb_build_object('status', 'name_taken');
    end if;
    insert into public.members (name) values (r.new_name) returning * into m;   -- role: manager
    insert into public.devices (id, member_id) values (r.device_id, m.id)
    on conflict (id) do update set member_id = excluded.member_id, updated_at = now();
    r.member_id := m.id;
    update public.team_requests set member_id = m.id where id = r.id;
  elsif r.kind = 'link' then
    if p_sign_out_old then
      delete from public.devices where member_id = r.member_id and kind = 'phone';
      perform private.log_team('signed_out', r.member_id, null, 'old phones, when approving a new one');
    end if;
    insert into public.devices (id, member_id) values (r.device_id, r.member_id)
    on conflict (id) do update set member_id = excluded.member_id, updated_at = now();
  else
    if (select role from public.members where id = r.member_id) = 'owner' and private.owner_count() <= 1 then
      return jsonb_build_object('status', 'last_owner');
    end if;
    perform private.apply_team_change(r.kind, r.member_id, r.new_role);
  end if;
  update public.team_requests set decision = 'approved', decided_at = now(), decided_by = me where id = r.id;
  perform private.log_team(r.kind || '_approved', r.member_id, r.device_id);
  return jsonb_build_object('status', 'approved');
end $$;
