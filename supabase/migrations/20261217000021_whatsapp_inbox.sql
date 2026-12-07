-- =====================================================================
-- Sales Phase E: WhatsApp inbox
--   * One conversation (thread) per customer number. Incoming messages arrive through ONE entry point,
--     public.wa_inbound, called by n8n (which translates AiSensy / Meta Cloud payloads) with a token whose
--     scope is 'whatsapp'. Delivery receipts use the same entry point.
--   * Staff reply from the inbox. Every outgoing message passes the same server gate as calls
--     (do-not-contact, spam, consent, live switches). In demo mode nothing is sent: the message is kept
--     with status 'simulated' and the reason. With the owner's live switches on it becomes 'queued' and
--     n8n sends it (Phase G).
--   * WhatsApp's 24-hour rule: free text only within 24 hours of the customer's last message; otherwise
--     an owner-approved template. Marketing templates also need marketing consent.
--   * "STOP" (and Hindi/Hinglish equivalents) withdraws WhatsApp and marketing consent at once.
--   * Appointment confirmations and next-day reminders are queued from the appointments table, each once.
-- =====================================================================

-- Tokens now have a scope: 'mira' (voice tools) or 'whatsapp' (incoming messages)
alter table public.agent_tokens add column if not exists scope text not null default 'mira'
  check (scope in ('mira', 'whatsapp'));

-- ---------- Templates ----------
create table public.wa_templates (
  id              uuid primary key default gen_random_uuid(),
  org_id          uuid not null references public.organisations(id),
  key             text not null check (key ~ '^[a-z][a-z0-9_]{2,40}$'),
  name            text not null check (length(trim(name)) between 3 and 80),
  category        text not null check (category in ('utility', 'marketing')),
  purpose         text not null default 'general' check (purpose in ('general', 'confirmation', 'reminder', 'no_show', 'review', 'info', 'campaign')),
  body            text not null check (length(body) between 10 and 1000),
  provider_name   text,                     -- the template's approved name at the provider (needed to go live)
  status          text not null default 'draft' check (status in ('draft', 'approved', 'retired')),
  approved_by     uuid references public.profiles(id),
  approved_at     timestamptz,
  updated_by      uuid references public.profiles(id),
  updated_at      timestamptz not null default now(),
  created_at      timestamptz not null default now(),
  unique (org_id, key)
);

-- ---------- Conversations ----------
create table public.wa_threads (
  id               uuid primary key default gen_random_uuid(),
  org_id           uuid not null references public.organisations(id),
  phone            text not null check (phone ~ '^[0-9]{10,13}$'),
  name             text,
  branch_id        uuid references public.branches(id),
  lead_id          uuid references public.leads(id) on delete set null,
  customer_id      uuid references public.customers(id),
  status           text not null default 'open' check (status in ('open', 'closed')),
  assigned_to      uuid references public.profiles(id),
  last_in_at       timestamptz,                -- the customer's last message (24-hour window)
  last_message_at  timestamptz not null default now(),
  last_preview     text,
  unread           int not null default 0 check (unread >= 0),
  is_spam          boolean not null default false,
  is_demo          boolean not null default false,
  created_at       timestamptz not null default now(),
  unique (org_id, phone)
);
create index wa_threads_recent on public.wa_threads (org_id, status, last_message_at desc);
create index wa_threads_branch on public.wa_threads (branch_id);

create table public.wa_messages (
  id               uuid primary key default gen_random_uuid(),
  org_id           uuid not null references public.organisations(id),
  thread_id        uuid not null references public.wa_threads(id) on delete cascade,
  direction        text not null check (direction in ('in', 'out')),
  body             text not null check (length(body) between 1 and 4096),
  template_key     text,
  purpose          text not null default 'chat' check (purpose in ('chat', 'reply', 'confirmation', 'reminder', 'no_show', 'review', 'info', 'campaign', 'opt_out')),
  status           text not null check (status in ('received', 'simulated', 'queued', 'sent', 'delivered', 'read', 'failed')),
  status_note      text,                       -- why it was not sent, or the provider's error
  provider_msg_id  text,
  appointment_id   uuid references public.appointments(id) on delete set null,
  sent_by          uuid references public.profiles(id),
  is_demo          boolean not null default false,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now()
);
create index wa_messages_thread on public.wa_messages (thread_id, created_at);
create unique index wa_messages_provider_id on public.wa_messages (org_id, provider_msg_id) where provider_msg_id is not null;
-- Each appointment gets one confirmation and one reminder, however often the queue runs
create unique index wa_messages_appt_once on public.wa_messages (appointment_id, purpose)
  where appointment_id is not null and purpose in ('confirmation', 'reminder', 'no_show');
