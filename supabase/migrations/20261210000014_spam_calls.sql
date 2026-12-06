-- =====================================================================
-- Spam and unwanted calls
--   * Staff mark a number as spam: it goes on a blocked list (separate from customer opt-outs),
--     its open leads close as spam, follow-ups are cancelled, and later calls are logged only.
--   * The app never blocks automatically. It flags "possible spam" for a person to decide:
--     140-series telemarketer numbers, non-mobile numbers, 3+ rings in 10 minutes from an unknown
--     number, and two unanswered callbacks with nothing else known about the caller.
--   * Spam leads are left out of enquiry, response and conversion figures.
-- =====================================================================

create table public.spam_numbers (
  org_id      uuid not null references public.organisations(id),
  phone       text not null check (phone ~ '^[0-9]{3,15}$'),   -- digits as received; mobiles in 10-digit form
  reason      text not null,
  marked_by   uuid references public.profiles(id),
  marked_at   timestamptz not null default now(),
  primary key (org_id, phone)
);

alter table public.leads add column if not exists is_spam boolean not null default false;
alter table public.leads add column if not exists spam_flags text[] not null default '{}';
alter table public.missed_call_events add column if not exists spam_flags text[] not null default '{}';
alter table public.missed_call_events drop constraint if exists missed_call_events_outcome_check;
alter table public.missed_call_events add constraint missed_call_events_outcome_check
  check (outcome in ('callback_scheduled', 'merged', 'suppressed', 'invalid_number', 'resolved', 'escalated', 'blocked_spam'));

-- Digits of a number in the form used for the blocked list: a 10-digit mobile, else the bare digits
create or replace function private.phone_key(p text) returns text
language sql immutable as $$
  select coalesce(private.normalise_phone(p),
                  nullif(regexp_replace(regexp_replace(coalesce(p, ''), '\D', '', 'g'), '^(91|0)(?=\d{10}$)', ''), ''))
$$;

create or replace function private.is_blocked(p_org uuid, p_phone text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.spam_numbers where org_id = p_org and phone = private.phone_key(p_phone))
$$;

-- Reasons a call looks unwanted. Signals only; a person decides.
create or replace function private.spam_signals(p_org uuid, p_phone text, p_at timestamptz) returns text[]
language plpgsql stable security definer set search_path = public as $$
declare v_key text := private.phone_key(p_phone); v_out text[] := '{}'; v_rings int;
begin
  if v_key is null then return array['No caller number']; end if;
  if v_key ~ '^140[0-9]{7}$' then v_out := v_out || 'Telemarketing number (140 series)'::text; end if;
  if private.normalise_phone(p_phone) is null then v_out := v_out || 'Not an Indian mobile number'::text; end if;
  select count(*) into v_rings from public.missed_call_events
   where org_id = p_org and from_phone = v_key and called_at between p_at - interval '10 minutes' and p_at;
  if v_rings >= 2 and not exists (select 1 from public.customers where org_id = p_org and phone = v_key) then
    v_out := v_out || ('Rang ' || (v_rings + 1) || ' times in 10 minutes')::text;
  end if;
  return v_out;
end $$;

-- Lead-level signal: two unanswered callbacks and nothing known about what they want
create or replace function private.refresh_lead_spam_flags(p_lead uuid) returns void
language plpgsql security definer set search_path = public as $$
declare l public.leads; v_flags text[]; v_unanswered int;
begin
  select * into l from public.leads where id = p_lead;
  if not found or l.is_spam then return; end if;
  v_flags := array(select x from unnest(l.spam_flags) x where x <> 'Two callbacks unanswered, nothing known about the caller');
  select count(*) into v_unanswered from public.lead_activities
   where lead_id = p_lead and kind = 'call_out' and (details->>'reached')::boolean is false;
  if v_unanswered >= 2 and l.customer_id is null and l.service_category is null
     and not exists (select 1 from public.lead_activities a where a.lead_id = p_lead and a.kind in ('call_in', 'whatsapp_in'))
     and l.last_contact_at is null and l.source_code in ('missed_call', 'call_in') then
    v_flags := v_flags || 'Two callbacks unanswered, nothing known about the caller'::text;
  end if;
  update public.leads set spam_flags = v_flags where id = p_lead and spam_flags is distinct from v_flags;
