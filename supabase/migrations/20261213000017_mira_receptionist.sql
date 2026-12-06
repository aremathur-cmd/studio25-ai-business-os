-- =====================================================================
-- Sales Phase D: MIRA AI receptionist (server tools) and the call log
--   * The voice platform (ElevenLabs agent on Exotel) calls ONE function, public.mira_tool, with a secret
--     token. The token is stored only as a SHA-256 hash; the owner creates and revokes tokens in the app.
--   * MIRA acts as a dedicated "MIRA (AI receptionist)" account with the receptionist role, so every action
--     goes through the same checks as staff. Nobody can sign in as it (it has no password).
--   * Off by default: without the owner's live switch, only test calls work, and a test call's changes are
--     rolled back. Prices are quoted only when the owner turns that on after checking the price list.
--   * Bridal, premium (high-value), complaints and "speak to a person" are never handled by MIRA: it hands
--     over to the branch and creates an urgent task.
--   * call_logs: one row per call (AI or staff), with a structured summary. Recording links are kept only
--     when the caller consented.
-- =====================================================================

alter table public.comm_settings add column if not exists ai_receptionist_enabled boolean not null default false;
alter table public.comm_settings add column if not exists ai_quote_prices boolean not null default false;

-- ---------- MIRA's identity (receptionist role, every active branch, cannot sign in) ----------
insert into auth.users (id, email)
values ('00000000-0000-0000-0000-00000000a125', 'mira.agent@studio25.internal')
on conflict (id) do nothing;
insert into public.profiles (id, org_id, role, full_name)
values ('00000000-0000-0000-0000-00000000a125', '00000000-0000-0000-0000-000000000025', 'receptionist', 'MIRA (AI receptionist)')
on conflict (id) do nothing;
insert into public.user_branch_access (user_id, branch_id)
select '00000000-0000-0000-0000-00000000a125', id from public.branches
 where org_id = '00000000-0000-0000-0000-000000000025' and active and not is_demo_location
on conflict do nothing;

create table public.agent_tokens (
  id            uuid primary key default gen_random_uuid(),
  org_id        uuid not null references public.organisations(id),
  label         text not null check (length(trim(label)) between 2 and 60),
  token_hash    text not null unique,
  token_hint    text not null,                         -- last 4 characters, to recognise it
  agent_profile uuid not null references public.profiles(id),
  active        boolean not null default true,
  created_by    uuid references public.profiles(id),
  created_at    timestamptz not null default now(),
  last_used_at  timestamptz,
  revoked_at    timestamptz
);

create table public.call_logs (
  id                uuid primary key default gen_random_uuid(),
  org_id            uuid not null references public.organisations(id),
  branch_id         uuid references public.branches(id),
  direction         text not null check (direction in ('inbound', 'outbound')),
  handled_by        text not null check (handled_by in ('mira', 'staff')),
  provider          text not null default 'manual',
  provider_call_id  text,
  phone             text,                                   -- the customer's number
  started_at        timestamptz not null default now(),
  ended_at          timestamptz,
  duration_sec      int check (duration_sec is null or duration_sec >= 0),
  language          text check (language is null or language in ('en', 'hi', 'hinglish', 'other')),
  intent            text,
  outcome           text not null check (outcome in ('booked', 'info_given', 'callback', 'transferred', 'escalated', 'no_answer', 'spam', 'other')),
  escalation_reason text check (escalation_reason is null or escalation_reason in ('bridal', 'premium', 'complaint', 'human_request', 'other')),
  summary           text check (length(summary) <= 2000),
  recording_consent boolean not null default false,
  recording_url     text check (recording_url is null or (recording_consent and recording_url ~ '^https://')),
  lead_id           uuid references public.leads(id),
  appointment_id    uuid references public.appointments(id),
  staff_id          uuid references public.profiles(id),
  is_demo           boolean not null default false,
  created_at        timestamptz not null default now(),
  unique (org_id, provider, provider_call_id)
);
create index call_logs_recent on public.call_logs (org_id, started_at desc);

create table public.mira_tool_calls (
  id        bigint generated always as identity primary key,
  org_id    uuid not null references public.organisations(id),
  token_id  uuid references public.agent_tokens(id),
  tool      text not null,
  test      boolean not null,
  ok        boolean not null,
  error     text,
  args      jsonb not null default '{}'::jsonb,
  at        timestamptz not null default now()
);
create index mira_tool_calls_recent on public.mira_tool_calls (org_id, at desc);

