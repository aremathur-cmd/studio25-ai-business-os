-- =====================================================================
-- Customers & memberships: selling, redeeming across branches, day-end, books, customer passport.
-- Run against a LOCAL or throwaway copy with migrations 1–31 — never production.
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

insert into auth.users (id, email) values ('a0000000-0000-0000-0000-000000000006', 't-desk@test') on conflict do nothing;
insert into public.profiles (id, org_id, role, full_name)
values ('a0000000-0000-0000-0000-000000000006', '00000000-0000-0000-0000-000000000025', 'receptionist', 'T Desk') on conflict do nothing;
insert into public.user_branch_access (user_id, branch_id) select 'a0000000-0000-0000-0000-000000000006', id from public.branches where code = 'S25-002';

do $$
declare
  O   uuid := 'a0000000-0000-0000-0000-000000000001';
  M   uuid := 'a0000000-0000-0000-0000-000000000002';
  A   uuid := 'a0000000-0000-0000-0000-000000000003';
  M51 uuid := 'a0000000-0000-0000-0000-000000000004';
  ACC uuid := 'a0000000-0000-0000-0000-000000000005';
  D   uuid := 'a0000000-0000-0000-0000-000000000006';
  b1 uuid := (select id from public.branches where code = 'S25-001');
  b2 uuid := (select id from public.branches where code = 'S25-002');
  t date := (now() at time zone 'Asia/Kolkata')::date;
  v jsonb; cust uuid; mem uuid; mem2 uuid; inv uuid; inv51 uuid; e1 uuid; e2 uuid; svc uuid; emp2 uuid; emp1 uuid; vis uuid; cash_before numeric;
