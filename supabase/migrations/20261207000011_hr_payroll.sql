-- =====================================================================
-- Milestone 4 — HR and payroll (OS 04 People)
-- Attendance, weekly offs, holidays, leave, versioned incentive schemes
-- (progressive slabs or flat rates, chosen per designation), salary
-- advances, and the monthly payroll run:
--   calculate → branch managers verify → accountant verifies → owner approves → paid
-- Incentives are earned only on approved services whose invoice is paid and whose
-- payments are verified; a service is counted once, late verifications carry into the
-- next run, and voided invoices reverse in the next run. Approved months are locked.
-- Statutory figures (PF / ESI) are illustrative and must be validated by an accountant.
-- =====================================================================

-- ---------- People: weekly off ----------
alter table public.employees add column if not exists weekly_off smallint not null default 2
  check (weekly_off between 0 and 6);   -- 0 = Sunday … 6 = Saturday

create type public.attendance_status as enum
  ('present', 'half_day', 'absent', 'paid_leave', 'unpaid_leave', 'week_off', 'holiday');

-- ---------- Settings ----------
create table public.payroll_settings (
  org_id               uuid primary key references public.organisations(id),
  shift_start          time not null default '10:00',
  late_grace_min       int not null default 15 check (late_grace_min between 0 and 120),
  divisor_days         int not null default 26 check (divisor_days between 20 and 31),
  casual_leave_per_year numeric(4,1) not null default 12 check (casual_leave_per_year between 0 and 60),
  sick_leave_per_year  numeric(4,1) not null default 6 check (sick_leave_per_year between 0 and 60),
  pf_enabled           boolean not null default true,
  pf_rate_pct          numeric(5,2) not null default 12 check (pf_rate_pct between 0 and 30),
  pf_basic_pct         numeric(5,2) not null default 50 check (pf_basic_pct between 0 and 100),
  pf_wage_ceiling      numeric(12,2) not null default 15000 check (pf_wage_ceiling >= 0),
  esi_enabled          boolean not null default true,
  esi_rate_pct         numeric(5,2) not null default 0.75 check (esi_rate_pct between 0 and 10),
  esi_gross_ceiling    numeric(12,2) not null default 21000 check (esi_gross_ceiling >= 0),
  incentive_needs_verified_payment boolean not null default true,
  updated_by           uuid references public.profiles(id),
  updated_at           timestamptz not null default now()
);

create table public.holidays (
  org_id        uuid not null references public.organisations(id),
  holiday_date  date not null,
  name          text not null check (length(name) between 2 and 80),
  primary key (org_id, holiday_date)
);

-- ---------- Attendance and leave ----------
create table public.attendance (
  id            uuid primary key default gen_random_uuid(),
  org_id        uuid not null references public.organisations(id),
  branch_id     uuid not null references public.branches(id),
  employee_id   uuid not null references public.employees(id),
  work_date     date not null,
  status        public.attendance_status not null,
  clock_in      timestamptz,
  clock_out     timestamptz,
  late_minutes  int not null default 0 check (late_minutes >= 0),
  source        text not null default 'manager' check (source in ('self', 'manager', 'leave', 'system')),
  note          text,
  marked_by     uuid references public.profiles(id),
  updated_at    timestamptz not null default now(),
  unique (employee_id, work_date),
  check (clock_out is null or clock_in is null or clock_out >= clock_in)
);
create index attendance_branch_date_idx on public.attendance (branch_id, work_date);

create table public.leave_requests (
  id            uuid primary key default gen_random_uuid(),
  org_id        uuid not null references public.organisations(id),
  branch_id     uuid not null references public.branches(id),
  employee_id   uuid not null references public.employees(id),
  leave_type    text not null check (leave_type in ('casual', 'sick', 'unpaid')),
  from_date     date not null,
  to_date       date not null,
  half_day      boolean not null default false,
  days          numeric(4,1) not null check (days > 0),
  reason        text,
  status        text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'cancelled')),
  requested_by  uuid references public.profiles(id),
  requested_at  timestamptz not null default now(),
  reviewed_by   uuid references public.profiles(id),
  reviewed_at   timestamptz,
  review_note   text,
  check (to_date >= from_date),
  check (not half_day or from_date = to_date)
);
create index leave_requests_branch_idx on public.leave_requests (branch_id, status);
create index leave_requests_employee_idx on public.leave_requests (employee_id, from_date);

-- ---------- Incentive schemes (versioned by effective date, one per designation) ----------
create table public.incentive_schemes (
  id                 uuid primary key default gen_random_uuid(),
  org_id             uuid not null references public.organisations(id),
  designation_id     uuid not null references public.designations(id),
  effective_from     date not null check (extract(day from effective_from) = 1),
  basis              text not null check (basis in ('slab', 'flat', 'none')),
  revenue_scope      text not null default 'own' check (revenue_scope in ('own', 'branch')),
  flat_rate_pct      numeric(5,2) not null default 0 check (flat_rate_pct between 0 and 50),
  categories         text[],              -- service category codes that earn; null = every category
  retail_rate_pct    numeric(5,2) not null default 0 check (retail_rate_pct between 0 and 50),
  monthly_target     numeric(12,2) not null default 0 check (monthly_target >= 0),
  performance_bonus  numeric(12,2) not null default 0 check (performance_bonus >= 0),
  attendance_bonus   numeric(12,2) not null default 0 check (attendance_bonus >= 0),
  max_late_days      int not null default 2 check (max_late_days between 0 and 31),
  note               text,
  created_by         uuid references public.profiles(id),
  created_at         timestamptz not null default now(),
  unique (designation_id, effective_from)
);

create table public.incentive_slabs (
  scheme_id    uuid not null references public.incentive_schemes(id) on delete cascade,
  from_amount  numeric(12,2) not null check (from_amount >= 0),
  to_amount    numeric(12,2),
  rate_pct     numeric(5,2) not null check (rate_pct between 0 and 50),
  primary key (scheme_id, from_amount),
  check (to_amount is null or to_amount > from_amount)
);

-- ---------- Salary advances ----------
create table public.salary_advances (
  id                uuid primary key default gen_random_uuid(),
  org_id            uuid not null references public.organisations(id),
  employee_id       uuid not null references public.employees(id),
  amount            numeric(12,2) not null check (amount > 0),
  monthly_recovery  numeric(12,2) not null check (monthly_recovery > 0),
  recovered         numeric(12,2) not null default 0 check (recovered >= 0),
  given_on          date not null,
  status            text not null default 'active' check (status in ('active', 'closed')),
  note              text,
  created_by        uuid references public.profiles(id),
  created_at        timestamptz not null default now(),
  check (recovered <= amount)
);

-- ---------- Payroll runs ----------
create table public.payroll_runs (
  id                 uuid primary key default gen_random_uuid(),
  org_id             uuid not null references public.organisations(id),
  run_no             text not null,
  period_month       date not null check (extract(day from period_month) = 1),
  status             text not null default 'draft' check (status in ('draft', 'verified', 'approved', 'paid')),
  calculated_by      uuid references public.profiles(id),
  calculated_at      timestamptz,
  verified_by        uuid references public.profiles(id),
  verified_at        timestamptz,
  approved_by        uuid references public.profiles(id),
  approved_at        timestamptz,
  paid_by            uuid references public.profiles(id),
  paid_at            timestamptz,
  payment_reference  text,
  return_note        text,
  totals             jsonb not null default '{}'::jsonb,
  created_at         timestamptz not null default now(),
  unique (org_id, period_month),
  unique (org_id, run_no)
);

create table public.payroll_run_branches (
  run_id       uuid not null references public.payroll_runs(id) on delete cascade,
  branch_id    uuid not null references public.branches(id),
  verified_by  uuid references public.profiles(id),
  verified_at  timestamptz,
  note         text,
  primary key (run_id, branch_id)
);

create table public.payslips (
  id                  uuid primary key default gen_random_uuid(),
  org_id              uuid not null references public.organisations(id),
  run_id              uuid not null references public.payroll_runs(id) on delete cascade,
  employee_id         uuid not null references public.employees(id),
  branch_id           uuid not null references public.branches(id),
  designation_id      uuid not null references public.designations(id),
  period_month        date not null,
  calendar_days       int not null,
  scheduled_days      numeric(5,1) not null,
  payable_days        numeric(5,1) not null,
  lop_days            numeric(5,1) not null,
  unmarked_days       int not null default 0,
  late_days           int not null default 0,
  monthly_fixed       numeric(12,2) not null,
  lop_deduction       numeric(12,2) not null,
  service_basis       numeric(12,2) not null default 0,
  service_incentive   numeric(12,2) not null default 0,
  retail_basis        numeric(12,2) not null default 0,
  retail_incentive    numeric(12,2) not null default 0,
  performance_bonus   numeric(12,2) not null default 0,
  attendance_bonus    numeric(12,2) not null default 0,
  gross               numeric(12,2) not null,
  advance_recovery    numeric(12,2) not null default 0,
  pf                  numeric(12,2) not null default 0,
  esi                 numeric(12,2) not null default 0,
  net_pay             numeric(12,2) not null,
  details             jsonb not null default '{}'::jsonb,
  unique (run_id, employee_id)
);
create index payslips_employee_idx on public.payslips (employee_id, period_month);

