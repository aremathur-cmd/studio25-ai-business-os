-- =====================================================================
-- Sales Phase F: conversion analytics and campaign attribution
--   * campaign_spend: spend by campaign and day (entered, pasted as CSV, or imported later from the ad
--     platforms through n8n). campaigns.spend stays as the running total for the other screens.
--   * attribution_report: cost per lead, cost per paying customer, ROAS, conversion rates and time to convert
--     by campaign, source and branch, a funnel and a weekly trend, for any period. Revenue is what was
--     collected on the converting invoice, less voided (refunded) invoices.
--   * attribution_leads: the lead-level rows behind the report, for the CSV export (no phone numbers).
--   Owner and accountant only. Leads are counted by the day they enquired (cohort); spend by the day it was spent.
--   Also: an opted-out WhatsApp conversation no longer shows as "waiting for a reply".
-- =====================================================================

create table public.campaign_spend (
  id           uuid primary key default gen_random_uuid(),
  org_id       uuid not null references public.organisations(id),
  campaign_id  uuid not null references public.campaigns(id) on delete cascade,
  spend_date   date not null,
  amount       numeric(12,2) not null check (amount >= 0 and amount <= 1000000),
  clicks       int check (clicks >= 0),
  impressions  int check (impressions >= 0),
  source       text not null default 'manual' check (source in ('manual', 'csv', 'import', 'demo')),
  entered_by   uuid references public.profiles(id),
  updated_at   timestamptz not null default now(),
  unique (campaign_id, spend_date)
);
create index campaign_spend_date on public.campaign_spend (org_id, spend_date);

-- Keeps the campaign's running total in step with its daily spend
create or replace function private.sync_campaign_spend(p_campaign uuid) returns void
language sql security definer set search_path = public as $$
  update public.campaigns set spend = coalesce((select sum(amount) from public.campaign_spend where campaign_id = p_campaign), 0)
   where id = p_campaign
$$;

-- One day's spend for one campaign (replaces that day's figure). Owner or accountant.
create or replace function public.record_campaign_spend(p_campaign uuid, p_date date, p_amount numeric,
                                                        p_clicks int default null, p_impressions int default null,
                                                        p_source text default 'manual') returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); c public.campaigns;
begin
  perform private.require_role('owner', 'accountant');
  select * into c from public.campaigns where id = p_campaign and org_id = v_org;
  if not found then raise exception 'Campaign not found'; end if;
  if p_date is null or p_date > private.ist_date(now()) then raise exception 'Spend can only be recorded for today or earlier'; end if;
  if p_date < private.ist_date(now()) - 730 then raise exception 'That date is more than two years ago'; end if;
  if p_amount is null or p_amount < 0 or p_amount > 1000000 then raise exception 'Enter an amount between ₹0 and ₹10,00,000'; end if;
  if c.start_date is not null and p_date < c.start_date - 7 then
    raise exception 'That date is before the campaign started (%)', to_char(c.start_date, 'DD Mon YYYY');
  end if;
  if p_source not in ('manual', 'csv', 'import') then raise exception 'Unknown source'; end if;
  insert into public.campaign_spend (org_id, campaign_id, spend_date, amount, clicks, impressions, source, entered_by)
  values (v_org, p_campaign, p_date, round(p_amount, 2), p_clicks, p_impressions, p_source, auth.uid())
  on conflict (campaign_id, spend_date) do update set amount = excluded.amount, clicks = excluded.clicks,
     impressions = excluded.impressions, source = excluded.source, entered_by = excluded.entered_by, updated_at = now();
  perform private.sync_campaign_spend(p_campaign);
  perform private.audit(v_org, 'campaign_spend.record', 'campaign', p_campaign,
    jsonb_build_object('date', p_date, 'amount', p_amount, 'source', p_source));
  return jsonb_build_object('campaign', c.code, 'date', p_date, 'amount', round(p_amount, 2));
end $$;

