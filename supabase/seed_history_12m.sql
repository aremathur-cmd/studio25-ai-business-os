-- =====================================================================
-- Extend demo history from 6 to 12 months (SYNTHETIC)
--  * 2,500 more customers (5,000 in total)
--  * ~20,000 more service entries in the six months before the current
--    history starts, busier on weekends and in wedding / festive months
--  * one customer visit and one consolidated invoice per visit, with
--    payments (some split cash + UPI) and owner-approved day-ends
-- Run once, after seed.sql, seed_phase2.sql and seed_milestone2.sql.
-- =====================================================================

select setseed(0.77);

-- ---------- 1. More customers ----------
with mx as (
  select coalesce(max(substring(customer_code from 2)::int), 0) as m
    from public.customers
   where org_id = '00000000-0000-0000-0000-000000000025' and customer_code ~ '^C[0-9]+$'
)
insert into public.customers (org_id, customer_code, full_name, phone, preferred_branch_id, lead_source, created_at)
select '00000000-0000-0000-0000-000000000025',
       'C' || lpad((mx.m + g)::text, 5, '0'),
       (array['Aditi','Rhea','Ananya','Sneha','Kritika','Mansi','Ishita','Tanya','Nandini','Sakshi',
              'Aisha','Zoya','Payal','Ruchi','Swati','Jyoti','Komal','Bhavna','Rashmi','Shikha',
              'Arjun','Kabir','Ayaan','Dev','Yash','Harsh','Mohit','Gaurav','Ankit','Saurabh',
              'Kunal','Siddharth','Abhishek','Raghav','Vivek','Akash','Prateek','Rajat','Naveen','Ishaan',
              'Meher','Tara','Kiara','Pihu','Avni','Riya','Diya','Anvi','Myra','Sara'])[1 + (g * 13) % 50]
       || ' ' ||
       (array['Sharma','Verma','Gupta','Singh','Agarwal','Jain','Kapoor','Malhotra','Chopra','Bhatt',
              'Nair','Iyer','Reddy','Das','Mishra','Pandey','Tiwari','Srivastava','Khanna','Sood',
              'Grover','Ahuja','Sinha','Rastogi','Bose','Menon','Kulkarni','Saini'])[1 + (g * 17) % 28],
       '8' || lpad((100000000 + g * 4513)::text, 9, '0'),
       (select id from public.branches
         where org_id = '00000000-0000-0000-0000-000000000025'
           and code = (array['S25-001','S25-002','S25-003','S25-004'])[1 + (g * 3) % 4]),
       (array['Google','Instagram','Referral','Walk-in','Website','Google','Instagram'])[1 + g % 7],
       now() - make_interval(days => 365 + g % 300)
  from mx, generate_series(1, 2500) as g
on conflict (org_id, phone) do nothing;

-- ---------- 2. Six more months of services ----------
create temp table perf as
select e.id, e.branch_id, d.service_categories as cats, row_number() over (order by e.employee_code) as rn
  from public.employees e join public.designations d on d.id = e.designation_id
 where e.org_id = '00000000-0000-0000-0000-000000000025' and cardinality(d.service_categories) > 0;

create temp table cust as
select id, row_number() over (order by customer_code) as rn
  from public.customers where org_id = '00000000-0000-0000-0000-000000000025';

create temp table ext as
with bounds as (
  select min(private.ist_date(performed_at)) as d0 from public.service_entries
   where org_id = '00000000-0000-0000-0000-000000000025'
),
cand as (
  select g,
         b.d0 - 1 - floor(random() * 182)::int as d,
         random() as r_keep, random() as r_pick, random() as r_cust, random() as r_status,
         random() as r_disc, random() as r_time
    from bounds b, generate_series(1, 26000) g
)
select c.*,
       1 + floor(c.r_pick * (select count(*) from perf))::int as pick,
       1 + floor(c.r_cust * (select count(*) from cust))::int as cust_rn
  from cand c
 where c.r_keep < (1.0
                   + case when extract(isodow from c.d) in (6, 7) then 0.45 else 0 end
                   + case when extract(month from c.d) in (12, 1, 2) then 0.25
                          when extract(month from c.d) in (10, 11) then 0.2 else 0 end) / 1.7;

create temp table ext_entries as
select gen_random_uuid() as id, p.branch_id, cu.id as customer_id, s.id as service_id, p.id as performed_by,
       s.base_price as proposed_amount,
       case when e.r_status < 0.04 then null
            else round(s.base_price * case when e.r_disc < 0.15 then 0.90 else 1 end, 2) end as approved_amount,
       case when e.r_status < 0.04 then 'rejected' else 'approved' end as status,
       (e.d + time '10:00' + e.r_time * interval '10 hours') at time zone 'Asia/Kolkata' as performed_at,
       e.d
  from ext e
  join perf p on p.rn = e.pick
  join cust cu on cu.rn = e.cust_rn
 cross join lateral (
   select sv.id, sv.base_price from public.services sv
     join public.service_categories sc on sc.id = sv.category_id
    where sv.org_id = '00000000-0000-0000-0000-000000000025' and sc.code = any (p.cats) and e.g is not null
    order by random() limit 1) s;

-- One visit per customer, branch and day
create temp table ext_visits as
select gen_random_uuid() as id, branch_id, customer_id, d,
       min(performed_at) - interval '15 minutes' as opened_at,
       max(performed_at) + interval '40 minutes' as closed_at
  from ext_entries group by branch_id, customer_id, d;

insert into public.customer_visits (id, org_id, branch_id, customer_id, status, opened_at, closed_at)
select id, '00000000-0000-0000-0000-000000000025', branch_id, customer_id, 'open', opened_at, closed_at from ext_visits;

