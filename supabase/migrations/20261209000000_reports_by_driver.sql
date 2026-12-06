-- Reports split each bike by the drivers who drove it in the period.
--
-- Until now a report labelled a bike with its current driver, so a period
-- before a handover showed the earlier driver's days under the new driver's
-- name. The numbers were right; the name was wrong. Now manager_report() and
-- owner_report() also return one entry per assignment inside each bike, and
-- on-time / late / missed are worked out per assignment, never across drivers.
--
-- Collected is now, everywhere: what was paid FOR the period's days (whenever
-- it was sent) / what those days owed. Before, it was the money sent during
-- the period (money for earlier days and credit included), so a period with
-- an unpaid day could still show 100%. A day can't be paid more than it owed,
-- so now it can't.
--
-- Old apps keep working: every key they read is still there. driver_name is
-- now the period's only driver when there was one (else the current driver).

-- The assignments a report shows for a bike in a period, newest first:
-- everyone who drove it then, its current driver when the period runs up to
-- today (even before his first day), and anyone who sent money for it in the
-- period (a former driver paying back, listed with no days). A period wholly
-- in the past shows only who drove (and who paid back).
-- shown_from / shown_to: his days inside the period; null when he had none.
create function private.report_spells(p_vehicle uuid, p_from date, p_to date)
returns table (assignment_id uuid, driver_id uuid, driver_name text, start_date date, end_date date,
               shown_from date, shown_to date, state text, is_active boolean)
language sql stable security definer set search_path = '' as $$
  select a.id, a.driver_id, dr.name, a.start_date, a.end_date,
         case when a.start_date <= p_to and (a.end_date is null or a.end_date >= p_from)
              then greatest(a.start_date, p_from) end,
         case when a.start_date <= p_to and (a.end_date is null or a.end_date >= p_from)
              then least(coalesce(a.end_date, p_to), p_to) end,
         case when a.id = private.current_assignment(p_vehicle) then 'current'
              when a.end_date is not null and a.end_date < private.today() then 'former'
              else 'upcoming' end,
         a.is_active
  from public.assignments a
  join public.drivers dr on dr.id = a.driver_id
  where a.vehicle_id = p_vehicle and not a.vehicle_deleted
    and ((a.start_date <= p_to and (a.end_date is null or a.end_date >= p_from))
         or (a.id = private.current_assignment(p_vehicle) and p_to >= private.today())
         or exists (select 1 from public.v_payment_parts x
                    where x.assignment_id = a.id and private.local_date(x.paid_at) between p_from and p_to))
  order by a.start_date desc
$$;
revoke all on function private.report_spells(uuid, date, date) from public;

-- ---------------------------------------------------------------------------
-- Owners: a bike in one week or month, or one assignment of it (p_assignment)
-- ---------------------------------------------------------------------------

create function private.report_figures(p_vehicle uuid, p_assignment uuid, bs date, be date)
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  ee date := least(be, private.today());
  t0 timestamptz := private.at_local(bs, time '00:00');
  t1 timestamptz := least(private.at_local(be + 1, time '00:00'), private.now());
  r jsonb;
  ar record;
  streak integer := 0;
  o record;
