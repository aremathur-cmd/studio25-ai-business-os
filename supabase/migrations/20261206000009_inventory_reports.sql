-- =====================================================================
-- Milestone 3 reports: stock status, ledger reconciliation, expiry,
-- consumption variance, service profitability, procurement spend and
-- the deterministic procurement recommendation engine.
-- All are security invoker: each respects the caller's row-level security.
-- =====================================================================

drop function if exists public.stock_status(uuid);
drop function if exists public.reorder_suggestions();

-- Stock on hand for one branch, with levels, value and expiry
create or replace function public.stock_status(p_branch uuid)
returns table (product_id uuid, sku text, name text, brand text, category text, unit text, purchase_unit text,
               pack_size numeric, quantity numeric, min_level numeric, max_level numeric, avg_cost numeric,
               stock_value numeric, low boolean, excess boolean, nearest_expiry date, expiring_qty numeric,
               used_30d numeric, cover_days numeric, retail boolean)
language sql stable security invoker set search_path = public as $$
  with cfg as (select expiry_alert_days from public.inventory_settings where org_id = private.current_org_id()),
  use30 as (
    select m.product_id, -sum(m.quantity) as used
      from public.stock_movements m
     where m.branch_id = p_branch and m.movement_type in ('consumption', 'retail_sale')
       and m.business_date > private.ist_date(now()) - 30
     group by m.product_id
  )
  select p.id, p.sku, p.name, p.brand, p.category, p.unit, p.purchase_unit, p.pack_size, s.quantity, s.min_level, s.max_level,
         s.avg_cost, round(s.quantity * s.avg_cost, 2),
         s.quantity < s.min_level,
         s.max_level > 0 and s.quantity > s.max_level,
         (select min(b.expiry_date) from public.stock_batches b
           where b.branch_id = p_branch and b.product_id = p.id and b.qty_remaining > 0),
         (select coalesce(sum(b.qty_remaining), 0) from public.stock_batches b, cfg
           where b.branch_id = p_branch and b.product_id = p.id and b.qty_remaining > 0
             and b.expiry_date <= private.ist_date(now()) + cfg.expiry_alert_days),
         coalesce(u.used, 0),
         case when coalesce(u.used, 0) > 0 then round(s.quantity / (u.used / 30), 0) end,
         p.retail_price is not null
    from public.branch_stock s
    join public.products p on p.id = s.product_id
    left join use30 u on u.product_id = p.id
   where s.branch_id = p_branch and p.active
   order by (s.quantity < s.min_level) desc, p.category, p.name
$$;

-- Opening + in − out = closing, per product, for a branch and period
create or replace function public.stock_ledger_summary(p_branch uuid, p_from date, p_to date)
returns table (product_id uuid, sku text, name text, unit text, opening numeric, receipts numeric, transfers_in numeric,
               consumption numeric, retail_sales numeric, wastage numeric, transfers_out numeric, adjustments numeric,
               closing numeric, on_hand numeric, closing_value numeric, reconciles boolean)
language sql stable security invoker set search_path = public as $$
  with m as (
    select m.product_id,
           sum(m.quantity) filter (where m.business_date < p_from) as before,
           sum(m.quantity) filter (where m.business_date between p_from and p_to and m.movement_type in ('opening', 'receipt')) as rec,
           sum(m.quantity) filter (where m.business_date between p_from and p_to and m.movement_type = 'transfer_in') as tin,
           -sum(m.quantity) filter (where m.business_date between p_from and p_to and m.movement_type = 'consumption') as cons,
           -sum(m.quantity) filter (where m.business_date between p_from and p_to and m.movement_type = 'retail_sale') as sale,
           -sum(m.quantity) filter (where m.business_date between p_from and p_to and m.movement_type = 'wastage') as waste,
           -sum(m.quantity) filter (where m.business_date between p_from and p_to and m.movement_type = 'transfer_out') as tout,
           sum(m.quantity) filter (where m.business_date between p_from and p_to and m.movement_type = 'audit_adjustment') as adj,
           sum(m.quantity) filter (where m.business_date <= p_to) as closing,
           sum(m.quantity) as total
      from public.stock_movements m
     where m.branch_id = p_branch
     group by m.product_id
  )
  select p.id, p.sku, p.name, p.unit,
         coalesce(m.before, 0), coalesce(m.rec, 0), coalesce(m.tin, 0), coalesce(m.cons, 0), coalesce(m.sale, 0),
         coalesce(m.waste, 0), coalesce(m.tout, 0), coalesce(m.adj, 0), coalesce(m.closing, 0), s.quantity,
         round(coalesce(m.closing, 0) * s.avg_cost, 2),
         coalesce(m.before, 0) + coalesce(m.rec, 0) + coalesce(m.tin, 0) - coalesce(m.cons, 0) - coalesce(m.sale, 0)
           - coalesce(m.waste, 0) - coalesce(m.tout, 0) + coalesce(m.adj, 0) = coalesce(m.closing, 0)
         and coalesce(m.total, 0) = s.quantity
    from public.branch_stock s
    join public.products p on p.id = s.product_id
    left join m on m.product_id = s.product_id
   where s.branch_id = p_branch
   order by p.category, p.name