insert into public.service_entries (id, org_id, branch_id, visit_id, customer_id, service_id, performed_by,
                                    proposed_amount, approved_amount, status, reviewed_at, performed_at, created_at)
select e.id, '00000000-0000-0000-0000-000000000025', e.branch_id, v.id, e.customer_id, e.service_id, e.performed_by,
       e.proposed_amount, e.approved_amount, e.status::public.entry_status,
       e.performed_at + interval '30 minutes', e.performed_at, e.performed_at
  from ext_entries e
  join ext_visits v on v.branch_id = e.branch_id and v.customer_id = e.customer_id and v.d = e.d;

-- ---------- 3. One consolidated invoice per visit ----------
create temp table ext_inv as
select gen_random_uuid() as invoice_id, v.id as visit_id, v.branch_id, v.customer_id, v.d, b.code,
       row_number() over (partition by v.branch_id, v.d order by v.opened_at, v.id) as seq,
       sum(se.proposed_amount) as gross, sum(se.approved_amount) as total,
       max(se.performed_at) as last_at,
       row_number() over (order by v.d, v.opened_at, v.id) as n,
       random() as r_method, random() as r_split
  from ext_visits v
  join public.branches b on b.id = v.branch_id
  join public.service_entries se on se.visit_id = v.id and se.status = 'approved'
 group by v.id, v.branch_id, v.customer_id, v.d, b.code, v.opened_at;

insert into public.invoices (id, org_id, branch_id, customer_id, invoice_no, business_date,
                             gross_amount, discount_amount, total, paid_amount, status, created_at)
select invoice_id, '00000000-0000-0000-0000-000000000025', branch_id, customer_id,
       code || '-' || to_char(d, 'YYMMDD') || '-' || lpad(seq::text, 3, '0'),
       d, gross, gross - total, total, 0, 'unpaid', last_at + interval '10 minutes'
  from ext_inv;

insert into public.invoice_items (invoice_id, service_entry_id, description, gross_amount, amount)
select i.invoice_id, se.id, s.name, se.proposed_amount, se.approved_amount
  from ext_inv i
  join public.service_entries se on se.visit_id = i.visit_id and se.status = 'approved'
  join public.services s on s.id = se.service_id;

-- Payments: ~8% split cash + UPI, otherwise one payment (35% cash, 50% UPI, 15% card); all verified
insert into public.payments (org_id, branch_id, invoice_id, method, amount, reference, status, business_date, received_at, verified_at)
select '00000000-0000-0000-0000-000000000025', i.branch_id, i.invoice_id, x.method, x.amount,
       case x.method when 'upi' then lpad((500000000000 + i.n * 2 + x.part)::text, 12, '0')
                     when 'card' then 'RRN4' || lpad((i.n * 2 + x.part)::text, 8, '0') end,
       'verified', i.d, i.last_at + interval '15 minutes', i.last_at + interval '6 hours'
  from ext_inv i
 cross join lateral (
   select * from (values
     (1, case when i.r_split < 0.08 then 'cash'
              when i.r_method < 0.35 then 'cash' when i.r_method < 0.85 then 'upi' else 'card' end::public.payment_method,
         case when i.r_split < 0.08 then round(i.total / 2, -1) else i.total end),
     (2, 'upi'::public.payment_method,
         case when i.r_split < 0.08 then i.total - round(i.total / 2, -1) else 0 end)
   ) as v(part, method, amount)
 ) x
 where x.amount > 0;

update public.invoices i
   set paid_amount = p.paid, status = case when p.paid >= i.total then 'paid' else 'partially_paid' end::public.invoice_status
  from (select invoice_id, sum(amount) as paid from public.payments
         where invoice_id in (select invoice_id from ext_inv) group by invoice_id) p
 where p.invoice_id = i.id;

-- Visits are closed once billed
update public.customer_visits v set status = 'closed', closed_at = x.closed_at
  from ext_visits x where x.id = v.id;

-- ---------- 4. Approved day-ends for the new days ----------
insert into public.daily_closings (
  org_id, branch_id, business_date, status,
  services_count, gross_amount, discount_amount, net_sales, invoiced_amount,
  cash_collected, upi_collected, card_collected, pending_verification, outstanding, exceptions_count,
  cash_counted, cash_variance, submitted_at, reviewed_at)
select '00000000-0000-0000-0000-000000000025', x.branch_id, x.d, 'approved',
       (v->>'services_count')::int, (v->>'gross_amount')::numeric, (v->>'discount_amount')::numeric,
       (v->>'net_sales')::numeric, (v->>'invoiced_amount')::numeric,
       (v->>'cash_collected')::numeric, (v->>'upi_collected')::numeric, (v->>'card_collected')::numeric,
       (v->>'pending_verification')::numeric, (v->>'outstanding')::numeric, (v->>'exceptions_count')::int,
       (v->>'cash_collected')::numeric, 0,
       (x.d + time '21:30') at time zone 'Asia/Kolkata',
       (x.d + 1 + time '10:00') at time zone 'Asia/Kolkata'
  from (select distinct branch_id, d from ext_visits) x
 cross join lateral (select private.compute_day_end(x.branch_id, x.d) as v) c
on conflict (branch_id, business_date) do nothing;


select (select count(*) from public.customers) as customers,
       (select count(*) from public.service_entries) as entries,
       (select min(performed_at)::date from public.service_entries) as history_from,
       (select count(*) from public.invoices) as invoices,
       (select count(*) from public.daily_closings) as closed_days;
