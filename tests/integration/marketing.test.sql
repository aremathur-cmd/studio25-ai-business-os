-- =====================================================================
-- Marketing and competitor tests: campaign approval workflow, content calendar, competitor observations and prices.
-- Run against a LOCAL or throwaway copy with migrations 1–29 — never production.
-- =====================================================================
begin;

create temp table results (name text, ok boolean, detail text) on commit drop;
grant all on results to authenticated, anon;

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
  M   uuid := 'a0000000-0000-0000-0000-000000000002';
  A   uuid := 'a0000000-0000-0000-0000-000000000003';
  M51 uuid := 'a0000000-0000-0000-0000-000000000004';
  ACC uuid := 'a0000000-0000-0000-0000-000000000005';
  D   uuid := 'a0000000-0000-0000-0000-000000000006';
  b1 uuid := (select id from public.branches where code = 'S25-001');
  b2 uuid := (select id from public.branches where code = 'S25-002');
  camp uuid; camp2 uuid; post uuid; comp uuid; comp51 uuid; svc uuid; v jsonb; t date := (now() at time zone 'Asia/Kolkata')::date;
begin
  -- ---------- Campaigns ----------
  perform pg_temp.check('stylist cannot plan campaigns', A, $q$select public.save_campaign('{"name":"x","channel":"Instagram","objective":"xyz"}')$q$, 'permission');
  perform pg_temp.check('receptionist cannot plan campaigns', D, $q$select public.save_campaign('{"name":"x","channel":"Instagram","objective":"xyz"}')$q$, 'permission');
  perform pg_temp.check('manager cannot plan all-branch campaign', M, $q$select public.save_campaign('{"name":"Winter glow","channel":"Instagram","objective":"More facials"}')$q$, 'own branch');
  perform pg_temp.check('manager cannot plan other branch', M, format($q$select public.save_campaign('{"name":"Winter glow","channel":"Instagram","objective":"More facials","branch_id":"%s"}')$q$, b1), 'branch');
  perform pg_temp.check('unknown channel refused', O, $q$select public.save_campaign('{"name":"Winter glow","channel":"TikTok","objective":"More facials"}')$q$, 'channel');
  perform pg_temp.check('end before start refused', O, format($q$select public.save_campaign('{"name":"Winter glow","channel":"Instagram","objective":"More facials","start_date":"%s","end_date":"%s"}')$q$, t + 5, t + 1), 'end date');

  perform set_config('request.jwt.claim.sub', M::text, true);
  execute 'set local role authenticated';
  v := public.save_campaign(jsonb_build_object('name', 'Winter glow facials', 'channel', 'Meta Ads', 'objective', 'Fill weekday facial slots', 'branch_id', b2));
  execute 'reset role';
  camp := (v->>'id')::uuid;
  insert into results values ('manager draft gets next code', v->>'code' = 'CMP-31' and v->>'status' = 'draft', v::text);
  perform pg_temp.check('submit needs dates', M, format($q$select public.campaign_action(%L, 'submit')$q$, camp), 'dates');
  perform pg_temp.check('manager edits own draft', M, format($q$select public.save_campaign('{"id":"%s","name":"Winter glow facials","channel":"Meta Ads","objective":"Fill weekday facial slots","branch_id":"%s","start_date":"%s","end_date":"%s"}')$q$, camp, b2, t + 2, t + 20));
  perform pg_temp.check('paid ads need a budget', M, format($q$select public.campaign_action(%L, 'submit')$q$, camp), 'budget');
  perform pg_temp.check('manager sets budget', M, format($q$select public.save_campaign('{"id":"%s","name":"Winter glow facials","channel":"Meta Ads","objective":"Fill weekday facial slots","branch_id":"%s","start_date":"%s","end_date":"%s","budget":"15000"}')$q$, camp, b2, t + 2, t + 20));
  perform pg_temp.check('manager submits', M, format($q$select public.campaign_action(%L, 'submit')$q$, camp));
  perform pg_temp.check('manager cannot approve', M, format($q$select public.campaign_action(%L, 'approve')$q$, camp), 'only the owner');
  perform pg_temp.check('manager cannot edit after submitting', M, format($q$select public.save_campaign('{"id":"%s","name":"Winter glow facials","channel":"Meta Ads","objective":"Fill weekday facial slots","branch_id":"%s","budget":"50000"}')$q$, camp, b2), 'drafts only');
  perform pg_temp.check('reject needs a reason', O, format($q$select public.campaign_action(%L, 'reject', '')$q$, camp), 'what to change');
  perform pg_temp.check('owner sends back', O, format($q$select public.campaign_action(%L, 'reject', 'Lower budget to 10k')$q$, camp));
  perform pg_temp.check_value('sent back is draft with note', null, format($q$select status || ':' || review_note from campaigns where id = %L$q$, camp), 'draft:Lower budget to 10k');
  perform pg_temp.check('resubmit', M, format($q$select public.campaign_action(%L, 'submit')$q$, camp));
  perform pg_temp.check('owner approves', O, format($q$select public.campaign_action(%L, 'approve')$q$, camp));
  perform pg_temp.check_value('approved by owner', null, format($q$select status || ':' || (approved_by = %L)::text from campaigns where id = %L$q$, O, camp), 'approved:true');
  perform pg_temp.check('approved cannot be edited', O, format($q$select public.save_campaign('{"id":"%s","name":"Winter glow facials","channel":"Meta Ads","objective":"Fill weekday facial slots","branch_id":"%s"}')$q$, camp, b2), 'drafts can be edited');
  perform pg_temp.check('go live', O, format($q$select public.campaign_action(%L, 'go_live')$q$, camp));
  perform pg_temp.check('complete', O, format($q$select public.campaign_action(%L, 'complete')$q$, camp));
  perform pg_temp.check('completed cannot go back', O, format($q$select public.campaign_action(%L, 'withdraw', 'x')$q$, camp), 'withdrawn');
  perform pg_temp.check_value('manager sees own branch and all-branch campaigns only', M,
    format($q$select (count(*) filter (where branch_id is not null and branch_id <> %L) = 0)::text from campaigns$q$, b2), 'true');
  perform pg_temp.check_value('stylist sees no campaigns', A, $q$select count(*)::text from campaigns$q$, '0');
  perform pg_temp.check('nobody writes campaigns directly', O, $q$update campaigns set status = 'live'$q$, 'permission denied');

  -- ---------- Content ----------
  perform pg_temp.check('date too far ahead', O, format($q$select public.save_content('{"channel":"instagram","format":"reel","planned_for":"%s","title":"Bridal reel"}')$q$, t + 200), 'six months');
  perform pg_temp.check('bad format refused', O, format($q$select public.save_content('{"channel":"instagram","format":"podcast","planned_for":"%s","title":"Bridal reel"}')$q$, t + 2), 'Check the post');
  perform set_config('request.jwt.claim.sub', M::text, true);
  execute 'set local role authenticated';
  v := public.save_content(jsonb_build_object('channel', 'instagram', 'format', 'reel', 'planned_for', t + 3, 'title', 'Facial glow reel', 'branch_id', b2));
  execute 'reset role';
  post := (v->>'id')::uuid;
  perform pg_temp.check('submit needs caption or script', M, format($q$select public.content_action(%L, 'submit')$q$, post), 'caption or the script');
  perform pg_temp.check('manager writes caption', M, format($q$select public.save_content('{"id":"%s","channel":"instagram","format":"reel","planned_for":"%s","title":"Facial glow reel","caption":"Glow in 45 minutes.","branch_id":"%s"}')$q$, post, t + 3, b2));
  perform pg_temp.check('manager submits post', M, format($q$select public.content_action(%L, 'submit')$q$, post));
  perform pg_temp.check('manager cannot approve post', M, format($q$select public.content_action(%L, 'approve')$q$, post), 'only the owner');
  perform pg_temp.check('publish needs approval', M, format($q$select public.content_action(%L, 'publish', null, 'https://instagram.com/p/x')$q$, post), 'approved posts');
  perform pg_temp.check('owner approves post', O, format($q$select public.content_action(%L, 'approve')$q$, post));
  perform pg_temp.check('edit after approval resets', O, format($q$select public.save_content('{"id":"%s","channel":"instagram","format":"reel","planned_for":"%s","title":"Facial glow reel","caption":"Glow in 40 minutes.","branch_id":"%s"}')$q$, post, t + 3, b2));
  perform pg_temp.check_value('edited post is draft again', null, format($q$select status || ':' || (approved_by is null)::text from content_posts where id = %L$q$, post), 'draft:true');
  perform pg_temp.check('resubmit post', M, format($q$select public.content_action(%L, 'submit')$q$, post));
  perform pg_temp.check('reapprove post', O, format($q$select public.content_action(%L, 'approve')$q$, post));
  perform pg_temp.check('publish needs a link', M, format($q$select public.content_action(%L, 'publish', null, 'instagram.com/p/x')$q$, post), 'link');
  perform pg_temp.check('manager marks published', M, format($q$select public.content_action(%L, 'publish', null, 'https://www.instagram.com/p/abc123/')$q$, post));
  perform pg_temp.check('results recorded', M, format($q$select public.record_content_results(%L, 4200, 310, 6)$q$, post));
  perform pg_temp.check('published cannot be edited', O, format($q$select public.save_content('{"id":"%s","channel":"instagram","format":"reel","planned_for":"%s","title":"x y z"}')$q$, post, t + 3), 'cannot be edited');
  perform pg_temp.check('other branch manager cannot touch it', M51, format($q$select public.content_action(%L, 'skip')$q$, post), 'only the owner');
  perform pg_temp.check_value('overview counts', O, $q$select (public.marketing_overview()->>'published_30')$q$, '1');

  -- ---------- Competitors ----------
  perform pg_temp.check('manager adds competitor for own branch', M, format($q$select public.save_competitor('{"name":"Glow Bar","nearest_branch":"%s","price_tier":"Premium","instagram":"@glow.bar","distance_km":"1.2","specialities":"Facials, Nails"}')$q$, b2));
  select id into comp from competitors where name = 'Glow Bar';
  perform pg_temp.check_value('handle cleaned, specialities split', null, format($q$select instagram || '|' || array_to_string(specialities, ';') from competitors where id = %L$q$, comp), 'glow.bar|Facials;Nails');
  perform pg_temp.check('manager cannot add for other branch', M, format($q$select public.save_competitor('{"name":"X Salon","nearest_branch":"%s","price_tier":"Mid"}')$q$, b1), 'branch');
  perform pg_temp.check('private revenue claim in notes refused', O, format($q$select public.save_competitor('{"name":"Y Salon","nearest_branch":"%s","price_tier":"Mid","notes":"Their revenue is about 20 lakh"}')$q$, b1), 'public');
  perform pg_temp.check('observation needs source link', M, format($q$select public.add_competitor_observation('{"competitor_id":"%s","observed_on":"%s","observation":"Running 30%% off facials this week","kind":"offer"}')$q$, comp, t), 'public link');
  perform pg_temp.check('observation cannot claim budgets', M, format($q$select public.add_competitor_observation('{"competitor_id":"%s","observed_on":"%s","observation":"They have a big ad budget this month","kind":"ad","source_url":"https://www.facebook.com/ads/library/"}')$q$, comp, t), 'public');
  perform pg_temp.check('future observation refused', M, format($q$select public.add_competitor_observation('{"competitor_id":"%s","observed_on":"%s","observation":"Running 30%% off facials","kind":"offer","source_url":"https://www.instagram.com/glow.bar/"}')$q$, comp, t + 1), 'date');
  perform pg_temp.check('observation with source saved', M, format($q$select public.add_competitor_observation('{"competitor_id":"%s","observed_on":"%s","observation":"Running 30%% off facials this week","kind":"offer","channel":"Instagram","source_url":"https://www.instagram.com/glow.bar/"}')$q$, comp, t));
  perform pg_temp.check('manager cannot close observations', M, format($q$select public.set_observation_response((select id from competitor_observations where competitor_id = %L), 'acted', 'x')$q$, comp), 'permission');
  perform pg_temp.check('owner marks acted', O, format($q$select public.set_observation_response((select id from competitor_observations where competitor_id = %L), 'acted', 'Matched with weekday facial offer')$q$, comp));

  select s.id into svc from services s join service_categories sc on sc.id = s.category_id where sc.code = 'SKIN' order by s.base_price limit 1;
  perform pg_temp.check('price needs source link', M, format($q$select public.add_competitor_price('{"competitor_id":"%s","service_id":"%s","their_service":"Classic facial","price":"999","observed_on":"%s","source_url":"glowbar.in/prices"}')$q$, comp, svc, t), 'public link');
  perform pg_temp.check('price saved', M, format($q$select public.add_competitor_price('{"competitor_id":"%s","service_id":"%s","their_service":"Classic facial","price":"999","observed_on":"%s","source_url":"https://glowbar.in/prices"}')$q$, comp, svc, t - 3));
  perform pg_temp.check('newer price saved', M, format($q$select public.add_competitor_price('{"competitor_id":"%s","service_id":"%s","their_service":"Classic facial","price":"1199","observed_on":"%s","source_url":"https://glowbar.in/prices"}')$q$, comp, svc, t));
  perform pg_temp.check_value('comparison uses latest price', M,
    format($q$select (x->>'median')::numeric::text || ':' || (x->>'seen') from jsonb_array_elements(public.price_comparison(%L)) x where x->>'service_id' = %L$q$, b2, svc), '1199:1');
  perform pg_temp.check('manager must pick branch for comparison', M, $q$select public.price_comparison(null)$q$, 'branch');
  perform pg_temp.check('manager cannot compare other branch', M, format($q$select public.price_comparison(%L)$q$, b1), 'branch');
  perform pg_temp.check_value('other manager does not see competitor', M51, format($q$select count(*)::text from competitors where id = %L$q$, comp), '0');
  perform pg_temp.check_value('other manager does not see its prices', M51, $q$select count(*)::text from competitor_prices$q$, '0');
  perform pg_temp.check_value('accountant sees no competitors', ACC, $q$select count(*)::text from competitors$q$, '0');
  perform pg_temp.check('nobody writes observations directly', O, $q$delete from competitor_observations$q$, 'permission denied');
end $$;

select case when ok then 'PASS' else 'FAIL' end as result, name, detail from results order by ok, name;
select count(*) filter (where ok) as passed, count(*) filter (where not ok) as failed from results;
rollback;
