-- =====================================================================
-- Sales & Customer Engagement — Phase A: CRM foundation
-- Leads from every channel (one open opportunity per phone and service), a
-- chronological activity timeline, stage pipeline with mandatory owner and next
-- action, deterministic lead scoring, follow-up tasks, consent and do-not-contact,
-- and conversion attribution to paid, verified invoices (each invoice once).
-- Communication safety switches exist from day one and are OFF: nothing in this
-- phase sends a call or a message.
-- =====================================================================

-- ---------- Safety switches and communication rules ----------
create table public.comm_settings (
  org_id                            uuid primary key references public.organisations(id),
  live_communications_enabled       boolean not null default false,
  live_outbound_calls_enabled       boolean not null default false,
  live_whatsapp_enabled             boolean not null default false,
  live_marketing_campaigns_enabled  boolean not null default false,
  calling_hours_start               time not null default '10:00',
  calling_hours_end                 time not null default '20:00',
  max_contact_attempts              int not null default 6 check (max_contact_attempts between 1 and 20),
  high_value_threshold              numeric(12,2) not null default 15000 check (high_value_threshold >= 0),
  updated_by                        uuid references public.profiles(id),
  updated_at                        timestamptz not null default now()
);
insert into public.comm_settings (org_id) select id from public.organisations on conflict do nothing;

create table public.lead_sources (
  org_id   uuid not null references public.organisations(id),
  code     text not null,
  name     text not null,
  kind     text not null check (kind in ('call', 'paid', 'social', 'web', 'referral', 'walk_in', 'manual', 'reengagement')),
  primary key (org_id, code)
);
insert into public.lead_sources (org_id, code, name, kind)
select o.id, x.code, x.name, x.kind from public.organisations o cross join (values
  ('call_in', 'Incoming call', 'call'), ('missed_call', 'Missed call', 'call'), ('google_ads', 'Google Ads', 'paid'),
  ('meta_ads', 'Meta Ads', 'paid'), ('fb_lead_form', 'Facebook lead form', 'paid'), ('instagram', 'Instagram', 'social'),
  ('whatsapp', 'WhatsApp', 'social'), ('website', 'Website form', 'web'), ('google_business', 'Google Business Profile', 'web'),
  ('referral', 'Referral', 'referral'), ('walk_in', 'Walk-in enquiry', 'walk_in'), ('manual', 'Manual entry', 'manual'),
  ('reengagement', 'Re-engagement', 'reengagement')
) x(code, name, kind) on conflict do nothing;

-- ---------- Leads ----------
create table public.leads (
  id                uuid primary key default gen_random_uuid(),
  org_id            uuid not null references public.organisations(id),
  lead_no           text not null,
  full_name         text not null check (length(full_name) between 1 and 120),
  phone             text not null check (phone ~ '^[6-9][0-9]{9}$'),
  whatsapp          text check (whatsapp ~ '^[6-9][0-9]{9}$'),
  email             text,
  language          text not null default 'hinglish' check (language in ('english', 'hindi', 'hinglish')),
  branch_id         uuid references public.branches(id),
  source_code       text not null,
  campaign_id       uuid references public.campaigns(id),
  ad_name           text,
  service_category  text,
  service_interest  text,
  budget            numeric(12,2) check (budget >= 0),
  est_value         numeric(12,2) not null default 0 check (est_value >= 0),
  preferred_at      timestamptz,
  stage             text not null default 'new' check (stage in (
                      'new', 'contact_attempted', 'contacted', 'qualified', 'info_shared', 'consultation_proposed',
                      'appointment_booked', 'appointment_confirmed', 'visited', 'service_completed', 'converted',
                      'callback_requested', 'followup_pending', 'unreachable', 'appointment_cancelled', 'no_show',
                      'negotiation', 'lost', 'not_interested', 'opted_out')),
  score             int not null default 0,
  temperature       text not null default 'cold' check (temperature in ('hot', 'warm', 'cold')),
  high_value        boolean not null default false,
  assigned_to       uuid references public.profiles(id),
  next_action       text,
  next_action_at    timestamptz,
  last_contact_at   timestamptz,
  contact_attempts  int not null default 0,
  inbound_replies   int not null default 0,
  objections        text[] not null default '{}',
  customer_id       uuid references public.customers(id),
  lost_reason       text,
  is_demo           boolean not null default false,
  client_key        text,
  created_by        uuid references public.profiles(id),
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now(),
  closed_at         timestamptz,
  unique (org_id, lead_no),
  foreign key (org_id, source_code) references public.lead_sources (org_id, code),
  check (stage not in ('lost', 'not_interested') or lost_reason is not null)
);
-- One open opportunity per person and service; a new service is a separate opportunity
create unique index leads_open_opportunity on public.leads (org_id, phone, coalesce(service_category, ''))
  where stage not in ('converted', 'lost', 'not_interested', 'opted_out');
create unique index leads_client_key on public.leads (org_id, client_key) where client_key is not null;
create index leads_branch_stage_idx on public.leads (branch_id, stage);
create index leads_assigned_idx on public.leads (assigned_to) where stage not in ('converted', 'lost', 'not_interested', 'opted_out');
create index leads_phone_idx on public.leads (org_id, phone);
create index leads_created_idx on public.leads (org_id, created_at);

