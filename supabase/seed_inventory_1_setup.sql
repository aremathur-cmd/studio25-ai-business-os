-- =====================================================================
-- Milestone 3 demo data, part 1 of 3: catalogue enrichment (SYNTHETIC)
--   * barcodes, purchase units, shelf life
--   * Ayurveda services and products
--   * bills of materials for every product-using service, with hair-length
--     and complexity variants
--   * supplier price list (primary + alternate supplier per product)
--   * branch min / max levels from planned use
-- Run once, after migrations 8–9, before parts 2 (months) and 3 (finish).
-- =====================================================================

do $$
begin
  if exists (select 1 from public.stock_movements) then
    raise exception 'Inventory demo data is already loaded (the stock ledger is not empty)';
  end if;
end $$;

-- ---------- Ayurveda ----------
insert into public.service_categories (org_id, code, name)
values ('00000000-0000-0000-0000-000000000025', 'AYUR', 'Ayurveda')
on conflict do nothing;

insert into public.services (org_id, category_id, code, name, base_price, duration_min)
select '00000000-0000-0000-0000-000000000025', c.id, v.code, v.name, v.price, v.mins
  from public.service_categories c,
       (values ('AYS', 'Shirodhara', 3500, 60), ('AYH', 'Abhyanga head & shoulder massage', 1200, 40),
               ('AYF', 'Kumkumadi Ayurvedic facial', 2800, 60), ('AYO', 'Bhringraj hair oil ritual', 1500, 45)) v(code, name, price, mins)
 where c.org_id = '00000000-0000-0000-0000-000000000025' and c.code = 'AYUR'
on conflict (org_id, code) do nothing;

update public.designations set service_categories = array_append(service_categories, 'AYUR')
 where code = 'BEA' and not ('AYUR' = any (service_categories));

insert into public.products (org_id, sku, name, brand, category, unit, pack_size, unit_cost, reorder_level, supplier_id)
select '00000000-0000-0000-0000-000000000025', v.sku, v.name, 'Brand K', 'Ayurveda', v.unit, v.pack, v.cost, v.pack,
       (select id from public.suppliers where code = 'SUP13')
  from (values ('AYU-KUM', 'Kumkumadi tailam', 'ml', 30, 15.0),
               ('AYU-BHR', 'Bhringraj hair oil', 'ml', 500, 1.6),
               ('AYU-KSB', 'Ksheerabala oil', 'ml', 500, 1.9),
               ('AYU-UBT', 'Herbal ubtan', 'g', 250, 2.2)) v(sku, name, unit, pack, cost)
on conflict (org_id, sku) do nothing;

-- ---------- Purchase units, shelf life, barcodes ----------
update public.products p set
  purchase_unit = case
    when category = 'Hair colour' then 'tube'
    when category = 'Facial kits' then 'kit'
    when category = 'Styling' then 'piece'
    when sku in ('DSP-COT500', 'DSP-COL1') then 'roll'
    when sku like 'LSH-%TRA' then 'tray'
    when sku in ('MUP-CONCEAL', 'MUP-HDPOW') then 'compact'
    when sku = 'NL-ART' then 'kit'
    when unit = 'g' and category = 'Waxing' then 'tin'
    when unit = 'g' then 'jar'
    when unit = 'ml' then 'bottle'
    when unit = 'set' then 'kit'
    else 'pack' end,
  tracks_expiry = not (category = 'Disposables' or sku in ('LSH-CLATRA', 'LSH-VOLTRA', 'NL-TIPS', 'NL-ART', 'WAX-STR')),
  shelf_life_days = case
    when category = 'Disposables' or sku in ('LSH-CLATRA', 'LSH-VOLTRA', 'NL-TIPS', 'NL-ART', 'WAX-STR') then null
    when sku = 'LSH-LASADH' then 180
    when category in ('Hair colour', 'Developer', 'Shampoo & care', 'Styling') then 1095
    when category in ('Conditioner & masks', 'Waxing', 'Nails') then 730
    when category in ('Treatments', 'Skin care', 'Makeup') then 540
    else 365 end
 where org_id = '00000000-0000-0000-0000-000000000025';

