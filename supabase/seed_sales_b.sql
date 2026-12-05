-- Sales Phase B demo data: appointments (past, today and the coming week) and missed calls.
-- Future bookings and missed calls go through the real functions (availability, no double-booking,
-- dedupe); past appointments for leads that became paid business are recorded directly, matching
-- the stylist and date of their real demo invoice. Run once after migration 13 and seed_crm.sql.
do $seed$
declare
  v_org   uuid := '00000000-0000-0000-0000-000000000025';
  v_owner uuid := (select id from public.profiles where org_id = '00000000-0000-0000-0000-000000000025' and role = 'owner' order by id limit 1);
  r record; s record; v jsonb; i int := 0; v_day date; v_res uuid; v_ref int := 0;
begin
  if exists (select 1 from public.appointments where org_id = v_org) then raise exception 'Appointment demo data is already loaded'; end if;
  perform set_config('request.jwt.claim.sub', v_owner::text, true);

  -- 1. Past appointments behind the converted leads (completed on the day of their paid invoice)
  for r in
    select l.id as lead_id, l.full_name, l.phone, l.customer_id, l.branch_id, c.invoice_id, c.business_date,
           se.service_id, se.performed_by, se.performed_at, sv.duration_min, cat.code as cat, se.visit_id, c.invoiced
      from public.lead_conversions c
      join public.leads l on l.id = c.lead_id
      join lateral (select x.* from public.invoice_items ii join public.service_entries x on x.id = ii.service_entry_id
                     where ii.invoice_id = c.invoice_id order by ii.amount desc limit 1) se on true
      join public.services sv on sv.id = se.service_id
      join public.service_categories cat on cat.id = sv.category_id
     where l.org_id = v_org
  loop
    v_ref := v_ref + 1;
    select br.id into v_res from public.booking_resources br where br.branch_id = r.branch_id and r.cat = any (br.categories)
       and not exists (select 1 from public.appointments a where a.resource_id = br.id
                        and tstzrange(a.starts_at, a.ends_at) && tstzrange(r.performed_at - make_interval(mins => r.duration_min), r.performed_at))
     order by br.code limit 1;
    continue when v_res is null;
    begin
      insert into public.appointments (org_id, ref, branch_id, lead_id, customer_id, customer_name, phone, service_id, employee_id, resource_id,
                                       starts_at, ends_at, status, source, est_value, visit_id, created_by, created_at)
      values (v_org, 'APT-DEMO-' || lpad(v_ref::text, 4, '0'), r.branch_id, r.lead_id, r.customer_id, r.full_name, r.phone, r.service_id,
              r.performed_by, v_res, r.performed_at - make_interval(mins => r.duration_min), r.performed_at, 'completed', 'staff', r.invoiced,
              r.visit_id, v_owner, r.performed_at - interval '3 days');
    exception when exclusion_violation then null;
    end;
  end loop;

  -- 2. No-shows: past appointments for the no-show leads
  for r in select l.* from public.leads l where l.org_id = v_org and l.stage = 'no_show' loop
    select s2.id, s2.duration_min into s from public.services s2 join public.service_categories c on c.id = s2.category_id
     where c.code = coalesce(r.service_category, 'HAIR') and s2.active order by s2.base_price desc limit 1;
    v_ref := v_ref + 1;
    begin
      insert into public.appointments (org_id, ref, branch_id, lead_id, customer_name, phone, service_id, employee_id, resource_id,
                                       starts_at, ends_at, status, source, est_value, created_by, created_at)
      select v_org, 'APT-DEMO-' || lpad(v_ref::text, 4, '0'), r.branch_id, r.id, r.full_name, r.phone, s.id, e.id, br.id,
             (private.ist_date(now()) - 2 + time '15:00') at time zone 'Asia/Kolkata',
             (private.ist_date(now()) - 2 + time '15:00') at time zone 'Asia/Kolkata' + make_interval(mins => s.duration_min),
             'no_show', 'staff', r.est_value, v_owner, r.created_at + interval '1 day'
        from public.employees e join public.designations d on d.id = e.designation_id
        join public.booking_resources br on br.branch_id = r.branch_id and coalesce(r.service_category, 'HAIR') = any (br.categories)
       where e.branch_id = r.branch_id and e.active and coalesce(r.service_category, 'HAIR') = any (d.service_categories)
       order by e.employee_code, br.code limit 1;
    exception when exclusion_violation then null;
    end;
  end loop;

  -- 3. Upcoming bookings for leads at "appointment booked / confirmed", through the booking function
  for r in select l.* from public.leads l where l.org_id = v_org and l.is_demo and l.lead_no like 'LD-DEMO-0%'
              and l.stage in ('appointment_booked', 'appointment_confirmed') order by l.lead_no loop
    select s2.id into s from public.services s2 join public.service_categories c on c.id = s2.category_id
     where c.code = coalesce(r.service_category, 'HAIR') and s2.active order by md5(s2.id::text || r.id::text) limit 1;
    v_day := private.ist_date(now()) + 1 + (abs(hashtext(r.id::text)) % 6);
    select x.starts_at into v from (select to_jsonb(a) as starts_at from public.appointment_availability(r.branch_id, s.id, v_day) a
                                     order by abs(extract(hour from a.starts_at at time zone 'Asia/Kolkata') - (11 + abs(hashtext(r.lead_no)) % 7)) limit 1) x;
    continue when v is null;
    perform public.book_appointment(jsonb_build_object('branch_id', r.branch_id, 'service_id', s.id, 'starts_at', v->>'starts_at',
              'employee_id', v->>'employee_id', 'phone', r.phone, 'customer_name', r.full_name, 'lead_id', r.id,
              'notes', 'Booked by phone (demo)', 'client_key', 'demo-apt-' || r.lead_no));
    if r.stage = 'appointment_confirmed' then
      perform public.update_appointment(a.id, 'confirm') from public.appointments a where a.client_key = 'demo-apt-' || r.lead_no;
    end if;
  end loop;

  -- 4. Regular customers booked for today's remaining hours and the next few days
  for r in select c.id, c.full_name, c.phone, coalesce(c.preferred_branch_id, (select id from public.branches where org_id = v_org order by code limit 1)) as branch_id
             from public.customers c where c.org_id = v_org and not exists (select 1 from public.leads l where l.phone = c.phone)
            order by md5(c.id::text || 'apt') limit 24 loop
    i := i + 1;
    select s2.id into s from public.services s2 join public.service_categories c on c.id = s2.category_id
     where s2.active and c.code in ('HAIR', 'COLOUR', 'SKIN', 'NAILS', 'HAND') order by md5(s2.id::text || r.id::text) limit 1;
    v_day := private.ist_date(now()) + (i % 5);
    select to_jsonb(a) into v from public.appointment_availability(r.branch_id, s.id, v_day) a
     order by md5(a.starts_at::text || r.id::text) limit 1;
    continue when v is null;
    perform public.book_appointment(jsonb_build_object('branch_id', r.branch_id, 'service_id', s.id, 'starts_at', v->>'starts_at',
              'employee_id', v->>'employee_id', 'phone', r.phone, 'customer_name', r.full_name, 'notes', 'Regular customer (demo)',
              'client_key', 'demo-apt-c' || i));
    if i % 3 = 0 then
      perform public.update_appointment(a.id, 'confirm') from public.appointments a where a.client_key = 'demo-apt-c' || i;
    end if;
  end loop;

  -- 5. Missed calls through the recovery function (new numbers, known leads, a repeat ring, an opted-out number, a bad number)
  perform public.ingest_missed_call(jsonb_build_object('provider_call_id', 'demo-mc-' || g, 'from_phone', '99991' || lpad((20000 + g * 53)::text, 5, '0'),
            'branch_id', (select id from public.branches where org_id = v_org order by code offset g % 4 limit 1),
            'called_at', now() - (g * 3) * interval '1 hour', 'demo', true))
    from generate_series(1, 6) g;
  perform public.ingest_missed_call(jsonb_build_object('provider_call_id', 'demo-mc-known-' || x.lead_no, 'from_phone', x.phone,
            'branch_id', x.branch_id, 'called_at', now() - interval '5 hours', 'demo', true))
    from (select lead_no, phone, branch_id from public.leads where org_id = v_org and stage in ('contacted', 'qualified') order by lead_no limit 3) x;
  perform public.ingest_missed_call(jsonb_build_object('provider_call_id', 'demo-mc-repeat', 'from_phone', '9999120053',
            'branch_id', (select id from public.branches where org_id = v_org order by code offset 1 limit 1), 'called_at', now() - interval '40 minutes', 'demo', true));
  perform public.ingest_missed_call(jsonb_build_object('provider_call_id', 'demo-mc-optout', 'from_phone', phone, 'branch_id', branch_id,
            'called_at', now() - interval '1 day', 'demo', true))
    from public.leads where org_id = v_org and stage = 'opted_out' limit 1;
  perform public.ingest_missed_call(jsonb_build_object('provider_call_id', 'demo-mc-invalid', 'from_phone', '0120-45', 'called_at', now() - interval '2 hours', 'demo', true));

  perform set_config('request.jwt.claim.sub', '', true);
end $seed$;

select (select count(*) from public.appointments) as appointments,
       (select count(*) from public.appointments where status = 'completed') as completed,
       (select count(*) from public.appointments where status in ('booked', 'confirmed')) as upcoming,
       (select count(*) from public.appointments where status = 'no_show') as no_shows,
       (select count(*) from public.missed_call_events) as missed_calls,
       (select string_agg(outcome || ':' || n, ' ') from (select outcome, count(*) n from public.missed_call_events group by 1) x) as outcomes;
