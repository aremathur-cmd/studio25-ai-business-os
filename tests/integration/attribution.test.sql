-- =====================================================================
-- Sales Phase F tests: campaign spend (entry, CSV import, corrections), the attribution report
-- (cost per lead, cost per customer, ROAS, conversion, refunds, period and branch filters),
-- the export, access by role, and the WhatsApp opted-out fix.
-- Run against a LOCAL or throwaway copy with migrations 1–22 applied — never production.
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f tests/integration/attribution.test.sql
-- =====================================================================
begin;

create temp table results (name text, ok boolean, detail text) on commit drop;
grant all on results to authenticated, anon;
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

insert into auth.users (id, email) values ('a0000000-0000-0000-0000-000000000006', 't-desk@test') on conflict do nothing;
insert into public.profiles (id, org_id, role, full_name)
values ('a0000000-0000-0000-0000-000000000006', '00000000-0000-0000-0000-000000000025', 'receptionist', 'T Desk') on conflict do nothing;
insert into public.user_branch_access (user_id, branch_id) select 'a0000000-0000-0000-0000-000000000006', id from public.branches where code = 'S25-002';

create temp table ids (k text primary key, v text) on commit drop;
grant all on ids to authenticated, anon;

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
  org uuid := (select org_id from public.branches where code = 'S25-001');
  today date := private.ist_date(now());
  cmp uuid; v jsonb; c jsonb; l1 uuid; l2 uuid; l3 uuid; l4 uuid;
