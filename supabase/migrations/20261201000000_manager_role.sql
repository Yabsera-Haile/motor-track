-- 0.9.0: the manager role, approvals for re-linking a phone, and owners
-- managing the team.
--
-- Roles: owner (everything), member (the team, as before), manager (sees
-- bikes, statuses, day colours, percentages; calls and messages drivers;
-- never sees an amount and changes nothing). "I'm new" now makes a manager;
-- only an owner promotes.
--
-- How managers are kept away from money: every app phone is the same
-- Postgres role (authenticated), so it is done with row rules. is_member()
-- and current_member_id() now answer only for owners and members, so every
-- existing rule and function (payments, deposits, dues, alerts, vehicles,
-- members, the money views, ingest, the Reader...) refuses managers without
-- being rewritten. Managers read through the manager_* functions below,
-- which return no amounts and check the caller themselves.

-- ------------------------------------------------------------------ helpers
alter table public.members add column removed_at timestamptz;
alter table public.members add column removed_by uuid references public.members (id);
alter table public.members alter column role set default 'manager';
-- A removed member's name can be used again.
drop index public.members_name_key;
create unique index members_name_key on public.members (lower(btrim(name))) where removed_at is null;

-- The member this phone is linked to, whatever the role (null: not on the team).
create function private.my_member_id() returns uuid
language sql stable security definer set search_path = '' as $$
  select m.id from public.devices dv join public.members m on m.id = dv.member_id
  where dv.id = auth.uid() and m.removed_at is null
$$;

create function private.my_role() returns text
language sql stable security definer set search_path = '' as $$
  select m.role from public.devices dv join public.members m on m.id = dv.member_id
  where dv.id = auth.uid() and m.removed_at is null
$$;

-- On the team at all (managers included).
create function private.is_team() returns boolean
language sql stable security definer set search_path = '' as $$
  select private.my_member_id() is not null
$$;

-- Owners and members: may see money and change things. Every existing rule uses these two.
create or replace function private.is_member() returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(private.my_role() in ('owner', 'member'), false)
$$;

create or replace function private.current_member_id() returns uuid
language sql stable security definer set search_path = '' as $$
  select case when private.my_role() in ('owner', 'member') then private.my_member_id() end
$$;

create or replace function private.is_owner() returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(private.my_role() = 'owner', false)
$$;

revoke all on function private.my_member_id(), private.my_role(), private.is_team() from public;
grant execute on function private.my_member_id(), private.my_role(), private.is_team() to authenticated, service_role;

-- Roles and removals change only inside the functions below (which set
-- app.team_change for their own transaction), or with no signed-in user (SQL editor).
create or replace function private.members_role_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if (new.role is distinct from old.role or new.removed_at is distinct from old.removed_at)
     and auth.uid() is not null and coalesce(current_setting('app.team_change', true), '') <> 'on' then
    raise exception 'Use the team settings to change roles' using errcode = '42501';
  end if;
  return new;
end $$;
drop trigger members_role_guard on public.members;
create trigger members_role_guard before update of role, removed_at on public.members
for each row execute function private.members_role_guard();

-- --------------------------------------------- what a manager may read directly
-- Their own phone and member row (to know who they are), and the settings
-- (deadline and Day missed time: no money). Nothing else.
create policy "phone reads itself" on public.devices for select to authenticated using (id = (select auth.uid()));
create policy "member reads self" on public.members for select to authenticated
  using (id = (select private.my_member_id()));
drop policy "team reads settings" on public.settings;
create policy "team reads settings" on public.settings for select to authenticated using ((select private.is_team()));

-- Balances are money: a manager may read her own member row (above), so the
-- view itself is closed to anyone but owners and members.
create or replace view public.v_member_balances with (security_invoker = true) as
select
  m.id as member_id,
  m.name,
  m.momo_number,
  coalesce(r.received, 0)::integer as received,
  coalesce(dp.deposited, 0)::integer as deposited,
  coalesce(dp.fees, 0)::integer as fees,
  (coalesce(r.received, 0) - coalesce(dp.deposited, 0) - coalesce(dp.fees, 0))::integer as held