$$;

create or replace function public.stock_movement_history(p_branch uuid, p_product uuid default null, p_limit int default 100)
returns table (seq bigint, business_date date, created_at timestamptz, sku text, product text, unit text,
               movement_type public.movement_type, quantity numeric, unit_cost numeric, value numeric,
               balance_after numeric, batch_no text, ref_type text, note text)
language sql stable security invoker set search_path = public as $$
  select m.seq, m.business_date, m.created_at, p.sku, p.name, p.unit, m.movement_type, m.quantity, m.unit_cost, m.value,
         m.balance_after, b.batch_no, m.ref_type, m.note
    from public.stock_movements m
    join public.products p on p.id = m.product_id
    left join public.stock_batches b on b.id = m.batch_id
   where m.branch_id = p_branch and (p_product is null or m.product_id = p_product)
   order by m.seq desc
   limit greatest(1, least(coalesce(p_limit, 100), 1000))
$$;

create or replace function public.expiring_batches(p_branch uuid default null, p_days int default null)
returns table (batch_id uuid, branch_code text, sku text, product text, unit text, batch_no text, expiry_date date,
               days_left int, qty_remaining numeric, value numeric, used_30d numeric, will_use_in_time boolean)
language sql stable security invoker set search_path = public as $$
  with cfg as (select expiry_alert_days from public.inventory_settings where org_id = private.current_org_id())
  select b.id, br.code, p.sku, p.name, p.unit, b.batch_no, b.expiry_date, (b.expiry_date - private.ist_date(now()))::int,
         b.qty_remaining, round(b.qty_remaining * b.unit_cost, 2), coalesce(u.used, 0),
         coalesce(u.used, 0) / 30 * greatest(b.expiry_date - private.ist_date(now()), 0) >= b.qty_remaining
    from public.stock_batches b
    join public.products p on p.id = b.product_id
    join public.branches br on br.id = b.branch_id
    cross join cfg
    left join lateral (
      select -sum(m.quantity) as used from public.stock_movements m
       where m.branch_id = b.branch_id and m.product_id = b.product_id
         and m.movement_type in ('consumption', 'retail_sale') and m.business_date > private.ist_date(now()) - 30
    ) u on true
   where b.qty_remaining > 0 and b.expiry_date is not null
     and b.expiry_date <= private.ist_date(now()) + coalesce(p_days, cfg.expiry_alert_days)
     and (p_branch is null or b.branch_id = p_branch)
   order by b.expiry_date, br.code
$$;

