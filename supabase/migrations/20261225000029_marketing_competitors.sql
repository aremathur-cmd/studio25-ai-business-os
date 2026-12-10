-- =====================================================================
-- Milestone 6: Marketing (campaign workflow, content calendar) and competitor intelligence
-- Nothing here publishes or spends: drafts are approved by the owner, publishing stays a person's action
-- (the published link is recorded afterwards). Competitor observations need a public source and a date
-- and may not claim private revenue, profit or budgets.
-- =====================================================================

-- ---------- Campaign workflow ----------
alter table public.campaigns
  add column if not exists brief        text check (length(brief) <= 2000),
  add column if not exists offer        text check (length(offer) <= 300),
  add column if not exists audience     text check (length(audience) <= 300),
  add column if not exists landing_url  text check (landing_url is null or landing_url ~ '^https://[^\s]+$'),
  add column if not exists review_note  text,
  add column if not exists created_by   uuid references public.profiles(id),
  add column if not exists approved_by  uuid references public.profiles(id),
  add column if not exists approved_at  timestamptz,
  add column if not exists updated_at   timestamptz not null default now();

create or replace function private.campaign_channel_ok(p text) returns boolean language sql immutable as $$
  select p in ('Instagram', 'Facebook', 'Meta Ads', 'Google Ads', 'Google Business Profile', 'WhatsApp', 'Website', 'YouTube', 'Offline')
$$;