from public.members m
left join lateral (
  select sum(p.amount) as received
  from public.payments p join public.vehicles v on v.id = p.vehicle_id
  where p.held_by_member_id = m.id and p.deleted_at is null and v.deleted_at is null
) r on true
left join lateral (
  select sum(x.amount) as deposited, sum(x.fee) as fees from public.deposits x
  where x.member_id = m.id and x.deleted_at is null
) dp on true
where (select private.is_member());

-- A manager phone gets notifications too (the day-wording ones).
create or replace function public.register_push(p_token text, p_platform text default 'android') returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  t text := nullif(btrim(coalesce(p_token, '')), '');
begin
  if not private.is_team() then
    return jsonb_build_object('ok', false, 'error', 'not_a_member');
  end if;
  if t is not null then
    update public.devices set fcm_token = null where fcm_token = t and id <> auth.uid();
  end if;
  update public.devices set fcm_token = t, platform = p_platform
  where id = auth.uid() and (fcm_token is distinct from t or platform is distinct from p_platform);
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------- the team
create table public.team_requests (
  id uuid primary key default gen_random_uuid(),
  -- link: a new phone asks to sign in as member_id. demote / remove: an owner
  -- asks to demote or remove the owner member_id.
  kind text not null check (kind in ('link', 'demote', 'remove')),
  member_id uuid not null references public.members (id) on delete cascade,
  device_id uuid references auth.users (id) on delete cascade,
  requested_by uuid references public.members (id),
  new_role text check (new_role is null or new_role in ('member', 'manager')),
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default now() + interval '24 hours',
  decided_at timestamptz,
  decided_by uuid references public.members (id),
  decision text check (decision is null or decision in ('approved', 'rejected', 'expired', 'cancelled')),
  check ((kind = 'link') = (device_id is not null))
);
create index on public.team_requests (member_id, created_at);
alter table public.team_requests enable row level security;
create policy "owners read requests" on public.team_requests for select to authenticated
  using ((select private.is_owner()));
create policy "a phone reads its own request" on public.team_requests for select to authenticated
  using (device_id = (select auth.uid()));
alter publication supabase_realtime add table public.team_requests;

-- Who did what to the team, for owners.
create table public.team_log (
  id bigint generated always as identity primary key,
  at timestamptz not null default now(),
  actor uuid references public.members (id),
  action text not null,   -- joined, link_requested, link_approved, link_rejected, role_changed, removed, signed_out, ...
  member_id uuid references public.members (id),
  device_id uuid,
  detail text
);
alter table public.team_log enable row level security;
create policy "owners read the team log" on public.team_log for select to authenticated using ((select private.is_owner()));

create function private.log_team(p_action text, p_member uuid, p_device uuid default null, p_detail text default null)
returns void language sql security definer set search_path = '' as $$
  insert into public.team_log (actor, action, member_id, device_id, detail)
  values (private.my_member_id(), p_action, p_member, p_device, p_detail)
$$;

create function private.owner_count() returns integer
language sql stable security definer set search_path = '' as $$
  select count(*)::int from public.members where role = 'owner' and removed_at is null
$$;

-- Joining. "I'm new" makes a manager. "I've joined before" (p_member_id) no
-- longer links straight away: it asks the owners, and this phone waits.
create or replace function public.join_team(p_code text, p_name text default null, p_member_id uuid default null)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  err text := private.team_code_error(p_code);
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
  if coalesce(btrim(p_name), '') = '' then
    return jsonb_build_object('ok', false, 'error', 'name_required');
  end if;
  if exists (select 1 from public.members where lower(btrim(name)) = lower(btrim(p_name)) and removed_at is null) then
    return jsonb_build_object('ok', false, 'error', 'name_taken');
  end if;
  insert into public.members (name) values (btrim(p_name)) returning * into m;   -- role: manager
  insert into public.devices (id, member_id) values (auth.uid(), m.id)
  on conflict (id) do update set member_id = excluded.member_id, updated_at = now();
  perform private.log_team('joined', m.id, auth.uid());
  return jsonb_build_object('ok', true, 'member', to_jsonb(m));