-- Owner / manager inventory headline figures (p_branch null = every branch the caller can see)
create or replace function public.inventory_overview(p_branch uuid default null)
returns jsonb
language sql stable security invoker set search_path = public as $$
  with cfg as (select * from public.inventory_settings where org_id = private.current_org_id()),
  today as (select private.ist_date(now()) as t),
  br as (select b.id, b.code, b.name from public.branches b
          where b.org_id = private.current_org_id() and private.has_branch_access(b.id) and (p_branch is null or b.id = p_branch)),
  st as (select s.* from public.branch_stock s join br on br.id = s.branch_id),
  mv as (select m.* from public.stock_movements m join br on br.id = m.branch_id, today where m.business_date > today.t - 190),
  rev as (
    select coalesce(sum(se.approved_amount), 0) as gross
      from public.service_entries se join br on br.id = se.branch_id, today
     where se.status = 'approved' and se.performed_at >= ((today.t - 29)::timestamp at time zone 'Asia/Kolkata')
  ),
  cons30 as (select coalesce(-sum(value), 0) as v from mv, today where movement_type = 'consumption' and business_date > today.t - 30)
  select jsonb_build_object(
    'valuation', (select coalesce(sum(round(quantity * avg_cost, 2)), 0) from st),
    'skus_stocked', (select count(*) from st where quantity > 0),
    'by_branch', (select coalesce(jsonb_agg(jsonb_build_object('id', br.id, 'code', br.code, 'name', br.name,
                     'value', (select coalesce(sum(round(s.quantity * s.avg_cost, 2)), 0) from st s where s.branch_id = br.id),
                     'low', (select count(*) from st s where s.branch_id = br.id and s.quantity < s.min_level))
                     order by br.code), '[]'::jsonb) from br),
    'consumption_30d', (select v from cons30),
    'service_revenue_30d_net', (select round(gross / case when cfg.prices_include_gst then 1 + cfg.gst_rate_pct / 100 else 1 end, 2) from rev, cfg),
    'material_pct', (select case when rev.gross > 0
                       then round(cons30.v / (rev.gross / case when cfg.prices_include_gst then 1 + cfg.gst_rate_pct / 100 else 1 end) * 100, 1) end
                       from rev, cons30, cfg),
    'monthly_consumption', (select coalesce(jsonb_agg(jsonb_build_object('month', mth, 'value', v) order by mth), '[]'::jsonb)
                              from (select to_char(business_date, 'YYYY-MM') as mth, -sum(value) as v from mv
                                     where movement_type = 'consumption' group by 1) x),
    'low_stock', (select count(*) from st where quantity < min_level),
    'out_of_stock', (select count(*) from st where quantity <= 0 and min_level > 0),
    'excess_value', (select coalesce(sum(round((quantity - max_level) * avg_cost, 2)), 0) from st where max_level > 0 and quantity > max_level),
    'expiring_value', (select coalesce(sum(round(b.qty_remaining * b.unit_cost, 2)), 0)
                         from public.stock_batches b join br on br.id = b.branch_id, cfg, today
                        where b.qty_remaining > 0 and b.expiry_date <= today.t + cfg.expiry_alert_days),
    'expired_value', (select coalesce(sum(round(b.qty_remaining * b.unit_cost, 2)), 0)
                        from public.stock_batches b join br on br.id = b.branch_id, today
                       where b.qty_remaining > 0 and b.expiry_date < today.t),
    'wastage_30d', (select coalesce(-sum(value), 0) from mv, today where movement_type = 'wastage' and business_date > today.t - 30),
    'pending_requisitions', (select count(*) from public.purchase_requisitions r join br on br.id = r.branch_id where r.status = 'submitted'),
    'approved_requisitions', (select count(*) from public.purchase_requisitions r join br on br.id = r.branch_id where r.status = 'approved'),
    'pending_transfers', (select count(*) from public.stock_transfers t
                            where t.status in ('requested', 'approved', 'in_transit')
                              and (t.from_branch in (select id from br) or t.to_branch in (select id from br))),
    'open_pos', (select count(*) from public.purchase_orders o join br on br.id = o.branch_id where o.status in ('issued', 'partially_received')),
    'open_po_value', (select coalesce(sum(round((l.packs - l.received_packs) * l.price_per_pack, 2)), 0)
                        from public.purchase_orders o join br on br.id = o.branch_id
                        join public.purchase_order_lines l on l.po_id = o.id
                       where o.status in ('issued', 'partially_received')),
    'pending_audits', (select count(*) from public.stock_audits a join br on br.id = a.branch_id where a.status = 'submitted'),
    'variance_pending', (select count(*) from public.service_consumptions c join br on br.id = c.branch_id where c.review_status = 'pending'),
    'variance_30d_value', (select coalesce(sum(c.variance_cost), 0) from public.service_consumptions c join br on br.id = c.branch_id, today
                            where c.business_date > today.t - 30),
    'settings', (select to_jsonb(cfg) - 'org_id' from cfg)
  )
$$;

-- Material use: standard vs actual, grouped by service, employee, product or branch
create or replace function public.consumption_report(p_from date, p_to date, p_group text default 'service', p_branch uuid default null)
returns table (key text, label text, services bigint, standard_cost numeric, actual_cost numeric, variance_cost numeric,
               variance_pct numeric, flagged bigint)
