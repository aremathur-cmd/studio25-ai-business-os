-- Inventory demo data, part 3: supplier invoices, variance reviews and today's open work.
-- Today's open items are created through the real API functions, acting as the demo owner and
-- the Sector 51 manager, so they follow the same rules as the app.
do $seed$
declare
  v_org   uuid := '00000000-0000-0000-0000-000000000025';
  v_owner uuid := (select id from public.profiles where org_id = '00000000-0000-0000-0000-000000000025' and role = 'owner' order by id limit 1);
  v_mgr   uuid;
  v_today date := private.ist_date(now());
  b1 uuid; b2 uuid; b3 uuid; b4 uuid; r record; v jsonb; v_lines jsonb; v_id uuid; v_po uuid;
begin
  if exists (select 1 from public.supplier_invoices) then
    raise exception 'Part 3 has already been run';
  end if;
  select id into b1 from public.branches where org_id = v_org and code = 'S25-001';
  select id into b2 from public.branches where org_id = v_org and code = 'S25-002';
  select id into b3 from public.branches where org_id = v_org and code = 'S25-003';
  select id into b4 from public.branches where org_id = v_org and code = 'S25-004';
  select p.id into v_mgr from public.profiles p join public.user_branch_access u on u.user_id = p.id
   where p.role = 'manager' and u.branch_id = b1 order by p.id limit 1;

  -- ---------- Supplier invoices for goods received ----------
  insert into public.supplier_invoices (org_id, supplier_id, po_id, invoice_no, invoice_date, due_date, amount, received_value,
                                        difference, status, paid_on, recorded_by, created_at)
  select v_org, o.supplier_id, o.id, 'SI-' || replace(o.po_no, 'PO-', ''), x.last_grn + 1, x.last_grn + 1 + o.payment_terms_days,
         x.val + case when mis then round(x.val * 0.025, 2) else 0 end, x.val,
         case when mis then round(x.val * 0.025, 2) else 0 end,
         case when mis then 'mismatch' when x.last_grn + 1 + o.payment_terms_days <= v_today then 'paid' else 'matched' end,
         case when not mis and x.last_grn + 1 + o.payment_terms_days <= v_today then x.last_grn + 1 + o.payment_terms_days end,
         v_owner, (x.last_grn + 1 + time '15:00') at time zone 'Asia/Kolkata'
    from public.purchase_orders o
    join lateral (select max(g.received_on) as last_grn, sum(round(l.packs * pol.price_per_pack, 2)) as val
                    from public.goods_receipts g join public.goods_receipt_lines l on l.grn_id = g.id
                    join public.purchase_order_lines pol on pol.id = l.po_line_id
                   where g.po_id = o.id) x on x.last_grn is not null
    cross join lateral (select ('x' || substr(md5(o.id::text || 'mis'), 1, 8))::bit(32)::bigint / 4294967296.0 < 0.03
                               and x.last_grn > v_today - 40 as mis) m
   where o.org_id = v_org and x.last_grn < v_today;

  -- ---------- Variance reviews: older flagged services have been reviewed ----------
  update public.service_consumptions c
     set review_status = case when ('x' || substr(md5(c.id::text || 'rev'), 1, 8))::bit(32)::bigint / 4294967296.0 < 0.85 then 'accepted' else 'investigate' end,
         review_note = case when ('x' || substr(md5(c.id::text || 'rev'), 1, 8))::bit(32)::bigint / 4294967296.0 < 0.85
                            then 'Long / thick hair; extra product justified' else 'Discussed portioning with the stylist' end,
         reviewed_by = v_owner, reviewed_at = (c.business_date + 2 + time '11:00') at time zone 'Asia/Kolkata'
   where c.org_id = v_org and c.review_status = 'pending' and c.business_date < v_today - 6;

  -- ---------- Document counters continue after the seeded numbers ----------
  insert into public.doc_counters (org_id, prefix, period, last_no)
  select v_org, x.prefix, x.period, max(x.n)
    from (select split_part(po_no, '-', 1) as prefix, split_part(po_no, '-', 2) as period, split_part(po_no, '-', 3)::int as n from public.purchase_orders
          union all select split_part(grn_no, '-', 1), split_part(grn_no, '-', 2), split_part(grn_no, '-', 3)::int from public.goods_receipts
          union all select split_part(requisition_no, '-', 1), split_part(requisition_no, '-', 2), split_part(requisition_no, '-', 3)::int from public.purchase_requisitions
          union all select split_part(transfer_no, '-', 1), split_part(transfer_no, '-', 2), split_part(transfer_no, '-', 3)::int from public.stock_transfers
          union all select split_part(audit_no, '-', 1), split_part(audit_no, '-', 2), split_part(audit_no, '-', 3)::int from public.stock_audits) x
   group by x.prefix, x.period
  on conflict (org_id, prefix, period) do update set last_no = greatest(public.doc_counters.last_no, excluded.last_no);

  -- ---------- Today's open work, through the API ----------
  -- Manager at Sector 51 raises a requisition for items below minimum (awaits the owner)
  if v_mgr is not null then
    perform set_config('request.jwt.claim.sub', v_mgr::text, true);
    select jsonb_agg(jsonb_build_object('product_id', s.product_id, 'packs', greatest(ceil((s.max_level - s.quantity) / p.pack_size), 1)))
      into v_lines
      from (select * from public.branch_stock where branch_id = b1 and quantity < min_level order by (min_level - quantity) * avg_cost desc limit 4) s
      join public.products p on p.id = s.product_id;
    if v_lines is not null then
      perform public.create_purchase_requisition(b1, v_lines, 'Below minimum before the weekend', 'recommendation', 'seed-pr-b1');
    end if;
  end if;

  perform set_config('request.jwt.claim.sub', v_owner::text, true);
  -- Ace City: requisition approved by the owner, not yet ordered
  select jsonb_agg(jsonb_build_object('product_id', s.product_id, 'packs', greatest(ceil((s.max_level - s.quantity) / p.pack_size), 1)))
    into v_lines
    from (select * from public.branch_stock where branch_id = b3 and quantity < min_level order by (min_level - quantity) * avg_cost desc limit 3) s
    join public.products p on p.id = s.product_id;
  if v_lines is not null then
    v := public.create_purchase_requisition(b3, v_lines, 'Weekly top-up', 'manual', 'seed-pr-b3');
    perform public.review_purchase_requisition((v->>'id')::uuid, 'approved', 'OK to order');
  end if;
  -- Sector 137 and Sector 119: approved and ordered today (purchase orders awaiting delivery)
  for r in select unnest(array[b4, b2]) as b loop
    select jsonb_agg(jsonb_build_object('product_id', s.product_id, 'packs', greatest(ceil((s.max_level - s.quantity) / p.pack_size), 1)))
      into v_lines
      from (select * from public.branch_stock where branch_id = r.b and quantity < min_level order by (min_level - quantity) * avg_cost desc limit 5) s
      join public.products p on p.id = s.product_id;
    if v_lines is not null then
      v := public.create_purchase_requisition(r.b, v_lines, 'Reorder below-minimum items', 'recommendation', 'seed-pr-' || r.b);
      perform public.review_purchase_requisition((v->>'id')::uuid, 'approved', null);
      perform public.order_requisition((v->>'id')::uuid);
    end if;
  end loop;
  -- One of today's orders delivered in part: half of each line received
  select o.id into v_po from public.purchase_orders o where o.branch_id = b2 and o.status = 'issued' and o.order_date = v_today
   order by o.total desc limit 1;
  if v_po is not null then
    select jsonb_agg(jsonb_build_object('po_line_id', l.id, 'packs', ceil(l.packs / 2))) into v_lines
      from public.purchase_order_lines l where l.po_id = v_po;
    perform public.receive_goods(v_po, v_lines, 'SI-PART-' || to_char(v_today, 'YYMMDD'), 'Balance promised next week', 'seed-grn-part');
  end if;

  -- Transfers in three states: requested, approved (awaiting dispatch), in transit
  for r in
    select s.product_id, s.branch_id as from_b, t.branch_id as to_b, p.pack_size,
           row_number() over (order by (s.quantity - s.min_level) * s.avg_cost desc) as n
      from public.branch_stock s
      join public.products p on p.id = s.product_id
      join public.branch_stock t on t.product_id = s.product_id and t.branch_id <> s.branch_id and t.quantity < t.min_level
     where s.quantity - s.min_level >= 2 * p.pack_size and p.org_id = v_org
     order by n
     limit 3
  loop
    v := public.request_stock_transfer(r.from_b, r.to_b,
           jsonb_build_array(jsonb_build_object('product_id', r.product_id, 'quantity', r.pack_size)),
           'Move surplus before buying more', 'recommendation', 'seed-trf-' || r.n);
    if r.n >= 2 then perform public.review_stock_transfer((v->>'id')::uuid, 'approved', null); end if;
    if r.n = 3 then perform public.dispatch_stock_transfer((v->>'id')::uuid); end if;
  end loop;

  -- Sector 119 hair-colour count submitted for the owner's approval
  v := public.start_stock_audit(b2, 'Hair colour');
  select jsonb_agg(jsonb_build_object('product_id', l.product_id, 'counted_qty',
           case when ('x' || substr(md5(l.product_id::text || 'cnt'), 1, 8))::bit(32)::bigint / 4294967296.0 < 0.15
                then greatest(l.system_qty - 30, 0) else l.system_qty end))
    into v_lines from public.stock_audit_lines l where l.audit_id = (v->>'id')::uuid;
  perform public.submit_stock_audit((v->>'id')::uuid, v_lines);

  perform set_config('request.jwt.claim.sub', '', true);
end $seed$;

select (select count(*) from public.stock_movements) as movements,
       (select count(*) from public.stock_batches) as batches,
       (select count(*) from public.service_consumptions) as consumptions,
       (select count(*) from public.purchase_orders) as purchase_orders,
       (select count(*) from public.goods_receipts) as goods_receipts,
       (select count(*) from public.supplier_invoices) as supplier_invoices,
       (select count(*) from public.stock_transfers) as transfers,
       (select count(*) from public.wastage_records) as wastage,
       (select count(*) from public.retail_sales) as retail_sales,
       (select count(*) from public.branch_stock where quantity < 0) as negative_rows,
       (select count(*) from public.branch_stock s
         where s.quantity <> coalesce((select sum(m.quantity) from public.stock_movements m
                                        where m.branch_id = s.branch_id and m.product_id = s.product_id), 0)) as ledger_mismatches,
       (select count(*) from public.branch_stock s
         where s.quantity <> coalesce((select sum(b.qty_remaining) from public.stock_batches b
                                        where b.branch_id = s.branch_id and b.product_id = s.product_id), 0)) as batch_mismatches;