-- =====================================================================
-- Helpers
-- =====================================================================
create or replace function private.token_hash(p text) returns text
language sql immutable as $$ select encode(sha256(convert_to(coalesce(p, ''), 'UTF8')), 'hex') $$;

-- Act as MIRA for the rest of this transaction
create or replace function private.act_as(p_profile uuid) returns void
language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', p_profile::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub', p_profile, 'role', 'authenticated')::text, true);
end $$;

-- Escalation rule: bridal and makeup, or anything at or above the high-value threshold
create or replace function private.needs_person(p_org uuid, p_service uuid) returns text
language sql stable security definer set search_path = public as $$
  select case
    when c.code = 'MAKEUP' or s.name ilike '%bridal%' then 'bridal'
    when s.base_price >= (select high_value_threshold from public.comm_settings where org_id = p_org) then 'premium'
  end
  from public.services s join public.service_categories c on c.id = s.category_id where s.id = p_service
$$;

-- An open lead for this caller, or a new one
create or replace function private.mira_lead(p_phone text, p_name text, p_branch uuid, p_category text, p_interest text, p_note text)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v_phone text := private.normalise_phone(p_phone); v_id uuid;
begin
  if v_phone is null then raise exception 'The caller''s number is not a valid mobile number'; end if;
  if p_branch is null then raise exception 'Ask the caller which branch suits them (use the branches tool), then try again'; end if;
  select id into v_id from public.leads where org_id = v_org and phone = v_phone and private.lead_open(stage) order by updated_at desc limit 1;
  if v_id is null then
    v_id := (public.create_lead(jsonb_build_object('full_name', coalesce(nullif(trim(p_name), ''), 'Caller ' || right(v_phone, 4)),
              'phone', v_phone, 'branch_id', p_branch, 'source_code', 'call_in', 'service_category', p_category,
              'service_interest', p_interest, 'note', coalesce(p_note, 'Created by MIRA from a call')))->>'id')::uuid;
  end if;
  return v_id;
end $$;

