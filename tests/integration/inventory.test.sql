-- =====================================================================
-- Milestone 3 database tests: inventory, consumption, procurement,
-- transfers, wastage, profitability and access control.
-- Run against a LOCAL or throwaway copy with migrations 1–9 and the seeds
-- applied — never production. One transaction, rolled back at the end.
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f tests/integration/inventory.test.sql
-- =====================================================================
begin;

create temp table results (name text, ok boolean, detail text) on commit drop;
grant all on results to authenticated;
create temp table snap (k text primary key, v numeric) on commit drop;
grant all on snap to authenticated;

insert into auth.users (id, email) values
  ('a0000000-0000-0000-0000-000000000001', 't-owner@test'),
  ('a0000000-0000-0000-0000-000000000002', 't-mgr119@test'),
  ('a0000000-0000-0000-0000-000000000003', 't-arjun@test'),
  ('a0000000-0000-0000-0000-000000000004', 't-mgr51@test'),
  ('a0000000-0000-0000-0000-000000000005', 't-acct@test')
on conflict do nothing;
insert into public.profiles (id, org_id, role, employee_id, full_name)
select 'a0000000-0000-0000-0000-000000000001'::uuid, '00000000-0000-0000-0000-000000000025'::uuid, 'owner'::public.app_role, null::uuid, 'T Owner'
union all select 'a0000000-0000-0000-0000-000000000002', org_id, 'manager', id, 'T Mgr' from public.employees where employee_code = 'S25-002-E01'
union all select 'a0000000-0000-0000-0000-000000000003', org_id, 'employee', id, 'T Arjun' from public.employees where employee_code = 'S25-002-E04'
union all select 'a0000000-0000-0000-0000-000000000004', org_id, 'manager', id, 'T Mgr51' from public.employees where employee_code = 'S25-001-E01'
union all select 'a0000000-0000-0000-0000-000000000005', '00000000-0000-0000-0000-000000000025', 'accountant', null, 'T Acct';
insert into public.user_branch_access (user_id, branch_id)
select 'a0000000-0000-0000-0000-000000000002'::uuid, id from public.branches where code = 'S25-002'
union all select 'a0000000-0000-0000-0000-000000000003', id from public.branches where code = 'S25-002'
union all select 'a0000000-0000-0000-0000-000000000004', id from public.branches where code = 'S25-001';

create or replace function pg_temp.check(p_name text, p_user uuid, p_sql text, p_expect_error text default null)
returns void language plpgsql as $$
declare v_err text;
begin
  begin
    perform set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true);
    if p_user is not null then execute 'set local role authenticated'; end if;
    execute p_sql;
    execute 'reset role';
    insert into results values (p_name, p_expect_error is null, case when p_expect_error is null then 'ok' else 'expected error: ' || p_expect_error end);
  exception when others then
    v_err := sqlerrm;
    execute 'reset role';
    insert into results values (p_name, p_expect_error is not null and v_err ilike '%' || p_expect_error || '%', v_err);
  end;
end $$;

create or replace function pg_temp.check_value(p_name text, p_user uuid, p_sql text, p_expected text)
returns void language plpgsql as $$
declare v text;
begin
  perform set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true);
  if p_user is not null then execute 'set local role authenticated'; end if;
  execute p_sql into v;
  execute 'reset role';
  insert into results values (p_name, v is not distinct from p_expected, 'got ' || coalesce(v, 'null') || ', expected ' || coalesce(p_expected, 'null'));
exception when others then
  execute 'reset role';
  insert into results values (p_name, false, sqlerrm);
end $$;

-- Stock on hand of a product (by SKU) at a branch (by code)
create or replace function pg_temp.qty(p_branch text, p_sku text) returns numeric language sql as $$
  select s.quantity from public.branch_stock s join public.branches b on b.id = s.branch_id join public.products p on p.id = s.product_id
   where b.code = p_branch and p.sku = p_sku