end $$;

-- The "I've joined before" list: removed members are gone from it.
create or replace function public.team_members(p_code text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  err text := private.team_code_error(p_code);
begin
  if err is not null then
    return jsonb_build_object('ok', false, 'error', err);
  end if;
  return jsonb_build_object('ok', true, 'members', coalesce(
    (select jsonb_agg(jsonb_build_object('id', id, 'name', name) order by name)
     from public.members where removed_at is null), '[]'));
end $$;

-- The waiting phone asks how its request is going: pending, approved, rejected, expired.
create function public.my_link_request() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  r public.team_requests;
begin
  select * into r from public.team_requests where kind = 'link' and device_id = auth.uid()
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

-- Applies a role change or a removal (already allowed by the caller).
create function private.apply_team_change(p_kind text, p_member uuid, p_role text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform set_config('app.team_change', 'on', true);
  if p_kind = 'remove' then
    update public.members set removed_at = now(), removed_by = private.my_member_id(), role = 'manager'
    where id = p_member;
    delete from public.devices where member_id = p_member;   -- signs every phone out
    update public.team_requests set decision = 'cancelled', decided_at = now()
    where member_id = p_member and decided_at is null;
    perform private.log_team('removed', p_member);
  else
    update public.members set role = p_role where id = p_member;
    perform private.log_team('role_changed', p_member, null, p_role);
  end if;
  perform set_config('app.team_change', 'off', true);
end $$;

-- Owners: approve or reject a request. Nobody approves their own takeover or their own request.
create function public.decide_team_request(p_request_id uuid, p_approve boolean, p_sign_out_old boolean default false)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  r public.team_requests;
  me uuid := private.my_member_id();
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
    perform private.log_team(r.kind || '_rejected', r.member_id, r.device_id);
    return jsonb_build_object('status', 'rejected');
  end if;

  if r.kind = 'link' then
    if p_sign_out_old then
      delete from public.devices where member_id = r.member_id;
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

-- Owners: change a role. Promoting is immediate; demoting an owner (even
-- yourself) waits for another owner's approval.
create function public.set_member_role(p_member_id uuid, p_role text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  m public.members;
  r public.team_requests;
begin
  if not private.is_owner() then
    return jsonb_build_object('status', 'not_owner');
  end if;
  if p_role not in ('owner', 'member', 'manager') then
    return jsonb_build_object('status', 'invalid');
  end if;
  select * into m from public.members where id = p_member_id and removed_at is null;
  if not found then
    return jsonb_build_object('status', 'not_found');
  end if;
  if m.role = p_role then
    return jsonb_build_object('status', 'ok');
  end if;
  if m.role = 'owner' then
    if private.owner_count() <= 1 then
      return jsonb_build_object('status', 'last_owner');
    end if;
    insert into public.team_requests (kind, member_id, requested_by, new_role)
    values ('demote', m.id, private.my_member_id(), p_role) returning * into r;
    perform private.log_team('demote_requested', m.id, null, p_role);
    perform private.send_push_to('Approval needed',
      'An owner asks to make ' || m.name || ' a ' || p_role || '. Approve or reject it in Settings → Team.',
      jsonb_build_object('type', 'team_request', 'request_id', r.id), null, 'owners');
    return jsonb_build_object('status', 'needs_approval', 'request_id', r.id);
  end if;
  perform private.apply_team_change('role', m.id, p_role);
  return jsonb_build_object('status', 'ok');
end $$;

-- Owners: remove a member (signs out all their phones; their history stays).
-- Removing an owner waits for another owner's approval.
create function public.remove_member(p_member_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  m public.members;
  r public.team_requests;
begin
  if not private.is_owner() then
    return jsonb_build_object('status', 'not_owner');
  end if;
  select * into m from public.members where id = p_member_id and removed_at is null;
  if not found then
    return jsonb_build_object('status', 'not_found');
  end if;
  if m.role = 'owner' then
    if private.owner_count() <= 1 then
      return jsonb_build_object('status', 'last_owner');
    end if;
    insert into public.team_requests (kind, member_id, requested_by) values ('remove', m.id, private.my_member_id())
    returning * into r;
    perform private.log_team('remove_requested', m.id);
    perform private.send_push_to('Approval needed',
      'An owner asks to remove ' || m.name || ' from the team. Approve or reject it in Settings → Team.',
      jsonb_build_object('type', 'team_request', 'request_id', r.id), null, 'owners');
    return jsonb_build_object('status', 'needs_approval', 'request_id', r.id);
  end if;
  perform private.apply_team_change('remove', m.id, null);
  return jsonb_build_object('status', 'ok');
end $$;

-- Owners: sign a phone out (a lost or stolen phone). Allowed alone, for any phone.
create function public.sign_out_device(p_device_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  d public.devices;
begin
  if not private.is_owner() then
    return jsonb_build_object('status', 'not_owner');
  end if;
  delete from public.devices where id = p_device_id returning * into d;
  if not found then
    return jsonb_build_object('status', 'not_found');
  end if;
  perform private.log_team('signed_out', d.member_id, d.id);
  return jsonb_build_object('status', 'ok');
end $$;

-- Any phone on the team: sign this phone out (Settings → Sign out; a manager's only setting).
create function public.leave_this_phone() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  d public.devices;
begin
  delete from public.devices where id = auth.uid() returning * into d;
  if not found then
    return jsonb_build_object('status', 'not_found');
  end if;
  perform private.log_team('signed_out', d.member_id, d.id, 'signed out on the phone itself');
  return jsonb_build_object('status', 'ok');
end $$;

-- Owners: every phone on the team (for "Sign out").
create function public.team_phones() returns jsonb
language sql stable security definer set search_path = '' as $$
  select case when private.is_owner() then coalesce(jsonb_agg(jsonb_build_object(
      'id', d.id, 'member_id', d.member_id, 'is_reader', d.is_reader, 'platform', d.platform,
      'created_at', d.created_at, 'updated_at', d.updated_at, 'last_checked_at', d.last_checked_at,
      'this_phone', d.id = auth.uid()) order by d.created_at), '[]'::jsonb) end
  from public.devices d
$$;

revoke execute on function public.my_link_request(), public.decide_team_request(uuid, boolean, boolean),
  public.set_member_role(uuid, text), public.remove_member(uuid), public.sign_out_device(uuid),
  public.team_phones(), public.leave_this_phone() from public, anon;
grant execute on function public.leave_this_phone() to authenticated;
grant execute on function public.my_link_request(), public.decide_team_request(uuid, boolean, boolean),
  public.set_member_role(uuid, text), public.remove_member(uuid), public.sign_out_device(uuid),
  public.team_phones() to authenticated;

-- -------------------------------------------------------------- notifications
-- Who gets a push: 'money' (owners and members: the texts with amounts),
-- 'managers' (the day-wording texts), 'owners', or 'all'.
create function private.push_tokens(p_audience text, p_except_device uuid default null) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_agg(distinct d.fcm_token)
  from public.devices d join public.members m on m.id = d.member_id and m.removed_at is null
  where d.fcm_token is not null and d.id is distinct from p_except_device
    and case p_audience
          when 'all' then true
          when 'money' then m.role in ('owner', 'member')
          when 'managers' then m.role = 'manager'
          when 'owners' then m.role = 'owner'
          else false end
$$;

create function private.send_push_to(
  p_title text, p_body text, p_data jsonb, p_except_device uuid, p_audience text
) returns void
language plpgsql security definer set search_path = '' as $$
declare
  fn_url text;
  secret text;
  tokens jsonb := private.push_tokens(p_audience, p_except_device);
begin
  if tokens is null then
    return;
  end if;
  select decrypted_secret into fn_url from vault.decrypted_secrets where name = 'push_function_url';
  select decrypted_secret into secret from vault.decrypted_secrets where name = 'push_secret';
  if fn_url is null or secret is null then
    return;
  end if;
  perform net.http_post(
    url := fn_url,
    body := jsonb_build_object('title', p_title, 'body', p_body, 'data', p_data, 'tokens', tokens),
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-push-secret', secret)
  );
exception when others then
  raise warning 'send_push failed: %', sqlerrm;
end $$;

-- Every existing notification has amounts in it: owners and members only.
create or replace function private.send_push(
  p_title text, p_body text, p_data jsonb default '{}', p_except_device uuid default null
) returns void
language sql security definer set search_path = '' as $$
  select private.send_push_to(p_title, p_body, p_data, p_except_device, 'money')
$$;

-- "Mon" for a day in the last week, else "Mon 16 Nov".
create function private.day_word(d date) returns text
language sql stable set search_path = '' as $$
  select case when private.today() - d between 0 and 6 then to_char(d, 'Dy') else private.short_date(d) end
$$;

-- Alerts: the usual push to owners and members; managers get "not paid by
-- 20:00" in day wording (Day missed goes as one summary from tick()).
create or replace function private.alerts_push() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v public.vehicles;
  d public.dues;
begin
  if new.push then
    perform private.send_push(new.title, new.body,
      jsonb_build_object('alert_id', new.id, 'type', new.type, 'vehicle_id', new.vehicle_id));
    if new.type in ('unpaid_deadline', 'short_deadline') then
      select * into v from public.vehicles where id = new.vehicle_id;
      select * into d from public.dues where id = new.due_id;
      perform private.send_push_to(new.title,
        v.plate || ' · ' || v.driver_name || case when new.type = 'unpaid_deadline'
          then ' didn''t pay for ' else ' paid only part of ' end || private.day_word(d.due_date) || '.',
        jsonb_build_object('alert_id', new.id, 'type', new.type, 'vehicle_id', new.vehicle_id), null, 'managers');
    end if;
  end if;
  return null;
end $$;

-- tick(): as in 20261126000000, plus the Day missed summary for managers
-- (plates only, no amounts).
create or replace function private.tick() returns void
language plpgsql security definer set search_path = '' as $$
declare
  s public.settings;
  t date := private.today();
  n timestamptz := private.now();
  r record;
  period text;
  missed_lines text[] := '{}'::text[];
  missed_plates text[] := '{}'::text[];
  missed_day date;
  rc integer;
begin
  select * into s from public.settings;

  -- 1. Dues for today (and any days the tick missed while the project slept).
  for r in select id from public.vehicles where is_active and deleted_at is null and coalesce(dues_through, start_date - 1) < t loop
    perform private.recompute_vehicle(r.id);
  end loop;

  -- 2. Deadline check (default 20:00) on the due date.
  for r in
    select d.*, v.plate, v.driver_name, v.phone, v.frequency,
           coalesce((select sum(p.amount) from public.payments p
                     where p.vehicle_id = d.vehicle_id and p.deleted_at is null
                       and private.local_date(p.paid_at) between d.period_start and d.period_end), 0) as sent
    from public.dues d join public.vehicles v on v.id = d.vehicle_id
    where d.kind = 'due' and d.due_date = t and d.amount_paid < d.amount_due
      and n >= private.at_local(t, s.deadline_time)
      and d.created_at < private.at_local(t, s.deadline_time)
      and v.is_active and v.deleted_at is null
  loop
    period := case r.frequency when 'daily' then 'today' when 'weekly' then 'this week' else 'this month' end;
    insert into public.alerts (type, vehicle_id, due_id, title, body, data, dedupe_key)
    values (
      case when r.amount_paid = 0 then 'unpaid_deadline' else 'short_deadline' end::public.alert_type,
      r.vehicle_id, r.id,
      case when r.amount_paid = 0 then 'Not paid by ' else 'Short by ' end || to_char(s.deadline_time, 'HH24:MI'),
      r.plate || ' · ' || r.driver_name || ': ' || private.rwf(r.amount_paid) || ' of '
        || private.rwf(r.amount_due) || ' RWF ' || period || '.'
        || case when r.sent > r.amount_paid
                then ' The ' || private.rwf(r.sent) || ' sent ' || period || ' went to earlier days first.'
                else '' end,
      jsonb_build_object('plate', r.plate, 'driver', r.driver_name, 'phone', r.phone,
                         'due_date', r.due_date, 'expected', r.amount_due, 'received', r.amount_paid, 'sent', r.sent),
      'deadline:' || r.id)
    on conflict (dedupe_key) do nothing;
  end loop;

  -- 3. Day missed. One row per bike, one summary push (and one for managers, without amounts).
  for r in
    select d.*, v.plate, v.driver_name, v.phone
    from public.dues d join public.vehicles v on v.id = d.vehicle_id
    where d.kind = 'due' and d.due_date between t - 3 and t and d.amount_paid < d.amount_due
      and n >= private.day_end(d.due_date) + s.missed_alert_offset
      and d.created_at < private.at_local(d.due_date, s.deadline_time)
      and v.deleted_at is null
    order by d.due_date, v.plate
  loop
    insert into public.alerts (type, vehicle_id, due_id, title, body, data, push, dedupe_key)
    values ('missed_day', r.vehicle_id, r.id, 'Day missed',
            r.plate || ' · ' || r.driver_name || ' paid ' || private.rwf(r.amount_paid) || ' of '
              || private.rwf(r.amount_due) || ' RWF for ' || private.short_date(r.due_date) || '.',
            jsonb_build_object('plate', r.plate, 'driver', r.driver_name, 'phone', r.phone,
                               'due_date', r.due_date, 'expected', r.amount_due, 'received', r.amount_paid),
            false, 'missed:' || r.id)
    on conflict (dedupe_key) do nothing;
    get diagnostics rc = row_count;
    if rc > 0 then
      missed_lines := missed_lines || (r.plate || ' (' || private.rwf(r.amount_paid) || ')');
      missed_plates := missed_plates || r.plate;
      missed_day := r.due_date;
    end if;
  end loop;
  if cardinality(missed_lines) > 0 then
    perform private.send_push(
      cardinality(missed_lines) || case when cardinality(missed_lines) = 1 then ' bike' else ' bikes' end
        || ' didn''t pay in full for ' || private.short_date(missed_day),
      array_to_string(missed_lines, ', '),
      jsonb_build_object('type', 'missed_day'));
    perform private.send_push_to(
      cardinality(missed_plates) || case when cardinality(missed_plates) = 1 then ' bike' else ' bikes' end
        || ' didn''t pay in full for ' || private.day_word(missed_day),
      array_to_string(missed_plates, ', '),
      jsonb_build_object('type', 'missed_day'), null, 'managers');
  end if;

  -- 4. Readers that went quiet, in the daytime only. Resolved by reader_sync().
  if (n at time zone private.tz())::time between time '07:00' and time '21:00' then
    for r in
      select dv.id, dv.last_checked_at, m.name
      from public.devices dv join public.members m on m.id = dv.member_id
      where dv.is_reader and dv.last_checked_at is not null
        and dv.last_checked_at < n - make_interval(hours => s.reader_silence_hours)
    loop
      insert into public.alerts (type, device_id, title, body, data, dedupe_key)
      values ('reader_silent', r.id, 'Reader offline',
              r.name || '''s phone hasn''t checked SMS for ' || s.reader_silence_hours
                || ' hours. Payments to ' || r.name || '''s MoMo may be missing.',
              jsonb_build_object('member', r.name, 'last_checked_at', r.last_checked_at),
              'silent:' || r.id || ':' || r.last_checked_at)
      on conflict (dedupe_key) do nothing;
    end loop;
  end if;
end $$;

-- ---------------------------------------------------------- what managers read
-- security definer functions that check the caller (on the team, any role)
-- and return no amount: no RWF figure, rent, payment amount or balance.

-- Home: every bike, today's status, and the days still owed.
create function public.manager_bikes() returns jsonb
language sql stable security definer set search_path = '' as $$
  select case when private.is_team() then coalesce(jsonb_agg(jsonb_build_object(
    'id', v.id, 'plate', v.plate, 'driver_name', v.driver_name, 'phone', v.phone,
    'frequency', v.frequency, 'rest_weekdays', v.rest_weekdays, 'start_date', v.start_date,
    'is_active', v.is_active,
    'today', (select jsonb_build_object('due_date', d.due_date, 'status', d.status,
                                        'excuse_reason', d.excuse_reason, 'excuse_kind', d.excuse_kind)
              from public.v_dues d
              where d.vehicle_id = v.id and d.period_start <= private.today() and d.period_end >= private.today()
              order by d.due_date limit 1),
    -- Earlier days not fully paid, oldest first, with their status (open / partial_open: before the Day missed time).
    'owed', coalesce((select jsonb_agg(jsonb_build_object('date', d.due_date, 'status', d.status) order by d.due_date)
                      from public.v_dues d
                      where d.vehicle_id = v.id and d.kind = 'due' and d.due_date < private.today()
                        and d.amount_paid < d.amount_due), '[]'::jsonb),
    'last7', coalesce((select jsonb_agg(jsonb_build_object('date', d.due_date, 'status', d.status) order by d.due_date)
                       from public.v_dues d
                       where d.vehicle_id = v.id and d.due_date between private.today() - 6 and private.today()), '[]'::jsonb)
  ) order by v.is_active desc, v.plate), '[]'::jsonb) end
  from public.vehicles v where v.deleted_at is null
$$;

-- The driver page calendar: day colours (statuses) and excuse reasons.
create function public.manager_calendar(p_vehicle_id uuid, p_from date, p_to date) returns jsonb
language sql stable security definer set search_path = '' as $$
  select case when private.is_team() then coalesce(jsonb_agg(jsonb_build_object(
    'date', d.due_date, 'kind', d.kind, 'status', d.status,
    'excuse_reason', d.excuse_reason, 'excuse_kind', d.excuse_kind) order by d.due_date), '[]'::jsonb) end
  from public.v_dues d
  where d.vehicle_id = p_vehicle_id and d.due_date between p_from and p_to
$$;

-- Payment history: when money arrived, nothing more.
create function public.manager_payment_times(p_vehicle_id uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select case when private.is_team() then coalesce(jsonb_agg(x.paid_at order by x.paid_at desc), '[]'::jsonb) end
  from (select p.paid_at from public.payments p
        where p.vehicle_id = p_vehicle_id and p.deleted_at is null
        order by p.paid_at desc limit 60) x
$$;

-- Reports per bike, as percentages only: on time, late, missed, collection
-- rate, and the collection rate week by week (Monday-first weeks).
create function public.manager_report(p_from date, p_to date) returns jsonb
language sql stable security definer set search_path = '' as $$
  with days as (
    select d.vehicle_id, d.due_date, d.status, d.paid_by_cutoff, d.amount_due
    from public.v_dues d
    where d.kind = 'due' and d.due_date between p_from and least(p_to, private.today())
  ), money as (
    select p.vehicle_id, private.local_date(p.paid_at) as day, p.amount
    from public.payments p
    where p.deleted_at is null and private.local_date(p.paid_at) between p_from and least(p_to, private.today())
  ), per_bike as (
    select v.id, v.plate, v.driver_name, v.is_active,
      (select count(*) from days where days.vehicle_id = v.id) as n,
      (select count(*) from days where days.vehicle_id = v.id and status = 'on_time') as on_time,
      (select count(*) from days where days.vehicle_id = v.id and status = 'late') as late,
      (select count(*) from days where days.vehicle_id = v.id and paid_by_cutoff = 0
         and status in ('late', 'partial', 'unpaid')) as missed,
      (select sum(amount_due) from days where days.vehicle_id = v.id) as expected,
      (select sum(amount) from money where money.vehicle_id = v.id) as collected
    from public.vehicles v
    where v.deleted_at is null and v.start_date <= p_to
  )
  select case when private.is_team() then coalesce(jsonb_agg(jsonb_build_object(
    'vehicle_id', b.id, 'plate', b.plate, 'driver_name', b.driver_name, 'is_active', b.is_active,
    'on_time_pct', case when b.n > 0 then round(100.0 * b.on_time / b.n)::int end,
    'late_pct', case when b.n > 0 then round(100.0 * b.late / b.n)::int end,
    'missed_pct', case when b.n > 0 then round(100.0 * b.missed / b.n)::int end,
    'collection_pct', case when coalesce(b.expected, 0) > 0
                           then round(100.0 * coalesce(b.collected, 0) / b.expected)::int end,
    'weekly', coalesce((
      select jsonb_agg(jsonb_build_object('week', w.week, 'collection_pct',
               case when w.expected > 0 then round(100.0 * coalesce((
                 select sum(m.amount) from money m
                 where m.vehicle_id = b.id and date_trunc('week', m.day)::date = w.week), 0) / w.expected)::int end)
             order by w.week)
      from (select date_trunc('week', dd.due_date)::date as week, sum(dd.amount_due) as expected
            from days dd where dd.vehicle_id = b.id
            group by 1) w), '[]'::jsonb)
  ) order by b.is_active desc, b.plate), '[]'::jsonb) end
  from per_bike b
$$;

-- Alerts for managers: "not paid by 20:00" and "Day missed", in day wording.
create function public.manager_alerts() returns jsonb
language sql stable security definer set search_path = '' as $$
  select case when private.is_team() then coalesce(jsonb_agg(jsonb_build_object(
    'id', a.id, 'type', a.type, 'vehicle_id', a.vehicle_id, 'created_at', a.created_at,
    'resolved_at', a.resolved_at, 'due_date', d.due_date,
    'title', case a.type when 'missed_day' then 'Day missed' else a.title end,
    'body', v.plate || ' · ' || v.driver_name || case
              when a.type = 'unpaid_deadline' then ' didn''t pay for ' || private.day_word(d.due_date) || '.'
              when a.type = 'short_deadline' then ' paid only part of ' || private.day_word(d.due_date) || '.'
              else ' didn''t pay in full for ' || private.day_word(d.due_date) || '.' end
  ) order by a.created_at desc), '[]'::jsonb) end
  from (select * from public.alerts
        where type in ('unpaid_deadline', 'short_deadline', 'missed_day')
        order by created_at desc limit 100) a
  join public.vehicles v on v.id = a.vehicle_id
  join public.dues d on d.id = a.due_id
$$;

revoke execute on function public.manager_bikes(), public.manager_calendar(uuid, date, date),
  public.manager_payment_times(uuid), public.manager_report(date, date), public.manager_alerts() from public, anon;
grant execute on function public.manager_bikes(), public.manager_calendar(uuid, date, date),
  public.manager_payment_times(uuid), public.manager_report(date, date), public.manager_alerts() to authenticated;

-- Internal helpers: not callable by app phones (functions are executable by PUBLIC by default).
revoke all on function private.log_team(text, uuid, uuid, text), private.owner_count(),
  private.apply_team_change(text, uuid, text), private.push_tokens(text, uuid),
  private.send_push_to(text, text, jsonb, uuid, text), private.day_word(date) from public;
