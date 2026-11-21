-- Re-registering a vehicle that was deleted by mistake. Its MoMo payments are
-- still stored under the deleted vehicle, and an FT Id can only be stored
-- once, so importing the same SMS again used to be skipped as a duplicate.
-- Now such a payment moves to the live vehicle the SMS matches, keeping who
-- holds the money. Payments on a live vehicle, and payments removed by hand,
-- stay as they are.
--
-- The move is an update, so it recomputes both vehicles and sends no
-- notification. It reports 'inserted', like a new payment, so the app's
-- "Imported N past payments" count includes it.

create or replace function private.ingest(
  p_member uuid, p_device uuid,
  p_amount integer, p_paid_at timestamptz, p_sender_name text, p_sender_phone text, p_tx_id text
) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  candidates uuid[];
  v public.vehicles;
  pid uuid;
  moved boolean := false;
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

  select * into v from public.vehicles where id = candidates[1];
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

  update public.devices set last_checked_at = now() where id = p_device;
  return jsonb_build_object('status', case when pid is null then 'duplicate' else 'inserted' end,
                            'moved', moved, 'payment_id', pid, 'vehicle_id', v.id, 'plate', v.plate);
end $$;