with n as (
  select id, '89012345' || lpad(row_number() over (order by sku)::text, 4, '0') as d12
    from public.products where org_id = '00000000-0000-0000-0000-000000000025'
)
update public.products p
   set barcode = n.d12 || ((10 - (
         (select sum(substr(n.d12, i, 1)::int * case when i % 2 = 0 then 3 else 1 end) from generate_series(1, 12) i) % 10)) % 10)::text
  from n where n.id = p.id and p.barcode is null;

-- ---------- Bills of materials ----------
-- Global hair colour "standard" = medium length: colour 60 g, developer 90 ml, shampoo 15 ml, mask 20 g, 1 disposable set
insert into public.service_bom (service_id, variant, product_id, quantity)
select s.id, v.variant, p.id, v.qty
  from (values
    -- hair
    ('BLW', 'standard', 'SHP-1-DAI', 10), ('BLW', 'standard', 'DSP-NEC500', 1),
    ('HC-K', 'standard', 'SHP-2-DAI', 6), ('HC-K', 'standard', 'DSP-NEC500', 1),
    ('HC-W', 'short', 'SHP-1-DAI', 9), ('HC-W', 'short', 'MSK-1-HYD', 8), ('HC-W', 'short', 'DSP-NEC500', 1),
    ('HC-W', 'long', 'SHP-1-DAI', 18), ('HC-W', 'long', 'MSK-1-HYD', 15), ('HC-W', 'long', 'DSP-NEC500', 1),
    ('BRD', 'standard', 'DSP-NEC500', 1), ('BRD', 'standard', 'DSP-DIS50', 1),
    ('FRG', 'standard', 'DSP-NEC500', 1),
    ('HWS', 'standard', 'SHP-1-DAI', 15), ('HWS', 'standard', 'MSK-1-HYD', 15), ('HWS', 'standard', 'DSP-DIS50', 1),
    ('HMS', 'standard', 'SPA-ARGAN', 10), ('HMS', 'standard', 'DSP-DIS50', 1),
    ('IRN', 'standard', 'SPA-ARGAN', 3), ('IRN', 'standard', 'DSP-NEC500', 1),
    ('CRL', 'standard', 'SPA-ARGAN', 3), ('CRL', 'standard', 'DSP-NEC500', 1),
    ('UPD', 'standard', 'SPA-ARGAN', 2), ('UPD', 'standard', 'DSP-NEC500', 1),
    -- colour
    ('GHC', 'short', 'COL-1-05', 40), ('GHC', 'short', 'DEV-1-20', 60), ('GHC', 'short', 'SHP-1-COL', 12), ('GHC', 'short', 'MSK-1-COL', 15), ('GHC', 'short', 'DSP-DIS1', 1),
    ('GHC', 'long', 'COL-1-05', 90), ('GHC', 'long', 'DEV-1-20', 135), ('GHC', 'long', 'SHP-1-COL', 20), ('GHC', 'long', 'MSK-1-COL', 30), ('GHC', 'long', 'DSP-DIS1', 1),
    ('GHC', 'extra_long', 'COL-1-05', 120), ('GHC', 'extra_long', 'DEV-1-20', 180), ('GHC', 'extra_long', 'SHP-1-COL', 25), ('GHC', 'extra_long', 'MSK-1-COL', 40), ('GHC', 'extra_long', 'DSP-DIS1', 1),
    ('BAL', 'long', 'COL-2-09', 90), ('BAL', 'long', 'DEV-2-20', 135), ('BAL', 'long', 'MSK-2-REP', 35), ('BAL', 'long', 'DSP-COL1', 2), ('BAL', 'long', 'DSP-DIS1', 1),
    ('BAL', 'extra_long', 'COL-2-09', 120), ('BAL', 'extra_long', 'DEV-2-20', 180), ('BAL', 'extra_long', 'MSK-2-REP', 45), ('BAL', 'extra_long', 'DSP-COL1', 3), ('BAL', 'extra_long', 'DSP-DIS1', 1),
    ('HLT', 'long', 'COL-2-10', 75), ('HLT', 'long', 'DEV-2-30', 110), ('HLT', 'long', 'SHP-1-COL', 20), ('HLT', 'long', 'DSP-COL1', 2), ('HLT', 'long', 'DSP-DIS1', 1),
    ('BCL', 'standard', 'COL-1-03', 15), ('BCL', 'standard', 'DEV-1-20', 20), ('BCL', 'standard', 'DSP-DIS1', 1),
    ('FSH', 'standard', 'COL-2-10', 30), ('FSH', 'standard', 'DEV-2-30', 45), ('FSH', 'standard', 'DSP-COL1', 1), ('FSH', 'standard', 'DSP-DIS1', 1),
    ('GLS', 'standard', 'COL-1-08', 30), ('GLS', 'standard', 'DEV-1-10', 45), ('GLS', 'standard', 'SHP-1-COL', 10), ('GLS', 'standard', 'DSP-DIS1', 1),
    ('OMB', 'standard', 'COL-2-09', 50), ('OMB', 'standard', 'DEV-2-20', 75), ('OMB', 'standard', 'DSP-COL1', 1), ('OMB', 'standard', 'MSK-2-REP', 20), ('OMB', 'standard', 'DSP-DIS1', 1),
    -- treatments
    ('KER', 'short', 'TRT-KER', 55), ('KER', 'short', 'SHP-1-REP', 15), ('KER', 'short', 'DSP-DIS1', 1),
    ('KER', 'long', 'TRT-KER', 110), ('KER', 'long', 'SHP-1-REP', 25), ('KER', 'long', 'DSP-DIS1', 1),
    ('KER', 'extra_long', 'TRT-KER', 140), ('KER', 'extra_long', 'SHP-1-REP', 30), ('KER', 'extra_long', 'DSP-DIS1', 1),
    ('SMT', 'short', 'TRT-SMO', 65), ('SMT', 'short', 'SHP-1-REP', 15), ('SMT', 'short', 'DSP-DIS1', 1),
    ('SMT', 'long', 'TRT-SMO', 120), ('SMT', 'long', 'SHP-1-REP', 25), ('SMT', 'long', 'DSP-DIS1', 1),
    ('SMT', 'extra_long', 'TRT-SMO', 150), ('SMT', 'extra_long', 'SHP-1-REP', 30), ('SMT', 'extra_long', 'DSP-DIS1', 1),
    ('BTX', 'short', 'TRT-HAI', 50), ('BTX', 'short', 'SHP-2-REP', 15), ('BTX', 'short', 'DSP-DIS1', 1),
    ('BTX', 'long', 'TRT-HAI', 95), ('BTX', 'long', 'SHP-2-REP', 25), ('BTX', 'long', 'DSP-DIS1', 1),
    ('SPA', 'long', 'SPA-DRY', 60), ('SPA', 'long', 'SHP-1-DAI', 20), ('SPA', 'long', 'DSP-DIS1', 1),
    ('ARG', 'standard', 'SPA-ARGAN', 30), ('ARG', 'standard', 'SHP-1-REP', 15), ('ARG', 'standard', 'DSP-DIS1', 1),
    ('DND', 'standard', 'SHP-1-ANT', 20), ('DND', 'standard', 'SPA-OILY', 30), ('DND', 'standard', 'DSP-DIS1', 1),
    ('OLP', 'standard', 'TRT-BON', 30), ('OLP', 'standard', 'SHP-1-REP', 15), ('OLP', 'standard', 'DSP-DIS1', 1),
    ('SCP', 'standard', 'SPA-SERUM', 20), ('SCP', 'standard', 'SHP-1-ANT', 15), ('SCP', 'standard', 'DSP-DIS1', 1),
    -- hands & feet
    ('PRF', 'standard', 'SKN-MASAM', 10), ('PRF', 'standard', 'DSP-DIS50', 1),
    ('SPM', 'standard', 'NL-BASE', 1), ('SPM', 'standard', 'SKN-MASAM', 15), ('SPM', 'standard', 'DSP-DIS50', 1),
    ('SPP', 'standard', 'SKN-MASAM', 20), ('SPP', 'standard', 'SPA-ARGAN', 5), ('SPP', 'standard', 'DSP-DIS50', 2),
    ('FRX', 'standard', 'SKN-MASAM', 15), ('FRX', 'standard', 'DSP-DIS50', 1),
    -- lashes & nails
    ('LFL', 'standard', 'LSH-LASADH', 0.2), ('LFL', 'standard', 'LSH-CLATRA', 0.5),
    ('LLF', 'standard', 'LSH-LASREM', 0.3), ('LLF', 'standard', 'DSP-COT500', 2),
    ('NAR', 'standard', 'NL-ART', 0.1), ('NAR', 'standard', 'NL-TOP', 0.5),
    ('NRM', 'standard', 'DSP-COT500', 5), ('NRM', 'standard', 'DSP-DIS50', 1),
    -- makeup
    ('AIR', 'standard', 'MUP-PRIMER', 2), ('AIR', 'standard', 'MUP-FDMED', 4), ('AIR', 'standard', 'MUP-SETSPRAY', 2), ('AIR', 'standard', 'MUP-HDPOW', 0.03),
    ('EMU', 'standard', 'MUP-PRIMER', 2), ('EMU', 'standard', 'MUP-FDMED', 3), ('EMU', 'standard', 'MUP-SETSPRAY', 2), ('EMU', 'standard', 'MUP-HDPOW', 0.04), ('EMU', 'standard', 'MUP-CONCEAL', 0.03),
    ('HDM', 'standard', 'MUP-PRIMER', 1.5), ('HDM', 'standard', 'MUP-FDMED', 3), ('HDM', 'standard', 'MUP-SETSPRAY', 1.5), ('HDM', 'standard', 'MUP-HDPOW', 0.03),
    ('BMU', 'complex', 'MUP-PRIMER', 3), ('BMU', 'complex', 'MUP-FDMED', 6), ('BMU', 'complex', 'MUP-SETSPRAY', 3), ('BMU', 'complex', 'MUP-HDPOW', 0.08), ('BMU', 'complex', 'MUP-CONCEAL', 0.05),
    -- skin
    ('ACN', 'standard', 'FKT-ANT', 1), ('ACN', 'standard', 'DSP-COT500', 15),
    ('BLC', 'standard', 'BLC-BLE', 15), ('BLC', 'standard', 'DSP-COT500', 5),
    ('DTN', 'standard', 'BLC-DE-', 20), ('DTN', 'standard', 'DSP-COT500', 5),
    ('O3F', 'standard', 'FKT-BRI', 1), ('O3F', 'standard', 'SKN-SUN50', 5), ('O3F', 'standard', 'DSP-COT500', 15),
    ('UEY', 'standard', 'SKN-MASAM', 3), ('UEY', 'standard', 'DSP-COT500', 3),
    -- waxing & threading
    ('FWX', 'standard', 'WAX-HAR', 20), ('FWX', 'standard', 'WAX-OIL', 2),
    ('RCL', 'standard', 'WAX-PRE', 120), ('RCL', 'standard', 'WAX-OIL', 8), ('RCL', 'standard', 'WAX-STR', 14),
    ('RCW', 'standard', 'WAX-PRE', 70), ('RCW', 'standard', 'WAX-OIL', 5), ('RCW', 'standard', 'WAX-STR', 8),
    ('THR', 'standard', 'DSP-COT500', 1), ('UPL', 'standard', 'DSP-COT500', 1),
    -- Ayurveda
    ('AYS', 'standard', 'AYU-KSB', 150), ('AYS', 'standard', 'DSP-DIS1', 1), ('AYS', 'standard', 'DSP-DIS50', 2),
    ('AYH', 'standard', 'AYU-BHR', 25), ('AYH', 'standard', 'DSP-DIS50', 1),
    ('AYF', 'standard', 'AYU-KUM', 3), ('AYF', 'standard', 'AYU-UBT', 20), ('AYF', 'standard', 'SKN-CLEER', 10), ('AYF', 'standard', 'DSP-COT500', 10),
    ('AYO', 'standard', 'AYU-BHR', 40), ('AYO', 'standard', 'SHP-1-DAI', 15), ('AYO', 'standard', 'DSP-DIS1', 1)
  ) v(service, variant, sku, qty)
  join public.services s on s.code = v.service and s.org_id = '00000000-0000-0000-0000-000000000025'
  join public.products p on p.sku = v.sku and p.org_id = '00000000-0000-0000-0000-000000000025'
