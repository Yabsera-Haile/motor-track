-- 0.8.1: "Count for arrears". The team can make a payment pay every day that
-- was already arrears when it was sent, oldest first, before anything else
-- (payments.for_arrears), or pick one arrears day (that is payments.for_date,
-- as "Count for a day…" sets it). Whatever is left follows the usual order:
--
--   0. the day the team picked (for_date), else, with for_arrears, all days
--      that were arrears at the payment's time (their Day missed time had
--      passed), oldest first;
--   1. yesterday, if sent before yesterday's Day missed time (the grace window);
--   2. the day it was sent;
--   3. older unpaid days, newest first;
--   4. future days, soonest first (credit).
--
-- When does a day turn? It is paid *on time* if paid in full before midnight
-- at its end, *late* after that. It becomes *arrears* at its Day missed time
-- (midnight + settings.missed_alert_offset, e.g. 14:00 the next day). That
-- moment itself already counts as arrears: a payment sent at exactly 14:00:00
-- gets no grace, the day's status turns at 14:00:00, and the Day missed alert
-- may fire then. Everything compares with "<" against the cutoff.

alter table public.payments add column for_arrears boolean not null default false;

comment on column public.payments.for_arrears is
  'Pay all days that were arrears when this payment was sent first, oldest first. Ignored when for_date is set.';

-- Picking a day replaces "all arrears first". Done here, not in the app, so
-- phones on 0.8.0 (which only know for_date) can't leave a hidden flag behind.
create function private.payments_before_update() returns trigger
language plpgsql set search_path = '' as $$
begin
  if new.for_date is not null and new.for_date is distinct from old.for_date then
    new.for_arrears := false;
  end if;
  return new;
end $$;

create trigger payments_before_update before update of for_date on public.payments
for each row execute function private.payments_before_update();

create or replace function private.recompute_vehicle(p_vehicle uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  grace interval := coalesce((select missed_alert_offset from public.settings), interval '7 hours');
  p record;
  d record;
  pd date;
  arrears_first boolean;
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
    select id, amount, paid_at, for_date, for_arrears from public.payments
    where vehicle_id = p_vehicle and deleted_at is null
    order by paid_at, created_at, id
  loop
    remaining := p.amount;
    pd := private.local_date(p.paid_at);

    -- "Count for arrears": every day whose Day missed time had passed when it was sent, oldest first.
    arrears_first := p.for_arrears and p.for_date is null;

    for d in
      select id, amount_due, amount_paid from public.dues
      where vehicle_id = p_vehicle and kind = 'due' and amount_paid < amount_due
      order by
        case
          when p.for_date between period_start and period_end then 0
          when arrears_first and due_date < pd and p.paid_at >= private.day_end(due_date) + grace then 0
          when due_date < pd and p.paid_at < private.day_end(due_date) + grace then 1
          when pd between period_start and period_end then 2
          when due_date < pd then 3
          else 4
        end,
        case when arrears_first and due_date < pd and p.paid_at >= private.day_end(due_date) + grace
             then due_date end asc nulls last,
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