create index wa_messages_outbox on public.wa_messages (org_id, created_at) where status = 'queued';

-- =====================================================================
-- Helpers
-- =====================================================================
create or replace function private.require_thread(p_thread uuid) returns public.wa_threads
language plpgsql stable security definer set search_path = public as $$
declare t public.wa_threads;
begin
  if private.current_app_role() not in ('owner', 'manager', 'receptionist') then
    raise exception 'Only the owner, managers and the front desk use the WhatsApp inbox' using errcode = '42501';
  end if;
  select * into t from public.wa_threads where id = p_thread and org_id = private.current_org_id();
  if not found then raise exception 'Conversation not found'; end if;
  if private.current_app_role() <> 'owner' and t.branch_id is not null and not private.has_branch_access(t.branch_id) then
    raise exception 'This conversation belongs to another branch' using errcode = '42501';
  end if;
  return t;
end $$;

-- Hard stops: the message must not be written at all. Returns the reason or null.
create or replace function private.wa_hard_block(p_org uuid, p_phone text, p_marketing boolean) returns text
language sql stable security definer set search_path = public as $$
  select case
    when private.is_blocked(p_org, p_phone) then 'This number is blocked as spam'
    when exists (select 1 from public.contact_suppression where org_id = p_org and phone = p_phone) then 'This person asked not to be contacted'
    when exists (select 1 from public.communication_consents where org_id = p_org and phone = p_phone and channel = 'whatsapp' and not granted)
      then 'This person withdrew WhatsApp consent'
    when p_marketing and not exists (select 1 from public.communication_consents where org_id = p_org and phone = p_phone and channel = 'marketing' and granted)
      then 'No marketing consent: promotional templates need the customer''s opt-in'
  end
$$;

-- Fill {{placeholders}}; anything unknown stays visible so staff notice it
create or replace function private.wa_render(p_body text, p_vars jsonb) returns text
language plpgsql immutable as $$
declare k text; v text; r text := p_body;
begin
  for k, v in select key, value from jsonb_each_text(coalesce(p_vars, '{}'::jsonb)) loop
    r := replace(r, '{{' || k || '}}', coalesce(v, ''));
  end loop;
  return r;
end $$;

