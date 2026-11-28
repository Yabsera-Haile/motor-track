-- Version 0.8.0: payments the Reader couldn't read, and double entries.
--
-- 1. A manual (cash/other) payment may carry the MoMo FT Id. tx_id was already
--    unique, so a MoMo payment recorded by hand with its FT Id and later read by
--    the Reader is a duplicate, not a second payment. Blank FT Ids are stored as null.
-- 2. A MoMo payment that arrives while a manual payment without FT Id looks the
--    same (same bike, same amount, within 12 hours) raises a 'possible_duplicate'
--    alert. Both payments stay; the team removes one, or marks both as real.
-- 3. ingest_reviewed_payment: a payment the team typed in from an SMS the
--    Reader couldn't read ("Needs review" on the Reader phone). The team picks
--    the bike, so the sender name doesn't have to match; it can be added as a
--    new MoMo username for next time.
--
-- private.ingest keeps its signature; the part after matching a bike moved to
-- private.ingest_to so both paths store payments the same way.

alter type public.alert_type add value if not exists 'possible_duplicate';

-- ---------------------------------------------------------------------------
-- FT Id on manual payments
-- ---------------------------------------------------------------------------

create or replace function private.payments_before() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  new.recorded_by_member_id := coalesce(new.recorded_by_member_id, private.current_member_id());
  new.held_by_member_id := coalesce(new.held_by_member_id, new.recorded_by_member_id);
  new.tx_id := nullif(btrim(new.tx_id), '');
  return new;
end $$;

-- ---------------------------------------------------------------------------
-- Storing a payment for a known bike
-- ---------------------------------------------------------------------------

create function private.ingest_to(
  p_member uuid, p_device uuid, p_vehicle uuid,
  p_amount integer, p_paid_at timestamptz, p_sender_name text, p_sender_phone text, p_tx_id text
) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v public.vehicles;
  pid uuid;
  moved boolean := false;
  dup public.payments;
  who text;
begin
  select * into v from public.vehicles where id = p_vehicle;
  if private.local_date(p_paid_at) < v.start_date then
    return jsonb_build_object('status', 'before_start', 'vehicle_id', v.id);
  end if;

  insert into public.payments (vehicle_id, amount, paid_at, source, sender_name, sender_phone, tx_id,
                               held_by_member_id, recorded_by_member_id)
  values (v.id, p_amount, p_paid_at, 'momo', p_sender_name, p_sender_phone, btrim(p_tx_id), p_member, p_member)
  on conflict (tx_id) do nothing
  returning id into pid;

  -- Already stored: take it back from a deleted vehicle.
  if pid is null then
    update public.payments p set vehicle_id = v.id
    from public.vehicles old
    where p.tx_id = btrim(p_tx_id) and p.deleted_at is null
      and old.id = p.vehicle_id and old.deleted_at is not null
    returning p.id into pid;
    moved := pid is not null;
  end if;

  -- A new MoMo payment that looks like one already typed in by hand without
  -- its FT Id. Each manual payment is flagged once, against the closest one.
  if pid is not null and not moved then
    select p.* into dup from public.payments p
    where p.vehicle_id = v.id and p.id <> pid and p.deleted_at is null
      and p.source <> 'momo' and p.tx_id is null and p.amount = p_amount
      and p.paid_at between p_paid_at - interval '12 hours' and p_paid_at + interval '12 hours'
      and not exists (select 1 from public.alerts a where a.dedupe_key = 'duplicate:' || p.id)
    order by abs(extract(epoch from p.paid_at - p_paid_at)), p.created_at
    limit 1;
    if found then
      select name into who from public.members where id = dup.recorded_by_member_id;
      insert into public.alerts (type, vehicle_id, payment_id, title, body, data, push, dedupe_key)
      values ('possible_duplicate', v.id, pid, 'Maybe counted twice',
              v.plate || ' · ' || v.driver_name || ': MoMo ' || private.rwf(p_amount) || ' RWF at '
                || to_char(p_paid_at at time zone private.tz(), 'HH24:MI') || ' looks like the '
                || case when dup.source = 'cash' then 'cash ' else '' end || 'payment '
                || coalesce(who, 'someone') || ' recorded for '
                || to_char(dup.paid_at at time zone private.tz(), 'Dy DD Mon HH24:MI')
                || '. If it is the same money, remove one.',
              jsonb_build_object('plate', v.plate, 'driver', v.driver_name, 'amount', p_amount,
                                 'tx_id', btrim(p_tx_id), 'other_payment_id', dup.id,
                                 'other_source', dup.source, 'other_paid_at', dup.paid_at),
              -- Old SMS (a catch-up import) are flagged quietly, like their payments.
              p_paid_at > private.now() - interval '2 days',
              'duplicate:' || dup.id)
      on conflict (dedupe_key) do nothing;
    end if;
  end if;

  update public.devices set last_checked_at = now() where id = p_device;
  return jsonb_build_object('status', case when pid is null then 'duplicate' else 'inserted' end,
                            'moved', moved, 'payment_id', pid, 'vehicle_id', v.id, 'plate', v.plate,
                            'possible_duplicate', dup.id);
