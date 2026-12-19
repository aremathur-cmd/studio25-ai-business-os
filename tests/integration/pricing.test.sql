-- =====================================================================
-- Flexible pricing: fixed, from (base price) and per-unit (per foil) services.
-- Run against a LOCAL or throwaway copy with migrations 1–32 — never production.
-- =====================================================================
begin;

create temp table results (name text, ok boolean, detail text) on commit drop;
grant all on results to authenticated, anon;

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


do $$
declare
  O   uuid := 'a0000000-0000-0000-0000-000000000001';
  M   uuid := 'a0000000-0000-0000-0000-000000000002';
  A   uuid := 'a0000000-0000-0000-0000-000000000003';
  M51 uuid := 'a0000000-0000-0000-0000-000000000004';
  b2  uuid := (select id from public.branches where code = 'S25-002');
  hlt uuid := (select id from public.services where code = 'HLT');
  ghc uuid := (select id from public.services where code = 'GHC');
  thr uuid := (select id from public.services where code = 'THR');
  vis uuid; e1 uuid; e2 uuid; e3 uuid; e4 uuid; r jsonb;
begin
  -- ---------- Menu set-up ----------
  perform pg_temp.check_value('Colour is priced "from" on the demo menu', null,
    format('select price_type from services where id = %L', ghc), 'from');
  perform pg_temp.check_value('Threading stays fixed', null, format('select price_type from services where id = %L', thr), 'fixed');
  perform pg_temp.check('Manager cannot change menu prices', M,
    format('select set_service_price(%L, 350, %L, %L)', hlt, 'per_unit', 'foil'), 'permission');
  perform pg_temp.check('Per-unit price needs a unit', O,
    format('select set_service_price(%L, 350, %L, null)', hlt, 'per_unit'), 'unit');
  perform pg_temp.check('Bad price type refused', O,
    format('select set_service_price(%L, 350, %L)', hlt, 'weekly'), 'fixed, from or per unit');
  perform pg_temp.check('Owner sets highlighting to ₹350 per foil', O,
    format('select set_service_price(%L, 350, %L, %L)', hlt, 'per_unit', 'foil'));
  perform pg_temp.check_value('Highlighting is now per foil', null,
    format('select price_type || '':'' || unit_label || '':'' || base_price from services where id = %L', hlt), 'per_unit:foil:350.00');
  perform pg_temp.check_value('Price change is in the audit log', null,
    format('select count(*)::text from audit_logs where entity_id = %L and action = %L', hlt, 'service.price_changed'), '1');
  perform pg_temp.check('Owner switches threading back to fixed (unit cleared)', O,
    format('select set_service_price(%L, 100, %L, %L)', thr, 'fixed', 'foil'));
  perform pg_temp.check_value('Fixed service keeps no unit', null,
    format('select coalesce(unit_label, ''none'') from services where id = %L', thr), 'none');

  -- ---------- Logging work ----------
  perform set_config('request.jwt.claim.sub', M::text, true);
  vis := (public.open_visit(b2, '9000077001', 'Pricing Test')).id;
  perform set_config('request.jwt.claim.sub', '', true);

  perform pg_temp.check('Foils must be a whole number', A,
    format('select complete_service(%L, 1000, %L, null, null, %L, %L::jsonb, null, 2.5)', hlt, vis, 'standard', '[]'), 'number of foils');
  perform pg_temp.check('Zero foils refused', A,
    format('select complete_service(%L, 1000, %L, null, null, %L, %L::jsonb, null, 0)', hlt, vis, 'standard', '[]'), 'number of foils');
  perform pg_temp.check('Stylist logs 12 foils of highlighting', A,
    format('select complete_service(%L, 4200, %L, null, null, %L, %L::jsonb, %L, 12)', hlt, vis, 'standard', '[]', 'pricing-test-0001'));
  select id into e1 from service_entries where client_key = 'pricing-test-0001';
  perform pg_temp.check_value('12 foils: menu price 12 × 350 = 4200', null,
    format('select quantity::int || '':'' || list_amount from service_entries where id = %L', e1), '12:4200.00');

  perform pg_temp.check('Stylist logs global colour above the base price (long hair)', A,
    format('select complete_service(%L, 4500, %L, null, null, %L, %L::jsonb, %L, 5)', ghc, vis, 'standard', '[]', 'pricing-test-0002'));
  select id into e2 from service_entries where client_key = 'pricing-test-0002';
  perform pg_temp.check_value('"From" service ignores a stray quantity; menu price = base', null,
    format('select quantity::int || '':'' || list_amount || '':'' || proposed_amount from service_entries where id = %L', e2), '1:3500.00:4500.00');

  perform pg_temp.check('Stylist proposes threading below menu', A,
    format('select complete_service(%L, 80, %L, null, null, %L, %L::jsonb, %L)', thr, vis, 'standard', '[]', 'pricing-test-0003'));
  select id into e3 from service_entries where client_key = 'pricing-test-0003';
  perform pg_temp.check_value('Below-menu proposal is flagged to the stylist', A,
    format('select (complete_service(%L, 90, %L, null, null, %L, %L::jsonb, %L))->>''below_menu''', thr, vis, 'standard', '[]', 'pricing-test-0004'), 'true');
  perform pg_temp.check_value('Resubmitting the same entry is harmless', A,
    format('select (complete_service(%L, 80, %L, null, null, %L, %L::jsonb, %L))->>''replay''', thr, vis, 'standard', '[]', 'pricing-test-0003'), 'true');

  -- ---------- Approving ----------
  perform pg_temp.check('Manager cannot approve below menu without a reason', M,
    format('select review_service_entry(%L, %L)', e3, 'approved'), 'below the menu price');
  perform pg_temp.check('Manager cannot cut a foil bill below menu without a reason', M,
    format('select review_service_entry(%L, %L, 3800, null)', e1, 'approved'), 'below the menu price');
  perform pg_temp.check('Manager approves below menu with a reason', M,
    format('select review_service_entry(%L, %L, 80, %L)', e3, 'approved', 'Regular client, ₹20 off'));
  perform pg_temp.check('Manager approves the foil bill at menu price', M,
    format('select review_service_entry(%L, %L)', e1, 'approved'));
  perform pg_temp.check('Manager approves colour above base without a note', M,
    format('select review_service_entry(%L, %L)', e2, 'approved'));
  perform pg_temp.check_value('Approved amounts', null,
    format('select string_agg(approved_amount::int::text, '','' order by approved_amount) from service_entries where id in (%L, %L, %L)', e1, e2, e3),
    '80,4200,4500');

  -- Old entries without a menu price can still be approved below it
  insert into service_entries (org_id, branch_id, visit_id, customer_id, service_id, performed_by, proposed_amount)
  select org_id, branch_id, id, customer_id, thr, (select id from employees where employee_code = 'S25-002-E04'), 50
    from customer_visits where id = vis returning id into e4;
  perform pg_temp.check('Entry with no menu price (older work) approves without a note', M,
    format('select review_service_entry(%L, %L, 40, null)', e4, 'approved'));

  -- Branch isolation is unchanged
  perform pg_temp.check('Other-branch manager still cannot review', M51,
    format('select review_service_entry(%L, %L, null, %L)', e4, 'rejected', 'test'), 'not found');
end $$;

select case when ok then 'PASS' else 'FAIL' end as result, name, detail from results order by ok, name;
select count(*) filter (where ok) as passed, count(*) filter (where not ok) as failed from results;
rollback;
