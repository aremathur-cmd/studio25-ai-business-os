-- =====================================================================
-- Sales Phase C tests: asset library, branch information,
-- sharing rules and access.
-- Run against a LOCAL or throwaway copy with migrations 1–15 and the seeds
-- applied — never production. One transaction, rolled back at the end.
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f tests/integration/assets.test.sql
-- =====================================================================
begin;

create temp table results (name text, ok boolean, detail text) on commit drop;
grant all on results to authenticated;
create temp table snap (k text primary key, v numeric) on commit drop;
grant all on snap to authenticated;

insert into auth.users (id, email) values
  ('a0000000-0000-0000-0000-000000000001', 't-owner@test'),
  ('a0000000-0000-0000-0000-000000000002', 't-mgr119@test'),
  ('a0000000-0000-0000-0000-000000000003', 't-arjun@test'),
  ('a0000000-0000-0000-0000-000000000004', 't-mgr51@test'),
  ('a0000000-0000-0000-0000-000000000005', 't-acct@test')
on conflict do nothing;
insert into public.profiles (id, org_id, role, employee_id, full_name)
select 'a0000000-0000-0000-0000-000000000001'::uuid, '00000000-0000-0000-0000-000000000025'::uuid, 'owner'::public.app_role, null::uuid, 'T Owner'
union all select 'a0000000-0000-0000-0000-000000000002', org_id, 'manager', id, 'T Mgr' from public.employees where employee_code = 'S25-002-E01'
union all select 'a0000000-0000-0000-0000-000000000003', org_id, 'employee', id, 'T Arjun' from public.employees where employee_code = 'S25-002-E04'
union all select 'a0000000-0000-0000-0000-000000000004', org_id, 'manager', id, 'T Mgr51' from public.employees where employee_code = 'S25-001-E01'
union all select 'a0000000-0000-0000-0000-000000000005', '00000000-0000-0000-0000-000000000025', 'accountant', null, 'T Acct';
insert into public.user_branch_access (user_id, branch_id)
select 'a0000000-0000-0000-0000-000000000002'::uuid, id from public.branches where code = 'S25-002'
union all select 'a0000000-0000-0000-0000-000000000003', id from public.branches where code = 'S25-002'
union all select 'a0000000-0000-0000-0000-000000000004', id from public.branches where code = 'S25-001';

create or replace function pg_temp.check(p_name text, p_user uuid, p_sql text, p_expect_error text default null)
returns void language plpgsql as $$
declare v_err text;
begin
  begin
    perform set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true);
    if p_user is not null then execute 'set local role authenticated'; end if;
    execute p_sql;
    execute 'reset role';
    insert into results values (p_name, p_expect_error is null, case when p_expect_error is null then 'ok' else 'expected error: ' || p_expect_error end);
  exception when others then
    v_err := sqlerrm;
    execute 'reset role';
    insert into results values (p_name, p_expect_error is not null and v_err ilike '%' || p_expect_error || '%', v_err);
  end;
end $$;

create or replace function pg_temp.check_value(p_name text, p_user uuid, p_sql text, p_expected text)
returns void language plpgsql as $$
declare v text;
begin
  perform set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true);
  if p_user is not null then execute 'set local role authenticated'; end if;
  execute p_sql into v;
  execute 'reset role';
  insert into results values (p_name, v is not distinct from p_expected, 'got ' || coalesce(v, 'null') || ', expected ' || coalesce(p_expected, 'null'));
exception when others then
  execute 'reset role';
  insert into results values (p_name, false, sqlerrm);
end $$;

insert into auth.users (id, email) values ('a0000000-0000-0000-0000-000000000006', 't-desk@test') on conflict do nothing;
insert into public.profiles (id, org_id, role, full_name)
values ('a0000000-0000-0000-0000-000000000006', '00000000-0000-0000-0000-000000000025', 'receptionist', 'T Desk') on conflict do nothing;
insert into public.user_branch_access (user_id, branch_id) select 'a0000000-0000-0000-0000-000000000006', id from public.branches where code = 'S25-002';

do $$
declare
  O   uuid := 'a0000000-0000-0000-0000-000000000001';
  M   uuid := 'a0000000-0000-0000-0000-000000000002';   -- manager, S25-002
  A   uuid := 'a0000000-0000-0000-0000-000000000003';   -- stylist
  M51 uuid := 'a0000000-0000-0000-0000-000000000004';   -- manager, S25-001
  ACC uuid := 'a0000000-0000-0000-0000-000000000005';
  D   uuid := 'a0000000-0000-0000-0000-000000000006';   -- receptionist, S25-002
  b1 uuid := (select id from public.branches where code = 'S25-001');
  b2 uuid := (select id from public.branches where code = 'S25-002');
  v jsonb; v_lead uuid; v_lead51 uuid; a_org uuid; a_m uuid; a_old uuid; a_b1 uuid;
