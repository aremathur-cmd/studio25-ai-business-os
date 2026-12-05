-- =====================================================================
-- Database rule tests (blueprint section 22 acceptance items)
-- Run against a LOCAL or throwaway copy that has the migrations and
-- seeds applied — never production. Everything runs in one transaction
-- and is rolled back, so the database is left unchanged.
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f tests/integration/db-rules.test.sql
-- Prints PASS / FAIL per test and raises at the end if anything failed.
-- =====================================================================
begin;

create temp table results (name text, ok boolean, detail text) on commit drop;
grant all on results to authenticated;

-- Test users (rolled back at the end)
insert into auth.users (id, email) values
  ('a0000000-0000-0000-0000-000000000001', 't-owner@test'),
  ('a0000000-0000-0000-0000-000000000002', 't-mgr119@test'),
  ('a0000000-0000-0000-0000-000000000003', 't-arjun@test'),
  ('a0000000-0000-0000-0000-000000000004', 't-mgr51@test')
on conflict do nothing;
insert into public.profiles (id, org_id, role, employee_id, full_name)
select 'a0000000-0000-0000-0000-000000000001'::uuid, '00000000-0000-0000-0000-000000000025'::uuid, 'owner'::public.app_role, null::uuid, 'T Owner'
union all select 'a0000000-0000-0000-0000-000000000002', org_id, 'manager', id, 'T Mgr' from public.employees where employee_code = 'S25-002-E01'
union all select 'a0000000-0000-0000-0000-000000000003', org_id, 'employee', id, 'T Arjun' from public.employees where employee_code = 'S25-002-E04'
union all select 'a0000000-0000-0000-0000-000000000004', org_id, 'manager', id, 'T Mgr51' from public.employees where employee_code = 'S25-001-E01';
insert into public.user_branch_access (user_id, branch_id)
select 'a0000000-0000-0000-0000-000000000002'::uuid, id from public.branches where code = 'S25-002'
union all select 'a0000000-0000-0000-0000-000000000003', id from public.branches where code = 'S25-002'
union all select 'a0000000-0000-0000-0000-000000000004', id from public.branches where code = 'S25-001';

-- Helper: run SQL as a user; expect success or an error containing a phrase
create or replace function pg_temp.check(p_name text, p_user uuid, p_sql text, p_expect_error text default null)
returns void language plpgsql as $$
declare v_err text;
begin
  begin
    perform set_config('request.jwt.claim.sub', p_user::text, true);
    execute 'set local role authenticated';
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
  perform set_config('request.jwt.claim.sub', p_user::text, true);
  execute 'set local role authenticated';
  execute p_sql into v;
  execute 'reset role';
  insert into results values (p_name, v = p_expected, 'got ' || coalesce(v, 'null') || ', expected ' || p_expected);
exception when others then
  execute 'reset role';
  insert into results values (p_name, false, sqlerrm);
end $$;

do $$
declare
  O uuid := 'a0000000-0000-0000-0000-000000000001';
  M uuid := 'a0000000-0000-0000-0000-000000000002';
  A uuid := 'a0000000-0000-0000-0000-000000000003';
  M51 uuid := 'a0000000-0000-0000-0000-000000000004';
  b2 uuid := (select id from public.branches where code = 'S25-002');
  vis uuid; entry uuid; inv uuid; d date := private.ist_date(now());
  colleague uuid := (select e.id from public.employees e join public.branches b on b.id = e.branch_id
                      where b.code = 'S25-002' and e.active and e.employee_code not in ('S25-002-E01', 'S25-002-E04')
                      order by e.employee_code limit 1);
