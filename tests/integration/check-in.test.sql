-- =====================================================================
-- Check-in details tests: consent ticks, "How did you hear about us?", lead creation for first-time walk-ins.
-- Run against a LOCAL or throwaway copy with migrations 1–26 — never production.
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
  D   uuid := 'a0000000-0000-0000-0000-000000000006';
  b2 uuid := (select id from public.branches where code = 'S25-002');
  vis uuid; vis2 uuid; vis3 uuid; v jsonb; old_phone text; old_vis uuid; lead uuid;
begin
  -- New walk-in at the desk
  perform set_config('request.jwt.claim.sub', D::text, true);
  execute 'set local role authenticated';
  vis := (public.open_visit(b2, '9811100001', 'Neha Walkin')).id;
  execute 'reset role';

  perform pg_temp.check('stylist cannot record check-in details', A, format($q$select public.record_check_in_details(%L, true, true, 'google_business')$q$, vis), 'permission');
  perform pg_temp.check('other branch manager refused', M51, format($q$select public.record_check_in_details(%L, true, true, 'google_business')$q$, vis), 'branch');
  perform pg_temp.check('unknown source refused', D, format($q$select public.record_check_in_details(%L, false, false, 'tv_ad')$q$, vis), 'Unknown answer');
  perform pg_temp.check('desk records details', D, format($q$select public.record_check_in_details(%L, false, true, 'instagram')$q$, vis));

  perform pg_temp.check_value('marketing yes implies whatsapp yes', null,
    $q$select string_agg(channel, ',' order by channel) from communication_consents where phone = '9811100001' and granted and source = 'check-in'$q$, 'marketing,whatsapp');
  perform pg_temp.check_value('customer lead source set', null, $q$select lead_source from customers where phone = '9811100001'$q$, 'Instagram');
  perform pg_temp.check_value('one visited lead from instagram', null,
    $q$select count(*)::text || ':' || max(stage) || ':' || max(source_code) from leads where phone = '9811100001'$q$, '1:visited:instagram');
  perform pg_temp.check_value('lead linked to customer', null,
    $q$select (l.customer_id = c.id)::text from leads l join customers c on c.phone = l.phone where l.phone = '9811100001'$q$, 'true');
  perform pg_temp.check_value('no call task for someone already here', null,
    $q$select count(*)::text from followup_tasks t join leads l on l.id = t.lead_id where l.phone = '9811100001' and t.status = 'open'$q$, '0');

  -- Saving again does not duplicate; an unticked box does not withdraw
  perform pg_temp.check('saving twice is safe', D, format($q$select public.record_check_in_details(%L, false, false, 'instagram')$q$, vis));
  perform pg_temp.check_value('still one lead', null, $q$select count(*)::text from leads where phone = '9811100001'$q$, '1');
  perform pg_temp.check_value('unticked keeps earlier yes', null,
    $q$select count(*)::text from communication_consents where phone = '9811100001' and granted$q$, '2');

  -- WhatsApp only
  perform set_config('request.jwt.claim.sub', M::text, true);
  execute 'set local role authenticated';
  vis2 := (public.open_visit(b2, '9811100002', 'Ravi Walkin')).id;
  execute 'reset role';
  perform pg_temp.check('manager records whatsapp only, no answer', M, format($q$select public.record_check_in_details(%L, true, false, null)$q$, vis2));
  perform pg_temp.check_value('whatsapp only recorded', null,
    $q$select string_agg(channel, ',') from communication_consents where phone = '9811100002' and granted$q$, 'whatsapp');
  perform pg_temp.check_value('no answer, no lead', null, $q$select count(*)::text from leads where phone = '9811100002'$q$, '0');
  perform pg_temp.check_value('no answer keeps Walk-in', null, $q$select lead_source from customers where phone = '9811100002'$q$, 'Walk-in');

  -- An enquiry already open (e.g. from a Google ad) keeps its source
  perform set_config('request.jwt.claim.sub', M::text, true);
  execute 'set local role authenticated';
  lead := (public.create_lead(jsonb_build_object('full_name', 'Sana Ad', 'phone', '9811100003', 'branch_id', b2, 'source_code', 'google_ads'))->>'id')::uuid;
  vis3 := (public.open_visit(b2, '9811100003', 'Sana Ad')).id;
  execute 'reset role';
  perform pg_temp.check('details for enquiry customer', M, format($q$select public.record_check_in_details(%L, false, false, 'referral')$q$, vis3));
  perform pg_temp.check_value('open enquiry not duplicated', null,
    $q$select count(*)::text || ':' || max(source_code) from leads where phone = '9811100003'$q$, '1:google_ads');

  -- A returning customer (already paid before) gets no acquisition lead
  select c.phone into old_phone from customers c join invoices i on i.customer_id = c.id and i.status = 'paid'
   where c.phone ~ '^[6-9][0-9]{9}$' and not exists (select 1 from leads l where l.phone = c.phone and private.lead_open(l.stage))
     and exists (select 1 from customer_visits cv where cv.customer_id = c.id and cv.branch_id = b2) limit 1;
  perform set_config('request.jwt.claim.sub', M::text, true);
  execute 'set local role authenticated';
  old_vis := (public.open_visit(b2, old_phone, null)).id;
  execute 'reset role';
  perform pg_temp.check('details for returning customer', M, format($q$select public.record_check_in_details(%L, true, false, 'website')$q$, old_vis));
  perform pg_temp.check_value('returning customer: no new lead', null,
    format($q$select count(*)::text from leads where phone = %L and source_code = 'website' and created_at > now() - interval '1 minute'$q$, old_phone), '0');
  perform pg_temp.check('nobody writes consents directly', D,
    $q$insert into communication_consents (org_id, phone, channel, granted, source) values ('00000000-0000-0000-0000-000000000025', '9811100009', 'whatsapp', true, 'x')$q$, 'permission denied');
end $$;

select case when ok then 'PASS' else 'FAIL' end as result, name, detail from results order by ok, name;
select count(*) filter (where ok) as passed, count(*) filter (where not ok) as failed from results;
rollback;
