-- =====================================================================
-- Ad spend import matches a campaign by its app code (CMP-25) or by its exact name in the ad platform,
-- so live Google Ads / Meta campaigns do not have to be renamed.
-- =====================================================================
alter table public.campaigns add column if not exists ad_platform_name text
  check (ad_platform_name is null or length(trim(ad_platform_name)) between 2 and 200);
create unique index if not exists campaigns_ad_platform_name_once on public.campaigns (org_id, lower(ad_platform_name))
  where ad_platform_name is not null;

create or replace function private.spend_rows(v_org uuid, p_rows jsonb, p_source text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r jsonb; i int := 0; v_ok int := 0; v_err jsonb := '[]'::jsonb; v_id uuid;
begin
  if jsonb_typeof(p_rows) <> 'array' then raise exception 'Send a list of rows'; end if;
  if jsonb_array_length(p_rows) = 0 then raise exception 'No rows to import'; end if;
  if jsonb_array_length(p_rows) > 1000 then raise exception 'Import at most 1,000 rows at a time'; end if;
  for r in select value from jsonb_array_elements(p_rows) loop
    i := i + 1;
    begin
      -- By app code (CMP-25), or by the campaign's exact name in Google Ads / Meta
      select id into v_id from public.campaigns
       where org_id = v_org and (upper(code) = upper(trim(r->>'campaign'))
                                 or lower(ad_platform_name) = lower(trim(r->>'campaign')))
       order by (upper(code) = upper(trim(r->>'campaign'))) desc limit 1;
      if v_id is null then raise exception 'Unknown campaign "%": add its code, or its exact ad-platform name, to the campaign in the app', coalesce(r->>'campaign', ''); end if;
      if coalesce(r->>'date', '') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then raise exception 'Date must be YYYY-MM-DD, e.g. 2026-12-07'; end if;
      perform private.spend_core(v_org, v_id, (r->>'date')::date, (r->>'amount')::numeric,
        nullif(r->>'clicks', '')::int, nullif(r->>'impressions', '')::int, p_source);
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

-- Owner links an app campaign to its exact ad-platform name (empty clears it)
create or replace function public.set_campaign_ad_name(p_campaign uuid, p_name text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v_name text := nullif(trim(coalesce(p_name, '')), '');
begin
  perform private.require_role('owner');
  if v_name is not null and exists (select 1 from public.campaigns where org_id = v_org and id <> p_campaign and lower(ad_platform_name) = lower(v_name)) then
    raise exception 'Another campaign already uses that ad-platform name';
  end if;
  update public.campaigns set ad_platform_name = v_name where id = p_campaign and org_id = v_org;
  if not found then raise exception 'Campaign not found'; end if;
  perform private.audit(v_org, 'campaign.ad_platform_name', 'campaign', p_campaign, jsonb_build_object('name', v_name));
  return jsonb_build_object('id', p_campaign, 'ad_platform_name', v_name);
end $$;

revoke all on function public.set_campaign_ad_name(uuid, text) from public, anon;
grant execute on function public.set_campaign_ad_name(uuid, text) to authenticated;