-- Owner: any campaign. Manager: drafts for their own branch only.
create or replace function public.save_campaign(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := private.current_org_id(); v_role text := private.current_app_role(); c public.campaigns;
  v_id uuid := nullif(p->>'id', '')::uuid; v_branch uuid := nullif(p->>'branch_id', '')::uuid; v_code text;
  v_start date := nullif(p->>'start_date', '')::date; v_end date := nullif(p->>'end_date', '')::date;
  v_budget numeric := coalesce(nullif(p->>'budget', '')::numeric, 0);
begin
  perform private.require_role('owner', 'manager');
  if length(trim(coalesce(p->>'name', ''))) not between 3 and 120 then raise exception 'Give the campaign a name (3–120 characters)'; end if;
  if not private.campaign_channel_ok(p->>'channel') then raise exception 'Choose a channel'; end if;
  if length(trim(coalesce(p->>'objective', ''))) not between 3 and 200 then raise exception 'Say what the campaign should achieve'; end if;
  if v_budget < 0 or v_budget > 5000000 then raise exception 'Budget must be between 0 and 50 lakh'; end if;
  if v_start is not null and v_end is not null and v_end < v_start then raise exception 'The end date is before the start date'; end if;
  if v_branch is not null then perform private.require_branch(v_branch); end if;
  if v_role = 'manager' and v_branch is null then raise exception 'Managers plan campaigns for their own branch; the owner plans all-branch ones'; end if;
  if nullif(p->>'landing_url', '') is not null and p->>'landing_url' !~ '^https://[^\s]+$' then raise exception 'The landing page must be an https:// link'; end if;

  if v_id is null then
    select 'CMP-' || lpad((coalesce(max(nullif(regexp_replace(code, '\D', '', 'g'), '')::int), 0) + 1)::text, 2, '0') into v_code
      from public.campaigns where org_id = v_org and code ~ '^CMP-\d+$';
    insert into public.campaigns (org_id, code, name, channel, branch_id, objective, status, start_date, end_date, budget,
                                  brief, offer, audience, landing_url, created_by)
    values (v_org, v_code, trim(p->>'name'), p->>'channel', v_branch, trim(p->>'objective'), 'draft', v_start, v_end, v_budget,
            nullif(trim(p->>'brief'), ''), nullif(trim(p->>'offer'), ''), nullif(trim(p->>'audience'), ''), nullif(p->>'landing_url', ''), auth.uid())
    returning * into c;
  else
    select * into c from public.campaigns where id = v_id and org_id = v_org for update;
    if not found then raise exception 'Campaign not found'; end if;
    if c.status not in ('draft', 'awaiting_approval') then raise exception 'Only drafts can be edited. Approved and live campaigns keep what was approved'; end if;
    if v_role = 'manager' and (c.branch_id is null or not private.has_branch_access(c.branch_id) or c.status <> 'draft') then
      raise exception 'Managers can edit their own branch''s drafts only';
    end if;
    update public.campaigns set name = trim(p->>'name'), channel = p->>'channel', branch_id = v_branch, objective = trim(p->>'objective'),
           start_date = v_start, end_date = v_end, budget = v_budget, brief = nullif(trim(p->>'brief'), ''), offer = nullif(trim(p->>'offer'), ''),
           audience = nullif(trim(p->>'audience'), ''), landing_url = nullif(p->>'landing_url', ''),
           status = 'draft', review_note = null, updated_at = now()   -- any change goes back to draft
     where id = c.id returning * into c;
  end if;
  perform private.audit(v_org, 'campaign.save', 'campaigns', c.id, jsonb_build_object('code', c.code, 'budget', c.budget));
  return jsonb_build_object('id', c.id, 'code', c.code, 'status', c.status);
end $$;

create or replace function public.campaign_action(p_id uuid, p_action text, p_note text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v_role text := private.current_app_role(); c public.campaigns; v_new text;
begin
  perform private.require_role('owner', 'manager');
  select * into c from public.campaigns where id = p_id and org_id = v_org for update;
  if not found then raise exception 'Campaign not found'; end if;
  if v_role = 'manager' and (c.branch_id is null or not private.has_branch_access(c.branch_id) or p_action <> 'submit') then
    raise exception 'permission denied: only the owner can do that';
  end if;
  if p_action = 'submit' then
    if c.status <> 'draft' then raise exception 'Only drafts can be sent for approval'; end if;
    if c.start_date is null or c.end_date is null then raise exception 'Add start and end dates first'; end if;
    if c.channel in ('Meta Ads', 'Google Ads') and c.budget <= 0 then raise exception 'Paid ads need a budget'; end if;
    v_new := 'awaiting_approval';
  elsif p_action = 'approve' then
    if c.status <> 'awaiting_approval' then raise exception 'Only campaigns waiting for approval can be approved'; end if;
    if c.end_date < private.ist_date(now()) then raise exception 'The end date has passed; change the dates first'; end if;
    v_new := 'approved';
  elsif p_action = 'reject' then
    if c.status <> 'awaiting_approval' then raise exception 'Only campaigns waiting for approval can be sent back'; end if;
    if nullif(trim(p_note), '') is null then raise exception 'Say what to change'; end if;
    v_new := 'draft';
  elsif p_action = 'go_live' then
    if c.status <> 'approved' then raise exception 'Approve the campaign first'; end if;
    v_new := 'live';
  elsif p_action = 'complete' then
    if c.status not in ('live', 'approved') then raise exception 'Only live campaigns can be completed'; end if;
    v_new := 'completed';
  elsif p_action = 'withdraw' then
    if c.status not in ('approved', 'awaiting_approval') then raise exception 'Only approved or waiting campaigns can be withdrawn'; end if;
    v_new := 'draft';
  else
    raise exception 'Unknown action';
  end if;
  update public.campaigns set status = v_new, updated_at = now(),
         review_note = case when p_action in ('reject', 'withdraw') then nullif(trim(p_note), '') when p_action = 'submit' then null else review_note end,
         approved_by = case when p_action = 'approve' then auth.uid() when v_new = 'draft' then null else approved_by end,
         approved_at = case when p_action = 'approve' then now() when v_new = 'draft' then null else approved_at end
   where id = c.id;
  perform private.audit(v_org, 'campaign.' || p_action, 'campaigns', c.id, jsonb_build_object('code', c.code, 'from', c.status, 'to', v_new, 'note', p_note));
  return jsonb_build_object('id', c.id, 'status', v_new);
end $$;

-- ---------- Content calendar ----------
create table public.content_posts (
  id              uuid primary key default gen_random_uuid(),
  org_id          uuid not null references public.organisations(id),
  campaign_id     uuid references public.campaigns(id),
  branch_id       uuid references public.branches(id),            -- null = brand-wide
  channel         text not null check (channel in ('instagram', 'facebook', 'google_business', 'whatsapp_status', 'youtube', 'website')),
  format          text not null check (format in ('reel', 'post', 'carousel', 'story', 'offer_post', 'short', 'blog')),
  planned_for     date not null,
  title           text not null check (length(trim(title)) between 3 and 120),
  caption         text check (length(caption) <= 2200),
  script          text check (length(script) <= 4000),
  hashtags        text check (length(hashtags) <= 500),
  asset_url       text check (asset_url is null or asset_url ~ '^https://[^\s]+$'),
  language        text not null default 'en' check (language in ('en', 'hi', 'both')),
  status          text not null default 'draft' check (status in ('idea', 'draft', 'awaiting_approval', 'approved', 'published', 'skipped')),
  review_note     text,
  published_url   text check (published_url is null or published_url ~ '^https://[^\s]+$'),
  published_on    date,
  reach           int check (reach >= 0),
  engagement      int check (engagement >= 0),
  enquiries       int check (enquiries >= 0),
  is_demo         boolean not null default false,
  created_by      uuid references public.profiles(id),
  approved_by     uuid references public.profiles(id),
  approved_at     timestamptz,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now()
);
create index content_posts_date_idx on public.content_posts (org_id, planned_for);

create or replace function public.save_content(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := private.current_org_id(); v_role text := private.current_app_role(); c public.content_posts;
  v_id uuid := nullif(p->>'id', '')::uuid; v_branch uuid := nullif(p->>'branch_id', '')::uuid;
  v_camp uuid := nullif(p->>'campaign_id', '')::uuid; v_date date := nullif(p->>'planned_for', '')::date;
  v_status text := case when p->>'status' = 'idea' then 'idea' else 'draft' end;
begin
  perform private.require_role('owner', 'manager');
  if v_date is null then raise exception 'Choose the day it should go out'; end if;
  if v_date < private.ist_date(now()) - 1 or v_date > private.ist_date(now()) + 180 then raise exception 'Plan up to six months ahead'; end if;
  if v_branch is not null then perform private.require_branch(v_branch); end if;
  if v_role = 'manager' and v_branch is null then raise exception 'Managers plan posts for their own branch'; end if;
  if v_camp is not null and not exists (select 1 from public.campaigns where id = v_camp and org_id = v_org and status <> 'completed') then
    raise exception 'Campaign not found or already completed';
  end if;
  if nullif(p->>'asset_url', '') is not null and p->>'asset_url' !~ '^https://[^\s]+$' then raise exception 'The asset link must be https://'; end if;
  if v_id is not null then
    select * into c from public.content_posts where id = v_id and org_id = v_org for update;
    if not found then raise exception 'Post not found'; end if;
    if c.status in ('published', 'skipped') then raise exception 'Published or skipped posts cannot be edited'; end if;
    if v_role = 'manager' and (c.branch_id is null or not private.has_branch_access(c.branch_id) or c.status not in ('idea', 'draft')) then
      raise exception 'Managers can edit their own branch''s drafts only';
    end if;
  end if;
  insert into public.content_posts as cp (id, org_id, campaign_id, branch_id, channel, format, planned_for, title, caption, script, hashtags,
                                          asset_url, language, status, created_by)
  values (coalesce(v_id, gen_random_uuid()), v_org, v_camp, v_branch, p->>'channel', p->>'format', v_date, trim(coalesce(p->>'title', '')),
          nullif(trim(p->>'caption'), ''), nullif(trim(p->>'script'), ''), nullif(trim(p->>'hashtags'), ''), nullif(p->>'asset_url', ''),
          coalesce(nullif(p->>'language', ''), 'en'), v_status, auth.uid())
  on conflict (id) do update set campaign_id = excluded.campaign_id, branch_id = excluded.branch_id, channel = excluded.channel,
     format = excluded.format, planned_for = excluded.planned_for, title = excluded.title, caption = excluded.caption, script = excluded.script,
     hashtags = excluded.hashtags, asset_url = excluded.asset_url, language = excluded.language,
     status = excluded.status, review_note = null, approved_by = null, approved_at = null, updated_at = now()   -- edits need approval again
  returning * into c;
  perform private.audit(v_org, 'content.save', 'content_posts', c.id, jsonb_build_object('title', c.title, 'date', c.planned_for));
  return jsonb_build_object('id', c.id, 'status', c.status);
exception when check_violation then
  raise exception 'Check the post: title 3–120 characters, caption up to 2,200, script up to 4,000, and a valid channel and format';
end $$;

create or replace function public.content_action(p_id uuid, p_action text, p_note text default null, p_url text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v_role text := private.current_app_role(); c public.content_posts; v_new text;
begin
  perform private.require_role('owner', 'manager');
  select * into c from public.content_posts where id = p_id and org_id = v_org for update;
  if not found then raise exception 'Post not found'; end if;
  if v_role = 'manager' and (c.branch_id is null or not private.has_branch_access(c.branch_id) or p_action not in ('submit', 'publish')) then
    raise exception 'permission denied: only the owner can do that';
  end if;
  if p_action = 'submit' then
    if c.status not in ('idea', 'draft') then raise exception 'Only drafts can be sent for approval'; end if;
    if c.caption is null and c.script is null then raise exception 'Write the caption or the script first'; end if;
    v_new := 'awaiting_approval';
  elsif p_action = 'approve' then
    if c.status <> 'awaiting_approval' then raise exception 'Only posts waiting for approval can be approved'; end if;
    v_new := 'approved';
  elsif p_action = 'reject' then
    if c.status <> 'awaiting_approval' then raise exception 'Only posts waiting for approval can be sent back'; end if;
    if nullif(trim(p_note), '') is null then raise exception 'Say what to change'; end if;
    v_new := 'draft';
  elsif p_action = 'publish' then
    if c.status <> 'approved' then raise exception 'Only approved posts can be marked published'; end if;
    if coalesce(p_url, '') !~ '^https://[^\s]+$' then raise exception 'Paste the link to the published post (https://…)'; end if;
    v_new := 'published';
  elsif p_action = 'skip' then
    if c.status = 'published' then raise exception 'Already published'; end if;
    v_new := 'skipped';
  elsif p_action = 'reopen' then
    if c.status <> 'skipped' then raise exception 'Only skipped posts can be reopened'; end if;
    v_new := 'draft';
  else
    raise exception 'Unknown action';
  end if;
  update public.content_posts set status = v_new, updated_at = now(),
         review_note = case when p_action in ('reject', 'skip') then nullif(trim(p_note), '') when p_action = 'submit' then null else review_note end,
         approved_by = case when p_action = 'approve' then auth.uid() when v_new in ('draft', 'skipped') then null else approved_by end,
         approved_at = case when p_action = 'approve' then now() when v_new in ('draft', 'skipped') then null else approved_at end,
         published_url = case when p_action = 'publish' then p_url else published_url end,
         published_on = case when p_action = 'publish' then private.ist_date(now()) else published_on end
   where id = c.id;
  perform private.audit(v_org, 'content.' || p_action, 'content_posts', c.id, jsonb_build_object('title', c.title, 'to', v_new, 'note', p_note));
  return jsonb_build_object('id', c.id, 'status', v_new);
end $$;

create or replace function public.record_content_results(p_id uuid, p_reach int, p_engagement int, p_enquiries int) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); c public.content_posts;
begin
  perform private.require_role('owner', 'manager');
  select * into c from public.content_posts where id = p_id and org_id = v_org for update;
  if not found then raise exception 'Post not found'; end if;
  if c.status <> 'published' then raise exception 'Record results after the post is published'; end if;
  if c.branch_id is not null then perform private.require_branch(c.branch_id);
  elsif private.current_app_role() <> 'owner' then raise exception 'permission denied'; end if;
  if least(coalesce(p_reach, 0), coalesce(p_engagement, 0), coalesce(p_enquiries, 0)) < 0 then raise exception 'Numbers cannot be negative'; end if;
  update public.content_posts set reach = p_reach, engagement = p_engagement, enquiries = p_enquiries, updated_at = now() where id = c.id;
  return jsonb_build_object('id', c.id);
end $$;

-- ---------- Competitors ----------
alter table public.competitors
  add column if not exists is_demo       boolean not null default false,
  add column if not exists website       text check (website is null or website ~ '^https://[^\s]+$'),
  add column if not exists instagram     text check (instagram is null or instagram ~ '^[A-Za-z0-9._]{1,30}$'),
  add column if not exists maps_url      text check (maps_url is null or maps_url ~ '^https://[^\s]+$'),
  add column if not exists notes         text check (length(notes) <= 1000),
  add column if not exists active        boolean not null default true,
  add column if not exists added_by      uuid references public.profiles(id),
  add column if not exists created_at    timestamptz not null default now();
update public.competitors set is_demo = true where name like '%(fictional)%';
alter table public.competitors alter column distance_km drop not null;

alter table public.competitor_observations
  add column if not exists kind           text not null default 'other'
    check (kind in ('offer', 'price', 'new_service', 'reviews', 'content', 'ad', 'opening', 'other')),
  add column if not exists source_url     text check (source_url is null or source_url ~ '^https://[^\s]+$'),
  add column if not exists response_status text not null default 'open' check (response_status in ('open', 'acted', 'ignored')),
  add column if not exists response_note  text,
  add column if not exists recorded_by    uuid references public.profiles(id),
  add column if not exists created_at     timestamptz not null default now();

create table public.competitor_prices (
  id             uuid primary key default gen_random_uuid(),
  org_id         uuid not null references public.organisations(id),
  competitor_id  uuid not null references public.competitors(id),
  service_id     uuid not null references public.services(id),        -- our closest equivalent
  their_service  text not null check (length(trim(their_service)) between 2 and 120),
  price          numeric(12,2) not null check (price > 0 and price < 1000000),
  observed_on    date not null,
  source_url     text not null check (source_url ~ '^https://[^\s]+$'),
  recorded_by    uuid references public.profiles(id),
  created_at     timestamptz not null default now()
);
create index competitor_prices_service_idx on public.competitor_prices (org_id, service_id, observed_on);

-- Statements about a competitor's private finances cannot be verified from public sources
create or replace function private.private_claim(p text) returns boolean language sql immutable as $$
  select coalesce(p, '') ~* '\m(revenue|turnover|profits?|margins?|sales figures?|ad budget|marketing budget|salar(y|ies)|earn(s|ing|ings)?)\M'
$$;

create or replace function public.save_competitor(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := private.current_org_id(); v_id uuid := nullif(p->>'id', '')::uuid; v_branch uuid := nullif(p->>'nearest_branch', '')::uuid;
  v_code text; c public.competitors; v_ig text := nullif(regexp_replace(coalesce(p->>'instagram', ''), '^@|^https://(www\.)?instagram\.com/|/$', '', 'g'), '');
begin
  perform private.require_role('owner', 'manager');
  if length(trim(coalesce(p->>'name', ''))) not between 2 and 120 then raise exception 'Enter the salon''s name'; end if;
  if v_branch is null then raise exception 'Choose the branch it competes with'; end if;
  perform private.require_branch(v_branch);
  if coalesce(p->>'price_tier', '') not in ('Budget', 'Mid', 'Premium', 'Luxury') then raise exception 'Choose a price tier'; end if;
  if private.private_claim(p->>'notes') then raise exception 'Keep to what is public: no figures for their revenue, profit or budgets'; end if;
  if v_id is null then
    select 'CMP-S' || lpad((coalesce(max(nullif(regexp_replace(code, '\D', '', 'g'), '')::int), 0) + 1)::text, 2, '0') into v_code
      from public.competitors where org_id = v_org;
    insert into public.competitors (org_id, code, name, nearest_branch, distance_km, price_tier, rating, review_count, specialities,
                                    website, instagram, maps_url, notes, added_by)
    values (v_org, v_code, trim(p->>'name'), v_branch, nullif(p->>'distance_km', '')::numeric, p->>'price_tier',
            nullif(p->>'rating', '')::numeric, nullif(p->>'review_count', '')::int,
            coalesce((select array_agg(trim(x)) from unnest(string_to_array(coalesce(p->>'specialities', ''), ',')) x where trim(x) <> ''), '{}'),
            nullif(p->>'website', ''), v_ig, nullif(p->>'maps_url', ''), nullif(trim(p->>'notes'), ''), auth.uid())
    returning * into c;
  else
    select * into c from public.competitors where id = v_id and org_id = v_org for update;
    if not found then raise exception 'Competitor not found'; end if;
    perform private.require_branch(c.nearest_branch);
    update public.competitors set name = trim(p->>'name'), nearest_branch = v_branch, distance_km = nullif(p->>'distance_km', '')::numeric,
           price_tier = p->>'price_tier', rating = nullif(p->>'rating', '')::numeric, review_count = nullif(p->>'review_count', '')::int,
           specialities = coalesce((select array_agg(trim(x)) from unnest(string_to_array(coalesce(p->>'specialities', ''), ',')) x where trim(x) <> ''), '{}'),
           website = nullif(p->>'website', ''), instagram = v_ig, maps_url = nullif(p->>'maps_url', ''), notes = nullif(trim(p->>'notes'), ''),
           active = coalesce((p->>'active')::boolean, true)
     where id = c.id returning * into c;
  end if;
  perform private.audit(v_org, 'competitor.save', 'competitors', c.id, jsonb_build_object('name', c.name));
  return jsonb_build_object('id', c.id, 'code', c.code);
exception
  when check_violation then raise exception 'Check the links (https://), Instagram handle, rating (0–5) and distance';
  when invalid_text_representation then raise exception 'Distance, rating and review count must be numbers';
end $$;

create or replace function public.add_competitor_observation(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); c public.competitors; v_id uuid; v_on date := nullif(p->>'observed_on', '')::date;
begin
  perform private.require_role('owner', 'manager');
  select * into c from public.competitors where id = nullif(p->>'competitor_id', '')::uuid and org_id = v_org;
  if not found then raise exception 'Competitor not found'; end if;
  perform private.require_branch(c.nearest_branch);
  if v_on is null or v_on > private.ist_date(now()) or v_on < private.ist_date(now()) - 365 then raise exception 'Give the date you saw it (within the last year)'; end if;
  if length(trim(coalesce(p->>'observation', ''))) not between 10 and 600 then raise exception 'Describe what you saw (10–600 characters)'; end if;
  if coalesce(p->>'source_url', '') !~ '^https://[^\s]+$' then raise exception 'Add the public link where you saw it (https://…)'; end if;
  if private.private_claim(p->>'observation') or private.private_claim(p->>'suggested_response') then
    raise exception 'Keep to what is public: no figures for their revenue, profit, salaries or budgets';
  end if;
  insert into public.competitor_observations (competitor_id, observed_on, channel, observation, suggested_response, source, kind, source_url, recorded_by)
  values (c.id, v_on, coalesce(nullif(trim(p->>'channel'), ''), 'Other'), trim(p->>'observation'), nullif(trim(p->>'suggested_response'), ''),
          'Public source', coalesce(nullif(p->>'kind', ''), 'other'), p->>'source_url', auth.uid())
  returning id into v_id;
  perform private.audit(v_org, 'competitor.observation', 'competitor_observations', v_id, jsonb_build_object('competitor', c.name));
  return jsonb_build_object('id', v_id);
exception when check_violation then raise exception 'Choose what kind of observation it is';
end $$;

create or replace function public.set_observation_response(p_id uuid, p_status text, p_note text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); o record;
begin
  perform private.require_role('owner');
  select ob.id into o from public.competitor_observations ob join public.competitors c on c.id = ob.competitor_id
   where ob.id = p_id and c.org_id = v_org;
  if not found then raise exception 'Observation not found'; end if;
  if p_status not in ('open', 'acted', 'ignored') then raise exception 'Unknown status'; end if;
  update public.competitor_observations set response_status = p_status, response_note = nullif(trim(p_note), '') where id = p_id;
  return jsonb_build_object('id', p_id, 'status', p_status);
end $$;

create or replace function public.add_competitor_price(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); c public.competitors; v_id uuid; v_on date := nullif(p->>'observed_on', '')::date;
begin
  perform private.require_role('owner', 'manager');
  select * into c from public.competitors where id = nullif(p->>'competitor_id', '')::uuid and org_id = v_org;
  if not found then raise exception 'Competitor not found'; end if;
  perform private.require_branch(c.nearest_branch);
  if not exists (select 1 from public.services where id = nullif(p->>'service_id', '')::uuid and org_id = v_org) then raise exception 'Choose our matching service'; end if;
  if v_on is null or v_on > private.ist_date(now()) or v_on < private.ist_date(now()) - 365 then raise exception 'Give the date the price was seen (within the last year)'; end if;
  insert into public.competitor_prices (org_id, competitor_id, service_id, their_service, price, observed_on, source_url, recorded_by)
  values (v_org, c.id, (p->>'service_id')::uuid, trim(coalesce(p->>'their_service', '')), (p->>'price')::numeric, v_on, p->>'source_url', auth.uid())
  returning id into v_id;
  perform private.audit(v_org, 'competitor.price', 'competitor_prices', v_id, jsonb_build_object('competitor', c.name, 'price', p->>'price'));
  return jsonb_build_object('id', v_id);
exception
  when check_violation then raise exception 'Check the price (above zero), their service name and the public link (https://…)';
  when invalid_text_representation then raise exception 'The price must be a number';
end $$;

-- Our list price against prices seen at competitors near the chosen branch (latest per competitor and service, last 180 days)
create or replace function public.price_comparison(p_branch uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := private.current_org_id();
begin
  perform private.require_role('owner', 'manager');
  if p_branch is not null then perform private.require_branch(p_branch);
  elsif private.current_app_role() <> 'owner' then raise exception 'Choose your branch'; end if;
  return coalesce((select jsonb_agg(x order by x->>'category', x->>'service') from (
    select jsonb_build_object('service_id', s.id, 'service', s.name, 'category', sc.name, 'our_price', s.base_price,
             'seen', count(*), 'min', min(lp.price), 'max', max(lp.price),
             'median', percentile_cont(0.5) within group (order by lp.price),
             'gap_pct', round(100 * (s.base_price - percentile_cont(0.5) within group (order by lp.price)) / nullif(percentile_cont(0.5) within group (order by lp.price), 0)),
             'quotes', jsonb_agg(jsonb_build_object('competitor', lp.competitor, 'their_service', lp.their_service, 'price', lp.price,
                                                    'observed_on', lp.observed_on, 'source_url', lp.source_url) order by lp.price)) x
      from (select distinct on (cp.competitor_id, cp.service_id) cp.*, c.name competitor
              from public.competitor_prices cp join public.competitors c on c.id = cp.competitor_id
             where cp.org_id = v_org and c.active and cp.observed_on > private.ist_date(now()) - 180
               and (p_branch is null or c.nearest_branch = p_branch)
             order by cp.competitor_id, cp.service_id, cp.observed_on desc, cp.created_at desc) lp
      join public.services s on s.id = lp.service_id join public.service_categories sc on sc.id = s.category_id
     group by s.id, s.name, sc.name, s.base_price) q), '[]'::jsonb);
end $$;

create or replace function public.marketing_overview() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v_today date := private.ist_date(now()); v_owner boolean;
begin
  perform private.require_role('owner', 'manager');
  v_owner := private.current_app_role() = 'owner';
  return jsonb_build_object(
    'campaigns_waiting', (select count(*) from public.campaigns where org_id = v_org and status = 'awaiting_approval'
                            and (v_owner or (branch_id is not null and private.has_branch_access(branch_id)))),
    'campaigns_live', (select count(*) from public.campaigns where org_id = v_org and status = 'live'
                            and (v_owner or branch_id is null or private.has_branch_access(branch_id))),
    'posts_waiting', (select count(*) from public.content_posts where org_id = v_org and status = 'awaiting_approval'
                            and (v_owner or (branch_id is not null and private.has_branch_access(branch_id)))),
    'posts_next_7', (select count(*) from public.content_posts where org_id = v_org and status in ('approved', 'awaiting_approval', 'draft', 'idea')
                            and planned_for between v_today and v_today + 6 and (v_owner or branch_id is null or private.has_branch_access(branch_id))),
    'posts_overdue', (select count(*) from public.content_posts where org_id = v_org and status = 'approved' and planned_for < v_today
                            and (v_owner or branch_id is null or private.has_branch_access(branch_id))),
    'published_30', (select count(*) from public.content_posts where org_id = v_org and status = 'published' and published_on > v_today - 30
                            and (v_owner or branch_id is null or private.has_branch_access(branch_id))),
    'observations_open', (select count(*) from public.competitor_observations o join public.competitors c on c.id = o.competitor_id
                            where c.org_id = v_org and o.response_status = 'open' and o.observed_on > v_today - 60
                              and (v_owner or private.has_branch_access(c.nearest_branch))));
end $$;

-- ---------- Demo content plan (clearly marked; the owner can skip or edit) ----------
insert into public.content_posts (org_id, campaign_id, branch_id, channel, format, planned_for, title, caption, hashtags, language, status, is_demo)
select o.id, null, null, v.ch, v.fmt, (now() at time zone 'Asia/Kolkata')::date + v.d, v.t, v.cap, v.tags, v.lang, v.st, true
  from public.organisations o, (values
    ('instagram', 'reel', 1, 'Winter hair rescue: before / after', 'Dry winter hair? Our 45-minute hydration ritual brings the shine back. Book at your nearest Studio 25.', '#studio25salons #noidasalon #winterhaircare', 'en', 'awaiting_approval'),
    ('google_business', 'offer_post', 2, 'Weekday colour offer', 'Global colour on weekdays, with a free toner. Tuesday to Thursday, all branches.', null, 'en', 'draft'),
    ('instagram', 'carousel', 4, 'Party looks for the new year', '5 looks our artists are booking for 31st night. Which one is you?', '#newyearlook #noidamakeup #studio25salons', 'en', 'idea'),
    ('whatsapp_status', 'story', 5, 'Bridal trial slots this week', 'Kuch hi bridal trial slots bache hain is hafte. Reply karke book karein.', null, 'hi', 'draft'),
    ('facebook', 'post', 7, 'Meet the team: colour experts', 'The people behind your favourite colour. Say hello to our colour team.', null, 'en', 'idea')
  ) v(ch, fmt, d, t, cap, tags, lang, st)
 where not exists (select 1 from public.content_posts cp where cp.org_id = o.id);

-- ---------- Access ----------
drop policy if exists campaign_read on public.campaigns;
create policy campaign_read on public.campaigns for select to authenticated
  using (org_id = private.current_org_id() and (private.current_app_role() in ('owner', 'accountant')
         or (private.current_app_role() = 'manager' and (branch_id is null or private.has_branch_access(branch_id)))));
drop policy if exists competitor_read on public.competitors;
create policy competitor_read on public.competitors for select to authenticated
  using (org_id = private.current_org_id() and (private.current_app_role() = 'owner'
         or (private.current_app_role() = 'manager' and private.has_branch_access(nearest_branch))));
alter table public.content_posts enable row level security;
alter table public.competitor_prices enable row level security;
create policy content_read on public.content_posts for select to authenticated
  using (org_id = private.current_org_id() and (private.current_app_role() = 'owner'
         or (private.current_app_role() = 'manager' and (branch_id is null or private.has_branch_access(branch_id)))));
create policy competitor_price_read on public.competitor_prices for select to authenticated
  using (exists (select 1 from public.competitors c where c.id = competitor_id));
revoke all on public.content_posts, public.competitor_prices from anon, authenticated;
grant select on public.content_posts, public.competitor_prices to authenticated;

revoke all on function private.campaign_channel_ok(text), private.private_claim(text) from public, anon, authenticated;
revoke all on function public.save_campaign(jsonb), public.campaign_action(uuid, text, text), public.save_content(jsonb),
  public.content_action(uuid, text, text, text), public.record_content_results(uuid, int, int, int), public.save_competitor(jsonb),
  public.add_competitor_observation(jsonb), public.set_observation_response(uuid, text, text), public.add_competitor_price(jsonb),
  public.price_comparison(uuid), public.marketing_overview() from public, anon;
grant execute on function public.save_campaign(jsonb), public.campaign_action(uuid, text, text), public.save_content(jsonb),
  public.content_action(uuid, text, text, text), public.record_content_results(uuid, int, int, int), public.save_competitor(jsonb),
  public.add_competitor_observation(jsonb), public.set_observation_response(uuid, text, text), public.add_competitor_price(jsonb),
  public.price_comparison(uuid), public.marketing_overview() to authenticated;