begin
  insert into public.campaigns (org_id, code, name, channel, branch_id, objective, status, start_date, end_date, budget)
  values (org, 'TST-F1', 'Test keratin push', 'Google Ads', b1, 'Leads', 'live', today - 10, today + 10, 10000) returning id into cmp;
  insert into ids values ('cmp', cmp::text);

  -- ---------- Who can see it ----------
  perform pg_temp.check('stylist cannot open the report', A, format($q$select public.attribution_report(%L, %L)$q$, today - 7, today), 'permission');
  perform pg_temp.check('manager cannot open the report', M, format($q$select public.attribution_report(%L, %L)$q$, today - 7, today), 'permission');
  perform pg_temp.check('front desk cannot open the report', D, format($q$select public.attribution_report(%L, %L)$q$, today - 7, today), 'permission');
  perform pg_temp.check('accountant can open the report', ACC, format($q$select public.attribution_report(%L, %L)$q$, today - 7, today));
  perform pg_temp.check('owner can open the report', O, format($q$select public.attribution_report(%L, %L)$q$, today - 7, today));
  perform pg_temp.check('backwards period refused', O, format($q$select public.attribution_report(%L, %L)$q$, today, today - 1), 'valid period');
  perform pg_temp.check('over 400 days refused', O, format($q$select public.attribution_report(%L, %L)$q$, today - 500, today), '400 days');
  perform pg_temp.check('stylist cannot export', A, format($q$select * from public.attribution_leads(%L, %L)$q$, today - 7, today), 'permission');

  -- ---------- Spend ----------
  perform pg_temp.check('manager cannot record spend', M, format($q$select public.record_campaign_spend(%L, %L, 500)$q$, cmp, today), 'permission');
  perform pg_temp.check('accountant records spend', ACC, format($q$select public.record_campaign_spend(%L, %L, 1500, 40, 2000)$q$, cmp, today));
  perform pg_temp.check('owner corrects the same day', O, format($q$select public.record_campaign_spend(%L, %L, 2500, 60, 3000)$q$, cmp, today));
  insert into results values ('same day replaced, not added', (select count(*) = 1 and sum(amount) = 2500 from campaign_spend where campaign_id = cmp), null);
  perform pg_temp.check('future spend refused', O, format($q$select public.record_campaign_spend(%L, %L, 100)$q$, cmp, today + 1), 'today or earlier');
  perform pg_temp.check('negative spend refused', O, format($q$select public.record_campaign_spend(%L, %L, -5)$q$, cmp, today), 'between');
  perform pg_temp.check('spend long before the campaign refused', O, format($q$select public.record_campaign_spend(%L, %L, 100)$q$, cmp, today - 40), 'before the campaign');
  perform pg_temp.check('nobody writes spend directly', O,
    format($q$insert into campaign_spend (org_id, campaign_id, spend_date, amount) values (%L, %L, %L, 1)$q$, org, cmp, today - 3), 'permission denied');
  perform pg_temp.check_value('accountant sees campaigns to record spend', ACC, $q$select (count(*) > 0)::text from campaigns$q$, 'true');
  perform pg_temp.check_value('stylist sees no campaigns', A, $q$select count(*)::text from campaigns$q$, '0');
  perform pg_temp.check_value('manager sees no spend rows', M, $q$select count(*)::text from campaign_spend$q$, '0');
  perform pg_temp.check_value('accountant sees spend rows', ACC, format($q$select count(*)::text from campaign_spend where campaign_id = %L$q$, cmp), '1');

  -- CSV import: good rows saved, bad rows reported by line
  perform set_config('request.jwt.claim.sub', ACC::text, true);
  execute 'set local role authenticated';
  v := public.import_campaign_spend(jsonb_build_array(
    jsonb_build_object('campaign', 'tst-f1', 'date', (today - 1)::text, 'amount', '1000', 'clicks', '30'),
    jsonb_build_object('campaign', 'TST-F1', 'date', (today - 2)::text, 'amount', 500),
    jsonb_build_object('campaign', 'NOPE-9', 'date', (today - 2)::text, 'amount', 500),
    jsonb_build_object('campaign', 'TST-F1', 'date', '07/12/2026', 'amount', 500),
    jsonb_build_object('campaign', 'TST-F1', 'date', (today - 3)::text, 'amount', 'abc')));
  execute 'reset role';
  insert into results values ('import saves the good rows', (v->>'imported')::int = 2, v::text);
  insert into results values ('import reports bad lines', jsonb_array_length(v->'errors') = 3
    and (v->'errors'->0->>'line') = '3' and (v->'errors'->0->>'error') like 'Unknown campaign%'
    and (v->'errors'->1->>'error') like 'Date must be%' and (v->'errors'->2->>'error') like '%numbers%', v::text);
  insert into results values ('campaign total follows daily spend', (select spend from campaigns where id = cmp) = 4000, null);
  perform pg_temp.check('import of nothing refused', O, $q$select public.import_campaign_spend('[]')$q$, 'No rows');

  -- ---------- The numbers ----------
  perform set_config('request.jwt.claim.sub', O::text, true);
  execute 'set local role authenticated';
  l1 := (public.create_lead(jsonb_build_object('full_name', 'Test One', 'phone', '9990022001', 'branch_id', b1, 'source_code', 'google_ads', 'campaign_id', cmp))->>'id')::uuid;
  l2 := (public.create_lead(jsonb_build_object('full_name', 'Test Two', 'phone', '9990022002', 'branch_id', b1, 'source_code', 'google_ads', 'campaign_id', cmp))->>'id')::uuid;
  l3 := (public.create_lead(jsonb_build_object('full_name', 'Test Three', 'phone', '9990022003', 'branch_id', b1, 'source_code', 'google_ads', 'campaign_id', cmp))->>'id')::uuid;
  l4 := (public.create_lead(jsonb_build_object('full_name', 'Test Four', 'phone', '9990022004', 'branch_id', b1, 'source_code', 'google_ads', 'campaign_id', cmp))->>'id')::uuid;
  execute 'reset role';
  -- one of them paid ₹3,000 on a verified invoice
  insert into public.lead_conversions (org_id, lead_id, invoice_id, customer_id, branch_id, campaign_id, source_code, invoiced, collected, business_date)
  select org, l1, i.id, i.customer_id, b1, cmp, 'google_ads', 3000, 3000, today from public.invoices i
   where not exists (select 1 from public.lead_conversions x where x.invoice_id = i.id) limit 1;
  update public.leads set stage = 'converted' where id = l1;

  perform set_config('request.jwt.claim.sub', O::text, true);
  execute 'set local role authenticated';
  v := public.attribution_report(today - 7, today);
  execute 'reset role';
  select x into c from jsonb_array_elements(v->'campaigns') x where x->>'code' = 'TST-F1';
  insert into results values ('campaign spend counted for the period', (c->>'spend')::numeric = 4000, c::text);
  insert into results values ('campaign leads counted', (c->>'leads')::int = 4, c::text);
  insert into results values ('cost per lead = spend / leads', (c->>'cost_per_lead')::numeric = 1000, c::text);
  insert into results values ('cost per customer = spend / customers', (c->>'cost_per_customer')::numeric = 4000, c::text);
  insert into results values ('ROAS = revenue / spend', (c->>'roas')::numeric = 0.75, c::text);
  insert into results values ('conversion rate', (c->>'conversion_pct')::numeric = 25.0, c::text);
  insert into results values ('clicks summed', (c->>'clicks')::int = 90, c::text);
  insert into results values ('weekly trend covers the period', jsonb_array_length(v->'weeks') between 2 and 3, null);
  insert into results values ('totals include the test spend', (v->'totals'->>'spend')::numeric >= 4000, null);

  -- Spend outside the period is not counted
  perform set_config('request.jwt.claim.sub', O::text, true);
  execute 'set local role authenticated';
  v := public.attribution_report(today, today);
  execute 'reset role';
  select x into c from jsonb_array_elements(v->'campaigns') x where x->>'code' = 'TST-F1';
  insert into results values ('only today''s spend for a one-day period', (c->>'spend')::numeric = 2500, c::text);

  -- A refund (voided invoice) comes off revenue
  update public.lead_conversions set refunded = 3000 where lead_id = l1;
  perform set_config('request.jwt.claim.sub', O::text, true);
  execute 'set local role authenticated';
  v := public.attribution_report(today - 7, today);
  execute 'reset role';
  select x into c from jsonb_array_elements(v->'campaigns') x where x->>'code' = 'TST-F1';
  insert into results values ('refund removes the revenue', (c->>'revenue')::numeric = 0 and (c->>'refunded')::numeric = 3000 and (c->>'roas')::numeric = 0, c::text);

  -- Branch filter
  perform set_config('request.jwt.claim.sub', O::text, true);
  execute 'set local role authenticated';
  v := public.attribution_report(today - 7, today, b2);
  execute 'reset role';
  insert into results values ('Sector 51 campaign not in the Sector 119 view',
    not exists (select 1 from jsonb_array_elements(v->'campaigns') x where x->>'code' = 'TST-F1'), null);
  insert into results values ('branch view reports spend shared by all branches', v ? 'shared_spend_note' and v->>'shared_spend_note' is not null, null);

  -- Export
  perform pg_temp.check_value('accountant exports one row per lead', ACC,
    format($q$select (count(*) filter (where lead_no is not null))::text from public.attribution_leads(%L, %L) where campaign like 'TST-F1%%'$q$, today - 7, today), '4');
  perform pg_temp.check_value('export shows net revenue after refund', ACC,
    format($q$select sum(revenue)::text || '/' || sum(refunded)::text from public.attribution_leads(%L, %L) where campaign like 'TST-F1%%'$q$, today - 7, today), '0.00/3000.00');

  -- ---------- WhatsApp: opted-out chats are not waiting ----------
  perform set_config('request.jwt.claim.sub', M::text, true);
  execute 'set local role authenticated';
  v := public.wa_simulate_inbound('9990022009', 'Opt Test', 'hello', b2);
  v := public.wa_simulate_inbound('9990022009', 'Opt Test', 'Stop!', b2);
  execute 'reset role';
  insert into results values ('STOP shows as opted out in the list', (select last_preview from wa_threads where phone = '9990022009') = 'Opted out (STOP)', null);
end $$;

select case when ok then 'PASS' else 'FAIL' end as result, name, detail from results order by ok, name;
select count(*) filter (where ok) as passed, count(*) filter (where not ok) as failed from results;
rollback;
