-- 0.9.1: on time, late, partial and missed come from the Settings, everywhere.
--
--   on_time       paid in full at or before the day's deadline (settings.deadline_time;
--                 a payment exactly at the deadline is on time)
--   late          paid in full after the deadline, before "Day missed at"
--                 (day end + settings.missed_alert_offset)
--   partial       not paid in full by "Day missed at", but some money reached it by then
--                 (stays partial if it is completed later)
--   missed        nothing reached it by "Day missed at" (stays missed if it is paid
--                 in full later; arrears_cleared_at says when)
--   open / partial_open   not paid in full yet, and its "Day missed at" hasn't come
--   rest / excused        as before
--
-- 'missed' replaces 'unpaid'. Before 0.9.1, a day was on time until midnight,
-- and a day paid in full after "Day missed at" counted as late.
-- The settings are team-wide; there are no per-bike deadlines (see PLAN.md).

create or replace view public.v_dues with (security_invoker = true) as
select
  d.id, d.vehicle_id, d.kind, d.period_start, d.period_end, d.due_date,
  d.amount_due, d.amount_paid, d.fully_paid_at, d.created_at,
  case
    when d.kind = 'rest' then 'rest'
    when d.kind = 'excused' then 'excused'
    when d.amount_paid >= d.amount_due and d.fully_paid_at <= w.deadline_at then 'on_time'
    when d.amount_paid >= d.amount_due and d.fully_paid_at < w.cutoff_at then 'late'
    when private.now() < w.cutoff_at then
      case when d.amount_paid > 0 then 'partial_open' else 'open' end
    when coalesce(c.paid, 0) > 0 then 'partial'
    else 'missed'
  end as status,
  coalesce(s.sent, 0)::integer as sent_in_period,
  coalesce(c.paid, 0)::integer as paid_by_cutoff,
  e.id as excuse_id,
  e.kind as excuse_kind,
  e.reason as excuse_reason,
  e.note as excuse_note,
  d.excused_amount,
  w.deadline_at,
  w.cutoff_at as arrears_at,
  -- A missed or partial day paid in full later: when its arrears were cleared.
  case when d.kind = 'due' and d.amount_paid >= d.amount_due and d.fully_paid_at >= w.cutoff_at
       then d.fully_paid_at end as arrears_cleared_at
from public.dues d
cross join lateral (
  select private.at_local(d.due_date, coalesce((select deadline_time from public.settings), time '20:00')) as deadline_at,
         private.day_end(d.due_date)
           + coalesce((select missed_alert_offset from public.settings), interval '7 hours') as cutoff_at
) w
left join lateral (
  select sum(p.amount) as sent from public.payments p
  where p.vehicle_id = d.vehicle_id and p.deleted_at is null
    and private.local_date(p.paid_at) between d.period_start and d.period_end
) s on true
left join lateral (
  select sum(a.amount) as paid from public.allocations a
  join public.payments p on p.id = a.payment_id
  where a.due_id = d.id and p.paid_at < w.cutoff_at
) c on true
left join public.excused_days e
  on d.kind = 'excused' and e.vehicle_id = d.vehicle_id and e.day = d.due_date and e.undone_at is null;

-- Manager reports: the same four outcomes, as percentages of the days due (rest and excused days don't count).
create or replace function public.manager_report(p_from date, p_to date) returns jsonb
language sql stable security definer set search_path = '' as $$
  with days as (
    select d.vehicle_id, d.due_date, d.status, d.amount_due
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
      (select count(*) from days where days.vehicle_id = v.id and status = 'partial') as partial,
      (select count(*) from days where days.vehicle_id = v.id and status = 'missed') as missed,
      (select sum(amount_due) from days where days.vehicle_id = v.id) as expected,
      (select sum(amount) from money where money.vehicle_id = v.id) as collected
    from public.vehicles v
    where v.deleted_at is null and v.start_date <= p_to
  )
  select case when private.is_team() then coalesce(jsonb_agg(jsonb_build_object(
    'vehicle_id', b.id, 'plate', b.plate, 'driver_name', b.driver_name, 'is_active', b.is_active,
    'on_time_pct', case when b.n > 0 then round(100.0 * b.on_time / b.n)::int end,
    'late_pct', case when b.n > 0 then round(100.0 * b.late / b.n)::int end,
    'partial_pct', case when b.n > 0 then round(100.0 * b.partial / b.n)::int end,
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

-- Day missed alerts say which: nothing paid ("Day missed") or part of it ("Partly paid").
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
      and n > private.at_local(t, s.deadline_time)      -- paid exactly at the deadline is on time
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

  -- 3. Day missed: nothing paid (missed) or part of it (partial). One summary push.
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
    values ('missed_day', r.vehicle_id, r.id, case when r.amount_paid = 0 then 'Day missed' else 'Partly paid' end,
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

-- Alerts for managers (as in 20261201000000), with the Day missed / Partly paid title: "not paid by 20:00" and "Day missed", in day wording.
create or replace function public.manager_alerts() returns jsonb
language sql stable security definer set search_path = '' as $$
  select case when private.is_team() then coalesce(jsonb_agg(jsonb_build_object(
    'id', a.id, 'type', a.type, 'vehicle_id', a.vehicle_id, 'created_at', a.created_at,
    'resolved_at', a.resolved_at, 'due_date', d.due_date,
    'title', a.title,   -- no amounts in titles: "Not paid by 20:00", "Short by 20:00", "Day missed", "Partly paid"
    'body', v.plate || ' · ' || v.driver_name || case
              when a.type = 'unpaid_deadline' then ' didn''t pay for ' || private.day_word(d.due_date) || '.'
              when a.type = 'short_deadline' then ' paid only part of ' || private.day_word(d.due_date) || '.'
              when a.title = 'Partly paid' then ' paid only part of ' || private.day_word(d.due_date) || '.'
              else ' didn''t pay for ' || private.day_word(d.due_date) || '.' end
  ) order by a.created_at desc), '[]'::jsonb) end
  from (select * from public.alerts
        where type in ('unpaid_deadline', 'short_deadline', 'missed_day')
        order by created_at desc limit 100) a
  join public.vehicles v on v.id = a.vehicle_id
  join public.dues d on d.id = a.due_id
$$;
