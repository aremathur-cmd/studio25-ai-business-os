-- =====================================================================
-- Phase G groundwork tests: central number, branch hand-over mobiles, MIRA transfers,
-- automation tokens (hourly booking messages, daily spend import) and the go-live checklist.
-- Nothing here sends anything. Run against a LOCAL or throwaway copy with migrations 1–23 — never production.
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f tests/integration/go-live.test.sql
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

do $$
declare
  O   uuid := 'a0000000-0000-0000-0000-000000000001';
  M   uuid := 'a0000000-0000-0000-0000-000000000002';
  A   uuid := 'a0000000-0000-0000-0000-000000000003';
  M51 uuid := 'a0000000-0000-0000-0000-000000000004';
  ACC uuid := 'a0000000-0000-0000-0000-000000000005';
  b1 uuid := (select id from public.branches where code = 'S25-001');
  b2 uuid := (select id from public.branches where code = 'S25-002');
  v jsonb; v_auto text; v_wa text; v_mira text; n int; cmp text; yday text := (private.ist_date(now()) - 1)::text;
begin
  -- ---------- Central number ----------
  perform pg_temp.check('manager cannot set the central number', M, $q$select public.set_central_line('01204567890', 'fallback', 20)$q$, 'permission');
  perform pg_temp.check('owner sets the central number', O, $q$select public.set_central_line('+91 120 456 7890', 'fallback', 20)$q$);
  insert into results values ('number stored as digits, +91 removed', (select central_number from comm_settings limit 1) = '1204567890', null);
  perform pg_temp.check('bad answer mode refused', O, $q$select public.set_central_line('1204567890', 'always', 20)$q$, 'Choose how MIRA');
  perform pg_temp.check('ring time out of range refused', O, $q$select public.set_central_line('1204567890', 'fallback', 5)$q$, '10 to 60');
  perform pg_temp.check('short number refused', O, $q$select public.set_central_line('12345', 'first', 20)$q$, '10-digit');
  insert into results values ('live switches untouched', not (select live_communications_enabled from comm_settings limit 1), null);

  -- ---------- Hand-over mobiles ----------
  perform pg_temp.check('Sector 51 manager cannot set Sector 119', M51, format($q$select public.set_transfer_phone(%L, '9810000119')$q$, b2), 'access to this branch');
  perform pg_temp.check('Sector 119 manager sets their branch', M, format($q$select public.set_transfer_phone(%L, '98100 00119')$q$, b2));
  perform pg_temp.check('landline refused for hand-over', M, format($q$select public.set_transfer_phone(%L, '01204567890')$q$, b2), 'mobile');
  insert into results values ('hand-over mobile stored', (select transfer_phone from branch_profiles where branch_id = b2) = '9810000119', null);
  perform pg_temp.check('stylist cannot set hand-over', A, format($q$select public.set_transfer_phone(%L, '9810000001')$q$, b1), 'permission');

  -- ---------- Tokens ----------
  perform set_config('request.jwt.claim.sub', O::text, true);
  execute 'set local role authenticated';
  v_auto := (public.create_agent_token('n8n automations', 'automation'))->>'token';
  v_wa := (public.create_agent_token('n8n WhatsApp', 'whatsapp'))->>'token';
  v_mira := (public.create_agent_token('ElevenLabs'))->>'token';
  execute 'reset role';
  insert into results values ('automation token has auto_ prefix', v_auto like 'auto\_%', null);
  perform pg_temp.check_value('WhatsApp token cannot run automations', null,
    format($q$select public.automation_run(%L, 'queue_messages')->>'error'$q$, v_wa), 'Not authorised');
  perform pg_temp.check_value('automation token cannot post WhatsApp', null,
    format($q$select public.wa_inbound(%L, '{"from":"9990033001","text":"hi"}')->>'error'$q$, v_auto), 'Not authorised');
  perform pg_temp.check_value('automation token cannot run MIRA', null,
    format($q$select public.mira_tool(%L, 'branches', '{"test":true}')->>'error'$q$, v_auto), 'Not authorised');
  perform pg_temp.check_value('unknown job refused', null, format($q$select public.automation_run(%L, 'send_everything')->>'error'$q$, v_auto), 'Unknown job');

  -- ---------- MIRA hands over to the branch mobile ----------
  execute 'set local role anon';
  v := public.mira_tool(v_mira, 'escalate', jsonb_build_object('test', true, 'branch_code', 'S25-002', 'phone', '9990033002',
         'reason', 'bridal', 'details', 'Bridal package for March'));
  execute 'reset role';
  insert into results values ('escalation transfers to the Sector 119 hand-over mobile', v->'result'->>'transfer_to' = '9810000119' or v->>'transfer_to' = '9810000119', v::text);
  execute 'set local role anon';
  v := public.mira_tool(v_mira, 'escalate', jsonb_build_object('test', true, 'branch_code', 'S25-003', 'phone', '9990033003',
         'reason', 'complaint', 'details', 'Unhappy with colour'));
  execute 'reset role';
  insert into results values ('branch without hand-over mobile falls back to its listed number',
    coalesce(v->'result'->>'transfer_to', v->>'transfer_to') = (select phone from branch_profiles p join branches b on b.id = p.branch_id where b.code = 'S25-003'), v::text);

  -- ---------- Hourly booking messages from n8n ----------
  update public.wa_templates set status = 'approved' where key in ('appointment_confirmation', 'appointment_reminder');
  execute 'set local role anon';
  v := public.automation_run(v_auto, 'queue_messages');
  execute 'reset role';
  insert into results values ('n8n queues booking messages for all branches', (v->>'ok')::boolean and (v->>'queued')::int > 0, v::text);
  insert into results values ('still demo: nothing queued for sending', not exists (select 1 from wa_messages where status = 'queued'), null);
  execute 'set local role anon';
  v := public.automation_run(v_auto, 'queue_messages');
  execute 'reset role';
  insert into results values ('second run adds nothing', (v->>'queued')::int = 0, v::text);
  perform pg_temp.check('manager still prepares messages from the app', M, $q$select public.wa_queue_appointment_messages()$q$);
  perform pg_temp.check('stylist still cannot', A, $q$select public.wa_queue_appointment_messages()$q$, 'permission');

  -- ---------- Daily spend import from n8n ----------
  select code into cmp from campaigns where status = 'live' and start_date <= current_date - 1 order by code limit 1;
  execute 'set local role anon';
  v := public.automation_run(v_auto, 'import_spend', jsonb_build_object('rows', jsonb_build_array(
         jsonb_build_object('campaign', cmp, 'date', yday, 'amount', 812.5, 'clicks', 41, 'impressions', 2300),
         jsonb_build_object('campaign', 'NOPE', 'date', yday, 'amount', 10))));
  execute 'reset role';
  insert into results values ('spend import saves good rows, reports bad ones', (v->>'imported')::int = 1 and jsonb_array_length(v->'errors') = 1, v::text);
  insert into results values ('imported spend marked as import',
    exists (select 1 from campaign_spend s join campaigns c on c.id = s.campaign_id where c.code = cmp and s.amount = 812.5 and s.source = 'import'), null);
  perform pg_temp.check('accountant still records by hand', ACC,
    format($q$select public.record_campaign_spend((select id from campaigns where code = %L), %L, 900)$q$, cmp, private.ist_date(now()) - 2));
  perform pg_temp.check('accountant CSV import still works', ACC,
    format($q$select public.import_campaign_spend(jsonb_build_array(jsonb_build_object('campaign', %L, 'date', %L, 'amount', 100)))$q$, cmp, (private.ist_date(now()) - 3)::text));
  perform pg_temp.check('manager still cannot record spend', M,
    format($q$select public.record_campaign_spend((select id from campaigns where code = %L), %L, 900)$q$, cmp, private.ist_date(now()) - 2), 'permission');

  -- Match by the exact ad-platform name instead of the code
  perform pg_temp.check('manager cannot link ad names', M, format($q$select public.set_campaign_ad_name((select id from campaigns where code = %L), 'Studio 25 Bridal Makeup')$q$, cmp), 'permission');
  perform pg_temp.check('owner links the Google Ads name', O, format($q$select public.set_campaign_ad_name((select id from campaigns where code = %L), 'Studio 25 Bridal Makeup')$q$, cmp));
  execute 'set local role anon';
  v := public.automation_run(v_auto, 'import_spend', jsonb_build_object('rows', jsonb_build_array(
         jsonb_build_object('campaign', 'studio 25 bridal makeup', 'date', yday, 'amount', 640, 'clicks', 22))));
  execute 'reset role';
  insert into results values ('spend matched by ad-platform name', (v->>'imported')::int = 1, v::text);
  insert into results values ('name-matched spend lands on the right campaign',
    exists (select 1 from campaign_spend s join campaigns c on c.id = s.campaign_id where c.code = cmp and s.amount = 640), null);
  perform pg_temp.check('same ad name on two campaigns refused', O,
    format($q$select public.set_campaign_ad_name((select id from campaigns where code <> %L and status = 'live' limit 1), 'STUDIO 25 BRIDAL MAKEUP')$q$, cmp), 'already uses');

  -- ---------- Checklist ----------
  perform pg_temp.check('manager cannot see the go-live checklist', M, $q$select public.go_live_checklist()$q$, 'permission');
  perform set_config('request.jwt.claim.sub', O::text, true);
  execute 'set local role authenticated';
  v := public.go_live_checklist();
  execute 'reset role';
  insert into results values ('checklist has 7 items', jsonb_array_length(v->'items') = 7, v::text);
  insert into results values ('checklist knows the central number', (select (x->>'done')::boolean from jsonb_array_elements(v->'items') x where x->>'key' = 'central_number'), null);
  insert into results values ('not ready: hand-overs and templates missing', not (v->>'ready')::boolean, null);
  insert into results values ('no item is left blank', not exists (select 1 from jsonb_array_elements(v->'items') x where x->'done' = 'null'::jsonb), v::text);
  insert into results values ('approval item never ticks itself', not (select (x->>'done')::boolean from jsonb_array_elements(v->'items') x where x->>'key' = 'approval'), null);
end $$;

select case when ok then 'PASS' else 'FAIL' end as result, name, detail from results order by ok, name;
select count(*) filter (where ok) as passed, count(*) filter (where not ok) as failed from results;
rollback;