-- Variables for a thread (and optionally an appointment)
create or replace function private.wa_vars(t public.wa_threads, p_appt uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare a public.appointments; v jsonb; v_branch uuid := t.branch_id; bp public.branch_profiles; b public.branches;
begin
  v := jsonb_build_object('name', coalesce(split_part(nullif(trim(t.name), ''), ' ', 1), 'there'));
  if p_appt is not null then
    select * into a from public.appointments where id = p_appt and org_id = t.org_id;
    if found then
      v_branch := a.branch_id;
      v := v || jsonb_build_object('name', split_part(a.customer_name, ' ', 1), 'ref', a.ref,
        'date', to_char(a.starts_at at time zone 'Asia/Kolkata', 'Dy DD Mon'),
        'time', to_char(a.starts_at at time zone 'Asia/Kolkata', 'HH12:MI AM'),
        'service', (select name from public.services where id = a.service_id));
    end if;
  end if;
  if v_branch is not null then
    select * into b from public.branches where id = v_branch;
    select * into bp from public.branch_profiles where branch_id = v_branch;
    -- Missing details are left out, so the {{placeholder}} stays and the send is refused
    v := v || jsonb_strip_nulls(jsonb_build_object('branch', 'Studio 25, ' || b.name, 'address', nullif(trim(bp.address), ''),
      'map', bp.maps_url, 'review', bp.review_url, 'branch_phone', bp.phone));
  end if;
  return v;
end $$;

-- The thread for a number: found or created, linked to the open lead or known customer
create or replace function private.wa_thread_for(p_org uuid, p_phone text, p_name text, p_branch uuid, p_demo boolean)
returns public.wa_threads
language plpgsql security definer set search_path = public as $$
declare t public.wa_threads; l public.leads; v_cust uuid;
begin
  select * into t from public.wa_threads where org_id = p_org and phone = p_phone;
  if found then return t; end if;
  select * into l from public.leads where org_id = p_org and phone = p_phone and private.lead_open(stage) order by updated_at desc limit 1;
  select id into v_cust from public.customers where org_id = p_org and phone = p_phone limit 1;
  insert into public.wa_threads (org_id, phone, name, branch_id, lead_id, customer_id, assigned_to, is_spam, is_demo)
  values (p_org, p_phone, coalesce(nullif(trim(p_name), ''), l.full_name), coalesce(p_branch, l.branch_id), l.id, coalesce(v_cust, l.customer_id),
          l.assigned_to, private.is_blocked(p_org, p_phone), coalesce(p_demo, false))
  returning * into t;
  return t;
end $$;

-- Opt-out words in English, Hindi and Hinglish
create or replace function private.wa_is_stop(p_text text) returns boolean
language sql immutable as $$
  select lower(regexp_replace(trim(coalesce(p_text, '')), '[[:punct:]]', '', 'g')) in
    ('stop', 'unsubscribe', 'stop messages', 'stop all', 'opt out', 'optout', 'band karo', 'bandh karo', 'mat bhejo',
     'message mat bhejo', 'messages band karo', 'बंद करो', 'मत भेजो')
$$;

-- Records an incoming message (from the webhook or a demo simulation)
create or replace function private.wa_ingest(p_org uuid, p jsonb, p_demo boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_phone text := private.phone_key(p->>'from');
  v_body text := left(coalesce(nullif(trim(p->>'text'), ''), '[' || coalesce(nullif(p->>'media', ''), 'attachment') || ']'), 4096);
  t public.wa_threads; v_id uuid; v_stop boolean;
begin
  if v_phone is null or v_phone !~ '^[0-9]{10,13}$' then raise exception 'Missing or invalid sender number'; end if;
  if nullif(p->>'id', '') is not null and exists (select 1 from public.wa_messages where org_id = p_org and provider_msg_id = p->>'id') then
    return jsonb_build_object('duplicate', true);
  end if;
  t := private.wa_thread_for(p_org, v_phone, p->>'name', nullif(p->>'branch_id', '')::uuid, p_demo);
  v_stop := private.wa_is_stop(p->>'text');
  insert into public.wa_messages (org_id, thread_id, direction, body, purpose, status, provider_msg_id, is_demo)
  values (p_org, t.id, 'in', v_body, case when v_stop then 'opt_out' else 'chat' end, 'received', nullif(p->>'id', ''), coalesce(p_demo, false))
  returning id into v_id;
  update public.wa_threads set last_in_at = now(), last_message_at = now(), last_preview = left(v_body, 120),
         unread = unread + 1, status = 'open', name = coalesce(name, nullif(trim(p->>'name'), '')) where id = t.id;
  if v_stop then
    insert into public.communication_consents (org_id, phone, channel, granted, source)
    select p_org, v_phone, c, false, 'whatsapp STOP' from unnest(array['whatsapp', 'marketing']) c
     where v_phone ~ '^[6-9][0-9]{9}$'
    on conflict (org_id, phone, channel) do update set granted = false, source = 'whatsapp STOP', recorded_at = now();
  end if;
  -- The lead's timeline shows the message and counts the reply
  if t.lead_id is not null then
    update public.leads set inbound_replies = inbound_replies + 1, last_contact_at = now(), updated_at = now(),
           stage = case when stage in ('new', 'contact_attempted', 'unreachable', 'followup_pending') then 'contacted' else stage end
     where id = t.lead_id and private.lead_open(stage);
    insert into public.lead_activities (org_id, lead_id, kind, summary, details)
    values (p_org, t.lead_id, case when v_stop then 'consent' else 'whatsapp_in' end,
            case when v_stop then 'Replied STOP on WhatsApp: WhatsApp and marketing consent withdrawn' else 'WhatsApp: ' || left(v_body, 300) end,
            jsonb_build_object('message_id', v_id));
    perform private.rescore(t.lead_id);
  end if;
  return jsonb_build_object('thread_id', t.id, 'message_id', v_id, 'opted_out', v_stop);
end $$;

-- Writes an outgoing message after the checks. Demo mode keeps it as 'simulated'; live queues it for n8n.
create or replace function private.wa_out(t public.wa_threads, p_body text, p_template text, p_purpose text, p_marketing boolean,
                                          p_appt uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_hard text; v_soft text; v_id uuid; v_status text;
begin
  if t.is_spam then raise exception 'This number is blocked as spam'; end if;
  v_hard := private.wa_hard_block(t.org_id, t.phone, p_marketing);
  if v_hard is not null then raise exception '%', v_hard; end if;
  if t.phone !~ '^[6-9][0-9]{9}$' then raise exception 'Only Indian mobile numbers can be messaged'; end if;
  v_soft := private.comm_block_reason(t.org_id, t.phone, 'whatsapp', p_marketing);
  v_status := case when v_soft is null then 'queued' else 'simulated' end;
  insert into public.wa_messages (org_id, thread_id, direction, body, template_key, purpose, status, status_note, appointment_id, sent_by, is_demo)
  values (t.org_id, t.id, 'out', left(p_body, 4096), p_template, p_purpose, v_status,
          case when v_soft is not null then 'Not sent — ' || v_soft end, p_appt, auth.uid(), v_status = 'simulated')
  returning id into v_id;
  update public.wa_threads set last_message_at = now(), last_preview = left('You: ' || p_body, 120), unread = 0,
         assigned_to = coalesce(assigned_to, auth.uid()) where id = t.id;
  if t.lead_id is not null then
    -- Booking confirmations and reminders are service messages, not attempts to reach the lead
    if p_purpose not in ('confirmation', 'reminder') then
      update public.leads set contact_attempts = contact_attempts + 1, updated_at = now(),
             stage = case when stage = 'new' then 'contact_attempted' else stage end
       where id = t.lead_id and private.lead_open(stage);
    end if;
    insert into public.lead_activities (org_id, lead_id, kind, summary, details, actor)
    values (t.org_id, t.lead_id, 'whatsapp_out',
            case when v_status = 'simulated' then '[Demo, not sent] ' else '' end || 'WhatsApp: ' || left(p_body, 300),
            jsonb_build_object('message_id', v_id, 'template', p_template, 'status', v_status), auth.uid());
    perform private.rescore(t.lead_id);
  end if;
  return jsonb_build_object('id', v_id, 'status', v_status, 'note', v_soft);
end $$;

-- =====================================================================
-- Entry point for n8n (no sign-in; the token with scope 'whatsapp' is the credential)
-- p: {type: 'message', from, name?, text?, media?, id?}  or  {type: 'status', id, status: sent|delivered|read|failed, error?}
-- =====================================================================
create or replace function public.wa_inbound(p_token text, p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare tk public.agent_tokens; v jsonb; v_new text := p->>'status'; n int;
begin
  select * into tk from public.agent_tokens where token_hash = private.token_hash(p_token) and active and scope = 'whatsapp';
  if not found then
    perform pg_sleep(0.3);
    return jsonb_build_object('ok', false, 'error', 'Not authorised');
  end if;
  update public.agent_tokens set last_used_at = now() where id = tk.id;
  begin
    if coalesce(p->>'type', 'message') = 'status' then
      if v_new not in ('sent', 'delivered', 'read', 'failed') then raise exception 'Unknown status'; end if;
      -- Receipts only move forward (sent → delivered → read); a failure is always recorded
      update public.wa_messages set status = v_new, updated_at = now(),
             status_note = case when v_new = 'failed' then left(coalesce(p->>'error', 'Delivery failed'), 300) else status_note end
       where org_id = tk.org_id and provider_msg_id = p->>'id' and direction = 'out'
         and (v_new = 'failed' or array_position(array['queued', 'sent', 'delivered', 'read'], status)
                                  < array_position(array['queued', 'sent', 'delivered', 'read'], v_new));
      get diagnostics n = row_count;
      v := jsonb_build_object('updated', n);
    else
      v := private.wa_ingest(tk.org_id, p, false);
    end if;
  exception when others then
    return jsonb_build_object('ok', false, 'error', sqlerrm);
  end;
  return jsonb_build_object('ok', true) || v;
end $$;

-- n8n marks a queued message as handed to the provider (live mode only)
create or replace function public.wa_outbox(p_token text, p_limit int default 20) returns jsonb
language plpgsql security definer set search_path = public as $$
declare tk public.agent_tokens;
begin
  select * into tk from public.agent_tokens where token_hash = private.token_hash(p_token) and active and scope = 'whatsapp';
  if not found then perform pg_sleep(0.3); return jsonb_build_object('ok', false, 'error', 'Not authorised'); end if;
  return jsonb_build_object('ok', true, 'messages', coalesce((
    select jsonb_agg(jsonb_build_object('id', m.id, 'to', '91' || t.phone, 'body', m.body, 'template', m.template_key,
             'provider_template', wt.provider_name) order by m.created_at)
      from (select * from public.wa_messages where org_id = tk.org_id and status = 'queued' order by created_at limit least(greatest(p_limit, 1), 100)) m
      join public.wa_threads t on t.id = m.thread_id
      left join public.wa_templates wt on wt.org_id = m.org_id and wt.key = m.template_key), '[]'::jsonb));
end $$;

create or replace function public.wa_mark_sent(p_token text, p_message uuid, p_provider_id text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare tk public.agent_tokens; n int;
begin
  select * into tk from public.agent_tokens where token_hash = private.token_hash(p_token) and active and scope = 'whatsapp';
  if not found then perform pg_sleep(0.3); return jsonb_build_object('ok', false, 'error', 'Not authorised'); end if;
  update public.wa_messages set status = 'sent', provider_msg_id = nullif(p_provider_id, ''), updated_at = now()
   where id = p_message and org_id = tk.org_id and status = 'queued';
  get diagnostics n = row_count;
  return jsonb_build_object('ok', n = 1);
end $$;

-- =====================================================================
-- Staff actions
-- =====================================================================
-- Free-text reply: only within 24 hours of the customer's last message
create or replace function public.wa_reply(p_thread uuid, p_body text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare t public.wa_threads := private.require_thread(p_thread);
begin
  if coalesce(trim(p_body), '') = '' then raise exception 'Type a message'; end if;
  if t.last_in_at is null or t.last_in_at < now() - interval '24 hours' then
    raise exception 'More than 24 hours since the customer''s last message: WhatsApp only allows an approved template now';
  end if;
  return private.wa_out(t, trim(p_body), null, 'reply', false, null);
end $$;

-- Approved template, optionally filled from an appointment
create or replace function public.wa_send_template(p_thread uuid, p_template text, p_appointment uuid default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare t public.wa_threads := private.require_thread(p_thread); w public.wa_templates; v_body text;
begin
  select * into w from public.wa_templates where org_id = t.org_id and key = p_template;
  if not found then raise exception 'Template not found'; end if;
  if w.status <> 'approved' then raise exception 'Only owner-approved templates can be sent'; end if;
  if p_appointment is not null and not exists (select 1 from public.appointments where id = p_appointment and org_id = t.org_id and phone = t.phone) then
    raise exception 'That appointment is not for this customer';
  end if;
  v_body := private.wa_render(w.body, private.wa_vars(t, p_appointment));
  if v_body ~ '\{\{[a-z_]+\}\}' then
    raise exception 'This template needs details the conversation does not have yet (%). Pick an appointment or fill the branch details first',
      (select string_agg(distinct m[1], ', ') from regexp_matches(v_body, '\{\{([a-z_]+)\}\}', 'g') m);
  end if;
  return private.wa_out(t, v_body, w.key, case w.purpose when 'general' then 'chat' when 'campaign' then 'campaign' else w.purpose end,
                        w.category = 'marketing', p_appointment);
end $$;

create or replace function public.wa_update_thread(p_thread uuid, p_action text, p_value uuid default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare t public.wa_threads := private.require_thread(p_thread);
begin
  if p_action = 'read' then update public.wa_threads set unread = 0 where id = t.id;
  elsif p_action = 'close' then update public.wa_threads set status = 'closed', unread = 0 where id = t.id;
  elsif p_action = 'reopen' then update public.wa_threads set status = 'open' where id = t.id;
  elsif p_action = 'assign' then
    if p_value is not null and not exists (select 1 from public.profiles where id = p_value and org_id = t.org_id
                                            and role in ('owner', 'manager', 'receptionist')) then
      raise exception 'Assign to the owner, a manager or the front desk';
    end if;
    update public.wa_threads set assigned_to = p_value where id = t.id;
  elsif p_action = 'branch' then
    if p_value is null then raise exception 'Choose a branch'; end if;
    perform private.require_branch(p_value);
    update public.wa_threads set branch_id = p_value where id = t.id;
  else raise exception 'Unknown action';
  end if;
  return jsonb_build_object('id', t.id, 'action', p_action);
end $$;

-- Turns a conversation into a lead (or links the open one for this number)
create or replace function public.wa_make_lead(p_thread uuid, p_branch uuid, p_name text default null, p_interest text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare t public.wa_threads := private.require_thread(p_thread); v_lead uuid;
begin
  if t.is_spam then raise exception 'This number is blocked as spam'; end if;
  if t.phone !~ '^[6-9][0-9]{9}$' then raise exception 'Only Indian mobile numbers can become leads'; end if;
  if t.lead_id is not null and exists (select 1 from public.leads where id = t.lead_id and private.lead_open(stage)) then
    raise exception 'This conversation already has an open lead';
  end if;
  select id into v_lead from public.leads where org_id = t.org_id and phone = t.phone and private.lead_open(stage) order by updated_at desc limit 1;
  if v_lead is null then
    v_lead := (public.create_lead(jsonb_build_object('full_name', coalesce(nullif(trim(p_name), ''), t.name, 'WhatsApp ' || right(t.phone, 4)),
               'phone', t.phone, 'whatsapp', t.phone, 'branch_id', p_branch, 'source_code', 'whatsapp',
               'service_interest', nullif(trim(p_interest), ''), 'note', 'From a WhatsApp conversation'))->>'id')::uuid;
  end if;
  update public.wa_threads set lead_id = v_lead, branch_id = coalesce(branch_id, p_branch),
         name = coalesce(nullif(trim(p_name), ''), name) where id = t.id;
  -- Customers who write in have given WhatsApp consent for replies
  insert into public.communication_consents (org_id, phone, channel, granted, source, recorded_by)
  values (t.org_id, t.phone, 'whatsapp', true, 'customer messaged first', auth.uid()) on conflict do nothing;
  return jsonb_build_object('lead_id', v_lead);
end $$;

-- Owner or manager: a test message as if a customer had written (demo data, clearly marked)
create or replace function public.wa_simulate_inbound(p_phone text, p_name text, p_text text, p_branch uuid default null) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform private.require_role('owner', 'manager');
  if p_branch is not null then perform private.require_branch(p_branch); end if;
  if coalesce(trim(p_text), '') = '' then raise exception 'Type the customer''s message'; end if;
  if private.normalise_phone(p_phone) is null then raise exception 'Enter a valid 10-digit Indian mobile number'; end if;
  return private.wa_ingest(private.current_org_id(),
    jsonb_build_object('from', p_phone, 'name', p_name, 'text', p_text, 'branch_id', p_branch), true);
end $$;

-- Confirmations for new bookings and reminders for tomorrow's, each once. Owner/manager (or n8n via the server).
create or replace function public.wa_queue_appointment_messages() returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := private.current_org_id(); a record; t public.wa_threads; w public.wa_templates; v jsonb;
  v_done int := 0; v_skipped jsonb := '[]'::jsonb; v_purpose text; v_body text;
  v_tomorrow date := private.ist_date(now()) + 1;
begin
  perform private.require_role('owner', 'manager');
  for a in
    select x.*, p.purpose from public.appointments x
    cross join lateral (values
      (case when x.status in ('booked', 'confirmed') and x.starts_at > now() then 'confirmation' end),
      (case when x.status in ('booked', 'confirmed') and private.ist_date(x.starts_at) = v_tomorrow then 'reminder' end),
      (case when x.status = 'no_show' and x.starts_at > now() - interval '3 days' then 'no_show' end)) p(purpose)
    where x.org_id = v_org and p.purpose is not null
      and (private.current_app_role() = 'owner' or private.has_branch_access(x.branch_id))
      and not exists (select 1 from public.wa_messages m where m.appointment_id = x.id and m.purpose = p.purpose)
      -- a reminder makes a separate confirmation for tomorrow's booking unnecessary
      and not (p.purpose = 'confirmation' and private.ist_date(x.starts_at) <= v_tomorrow
               and exists (select 1 from public.wa_templates where org_id = v_org and purpose = 'reminder' and status = 'approved'))
    order by x.starts_at
  loop
    select * into w from public.wa_templates where org_id = v_org and purpose = a.purpose and status = 'approved' order by updated_at desc limit 1;
    if not found then
      v_skipped := v_skipped || jsonb_build_object('ref', a.ref, 'reason', 'No approved ' || a.purpose || ' template');
      continue;
    end if;
    t := private.wa_thread_for(v_org, a.phone, a.customer_name, a.branch_id, false);
    if t.lead_id is null and a.lead_id is not null then update public.wa_threads set lead_id = a.lead_id where id = t.id; t.lead_id := a.lead_id; end if;
    v_body := private.wa_render(w.body, private.wa_vars(t, a.id));
    if v_body ~ '\{\{[a-z_]+\}\}' then
      v_skipped := v_skipped || jsonb_build_object('ref', a.ref, 'reason', 'Branch details missing for this template');
      continue;
    end if;
    begin
      v := private.wa_out(t, v_body, w.key, a.purpose, false, a.id);
      v_done := v_done + 1;
    exception when others then
      v_skipped := v_skipped || jsonb_build_object('ref', a.ref, 'reason', sqlerrm);
    end;
  end loop;
  return jsonb_build_object('queued', v_done, 'skipped', v_skipped);
end $$;

-- Templates: managers draft, the owner approves; any edit sends an approved template back to draft
create or replace function public.save_wa_template(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v_id uuid := nullif(p->>'id', '')::uuid; w public.wa_templates;
begin
  perform private.require_role('owner', 'manager');
  if coalesce(p->>'category', '') not in ('utility', 'marketing') then raise exception 'Choose utility or marketing'; end if;
  if coalesce(p->>'purpose', 'general') not in ('general', 'confirmation', 'reminder', 'no_show', 'review', 'info', 'campaign') then
    raise exception 'Unknown purpose';
  end if;
  if (p->>'purpose') = 'campaign' and (p->>'category') <> 'marketing' then raise exception 'Campaign templates are marketing'; end if;
  if length(coalesce(trim(p->>'body'), '')) < 10 then raise exception 'Write the message (at least 10 characters)'; end if;
  if (p->>'body') ~* '(guarantee|100% result|permanent(ly)? (cure|fix))' then
    raise exception 'Avoid promising results (guaranteed, 100%%, permanent) in customer messages';
  end if;
  if v_id is null then
    insert into public.wa_templates (org_id, key, name, category, purpose, body, provider_name, updated_by)
    values (v_org, lower(trim(p->>'key')), trim(p->>'name'), p->>'category', coalesce(p->>'purpose', 'general'), trim(p->>'body'),
            nullif(trim(p->>'provider_name'), ''), auth.uid())
    returning * into w;
  else
    update public.wa_templates set name = trim(p->>'name'), category = p->>'category', purpose = coalesce(p->>'purpose', 'general'),
           body = trim(p->>'body'), provider_name = nullif(trim(p->>'provider_name'), ''), status = 'draft',
           approved_by = null, approved_at = null, updated_by = auth.uid(), updated_at = now()
     where id = v_id and org_id = v_org returning * into w;
    if not found then raise exception 'Template not found'; end if;
  end if;
  return jsonb_build_object('id', w.id, 'status', w.status);
end $$;

create or replace function public.set_wa_template_status(p_id uuid, p_status text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id();
begin
  if p_status = 'approved' then perform private.require_role('owner');
  else perform private.require_role('owner', 'manager'); end if;
  if p_status not in ('draft', 'approved', 'retired') then raise exception 'Unknown status'; end if;
  update public.wa_templates set status = p_status,
         approved_by = case when p_status = 'approved' then auth.uid() end,
         approved_at = case when p_status = 'approved' then now() end, updated_at = now()
   where id = p_id and org_id = v_org;
  if not found then raise exception 'Template not found'; end if;
  perform private.audit(v_org, 'wa_template.' || p_status, 'wa_template', p_id, '{}'::jsonb);
  return jsonb_build_object('id', p_id, 'status', p_status);
end $$;

-- Tokens get a scope; the old one-argument form still makes MIRA tokens
drop function if exists public.create_agent_token(text);
create or replace function public.create_agent_token(p_label text, p_scope text default 'mira') returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v_token text; v_id uuid;
begin
  perform private.require_role('owner');
  if p_scope not in ('mira', 'whatsapp') then raise exception 'Unknown token type'; end if;
  v_token := case p_scope when 'whatsapp' then 'wa_' else 'mira_' end || replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
  insert into public.agent_tokens (org_id, label, token_hash, token_hint, agent_profile, created_by, scope)
  values (v_org, trim(p_label), private.token_hash(v_token), right(v_token, 4), '00000000-0000-0000-0000-00000000a125', auth.uid(), p_scope)
  returning id into v_id;
  perform private.audit(v_org, 'agent_token.create', 'agent_token', v_id, jsonb_build_object('label', p_label, 'scope', p_scope));
  return jsonb_build_object('id', v_id, 'token', v_token);
end $$;

-- MIRA accepts only MIRA tokens
create or replace function public.mira_tool(p_token text, p_tool text, p_args jsonb default '{}'::jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare t public.agent_tokens; s public.comm_settings; v_test boolean := coalesce((p_args->>'test')::boolean, false); v jsonb;
  v_sub text := current_setting('request.jwt.claim.sub', true); v_claims text := current_setting('request.jwt.claims', true);
begin
  select * into t from public.agent_tokens where token_hash = private.token_hash(p_token) and active and scope = 'mira';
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
  perform set_config('request.jwt.claim.sub', coalesce(v_sub, ''), true);
  perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
  return v;
end $$;

-- Overview numbers for the inbox header
create or replace function public.wa_summary() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'open', count(*) filter (where t.status = 'open'),
    'unread', coalesce(sum(t.unread) filter (where t.status = 'open'), 0),
    'unanswered', count(*) filter (where t.status = 'open' and t.last_in_at is not null and not exists (
        select 1 from public.wa_messages m where m.thread_id = t.id and m.direction = 'out' and m.created_at > t.last_in_at)),
    'window_open', count(*) filter (where t.last_in_at > now() - interval '24 hours'))
  from public.wa_threads t
  where t.org_id = private.current_org_id()
    and private.current_app_role() in ('owner', 'manager', 'receptionist')
    and (private.current_app_role() = 'owner' or t.branch_id is null or private.has_branch_access(t.branch_id))
$$;

-- =====================================================================
-- Access: read through RLS, change only through the functions above
-- =====================================================================
alter table public.wa_templates enable row level security;
alter table public.wa_threads enable row level security;
alter table public.wa_messages enable row level security;

create policy wa_templates_read on public.wa_templates for select to authenticated
  using (org_id = (select private.current_org_id())
         and (select private.current_app_role()) in ('owner', 'manager', 'receptionist')
         and (status = 'approved' or (select private.current_app_role()) in ('owner', 'manager')));
create policy wa_threads_read on public.wa_threads for select to authenticated
  using (org_id = (select private.current_org_id())
         and (select private.current_app_role()) in ('owner', 'manager', 'receptionist')
         and ((select private.current_app_role()) = 'owner' or branch_id is null or private.has_branch_access(branch_id)));
create policy wa_messages_read on public.wa_messages for select to authenticated
  using (org_id = (select private.current_org_id())
         and exists (select 1 from public.wa_threads t where t.id = thread_id));

revoke all on public.wa_templates, public.wa_threads, public.wa_messages from anon;
revoke all on public.wa_templates, public.wa_threads, public.wa_messages from authenticated;
grant select on public.wa_templates, public.wa_threads, public.wa_messages to authenticated;

revoke all on function private.require_thread(uuid), private.wa_hard_block(uuid, text, boolean), private.wa_render(text, jsonb),
  private.wa_vars(public.wa_threads, uuid), private.wa_thread_for(uuid, text, text, uuid, boolean), private.wa_is_stop(text),
  private.wa_ingest(uuid, jsonb, boolean), private.wa_out(public.wa_threads, text, text, text, boolean, uuid)
  from public, anon, authenticated;

revoke all on function public.wa_inbound(text, jsonb), public.wa_outbox(text, int), public.wa_mark_sent(text, uuid, text) from public;
grant execute on function public.wa_inbound(text, jsonb), public.wa_outbox(text, int), public.wa_mark_sent(text, uuid, text) to anon, authenticated;
revoke all on function public.mira_tool(text, text, jsonb) from public;
grant execute on function public.mira_tool(text, text, jsonb) to anon, authenticated;

revoke all on function public.wa_reply(uuid, text), public.wa_send_template(uuid, text, uuid), public.wa_update_thread(uuid, text, uuid),
  public.wa_make_lead(uuid, uuid, text, text), public.wa_simulate_inbound(text, text, text, uuid), public.wa_queue_appointment_messages(),
  public.save_wa_template(jsonb), public.set_wa_template_status(uuid, text), public.create_agent_token(text, text), public.wa_summary()
  from public, anon;
grant execute on function public.wa_reply(uuid, text), public.wa_send_template(uuid, text, uuid), public.wa_update_thread(uuid, text, uuid),
  public.wa_make_lead(uuid, uuid, text, text), public.wa_simulate_inbound(text, text, text, uuid), public.wa_queue_appointment_messages(),
  public.save_wa_template(jsonb), public.set_wa_template_status(uuid, text), public.create_agent_token(text, text), public.wa_summary()
  to authenticated;

-- Token scope is visible to the owner
grant select (scope) on public.agent_tokens to authenticated;
