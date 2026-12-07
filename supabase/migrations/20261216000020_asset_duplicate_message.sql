-- Asset library: a friendly message when a link is already in the library (instead of a database error).
create or replace function public.save_asset(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := private.current_org_id(); v_role text := private.current_app_role()::text;
  v_id uuid := nullif(p->>'id', '')::uuid; v_branch uuid := nullif(p->>'branch_id', '')::uuid;
  a public.marketing_assets; v_url text := private.clean_url(p->>'url');
  v_from date := nullif(p->>'valid_from', '')::date; v_to date := nullif(p->>'valid_to', '')::date;
  v_cat text := nullif(p->>'service_category', ''); v_status text; d public.marketing_assets;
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
  -- The same link can be live only once per branch (or once for all branches): say which entry has it
  select * into d from public.marketing_assets m
   where m.org_id = v_org and m.url = v_url and m.status <> 'retired'
     and m.branch_id is not distinct from v_branch and m.id is distinct from v_id
   limit 1;
  if found then
    raise exception 'This link is already in the library as "%" (%). Edit that entry instead, or retire it first.',
      d.title, case d.status when 'approved' then 'approved' else 'draft' end;
  end if;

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