-- Many rows at once: [{campaign: "CMP-18", date: "2026-11-02", amount: 1200, clicks?: 85, impressions?: 4100}, …]
-- Good rows are saved; each bad row is reported with its line number and reason.
create or replace function public.import_campaign_spend(p_rows jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); r jsonb; i int := 0; v_ok int := 0; v_err jsonb := '[]'::jsonb; v_id uuid;
begin
  perform private.require_role('owner', 'accountant');
  if jsonb_typeof(p_rows) <> 'array' then raise exception 'Send a list of rows'; end if;
  if jsonb_array_length(p_rows) = 0 then raise exception 'No rows to import'; end if;
  if jsonb_array_length(p_rows) > 1000 then raise exception 'Import at most 1,000 rows at a time'; end if;
  for r in select value from jsonb_array_elements(p_rows) loop
    i := i + 1;
    begin
      select id into v_id from public.campaigns where org_id = v_org and upper(code) = upper(trim(r->>'campaign'));
      if v_id is null then raise exception 'Unknown campaign code "%"', coalesce(r->>'campaign', ''); end if;
      -- Only YYYY-MM-DD: 07/12/2026 could be 7 December or 12 July
      if coalesce(r->>'date', '') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then raise exception 'Date must be YYYY-MM-DD, e.g. 2026-12-07'; end if;
      perform public.record_campaign_spend(v_id, (r->>'date')::date, (r->>'amount')::numeric,
        nullif(r->>'clicks', '')::int, nullif(r->>'impressions', '')::int, 'csv');
      v_ok := v_ok + 1;
    exception when others then
      v_err := v_err || jsonb_build_object('line', i, 'error',
        case when sqlstate in ('22007', '22008') then 'Date must be a real date in YYYY-MM-DD'
             when sqlstate = '22P02' then 'Amount, clicks and impressions must be numbers'
             else sqlerrm end);
    end;
  end loop;
  return jsonb_build_object('imported', v_ok, 'errors', v_err);
end $$;

