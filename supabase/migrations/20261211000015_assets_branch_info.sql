-- =====================================================================
-- Sales Phase C: digital asset library and branch information
--   * branch_profiles: address, landmark, map and review links, phone, WhatsApp, email, parking, directions.
--     Owner edits any branch; a manager edits their own. Every link is https and entered by a person.
--   * marketing_assets: portfolios, reels, brochures, price lists, offers, social and review links.
--     Draft -> approved (owner) -> retired. Only approved assets inside their validity dates can be shared.
--   * share_asset: staff share one approved asset with a lead. Nothing is sent from the server: it
--     returns the message text for the staff member's own WhatsApp and records it on the lead's timeline.
-- =====================================================================

create table public.branch_profiles (
  branch_id    uuid primary key references public.branches(id),
  org_id       uuid not null references public.organisations(id),
  address      text,
  landmark     text,
  maps_url     text check (maps_url is null or maps_url ~ '^https://'),
  review_url   text check (review_url is null or review_url ~ '^https://'),
  phone        text check (phone is null or phone ~ '^[0-9]{10}$'),
  whatsapp     text check (whatsapp is null or whatsapp ~ '^[0-9]{10}$'),
  email        text check (email is null or email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  hours_note   text,
  parking      text,
  directions   text,
  source       text,                      -- where the details came from, e.g. 'studio25salons.com/contact-us'
  verified_at  timestamptz,               -- owner confirmed the details are current
  updated_by   uuid references public.profiles(id),
  updated_at   timestamptz not null default now()
);

create table public.marketing_assets (
  id               uuid primary key default gen_random_uuid(),
  org_id           uuid not null references public.organisations(id),
  branch_id        uuid references public.branches(id),          -- null = every branch
  kind             text not null check (kind in ('portfolio', 'reel', 'brochure', 'price_list', 'offer', 'social', 'review', 'website', 'other')),
  title            text not null check (length(trim(title)) between 2 and 120),
  url              text not null check (url ~ '^https://[^\s]+$'),
  service_category text,                                         -- service_categories.code, null = general
  language         text not null default 'en' check (language in ('en', 'hi', 'both')),
  share_text       text check (length(share_text) <= 500),       -- short line staff send with the link
  valid_from       date,
  valid_to         date,
  status           text not null default 'draft' check (status in ('draft', 'approved', 'retired')),
  source           text,
  notes            text,
  share_count      int not null default 0,
  is_demo          boolean not null default false,
  created_by       uuid references public.profiles(id),
  created_at       timestamptz not null default now(),
  approved_by      uuid references public.profiles(id),
  approved_at      timestamptz,
  updated_at       timestamptz not null default now(),
  check (valid_to is null or valid_from is null or valid_to >= valid_from),
  check (kind <> 'offer' or valid_to is not null)                 -- an offer must say when it ends
);
create unique index marketing_assets_url_once on public.marketing_assets (org_id, coalesce(branch_id, '00000000-0000-0000-0000-000000000000'::uuid), url)
  where status <> 'retired';
create index marketing_assets_lookup on public.marketing_assets (org_id, status, kind);

-- Usable right now: approved and inside its dates (IST)
create or replace function private.asset_live(a public.marketing_assets) returns boolean
language sql stable as $$
  select a.status = 'approved'
     and (a.valid_from is null or a.valid_from <= private.ist_date(now()))
     and (a.valid_to is null or a.valid_to >= private.ist_date(now()))
$$;

create or replace function private.clean_url(p text) returns text
language plpgsql immutable as $$
declare v text := nullif(trim(p), '');
begin
  if v is null then return null; end if;
  if v !~ '^https://[^\s]+$' then raise exception 'Links must start with https:// (got %)', left(v, 60); end if;
  return v;
end $$;

create or replace function private.clean_mobile(p text, p_label text) returns text
language plpgsql immutable as $$
declare v text := nullif(trim(coalesce(p, '')), '');
begin
  if v is null then return null; end if;
  v := private.normalise_phone(v);
  if v is null then raise exception '% must be a 10-digit Indian mobile number', p_label; end if;
  return v;
end $$;

-- =====================================================================
-- Branch information
-- =====================================================================
create or replace function public.save_branch_profile(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_branch uuid := (p->>'branch_id')::uuid; v_org uuid := private.current_org_id();
begin
  perform private.require_branch_role(v_branch, 'owner', 'manager');
  insert into public.branch_profiles (branch_id, org_id, address, landmark, maps_url, review_url, phone, whatsapp, email,
                                      hours_note, parking, directions, source, verified_at, updated_by, updated_at)
  values (v_branch, v_org, nullif(trim(p->>'address'), ''), nullif(trim(p->>'landmark'), ''), private.clean_url(p->>'maps_url'),
          private.clean_url(p->>'review_url'), private.clean_mobile(p->>'phone', 'Phone'), private.clean_mobile(p->>'whatsapp', 'WhatsApp'),
          nullif(lower(trim(p->>'email')), ''), nullif(trim(p->>'hours_note'), ''), nullif(trim(p->>'parking'), ''),
          nullif(trim(p->>'directions'), ''), 'Entered in the app',
          case when private.current_app_role() = 'owner' then now() end, auth.uid(), now())
  on conflict (branch_id) do update set
    address = excluded.address, landmark = excluded.landmark, maps_url = excluded.maps_url, review_url = excluded.review_url,
    phone = excluded.phone, whatsapp = excluded.whatsapp, email = excluded.email, hours_note = excluded.hours_note,
    parking = excluded.parking, directions = excluded.directions, source = excluded.source,
    -- a manager's edit needs the owner to confirm again
    verified_at = excluded.verified_at, updated_by = excluded.updated_by, updated_at = now();
  perform private.audit(v_org, 'branch_profile.save', 'branch', v_branch, p - 'branch_id');
  return jsonb_build_object('branch_id', v_branch, 'verified', private.current_app_role() = 'owner');
end $$;

-- =====================================================================
-- Asset library
-- =====================================================================
-- Owner or manager adds or edits. A manager's asset is always a draft for their own branch.
-- Changing the link or dates of an approved asset sends it back to draft unless the owner does it.
create or replace function public.save_asset(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := private.current_org_id(); v_role text := private.current_app_role()::text;
  v_id uuid := nullif(p->>'id', '')::uuid; v_branch uuid := nullif(p->>'branch_id', '')::uuid;
  a public.marketing_assets; v_url text := private.clean_url(p->>'url');
  v_from date := nullif(p->>'valid_from', '')::date; v_to date := nullif(p->>'valid_to', '')::date;
  v_cat text := nullif(p->>'service_category', ''); v_status text;
begin
  perform private.require_role('owner', 'manager');
  if v_url is null then raise exception 'Enter the link'; end if;
  if v_role <> 'owner' then
    if v_branch is null then raise exception 'Choose your branch; only the owner adds assets for every branch' using errcode = '42501'; end if;
    perform private.require_branch(v_branch);
  elsif v_branch is not null then
    perform private.require_branch(v_branch);
  end if;
  if v_cat is not null and not exists (select 1 from public.service_categories where org_id = v_org and code = v_cat) then
    raise exception 'Unknown service category';
  end if;
  if v_to is not null and v_to < private.ist_date(now()) then raise exception 'The end date is already past'; end if;

  if v_id is null then
    v_status := case when v_role = 'owner' and coalesce((p->>'approve')::boolean, false) then 'approved' else 'draft' end;
    insert into public.marketing_assets (org_id, branch_id, kind, title, url, service_category, language, share_text, valid_from, valid_to,
                                         status, source, notes, created_by, approved_by, approved_at)
    values (v_org, v_branch, p->>'kind', trim(p->>'title'), v_url, v_cat, coalesce(nullif(p->>'language', ''), 'en'),
            nullif(trim(p->>'share_text'), ''), v_from, v_to, v_status, coalesce(nullif(trim(p->>'source'), ''), 'Entered in the app'),
            nullif(trim(p->>'notes'), ''), auth.uid(),
            case when v_status = 'approved' then auth.uid() end, case when v_status = 'approved' then now() end)
    returning * into a;
  else
    select * into a from public.marketing_assets where id = v_id and org_id = v_org for update;
    if not found then raise exception 'Asset not found'; end if;
    if a.status = 'retired' then raise exception 'This asset is retired; add a new one instead'; end if;
    if v_role <> 'owner' and (a.branch_id is null or not private.has_branch_access(a.branch_id)) then
      raise exception 'Only the owner can change this asset' using errcode = '42501';
    end if;
    update public.marketing_assets set
      branch_id = v_branch, kind = p->>'kind', title = trim(p->>'title'), url = v_url, service_category = v_cat,
      language = coalesce(nullif(p->>'language', ''), 'en'), share_text = nullif(trim(p->>'share_text'), ''),
      valid_from = v_from, valid_to = v_to, notes = nullif(trim(p->>'notes'), ''), updated_at = now(),
      status = case when v_role = 'owner' then
                      case when coalesce((p->>'approve')::boolean, false) then 'approved' else a.status end
                    when a.url is distinct from v_url or a.valid_from is distinct from v_from or a.valid_to is distinct from v_to
                      or a.branch_id is distinct from v_branch then 'draft'
                    else a.status end
     where id = v_id returning * into a;
    if a.status = 'approved' and a.approved_at is null or (v_role = 'owner' and coalesce((p->>'approve')::boolean, false)) then
      update public.marketing_assets set approved_by = auth.uid(), approved_at = now() where id = v_id returning * into a;
    end if;
  end if;
  perform private.audit(v_org, 'asset.save', 'marketing_asset', a.id, jsonb_build_object('status', a.status, 'url', a.url));
  return jsonb_build_object('id', a.id, 'status', a.status);
end $$;

-- Owner approves, or retires (also allowed for a manager on their own branch's assets)
create or replace function public.set_asset_status(p_id uuid, p_status text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); a public.marketing_assets;
begin
  perform private.require_role('owner', 'manager');
  select * into a from public.marketing_assets where id = p_id and org_id = v_org for update;
  if not found then raise exception 'Asset not found'; end if;
  if p_status = 'approved' then
    perform private.require_role('owner');
    if a.status = 'retired' then raise exception 'A retired asset cannot be approved; add it again'; end if;
    if a.valid_to is not null and a.valid_to < private.ist_date(now()) then raise exception 'This asset has expired; change its dates first'; end if;
    update public.marketing_assets set status = 'approved', approved_by = auth.uid(), approved_at = now(), updated_at = now() where id = p_id;
  elsif p_status = 'retired' then
    if private.current_app_role() <> 'owner' and (a.branch_id is null or not private.has_branch_access(a.branch_id)) then
      raise exception 'Only the owner can retire this asset' using errcode = '42501';
    end if;
    update public.marketing_assets set status = 'retired', updated_at = now() where id = p_id;
  else
    raise exception 'Unknown status';
  end if;
  perform private.audit(v_org, 'asset.' || p_status, 'marketing_asset', p_id, '{}'::jsonb);
  return jsonb_build_object('id', p_id, 'status', p_status);
end $$;

-- Staff share one approved, current asset with a lead. Returns the message; sends nothing.
create or replace function public.share_asset(p_lead uuid, p_asset uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  l public.leads := private.require_lead(p_lead); a public.marketing_assets; v_msg text; v_wa text;
begin
  perform private.crm_role_ok();
  select * into a from public.marketing_assets where id = p_asset and org_id = l.org_id;
  if not found then raise exception 'Asset not found'; end if;
  if not private.asset_live(a) then
    raise exception 'Only approved assets that are still valid can be shared (this one is %)',
      case when a.status <> 'approved' then a.status when a.valid_to < private.ist_date(now()) then 'expired' else 'not started yet' end;
  end if;
  if a.branch_id is not null and l.branch_id is not null and a.branch_id <> l.branch_id then
    raise exception 'This asset belongs to another branch';
  end if;
  if l.is_spam then raise exception 'This number is blocked as spam'; end if;
  if exists (select 1 from public.contact_suppression where org_id = l.org_id and phone = l.phone) then
    raise exception 'This person asked not to be contacted';
  end if;
  if exists (select 1 from public.communication_consents where org_id = l.org_id and phone = l.phone
              and channel in ('whatsapp', 'all') and not granted) then
    raise exception 'This person withdrew WhatsApp consent';
  end if;
  v_msg := 'Hi ' || split_part(l.full_name, ' ', 1) || ', ' ||
           coalesce(a.share_text, 'here is the ' || replace(a.kind, '_', ' ') || ' from Studio 25 Salons') || ': ' || a.url;
  v_wa := coalesce(l.whatsapp, l.phone);
  update public.marketing_assets set share_count = share_count + 1 where id = a.id;
  update public.leads set stage = case when stage in ('new', 'contact_attempted', 'contacted', 'qualified') then 'info_shared' else stage end,
         updated_at = now() where id = l.id;
  perform private.lead_log(l.id, 'info_shared', 'Shared: ' || a.title,
    jsonb_build_object('asset_id', a.id, 'url', a.url, 'sent_by', 'staff, from their own WhatsApp'));
  perform private.rescore(l.id);
  return jsonb_build_object('message', v_msg, 'whatsapp', v_wa, 'title', a.title);
end $$;

-- =====================================================================
-- Access
-- =====================================================================
alter table public.branch_profiles enable row level security;
alter table public.marketing_assets enable row level security;

create policy branch_profiles_read on public.branch_profiles for select to authenticated
  using (org_id = (select private.current_org_id()) and private.has_branch_access(branch_id));
create policy marketing_assets_read on public.marketing_assets for select to authenticated
  using (org_id = (select private.current_org_id())
         and (select private.current_app_role()) in ('owner', 'manager', 'receptionist')
         and (branch_id is null or private.has_branch_access(branch_id))
         and (status = 'approved' or (select private.current_app_role()) in ('owner', 'manager')));

revoke all on public.branch_profiles, public.marketing_assets from anon;
revoke insert, update, delete on public.branch_profiles, public.marketing_assets from authenticated;
grant select on public.branch_profiles, public.marketing_assets to authenticated;

revoke all on function private.asset_live(public.marketing_assets), private.clean_url(text), private.clean_mobile(text, text) from public, anon;
revoke execute on function public.save_branch_profile(jsonb), public.save_asset(jsonb), public.set_asset_status(uuid, text),
  public.share_asset(uuid, uuid) from public, anon;
grant execute on function public.save_branch_profile(jsonb), public.save_asset(jsonb), public.set_asset_status(uuid, text),
  public.share_asset(uuid, uuid) to authenticated;