create table public.lead_activities (
  id          bigserial primary key,
  org_id      uuid not null references public.organisations(id),
  lead_id     uuid not null references public.leads(id) on delete cascade,
  kind        text not null check (kind in ('created', 'note', 'call_in', 'call_out', 'missed_call', 'whatsapp_in', 'whatsapp_out',
                                            'info_shared', 'stage', 'assignment', 'followup', 'consent', 'conversion', 'system')),
  summary     text not null,
  details     jsonb not null default '{}'::jsonb,
  actor       uuid references public.profiles(id),
  created_at  timestamptz not null default now()
);
create index lead_activities_lead_idx on public.lead_activities (lead_id, created_at);

create table public.followup_tasks (
  id           uuid primary key default gen_random_uuid(),
  org_id       uuid not null references public.organisations(id),
  lead_id      uuid not null references public.leads(id) on delete cascade,
  branch_id    uuid references public.branches(id),
  kind         text not null check (kind in ('call', 'whatsapp', 'callback', 'visit_reminder', 'review')),
  due_at       timestamptz not null,
  assigned_to  uuid references public.profiles(id),
  status       text not null default 'open' check (status in ('open', 'done', 'skipped', 'cancelled')),
  note         text,
  outcome      text,
  done_by      uuid references public.profiles(id),
  done_at      timestamptz,
  created_at   timestamptz not null default now()
);
create index followup_open_idx on public.followup_tasks (org_id, due_at) where status = 'open';
create index followup_lead_idx on public.followup_tasks (lead_id);

create table public.communication_consents (
  org_id       uuid not null references public.organisations(id),
  phone        text not null check (phone ~ '^[6-9][0-9]{9}$'),
  channel      text not null check (channel in ('call', 'whatsapp', 'sms', 'email', 'marketing')),
  granted      boolean not null,
  source       text not null,
  recorded_by  uuid references public.profiles(id),
  recorded_at  timestamptz not null default now(),
  primary key (org_id, phone, channel)
);

create table public.contact_suppression (
  org_id      uuid not null references public.organisations(id),
  phone       text not null check (phone ~ '^[6-9][0-9]{9}$'),
  reason      text not null,
  created_by  uuid references public.profiles(id),
  created_at  timestamptz not null default now(),
  primary key (org_id, phone)
);

-- Each invoice can be attributed to one lead only
create table public.lead_conversions (
  id              uuid primary key default gen_random_uuid(),
  org_id          uuid not null references public.organisations(id),
  lead_id         uuid not null references public.leads(id) on delete cascade,
  invoice_id      uuid not null unique references public.invoices(id),
  customer_id     uuid not null references public.customers(id),
  branch_id       uuid not null references public.branches(id),
  campaign_id     uuid references public.campaigns(id),
  source_code     text not null,
  invoiced        numeric(12,2) not null,
  collected       numeric(12,2) not null,
  refunded        numeric(12,2) not null default 0,
  business_date   date not null,
  attributed_at   timestamptz not null default now()
);
create index lead_conversions_lead_idx on public.lead_conversions (lead_id);

-- =====================================================================
-- Helpers
-- =====================================================================
create or replace function private.normalise_phone(p text) returns text
language sql immutable as $$
  select case when length(d) >= 10 and right(d, 10) ~ '^[6-9][0-9]{9}$' then right(d, 10) end
    from (select regexp_replace(coalesce(p, ''), '\D', '', 'g') as d) x
$$;

create or replace function private.crm_role_ok() returns void
language plpgsql stable security definer set search_path = public as $$
begin
  perform private.require_role('owner', 'manager', 'receptionist');
end $$;

create or replace function private.lead_open(p_stage text) returns boolean
language sql immutable as $$ select p_stage not in ('converted', 'lost', 'not_interested', 'opted_out') $$;

-- Deterministic score (0–100) from intent, service, urgency, value, engagement and relationship
create or replace function private.score_lead(l public.leads) returns int
language sql stable security definer set search_path = public as $$
  select least(100, greatest(0,
      10
    + case when l.service_category = 'MAKEUP' then 25
           when l.service_category in ('COLOUR', 'TREAT') then 15
           when l.service_category in ('NAILS', 'LASH', 'AYUR', 'SKIN') then 10 else 5 end
    + case when l.est_value >= 25000 then 20 when l.est_value >= 10000 then 15 when l.est_value >= 4000 then 10
           when l.est_value >= 1500 then 5 else 0 end
    + case when l.preferred_at is null then 0
           when l.preferred_at < now() + interval '2 days' then 20
           when l.preferred_at < now() + interval '7 days' then 12 else 5 end
    + least(l.inbound_replies * 5, 15)
    + case when l.customer_id is not null then 10 else 0 end
    + case when l.source_code in ('referral', 'call_in', 'walk_in') then 10
           when l.source_code in ('whatsapp', 'website', 'google_business', 'missed_call') then 6 else 3 end
    + case when l.stage in ('qualified', 'consultation_proposed', 'negotiation', 'callback_requested') then 10
           when l.stage in ('appointment_booked', 'appointment_confirmed') then 15
           when l.stage in ('unreachable', 'no_show', 'appointment_cancelled') then -15 else 0 end
    - least(greatest(l.contact_attempts - 3, 0) * 5, 15)
  ))::int
$$;