begin
  select * into ar from private.arrears_at_time(p_vehicle, t1, p_assignment);

  for o in select outcome from public.v_day_ledger
           where vehicle_id = p_vehicle and (p_assignment is null or assignment_id = p_assignment) and day <= ee
             and outcome not in ('rest', 'excused', 'written_off', 'open', 'partial_open')
           order by day desc loop
    exit when o.outcome <> 'on_time';
    streak := streak + 1;
  end loop;

  select jsonb_build_object(
    'days_due', count(*) filter (where l.kind = 'due'),
    'on_time', count(*) filter (where l.outcome = 'on_time'),
    'late', count(*) filter (where l.outcome = 'late'),
    'partial', count(*) filter (where l.outcome = 'partial'),
    'missed', count(*) filter (where l.outcome = 'missed'),
    'still_open', count(*) filter (where l.outcome in ('open', 'partial_open')),
    'on_time_pct', case when count(*) filter (where l.outcome in ('on_time', 'late', 'partial', 'missed')) > 0
      then round(100.0 * count(*) filter (where l.outcome = 'on_time')
                 / count(*) filter (where l.outcome in ('on_time', 'late', 'partial', 'missed')))::int end,
    'expected', coalesce(sum(l.amount_due + coalesce(l.written_off_amount, 0)) filter (where l.kind = 'due'), 0),
    'forgiven_days', count(*) filter (where l.kind = 'excused' and l.excuse_kind = 'forgiven'),
    'postponed_days', count(*) filter (where l.kind = 'excused' and l.excuse_kind = 'postponed'),
    'forgiven_amount', coalesce(sum(l.excused_amount) filter (where l.kind = 'excused' and l.excuse_kind = 'forgiven'), 0),
    'written_off_days', count(*) filter (where l.written_off_amount is not null),
    'written_off_amount', coalesce(sum(l.written_off_amount), 0)
  ) into r
  from public.v_day_ledger l
  where l.vehicle_id = p_vehicle and (p_assignment is null or l.assignment_id = p_assignment)
    and l.day between bs and ee;

  r := r || jsonb_build_object(
    -- What was paid for the period's days (whenever it was sent); never more than they owed.
    'collected', coalesce((select sum(l.amount_paid) from public.v_day_ledger l
                           where l.vehicle_id = p_vehicle and (p_assignment is null or l.assignment_id = p_assignment)
                             and l.kind = 'due' and l.day between bs and ee), 0),
    -- Money sent in the period (for any day, or left as credit): only to show a paid-back amount.
    'received', coalesce((select sum(x.amount) from public.v_payment_parts x
                          where x.vehicle_id = p_vehicle and (p_assignment is null or x.assignment_id = p_assignment)
                            and private.local_date(x.paid_at) between bs and ee), 0),
    'arrears_added_days', (select count(*) from public.v_day_ledger l
                           where l.vehicle_id = p_vehicle and (p_assignment is null or l.assignment_id = p_assignment)
                             and l.became_arrears_at >= t0 and l.became_arrears_at < t1),
    'arrears_added_amount', coalesce((select sum(l.arrears_amount) from public.v_day_ledger l
                           where l.vehicle_id = p_vehicle and (p_assignment is null or l.assignment_id = p_assignment)
                             and l.became_arrears_at >= t0 and l.became_arrears_at < t1), 0),
    'arrears_paid_amount', coalesce((select sum(a.amount) from public.allocations a
                           join public.dues du on du.id = a.due_id
                           join public.payments p on p.id = a.payment_id
                           join public.day_ledger l on l.vehicle_id = du.vehicle_id and l.day = du.due_date
                           where du.vehicle_id = p_vehicle and (p_assignment is null or du.assignment_id = p_assignment)
                             and du.kind = 'due' and p.paid_at >= l.arrears_at and p.paid_at >= t0 and p.paid_at < t1), 0),
    'arrears_paid_days', (select count(*) from public.v_day_ledger l
                          where l.vehicle_id = p_vehicle and (p_assignment is null or l.assignment_id = p_assignment)
                            and l.arrears_cleared_at >= t0 and l.arrears_cleared_at < t1),
    'avg_days_to_clear', (select round((avg(extract(epoch from l.arrears_cleared_at - l.became_arrears_at)) / 86400)::numeric, 1)
                          from public.v_day_ledger l
                          where l.vehicle_id = p_vehicle and (p_assignment is null or l.assignment_id = p_assignment)
                            and l.arrears_cleared_at >= t0 and l.arrears_cleared_at < t1),
    'arrears_end_amount', ar.amount,
    'arrears_end_days', ar.days,
    'arrears_oldest_day', ar.oldest,
    'arrears_oldest_age_days', case when ar.oldest is not null then private.local_date(t1) - ar.oldest end,
    'on_time_streak', streak);
  return r || jsonb_build_object('collection_pct',
    case when (r ->> 'expected')::int > 0 then round(100.0 * (r ->> 'collected')::int / (r ->> 'expected')::int)::int end);
end $$;
revoke all on function private.report_figures(uuid, uuid, date, date) from public;

-- One row per bike per week or month, as before, plus 'parts': the same
-- figures for each of its assignments in that week or month (newest first).
create or replace function public.owner_report(p_from date, p_to date, p_grain text default 'week') returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  step interval := case when p_grain = 'month' then interval '1 month' else interval '1 week' end;
  result jsonb := '[]'::jsonb;
  v record;
  b date;
  bs date;
  be date;
  parts jsonb;
  only_name text;
