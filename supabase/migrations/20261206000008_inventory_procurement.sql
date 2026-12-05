-- =====================================================================
-- Studio 25 AI Business OS — Milestone 3: inventory and procurement
--
--  * Units and conversion (purchase packs ↔ g / ml / pc)
--  * Branch stock with min / max levels and weighted-average cost
--  * Batches with expiry dates (first-expiry-first-out consumption)
--  * One immutable stock ledger (stock_movements): every change to stock
--    is a row here, posted only by private.post_movement()
--  * Service consumption against the bill of materials, with variance
--  * Wastage, retail sales, physical audits, inter-branch transfers
--  * Requisitions → owner approval → purchase orders → goods receipts
--    (partial deliveries) → supplier invoice reconciliation
--
-- Writes happen only through security-definer functions that check the
-- caller's role and branch, run in one transaction and write audit_logs.
-- Stock can never go below zero unless the owner switches on the
-- exception policy in inventory_settings.
-- =====================================================================

-- ---------- Settings ----------
create table public.inventory_settings (
  org_id                  uuid primary key references public.organisations(id),
  allow_negative_stock    boolean not null default false,
  variance_threshold_pct  numeric(5,2) not null default 15 check (variance_threshold_pct between 0 and 100),
  gst_rate_pct            numeric(5,2) not null default 18 check (gst_rate_pct between 0 and 40),
  prices_include_gst      boolean not null default true,
  expiry_alert_days       int not null default 60 check (expiry_alert_days between 1 and 365),
  excess_cover_days       int not null default 90 check (excess_cover_days between 14 and 365),
  updated_at              timestamptz not null default now()
);
insert into public.inventory_settings (org_id) select id from public.organisations on conflict do nothing;

-- ---------- Units ----------
create table public.units (
  code       text primary key,
  dimension  text not null check (dimension in ('mass', 'volume', 'count')),
  factor     numeric(14,6) not null check (factor > 0),   -- size in the dimension's base unit (g, ml, pc)
  label      text not null
);
insert into public.units (code, dimension, factor, label) values
  ('mg', 'mass', 0.001, 'milligram'), ('g', 'mass', 1, 'gram'), ('kg', 'mass', 1000, 'kilogram'),
  ('ml', 'volume', 1, 'millilitre'), ('l', 'volume', 1000, 'litre'),
  ('pc', 'count', 1, 'piece'), ('set', 'count', 1, 'set'), ('pair', 'count', 1, 'pair');

-- ---------- Products: purchase unit, barcode, expiry tracking ----------
alter table public.products
  add column barcode         text,
  add column purchase_unit   text not null default 'pack',   -- bottle, tube, jar, pack, box, kit
  add column tracks_expiry   boolean not null default true,
  add column shelf_life_days int check (shelf_life_days is null or shelf_life_days > 0),
  add constraint products_unit_fk foreign key (unit) references public.units(code),
  add constraint products_barcode_uniq unique (org_id, barcode);

-- ---------- Branch stock: levels and weighted-average cost ----------
alter table public.branch_stock
  alter column quantity type numeric(14,3),
  add column min_level  numeric(14,3) not null default 0 check (min_level >= 0),
  add column max_level  numeric(14,3) not null default 0 check (max_level >= 0),
  add column avg_cost   numeric(12,4) not null default 0 check (avg_cost >= 0),
  add constraint branch_stock_levels check (max_level = 0 or max_level >= min_level);

update public.branch_stock s
   set min_level = p.reorder_level, max_level = p.reorder_level * 3, avg_cost = p.unit_cost
  from public.products p where p.id = s.product_id;

-- ---------- BOM variants (hair length / complexity) ----------
alter table public.service_bom
  add column variant text not null default 'standard'
    check (variant in ('standard', 'short', 'medium', 'long', 'extra_long', 'complex')),
  drop constraint service_bom_pkey,
  add primary key (service_id, variant, product_id);

-- ---------- Document numbers ----------
create table public.doc_counters (
  org_id  uuid not null references public.organisations(id),
  prefix  text not null,
  period  text not null,
  last_no int not null default 0,
  primary key (org_id, prefix, period)
);

-- ---------- Batches ----------
create table public.stock_batches (
  id            uuid primary key default gen_random_uuid(),
  org_id        uuid not null references public.organisations(id),
  branch_id     uuid not null references public.branches(id),
  product_id    uuid not null references public.products(id),
  batch_no      text not null,
  expiry_date   date,
  received_on   date not null,
  qty_received  numeric(14,3) not null check (qty_received > 0),
  qty_remaining numeric(14,3) not null check (qty_remaining >= 0),
  unit_cost     numeric(12,4) not null check (unit_cost >= 0),
  source        text not null check (source in ('opening', 'receipt', 'transfer', 'adjustment')),
  created_at    timestamptz not null default now(),
  constraint batch_remaining_within check (qty_remaining <= qty_received)
);
create index stock_batches_fefo_idx on public.stock_batches (branch_id, product_id, expiry_date) where qty_remaining > 0;

-- ---------- The stock ledger ----------
create type public.movement_type as enum
  ('opening', 'receipt', 'transfer_in', 'transfer_out', 'consumption', 'retail_sale', 'wastage', 'audit_adjustment');

create table public.stock_movements (
  id             uuid primary key default gen_random_uuid(),
  seq            bigint generated always as identity,
  org_id         uuid not null references public.organisations(id),
  branch_id      uuid not null references public.branches(id),
  product_id     uuid not null references public.products(id),
  batch_id       uuid references public.stock_batches(id),
  movement_type  public.movement_type not null,
  quantity       numeric(14,3) not null check (quantity <> 0),      -- signed, in the product's unit
  unit_cost      numeric(12,4) not null check (unit_cost >= 0),
  value          numeric(14,2) not null,                            -- signed, quantity × unit cost
  balance_after  numeric(14,3) not null,
  business_date  date not null,
  ref_type       text not null,
  ref_id         uuid,
  note           text,
  created_by     uuid default auth.uid(),
  created_at     timestamptz not null default now(),
  constraint movement_sign check (
    (movement_type in ('opening', 'receipt', 'transfer_in') and quantity > 0)
    or (movement_type in ('transfer_out', 'consumption', 'retail_sale', 'wastage') and quantity < 0)
    or movement_type = 'audit_adjustment')
);
create index stock_movements_branch_product_idx on public.stock_movements (branch_id, product_id, seq);
create index stock_movements_date_idx on public.stock_movements (branch_id, business_date);
create index stock_movements_ref_idx on public.stock_movements (ref_type, ref_id);

create or replace function private.forbid_change() returns trigger
language plpgsql as $$
begin
  raise exception '% is an immutable history: rows cannot be changed or deleted', tg_table_name;
end $$;
create trigger stock_movements_immutable before update or delete on public.stock_movements
  for each row execute function private.forbid_change();
create trigger stock_movements_no_truncate before truncate on public.stock_movements
  for each statement execute function private.forbid_change();

-- ---------- Service consumption ----------
create table public.service_consumptions (
  id                uuid primary key default gen_random_uuid(),
  org_id            uuid not null references public.organisations(id),
  branch_id         uuid not null references public.branches(id),
  service_entry_id  uuid not null unique references public.service_entries(id),
  service_id        uuid not null references public.services(id),
  performed_by      uuid not null references public.employees(id),
  variant           text not null default 'standard',
  standard_cost     numeric(12,2) not null default 0,
  actual_cost       numeric(12,2) not null default 0,
  variance_cost     numeric(12,2) not null default 0,
  variance_pct      numeric(8,2),
  flagged           boolean not null default false,
  review_status     text not null default 'not_required'
                    check (review_status in ('not_required', 'pending', 'accepted', 'investigate')),
  review_note       text,
  reviewed_by       uuid references public.profiles(id),
  reviewed_at       timestamptz,
  business_date     date not null,
  created_by        uuid default auth.uid(),
  created_at        timestamptz not null default now()
);
create index service_consumptions_branch_date_idx on public.service_consumptions (branch_id, business_date);
create index service_consumptions_review_idx on public.service_consumptions (review_status) where review_status = 'pending';

create table public.service_consumption_lines (
  id              uuid primary key default gen_random_uuid(),
  consumption_id  uuid not null references public.service_consumptions(id),
  product_id      uuid not null references public.products(id),
  standard_qty    numeric(14,3) not null default 0 check (standard_qty >= 0),
  actual_qty      numeric(14,3) not null default 0 check (actual_qty >= 0),
  unit_cost       numeric(12,4) not null,
  standard_cost   numeric(12,2) not null,
  actual_cost     numeric(12,2) not null,
  unique (consumption_id, product_id)
);

-- Duplicate-safe service logging: the form's one-time key
alter table public.service_entries add column client_key text;
create unique index service_entries_client_key_uniq on public.service_entries (org_id, client_key) where client_key is not null;

-- ---------- Wastage and retail ----------
create table public.wastage_records (
  id            uuid primary key default gen_random_uuid(),
  org_id        uuid not null references public.organisations(id),
  branch_id     uuid not null references public.branches(id),
  product_id    uuid not null references public.products(id),
  batch_id      uuid references public.stock_batches(id),
  quantity      numeric(14,3) not null check (quantity > 0),
  reason        text not null check (reason in ('expired', 'damaged', 'spillage', 'contaminated', 'transit_loss', 'other')),
  value         numeric(14,2) not null,
  note          text,
  business_date date not null,
  client_key    text,
  recorded_by   uuid default auth.uid(),
  created_at    timestamptz not null default now()
);
create unique index wastage_client_key_uniq on public.wastage_records (org_id, client_key) where client_key is not null;