language sql stable security invoker set search_path = public as $$
  with c as (
    select c.*, s.code as s_code, s.name as s_name, e.employee_code, e.first_name || ' ' || e.last_name as e_name,
           b.code as b_code, b.name as b_name
      from public.service_consumptions c
      join public.services s on s.id = c.service_id
      join public.employees e on e.id = c.performed_by
      join public.branches b on b.id = c.branch_id
     where c.business_date between p_from and p_to and (p_branch is null or c.branch_id = p_branch)
  )
  select k, lbl, count(*), sum(standard_cost), sum(actual_cost), sum(actual_cost) - sum(standard_cost),
         case when sum(standard_cost) > 0 then round((sum(actual_cost) - sum(standard_cost)) / sum(standard_cost) * 100, 1) end,
         count(*) filter (where flagged)
    from (select case p_group when 'employee' then employee_code when 'branch' then b_code else s_code end as k,
                 case p_group when 'employee' then e_name when 'branch' then b_name else s_name end as lbl,
                 standard_cost, actual_cost, flagged
            from c) x
   group by k, lbl
   order by sum(actual_cost) desc
$$;

-- Service-level direct contribution:
--   net revenue (excl. GST) − actual material cost − allocated direct labour − other direct costs.
-- Direct labour = the performer's fixed monthly salary shared across their services that month in
-- proportion to net revenue. Incentives are excluded here (paid from revenue in payroll) so labour is
-- never counted twice; they are deducted in the business profit bridge instead.
create or replace function public.service_profitability(p_from date, p_to date, p_group text default 'service', p_branch uuid default null)
returns table (key text, label text, services bigint, gross_revenue numeric, net_revenue numeric, material_cost numeric,
               labour_cost numeric, other_cost numeric, contribution numeric, contribution_pct numeric, material_pct numeric)
language sql stable security invoker set search_path = public as $$
  with cfg as (
    select case when prices_include_gst then 1 + gst_rate_pct / 100 else 1 end as div
      from public.inventory_settings where org_id = private.current_org_id()
  ),
  e as (   -- every approved service in the months touched by the range (needed for the salary share)
    select se.id, se.branch_id, se.customer_id, se.service_id, se.performed_by, se.approved_amount,
           private.ist_date(se.performed_at) as d,
           round(se.approved_amount / cfg.div, 2) as net
      from public.service_entries se, cfg
     where se.status = 'approved'
       and se.performed_at >= (date_trunc('month', p_from)::timestamp at time zone 'Asia/Kolkata')
       and se.performed_at <  ((date_trunc('month', p_to) + interval '1 month')::timestamp at time zone 'Asia/Kolkata')
  ),
  em as (
    select performed_by, date_trunc('month', d)::date as m, sum(net) as month_net
      from e group by 1, 2
  ),
  sal as (
    select em.performed_by, em.m, em.month_net,
           coalesce((select ss.monthly_fixed from public.salary_structures ss
                      where ss.designation_id = emp.designation_id and ss.effective_from <= (em.m + interval '1 month - 1 day')::date
                      order by ss.effective_from desc limit 1), 0) as fixed
      from em join public.employees emp on emp.id = em.performed_by
  ),
  r as (
    select e.*, coalesce(c.actual_cost, 0) as material,
           case when sal.month_net > 0 then round(sal.fixed * e.net / sal.month_net, 2) else 0 end as labour
      from e
      left join public.service_consumptions c on c.service_entry_id = e.id
      join sal on sal.performed_by = e.performed_by and sal.m = date_trunc('month', e.d)::date
     where e.d between p_from and p_to and (p_branch is null or e.branch_id = p_branch)
  ),
  g as (
    select case p_group
             when 'branch' then b.code when 'employee' then emp.employee_code when 'category' then sc.code
             when 'customer' then cu.customer_code when 'month' then to_char(r.d, 'YYYY-MM') else s.code end as key,
           case p_group
             when 'branch' then b.name when 'employee' then emp.first_name || ' ' || emp.last_name
             when 'category' then sc.name when 'customer' then cu.full_name when 'month' then to_char(r.d, 'Mon YYYY')
             else s.name end as label,
           r.approved_amount, r.net, r.material, r.labour
      from r
      join public.services s on s.id = r.service_id
      join public.service_categories sc on sc.id = s.category_id
      join public.branches b on b.id = r.branch_id
      join public.employees emp on emp.id = r.performed_by
      join public.customers cu on cu.id = r.customer_id
  )
  select key, label, count(*), sum(approved_amount), sum(net), sum(material), sum(labour), 0::numeric,
         sum(net) - sum(material) - sum(labour),
         case when sum(net) > 0 then round((sum(net) - sum(material) - sum(labour)) / sum(net) * 100, 1) end,
         case when sum(net) > 0 then round(sum(material) / sum(net) * 100, 1) end
    from g
   group by key, label
   order by case when p_group = 'month' then null end, sum(net) - sum(material) - sum(labour) desc, key