-- Which services (and reversals) each run counted, so nothing is paid twice
create table public.incentive_items (
  id                bigserial primary key,
  org_id            uuid not null references public.organisations(id),
  run_id            uuid not null references public.payroll_runs(id) on delete cascade,
  employee_id       uuid not null references public.employees(id),
  service_entry_id  uuid not null references public.service_entries(id),
  kind              text not null check (kind in ('earned', 'reversed')),
  basis             numeric(12,2) not null
);
create unique index incentive_items_once on public.incentive_items (service_entry_id, employee_id, kind);
create index incentive_items_run_idx on public.incentive_items (run_id);

-- =====================================================================
-- Helpers
-- =====================================================================
create or replace function private.payroll_settings_row(p_org uuid) returns public.payroll_settings
language plpgsql stable security definer set search_path = public as $$
declare s public.payroll_settings;
begin
  select * into s from public.payroll_settings where org_id = p_org;
  if not found then
    s.org_id := p_org; s.shift_start := '10:00'; s.late_grace_min := 15; s.divisor_days := 26; s.casual_leave_per_year := 12; s.sick_leave_per_year := 6;
    s.pf_enabled := true; s.pf_rate_pct := 12; s.pf_basic_pct := 50; s.pf_wage_ceiling := 15000;
    s.esi_enabled := true; s.esi_rate_pct := 0.75; s.esi_gross_ceiling := 21000; s.incentive_needs_verified_payment := true;
  end if;
  return s;
end $$;

-- True once the payroll for that date's month has been approved (attendance and leave can no longer change)
create or replace function private.payroll_locked(p_org uuid, p_date date) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.payroll_runs
                  where org_id = p_org and period_month = date_trunc('month', p_date)::date and status in ('approved', 'paid'))
$$;

-- What each day of an employee's month counts as. Unrecorded days default to the weekly off or a
-- holiday; any other past day with no record is 'unmarked' (and is loss of pay until marked).
create or replace function private.attendance_days(p_emp uuid, p_from date, p_to date, p_upto date)
returns table (d date, st text, late int, clock_in timestamptz, clock_out timestamptz, note text)
language sql stable security definer set search_path = public as $$
  select g.d::date,
         case when e.joined_on is not null and g.d::date < e.joined_on then 'not_employed'
              when a.status is not null then a.status::text
              when h.holiday_date is not null then 'holiday'
              when extract(dow from g.d) = e.weekly_off then 'week_off'
              when g.d::date > p_upto then 'future'
              else 'unmarked' end,
         coalesce(a.late_minutes, 0), a.clock_in, a.clock_out, coalesce(a.note, h.name)
    from public.employees e
    cross join generate_series(p_from, p_to, interval '1 day') g(d)
    left join public.attendance a on a.employee_id = e.id and a.work_date = g.d::date
    left join public.holidays h on h.org_id = e.org_id and h.holiday_date = g.d::date
   where e.id = p_emp
   order by 1
$$;

-- Scheduled working days in a range for one employee (no weekly off, no holiday)
create or replace function private.scheduled_days(p_emp uuid, p_from date, p_to date) returns numeric
language sql stable security definer set search_path = public as $$
  select count(*)::numeric from public.employees e
   cross join generate_series(p_from, p_to, interval '1 day') g(d)
   where e.id = p_emp and extract(dow from g.d) <> e.weekly_off
     and not exists (select 1 from public.holidays h where h.org_id = e.org_id and h.holiday_date = g.d::date)
$$;

create or replace function private.scheme_for(p_designation uuid, p_on date) returns public.incentive_schemes
language sql stable security definer set search_path = public as $$
  select * from public.incentive_schemes
   where designation_id = p_designation and effective_from <= p_on
   order by effective_from desc limit 1
$$;

create or replace function private.slab_amount(p_scheme uuid, p_basis numeric) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce(round(sum(greatest(least(p_basis, coalesce(to_amount, p_basis)) - from_amount, 0) * rate_pct / 100), 2), 0)
    from public.incentive_slabs where scheme_id = p_scheme
$$;

-- ---------------------------------------------------------------------
-- The payroll engine: one employee, one month. p_upto is the last day counted
-- (month end for a run, today for a provisional preview). p_run is the run being
-- calculated, or null for a preview. Returns every figure plus the incentive items.
-- ---------------------------------------------------------------------
create or replace function private.payslip_calc(p_emp uuid, p_month date, p_upto date, p_run uuid)
returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  e public.employees;
  s public.payroll_settings;
  sc public.incentive_schemes;
  v_month date := date_trunc('month', p_month)::date;
  v_end date := (date_trunc('month', p_month) + interval '1 month - 1 day')::date;
  v_cut timestamptz;
  v_floor date;
  v_fixed numeric; v_cal int; v_sched numeric; v_pay numeric; v_lop numeric; v_unmarked int; v_late int;
  v_lopded numeric; v_gst numeric;
  v_basis numeric := 0; v_rev numeric := 0; v_inc numeric := 0; v_rbasis numeric := 0; v_rinc numeric := 0;
  v_perf numeric := 0; v_att numeric := 0; v_gross numeric; v_adv numeric := 0; v_pf numeric := 0; v_esi numeric := 0;
  v_items jsonb := '[]'::jsonb; v_slabs jsonb := '[]'::jsonb; v_own numeric := 0;