on conflict (service_id, variant, product_id) do nothing;

-- ---------- Supplier price list: primary supplier plus one alternate ----------
insert into public.supplier_prices (supplier_id, product_id, price_per_pack, lead_time_days, min_order_packs, valid_from)
select p.supplier_id, p.id, round(p.unit_cost * p.pack_size, 2),
       2 + abs(hashtext(p.sku || 'lead')) % 3, 1, date '2026-06-01'
  from public.products p where p.org_id = '00000000-0000-0000-0000-000000000025' and p.supplier_id is not null
on conflict do nothing;

insert into public.supplier_prices (supplier_id, product_id, price_per_pack, lead_time_days, min_order_packs, valid_from)
select alt.id, p.id,
       round(p.unit_cost * p.pack_size * (0.94 + (abs(hashtext(p.sku || 'alt')) % 15) / 100.0), 2),
       1 + abs(hashtext(p.sku || 'altlead')) % 2,
       case when p.pack_size = 1 and p.unit_cost < 100 then 5 else 1 end, date '2026-06-01'
  from public.products p
  join public.suppliers alt on alt.org_id = p.org_id and alt.code = case
        when p.category in ('Hair colour', 'Developer', 'Styling') then 'SUP15'
        when p.category in ('Treatments', 'Skin care', 'Facial kits') then 'SUP13'
        else 'SUP14' end
 where p.org_id = '00000000-0000-0000-0000-000000000025' and alt.id <> p.supplier_id
