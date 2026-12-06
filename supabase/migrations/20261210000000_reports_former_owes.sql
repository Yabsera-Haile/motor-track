-- Reports list a former driver who still owes under his bike.
--
-- A bike's arrears at the end of a period count every unpaid day of the bike,
-- a former driver's too. Until now that driver was listed only if he drove or
-- paid in the period, so a bike could owe 6,000 at the end of a week with only
-- the new driver (owing nothing) listed under it. Now he is listed too, with
-- what he still owes then: owners get the amount, managers the days only.
-- A bike's arrears at the end are now always the sum of its drivers'.

drop function private.report_spells(uuid, date, date);

-- The assignments a report shows for a bike in a period, newest first:
-- everyone who drove it then, its current driver when the period runs up to
-- today (even before his first day), anyone who sent money for it in the
-- period (a former driver paying back, listed with no days), and a former
-- driver who still owed at the period's end (owes_only when that's the only
-- reason). shown_from / shown_to: his days inside the period; null when none.
-- owes_*: what he owed at the period's end (the end of its last day, or now).
create function private.report_spells(p_vehicle uuid, p_from date, p_to date)
returns table (assignment_id uuid, driver_id uuid, driver_name text, start_date date, end_date date,
               shown_from date, shown_to date, state text, is_active boolean,
               owes_only boolean, owes_days integer, owes_oldest date, owes_amount integer)
language sql stable security definer set search_path = '' as $$
  with x as (
    select a.id, a.driver_id, dr.name, a.start_date, a.end_date, a.is_active,
           a.start_date <= p_to and (a.end_date is null or a.end_date >= p_from) as drove,
           a.id = private.current_assignment(p_vehicle) as is_current,
           exists (select 1 from public.v_payment_parts pp
                   where pp.assignment_id = a.id and private.local_date(pp.paid_at) between p_from and p_to) as paid,
           ar.amount, ar.days, ar.oldest
    from public.assignments a
    join public.drivers dr on dr.id = a.driver_id
    cross join lateral private.arrears_at_time(
      p_vehicle, least(private.at_local(p_to + 1, time '00:00'), private.now()), a.id) ar
    where a.vehicle_id = p_vehicle and not a.vehicle_deleted
  ), y as (
    select x.*,
           x.drove or (x.is_current and p_to >= private.today()) or x.paid as listed,
           x.end_date is not null and x.end_date < p_from and x.days > 0 as owes
    from x
  )
  select y.id, y.driver_id, y.name, y.start_date, y.end_date,
         case when y.drove then greatest(y.start_date, p_from) end,
         case when y.drove then least(coalesce(y.end_date, p_to), p_to) end,
         case when y.is_current then 'current'
              when y.end_date is not null and y.end_date < private.today() then 'former'
              else 'upcoming' end,
         y.is_active,
         not y.listed, y.days::integer, y.oldest, y.amount::integer
  from y
  where y.listed or y.owes
  order by y.start_date desc
$$;
revoke all on function private.report_spells(uuid, date, date) from public;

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
               'state', s.state, 'is_active', s.is_active, 'owes_only', s.owes_only, 'owes_days', s.owes_days,
               'owes_oldest', s.owes_oldest, 'owes_amount', s.owes_amount) order by s.start_date desc), '[]'::jsonb),
             -- Old apps' label: the period's only driver (one listed only for what he owes doesn't count).
             case when count(*) filter (where not s.owes_only) = 1 then min(s.driver_name) filter (where not s.owes_only) end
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
      (select min(s.driver_name) from spells s where s.vehicle_id = b.id and not s.owes_only
       having count(*) = 1) as only_name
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
               'payback_only', s.n = 0 and s.shown_from is null and s.state <> 'current' and not s.owes_only,
               -- A former driver listed only because he still owed at the period's end: days, never amounts.
               'owes_only', s.owes_only, 'owes_days', s.owes_days, 'owes_oldest', s.owes_oldest,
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
