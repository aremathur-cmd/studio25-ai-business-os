set local statement_timeout = '5min';
select setseed({SEED});
create temp table perf on commit drop as
select e.id, e.branch_id, d.service_categories as cats, row_number() over (order by e.employee_code) as rn
  from public.employees e join public.designations d on d.id = e.designation_id
 where e.org_id = '00000000-0000-0000-0000-000000000025' and cardinality(d.service_categories) > 0;
create temp table cust on commit drop as
select id, row_number() over (order by customer_code) as rn from public.customers where org_id = '00000000-0000-0000-0000-000000000025';
create temp table svc on commit drop as
select sv.id, sv.base_price, sc.code as cat, row_number() over (partition by sc.code order by sv.code) as rn,
       count(*) over (partition by sc.code) as cnt
  from public.services sv join public.service_categories sc on sc.id = sv.category_id
 where sv.org_id = '00000000-0000-0000-0000-000000000025' and sv.active;
create temp table ext on commit drop as
select g, d, r_status, r_disc, r_time, r_svc,
       1 + floor(r_pick * (select count(*) from perf))::int as pick,
       1 + floor(r_cust * (select count(*) from cust))::int as cust_rn
  from (select g, date '{D_FROM}' + floor(random() * {DAYS})::int as d,
               random() as r_keep, random() as r_pick, random() as r_cust, random() as r_status,
               random() as r_disc, random() as r_time, random() as r_svc
          from generate_series(1, {N}) g) c
 where r_keep < (1.0 + case when extract(isodow from d) in (6, 7) then 0.45 else 0 end
                     + case when extract(month from d) in (12, 1, 2) then 0.25 when extract(month from d) in (10, 11) then 0.2 else 0 end) / 1.7;
create temp table ext_entries on commit drop as
select gen_random_uuid() as id, p.branch_id, cu.id as customer_id, s.id as service_id, p.id as performed_by,
       s.base_price as proposed_amount,
       case when e.r_status < 0.04 then null else round(s.base_price * case when e.r_disc < 0.15 then 0.90 else 1 end, 2) end as approved_amount,
       case when e.r_status < 0.04 then 'rejected' else 'approved' end as status,
       (e.d + time '10:00' + e.r_time * interval '10 hours') at time zone 'Asia/Kolkata' as performed_at, e.d
  from ext e
  join perf p on p.rn = e.pick
  join cust cu on cu.rn = e.cust_rn
  join lateral (select cat from unnest(p.cats) with ordinality u(cat, i)
                 order by i offset floor(e.r_svc * cardinality(p.cats))::int limit 1) pc on true
  join svc s on s.cat = pc.cat and s.rn = 1 + floor(((e.r_svc * 997) - floor(e.r_svc * 997)) * s.cnt)::int;
create temp table ext_visits on commit drop as
select gen_random_uuid() as id, branch_id, customer_id, d,
       min(performed_at) - interval '15 minutes' as opened_at, max(performed_at) + interval '40 minutes' as closed_at
  from ext_entries group by branch_id, customer_id, d;
insert into public.customer_visits (id, org_id, branch_id, customer_id, status, opened_at, closed_at)
select id, '00000000-0000-0000-0000-000000000025', branch_id, customer_id, 'open', opened_at, closed_at from ext_visits;
insert into public.service_entries (id, org_id, branch_id, visit_id, customer_id, service_id, performed_by,
                                    proposed_amount, approved_amount, status, reviewed_at, performed_at, created_at)
select e.id, '00000000-0000-0000-0000-000000000025', e.branch_id, v.id, e.customer_id, e.service_id, e.performed_by,
       e.proposed_amount, e.approved_amount, e.status::public.entry_status, e.performed_at + interval '30 minutes', e.performed_at, e.performed_at
  from ext_entries e join ext_visits v on v.branch_id = e.branch_id and v.customer_id = e.customer_id and v.d = e.d;
create temp table ext_inv on commit drop as
select gen_random_uuid() as invoice_id, v.id as visit_id, v.branch_id, v.customer_id, v.d, b.code,
       row_number() over (partition by v.branch_id, v.d order by v.opened_at, v.id) as seq,
       sum(e.proposed_amount) as gross, sum(e.approved_amount) as total, max(e.performed_at) as last_at,
       row_number() over (order by v.d, v.opened_at, v.id) as n, random() as r_method, random() as r_split
  from ext_visits v join public.branches b on b.id = v.branch_id
  join ext_entries e on e.branch_id = v.branch_id and e.customer_id = v.customer_id and e.d = v.d and e.status = 'approved'
 group by v.id, v.branch_id, v.customer_id, v.d, b.code, v.opened_at;
insert into public.invoices (id, org_id, branch_id, customer_id, invoice_no, business_date, gross_amount, discount_amount, total, paid_amount, status, created_at)
select invoice_id, '00000000-0000-0000-0000-000000000025', branch_id, customer_id,
       code || '-' || to_char(d, 'YYMMDD') || '-' || lpad(seq::text, 3, '0'), d, gross, gross - total, total, 0, 'unpaid', last_at + interval '10 minutes'
  from ext_inv;
insert into public.invoice_items (invoice_id, service_entry_id, description, gross_amount, amount)
select i.invoice_id, e.id, s.name, e.proposed_amount, e.approved_amount
  from ext_inv i
  join ext_entries e on e.branch_id = i.branch_id and e.customer_id = i.customer_id and e.d = i.d and e.status = 'approved'
  join public.services s on s.id = e.service_id;
insert into public.payments (org_id, branch_id, invoice_id, method, amount, reference, status, business_date, received_at, verified_at)
select '00000000-0000-0000-0000-000000000025', i.branch_id, i.invoice_id, x.method, x.amount,
       case x.method when 'upi' then lpad((500000000000 + {K} * 1000000 + i.n * 2 + x.part)::text, 12, '0')
                     when 'card' then 'RRN4' || lpad(({K} * 1000000 + i.n * 2 + x.part)::text, 8, '0') end,
       'verified', i.d, i.last_at + interval '15 minutes', i.last_at + interval '6 hours'
  from ext_inv i
 cross join lateral (select * from (values
     (1, case when i.r_split < 0.08 then 'cash' when i.r_method < 0.35 then 'cash' when i.r_method < 0.85 then 'upi' else 'card' end::public.payment_method,
         case when i.r_split < 0.08 then round(i.total / 2, -1) else i.total end),
     (2, 'upi'::public.payment_method, case when i.r_split < 0.08 then i.total - round(i.total / 2, -1) else 0 end)) as v(part, method, amount)) x
 where x.amount > 0;
update public.invoices i set paid_amount = i.total, status = 'paid' where i.id in (select invoice_id from ext_inv);
update public.customer_visits v set status = 'closed', closed_at = x.closed_at from ext_visits x where x.id = v.id;
select '{D_FROM}' as chunk_from, (select count(*) from ext_entries) as entries_added, (select count(*) from ext_inv) as invoices_added;
