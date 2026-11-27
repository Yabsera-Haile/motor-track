-- Payments fill the day closest to when they were sent, not the oldest debt.
--
-- For each payment, in time order, the days it fills come in this order:
--   0. the day the team picked for it (payments.for_date), if any;
--   1. yesterday, if the payment came before yesterday's cutoff (the "Day
--      missed" time, e.g. 07:00 next day): the grace window;
--   2. the day it was sent;
--   3. older unpaid days, newest first;
--   4. future days, soonest first (credit; rest days are never due).
-- A day becomes arrears at its cutoff: until then it shows as still open, and
-- at that moment the Day missed alert is sent (as before).
--
-- All history is recalculated with the new rule at the end of this file.

-- The day a payment should count for, picked by the team (null = automatic).
alter table public.payments add column for_date date;

-- The cutoff may be as late as 14:00 the next day.
alter table public.settings drop constraint settings_missed_alert_offset_check;
alter table public.settings add constraint settings_missed_alert_offset_check
  check (missed_alert_offset between interval '-12 hours' and interval '14 hours');

create or replace function private.recompute_vehicle(p_vehicle uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  grace interval := coalesce((select missed_alert_offset from public.settings), interval '7 hours');
  p record;
  d record;
  pd date;
  remaining integer;
  take integer;
begin
  perform private.ensure_dues(p_vehicle);
  perform 1 from public.vehicles where id = p_vehicle for update;

  delete from public.allocations a using public.dues du
  where a.due_id = du.id and du.vehicle_id = p_vehicle;
  update public.dues set amount_paid = 0, fully_paid_at = null
  where vehicle_id = p_vehicle and (amount_paid <> 0 or fully_paid_at is not null);

  for p in
    select id, amount, paid_at, for_date from public.payments
    where vehicle_id = p_vehicle and deleted_at is null
    order by paid_at, created_at, id
  loop
    remaining := p.amount;
    pd := private.local_date(p.paid_at);
    for d in
      select id, amount_due, amount_paid from public.dues
      where vehicle_id = p_vehicle and kind = 'due' and amount_paid < amount_due
      order by
        case
          when p.for_date between period_start and period_end then 0
          when due_date < pd and p.paid_at < private.day_end(due_date) + grace then 1
          when pd between period_start and period_end then 2
          when due_date < pd then 3
          else 4
        end,
        case when due_date < pd then due_date end desc nulls last,
        due_date
    loop
      exit when remaining = 0;
      take := least(remaining, d.amount_due - d.amount_paid);
      update public.dues
      set amount_paid = amount_paid + take,
          fully_paid_at = case when amount_paid + take >= amount_due then p.paid_at end
      where id = d.id;
      insert into public.allocations (payment_id, due_id, amount) values (p.id, d.id, take);
      remaining := remaining - take;
    end loop;
  end loop;

  -- Deadline and missed-day alerts resolve once their due is paid in full.
  update public.alerts a set resolved_at = du.fully_paid_at
  from public.dues du
  where a.due_id = du.id and du.vehicle_id = p_vehicle
    and a.type in ('unpaid_deadline', 'short_deadline', 'missed_day')
    and du.fully_paid_at is not null and a.resolved_at is null;
  update public.alerts a set resolved_at = null
  from public.dues du
  where a.due_id = du.id and du.vehicle_id = p_vehicle
    and a.type in ('unpaid_deadline', 'short_deadline', 'missed_day')
    and du.fully_paid_at is null and a.resolved_at is not null;
end $$;

-- Moving the Day missed time moves the grace window, so every vehicle is
-- recalculated. (The deadline part is unchanged from 20261105000000.)
create or replace function private.settings_after() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.deadline_time is distinct from old.deadline_time then
    delete from public.alerts a
    using public.dues d
    where a.due_id = d.id
      and a.type in ('unpaid_deadline', 'short_deadline')
      and d.due_date = private.today()
      and private.now() < private.at_local(d.due_date, new.deadline_time);
  end if;

  if new.missed_alert_offset is distinct from old.missed_alert_offset then
    delete from public.alerts a
    using public.dues d
    where a.due_id = d.id
      and a.type = 'missed_day'
      and private.now() < private.day_end(d.due_date) + new.missed_alert_offset;
    perform private.recompute_vehicle(v.id) from public.vehicles v;
  end if;

  return null;
end $$;

-- A day stays open until its cutoff, then counts as unpaid (arrears).
-- paid_by_cutoff: what reached this day from payments sent before its cutoff;
-- a day with nothing by then is a missed day in reports.
create or replace view public.v_dues with (security_invoker = true) as
select
  d.*,
  case
    when d.kind = 'rest' then 'rest'
    when d.amount_paid >= d.amount_due and d.fully_paid_at < private.day_end(d.due_date) then 'on_time'
    when d.amount_paid >= d.amount_due then 'late'
    when private.now() < private.day_end(d.due_date) + g.grace then
      case when d.amount_paid > 0 then 'partial_open' else 'open' end
    when d.amount_paid > 0 then 'partial'
    else 'unpaid'
  end as status,
  coalesce(s.sent, 0)::integer as sent_in_period,
  coalesce(c.paid, 0)::integer as paid_by_cutoff
from public.dues d
cross join lateral (
  select coalesce((select missed_alert_offset from public.settings), interval '7 hours') as grace
) g
left join lateral (
  select sum(p.amount) as sent from public.payments p
  where p.vehicle_id = d.vehicle_id and p.deleted_at is null
    and private.local_date(p.paid_at) between d.period_start and d.period_end
) s on true
left join lateral (
  select sum(a.amount) as paid from public.allocations a
  join public.payments p on p.id = a.payment_id
  where a.due_id = d.id and p.paid_at < private.day_end(d.due_date) + g.grace
) c on true;

-- The tick, unchanged from 20261104150000 except the deadline alert's wording:
-- money sent today now only goes elsewhere when it filled yesterday in its
-- grace window (or the team picked another day for it).
create or replace function private.tick() returns void
language plpgsql security definer set search_path = '' as $$
declare
  s public.settings;
  t date := private.today();
  n timestamptz := private.now();
  r record;
  period text;
  missed_lines text[] := '{}'::text[];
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

  -- 3. Day missed (default 07:00 next day). One row per bike, one summary push.
  --    Dues created after their deadline (a vehicle added at night, or with a
  --    past start date) never alert.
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
      missed_day := r.due_date;
    end if;
  end loop;
  if cardinality(missed_lines) > 0 then
    perform private.send_push(
      cardinality(missed_lines) || case when cardinality(missed_lines) = 1 then ' bike' else ' bikes' end
        || ' didn''t pay in full for ' || private.short_date(missed_day),
      array_to_string(missed_lines, ', '),
      jsonb_build_object('type', 'missed_day'));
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

-- Recalculate every vehicle with the new rule (no alerts are sent by this).
select private.recompute_vehicle(id) from public.vehicles;