-- ---------------------------------------------------------------------
-- The report
-- ---------------------------------------------------------------------
create or replace function public.attribution_report(p_from date, p_to date, p_branch uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v jsonb;
begin
  perform private.require_role('owner', 'accountant');
  if p_from is null or p_to is null or p_to < p_from then raise exception 'Choose a valid period'; end if;
  if p_to - p_from > 400 then raise exception 'Choose a period of at most 400 days'; end if;

  with l as (
    select x.*, private.ist_date(x.created_at) as day from public.leads x
     where x.org_id = v_org and private.ist_date(x.created_at) between p_from and p_to
       and (p_branch is null or x.branch_id = p_branch)
  ), lc as (
    select l.*, c.business_date as won_on, coalesce(c.collected, 0) - coalesce(c.refunded, 0) as net, coalesce(c.refunded, 0) as refunded,
           c.id is not null as won,
           l.stage in ('appointment_booked', 'appointment_confirmed', 'visited', 'service_completed', 'converted', 'no_show') or c.id is not null as booked,
           (l.last_contact_at is not null or l.stage not in ('new', 'contact_attempted', 'unreachable')) as reached
      from l left join public.lead_conversions c on c.lead_id = l.id
  ), sp as (
    select s.campaign_id, sum(s.amount) as spend, sum(s.clicks) as clicks, sum(s.impressions) as impressions
      from public.campaign_spend s join public.campaigns c on c.id = s.campaign_id
     where s.org_id = v_org and s.spend_date between p_from and p_to
       and (p_branch is null or c.branch_id = p_branch)
     group by s.campaign_id
  ), camp as (
    select c.id, c.code, c.name, c.channel, c.status, c.branch_id,
           coalesce(sp.spend, 0) as spend, sp.clicks, sp.impressions,
           count(lc.id) as leads, count(lc.id) filter (where lc.reached) as reached,
           count(lc.id) filter (where lc.booked) as booked, count(lc.id) filter (where lc.won) as won,
           coalesce(sum(lc.net), 0) as revenue, coalesce(sum(lc.refunded), 0) as refunded,
           round(avg(lc.won_on - lc.day) filter (where lc.won), 1) as days_to_convert
      from public.campaigns c
      left join sp on sp.campaign_id = c.id
      left join lc on lc.campaign_id = c.id
     where c.org_id = v_org
     group by c.id, c.code, c.name, c.channel, c.status, c.branch_id, sp.spend, sp.clicks, sp.impressions
    having coalesce(sp.spend, 0) > 0 or count(lc.id) > 0
  ), tot as (
    select (select coalesce(sum(spend), 0) from sp) as spend,
           count(*) as leads, count(*) filter (where reached) as reached, count(*) filter (where booked) as booked,
           count(*) filter (where won) as won, coalesce(sum(net), 0) as revenue, coalesce(sum(refunded), 0) as refunded,
           count(*) filter (where campaign_id is not null) as campaign_leads,
           count(*) filter (where campaign_id is not null and won) as campaign_won,
           coalesce(sum(net) filter (where campaign_id is not null), 0) as campaign_revenue,
           count(*) filter (where campaign_id is null and source_code in (select code from public.lead_sources where org_id = v_org and kind = 'paid')) as paid_untagged,
           round(avg(won_on - day) filter (where won), 1) as days_to_convert
      from lc
  )
  select jsonb_build_object(
    'period', jsonb_build_object('from', p_from, 'to', p_to, 'branch', p_branch),
    'totals', (select jsonb_build_object(
        'spend', t.spend, 'leads', t.leads, 'reached', t.reached, 'booked', t.booked, 'won', t.won,
        'revenue', t.revenue, 'refunded', t.refunded, 'days_to_convert', t.days_to_convert,
        'campaign_leads', t.campaign_leads, 'campaign_won', t.campaign_won, 'campaign_revenue', t.campaign_revenue,
        'paid_untagged', t.paid_untagged,
        -- cost ratios use only campaign-tagged leads, the ones the spend can have produced
        'cost_per_lead', case when t.campaign_leads > 0 and t.spend > 0 then round(t.spend / t.campaign_leads) end,
        'cost_per_customer', case when t.campaign_won > 0 and t.spend > 0 then round(t.spend / t.campaign_won) end,
        'roas', case when t.spend > 0 then round(t.campaign_revenue / t.spend, 2) end,
        'conversion_pct', case when t.leads > 0 then round(100.0 * t.won / t.leads, 1) end) from tot t),
    'campaigns', coalesce((select jsonb_agg(jsonb_build_object(
        'code', code, 'name', name, 'channel', channel, 'status', status, 'spend', spend, 'clicks', clicks, 'impressions', impressions,
        'leads', leads, 'reached', reached, 'booked', booked, 'won', won, 'revenue', revenue, 'refunded', refunded,
        'days_to_convert', days_to_convert,
        'cost_per_lead', case when leads > 0 and spend > 0 then round(spend / leads) end,
        'cost_per_customer', case when won > 0 and spend > 0 then round(spend / won) end,
        'roas', case when spend > 0 then round(revenue / spend, 2) end,
        'conversion_pct', case when leads > 0 then round(100.0 * won / leads, 1) end)
        order by revenue desc, spend desc) from camp), '[]'::jsonb),
    'sources', coalesce((select jsonb_agg(x order by x.leads desc) from (
        select s.code, s.name, s.kind, count(lc.id) as leads, count(lc.id) filter (where lc.reached) as reached,
               count(lc.id) filter (where lc.booked) as booked, count(lc.id) filter (where lc.won) as won,
               coalesce(sum(lc.net), 0) as revenue,
               round(100.0 * count(lc.id) filter (where lc.won) / nullif(count(lc.id), 0), 1) as conversion_pct
          from lc join public.lead_sources s on s.org_id = v_org and s.code = lc.source_code
         group by s.code, s.name, s.kind) x), '[]'::jsonb),
    'branches', coalesce((select jsonb_agg(x order by x.revenue desc) from (
        select coalesce(b.name, 'No branch') as name, count(lc.id) as leads, count(lc.id) filter (where lc.booked) as booked,
               count(lc.id) filter (where lc.won) as won, coalesce(sum(lc.net), 0) as revenue,
               round(100.0 * count(lc.id) filter (where lc.won) / nullif(count(lc.id), 0), 1) as conversion_pct
          from lc left join public.branches b on b.id = lc.branch_id
         group by b.name) x), '[]'::jsonb),
    'weeks', coalesce((select jsonb_agg(x order by x.week) from (
        select w.week,
               (select count(*) from lc where date_trunc('week', lc.day)::date = w.week) as leads,
               (select count(*) from lc where lc.won and date_trunc('week', lc.day)::date = w.week) as won,
               (select coalesce(sum(lc.net), 0) from lc where date_trunc('week', lc.day)::date = w.week) as revenue,
               (select coalesce(sum(s.amount), 0) from public.campaign_spend s join public.campaigns c on c.id = s.campaign_id
                 where s.org_id = v_org and s.spend_date between p_from and p_to and date_trunc('week', s.spend_date)::date = w.week
                   and (p_branch is null or c.branch_id = p_branch)) as spend
          from (select generate_series(date_trunc('week', p_from), date_trunc('week', p_to), interval '1 week')::date as week) w) x), '[]'::jsonb),
    'lost_reasons', coalesce((select jsonb_agg(x order by x.n desc) from (
        select coalesce(nullif(trim(lost_reason), ''), case stage when 'opted_out' then 'Opted out' else 'No reason given' end) as reason, count(*) as n
          from lc where stage in ('lost', 'not_interested', 'opted_out') group by 1) x), '[]'::jsonb),
    'shared_spend_note', case when p_branch is not null then
        (select coalesce(sum(s.amount), 0) from public.campaign_spend s join public.campaigns c on c.id = s.campaign_id
          where s.org_id = v_org and s.spend_date between p_from and p_to and c.branch_id is null) end
  ) into v from tot;
  return v;
end $$;

-- Lead-level rows behind the report, for export. No phone numbers or names: lead number only.
create or replace function public.attribution_leads(p_from date, p_to date, p_branch uuid default null)
returns table (lead_no text, enquired date, source text, campaign text, branch text, service text, stage text,
               converted_on date, days_to_convert int, revenue numeric, refunded numeric)
language plpgsql stable security definer set search_path = public as $$
begin
  perform private.require_role('owner', 'accountant');
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 400 then raise exception 'Choose a valid period'; end if;
  return query
    select l.lead_no, private.ist_date(l.created_at), s.name, cp.code || ' ' || cp.name, b.name,
           coalesce(l.service_interest, l.service_category), l.stage, c.business_date,
           (c.business_date - private.ist_date(l.created_at))::int,
           coalesce(c.collected, 0) - coalesce(c.refunded, 0), coalesce(c.refunded, 0)
      from public.leads l
      left join public.lead_sources s on s.org_id = l.org_id and s.code = l.source_code
      left join public.campaigns cp on cp.id = l.campaign_id
      left join public.branches b on b.id = l.branch_id
      left join public.lead_conversions c on c.lead_id = l.id
     where l.org_id = private.current_org_id() and private.ist_date(l.created_at) between p_from and p_to
       and (p_branch is null or l.branch_id = p_branch)
     order by l.created_at;
end $$;

-- ---------------------------------------------------------------------
-- Demo data: spread each demo campaign's existing total evenly over its run (marked 'demo')
-- ---------------------------------------------------------------------
insert into public.campaign_spend (org_id, campaign_id, spend_date, amount, source)
select c.org_id, c.id, d::date,
       case when d::date = least(coalesce(c.end_date, current_date), current_date)
            then c.spend - round(c.spend / n, 2) * (n - 1) else round(c.spend / n, 2) end,
       'demo'
  from public.campaigns c
  cross join lateral (select greatest(least(coalesce(c.end_date, current_date), current_date) - c.start_date + 1, 1) as n) k
  cross join lateral generate_series(c.start_date, least(coalesce(c.end_date, current_date), current_date), interval '1 day') d
 where c.spend > 0 and c.start_date is not null and c.start_date <= current_date
on conflict (campaign_id, spend_date) do nothing;

-- ---------------------------------------------------------------------
-- WhatsApp: an opt-out is not a message waiting for a reply
-- ---------------------------------------------------------------------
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
  update public.wa_threads set last_in_at = now(), last_message_at = now(),
         last_preview = case when v_stop then 'Opted out (STOP)' else left(v_body, 120) end,
         unread = unread + 1, status = 'open', name = coalesce(name, nullif(trim(p->>'name'), '')) where id = t.id;
  if v_stop then
    insert into public.communication_consents (org_id, phone, channel, granted, source)
    select p_org, v_phone, c, false, 'whatsapp STOP' from unnest(array['whatsapp', 'marketing']) c
     where v_phone ~ '^[6-9][0-9]{9}$'
    on conflict (org_id, phone, channel) do update set granted = false, source = 'whatsapp STOP', recorded_at = now();
  end if;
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

create or replace function public.wa_summary() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'open', count(*) filter (where t.status = 'open'),
    'unread', coalesce(sum(t.unread) filter (where t.status = 'open'), 0),
    'unanswered', count(*) filter (where t.status = 'open' and t.last_in_at is not null
        and coalesce(t.last_preview, '') <> 'Opted out (STOP)' and not exists (
        select 1 from public.wa_messages m where m.thread_id = t.id and m.direction = 'out' and m.created_at > t.last_in_at)),
    'window_open', count(*) filter (where t.last_in_at > now() - interval '24 hours'))
  from public.wa_threads t
  where t.org_id = private.current_org_id()
    and private.current_app_role() in ('owner', 'manager', 'receptionist')
    and (private.current_app_role() = 'owner' or t.branch_id is null or private.has_branch_access(t.branch_id))
