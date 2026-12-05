-- =====================================================================
-- Busy recent days for the live demo (SYNTHETIC). Relative to today (T):
--   T-3  everything billed, paid, verified; day-end approved and locked
--   T-2  full day; day-ends submitted and waiting for owner approval
--   T-1  full day; ~30% of UPI payments still to verify; day not closed
--   T    in progress: visits paid, approved-not-billed, pending approval,
--        and customers just checked in
-- Finally every past service without a visit gets one (customer passport
-- history). Existing actions taken in the app are kept.
-- Run once, after the other seeds. Best run during salon hours.
-- =====================================================================

select setseed(0.55);

create temp table rd on commit drop as select private.ist_date(now()) as t;

create temp table perf on commit drop as
select e.id, e.branch_id, d.service_categories as cats,
       row_number() over (partition by e.branch_id order by e.employee_code) as rn,
       count(*) over (partition by e.branch_id) as cnt
  from public.employees e join public.designations d on d.id = e.designation_id
 where e.org_id = '00000000-0000-0000-0000-000000000025' and cardinality(d.service_categories) > 0;

create temp table cust on commit drop as
select id, row_number() over (order by customer_code) as rn
  from public.customers where org_id = '00000000-0000-0000-0000-000000000025';

-- ---------- 1. New visits ----------
create temp table plan on commit drop as
select b.id as branch_id, x.d, x.n, x.kind
  from public.branches b, rd,
       lateral (values (rd.t - 2, 22, 'done'), (rd.t - 1, 26, 'done'),
                       (rd.t, 9, 'done'), (rd.t, 3, 'approved'), (rd.t, 4, 'pending')) as x(d, n, kind)
 where b.org_id = '00000000-0000-0000-0000-000000000025';

create temp table nv on commit drop as
select gen_random_uuid() as id, x.branch_id, x.d, x.kind, c.id as customer_id, x.opened_at, x.nsvc
  from (
    select p.branch_id, p.d, p.kind,
           1 + floor(random() * (select count(*) from cust))::int as pick,
           case when p.d < rd.t
                then (p.d + time '10:00' + random() * interval '9 hours') at time zone 'Asia/Kolkata'
                when p.kind = 'pending' then now() - (5 + random() * 65) * interval '1 minute'
                else greatest((p.d + time '10:00') at time zone 'Asia/Kolkata', now() - (40 + random() * 150) * interval '1 minute')
           end as opened_at,
           1 + (random() < 0.35)::int as nsvc
      from plan p, rd, generate_series(1, p.n) g
  ) x
  join cust c on c.rn = x.pick;

insert into public.customer_visits (id, org_id, branch_id, customer_id, status, opened_at)
select id, '00000000-0000-0000-0000-000000000025', branch_id, customer_id, 'open', opened_at from nv;

-- ---------- 2. Services on those visits ----------
create temp table ne on commit drop as
select gen_random_uuid() as id, x.visit_id, x.branch_id, x.customer_id, x.d, x.kind,
       pf.id as performed_by, sv.id as service_id, sv.base_price,
       least(x.opened_at + (x.k * 35 + 25) * interval '1 minute', now() - interval '3 minutes') as performed_at,
       x.r_disc
  from (select v.id as visit_id, v.branch_id, v.customer_id, v.d, v.kind, v.opened_at, k,
               random() as r_pf, random() as r_disc
          from nv v cross join lateral generate_series(1, v.nsvc) k) x
  join perf pf on pf.branch_id = x.branch_id and pf.rn = 1 + floor(x.r_pf * pf.cnt)::int
 cross join lateral (select s2.id, s2.base_price from public.services s2
                       join public.service_categories sc on sc.id = s2.category_id
                      where s2.org_id = '00000000-0000-0000-0000-000000000025' and sc.code = any (pf.cats) and x.visit_id is not null
                      order by random() limit 1) sv;

insert into public.service_entries (id, org_id, branch_id, visit_id, customer_id, service_id, performed_by,
                                    proposed_amount, approved_amount, status, reviewed_at, performed_at, created_at)
select id, '00000000-0000-0000-0000-000000000025', branch_id, visit_id, customer_id, service_id, performed_by,
       base_price,
       case when kind = 'pending' then null else round(base_price * case when r_disc < 0.15 then 0.90 else 1 end, 2) end,
       (case when kind = 'pending' then 'pending' else 'approved' end)::public.entry_status,
       case when kind = 'pending' then null else least(performed_at + interval '20 minutes', now()) end,
       performed_at, performed_at
  from ne;

-- ---------- 3. Approve anything still pending on past open days ----------
update public.service_entries se
   set status = 'approved', approved_amount = proposed_amount,
       reviewed_at = performed_at + interval '45 minutes', review_note = 'Approved at day close (demo)'
  from rd
 where se.org_id = '00000000-0000-0000-0000-000000000025' and se.status = 'pending'
   and private.ist_date(se.performed_at) between rd.t - 3 and rd.t - 1
   and not private.is_day_locked(se.branch_id, private.ist_date(se.performed_at));

