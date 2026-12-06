-- =====================================================================
-- Sales Phase B database tests: availability, booking without double-booking,
-- appointment lifecycle, missed-call recovery, follow-up engine and access.
-- Run against a LOCAL or throwaway copy with migrations 1–13 and the seeds (incl. seed_sales_b.sql)
-- applied — never production. One transaction, rolled back at the end.
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f tests/integration/sales-b.test.sql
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
  A   uuid := 'a0000000-0000-0000-0000-000000000003';   -- Arjun, senior stylist at S25-002
  M51 uuid := 'a0000000-0000-0000-0000-000000000004';
  b1 uuid := (select id from public.branches where code = 'S25-001');
  b2 uuid := (select id from public.branches where code = 'S25-002');
  arjun uuid := (select id from public.employees where employee_code = 'S25-002-E04');
  cut uuid := (select s.id from services s join service_categories c on c.id = s.category_id where c.code = 'HAIR' and s.active order by s.duration_min desc limit 1);
  facial uuid := (select s.id from services s join service_categories c on c.id = s.category_id where c.code = 'SKIN' and s.active limit 1);
  d date; v_start timestamptz; v jsonb; v2 jsonb; v_apt uuid; v_lead uuid; n int;
begin
  -- A working day for Arjun 3–9 days ahead with no leave
  select g::date into d from generate_series(private.ist_date(now()) + 3, private.ist_date(now()) + 9, interval '1 day') g
   where extract(dow from g) <> (select weekly_off from employees where id = arjun) order by g limit 1;
  delete from followup_tasks where appointment_id in (select id from appointments where employee_id = arjun and (starts_at at time zone 'Asia/Kolkata')::date = d);
  delete from appointments where employee_id = arjun and (starts_at at time zone 'Asia/Kolkata')::date = d;
  v_start := (d + time '12:00') at time zone 'Asia/Kolkata';

  -- ---------- 1. Availability ----------
  perform set_config('request.jwt.claim.sub', M::text, true);
  select count(*) into n from appointment_availability(b2, cut, d, arjun);
  insert into results values ('Arjun has free haircut slots that day', n > 5, n::text);
  select count(*) into n from appointment_availability(b2, cut, d) x
    join employees e on e.id = x.employee_id join designations g on g.id = e.designation_id where not 'HAIR' = any (g.service_categories);
  insert into results values ('Only people with the skill are offered', n = 0, n::text);
  select count(*) into n from appointment_availability(b2, cut, d) x
    join branch_hours h on h.branch_id = b2 and h.dow = extract(dow from d)
   where (x.starts_at at time zone 'Asia/Kolkata')::time < h.opens or (x.ends_at at time zone 'Asia/Kolkata')::time > h.closes;
  insert into results values ('Slots stay within opening hours', n = 0, n::text);
  select count(*) into n from appointment_availability(b2, cut, (select g::date from generate_series(private.ist_date(now()) + 1, private.ist_date(now()) + 7, interval '1 day') g
                                                                where extract(dow from g) = (select weekly_off from employees where id = arjun) limit 1), arjun);
  insert into results values ('Nobody is offered on their weekly off', n = 0, n::text);
  perform pg_temp.check('A manager cannot see another branch''s availability', M, format('select count(*) from appointment_availability(%L, %L, %L)', b1, cut, d), 'access');

  -- ---------- 2. Booking ----------
  perform set_config('request.jwt.claim.sub', M::text, true);
  v := book_appointment(jsonb_build_object('branch_id', b2, 'service_id', cut, 'starts_at', v_start, 'employee_id', arjun,
         'phone', '9811177001', 'customer_name', 'Booking Test', 'client_key', 'test-apt-0001'));
  v_apt := (v->>'id')::uuid;
  insert into results values ('An appointment is booked with a reference', v ? 'ref' and v->>'ref' like 'APT-%', v::text);
  perform pg_temp.check_value('A repeated request returns the same booking', M,
    format($q$select book_appointment(jsonb_build_object('branch_id', %L, 'service_id', %L, 'starts_at', %L, 'employee_id', %L,
            'phone', '9811177001', 'customer_name', 'Booking Test', 'client_key', 'test-apt-0001'))->>'replay'$q$, b2, cut, v_start, arjun), 'true');
  perform pg_temp.check('The same person cannot be double-booked', M,
    format($q$select book_appointment(jsonb_build_object('branch_id', %L, 'service_id', %L, 'starts_at', %L, 'employee_id', %L,
            'phone', '9811177002', 'customer_name', 'Second'))$q$, b2, cut, v_start + interval '10 minutes', arjun), 'just taken');
  perform pg_temp.check_value('The taken time is no longer offered for him', M,
    format($q$select count(*)::text from appointment_availability(%L, %L, %L, %L) where starts_at = %L$q$, b2, cut, d, arjun, v_start), '0');
  begin
    insert into appointments (org_id, ref, branch_id, customer_name, phone, service_id, employee_id, resource_id, starts_at, ends_at, status)
    select org_id, 'APT-RAW', branch_id, 'Raw', '9811177003', service_id, employee_id, resource_id, starts_at, ends_at, 'booked'
      from appointments where id = v_apt;
    insert into results values ('The database itself refuses a double booking', false, 'inserted');
  exception when exclusion_violation then insert into results values ('The database itself refuses a double booking', true, 'exclusion');
  end;
  perform pg_temp.check('Outside opening hours is refused', M,
    format($q$select book_appointment(jsonb_build_object('branch_id', %L, 'service_id', %L, 'starts_at', %L, 'phone', '9811177004', 'customer_name', 'Late'))$q$,
           b2, cut, (d + (select closes from branch_hours where branch_id = b2 and dow = extract(dow from d)) - interval '10 minutes') at time zone 'Asia/Kolkata'), 'opening hours');
  perform pg_temp.check('A stylist cannot be booked for a facial', M,
    format($q$select book_appointment(jsonb_build_object('branch_id', %L, 'service_id', %L, 'starts_at', %L, 'employee_id', %L, 'phone', '9811177005', 'customer_name', 'Skin'))$q$,
           b2, facial, v_start + interval '3 hours', arjun), 'does not do this service');
  perform pg_temp.check('The past cannot be booked', M,
    format($q$select book_appointment(jsonb_build_object('branch_id', %L, 'service_id', %L, 'starts_at', %L, 'phone', '9811177006', 'customer_name', 'Past'))$q$,
           b2, cut, now() - interval '1 hour'), 'future');
  perform pg_temp.check('Stylists cannot book', A,
    format($q$select book_appointment(jsonb_build_object('branch_id', %L, 'service_id', %L, 'starts_at', %L, 'phone', '9811177007', 'customer_name', 'X'))$q$,
           b2, cut, v_start + interval '4 hours'), 'permission');

  -- ---------- 3. Lifecycle with a lead ----------
  perform set_config('request.jwt.claim.sub', M::text, true);
  v := create_lead(jsonb_build_object('full_name', 'Lifecycle Lead', 'phone', '9811177010', 'source_code', 'instagram', 'branch_id', b2,
         'service_category', 'HAIR', 'est_value', 1500));
  v_lead := (v->>'id')::uuid;
  v2 := book_appointment(jsonb_build_object('branch_id', b2, 'service_id', cut, 'starts_at', v_start + interval '2 hours', 'employee_id', arjun,
          'phone', '9811177010', 'customer_name', 'Lifecycle Lead', 'lead_id', v_lead));
  perform pg_temp.check_value('Booking moves the lead to appointment booked', null, format('select stage from leads where id = %L', v_lead), 'appointment_booked');
  perform pg_temp.check_value('Sales follow-ups stop; a day-before reminder is set', null,
    format($q$select string_agg(kind, ',') from followup_tasks where lead_id = %L and status = 'open'$q$, v_lead), 'visit_reminder');
  perform pg_temp.check('Confirming the appointment', M, format($q$select update_appointment(%L, 'confirm')$q$, (v2->>'id')));
  perform pg_temp.check_value('Confirmation closes the reminder and moves the lead', null,
    format($q$select stage || '/' || (select count(*) from followup_tasks where lead_id = %L and status = 'open') from leads where id = %L$q$, v_lead, v_lead),
    'appointment_confirmed/0');
  perform pg_temp.check('Cannot check in on another day', M, format($q$select update_appointment(%L, 'check_in')$q$, (v2->>'id')), 'day of the appointment');
  perform pg_temp.check('Cannot mark a future no-show', M, format($q$select update_appointment(%L, 'no_show')$q$, (v2->>'id')), 'too early');
  perform pg_temp.check('Moving it to another time', M, format($q$select reschedule_appointment(%L, %L, %L)$q$, (v2->>'id'), v_start + interval '5 hours', arjun));
  perform pg_temp.check_value('The old slot is released and the new one held', null,
    format($q$select string_agg(status, ',' order by starts_at) from appointments where lead_id = %L$q$, v_lead), 'cancelled,booked');
  perform pg_temp.check('Cancelling needs a reason', M,
    format($q$select update_appointment((select id from appointments where lead_id = %L and status = 'booked'), 'cancel')$q$, v_lead), 'why');

  -- A no-show today, then recovery
  update appointments set starts_at = now() - interval '2 hours', ends_at = now() - interval '1 hour' where lead_id = v_lead and status = 'booked';
  perform pg_temp.check('Marking the no-show', M, format($q$select update_appointment((select id from appointments where lead_id = %L and status = 'booked'), 'no_show')$q$, v_lead));
  perform pg_temp.check_value('A no-show starts a recovery task', null,
    format($q$select stage || '/' || (select kind from followup_tasks where lead_id = %L and status = 'open') from leads where id = %L$q$, v_lead, v_lead),
    'no_show/no_show_recovery');

  -- Check-in opens the salon visit
  -- clear that person's and chair's other bookings in the next hour (rolled back at the end) so the move fits
  update appointments x set status = 'cancelled' from appointments me
   where me.id = v_apt and x.id <> v_apt and x.status in ('booked', 'confirmed', 'checked_in')
     and (x.employee_id = me.employee_id or x.resource_id = me.resource_id)
     and tstzrange(x.starts_at, x.ends_at) && tstzrange(now() - interval '1 minute', now() + interval '59 minutes');
  update appointments set status = 'booked', starts_at = now() - interval '1 minute', ends_at = now() + interval '59 minutes' where id = v_apt;
  perform pg_temp.check('Checking the customer in', M, format($q$select update_appointment(%L, 'check_in')$q$, v_apt));
  perform pg_temp.check_value('Check-in opens a visit for the customer', null,
    format($q$select (visit_id is not null and customer_id is not null)::text from appointments where id = %L$q$, v_apt), 'true');

  -- ---------- 4. Missed calls ----------
  perform set_config('request.jwt.claim.sub', M::text, true);
  v := ingest_missed_call(jsonb_build_object('provider_call_id', 'test-mc-1', 'from_phone', '+91 98111 77020', 'branch_id', b2));
  insert into results values ('A missed call creates a lead and a callback', v->>'outcome' = 'callback_scheduled' and v->>'lead_id' is not null, v::text);
  perform pg_temp.check_value('The callback falls within calling hours', null,
    format($q$select ((due_at at time zone 'Asia/Kolkata')::time between '10:00' and '20:00')::text from followup_tasks where id = %L$q$, v->>'task_id'), 'true');
  perform pg_temp.check_value('The same webhook twice does nothing new', M,
    $q$select ingest_missed_call('{"provider_call_id":"test-mc-1","from_phone":"9811177020"}'::jsonb)->>'replay'$q$, 'true');
  perform pg_temp.check_value('A second ring does not schedule a second call', M,
    $q$select ingest_missed_call('{"provider_call_id":"test-mc-2","from_phone":"9811177020"}'::jsonb)->>'outcome'$q$, 'merged');
  perform pg_temp.check_value('Still exactly one open callback', null,
    $q$select count(*)::text from followup_tasks t join leads l on l.id = t.lead_id where l.phone = '9811177020' and t.kind = 'callback' and t.status = 'open'$q$, '1');
  insert into contact_suppression (org_id, phone, reason) select org_id, '9811177030', 'test' from branches limit 1;
  perform pg_temp.check_value('A do-not-contact number gets no callback', M,
    $q$select ingest_missed_call('{"provider_call_id":"test-mc-3","from_phone":"9811177030"}'::jsonb)->>'outcome'$q$, 'suppressed');
  perform pg_temp.check_value('A bad number is recorded but not chased', M,
    $q$select ingest_missed_call('{"provider_call_id":"test-mc-4","from_phone":"12345"}'::jsonb)->>'outcome'$q$, 'invalid_number');

  -- ---------- 5. Follow-up engine ----------
  perform set_config('request.jwt.claim.sub', M::text, true);
  v := create_lead(jsonb_build_object('full_name', 'Engine Lead', 'phone', '9811177040', 'source_code', 'website', 'branch_id', b2, 'service_category', 'COLOUR'));
  update followup_tasks set status = 'done', outcome = 'test' where lead_id = (v->>'id')::uuid;
  perform pg_temp.check('The engine runs', M, 'select run_followup_engine()');
  perform pg_temp.check_value('It schedules the colour sequence''s first step', null,
    format($q$select step || ':' || kind from followup_tasks where lead_id = %L and status = 'open'$q$, v->>'id'), '1:call');
  update followup_tasks set status = 'done', outcome = 'test' where lead_id = (v->>'id')::uuid and status = 'open';
  update leads set contact_attempts = 6 where id = (v->>'id')::uuid;
  perform pg_temp.check('The engine runs again', M, 'select run_followup_engine()');
  perform pg_temp.check_value('At the attempt limit it stops and marks unreachable', null,
    format($q$select stage || '/' || (select count(*) from followup_tasks where lead_id = %L and status = 'open') from leads where id = %L$q$, v->>'id', v->>'id'),
    'unreachable/0');
  perform pg_temp.check_value('Converted and opted-out leads never get tasks', null,
    $q$select count(*)::text from followup_tasks t join leads l on l.id = t.lead_id where t.status = 'open' and l.stage in ('converted', 'opted_out', 'lost', 'not_interested')$q$, '0');
  perform pg_temp.check('Stylists cannot run the engine', A, 'select run_followup_engine()', 'permission');

  -- ---------- 6. Access ----------
  perform pg_temp.check_value('A manager sees only their branches'' appointments', M,
    format('select count(*) filter (where branch_id <> %L)::text from appointments', b2), '0');
  perform pg_temp.check_value('A stylist sees only their own appointments', A,
    'select count(*) filter (where employee_id <> private.current_employee_id())::text from appointments', '0');
  perform pg_temp.check('Appointments cannot be edited directly', M, format($q$update appointments set status = 'completed' where id = %L$q$, v_apt), 'permission');
  perform pg_temp.check('Another branch''s manager cannot change it', M51, format($q$select update_appointment(%L, 'complete')$q$, v_apt), 'access');
end $$;

select case when ok then 'PASS' else 'FAIL' end as result, name, detail from results order by ok, name;

do $$
declare n int := (select count(*) from results where not ok);
begin
  if n > 0 then raise exception '% test(s) failed', n; end if;
  raise notice 'All % Phase B tests passed', (select count(*) from results);
end $$;

rollback;