create table public.retail_sales (
  id            uuid primary key default gen_random_uuid(),
  org_id        uuid not null references public.organisations(id),
  branch_id     uuid not null references public.branches(id),
  product_id    uuid not null references public.products(id),
  customer_id   uuid references public.customers(id),
  packs         numeric(10,2) not null check (packs > 0),
  quantity      numeric(14,3) not null check (quantity > 0),
  unit_price    numeric(12,2) not null check (unit_price >= 0),   -- per pack, GST inclusive
  amount        numeric(12,2) not null,
  cost          numeric(14,2) not null,
  method        public.payment_method not null,
  business_date date not null,
  client_key    text,
  sold_by       uuid default auth.uid(),
  created_at    timestamptz not null default now()
);
create unique index retail_client_key_uniq on public.retail_sales (org_id, client_key) where client_key is not null;

-- ---------- Physical audits ----------
create table public.stock_audits (
  id           uuid primary key default gen_random_uuid(),
  org_id       uuid not null references public.organisations(id),
  audit_no     text not null,
  branch_id    uuid not null references public.branches(id),
  category     text,
  status       text not null default 'counting' check (status in ('counting', 'submitted', 'approved', 'rejected')),
  started_by   uuid default auth.uid(),
  started_at   timestamptz not null default now(),
  submitted_at timestamptz,
  reviewed_by  uuid,
  reviewed_at  timestamptz,
  note         text,
  unique (org_id, audit_no)
);
create table public.stock_audit_lines (
  id          uuid primary key default gen_random_uuid(),
  audit_id    uuid not null references public.stock_audits(id),
  product_id  uuid not null references public.products(id),
  system_qty  numeric(14,3) not null,
  counted_qty numeric(14,3) check (counted_qty >= 0),
  unit_cost   numeric(12,4) not null,
  unique (audit_id, product_id)
);

-- ---------- Inter-branch transfers ----------
create table public.stock_transfers (
  id             uuid primary key default gen_random_uuid(),
  org_id         uuid not null references public.organisations(id),
  transfer_no    text not null,
  from_branch    uuid not null references public.branches(id),
  to_branch      uuid not null references public.branches(id),
  status         text not null default 'requested'
                 check (status in ('requested', 'approved', 'in_transit', 'received', 'rejected', 'cancelled')),
  source         text not null default 'manual' check (source in ('manual', 'recommendation')),
  note           text,
  requested_by   uuid default auth.uid(),
  requested_at   timestamptz not null default now(),
  approved_by    uuid,
  approved_at    timestamptz,
  dispatched_at  timestamptz,
  received_at    timestamptz,
  client_key     text,
  constraint transfer_distinct_branches check (from_branch <> to_branch),
  unique (org_id, transfer_no)
);
create unique index transfer_client_key_uniq on public.stock_transfers (org_id, client_key) where client_key is not null;
create table public.stock_transfer_lines (
  id                uuid primary key default gen_random_uuid(),
  transfer_id       uuid not null references public.stock_transfers(id),
  product_id        uuid not null references public.products(id),
  quantity          numeric(14,3) not null check (quantity > 0),
  dispatched_qty    numeric(14,3),
  received_qty      numeric(14,3),
  unit_cost         numeric(12,4),
  expiry_date       date,
  unique (transfer_id, product_id),
  constraint transfer_received_within check (received_qty is null or received_qty <= dispatched_qty)
);

-- ---------- Procurement ----------
create table public.supplier_prices (
  supplier_id     uuid not null references public.suppliers(id),
  product_id      uuid not null references public.products(id),
  price_per_pack  numeric(12,2) not null check (price_per_pack > 0),
  lead_time_days  int not null default 3 check (lead_time_days >= 0),
  min_order_packs int not null default 1 check (min_order_packs >= 1),
  valid_from      date not null default current_date,
  primary key (supplier_id, product_id)
);

create table public.purchase_requisitions (
  id             uuid primary key default gen_random_uuid(),
  org_id         uuid not null references public.organisations(id),
  requisition_no text not null,
  branch_id      uuid not null references public.branches(id),
  status         text not null default 'submitted' check (status in ('submitted', 'approved', 'rejected', 'converted')),
  source         text not null default 'manual' check (source in ('manual', 'recommendation')),
  reason         text,
  requested_by   uuid default auth.uid(),
  requested_at   timestamptz not null default now(),
  reviewed_by    uuid,
  reviewed_at    timestamptz,
  review_note    text,
  client_key     text,
  unique (org_id, requisition_no)
);
create unique index requisition_client_key_uniq on public.purchase_requisitions (org_id, client_key) where client_key is not null;
create table public.purchase_requisition_lines (
  id                   uuid primary key default gen_random_uuid(),
  requisition_id       uuid not null references public.purchase_requisitions(id),
  product_id           uuid not null references public.products(id),
  packs                numeric(10,2) not null check (packs > 0),
  available_elsewhere  numeric(14,3) not null default 0,   -- stock above max at other branches when raised
  est_price_per_pack   numeric(12,2),
  supplier_id          uuid references public.suppliers(id),
  unique (requisition_id, product_id)
);

create table public.purchase_orders (
  id                 uuid primary key default gen_random_uuid(),
  org_id             uuid not null references public.organisations(id),
  po_no              text not null,
  branch_id          uuid not null references public.branches(id),
  supplier_id        uuid not null references public.suppliers(id),
  requisition_id     uuid references public.purchase_requisitions(id),
  status             text not null default 'issued'
                     check (status in ('issued', 'partially_received', 'received', 'cancelled', 'closed')),
  order_date         date not null,
  expected_date      date,
  payment_terms_days int not null,
  total              numeric(14,2) not null default 0,
  approved_by        uuid default auth.uid(),
  created_at         timestamptz not null default now(),
  note               text,
  client_key         text,
  unique (org_id, po_no)
);
create unique index po_client_key_uniq on public.purchase_orders (org_id, client_key) where client_key is not null;
create index purchase_orders_status_idx on public.purchase_orders (status);
create table public.purchase_order_lines (
  id              uuid primary key default gen_random_uuid(),
  po_id           uuid not null references public.purchase_orders(id),
  product_id      uuid not null references public.products(id),
  packs           numeric(10,2) not null check (packs > 0),
  price_per_pack  numeric(12,2) not null check (price_per_pack >= 0),
  received_packs  numeric(10,2) not null default 0 check (received_packs >= 0),
  unique (po_id, product_id),
  constraint po_received_within check (received_packs <= packs)
);

create table public.goods_receipts (
  id                  uuid primary key default gen_random_uuid(),
  org_id              uuid not null references public.organisations(id),
  grn_no              text not null,
  po_id               uuid not null references public.purchase_orders(id),
  branch_id           uuid not null references public.branches(id),
  received_on         date not null,
  supplier_invoice_no text,
  value               numeric(14,2) not null default 0,
  note                text,
  received_by         uuid default auth.uid(),
  created_at          timestamptz not null default now(),
  client_key          text,
  unique (org_id, grn_no)
);
create unique index grn_client_key_uniq on public.goods_receipts (org_id, client_key) where client_key is not null;
create table public.goods_receipt_lines (
  id           uuid primary key default gen_random_uuid(),
  grn_id       uuid not null references public.goods_receipts(id),
  po_line_id   uuid not null references public.purchase_order_lines(id),
  product_id   uuid not null references public.products(id),
  packs        numeric(10,2) not null check (packs > 0),
  quantity     numeric(14,3) not null check (quantity > 0),
  unit_cost    numeric(12,4) not null,
  batch_id     uuid references public.stock_batches(id),
  batch_no     text,
  expiry_date  date
);

create table public.supplier_invoices (
  id            uuid primary key default gen_random_uuid(),
  org_id        uuid not null references public.organisations(id),
  supplier_id   uuid not null references public.suppliers(id),
  po_id         uuid not null references public.purchase_orders(id),
  invoice_no    text not null,
  invoice_date  date not null,
  due_date      date not null,
  amount        numeric(14,2) not null check (amount >= 0),
  received_value numeric(14,2) not null,
  difference    numeric(14,2) not null,
  status        text not null check (status in ('matched', 'mismatch', 'paid')),
  paid_on       date,
  recorded_by   uuid default auth.uid(),
  created_at    timestamptz not null default now(),
  unique (supplier_id, invoice_no)
);

-- =====================================================================
-- Internal helpers (private schema: not reachable through the API)
-- =====================================================================
create or replace function private.next_doc_no(p_org uuid, p_prefix text) returns text
language plpgsql security definer set search_path = public as $$
declare v_period text := to_char(private.ist_date(now()), 'YYMM'); v_no int;
begin
  insert into public.doc_counters (org_id, prefix, period, last_no) values (p_org, p_prefix, v_period, 1)
  on conflict (org_id, prefix, period) do update set last_no = public.doc_counters.last_no + 1
  returning last_no into v_no;
  return p_prefix || '-' || v_period || '-' || lpad(v_no::text, 4, '0');
end $$;

