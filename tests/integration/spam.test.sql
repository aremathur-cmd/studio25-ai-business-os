-- =====================================================================
-- Spam and unwanted-call tests: blocking, warnings,
-- clean figures and access.
-- Run against a LOCAL or throwaway copy with migrations 1–14 and the seeds
-- applied — never production. One transaction, rolled back at the end.
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f tests/integration/spam.test.sql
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

do $$
declare
  O   uuid := 'a0000000-0000-0000-0000-000000000001';
  M   uuid := 'a0000000-0000-0000-0000-000000000002';   -- manager, S25-002
  A   uuid := 'a0000000-0000-0000-0000-000000000003';   -- stylist
  b2 uuid := (select id from public.branches where code = 'S25-002');
  v jsonb; v_lead uuid; n_before int; n_after int; payer text;
begin
  perform set_config('request.jwt.claim.sub', M::text, true);

  -- ---------- 1. Warnings, never automatic blocking ----------
  v := ingest_missed_call(jsonb_build_object('provider_call_id', 'sp-1', 'from_phone', '+91 140 123 4567', 'branch_id', b2));
  insert into results values ('A 140-series telemarketer is flagged, not chased', v->>'outcome' = 'invalid_number'
    and (v->'spam_flags') ? 'Telemarketing number (140 series)', v::text);
  perform ingest_missed_call(jsonb_build_object('provider_call_id', 'sp-2', 'from_phone', '9811188001', 'branch_id', b2, 'called_at', now() - interval '6 minutes'));
  perform ingest_missed_call(jsonb_build_object('provider_call_id', 'sp-3', 'from_phone', '9811188001', 'branch_id', b2, 'called_at', now() - interval '3 minutes'));
  v := ingest_missed_call(jsonb_build_object('provider_call_id', 'sp-4', 'from_phone', '9811188001', 'branch_id', b2, 'called_at', now()));
  v_lead := (v->>'lead_id')::uuid;
  insert into results values ('Three rings in 10 minutes from an unknown number are flagged', (v->'spam_flags') ? 'Rang 3 times in 10 minutes', v::text);
  perform pg_temp.check_value('The lead carries the warning but stays open', null,
    format($q$select (cardinality(spam_flags) > 0 and not is_spam and private.lead_open(stage))::text from leads where id = %L$q$, v_lead), 'true');
  perform pg_temp.check_value('Its callback still exists, marked possible spam', null,
    format($q$select (note like '%%possible spam%%')::text from followup_tasks where lead_id = %L and status = 'open' and kind = 'callback'$q$, v_lead), 'true');

  -- Two unanswered callbacks and nothing known
  perform set_config('request.jwt.claim.sub', M::text, true);
  perform log_lead_activity(v_lead, 'call_out', 'No answer', false);
  perform log_lead_activity(v_lead, 'call_out', 'No answer again', false);
  perform pg_temp.check_value('Two unanswered callbacks add a warning', null,
    format($q$select (spam_flags @> array['Two callbacks unanswered, nothing known about the caller'])::text from leads where id = %L$q$, v_lead), 'true');
  perform pg_temp.check('A person can clear the warning', M, format('select clear_spam_flags(%L)', v_lead));
  perform pg_temp.check_value('The warning is cleared', null, format('select cardinality(spam_flags)::text from leads where id = %L', v_lead), '0');

  -- ---------- 2. Marking spam ----------
  select count(*) into n_before from leads l where l.phone = '9811188001' and private.lead_open(l.stage);
  perform pg_temp.check('Spam needs a reason', M, format($q$select mark_spam(null, '', %L)$q$, v_lead), 'why');
  perform pg_temp.check('Reception marks it as spam', M, format($q$select mark_spam(null, 'Loan telemarketing', %L)$q$, v_lead));
  perform pg_temp.check_value('The lead closes as spam', null, format($q$select stage || '/' || is_spam from leads where id = %L$q$, v_lead), 'lost/true');
  perform pg_temp.check_value('Its follow-ups are cancelled', null,
    format($q$select count(*)::text from followup_tasks where lead_id = %L and status = 'open'$q$, v_lead), '0');
  perform pg_temp.check_value('A later call is logged only', M,
    $q$select ingest_missed_call('{"provider_call_id":"sp-5","from_phone":"9811188001"}'::jsonb)->>'outcome'$q$, 'blocked_spam');
  perform pg_temp.check_value('No new lead or callback after blocking', null,
    $q$select count(*)::text from leads where phone = '9811188001' and private.lead_open(stage)$q$, '0');
  perform pg_temp.check('A blocked number cannot be entered as a lead', M,
    $q$select create_lead('{"full_name":"X","phone":"9811188001","source_code":"manual"}'::jsonb)$q$, 'blocked as spam');
  perform pg_temp.check('A telemarketer number can be blocked directly', M, $q$select mark_spam('1401234567', 'Telemarketing')$q$);
  perform pg_temp.check_value('Its next call is logged only', M,
    $q$select ingest_missed_call('{"provider_call_id":"sp-6","from_phone":"+91 1401234567"}'::jsonb)->>'outcome'$q$, 'blocked_spam');

  select c.phone into payer from customers c join invoices i on i.customer_id = c.id and i.status = 'paid' limit 1;
  perform pg_temp.check('A paying customer cannot be blocked as spam', O, format($q$select mark_spam(%L, 'oops')$q$, payer), 'paying customer');

  -- ---------- 3. Figures and access ----------
  perform pg_temp.check_value('Spam is left out of enquiry counts', O,
    $q$select ((sales_overview(current_date - 1, current_date)->>'spam')::int >= 1
              and (sales_overview(current_date - 1, current_date)->>'leads')::int
                  = (select count(*) from leads where not is_spam and private.ist_date(created_at) between current_date - 1 and current_date))::text$q$, 'true');
  perform pg_temp.check('Stylists cannot mark spam', A, $q$select mark_spam('9811188002', 'x')$q$, 'permission');
  perform pg_temp.check('A manager unblocks a number', M, $q$select unblock_number('9811188001')$q$);
  perform pg_temp.check_value('After unblocking, a new enquiry is a new lead', M,
    $q$select (create_lead('{"full_name":"Back","phone":"9811188001","source_code":"manual"}'::jsonb) ? 'lead_no')::text$q$, 'true');
  perform pg_temp.check('Stylists cannot unblock', A, $q$select unblock_number('1401234567')$q$, 'permission');
  perform pg_temp.check_value('Stylists cannot see the blocked list', A, 'select count(*)::text from spam_numbers', '0');
end $$;

select case when ok then 'PASS' else 'FAIL' end as result, name, detail from results order by ok, name;

do $$
declare n int := (select count(*) from results where not ok);
begin
  if n > 0 then raise exception '% test(s) failed', n; end if;
  raise notice 'All % spam tests passed', (select count(*) from results);
end $$;

rollback;