-- ---------- 4. Bill every approved, unbilled service from T-3 to T (except today's "approved" visits) ----------
create temp table grp on commit drop as
select gen_random_uuid() as invoice_id,
       se.branch_id, se.customer_id, private.ist_date(se.performed_at) as d, b.code,
       array_agg(se.id) as entry_ids,
       sum(se.proposed_amount) as gross, sum(se.approved_amount) as total,
       max(se.performed_at) as last_at, min(se.performed_at) as first_at,
       random() as r_method, random() as r_split, random() as r_verify
  from public.service_entries se
  join public.branches b on b.id = se.branch_id, rd
 where se.org_id = '00000000-0000-0000-0000-000000000025'
   and se.status = 'approved'
   and private.ist_date(se.performed_at) between rd.t - 3 and rd.t
   and not exists (select 1 from public.invoice_items ii where ii.service_entry_id = se.id)
   and not exists (select 1 from nv where nv.id = se.visit_id and nv.kind = 'approved')
   and not private.is_day_locked(se.branch_id, private.ist_date(se.performed_at))
 group by se.branch_id, se.customer_id, private.ist_date(se.performed_at), b.code, coalesce(se.visit_id::text, '');

alter table grp add column seq int, add column n int;
update grp g set seq = x.seq, n = x.n
  from (select invoice_id,
               (select count(*) from public.invoices i where i.branch_id = g2.branch_id and i.business_date = g2.d)
               + row_number() over (partition by branch_id, d order by first_at, invoice_id) as seq,
               row_number() over (order by d, first_at, invoice_id) as n
          from grp g2) x
 where x.invoice_id = g.invoice_id;

insert into public.invoices (id, org_id, branch_id, customer_id, invoice_no, business_date,
                             gross_amount, discount_amount, total, paid_amount, status, created_at)
select invoice_id, '00000000-0000-0000-0000-000000000025', branch_id, customer_id,
       code || '-' || to_char(d, 'YYMMDD') || '-' || lpad(seq::text, 3, '0'),
       d, gross, gross - total, total, 0, 'unpaid', least(last_at + interval '10 minutes', now())
  from grp;

insert into public.invoice_items (invoice_id, service_entry_id, description, gross_amount, amount)
select g.invoice_id, se.id, s.name, se.proposed_amount, se.approved_amount
  from grp g
  join public.service_entries se on se.id = any (g.entry_ids)
  join public.services s on s.id = se.service_id;

-- Payments: ~10% split cash + UPI. UPI on T-1 and T: ~30% still to verify.
insert into public.payments (org_id, branch_id, invoice_id, method, amount, reference, status, business_date, received_at, verified_at)
select '00000000-0000-0000-0000-000000000025', g.branch_id, g.invoice_id, x.method, x.amount,
       case x.method when 'upi' then lpad((800000000000 + g.n * 2 + x.part)::text, 12, '0')
                     when 'card' then 'RRN8' || lpad((g.n * 2 + x.part)::text, 8, '0') end,
       st.status, g.d, least(g.last_at + interval '15 minutes', now()),
       case when st.status = 'verified' then least(g.last_at + interval '3 hours', now()) end
  from grp g, rd
 cross join lateral (
   select * from (values
     (1, case when g.r_split < 0.10 then 'cash'
              when g.r_method < 0.35 then 'cash' when g.r_method < 0.85 then 'upi' else 'card' end::public.payment_method,
         case when g.r_split < 0.10 then round(g.total / 2, -1) else g.total end),
     (2, 'upi'::public.payment_method,
         case when g.r_split < 0.10 then g.total - round(g.total / 2, -1) else 0 end)
   ) as v(part, method, amount)
 ) x
 cross join lateral (
   select (case when x.method = 'upi' and g.d >= rd.t - 1 and g.r_verify < 0.3 then 'pending' else 'verified' end)::public.payment_status as status
 ) st
 where x.amount > 0;

update public.invoices i
   set paid_amount = p.paid,
       status = case when p.paid = 0 then 'unpaid' when p.paid < i.total then 'partially_paid' else 'paid' end::public.invoice_status
  from (select invoice_id, coalesce(sum(amount) filter (where status <> 'exception'), 0) as paid
          from public.payments where invoice_id in (select invoice_id from grp) group by invoice_id) p
 where p.invoice_id = i.id;

-- ---------- 5. Customers who checked in earlier but are still in the salon ----------
update public.customer_visits v
   set opened_at = now() - ((abs(hashtext(v.id::text)) % 50) + 5) * interval '1 minute'
 where v.org_id = '00000000-0000-0000-0000-000000000025' and v.status = 'open'
   and private.ist_date(v.opened_at) < (select t from rd)
   and not exists (select 1 from public.service_entries se where se.visit_id = v.id);

-- ---------- 6. Day-ends ----------
-- T-3: verify what is left, then approve and lock
update public.payments p set status = 'verified', verified_at = least(now(), (p.business_date + 1 + time '11:00') at time zone 'Asia/Kolkata')
  from rd
 where p.org_id = '00000000-0000-0000-0000-000000000025' and p.status = 'pending' and p.business_date = rd.t - 3;

insert into public.daily_closings (
  org_id, branch_id, business_date, status,
  services_count, gross_amount, discount_amount, net_sales, invoiced_amount,
  cash_collected, upi_collected, card_collected, pending_verification, outstanding, exceptions_count,
  cash_counted, cash_variance, manager_note, submitted_by, submitted_at, reviewed_at, owner_note)
select '00000000-0000-0000-0000-000000000025', b.id, x.d,
       case when x.d = rd.t - 3 then 'approved' else 'submitted' end::public.closing_status,
       (v->>'services_count')::int, (v->>'gross_amount')::numeric, (v->>'discount_amount')::numeric,
       (v->>'net_sales')::numeric, (v->>'invoiced_amount')::numeric,
       (v->>'cash_collected')::numeric, (v->>'upi_collected')::numeric, (v->>'card_collected')::numeric,
       (v->>'pending_verification')::numeric, (v->>'outstanding')::numeric, (v->>'exceptions_count')::int,
       (v->>'cash_collected')::numeric - case when x.d = rd.t - 2 and b.code = 'S25-003' then 150 else 0 end,
       - case when x.d = rd.t - 2 and b.code = 'S25-003' then 150 else 0 end,
       case when x.d = rd.t - 2 and b.code = 'S25-003' then 'Cash short by ₹150. Change given wrongly to one customer; following up.'
            when x.d = rd.t - 2 then 'All services approved and billed. Drawer counted.' end,
       (select p.id from public.profiles p join public.employees e on e.id = p.employee_id
         where e.branch_id = b.id and p.role = 'manager' limit 1),
       (x.d + time '21:30') at time zone 'Asia/Kolkata',
       case when x.d = rd.t - 3 then least(now(), (x.d + 1 + time '10:00') at time zone 'Asia/Kolkata') end,
       case when x.d = rd.t - 3 then 'OK' end
  from rd
  join public.branches b on b.org_id = '00000000-0000-0000-0000-000000000025'
 cross join lateral (values (rd.t - 3), (rd.t - 2)) as x(d)
 cross join lateral (select private.compute_day_end(b.id, x.d) as v) c
 where (v->>'pending_approvals')::int = 0 and (v->>'unbilled_count')::int = 0
on conflict (branch_id, business_date) do nothing;

-- ---------- 7. Every past service gets a visit (customer passport history) ----------
create temp table bv on commit drop as
select gen_random_uuid() as id, se.org_id, se.branch_id, se.customer_id, private.ist_date(se.performed_at) as d,
       min(se.performed_at) - interval '15 minutes' as opened_at,
       max(se.performed_at) + interval '40 minutes' as closed_at
  from public.service_entries se, rd
 where se.org_id = '00000000-0000-0000-0000-000000000025'
   and se.visit_id is null and private.ist_date(se.performed_at) < rd.t
 group by se.org_id, se.branch_id, se.customer_id, private.ist_date(se.performed_at);

insert into public.customer_visits (id, org_id, branch_id, customer_id, status, opened_at, closed_at)
select id, org_id, branch_id, customer_id, 'closed', opened_at, closed_at from bv;

update public.service_entries se set visit_id = bv.id
  from bv
 where se.visit_id is null and se.branch_id = bv.branch_id and se.customer_id = bv.customer_id
   and private.ist_date(se.performed_at) = bv.d;


with x as (
  select se.id, se.status, private.ist_date(se.performed_at) as d
    from public.service_entries se
   where se.org_id = '00000000-0000-0000-0000-000000000025' and se.performed_at >= now() - interval '4 days'
)
select x.d as day,
       count(*) filter (where x.status = 'pending')  as pending,
       count(*) filter (where x.status = 'approved') as approved,
       count(*) filter (where x.status = 'approved' and not exists (select 1 from public.invoice_items ii where ii.service_entry_id = x.id)) as unbilled,
       (select count(*) from public.payments p where p.business_date = x.d and p.status = 'pending') as upi_to_verify,
       (select string_agg(distinct dc.status::text, ',') from public.daily_closings dc where dc.business_date = x.d) as day_end,
       (select count(*) from public.customer_visits v where v.status = 'open' and private.ist_date(v.opened_at) = x.d) as open_visits
  from x
 group by x.d
 order by x.d;