begin
  -- ---------- Sell ----------
  perform pg_temp.check('stylist cannot sell', A, format($q$select public.sell_membership('{"phone":"9822200001","name":"Ritu Member","plan_code":"SLV","branch_id":"%s","method":"cash"}')$q$, b2), 'permission');
  perform pg_temp.check('desk cannot sell for another branch', D, format($q$select public.sell_membership('{"phone":"9822200001","name":"Ritu Member","plan_code":"SLV","branch_id":"%s","method":"cash"}')$q$, b1), 'branch');
  perform pg_temp.check('UPI needs reference', D, format($q$select public.sell_membership('{"phone":"9822200001","name":"Ritu Member","plan_code":"SLV","branch_id":"%s","method":"upi"}')$q$, b2), 'UTR');
  perform pg_temp.check('unknown plan', D, format($q$select public.sell_membership('{"phone":"9822200001","name":"Ritu Member","plan_code":"XYZ","branch_id":"%s","method":"cash"}')$q$, b2), 'plan');
  select coalesce(sum(amount), 0) into cash_before from payments where branch_id = b2 and business_date = t and method = 'cash' and status <> 'exception';
  perform pg_temp.check('desk sells Silver for cash to a new customer', D, format($q$select public.sell_membership('{"phone":"98222 00001","name":"ritu member","plan_code":"SLV","branch_id":"%s","method":"cash"}')$q$, b2));
  select c.id into cust from customers c where phone = '9822200001';
  select id into mem from customer_memberships where customer_id = cust;
  perform pg_temp.check_value('customer registered with proper name', null, $q$select full_name from customers where phone = '9822200001'$q$, 'Ritu Member');
  perform pg_temp.check_value('membership: paid 3000, value 3600, 12 months', null,
    format($q$select amount_paid::int || '/' || entitlement::int || '/' || (expires_on = (%L::date + interval '12 months')::date - 1)::text || '/' || (membership_no like 'MEM-%%')::text from customer_memberships where id = %L$q$, t, mem), '3000/3600/true/true');
  perform pg_temp.check_value('cash sale is a verified payment with no bill', null,
    format($q$select method::text || ':' || status::text || ':' || (invoice_id is null)::text from payments where membership_sale_id = %L$q$, mem), 'cash:verified:true');
  perform pg_temp.check_value('sale counts in day-end cash', null,
    format($q$select ((private.compute_day_end(%L, %L)->>'cash_collected')::numeric - %s)::int::text$q$, b2, t, cash_before), '3000');
  perform pg_temp.check('second sale by UPI', D, format($q$select public.sell_membership('{"phone":"9822200001","plan_code":"BEG","branch_id":"%s","method":"upi","reference":"UPI-MEM-778899"}')$q$, b2));
  select id into mem2 from customer_memberships where customer_id = cust and id <> mem;
  perform pg_temp.check_value('UPI sale waits for verification', null, format($q$select status::text from payments where membership_sale_id = %L$q$, mem2), 'pending');
  perform pg_temp.check('reference cannot be reused', D, format($q$select public.sell_membership('{"phone":"9822200009","name":"Other","plan_code":"BEG","branch_id":"%s","method":"upi","reference":"upi-mem-778899"}')$q$, b2), 'Duplicate');

  -- ---------- A bill at another branch (Sector 51): colour 3,500 + hair spa 1,500 ----------
  select id into emp1 from employees where branch_id = b1 and active order by id limit 1;
  vis := gen_random_uuid();
  insert into customer_visits (id, org_id, branch_id, customer_id) values (vis, (select org_id from branches where id = b1), b1, cust);
  insert into service_entries (org_id, branch_id, visit_id, customer_id, service_id, performed_by, proposed_amount, approved_amount, status, performed_at)
  select org_id, b1, vis, cust, (select id from services where code = 'GHC'), emp1, 3500, 3500, 'approved', now() from branches where id = b1 returning id into e1;
  insert into service_entries (org_id, branch_id, visit_id, customer_id, service_id, performed_by, proposed_amount, approved_amount, status, performed_at)
  select org_id, b1, vis, cust, (select id from services where code = 'SPA'), emp1, 1500, 1500, 'approved', now() from branches where id = b1 returning id into e2;
  perform set_config('request.jwt.claim.sub', M51::text, true);
  execute 'set local role authenticated';
  inv51 := (public.create_invoice(array[e1, e2])).id;
  execute 'reset role';

  perform pg_temp.check('record_payment cannot spend a membership', M51, format($q$select public.record_payment(%L, 'membership', 100)$q$, inv51), 'Pay from membership');
  perform pg_temp.check('stylist cannot redeem', A, format($q$select public.redeem_membership(%L, %L, 1000)$q$, inv51, mem), 'permission');
  perform pg_temp.check('more than due refused', M51, format($q$select public.redeem_membership(%L, %L, 6000)$q$, inv51, mem), 'due');
  perform pg_temp.check('Silver cannot pay for colour', M51, format($q$select public.redeem_membership(%L, %L, 3500)$q$, inv51, mem), 'can pay up to 1500');
  perform pg_temp.check('Silver pays the hair spa, cross-branch', M51, format($q$select public.redeem_membership(%L, %L, 1500)$q$, inv51, mem));
  perform pg_temp.check('nothing non-chemical left for Silver', M51, format($q$select public.redeem_membership(%L, %L, 100)$q$, inv51, mem), 'does not cover colour');
  perform pg_temp.check('desk sells VIP', D, format($q$select public.sell_membership('{"phone":"9822200001","plan_code":"VIP","branch_id":"%s","method":"cash"}')$q$, b2));
  perform pg_temp.check('VIP pays the colour', M51,
    format($q$select public.redeem_membership(%L, (select m.id from customer_memberships m join membership_plans pl on pl.id = m.plan_id where m.customer_id = %L and pl.code = 'VIP'), 3500)$q$, inv51, cust));
  perform pg_temp.check_value('Silver balance reduced', null, format($q$select (entitlement - redeemed)::int::text || ':' || status from customer_memberships where id = %L$q$, mem), '2100:active');
  perform pg_temp.check_value('bill paid', null, format($q$select status::text from invoices where id = %L$q$, inv51), 'paid');
  perform pg_temp.check_value('redemption not counted as cash, UPI or card', null,
    format($q$select ((private.compute_day_end(%L, %L)->>'cash_collected')::numeric + (private.compute_day_end(%L, %L)->>'upi_collected')::numeric + (private.compute_day_end(%L, %L)->>'card_collected')::numeric
             = (select coalesce(sum(amount), 0) from payments where branch_id = %L and business_date = %L and method in ('cash','upi','card') and status <> 'exception'))::text$q$, b1, t, b1, t, b1, t, b1, t), 'true');

  -- second bill: two hair spas (3,000); Silver has 2,100 left
  vis := gen_random_uuid();
  insert into customer_visits (id, org_id, branch_id, customer_id) values (vis, (select org_id from branches where id = b1), b1, cust);
  insert into service_entries (org_id, branch_id, visit_id, customer_id, service_id, performed_by, proposed_amount, approved_amount, status, performed_at)
  select org_id, b1, vis, cust, (select id from services where code = 'SPA'), emp1, 3000, 3000, 'approved', now() from branches where id = b1 returning id into e2;
  perform set_config('request.jwt.claim.sub', M51::text, true);
  execute 'set local role authenticated';
  inv := (public.create_invoice(array[e2])).id;
  execute 'reset role';
  perform pg_temp.check('over balance refused', M51, format($q$select public.redeem_membership(%L, %L, 2200)$q$, inv, mem), 'left');
  perform pg_temp.check('use the rest', M51, format($q$select public.redeem_membership(%L, %L, 2100)$q$, inv, mem));
  perform pg_temp.check_value('exhausted', null, format($q$select status from customer_memberships where id = %L$q$, mem), 'exhausted');
  perform pg_temp.check('exhausted cannot be used', M51, format($q$select public.redeem_membership(%L, %L, 50)$q$, inv, mem), 'exhausted');
  update payments set status = 'exception' where membership_sale_id = mem2;
  perform pg_temp.check('unpaid membership cannot be used', M51, format($q$select public.redeem_membership(%L, %L, 50)$q$, inv, mem2), 'did not arrive');
  update payments set status = 'pending' where membership_sale_id = mem2;
  perform pg_temp.check('other customer''s membership refused', M51,
    format($q$select public.redeem_membership(%L, (select id from customer_memberships where customer_id <> %L and status = 'active' limit 1), 50)$q$, inv, cust), 'different customer');
  update customer_memberships set expires_on = t - 1 where id = mem2;
  perform pg_temp.check('expired refused', M51, format($q$select public.redeem_membership(%L, %L, 50)$q$, inv, mem2), 'expired');

  -- ---------- Passport ----------
  perform pg_temp.check('stylist cannot open profiles', A, format($q$select public.customer_profile(%L)$q$, cust), 'permission');
  perform pg_temp.check_value('profile shows memberships and history', D,
    format($q$select jsonb_array_length(v->'memberships')::text || ':' || jsonb_array_length(v->'services')::text || ':' || (v->'stats'->>'branches') from public.customer_profile(%L) v$q$, cust), '3:3:1');
  perform pg_temp.check_value('search by last digits', D, $q$select (public.customer_search('200001')->0->>'name')$q$, 'Ritu Member');
  perform pg_temp.check_value('short search returns nothing', D, $q$select jsonb_array_length(public.customer_search('ri'))::text$q$, '0');
  perform pg_temp.check('note added', D, format($q$select public.add_customer_note(%L, 'preference', 'Prefers Armaan for colour; no ammonia', %L)$q$, cust, b2));
  perform pg_temp.check('stylist cannot add notes', A, format($q$select public.add_customer_note(%L, 'preference', 'x y z')$q$, cust), 'permission');
  perform pg_temp.check_value('stylist cannot read notes', A, $q$select count(*)::text from customer_notes$q$, '0');
  perform pg_temp.check('manager cannot see owner overview', M, $q$select public.membership_overview()$q$, 'permission');
  perform pg_temp.check_value('owner overview counts the sales', O, $q$select ((public.membership_overview()->'sold_month'->>'count')::int >= 2)::text$q$, 'true');

  -- ---------- Books ----------
  insert into daily_closings (org_id, branch_id, business_date, status)
  select org_id, id, t, 'approved' from branches where id in (b1, b2)
  on conflict (branch_id, business_date) do update set status = 'approved';
  perform pg_temp.check('post books', ACC, $q$select public.post_ledgers()$q$);
  perform pg_temp.check_value('every entry balances', null, $q$select count(*)::text from (select entry_id from journal_lines group by 1 having sum(debit) <> sum(credit)) z$q$, '0');
  perform pg_temp.check_value('sales of memberships owed to customers', null,
    format($q$select sum(l.credit)::int::text from journal_lines l join journal_entries j on j.id = l.entry_id join accounts a on a.id = l.account_id
            where a.code = '2300' and j.source_type = 'day_end' and j.source_id = (select id from daily_closings where branch_id = %L and business_date = %L)$q$, b2, t), '29000');
  perform pg_temp.check_value('redemption: paid share 4750, bonus 2350', null,
    format($q$select string_agg(a.code || '=' || l.debit::int, ',' order by a.code) from journal_lines l join journal_entries j on j.id = l.entry_id join accounts a on a.id = l.account_id
            where a.code in ('2300', '4020') and l.debit > 0 and j.source_type = 'day_end' and j.source_id = (select id from daily_closings where branch_id = %L and business_date = %L)$q$, b1, t), '2300=4750,4020=2350');
  perform pg_temp.check_value('opening balances posted once', null, $q$select count(*)::text from journal_entries where source_type = 'membership_opening'$q$, '1');
  perform pg_temp.check_value('expired membership written back', null,
    format($q$select (select status from customer_memberships where id = %L) || ':' || (select count(*) from journal_entries where source_type = 'membership_expiry' and source_id = %L)$q$, mem2, mem2), 'expired:1');
  perform pg_temp.check_value('balance sheet still balances', O, $q$select (public.balance_sheet(current_date + 1)->>'difference')::numeric::text$q$, '0.00');
  perform pg_temp.check_value('second posting adds nothing', ACC, $q$select (select sum(value::int) from jsonb_each_text(public.post_ledgers()))::text$q$, '0');
end $$;

select case when ok then 'PASS' else 'FAIL' end as result, name, detail from results order by ok, name;
select count(*) filter (where ok) as passed, count(*) filter (where not ok) as failed from results;
rollback;
