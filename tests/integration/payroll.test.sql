-- =====================================================================
-- Milestone 4 database tests: attendance, leave, incentives, payroll
-- workflow, locking and access control.
-- Run against a LOCAL or throwaway copy with migrations 1–11 and the seeds (incl. seed_payroll.sql)
-- applied — never production. One transaction, rolled back at the end.
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f tests/integration/payroll.test.sql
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

do $$
declare
  O   uuid := 'a0000000-0000-0000-0000-000000000001';
  M   uuid := 'a0000000-0000-0000-0000-000000000002';   -- manager, Sector 119 (S25-002)
  A   uuid := 'a0000000-0000-0000-0000-000000000003';   -- Arjun, employee at S25-002
  M51 uuid := 'a0000000-0000-0000-0000-000000000004';   -- manager, Sector 51 (S25-001)
  ACC uuid := 'a0000000-0000-0000-0000-000000000005';
  b1 uuid := (select id from public.branches where code = 'S25-001');
  b2 uuid := (select id from public.branches where code = 'S25-002');
  arjun uuid := (select id from public.employees where employee_code = 'S25-002-E04');
  col2 uuid := (select id from public.employees where employee_code = 'S25-002-E09');
  emp1 uuid := (select id from public.employees where employee_code = 'S25-001-E09');
  shs uuid := (select id from public.designations where code = 'SHS');
  nov uuid := (select id from public.payroll_runs where period_month = '2026-11-01');
  v_today date := private.ist_date(now());
  v_lr uuid; v_entry uuid; v_basis numeric; c jsonb;
