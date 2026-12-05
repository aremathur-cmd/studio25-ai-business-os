-- =====================================================================
-- Sales & Customer Engagement (Phase A) database tests: leads, pipeline,
-- follow-ups, consent, attribution, demo-mode safety and access control.
-- Run against a LOCAL or throwaway copy with migrations 1–12 and the seeds (incl. seed_crm.sql)
-- applied — never production. One transaction, rolled back at the end.
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f tests/integration/crm.test.sql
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
  A   uuid := 'a0000000-0000-0000-0000-000000000003';   -- employee
  M51 uuid := 'a0000000-0000-0000-0000-000000000004';   -- manager, Sector 51
  ACC uuid := 'a0000000-0000-0000-0000-000000000005';
  b1 uuid := (select id from public.branches where code = 'S25-001');
  b2 uuid := (select id from public.branches where code = 'S25-002');
  v_lead uuid; v jsonb; v_inv uuid; v_cust uuid; v_camp uuid; v_task uuid; other uuid;
begin
  -- ---------- 1. Capture ----------
  perform set_config('request.jwt.claim.sub', M::text, true);
  v := public.create_lead(jsonb_build_object('full_name', 'Test Caller', 'phone', '+91 98111 22333', 'source_code', 'call_in',
         'branch_id', b2, 'service_category', 'MAKEUP', 'service_interest', 'Bridal makeup', 'est_value', 30000,
         'preferred_at', now() + interval '1 day', 'client_key', 'test-call-0001'));
  v_lead := (v->>'id')::uuid;
  insert into results values ('An incoming call creates a lead', v_lead is not null, v::text);
  perform pg_temp.check_value('The phone number is normalised', null, format('select phone from leads where id = %L', v_lead), '9811122333');
  perform pg_temp.check_value('A bridal enquiry with a near date is hot', null, format('select temperature from leads where id = %L', v_lead), 'hot');
  perform pg_temp.check_value('A hot lead gets a first call within 5 minutes', null,
    format($q$select (min(due_at) <= now() + interval '6 minutes')::text from followup_tasks where lead_id = %L and status = 'open'$q$, v_lead), 'true');
  perform pg_temp.check_value('Every new lead has an owner and next action', null,
    format('select (assigned_to is not null and next_action is not null)::text from leads where id = %L', v_lead), 'true');
  perform pg_temp.check_value('A repeated webhook returns the same lead', M,
    $q$select (create_lead('{"full_name":"Test Caller","phone":"9811122333","source_code":"call_in","client_key":"test-call-0001"}'::jsonb)->>'replay')$q$, 'true');
  perform pg_temp.check_value('The same person and service is not duplicated', M,
    format($q$select (create_lead(jsonb_build_object('full_name','Test Caller','phone','09811122333','source_code','whatsapp','branch_id',%L,'service_category','MAKEUP'))->>'duplicate')$q$, b2), 'true');
  perform pg_temp.check_value('Only one open opportunity exists for it', null,
    $q$select count(*)::text from leads where phone = '9811122333' and service_category = 'MAKEUP'$q$, '1');
  perform pg_temp.check('A different service is a separate opportunity', M,
    format($q$select create_lead(jsonb_build_object('full_name','Test Caller','phone','9811122333','source_code','whatsapp','branch_id',%L,'service_category','NAILS'))$q$, b2));
  perform pg_temp.check('An invalid number is refused', M, $q$select create_lead('{"full_name":"X","phone":"12345","source_code":"manual"}'::jsonb)$q$, 'valid 10-digit');

  -- ---------- 2. Pipeline rules ----------
  perform pg_temp.check('Nobody can mark a lead paid by hand', M, format($q$select move_lead(%L, 'converted')$q$, v_lead), 'paid and verified');
  perform pg_temp.check('Lost needs a reason', M, format($q$select move_lead(%L, 'lost')$q$, v_lead), 'why');
  perform pg_temp.check('Customer reply is recorded', M, format($q$select log_lead_activity(%L, 'whatsapp_in', 'Asked for bridal portfolio')$q$, v_lead));
  perform pg_temp.check_value('A reply moves the lead to contacted and counts', null,
    format('select stage || ''/'' || inbound_replies from leads where id = %L', v_lead), 'contacted/2');
  perform pg_temp.check('Lead is qualified with a next action', M,
    format($q$select move_lead(%L, 'qualified', null, null, 'Send portfolio', now() + interval '2 hours')$q$, v_lead));
  perform pg_temp.check('A follow-up is scheduled', M, format($q$select schedule_followup(%L, now() + interval '1 day', 'whatsapp', 'Share bridal portfolio')$q$, v_lead));
  select id into v_task from followup_tasks where lead_id = v_lead and status = 'open' order by due_at limit 1;
  perform pg_temp.check('Completing a follow-up needs an outcome', M, format($q$select complete_followup(%L, '')$q$, v_task), 'what happened');
  perform pg_temp.check('The follow-up is completed', M, format($q$select complete_followup(%L, 'Spoke; wants Saturday trial')$q$, v_task));
  perform pg_temp.check_value('The timeline is chronological and complete', null,
    format($q$select (count(*) >= 6)::text from lead_activities where lead_id = %L$q$, v_lead), 'true');

  -- ---------- 3. Access ----------
  select id into other from leads where branch_id = b1 limit 1;
  perform pg_temp.check_value('A manager sees only their branches'' leads', M, format('select count(*) filter (where branch_id <> %L)::text from leads', b2), '0');
  perform pg_temp.check('A manager cannot change another branch''s lead', M, format($q$select log_lead_activity(%L, 'note', 'x')$q$, other), 'access');
  perform pg_temp.check_value('Stylists cannot see leads', A, 'select count(*)::text from leads', '0');
  perform pg_temp.check('Stylists cannot create leads', A, $q$select create_lead('{"full_name":"X","phone":"9811100000","source_code":"manual"}'::jsonb)$q$, 'permission');
  perform pg_temp.check_value('The accountant cannot see leads', ACC, 'select count(*)::text from leads', '0');
  perform pg_temp.check_value('The owner sees every branch', O, 'select (count(distinct branch_id) = 4)::text from leads', 'true');
  perform pg_temp.check('Leads cannot be edited directly', M, format($q$update leads set stage = 'converted' where id = %L$q$, v_lead), 'permission');

  -- ---------- 4. Consent, opt-out and demo-mode safety ----------
  perform pg_temp.check_value('Demo mode blocks every outbound message', null,
    format($q$select private.comm_block_reason(org_id, phone, 'whatsapp') from leads where id = %L$q$, v_lead), 'Demo mode: live communications are switched off');
  perform pg_temp.check_value('All live switches are off', null,
    $q$select (live_communications_enabled or live_outbound_calls_enabled or live_whatsapp_enabled or live_marketing_campaigns_enabled)::text from comm_settings$q$, 'false');
  perform pg_temp.check('The customer opts out of everything', M, format($q$select set_consent(%L, 'all', false)$q$, v_lead));
  perform pg_temp.check_value('Opt-out closes all their open leads', null, $q$select count(*)::text from leads where phone = '9811122333' and stage <> 'opted_out'$q$, '0');
  perform pg_temp.check_value('Opt-out cancels every follow-up', null,
    $q$select count(*)::text from followup_tasks t join leads l on l.id = t.lead_id where l.phone = '9811122333' and t.status = 'open'$q$, '0');
  perform pg_temp.check_value('Opt-out is enforced on the server', null,
    format($q$select private.comm_block_reason(org_id, phone, 'call') from leads where id = %L$q$, v_lead), 'On the do-not-contact list');
  perform pg_temp.check('No new follow-up for a closed lead', M, format($q$select schedule_followup(%L, now() + interval '1 day')$q$, v_lead), 'closed');

  -- ---------- 5. Conversion and attribution ----------
  perform pg_temp.check_value('Every attributed lead is converted', null,
    $q$select count(*)::text from lead_conversions c join leads l on l.id = c.lead_id where l.stage <> 'converted'$q$, '0');
  perform pg_temp.check_value('Each invoice is attributed once', null,
    'select count(*)::text from (select invoice_id from lead_conversions group by 1 having count(*) > 1) x', '0');
  perform pg_temp.check_value('Only paid, verified invoices count', null,
    $q$select count(*)::text from lead_conversions c join invoices i on i.id = c.invoice_id
        where i.status <> 'paid' or exists (select 1 from payments p where p.invoice_id = i.id and p.status <> 'verified')$q$, '0');
  perform pg_temp.check_value('Converted revenue reaches its campaign', O,
    $q$select ((select coalesce(sum((x->>'revenue')::numeric), 0) from jsonb_array_elements(sales_overview('2026-11-01', current_date + 1)->'by_campaign') x)
              = (select sum(collected) from lead_conversions where campaign_id is not null))::text$q$, 'true');

  -- A booked lead becomes paid business only once its invoice is paid and verified
  select c.id, i.id into v_cust, v_inv from customers c join invoices i on i.customer_id = c.id and i.status = 'paid'
   where not exists (select 1 from lead_conversions x where x.invoice_id = i.id)
     and not exists (select 1 from leads l where l.phone = c.phone)
     and not exists (select 1 from payments p where p.invoice_id = i.id and p.status <> 'verified')
   order by i.business_date desc limit 1;
  select id into v_camp from campaigns order by code limit 1;
  insert into leads (org_id, lead_no, full_name, phone, branch_id, source_code, campaign_id, stage, next_action, created_at, is_demo)
  select org_id, 'LD-TEST-1', full_name, phone, (select branch_id from invoices where id = v_inv), 'instagram', v_camp, 'appointment_booked',
         'Expect visit', (select business_date from invoices where id = v_inv)::timestamp - interval '2 days', true
    from customers where id = v_cust returning id into v_lead;
  update payments set status = 'pending' where invoice_id = v_inv;
  perform pg_temp.check_value('An unverified payment is not paid business', O, 'select (attribute_conversions()->>''attributed'')', '0');
  update payments set status = 'verified', verified_at = now() where invoice_id = v_inv;
  perform pg_temp.check_value('A verified payment converts the lead', O, 'select (attribute_conversions()->>''attributed'')', '1');
  perform pg_temp.check_value('The conversion carries the campaign', null,
    format('select (campaign_id = %L)::text from lead_conversions where lead_id = %L', v_camp, v_lead), 'true');
  update invoices set status = 'void' where id = v_inv;
  perform pg_temp.check_value('A refund adjusts the attributed revenue', O, 'select (attribute_conversions()->>''refunds'')', '1');
  perform pg_temp.check_value('Collected net of refund is zero for it', null,
    format('select (collected - refunded)::text from lead_conversions where lead_id = %L', v_lead), '0.00');
  perform pg_temp.check('A manager may run attribution', M, 'select attribute_conversions()');
  perform pg_temp.check('Stylists may not', A, 'select attribute_conversions()', 'permission');

  -- ---------- 6. Reports ----------
  perform pg_temp.check_value('Owner command centre returns figures', O,
    $q$select ((sales_overview(current_date - 40, current_date)->>'leads')::int > 100)::text$q$, 'true');
  perform pg_temp.check_value('Manager figures cover only their branch', M,
    format($q$select ((sales_overview(current_date - 40, current_date)->>'leads')::int = (select count(*) from leads where branch_id = %L and private.ist_date(created_at) >= current_date - 40))::text$q$, b2), 'true');
  perform pg_temp.check('Only the owner changes communication rules', M, $q$select update_comm_settings('10:00', '20:00', 6, 15000)$q$, 'permission');
end $$;

select case when ok then 'PASS' else 'FAIL' end as result, name, detail from results order by ok, name;

do $$
declare n int := (select count(*) from results where not ok);
begin
  if n > 0 then raise exception '% test(s) failed', n; end if;
  raise notice 'All % CRM tests passed', (select count(*) from results);
end $$;

rollback;