begin
  if not private.is_member() then
    return null;
  end if;
  if p_grain not in ('week', 'month') or p_from is null or p_to is null or p_to < p_from then
    return '[]'::jsonb;
  end if;
  for v in
    select x.id, x.plate, dr.name as current_name, ca.is_active is true as is_active
    from public.vehicles x
    left join public.assignments ca on ca.id = private.current_assignment(x.id)
    left join public.drivers dr on dr.id = ca.driver_id
    where x.deleted_at is null
      and exists (select 1 from public.assignments a where a.vehicle_id = x.id and a.start_date <= p_to)
    order by ca.is_active is true desc, x.plate
  loop
    for b in select g::date from generate_series(date_trunc(p_grain, p_from::timestamp), p_to::timestamp, step) g loop
      bs := greatest(b, p_from);
      be := least((b + step)::date - 1, p_to);

      select coalesce(jsonb_agg(private.report_figures(v.id, s.assignment_id, bs, be) || jsonb_build_object(
               'assignment_id', s.assignment_id, 'driver_id', s.driver_id, 'driver_name', s.driver_name,
               'start_date', s.start_date, 'end_date', s.end_date, 'shown_from', s.shown_from, 'shown_to', s.shown_to,
               'state', s.state, 'is_active', s.is_active) order by s.start_date desc), '[]'::jsonb),
             case when count(*) = 1 then min(s.driver_name) end
        into parts, only_name
      from private.report_spells(v.id, bs, be) s;

      result := result || jsonb_build_array(private.report_figures(v.id, null, bs, be) || jsonb_build_object(
        'vehicle_id', v.id, 'plate', v.plate,
        'driver_name', coalesce(only_name, v.current_name, ''),
        'current_driver_name', v.current_name,
        'is_active', v.is_active,
        'period_start', bs, 'period_end', be,
        'drivers', coalesce((select jsonb_agg(distinct dr.name) from public.assignments a
                             join public.drivers dr on dr.id = a.driver_id
                             where a.vehicle_id = v.id and a.start_date <= least(be, private.today())
                               and (a.end_date is null or a.end_date >= bs)), '[]'::jsonb),
        'parts', parts));
    end loop;
  end loop;
  return result;
end $$;

-- ---------------------------------------------------------------------------
-- Managers: percentages only, never amounts
-- ---------------------------------------------------------------------------