-- =====================================================================
-- The tools
-- =====================================================================
create or replace function private.mira_dispatch(p_org uuid, p_tool text, a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  s public.comm_settings; v jsonb; v_branch uuid; v_service uuid; v_date date; v_lead uuid; v_reason text; v_phone text;
  v_name text; v_task uuid; v_call public.call_logs; v_outcome text; v_branch_phone text; r jsonb;
begin
  select * into s from public.comm_settings where org_id = p_org;
  v_branch := coalesce(nullif(a->>'branch_id', '')::uuid, (select id from public.branches where org_id = p_org and code = a->>'branch_code'));
  v_phone := private.normalise_phone(a->>'phone');
  v_name := nullif(trim(a->>'name'), '');

  -- Callers on the spam block list get nothing
  if v_phone is not null and private.is_blocked(p_org, v_phone) and p_tool <> 'end_call' then
    return jsonb_build_object('blocked', true, 'say', 'Thank you for calling. Goodbye.');
  end if;

  if p_tool = 'branches' then
    return jsonb_build_object('branches', coalesce((select jsonb_agg(jsonb_build_object(
             'branch_id', b.id, 'code', b.code, 'name', b.name, 'address', p.address, 'landmark', p.landmark,
             'hours', p.hours_note, 'phone', p.phone, 'maps_url', p.maps_url) order by b.code)
           from public.branches b left join public.branch_profiles p on p.branch_id = b.id
          where b.org_id = p_org and b.active and not b.is_demo_location), '[]'::jsonb));

  elsif p_tool = 'services' then
    return jsonb_build_object(
      'prices_quoted', s.ai_quote_prices,
      'note', case when s.ai_quote_prices then 'Prices are starting prices; the final price is confirmed at the salon after a consultation.'
                   else 'Do not quote prices. Say the team will confirm the price, and offer a callback or a consultation.' end,
      'services', coalesce((select jsonb_agg(x) from (
          select jsonb_build_object('service_id', sv.id, 'name', sv.name, 'category', c.name, 'duration_min', sv.duration_min,
                   'price_from', case when s.ai_quote_prices then sv.base_price end,
                   'needs_person', private.needs_person(p_org, sv.id)) x
            from public.services sv join public.service_categories c on c.id = sv.category_id
           where sv.org_id = p_org and sv.active
             and (a->>'query' is null or sv.name ilike '%' || (a->>'query') || '%' or c.name ilike '%' || (a->>'query') || '%')
             and (a->>'category' is null or c.code = a->>'category')
           order by c.name, sv.name limit 15) q), '[]'::jsonb));

  elsif p_tool = 'offers' then
    return jsonb_build_object('note', 'Only mention these. If there is none, say there is no current offer.',
      'offers', coalesce((select jsonb_agg(jsonb_build_object('title', m.title, 'valid_to', m.valid_to, 'link', m.url,
                 'branch', coalesce((select name from public.branches where id = m.branch_id), 'All branches')) order by m.valid_to nulls last)
           from public.marketing_assets m
          where m.org_id = p_org and m.kind in ('offer', 'price_list') and private.asset_live(m)
            and (v_branch is null or m.branch_id is null or m.branch_id = v_branch)), '[]'::jsonb));

  elsif p_tool = 'availability' then
    v_service := (a->>'service_id')::uuid;
    v_date := coalesce(nullif(a->>'date', '')::date, private.ist_date(now()));
    if v_branch is null then raise exception 'Which branch? Use the branches tool first'; end if;
    v_reason := private.needs_person(p_org, v_service);
    if v_reason is not null then
      return jsonb_build_object('needs_person', v_reason, 'say', 'Our team plans these personally. I will connect you or arrange a callback.');
    end if;
    return jsonb_build_object('date', v_date, 'slots', coalesce((select jsonb_agg(jsonb_build_object('starts_at', t, 'time',
             to_char(t at time zone 'Asia/Kolkata', 'HH12:MI AM'), 'with', who) order by t)
           from (select distinct on (x.starts_at) x.starts_at t, x.employee_name who
                   from public.appointment_availability(v_branch, v_service, v_date) x order by x.starts_at, x.employee_name limit 8) q), '[]'::jsonb));

  elsif p_tool = 'book' then
    v_service := (a->>'service_id')::uuid;
    v_reason := private.needs_person(p_org, v_service);
    if v_reason is not null then
      return private.mira_dispatch(p_org, 'escalate', a || jsonb_build_object('reason', v_reason,
               'details', 'Asked to book ' || (select name from public.services where id = v_service)));
    end if;
    v_lead := private.mira_lead(a->>'phone', v_name, v_branch, (select c.code from public.services sv join public.service_categories c on c.id = sv.category_id where sv.id = v_service),
                                (select name from public.services where id = v_service), 'Booked by phone with MIRA');
    v := public.book_appointment(jsonb_build_object('branch_id', v_branch, 'service_id', v_service, 'starts_at', a->>'starts_at',
           'phone', a->>'phone', 'customer_name', coalesce(v_name, 'Caller'), 'lead_id', v_lead, 'source', 'mira',
           'notes', a->>'notes', 'client_key', nullif(a->>'client_key', '')));
    return jsonb_build_object('booked', true, 'ref', v->>'ref', 'lead_id', v_lead, 'appointment_id', v->>'id',
             'time', to_char((v->>'starts_at')::timestamptz at time zone 'Asia/Kolkata', 'Dy DD Mon, HH12:MI AM'),
             'say', 'Your booking reference is ' || (v->>'ref') || '.');

  elsif p_tool = 'callback' then
    v_lead := private.mira_lead(a->>'phone', v_name, v_branch, nullif(a->>'service_category', ''), a->>'interest', 'Callback requested on a call with MIRA');
    v := public.schedule_followup(v_lead, greatest(coalesce(nullif(a->>'when', '')::timestamptz, now()), now() + interval '5 minutes'),
                                  'callback', coalesce(a->>'reason', 'Caller asked for a callback'));
    return jsonb_build_object('callback', true, 'lead_id', v_lead, 'say', 'Our team will call you back.');

  elsif p_tool = 'escalate' then
    v_reason := coalesce(nullif(a->>'reason', ''), 'other');
    if v_reason not in ('bridal', 'premium', 'complaint', 'human_request', 'other') then v_reason := 'other'; end if;
    -- A hand-over must reach someone: with no branch named, the first branch's team takes it
    v_branch := coalesce(v_branch, (select id from public.branches where org_id = p_org and active and not is_demo_location order by code limit 1));
    if v_phone is not null then
      v_lead := private.mira_lead(a->>'phone', v_name, v_branch, case when v_reason = 'bridal' then 'MAKEUP' end, a->>'details',
                                  'Escalated by MIRA: ' || v_reason);
      insert into public.followup_tasks (org_id, lead_id, branch_id, kind, due_at, assigned_to, note)
      select p_org, v_lead, coalesce(l.branch_id, v_branch), 'call', now(), l.assigned_to,
             'URGENT — ' || case v_reason when 'complaint' then 'Complaint' when 'bridal' then 'Bridal enquiry' when 'premium' then 'Premium service'
                                          when 'human_request' then 'Wants to speak to a person' else 'Needs a person' end
             || coalesce(': ' || left(a->>'details', 300), '')
        from public.leads l where l.id = v_lead
      returning id into v_task;
      perform private.lead_log(v_lead, 'system', 'MIRA handed over: ' || v_reason || coalesce(' — ' || left(a->>'details', 300), ''));
    end if;
    select p.phone into v_branch_phone from public.branch_profiles p where p.branch_id = v_branch;
    v_branch_phone := coalesce(v_branch_phone, (select phone from public.branch_profiles where org_id = p_org and phone is not null order by branch_id limit 1));
    return jsonb_build_object('action', 'transfer', 'reason', v_reason, 'transfer_to', v_branch_phone, 'lead_id', v_lead, 'task_id', v_task,
             'say', case v_reason when 'complaint' then 'I am sorry about this. I am connecting you to the salon manager now.'
                                  else 'Let me connect you to our team, who will help you personally.' end);

  elsif p_tool = 'end_call' then
    v_outcome := coalesce(nullif(a->>'outcome', ''), 'other');
    if v_phone is not null and private.is_blocked(p_org, v_phone) then v_outcome := 'spam'; end if;
    v_lead := nullif(a->>'lead_id', '')::uuid;
    if v_lead is null and v_phone is not null and v_outcome in ('info_given', 'callback', 'booked', 'transferred', 'escalated') then
      v_lead := private.mira_lead(a->>'phone', v_name, v_branch, nullif(a->>'service_category', ''), a->>'intent', 'Call handled by MIRA');
    end if;
    insert into public.call_logs (org_id, branch_id, direction, handled_by, provider, provider_call_id, phone, started_at, ended_at, duration_sec,
                                  language, intent, outcome, escalation_reason, summary, recording_consent, recording_url, lead_id, appointment_id, is_demo)
    values (p_org, v_branch, 'inbound', 'mira', coalesce(nullif(a->>'provider', ''), 'elevenlabs'), nullif(a->>'call_id', ''),
            coalesce(v_phone, left(regexp_replace(coalesce(a->>'phone', ''), '\D', '', 'g'), 15)),
            coalesce(nullif(a->>'started_at', '')::timestamptz, now()), nullif(a->>'ended_at', '')::timestamptz,
            nullif(a->>'duration_sec', '')::int, nullif(a->>'language', ''), left(a->>'intent', 200), v_outcome,
            nullif(a->>'escalation_reason', ''), left(a->>'summary', 2000), coalesce((a->>'recording_consent')::boolean, false),
            case when coalesce((a->>'recording_consent')::boolean, false) then nullif(a->>'recording_url', '') end,
            v_lead, nullif(a->>'appointment_id', '')::uuid, coalesce((a->>'demo')::boolean, false))
    on conflict (org_id, provider, provider_call_id) do nothing
    returning * into v_call;
    if v_call.id is null then
      return jsonb_build_object('logged', true, 'replay', true);
    end if;
    if v_lead is not null then
      update public.leads set inbound_replies = inbound_replies + 1, last_contact_at = now(), updated_at = now(),
             stage = case when stage in ('new', 'contact_attempted', 'unreachable') then 'contacted' else stage end
       where id = v_lead;
      perform private.lead_log(v_lead, 'call_in', 'Call with MIRA: ' || coalesce(left(a->>'summary', 400), v_outcome),
              jsonb_build_object('call_log_id', v_call.id, 'outcome', v_outcome, 'by', 'mira'));
      perform private.rescore(v_lead);
    end if;
    return jsonb_build_object('logged', true, 'call_log_id', v_call.id, 'lead_id', v_lead);
  end if;

  raise exception 'Unknown tool %', p_tool;
end $$;

-- Runs a tool; a test run's changes are rolled back and only the answer is kept
create or replace function private.mira_run(p_org uuid, p_token uuid, p_tool text, p_args jsonb, p_test boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v jsonb; v_err text;
begin
  begin
    v := private.mira_dispatch(p_org, p_tool, coalesce(p_args, '{}'::jsonb) - 'test');
    if p_test then raise exception using errcode = 'MT001', message = v::text; end if;
  exception
    when sqlstate 'MT001' then v := sqlerrm::jsonb || jsonb_build_object('test', true, 'note', 'Test only: nothing was saved');
    when others then v_err := sqlerrm;
  end;
  insert into public.mira_tool_calls (org_id, token_id, tool, test, ok, error, args)
  values (p_org, p_token, left(p_tool, 40), p_test, v_err is null, v_err, coalesce(p_args, '{}'::jsonb) - 'phone' ||
          case when p_args ? 'phone' then jsonb_build_object('phone', '…' || right(p_args->>'phone', 4)) else '{}'::jsonb end);
  if v_err is not null then return jsonb_build_object('ok', false, 'error', v_err); end if;
  return jsonb_build_object('ok', true) || v;
end $$;

-- The voice platform's entry point. Callable without signing in; the token is the credential.
create or replace function public.mira_tool(p_token text, p_tool text, p_args jsonb default '{}'::jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare t public.agent_tokens; s public.comm_settings; v_test boolean := coalesce((p_args->>'test')::boolean, false); v jsonb;
  v_sub text := current_setting('request.jwt.claim.sub', true); v_claims text := current_setting('request.jwt.claims', true);
begin
  select * into t from public.agent_tokens where token_hash = private.token_hash(p_token) and active;
  if not found then
    perform pg_sleep(0.3);
    return jsonb_build_object('ok', false, 'error', 'Not authorised');
  end if;
  update public.agent_tokens set last_used_at = now() where id = t.id;
  select * into s from public.comm_settings where org_id = t.org_id;
  if not v_test and not (s.live_communications_enabled and s.ai_receptionist_enabled) then
    return jsonb_build_object('ok', false, 'error', 'MIRA is switched off. Only test calls (test: true) are allowed.');
  end if;
  perform private.act_as(t.agent_profile);
  v := private.mira_run(t.org_id, t.id, p_tool, p_args, v_test);
  -- Stop acting as MIRA once the tool has run
  perform set_config('request.jwt.claim.sub', coalesce(v_sub, ''), true);
  perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
  return v;
end $$;

-- Owner or manager tries a tool from the app: always a test, always rolled back
create or replace function public.mira_test(p_tool text, p_args jsonb default '{}'::jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v jsonb;
  v_sub text := current_setting('request.jwt.claim.sub', true); v_claims text := current_setting('request.jwt.claims', true);
begin
  perform private.require_role('owner', 'manager');
  perform private.act_as('00000000-0000-0000-0000-00000000a125');
  v := private.mira_run(v_org, null, p_tool, p_args, true);
  -- Back to the person who ran the test
  perform set_config('request.jwt.claim.sub', coalesce(v_sub, ''), true);
  perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
  return v;
end $$;

-- =====================================================================
-- Owner controls
-- =====================================================================
-- Returns the token once; only its hash is stored
create or replace function public.create_agent_token(p_label text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v_token text; v_id uuid;
begin
  perform private.require_role('owner');
  v_token := 'mira_' || replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
  insert into public.agent_tokens (org_id, label, token_hash, token_hint, agent_profile, created_by)
  values (v_org, trim(p_label), private.token_hash(v_token), right(v_token, 4), '00000000-0000-0000-0000-00000000a125', auth.uid())
  returning id into v_id;
  perform private.audit(v_org, 'agent_token.create', 'agent_token', v_id, jsonb_build_object('label', p_label));
  return jsonb_build_object('id', v_id, 'token', v_token);
end $$;

create or replace function public.revoke_agent_token(p_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id();
begin
  perform private.require_role('owner');
  update public.agent_tokens set active = false, revoked_at = now() where id = p_id and org_id = v_org and active;
  if not found then raise exception 'Token not found or already revoked'; end if;
  perform private.audit(v_org, 'agent_token.revoke', 'agent_token', p_id, '{}'::jsonb);
  return jsonb_build_object('id', p_id, 'revoked', true);
end $$;

-- Owner switches MIRA on or off, and whether it may quote prices
create or replace function public.set_mira(p_enabled boolean, p_quote_prices boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); s public.comm_settings;
begin
  perform private.require_role('owner');
  select * into s from public.comm_settings where org_id = v_org;
  if p_enabled and not s.live_communications_enabled then
    raise exception 'Turn on live communications first (Communication Settings)';
  end if;
  if p_enabled and not exists (select 1 from public.agent_tokens where org_id = v_org and active) then
    raise exception 'Create a connection token for the voice platform first';
  end if;
  update public.comm_settings set ai_receptionist_enabled = p_enabled, ai_quote_prices = p_quote_prices, updated_by = auth.uid(), updated_at = now()
   where org_id = v_org;
  perform private.audit(v_org, 'mira.settings', 'comm_settings', null, jsonb_build_object('enabled', p_enabled, 'quote_prices', p_quote_prices));
  return jsonb_build_object('enabled', p_enabled, 'quote_prices', p_quote_prices);
end $$;

-- Staff record a call they handled themselves
create or replace function public.log_call(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := private.current_org_id(); v_lead uuid := nullif(p->>'lead_id', '')::uuid; l public.leads;
  v_dir text := coalesce(nullif(p->>'direction', ''), 'inbound'); v_id uuid; v_reached boolean;
begin
  perform private.crm_role_ok();
  if v_dir not in ('inbound', 'outbound') then raise exception 'Choose incoming or outgoing'; end if;
  if coalesce(trim(p->>'summary'), '') = '' then raise exception 'Write a short summary'; end if;
  if v_lead is not null then l := private.require_lead(v_lead); end if;
  insert into public.call_logs (org_id, branch_id, direction, handled_by, phone, duration_sec, outcome, summary, lead_id, staff_id)
  values (v_org, coalesce(l.branch_id, nullif(p->>'branch_id', '')::uuid), v_dir, 'staff',
          coalesce(l.phone, private.normalise_phone(p->>'phone')), nullif(p->>'duration_min', '')::int * 60,
          coalesce(nullif(p->>'outcome', ''), 'other'), left(trim(p->>'summary'), 2000), v_lead, auth.uid())
  returning id into v_id;
  if v_lead is not null then
    v_reached := coalesce(p->>'outcome', '') <> 'no_answer';
    perform public.log_lead_activity(v_lead, case v_dir when 'inbound' then 'call_in' else 'call_out' end, trim(p->>'summary'), v_reached, null);
  end if;
  return jsonb_build_object('id', v_id);
end $$;

-- =====================================================================
-- Access
-- =====================================================================
alter table public.agent_tokens enable row level security;
alter table public.call_logs enable row level security;
alter table public.mira_tool_calls enable row level security;

create policy agent_tokens_owner on public.agent_tokens for select to authenticated
  using (org_id = (select private.current_org_id()) and (select private.current_app_role()) = 'owner');
create policy call_logs_read on public.call_logs for select to authenticated
  using (org_id = (select private.current_org_id())
         and (select private.current_app_role()) in ('owner', 'manager', 'receptionist')
         and (branch_id is null or private.has_branch_access(branch_id)));
create policy mira_tool_calls_read on public.mira_tool_calls for select to authenticated
  using (org_id = (select private.current_org_id()) and (select private.current_app_role()) in ('owner', 'manager'));

revoke all on public.agent_tokens, public.call_logs, public.mira_tool_calls from anon;
revoke insert, update, delete on public.agent_tokens, public.call_logs, public.mira_tool_calls from authenticated;
grant select on public.call_logs, public.mira_tool_calls to authenticated;
-- The token hash never leaves the database: every column but token_hash
revoke all on public.agent_tokens from authenticated;
grant select (id, org_id, label, token_hint, agent_profile, active, created_by, created_at, last_used_at, revoked_at)
  on public.agent_tokens to authenticated;

revoke all on function private.token_hash(text), private.act_as(uuid), private.needs_person(uuid, uuid),
  private.mira_lead(text, text, uuid, text, text, text), private.mira_dispatch(uuid, text, jsonb),
  private.mira_run(uuid, uuid, text, jsonb, boolean) from public, anon, authenticated;
revoke all on function public.mira_tool(text, text, jsonb) from public;
grant execute on function public.mira_tool(text, text, jsonb) to anon, authenticated;
revoke execute on function public.mira_test(text, jsonb), public.create_agent_token(text), public.revoke_agent_token(uuid),
  public.set_mira(boolean, boolean), public.log_call(jsonb) from public, anon;
grant execute on function public.mira_test(text, jsonb), public.create_agent_token(text), public.revoke_agent_token(uuid),
  public.set_mira(boolean, boolean), public.log_call(jsonb) to authenticated;
