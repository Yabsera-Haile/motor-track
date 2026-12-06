-- Home's "Collected today" counts every payment received today on the bike,
-- from any driver (0.12.3). Until now it summed sent_today, which only has the
-- current driver's payments, so money a former driver paid back today was
-- missing from the card although it arrived. The new Payments page lists
-- today's payments and its total must equal the card.
--
-- received_today: non-removed payments on the bike whose Kigali date is today,
-- whoever paid them and whatever days they paid. sent_today stays as it was
-- (the current driver's money; the card's notes and alerts use it).
-- The column is added at the end, so older apps that don't read it keep working.

create or replace view public.v_vehicle_today with (security_invoker = true) as
select v.id as vehicle_id,
       cur.id as current_due_id, cur.kind as current_kind, cur.due_date as current_due_date,
       coalesce(cur.amount_due, 0) as current_due, coalesce(cur.amount_paid, 0) as current_paid,
       coalesce(sent.amount, 0)::integer as sent_today,
       coalesce(od.overdue, 0)::integer as overdue,
       od.oldest_unpaid,
       case when ca.id is null then 0 else private.assignment_credit(ca.id) end as credit,
       pt.last_paid_at,
       ex.reason as current_excuse_reason, ex.kind as current_excuse_kind,
       ca.id as assignment_id, ca.driver_id, dr.name as driver_name, dr.phone as driver_phone,
       coalesce(rcv.amount, 0)::integer as received_today
from public.vehicles v
left join lateral (select a.* from public.assignments a where a.id = private.current_assignment(v.id)) ca on true
left join public.drivers dr on dr.id = ca.driver_id
left join lateral (
  select d.* from public.dues d
  where d.assignment_id = ca.id and d.period_start <= private.today() and d.period_end >= private.today()
  order by d.due_date limit 1
) cur on true
left join lateral (
  select sum(p.amount) as amount from public.payments p
  where p.assignment_id = ca.id and p.deleted_at is null and private.local_date(p.paid_at) = private.today()
) sent on true
left join lateral (
  select sum(d.amount_due - d.amount_paid) as overdue,
         min(d.due_date) filter (where d.amount_paid < d.amount_due) as oldest_unpaid
  from public.dues d
  where d.assignment_id = ca.id and d.kind = 'due' and d.due_date < private.today()
) od on true
left join lateral (
  select max(p.paid_at) as last_paid_at from public.payments p
  where p.assignment_id = ca.id and p.deleted_at is null
) pt on true
left join lateral (
  select sum(p.amount) as amount from public.payments p
  where p.vehicle_id = v.id and p.deleted_at is null and private.local_date(p.paid_at) = private.today()
) rcv on true
left join public.excused_days ex
  on cur.kind = 'excused' and ex.assignment_id = ca.id and ex.day = cur.due_date and ex.undone_at is null;

notify pgrst, 'reload schema';