create or replace function public.manager_report(p_from date, p_to date) returns jsonb
language sql stable security definer set search_path = '' as $$
  with days as (
    select d.vehicle_id, d.assignment_id, d.due_date, d.status,
           d.amount_due + coalesce(d.written_off_amount, 0) as amount_due, d.amount_paid
    from public.v_dues d
    where d.kind = 'due' and d.due_date between p_from and least(p_to, private.today())
  ), bikes as (
    select v.id, v.plate, cd.name as current_name, ca.is_active is true as is_active
    from public.vehicles v
    left join public.assignments ca on ca.id = private.current_assignment(v.id)
    left join public.drivers cd on cd.id = ca.driver_id
    where v.deleted_at is null
      and exists (select 1 from public.assignments a where a.vehicle_id = v.id and a.start_date <= p_to)
  ), spells as (
    select b.id as vehicle_id, s.*
    from bikes b cross join lateral private.report_spells(b.id, p_from, least(p_to, private.today())) s
  ), per_spell as (
    select s.*,
      (select count(*) from days where days.assignment_id = s.assignment_id) as n,
      (select count(*) from days where days.assignment_id = s.assignment_id and status = 'on_time') as on_time,
      (select count(*) from days where days.assignment_id = s.assignment_id and status = 'late') as late,
      (select count(*) from days where days.assignment_id = s.assignment_id and status = 'partial') as partial,
      (select count(*) from days where days.assignment_id = s.assignment_id and status = 'missed') as missed,
      (select sum(amount_due) from days where days.assignment_id = s.assignment_id) as expected,
      (select sum(amount_paid) from days where days.assignment_id = s.assignment_id) as collected
    from spells s
  ), per_bike as (
    select b.*,
      (select count(*) from days where days.vehicle_id = b.id) as n,
      (select count(*) from days where days.vehicle_id = b.id and status = 'on_time') as on_time,
      (select count(*) from days where days.vehicle_id = b.id and status = 'late') as late,
      (select count(*) from days where days.vehicle_id = b.id and status = 'partial') as partial,
      (select count(*) from days where days.vehicle_id = b.id and status = 'missed') as missed,
      (select sum(amount_due) from days where days.vehicle_id = b.id) as expected,
      (select sum(amount_paid) from days where days.vehicle_id = b.id) as collected,
      (select min(s.driver_name) from spells s where s.vehicle_id = b.id having count(*) = 1) as only_name
    from bikes b
  )
  select case when private.is_team() then coalesce(jsonb_agg(jsonb_build_object(
    'vehicle_id', b.id, 'plate', b.plate,
    'driver_name', coalesce(b.only_name, b.current_name, ''),
    'current_driver_name', b.current_name,
    'is_active', b.is_active,
    -- The whole bike (old apps show these; new ones only when one driver drove it).
    'on_time_pct', case when b.n > 0 then round(100.0 * b.on_time / b.n)::int end,
    'late_pct', case when b.n > 0 then round(100.0 * b.late / b.n)::int end,
    'partial_pct', case when b.n > 0 then round(100.0 * b.partial / b.n)::int end,
    'missed_pct', case when b.n > 0 then round(100.0 * b.missed / b.n)::int end,
    'collection_pct', case when coalesce(b.expected, 0) > 0
                           then round(100.0 * coalesce(b.collected, 0) / b.expected)::int end,
    -- Each driver in the period, newest first, with his own percentages.
    'drivers', coalesce((
      select jsonb_agg(jsonb_build_object(
               'assignment_id', s.assignment_id, 'driver_id', s.driver_id, 'name', s.driver_name,
               'start_date', s.start_date, 'end_date', s.end_date,
               'shown_from', s.shown_from, 'shown_to', s.shown_to, 'state', s.state, 'days', s.n,
               -- No days in the period, listed because he paid back money in it.
               'payback_only', s.n = 0 and s.shown_from is null and s.state <> 'current',
               'on_time_pct', case when s.n > 0 then round(100.0 * s.on_time / s.n)::int end,
               'late_pct', case when s.n > 0 then round(100.0 * s.late / s.n)::int end,
               'partial_pct', case when s.n > 0 then round(100.0 * s.partial / s.n)::int end,
               'missed_pct', case when s.n > 0 then round(100.0 * s.missed / s.n)::int end,
               'collection_pct', case when coalesce(s.expected, 0) > 0
                                      then round(100.0 * coalesce(s.collected, 0) / s.expected)::int end)
             order by s.start_date desc)
      from per_spell s where s.vehicle_id = b.id), '[]'::jsonb),
    -- Every week of the period since the bike's first driver (idle ones too): paid for the week's days /
    -- what they owed. parts: each driver's share (by whose days they were), stacking up to the week's bar.
    'weekly', coalesce((
      select jsonb_agg(jsonb_build_object(
               'week', w.week,
               'collection_pct', case when w.expected > 0 then round(100.0 * w.collected / w.expected)::int end,
               'parts', case when w.expected > 0 then coalesce((
                 select jsonb_agg(jsonb_build_object('assignment_id', m.assignment_id,
                                                     'collection_pct', round(100.0 * m.amount / w.expected)::int)
                                  order by m.start_date desc)
                 from (select dd.assignment_id, a.start_date, sum(dd.amount_paid) as amount
                       from days dd join public.assignments a on a.id = dd.assignment_id
                       where dd.vehicle_id = b.id and date_trunc('week', dd.due_date)::date = w.week
                       group by dd.assignment_id, a.start_date) m), '[]'::jsonb) else '[]'::jsonb end)
             order by w.week)
      from (
        select g::date as week,
               coalesce((select sum(dd.amount_due) from days dd
                         where dd.vehicle_id = b.id and date_trunc('week', dd.due_date)::date = g::date), 0) as expected,
               coalesce((select sum(dd.amount_paid) from days dd
                         where dd.vehicle_id = b.id and date_trunc('week', dd.due_date)::date = g::date), 0) as collected
        -- From the bike's first driver (weeks before it existed aren't idle).
        from generate_series(date_trunc('week', greatest(p_from, (select min(a.start_date) from public.assignments a
                                                                   where a.vehicle_id = b.id and not a.vehicle_deleted))::timestamp),
                             least(p_to, private.today())::timestamp, interval '1 week') g
      ) w), '[]'::jsonb)
  ) order by b.is_active desc, b.plate), '[]'::jsonb) end
  from per_bike b
$$;

notify pgrst, 'reload schema';