$$;

-- Conversations whose latest customer message was STOP
update public.wa_threads t set last_preview = 'Opted out (STOP)'
 where exists (select 1 from public.wa_messages m where m.thread_id = t.id and m.direction = 'in' and m.purpose = 'opt_out'
                 and m.created_at = (select max(created_at) from public.wa_messages x where x.thread_id = t.id))
;

-- ---------------------------------------------------------------------
-- Access
-- ---------------------------------------------------------------------
alter table public.campaign_spend enable row level security;
create policy campaign_spend_read on public.campaign_spend for select to authenticated
  using (org_id = (select private.current_org_id()) and (select private.current_app_role()) in ('owner', 'accountant'));
revoke all on public.campaign_spend from anon, authenticated;
grant select on public.campaign_spend to authenticated;

revoke all on function private.sync_campaign_spend(uuid) from public, anon, authenticated;
revoke all on function public.record_campaign_spend(uuid, date, numeric, int, int, text), public.import_campaign_spend(jsonb),
  public.attribution_report(date, date, uuid), public.attribution_leads(date, date, uuid) from public, anon;
grant execute on function public.record_campaign_spend(uuid, date, numeric, int, int, text), public.import_campaign_spend(jsonb),
  public.attribution_report(date, date, uuid), public.attribution_leads(date, date, uuid) to authenticated;

-- The accountant records spend, so sees the campaign list too (marketing screens stay owner-only)
drop policy if exists campaign_read on public.campaigns;
create policy campaign_read on public.campaigns for select to authenticated
  using (org_id = private.current_org_id() and private.current_app_role() in ('owner', 'accountant'));