end $$;

revoke all on function private.ingest_to(uuid, uuid, uuid, integer, timestamptz, text, text, text) from public;

create or replace function private.ingest(
  p_member uuid, p_device uuid,
  p_amount integer, p_paid_at timestamptz, p_sender_name text, p_sender_phone text, p_tx_id text
) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  candidates uuid[];
begin
  if coalesce(p_amount, 0) <= 0 or coalesce(btrim(p_tx_id), '') = '' or p_paid_at is null then
    return jsonb_build_object('status', 'invalid');
  end if;

  select array_agg(id) into candidates from public.vehicles
  where deleted_at is null
    and private.norm_name(p_sender_name) = any (array(select private.norm_name(u) from unnest(momo_usernames) u));
  if candidates is null then
    return jsonb_build_object('status', 'unmatched');
  end if;
  if cardinality(candidates) > 1 then
    select array_agg(id) into candidates from public.vehicles
    where id = any (candidates)
      and right(regexp_replace(phone, '\D', '', 'g'), 3) = right(regexp_replace(coalesce(p_sender_phone, ''), '\D', '', 'g'), 3);
    if candidates is null or cardinality(candidates) <> 1 then
      return jsonb_build_object('status', 'ambiguous');
    end if;
  end if;

  return private.ingest_to(p_member, p_device, candidates[1],
                           p_amount, p_paid_at, p_sender_name, p_sender_phone, p_tx_id);
end $$;

-- ---------------------------------------------------------------------------
-- Payments typed in from SMS the Reader couldn't read
-- ---------------------------------------------------------------------------

create function public.ingest_reviewed_payment(
  p_vehicle_id uuid, p_amount integer, p_paid_at timestamptz, p_sender_name text, p_sender_phone text,
  p_tx_id text, p_add_username boolean default false
) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := private.current_member_id();
begin
  if me is null then
    return jsonb_build_object('status', 'not_a_member');
  end if;
  if coalesce(p_amount, 0) <= 0 or coalesce(btrim(p_tx_id), '') = '' or p_paid_at is null then
    return jsonb_build_object('status', 'invalid');
  end if;
  if not exists (select 1 from public.vehicles where id = p_vehicle_id and deleted_at is null) then
    return jsonb_build_object('status', 'unmatched');
  end if;
  -- vehicles_before drops repeats, so adding a name the bike has is harmless.
  if p_add_username and coalesce(btrim(p_sender_name), '') <> '' then
    update public.vehicles set momo_usernames = momo_usernames || btrim(p_sender_name)
    where id = p_vehicle_id
      and not private.norm_name(p_sender_name) = any (array(select private.norm_name(u) from unnest(momo_usernames) u));
  end if;
  return private.ingest_to(me, auth.uid(), p_vehicle_id,
                           p_amount, p_paid_at, nullif(btrim(p_sender_name), ''), p_sender_phone, p_tx_id);
end $$;

revoke execute on function public.ingest_reviewed_payment(uuid, integer, timestamptz, text, text, text, boolean)
  from public, anon;
grant execute on function public.ingest_reviewed_payment(uuid, integer, timestamptz, text, text, text, boolean)
  to authenticated;

-- ---------------------------------------------------------------------------
-- Clearing a "Maybe counted twice" alert
-- ---------------------------------------------------------------------------

-- Removing either payment settles it.
create function private.payments_duplicate_resolve() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  update public.alerts set resolved_at = private.now()
  where type = 'possible_duplicate' and resolved_at is null
    and (payment_id = new.id or data ->> 'other_payment_id' = new.id::text);
  return null;
end $$;

create trigger payments_duplicate_resolve after update of deleted_at on public.payments
for each row when (old.deleted_at is null and new.deleted_at is not null)
execute function private.payments_duplicate_resolve();

-- "Both are real": the team keeps both payments.
create function public.keep_both_payments(p_alert_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not private.is_member() then
    raise exception 'not_a_member' using errcode = '42501';
  end if;
  update public.alerts set resolved_at = private.now()
  where id = p_alert_id and type = 'possible_duplicate' and resolved_at is null;
end $$;

revoke execute on function public.keep_both_payments(uuid) from public, anon;
grant execute on function public.keep_both_payments(uuid) to authenticated;
