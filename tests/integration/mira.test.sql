-- =====================================================================
-- Sales Phase D tests: MIRA server tools, tokens, switches,
-- escalation, call log and access.
-- Run against a LOCAL or throwaway copy with migrations 1–17 and the seeds
-- applied — never production. One transaction, rolled back at the end.
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f tests/integration/mira.test.sql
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
create temp table tok (t text) on commit drop;
grant all on tok to authenticated, anon;

do $$
declare
  O   uuid := 'a0000000-0000-0000-0000-000000000001';
  M   uuid := 'a0000000-0000-0000-0000-000000000002';
  A   uuid := 'a0000000-0000-0000-0000-000000000003';
  D   uuid := 'a0000000-0000-0000-0000-000000000006';
  b2 uuid := (select id from public.branches where code = 'S25-002');
  cut uuid := (select s.id from services s join service_categories c on c.id = s.category_id where c.code = 'HAIR' and s.base_price < 5000 and s.active order by s.base_price limit 1);
  bridal uuid := (select s.id from services s join service_categories c on c.id = s.category_id where c.code = 'MAKEUP' and s.active limit 1);
  v jsonb; v_tok text; v_slot text; v_day date; n int; v_leads int;
begin
  -- next day the branch is open
  -- next day that has free slots for the service (open, and the right staff are not on their weekly off)
  perform set_config('request.jwt.claim.sub', O::text, true);
  v_day := (select g::date from generate_series(private.ist_date(now()) + 1, private.ist_date(now()) + 7, interval '1 day') g
             where exists (select 1 from public.appointment_availability(b2, cut, g::date)) order by g limit 1);

  -- ---------- Tokens and switches ----------
  perform pg_temp.check('Manager cannot create a token', M, $q$select create_agent_token('x')$q$, 'permission');
  perform set_config('request.jwt.claim.sub', O::text, true);
  v := create_agent_token('ElevenLabs test');
  v_tok := v->>'token'; insert into tok values (v_tok);
  insert into results values ('Token shown once, starts with mira_', v_tok like 'mira\_%' and length(v_tok) > 60, left(v_tok, 8));
  insert into results values ('Only the hash is stored', not exists (select 1 from agent_tokens where token_hash = v_tok), 'hash');
  perform pg_temp.check('Owner cannot read the token hash', O, $q$select token_hash from agent_tokens$q$, 'permission');
  perform pg_temp.check_value('Owner sees the token hint', O, $q$select count(*)::text from agent_tokens where active$q$, '1');
  perform pg_temp.check_value('Manager sees no tokens', M, $q$select count(*)::text from agent_tokens$q$, '0');

  perform pg_temp.check_value('Wrong token refused', null, $q$select mira_tool('mira_wrong', 'branches', '{}')->>'error'$q$, 'Not authorised');
  perform pg_temp.check_value('Switched off: live call refused', null,
    format($q$select (mira_tool(%L, 'branches', '{}')->>'error') like 'MIRA is switched off%%'$q$, v_tok), 'true');
  perform pg_temp.check('Cannot switch on before live communications', O, $q$select set_mira(true, false)$q$, 'live communications first');

  -- ---------- Read tools (test mode) ----------
  perform pg_temp.check_value('Test call lists the three real branches, not the demo one', null,
    format($q$select jsonb_array_length(mira_tool(%L, 'branches', '{"test":true}')->'branches')::text$q$, v_tok), '3');
  perform pg_temp.check_value('Prices hidden until the owner allows them', null,
    format($q$select (mira_tool(%L, 'services', '{"test":true,"query":"cut"}')->'services'->0->>'price_from') is null$q$, v_tok)::text, 'true');
  perform pg_temp.check_value('Offers: none live, so an empty list', null,
    format($q$select jsonb_array_length(mira_tool(%L, 'offers', '{"test":true}')->'offers')::text$q$, v_tok), '0');
  perform pg_temp.check_value('Availability returns real slots', null,
    format($q$select (jsonb_array_length(mira_tool(%L, 'availability', %L)->'slots') > 0)::text$q$, v_tok,
           jsonb_build_object('test', true, 'branch_code', 'S25-002', 'service_id', cut, 'date', v_day)), 'true');
  perform pg_temp.check_value('Bridal availability hands over to a person', null,
    format($q$select mira_tool(%L, 'availability', %L)->>'needs_person'$q$, v_tok,
           jsonb_build_object('test', true, 'branch_code', 'S25-002', 'service_id', bridal, 'date', v_day)), 'bridal');

  -- ---------- Test booking leaves nothing behind ----------
  v_slot := (mira_tool(v_tok, 'availability', jsonb_build_object('test', true, 'branch_code', 'S25-002', 'service_id', cut, 'date', v_day))->'slots'->0->>'starts_at');
  select count(*) into n from appointments;
  select count(*) into v_leads from leads;
  v := mira_tool(v_tok, 'book', jsonb_build_object('test', true, 'branch_code', 'S25-002', 'service_id', cut, 'starts_at', v_slot,
         'phone', '9999066001', 'name', 'Neha Test'));
  insert into results values ('Test booking returns a reference', (v->>'booked')::boolean and v->>'ref' like 'APT%' and (v->>'test')::boolean, v::text);
  insert into results values ('Test booking saved nothing', (select count(*) from appointments) = n and (select count(*) from leads) = v_leads, 'counts');
  insert into results values ('Tool call recorded, phone masked',
    exists (select 1 from mira_tool_calls where tool = 'book' and test and args->>'phone' = '…6001'), 'log');

  -- ---------- Live mode ----------
  update comm_settings set live_communications_enabled = true;
  perform pg_temp.check('Owner switches MIRA on', O, $q$select set_mira(true, false)$q$);
  perform pg_temp.check('Manager cannot switch MIRA', M, $q$select set_mira(false, false)$q$, 'permission');

  v := mira_tool(v_tok, 'book', jsonb_build_object('branch_code', 'S25-002', 'service_id', cut, 'starts_at', v_slot,
         'phone', '+91 99990 66001', 'name', 'Neha Test'));
  insert into results values ('Live booking made by MIRA', (v->>'ok')::boolean and (v->>'booked')::boolean, v::text);
  insert into results values ('Booking marked as made by MIRA, with a lead',
    exists (select 1 from appointments a join leads l on l.id = a.lead_id where a.ref = v->>'ref' and a.source = 'mira'
             and a.created_by = '00000000-0000-0000-0000-00000000a125' and l.stage = 'appointment_booked'), 'source');
  v := mira_tool(v_tok, 'book', jsonb_build_object('branch_code', 'S25-002', 'service_id', cut, 'starts_at', v_slot, 'phone', '9999066002', 'name', 'Second'));
  insert into results values ('Same slot cannot be booked twice', not (v->>'ok')::boolean, v::text);
  v := mira_tool(v_tok, 'book', jsonb_build_object('service_id', cut, 'starts_at', v_slot, 'phone', '9999066003', 'name', 'No branch'));
  insert into results values ('No branch: MIRA must ask which branch', not (v->>'ok')::boolean and v->>'error' like '%which branch%', v::text);

  v := mira_tool(v_tok, 'book', jsonb_build_object('branch_code', 'S25-002', 'service_id', bridal, 'starts_at', v_slot, 'phone', '9999066004', 'name', 'Bride'));
  insert into results values ('Bridal booking is handed over, not booked',
    v->>'action' = 'transfer' and v->>'reason' = 'bridal' and v->>'transfer_to' = '9871378037', v::text);
  insert into results values ('Hand-over creates an urgent task',
    exists (select 1 from followup_tasks where id = (v->>'task_id')::uuid and note like 'URGENT — Bridal%' and status = 'open'), 'task');

  v := mira_tool(v_tok, 'escalate', jsonb_build_object('reason', 'complaint', 'phone', '9999066005', 'name', 'Unhappy', 'details', 'Colour went wrong'));
  insert into results values ('Complaint without a branch still reaches a team',
    v->>'action' = 'transfer' and exists (select 1 from followup_tasks where id = (v->>'task_id')::uuid and note like 'URGENT — Complaint%'), v::text);

  v := mira_tool(v_tok, 'callback', jsonb_build_object('branch_code', 'S25-002', 'phone', '9999066006', 'name', 'Call me', 'reason', 'Wants smoothing price'));
  insert into results values ('Callback request creates a lead and a callback task',
    (v->>'callback')::boolean and exists (select 1 from followup_tasks where lead_id = (v->>'lead_id')::uuid and kind = 'callback' and status = 'open'), v::text);

  -- Spam-blocked caller
  perform set_config('request.jwt.claim.sub', O::text, true);
  perform mark_spam('9999066007', 'Telemarketing', null);
  perform private.act_as('00000000-0000-0000-0000-00000000a125');
  v := mira_tool(v_tok, 'services', jsonb_build_object('phone', '9999066007'));
  insert into results values ('Blocked caller gets nothing', (v->>'blocked')::boolean and v->'services' is null, v::text);

  -- End of call
  v := mira_tool(v_tok, 'end_call', jsonb_build_object('call_id', 'el-1', 'branch_code', 'S25-002', 'phone', '9999066006', 'outcome', 'callback',
         'language', 'hinglish', 'intent', 'Smoothing price', 'summary', 'Asked smoothing price; callback booked', 'duration_sec', 95,
         'recording_url', 'https://rec.example/1'));
  insert into results values ('Call logged with summary', (v->>'logged')::boolean and v->>'lead_id' is not null, v::text);
  insert into results values ('No recording link kept without consent',
    exists (select 1 from call_logs where provider_call_id = 'el-1' and recording_url is null and not recording_consent), 'consent');
  insert into results values ('Call appears on the lead timeline',
    exists (select 1 from lead_activities where lead_id = (v->>'lead_id')::uuid and kind = 'call_in' and summary like 'Call with MIRA:%'), 'timeline');
  v := mira_tool(v_tok, 'end_call', jsonb_build_object('call_id', 'el-1', 'branch_code', 'S25-002', 'phone', '9999066006', 'outcome', 'callback'));
  insert into results values ('Same call reported twice is logged once', (v->>'replay')::boolean and (select count(*) from call_logs where provider_call_id = 'el-1') = 1, v::text);
  v := mira_tool(v_tok, 'end_call', jsonb_build_object('call_id', 'el-2', 'branch_code', 'S25-002', 'phone', '9999066008', 'outcome', 'info_given',
         'recording_consent', true, 'recording_url', 'https://rec.example/2', 'summary', 'Asked hours'));
  insert into results values ('Recording kept when the caller consented',
    exists (select 1 from call_logs where provider_call_id = 'el-2' and recording_url = 'https://rec.example/2'), v::text);
  v := mira_tool(v_tok, 'end_call', jsonb_build_object('call_id', 'el-3', 'phone', '9999066007', 'outcome', 'info_given'));
  insert into results values ('Blocked number logged as spam, no lead',
    exists (select 1 from call_logs where provider_call_id = 'el-3' and outcome = 'spam' and lead_id is null), v::text);

  -- ---------- Price quoting switch ----------
  perform set_config('request.jwt.claim.sub', O::text, true);
  perform set_mira(true, true);
  perform pg_temp.check_value('Prices quoted once allowed', null,
    format($q$select (mira_tool(%L, 'services', '{"query":"cut"}')->'services'->0->>'price_from') is not null$q$, v_tok)::text, 'true');

  -- ---------- Owner test console ----------
  perform pg_temp.check_value('Manager can use the test console', M, $q$select (mira_test('branches', '{}')->>'test')$q$, 'true');
  perform pg_temp.check_value('After a test the manager is still the manager', M,
    $q$select (mira_test('branches', '{}')->>'test') || '/' || (mira_test('offers', '{}')->>'test') || '/' || private.current_app_role()$q$, 'true/true/manager');
  perform pg_temp.check('Receptionist cannot use the test console', D, $q$select mira_test('branches', '{}')$q$, 'permission');

  -- ---------- Staff call log ----------
  perform pg_temp.check('Receptionist logs an outgoing call', D,
    format($q$select log_call(%L)$q$, jsonb_build_object('direction', 'outbound', 'lead_id', (select id from leads where phone = '9999066006' limit 1),
           'outcome', 'no_answer', 'summary', 'Rang, no answer')));
  perform pg_temp.check_value('Unanswered call counted as an attempt', null,
    $q$select contact_attempts::text from leads where phone = '9999066006' limit 1$q$, '1');
  perform pg_temp.check_value('Receptionist sees own branch calls', D, $q$select (count(*) >= 3)::text from call_logs$q$, 'true');
  perform pg_temp.check_value('Stylist sees no calls', A, $q$select count(*)::text from call_logs$q$, '0');
  perform pg_temp.check('Stylist cannot log calls', A, $q$select log_call('{"summary":"x"}')$q$, 'permission');

  -- ---------- Treatment guide ----------
  perform pg_temp.check('Manager writes a guide entry', M, $q$select save_treatment_guide('{"topic":"T Protein treatment","aliases":["Protein","baal kamzor"],"service_category":"TREAT","what_it_is":"Adds protein to strengthen weak hair.","not_for":"Scalp problems: see a doctor.","approve":true}')$q$);
  perform pg_temp.check_value('Manager''s entry is a draft even if marked approve', null, $q$select status from treatment_guides where topic = 'T Protein treatment'$q$, 'draft');
  perform pg_temp.check_value('MIRA does not use drafts', null,
    format($q$select jsonb_array_length(mira_tool(%L, 'treatment_info', '{"query":"protein"}')->'guides')::text$q$, v_tok), '0');
  perform pg_temp.check_value('Nothing found: MIRA offers a consultation', null,
    format($q$select (mira_tool(%L, 'treatment_info', '{"query":"protein"}')->>'say_if_empty') like '%%consultation%%'$q$, v_tok)::text, 'true');
  perform pg_temp.check('Manager cannot approve', M, $q$select set_guide_status(id, 'approved') from treatment_guides where topic = 'T Protein treatment'$q$, 'permission');
  perform pg_temp.check('Owner approves', O, $q$select set_guide_status(id, 'approved') from treatment_guides where topic = 'T Protein treatment'$q$);
  perform pg_temp.check_value('MIRA finds it by topic', null,
    format($q$select mira_tool(%L, 'treatment_info', '{"query":"protein treatment"}')->'guides'->0->>'topic'$q$, v_tok), 'T Protein treatment');
  perform pg_temp.check_value('MIRA finds it by a Hinglish word', null,
    format($q$select mira_tool(%L, 'treatment_info', '{"query":"baal kamzor hai"}')->'guides'->0->>'topic'$q$, v_tok), 'T Protein treatment');
  perform pg_temp.check_value('Cautions and rules come with the answer', null,
    format($q$select ((r->'guides'->0->>'not_for') is not null and r->>'rules' like '%%never medical advice%%')::text from (select mira_tool(%L, 'treatment_info', '{"query":"protein"}') r) x$q$, v_tok), 'true');
  perform pg_temp.check('Manager edit sends it back to draft', M,
    $q$select save_treatment_guide(jsonb_build_object('id', id, 'topic', topic, 'what_it_is', 'Changed wording for strengthening hair.')) from treatment_guides where topic = 'T Protein treatment'$q$);
  perform pg_temp.check_value('Back to draft after a manager edit', null, $q$select status from treatment_guides where topic = 'T Protein treatment'$q$, 'draft');
  perform pg_temp.check('Receptionist cannot write guides', D, $q$select save_treatment_guide('{"topic":"X","what_it_is":"Something long enough"}')$q$, 'permission');
  perform pg_temp.check_value('Receptionist sees only approved guides', D, $q$select count(*)::text from treatment_guides where status <> 'approved'$q$, '0');
  perform pg_temp.check_value('Stylist can read approved guides', A, $q$select count(*) filter (where status <> 'approved')::text from treatment_guides$q$, '0');

  -- ---------- Revoke ----------
  perform pg_temp.check('Owner revokes the token', O, format($q$select revoke_agent_token(id) from agent_tokens where token_hint = %L$q$, right(v_tok, 4)));
  perform pg_temp.check_value('Revoked token refused', null, format($q$select mira_tool(%L, 'branches', '{"test":true}')->>'error'$q$, v_tok), 'Not authorised');
end $$;

-- The anonymous web role can reach only mira_tool
set local role anon;
do $$
begin
  begin perform public.mira_test('branches', '{}'); insert into results values ('Anon cannot use the test console', false, 'ran');
  exception when others then insert into results values ('Anon cannot use the test console', true, sqlerrm); end;
  begin perform 1 from public.call_logs; insert into results values ('Anon cannot read calls', false, 'read');
  exception when others then insert into results values ('Anon cannot read calls', true, sqlerrm); end;
  insert into results values ('Anon can call mira_tool (token required)', public.mira_tool('nope', 'branches', '{}')->>'error' = 'Not authorised', 'ok');
end $$;
reset role;

select name, detail from results where not ok;
select ok, count(*) from results group by ok;

do $$
declare n int := (select count(*) from results where not ok);
begin
  if n > 0 then raise exception '% test(s) failed', n; end if;
  raise notice 'All % Phase D tests passed', (select count(*) from results);
end $$;

rollback;
