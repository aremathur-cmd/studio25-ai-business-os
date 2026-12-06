-- =====================================================================
-- Treatment guide: owner-approved explanations MIRA (and staff) can give about treatments,
-- e.g. what a protein treatment is, keratin vs smoothening, aftercare, who should avoid what.
--   * Draft -> approved (owner) -> retired. MIRA reads approved entries only.
--   * General information, never medical advice; anything personal goes to a consultation.
-- =====================================================================

create table public.treatment_guides (
  id                uuid primary key default gen_random_uuid(),
  org_id            uuid not null references public.organisations(id),
  topic             text not null check (length(trim(topic)) between 2 and 80),
  aliases           text[] not null default '{}',        -- other words callers use, incl. Hindi/Hinglish
  service_category  text,                                -- service_categories.code
  related_services  text[] not null default '{}',        -- service names in the catalogue
  what_it_is        text not null check (length(what_it_is) between 10 and 800),
  good_for          text check (length(good_for) <= 500),
  not_for           text check (length(not_for) <= 500), -- cautions: who should check first or avoid
  session           text check (length(session) <= 200), -- how long the visit takes
  lasts             text check (length(lasts) <= 200),
  aftercare         text check (length(aftercare) <= 600),
  compare           text check (length(compare) <= 600), -- how it differs from similar treatments
  status            text not null default 'draft' check (status in ('draft', 'approved', 'retired')),
  source            text,
  created_by        uuid references public.profiles(id),
  approved_by       uuid references public.profiles(id),
  approved_at       timestamptz,
  updated_at        timestamptz not null default now(),
  unique (org_id, topic)
);

