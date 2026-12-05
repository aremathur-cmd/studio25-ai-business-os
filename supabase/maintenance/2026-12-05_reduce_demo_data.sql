-- =====================================================================
-- One-off clean-up (5 Dec 2026): shrink the SYNTHETIC demo data to about
-- one month: ~900 services, 250 customers, 16 staff (4 per branch). Inventory demo data is wiped
-- here and rebuilt for the same month by the inventory seed afterwards.
-- The stock ledger's no-delete trigger is switched off only inside this
-- transaction and switched back on before it commits.
-- =====================================================================
do $clean$
declare
  v_org  uuid := '00000000-0000-0000-0000-000000000025';
  v_from timestamptz := timestamp '2026-11-06 00:00' at time zone 'Asia/Kolkata';
  v_full timestamptz := timestamp '2026-12-02 00:00' at time zone 'Asia/Kolkata';
  v_pool int;
begin
  -- ---------- 1. Which visits stay: all of the last 4 days, ~15% of the rest of the month ----------
  create temp table keep_visit on commit drop as
  select v.id, v.customer_id, v.status from public.customer_visits v
   where v.org_id = v_org and v.opened_at >= v_from
     and (v.opened_at >= v_full or v.status = 'open'
          or ('x' || substr(md5(v.id::text || 'keep'), 1, 8))::bit(32)::bigint / 4294967296.0 < 0.15);

  -- ---------- 2. Customer pool of 250 (customers with open visits first) ----------
  create temp table pool on commit drop as
  select customer_id, row_number() over (order by pri, h) - 1 as n
    from (select customer_id, min(case when status = 'open' then 0 else 1 end) as pri,
                 min(('x' || substr(md5(customer_id::text || 'pool'), 1, 8))::bit(32)::bigint) as h
            from keep_visit group by customer_id) x
   order by pri, h
   limit 250;
  select count(*) into v_pool from pool;

  create temp table remap on commit drop as
  select k.id as visit_id, k.customer_id as old_c,
         coalesce((select p.customer_id from pool p where p.customer_id = k.customer_id),
                  (select p.customer_id from pool p
                    where p.n = ('x' || substr(md5(k.id::text || 'map'), 1, 8))::bit(32)::bigint % v_pool)) as new_c
    from keep_visit k;

  -- ---------- 3. Remove the inventory demo data (rebuilt afterwards) ----------
  alter table public.stock_movements disable trigger stock_movements_immutable;
  delete from public.goods_receipt_lines;
  delete from public.supplier_invoices;
  delete from public.goods_receipts;
  delete from public.purchase_order_lines;
  delete from public.purchase_orders;
  delete from public.purchase_requisition_lines;
  delete from public.purchase_requisitions;
  delete from public.stock_transfer_lines;
  delete from public.stock_transfers;
  delete from public.stock_audit_lines;
  delete from public.stock_audits;
  delete from public.wastage_records;
  delete from public.retail_sales;
  delete from public.service_consumption_lines;
  delete from public.service_consumptions;
  delete from public.stock_movements;
  delete from public.stock_batches;
  delete from public.doc_counters;
  alter table public.stock_movements enable trigger stock_movements_immutable;
  update public.branch_stock s set quantity = 0, avg_cost = p.unit_cost, updated_at = now()
    from public.products p where p.id = s.product_id;

  -- ---------- 4. Remove services, bills and payments outside the kept visits ----------
  create temp table drop_entry on commit drop as
  select e.id from public.service_entries e
   where e.org_id = v_org and (e.visit_id is null or e.visit_id not in (select id from keep_visit));
  create temp table drop_invoice on commit drop as
  select distinct ii.invoice_id as id from public.invoice_items ii where ii.service_entry_id in (select id from drop_entry);
  delete from public.payments where invoice_id in (select id from drop_invoice);
  delete from public.invoice_items where invoice_id in (select id from drop_invoice);
  delete from public.invoices where id in (select id from drop_invoice);
  delete from public.invoices i where i.org_id = v_org and not exists (select 1 from public.invoice_items ii where ii.invoice_id = i.id)
     and not exists (select 1 from public.payments p where p.invoice_id = i.id);
  delete from public.service_entries where id in (select id from drop_entry);
  delete from public.customer_visits v where v.org_id = v_org and v.id not in (select id from keep_visit);

  -- ---------- 5. Move kept visits onto the 250-customer pool ----------
  update public.customer_visits v set customer_id = r.new_c from remap r where r.visit_id = v.id and r.new_c <> r.old_c;
  update public.service_entries e set customer_id = v.customer_id
    from public.customer_visits v where v.id = e.visit_id and e.customer_id <> v.customer_id;
  update public.invoices i set customer_id = x.customer_id
    from (select distinct on (ii.invoice_id) ii.invoice_id, e.customer_id
            from public.invoice_items ii join public.service_entries e on e.id = ii.service_entry_id) x
   where x.invoice_id = i.id and i.customer_id <> x.customer_id;
  delete from public.customer_memberships m where m.customer_id not in (select customer_id from pool);
  delete from public.customers c where c.org_id = v_org and c.id not in (select customer_id from pool);

  -- ---------- 6. Staff: 4 per branch (manager, senior stylist, beautician, makeup artist or nail
  --              technician) plus anyone with a login; their colleagues' services are reassigned ----------
  create temp table keep_emp on commit drop as
  select e.id, e.branch_id, d.service_categories as cats, d.code as des
    from public.employees e join public.designations d on d.id = e.designation_id
   where e.org_id = v_org and (
         exists (select 1 from public.profiles p where p.employee_id = e.id)
      or split_part(e.employee_code, '-', 3) in ('E01', 'E04', 'E09')
      or (split_part(e.employee_code, '-', 3) = 'E11' and d.code = 'MUA')
      or (split_part(e.employee_code, '-', 3) = 'E10' and d.code = 'NT'
          and not exists (select 1 from public.employees e2 join public.designations d2 on d2.id = e2.designation_id
                           where e2.branch_id = e.branch_id and d2.code = 'MUA' and split_part(e2.employee_code, '-', 3) = 'E11')));
  update public.service_entries se
     set performed_by = coalesce(
           (select k.id from keep_emp k join public.services sv on sv.id = se.service_id
              join public.service_categories sc on sc.id = sv.category_id
             where k.branch_id = se.branch_id and sc.code = any (k.cats)
             order by case k.des when 'SHS' then 0 when 'BEA' then 1 else 2 end limit 1),
           (select k.id from keep_emp k where k.branch_id = se.branch_id and k.des = 'SHS' limit 1))
   where se.org_id = v_org and se.performed_by not in (select id from keep_emp);
  delete from public.employees e where e.org_id = v_org and e.id not in (select id from keep_emp);

  -- ---------- 7. Day-ends: drop older ones, recompute the month's totals ----------
  delete from public.daily_closings where org_id = v_org and business_date < date '2026-11-06';
  update public.daily_closings d
     set services_count = (x->>'services_count')::int, gross_amount = (x->>'gross_amount')::numeric,
         discount_amount = (x->>'discount_amount')::numeric, net_sales = (x->>'net_sales')::numeric,
         invoiced_amount = (x->>'invoiced_amount')::numeric, cash_collected = (x->>'cash_collected')::numeric,
         upi_collected = (x->>'upi_collected')::numeric, card_collected = (x->>'card_collected')::numeric,
         pending_verification = (x->>'pending_verification')::numeric, outstanding = (x->>'outstanding')::numeric,
         exceptions_count = (x->>'exceptions_count')::int,
         cash_counted = (x->>'cash_collected')::numeric + coalesce(d.cash_variance, 0)
    from (select dc.id, private.compute_day_end(dc.branch_id, dc.business_date) as x from public.daily_closings dc
           where dc.org_id = v_org) c
   where c.id = d.id;

  delete from public.audit_logs where org_id = v_org and created_at < v_from;
end $clean$;

select (select count(*) from public.customers) as customers,
       (select count(*) from public.customer_visits) as visits,
       (select count(*) from public.employees) as staff,
       (select count(*) from public.service_entries) as services,
       (select count(*) from public.invoices) as invoices,
       (select count(*) from public.payments) as payments,
       (select count(*) from public.daily_closings) as day_ends,
       (select min(performed_at)::date from public.service_entries) as from_date,
       (select count(*) from public.service_entries e where e.customer_id <> (select v.customer_id from public.customer_visits v where v.id = e.visit_id)) as mismatched_customers;
