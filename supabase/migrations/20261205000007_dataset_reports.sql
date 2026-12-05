-- =====================================================================
-- Read-only reports over the section 5 dataset (security invoker: each
-- respects the caller's row-level security).
-- =====================================================================

-- Customers ranked by lifetime value (recognised invoice value)
create or replace function public.top_customers(p_limit int default 15)
returns table (customer_id uuid, customer_code text, full_name text, visits bigint, lifetime_value numeric,
               last_visit date, member_plan text)
language sql stable security invoker set search_path = public as $$
  select c.id, c.customer_code, c.full_name, count(i.id), sum(i.total), max(i.business_date),
         (select mp.name from public.customer_memberships m join public.membership_plans mp on mp.id = m.plan_id
           where m.customer_id = c.id and m.status = 'active' order by m.purchased_on desc limit 1)
    from public.invoices i join public.customers c on c.id = i.customer_id
   where i.status <> 'void'
   group by c.id, c.customer_code, c.full_name
   order by sum(i.total) desc
   limit greatest(1, least(p_limit, 100))
$$;

-- Stock on hand for one branch with value and low-stock flag
create or replace function public.stock_status(p_branch uuid)
returns table (product_id uuid, sku text, name text, category text, unit text, pack_size numeric,
               quantity numeric, reorder_level numeric, unit_cost numeric, stock_value numeric, low boolean)
language sql stable security invoker set search_path = public as $$
  select p.id, p.sku, p.name, p.category, p.unit, p.pack_size, s.quantity, p.reorder_level, p.unit_cost,
         round(s.quantity * p.unit_cost, 2), s.quantity < p.reorder_level
    from public.branch_stock s join public.products p on p.id = s.product_id
   where s.branch_id = p_branch and p.active
   order by (s.quantity < p.reorder_level) desc, p.category, p.name
$$;

-- Items below reorder level, suggesting a transfer when another branch holds plenty
create or replace function public.reorder_suggestions()
returns table (branch_code text, sku text, name text, unit text, quantity numeric, reorder_level numeric,
               suggested_qty numeric, transfer_from text, est_cost numeric, supplier text)
language sql stable security invoker set search_path = public as $$
  select b.code, p.sku, p.name, p.unit, s.quantity, p.reorder_level,
         ceil((p.reorder_level * 2 - s.quantity) / p.pack_size) * p.pack_size,
         (select b2.code from public.branch_stock s2 join public.branches b2 on b2.id = s2.branch_id
           where s2.product_id = p.id and s2.branch_id <> s.branch_id and s2.quantity >= p.reorder_level * 3
           order by s2.quantity desc limit 1),
         round(ceil((p.reorder_level * 2 - s.quantity) / p.pack_size) * p.pack_size * p.unit_cost, 2),
         sup.name
    from public.branch_stock s
    join public.products p on p.id = s.product_id
    join public.branches b on b.id = s.branch_id
    left join public.suppliers sup on sup.id = p.supplier_id
   where s.quantity < p.reorder_level and p.active
   order by b.code, p.category, p.name
$$;

-- Standard material cost per service from its bill of materials
create or replace function public.bom_costs()
returns table (service_code text, service_name text, price numeric, material_cost numeric, lines bigint)
language sql stable security invoker set search_path = public as $$
  select s.code, s.name, s.base_price, round(sum(bm.quantity * p.unit_cost), 2), count(*)
    from public.service_bom bm
    join public.services s on s.id = bm.service_id
    join public.products p on p.id = bm.product_id
   group by s.code, s.name, s.base_price
   order by s.base_price desc
$$;

revoke all on function public.top_customers(int), public.stock_status(uuid), public.reorder_suggestions(), public.bom_costs() from anon, public;
grant execute on function public.top_customers(int), public.stock_status(uuid), public.reorder_suggestions(), public.bom_costs() to authenticated;