begin
  select * into e from public.employees where id = p_emp;
  if not found then return null; end if;
  s := private.payroll_settings_row(e.org_id);
  v_cut := ((least(p_upto, v_end) + 1)::timestamp at time zone 'Asia/Kolkata');
  v_floor := coalesce((select min(period_month) from public.payroll_runs where org_id = e.org_id), v_month);
  if v_floor > v_month then v_floor := v_month; end if;

  select ss.monthly_fixed into v_fixed from public.salary_structures ss
   where ss.designation_id = e.designation_id and ss.effective_from <= v_end
   order by ss.effective_from desc limit 1;
  if v_fixed is null then
    return jsonb_build_object('skip', true, 'reason', 'No salary structure for this designation');
  end if;

  -- Attendance
  select (v_end - v_month + 1),
         count(*) filter (where st not in ('week_off', 'holiday', 'future')),
         coalesce(sum(case st when 'present' then 1 when 'half_day' then 0.5 when 'paid_leave' then 1 else 0 end), 0),
         count(*) filter (where st = 'unmarked'),
         count(*) filter (where late > s.late_grace_min)
    into v_cal, v_sched, v_pay, v_unmarked, v_late
    from private.attendance_days(p_emp, v_month, v_end, p_upto);
  v_lop := greatest(v_sched - v_pay, 0);
  v_lopded := least(round(v_fixed / s.divisor_days * v_lop, 0), v_fixed);

  -- Incentive scheme in force at the end of the month
  sc := private.scheme_for(e.designation_id, v_end);
  v_gst := (select case when prices_include_gst then 1 + gst_rate_pct / 100 else 1 end
              from public.inventory_settings where org_id = e.org_id);
  v_gst := coalesce(v_gst, 1);

  if sc.id is not null and sc.basis <> 'none' then
    -- Eligible: approved, performed by the cut-off, invoice paid, every payment verified by the cut-off,
    -- in an earning category, and not counted by an earlier month's run.
    with elig as (
      select se.id, round(ii.amount / v_gst, 2) as basis
        from public.service_entries se
        join public.invoice_items ii on ii.service_entry_id = se.id
        join public.invoices i on i.id = ii.invoice_id
        join public.services sv on sv.id = se.service_id
        join public.service_categories c on c.id = sv.category_id
       where se.org_id = e.org_id
         and se.status = 'approved'
         and case when sc.revenue_scope = 'branch' then se.branch_id = e.branch_id else se.performed_by = e.id end
         and se.performed_at >= (v_floor::timestamp at time zone 'Asia/Kolkata')
         and se.performed_at < v_cut
         and i.status = 'paid'
         and not exists (select 1 from public.payments p where p.invoice_id = i.id
                          and (case when s.incentive_needs_verified_payment
                                    then p.status <> 'verified' or p.verified_at >= v_cut
                                    else p.received_at >= v_cut end))
         and (sc.categories is null or c.code = any (sc.categories))
         and not exists (select 1 from public.incentive_items x join public.payroll_runs r on r.id = x.run_id
                          where x.service_entry_id = se.id and x.employee_id = e.id and x.kind = 'earned'
                            and r.period_month < v_month)
    ), rev as (
      -- Earlier counted services whose invoice has since been voided
      select x.service_entry_id as id, -x.basis as basis
        from public.incentive_items x
        join public.payroll_runs r on r.id = x.run_id and r.period_month < v_month
        join public.invoice_items ii on ii.service_entry_id = x.service_entry_id
        join public.invoices i on i.id = ii.invoice_id and i.status = 'void'
       where x.employee_id = e.id and x.kind = 'earned'
         and not exists (select 1 from public.incentive_items y join public.payroll_runs r2 on r2.id = y.run_id
                          where y.service_entry_id = x.service_entry_id and y.employee_id = e.id and y.kind = 'reversed'
                            and r2.period_month < v_month)
    )
    select coalesce((select sum(basis) from elig), 0), coalesce((select sum(basis) from rev), 0),
           coalesce((select jsonb_agg(jsonb_build_object('id', id, 'kind', 'earned', 'basis', basis)) from elig), '[]'::jsonb)
             || coalesce((select jsonb_agg(jsonb_build_object('id', id, 'kind', 'reversed', 'basis', basis)) from rev), '[]'::jsonb)
      into v_basis, v_rev, v_items;

    if sc.basis = 'slab' then
      v_inc := private.slab_amount(sc.id, greatest(v_basis + v_rev, 0));
      select coalesce(jsonb_agg(jsonb_build_object('from', from_amount, 'to', to_amount, 'rate_pct', rate_pct,
               'amount', round(greatest(least(greatest(v_basis + v_rev, 0), coalesce(to_amount, greatest(v_basis + v_rev, 0))) - from_amount, 0) * rate_pct / 100, 2))
               order by from_amount), '[]'::jsonb)
        into v_slabs from public.incentive_slabs where scheme_id = sc.id;
    else
      v_inc := round(greatest(v_basis + v_rev, 0) * sc.flat_rate_pct / 100, 2);
    end if;
  end if;

  if sc.id is not null then
    -- Retail commission on products this employee sold (net of GST)
    select coalesce(sum(round(rs.amount / v_gst, 2)), 0) into v_rbasis
      from public.retail_sales rs join public.profiles pr on pr.id = rs.sold_by
     where pr.employee_id = e.id and rs.business_date between v_month and least(p_upto, v_end);
    v_rinc := round(v_rbasis * sc.retail_rate_pct / 100, 2);
    -- Performance bonus: own eligible revenue reaches the monthly target
    v_own := case when sc.revenue_scope = 'own' then v_basis + v_rev else v_basis + v_rev end;
    if sc.monthly_target > 0 and v_own >= sc.monthly_target then v_perf := sc.performance_bonus; end if;
    -- Attendance bonus: full attendance, everything marked, few late days
    if sc.attendance_bonus > 0 and v_lop = 0 and v_unmarked = 0 and v_late <= sc.max_late_days and p_upto >= v_end then
      v_att := sc.attendance_bonus;
    end if;
  end if;

  v_gross := v_fixed - v_lopded + v_inc + v_rinc + v_perf + v_att;

  select coalesce(sum(least(a.monthly_recovery, a.amount - a.recovered)), 0) into v_adv
    from public.salary_advances a where a.employee_id = e.id and a.status = 'active' and a.given_on <= v_end;
  v_adv := least(v_adv, greatest(v_gross, 0));

  if s.pf_enabled then
    v_pf := round(least((v_fixed - v_lopded) * s.pf_basic_pct / 100, s.pf_wage_ceiling) * s.pf_rate_pct / 100, 0);
  end if;
  if s.esi_enabled and v_gross <= s.esi_gross_ceiling then
    v_esi := ceil(v_gross * s.esi_rate_pct / 100);
  end if;

  return jsonb_build_object(
    'employee_id', e.id, 'branch_id', e.branch_id, 'designation_id', e.designation_id, 'period_month', v_month,
    'provisional', p_upto < v_end,
    'calendar_days', v_cal, 'scheduled_days', v_sched, 'payable_days', v_pay, 'lop_days', v_lop,
    'unmarked_days', v_unmarked, 'late_days', v_late,
    'monthly_fixed', v_fixed, 'lop_deduction', v_lopded,
    'service_basis', v_basis + v_rev, 'service_incentive', v_inc,
    'retail_basis', v_rbasis, 'retail_incentive', v_rinc,
    'performance_bonus', v_perf, 'attendance_bonus', v_att,
    'gross', v_gross, 'advance_recovery', v_adv, 'pf', v_pf, 'esi', v_esi,
    'net_pay', v_gross - v_adv - v_pf - v_esi,
    'items', v_items,
    'details', jsonb_build_object(
      'scheme', case when sc.id is null then null else jsonb_build_object(
        'basis', sc.basis, 'revenue_scope', sc.revenue_scope, 'flat_rate_pct', sc.flat_rate_pct, 'categories', sc.categories,
        'retail_rate_pct', sc.retail_rate_pct, 'monthly_target', sc.monthly_target, 'performance_bonus', sc.performance_bonus,
        'attendance_bonus', sc.attendance_bonus, 'max_late_days', sc.max_late_days, 'effective_from', sc.effective_from) end,
      'slabs', v_slabs,
      'services_counted', (select count(*) from jsonb_array_elements(v_items) x where x->>'kind' = 'earned'),
      'reversals', v_rev,
      'per_day_rate', round(v_fixed / s.divisor_days, 2),
      'statutory_note', 'PF and ESI are illustrative and must be validated by your accountant.')
  );
end $$;

-- =====================================================================
-- Attendance
-- =====================================================================
create or replace function public.clock_in(p_note text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_emp uuid := private.current_employee_id();
  e public.employees; s public.payroll_settings; a public.attendance;
  v_today date := private.ist_date(now()); v_late int;
begin
  if v_emp is null then raise exception 'Your login is not linked to an employee record'; end if;
  select * into e from public.employees where id = v_emp and active;
  if not found then raise exception 'Your employee record is inactive'; end if;
  if private.payroll_locked(e.org_id, v_today) then raise exception 'Payroll for this month is closed'; end if;
  s := private.payroll_settings_row(e.org_id);
  select * into a from public.attendance where employee_id = v_emp and work_date = v_today for update;
  if found and a.clock_in is not null then raise exception 'You have already clocked in today'; end if;
  if found and a.status in ('paid_leave', 'unpaid_leave') then raise exception 'You are on approved leave today'; end if;
  v_late := greatest(0, floor(extract(epoch from (now() - ((v_today + s.shift_start)::timestamp at time zone 'Asia/Kolkata'))) / 60))::int;
  insert into public.attendance (org_id, branch_id, employee_id, work_date, status, clock_in, late_minutes, source, note, marked_by)
  values (e.org_id, e.branch_id, v_emp, v_today, 'present', now(), v_late, 'self', p_note, auth.uid())
  on conflict (employee_id, work_date) do update
     set status = 'present', clock_in = now(), late_minutes = v_late, source = 'self', marked_by = auth.uid(), updated_at = now();
  perform private.audit(e.org_id, 'attendance.clock_in', 'employee', v_emp, jsonb_build_object('late_minutes', v_late));
  return jsonb_build_object('work_date', v_today, 'late_minutes', v_late, 'late', v_late > s.late_grace_min);
end $$;

create or replace function public.clock_out() returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_emp uuid := private.current_employee_id(); a public.attendance; v_today date := private.ist_date(now());
begin
  if v_emp is null then raise exception 'Your login is not linked to an employee record'; end if;
  select * into a from public.attendance where employee_id = v_emp and work_date = v_today for update;
  if not found or a.clock_in is null then raise exception 'Clock in first'; end if;
  if a.clock_out is not null then raise exception 'You have already clocked out today'; end if;
  update public.attendance set clock_out = now(), updated_at = now() where id = a.id;
  perform private.audit(a.org_id, 'attendance.clock_out', 'employee', v_emp, '{}'::jsonb);
  return jsonb_build_object('work_date', v_today, 'hours', round(extract(epoch from now() - a.clock_in) / 3600, 1));
end $$;

-- Manager marks a day for branch staff. p_rows: [{"employee_id": uuid, "status": "present", "note": "…"}]
-- Leave is set only through leave approval; a day already on approved leave is left as it is.
create or replace function public.mark_attendance(p_branch uuid, p_date date, p_rows jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); r jsonb; v_st public.attendance_status; v_n int := 0;
begin
  perform private.require_branch_role(p_branch, 'manager', 'owner');
  if p_date is null or p_date > private.ist_date(now()) then raise exception 'Attendance can be marked for today or earlier'; end if;
  if p_date < private.ist_date(now()) - 62 then raise exception 'That date is too far back to change here'; end if;
  if private.payroll_locked(v_org, p_date) then raise exception 'Payroll for this month is closed'; end if;
  for r in select * from jsonb_array_elements(coalesce(p_rows, '[]'::jsonb)) loop
    begin
      v_st := (r->>'status')::public.attendance_status;
    exception when others then raise exception 'Unknown attendance status';
    end;
    if v_st in ('paid_leave', 'unpaid_leave') then raise exception 'Leave is recorded by approving a leave request'; end if;
    if not exists (select 1 from public.employees where id = (r->>'employee_id')::uuid and branch_id = p_branch and org_id = v_org) then
      raise exception 'Employee is not in this branch';
    end if;
    insert into public.attendance (org_id, branch_id, employee_id, work_date, status, source, note, marked_by)
    values (v_org, p_branch, (r->>'employee_id')::uuid, p_date, v_st, 'manager', nullif(trim(r->>'note'), ''), auth.uid())
    on conflict (employee_id, work_date) do update
       set status = excluded.status, note = coalesce(excluded.note, public.attendance.note), source = 'manager',
           marked_by = auth.uid(), updated_at = now(),
           late_minutes = case when excluded.status in ('present', 'half_day') then public.attendance.late_minutes else 0 end
     where public.attendance.status not in ('paid_leave', 'unpaid_leave')
       and (public.attendance.status <> excluded.status or excluded.note is not null);
    if found then v_n := v_n + 1; end if;
  end loop;
  perform private.audit(v_org, 'attendance.mark', 'branch', p_branch, jsonb_build_object('date', p_date, 'rows', v_n));
  return jsonb_build_object('updated', v_n);
end $$;

-- One branch, one month: each employee's day-by-day statuses and totals
create or replace function public.attendance_register(p_branch uuid, p_month date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_month date := date_trunc('month', p_month)::date;
  v_end date := (date_trunc('month', p_month) + interval '1 month - 1 day')::date;
  v_today date := private.ist_date(now());
  s public.payroll_settings;
begin
  perform private.require_branch_role(p_branch, 'manager', 'owner', 'accountant');
  s := private.payroll_settings_row(private.current_org_id());
  return jsonb_build_object(
    'month', v_month, 'locked', private.payroll_locked(private.current_org_id(), v_month), 'late_grace_min', s.late_grace_min,
    'employees', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', e.id, 'code', e.employee_code, 'name', e.first_name || ' ' || e.last_name, 'designation', d.name,
        'weekly_off', e.weekly_off,
        'days', (select jsonb_object_agg(x.d, x.st) from private.attendance_days(e.id, v_month, v_end, v_today) x),
        'present', (select coalesce(sum(case x.st when 'present' then 1 when 'half_day' then 0.5 else 0 end), 0) from private.attendance_days(e.id, v_month, v_end, v_today) x),
        'leave', (select count(*) from private.attendance_days(e.id, v_month, v_end, v_today) x where x.st in ('paid_leave', 'unpaid_leave')),
        'absent', (select count(*) from private.attendance_days(e.id, v_month, v_end, v_today) x where x.st = 'absent'),
        'unmarked', (select count(*) from private.attendance_days(e.id, v_month, v_end, v_today) x where x.st = 'unmarked'),
        'late', (select count(*) from private.attendance_days(e.id, v_month, v_end, v_today) x where x.late > s.late_grace_min)
      ) order by d.name, e.employee_code)
        from public.employees e join public.designations d on d.id = e.designation_id
       where e.branch_id = p_branch and e.active), '[]'::jsonb));