begin
  -- 1. Employee sees only own records
  perform pg_temp.check_value('Employee sees only own service entries', A,
    $q$select (count(*) = count(*) filter (where performed_by = private.current_employee_id()))::text from service_entries$q$, 'true');
  perform pg_temp.check_value('Employee cannot see invoices', A, 'select count(*)::text from invoices', '0');
  perform pg_temp.check_value('Employee cannot see salaries', A, 'select count(*)::text from salary_structures', '0');
  perform pg_temp.check_value('Manager cannot see salaries', M, 'select count(*)::text from salary_structures', '0');
  perform pg_temp.check_value('Manager sees only own branch employees', M, 'select count(distinct branch_id)::text from employees', '1');

  -- 2. Visit + service entry
  perform pg_temp.check('Employee cannot check customers in', A, format('select open_visit(%L, %L, %L)', b2, '9000000001', 'X'), 'permission');
  perform pg_temp.check('New customer needs a name', M, format('select open_visit(%L, %L)', b2, '9000000001'), 'enter their name');
  perform pg_temp.check('Manager checks in a new customer', M, format('select open_visit(%L, %L, %L)', b2, '9000000001', 'test customer'));
  select v.id into vis from public.customer_visits v join public.customers c on c.id = v.customer_id where c.phone = '9000000001' and v.status = 'open';
  perform pg_temp.check('Employee creates a service entry on a visit', A, format(
    $q$insert into service_entries (org_id, branch_id, visit_id, customer_id, service_id, performed_by, logged_by, proposed_amount)
       select org_id, branch_id, id, customer_id, (select id from services where code = 'GHC'), private.current_employee_id(), auth.uid(), 3500
       from customer_visits where id = %L$q$, vis));
  perform pg_temp.check('Employee cannot log for a colleague', A, format(
    $q$insert into service_entries (org_id, branch_id, visit_id, customer_id, service_id, performed_by, logged_by, proposed_amount)
       select v.org_id, v.branch_id, v.id, v.customer_id, (select id from services where code = 'HC-M'),
              %L, auth.uid(), 400
       from customer_visits v where v.id = %L$q$, colleague, vis), 'row-level security');
  perform pg_temp.check('Employee cannot update entries directly', A,
    $q$update service_entries set status = 'approved', approved_amount = 1 where status = 'pending'$q$, 'permission denied');
  select id into entry from public.service_entries where visit_id = vis;

  -- 3. Approval
  perform pg_temp.check('Employee cannot approve', A, format('select review_service_entry(%L, %L)', entry, 'approved'), 'not authorised');
  perform pg_temp.check('Other branch manager cannot approve', M51, format('select review_service_entry(%L, %L)', entry, 'approved'), 'not found');
  perform pg_temp.check('Reject needs a reason', M, format('select review_service_entry(%L, %L, null, null)', entry, 'rejected'), 'reason');
  perform pg_temp.check('Manager approves with discount', M, format('select review_service_entry(%L, %L, 3150, %L)', entry, 'approved', 'loyalty 10%'));

  -- 4. Consolidated invoice
  perform pg_temp.check('Employee cannot invoice', A, format('select create_invoice(array[%L]::uuid[])', entry), 'permission');
  perform pg_temp.check('Manager raises the invoice', M, format('select create_invoice(array[%L]::uuid[])', entry));
  perform pg_temp.check('Service cannot be billed twice', M, format('select create_invoice(array[%L]::uuid[])', entry), 'already been billed');
  perform pg_temp.check_value('Visit closes once fully billed', M, format('select status from customer_visits where id = %L', vis), 'closed');
  select invoice_id into inv from public.invoice_items where service_entry_id = entry;

  -- 5. Payments
  perform pg_temp.check('UPI needs a reference', M, format('select record_payment(%L, %L, 100, null)', inv, 'upi'), 'reference');
  perform pg_temp.check('Overpayment rejected', M, format('select record_payment(%L, %L, 999999, null)', inv, 'cash'), 'more than');
  perform pg_temp.check('Split payment part 1 (cash)', M, format('select record_payment(%L, %L, 1150, null)', inv, 'cash'));
  perform pg_temp.check('Split payment part 2 (UPI)', M, format('select record_payment(%L, %L, 2000, %L)', inv, 'upi', 'TESTUTR0001'));
  perform pg_temp.check_value('Split payments reconcile to paid', M, format('select status::text from invoices where id = %L', inv), 'paid');
  perform pg_temp.check('Exception needs a reason', M,
    'select verify_payment((select id from payments where reference = ''TESTUTR0001''), ''exception'')', 'reason');
  perform pg_temp.check('Exception reverses the payment', M,
    'select verify_payment((select id from payments where reference = ''TESTUTR0001''), ''exception'', ''not in bank'')');
  perform pg_temp.check_value('Invoice back to partially paid', M, format('select status::text from invoices where id = %L', inv), 'partially_paid');
  perform pg_temp.check('Duplicate reference rejected, even after an exception, (case/space-insensitive)', M,
    format('select record_payment(%L, %L, 1, %L)', inv, 'upi', ' testutr 0001 '), 'duplicate');

  -- 6. Day-end
  perform pg_temp.check('Employee cannot submit day-end', A, format('select submit_day_end(%L, %L, 0)', b2, d), 'permission');
  perform pg_temp.check('Manager cannot approve a day-end', M,
    format('select review_day_end((select id from daily_closings limit 1), %L)', 'approved'), 'permission');
end $$;

select case when ok then 'PASS' else 'FAIL' end as result, name, detail from results order by ok, name;

do $$
declare n int := (select count(*) from results where not ok);
begin
  if n > 0 then raise exception '% test(s) failed', n; end if;
  raise notice 'All % database rule tests passed', (select count(*) from results);
end $$;

rollback;