begin
  -- ---------- 1. Who can see payroll ----------
  perform pg_temp.check_value('Owner sees every November payslip', O, 'select count(*)::text from payslips', (select count(*)::text from payslips));
  perform pg_temp.check_value('Accountant sees every payslip', ACC, 'select (count(*) > 0)::text from payslips', 'true');
  perform pg_temp.check_value('An employee sees only their own payslip', A,
    'select count(*)::text || ''/'' || count(*) filter (where employee_id <> private.current_employee_id())::text from payslips', '1/0');
  perform pg_temp.check_value('A manager sees only their own payslip, not their team''s', M,
    'select count(*) filter (where employee_id <> private.current_employee_id())::text from payslips', '0');
  perform pg_temp.check_value('A manager cannot read payroll runs', M, 'select count(*)::text from payroll_runs', '0');
  perform pg_temp.check_value('A manager cannot read salary structures', M, 'select count(*)::text from salary_structures', '0');
  perform pg_temp.check_value('An employee sees only their own attendance', A,
    'select count(*) filter (where employee_id <> private.current_employee_id())::text from attendance', '0');
  perform pg_temp.check_value('A manager sees only their branches'' attendance', M,
    format('select count(*) filter (where branch_id <> %L)::text from attendance', b2), '0');
  perform pg_temp.check_value('Manager branch review shows attendance, not salaries', M,
    format('select (payroll_branch_review(%L, %L)->''rows''->0 ? ''monthly_fixed'')::text', nov, b2), 'false');
  perform pg_temp.check('Manager cannot review another branch''s payroll', M, format('select payroll_branch_review(%L, %L)', nov, b1), 'access');
  perform pg_temp.check('An employee cannot calculate payroll', A, $q$select calculate_payroll('2026-11-01')$q$, 'permission');
  perform pg_temp.check('A manager cannot calculate payroll', M, $q$select calculate_payroll('2026-11-01')$q$, 'permission');
  perform pg_temp.check('An employee cannot write attendance directly', A,
    format($q$update attendance set status = 'present' where employee_id = %L$q$, arjun), 'permission');

  -- ---------- 2. The run and its locks ----------
  perform pg_temp.check_value('November run is approved', null, format('select status from payroll_runs where id = %L', nov), 'approved');
  perform pg_temp.check_value('Net = gross − advance − PF − ESI on every payslip', null,
    'select count(*)::text from payslips where net_pay <> gross - advance_recovery - pf - esi', '0');
  perform pg_temp.check_value('Gross = fixed − LOP + incentives + bonuses', null,
    'select count(*)::text from payslips where gross <> monthly_fixed - lop_deduction + service_incentive + retail_incentive + performance_bonus + attendance_bonus', '0');
  perform pg_temp.check_value('Run totals match the payslips', null,
    format('select ((totals->>''net_pay'')::numeric = (select sum(net_pay) from payslips where run_id = %L))::text from payroll_runs where id = %L', nov, nov), 'true');
  perform pg_temp.check_value('Each service counted once per person', null,
    'select count(*)::text from (select service_entry_id, employee_id from incentive_items where kind = ''earned'' group by 1, 2 having count(*) > 1) x', '0');
  perform pg_temp.check_value('Only paid, verified services earn incentive', null,
    $q$select count(*)::text from incentive_items x join invoice_items ii on ii.service_entry_id = x.service_entry_id
        join invoices i on i.id = ii.invoice_id
       where x.kind = 'earned' and (i.status <> 'paid' or exists (select 1 from payments p where p.invoice_id = i.id and p.status <> 'verified'))$q$, '0');
  perform pg_temp.check_value('Arjun''s advance was recovered on approval', null,
    format('select recovered::text from salary_advances where employee_id = %L', arjun), '2000.00');
  perform pg_temp.check('An approved payroll cannot be recalculated', O, $q$select calculate_payroll('2026-11-01')$q$, 'send it back');
  perform pg_temp.check('An earlier month cannot be run after a later one', O, $q$select calculate_payroll('2026-10-01')$q$, 'later month');
  perform pg_temp.check('The current month cannot be run yet', O, format('select calculate_payroll(%L)', v_today), 'once the month has ended');
  perform pg_temp.check('Only the accountant verifies the run', O, format('select verify_payroll_run(%L)', nov), 'permission');
  perform pg_temp.check('An approved run cannot be sent back', ACC, format('select return_payroll_run(%L, ''x'')', nov), 'Only a verified');
  perform pg_temp.check('Paid needs a bank reference', ACC, format('select mark_payroll_paid(%L, '' '')', nov), 'reference');
  perform pg_temp.check('November attendance is locked', M,
    format($q$select mark_attendance(%L, '2026-11-12', jsonb_build_array(jsonb_build_object('employee_id', %L, 'status', 'absent')))$q$, b2, col2), 'closed');
  perform pg_temp.check('November policies cannot change', O,
    format($q$select save_incentive_scheme(%L, '2026-11-01', 'flat', 'own', 9)$q$, shs), 'approved');
  perform pg_temp.check('Leave in a closed month is refused', A, $q$select request_leave('casual', '2026-11-20', '2026-11-20')$q$, 'closed');

  -- ---------- 3. Incentive maths ----------
  perform pg_temp.check_value('Progressive slabs: ₹1,20,000 earns 5% of 40k + 8% of 20k', null,
    format('select private.slab_amount((select id from incentive_schemes where designation_id = %L), 120000)::text', shs), '3600.00');
  perform pg_temp.check_value('Below the first paying slab earns nothing', null,
    format('select private.slab_amount((select id from incentive_schemes where designation_id = %L), 55000)::text', shs), '0.00');
  perform pg_temp.check('Slabs with a gap are refused', O,
    format($q$select save_incentive_scheme(%L, '2027-01-01', 'slab', 'own', 0, null, 0, 0, 0, 0, 2,
           '[{"from":0,"to":50000,"rate_pct":0},{"from":60000,"to":null,"rate_pct":5}]')$q$, shs), 'without gaps');
  perform pg_temp.check('Owner switches senior stylists to a flat rate from January', O,
    format($q$select save_incentive_scheme(%L, '2027-01-01', 'flat', 'own', 4)$q$, shs));
  perform pg_temp.check('A manager cannot change incentive schemes', M,
    format($q$select save_incentive_scheme(%L, '2027-02-01', 'flat', 'own', 20)$q$, shs), 'permission');
  perform pg_temp.check_value('December still uses the November slabs', null,
    format($q$select (private.payslip_calc(%L, '2026-12-01', '2026-12-31', null)->'details'->'scheme'->>'basis')$q$, arjun), 'slab');
  perform pg_temp.check_value('January uses the new flat rate', null,
    format($q$select (private.payslip_calc(%L, '2027-01-01', '2027-01-31', null)->'details'->'scheme'->>'basis')$q$, arjun), 'flat');

  -- December counts none of the services November already paid
  perform pg_temp.check_value('December does not count November''s services again', null,
    format($q$select count(*)::text from jsonb_array_elements(private.payslip_calc(%L, '2026-12-01', '2026-12-31', null)->'items') x
              where (x->>'id')::uuid in (select service_entry_id from incentive_items where run_id = %L)$q$, arjun, nov), '0');

  -- A voided invoice reverses next month
  select x.service_entry_id, x.basis into v_entry, v_basis from incentive_items x where x.run_id = nov and x.employee_id = arjun limit 1;
  update invoices set status = 'void' where id = (select invoice_id from invoice_items where service_entry_id = v_entry);
  c := private.payslip_calc(arjun, '2026-12-01', '2026-12-31', null);
  insert into results values ('A voided invoice is reversed in the next month',
    exists (select 1 from jsonb_array_elements(c->'items') x where (x->>'id')::uuid = v_entry and x->>'kind' = 'reversed'
             and (x->>'basis')::numeric = -v_basis), c->'items'::text);

  -- ---------- 4. Attendance ----------
  delete from attendance where employee_id = arjun and work_date = v_today;
  perform pg_temp.check('Arjun clocks in', A, 'select clock_in()');
  perform pg_temp.check('Clocking in twice is refused', A, 'select clock_in()', 'already clocked in');
  perform pg_temp.check('Arjun clocks out', A, 'select clock_out()');
  perform pg_temp.check('A manager without a login link cannot clock in', O, 'select clock_in()', 'not linked');
  perform pg_temp.check('Manager marks a colleague absent today', M,
    format($q$select mark_attendance(%L, %L, jsonb_build_array(jsonb_build_object('employee_id', %L, 'status', 'absent')))$q$, b2, v_today, col2));
  perform pg_temp.check('Manager cannot mark another branch', M,
    format($q$select mark_attendance(%L, %L, jsonb_build_array(jsonb_build_object('employee_id', %L, 'status', 'absent')))$q$, b1, v_today, emp1), 'access');
  perform pg_temp.check('Manager cannot record leave by marking', M,
    format($q$select mark_attendance(%L, %L, jsonb_build_array(jsonb_build_object('employee_id', %L, 'status', 'paid_leave')))$q$, b2, v_today, col2), 'leave request');
  perform pg_temp.check('Future dates cannot be marked', M,
    format($q$select mark_attendance(%L, %L, jsonb_build_array(jsonb_build_object('employee_id', %L, 'status', 'present')))$q$, b2, v_today + 1, col2), 'today or earlier');
  perform pg_temp.check_value('The register shows the absence', M,
    format($q$select (select x->'days'->>%L from jsonb_array_elements(attendance_register(%L, %L)->'employees') x where x->>'id' = %L)$q$,
           v_today::text, b2, v_today, col2), 'absent');

  -- ---------- 5. Leave ----------
  perform pg_temp.check('Arjun asks for two casual days', A, format($q$select request_leave('casual', %L, %L, false, 'Wedding')$q$, v_today + 20, v_today + 21));
  select id into v_lr from leave_requests where employee_id = arjun and from_date = v_today + 20;
  perform pg_temp.check('Overlapping leave is refused', A, format($q$select request_leave('sick', %L, %L)$q$, v_today + 21, v_today + 21), 'already a leave request');
  perform pg_temp.check('More leave than the balance is refused', A, format($q$select request_leave('sick', %L, %L)$q$, v_today + 40, v_today + 55), 'Not enough');
  perform pg_temp.check('A manager of another branch cannot approve it', M51, format($q$select review_leave(%L, 'approved')$q$, v_lr), 'access');
  perform pg_temp.check('Rejecting needs a reason', M, format($q$select review_leave(%L, 'rejected')$q$, v_lr), 'reason');
  perform pg_temp.check('The branch manager approves it', M, format($q$select review_leave(%L, 'approved')$q$, v_lr));
  perform pg_temp.check_value('Approved leave is written to attendance', null,
    format($q$select count(*)::text from attendance where employee_id = %L and work_date between %L and %L and status = 'paid_leave'$q$,
           arjun, v_today + 20, v_today + 21),
    (select private.scheduled_days(arjun, v_today + 20, v_today + 21)::int::text));
  perform pg_temp.check('A decided request cannot be cancelled', A, format('select cancel_leave(%L)', v_lr), 'Only a pending');
  perform pg_temp.check_value('The balance counts the approved days', A,
    format($q$select ((leave_balance(null, %s)->'casual'->>'used')::numeric >= %s)::text$q$, extract(year from v_today + 20)::int,
           (select private.scheduled_days(arjun, v_today + 20, v_today + 21))), 'true');
  perform pg_temp.check('A manager cannot approve their own leave', M,
    format($q$select review_leave((select id from leave_requests where employee_id = %L and status = 'pending' limit 1), 'approved')$q$,
           (select employee_id from profiles where id = M)), 'not found');

  -- ---------- 6. Employee's own earnings ----------
  perform pg_temp.check_value('Arjun sees his approved November payslip', A,
    $q$select my_earnings('2026-11-01')->>'source'$q$, 'payslip');
  perform pg_temp.check_value('December is provisional', A, 'select my_earnings()->>''source''', 'provisional');
  perform pg_temp.check_value('The provisional view has no item list', A, 'select (my_earnings() ? ''items'')::text', 'false');
end $$;

select case when ok then 'PASS' else 'FAIL' end as result, name, detail from results order by ok, name;

do $$
declare n int := (select count(*) from results where not ok);
begin
  if n > 0 then raise exception '% test(s) failed', n; end if;
  raise notice 'All % payroll tests passed', (select count(*) from results);
end $$;

rollback;
