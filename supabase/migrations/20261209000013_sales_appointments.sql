-- =====================================================================
-- Sales & Customer Engagement — Phase B: appointments, missed-call recovery
-- and the follow-up engine.
--   * Availability from branch hours, holidays, staff skills, weekly offs, leave,
--     attendance, existing bookings, chairs and rooms.
--   * Booking is atomic; the database itself refuses double-booking of a person or a
--     chair/room (exclusion constraints), so two receptionists cannot take the same slot.
--   * Check-in opens the salon visit; no-show starts a recovery task.
--   * Missed calls are idempotent by provider call id and create one callback per number
--     per window, at the next permitted calling time.
--   * The follow-up engine schedules the next step of a service-specific sequence and stops
--     on conversion, decline, opt-out or the attempt limit. Nothing is sent: tasks only.
-- =====================================================================
create schema if not exists extensions;
create extension if not exists btree_gist with schema extensions;

-- ---------- Branch hours and resources ----------
create table public.branch_hours (
  branch_id  uuid not null references public.branches(id),
  dow        smallint not null check (dow between 0 and 6),
  opens      time,                -- null = closed that day
  closes     time,
  primary key (branch_id, dow),
  check (opens is null or closes > opens)
);
insert into public.branch_hours (branch_id, dow, opens, closes)
select b.id, d, time '10:00', time '20:00' from public.branches b cross join generate_series(0, 6) d on conflict do nothing;

create table public.booking_resources (
  id          uuid primary key default gen_random_uuid(),
  org_id      uuid not null references public.organisations(id),
  branch_id   uuid not null references public.branches(id),
  code        text not null,
  name        text not null,
  kind        text not null check (kind in ('chair', 'room', 'station')),
  categories  text[] not null,
  active      boolean not null default true,
  unique (branch_id, code)
);
insert into public.booking_resources (org_id, branch_id, code, name, kind, categories)
select b.org_id, b.id, x.code, x.name, x.kind, x.cats from public.branches b cross join (values
  ('CH1', 'Chair 1', 'chair', array['HAIR','COLOUR','TREAT']), ('CH2', 'Chair 2', 'chair', array['HAIR','COLOUR','TREAT']),
  ('CH3', 'Chair 3', 'chair', array['HAIR','COLOUR','TREAT']), ('CH4', 'Chair 4', 'chair', array['HAIR','COLOUR','TREAT']),
  ('RM1', 'Treatment room', 'room', array['SKIN','WAX','AYUR']), ('MU1', 'Makeup studio', 'room', array['MAKEUP']),
  ('NS1', 'Nail and lash station', 'station', array['NAILS','LASH','HAND'])
) x(code, name, kind, cats) on conflict do nothing;

-- ---------- Appointments ----------
create table public.appointments (
  id             uuid primary key default gen_random_uuid(),
  org_id         uuid not null references public.organisations(id),
  ref            text not null,
  branch_id      uuid not null references public.branches(id),
  lead_id        uuid references public.leads(id),
  customer_id    uuid references public.customers(id),
  customer_name  text not null,
  phone          text not null check (phone ~ '^[6-9][0-9]{9}$'),
  service_id     uuid not null references public.services(id),
  employee_id    uuid not null references public.employees(id),
  resource_id    uuid not null references public.booking_resources(id),
  starts_at      timestamptz not null,
  ends_at        timestamptz not null,
  status         text not null default 'booked' check (status in ('booked', 'confirmed', 'checked_in', 'completed', 'cancelled', 'no_show')),
  source         text not null default 'staff' check (source in ('staff', 'mira', 'website', 'whatsapp')),
  est_value      numeric(12,2) not null default 0,
  notes          text,
  visit_id       uuid references public.customer_visits(id),
  cancel_reason  text,
  client_key     text,
  rescheduled_from uuid references public.appointments(id),
  created_by     uuid references public.profiles(id),
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  unique (org_id, ref),
  check (ends_at > starts_at),
  -- A person or a chair/room is never in two live appointments at once
  constraint appointments_no_double_staff exclude using gist
    (employee_id with =, tstzrange(starts_at, ends_at) with &&) where (status in ('booked', 'confirmed', 'checked_in')),
  constraint appointments_no_double_resource exclude using gist
    (resource_id with =, tstzrange(starts_at, ends_at) with &&) where (status in ('booked', 'confirmed', 'checked_in'))
);
create unique index appointments_client_key on public.appointments (org_id, client_key) where client_key is not null;
create index appointments_branch_time_idx on public.appointments (branch_id, starts_at);
create index appointments_lead_idx on public.appointments (lead_id);
create index appointments_phone_idx on public.appointments (org_id, phone);