$$;

do $$
declare
  O   uuid := 'a0000000-0000-0000-0000-000000000001';
  M   uuid := 'a0000000-0000-0000-0000-000000000002';
  A   uuid := 'a0000000-0000-0000-0000-000000000003';
  M51 uuid := 'a0000000-0000-0000-0000-000000000004';
  ACC uuid := 'a0000000-0000-0000-0000-000000000005';
  b1 uuid := (select id from public.branches where code = 'S25-001');
  b2 uuid := (select id from public.branches where code = 'S25-002');
  ghc uuid := (select id from public.services where code = 'GHC');
  col uuid := (select id from public.products where sku = 'COL-1-05');
  dev uuid := (select id from public.products where sku = 'DEV-1-20');
  shp uuid := (select id from public.products where sku = 'SHP-1-COL');
  sup1 uuid := (select id from public.suppliers where code = 'SUP01');
  vis uuid; entry uuid; po uuid; l_col uuid; l_dev uuid; trf uuid; aud uuid; batch uuid; cons_n int; mv_n int;
  expected_cost numeric; v_q numeric; v_avg numeric;
begin
  -- Make sure the test products have stock at Sector 119 regardless of the seed state
  perform private.post_movement('00000000-0000-0000-0000-000000000025', b2, col, 'receipt', 600, private.ist_date(now()), 'test', null, 6, 'test stock', 'TST-COL', current_date + 400);
  perform private.post_movement('00000000-0000-0000-0000-000000000025', b2, dev, 'receipt', 3000, private.ist_date(now()), 'test', null, 0.8, 'test stock', 'TST-DEV', current_date + 400);
  perform private.post_movement('00000000-0000-0000-0000-000000000025', b2, shp, 'receipt', 1000, private.ist_date(now()), 'test', null, 1.2, 'test stock', 'TST-SHP', current_date + 400);

  -- ---------- 1. Unit conversion ----------
  perform pg_temp.check_value('Conversion: 1 l of developer = 1000 ml', null, format('select private.to_product_qty(%L, 1, %L)::text', dev, 'l'), '1000.000');
  perform pg_temp.check_value('Conversion: 2 bottles of developer = 2000 ml', null, format('select private.to_product_qty(%L, 2, %L)::text', dev, 'bottle'), '2000.000');
  perform pg_temp.check_value('Conversion: 0.06 kg of colour = 60 g', null, format('select private.to_product_qty(%L, 0.06, %L)::text', col, 'kg'), '60.000');
  perform pg_temp.check_value('Conversion: 1 tube of colour = 60 g', null, format('select private.to_product_qty(%L, 1, %L)::text', col, 'tube'), '60.000');
  perform pg_temp.check('Conversion: ml cannot become g', O, format('select record_wastage(%L, %L, 10, %L, %L)', b2, col, 'ml', 'damaged'), 'cannot convert');

  -- ---------- 2. Stock deduction when a service is completed ----------
  perform set_config('request.jwt.claim.sub', M::text, true);
  vis := (public.open_visit(b2, '9000012345', 'Test Customer M3')).id;
  perform set_config('request.jwt.claim.sub', '', true);
  insert into snap values ('col', pg_temp.qty('S25-002', 'COL-1-05')), ('dev', pg_temp.qty('S25-002', 'DEV-1-20')),
                          ('shp', pg_temp.qty('S25-002', 'SHP-1-COL'));
  select sum(b.quantity * s.avg_cost) into expected_cost
    from public.service_bom b join public.branch_stock s on s.product_id = b.product_id and s.branch_id = b2
   where b.service_id = ghc and b.variant = 'standard';
  insert into snap values ('expected_cost', round(expected_cost, 2));

  perform pg_temp.check('Employee completes a service with standard consumption', A,
    format('select complete_service(%L, 3540, %L, null, null, %L, null, %L)', ghc, vis, 'standard', 'test-key-m3-0001'));
  select id into entry from public.service_entries where client_key = 'test-key-m3-0001';
  perform pg_temp.check_value('Colour deducted 60 g', null, $q$select (s.v - pg_temp.qty('S25-002', 'COL-1-05'))::text from snap s where k = 'col'$q$, '60.000');
  perform pg_temp.check_value('Developer deducted 90 ml', null, $q$select (s.v - pg_temp.qty('S25-002', 'DEV-1-20'))::text from snap s where k = 'dev'$q$, '90.000');
  perform pg_temp.check_value('Shampoo deducted 15 ml', null, $q$select (s.v - pg_temp.qty('S25-002', 'SHP-1-COL'))::text from snap s where k = 'shp'$q$, '15.000');
  perform pg_temp.check_value('Material cost recorded at weighted-average cost', null,
    format($q$select (abs(c.actual_cost - (select v from snap where k = 'expected_cost')) <= 0.05)::text
              from service_consumptions c where c.service_entry_id = %L$q$, entry), 'true');
  perform pg_temp.check_value('Consumption has no variance at standard', null,
    format('select variance_pct::text || '':'' || flagged::text from service_consumptions where service_entry_id = %L', entry), '0.00:false');
  perform pg_temp.check_value('Ledger matches stock on hand', null,
    format($q$select (sum(m.quantity) = pg_temp.qty('S25-002', 'COL-1-05'))::text from stock_movements m where m.branch_id = %L and m.product_id = %L$q$, b2, col), 'true');
  perform pg_temp.check_value('Consumption is recorded before any payment', null,
    format('select (count(*) = 0)::text from invoice_items where service_entry_id = %L', entry), 'true');

  -- ---------- 3. Duplicate prevention ----------
  select count(*) into mv_n from public.stock_movements where ref_type = 'service_consumption';
  insert into snap values ('mv', mv_n);
  perform pg_temp.check_value('Resubmitting the same form returns the first result', A,
    format('select (complete_service(%L, 3540, %L, null, null, %L, null, %L)->>''replay'')', ghc, vis, 'standard', 'test-key-m3-0001'), 'true');
  perform pg_temp.check_value('Resubmission creates no second service entry', null,
    $q$select count(*)::text from service_entries where client_key = 'test-key-m3-0001'$q$, '1');
  perform pg_temp.check_value('Recording consumption again is a no-op', M,
    format('select (record_service_consumption(%L)->>''replay'')', entry), 'true');
  perform pg_temp.check_value('No second stock deduction', null,
    $q$select ((select count(*) from stock_movements where ref_type = 'service_consumption') = (select v from snap where k = 'mv'))::text$q$, 'true');
  perform pg_temp.check_value('Colour still down by exactly 60 g', null,
    $q$select (s.v - pg_temp.qty('S25-002', 'COL-1-05'))::text from snap s where k = 'col'$q$, '60.000');

  -- ---------- 4. Actual consumption and variance ----------
  perform pg_temp.check('Employee records more colour than standard (long hair)', A,
    format($q$select complete_service(%L, 3540, %L, null, null, 'standard',
             jsonb_build_array(jsonb_build_object('product_id', %L, 'quantity', 0.1, 'unit', 'kg'),
                               jsonb_build_object('product_id', %L, 'quantity', 150),
                               jsonb_build_object('product_id', %L, 'quantity', 15)), 'test-key-m3-0002')$q$, ghc, vis, col, dev, shp));
  perform pg_temp.check_value('Large variance is flagged for manager review', null,
    $q$select c.flagged::text || ':' || c.review_status from service_consumptions c join service_entries e on e.id = c.service_entry_id where e.client_key = 'test-key-m3-0002'$q$,
    'true:pending');
  perform pg_temp.check('Investigation needs a note', M,
    $q$select review_consumption((select c.id from service_consumptions c join service_entries e on e.id = c.service_entry_id where e.client_key = 'test-key-m3-0002'), 'investigate')$q$, 'note');
  perform pg_temp.check('Manager accepts the variance', M,
    $q$select review_consumption((select c.id from service_consumptions c join service_entries e on e.id = c.service_entry_id where e.client_key = 'test-key-m3-0002'), 'accepted', 'Long hair')$q$);
  perform pg_temp.check('Employee cannot review variances', A,
    $q$select review_consumption((select c.id from service_consumptions c join service_entries e on e.id = c.service_entry_id where e.client_key = 'test-key-m3-0002'), 'accepted')$q$, 'permission');

  -- ---------- 5. Insufficient stock ----------
  v_q := pg_temp.qty('S25-002', 'COL-1-05');
  perform pg_temp.check('Service needing more stock than on hand is refused', A,
    format($q$select complete_service(%L, 3540, %L, null, null, 'standard',
             jsonb_build_array(jsonb_build_object('product_id', %L, 'quantity', %s)), 'test-key-m3-0003')$q$, ghc, vis, col, v_q + 1), 'not enough stock');
  perform pg_temp.check_value('Refused service leaves no entry behind (atomic)', null,
    $q$select count(*)::text from service_entries where client_key = 'test-key-m3-0003'$q$, '0');
  perform pg_temp.check_value('Refused service leaves stock unchanged', null,
    format($q$select (pg_temp.qty('S25-002', 'COL-1-05') = %s)::text$q$, v_q), 'true');
  perform pg_temp.check('Wastage above stock is refused', M,
    format('select record_wastage(%L, %L, %s, null, %L)', b2, col, v_q + 1, 'damaged'), 'not enough stock');

  -- ---------- 6. Purchase order, partial delivery, goods receipt, supplier invoice ----------
  perform pg_temp.check('Manager cannot issue a purchase order', M,
    format($q$select create_purchase_order(%L, %L, '[{"product_id": "%s", "packs": 2}]'::jsonb)$q$, b2, sup1, col), 'permission');
  perform pg_temp.check('Owner issues a purchase order', O,
    format($q$select create_purchase_order(%L, %L, jsonb_build_array(
             jsonb_build_object('product_id', %L, 'packs', 2, 'price_per_pack', 390),
             jsonb_build_object('product_id', %L, 'packs', 3, 'price_per_pack', 800)), null, null, null, 'test-po-key-1')$q$, b2, sup1, col, dev));
  select id into po from public.purchase_orders where client_key = 'test-po-key-1';
  select id into l_col from public.purchase_order_lines where po_id = po and product_id = col;
  select id into l_dev from public.purchase_order_lines where po_id = po and product_id = dev;
  perform pg_temp.check_value('PO total = 2 × 390 + 3 × 800', null, format('select total::text from purchase_orders where id = %L', po), '3180.00');
  delete from snap where k in ('col', 'dev');
  insert into snap values ('col', pg_temp.qty('S25-002', 'COL-1-05')), ('dev', pg_temp.qty('S25-002', 'DEV-1-20'));
  select quantity, avg_cost into v_q, v_avg from public.branch_stock where branch_id = b2 and product_id = col;
  insert into snap values ('col_avg_expected', round((v_q * v_avg + 60 * 6.5) / (v_q + 60), 4));
  perform pg_temp.check('Sector 51 manager cannot receive Sector 119 goods', M51,
    format($q$select receive_goods(%L, jsonb_build_array(jsonb_build_object('po_line_id', %L, 'packs', 1)))$q$, po, l_col), 'access');
  perform pg_temp.check('Partial delivery received', M,
    format($q$select receive_goods(%L, jsonb_build_array(jsonb_build_object('po_line_id', %L, 'packs', 1, 'batch_no', 'TLOT1', 'expiry_date', '2028-01-31'),
                                                       jsonb_build_object('po_line_id', %L, 'packs', 3)), 'SI-T1')$q$, po, l_col, l_dev));
  perform pg_temp.check_value('PO is partially received', null, format('select status from purchase_orders where id = %L', po), 'partially_received');
  perform pg_temp.check_value('Goods receipt adds 60 g of colour', null, $q$select (pg_temp.qty('S25-002', 'COL-1-05') - v)::text from snap where k = 'col'$q$, '60.000');
  perform pg_temp.check_value('Goods receipt adds 3000 ml of developer', null, $q$select (pg_temp.qty('S25-002', 'DEV-1-20') - v)::text from snap where k = 'dev'$q$, '3000.000');
  perform pg_temp.check_value('Weighted-average cost re-computed on receipt', null,
    format($q$select (abs(avg_cost - (select v from snap where k = 'col_avg_expected')) < 0.0002)::text from branch_stock where branch_id = %L and product_id = %L$q$, b2, col), 'true');
  perform pg_temp.check_value('Batch and expiry recorded', null,
    $q$select expiry_date::text from stock_batches where batch_no = 'TLOT1'$q$, '2028-01-31');
  perform pg_temp.check('Receiving more than ordered is refused', M,
    format($q$select receive_goods(%L, jsonb_build_array(jsonb_build_object('po_line_id', %L, 'packs', 2)))$q$, po, l_col), 'more than was ordered');
  perform pg_temp.check('Balance delivered', M,
    format($q$select receive_goods(%L, jsonb_build_array(jsonb_build_object('po_line_id', %L, 'packs', 1)), 'SI-T1', null, 'test-grn-key-2')$q$, po, l_col));
  perform pg_temp.check_value('Repeated goods receipt (same key) does not add stock twice', M,
    format($q$select (receive_goods(%L, jsonb_build_array(jsonb_build_object('po_line_id', %L, 'packs', 1)), 'SI-T1', null, 'test-grn-key-2')->>'replay')$q$, po, l_col), 'true');
  perform pg_temp.check_value('PO fully received', null, format('select status from purchase_orders where id = %L', po), 'received');
  perform pg_temp.check_value('Supplier invoice matches goods received', ACC,
    format($q$select record_supplier_invoice(%L, 'SUPINV-T1', current_date, 3180)->>'status'$q$, po), 'matched');
  perform pg_temp.check('Same supplier invoice number cannot be recorded twice', O,
    format($q$select record_supplier_invoice(%L, 'supinv-t1', current_date, 3500)$q$, po), 'already recorded');
  perform pg_temp.check('Requisition: manager raises, owner approves', M,
    format($q$select create_purchase_requisition(%L, jsonb_build_array(jsonb_build_object('product_id', %L, 'packs', 4)), 'test', 'manual', 'test-pr-key-1')$q$, b2, col));
  perform pg_temp.check('Manager cannot approve a requisition', M,
    $q$select review_purchase_requisition((select id from purchase_requisitions where client_key = 'test-pr-key-1'), 'approved')$q$, 'permission');
  perform pg_temp.check_value('Owner approves and orders the requisition', O,
    $q$select (review_purchase_requisition((select id from purchase_requisitions where client_key = 'test-pr-key-1'), 'approved')->>'status')
             || ':' || jsonb_array_length(order_requisition((select id from purchase_requisitions where client_key = 'test-pr-key-1'))->'orders')$q$, 'approved:1');

  -- ---------- 7. Inter-branch transfer ----------
  perform pg_temp.check('Manager requests a transfer from Sector 119 to Sector 51', M,
    format($q$select request_stock_transfer(%L, %L, jsonb_build_array(jsonb_build_object('product_id', %L, 'quantity', 1, 'unit', 'bottle')), 'test', 'manual', 'test-trf-key-1')$q$, b2, b1, dev));
  select id into trf from public.stock_transfers where client_key = 'test-trf-key-1';
  perform pg_temp.check_value('Transfer converted 1 bottle to 1000 ml', null, format('select quantity::text from stock_transfer_lines where transfer_id = %L', trf), '1000.000');
  perform pg_temp.check('Manager cannot approve the transfer', M, format('select review_stock_transfer(%L, %L)', trf, 'approved'), 'permission');
  perform pg_temp.check('Transfer cannot be dispatched before approval', M, format('select dispatch_stock_transfer(%L)', trf), 'only approved');
  perform pg_temp.check('Owner approves the transfer', O, format('select review_stock_transfer(%L, %L)', trf, 'approved'));
  delete from snap where k in ('dev', 'dev1');
  insert into snap values ('dev', pg_temp.qty('S25-002', 'DEV-1-20')), ('dev1', pg_temp.qty('S25-001', 'DEV-1-20'));
  perform pg_temp.check('Receiving branch cannot dispatch', M51, format('select dispatch_stock_transfer(%L)', trf), 'access');
  perform pg_temp.check('Sending branch dispatches', M, format('select dispatch_stock_transfer(%L)', trf));
  perform pg_temp.check_value('Sending branch stock down 1000 ml', null, $q$select (v - pg_temp.qty('S25-002', 'DEV-1-20'))::text from snap where k = 'dev'$q$, '1000.000');
  perform pg_temp.check('Sending branch cannot receive', M, format('select receive_stock_transfer(%L)', trf), 'access');
  perform pg_temp.check('Receiving branch receives', M51, format('select receive_stock_transfer(%L)', trf));
  perform pg_temp.check_value('Receiving branch stock up 1000 ml', null, $q$select (pg_temp.qty('S25-001', 'DEV-1-20') - v)::text from snap where k = 'dev1'$q$, '1000.000');
  perform pg_temp.check_value('Transfer marked received', null, format('select status from stock_transfers where id = %L', trf), 'received');

  -- ---------- 8. Wastage and expiry ----------
  select id into batch from public.stock_batches where batch_no = 'TLOT1';
  perform pg_temp.check('Expired stock written off from a specific batch', M,
    format('select record_wastage(%L, %L, 10, %L, %L, %L, %L, %L)', b2, col, 'g', 'expired', batch, 'test write-off', 'test-waste-key-1'));
  perform pg_temp.check_value('Batch reduced by the write-off', null, $q$select qty_remaining::text from stock_batches where batch_no = 'TLOT1'$q$, '50.000');
  perform pg_temp.check_value('Repeated write-off (same key) is not posted twice', M,
    format('select (record_wastage(%L, %L, 10, %L, %L, %L, %L, %L)->>''replay'')', b2, col, 'g', 'expired', batch, 'test write-off', 'test-waste-key-1'), 'true');
  perform pg_temp.check('"Other" wastage needs a description', M,
    format('select record_wastage(%L, %L, 1, null, %L)', b2, col, 'other'), 'describe');
  perform private.post_movement('00000000-0000-0000-0000-000000000025', b2, shp, 'receipt', 100, private.ist_date(now()), 'test', null, 1.2,
                                'near expiry', 'TST-NEAR', private.ist_date(now()) + 10);
  perform pg_temp.check_value('Expiring batch appears in the expiry report', M,
    $q$select count(*)::text from expiring_batches(null, 30) where batch_no = 'TST-NEAR'$q$, '1');

  -- ---------- 9. Physical audit ----------
  update public.stock_audits set status = 'rejected' where branch_id = b2 and status in ('counting', 'submitted');  -- clear demo counts
  perform pg_temp.check('Manager starts a hair-colour count', M, format('select start_stock_audit(%L, %L)', b2, 'Hair colour'));
  perform pg_temp.check('A second count cannot start while one is open', M, format('select start_stock_audit(%L)', b2), 'in progress');
  select id into aud from public.stock_audits where branch_id = b2 and status = 'counting' order by started_at desc limit 1;
  perform pg_temp.check('Audit cannot be submitted with uncounted products', M,
    format($q$select submit_stock_audit(%L, jsonb_build_array(jsonb_build_object('product_id', %L, 'counted_qty', 1)))$q$, aud, col), 'not been counted');
  delete from snap where k = 'col';
  insert into snap values ('col', pg_temp.qty('S25-002', 'COL-1-05'));
  perform pg_temp.check('Manager submits counts (colour 5 g short)', M,
    format($q$select submit_stock_audit(%L, (select jsonb_agg(jsonb_build_object('product_id', product_id,
             'counted_qty', case when product_id = %L then system_qty - 5 else system_qty end)) from stock_audit_lines where audit_id = %L))$q$, aud, col, aud));
  perform pg_temp.check('Owner approves the count', O, format('select review_stock_audit(%L, %L)', aud, 'approved'));
  perform pg_temp.check_value('Count adjustment posted to stock', null, $q$select (v - pg_temp.qty('S25-002', 'COL-1-05'))::text from snap where k = 'col'$q$, '5.000');

  -- ---------- 10. Retail sale ----------
  perform private.post_movement('00000000-0000-0000-0000-000000000025', b2, (select id from public.products where sku = 'STY-1-SER'), 'receipt', 3,
                                private.ist_date(now()), 'test', null, 357.5);
  perform pg_temp.check_value('Retail sale at list price', M,
    format($q$select record_retail_sale(%L, (select id from products where sku = 'STY-1-SER'), 2, 'upi', null, null, 'test-retail-1')->>'amount'$q$, b2), '1300.00');
  perform pg_temp.check('Service-only products cannot be sold over the counter', M,
    format('select record_retail_sale(%L, %L, 1, %L)', b2, col, 'cash'), 'not sold');

  -- ---------- 11. Service contribution ----------
  perform pg_temp.check('Manager approves the test service at ₹3,540', M, format('select review_service_entry(%L, %L, 3540)', entry, 'approved'));
  perform pg_temp.check_value('Net revenue excludes 18% GST (₹3,540 → ₹3,000)', O,
    format($q$select net_revenue::text from service_profitability(current_date - 1, current_date + 1, 'customer', %L)
              where key = (select customer_code from customers where phone = '9000012345')$q$, b2), '3000.00');
  perform pg_temp.check_value('Contribution = net − material − labour − other', O,
    $q$select bool_and(contribution = net_revenue - material_cost - labour_cost - other_cost)::text
         from service_profitability(current_date - 30, current_date, 'service', null)$q$, 'true');
  perform pg_temp.check_value('Material in profitability = recorded consumption cost', O,
    format($q$select (material_cost = (select actual_cost from service_consumptions where service_entry_id = %L))::text
              from service_profitability(current_date - 1, current_date + 1, 'customer', %L)
              where key = (select customer_code from customers where phone = '9000012345')$q$, entry, b2), 'true');
  perform pg_temp.check_value('Direct labour allocated from fixed salary only (no incentives)', O,
    $q$select (sum(labour_cost) <= (select sum(f.monthly_fixed) from fixed_payroll_by_branch(current_date) f) + 1)::text
         from service_profitability(date_trunc('month', current_date)::date, current_date, 'branch', null)$q$, 'true');

  -- ---------- 12. Existing billing still works on a consumed service ----------
  insert into snap select 'mv_entry', count(*) from public.stock_movements
   where ref_type = 'service_consumption' and ref_id = (select id from public.service_consumptions where service_entry_id = entry);
  perform pg_temp.check('Bill the test service', M, format('select create_invoice(array[%L]::uuid[])', entry));
  perform pg_temp.check('Take cash for it', M,
    format($q$select record_payment((select invoice_id from invoice_items where service_entry_id = %L), 'cash', 3540)$q$, entry));
  perform pg_temp.check_value('Invoice paid', M,
    format($q$select i.status::text from invoices i join invoice_items ii on ii.invoice_id = i.id where ii.service_entry_id = %L$q$, entry), 'paid');
  perform pg_temp.check_value('Payment did not move stock', null,
    format($q$select (count(*) = (select v from snap where k = 'mv_entry'))::text from stock_movements where ref_type = 'service_consumption'
              and ref_id = (select id from service_consumptions where service_entry_id = %L)$q$, entry), 'true');

  -- ---------- 13. Branch and role access ----------
  perform pg_temp.check_value('Sector 51 manager sees no Sector 119 stock movements', M51,
    format('select count(*)::text from stock_movements where branch_id = %L', b2), '0');
  perform pg_temp.check_value('Employee cannot read the stock ledger', A, 'select count(*)::text from stock_movements', '0');
  perform pg_temp.check_value('Employee sees only own consumption records', A,
    $q$select (count(*) = count(*) filter (where performed_by = private.current_employee_id()))::text from service_consumptions$q$, 'true');
  perform pg_temp.check_value('Manager cannot read supplier invoices', M, 'select count(*)::text from supplier_invoices', '0');
  perform pg_temp.check('Sector 51 manager cannot write off Sector 119 stock', M51,
    format('select record_wastage(%L, %L, 1, null, %L)', b2, col, 'damaged'), 'access');
  perform pg_temp.check('Employee cannot record wastage', A, format('select record_wastage(%L, %L, 1, null, %L)', b2, col, 'damaged'), 'permission');
  perform pg_temp.check('Employee cannot record materials for a colleague', A,
    format('select record_service_consumption(%L)',
           (select id from public.service_entries where branch_id = b2 and status <> 'rejected'
               and performed_by <> (select employee_id from public.profiles where id = A) limit 1)), 'own services');
  perform pg_temp.check('Nobody can write to the ledger directly', O,
    format($q$insert into stock_movements (org_id, branch_id, product_id, movement_type, quantity, unit_cost, value, balance_after, business_date, ref_type)
              values ('00000000-0000-0000-0000-000000000025', %L, %L, 'receipt', 1, 1, 1, 1, current_date, 'x')$q$, b2, col), 'permission denied');
  perform pg_temp.check('Nobody can edit stock directly', O,
    format('update branch_stock set quantity = 999 where branch_id = %L', b2), 'permission denied');
  perform pg_temp.check('Ledger history cannot be altered, even by the database owner', null,
    'update stock_movements set quantity = 1 where seq = (select min(seq) from stock_movements)', 'immutable');
  perform pg_temp.check('Ledger history cannot be deleted', null,
    'delete from stock_movements where seq = (select min(seq) from stock_movements)', 'immutable');

  -- ---------- 14. Negative-stock exception policy ----------
  perform pg_temp.check('Manager cannot change the stock policy', M, 'select update_inventory_settings(true, 15, 60)', 'permission');
  perform pg_temp.check('Owner allows negative stock (exception policy)', O, 'select update_inventory_settings(true, 15, 60)');
  v_q := pg_temp.qty('S25-002', 'COL-1-05');
  perform pg_temp.check('Under the policy an over-issue is allowed', M,
    format('select record_wastage(%L, %L, %s, null, %L)', b2, col, v_q + 10, 'damaged'));
  perform pg_temp.check_value('Stock shows the shortfall', null, $q$select pg_temp.qty('S25-002', 'COL-1-05')::text$q$, '-10.000');
  perform pg_temp.check('Owner switches the policy off', O, 'select update_inventory_settings(false, 15, 60)');
end $$;

select case when ok then 'PASS' else 'FAIL' end as result, name, detail from results order by ok, name;

do $$
declare n int := (select count(*) from results where not ok);
begin
  if n > 0 then raise exception '% test(s) failed', n; end if;
  raise notice 'All % inventory tests passed', (select count(*) from results);
end $$;

rollback;