$$;

-- From direct contribution to an operating result. Items not yet recorded in the OS are listed as such.
create or replace function public.profit_bridge(p_from date, p_to date, p_branch uuid default null)
returns jsonb
language sql stable security invoker set search_path = public as $$
  with t as (
    select sum(net_revenue) as net, sum(material_cost) as material, sum(labour_cost) as labour, sum(contribution) as contribution
      from public.service_profitability(p_from, p_to, 'branch', p_branch)
  ),
  months as (select count(*) as n from generate_series(date_trunc('month', p_from), date_trunc('month', p_to), interval '1 month')),
  payroll as (
    select coalesce(sum(f.monthly_fixed), 0) as fixed from public.fixed_payroll_by_branch(p_to) f
     where p_branch is null or f.branch_code = (select code from public.branches where id = p_branch)
  ),
  waste as (
    select coalesce(-sum(m.value), 0) as v from public.stock_movements m
     where m.movement_type = 'wastage' and m.business_date between p_from and p_to and (p_branch is null or m.branch_id = p_branch)
  ),
  adj as (
    select coalesce(sum(m.value), 0) as v from public.stock_movements m
     where m.movement_type = 'audit_adjustment' and m.business_date between p_from and p_to and (p_branch is null or m.branch_id = p_branch)
  ),
  retail as (
    select coalesce(sum(round(r.amount / (select case when prices_include_gst then 1 + gst_rate_pct / 100 else 1 end
                                          from public.inventory_settings where org_id = private.current_org_id()), 2)), 0) as net,
           coalesce(sum(r.cost), 0) as cost
      from public.retail_sales r where r.business_date between p_from and p_to and (p_branch is null or r.branch_id = p_branch)
  )
  select jsonb_build_object(
    'service_net_revenue', coalesce(t.net, 0),
    'material_cost', coalesce(t.material, 0),
    'allocated_labour', coalesce(t.labour, 0),
    'direct_contribution', coalesce(t.contribution, 0),
    'retail_margin', retail.net - retail.cost,
    'unallocated_staff_cost', greatest(round(payroll.fixed * months.n, 2) - coalesce(t.labour, 0), 0),
    'wastage', waste.v,
    'stock_count_adjustments', adj.v,
    'operating_result_before_overheads',
       coalesce(t.contribution, 0) + (retail.net - retail.cost) - greatest(round(payroll.fixed * months.n, 2) - coalesce(t.labour, 0), 0)
       - waste.v + adj.v,
    'not_yet_recorded', jsonb_build_array('Incentives (Milestone 4)', 'Rent and utilities (Milestone 5)',
                                          'Marketing spend (Milestone 6)', 'Taxes and depreciation (Milestone 5)')
  )
  from t, months, payroll, waste, adj, retail
$$;

create or replace function public.procurement_spend(p_from date, p_to date)
returns table (month text, supplier text, ordered numeric, received numeric, invoiced numeric, paid numeric, outstanding numeric)
language sql stable security invoker set search_path = public as $$
  with o as (
    select to_char(o.order_date, 'YYYY-MM') as mth, s.name as sup, o.id, o.total
      from public.purchase_orders o join public.suppliers s on s.id = o.supplier_id
     where o.order_date between p_from and p_to and o.status <> 'cancelled'
  )
  select o.mth, o.sup, sum(o.total),
         sum((select coalesce(sum(g.value), 0) from public.goods_receipts g where g.po_id = o.id)),
         sum((select coalesce(sum(i.amount), 0) from public.supplier_invoices i where i.po_id = o.id)),
         sum((select coalesce(sum(i.amount), 0) from public.supplier_invoices i where i.po_id = o.id and i.status = 'paid')),
         sum((select coalesce(sum(i.amount), 0) from public.supplier_invoices i where i.po_id = o.id and i.status <> 'paid'))
    from o group by o.mth, o.sup
   order by o.mth desc, sum(o.total) desc
$$;

create or replace function public.supplier_price_comparison(p_product uuid default null)
returns table (product_id uuid, sku text, product text, purchase_unit text, pack_size numeric, unit text,
               supplier_id uuid, supplier text, price_per_pack numeric, unit_price numeric, lead_time_days int,
               payment_terms_days int, rating numeric, cheapest boolean, premium_pct numeric)