end $$;

-- =====================================================================
-- Leave
-- =====================================================================
create or replace function public.leave_balance(p_employee uuid default null, p_year int default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_emp uuid := coalesce(p_employee, private.current_employee_id());
  e public.employees; s public.payroll_settings;
  v_year int := coalesce(p_year, extract(year from private.ist_date(now()))::int);
begin
  select * into e from public.employees where id = v_emp and org_id = private.current_org_id();
  if not found then raise exception 'Employee not found'; end if;
  if v_emp is distinct from private.current_employee_id() then
    perform private.require_branch_role(e.branch_id, 'manager', 'owner', 'accountant');
  end if;
  s := private.payroll_settings_row(e.org_id);
  return (
    select jsonb_object_agg(t.k, jsonb_build_object(
      'entitled', t.ent,
      'used', coalesce((select sum(days) from public.leave_requests where employee_id = v_emp and leave_type = t.k
                          and status = 'approved' and extract(year from from_date) = v_year), 0),
      'pending', coalesce((select sum(days) from public.leave_requests where employee_id = v_emp and leave_type = t.k
                             and status = 'pending' and extract(year from from_date) = v_year), 0)))
      from (values ('casual', s.casual_leave_per_year), ('sick', s.sick_leave_per_year), ('unpaid', null::numeric)) t(k, ent));
end $$;

create or replace function public.request_leave(
  p_type text, p_from date, p_to date, p_half_day boolean default false, p_reason text default null, p_employee uuid default null
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_emp uuid := coalesce(p_employee, private.current_employee_id());
  e public.employees; v_days numeric; v_bal jsonb; v_id uuid;
begin
  select * into e from public.employees where id = v_emp and org_id = private.current_org_id() and active;
  if not found then raise exception 'Employee not found'; end if;
  if v_emp is distinct from private.current_employee_id() then
    perform private.require_branch_role(e.branch_id, 'manager', 'owner');
  end if;
  if p_type not in ('casual', 'sick', 'unpaid') then raise exception 'Choose casual, sick or unpaid leave'; end if;
  if p_from is null or p_to is null or p_to < p_from then raise exception 'Check the leave dates'; end if;
  if p_to - p_from > 30 then raise exception 'Request at most 31 days at a time'; end if;
  if p_from < private.ist_date(now()) - 31 then raise exception 'That date is too far back'; end if;
  if extract(year from p_from) <> extract(year from p_to) then raise exception 'Split leave that crosses the new year into two requests'; end if;
  if p_half_day and p_from <> p_to then raise exception 'A half day is for one date only'; end if;
  if private.payroll_locked(e.org_id, p_from) or private.payroll_locked(e.org_id, p_to) then raise exception 'Payroll for that month is closed'; end if;
  v_days := case when p_half_day then 0.5 else private.scheduled_days(v_emp, p_from, p_to) end;
  if v_days <= 0 then raise exception 'Those dates are all weekly offs or holidays'; end if;
  if exists (select 1 from public.leave_requests where employee_id = v_emp and status in ('pending', 'approved')
              and daterange(from_date, to_date, '[]') && daterange(p_from, p_to, '[]')) then
    raise exception 'There is already a leave request for some of these dates';
  end if;
  if p_type <> 'unpaid' then
    v_bal := public.leave_balance(v_emp, extract(year from p_from)::int) -> p_type;
    if (v_bal->>'used')::numeric + (v_bal->>'pending')::numeric + v_days > (v_bal->>'entitled')::numeric then
      raise exception 'Not enough % leave left (% of % days used or requested)', p_type,
        (v_bal->>'used')::numeric + (v_bal->>'pending')::numeric, (v_bal->>'entitled')::numeric;
    end if;
  end if;
  insert into public.leave_requests (org_id, branch_id, employee_id, leave_type, from_date, to_date, half_day, days, reason, requested_by)
  values (e.org_id, e.branch_id, v_emp, p_type, p_from, p_to, coalesce(p_half_day, false), v_days, nullif(trim(p_reason), ''), auth.uid())
  returning id into v_id;
  perform private.audit(e.org_id, 'leave.request', 'leave_request', v_id, jsonb_build_object('type', p_type, 'days', v_days));
  return jsonb_build_object('id', v_id, 'days', v_days);
end $$;

create or replace function public.review_leave(p_id uuid, p_decision text, p_note text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare l public.leave_requests; d date; v_status public.attendance_status;
begin
  select * into l from public.leave_requests where id = p_id and org_id = private.current_org_id() for update;
  if not found then raise exception 'Leave request not found'; end if;
  perform private.require_branch_role(l.branch_id, 'manager', 'owner');
  if l.employee_id = private.current_employee_id() then raise exception 'Someone else must approve your own leave'; end if;
  if l.status <> 'pending' then raise exception 'This request has already been decided'; end if;
  if p_decision not in ('approved', 'rejected') then raise exception 'Choose approve or reject'; end if;
  if p_decision = 'rejected' and coalesce(trim(p_note), '') = '' then raise exception 'Add a reason for rejecting'; end if;
  if p_decision = 'approved' then
    if private.payroll_locked(l.org_id, l.from_date) or private.payroll_locked(l.org_id, l.to_date) then
      raise exception 'Payroll for that month is closed';
    end if;
    for d in select x.d from private.attendance_days(l.employee_id, l.from_date, l.to_date, l.to_date) x
              where x.st not in ('week_off', 'holiday', 'not_employed') loop
      v_status := case when l.leave_type = 'unpaid' then (case when l.half_day then 'half_day' else 'unpaid_leave' end)::public.attendance_status
                       else 'paid_leave'::public.attendance_status end;
      insert into public.attendance (org_id, branch_id, employee_id, work_date, status, source, note, marked_by)
      values (l.org_id, l.branch_id, l.employee_id, d, v_status, 'leave',
              initcap(l.leave_type) || ' leave' || case when l.half_day then ' (half day)' else '' end, auth.uid())
      on conflict (employee_id, work_date) do update
         set status = excluded.status, source = 'leave', note = excluded.note, marked_by = auth.uid(), updated_at = now(),
             late_minutes = 0;
    end loop;
  end if;
  update public.leave_requests set status = p_decision, reviewed_by = auth.uid(), reviewed_at = now(), review_note = nullif(trim(p_note), '')
   where id = p_id;
  perform private.audit(l.org_id, 'leave.' || p_decision, 'leave_request', p_id, jsonb_build_object('note', p_note));
  return jsonb_build_object('id', p_id, 'status', p_decision);
end $$;

create or replace function public.cancel_leave(p_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare l public.leave_requests;
begin
  select * into l from public.leave_requests where id = p_id and org_id = private.current_org_id() for update;
  if not found then raise exception 'Leave request not found'; end if;
  if l.employee_id is distinct from private.current_employee_id() and l.requested_by is distinct from auth.uid() then
    raise exception 'You can cancel only your own requests' using errcode = '42501';
  end if;
  if l.status <> 'pending' then raise exception 'Only a pending request can be cancelled; ask your manager'; end if;
  update public.leave_requests set status = 'cancelled', reviewed_at = now() where id = p_id;
  perform private.audit(l.org_id, 'leave.cancel', 'leave_request', p_id, '{}'::jsonb);
  return jsonb_build_object('id', p_id, 'status', 'cancelled');
end $$;

-- =====================================================================
-- Owner settings: schemes, salaries, settings, holidays, advances
-- =====================================================================
-- Policies change only from a month that has not been paid, so history never changes.
create or replace function private.require_open_policy_month(p_org uuid, p_from date) returns void
language plpgsql stable security definer set search_path = public as $$
begin
  if exists (select 1 from public.payroll_runs where org_id = p_org and period_month >= p_from and status in ('approved', 'paid')) then
    raise exception 'Payroll from % has been approved; start the change from a later month', to_char(p_from, 'Mon YYYY');
  end if;
end $$;

-- p_slabs: [{"from": 0, "to": 50000, "rate_pct": 0}, {"from": 50000, "to": null, "rate_pct": 5}]
create or replace function public.save_incentive_scheme(
  p_designation uuid, p_effective_from date, p_basis text, p_revenue_scope text default 'own',
  p_flat_rate_pct numeric default 0, p_categories text[] default null, p_retail_rate_pct numeric default 0,
  p_monthly_target numeric default 0, p_performance_bonus numeric default 0, p_attendance_bonus numeric default 0,
  p_max_late_days int default 2, p_slabs jsonb default null, p_note text default null
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v_from date := date_trunc('month', p_effective_from)::date; v_id uuid;
        r jsonb; v_prev numeric := 0; v_n int := 0; v_last_open boolean := false;
begin
  perform private.require_role('owner');
  if not exists (select 1 from public.designations where id = p_designation and org_id = v_org) then raise exception 'Unknown designation'; end if;
  if v_from is null then raise exception 'Choose the month the scheme starts'; end if;
  perform private.require_open_policy_month(v_org, v_from);
  if p_basis not in ('slab', 'flat', 'none') then raise exception 'Choose slab, flat or none'; end if;
  if p_basis = 'slab' then
    if jsonb_array_length(coalesce(p_slabs, '[]'::jsonb)) = 0 then raise exception 'Add at least one slab'; end if;
    for r in select * from jsonb_array_elements(p_slabs) order by (value->>'from')::numeric loop
      v_n := v_n + 1;
      if (r->>'from')::numeric <> v_prev then raise exception 'Slabs must start at 0 and follow on without gaps'; end if;
      if v_last_open then raise exception 'Only the last slab can be open-ended'; end if;
      if (r->>'rate_pct')::numeric not between 0 and 50 then raise exception 'Slab rates must be between 0%% and 50%%'; end if;
      if r->>'to' is null or r->>'to' = '' then v_last_open := true;
      else
        if (r->>'to')::numeric <= (r->>'from')::numeric then raise exception 'Each slab must end above where it starts'; end if;
        v_prev := (r->>'to')::numeric;
      end if;
    end loop;
  end if;
  insert into public.incentive_schemes (org_id, designation_id, effective_from, basis, revenue_scope, flat_rate_pct, categories,
                                        retail_rate_pct, monthly_target, performance_bonus, attendance_bonus, max_late_days, note, created_by)
  values (v_org, p_designation, v_from, p_basis, coalesce(p_revenue_scope, 'own'), coalesce(p_flat_rate_pct, 0),
          nullif(p_categories, '{}'), coalesce(p_retail_rate_pct, 0), coalesce(p_monthly_target, 0), coalesce(p_performance_bonus, 0),
          coalesce(p_attendance_bonus, 0), coalesce(p_max_late_days, 2), nullif(trim(p_note), ''), auth.uid())
  on conflict (designation_id, effective_from) do update set
    basis = excluded.basis, revenue_scope = excluded.revenue_scope, flat_rate_pct = excluded.flat_rate_pct, categories = excluded.categories,
    retail_rate_pct = excluded.retail_rate_pct, monthly_target = excluded.monthly_target, performance_bonus = excluded.performance_bonus,
    attendance_bonus = excluded.attendance_bonus, max_late_days = excluded.max_late_days, note = excluded.note,
    created_by = auth.uid(), created_at = now()
  returning id into v_id;
  delete from public.incentive_slabs where scheme_id = v_id;
  if p_basis = 'slab' then
    insert into public.incentive_slabs (scheme_id, from_amount, to_amount, rate_pct)
    select v_id, (x->>'from')::numeric, nullif(x->>'to', '')::numeric, (x->>'rate_pct')::numeric from jsonb_array_elements(p_slabs) x;
  end if;
  perform private.audit(v_org, 'incentive_scheme.save', 'incentive_scheme', v_id,
    jsonb_build_object('designation', p_designation, 'from', v_from, 'basis', p_basis, 'slabs', p_slabs));
  return jsonb_build_object('id', v_id, 'effective_from', v_from);
end $$;

create or replace function public.save_salary_structure(p_designation uuid, p_monthly_fixed numeric, p_effective_from date, p_note text default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v_from date := date_trunc('month', p_effective_from)::date; v_id uuid;
begin
  perform private.require_role('owner');
  if not exists (select 1 from public.designations where id = p_designation and org_id = v_org) then raise exception 'Unknown designation'; end if;
  if p_monthly_fixed is null or p_monthly_fixed < 0 or p_monthly_fixed > 1000000 then raise exception 'Enter a monthly salary'; end if;
  perform private.require_open_policy_month(v_org, v_from);
  insert into public.salary_structures (org_id, designation_id, monthly_fixed, effective_from, note)
  values (v_org, p_designation, round(p_monthly_fixed, 2), v_from, nullif(trim(p_note), ''))
  on conflict (designation_id, effective_from) do update set monthly_fixed = excluded.monthly_fixed, note = excluded.note
  returning id into v_id;
  perform private.audit(v_org, 'salary_structure.save', 'salary_structure', v_id, jsonb_build_object('monthly_fixed', p_monthly_fixed, 'from', v_from));
  return jsonb_build_object('id', v_id);
end $$;

create or replace function public.update_payroll_settings(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); s public.payroll_settings;
begin
  perform private.require_role('owner');
  s := private.payroll_settings_row(v_org);
  insert into public.payroll_settings as t (org_id, shift_start, late_grace_min, divisor_days, casual_leave_per_year, sick_leave_per_year,
     pf_enabled, pf_rate_pct, pf_basic_pct, pf_wage_ceiling, esi_enabled, esi_rate_pct, esi_gross_ceiling,
     incentive_needs_verified_payment, updated_by, updated_at)
  values (v_org,
     coalesce((p->>'shift_start')::time, s.shift_start), coalesce((p->>'late_grace_min')::int, s.late_grace_min),
     coalesce((p->>'divisor_days')::int, s.divisor_days), coalesce((p->>'casual_leave_per_year')::numeric, s.casual_leave_per_year),
     coalesce((p->>'sick_leave_per_year')::numeric, s.sick_leave_per_year), coalesce((p->>'pf_enabled')::boolean, s.pf_enabled),
     coalesce((p->>'pf_rate_pct')::numeric, s.pf_rate_pct), coalesce((p->>'pf_basic_pct')::numeric, s.pf_basic_pct),
     coalesce((p->>'pf_wage_ceiling')::numeric, s.pf_wage_ceiling), coalesce((p->>'esi_enabled')::boolean, s.esi_enabled),
     coalesce((p->>'esi_rate_pct')::numeric, s.esi_rate_pct), coalesce((p->>'esi_gross_ceiling')::numeric, s.esi_gross_ceiling),
     coalesce((p->>'incentive_needs_verified_payment')::boolean, s.incentive_needs_verified_payment), auth.uid(), now())
  on conflict (org_id) do update set
     shift_start = excluded.shift_start, late_grace_min = excluded.late_grace_min, divisor_days = excluded.divisor_days,
     casual_leave_per_year = excluded.casual_leave_per_year, sick_leave_per_year = excluded.sick_leave_per_year,
     pf_enabled = excluded.pf_enabled, pf_rate_pct = excluded.pf_rate_pct, pf_basic_pct = excluded.pf_basic_pct,
     pf_wage_ceiling = excluded.pf_wage_ceiling, esi_enabled = excluded.esi_enabled, esi_rate_pct = excluded.esi_rate_pct,
     esi_gross_ceiling = excluded.esi_gross_ceiling, incentive_needs_verified_payment = excluded.incentive_needs_verified_payment,
     updated_by = auth.uid(), updated_at = now();
  perform private.audit(v_org, 'payroll_settings.update', 'organisation', v_org, p);
  return to_jsonb(private.payroll_settings_row(v_org));
end $$;

create or replace function public.set_holiday(p_date date, p_name text, p_remove boolean default false) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id();
begin
  perform private.require_role('owner');
  if private.payroll_locked(v_org, p_date) then raise exception 'Payroll for that month is closed'; end if;
  if p_remove then delete from public.holidays where org_id = v_org and holiday_date = p_date;
  else
    if coalesce(trim(p_name), '') = '' then raise exception 'Name the holiday'; end if;
    insert into public.holidays (org_id, holiday_date, name) values (v_org, p_date, trim(p_name))
    on conflict (org_id, holiday_date) do update set name = excluded.name;
  end if;
  perform private.audit(v_org, case when p_remove then 'holiday.remove' else 'holiday.set' end, 'organisation', v_org,
    jsonb_build_object('date', p_date, 'name', p_name));
  return jsonb_build_object('date', p_date);
end $$;

create or replace function public.record_salary_advance(p_employee uuid, p_amount numeric, p_monthly_recovery numeric, p_note text default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v_id uuid;
begin
  perform private.require_role('owner', 'accountant');
  if not exists (select 1 from public.employees where id = p_employee and org_id = v_org and active) then raise exception 'Employee not found'; end if;
  if p_amount is null or p_amount <= 0 or p_amount > 500000 then raise exception 'Enter the advance amount'; end if;
  if p_monthly_recovery is null or p_monthly_recovery <= 0 or p_monthly_recovery > p_amount then
    raise exception 'Monthly recovery must be above zero and no more than the advance';
  end if;
  insert into public.salary_advances (org_id, employee_id, amount, monthly_recovery, given_on, note, created_by)
  values (v_org, p_employee, round(p_amount, 2), round(p_monthly_recovery, 2), private.ist_date(now()), nullif(trim(p_note), ''), auth.uid())
  returning id into v_id;
  perform private.audit(v_org, 'salary_advance.record', 'salary_advance', v_id, jsonb_build_object('amount', p_amount, 'recovery', p_monthly_recovery));
  return jsonb_build_object('id', v_id);
end $$;

-- =====================================================================
-- Payroll run workflow
-- =====================================================================
create or replace function public.calculate_payroll(p_month date) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := private.current_org_id();
  v_month date := date_trunc('month', p_month)::date;
  v_end date := (date_trunc('month', p_month) + interval '1 month - 1 day')::date;
  r public.payroll_runs; e record; c jsonb; v_n int := 0;
begin
  perform private.require_role('owner', 'accountant');
  if v_month is null then raise exception 'Choose the month'; end if;
  if v_end >= private.ist_date(now()) then raise exception 'Payroll for % can be calculated once the month has ended', to_char(v_month, 'Mon YYYY'); end if;
  select * into r from public.payroll_runs where org_id = v_org and period_month = v_month for update;
  if not found then
    if exists (select 1 from public.payroll_runs where org_id = v_org and period_month > v_month) then
      raise exception 'A later month has already been run';
    end if;
    if exists (select 1 from public.payroll_runs where org_id = v_org and period_month < v_month and status in ('draft', 'verified')) then
      raise exception 'Approve the earlier month''s payroll first';
    end if;
    insert into public.payroll_runs (org_id, run_no, period_month) values (v_org, private.next_doc_no(v_org, 'PAY'), v_month)
    returning * into r;
  elsif r.status <> 'draft' then
    raise exception 'This payroll is % — send it back to draft before recalculating', r.status;
  end if;

  delete from public.incentive_items where run_id = r.id;
  delete from public.payslips where run_id = r.id;
  delete from public.payroll_run_branches where run_id = r.id;

  for e in select id from public.employees em
            where em.org_id = v_org
              and (em.active or exists (select 1 from public.attendance a where a.employee_id = em.id and a.work_date between v_month and v_end))
              and (em.joined_on is null or em.joined_on <= v_end)
            order by em.employee_code loop
    c := private.payslip_calc(e.id, v_month, v_end, r.id);
    continue when c is null or (c->>'skip')::boolean is true;
    insert into public.payslips (org_id, run_id, employee_id, branch_id, designation_id, period_month, calendar_days, scheduled_days,
      payable_days, lop_days, unmarked_days, late_days, monthly_fixed, lop_deduction, service_basis, service_incentive, retail_basis,
      retail_incentive, performance_bonus, attendance_bonus, gross, advance_recovery, pf, esi, net_pay, details)
    values (v_org, r.id, e.id, (c->>'branch_id')::uuid, (c->>'designation_id')::uuid, v_month, (c->>'calendar_days')::int,
      (c->>'scheduled_days')::numeric, (c->>'payable_days')::numeric, (c->>'lop_days')::numeric, (c->>'unmarked_days')::int,
      (c->>'late_days')::int, (c->>'monthly_fixed')::numeric, (c->>'lop_deduction')::numeric, (c->>'service_basis')::numeric,
      (c->>'service_incentive')::numeric, (c->>'retail_basis')::numeric, (c->>'retail_incentive')::numeric,
      (c->>'performance_bonus')::numeric, (c->>'attendance_bonus')::numeric, (c->>'gross')::numeric,
      (c->>'advance_recovery')::numeric, (c->>'pf')::numeric, (c->>'esi')::numeric, (c->>'net_pay')::numeric, c->'details');
    insert into public.incentive_items (org_id, run_id, employee_id, service_entry_id, kind, basis)
    select v_org, r.id, e.id, (x->>'id')::uuid, x->>'kind', (x->>'basis')::numeric from jsonb_array_elements(c->'items') x;
    v_n := v_n + 1;
  end loop;

  insert into public.payroll_run_branches (run_id, branch_id)
  select distinct r.id, branch_id from public.payslips where run_id = r.id;

  update public.payroll_runs set calculated_by = auth.uid(), calculated_at = now(), return_note = null,
    totals = (select jsonb_build_object(
      'employees', count(*), 'fixed', coalesce(sum(monthly_fixed), 0), 'lop_deduction', coalesce(sum(lop_deduction), 0),
      'service_incentive', coalesce(sum(service_incentive), 0), 'retail_incentive', coalesce(sum(retail_incentive), 0),
      'bonuses', coalesce(sum(performance_bonus + attendance_bonus), 0), 'gross', coalesce(sum(gross), 0),
      'advance_recovery', coalesce(sum(advance_recovery), 0), 'pf', coalesce(sum(pf), 0), 'esi', coalesce(sum(esi), 0),
      'net_pay', coalesce(sum(net_pay), 0), 'unmarked_days', coalesce(sum(unmarked_days), 0))
      from public.payslips where run_id = r.id)
   where id = r.id
  returning * into r;
  perform private.audit(v_org, 'payroll.calculate', 'payroll_run', r.id, r.totals);
  return jsonb_build_object('id', r.id, 'run_no', r.run_no, 'employees', v_n, 'totals', r.totals);
end $$;

-- What a branch manager checks: attendance and incentive figures only, never salaries
create or replace function public.payroll_branch_review(p_run uuid, p_branch uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r public.payroll_runs; b public.payroll_run_branches;
begin
  perform private.require_branch_role(p_branch, 'manager', 'owner', 'accountant');
  select * into r from public.payroll_runs where id = p_run and org_id = private.current_org_id();
  if not found then raise exception 'Payroll run not found'; end if;
  select * into b from public.payroll_run_branches where run_id = p_run and branch_id = p_branch;
  return jsonb_build_object(
    'run_no', r.run_no, 'period_month', r.period_month, 'status', r.status, 'calculated_at', r.calculated_at,
    'verified_at', b.verified_at, 'verified_by', (select full_name from public.profiles where id = b.verified_by), 'note', b.note,
    'attendance_changed_since', exists (select 1 from public.attendance a where a.branch_id = p_branch
                                         and a.work_date between r.period_month and (r.period_month + interval '1 month - 1 day')::date
                                         and a.updated_at > r.calculated_at),
    'pending_leave', (select count(*) from public.leave_requests l where l.branch_id = p_branch and l.status = 'pending'
                       and l.from_date <= (r.period_month + interval '1 month - 1 day')::date and l.to_date >= r.period_month),
    'rows', coalesce((
      select jsonb_agg(jsonb_build_object(
        'employee', e.first_name || ' ' || e.last_name, 'code', e.employee_code, 'designation', d.name,
        'scheduled_days', p.scheduled_days, 'payable_days', p.payable_days, 'lop_days', p.lop_days,
        'unmarked_days', p.unmarked_days, 'late_days', p.late_days,
        'service_basis', p.service_basis, 'services_counted', p.details->'services_counted',
        'service_incentive', p.service_incentive, 'retail_incentive', p.retail_incentive,
        'bonuses', p.performance_bonus + p.attendance_bonus) order by d.name, e.employee_code)
        from public.payslips p join public.employees e on e.id = p.employee_id join public.designations d on d.id = p.designation_id
       where p.run_id = p_run and p.branch_id = p_branch), '[]'::jsonb));
end $$;

-- Runs a manager can check for a branch, newest first (status and this branch's verification only)
create or replace function public.payroll_runs_for_branch(p_branch uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform private.require_branch_role(p_branch, 'manager', 'owner', 'accountant');
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', r.id, 'run_no', r.run_no, 'period_month', r.period_month, 'status', r.status,
             'verified_at', b.verified_at, 'return_note', r.return_note) order by r.period_month desc)
      from public.payroll_runs r join public.payroll_run_branches b on b.run_id = r.id and b.branch_id = p_branch
     where r.org_id = private.current_org_id()), '[]'::jsonb);
end $$;

create or replace function public.verify_payroll_branch(p_run uuid, p_branch uuid, p_note text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r public.payroll_runs; v_unmarked int;
begin
  perform private.require_branch_role(p_branch, 'manager', 'owner');
  select * into r from public.payroll_runs where id = p_run and org_id = private.current_org_id() for update;
  if not found then raise exception 'Payroll run not found'; end if;
  if r.status <> 'draft' then raise exception 'This payroll has moved on from branch verification'; end if;
  if not exists (select 1 from public.payroll_run_branches where run_id = p_run and branch_id = p_branch) then
    raise exception 'This branch has no one in this payroll';
  end if;
  select coalesce(sum(unmarked_days), 0) into v_unmarked from public.payslips where run_id = p_run and branch_id = p_branch;
  if v_unmarked > 0 then raise exception '% day(s) of attendance are not marked; mark them, then ask for a recalculation', v_unmarked; end if;
  if exists (select 1 from public.leave_requests l where l.branch_id = p_branch and l.status = 'pending'
              and l.from_date <= (r.period_month + interval '1 month - 1 day')::date and l.to_date >= r.period_month) then
    raise exception 'Decide the pending leave requests for this month first';
  end if;
  if exists (select 1 from public.attendance a where a.branch_id = p_branch
              and a.work_date between r.period_month and (r.period_month + interval '1 month - 1 day')::date
              and a.updated_at > r.calculated_at) then
    raise exception 'Attendance changed after the payroll was calculated; ask for a recalculation';
  end if;
  update public.payroll_run_branches set verified_by = auth.uid(), verified_at = now(), note = nullif(trim(p_note), '')
   where run_id = p_run and branch_id = p_branch;
  perform private.audit(r.org_id, 'payroll.branch_verify', 'payroll_run', p_run, jsonb_build_object('branch', p_branch, 'note', p_note));
  return jsonb_build_object('run_id', p_run, 'branch_id', p_branch, 'verified', true);
end $$;

create or replace function public.verify_payroll_run(p_run uuid, p_note text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r public.payroll_runs; v_left int;
begin
  perform private.require_role('accountant');
  select * into r from public.payroll_runs where id = p_run and org_id = private.current_org_id() for update;
  if not found then raise exception 'Payroll run not found'; end if;
  if r.status <> 'draft' then raise exception 'Only a draft payroll can be verified'; end if;
  select count(*) into v_left from public.payroll_run_branches where run_id = p_run and verified_at is null;
  if v_left > 0 then raise exception '% branch(es) still need their manager''s verification', v_left; end if;
  update public.payroll_runs set status = 'verified', verified_by = auth.uid(), verified_at = now(), return_note = null where id = p_run;
  perform private.audit(r.org_id, 'payroll.verify', 'payroll_run', p_run, jsonb_build_object('note', p_note));
  return jsonb_build_object('id', p_run, 'status', 'verified');
end $$;

create or replace function public.return_payroll_run(p_run uuid, p_note text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r public.payroll_runs;
begin
  perform private.require_role('owner', 'accountant');
  select * into r from public.payroll_runs where id = p_run and org_id = private.current_org_id() for update;
  if not found then raise exception 'Payroll run not found'; end if;
  if r.status <> 'verified' then raise exception 'Only a verified payroll can be sent back'; end if;
  if coalesce(trim(p_note), '') = '' then raise exception 'Say what needs to change'; end if;
  update public.payroll_runs set status = 'draft', verified_by = null, verified_at = null, return_note = trim(p_note) where id = p_run;
  perform private.audit(r.org_id, 'payroll.return', 'payroll_run', p_run, jsonb_build_object('note', p_note));
  return jsonb_build_object('id', p_run, 'status', 'draft');
end $$;

create or replace function public.approve_payroll_run(p_run uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r public.payroll_runs; p record; a record; v_left numeric; v_take numeric;
begin
  perform private.require_role('owner');
  select * into r from public.payroll_runs where id = p_run and org_id = private.current_org_id() for update;
  if not found then raise exception 'Payroll run not found'; end if;
  if r.status <> 'verified' then raise exception 'The accountant must verify this payroll before approval'; end if;
  -- Recover salary advances, oldest first
  for p in select employee_id, advance_recovery from public.payslips where run_id = p_run and advance_recovery > 0 loop
    v_left := p.advance_recovery;
    for a in select * from public.salary_advances where employee_id = p.employee_id and status = 'active' order by given_on, created_at for update loop
      exit when v_left <= 0;
      v_take := least(v_left, a.monthly_recovery, a.amount - a.recovered);
      update public.salary_advances set recovered = recovered + v_take,
             status = case when recovered + v_take >= amount then 'closed' else 'active' end
       where id = a.id;
      v_left := v_left - v_take;
    end loop;
  end loop;
  update public.payroll_runs set status = 'approved', approved_by = auth.uid(), approved_at = now() where id = p_run;
  perform private.audit(r.org_id, 'payroll.approve', 'payroll_run', p_run, r.totals);
  return jsonb_build_object('id', p_run, 'status', 'approved');
end $$;

create or replace function public.mark_payroll_paid(p_run uuid, p_reference text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r public.payroll_runs;
begin
  perform private.require_role('owner', 'accountant');
  select * into r from public.payroll_runs where id = p_run and org_id = private.current_org_id() for update;
  if not found then raise exception 'Payroll run not found'; end if;
  if r.status <> 'approved' then raise exception 'Only an approved payroll can be marked paid'; end if;
  if coalesce(trim(p_reference), '') = '' then raise exception 'Enter the bank batch or transfer reference'; end if;
  update public.payroll_runs set status = 'paid', paid_by = auth.uid(), paid_at = now(), payment_reference = trim(p_reference) where id = p_run;
  perform private.audit(r.org_id, 'payroll.paid', 'payroll_run', p_run, jsonb_build_object('reference', p_reference));
  return jsonb_build_object('id', p_run, 'status', 'paid');
end $$;

-- An employee's own earnings for a month: the approved payslip, or a provisional preview
create or replace function public.my_earnings(p_month date default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_emp uuid := private.current_employee_id();
  v_month date := date_trunc('month', coalesce(p_month, private.ist_date(now())))::date;
  v_end date := (date_trunc('month', coalesce(p_month, private.ist_date(now()))) + interval '1 month - 1 day')::date;
  ps public.payslips; r public.payroll_runs;
begin
  if v_emp is null then raise exception 'Your login is not linked to an employee record'; end if;
  select p.* into ps from public.payslips p join public.payroll_runs pr on pr.id = p.run_id
   where p.employee_id = v_emp and p.period_month = v_month and pr.status in ('approved', 'paid');
  if found then
    select * into r from public.payroll_runs where id = ps.run_id;
    return to_jsonb(ps) || jsonb_build_object('source', 'payslip', 'run_status', r.status, 'run_no', r.run_no);
  end if;
  return private.payslip_calc(v_emp, v_month, least(private.ist_date(now()), v_end), null) - 'items'
         || jsonb_build_object('source', 'provisional',
              'run_status', (select status from public.payroll_runs where org_id = private.current_org_id() and period_month = v_month));
end $$;

-- =====================================================================
-- Profit bridge now includes incentives from approved payroll
-- =====================================================================
create or replace function public.profit_bridge(p_from date, p_to date, p_branch uuid default null)
returns jsonb
language sql stable security invoker set search_path = public as $$
  with t as (
    select sum(net_revenue) as net, sum(material_cost) as material, sum(labour_cost) as labour, sum(contribution) as contribution
      from public.service_profitability(p_from, p_to, 'branch', p_branch)
  ),
  months as (select count(*) as n from generate_series(date_trunc('month', p_from), date_trunc('month', p_to), interval '1 month')),
  payroll as (
    select coalesce(sum(f.monthly_fixed), 0) as fixed from public.fixed_payroll_by_branch(p_to) f
     where p_branch is null or f.branch_code = (select code from public.branches where id = p_branch)
  ),
  waste as (
    select coalesce(-sum(m.value), 0) as v from public.stock_movements m
     where m.movement_type = 'wastage' and m.business_date between p_from and p_to and (p_branch is null or m.branch_id = p_branch)
  ),
  adj as (
    select coalesce(sum(m.value), 0) as v from public.stock_movements m
     where m.movement_type = 'audit_adjustment' and m.business_date between p_from and p_to and (p_branch is null or m.branch_id = p_branch)
  ),
  retail as (
    select coalesce(sum(round(r.amount / (select case when prices_include_gst then 1 + gst_rate_pct / 100 else 1 end
                                          from public.inventory_settings where org_id = private.current_org_id()), 2)), 0) as net,
           coalesce(sum(r.cost), 0) as cost
      from public.retail_sales r where r.business_date between p_from and p_to and (p_branch is null or r.branch_id = p_branch)
  ),
  inc as (
    select coalesce(sum(ps.service_incentive + ps.retail_incentive + ps.performance_bonus + ps.attendance_bonus), 0) as v,
           count(distinct ps.period_month) as months_paid
      from public.payslips ps join public.payroll_runs pr on pr.id = ps.run_id and pr.status in ('approved', 'paid')
     where ps.period_month between date_trunc('month', p_from)::date and p_to and (p_branch is null or ps.branch_id = p_branch)
  )
  select jsonb_build_object(
    'service_net_revenue', coalesce(t.net, 0),
    'material_cost', coalesce(t.material, 0),
    'allocated_labour', coalesce(t.labour, 0),
    'direct_contribution', coalesce(t.contribution, 0),
    'retail_margin', retail.net - retail.cost,
    'unallocated_staff_cost', greatest(round(payroll.fixed * months.n, 2) - coalesce(t.labour, 0), 0),
    'incentives', inc.v,
    'incentive_months', inc.months_paid,
    'wastage', waste.v,
    'stock_count_adjustments', adj.v,
    'operating_result_before_overheads',
       coalesce(t.contribution, 0) + (retail.net - retail.cost) - greatest(round(payroll.fixed * months.n, 2) - coalesce(t.labour, 0), 0)
       - inc.v - waste.v + adj.v,
    'not_yet_recorded', jsonb_build_array('Rent and utilities (Milestone 5)', 'Marketing spend (Milestone 6)',
                                          'Taxes and depreciation (Milestone 5)')
      || case when months.n > inc.months_paid then jsonb_build_array('Incentives for months without an approved payroll') else '[]'::jsonb end
  )
  from t, months, payroll, waste, adj, retail, inc
$$;

-- =====================================================================
-- Row-level security: tables are read directly; every change goes through the functions above
-- =====================================================================
alter table public.payroll_settings     enable row level security;
alter table public.holidays             enable row level security;
alter table public.attendance           enable row level security;
alter table public.leave_requests       enable row level security;
alter table public.incentive_schemes    enable row level security;
alter table public.incentive_slabs      enable row level security;
alter table public.salary_advances      enable row level security;
alter table public.payroll_runs         enable row level security;
alter table public.payroll_run_branches enable row level security;
alter table public.payslips             enable row level security;
alter table public.incentive_items      enable row level security;

create policy payroll_settings_read on public.payroll_settings for select to authenticated
  using (org_id = (select private.current_org_id()));
create policy holidays_read on public.holidays for select to authenticated
  using (org_id = (select private.current_org_id()));

-- Own rows for staff; branch rows for managers; everything for owner and accountant
create policy attendance_read on public.attendance for select to authenticated
  using (org_id = (select private.current_org_id()) and (
    (select private.current_app_role()) in ('owner', 'accountant')
    or ((select private.current_app_role()) = 'manager' and branch_id = any ((select private.accessible_branch_ids())::uuid[]))
    or employee_id = (select private.current_employee_id())));
create policy leave_read on public.leave_requests for select to authenticated
  using (org_id = (select private.current_org_id()) and (
    (select private.current_app_role()) in ('owner', 'accountant')
    or ((select private.current_app_role()) = 'manager' and branch_id = any ((select private.accessible_branch_ids())::uuid[]))
    or employee_id = (select private.current_employee_id())));

-- Incentive rules are not confidential: managers and staff may see how incentives are earned
create policy schemes_read on public.incentive_schemes for select to authenticated
  using (org_id = (select private.current_org_id()));
create policy slabs_read on public.incentive_slabs for select to authenticated
  using (scheme_id in (select id from public.incentive_schemes));

create policy advances_read on public.salary_advances for select to authenticated
  using (org_id = (select private.current_org_id()) and (
    (select private.current_app_role()) in ('owner', 'accountant') or employee_id = (select private.current_employee_id())));

create policy runs_read on public.payroll_runs for select to authenticated
  using (org_id = (select private.current_org_id()) and (select private.current_app_role()) in ('owner', 'accountant'));
create policy run_branches_read on public.payroll_run_branches for select to authenticated
  using (run_id in (select id from public.payroll_runs));

-- Payslips: owner and accountant; an employee sees only their own, once approved
create or replace function private.run_released(p_run uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.payroll_runs where id = p_run and status in ('approved', 'paid'))
$$;
create policy payslips_read on public.payslips for select to authenticated
  using (org_id = (select private.current_org_id()) and (
    (select private.current_app_role()) in ('owner', 'accountant')
    or (employee_id = (select private.current_employee_id())
        and (select private.run_released(run_id)))));
create policy incentive_items_read on public.incentive_items for select to authenticated
  using (org_id = (select private.current_org_id()) and (
    (select private.current_app_role()) in ('owner', 'accountant') or employee_id = (select private.current_employee_id())));

revoke all on public.payroll_settings, public.holidays, public.attendance, public.leave_requests, public.incentive_schemes,
  public.incentive_slabs, public.salary_advances, public.payroll_runs, public.payroll_run_branches, public.payslips,
  public.incentive_items from anon;
revoke insert, update, delete on public.payroll_settings, public.holidays, public.attendance, public.leave_requests,
  public.incentive_schemes, public.incentive_slabs, public.salary_advances, public.payroll_runs, public.payroll_run_branches,
  public.payslips, public.incentive_items from authenticated;
revoke usage on sequence public.incentive_items_id_seq from anon, authenticated;
grant select on public.payroll_settings, public.holidays, public.attendance, public.leave_requests, public.incentive_schemes,
  public.incentive_slabs, public.salary_advances, public.payroll_runs, public.payroll_run_branches, public.payslips,
  public.incentive_items to authenticated;

revoke all on function private.payroll_settings_row(uuid), private.payroll_locked(uuid, date),
  private.attendance_days(uuid, date, date, date), private.scheduled_days(uuid, date, date), private.scheme_for(uuid, date),
  private.slab_amount(uuid, numeric), private.run_released(uuid), private.payslip_calc(uuid, date, date, uuid), private.require_open_policy_month(uuid, date)
  from public, anon;
revoke execute on function public.clock_in(text), public.clock_out(), public.mark_attendance(uuid, date, jsonb),
  public.attendance_register(uuid, date), public.leave_balance(uuid, int), public.request_leave(text, date, date, boolean, text, uuid),
  public.review_leave(uuid, text, text), public.cancel_leave(uuid),
  public.save_incentive_scheme(uuid, date, text, text, numeric, text[], numeric, numeric, numeric, numeric, int, jsonb, text),
  public.save_salary_structure(uuid, numeric, date, text), public.update_payroll_settings(jsonb), public.set_holiday(date, text, boolean),
  public.record_salary_advance(uuid, numeric, numeric, text), public.calculate_payroll(date), public.payroll_branch_review(uuid, uuid), public.payroll_runs_for_branch(uuid),
  public.verify_payroll_branch(uuid, uuid, text), public.verify_payroll_run(uuid, text), public.return_payroll_run(uuid, text),
  public.approve_payroll_run(uuid), public.mark_payroll_paid(uuid, text), public.my_earnings(date)
  from public, anon;
grant execute on function public.clock_in(text), public.clock_out(), public.mark_attendance(uuid, date, jsonb),
  public.attendance_register(uuid, date), public.leave_balance(uuid, int), public.request_leave(text, date, date, boolean, text, uuid),
  public.review_leave(uuid, text, text), public.cancel_leave(uuid),
  public.save_incentive_scheme(uuid, date, text, text, numeric, text[], numeric, numeric, numeric, numeric, int, jsonb, text),
  public.save_salary_structure(uuid, numeric, date, text), public.update_payroll_settings(jsonb), public.set_holiday(date, text, boolean),
  public.record_salary_advance(uuid, numeric, numeric, text), public.calculate_payroll(date), public.payroll_branch_review(uuid, uuid), public.payroll_runs_for_branch(uuid),
  public.verify_payroll_branch(uuid, uuid, text), public.verify_payroll_run(uuid, text), public.return_payroll_run(uuid, text),
  public.approve_payroll_run(uuid), public.mark_payroll_paid(uuid, text), public.my_earnings(date)
  to authenticated;

-- Every organisation starts with the default settings row
insert into public.payroll_settings (org_id) select id from public.organisations on conflict do nothing;
grant execute on function private.run_released(uuid) to authenticated;
