-- =====================================================================
-- Sales Phase E tests: WhatsApp inbox — webhook tokens, branch access, demo-mode
-- sending, 24-hour window, templates and approval, STOP, spam, live queue and
-- receipts, appointment confirmations/reminders.
-- Run against a LOCAL or throwaway copy with migrations 1–21 and the seeds
-- (including seed_wa_templates.sql) applied — never production. Rolled back at the end.
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f tests/integration/whatsapp.test.sql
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
  v jsonb; th uuid; th2 uuid; n int; v_wa text; v_mira text; v_lead uuid;
begin
  -- ---------- Tokens ----------
  perform set_config('request.jwt.claim.sub', O::text, true);
  v_wa := (public.create_agent_token('n8n WhatsApp', 'whatsapp'))->>'token';
  v_mira := (public.create_agent_token('ElevenLabs'))->>'token';
  insert into ids values ('wa', v_wa), ('mira', v_mira);
  insert into results values ('whatsapp token has wa_ prefix', v_wa like 'wa\_%', v_wa);
  insert into results values ('one-argument token is MIRA scope', (select scope from agent_tokens where token_hint = right(v_mira, 4) order by created_at desc limit 1) = 'mira', null);

  perform pg_temp.check_value('wrong token refused', null, $q$select public.wa_inbound('nope', '{"from":"9990011001","text":"hi"}')->>'error'$q$, 'Not authorised');
  perform pg_temp.check_value('MIRA token cannot post WhatsApp', null,
    format($q$select public.wa_inbound(%L, '{"from":"9990011001","text":"hi"}')->>'error'$q$, v_mira), 'Not authorised');
  perform pg_temp.check_value('WhatsApp token cannot run MIRA tools', null,
    format($q$select public.mira_tool(%L, 'branches', '{"test":true}')->>'error'$q$, v_wa), 'Not authorised');

  -- ---------- Incoming via webhook (anon) ----------
  execute 'set local role anon';
  v := public.wa_inbound(v_wa, '{"type":"message","from":"+91 99900 11001","name":"Riya Test","text":"Hi, do you do keratin?","id":"wamid.T1"}');
  execute 'reset role';
  insert into results values ('webhook message accepted', (v->>'ok')::boolean, v::text);
  th := (v->>'thread_id')::uuid;
  insert into ids values ('th', th::text);
  insert into results values ('phone normalised to 10 digits', (select phone from wa_threads where id = th) = '9990011001', null);
  execute 'set local role anon';
  v := public.wa_inbound(v_wa, '{"type":"message","from":"9990011001","text":"Hi, do you do keratin?","id":"wamid.T1"}');
  execute 'reset role';
  insert into results values ('same provider id is not stored twice', (v->>'duplicate')::boolean
    and (select count(*) from wa_messages where thread_id = th) = 1, v::text);
  insert into results values ('unread counted', (select unread from wa_threads where id = th) = 1, null);

  -- Unassigned branch: owner and every desk can see it until a branch is set
  perform pg_temp.check_value('owner sees the new conversation', O, format($q$select count(*)::text from wa_threads where id = %L$q$, th), '1');
  perform pg_temp.check_value('stylist sees no conversations', A, $q$select count(*)::text from wa_threads$q$, '0');
  perform pg_temp.check_value('accountant sees no conversations', ACC, $q$select count(*)::text from wa_threads$q$, '0');
  perform pg_temp.check_value('stylist sees no messages', A, $q$select count(*)::text from wa_messages$q$, '0');
  perform pg_temp.check('stylist cannot reply', A, format($q$select public.wa_reply(%L, 'hello')$q$, th), 'front desk');

  perform pg_temp.check('owner puts it in Sector 119', O, format($q$select public.wa_update_thread(%L, 'branch', %L)$q$, th, b2));
  perform pg_temp.check_value('Sector 51 manager no longer sees it', M51, format($q$select count(*)::text from wa_threads where id = %L$q$, th), '0');
  perform pg_temp.check('Sector 51 manager cannot reply', M51, format($q$select public.wa_reply(%L, 'hello')$q$, th), 'another branch');
  perform pg_temp.check_value('Sector 119 desk sees it', D, format($q$select count(*)::text from wa_threads where id = %L$q$, th), '1');

  -- ---------- Replies in demo mode ----------
  perform pg_temp.check_value('desk reply is kept but not sent (demo)', D,
    format($q$select public.wa_reply(%L, 'Yes we do! Which branch suits you?')->>'status'$q$, th), 'simulated');
  insert into results values ('demo note explains why', (select status_note from wa_messages where thread_id = th and direction = 'out' order by created_at desc limit 1) ilike '%Demo mode%', null);
  insert into results values ('reply clears unread', (select unread from wa_threads where id = th) = 0, null);
  perform pg_temp.check('empty reply refused', D, format($q$select public.wa_reply(%L, '  ')$q$, th), 'Type a message');
  perform pg_temp.check('nobody writes messages directly', D,
    format($q$insert into wa_messages (org_id, thread_id, direction, body, status) values ('00000000-0000-0000-0000-000000000025', %L, 'out', 'x', 'sent')$q$, th), 'permission denied');
  perform pg_temp.check('nobody edits threads directly', O, format($q$update wa_threads set unread = 0 where id = %L$q$, th), 'permission denied');

  -- 24-hour window
  update wa_threads set last_in_at = now() - interval '25 hours' where id = th;
  perform pg_temp.check('free text refused after 24 hours', D, format($q$select public.wa_reply(%L, 'Still interested?')$q$, th), '24 hours');

  -- ---------- Templates ----------
  perform pg_temp.check('draft template cannot be sent', D, format($q$select public.wa_send_template(%L, 'enquiry_followup')$q$, th), 'owner-approved');
  perform pg_temp.check_value('desk does not see drafts', D, $q$select count(*)::text from wa_templates where status = 'draft'$q$, '0');
  perform pg_temp.check('manager cannot approve', M, $q$select public.set_wa_template_status((select id from wa_templates where key = 'enquiry_followup'), 'approved')$q$, 'permission');
  perform pg_temp.check('owner approves follow-up', O, $q$select public.set_wa_template_status((select id from wa_templates where key = 'enquiry_followup'), 'approved')$q$);
  perform pg_temp.check_value('approved template sends after 24 hours', D,
    format($q$select public.wa_send_template(%L, 'enquiry_followup')->>'status'$q$, th), 'simulated');
  insert into results values ('template filled with name and branch',
    (select body from wa_messages where thread_id = th and template_key = 'enquiry_followup') like 'Hi Riya, this is Studio 25 Salons, Studio 25, Gaur Grandeur%', null);
  perform pg_temp.check('promising results refused', M,
    $q$select public.save_wa_template('{"key":"bad_one","name":"Bad","category":"utility","body":"Guaranteed straight hair forever"}')$q$, 'promising');
  perform pg_temp.check('manager edit sends approved template back to draft', M,
    $q$select public.save_wa_template(jsonb_build_object('id', (select id from wa_templates where key = 'enquiry_followup'), 'name', 'Enquiry follow-up', 'category', 'utility', 'purpose', 'general', 'body', 'Hi {{name}}, thanks for writing to {{branch}}. When can we call you?'))$q$);
  insert into results values ('edited template is a draft again', (select status from wa_templates where key = 'enquiry_followup') = 'draft', null);
  perform pg_temp.check('campaign must be marketing', M,
    $q$select public.save_wa_template('{"key":"camp_x","name":"Camp","category":"utility","purpose":"campaign","body":"Hi {{name}}, something new"}')$q$, 'marketing');

  -- Marketing needs marketing consent
  perform pg_temp.check('owner approves offer template', O, $q$select public.set_wa_template_status((select id from wa_templates where key = 'seasonal_offer'), 'approved')$q$);
  perform pg_temp.check('marketing template refused without consent', D, format($q$select public.wa_send_template(%L, 'seasonal_offer')$q$, th), 'marketing consent');

  -- Missing branch details keep the placeholder and refuse
  perform pg_temp.check('owner approves review request', O, $q$select public.set_wa_template_status((select id from wa_templates where key = 'review_request'), 'approved')$q$);
  update branch_profiles set review_url = null where branch_id = b2;
  perform pg_temp.check('template refused when a detail is missing', D, format($q$select public.wa_send_template(%L, 'review_request')$q$, th), 'review');

  -- ---------- Lead from a conversation ----------
  perform pg_temp.check_value('desk turns the chat into a lead', D,
    format($q$select (public.wa_make_lead(%L, %L, 'Riya Test', 'Keratin')->>'lead_id') is not null$q$, th, b2)::text, 'true');
  v_lead := (select lead_id from wa_threads where id = th);
  insert into results values ('lead source is WhatsApp', (select source_code from leads where id = v_lead) = 'whatsapp', null);
  insert into results values ('writing first counts as WhatsApp consent',
    exists (select 1 from communication_consents where phone = '9990011001' and channel = 'whatsapp' and granted), null);
  perform pg_temp.check('second lead refused', D, format($q$select public.wa_make_lead(%L, %L)$q$, th, b2), 'already has an open lead');

  execute 'set local role anon';
  v := public.wa_inbound(v_wa, '{"from":"9990011001","text":"Saturday 4pm works","id":"wamid.T2"}');
  execute 'reset role';
  insert into results values ('reply logged on the lead', exists (select 1 from lead_activities where lead_id = v_lead and kind = 'whatsapp_in' and summary like '%Saturday 4pm%'), null);
  insert into results values ('lead counts the inbound reply', (select inbound_replies from leads where id = v_lead) >= 1, null);
  perform pg_temp.check_value('window open again: free text allowed', D,
    format($q$select public.wa_reply(%L, 'Booked you in!')->>'status'$q$, th), 'simulated');
  insert into results values ('outgoing message on the lead timeline marked demo',
    exists (select 1 from lead_activities where lead_id = v_lead and kind = 'whatsapp_out' and summary like '[Demo, not sent]%'), null);

  -- ---------- STOP ----------
  execute 'set local role anon';
  v := public.wa_inbound(v_wa, '{"from":"9990011001","text":"STOP","id":"wamid.T3"}');
  execute 'reset role';
  insert into results values ('STOP recognised', (v->>'opted_out')::boolean, v::text);
  insert into results values ('STOP withdraws WhatsApp consent',
    exists (select 1 from communication_consents where phone = '9990011001' and channel = 'whatsapp' and not granted), null);
  perform pg_temp.check('no replies after STOP', D, format($q$select public.wa_reply(%L, 'Sorry to see you go')$q$, th), 'withdrew WhatsApp consent');
  insert into results values ('Hinglish opt-out recognised', private.wa_is_stop('Band karo!') and not private.wa_is_stop('stop by tomorrow'), null);

  -- ---------- Simulated inbound (demo) ----------
  perform pg_temp.check('desk cannot simulate', D, $q$select public.wa_simulate_inbound('9990011002', 'Demo', 'hi')$q$, 'permission');
  perform pg_temp.check('bad number refused', M, $q$select public.wa_simulate_inbound('12345', 'Demo', 'hi')$q$, 'valid 10-digit');
  perform set_config('request.jwt.claim.sub', M::text, true);
  execute 'set local role authenticated';
  v := public.wa_simulate_inbound('9990011002', 'Kavya Demo', 'What are your timings?', b2);
  execute 'reset role';
  th2 := (v->>'thread_id')::uuid;
  insert into results values ('simulated message is marked demo', (select is_demo from wa_threads where id = th2) and (select bool_and(is_demo) from wa_messages where thread_id = th2), null);

  -- ---------- Spam ----------
  perform pg_temp.check('manager marks spam', M, format($q$select public.mark_spam('9990011002', 'telemarketing')$q$));
  update wa_threads set is_spam = true where id = th2;
  perform pg_temp.check('no replies to spam', M, format($q$select public.wa_reply(%L, 'hello')$q$, th2), 'spam');

  -- ---------- Live mode: queued, outbox, receipts ----------
  update comm_settings set live_communications_enabled = true, live_whatsapp_enabled = true;
  perform set_config('request.jwt.claim.sub', O::text, true);
  execute 'set local role authenticated';
  v := public.wa_simulate_inbound('9990011003', 'Neha Live', 'Hello', b2);
  execute 'reset role';
  perform pg_temp.check_value('with live switches on, reply is queued', D,
    format($q$select public.wa_reply(%L, 'Hi Neha!')->>'status'$q$, v->>'thread_id'), 'queued');
  execute 'set local role anon';
  v := public.wa_outbox(v_wa);
  execute 'reset role';
  insert into results values ('outbox lists the queued message with +91', v->'messages'->0->>'to' = '919990011003', v::text);
  insert into ids values ('msg', v->'messages'->0->>'id');
  perform pg_temp.check_value('outbox refuses MIRA token', null, format($q$select public.wa_outbox(%L)->>'error'$q$, v_mira), 'Not authorised');
  execute 'set local role anon';
  v := public.wa_mark_sent(v_wa, (select ids.v::uuid from ids where ids.k = 'msg'), 'wamid.OUT1');
  v := public.wa_inbound(v_wa, '{"type":"status","id":"wamid.OUT1","status":"delivered"}');
  v := public.wa_inbound(v_wa, '{"type":"status","id":"wamid.OUT1","status":"sent"}');
  execute 'reset role';
  insert into results values ('receipts move forward only', (select status from wa_messages where provider_msg_id = 'wamid.OUT1') = 'delivered', null);
  execute 'set local role anon';
  v := public.wa_inbound(v_wa, '{"type":"status","id":"wamid.OUT1","status":"failed","error":"Number not on WhatsApp"}');
  execute 'reset role';
  insert into results values ('failure recorded with reason', (select status || '|' || status_note from wa_messages where provider_msg_id = 'wamid.OUT1') = 'failed|Number not on WhatsApp', null);
  update comm_settings set live_communications_enabled = false, live_whatsapp_enabled = false;

  -- ---------- Appointment confirmations and reminders ----------
  perform pg_temp.check('desk cannot run the queue', D, $q$select public.wa_queue_appointment_messages()$q$, 'permission');
  perform pg_temp.check_value('nothing queued without approved templates', O,
    $q$select public.wa_queue_appointment_messages()->>'queued'$q$, '0');
  perform pg_temp.check('owner approves confirmation', O, $q$select public.set_wa_template_status((select id from wa_templates where key = 'appointment_confirmation'), 'approved')$q$);
  perform pg_temp.check('owner approves reminder', O, $q$select public.set_wa_template_status((select id from wa_templates where key = 'appointment_reminder'), 'approved')$q$);
  perform set_config('request.jwt.claim.sub', O::text, true);
  execute 'set local role authenticated';
  v := public.wa_queue_appointment_messages();
  execute 'reset role';
  n := (v->>'queued')::int;
  insert into results values ('upcoming appointments get messages', n > 0, v::text);
  insert into results values ('confirmation filled from the appointment',
    not exists (select 1 from wa_messages where purpose in ('confirmation', 'reminder') and body ~ '\{\{'), null);
  execute 'set local role authenticated';
  v := public.wa_queue_appointment_messages();
  execute 'reset role';
  insert into results values ('running the queue again sends nothing twice', (v->>'queued')::int = 0, v::text);
  insert into results values ('confirmations do not count as contact attempts', not exists (
    select 1 from leads l join wa_threads t on t.lead_id = l.id join wa_messages m on m.thread_id = t.id
     where m.purpose = 'confirmation' and l.contact_attempts > 0 and t.phone like '999001%'), null);
  perform pg_temp.check_value('Sector 51 manager queues only Sector 51', M51,
    $q$select public.wa_queue_appointment_messages()->>'queued'$q$, '0');

  -- ---------- Summary and token secrecy ----------
  perform pg_temp.check_value('summary for the desk', D, $q$select (public.wa_summary()->>'open')::int > 0$q$, 'true');
  perform pg_temp.check_value('summary empty for stylist', A, $q$select public.wa_summary()->>'open'$q$, '0');
  perform pg_temp.check('token hash still hidden', O, $q$select token_hash from agent_tokens limit 1$q$, 'permission denied');
  perform pg_temp.check('owner can read token scope', O, $q$select scope from agent_tokens limit 1$q$);
end $$;

select case when ok then 'PASS' else 'FAIL' end as result, name, detail from results order by ok, name;
select count(*) filter (where ok) as passed, count(*) filter (where not ok) as failed from results;
rollback;