language sql stable security invoker set search_path = public as $$
  select p.id, p.sku, p.name, p.purchase_unit, p.pack_size, p.unit, s.id, s.name, sp.price_per_pack,
         round(sp.price_per_pack / p.pack_size, 4), sp.lead_time_days, s.payment_terms_days, s.rating,
         sp.price_per_pack = min(sp.price_per_pack) over (partition by p.id),
         round((sp.price_per_pack / min(sp.price_per_pack) over (partition by p.id) - 1) * 100, 1)
    from public.supplier_prices sp
    join public.products p on p.id = sp.product_id
    join public.suppliers s on s.id = sp.supplier_id
   where p_product is null or p.id = p_product
   order by p.category, p.name, sp.price_per_pack
$$;

-- Deterministic recommendations. Nothing is executed here: the screen turns an accepted
-- recommendation into a transfer request or requisition, which still needs owner approval.
create or replace function public.procurement_recommendations(p_branch uuid default null)
returns table (kind text, priority int, branch_id uuid, branch_code text, product_id uuid, sku text, product text,
               unit text, quantity numeric, packs numeric, from_branch uuid, from_code text, supplier_id uuid,
               supplier text, est_value numeric, title text, detail text, action text)
language sql stable security invoker set search_path = public as $$
  with cfg as (select * from public.inventory_settings where org_id = private.current_org_id()),
  today as (select private.ist_date(now()) as t),
  br as (select b.id, b.code from public.branches b where b.org_id = private.current_org_id() and private.has_branch_access(b.id)),
  usage as (
    select m.branch_id, m.product_id, -sum(m.quantity) / 30.0 as daily
      from public.stock_movements m, today
     where m.movement_type in ('consumption', 'retail_sale') and m.business_date > today.t - 30
     group by 1, 2
  ),
  onorder as (
    select o.branch_id, l.product_id, sum((l.packs - l.received_packs) * p.pack_size) as qty
      from public.purchase_orders o join public.purchase_order_lines l on l.po_id = o.id join public.products p on p.id = l.product_id
     where o.status in ('issued', 'partially_received') group by 1, 2
  ),
  intransit as (
    select t.to_branch as branch_id, l.product_id, sum(l.quantity) as qty
      from public.stock_transfers t join public.stock_transfer_lines l on l.transfer_id = t.id
     where t.status in ('requested', 'approved', 'in_transit') group by 1, 2
  ),
  s as (
    select st.branch_id, br.code, st.product_id, st.quantity, st.min_level, st.max_level, st.avg_cost,
           coalesce(u.daily, 0) as daily, coalesce(oo.qty, 0) as on_order, coalesce(it.qty, 0) as in_transit,
           p.sku, p.name, p.unit, p.pack_size
      from public.branch_stock st join br on br.id = st.branch_id join public.products p on p.id = st.product_id and p.active
      left join usage u on u.branch_id = st.branch_id and u.product_id = st.product_id
      left join onorder oo on oo.branch_id = st.branch_id and oo.product_id = st.product_id
      left join intransit it on it.branch_id = st.branch_id and it.product_id = st.product_id
  ),
  surplus as (   -- stock a branch can spare: above its max level and above 45 days of its own use
    select branch_id, code, product_id,
           floor((quantity - greatest(max_level, daily * 45)) / pack_size) * pack_size as spare
      from s where quantity - greatest(max_level, daily * 45) >= pack_size
  ),
  need as (
    select s.*, greatest(s.max_level - s.quantity - s.on_order - s.in_transit, 0) as gap,
           d.sp_branch, d.sp_code, d.spare
      from s
      left join lateral (select su.branch_id as sp_branch, su.code as sp_code, su.spare
                           from surplus su where su.product_id = s.product_id and su.branch_id <> s.branch_id
                          order by su.spare desc limit 1) d on true
     where s.quantity + s.on_order + s.in_transit < s.min_level
  ),
  cheapest as (
    select distinct on (sp.product_id) sp.product_id, sp.supplier_id, sup.name as supplier, sp.price_per_pack
      from public.supplier_prices sp join public.suppliers sup on sup.id = sp.supplier_id and sup.active
     order by sp.product_id, sp.price_per_pack, sp.lead_time_days
  ),
  rec as (
    -- 1. Transfer before buying
    select 'transfer'::text as kind, 1 as priority, n.branch_id, n.code, n.product_id, n.sku, n.name, n.unit,
           least(n.gap, n.spare) as quantity, null::numeric as packs,
           n.sp_branch as from_branch, n.sp_code as from_code, null::uuid as supplier_id, null::text as supplier,
           round(least(n.gap, n.spare) * n.avg_cost, 2) as est_value,
           'Transfer ' || n.name || ' from ' || n.sp_code || ' to ' || n.code as title,
           n.code || ' holds ' || round(n.quantity) || ' ' || n.unit || ' (minimum ' || round(n.min_level) || '); '
             || n.sp_code || ' can spare ' || round(n.spare) || ' ' || n.unit || ' without dropping below its own levels.' as detail,
           'transfer' as action
      from need n where n.spare is not null and n.gap > 0
    union all
    -- 2. Reorder whatever a transfer cannot cover
    select 'reorder', case when n.quantity <= 0 then 1 else 2 end, n.branch_id, n.code, n.product_id, n.sku, n.name, n.unit,
           ceil((n.gap - coalesce(n.spare, 0)) / n.pack_size) * n.pack_size,
           ceil((n.gap - coalesce(n.spare, 0)) / n.pack_size),
           null, null, c.supplier_id, c.supplier,
           round(ceil((n.gap - coalesce(n.spare, 0)) / n.pack_size) * coalesce(c.price_per_pack, n.avg_cost * n.pack_size), 2),
           'Reorder ' || n.name || ' for ' || n.code,
           'Stock ' || round(n.quantity) || ' ' || n.unit || ' is below the minimum ' || round(n.min_level)
             || case when n.daily > 0 then ' (about ' || greatest(round(n.quantity / n.daily), 0) || ' days of use left)' else '' end
             || '. Order up to the maximum ' || round(n.max_level) || ' ' || n.unit
             || coalesce(' from ' || c.supplier || ' at ₹' || c.price_per_pack || ' per pack', '') || '.',
           'requisition'
      from need n left join cheapest c on c.product_id = n.product_id
     where n.gap - coalesce(n.spare, 0) > 0
    union all
    -- 3. Expiry risk: stock that will not be used up before it expires
    select 'expiry', case when b.expiry_date < today.t + 30 then 1 else 2 end, b.branch_id, br.code, b.product_id, p.sku, p.name, p.unit,
           round(b.qty_remaining - coalesce(u.daily, 0) * greatest(b.expiry_date - today.t, 0)), null,
           null, null, null, null,
           round((b.qty_remaining - coalesce(u.daily, 0) * greatest(b.expiry_date - today.t, 0)) * b.unit_cost, 2),
           p.name || ' batch ' || b.batch_no || ' at ' || br.code || ' expires ' || to_char(b.expiry_date, 'DD Mon'),
           'About ' || round(b.qty_remaining - coalesce(u.daily, 0) * greatest(b.expiry_date - today.t, 0)) || ' ' || p.unit
             || ' will not be used in time at the current rate. Use this batch first, move it to a busier branch, or offer it in a service promotion.',
           'review'
      from public.stock_batches b join br on br.id = b.branch_id join public.products p on p.id = b.product_id
      cross join cfg cross join today
      left join usage u on u.branch_id = b.branch_id and u.product_id = b.product_id
     where b.qty_remaining > 0 and b.expiry_date is not null and b.expiry_date <= today.t + cfg.expiry_alert_days
       and b.qty_remaining - coalesce(u.daily, 0) * greatest(b.expiry_date - today.t, 0) > 0
       and (b.qty_remaining - coalesce(u.daily, 0) * greatest(b.expiry_date - today.t, 0)) * b.unit_cost >= 100
    union all
    -- 4. Excess stock: more than the cover target and above the maximum level
    select 'excess', 3, s.branch_id, s.code, s.product_id, s.sku, s.name, s.unit,
           round(s.quantity - greatest(s.max_level, s.daily * cfg.excess_cover_days)), null, null, null, null, null,
           round((s.quantity - greatest(s.max_level, s.daily * cfg.excess_cover_days)) * s.avg_cost, 2),
           'Excess ' || s.name || ' at ' || s.code,
           round(s.quantity) || ' ' || s.unit || ' on hand is ' ||
             case when s.daily > 0 then round(s.quantity / s.daily) || ' days of use' else 'not being used' end
             || '. Pause orders and offer the surplus to other branches.',
           'review'
      from s, cfg
     where s.max_level > 0 and s.quantity > greatest(s.max_level, s.daily * cfg.excess_cover_days)
       and (s.quantity - greatest(s.max_level, s.daily * cfg.excess_cover_days)) * s.avg_cost >= 500
    union all
    -- 5. Unusual consumption by employee (30 days, at least 5 services)
    select 'consumption', 2, c.branch_id, br.code, null, e.employee_code, e.first_name || ' ' || e.last_name, null,
           null, null, null, null, null, null, sum(c.variance_cost),
           'Review material use by ' || e.first_name || ' ' || e.last_name || ' (' || br.code || ')',
           count(*) || ' services in 30 days used ' || round((sum(c.actual_cost) - sum(c.standard_cost)) / nullif(sum(c.standard_cost), 0) * 100)
             || '% more material than standard (₹' || round(sum(c.variance_cost)) || '). Check technique, mixing and portioning.',
           'review'
      from public.service_consumptions c join br on br.id = c.branch_id join public.employees e on e.id = c.performed_by, today, cfg
     where c.business_date > today.t - 30
     group by c.branch_id, br.code, e.employee_code, e.first_name, e.last_name, cfg.variance_threshold_pct
    having count(*) >= 5 and sum(c.standard_cost) > 0
       and (sum(c.actual_cost) - sum(c.standard_cost)) / sum(c.standard_cost) * 100 > cfg.variance_threshold_pct / 2
    union all
    -- 6. Weak service contribution (90 days)
    select 'contribution', 3, null, null, null, sp.key, sp.label, null, null, null, null, null, null, null, sp.contribution,
           'Improve contribution of ' || sp.label,
           sp.services || ' services in 90 days returned ' || sp.contribution_pct || '% contribution with materials at '
             || sp.material_pct || '% of net revenue. Review the price, the bill of materials or the time taken.',
           'review'
      from public.service_profitability((select t from today) - 90, (select t from today), 'service', null) sp
     where sp.services >= 10 and (sp.contribution_pct < 35 or sp.material_pct > 25)
  )
  select rec.* from rec where p_branch is null or rec.branch_id = p_branch or rec.branch_id is null
   order by priority, est_value desc nulls last