-- ---------- Missed calls ----------
create table public.missed_call_events (
  id                uuid primary key default gen_random_uuid(),
  org_id            uuid not null references public.organisations(id),
  provider          text not null default 'simulated',
  provider_call_id  text not null,
  from_phone        text not null,
  branch_id         uuid references public.branches(id),
  called_at         timestamptz not null,
  lead_id           uuid references public.leads(id),
  task_id           uuid references public.followup_tasks(id),
  outcome           text not null default 'callback_scheduled'
                    check (outcome in ('callback_scheduled', 'merged', 'suppressed', 'invalid_number', 'resolved', 'escalated')),
  callback_at       timestamptz,
  is_demo           boolean not null default false,
  created_at        timestamptz not null default now(),
  unique (org_id, provider, provider_call_id)
);
create index missed_calls_phone_idx on public.missed_call_events (org_id, from_phone, called_at);

-- ---------- Follow-up sequences ----------
create table public.followup_sequences (
  org_id      uuid not null references public.organisations(id),
  code        text not null,
  name        text not null,
  categories  text[],          -- null = default sequence
  steps       jsonb not null,  -- [{"day":0,"hours":2,"kind":"call","note":"…"}, …] from the enquiry time
  active      boolean not null default true,
  primary key (org_id, code)
);
insert into public.followup_sequences (org_id, code, name, categories, steps)
select o.id, x.code, x.name, x.cats, x.steps::jsonb from public.organisations o cross join (values
  ('bridal', 'Bridal makeup', array['MAKEUP'],
   '[{"day":0,"hours":0.1,"kind":"call","note":"Call within minutes: date, venue, look"},{"day":1,"kind":"whatsapp","note":"Share bridal portfolio and trial options"},{"day":3,"kind":"call","note":"Offer a trial or consultation"},{"day":7,"kind":"call","note":"Check decision; offer a preferred slot"},{"day":14,"kind":"whatsapp","note":"Final follow-up before the date fills"}]'),
  ('chemical', 'Hair colour and treatments', array['COLOUR','TREAT'],
   '[{"day":0,"hours":2,"kind":"call","note":"Understand hair history; suggest a consultation"},{"day":1,"kind":"whatsapp","note":"Share transformation reels and price range"},{"day":3,"kind":"call","note":"Offer a consultation slot"},{"day":7,"kind":"call","note":"Final follow-up"}]'),
  ('beauty', 'Beauty, nails, lashes and Ayurveda', array['SKIN','WAX','HAND','NAILS','LASH','AYUR'],
   '[{"day":0,"hours":2,"kind":"call","note":"Answer questions; offer a slot"},{"day":1,"kind":"whatsapp","note":"Share service details and location"},{"day":5,"kind":"call","note":"Mention an approved offer if any"},{"day":7,"kind":"whatsapp","note":"Final follow-up"}]'),
  ('default', 'General enquiries', null,
   '[{"day":0,"hours":2,"kind":"call","note":"First contact"},{"day":1,"kind":"whatsapp","note":"Share booking options"},{"day":3,"kind":"call","note":"Follow up"},{"day":7,"kind":"call","note":"Final follow-up"}]')
) x(code, name, cats, steps) on conflict do nothing;

alter table public.followup_tasks add column if not exists step int;
alter table public.followup_tasks add column if not exists appointment_id uuid references public.appointments(id);
alter table public.followup_tasks drop constraint if exists followup_tasks_kind_check;
alter table public.followup_tasks add constraint followup_tasks_kind_check
  check (kind in ('call', 'whatsapp', 'callback', 'visit_reminder', 'review', 'no_show_recovery'));

-- =====================================================================
-- Helpers
-- =====================================================================
-- Next moment calls are allowed (calling hours, IST)
create or replace function private.next_call_time(p_org uuid, p_at timestamptz) returns timestamptz
language plpgsql stable security definer set search_path = public as $$
declare s public.comm_settings; v_local timestamp := p_at at time zone 'Asia/Kolkata';
begin
  select * into s from public.comm_settings where org_id = p_org;
  if v_local::time < s.calling_hours_start then
    return (v_local::date + s.calling_hours_start) at time zone 'Asia/Kolkata';
  elsif v_local::time > s.calling_hours_end - interval '15 minutes' then
    return (v_local::date + 1 + s.calling_hours_start) at time zone 'Asia/Kolkata';
  end if;
  return p_at;