create or replace function private.rescore(p_lead uuid) returns void
language plpgsql security definer set search_path = public as $$
declare l public.leads; v int; v_hv numeric;
begin
  select * into l from public.leads where id = p_lead;
  v := private.score_lead(l);
  select high_value_threshold into v_hv from public.comm_settings where org_id = l.org_id;
  update public.leads set score = v,
         temperature = case when v >= 65 then 'hot' when v >= 40 then 'warm' else 'cold' end,
         high_value = l.est_value >= coalesce(v_hv, 15000) or l.service_category = 'MAKEUP' and l.est_value >= 8000
   where id = p_lead;
end $$;

create or replace function private.lead_log(p_lead uuid, p_kind text, p_summary text, p_details jsonb default '{}'::jsonb) returns void
language sql security definer set search_path = public as $$
  insert into public.lead_activities (org_id, lead_id, kind, summary, details, actor)
  select org_id, id, p_kind, left(p_summary, 500), coalesce(p_details, '{}'::jsonb), auth.uid() from public.leads where id = p_lead
$$;

-- Who looks after a new lead: the branch receptionist, else the branch manager, else the owner
create or replace function private.default_assignee(p_org uuid, p_branch uuid) returns uuid
language sql stable security definer set search_path = public as $$
  select coalesce(
    (select p.id from public.profiles p join public.user_branch_access u on u.user_id = p.id
      where p.org_id = p_org and p.role = 'receptionist' and u.branch_id = p_branch order by p.id limit 1),
    (select p.id from public.profiles p join public.user_branch_access u on u.user_id = p.id
      where p.org_id = p_org and p.role = 'manager' and u.branch_id = p_branch order by p.id limit 1),
    (select id from public.profiles where org_id = p_org and role = 'owner' order by id limit 1))
$$;

create or replace function private.require_lead(p_lead uuid) returns public.leads
language plpgsql stable security definer set search_path = public as $$
declare l public.leads;
begin
  perform private.crm_role_ok();
  select * into l from public.leads where id = p_lead and org_id = private.current_org_id();
  if not found then raise exception 'Lead not found'; end if;
  if private.current_app_role() <> 'owner' and (l.branch_id is null or not private.has_branch_access(l.branch_id)) then
    raise exception 'You do not have access to this lead' using errcode = '42501';
  end if;
  return l;
end $$;

-- Server-side gate for any outbound communication. Returns why not, or null when allowed.
-- In Phase A every live switch is off, so this always returns a reason.
create or replace function private.comm_block_reason(p_org uuid, p_phone text, p_channel text, p_marketing boolean default false)
returns text
language plpgsql stable security definer set search_path = public as $$
declare s public.comm_settings; v_now time := (now() at time zone 'Asia/Kolkata')::time;
begin
  select * into s from public.comm_settings where org_id = p_org;
  if exists (select 1 from public.contact_suppression where org_id = p_org and phone = p_phone) then return 'On the do-not-contact list'; end if;
  if exists (select 1 from public.communication_consents where org_id = p_org and phone = p_phone and channel = p_channel and not granted) then
    return 'The customer has not consented to ' || p_channel;
  end if;
  if p_marketing and not exists (select 1 from public.communication_consents where org_id = p_org and phone = p_phone and channel = 'marketing' and granted) then
    return 'No marketing consent';
  end if;
  if p_channel = 'call' and (v_now < s.calling_hours_start or v_now > s.calling_hours_end) then return 'Outside permitted calling hours'; end if;
  if not coalesce(s.live_communications_enabled, false) then return 'Demo mode: live communications are switched off'; end if;
  if p_channel = 'call' and not s.live_outbound_calls_enabled then return 'Live outbound calls are switched off'; end if;
  if p_channel = 'whatsapp' and not s.live_whatsapp_enabled then return 'Live WhatsApp is switched off'; end if;
  if p_marketing and not s.live_marketing_campaigns_enabled then return 'Live marketing is switched off'; end if;
  return null;
end $$;