begin
  -- ---------- Branch information ----------
  perform pg_temp.check('Owner saves branch details (confirmed)', O, format($q$select save_branch_profile(%L)$q$,
    jsonb_build_object('branch_id', b2, 'address', 'Gaur Grandeur', 'maps_url', 'https://share.google/x', 'phone', '98713 78037', 'whatsapp', '+91 9871378037')));
  perform pg_temp.check_value('Phone stored as 10 digits, confirmed', null,
    format($q$select phone || ' ' || whatsapp || ' ' || (verified_at is not null) from branch_profiles where branch_id = %L$q$, b2), '9871378037 9871378037 true');
  perform pg_temp.check('Plain http map link refused', O, format($q$select save_branch_profile(%L)$q$,
    jsonb_build_object('branch_id', b2, 'maps_url', 'http://maps.example')), 'https://');
  perform pg_temp.check('Bad phone refused', O, format($q$select save_branch_profile(%L)$q$,
    jsonb_build_object('branch_id', b2, 'phone', '12345')), '10-digit');
  perform pg_temp.check('Manager edits own branch', M, format($q$select save_branch_profile(%L)$q$,
    jsonb_build_object('branch_id', b2, 'address', 'Gaur Grandeur G-1', 'parking', 'Basement')));
  perform pg_temp.check_value('Manager edit needs owner to confirm again', null,
    format($q$select (verified_at is null)::text from branch_profiles where branch_id = %L$q$, b2), 'true');
  perform pg_temp.check('Manager cannot edit another branch', M, format($q$select save_branch_profile(%L)$q$,
    jsonb_build_object('branch_id', b1, 'address', 'x')), 'access');
  perform pg_temp.check('Receptionist cannot edit branch details', D, format($q$select save_branch_profile(%L)$q$,
    jsonb_build_object('branch_id', b2, 'address', 'x')), 'permission');
  perform pg_temp.check_value('Receptionist can read own branch details', D,
    format($q$select count(*)::text from branch_profiles where branch_id = %L$q$, b2), '1');
  perform pg_temp.check_value('Stylist sees no other branch details', A,
    format($q$select count(*)::text from branch_profiles where branch_id = %L$q$, b1), '0');

  -- ---------- Assets ----------
  perform set_config('request.jwt.claim.sub', O::text, true);
  a_org := (save_asset(jsonb_build_object('kind', 'portfolio', 'title', 'T Bridal looks', 'url', 'https://example.org/t-bridal',
            'service_category', 'MAKEUP', 'approve', true, 'share_text', 'here are our bridal looks'))->>'id')::uuid;
  perform pg_temp.check_value('Owner can add an approved asset', null, format($q$select status from marketing_assets where id = %L$q$, a_org), 'approved');
  perform pg_temp.check('Link must be https', O, $q$select save_asset('{"kind":"reel","title":"T reel","url":"http://x.org/r"}')$q$, 'https://');
  perform pg_temp.check('Offer needs an end date', O, $q$select save_asset('{"kind":"offer","title":"T offer","url":"https://x.org/o"}')$q$, 'check');
  perform pg_temp.check('Unknown service category refused', O, $q$select save_asset('{"kind":"reel","title":"T reel","url":"https://x.org/r","service_category":"NOPE"}')$q$, 'Unknown service category');
  perform pg_temp.check('Same link twice refused, naming the existing entry', O, $q$select save_asset('{"kind":"portfolio","title":"T again","url":"https://example.org/t-bridal"}')$q$, 'already in the library as "T Bridal looks"');
  perform pg_temp.check('End date in the past refused', O,
    format($q$select save_asset(%L)$q$, jsonb_build_object('kind', 'offer', 'title', 'T old', 'url', 'https://x.org/old', 'valid_to', current_date - 3)), 'already past');

  perform set_config('request.jwt.claim.sub', M::text, true);
  a_m := (save_asset(jsonb_build_object('kind', 'offer', 'title', 'T 119 offer', 'url', 'https://example.org/t-119', 'branch_id', b2,
          'valid_to', current_date + 10, 'approve', true))->>'id')::uuid;
  perform pg_temp.check_value('Manager asset is always a draft', null, format($q$select status from marketing_assets where id = %L$q$, a_m), 'draft');
  perform pg_temp.check('Manager cannot add for every branch', M, $q$select save_asset('{"kind":"reel","title":"T all","url":"https://x.org/all"}')$q$, 'only the owner');
  perform pg_temp.check('Manager cannot add for another branch', M,
    format($q$select save_asset(%L)$q$, jsonb_build_object('kind', 'reel', 'title', 'T b1', 'url', 'https://x.org/b1', 'branch_id', b1)), 'access');
  perform pg_temp.check('Manager cannot approve', M, format($q$select set_asset_status(%L, 'approved')$q$, a_m), 'permission');
  perform pg_temp.check('Owner approves the manager''s draft', O, format($q$select set_asset_status(%L, 'approved')$q$, a_m));
  perform pg_temp.check('Manager edits link of approved asset', M,
    format($q$select save_asset(%L)$q$, jsonb_build_object('id', a_m, 'kind', 'offer', 'title', 'T 119 offer', 'url', 'https://example.org/t-119b',
           'branch_id', b2, 'valid_to', current_date + 10)));
  perform pg_temp.check_value('Changed link goes back to draft', null, format($q$select status from marketing_assets where id = %L$q$, a_m), 'draft');
  perform pg_temp.check('Manager cannot change an every-branch asset', M,
    format($q$select save_asset(%L)$q$, jsonb_build_object('id', a_org, 'kind', 'portfolio', 'title', 'x', 'url', 'https://example.org/t-bridal')), 'Only the owner');
  perform pg_temp.check('Stylist cannot add assets', A, $q$select save_asset('{"kind":"reel","title":"T","url":"https://x.org/s"}')$q$, 'permission');

  -- Expired asset (dates set directly to simulate time passing)
  insert into marketing_assets (org_id, kind, title, url, valid_to, status, approved_at)
  values ('00000000-0000-0000-0000-000000000025', 'offer', 'T expired offer', 'https://example.org/t-exp', current_date - 1, 'approved', now() - interval '20 days')
  returning id into a_old;
  insert into marketing_assets (org_id, branch_id, kind, title, url, status, approved_at)
  values ('00000000-0000-0000-0000-000000000025', b1, 'reel', 'T S51 reel', 'https://example.org/t-s51', 'approved', now())
  returning id into a_b1;

  -- Visibility
  perform pg_temp.check_value('Receptionist sees approved only, own branch + all', D,
    format($q$select count(*) filter (where id = %L)::text || count(*) filter (where id = %L) || count(*) filter (where id = %L)
             from marketing_assets$q$, a_org, a_m, a_b1), '100');
  perform pg_temp.check_value('Manager sees own drafts', M, format($q$select count(*)::text from marketing_assets where id = %L$q$, a_m), '1');
  perform pg_temp.check_value('Stylist sees no assets', A, $q$select count(*)::text from marketing_assets$q$, '0');
  perform pg_temp.check_value('Accountant sees no assets', ACC, $q$select count(*)::text from marketing_assets$q$, '0');

  -- ---------- Sharing ----------
  perform set_config('request.jwt.claim.sub', D::text, true);
  v_lead := (create_lead(jsonb_build_object('full_name', 'Priya Test', 'phone', '9999077001', 'branch_id', b2, 'source_code', 'walk_in'))->>'id')::uuid;
  perform pg_temp.check_value('Share returns message with link, sends nothing', D,
    format($q$select (share_asset(%L, %L)->>'message')$q$, v_lead, a_org), 'Hi Priya, here are our bridal looks: https://example.org/t-bridal');
  perform pg_temp.check_value('Share recorded on the timeline', null,
    format($q$select count(*)::text from lead_activities where lead_id = %L and kind = 'info_shared'$q$, v_lead), '1');
  perform pg_temp.check_value('Lead moved to info shared, share counted', null,
    format($q$select l.stage || ' ' || a.share_count from leads l, marketing_assets a where l.id = %L and a.id = %L$q$, v_lead, a_org), 'info_shared 1');
  perform pg_temp.check('Draft cannot be shared', D, format($q$select share_asset(%L, %L)$q$, v_lead, a_m), 'draft');
  perform pg_temp.check('Draft cannot be shared (even by owner)', O, format($q$select share_asset(%L, %L)$q$, v_lead, a_m), 'draft');
  perform pg_temp.check('Expired asset cannot be shared', O, format($q$select share_asset(%L, %L)$q$, v_lead, a_old), 'expired');
  perform pg_temp.check('Other branch asset cannot be shared', O, format($q$select share_asset(%L, %L)$q$, v_lead, a_b1), 'another branch');
  perform pg_temp.check('Opted-out person cannot be sent anything', D,
    format($q$select set_consent(%L, 'whatsapp', false, 'staff'); select share_asset(%L, %L)$q$, v_lead, v_lead, a_org), 'withdrew');
  perform pg_temp.check('Stylist cannot share', A, format($q$select share_asset(%L, %L)$q$, v_lead, a_org), 'permission');

  -- ---------- Retire ----------
  perform pg_temp.check('Manager cannot retire an every-branch asset', M, format($q$select set_asset_status(%L, 'retired')$q$, a_org), 'Only the owner');
  perform pg_temp.check('Owner retires an asset', O, format($q$select set_asset_status(%L, 'retired')$q$, a_org));
  perform pg_temp.check('Retired asset cannot be approved again', O, format($q$select set_asset_status(%L, 'approved')$q$, a_org), 'retired');
  perform pg_temp.check_value('Retired asset hidden from receptionist', D, format($q$select count(*)::text from marketing_assets where id = %L$q$, a_org), '0');
  perform pg_temp.check('Same link can be added again after retiring', O,
    $q$select save_asset('{"kind":"portfolio","title":"T Bridal v2","url":"https://example.org/t-bridal"}')$q$);
end $$;

select name, detail from results where not ok;
select ok, count(*) from results group by ok;

do $$
declare n int := (select count(*) from results where not ok);
begin
  if n > 0 then raise exception '% test(s) failed', n; end if;
  raise notice 'All % Phase C tests passed', (select count(*) from results);
end $$;

rollback;