end $$;

-- Can this employee do this service at this time? (skill, branch, weekly off, leave, absence)
create or replace function private.staff_can_work(p_emp uuid, p_service uuid, p_start timestamptz) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.employees e
      join public.designations d on d.id = e.designation_id
      join public.services s on s.id = p_service
      join public.service_categories c on c.id = s.category_id
     where e.id = p_emp and e.active and c.code = any (d.service_categories)
       and extract(dow from (p_start at time zone 'Asia/Kolkata')) <> e.weekly_off
       and not exists (select 1 from public.attendance a where a.employee_id = e.id
                        and a.work_date = (p_start at time zone 'Asia/Kolkata')::date
                        and a.status in ('absent', 'paid_leave', 'unpaid_leave', 'week_off', 'holiday'))
       and not exists (select 1 from public.leave_requests l where l.employee_id = e.id and l.status = 'approved'
                        and (p_start at time zone 'Asia/Kolkata')::date between l.from_date and l.to_date and not l.half_day)
       and not exists (select 1 from public.holidays h where h.org_id = e.org_id and h.holiday_date = (p_start at time zone 'Asia/Kolkata')::date)
  )
$$;

create or replace function private.within_hours(p_branch uuid, p_start timestamptz, p_end timestamptz) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.branch_hours h
                  where h.branch_id = p_branch and h.dow = extract(dow from (p_start at time zone 'Asia/Kolkata'))
                    and h.opens is not null
                    and (p_start at time zone 'Asia/Kolkata')::time >= h.opens
                    and (p_end at time zone 'Asia/Kolkata')::time <= h.closes
                    and (p_start at time zone 'Asia/Kolkata')::date = (p_end at time zone 'Asia/Kolkata')::date)
$$;

-- =====================================================================
-- Availability
-- =====================================================================
-- Free slots for a service on a date: every 30 minutes within opening hours, with who and where.
create or replace function public.appointment_availability(p_branch uuid, p_service uuid, p_date date, p_employee uuid default null)
returns table (starts_at timestamptz, ends_at timestamptz, employee_id uuid, employee_name text, resource_id uuid, resource_name text)
language plpgsql stable security definer set search_path = public as $$
declare v_dur int; v_cat text; h public.branch_hours; t timestamptz; v_end timestamptz;
begin
  perform private.require_branch_role(p_branch, 'owner', 'manager', 'receptionist');
  select s.duration_min, c.code into v_dur, v_cat from public.services s join public.service_categories c on c.id = s.category_id
   where s.id = p_service and s.active;
  if v_dur is null then raise exception 'Unknown service'; end if;
  select * into h from public.branch_hours where branch_id = p_branch and dow = extract(dow from p_date);
  if h.opens is null then return; end if;
  t := (p_date + h.opens) at time zone 'Asia/Kolkata';
  while t + make_interval(mins => v_dur) <= (p_date + h.closes) at time zone 'Asia/Kolkata' loop
    v_end := t + make_interval(mins => v_dur);
    if t > now() + interval '15 minutes' then
      return query
      select t, v_end, e.id, e.first_name || ' ' || e.last_name, r.id, r.name
        from public.employees e
        cross join lateral (
          select br.* from public.booking_resources br
           where br.branch_id = p_branch and br.active and v_cat = any (br.categories)
             and not exists (select 1 from public.appointments a where a.resource_id = br.id
                              and a.status in ('booked', 'confirmed', 'checked_in') and tstzrange(a.starts_at, a.ends_at) && tstzrange(t, v_end))
           order by br.code limit 1) r
       where e.branch_id = p_branch and (p_employee is null or e.id = p_employee)
         and private.staff_can_work(e.id, p_service, t)
         and not exists (select 1 from public.appointments a where a.employee_id = e.id
                          and a.status in ('booked', 'confirmed', 'checked_in') and tstzrange(a.starts_at, a.ends_at) && tstzrange(t, v_end))
       order by e.employee_code;
    end if;
    t := t + interval '30 minutes';
  end loop;
end $$;

