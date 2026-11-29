-- 0.10.0: switched-off website accounts can be turned back on, and a
-- switched-off address can be added again (for the same person or another).
--
-- Both reuse the auth user that address already has, so nothing new is made:
-- the database links it (again) and clears disabled_at, then the Edge
-- Function lifts the ban. An address that belongs to anything else (a live
-- website account, a phone that added an email, any other user) is still refused.

-- The switched-off website account this address belongs to, if that is all it belongs to.
create function private.disabled_web_user(p_email text) returns uuid
language sql stable security definer set search_path = '' as $$
  select d.id from public.devices d join auth.users u on u.id = d.id
  where d.kind = 'web' and d.disabled_at is not null and lower(u.email) = private.norm_email(p_email)
$$;
revoke all on function private.disabled_web_user(text) from public;

create or replace function private.web_account_problem(
  p_caller uuid, p_email text, p_member_id uuid, p_name text, p_role text, p_new_user uuid default null
) returns text
language plpgsql stable security definer set search_path = '' as $$
declare
  owner_id uuid := private.owner_member(p_caller);
  e text := private.norm_email(p_email);
  -- An address only a switched-off website account uses may be added again.
  reuse uuid := coalesce(p_new_user, private.disabled_web_user(e));
  m public.members;
begin
  if owner_id is null then
    return 'not_owner';
  end if;
  if length(e) > 254 or e !~ '^[^@\s]+@[^@\s]+\.[^@\s.]+$' then
    return 'invalid_email';
  end if;
  if exists (select 1 from auth.users u where lower(u.email) = e and u.id is distinct from reuse)
     or exists (select 1 from auth.identities i where lower(i.email) = e and i.user_id is distinct from reuse) then
    return 'email_taken';
  end if;
  -- The user being (re)linked may only be new or a switched-off website account.
  if reuse is not null and exists (select 1 from public.devices d where d.id = reuse
                                   and not (d.kind = 'web' and d.disabled_at is not null)) then
    return 'email_taken';
  end if;
  if (select count(*) from public.team_log
      where action in ('web_account_created', 'web_account_readded') and actor = owner_id
        and at > now() - interval '1 hour') >= 10 then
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
               and id is distinct from reuse) then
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

-- create-account, step 1. user_id: the switched-off account to reuse (no new auth user then).
create or replace function public.web_account_check(
  p_caller uuid, p_email text, p_member_id uuid default null, p_name text default null, p_role text default null
) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  problem text := private.web_account_problem(p_caller, p_email, p_member_id, p_name, p_role);
begin
  if problem is not null then
    return jsonb_build_object('status', problem);
  end if;
  return jsonb_build_object('status', 'ok', 'email', private.norm_email(p_email),
                            'user_id', private.disabled_web_user(p_email));
end $$;

-- create-account, step 2: link the new (or switched-off) auth user to the member.
create or replace function public.web_account_attach(
  p_caller uuid, p_user_id uuid, p_email text,
  p_member_id uuid default null, p_name text default null, p_role text default null
) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  problem text := private.web_account_problem(p_caller, p_email, p_member_id, p_name, p_role, p_user_id);
  e text := private.norm_email(p_email);
  readd boolean := exists (select 1 from public.devices where id = p_user_id);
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
  if readd then
    update public.devices set member_id = m.id, disabled_at = null, updated_at = now() where id = p_user_id;
  else
    insert into public.devices (id, member_id, kind, platform) values (p_user_id, m.id, 'web', 'web');
  end if;
  insert into public.team_log (actor, action, member_id, device_id, detail)
  values (private.owner_member(p_caller), case when readd then 'web_account_readded' else 'web_account_created' end,
          m.id, p_user_id, e);
  return jsonb_build_object('status', 'ok', 'member_id', m.id, 'role', m.role, 'readded', readd);
end $$;

-- enable-account (before the ban is lifted): the same person, back on. Service role only.
create function public.web_account_enable(p_caller uuid, p_user_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  owner_id uuid := private.owner_member(p_caller);
  d public.devices;
  m public.members;
begin
  if owner_id is null then
    return jsonb_build_object('status', 'not_owner');
  end if;
  select * into d from public.devices where id = p_user_id and kind = 'web' for update;
  if not found then
    return jsonb_build_object('status', 'not_found');
  end if;
  select * into m from public.members where id = d.member_id;
  if m.removed_at is not null then
    return jsonb_build_object('status', 'member_removed');
  end if;
  if m.role not in ('manager', 'member') then
    return jsonb_build_object('status', 'invalid_role');
  end if;
  if exists (select 1 from public.devices where member_id = m.id and kind = 'web' and disabled_at is null
             and id <> d.id) then
    return jsonb_build_object('status', 'has_web_account');
  end if;
  if d.disabled_at is not null then
    update public.devices set disabled_at = null where id = d.id;
    insert into public.team_log (actor, action, member_id, device_id)
    values (owner_id, 'web_account_enabled', d.member_id, d.id);
  end if;
  return jsonb_build_object('status', 'ok');
end $$;

revoke all on function public.web_account_enable(uuid, uuid) from public, anon, authenticated;
grant execute on function public.web_account_enable(uuid, uuid) to service_role;