on conflict do nothing;

-- ---------- Every branch carries every product; levels from planned use ----------
insert into public.branch_stock (branch_id, product_id, quantity, avg_cost)
select b.id, p.id, 0, p.unit_cost
  from public.branches b join public.products p on p.org_id = b.org_id
 where b.org_id = '00000000-0000-0000-0000-000000000025'
on conflict do nothing;

-- Stock is rebuilt from the ledger by parts 2 and 3
update public.branch_stock s set quantity = 0, avg_cost = p.unit_cost, updated_at = now()
  from public.products p where p.id = s.product_id;

-- Min ≈ 10 days and max ≈ 40 days of planned use; at least one and two packs
update public.branch_stock s set min_level = p.pack_size, max_level = 2 * p.pack_size
  from public.products p where p.id = s.product_id;
update public.branch_stock s set min_level = 2, max_level = 6
  from public.products p where p.id = s.product_id and p.category = 'Styling';

with plan as (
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
     and e.performed_at >= ((date '2026-06-06')::timestamp at time zone 'Asia/Kolkata')
     and e.performed_at <  ((date '2026-12-06')::timestamp at time zone 'Asia/Kolkata')
     and e.performed_at < now()
), use as (
  select branch_id, product_id, sum(qty) / 183.0 as daily from plan group by 1, 2
)
update public.branch_stock s
   set min_level = greatest(ceil(u.daily * 10 / p.pack_size), 1) * p.pack_size,
       max_level = greatest(ceil(u.daily * 40 / p.pack_size), greatest(ceil(u.daily * 10 / p.pack_size), 1) + 1) * p.pack_size
  from use u join public.products p on p.id = u.product_id
 where u.branch_id = s.branch_id and u.product_id = s.product_id;

select (select count(*) from public.products) as products, (select count(*) from public.service_bom) as bom_lines,
       (select count(distinct service_id) from public.service_bom) as services_with_bom,
       (select count(*) from public.supplier_prices) as supplier_prices,
       (select count(*) from public.branch_stock where min_level > 0) as stock_rows;