-- Converts a quantity in any unit (or the product's purchase unit) into the product's own unit
create or replace function private.to_product_qty(p_product uuid, p_qty numeric, p_unit text default null) returns numeric
language plpgsql stable security definer set search_path = public as $$
declare p public.products; uf public.units; ut public.units;
begin
  select * into p from public.products where id = p_product;
  if not found then raise exception 'Unknown product'; end if;
  if p_qty is null then raise exception 'Quantity is required'; end if;
  if p_unit is null or p_unit = '' or p_unit = p.unit then return p_qty; end if;
  if p_unit in (p.purchase_unit, 'pack') then return round(p_qty * p.pack_size, 3); end if;
  select * into uf from public.units where code = p_unit;
  select * into ut from public.units where code = p.unit;
  if uf.code is null then raise exception 'Unknown unit %', p_unit; end if;
  if uf.dimension <> ut.dimension then
    raise exception 'Cannot convert % to % for %', p_unit, p.unit, p.name;
  end if;
  return round(p_qty * uf.factor / ut.factor, 3);
end $$;

-- Posts one stock change. Inbound creates a batch and re-weights the average
-- cost; outbound draws from batches first-expiry-first-out at average cost.
-- Returns the absolute value posted. The only writer of stock_movements.
create or replace function private.post_movement(
  p_org uuid, p_branch uuid, p_product uuid, p_type public.movement_type, p_qty numeric,
  p_date date, p_ref_type text, p_ref_id uuid,
  p_unit_cost numeric default null, p_note text default null,
  p_batch_no text default null, p_expiry date default null, p_batch_id uuid default null,
  p_at timestamptz default null
) returns numeric
language plpgsql security definer set search_path = public as $$
declare
  s public.branch_stock;
  v_cost numeric; v_avg numeric; v_bal numeric; v_left numeric; v_take numeric;
  v_value numeric := 0; v_batch uuid; v_allow boolean; b record; v_name text; v_unit text;
  v_at timestamptz := coalesce(p_at, now());
begin
  if p_qty is null or p_qty = 0 then return 0; end if;
  insert into public.branch_stock (branch_id, product_id, quantity, avg_cost)
  select p_branch, p_product, 0, p.unit_cost from public.products p where p.id = p_product and p.org_id = p_org
  on conflict do nothing;
  select * into s from public.branch_stock where branch_id = p_branch and product_id = p_product for update;
  if not found then raise exception 'Unknown product for this organisation'; end if;

  if p_qty > 0 then
    v_cost := coalesce(p_unit_cost, nullif(s.avg_cost, 0), (select unit_cost from public.products where id = p_product));
    v_avg := case when s.quantity > 0 then (s.quantity * s.avg_cost + p_qty * v_cost) / (s.quantity + p_qty) else v_cost end;
    v_bal := s.quantity + p_qty;
    insert into public.stock_batches (org_id, branch_id, product_id, batch_no, expiry_date, received_on,
                                      qty_received, qty_remaining, unit_cost, source)
    values (p_org, p_branch, p_product,
            coalesce(nullif(trim(p_batch_no), ''), 'B' || to_char(p_date, 'YYMMDD') || '-' || upper(substr(md5(random()::text), 1, 4))),
            p_expiry, p_date, p_qty, p_qty, v_cost,
            case p_type when 'opening' then 'opening' when 'receipt' then 'receipt' when 'transfer_in' then 'transfer' else 'adjustment' end)
    returning id into v_batch;
    insert into public.stock_movements (org_id, branch_id, product_id, batch_id, movement_type, quantity, unit_cost, value,
                                        balance_after, business_date, ref_type, ref_id, note, created_at)
    values (p_org, p_branch, p_product, v_batch, p_type, p_qty, v_cost, round(p_qty * v_cost, 2),
            v_bal, p_date, p_ref_type, p_ref_id, p_note, v_at);
    update public.branch_stock set quantity = v_bal, avg_cost = round(v_avg, 4), updated_at = v_at
     where branch_id = p_branch and product_id = p_product;
    return round(p_qty * v_cost, 2);
  end if;

  -- Outbound
  select allow_negative_stock into v_allow from public.inventory_settings where org_id = p_org;
  if s.quantity + p_qty < 0 and not coalesce(v_allow, false) then
    select name, unit into v_name, v_unit from public.products where id = p_product;
    raise exception 'Not enough stock of %: % % available, % % needed', v_name,
      trim(to_char(s.quantity, 'FM999999990.###')), v_unit, trim(to_char(-p_qty, 'FM999999990.###')), v_unit
      using errcode = 'P0001';
  end if;
  v_cost := s.avg_cost;
  v_left := -p_qty;
  v_bal := s.quantity;
  for b in select id, qty_remaining from public.stock_batches
            where branch_id = p_branch and product_id = p_product and qty_remaining > 0
              and (p_batch_id is null or id = p_batch_id)
            order by expiry_date nulls last, received_on, created_at
            for update
  loop
    exit when v_left <= 0;
    v_take := least(v_left, b.qty_remaining);
    update public.stock_batches set qty_remaining = qty_remaining - v_take where id = b.id;
    v_bal := v_bal - v_take;
    insert into public.stock_movements (org_id, branch_id, product_id, batch_id, movement_type, quantity, unit_cost, value,
                                        balance_after, business_date, ref_type, ref_id, note, created_at)
    values (p_org, p_branch, p_product, b.id, p_type, -v_take, v_cost, -round(v_take * v_cost, 2),
            v_bal, p_date, p_ref_type, p_ref_id, p_note, v_at);
    v_value := v_value + round(v_take * v_cost, 2);
    v_left := v_left - v_take;
  end loop;
  if p_batch_id is not null and v_left > 0 then
    raise exception 'That batch does not hold enough stock' using errcode = 'P0001';
  end if;
  if v_left > 0 then   -- only reachable under the negative-stock exception policy
    v_bal := v_bal - v_left;
    insert into public.stock_movements (org_id, branch_id, product_id, batch_id, movement_type, quantity, unit_cost, value,
                                        balance_after, business_date, ref_type, ref_id, note, created_at)
    values (p_org, p_branch, p_product, null, p_type, -v_left, v_cost, -round(v_left * v_cost, 2),
            v_bal, p_date, p_ref_type, p_ref_id, coalesce(p_note, 'Posted under negative-stock exception policy'), v_at);
    v_value := v_value + round(v_left * v_cost, 2);
  end if;
  update public.branch_stock set quantity = v_bal, updated_at = v_at where branch_id = p_branch and product_id = p_product;
  return v_value;
end $$;

-- Records material use for one service entry. Idempotent: a second call for
-- the same entry returns the first record and moves no stock.
-- p_lines: [{"product_id": uuid, "quantity": n, "unit": "g"}]; null = use the standard BOM.
create or replace function private.record_consumption(
  p_entry uuid, p_variant text default 'standard', p_lines jsonb default null, p_at timestamptz default null
) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  e public.service_entries; v_id uuid; v_variant text; v_date date; v_threshold numeric;
  l record; v_std numeric := 0; v_act numeric := 0; v_cost numeric; v_avg numeric; v_pct numeric;
begin
  select * into e from public.service_entries where id = p_entry;
  if not found then raise exception 'Service entry not found'; end if;
  select id into v_id from public.service_consumptions where service_entry_id = p_entry;
  if v_id is not null then return v_id; end if;

  v_variant := coalesce(nullif(p_variant, ''), 'standard');
  if not exists (select 1 from public.service_bom where service_id = e.service_id and variant = v_variant) then
    v_variant := 'standard';
  end if;
  v_date := private.ist_date(e.performed_at);

  insert into public.service_consumptions (org_id, branch_id, service_entry_id, service_id, performed_by, variant, business_date, created_at)
  values (e.org_id, e.branch_id, e.id, e.service_id, e.performed_by, v_variant, v_date, coalesce(p_at, now()))
  on conflict (service_entry_id) do nothing
  returning id into v_id;
  if v_id is null then   -- a concurrent call won the race
    select id into v_id from public.service_consumptions where service_entry_id = p_entry;
    return v_id;
  end if;

  for l in
    with std as (
      select product_id, quantity from public.service_bom where service_id = e.service_id and variant = v_variant
    ), act as (
      select (x->>'product_id')::uuid as product_id,
             sum(private.to_product_qty((x->>'product_id')::uuid, (x->>'quantity')::numeric, x->>'unit')) as quantity
        from jsonb_array_elements(coalesce(p_lines, '[]'::jsonb)) x
       group by 1
    )
    select coalesce(std.product_id, act.product_id) as product_id,
           coalesce(std.quantity, 0) as std_qty,
           case when p_lines is null then coalesce(std.quantity, 0) else coalesce(act.quantity, 0) end as act_qty
      from std full join act on act.product_id = std.product_id
  loop
    if l.act_qty < 0 then raise exception 'Quantities cannot be negative'; end if;
    if not exists (select 1 from public.products where id = l.product_id and org_id = e.org_id) then
      raise exception 'Unknown product';
    end if;
    select coalesce((select avg_cost from public.branch_stock where branch_id = e.branch_id and product_id = l.product_id),
                    (select unit_cost from public.products where id = l.product_id)) into v_avg;
    v_cost := case when l.act_qty > 0
                   then private.post_movement(e.org_id, e.branch_id, l.product_id, 'consumption', -l.act_qty, v_date,
                                              'service_consumption', v_id, null, null, null, null, null, p_at)
                   else 0 end;
    insert into public.service_consumption_lines (consumption_id, product_id, standard_qty, actual_qty, unit_cost, standard_cost, actual_cost)
    values (v_id, l.product_id, l.std_qty, l.act_qty, v_avg, round(l.std_qty * v_avg, 2), v_cost);
    v_std := v_std + round(l.std_qty * v_avg, 2);
    v_act := v_act + v_cost;
  end loop;

  select variance_threshold_pct into v_threshold from public.inventory_settings where org_id = e.org_id;
  v_pct := case when v_std > 0 then round((v_act - v_std) / v_std * 100, 2) end;
  update public.service_consumptions
     set standard_cost = v_std, actual_cost = v_act, variance_cost = v_act - v_std, variance_pct = v_pct,
         flagged = (v_pct is not null and abs(v_pct) > coalesce(v_threshold, 15)) or (v_std = 0 and v_act > 0),
         review_status = case when (v_pct is not null and abs(v_pct) > coalesce(v_threshold, 15)) or (v_std = 0 and v_act > 0)
                              then 'pending' else 'not_required' end
   where id = v_id;
  return v_id;
end $$;

create or replace function private.require_branch_role(p_branch uuid, variadic p_roles text[]) returns void
language plpgsql stable security definer set search_path = public as $$
begin
  perform private.require_role(variadic p_roles);
  perform private.require_branch(p_branch);
end $$;

-- =====================================================================
-- Public API: service consumption
-- =====================================================================

-- Logs a completed service and its material use in one transaction.
-- A repeated submission with the same client key returns the first result.
create or replace function public.complete_service(
  p_service uuid, p_amount numeric, p_visit uuid default null, p_customer_phone text default null,
  p_performed_by uuid default null, p_variant text default 'standard', p_lines jsonb default null,
  p_client_key text default null
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := private.current_org_id(); v_role text := private.current_app_role()::text;
  v_emp uuid := private.current_employee_id(); v_branch uuid; v_customer uuid; v_entry uuid;
  v_performer uuid; v_cons public.service_consumptions; vis public.customer_visits;
begin
  perform private.require_role('employee', 'manager', 'owner');
  if p_client_key is not null and length(p_client_key) not between 8 and 120 then
    raise exception 'Invalid submission key';
  end if;
  if p_client_key is not null then
    select id into v_entry from public.service_entries where org_id = v_org and client_key = p_client_key;
    if v_entry is not null then
      select * into v_cons from public.service_consumptions where service_entry_id = v_entry;
      return jsonb_build_object('entry_id', v_entry, 'consumption_id', v_cons.id, 'material_cost', v_cons.actual_cost,
                                'flagged', v_cons.flagged, 'replay', true);
    end if;
  end if;
  if p_amount is null or p_amount < 0 or p_amount > 500000 then raise exception 'Enter a valid amount'; end if;

  if p_visit is not null then
    select * into vis from public.customer_visits where id = p_visit and org_id = v_org;
    if not found then raise exception 'That visit was not found'; end if;
    v_branch := vis.branch_id; v_customer := vis.customer_id;
  else
    select id into v_customer from public.customers where org_id = v_org and phone = p_customer_phone;
    if v_customer is null then raise exception 'No customer with that mobile number. Ask reception to check them in first.'; end if;
    select branch_id into v_branch from public.user_branch_access where user_id = auth.uid() order by branch_id limit 1;
  end if;
  perform private.require_branch(v_branch);

  v_performer := case when v_role = 'employee' then v_emp else coalesce(p_performed_by, v_emp) end;
  if v_performer is null then raise exception 'Choose who performed the service'; end if;
  if not exists (select 1 from public.employees where id = v_performer and branch_id = v_branch and active) and v_role = 'employee' then
    raise exception 'You can only log services at your own branch';
  end if;

  insert into public.service_entries (org_id, branch_id, visit_id, customer_id, service_id, performed_by, logged_by,
                                      proposed_amount, client_key)
  values (v_org, v_branch, p_visit, v_customer, p_service, v_performer, auth.uid(), round(p_amount, 2), p_client_key)
  returning id into v_entry;

  perform private.record_consumption(v_entry, p_variant, p_lines);
  select * into v_cons from public.service_consumptions where service_entry_id = v_entry;
  perform private.audit(v_org, 'service.completed', 'service_entry', v_entry,
    jsonb_build_object('material_cost', v_cons.actual_cost, 'variance_pct', v_cons.variance_pct, 'variant', v_cons.variant));
  return jsonb_build_object('entry_id', v_entry, 'consumption_id', v_cons.id, 'material_cost', v_cons.actual_cost,
                            'flagged', v_cons.flagged, 'replay', false);
end $$;

-- Records material use for a service logged earlier (by the stylist or a manager)
create or replace function public.record_service_consumption(p_entry uuid, p_variant text default 'standard', p_lines jsonb default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare e public.service_entries; v_id uuid; v_existing boolean; c public.service_consumptions;
begin
  select * into e from public.service_entries where id = p_entry and org_id = private.current_org_id();
  if not found then raise exception 'Service entry not found'; end if;
  perform private.require_branch_role(e.branch_id, 'employee', 'manager', 'owner');
  if private.current_app_role() = 'employee' and e.performed_by <> private.current_employee_id() then
    raise exception 'You can only record materials for your own services' using errcode = '42501';
  end if;
  if e.status = 'rejected' then raise exception 'This service was rejected'; end if;
  v_existing := exists (select 1 from public.service_consumptions where service_entry_id = p_entry);
  v_id := private.record_consumption(p_entry, p_variant, p_lines);
  select * into c from public.service_consumptions where id = v_id;
  if not v_existing then
    perform private.audit(e.org_id, 'consumption.recorded', 'service_consumption', v_id,
      jsonb_build_object('entry', p_entry, 'actual_cost', c.actual_cost, 'variance_pct', c.variance_pct));
  end if;
  return jsonb_build_object('consumption_id', v_id, 'material_cost', c.actual_cost, 'flagged', c.flagged, 'replay', v_existing);
end $$;

create or replace function public.review_consumption(p_id uuid, p_decision text, p_note text default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare c public.service_consumptions;
begin
  select * into c from public.service_consumptions where id = p_id and org_id = private.current_org_id() for update;
  if not found then raise exception 'Consumption record not found'; end if;
  perform private.require_branch_role(c.branch_id, 'manager', 'owner');
  if p_decision not in ('accepted', 'investigate') then raise exception 'Choose accept or investigate'; end if;
  if p_decision = 'investigate' and coalesce(trim(p_note), '') = '' then raise exception 'Add a note for the investigation'; end if;
  update public.service_consumptions set review_status = p_decision, review_note = p_note,
         reviewed_by = auth.uid(), reviewed_at = now() where id = p_id;
  perform private.audit(c.org_id, 'consumption.' || p_decision, 'service_consumption', p_id, jsonb_build_object('note', p_note));
  return jsonb_build_object('id', p_id, 'review_status', p_decision);
end $$;

-- =====================================================================
-- Public API: wastage, retail sale, stock levels, settings, BOM
-- =====================================================================
create or replace function public.record_wastage(
  p_branch uuid, p_product uuid, p_quantity numeric, p_unit text default null, p_reason text default 'damaged',
  p_batch uuid default null, p_note text default null, p_client_key text default null
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v_id uuid; v_qty numeric; v_value numeric; w public.wastage_records;
begin
  perform private.require_branch_role(p_branch, 'manager', 'owner');
  if p_client_key is not null then
    select * into w from public.wastage_records where org_id = v_org and client_key = p_client_key;
    if found then return jsonb_build_object('id', w.id, 'value', w.value, 'replay', true); end if;
  end if;
  if p_reason not in ('expired', 'damaged', 'spillage', 'contaminated', 'transit_loss', 'other') then
    raise exception 'Choose a wastage reason';
  end if;
  if p_reason = 'other' and coalesce(trim(p_note), '') = '' then raise exception 'Describe the reason'; end if;
  if not exists (select 1 from public.products where id = p_product and org_id = v_org) then raise exception 'Unknown product'; end if;
  if p_batch is not null and not exists (select 1 from public.stock_batches where id = p_batch and branch_id = p_branch and product_id = p_product) then
    raise exception 'That batch does not belong to this product and branch';
  end if;
  v_qty := private.to_product_qty(p_product, p_quantity, p_unit);
  if v_qty <= 0 then raise exception 'Quantity must be more than zero'; end if;
  v_id := gen_random_uuid();
  v_value := private.post_movement(v_org, p_branch, p_product, 'wastage', -v_qty, private.ist_date(now()),
                                   'wastage', v_id, null, p_reason || coalesce(': ' || p_note, ''), null, null, p_batch);
  insert into public.wastage_records (id, org_id, branch_id, product_id, batch_id, quantity, reason, value, note, business_date, client_key)
  values (v_id, v_org, p_branch, p_product, p_batch, v_qty, p_reason, v_value, p_note, private.ist_date(now()), p_client_key);
  perform private.audit(v_org, 'stock.wastage', 'wastage_record', v_id,
    jsonb_build_object('product', p_product, 'quantity', v_qty, 'reason', p_reason, 'value', v_value));
  return jsonb_build_object('id', v_id, 'value', v_value, 'replay', false);
end $$;

create or replace function public.record_retail_sale(
  p_branch uuid, p_product uuid, p_packs numeric, p_method public.payment_method,
  p_unit_price numeric default null, p_customer uuid default null, p_client_key text default null
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); p public.products; v_id uuid; v_cost numeric; v_price numeric; r public.retail_sales;
begin
  perform private.require_branch_role(p_branch, 'manager', 'owner', 'receptionist');
  if p_client_key is not null then
    select * into r from public.retail_sales where org_id = v_org and client_key = p_client_key;
    if found then return jsonb_build_object('id', r.id, 'amount', r.amount, 'replay', true); end if;
  end if;
  select * into p from public.products where id = p_product and org_id = v_org;
  if not found then raise exception 'Unknown product'; end if;
  if p.retail_price is null then raise exception '% is not sold over the counter', p.name; end if;
  if p_packs is null or p_packs <= 0 or p_packs <> trunc(p_packs) then raise exception 'Enter a whole number of packs'; end if;
  v_price := coalesce(p_unit_price, p.retail_price);
  if v_price < 0 then raise exception 'Price cannot be negative'; end if;
  v_id := gen_random_uuid();
  v_cost := private.post_movement(v_org, p_branch, p_product, 'retail_sale', -(p_packs * p.pack_size), private.ist_date(now()),
                                  'retail_sale', v_id);
  insert into public.retail_sales (id, org_id, branch_id, product_id, customer_id, packs, quantity, unit_price, amount, cost,
                                   method, business_date, client_key)
  values (v_id, v_org, p_branch, p_product, p_customer, p_packs, p_packs * p.pack_size, v_price, round(p_packs * v_price, 2),
          v_cost, p_method, private.ist_date(now()), p_client_key);
  perform private.audit(v_org, 'stock.retail_sale', 'retail_sale', v_id,
    jsonb_build_object('product', p_product, 'packs', p_packs, 'amount', round(p_packs * v_price, 2)));
  return jsonb_build_object('id', v_id, 'amount', round(p_packs * v_price, 2), 'cost', v_cost, 'replay', false);
end $$;

create or replace function public.set_stock_levels(p_branch uuid, p_product uuid, p_min numeric, p_max numeric)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id();
begin
  perform private.require_branch_role(p_branch, 'manager', 'owner');
  if p_min is null or p_max is null or p_min < 0 or p_max < p_min then
    raise exception 'Maximum must be at least the minimum, and neither can be negative';
  end if;
  if not exists (select 1 from public.products where id = p_product and org_id = v_org) then raise exception 'Unknown product'; end if;
  insert into public.branch_stock (branch_id, product_id, quantity, min_level, max_level, avg_cost)
  select p_branch, p_product, 0, p_min, p_max, unit_cost from public.products where id = p_product
  on conflict (branch_id, product_id) do update set min_level = p_min, max_level = p_max, updated_at = now();
  perform private.audit(v_org, 'stock.levels', 'branch_stock', p_product,
    jsonb_build_object('branch', p_branch, 'min', p_min, 'max', p_max));
  return jsonb_build_object('product_id', p_product, 'min_level', p_min, 'max_level', p_max);
end $$;

create or replace function public.update_inventory_settings(
  p_allow_negative boolean, p_variance_threshold numeric, p_expiry_alert_days int
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id();
begin
  perform private.require_role('owner');
  update public.inventory_settings
     set allow_negative_stock = p_allow_negative, variance_threshold_pct = p_variance_threshold,
         expiry_alert_days = p_expiry_alert_days, updated_at = now()
   where org_id = v_org;
  perform private.audit(v_org, 'inventory.settings', 'inventory_settings', v_org,
    jsonb_build_object('allow_negative_stock', p_allow_negative, 'variance_threshold_pct', p_variance_threshold,
                       'expiry_alert_days', p_expiry_alert_days));
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.set_bom_line(p_service uuid, p_variant text, p_product uuid, p_quantity numeric, p_unit text default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v_qty numeric;
begin
  perform private.require_role('owner');
  if not exists (select 1 from public.services where id = p_service and org_id = v_org) then raise exception 'Unknown service'; end if;
  if not exists (select 1 from public.products where id = p_product and org_id = v_org) then raise exception 'Unknown product'; end if;
  if coalesce(p_quantity, 0) = 0 then
    delete from public.service_bom where service_id = p_service and variant = coalesce(p_variant, 'standard') and product_id = p_product;
    v_qty := 0;
  else
    v_qty := private.to_product_qty(p_product, p_quantity, p_unit);
    if v_qty < 0 then raise exception 'Quantity cannot be negative'; end if;
    insert into public.service_bom (service_id, variant, product_id, quantity)
    values (p_service, coalesce(p_variant, 'standard'), p_product, v_qty)
    on conflict (service_id, variant, product_id) do update set quantity = excluded.quantity;
  end if;
  perform private.audit(v_org, 'bom.updated', 'service', p_service,
    jsonb_build_object('variant', p_variant, 'product', p_product, 'quantity', v_qty));
  return jsonb_build_object('quantity', v_qty);
end $$;

-- =====================================================================
-- Public API: physical stock audit
-- =====================================================================
create or replace function public.start_stock_audit(p_branch uuid, p_category text default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v_id uuid; v_no text; v_lines int;
begin
  perform private.require_branch_role(p_branch, 'manager', 'owner');
  if exists (select 1 from public.stock_audits where branch_id = p_branch and status in ('counting', 'submitted')) then
    raise exception 'Finish the stock audit already in progress at this branch first';
  end if;
  v_no := private.next_doc_no(v_org, 'AUD');
  insert into public.stock_audits (org_id, audit_no, branch_id, category) values (v_org, v_no, p_branch, p_category)
  returning id into v_id;
  insert into public.stock_audit_lines (audit_id, product_id, system_qty, unit_cost)
  select v_id, s.product_id, s.quantity, s.avg_cost
    from public.branch_stock s join public.products p on p.id = s.product_id
   where s.branch_id = p_branch and p.active and (p_category is null or p.category = p_category);
  get diagnostics v_lines = row_count;
  perform private.audit(v_org, 'audit.started', 'stock_audit', v_id, jsonb_build_object('lines', v_lines, 'category', p_category));
  return jsonb_build_object('id', v_id, 'audit_no', v_no, 'lines', v_lines);
end $$;

-- p_counts: [{"product_id": uuid, "counted_qty": n}]
create or replace function public.submit_stock_audit(p_audit uuid, p_counts jsonb)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare a public.stock_audits; v_missing int;
begin
  select * into a from public.stock_audits where id = p_audit and org_id = private.current_org_id() for update;
  if not found then raise exception 'Audit not found'; end if;
  perform private.require_branch_role(a.branch_id, 'manager', 'owner');
  if a.status <> 'counting' then raise exception 'This audit has already been submitted'; end if;
  update public.stock_audit_lines l set counted_qty = (x->>'counted_qty')::numeric
    from jsonb_array_elements(p_counts) x
   where l.audit_id = p_audit and l.product_id = (x->>'product_id')::uuid;
  select count(*) into v_missing from public.stock_audit_lines where audit_id = p_audit and counted_qty is null;
  if v_missing > 0 then raise exception '% products have not been counted yet', v_missing; end if;
  update public.stock_audits set status = 'submitted', submitted_at = now() where id = p_audit;
  perform private.audit(a.org_id, 'audit.submitted', 'stock_audit', p_audit, '{}'::jsonb);
  return jsonb_build_object('id', p_audit, 'status', 'submitted');
end $$;

create or replace function public.review_stock_audit(p_audit uuid, p_decision text, p_note text default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare a public.stock_audits; l record; v_adj int := 0; v_value numeric := 0;
begin
  perform private.require_role('owner');
  select * into a from public.stock_audits where id = p_audit and org_id = private.current_org_id() for update;
  if not found then raise exception 'Audit not found'; end if;
  if a.status <> 'submitted' then raise exception 'Only submitted audits can be reviewed'; end if;
  if p_decision not in ('approved', 'rejected') then raise exception 'Choose approve or reject'; end if;
  if p_decision = 'approved' then
    for l in select * from public.stock_audit_lines where audit_id = p_audit and counted_qty <> system_qty loop
      v_value := v_value + private.post_movement(a.org_id, a.branch_id, l.product_id, 'audit_adjustment',
                   l.counted_qty - l.system_qty, private.ist_date(now()), 'stock_audit', p_audit, l.unit_cost,
                   'Physical count ' || a.audit_no) * sign(l.counted_qty - l.system_qty);
      v_adj := v_adj + 1;
    end loop;
  end if;
  update public.stock_audits set status = p_decision, reviewed_by = auth.uid(), reviewed_at = now(), note = p_note where id = p_audit;
  perform private.audit(a.org_id, 'audit.' || p_decision, 'stock_audit', p_audit,
    jsonb_build_object('adjustments', v_adj, 'net_value', v_value));
  return jsonb_build_object('id', p_audit, 'status', p_decision, 'adjustments', v_adj, 'net_value', v_value);
end $$;

-- =====================================================================
-- Public API: inter-branch transfers  (request → owner approval → dispatch → receive)
-- =====================================================================
-- p_lines: [{"product_id": uuid, "quantity": n, "unit": "g"}]
create or replace function public.request_stock_transfer(
  p_from uuid, p_to uuid, p_lines jsonb, p_note text default null, p_source text default 'manual', p_client_key text default null
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v_id uuid; v_no text; t public.stock_transfers;
begin
  perform private.require_role('manager', 'owner');
  if not (coalesce(private.has_branch_access(p_from), false) or coalesce(private.has_branch_access(p_to), false)) then
    raise exception 'You do not have access to either branch' using errcode = '42501';
  end if;
  if p_client_key is not null then
    select * into t from public.stock_transfers where org_id = v_org and client_key = p_client_key;
    if found then return jsonb_build_object('id', t.id, 'transfer_no', t.transfer_no, 'replay', true); end if;
  end if;
  if p_from = p_to then raise exception 'Choose two different branches'; end if;
  if not exists (select 1 from public.branches where id = p_from and org_id = v_org)
     or not exists (select 1 from public.branches where id = p_to and org_id = v_org) then
    raise exception 'Unknown branch';
  end if;
  if jsonb_array_length(coalesce(p_lines, '[]'::jsonb)) = 0 then raise exception 'Add at least one product'; end if;
  v_no := private.next_doc_no(v_org, 'TRF');
  insert into public.stock_transfers (org_id, transfer_no, from_branch, to_branch, note, source, client_key)
  values (v_org, v_no, p_from, p_to, p_note, coalesce(p_source, 'manual'), p_client_key) returning id into v_id;
  insert into public.stock_transfer_lines (transfer_id, product_id, quantity)
  select v_id, (x->>'product_id')::uuid,
         sum(private.to_product_qty((x->>'product_id')::uuid, (x->>'quantity')::numeric, x->>'unit'))
    from jsonb_array_elements(p_lines) x
   where exists (select 1 from public.products p where p.id = (x->>'product_id')::uuid and p.org_id = v_org)
   group by 2;
  if not exists (select 1 from public.stock_transfer_lines where transfer_id = v_id) then raise exception 'Unknown product'; end if;
  perform private.audit(v_org, 'transfer.requested', 'stock_transfer', v_id, jsonb_build_object('from', p_from, 'to', p_to));
  return jsonb_build_object('id', v_id, 'transfer_no', v_no, 'replay', false);
end $$;

create or replace function public.review_stock_transfer(p_id uuid, p_decision text, p_note text default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare t public.stock_transfers;
begin
  perform private.require_role('owner');
  select * into t from public.stock_transfers where id = p_id and org_id = private.current_org_id() for update;
  if not found then raise exception 'Transfer not found'; end if;
  if t.status <> 'requested' then raise exception 'This transfer has already been reviewed'; end if;
  if p_decision not in ('approved', 'rejected') then raise exception 'Choose approve or reject'; end if;
  update public.stock_transfers set status = p_decision, approved_by = auth.uid(), approved_at = now(),
         note = coalesce(p_note, note) where id = p_id;
  perform private.audit(t.org_id, 'transfer.' || p_decision, 'stock_transfer', p_id, jsonb_build_object('note', p_note));
  return jsonb_build_object('id', p_id, 'status', p_decision);
end $$;

create or replace function public.dispatch_stock_transfer(p_id uuid)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare t public.stock_transfers; l record; v_value numeric := 0; v_cost numeric; v_exp date;
begin
  select * into t from public.stock_transfers where id = p_id and org_id = private.current_org_id() for update;
  if not found then raise exception 'Transfer not found'; end if;
  perform private.require_branch_role(t.from_branch, 'manager', 'owner');
  if t.status <> 'approved' then raise exception 'Only approved transfers can be dispatched'; end if;
  for l in select * from public.stock_transfer_lines where transfer_id = p_id loop
    select avg_cost into v_cost from public.branch_stock where branch_id = t.from_branch and product_id = l.product_id;
    select min(expiry_date) into v_exp from public.stock_batches
     where branch_id = t.from_branch and product_id = l.product_id and qty_remaining > 0;
    v_value := v_value + private.post_movement(t.org_id, t.from_branch, l.product_id, 'transfer_out', -l.quantity,
                 private.ist_date(now()), 'stock_transfer', p_id, null, t.transfer_no);
    update public.stock_transfer_lines set dispatched_qty = l.quantity, unit_cost = coalesce(v_cost, 0), expiry_date = v_exp
     where id = l.id;
  end loop;
  update public.stock_transfers set status = 'in_transit', dispatched_at = now() where id = p_id;
  perform private.audit(t.org_id, 'transfer.dispatched', 'stock_transfer', p_id, jsonb_build_object('value', v_value));
  return jsonb_build_object('id', p_id, 'status', 'in_transit', 'value', v_value);
end $$;

-- p_lines optional: [{"product_id": uuid, "received_qty": n}] for short receipts; default = everything dispatched
create or replace function public.receive_stock_transfer(p_id uuid, p_lines jsonb default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare t public.stock_transfers; l record; v_qty numeric; v_value numeric := 0; v_short numeric := 0;
begin
  select * into t from public.stock_transfers where id = p_id and org_id = private.current_org_id() for update;
  if not found then raise exception 'Transfer not found'; end if;
  perform private.require_branch_role(t.to_branch, 'manager', 'owner');
  if t.status <> 'in_transit' then raise exception 'Only dispatched transfers can be received'; end if;
  for l in select * from public.stock_transfer_lines where transfer_id = p_id loop
    v_qty := coalesce((select (x->>'received_qty')::numeric from jsonb_array_elements(coalesce(p_lines, '[]'::jsonb)) x
                        where (x->>'product_id')::uuid = l.product_id limit 1), l.dispatched_qty);
    if v_qty < 0 or v_qty > l.dispatched_qty then raise exception 'Received quantity must be between 0 and what was sent'; end if;
    if v_qty > 0 then
      v_value := v_value + private.post_movement(t.org_id, t.to_branch, l.product_id, 'transfer_in', v_qty,
                   private.ist_date(now()), 'stock_transfer', p_id, l.unit_cost, t.transfer_no, t.transfer_no, l.expiry_date);
    end if;
    v_short := v_short + round((l.dispatched_qty - v_qty) * l.unit_cost, 2);
    update public.stock_transfer_lines set received_qty = v_qty where id = l.id;
  end loop;
  update public.stock_transfers set status = 'received', received_at = now() where id = p_id;
  perform private.audit(t.org_id, 'transfer.received', 'stock_transfer', p_id,
    jsonb_build_object('value', v_value, 'shortage_value', v_short));
  return jsonb_build_object('id', p_id, 'status', 'received', 'value', v_value, 'shortage_value', v_short);
end $$;

-- =====================================================================
-- Public API: procurement
-- =====================================================================
-- p_lines: [{"product_id": uuid, "packs": n}]
create or replace function public.create_purchase_requisition(
  p_branch uuid, p_lines jsonb, p_reason text default null, p_source text default 'manual', p_client_key text default null
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v_id uuid; v_no text; r public.purchase_requisitions;
begin
  perform private.require_branch_role(p_branch, 'manager', 'owner');
  if p_client_key is not null then
    select * into r from public.purchase_requisitions where org_id = v_org and client_key = p_client_key;
    if found then return jsonb_build_object('id', r.id, 'requisition_no', r.requisition_no, 'replay', true); end if;
  end if;
  if jsonb_array_length(coalesce(p_lines, '[]'::jsonb)) = 0 then raise exception 'Add at least one product'; end if;
  v_no := private.next_doc_no(v_org, 'PR');
  insert into public.purchase_requisitions (org_id, requisition_no, branch_id, reason, source, client_key)
  values (v_org, v_no, p_branch, p_reason, coalesce(p_source, 'manual'), p_client_key) returning id into v_id;
  insert into public.purchase_requisition_lines (requisition_id, product_id, packs, available_elsewhere, est_price_per_pack, supplier_id)
  select v_id, p.id, ceil(sum((x->>'packs')::numeric)),
         coalesce((select sum(greatest(s.quantity - greatest(s.max_level, s.min_level), 0)) from public.branch_stock s
                    where s.product_id = p.id and s.branch_id <> p_branch), 0),
         coalesce(sp.price_per_pack, round(p.unit_cost * p.pack_size, 2)),
         coalesce(sp.supplier_id, p.supplier_id)
    from jsonb_array_elements(p_lines) x
    join public.products p on p.id = (x->>'product_id')::uuid and p.org_id = v_org
    left join lateral (select supplier_id, price_per_pack from public.supplier_prices
                        where product_id = p.id order by price_per_pack limit 1) sp on true
   group by p.id, p.unit_cost, p.pack_size, p.supplier_id, sp.price_per_pack, sp.supplier_id
  having sum((x->>'packs')::numeric) > 0;
  if not exists (select 1 from public.purchase_requisition_lines where requisition_id = v_id) then
    raise exception 'Enter at least one pack';
  end if;
  perform private.audit(v_org, 'requisition.submitted', 'purchase_requisition', v_id, jsonb_build_object('branch', p_branch));
  return jsonb_build_object('id', v_id, 'requisition_no', v_no, 'replay', false);
end $$;

create or replace function public.review_purchase_requisition(p_id uuid, p_decision text, p_note text default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare r public.purchase_requisitions;
begin
  perform private.require_role('owner');
  select * into r from public.purchase_requisitions where id = p_id and org_id = private.current_org_id() for update;
  if not found then raise exception 'Requisition not found'; end if;
  if r.status <> 'submitted' then raise exception 'This requisition has already been reviewed'; end if;
  if p_decision not in ('approved', 'rejected') then raise exception 'Choose approve or reject'; end if;
  if p_decision = 'rejected' and coalesce(trim(p_note), '') = '' then raise exception 'Add a reason for rejecting'; end if;
  update public.purchase_requisitions set status = p_decision, reviewed_by = auth.uid(), reviewed_at = now(), review_note = p_note
   where id = p_id;
  perform private.audit(r.org_id, 'requisition.' || p_decision, 'purchase_requisition', p_id, jsonb_build_object('note', p_note));
  return jsonb_build_object('id', p_id, 'status', p_decision);
end $$;

-- Owner issues a purchase order. p_lines: [{"product_id": uuid, "packs": n, "price_per_pack": n}]
create or replace function public.create_purchase_order(
  p_branch uuid, p_supplier uuid, p_lines jsonb, p_expected date default null,
  p_requisition uuid default null, p_note text default null, p_client_key text default null
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v_id uuid; v_no text; v_terms int; o public.purchase_orders; v_total numeric;
begin
  perform private.require_role('owner');
  perform private.require_branch(p_branch);
  if p_client_key is not null then
    select * into o from public.purchase_orders where org_id = v_org and client_key = p_client_key;
    if found then return jsonb_build_object('id', o.id, 'po_no', o.po_no, 'total', o.total, 'replay', true); end if;
  end if;
  select payment_terms_days into v_terms from public.suppliers where id = p_supplier and org_id = v_org and active;
  if v_terms is null then raise exception 'Unknown or inactive supplier'; end if;
  if p_requisition is not null and not exists (
       select 1 from public.purchase_requisitions where id = p_requisition and org_id = v_org and branch_id = p_branch
          and status in ('approved', 'converted')) then
    raise exception 'The requisition must be approved before ordering';
  end if;
  if jsonb_array_length(coalesce(p_lines, '[]'::jsonb)) = 0 then raise exception 'Add at least one product'; end if;
  v_no := private.next_doc_no(v_org, 'PO');
  insert into public.purchase_orders (org_id, po_no, branch_id, supplier_id, requisition_id, order_date, expected_date,
                                      payment_terms_days, note, client_key)
  values (v_org, v_no, p_branch, p_supplier, p_requisition, private.ist_date(now()), p_expected, v_terms, p_note, p_client_key)
  returning id into v_id;
  insert into public.purchase_order_lines (po_id, product_id, packs, price_per_pack)
  select v_id, p.id, sum((x->>'packs')::numeric),
         max(coalesce((x->>'price_per_pack')::numeric,
                      (select price_per_pack from public.supplier_prices sp where sp.supplier_id = p_supplier and sp.product_id = p.id),
                      round(p.unit_cost * p.pack_size, 2)))
    from jsonb_array_elements(p_lines) x
    join public.products p on p.id = (x->>'product_id')::uuid and p.org_id = v_org
   group by p.id
  having sum((x->>'packs')::numeric) > 0;
  select coalesce(sum(round(packs * price_per_pack, 2)), 0) into v_total from public.purchase_order_lines where po_id = v_id;
  if v_total = 0 and not exists (select 1 from public.purchase_order_lines where po_id = v_id) then
    raise exception 'Enter at least one pack';
  end if;
  update public.purchase_orders set total = v_total where id = v_id;
  if p_requisition is not null then
    update public.purchase_requisitions set status = 'converted' where id = p_requisition;
  end if;
  perform private.audit(v_org, 'po.issued', 'purchase_order', v_id, jsonb_build_object('supplier', p_supplier, 'total', v_total));
  return jsonb_build_object('id', v_id, 'po_no', v_no, 'total', v_total, 'replay', false);
end $$;

-- Converts an approved requisition into one PO per cheapest supplier
create or replace function public.order_requisition(p_requisition uuid)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare r public.purchase_requisitions; s record; v_out jsonb := '[]'::jsonb; v_po jsonb;
begin
  perform private.require_role('owner');
  select * into r from public.purchase_requisitions where id = p_requisition and org_id = private.current_org_id() for update;
  if not found then raise exception 'Requisition not found'; end if;
  if r.status <> 'approved' then raise exception 'Only approved requisitions can be ordered'; end if;
  for s in
    select coalesce(l.supplier_id, p.supplier_id) as supplier_id,
           jsonb_agg(jsonb_build_object('product_id', l.product_id, 'packs', l.packs, 'price_per_pack', l.est_price_per_pack)) as lines,
           max(coalesce(sp.lead_time_days, 3)) as lead
      from public.purchase_requisition_lines l
      join public.products p on p.id = l.product_id
      left join public.supplier_prices sp on sp.supplier_id = coalesce(l.supplier_id, p.supplier_id) and sp.product_id = l.product_id
     where l.requisition_id = p_requisition
     group by 1
  loop
    if s.supplier_id is null then raise exception 'A product on this requisition has no supplier'; end if;
    v_po := public.create_purchase_order(r.branch_id, s.supplier_id, s.lines, private.ist_date(now()) + s.lead,
                                         p_requisition, 'From ' || r.requisition_no, null);
    v_out := v_out || jsonb_build_array(v_po);
  end loop;
  return jsonb_build_object('requisition', r.requisition_no, 'orders', v_out);
end $$;

create or replace function public.cancel_purchase_order(p_po uuid, p_note text)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare o public.purchase_orders;
begin
  perform private.require_role('owner');
  select * into o from public.purchase_orders where id = p_po and org_id = private.current_org_id() for update;
  if not found then raise exception 'Purchase order not found'; end if;
  if coalesce(trim(p_note), '') = '' then raise exception 'Add a reason'; end if;
  if o.status = 'issued' then
    update public.purchase_orders set status = 'cancelled', note = p_note where id = p_po;
  elsif o.status = 'partially_received' then
    update public.purchase_orders set status = 'closed', note = p_note where id = p_po;   -- short-closed
  else
    raise exception 'This order can no longer be cancelled';
  end if;
  perform private.audit(o.org_id, 'po.cancelled', 'purchase_order', p_po, jsonb_build_object('note', p_note));
  return jsonb_build_object('id', p_po, 'status', (select status from public.purchase_orders where id = p_po));
end $$;

-- Goods receipt (full or partial). p_lines: [{"po_line_id": uuid, "packs": n, "batch_no": "...", "expiry_date": "YYYY-MM-DD"}]
create or replace function public.receive_goods(
  p_po uuid, p_lines jsonb, p_supplier_invoice_no text default null, p_note text default null,
  p_client_key text default null, p_received_on date default null
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  o public.purchase_orders; g public.goods_receipts; v_id uuid; v_no text; x jsonb; pl public.purchase_order_lines;
  p public.products; v_packs numeric; v_qty numeric; v_cost numeric; v_value numeric := 0; v_date date;
  v_exp date; v_batch uuid; v_open numeric;
begin
  select * into o from public.purchase_orders where id = p_po and org_id = private.current_org_id() for update;
  if not found then raise exception 'Purchase order not found'; end if;
  perform private.require_branch_role(o.branch_id, 'manager', 'owner');
  if p_client_key is not null then
    select * into g from public.goods_receipts where org_id = o.org_id and client_key = p_client_key;
    if found then return jsonb_build_object('id', g.id, 'grn_no', g.grn_no, 'value', g.value, 'replay', true); end if;
  end if;
  if o.status not in ('issued', 'partially_received') then raise exception 'This order is not open for receiving'; end if;
  v_date := coalesce(p_received_on, private.ist_date(now()));
  v_no := private.next_doc_no(o.org_id, 'GRN');
  insert into public.goods_receipts (org_id, grn_no, po_id, branch_id, received_on, supplier_invoice_no, note, client_key)
  values (o.org_id, v_no, p_po, o.branch_id, v_date, p_supplier_invoice_no, p_note, p_client_key) returning id into v_id;

  for x in select * from jsonb_array_elements(coalesce(p_lines, '[]'::jsonb)) loop
    v_packs := (x->>'packs')::numeric;
    continue when coalesce(v_packs, 0) = 0;
    select * into pl from public.purchase_order_lines where id = (x->>'po_line_id')::uuid and po_id = p_po for update;
    if not found then raise exception 'That line is not on this order'; end if;
    if v_packs < 0 or pl.received_packs + v_packs > pl.packs then
      raise exception 'Cannot receive more than was ordered (% of % packs already received)', pl.received_packs, pl.packs;
    end if;
    select * into p from public.products where id = pl.product_id;
    v_qty := round(v_packs * p.pack_size, 3);
    v_cost := round(pl.price_per_pack / p.pack_size, 4);
    v_exp := coalesce(nullif(x->>'expiry_date', '')::date,
                      case when p.tracks_expiry then v_date + coalesce(p.shelf_life_days, 540) end);
    v_value := v_value + private.post_movement(o.org_id, o.branch_id, p.id, 'receipt', v_qty, v_date, 'goods_receipt', v_id,
                                               v_cost, v_no, x->>'batch_no', v_exp);
    select id into v_batch from public.stock_batches
     where branch_id = o.branch_id and product_id = p.id order by created_at desc limit 1;
    insert into public.goods_receipt_lines (grn_id, po_line_id, product_id, packs, quantity, unit_cost, batch_id, batch_no, expiry_date)
    values (v_id, pl.id, p.id, v_packs, v_qty, v_cost, v_batch,
            (select batch_no from public.stock_batches where id = v_batch), v_exp);
    update public.purchase_order_lines set received_packs = received_packs + v_packs where id = pl.id;
  end loop;
  if not exists (select 1 from public.goods_receipt_lines where grn_id = v_id) then raise exception 'Enter the packs received'; end if;

  update public.goods_receipts set value = v_value where id = v_id;
  select coalesce(sum(packs - received_packs), 0) into v_open from public.purchase_order_lines where po_id = p_po;
  update public.purchase_orders set status = case when v_open = 0 then 'received' else 'partially_received' end where id = p_po;
  perform private.audit(o.org_id, 'grn.posted', 'goods_receipt', v_id, jsonb_build_object('po', o.po_no, 'value', v_value));
  return jsonb_build_object('id', v_id, 'grn_no', v_no, 'value', v_value,
                            'po_status', case when v_open = 0 then 'received' else 'partially_received' end, 'replay', false);
end $$;

-- Supplier invoice against goods actually received (three-way match: PO price × GRN quantity vs invoice)
create or replace function public.record_supplier_invoice(p_po uuid, p_invoice_no text, p_invoice_date date, p_amount numeric)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare o public.purchase_orders; v_received numeric; v_diff numeric; v_status text; v_id uuid; i public.supplier_invoices;
begin
  perform private.require_role('owner', 'accountant');
  select * into o from public.purchase_orders where id = p_po and org_id = private.current_org_id();
  if not found then raise exception 'Purchase order not found'; end if;
  if coalesce(trim(p_invoice_no), '') = '' or p_amount is null or p_amount < 0 or p_invoice_date is null then
    raise exception 'Enter the invoice number, date and amount';
  end if;
  select * into i from public.supplier_invoices where supplier_id = o.supplier_id and upper(invoice_no) = upper(trim(p_invoice_no));
  if found then
    if i.po_id = p_po and i.amount = p_amount then
      return jsonb_build_object('id', i.id, 'status', i.status, 'difference', i.difference, 'replay', true);
    end if;
    raise exception 'Invoice % from this supplier is already recorded', p_invoice_no;
  end if;
  select coalesce(sum(round(l.packs * pol.price_per_pack, 2)), 0) into v_received
    from public.goods_receipt_lines l join public.goods_receipts g on g.id = l.grn_id
    join public.purchase_order_lines pol on pol.id = l.po_line_id
   where g.po_id = p_po;
  v_diff := round(p_amount - v_received, 2);
  v_status := case when abs(v_diff) <= greatest(1, v_received * 0.005) then 'matched' else 'mismatch' end;
  insert into public.supplier_invoices (org_id, supplier_id, po_id, invoice_no, invoice_date, due_date, amount, received_value, difference, status)
  values (o.org_id, o.supplier_id, p_po, trim(p_invoice_no), p_invoice_date, p_invoice_date + o.payment_terms_days,
          p_amount, v_received, v_diff, v_status)
  returning id into v_id;
  perform private.audit(o.org_id, 'supplier_invoice.' || v_status, 'supplier_invoice', v_id,
    jsonb_build_object('po', o.po_no, 'amount', p_amount, 'received_value', v_received, 'difference', v_diff));
  return jsonb_build_object('id', v_id, 'status', v_status, 'received_value', v_received, 'difference', v_diff, 'replay', false);
end $$;

create or replace function public.mark_supplier_invoice_paid(p_id uuid, p_paid_on date default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare i public.supplier_invoices;
begin
  perform private.require_role('owner', 'accountant');
  select * into i from public.supplier_invoices where id = p_id and org_id = private.current_org_id() for update;
  if not found then raise exception 'Invoice not found'; end if;
  if i.status <> 'matched' then raise exception 'Only matched invoices can be paid; resolve the difference first'; end if;
  update public.supplier_invoices set status = 'paid', paid_on = coalesce(p_paid_on, private.ist_date(now())) where id = p_id;
  perform private.audit(i.org_id, 'supplier_invoice.paid', 'supplier_invoice', p_id, '{}'::jsonb);
  return jsonb_build_object('id', p_id, 'status', 'paid');
end $$;

-- =====================================================================
-- Row-level security (read only; all writes go through the functions above)
-- =====================================================================
alter table public.inventory_settings          enable row level security;
alter table public.units                       enable row level security;
alter table public.doc_counters                enable row level security;
alter table public.stock_batches               enable row level security;
alter table public.stock_movements             enable row level security;
alter table public.service_consumptions        enable row level security;
alter table public.service_consumption_lines   enable row level security;
alter table public.wastage_records             enable row level security;
alter table public.retail_sales                enable row level security;
alter table public.stock_audits                enable row level security;
alter table public.stock_audit_lines           enable row level security;
alter table public.stock_transfers             enable row level security;
alter table public.stock_transfer_lines        enable row level security;
alter table public.supplier_prices             enable row level security;
alter table public.purchase_requisitions       enable row level security;
alter table public.purchase_requisition_lines  enable row level security;
alter table public.purchase_orders             enable row level security;
alter table public.purchase_order_lines        enable row level security;
alter table public.goods_receipts              enable row level security;
alter table public.goods_receipt_lines         enable row level security;
alter table public.supplier_invoices           enable row level security;

create policy settings_read on public.inventory_settings for select to authenticated using (org_id = private.current_org_id());
create policy units_read    on public.units for select to authenticated using (true);

-- Stock data: anyone with access to the branch (employees see their own branch)
create policy batches_read   on public.stock_batches   for select to authenticated using (private.has_branch_access(branch_id));
create policy movements_read on public.stock_movements for select to authenticated
  using (private.has_branch_access(branch_id) and private.current_app_role() <> 'employee');
create policy consumption_read on public.service_consumptions for select to authenticated
  using (org_id = private.current_org_id() and (
    performed_by = private.current_employee_id()
    or (private.current_app_role() <> 'employee' and private.has_branch_access(branch_id))));
create policy consumption_line_read on public.service_consumption_lines for select to authenticated
  using (exists (select 1 from public.service_consumptions c where c.id = consumption_id));
create policy wastage_read on public.wastage_records for select to authenticated
  using (private.has_branch_access(branch_id) and private.current_app_role() <> 'employee');
create policy retail_read on public.retail_sales for select to authenticated
  using (private.has_branch_access(branch_id) and private.current_app_role() <> 'employee');
create policy audit_doc_read on public.stock_audits for select to authenticated
  using (private.has_branch_access(branch_id) and private.current_app_role() in ('owner', 'manager', 'accountant'));
create policy audit_line_read on public.stock_audit_lines for select to authenticated
  using (exists (select 1 from public.stock_audits a where a.id = audit_id));
create policy transfer_read on public.stock_transfers for select to authenticated
  using (org_id = private.current_org_id() and private.current_app_role() in ('owner', 'manager', 'accountant')
         and (private.has_branch_access(from_branch) or private.has_branch_access(to_branch)));
create policy transfer_line_read on public.stock_transfer_lines for select to authenticated
  using (exists (select 1 from public.stock_transfers t where t.id = transfer_id));

-- Procurement: owner, accountant, and managers for their own branch
create policy supplier_price_read on public.supplier_prices for select to authenticated
  using (private.current_app_role() in ('owner', 'manager', 'accountant')
         and exists (select 1 from public.suppliers s where s.id = supplier_id and s.org_id = private.current_org_id()));
create policy requisition_read on public.purchase_requisitions for select to authenticated
  using (private.has_branch_access(branch_id) and private.current_app_role() in ('owner', 'manager', 'accountant'));
create policy requisition_line_read on public.purchase_requisition_lines for select to authenticated
  using (exists (select 1 from public.purchase_requisitions r where r.id = requisition_id));
create policy po_read on public.purchase_orders for select to authenticated
  using (private.has_branch_access(branch_id) and private.current_app_role() in ('owner', 'manager', 'accountant'));
create policy po_line_read on public.purchase_order_lines for select to authenticated
  using (exists (select 1 from public.purchase_orders o where o.id = po_id));
create policy grn_read on public.goods_receipts for select to authenticated
  using (private.has_branch_access(branch_id) and private.current_app_role() in ('owner', 'manager', 'accountant'));
create policy grn_line_read on public.goods_receipt_lines for select to authenticated
  using (exists (select 1 from public.goods_receipts g where g.id = grn_id));
create policy supplier_invoice_read on public.supplier_invoices for select to authenticated
  using (org_id = private.current_org_id() and private.current_app_role() in ('owner', 'accountant'));

-- ---------- Grants ----------
revoke all on public.inventory_settings, public.units, public.doc_counters, public.stock_batches, public.stock_movements,
  public.service_consumptions, public.service_consumption_lines, public.wastage_records, public.retail_sales,
  public.stock_audits, public.stock_audit_lines, public.stock_transfers, public.stock_transfer_lines,
  public.supplier_prices, public.purchase_requisitions, public.purchase_requisition_lines,
  public.purchase_orders, public.purchase_order_lines, public.goods_receipts, public.goods_receipt_lines,
  public.supplier_invoices from anon, authenticated;
grant select on public.inventory_settings, public.units, public.stock_batches, public.stock_movements,
  public.service_consumptions, public.service_consumption_lines, public.wastage_records, public.retail_sales,
  public.stock_audits, public.stock_audit_lines, public.stock_transfers, public.stock_transfer_lines,
  public.supplier_prices, public.purchase_requisitions, public.purchase_requisition_lines,
  public.purchase_orders, public.purchase_order_lines, public.goods_receipts, public.goods_receipt_lines,
  public.supplier_invoices to authenticated;

revoke all on all functions in schema private from public, anon;
revoke execute on function private.post_movement(uuid, uuid, uuid, public.movement_type, numeric, date, text, uuid, numeric, text, text, date, uuid, timestamptz),
  private.record_consumption(uuid, text, jsonb, timestamptz), private.next_doc_no(uuid, text),
  private.to_product_qty(uuid, numeric, text), private.forbid_change(), private.require_branch_role(uuid, text[])
  from authenticated;

revoke all on function
  public.complete_service(uuid, numeric, uuid, text, uuid, text, jsonb, text),
  public.record_service_consumption(uuid, text, jsonb), public.review_consumption(uuid, text, text),
  public.record_wastage(uuid, uuid, numeric, text, text, uuid, text, text),
  public.record_retail_sale(uuid, uuid, numeric, public.payment_method, numeric, uuid, text),
  public.set_stock_levels(uuid, uuid, numeric, numeric), public.update_inventory_settings(boolean, numeric, int),
  public.set_bom_line(uuid, text, uuid, numeric, text),
  public.start_stock_audit(uuid, text), public.submit_stock_audit(uuid, jsonb), public.review_stock_audit(uuid, text, text),
  public.request_stock_transfer(uuid, uuid, jsonb, text, text, text), public.review_stock_transfer(uuid, text, text),
  public.dispatch_stock_transfer(uuid), public.receive_stock_transfer(uuid, jsonb),
  public.create_purchase_requisition(uuid, jsonb, text, text, text), public.review_purchase_requisition(uuid, text, text),
  public.create_purchase_order(uuid, uuid, jsonb, date, uuid, text, text), public.order_requisition(uuid),
  public.cancel_purchase_order(uuid, text), public.receive_goods(uuid, jsonb, text, text, text, date),
  public.record_supplier_invoice(uuid, text, date, numeric), public.mark_supplier_invoice_paid(uuid, date)
  from public, anon;
grant execute on function
  public.complete_service(uuid, numeric, uuid, text, uuid, text, jsonb, text),
  public.record_service_consumption(uuid, text, jsonb), public.review_consumption(uuid, text, text),
  public.record_wastage(uuid, uuid, numeric, text, text, uuid, text, text),
  public.record_retail_sale(uuid, uuid, numeric, public.payment_method, numeric, uuid, text),
  public.set_stock_levels(uuid, uuid, numeric, numeric), public.update_inventory_settings(boolean, numeric, int),
  public.set_bom_line(uuid, text, uuid, numeric, text),
  public.start_stock_audit(uuid, text), public.submit_stock_audit(uuid, jsonb), public.review_stock_audit(uuid, text, text),
  public.request_stock_transfer(uuid, uuid, jsonb, text, text, text), public.review_stock_transfer(uuid, text, text),
  public.dispatch_stock_transfer(uuid), public.receive_stock_transfer(uuid, jsonb),
  public.create_purchase_requisition(uuid, jsonb, text, text, text), public.review_purchase_requisition(uuid, text, text),
  public.create_purchase_order(uuid, uuid, jsonb, date, uuid, text, text), public.order_requisition(uuid),
  public.cancel_purchase_order(uuid, text), public.receive_goods(uuid, jsonb, text, text, text, date),
  public.record_supplier_invoice(uuid, text, date, numeric), public.mark_supplier_invoice_paid(uuid, date)
  to authenticated;
