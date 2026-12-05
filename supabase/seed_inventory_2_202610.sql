-- Inventory demo data: 2026-10-06 to 2026-11-06 (two half-month periods, posted in date order)
do $seed$
declare
  v_org   uuid := '00000000-0000-0000-0000-000000000025';
  v_owner uuid := (select id from public.profiles where org_id = '00000000-0000-0000-0000-000000000025' and role = 'owner' order by id limit 1);
  v_today date := private.ist_date(now());
  v_first boolean := false;
  v_last  date := date '2026-11-21';
  v_audit date := date '2026-10-15';
  per record; v_s date; v_e date; v_day date; r record; g record; v_id uuid; v_id2 uuid; v_no text; v_val numeric;
  v_n int; v_at timestamptz; v_partial boolean;
begin
  if not exists (select 1 from public.stock_batches) and not v_first then
    raise exception 'Run the earlier months first';
  end if;

  create temp table pl (entry_id uuid, branch_id uuid, performed_at timestamptz, d date, service_id uuid, performed_by uuid,
                        variant text, product_id uuid, qty numeric, per_s date) on commit drop;
  create temp table rt (branch_id uuid, d date, k int, product_id uuid, retail_price numeric, method public.payment_method,
                        at timestamptz, per_s date) on commit drop;
  create temp table ws (branch_id uuid, d date, product_id uuid, qty numeric, reason text, per_s date) on commit drop;
  create temp table nd (branch_id uuid, product_id uuid, need numeric, per_s date) on commit drop;
  create temp table ord (branch_id uuid, product_id uuid, pack_size numeric, quantity numeric, need numeric, packs numeric,
                         supplier_id uuid, price_per_pack numeric, per_s date) on commit drop;
  create temp table grn_due (po_id uuid, po_line_id uuid, branch_id uuid, packs numeric, due date) on commit drop;

  for per in select * from (values (date '2026-10-06', date '2026-10-21'), (date '2026-10-21', date '2026-11-06')) x(s, e) loop
    v_s := per.s; v_e := per.e;
    exit when v_s > v_today;

    -- ---------- Plans for the period ----------
    insert into pl select x.*, v_s from (
      select e.id as entry_id, e.branch_id, e.performed_at, private.ist_date(e.performed_at) as d, e.service_id, e.performed_by,
             v.variant,
             coalesce(sub.id, b.product_id) as product_id,
             case when p.unit in ('pc', 'set') and b.quantity >= 1
                  then b.quantity + case when h.h3 < 0.03 then 1 else 0 end
                  else round(b.quantity * case when h.h3 < 0.05 then 1.25 + h.h2 * 0.25 else 0.94 + h.h2 * 0.12 end
                                        * case when h.heavy < 0.1 then 1.12 else 1 end, 2) end as qty
        from public.service_entries e
        cross join lateral (
          select ('x' || substr(md5(e.id::text || 'v'), 1, 8))::bit(32)::bigint / 4294967296.0 as h1,
                 ('x' || substr(md5(e.id::text || 'f'), 1, 8))::bit(32)::bigint / 4294967296.0 as h2,
                 ('x' || substr(md5(e.id::text || 'o'), 1, 8))::bit(32)::bigint / 4294967296.0 as h3,
                 ('x' || substr(md5(e.id::text || 's'), 1, 8))::bit(32)::bigint / 4294967296.0 as h4,
                 ('x' || substr(md5(e.performed_by::text || 'heavy'), 1, 8))::bit(32)::bigint / 4294967296.0 as heavy
        ) h
        cross join lateral (
          select case
            when exists (select 1 from public.service_bom x where x.service_id = e.service_id and x.variant = 'complex')
              then case when h.h1 > 0.7 then 'complex' else 'standard' end
            else coalesce((select x.variant from public.service_bom x
                            where x.service_id = e.service_id
                              and x.variant = case when h.h1 < 0.2 then 'short' when h.h1 < 0.65 then 'standard'
                                                   when h.h1 < 0.9 then 'long' else 'extra_long' end
                            limit 1), 'standard') end as variant
        ) v
        join public.service_bom b on b.service_id = e.service_id and b.variant = v.variant
        join public.products p on p.id = b.product_id
        left join lateral (
          select p2.id from public.products p2
           where p2.org_id = p.org_id
             and p2.sku like (case when p.sku like 'COL-_-%' then left(p.sku, 6) when p.sku like 'GEL-%' then 'GEL-' else 'MUP-FD' end) || '%'
           order by p2.sku
          offset floor(h.h4 * (select count(*) from public.products p3 where p3.org_id = p.org_id
                                 and p3.sku like (case when p.sku like 'COL-_-%' then left(p.sku, 6) when p.sku like 'GEL-%' then 'GEL-' else 'MUP-FD' end) || '%'))
           limit 1
        ) sub on (p.sku like 'COL-_-%' or p.sku like 'GEL-%' or p.sku like 'MUP-FD%')
       where e.org_id = '00000000-0000-0000-0000-000000000025'
         and e.performed_at >= ((v_s)::timestamp at time zone 'Asia/Kolkata')
         and e.performed_at <  ((v_e)::timestamp at time zone 'Asia/Kolkata')
         and e.performed_at < now()
    ) x;
    insert into rt
      select b.id as branch_id, dd::date as d, k, p.id as product_id, p.retail_price,
             (case when (('x' || substr(md5((b.id::text || dd::text || k || 'm')::text), 1, 8))::bit(32)::bigint / 4294967296.0) < 0.4 then 'cash' when (('x' || substr(md5((b.id::text || dd::text || k || 'm')::text), 1, 8))::bit(32)::bigint / 4294967296.0) < 0.85 then 'upi' else 'card' end)::public.payment_method as method,
             (dd::date + time '12:00' + (('x' || substr(md5((b.id::text || dd::text || k || 't')::text), 1, 8))::bit(32)::bigint / 4294967296.0) * interval '8 hours') at time zone 'Asia/Kolkata' as at, v_s
        from public.branches b
       cross join generate_series(v_s, v_e - 1, interval '1 day') dd
       cross join generate_series(1, 2) k
        join lateral (select id, retail_price from public.products
                       where org_id = v_org and sku like 'STY-%' order by sku
                      offset floor((('x' || substr(md5((b.id::text || dd::text || k || 'p')::text), 1, 8))::bit(32)::bigint / 4294967296.0) * 8) limit 1) p on true
       where b.org_id = v_org and (('x' || substr(md5((b.id::text || dd::text || k)::text), 1, 8))::bit(32)::bigint / 4294967296.0) < 0.45 and dd::date <= v_today;
    insert into ws
      select * from (
        select b.id as branch_id, v_s + floor((('x' || substr(md5((b.id::text || v_s::text || k || 'd')::text), 1, 8))::bit(32)::bigint / 4294967296.0) * (v_e - v_s))::int as d,
               p.id as product_id, w.qty, w.reason, v_s
          from public.branches b
         cross join generate_series(1, 3) k
          join lateral (select * from (values ('SHP-1-DAI', 150, 'spillage'), ('COL-1-07', 60, 'damaged'), ('DEV-1-20', 120, 'spillage'),
                                              ('FKT-CLA', 1, 'damaged'), ('WAX-LIP', 200, 'contaminated'), ('MUP-FDLIGHT', 30, 'damaged'),
                                              ('MSK-2-HYD', 100, 'spillage'), ('SKN-MASAM', 80, 'contaminated'), ('GEL-02', 15, 'damaged'),
                                              ('DSP-DIS1', 3, 'damaged')) v(sku, qty, reason)
                        offset floor((('x' || substr(md5((b.id::text || v_s::text || k)::text), 1, 8))::bit(32)::bigint / 4294967296.0) * 10) limit 1) w on true
          join public.products p on p.org_id = v_org and p.sku = w.sku
         where b.org_id = v_org) x
       where x.d <= v_today;
    insert into nd
      select branch_id, product_id, sum(q), v_s from (
        select branch_id, product_id, qty as q from pl where per_s = v_s
        union all select branch_id, product_id, 1 from rt where per_s = v_s
        union all select branch_id, product_id, qty from ws where per_s = v_s) x
       group by 1, 2;

    if v_first and v_s = date '2026-10-06' then
      -- ---------- Opening stock at go-live ----------
      for r in
        select s.branch_id, s.product_id, p.sku, p.unit_cost, p.pack_size, p.tracks_expiry, p.shelf_life_days,
               greatest(ceil((coalesce(n.need, 0) * 1.1 + s.min_level) / p.pack_size), 1) * p.pack_size as qty
          from public.branch_stock s
          join public.products p on p.id = s.product_id
          left join nd n on n.branch_id = s.branch_id and n.product_id = s.product_id and n.per_s = v_s
         where p.org_id = v_org
      loop
        perform private.post_movement(v_org, r.branch_id, r.product_id, 'opening', r.qty, v_s - 1, 'opening_balance', null,
          r.unit_cost, 'Opening stock at go-live', 'OPEN-' || r.sku,
          case when r.tracks_expiry then v_s - 1 + (r.shelf_life_days * (0.55 + 0.4 * (('x' || substr(md5((r.branch_id::text || r.sku || 'exp')::text), 1, 8))::bit(32)::bigint / 4294967296.0)))::int end,
          null, (v_s - 1 + time '09:00') at time zone 'Asia/Kolkata');
      end loop;
      -- Older slow-moving batches: some expire during the six months, some soon, a few already expired
      v_n := 0;
      for r in
        select s.branch_id, s.product_id, p.sku, p.unit_cost, p.pack_size
          from public.branch_stock s join public.products p on p.id = s.product_id
         where p.org_id = v_org and p.tracks_expiry and s.max_level <= 2 * p.pack_size and p.unit_cost * p.pack_size >= 150
         order by (('x' || substr(md5((s.branch_id::text || p.sku || 'old')::text), 1, 8))::bit(32)::bigint / 4294967296.0)
         limit 18
      loop
        v_n := v_n + 1;
        perform private.post_movement(v_org, r.branch_id, r.product_id, 'opening', r.pack_size * (1 + v_n % 2), v_s - 1,
          'opening_balance', null, r.unit_cost, 'Older stock carried at go-live', 'OLD-' || r.sku || '-' || v_n,
          case when v_n <= 5 then (array[date '2026-07-20', date '2026-08-25', date '2026-09-14', date '2026-10-10', date '2026-10-28'])[v_n]
               when v_n <= 15 then date '2026-12-09' + (v_n - 6) * 5
               else (array[date '2026-11-24', date '2026-11-29', date '2026-12-02'])[v_n - 15] end,
          null, (v_s - 1 + time '09:00') at time zone 'Asia/Kolkata');
      end loop;
    else
      -- ---------- Inter-branch transfers before buying ----------
      for r in
        with bal as (
          select s.branch_id, s.product_id, s.quantity, s.min_level, s.avg_cost, coalesce(n.need, 0) as need, p.pack_size, p.sku
            from public.branch_stock s join public.products p on p.id = s.product_id
            left join nd n on n.branch_id = s.branch_id and n.product_id = s.product_id and n.per_s = v_s
           where p.org_id = v_org
        ), sh as (
          select *, need * 1.1 + min_level - quantity as shortfall from bal where need * 1.1 + min_level - quantity > 0 and need > 0
        ), su as (
          select *, floor((quantity - need * 1.3 - min_level) / pack_size) * pack_size as spare
            from bal where quantity - need * 1.3 - min_level >= pack_size
        )
        select distinct on (sh.product_id) sh.product_id, sh.branch_id as to_b, su.branch_id as from_b, sh.sku,
               least(ceil(sh.shortfall / sh.pack_size) * sh.pack_size, su.spare) as qty, sh.avg_cost
          from sh join su on su.product_id = sh.product_id and su.branch_id <> sh.branch_id
         order by sh.product_id, su.spare desc
         limit 2
      loop
        v_at := (v_s + time '09:30') at time zone 'Asia/Kolkata';
        v_no := 'TRF-' || to_char(v_s, 'YYMM') || '-' || lpad((select count(*) + 1 from public.stock_transfers
                  where org_id = v_org and transfer_no like 'TRF-' || to_char(v_s, 'YYMM') || '-%')::text, 4, '0');
        insert into public.stock_transfers (org_id, transfer_no, from_branch, to_branch, status, note, requested_by, requested_at,
                                            approved_by, approved_at, dispatched_at, received_at)
        values (v_org, v_no, r.from_b, r.to_b, 'received', 'Balance stock between branches', v_owner, v_at - interval '1 day',
                v_owner, v_at - interval '20 hours', v_at, v_at + interval '3 hours')
        returning id into v_id;
        insert into public.stock_transfer_lines (transfer_id, product_id, quantity, dispatched_qty, received_qty, unit_cost, expiry_date)
        values (v_id, r.product_id, r.qty, r.qty, r.qty,
                (select avg_cost from public.branch_stock where branch_id = r.from_b and product_id = r.product_id),
                (select min(expiry_date) from public.stock_batches where branch_id = r.from_b and product_id = r.product_id and qty_remaining > 0));
        perform private.post_movement(v_org, r.from_b, r.product_id, 'transfer_out', -r.qty, v_s, 'stock_transfer', v_id,
          null, v_no, null, null, null, v_at);
        perform private.post_movement(v_org, r.to_b, r.product_id, 'transfer_in', r.qty, v_s, 'stock_transfer', v_id,
          (select unit_cost from public.stock_transfer_lines where transfer_id = v_id), v_no, v_no,
          (select expiry_date from public.stock_transfer_lines where transfer_id = v_id), null, v_at + interval '3 hours');
      end loop;

      -- ---------- Replenishment: requisition → approval → purchase orders ----------
      insert into ord
        select s.branch_id, s.product_id, p.pack_size, s.quantity, coalesce(n.need, 0) as need,
               greatest(ceil((coalesce(n.need, 0) * 1.05 + s.min_level - s.quantity) / p.pack_size), 0)
                 + case when v_s = v_last and (('x' || substr(md5((s.branch_id::text || s.product_id::text || 'xs')::text), 1, 8))::bit(32)::bigint / 4294967296.0) < 0.07
                        then ceil(s.max_level / p.pack_size) + 1 else 0 end as packs,
               c.supplier_id, c.price_per_pack, v_s
          from public.branch_stock s
          join public.products p on p.id = s.product_id
          left join nd n on n.branch_id = s.branch_id and n.product_id = s.product_id and n.per_s = v_s
          join lateral (select sp.supplier_id, sp.price_per_pack from public.supplier_prices sp
                         where sp.product_id = p.id order by sp.price_per_pack, sp.lead_time_days limit 1) c on true
         where p.org_id = v_org
           and (coalesce(n.need, 0) * 1.05 + s.min_level - s.quantity > 0
                -- in the last period a few items are over-bought, so other branches can borrow instead of buying
                or (v_s = v_last and (('x' || substr(md5((s.branch_id::text || s.product_id::text || 'xs')::text), 1, 8))::bit(32)::bigint / 4294967296.0) < 0.07))
           -- in the last period some items are left to run low (still enough for the period's use)
           and not (v_s = v_last and s.quantity >= coalesce(n.need, 0) * 1.02
                    and (('x' || substr(md5((s.branch_id::text || s.product_id::text || 'low')::text), 1, 8))::bit(32)::bigint / 4294967296.0) < 0.2
                    and (('x' || substr(md5((s.branch_id::text || s.product_id::text || 'xs')::text), 1, 8))::bit(32)::bigint / 4294967296.0) >= 0.07);

      for g in select branch_id from ord where per_s = v_s group by branch_id loop
        v_at := (v_s - 4 + time '11:00') at time zone 'Asia/Kolkata';
        v_no := 'PR-' || to_char(v_s - 4, 'YYMM') || '-' || lpad((select count(*) + 1 from public.purchase_requisitions
                  where org_id = v_org and requisition_no like 'PR-' || to_char(v_s - 4, 'YYMM') || '-%')::text, 4, '0');
        insert into public.purchase_requisitions (org_id, requisition_no, branch_id, status, source, reason, requested_by, requested_at,
                                                  reviewed_by, reviewed_at)
        values (v_org, v_no, g.branch_id, 'converted', 'recommendation', 'Fortnightly replenishment to maximum level',
                v_owner, v_at, v_owner, v_at + interval '2 hours')
        returning id into v_id;
        insert into public.purchase_requisition_lines (requisition_id, product_id, packs, est_price_per_pack, supplier_id)
        select v_id, product_id, packs, price_per_pack, supplier_id from ord where per_s = v_s and branch_id = g.branch_id;

        for r in select o.supplier_id, s.payment_terms_days from ord o join public.suppliers s on s.id = o.supplier_id
                  where o.per_s = v_s and o.branch_id = g.branch_id group by o.supplier_id, s.payment_terms_days loop
          v_no := 'PO-' || to_char(v_s - 3, 'YYMM') || '-' || lpad((select count(*) + 1 from public.purchase_orders
                    where org_id = v_org and po_no like 'PO-' || to_char(v_s - 3, 'YYMM') || '-%')::text, 4, '0');
          insert into public.purchase_orders (org_id, po_no, branch_id, supplier_id, requisition_id, status, order_date, expected_date,
                                              payment_terms_days, approved_by, created_at, note)
          values (v_org, v_no, g.branch_id, r.supplier_id, v_id, 'issued', v_s - 3, v_s, r.payment_terms_days, v_owner,
                  (v_s - 3 + time '10:00') at time zone 'Asia/Kolkata', 'Fortnightly replenishment')
          returning id into v_id2;
          insert into public.purchase_order_lines (po_id, product_id, packs, price_per_pack)
          select v_id2, product_id, packs, price_per_pack from ord where per_s = v_s and branch_id = g.branch_id and supplier_id = r.supplier_id;
          update public.purchase_orders set total = (select sum(round(packs * price_per_pack, 2)) from public.purchase_order_lines where po_id = v_id2)
           where id = v_id2;
          -- About one order in eight arrives in two deliveries (60% now, the rest two days later)
          v_partial := (('x' || substr(md5((v_id2::text || 'partial')::text), 1, 8))::bit(32)::bigint / 4294967296.0) < 0.125
            and not exists (select 1 from ord o where o.per_s = v_s and o.branch_id = g.branch_id and o.supplier_id = r.supplier_id
                              and o.quantity + floor(o.packs * 0.6) * o.pack_size < o.need * 0.3 + 1);
          insert into grn_due
          select v_id2, l.id, g.branch_id, case when v_partial then floor(l.packs * 0.6) else l.packs end, v_s
            from public.purchase_order_lines l where l.po_id = v_id2 and (not v_partial or floor(l.packs * 0.6) > 0);
          if v_partial then
            insert into grn_due
            select v_id2, l.id, g.branch_id, l.packs - floor(l.packs * 0.6), v_s + 2
              from public.purchase_order_lines l where l.po_id = v_id2 and l.packs - floor(l.packs * 0.6) > 0;
          end if;
        end loop;
      end loop;
    end if;

    -- ---------- Day by day ----------
    v_day := v_s;
    while v_day < v_e and v_day <= v_today loop
      -- Goods receipts due today
      for g in select distinct po_id from grn_due where due = v_day loop
        v_at := (v_day + time '09:15') at time zone 'Asia/Kolkata';
        v_no := 'GRN-' || to_char(v_day, 'YYMM') || '-' || lpad((select count(*) + 1 from public.goods_receipts
                  where org_id = v_org and grn_no like 'GRN-' || to_char(v_day, 'YYMM') || '-%')::text, 4, '0');
        insert into public.goods_receipts (org_id, grn_no, po_id, branch_id, received_on, supplier_invoice_no, received_by, created_at)
        select v_org, v_no, o.id, o.branch_id, v_day, 'SI-' || replace(o.po_no, 'PO-', ''), v_owner, v_at
          from public.purchase_orders o where o.id = g.po_id
        returning id into v_id;
        v_val := 0;
        for r in select gd.po_line_id, gd.packs, l.product_id, l.price_per_pack, p.pack_size, p.tracks_expiry, p.shelf_life_days, p.sku, o.branch_id
                   from grn_due gd join public.purchase_order_lines l on l.id = gd.po_line_id
                   join public.products p on p.id = l.product_id join public.purchase_orders o on o.id = gd.po_id
                  where gd.po_id = g.po_id and gd.due = v_day loop
          v_val := v_val + private.post_movement(v_org, r.branch_id, r.product_id, 'receipt', r.packs * r.pack_size, v_day, 'goods_receipt', v_id,
            round(r.price_per_pack / r.pack_size, 4), v_no, 'LOT' || to_char(v_day, 'YYMMDD') || '-' || left(md5(r.sku || v_day), 4),
            case when r.tracks_expiry then v_day + r.shelf_life_days - ((('x' || substr(md5((r.sku || v_day::text)::text), 1, 8))::bit(32)::bigint / 4294967296.0) * 60)::int end, null, v_at);
          insert into public.goods_receipt_lines (grn_id, po_line_id, product_id, packs, quantity, unit_cost, batch_id, batch_no, expiry_date)
          select v_id, r.po_line_id, r.product_id, r.packs, r.packs * r.pack_size, round(r.price_per_pack / r.pack_size, 4), b.id, b.batch_no, b.expiry_date
            from public.stock_batches b where b.branch_id = r.branch_id and b.product_id = r.product_id
           order by b.created_at desc limit 1;
          update public.purchase_order_lines set received_packs = received_packs + r.packs where id = r.po_line_id;
        end loop;
        update public.goods_receipts set value = v_val where id = v_id;
        update public.purchase_orders o set status = case when (select sum(packs - received_packs) from public.purchase_order_lines where po_id = o.id) = 0
                                                          then 'received' else 'partially_received' end
         where o.id = g.po_id;
      end loop;

      -- Older batches that expired yesterday are written off
      for r in select b.* from public.stock_batches b
                where b.org_id = v_org and b.batch_no like 'OLD-%' and b.expiry_date = v_day - 1 and b.qty_remaining > 0 and v_day < date '2026-11-15' loop
        v_id := gen_random_uuid();
        v_val := private.post_movement(v_org, r.branch_id, r.product_id, 'wastage', -r.qty_remaining, v_day, 'wastage', v_id,
                   null, 'expired: batch ' || r.batch_no, null, null, r.id, (v_day + time '10:00') at time zone 'Asia/Kolkata');
        insert into public.wastage_records (id, org_id, branch_id, product_id, batch_id, quantity, reason, value, note, business_date, recorded_by, created_at)
        values (v_id, v_org, r.branch_id, r.product_id, r.id, r.qty_remaining, 'expired', v_val, 'Batch ' || r.batch_no || ' expired',
                v_day, v_owner, (v_day + time '10:00') at time zone 'Asia/Kolkata');
      end loop;

      -- Quarterly physical stock audit, approved the same evening
      if v_day = v_audit then
        for g in select id, code from public.branches where org_id = v_org order by code loop
          v_no := 'AUD-' || to_char(v_day, 'YYMM') || '-' || lpad((select count(*) + 1 from public.stock_audits
                    where org_id = v_org and audit_no like 'AUD-' || to_char(v_day, 'YYMM') || '-%')::text, 4, '0');
          insert into public.stock_audits (org_id, audit_no, branch_id, status, started_by, started_at, submitted_at, reviewed_by, reviewed_at, note)
          values (v_org, v_no, g.id, 'approved', v_owner, (v_day + time '08:00') at time zone 'Asia/Kolkata',
                  (v_day + time '10:30') at time zone 'Asia/Kolkata', v_owner, (v_day + time '19:00') at time zone 'Asia/Kolkata',
                  'Quarterly count; differences adjusted')
          returning id into v_id;
          insert into public.stock_audit_lines (audit_id, product_id, system_qty, counted_qty, unit_cost)
          select v_id, s.product_id, s.quantity,
                 case when (('x' || substr(md5((g.id::text || s.product_id::text || 'aud')::text), 1, 8))::bit(32)::bigint / 4294967296.0) < 0.035 and s.quantity > 0
                      then greatest(s.quantity - case when p.unit in ('pc', 'set') then 1 else round(p.pack_size * 0.15) end, 0)
                      when (('x' || substr(md5((g.id::text || s.product_id::text || 'aud')::text), 1, 8))::bit(32)::bigint / 4294967296.0) > 0.99
                      then s.quantity + case when p.unit in ('pc', 'set') then 1 else round(p.pack_size * 0.1) end
                      else s.quantity end,
                 s.avg_cost
            from public.branch_stock s join public.products p on p.id = s.product_id where s.branch_id = g.id;
          for r in select * from public.stock_audit_lines where audit_id = v_id and counted_qty <> system_qty loop
            perform private.post_movement(v_org, g.id, r.product_id, 'audit_adjustment', r.counted_qty - r.system_qty, v_day, 'stock_audit', v_id,
              r.unit_cost, 'Physical count ' || v_no, null, null, null, (v_day + time '19:00') at time zone 'Asia/Kolkata');
          end loop;
        end loop;
      end if;

      -- Service consumption, in the order services were performed
      for r in select entry_id, variant, min(performed_at) as at,
                      jsonb_agg(jsonb_build_object('product_id', product_id, 'quantity', qty)) as lines
                 from pl where pl.per_s = v_s and pl.d = v_day group by entry_id, variant order by min(performed_at), entry_id loop
        perform private.record_consumption(r.entry_id, r.variant, r.lines, r.at + interval '25 minutes');
      end loop;

      -- Retail sales
      for r in select rt.*, p.pack_size from rt join public.products p on p.id = rt.product_id where rt.per_s = v_s and rt.d = v_day order by rt.at loop
        v_id := gen_random_uuid();
        v_val := private.post_movement(v_org, r.branch_id, r.product_id, 'retail_sale', -r.pack_size, v_day, 'retail_sale', v_id,
                   null, null, null, null, null, r.at);
        insert into public.retail_sales (id, org_id, branch_id, product_id, packs, quantity, unit_price, amount, cost, method,
                                         business_date, sold_by, created_at)
        values (v_id, v_org, r.branch_id, r.product_id, 1, r.pack_size, r.retail_price, r.retail_price, v_val, r.method, v_day, v_owner, r.at);
      end loop;

      -- Wastage
      for r in select * from ws where ws.per_s = v_s and ws.d = v_day loop
        v_id := gen_random_uuid();
        v_at := (v_day + time '19:30') at time zone 'Asia/Kolkata';
        v_val := private.post_movement(v_org, r.branch_id, r.product_id, 'wastage', -r.qty, v_day, 'wastage', v_id,
                   null, r.reason, null, null, null, v_at);
        insert into public.wastage_records (id, org_id, branch_id, product_id, quantity, reason, value, note, business_date, recorded_by, created_at)
        values (v_id, v_org, r.branch_id, r.product_id, r.qty, r.reason, v_val,
                case r.reason when 'spillage' then 'Bottle knocked over at the backbar' when 'damaged' then 'Damaged packaging'
                              else 'Product contaminated during use' end, v_day, v_owner, v_at);
      end loop;

      v_day := v_day + 1;
    end loop;
  end loop;
end $seed$;

select '2026-10-06' as month_from,
       (select count(*) from public.stock_movements) as movements,
       (select count(*) from public.service_consumptions) as consumptions,
       (select count(*) from public.purchase_orders) as purchase_orders,
       (select count(*) from public.branch_stock where quantity < 0) as negative_rows;