$$;

-- Standard material cost per service and variant (replaces the earlier version)
drop function if exists public.bom_costs();
create or replace function public.bom_costs()
returns table (service_id uuid, service_code text, service_name text, category text, variant text, price numeric,
               material_cost numeric, material_pct numeric, lines bigint)
language sql stable security invoker set search_path = public as $$
  select s.id, s.code, s.name, sc.name, bm.variant, s.base_price,
         round(sum(bm.quantity * p.unit_cost), 2),
         case when s.base_price > 0 then round(sum(bm.quantity * p.unit_cost) / (s.base_price /
           coalesce((select case when prices_include_gst then 1 + gst_rate_pct / 100 else 1 end
                       from public.inventory_settings where org_id = private.current_org_id()), 1.18)) * 100, 1) end,
         count(*)
    from public.service_bom bm
    join public.services s on s.id = bm.service_id
    join public.service_categories sc on sc.id = s.category_id
    join public.products p on p.id = bm.product_id
   group by s.id, s.code, s.name, sc.name, bm.variant, s.base_price
   order by sc.name, s.name, bm.variant
$$;

revoke all on function public.stock_status(uuid), public.stock_ledger_summary(uuid, date, date),
  public.stock_movement_history(uuid, uuid, int), public.expiring_batches(uuid, int), public.inventory_overview(uuid),
  public.consumption_report(date, date, text, uuid), public.service_profitability(date, date, text, uuid),
  public.profit_bridge(date, date, uuid), public.procurement_spend(date, date), public.supplier_price_comparison(uuid),
  public.procurement_recommendations(uuid), public.bom_costs() from public, anon;
grant execute on function public.stock_status(uuid), public.stock_ledger_summary(uuid, date, date),
  public.stock_movement_history(uuid, uuid, int), public.expiring_batches(uuid, int), public.inventory_overview(uuid),
  public.consumption_report(date, date, text, uuid), public.service_profitability(date, date, text, uuid),
  public.profit_bridge(date, date, uuid), public.procurement_spend(date, date), public.supplier_price_comparison(uuid),
  public.procurement_recommendations(uuid), public.bom_costs() to authenticated;
