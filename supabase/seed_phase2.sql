-- =====================================================================
-- Studio 25 AI Business OS — Phase 2 demo backfill (SYNTHETIC)
-- Run once, after seed.sql and the Phase 2 migration.
--  * Every approved service before today gets an invoice and a payment
--    (≈35% cash, 50% UPI, 15% card; UTR / RRN references are fake).
--  * Every day older than two days gets an owner-approved, locked day-end.
--  * The last two days stay open: some UPI payments still need verification,
--    and each branch manager can submit those day-ends for owner approval.
-- =====================================================================

select setseed(0.42);

create temp table bf as
select se.id                      as entry_id,
       se.org_id, se.branch_id, se.customer_id,
       se.proposed_amount, se.approved_amount, se.performed_at,
       private.ist_date(se.performed_at) as bdate,
       b.code,
       s.name                     as service_name,
       row_number() over (partition by se.branch_id, private.ist_date(se.performed_at)
                          order by se.performed_at, se.id) as seq,
       row_number() over (order by se.performed_at, se.id) as n,
       gen_random_uuid()          as invoice_id,
       random()                   as r_method,
       random()                   as r_verify
  from public.service_entries se
  join public.branches b on b.id = se.branch_id
  join public.services s on s.id = se.service_id
 where se.status = 'approved'
   and private.ist_date(se.performed_at) < private.ist_date(now())
   and not exists (select 1 from public.invoice_items ii where ii.service_entry_id = se.id);

insert into public.invoices (id, org_id, branch_id, customer_id, invoice_no, business_date,
                             gross_amount, discount_amount, total, paid_amount, status, created_at)
select invoice_id, org_id, branch_id, customer_id,
       code || '-' || to_char(bdate, 'YYMMDD') || '-' || lpad(seq::text, 3, '0'),
       bdate, proposed_amount, proposed_amount - approved_amount, approved_amount, approved_amount, 'paid',
       performed_at + interval '20 minutes'
  from bf;

insert into public.invoice_items (invoice_id, service_entry_id, description, gross_amount, amount)
select invoice_id, entry_id, service_name, proposed_amount, approved_amount from bf;

insert into public.payments (org_id, branch_id, invoice_id, method, amount, reference, status,
                             business_date, received_at, verified_at)
select org_id, branch_id, invoice_id, m.method, approved_amount,
       case m.method
         when 'upi'  then lpad((600000000000 + n)::text, 12, '0')
         when 'card' then 'RRN' || lpad((300000000 + n)::text, 9, '0')
       end,
       case when bdate >= private.ist_date(now()) - 2 and m.method = 'upi' and r_verify < 0.3
            then 'pending' else 'verified' end::public.payment_status,
       bdate,
       performed_at + interval '25 minutes',
       case when bdate >= private.ist_date(now()) - 2 and m.method = 'upi' and r_verify < 0.3
            then null else performed_at + interval '6 hours' end
  from bf
 cross join lateral (
   select (case when r_method < 0.35 then 'cash' when r_method < 0.85 then 'upi' else 'card' end)::public.payment_method as method
 ) m
 where approved_amount > 0;

-- Pending UPI payments leave their invoices partly unpaid until verified
update public.invoices i
   set paid_amount = x.paid,
       status = case when x.paid = 0 then 'unpaid' when x.paid < i.total then 'partially_paid' else 'paid' end::public.invoice_status
  from (select invoice_id, coalesce(sum(amount) filter (where status <> 'exception'), 0) as paid
          from public.payments group by invoice_id) x
 where x.invoice_id = i.id and i.paid_amount <> x.paid;

-- Approved, locked day-ends for every day older than two days
insert into public.daily_closings (
  org_id, branch_id, business_date, status,
  services_count, gross_amount, discount_amount, net_sales, invoiced_amount,
  cash_collected, upi_collected, card_collected, pending_verification, outstanding, exceptions_count,
  cash_counted, cash_variance, submitted_at, reviewed_at)
select '00000000-0000-0000-0000-000000000025', x.branch_id, x.bdate, 'approved',
       (v->>'services_count')::int, (v->>'gross_amount')::numeric, (v->>'discount_amount')::numeric,
       (v->>'net_sales')::numeric, (v->>'invoiced_amount')::numeric,
       (v->>'cash_collected')::numeric, (v->>'upi_collected')::numeric, (v->>'card_collected')::numeric,
       (v->>'pending_verification')::numeric, (v->>'outstanding')::numeric, (v->>'exceptions_count')::int,
       (v->>'cash_collected')::numeric, 0,
       (x.bdate + time '21:30') at time zone 'Asia/Kolkata',
       (x.bdate + 1 + time '10:00') at time zone 'Asia/Kolkata'
  from (select distinct branch_id, bdate from bf where bdate < private.ist_date(now()) - 2) x
 cross join lateral (select private.compute_day_end(x.branch_id, x.bdate) as v) c;

drop table bf;

select (select count(*) from public.invoices) as invoices,
       (select count(*) from public.payments) as payments,
       (select count(*) from public.payments where status = 'pending') as pending_upi,
       (select count(*) from public.daily_closings) as closed_days;