-- Owner or manager writes; a manager's change is a draft until the owner approves it
create or replace function public.save_treatment_guide(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := private.current_org_id(); v_owner boolean; v_id uuid := nullif(p->>'id', '')::uuid; g public.treatment_guides;
  v_cat text := nullif(p->>'service_category', ''); v_status text;
  v_aliases text[] := coalesce((select array_agg(distinct lower(trim(x))) from jsonb_array_elements_text(coalesce(p->'aliases', '[]')) x where trim(x) <> ''), '{}');
  v_related text[] := coalesce((select array_agg(distinct trim(x)) from jsonb_array_elements_text(coalesce(p->'related_services', '[]')) x where trim(x) <> ''), '{}');
begin
  perform private.require_role('owner', 'manager');
  v_owner := private.current_app_role() = 'owner';
  if coalesce(trim(p->>'topic'), '') = '' then raise exception 'Give the topic, e.g. Protein treatment'; end if;
  if length(coalesce(trim(p->>'what_it_is'), '')) < 10 then raise exception 'Explain what the treatment is'; end if;
  if v_cat is not null and not exists (select 1 from public.service_categories where org_id = v_org and code = v_cat) then
    raise exception 'Unknown service category';
  end if;
  v_status := case when v_owner and coalesce((p->>'approve')::boolean, false) then 'approved' else 'draft' end;
  if v_id is null then
    insert into public.treatment_guides (org_id, topic, aliases, service_category, related_services, what_it_is, good_for, not_for,
                                         session, lasts, aftercare, compare, status, source, created_by, approved_by, approved_at)
    values (v_org, trim(p->>'topic'), v_aliases, v_cat, v_related, trim(p->>'what_it_is'), nullif(trim(p->>'good_for'), ''),
            nullif(trim(p->>'not_for'), ''), nullif(trim(p->>'session'), ''), nullif(trim(p->>'lasts'), ''),
            nullif(trim(p->>'aftercare'), ''), nullif(trim(p->>'compare'), ''), v_status, coalesce(nullif(trim(p->>'source'), ''), 'Entered in the app'),
            auth.uid(), case when v_status = 'approved' then auth.uid() end, case when v_status = 'approved' then now() end)
    returning * into g;
  else
    update public.treatment_guides set topic = trim(p->>'topic'), aliases = v_aliases, service_category = v_cat, related_services = v_related,
           what_it_is = trim(p->>'what_it_is'), good_for = nullif(trim(p->>'good_for'), ''), not_for = nullif(trim(p->>'not_for'), ''),
           session = nullif(trim(p->>'session'), ''), lasts = nullif(trim(p->>'lasts'), ''), aftercare = nullif(trim(p->>'aftercare'), ''),
           compare = nullif(trim(p->>'compare'), ''), updated_at = now(),
           -- any change by a manager needs the owner again; the owner keeps or sets approval
           status = case when v_owner then case when coalesce((p->>'approve')::boolean, false) then 'approved' else status end else 'draft' end,
           approved_by = case when v_owner and coalesce((p->>'approve')::boolean, false) then auth.uid() when v_owner then approved_by end,
           approved_at = case when v_owner and coalesce((p->>'approve')::boolean, false) then now() when v_owner then approved_at end
     where id = v_id and org_id = v_org and status <> 'retired'
    returning * into g;
    if g.id is null then raise exception 'Guide not found or retired'; end if;
  end if;
  perform private.audit(v_org, 'treatment_guide.save', 'treatment_guide', g.id, jsonb_build_object('topic', g.topic, 'status', g.status));
  return jsonb_build_object('id', g.id, 'status', g.status);
end $$;

create or replace function public.set_guide_status(p_id uuid, p_status text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id();
begin
  perform private.require_role('owner');
  if p_status not in ('approved', 'retired') then raise exception 'Unknown status'; end if;
  update public.treatment_guides set status = p_status, updated_at = now(),
         approved_by = case when p_status = 'approved' then auth.uid() else approved_by end,
         approved_at = case when p_status = 'approved' then now() else approved_at end
   where id = p_id and org_id = v_org and status <> 'retired';
  if not found then raise exception 'Guide not found or retired'; end if;
  perform private.audit(v_org, 'treatment_guide.' || p_status, 'treatment_guide', p_id, '{}'::jsonb);
  return jsonb_build_object('id', p_id, 'status', p_status);
end $$;

-- Approved guides matching what the caller asked, best match first
create or replace function private.guide_search(p_org uuid, p_query text) returns jsonb
language sql stable security definer set search_path = public as $$
  with q as (select lower(trim(coalesce(p_query, ''))) as s),
  words as (select w from q, regexp_split_to_table(q.s, '\s+') w where length(w) >= 3),
  scored as (
    select g.*,
           (case when lower(g.topic) = q.s then 100 else 0 end)
         + (case when q.s <> '' and lower(g.topic) like '%' || q.s || '%' then 40 else 0 end)
         + (case when q.s = any (g.aliases) then 60 else 0 end)
         + (select count(*) * 10 from words where lower(g.topic) like '%' || w || '%'
              or exists (select 1 from unnest(g.aliases) a where a like '%' || w || '%')
              or exists (select 1 from unnest(g.related_services) r where lower(r) like '%' || w || '%')) as score
      from public.treatment_guides g, q
     where g.org_id = p_org and g.status = 'approved')
  select coalesce(jsonb_agg(jsonb_build_object('topic', topic, 'what_it_is', what_it_is, 'good_for', good_for, 'not_for', not_for,
           'session', session, 'lasts', lasts, 'aftercare', aftercare, 'compare', compare, 'services_here', related_services) order by score desc), '[]'::jsonb)
    from (select * from scored where score > 0 order by score desc limit 3) s
$$;

-- Teach MIRA the new tool: wrap the dispatcher
alter function private.mira_dispatch(uuid, text, jsonb) rename to mira_dispatch_core;
create or replace function private.mira_dispatch(p_org uuid, p_tool text, a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v jsonb; v_phone text := private.normalise_phone(a->>'phone');
begin
  if p_tool = 'treatment_info' then
    if v_phone is not null and private.is_blocked(p_org, v_phone) then
      return jsonb_build_object('blocked', true, 'say', 'Thank you for calling. Goodbye.');
    end if;
    v := private.guide_search(p_org, a->>'query');
    return jsonb_build_object('guides', v,
      'rules', 'General information only, in simple words; never medical advice and never promise results. '
            || 'If not_for applies (pregnancy, allergy, scalp or skin condition, recent chemical treatment) say a stylist must check first, or a doctor for medical concerns. '
            || 'The right treatment is decided in a consultation: offer to book one or a callback.',
      'say_if_empty', case when jsonb_array_length(v) = 0
        then 'I do not have details on that; our stylist can explain it in a consultation. Shall I arrange a callback?' end);
  end if;
  return private.mira_dispatch_core(p_org, p_tool, a);
end $$;

-- Staff and MIRA's test console read it in the app
alter table public.treatment_guides enable row level security;
create policy treatment_guides_read on public.treatment_guides for select to authenticated
  using (org_id = (select private.current_org_id())
         and (select private.current_app_role()) in ('owner', 'manager', 'receptionist', 'employee')
         and (status = 'approved' or (select private.current_app_role()) in ('owner', 'manager')));
revoke all on public.treatment_guides from anon;
revoke insert, update, delete on public.treatment_guides from authenticated;
grant select on public.treatment_guides to authenticated;

revoke all on function private.guide_search(uuid, text), private.mira_dispatch(uuid, text, jsonb),
  private.mira_dispatch_core(uuid, text, jsonb) from public, anon, authenticated;
revoke execute on function public.save_treatment_guide(jsonb), public.set_guide_status(uuid, text) from public, anon;
grant execute on function public.save_treatment_guide(jsonb), public.set_guide_status(uuid, text) to authenticated;