-- =====================================================================
-- Lead API
-- =====================================================================
-- p: {full_name, phone, whatsapp?, email?, language?, branch_id?, source_code, campaign_id?, ad_name?, service_category?,
--     service_interest?, budget?, est_value?, preferred_at?, note?, assigned_to?, client_key?}
-- Same phone and service with an open lead → updates that lead and logs the repeat enquiry instead of a duplicate.
create or replace function public.create_lead(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := private.current_org_id();
  v_phone text := private.normalise_phone(p->>'phone');
  v_branch uuid := nullif(p->>'branch_id', '')::uuid;
  v_cat text := nullif(p->>'service_category', '');
  v_id uuid; v_no text; v_cust uuid; l public.leads; v_assignee uuid; v_due timestamptz;
begin
  perform private.crm_role_ok();
  if v_phone is null then raise exception 'Enter a valid 10-digit Indian mobile number'; end if;
  if coalesce(trim(p->>'full_name'), '') = '' then raise exception 'Enter the customer''s name'; end if;
  if v_branch is not null then perform private.require_branch(v_branch);
  elsif private.current_app_role() <> 'owner' then
    select branch_id into v_branch from public.user_branch_access where user_id = auth.uid() order by branch_id limit 1;
  end if;
  if not exists (select 1 from public.lead_sources where org_id = v_org and code = p->>'source_code') then raise exception 'Unknown lead source'; end if;
  if nullif(p->>'client_key', '') is not null then
    select * into l from public.leads where org_id = v_org and client_key = p->>'client_key';
    if found then return jsonb_build_object('id', l.id, 'lead_no', l.lead_no, 'replay', true); end if;
  end if;
  if exists (select 1 from public.contact_suppression where org_id = v_org and phone = v_phone) and p->>'source_code' not in ('call_in', 'walk_in', 'whatsapp', 'website') then
    raise exception 'This number is on the do-not-contact list';
  end if;

  -- Repeat enquiry for the same open opportunity
  select * into l from public.leads
   where org_id = v_org and phone = v_phone and coalesce(service_category, '') = coalesce(v_cat, '') and private.lead_open(stage)
   for update;
  if found then
    update public.leads set inbound_replies = inbound_replies + 1, updated_at = now(),
           service_interest = coalesce(nullif(p->>'service_interest', ''), service_interest),
           preferred_at = coalesce(nullif(p->>'preferred_at', '')::timestamptz, preferred_at)
     where id = l.id;
    perform private.lead_log(l.id, 'created', 'Enquired again via ' || (p->>'source_code'), p - 'phone');
    perform private.rescore(l.id);
    return jsonb_build_object('id', l.id, 'lead_no', l.lead_no, 'duplicate', true);
  end if;

  select id into v_cust from public.customers where org_id = v_org and phone = v_phone;
  v_no := private.next_doc_no(v_org, 'LD');
  v_assignee := coalesce(nullif(p->>'assigned_to', '')::uuid, private.default_assignee(v_org, v_branch));
  insert into public.leads (org_id, lead_no, full_name, phone, whatsapp, email, language, branch_id, source_code, campaign_id, ad_name,
                            service_category, service_interest, budget, est_value, preferred_at, assigned_to, customer_id,
                            next_action, next_action_at, client_key, created_by)
  values (v_org, v_no, trim(p->>'full_name'), v_phone, private.normalise_phone(coalesce(p->>'whatsapp', p->>'phone')),
          nullif(trim(p->>'email'), ''), coalesce(nullif(p->>'language', ''), 'hinglish'), v_branch, p->>'source_code',
          nullif(p->>'campaign_id', '')::uuid, nullif(p->>'ad_name', ''), v_cat, nullif(trim(p->>'service_interest'), ''),
          nullif(p->>'budget', '')::numeric, coalesce(nullif(p->>'est_value', '')::numeric, 0), nullif(p->>'preferred_at', '')::timestamptz,
          v_assignee, v_cust, 'First contact', now(), nullif(p->>'client_key', ''), auth.uid())
  returning id into v_id;
  perform private.lead_log(v_id, 'created', 'New enquiry from ' || (select name from public.lead_sources where org_id = v_org and code = p->>'source_code')
           || coalesce(' about ' || nullif(p->>'service_interest', ''), ''), jsonb_build_object('note', p->>'note'));
  if nullif(trim(p->>'note'), '') is not null then perform private.lead_log(v_id, 'note', trim(p->>'note')); end if;
  perform private.rescore(v_id);
  select * into l from public.leads where id = v_id;
  -- First follow-up: within 5 minutes for hot or high-value leads, otherwise within 2 hours
  v_due := now() + case when l.temperature = 'hot' or l.high_value then interval '5 minutes' else interval '2 hours' end;
  insert into public.followup_tasks (org_id, lead_id, branch_id, kind, due_at, assigned_to, note)
  values (v_org, v_id, v_branch, 'call', v_due, v_assignee, 'First contact');
  update public.leads set next_action_at = v_due where id = v_id;
  perform private.audit(v_org, 'lead.create', 'lead', v_id, jsonb_build_object('source', p->>'source_code', 'lead_no', v_no));
  return jsonb_build_object('id', v_id, 'lead_no', v_no, 'temperature', l.temperature, 'score', l.score);
end $$;

-- Move a lead along the pipeline. 'converted' is set only by attribution to a paid, verified invoice.
create or replace function public.move_lead(p_lead uuid, p_stage text, p_note text default null, p_lost_reason text default null,
                                            p_next_action text default null, p_next_at timestamptz default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare l public.leads := private.require_lead(p_lead); v_open boolean;
begin
  if p_stage = 'converted' then raise exception 'A lead becomes paid business only when its invoice is paid and verified'; end if;
  if p_stage not in ('new', 'contact_attempted', 'contacted', 'qualified', 'info_shared', 'consultation_proposed', 'appointment_booked',
                     'appointment_confirmed', 'visited', 'service_completed', 'callback_requested', 'followup_pending', 'unreachable',
                     'appointment_cancelled', 'no_show', 'negotiation', 'lost', 'not_interested', 'opted_out') then
    raise exception 'Unknown stage';
  end if;
  if not private.lead_open(l.stage) then raise exception 'This lead is closed (%); create a new enquiry instead', l.stage; end if;
  if p_stage in ('lost', 'not_interested') and coalesce(trim(p_lost_reason), '') = '' then raise exception 'Say why the lead was lost'; end if;
  v_open := private.lead_open(p_stage);
  if v_open and coalesce(trim(p_next_action), l.next_action, '') = '' then raise exception 'Every open lead needs a next action'; end if;
  update public.leads set stage = p_stage, updated_at = now(),
         lost_reason = case when p_stage in ('lost', 'not_interested') then trim(p_lost_reason) else lost_reason end,
         next_action = case when v_open then coalesce(nullif(trim(p_next_action), ''), next_action) end,
         next_action_at = case when v_open then coalesce(p_next_at, next_action_at, now() + interval '1 day') end,
         closed_at = case when v_open then null else now() end
   where id = p_lead;
  if not v_open then
    update public.followup_tasks set status = 'cancelled', outcome = 'Lead closed: ' || p_stage where lead_id = p_lead and status = 'open';
  end if;
  if p_stage = 'opted_out' then
    insert into public.contact_suppression (org_id, phone, reason, created_by) values (l.org_id, l.phone, 'Opted out', auth.uid())
    on conflict do nothing;
  end if;
  perform private.lead_log(p_lead, 'stage', replace(l.stage, '_', ' ') || ' → ' || replace(p_stage, '_', ' ')
          || coalesce(': ' || nullif(trim(coalesce(p_lost_reason, p_note)), ''), ''), jsonb_build_object('from', l.stage, 'to', p_stage));
  perform private.rescore(p_lead);
  return jsonb_build_object('id', p_lead, 'stage', p_stage);
end $$;

create or replace function public.assign_lead(p_lead uuid, p_profile uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare l public.leads := private.require_lead(p_lead); v_name text;
begin
  perform private.require_role('owner', 'manager');
  select full_name into v_name from public.profiles p where p.id = p_profile and p.org_id = l.org_id and p.role in ('owner', 'manager', 'receptionist')
     and (p.role = 'owner' or exists (select 1 from public.user_branch_access u where u.user_id = p.id and u.branch_id = l.branch_id));
  if v_name is null then raise exception 'Choose someone who works at this branch'; end if;
  update public.leads set assigned_to = p_profile, updated_at = now() where id = p_lead;
  update public.followup_tasks set assigned_to = p_profile where lead_id = p_lead and status = 'open';
  perform private.lead_log(p_lead, 'assignment', 'Assigned to ' || v_name);
  return jsonb_build_object('id', p_lead, 'assigned_to', p_profile);
end $$;

-- Record a conversation or note. p_kind: note | call_in | call_out | missed_call | whatsapp_in | whatsapp_out | info_shared
create or replace function public.log_lead_activity(p_lead uuid, p_kind text, p_summary text, p_reached boolean default null,
                                                    p_objection text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare l public.leads := private.require_lead(p_lead);
begin
  if p_kind not in ('note', 'call_in', 'call_out', 'missed_call', 'whatsapp_in', 'whatsapp_out', 'info_shared') then raise exception 'Unknown activity'; end if;
  if coalesce(trim(p_summary), '') = '' then raise exception 'Write a short summary'; end if;
  if p_kind in ('call_out', 'whatsapp_out') then
    -- Only a record of a conversation that already happened; nothing is sent from here
    update public.leads set contact_attempts = contact_attempts + 1,
           last_contact_at = case when coalesce(p_reached, false) then now() else last_contact_at end,
           stage = case when stage = 'new' then case when coalesce(p_reached, false) then 'contacted' else 'contact_attempted' end else stage end
     where id = p_lead;
  elsif p_kind in ('call_in', 'whatsapp_in') then
    update public.leads set inbound_replies = inbound_replies + 1, last_contact_at = now(),
           stage = case when stage in ('new', 'contact_attempted', 'unreachable') then 'contacted' else stage end
     where id = p_lead;
  end if;
  if nullif(trim(p_objection), '') is not null then
    update public.leads set objections = array_append(objections, trim(p_objection)) where id = p_lead;
  end if;
  update public.leads set updated_at = now() where id = p_lead;
  perform private.lead_log(p_lead, p_kind, trim(p_summary),
    jsonb_build_object('reached', p_reached, 'objection', nullif(trim(p_objection), ''), 'recorded_manually', true));
  perform private.rescore(p_lead);
  return jsonb_build_object('id', p_lead);
end $$;

create or replace function public.schedule_followup(p_lead uuid, p_due timestamptz, p_kind text default 'call', p_note text default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare l public.leads := private.require_lead(p_lead); v_id uuid; v_max int;
begin
  if not private.lead_open(l.stage) then raise exception 'This lead is closed'; end if;
  if p_due is null or p_due < now() - interval '5 minutes' then raise exception 'Choose a time in the future'; end if;
  if p_kind not in ('call', 'whatsapp', 'callback', 'visit_reminder', 'review') then raise exception 'Unknown follow-up type'; end if;
  select max_contact_attempts into v_max from public.comm_settings where org_id = l.org_id;
  if l.contact_attempts >= coalesce(v_max, 6) and p_kind in ('call', 'whatsapp') then
    raise exception 'The contact-attempt limit (%) is reached; close the lead or wait for the customer', v_max;
  end if;
  insert into public.followup_tasks (org_id, lead_id, branch_id, kind, due_at, assigned_to, note)
  values (l.org_id, p_lead, l.branch_id, p_kind, p_due, coalesce(l.assigned_to, auth.uid()), nullif(trim(p_note), ''))
  returning id into v_id;
  update public.leads set next_action = coalesce(nullif(trim(p_note), ''), initcap(replace(p_kind, '_', ' '))), next_action_at = p_due,
         updated_at = now() where id = p_lead;
  perform private.lead_log(p_lead, 'followup', 'Follow-up ' || replace(p_kind, '_', ' ') || ' set for ' ||
          to_char(p_due at time zone 'Asia/Kolkata', 'DD Mon HH24:MI') || coalesce(' — ' || nullif(trim(p_note), ''), ''));
  return jsonb_build_object('id', v_id);
end $$;

create or replace function public.complete_followup(p_task uuid, p_outcome text, p_status text default 'done') returns jsonb
language plpgsql security definer set search_path = public as $$
declare t public.followup_tasks; l public.leads;
begin
  select * into t from public.followup_tasks where id = p_task and org_id = private.current_org_id() for update;
  if not found then raise exception 'Follow-up not found'; end if;
  l := private.require_lead(t.lead_id);
  if t.status <> 'open' then raise exception 'This follow-up is already closed'; end if;
  if p_status not in ('done', 'skipped') then raise exception 'Choose done or skipped'; end if;
  if coalesce(trim(p_outcome), '') = '' then raise exception 'Note what happened'; end if;
  update public.followup_tasks set status = p_status, outcome = trim(p_outcome), done_by = auth.uid(), done_at = now() where id = p_task;
  update public.leads set next_action_at = (select min(due_at) from public.followup_tasks where lead_id = l.id and status = 'open'),
         next_action = coalesce((select note from public.followup_tasks where lead_id = l.id and status = 'open' order by due_at limit 1), next_action),
         updated_at = now()
   where id = l.id;
  perform private.lead_log(l.id, 'followup', 'Follow-up ' || p_status || ': ' || trim(p_outcome));
  return jsonb_build_object('id', p_task, 'status', p_status);
end $$;

-- Consent per channel; opting out of everything puts the number on the do-not-contact list
create or replace function public.set_consent(p_lead uuid, p_channel text, p_granted boolean, p_source text default 'staff') returns jsonb
language plpgsql security definer set search_path = public as $$
declare l public.leads := private.require_lead(p_lead);
begin
  if p_channel not in ('call', 'whatsapp', 'sms', 'email', 'marketing', 'all') then raise exception 'Unknown channel'; end if;
  insert into public.communication_consents (org_id, phone, channel, granted, source, recorded_by)
  select l.org_id, l.phone, c, p_granted, coalesce(p_source, 'staff'), auth.uid()
    from unnest(case when p_channel = 'all' then array['call', 'whatsapp', 'sms', 'email', 'marketing'] else array[p_channel] end) c
  on conflict (org_id, phone, channel) do update set granted = excluded.granted, source = excluded.source,
     recorded_by = excluded.recorded_by, recorded_at = now();
  if p_channel = 'all' and not p_granted then
    insert into public.contact_suppression (org_id, phone, reason, created_by) values (l.org_id, l.phone, 'Opted out of all contact', auth.uid())
    on conflict do nothing;
    update public.followup_tasks set status = 'cancelled', outcome = 'Customer opted out' where lead_id in (
      select id from public.leads where org_id = l.org_id and phone = l.phone) and status = 'open';
    update public.leads set stage = 'opted_out', next_action = null, next_action_at = null, closed_at = now(), updated_at = now()
     where org_id = l.org_id and phone = l.phone and private.lead_open(stage);
  elsif p_granted and p_channel = 'all' then
    delete from public.contact_suppression where org_id = l.org_id and phone = l.phone;
  end if;
  perform private.lead_log(p_lead, 'consent', case when p_granted then 'Consent given for ' else 'Consent withdrawn for ' end || p_channel);
  return jsonb_build_object('phone', l.phone, 'channel', p_channel, 'granted', p_granted);
end $$;

-- Links open leads to the first paid, verified invoice of the same phone within 60 days of the enquiry.
-- Each invoice and each lead is attributed once; a voided invoice is shown as refunded. Owner, or n8n via the server.
create or replace function public.attribute_conversions() returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v_new int := 0; v_ref int := 0; r record;
begin
  perform private.require_role('owner', 'manager');
  -- The first paid, verified invoice after the enquiry is the conversion; later visits are retention, not acquisition
  for r in
    select distinct on (l.id) i.id as invoice_id, i.customer_id, i.branch_id, i.total, i.paid_amount, i.business_date, l.id as lead_id,
           l.campaign_id, l.source_code
      from public.leads l
      join public.customers c on c.org_id = l.org_id and c.phone = l.phone
      join public.invoices i on i.customer_id = c.id and i.status = 'paid'
       and i.business_date >= private.ist_date(l.created_at) and i.business_date <= private.ist_date(l.created_at) + 60
     where l.org_id = v_org and l.stage not in ('lost', 'not_interested', 'opted_out', 'converted')
       and not exists (select 1 from public.lead_conversions x where x.lead_id = l.id)
       and not exists (select 1 from public.payments p where p.invoice_id = i.id and p.status <> 'verified')
       and not exists (select 1 from public.lead_conversions x where x.invoice_id = i.id)
     order by l.id, i.business_date, i.created_at
  loop
    insert into public.lead_conversions (org_id, lead_id, invoice_id, customer_id, branch_id, campaign_id, source_code, invoiced, collected, business_date)
    values (v_org, r.lead_id, r.invoice_id, r.customer_id, r.branch_id, r.campaign_id, r.source_code, r.total, r.paid_amount, r.business_date)
    on conflict (invoice_id) do nothing;
    continue when not found;
    update public.leads set stage = 'converted', customer_id = r.customer_id, next_action = null, next_action_at = null,
           closed_at = coalesce(closed_at, now()), updated_at = now()
     where id = r.lead_id;
    update public.followup_tasks set status = 'cancelled', outcome = 'Converted' where lead_id = r.lead_id and status = 'open';
    perform private.lead_log(r.lead_id, 'conversion', 'Paid business: invoice ' || (select invoice_no from public.invoices where id = r.invoice_id)
            || ' for ₹' || r.total, jsonb_build_object('invoice_id', r.invoice_id));
    v_new := v_new + 1;
  end loop;
  update public.lead_conversions c set refunded = c.invoiced
    from public.invoices i where i.id = c.invoice_id and i.status = 'void' and c.refunded = 0 and c.org_id = v_org;
  get diagnostics v_ref = row_count;
  perform private.audit(v_org, 'leads.attribute', 'organisation', v_org, jsonb_build_object('new', v_new, 'refunded', v_ref));
  return jsonb_build_object('attributed', v_new, 'refunds', v_ref);
end $$;

create or replace function public.update_comm_settings(p_calling_start time, p_calling_end time, p_max_attempts int, p_high_value numeric)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id();
begin
  perform private.require_role('owner');
  if p_calling_end <= p_calling_start then raise exception 'Calling hours must end after they start'; end if;
  update public.comm_settings set calling_hours_start = p_calling_start, calling_hours_end = p_calling_end,
         max_contact_attempts = p_max_attempts, high_value_threshold = p_high_value, updated_by = auth.uid(), updated_at = now()
   where org_id = v_org;
  perform private.audit(v_org, 'comm_settings.update', 'organisation', v_org,
    jsonb_build_object('start', p_calling_start, 'end', p_calling_end, 'max_attempts', p_max_attempts, 'high_value', p_high_value));
  return jsonb_build_object('ok', true);
end $$;
-- The live switches are deliberately not settable here: turning them on is Phase G, after compliance review and owner approval.

-- =====================================================================
-- Reports
-- =====================================================================
create or replace function public.sales_overview(p_from date, p_to date, p_branch uuid default null) returns jsonb
language sql stable security invoker set search_path = public as $$
  with l as (
    select * from public.leads
     where private.ist_date(created_at) between p_from and p_to and (p_branch is null or branch_id = p_branch)
  ), conv as (
    select c.* from public.lead_conversions c join l on l.id = c.lead_id
  ), first_touch as (
    select a.lead_id, min(a.created_at) as at from public.lead_activities a join l on l.id = a.lead_id
     where a.kind in ('call_out', 'call_in', 'whatsapp_out', 'whatsapp_in') group by a.lead_id
  )
  select jsonb_build_object(
    'leads', (select count(*) from l),
    'today', (select count(*) from l where private.ist_date(created_at) = private.ist_date(now())),
    'hot', (select count(*) from l where temperature = 'hot' and private.lead_open(stage)),
    'high_value_open', (select count(*) from l where high_value and private.lead_open(stage)),
    'contacted', (select count(*) from l where last_contact_at is not null or stage not in ('new', 'contact_attempted', 'unreachable')),
    'qualified', (select count(*) from l where stage not in ('new', 'contact_attempted', 'contacted', 'unreachable', 'lost', 'not_interested', 'opted_out')),
    'booked', (select count(*) from l where stage in ('appointment_booked', 'appointment_confirmed', 'visited', 'service_completed', 'converted')),
    'converted', (select count(*) from l where stage = 'converted'),
    'lost', (select count(*) from l where stage in ('lost', 'not_interested', 'opted_out')),
    'pipeline_value', (select coalesce(sum(est_value), 0) from l where private.lead_open(stage)),
    'invoiced', (select coalesce(sum(invoiced), 0) from conv),
    'collected', (select coalesce(sum(collected - refunded), 0) from conv),
    'refunded', (select coalesce(sum(refunded), 0) from conv),
    'avg_response_min', (select round(avg(extract(epoch from f.at - l.created_at) / 60)) from l join first_touch f on f.lead_id = l.id),
    'overdue_followups', (select count(*) from public.followup_tasks t join l on l.id = t.lead_id where t.status = 'open' and t.due_at < now()),
    'unattended', (select count(*) from l where stage = 'new' and created_at < now() - interval '30 minutes'),
    'calls', (select count(*) from public.lead_activities a join l on l.id = a.lead_id where a.kind in ('call_in', 'call_out')),
    'missed_calls', (select count(*) from public.lead_activities a join l on l.id = a.lead_id where a.kind = 'missed_call'),
    'whatsapp', (select count(*) from public.lead_activities a join l on l.id = a.lead_id where a.kind in ('whatsapp_in', 'whatsapp_out')),
    'stages', (select coalesce(jsonb_object_agg(stage, n), '{}'::jsonb) from (select stage, count(*) n from l group by stage) s),
    'by_source', (select coalesce(jsonb_agg(x order by x.leads desc), '[]'::jsonb) from (
        select s.name as source, count(l.id) as leads, count(l.id) filter (where l.stage = 'converted') as converted,
               coalesce((select sum(c.collected - c.refunded) from conv c where c.source_code = s.code), 0) as revenue
          from public.lead_sources s join l on l.source_code = s.code group by s.code, s.name) x),
    'by_branch', (select coalesce(jsonb_agg(x order by x.branch), '[]'::jsonb) from (
        select b.name as branch, count(l.id) as leads, count(l.id) filter (where l.stage = 'converted') as converted,
               coalesce((select sum(c.collected - c.refunded) from conv c where c.branch_id = b.id), 0) as revenue
          from public.branches b join l on l.branch_id = b.id group by b.id, b.name) x),
    'by_campaign', (select coalesce(jsonb_agg(x order by x.revenue desc), '[]'::jsonb) from (
        select cp.name as campaign, cp.channel, cp.spend, count(l.id) as leads, count(l.id) filter (where l.stage = 'converted') as converted,
               coalesce((select sum(c.collected - c.refunded) from conv c where c.campaign_id = cp.id), 0) as revenue
          from public.campaigns cp join l on l.campaign_id = cp.id group by cp.id, cp.name, cp.channel, cp.spend) x),
    'lost_reasons', (select coalesce(jsonb_agg(x order by x.n desc), '[]'::jsonb) from (
        select coalesce(lost_reason, 'Opted out') as reason, count(*) as n from l where stage in ('lost', 'not_interested', 'opted_out') group by 1) x)
  )
$$;

-- =====================================================================
-- Row-level security: read through policies, change only through the functions above
-- =====================================================================
alter table public.comm_settings          enable row level security;
alter table public.lead_sources           enable row level security;
alter table public.leads                  enable row level security;
alter table public.lead_activities        enable row level security;
alter table public.followup_tasks         enable row level security;
alter table public.communication_consents enable row level security;
alter table public.contact_suppression    enable row level security;
alter table public.lead_conversions       enable row level security;

create policy comm_settings_read on public.comm_settings for select to authenticated
  using (org_id = (select private.current_org_id()) and (select private.current_app_role()) in ('owner', 'manager', 'receptionist'));
create policy lead_sources_read on public.lead_sources for select to authenticated
  using (org_id = (select private.current_org_id()));
-- Owner: every lead. Manager and receptionist: their branches' leads. Others: none.
create policy leads_read on public.leads for select to authenticated
  using (org_id = (select private.current_org_id()) and (
    (select private.current_app_role()) = 'owner'
    or ((select private.current_app_role()) in ('manager', 'receptionist') and branch_id = any ((select private.accessible_branch_ids())::uuid[]))));
create policy lead_activities_read on public.lead_activities for select to authenticated
  using (lead_id in (select id from public.leads));
create policy followups_read on public.followup_tasks for select to authenticated
  using (lead_id in (select id from public.leads));
create policy consents_read on public.communication_consents for select to authenticated
  using (org_id = (select private.current_org_id()) and (select private.current_app_role()) in ('owner', 'manager', 'receptionist'));
create policy suppression_read on public.contact_suppression for select to authenticated
  using (org_id = (select private.current_org_id()) and (select private.current_app_role()) in ('owner', 'manager', 'receptionist'));
create policy conversions_read on public.lead_conversions for select to authenticated
  using (lead_id in (select id from public.leads));

revoke all on public.comm_settings, public.lead_sources, public.leads, public.lead_activities, public.followup_tasks,
  public.communication_consents, public.contact_suppression, public.lead_conversions from anon;
revoke insert, update, delete on public.comm_settings, public.lead_sources, public.leads, public.lead_activities, public.followup_tasks,
  public.communication_consents, public.contact_suppression, public.lead_conversions from authenticated;
grant select on public.comm_settings, public.lead_sources, public.leads, public.lead_activities, public.followup_tasks,
  public.communication_consents, public.contact_suppression, public.lead_conversions to authenticated;
revoke usage on sequence public.lead_activities_id_seq from anon, authenticated;

revoke all on function private.normalise_phone(text), private.crm_role_ok(), private.score_lead(public.leads), private.rescore(uuid),
  private.lead_log(uuid, text, text, jsonb), private.default_assignee(uuid, uuid), private.require_lead(uuid),
  private.comm_block_reason(uuid, text, text, boolean) from public, anon;
grant execute on function private.lead_open(text) to authenticated;
revoke execute on function public.create_lead(jsonb), public.move_lead(uuid, text, text, text, text, timestamptz), public.assign_lead(uuid, uuid),
  public.log_lead_activity(uuid, text, text, boolean, text), public.schedule_followup(uuid, timestamptz, text, text),
  public.complete_followup(uuid, text, text), public.set_consent(uuid, text, boolean, text), public.attribute_conversions(),
  public.update_comm_settings(time, time, int, numeric), public.sales_overview(date, date, uuid) from public, anon;
grant execute on function public.create_lead(jsonb), public.move_lead(uuid, text, text, text, text, timestamptz), public.assign_lead(uuid, uuid),
  public.log_lead_activity(uuid, text, text, boolean, text), public.schedule_followup(uuid, timestamptz, text, text),
  public.complete_followup(uuid, text, text), public.set_consent(uuid, text, boolean, text), public.attribute_conversions(),
  public.update_comm_settings(time, time, int, numeric), public.sales_overview(date, date, uuid) to authenticated;