end $$;

-- =====================================================================
-- Staff actions
-- =====================================================================
-- Blocks a number (from a lead, a missed call or typed in) and closes its open leads as spam.
create or replace function public.mark_spam(p_phone text, p_reason text, p_lead uuid default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v_key text; l public.leads; v_n int := 0;
begin
  perform private.crm_role_ok();
  if p_lead is not null then
    l := private.require_lead(p_lead);
    v_key := l.phone;
  else
    v_key := private.phone_key(p_phone);
  end if;
  if v_key is null then raise exception 'Enter the number to block'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'Say why it is spam (for example: telemarketing, wrong number, abusive)'; end if;
  -- Paying customers are never blocked by accident
  if exists (select 1 from public.customers c join public.invoices i on i.customer_id = c.id
              where c.org_id = v_org and c.phone = v_key and i.status = 'paid') then
    raise exception 'This number belongs to a paying customer; use opt-out instead if they asked not to be contacted';
  end if;
  -- Others' branch leads with the number: a manager or receptionist may block only from their own branches' leads
  if private.current_app_role() <> 'owner' and exists (
       select 1 from public.leads x where x.org_id = v_org and x.phone = v_key and private.lead_open(x.stage)
          and not private.has_branch_access(x.branch_id)) then
    raise exception 'This number has open leads at another branch; ask the owner' using errcode = '42501';
  end if;
  insert into public.spam_numbers (org_id, phone, reason, marked_by) values (v_org, v_key, trim(p_reason), auth.uid())
  on conflict (org_id, phone) do update set reason = excluded.reason, marked_by = excluded.marked_by, marked_at = now();
  for l in select * from public.leads where org_id = v_org and phone = v_key and private.lead_open(stage) loop
    update public.leads set stage = 'lost', lost_reason = 'Spam: ' || trim(p_reason), is_spam = true, next_action = null,
           next_action_at = null, closed_at = now(), updated_at = now()
     where id = l.id;
    update public.followup_tasks set status = 'cancelled', outcome = 'Marked as spam' where lead_id = l.id and status = 'open';
    perform private.lead_log(l.id, 'system', 'Marked as spam: ' || trim(p_reason) || '; number blocked');
    v_n := v_n + 1;
  end loop;
  update public.leads set is_spam = true where org_id = v_org and phone = v_key and stage = 'lost' and lost_reason like 'Spam:%';
  perform private.audit(v_org, 'spam.mark', 'spam_number', null, jsonb_build_object('phone', v_key, 'reason', p_reason, 'leads_closed', v_n));
  return jsonb_build_object('phone', v_key, 'leads_closed', v_n);
end $$;

-- Owner or manager only. Leads closed as spam stay closed; a new enquiry starts a new lead.
create or replace function public.unblock_number(p_phone text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v_key text := private.phone_key(p_phone);
begin
  perform private.require_role('owner', 'manager');
  delete from public.spam_numbers where org_id = v_org and phone = v_key;
  if not found then raise exception 'That number is not blocked'; end if;
  update public.leads set is_spam = false where org_id = v_org and phone = v_key;
  perform private.audit(v_org, 'spam.unblock', 'spam_number', null, jsonb_build_object('phone', v_key));
  return jsonb_build_object('phone', v_key, 'unblocked', true);
end $$;

-- Clears the possible-spam warning on a lead after a person has checked it
create or replace function public.clear_spam_flags(p_lead uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare l public.leads := private.require_lead(p_lead);
begin
  update public.leads set spam_flags = '{}' where id = p_lead;
  perform private.lead_log(p_lead, 'system', 'Checked: not spam');
  return jsonb_build_object('id', p_lead);
end $$;

-- =====================================================================
-- Hook the signals into capture and calls
-- =====================================================================
-- Blocked numbers cannot be entered as new leads by hand
create or replace function private.lead_block_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if private.is_blocked(new.org_id, new.phone) then
    raise exception 'This number is blocked as spam; an owner or manager can unblock it in Missed calls';
  end if;
  return new;
end $$;
create trigger leads_block_spam before insert on public.leads for each row execute function private.lead_block_guard();

-- Re-check the unanswered-callback signal whenever a call is logged
create or replace function private.lead_activity_spam_check() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.kind in ('call_out', 'call_in', 'whatsapp_in') then perform private.refresh_lead_spam_flags(new.lead_id); end if;
  return new;
end $$;
create trigger lead_activities_spam_check after insert on public.lead_activities for each row execute function private.lead_activity_spam_check();

-- Missed calls: blocked numbers are logged only; others carry their warning signals onto the lead
create or replace function public.ingest_missed_call(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := private.current_org_id();
  v_phone text := private.normalise_phone(p->>'from_phone');
  v_key text := private.phone_key(p->>'from_phone');
  v_branch uuid := nullif(p->>'branch_id', '')::uuid;
  v_at timestamptz := coalesce(nullif(p->>'called_at', '')::timestamptz, now());
  ev public.missed_call_events; l public.leads; v_lead uuid; v_task uuid; v_due timestamptz; v_outcome text; v jsonb; v_name text;
  v_flags text[];
begin
  perform private.crm_role_ok();
  if coalesce(p->>'provider_call_id', '') = '' then raise exception 'Missing call id'; end if;
  select * into ev from public.missed_call_events
   where org_id = v_org and provider = coalesce(nullif(p->>'provider', ''), 'simulated') and provider_call_id = p->>'provider_call_id';
  if found then return jsonb_build_object('id', ev.id, 'outcome', ev.outcome, 'lead_id', ev.lead_id, 'replay', true); end if;
  if v_branch is not null then perform private.require_branch(v_branch); end if;
  v_flags := private.spam_signals(v_org, p->>'from_phone', v_at);

  if v_key is not null and private.is_blocked(v_org, v_key) then
    v_outcome := 'blocked_spam';
  elsif v_phone is null then
    v_outcome := 'invalid_number';
  elsif exists (select 1 from public.contact_suppression where org_id = v_org and phone = v_phone) then
    v_outcome := 'suppressed';
  else
    select * into l from public.leads where org_id = v_org and phone = v_phone and private.lead_open(stage)
     order by updated_at desc limit 1;
    if found then
      v_lead := l.id;
      update public.leads set inbound_replies = inbound_replies + 1, updated_at = now() where id = l.id;
      perform private.lead_log(l.id, 'missed_call', 'Missed call at ' || to_char(v_at at time zone 'Asia/Kolkata', 'DD Mon HH24:MI'));
    else
      select full_name into v_name from public.customers where org_id = v_org and phone = v_phone;
      v := public.create_lead(jsonb_build_object('full_name', coalesce(v_name, 'Caller ' || right(v_phone, 4)), 'phone', v_phone,
             'branch_id', v_branch, 'source_code', 'missed_call', 'note', 'Created from a missed call'));
      v_lead := (v->>'id')::uuid;
      update public.followup_tasks set status = 'cancelled', outcome = 'Replaced by missed-call callback' where lead_id = v_lead and status = 'open';
      perform private.lead_log(v_lead, 'missed_call', 'Missed call at ' || to_char(v_at at time zone 'Asia/Kolkata', 'DD Mon HH24:MI'));
    end if;
    if cardinality(v_flags) > 0 then
      update public.leads set spam_flags = array(select distinct unnest(spam_flags || v_flags)) where id = v_lead;
    end if;
    select t.id into v_task from public.followup_tasks t join public.leads x on x.id = t.lead_id
     where x.org_id = v_org and x.phone = v_phone and t.kind = 'callback' and t.status = 'open' limit 1;
    if v_task is not null then
      v_outcome := 'merged';
      if cardinality(v_flags) > 0 then
        update public.followup_tasks set note = 'Return missed call — possible spam: ' || array_to_string(v_flags, '; ') where id = v_task;
      end if;
    else
      v_due := private.next_call_time(v_org, greatest(v_at, now()) + interval '5 minutes');
      insert into public.followup_tasks (org_id, lead_id, branch_id, kind, due_at, assigned_to, note)
      select v_org, v_lead, coalesce(branch_id, v_branch), 'callback', v_due, assigned_to,
             case when cardinality(v_flags) > 0 then 'Return missed call — possible spam: ' || array_to_string(v_flags, '; ') else 'Return missed call' end
        from public.leads where id = v_lead
      returning id into v_task;
      update public.leads set next_action = 'Return missed call', next_action_at = v_due,
             stage = case when stage = 'new' then 'callback_requested' else stage end where id = v_lead;
      v_outcome := 'callback_scheduled';
    end if;
    perform private.rescore(v_lead);
  end if;
  insert into public.missed_call_events (org_id, provider, provider_call_id, from_phone, branch_id, called_at, lead_id, task_id, outcome,
                                         callback_at, is_demo, spam_flags)
  values (v_org, coalesce(nullif(p->>'provider', ''), 'simulated'), p->>'provider_call_id',
          coalesce(v_key, left(regexp_replace(coalesce(p->>'from_phone', ''), '\D', '', 'g'), 15), 'unknown'),
          v_branch, v_at, v_lead, v_task, v_outcome, v_due, coalesce((p->>'demo')::boolean, false), v_flags)
  returning * into ev;
  perform private.audit(v_org, 'missed_call.ingest', 'missed_call', ev.id, jsonb_build_object('outcome', v_outcome, 'flags', v_flags));
  return jsonb_build_object('id', ev.id, 'outcome', v_outcome, 'lead_id', v_lead, 'task_id', v_task, 'callback_at', v_due, 'spam_flags', v_flags);
end $$;

-- =====================================================================
-- Figures without spam
-- =====================================================================
create or replace function public.sales_overview(p_from date, p_to date, p_branch uuid default null) returns jsonb
language sql stable security invoker set search_path = public as $$
  with allx as (
    select * from public.leads
     where private.ist_date(created_at) between p_from and p_to and (p_branch is null or branch_id = p_branch)
  ), l as (
    select * from allx where not is_spam
  ), conv as (
    select c.* from public.lead_conversions c join l on l.id = c.lead_id
  ), first_touch as (
    select a.lead_id, min(a.created_at) as at from public.lead_activities a join l on l.id = a.lead_id
     where a.kind in ('call_out', 'call_in', 'whatsapp_out', 'whatsapp_in') group by a.lead_id
  )
  select jsonb_build_object(
    'leads', (select count(*) from l),
    'spam', (select count(*) from allx where is_spam),
    'possible_spam', (select count(*) from l where cardinality(spam_flags) > 0 and private.lead_open(stage)),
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
-- Access
-- =====================================================================
alter table public.spam_numbers enable row level security;
create policy spam_numbers_read on public.spam_numbers for select to authenticated
  using (org_id = (select private.current_org_id()) and (select private.current_app_role()) in ('owner', 'manager', 'receptionist'));
revoke all on public.spam_numbers from anon;
revoke insert, update, delete on public.spam_numbers from authenticated;
grant select on public.spam_numbers to authenticated;

revoke all on function private.phone_key(text), private.is_blocked(uuid, text), private.spam_signals(uuid, text, timestamptz),
  private.refresh_lead_spam_flags(uuid), private.lead_block_guard(), private.lead_activity_spam_check() from public, anon;
revoke execute on function public.mark_spam(text, text, uuid), public.unblock_number(text), public.clear_spam_flags(uuid) from public, anon;
grant execute on function public.mark_spam(text, text, uuid), public.unblock_number(text), public.clear_spam_flags(uuid) to authenticated;