-- =====================================================================
-- Appointment lifecycle
-- =====================================================================
-- p: {branch_id, service_id, starts_at, employee_id?, phone, customer_name, lead_id?, notes?, source?, client_key?}
create or replace function public.book_appointment(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := private.current_org_id();
  v_branch uuid := (p->>'branch_id')::uuid;
  v_service uuid := (p->>'service_id')::uuid;
  v_start timestamptz := (p->>'starts_at')::timestamptz;
  v_phone text := private.normalise_phone(p->>'phone');
  v_emp uuid := nullif(p->>'employee_id', '')::uuid;
  v_lead uuid := nullif(p->>'lead_id', '')::uuid;
  v_dur int; v_price numeric; v_cat text; v_end timestamptz; v_res uuid; v_id uuid; v_ref text; a public.appointments; v_cust uuid; l public.leads;
begin
  perform private.require_branch_role(v_branch, 'owner', 'manager', 'receptionist');
  if nullif(p->>'client_key', '') is not null then
    select * into a from public.appointments where org_id = v_org and client_key = p->>'client_key';
    if found then return jsonb_build_object('id', a.id, 'ref', a.ref, 'replay', true); end if;
  end if;
  if v_phone is null then raise exception 'Enter a valid 10-digit mobile number'; end if;
  if coalesce(trim(p->>'customer_name'), '') = '' then raise exception 'Enter the customer''s name'; end if;
  select s.duration_min, s.base_price, c.code into v_dur, v_price, v_cat from public.services s join public.service_categories c on c.id = s.category_id
   where s.id = v_service and s.org_id = v_org and s.active;
  if v_dur is null then raise exception 'Unknown service'; end if;
  if v_start is null or v_start < now() then raise exception 'Choose a time in the future'; end if;
  v_end := v_start + make_interval(mins => v_dur);
  if not private.within_hours(v_branch, v_start, v_end) then raise exception 'That time is outside the branch''s opening hours'; end if;
  if v_lead is not null then
    l := private.require_lead(v_lead);
    if l.phone <> v_phone then raise exception 'The phone number does not match the lead'; end if;
  end if;

  -- Serialise bookings for the branch so two people cannot take the last slot together
  perform pg_advisory_xact_lock(hashtext('booking:' || v_branch::text));
  if v_emp is null then
    select x.employee_id, x.resource_id into v_emp, v_res
      from public.appointment_availability(v_branch, v_service, (v_start at time zone 'Asia/Kolkata')::date) x
     where x.starts_at = v_start limit 1;
    if v_emp is null then raise exception 'Nobody qualified is free at that time; choose another slot'; end if;
  else
    if not exists (select 1 from public.employees where id = v_emp and branch_id = v_branch) then raise exception 'That person is not at this branch'; end if;
    if not private.staff_can_work(v_emp, v_service, v_start) then raise exception 'That person does not do this service or is off that day'; end if;
    select br.id into v_res from public.booking_resources br
     where br.branch_id = v_branch and br.active and v_cat = any (br.categories)
       and not exists (select 1 from public.appointments x where x.resource_id = br.id
                        and x.status in ('booked', 'confirmed', 'checked_in') and tstzrange(x.starts_at, x.ends_at) && tstzrange(v_start, v_end))
     order by br.code limit 1;
    if v_res is null then raise exception 'No chair or room is free at that time'; end if;
  end if;

  select id into v_cust from public.customers where org_id = v_org and phone = v_phone;
  v_ref := private.next_doc_no(v_org, 'APT');
  begin
    insert into public.appointments (org_id, ref, branch_id, lead_id, customer_id, customer_name, phone, service_id, employee_id, resource_id,
                                     starts_at, ends_at, source, est_value, notes, client_key, created_by)
    values (v_org, v_ref, v_branch, v_lead, v_cust, trim(p->>'customer_name'), v_phone, v_service, v_emp, v_res, v_start, v_end,
            coalesce(nullif(p->>'source', ''), 'staff'), coalesce(nullif(p->>'est_value', '')::numeric, v_price), nullif(trim(p->>'notes'), ''),
            nullif(p->>'client_key', ''), auth.uid())
    returning id into v_id;
  exception when exclusion_violation then
    raise exception 'That slot was just taken; choose another';
  end;
  -- Reminder the day before (separate from sales follow-ups) and the lead moves on
  insert into public.followup_tasks (org_id, lead_id, branch_id, kind, due_at, assigned_to, note, appointment_id)
  select v_org, v_lead, v_branch, 'visit_reminder',
         greatest(private.next_call_time(v_org, v_start - interval '1 day'), now() + interval '10 minutes'),
         coalesce((select assigned_to from public.leads where id = v_lead), auth.uid()), 'Confirm appointment ' || v_ref, v_id
   where v_lead is not null;
  if v_lead is not null then
    update public.leads set stage = 'appointment_booked', next_action = 'Confirm appointment ' || v_ref,
           next_action_at = v_start - interval '1 day', updated_at = now()
     where id = v_lead and private.lead_open(stage);
    update public.followup_tasks set status = 'cancelled', outcome = 'Appointment booked'
     where lead_id = v_lead and status = 'open' and appointment_id is null;
    perform private.lead_log(v_lead, 'stage', 'Appointment ' || v_ref || ' booked for ' ||
            to_char(v_start at time zone 'Asia/Kolkata', 'DD Mon HH24:MI'), jsonb_build_object('appointment_id', v_id));
    perform private.rescore(v_lead);
  end if;
  perform private.audit(v_org, 'appointment.book', 'appointment', v_id, jsonb_build_object('ref', v_ref, 'start', v_start));
  return jsonb_build_object('id', v_id, 'ref', v_ref, 'starts_at', v_start, 'ends_at', v_end, 'employee_id', v_emp, 'resource_id', v_res);
end $$;

create or replace function private.require_appointment(p_id uuid) returns public.appointments
language plpgsql stable security definer set search_path = public as $$
declare a public.appointments;
begin
  select * into a from public.appointments where id = p_id and org_id = private.current_org_id();
  if not found then raise exception 'Appointment not found'; end if;
  perform private.require_branch_role(a.branch_id, 'owner', 'manager', 'receptionist');
  return a;
end $$;

-- confirm | check_in | complete | no_show | cancel
create or replace function public.update_appointment(p_id uuid, p_action text, p_reason text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare a public.appointments := private.require_appointment(p_id); vis public.customer_visits; v_status text;
begin
  if a.status in ('completed', 'cancelled', 'no_show') then raise exception 'This appointment is already %', a.status; end if;
  if p_action = 'confirm' then
    if a.status <> 'booked' then raise exception 'Only a booked appointment can be confirmed'; end if;
    v_status := 'confirmed';
    update public.followup_tasks set status = 'done', outcome = 'Confirmed', done_by = auth.uid(), done_at = now()
     where appointment_id = p_id and kind = 'visit_reminder' and status = 'open';
  elsif p_action = 'check_in' then
    if (a.starts_at at time zone 'Asia/Kolkata')::date <> private.ist_date(now()) then raise exception 'Check in on the day of the appointment'; end if;
    vis := public.open_visit(a.branch_id, a.phone, a.customer_name);
    update public.appointments set visit_id = vis.id, customer_id = vis.customer_id where id = p_id;
    v_status := 'checked_in';
  elsif p_action = 'complete' then
    if a.status <> 'checked_in' then raise exception 'Check the customer in first'; end if;
    v_status := 'completed';
  elsif p_action = 'no_show' then
    if a.starts_at > now() then raise exception 'It is too early to mark a no-show'; end if;
    v_status := 'no_show';
  elsif p_action = 'cancel' then
    if coalesce(trim(p_reason), '') = '' then raise exception 'Say why it was cancelled'; end if;
    v_status := 'cancelled';
  else
    raise exception 'Unknown action';
  end if;
  update public.appointments set status = v_status, updated_at = now(),
         cancel_reason = case when v_status = 'cancelled' then trim(p_reason) else cancel_reason end
   where id = p_id;
  if v_status in ('cancelled', 'no_show') then
    update public.followup_tasks set status = 'cancelled', outcome = 'Appointment ' || v_status where appointment_id = p_id and status = 'open';
  end if;
  if a.lead_id is not null then
    update public.leads set updated_at = now(),
           stage = case v_status when 'confirmed' then 'appointment_confirmed' when 'checked_in' then 'visited'
                                 when 'completed' then 'service_completed' when 'no_show' then 'no_show'
                                 when 'cancelled' then 'appointment_cancelled' end,
           customer_id = coalesce(vis.customer_id, customer_id),
           next_action = case v_status when 'no_show' then 'Offer a new slot' when 'cancelled' then 'Offer another date'
                                       when 'completed' then 'Await payment verification' else next_action end,
           next_action_at = case when v_status in ('no_show', 'cancelled') then private.next_call_time(org_id, now() + interval '2 hours') else next_action_at end
     where id = a.lead_id and private.lead_open(stage);
    if v_status = 'no_show' then
      insert into public.followup_tasks (org_id, lead_id, branch_id, kind, due_at, assigned_to, note, appointment_id)
      select a.org_id, a.lead_id, a.branch_id, 'no_show_recovery', private.next_call_time(a.org_id, now() + interval '2 hours'),
             assigned_to, 'Missed ' || a.ref || ': offer a new slot', p_id
        from public.leads where id = a.lead_id and private.lead_open(stage);
    end if;
    perform private.lead_log(a.lead_id, 'stage', 'Appointment ' || a.ref || ': ' || replace(v_status, '_', ' ')
            || coalesce(' — ' || nullif(trim(p_reason), ''), ''), jsonb_build_object('appointment_id', p_id));
  end if;
  perform private.audit(a.org_id, 'appointment.' || p_action, 'appointment', p_id, jsonb_build_object('reason', p_reason));
  return jsonb_build_object('id', p_id, 'status', v_status);
end $$;

-- Moves an appointment: books the new slot and cancels the old one in one transaction
create or replace function public.reschedule_appointment(p_id uuid, p_starts_at timestamptz, p_employee uuid default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare a public.appointments := private.require_appointment(p_id); v jsonb;
begin
  if a.status not in ('booked', 'confirmed') then raise exception 'Only an upcoming appointment can be moved'; end if;
  update public.appointments set status = 'cancelled', cancel_reason = 'Rescheduled', updated_at = now() where id = p_id;
  update public.followup_tasks set status = 'cancelled', outcome = 'Rescheduled' where appointment_id = p_id and status = 'open';
  v := public.book_appointment(jsonb_build_object('branch_id', a.branch_id, 'service_id', a.service_id, 'starts_at', p_starts_at,
         'employee_id', p_employee, 'phone', a.phone, 'customer_name', a.customer_name, 'lead_id', a.lead_id, 'notes', a.notes,
         'source', a.source, 'est_value', a.est_value));
  update public.appointments set rescheduled_from = p_id where id = (v->>'id')::uuid;
  return v || jsonb_build_object('rescheduled_from', a.ref);
end $$;

-- =====================================================================
-- Missed-call recovery
-- =====================================================================
-- Idempotent by (provider, provider_call_id). Callable by staff now and by the telephony
-- webhook later (through the server, with its signature verified there).
-- p: {provider?, provider_call_id, from_phone, branch_id?, called_at?, demo?}
create or replace function public.ingest_missed_call(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := private.current_org_id();
  v_phone text := private.normalise_phone(p->>'from_phone');
  v_branch uuid := nullif(p->>'branch_id', '')::uuid;
  v_at timestamptz := coalesce(nullif(p->>'called_at', '')::timestamptz, now());
  ev public.missed_call_events; l public.leads; v_lead uuid; v_task uuid; v_due timestamptz; v_outcome text; v jsonb; v_name text;
begin
  perform private.crm_role_ok();
  if coalesce(p->>'provider_call_id', '') = '' then raise exception 'Missing call id'; end if;
  select * into ev from public.missed_call_events
   where org_id = v_org and provider = coalesce(nullif(p->>'provider', ''), 'simulated') and provider_call_id = p->>'provider_call_id';
  if found then return jsonb_build_object('id', ev.id, 'outcome', ev.outcome, 'lead_id', ev.lead_id, 'replay', true); end if;
  if v_branch is not null then perform private.require_branch(v_branch); end if;

  if v_phone is null then
    v_outcome := 'invalid_number';
  elsif exists (select 1 from public.contact_suppression where org_id = v_org and phone = v_phone) then
    v_outcome := 'suppressed';
  else
    -- Existing open lead for this number (any service), else a new missed-call lead
    select * into l from public.leads where org_id = v_org and phone = v_phone and private.lead_open(stage)
     order by updated_at desc limit 1;
    if found then
      v_lead := l.id;
      update public.leads set inbound_replies = inbound_replies + 1, updated_at = now() where id = l.id;
      perform private.lead_log(l.id, 'missed_call', 'Missed call at ' || to_char(v_at at time zone 'Asia/Kolkata', 'DD Mon HH24:MI'));
    else
      select full_name into v_name from public.customers where org_id = v_org and phone = v_phone;
      v := public.create_lead(jsonb_build_object('full_name', coalesce(v_name, 'Caller ' || right(v_phone, 4)), 'phone', v_phone,
             'branch_id', v_branch, 'source_code', 'missed_call', 'note', 'Created from a missed call'));
      v_lead := (v->>'id')::uuid;
      update public.followup_tasks set status = 'cancelled', outcome = 'Replaced by missed-call callback' where lead_id = v_lead and status = 'open';
      perform private.lead_log(v_lead, 'missed_call', 'Missed call at ' || to_char(v_at at time zone 'Asia/Kolkata', 'DD Mon HH24:MI'));
    end if;
    -- One open callback per number: repeated rings only add to the timeline
    select t.id into v_task from public.followup_tasks t join public.leads x on x.id = t.lead_id
     where x.org_id = v_org and x.phone = v_phone and t.kind = 'callback' and t.status = 'open' limit 1;
    if v_task is not null then
      v_outcome := 'merged';
    else
      v_due := private.next_call_time(v_org, greatest(v_at, now()) + interval '5 minutes');
      insert into public.followup_tasks (org_id, lead_id, branch_id, kind, due_at, assigned_to, note)
      select v_org, v_lead, coalesce(branch_id, v_branch), 'callback', v_due, assigned_to, 'Return missed call' from public.leads where id = v_lead
      returning id into v_task;
      update public.leads set next_action = 'Return missed call', next_action_at = v_due,
             stage = case when stage = 'new' then 'callback_requested' else stage end where id = v_lead;
      v_outcome := 'callback_scheduled';
    end if;
    perform private.rescore(v_lead);
  end if;
  insert into public.missed_call_events (org_id, provider, provider_call_id, from_phone, branch_id, called_at, lead_id, task_id, outcome,
                                         callback_at, is_demo)
  values (v_org, coalesce(nullif(p->>'provider', ''), 'simulated'), p->>'provider_call_id', coalesce(v_phone, left(coalesce(p->>'from_phone', ''), 20)),
          v_branch, v_at, v_lead, v_task, v_outcome, v_due, coalesce((p->>'demo')::boolean, false))
  returning * into ev;
  perform private.audit(v_org, 'missed_call.ingest', 'missed_call', ev.id, jsonb_build_object('outcome', v_outcome));
  return jsonb_build_object('id', ev.id, 'outcome', v_outcome, 'lead_id', v_lead, 'task_id', v_task, 'callback_at', v_due);
end $$;

-- =====================================================================
-- Follow-up engine
-- =====================================================================
-- For open leads with no open task: schedule the next step of their sequence. Stops at the
-- attempt limit (lead → unreachable), and never for converted, lost or opted-out leads.
-- Owner or manager now; a scheduled n8n job through the server later.
create or replace function public.run_followup_engine() returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := private.current_org_id(); s public.comm_settings; l record; v_seq public.followup_sequences;
  v_step jsonb; v_n int; v_due timestamptz; v_made int := 0; v_closed int := 0; v_done int;
begin
  perform private.require_role('owner', 'manager');
  select * into s from public.comm_settings where org_id = v_org;
  for l in select x.* from public.leads x
            where x.org_id = v_org and private.lead_open(x.stage)
              and x.stage not in ('appointment_booked', 'appointment_confirmed', 'visited', 'service_completed')
              and (private.current_app_role() = 'owner' or x.branch_id = any (private.accessible_branch_ids()))
              and not exists (select 1 from public.followup_tasks t where t.lead_id = x.id and t.status = 'open')
  loop
    if l.contact_attempts >= s.max_contact_attempts then
      update public.leads set stage = 'unreachable', next_action = 'Wait for the customer to get in touch', next_action_at = null, updated_at = now()
       where id = l.id and stage <> 'unreachable';
      if found then perform private.lead_log(l.id, 'system', 'Attempt limit reached; sales follow-ups stopped'); v_closed := v_closed + 1; end if;
      continue;
    end if;
    select * into v_seq from public.followup_sequences
     where org_id = v_org and active and (l.service_category = any (categories)) limit 1;
    if not found then select * into v_seq from public.followup_sequences where org_id = v_org and code = 'default'; end if;
    select count(*) into v_done from public.followup_tasks where lead_id = l.id and step is not null;
    v_n := v_done + 1;
    v_step := v_seq.steps -> (v_n - 1);
    if v_step is null then
      update public.leads set stage = 'followup_pending', next_action = 'Sequence finished; re-engage later if permitted', next_action_at = null,
             updated_at = now() where id = l.id;
      continue;
    end if;
    v_due := private.next_call_time(v_org, greatest(now() + interval '10 minutes',
               l.created_at + make_interval(days => (v_step->>'day')::int) + coalesce((v_step->>'hours')::numeric, 0) * interval '1 hour'));
    if v_step->>'kind' = 'whatsapp' and exists (select 1 from public.communication_consents c
                                                where c.org_id = v_org and c.phone = l.phone and c.channel = 'whatsapp' and not c.granted) then
      v_step := jsonb_set(v_step, '{kind}', '"call"');
    end if;
    insert into public.followup_tasks (org_id, lead_id, branch_id, kind, due_at, assigned_to, note, step)
    values (v_org, l.id, l.branch_id, v_step->>'kind', v_due, l.assigned_to, v_step->>'note', v_n);
    update public.leads set next_action = v_step->>'note', next_action_at = v_due, updated_at = now() where id = l.id;
    perform private.lead_log(l.id, 'followup', v_seq.name || ' step ' || v_n || ': ' || (v_step->>'note'));
    v_made := v_made + 1;
  end loop;
  perform private.audit(v_org, 'followup.engine', 'organisation', v_org, jsonb_build_object('scheduled', v_made, 'stopped', v_closed));
  return jsonb_build_object('scheduled', v_made, 'stopped', v_closed);
end $$;

-- =====================================================================
-- Reports
-- =====================================================================
create or replace function public.appointment_summary(p_from date, p_to date, p_branch uuid default null) returns jsonb
language sql stable security invoker set search_path = public as $$
  select jsonb_build_object(
    'booked', count(*),
    'upcoming', count(*) filter (where status in ('booked', 'confirmed') and starts_at > now()),
    'confirmed', count(*) filter (where status = 'confirmed'),
    'completed', count(*) filter (where status = 'completed'),
    'checked_in', count(*) filter (where status = 'checked_in'),
    'cancelled', count(*) filter (where status = 'cancelled' and coalesce(cancel_reason, '') <> 'Rescheduled'),
    'no_show', count(*) filter (where status = 'no_show'),
    'value', coalesce(sum(est_value) filter (where status not in ('cancelled', 'no_show')), 0))
  from public.appointments
  where (starts_at at time zone 'Asia/Kolkata')::date between p_from and p_to and (p_branch is null or branch_id = p_branch)
$$;

-- =====================================================================
-- Row-level security
-- =====================================================================
alter table public.branch_hours        enable row level security;
alter table public.booking_resources   enable row level security;
alter table public.appointments        enable row level security;
alter table public.missed_call_events  enable row level security;
alter table public.followup_sequences  enable row level security;

create policy branch_hours_read on public.branch_hours for select to authenticated
  using (branch_id in (select id from public.branches where org_id = (select private.current_org_id())));
create policy resources_read on public.booking_resources for select to authenticated
  using (org_id = (select private.current_org_id()));
create policy appointments_read on public.appointments for select to authenticated
  using (org_id = (select private.current_org_id()) and (
    (select private.current_app_role()) = 'owner'
    or ((select private.current_app_role()) in ('manager', 'receptionist') and branch_id = any ((select private.accessible_branch_ids())::uuid[]))
    or employee_id = (select private.current_employee_id())));
create policy missed_calls_read on public.missed_call_events for select to authenticated
  using (org_id = (select private.current_org_id()) and (
    (select private.current_app_role()) = 'owner'
    or ((select private.current_app_role()) in ('manager', 'receptionist')
        and (branch_id is null or branch_id = any ((select private.accessible_branch_ids())::uuid[])))));
create policy sequences_read on public.followup_sequences for select to authenticated
  using (org_id = (select private.current_org_id()));

revoke all on public.branch_hours, public.booking_resources, public.appointments, public.missed_call_events, public.followup_sequences from anon;
revoke insert, update, delete on public.branch_hours, public.booking_resources, public.appointments, public.missed_call_events,
  public.followup_sequences from authenticated;
grant select on public.branch_hours, public.booking_resources, public.appointments, public.missed_call_events, public.followup_sequences to authenticated;

revoke all on function private.next_call_time(uuid, timestamptz), private.staff_can_work(uuid, uuid, timestamptz),
  private.within_hours(uuid, timestamptz, timestamptz), private.require_appointment(uuid) from public, anon;
revoke execute on function public.appointment_availability(uuid, uuid, date, uuid), public.book_appointment(jsonb),
  public.update_appointment(uuid, text, text), public.reschedule_appointment(uuid, timestamptz, uuid), public.ingest_missed_call(jsonb),
  public.run_followup_engine(), public.appointment_summary(date, date, uuid) from public, anon;
grant execute on function public.appointment_availability(uuid, uuid, date, uuid), public.book_appointment(jsonb),
  public.update_appointment(uuid, text, text), public.reschedule_appointment(uuid, timestamptz, uuid), public.ingest_missed_call(jsonb),
  public.run_followup_engine(), public.appointment_summary(date, date, uuid) to authenticated;
