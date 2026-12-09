-- =====================================================================
-- Retention tests: due list access by role and branch, revisit gaps, revisit reminders
-- (marketing consent, approved marketing template, once per visit, STOP respected, bulk),
-- next-day thank-you / review requests, loyalty numbers and lifetime attribution.
-- Run against a LOCAL or throwaway copy with migrations 1–25 — never production.
-- =====================================================================
begin;

create temp table results (name text, ok boolean, detail text) on commit drop;
grant all on results to authenticated, anon;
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
  M   uuid := 'a0000000-0000-0000-0000-000000000002';
  A   uuid := 'a0000000-0000-0000-0000-000000000003';
  M51 uuid := 'a0000000-0000-0000-0000-000000000004';
  ACC uuid := 'a0000000-0000-0000-0000-000000000005';
  D   uuid := 'a0000000-0000-0000-0000-000000000006';
  b1 uuid := (select id from public.branches where code = 'S25-001');
  b2 uuid := (select id from public.branches where code = 'S25-002');
  v jsonb; r1 record; r2 record; n int; v_phone text; v_auto text; inv uuid; cnt int;
begin
  -- ---------- Who sees what ----------
  perform pg_temp.check('stylist cannot see the due list', A, $q$select count(*) from public.retention_due()$q$, 'front desk');
  perform pg_temp.check('accountant cannot see the due list', ACC, $q$select count(*) from public.retention_due()$q$, 'front desk');
  perform pg_temp.check('desk sees the due list', D, $q$select count(*) from public.retention_due()$q$);
  perform pg_temp.check_value('Sector 119 desk sees only Sector 119', D,
    format($q$select count(*)::text from public.retention_due() where branch <> (select name from branches where id = %L)$q$, b2), '0');
  perform pg_temp.check('desk cannot ask for another branch', D, format($q$select count(*) from public.retention_due(%L)$q$, b1), 'access');
  perform pg_temp.check('stylist cannot see loyalty numbers', A, $q$select public.retention_summary()$q$, 'front desk');
  perform pg_temp.check('only owner sets revisit gaps', M, $q$select public.set_retention_rule((select id from service_categories where code = 'HAIR'), 30)$q$, 'permission');
  perform pg_temp.check('gap out of range refused', O, $q$select public.set_retention_rule((select id from service_categories where code = 'HAIR'), 3)$q$, '7 to 365');
  perform pg_temp.check('owner sets the haircut gap', O, $q$select public.set_retention_rule((select id from service_categories where code = 'HAIR'), 30)$q$);
  insert into results values ('haircut gap saved', (select revisit_days from retention_rules r join service_categories c on c.id = r.category_id where c.code = 'HAIR') = 30, null);

  -- ---------- Pick a due customer (owner view) ----------
  perform set_config('request.jwt.claim.sub', O::text, true);
  execute 'set local role authenticated';
  select * into r1 from public.retention_due(null, 30) x where not x.upcoming_appointment and x.whatsapp_ok order by x.due_date limit 1;
  execute 'reset role';
  insert into results values ('there is a due customer to test with', r1.customer_id is not null, null);
  select phone into v_phone from customers where id = r1.customer_id;
  delete from communication_consents where phone = v_phone and channel = 'marketing';

  -- ---------- Revisit reminder rules ----------
  perform pg_temp.check('no reminder without marketing consent', O,
    format($q$select public.send_revisit_reminder(%L, %L)$q$, r1.customer_id, r1.category_id), 'marketing consent');
  insert into communication_consents (org_id, phone, channel, granted, source) values
    ((select org_id from customers where id = r1.customer_id), v_phone, 'marketing', true, 'test opt-in');
  perform pg_temp.check('no reminder without an approved template', O,
    format($q$select public.send_revisit_reminder(%L, %L)$q$, r1.customer_id, r1.category_id), 'No approved revisit');
  perform pg_temp.check('revisit template must be marketing', M,
    $q$select public.save_wa_template('{"key":"revisit_two","name":"Revisit two","category":"utility","purpose":"revisit","body":"Hi {{name}}, time for your next visit"}')$q$, 'marketing');
  perform pg_temp.check('owner approves the revisit template', O,
    $q$select public.set_wa_template_status((select id from wa_templates where key = 'revisit_reminder'), 'approved')$q$);
  perform pg_temp.check_value('reminder saved as demo, not sent', O,
    format($q$select public.send_revisit_reminder(%L, %L)->>'status'$q$, r1.customer_id, r1.category_id), 'simulated');
  insert into results values ('reminder names the service and branch',
    (select body from wa_messages where purpose = 'revisit' order by created_at desc limit 1) like 'Hi %since your ' || r1.service || ' at Studio 25, %', null);
  perform pg_temp.check('second reminder for the same visit refused', O,
    format($q$select public.send_revisit_reminder(%L, %L)$q$, r1.customer_id, r1.category_id), 'Already reminded');
  perform pg_temp.check_value('due list shows it was reminded', O,
    format($q$select reminded::text from public.retention_due(null, 30) where customer_id = %L and category_id = %L$q$, r1.customer_id, r1.category_id), 'true');
  perform pg_temp.check('stylist cannot send reminders', A,
    format($q$select public.send_revisit_reminder(%L, %L)$q$, r1.customer_id, r1.category_id), 'front desk');

  -- Opted-out customers are never reminded
  perform set_config('request.jwt.claim.sub', O::text, true);
  execute 'set local role authenticated';
  select * into r2 from public.retention_due(null, 30) x where x.customer_id <> r1.customer_id and not x.upcoming_appointment and not x.reminded order by x.due_date limit 1;
  execute 'reset role';
  select phone into v_phone from customers where id = r2.customer_id;
  insert into communication_consents (org_id, phone, channel, granted, source)
  values ((select org_id from customers where id = r2.customer_id), v_phone, 'marketing', true, 'test')
  on conflict (org_id, phone, channel) do update set granted = true;
  insert into communication_consents (org_id, phone, channel, granted, source)
  values ((select org_id from customers where id = r2.customer_id), v_phone, 'whatsapp', false, 'test STOP')
  on conflict (org_id, phone, channel) do update set granted = false;
  perform pg_temp.check('customer who said STOP is never reminded', O,
    format($q$select public.send_revisit_reminder(%L, %L)$q$, r2.customer_id, r2.category_id), 'withdrew WhatsApp');

  -- Bulk
  perform pg_temp.check('desk cannot bulk-send', D, $q$select public.queue_revisit_reminders()$q$, 'permission');
  perform set_config('request.jwt.claim.sub', O::text, true);
  execute 'set local role authenticated';
  v := public.queue_revisit_reminders();
  execute 'reset role';
  insert into results values ('bulk sends only to consenting customers', (v->>'queued')::int >= 0
    and not exists (select 1 from retention_contacts rc join customers c on c.id = rc.customer_id
                    where not exists (select 1 from communication_consents cc where cc.phone = c.phone and cc.channel = 'marketing' and cc.granted)), v::text);

  -- ---------- Next-day thank-you / review ----------
  select i.id into inv from invoices i join customers c on c.id = i.customer_id
   where i.status = 'paid' and c.phone ~ '^[6-9][0-9]{9}$'
     and not exists (select 1 from communication_consents cc where cc.phone = c.phone and cc.channel = 'whatsapp' and not cc.granted)
     and not private.is_blocked(i.org_id, c.phone)
   order by i.business_date desc limit 1;
  update invoices set business_date = private.ist_date(now()) - 1 where id = inv;
  update wa_templates set status = 'approved' where key = 'review_request';
  delete from wa_messages where purpose = 'review';
  v_auto := (select 'x');
  perform set_config('request.jwt.claim.sub', O::text, true);
  execute 'set local role authenticated';
  v := public.wa_queue_appointment_messages();
  execute 'reset role';
  insert into results values ('review request prepared the day after a paid visit', exists (select 1 from wa_messages where invoice_id = inv and purpose = 'review'), v::text);
  insert into results values ('review request has the branch review link',
    (select body from wa_messages where invoice_id = inv and purpose = 'review') like '%http%', null);
  select count(*) into cnt from wa_messages where purpose = 'review';
  perform set_config('request.jwt.claim.sub', O::text, true);
  execute 'set local role authenticated';
  v := public.wa_queue_appointment_messages();
  execute 'reset role';
  insert into results values ('no second review request', (select count(*) from wa_messages where purpose = 'review') = cnt, v::text);
  insert into results values ('review requests are not marketing (no marketing consent needed)',
    (select category from wa_templates where key = 'review_request') = 'utility', null);

  -- ---------- Numbers ----------
  perform set_config('request.jwt.claim.sub', O::text, true);
  execute 'set local role authenticated';
  v := public.retention_summary();
  execute 'reset role';
  insert into results values ('summary has repeat rate and gap', (v->>'repeat_pct') is not null and (v->>'avg_gap_days') is not null, v::text);
  insert into results values ('summary counts reminders sent', (v->>'reminders_30')::int >= 1, v::text);
  perform pg_temp.check('manager cannot see lifetime attribution', M, $q$select public.attribution_lifetime(current_date - 30, current_date)$q$, 'permission');
  perform pg_temp.check('accountant sees lifetime attribution', ACC, $q$select public.attribution_lifetime(current_date - 60, current_date)$q$);
  perform pg_temp.check('nobody writes reminders directly', O,
    format($q$insert into retention_contacts (org_id, customer_id, category_id, due_date) values ((select org_id from customers limit 1), %L, %L, current_date)$q$, r1.customer_id, r1.category_id), 'permission denied');
end $$;

select case when ok then 'PASS' else 'FAIL' end as result, name, detail from results order by ok, name;
select count(*) filter (where ok) as passed, count(*) filter (where not ok) as failed from results;
rollback;
