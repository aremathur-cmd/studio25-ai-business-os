-- =====================================================================
-- Studio 25 AI Business OS 2.0 — Phase 1 foundation
-- Organisation, branches, people, services, customers, service entries,
-- role-based access (RLS), manager approval RPC and reporting functions.
-- Money uses numeric(12,2), never floating point.
-- =====================================================================

create extension if not exists pgcrypto;

-- ---------- Types ----------
create type public.app_role as enum ('owner', 'manager', 'employee', 'accountant', 'receptionist');
create type public.entry_status as enum ('pending', 'approved', 'rejected');

-- ---------- Organisation & branches ----------
create table public.organisations (
  id          uuid primary key default gen_random_uuid(),
  name        text not null,
  currency    char(3) not null default 'INR',
  time_zone   text not null default 'Asia/Kolkata',
  created_at  timestamptz not null default now()
);

create table public.branches (
  id                uuid primary key default gen_random_uuid(),
  org_id            uuid not null references public.organisations(id),
  code              text not null,
  name              text not null,
  city              text,
  is_demo_location  boolean not null default false,
  active            boolean not null default true,
  created_at        timestamptz not null default now(),
  unique (org_id, code)
);

-- ---------- People ----------
-- Salary data is deliberately NOT stored here; payroll tables arrive in Phase 4
-- with their own, stricter access rules.
create table public.designations (
  id                  uuid primary key default gen_random_uuid(),
  org_id              uuid not null references public.organisations(id),
  code                text not null,
  name                text not null,
  service_categories  text[] not null default '{}',   -- category codes this role may perform
  unique (org_id, code)
);

create table public.employees (
  id              uuid primary key default gen_random_uuid(),
  org_id          uuid not null references public.organisations(id),
  branch_id       uuid not null references public.branches(id),
  employee_code   text not null,
  first_name      text not null,
  last_name       text not null,
  designation_id  uuid not null references public.designations(id),
  phone           text,
  joined_on       date,
  active          boolean not null default true,
  created_at      timestamptz not null default now(),
  unique (org_id, employee_code)
);

-- One row per login. Linked to an employee where the user is staff.
create table public.profiles (
  id           uuid primary key references auth.users(id) on delete cascade,
  org_id       uuid not null references public.organisations(id),
  role         public.app_role not null,
  employee_id  uuid references public.employees(id),
  full_name    text not null,
  created_at   timestamptz not null default now()
);

create table public.user_branch_access (
  user_id    uuid not null references public.profiles(id) on delete cascade,
  branch_id  uuid not null references public.branches(id),
  primary key (user_id, branch_id)
);

-- ---------- Services ----------
create table public.service_categories (
  id      uuid primary key default gen_random_uuid(),
  org_id  uuid not null references public.organisations(id),
  code    text not null,
  name    text not null,
  unique (org_id, code)
);

create table public.services (
  id            uuid primary key default gen_random_uuid(),
  org_id        uuid not null references public.organisations(id),
  category_id   uuid not null references public.service_categories(id),
  code          text not null,
  name          text not null,
  base_price    numeric(12,2) not null check (base_price >= 0),
  duration_min  int not null default 30,
  active        boolean not null default true,
  unique (org_id, code)
);

-- ---------- Customers ----------
create table public.customers (
  id                   uuid primary key default gen_random_uuid(),
  org_id               uuid not null references public.organisations(id),
  customer_code        text not null,
  full_name            text not null,
  phone                text not null,
  email                text,
  preferred_branch_id  uuid references public.branches(id),
  lead_source          text,
  created_at           timestamptz not null default now(),
  unique (org_id, customer_code),
  unique (org_id, phone)
);

create table public.customer_visits (
  id           uuid primary key default gen_random_uuid(),
  org_id       uuid not null references public.organisations(id),
  branch_id    uuid not null references public.branches(id),
  customer_id  uuid not null references public.customers(id),
  status       text not null default 'open' check (status in ('open', 'closed')),
  opened_at    timestamptz not null default now(),
  closed_at    timestamptz
);

-- ---------- Service entries (employee → manager approval) ----------
create table public.service_entries (
  id               uuid primary key default gen_random_uuid(),
  org_id           uuid not null references public.organisations(id),
  branch_id        uuid not null references public.branches(id),
  visit_id         uuid references public.customer_visits(id),
  customer_id      uuid not null references public.customers(id),
  service_id       uuid not null references public.services(id),
  performed_by     uuid not null references public.employees(id),
  logged_by        uuid references public.profiles(id),
  proposed_amount  numeric(12,2) not null check (proposed_amount >= 0),
  approved_amount  numeric(12,2) check (approved_amount >= 0),
  status           public.entry_status not null default 'pending',
  reviewed_by      uuid references public.profiles(id),
  reviewed_at      timestamptz,
  review_note      text,
  performed_at     timestamptz not null default now(),
  created_at       timestamptz not null default now(),
  constraint approved_has_amount check (status <> 'approved' or approved_amount is not null)
);

create index service_entries_branch_time_idx   on public.service_entries (branch_id, performed_at);
create index service_entries_employee_time_idx on public.service_entries (performed_by, performed_at);
create index service_entries_pending_idx       on public.service_entries (branch_id) where status = 'pending';

-- ---------- Audit ----------
create table public.audit_logs (
  id          bigserial primary key,
  org_id      uuid not null references public.organisations(id),
  actor       uuid references public.profiles(id),
  action      text not null,
  entity      text not null,
  entity_id   uuid,
  details     jsonb not null default '{}'::jsonb,
  created_at  timestamptz not null default now()
);

-- =====================================================================
-- Access helpers (security definer so they can read profiles without
-- recursing through RLS)
-- =====================================================================
create or replace function public.current_org_id() returns uuid
language sql stable security definer set search_path = public as $$
  select org_id from public.profiles where id = auth.uid()
$$;

create or replace function public.current_app_role() returns public.app_role
language sql stable security definer set search_path = public as $$
  select role from public.profiles where id = auth.uid()
$$;

create or replace function public.current_employee_id() returns uuid
language sql stable security definer set search_path = public as $$
  select employee_id from public.profiles where id = auth.uid()
$$;

create or replace function public.has_branch_access(p_branch uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select case
    when p.role in ('owner', 'accountant') then
      exists (select 1 from public.branches b where b.id = p_branch and b.org_id = p.org_id)
    else
      exists (select 1 from public.user_branch_access u where u.user_id = p.id and u.branch_id = p_branch)
  end
  from public.profiles p
  where p.id = auth.uid()
$$;

-- =====================================================================
-- Data integrity: every service entry must reference rows of its own org
-- =====================================================================
create or replace function public.validate_service_entry() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from public.branches  where id = new.branch_id    and org_id = new.org_id) then
    raise exception 'Invalid branch for this organisation';
  end if;
  if not exists (select 1 from public.services  where id = new.service_id   and org_id = new.org_id and active) then
    raise exception 'Invalid or inactive service';
  end if;
  if not exists (select 1 from public.employees where id = new.performed_by and org_id = new.org_id and active) then
    raise exception 'Invalid or inactive employee';
  end if;
  if not exists (select 1 from public.customers where id = new.customer_id  and org_id = new.org_id) then
    raise exception 'Invalid customer';
  end if;
  return new;
end;
$$;

create trigger trg_validate_service_entry
  before insert on public.service_entries
  for each row execute function public.validate_service_entry();

-- =====================================================================
-- Row-level security
-- =====================================================================
alter table public.organisations      enable row level security;
alter table public.branches           enable row level security;
alter table public.designations       enable row level security;
alter table public.employees          enable row level security;
alter table public.profiles           enable row level security;
alter table public.user_branch_access enable row level security;
alter table public.service_categories enable row level security;
alter table public.services           enable row level security;
alter table public.customers          enable row level security;
alter table public.customer_visits    enable row level security;
alter table public.service_entries    enable row level security;
alter table public.audit_logs         enable row level security;

create policy org_read on public.organisations for select to authenticated
  using (id = public.current_org_id());

create policy branch_read on public.branches for select to authenticated
  using (org_id = public.current_org_id());

create policy designation_read on public.designations for select to authenticated
  using (org_id = public.current_org_id());

create policy category_read on public.service_categories for select to authenticated
  using (org_id = public.current_org_id());

create policy service_read on public.services for select to authenticated
  using (org_id = public.current_org_id());

-- Employees see only themselves; managers see their branches; owner/accountant see all.
create policy employee_read on public.employees for select to authenticated
  using (
    org_id = public.current_org_id()
    and (
      id = public.current_employee_id()
      or (public.current_app_role() <> 'employee' and public.has_branch_access(branch_id))
    )
  );

create policy profile_read on public.profiles for select to authenticated
  using (
    id = auth.uid()
    or (org_id = public.current_org_id() and public.current_app_role() in ('owner', 'accountant'))
    or (
      org_id = public.current_org_id()
      and public.current_app_role() = 'manager'
      and exists (
        select 1 from public.user_branch_access u
        where u.user_id = profiles.id and public.has_branch_access(u.branch_id)
      )
    )
  );

create policy branch_access_read on public.user_branch_access for select to authenticated
  using (user_id = auth.uid() or public.has_branch_access(branch_id));

-- Demo simplification: all staff can look a customer up by phone to log a service.
create policy customer_read on public.customers for select to authenticated
  using (org_id = public.current_org_id());

create policy customer_insert on public.customers for insert to authenticated
  with check (
    org_id = public.current_org_id()
    and public.current_app_role() in ('owner', 'manager', 'receptionist')
  );

create policy visit_read on public.customer_visits for select to authenticated
  using (org_id = public.current_org_id() and public.has_branch_access(branch_id));

create policy visit_insert on public.customer_visits for insert to authenticated
  with check (
    org_id = public.current_org_id()
    and public.has_branch_access(branch_id)
    and public.current_app_role() in ('owner', 'manager', 'receptionist')
  );

create policy entry_read on public.service_entries for select to authenticated
  using (
    org_id = public.current_org_id()
    and (
      performed_by = public.current_employee_id()
      or (public.current_app_role() <> 'employee' and public.has_branch_access(branch_id))
    )
  );

-- Anyone at the branch can log; employees only for themselves. New entries are always pending.
create policy entry_insert on public.service_entries for insert to authenticated
  with check (
    org_id = public.current_org_id()
    and public.has_branch_access(branch_id)
    and logged_by = auth.uid()
    and status = 'pending'
    and approved_amount is null
    and reviewed_by is null
    and (public.current_app_role() <> 'employee' or performed_by = public.current_employee_id())
  );
-- No UPDATE / DELETE policies: changes happen only through review_service_entry().

create policy audit_read on public.audit_logs for select to authenticated
  using (org_id = public.current_org_id() and public.current_app_role() = 'owner');

-- =====================================================================
-- Manager / owner approval
-- =====================================================================
create or replace function public.review_service_entry(
  p_entry_id        uuid,
  p_decision        public.entry_status,
  p_approved_amount numeric default null,
  p_note            text    default null
) returns public.service_entries
language plpgsql security definer set search_path = public as $$
declare
  r public.service_entries;
begin
  if coalesce(public.current_app_role()::text, '') not in ('manager', 'owner') then
    raise exception 'Not authorised to review service entries' using errcode = '42501';
  end if;
  if p_decision not in ('approved', 'rejected') then
    raise exception 'Decision must be approved or rejected';
  end if;

  select * into r from public.service_entries where id = p_entry_id for update;
  if not found or r.org_id <> public.current_org_id() or not public.has_branch_access(r.branch_id) then
    raise exception 'Service entry not found';
  end if;
  if r.status <> 'pending' then
    raise exception 'This entry has already been reviewed';
  end if;
  if p_approved_amount is not null and p_approved_amount < 0 then
    raise exception 'Approved amount cannot be negative';
  end if;

  update public.service_entries
     set status          = p_decision,
         approved_amount = case when p_decision = 'approved'
                                then round(coalesce(p_approved_amount, r.proposed_amount), 2) end,
         reviewed_by     = auth.uid(),
         reviewed_at     = now(),
         review_note     = nullif(trim(p_note), '')
   where id = p_entry_id
  returning * into r;

  insert into public.audit_logs (org_id, actor, action, entity, entity_id, details)
  values (r.org_id, auth.uid(), 'service_entry.' || p_decision, 'service_entries', r.id,
          jsonb_build_object('proposed', r.proposed_amount, 'approved', r.approved_amount, 'note', r.review_note));

  return r;
end;
$$;

-- =====================================================================
-- Reporting (security invoker: results respect the caller's RLS)
-- =====================================================================
create or replace function public.branch_summary(p_from timestamptz, p_to timestamptz)
returns table (
  branch_id        uuid,
  branch_code      text,
  branch_name      text,
  approved_revenue numeric,
  approved_count   bigint,
  pending_count    bigint,
  pending_value    numeric,
  rejected_count   bigint
)
language sql stable security invoker set search_path = public as $$
  select b.id, b.code, b.name,
         coalesce(sum(se.approved_amount) filter (where se.status = 'approved'), 0),
         count(se.id) filter (where se.status = 'approved'),
         count(se.id) filter (where se.status = 'pending'),
         coalesce(sum(se.proposed_amount) filter (where se.status = 'pending'), 0),
         count(se.id) filter (where se.status = 'rejected')
    from public.branches b
    left join public.service_entries se
           on se.branch_id = b.id and se.performed_at >= p_from and se.performed_at < p_to
   where b.org_id = public.current_org_id() and public.has_branch_access(b.id)
   group by b.id, b.code, b.name
   order by b.code
$$;

create or replace function public.monthly_revenue(p_months int default 6)
returns table (month date, branch_code text, revenue numeric)
language sql stable security invoker set search_path = public as $$
  select date_trunc('month', se.performed_at at time zone 'Asia/Kolkata')::date,
         b.code,
         sum(se.approved_amount)
    from public.service_entries se
    join public.branches b on b.id = se.branch_id
   where se.status = 'approved'
     and se.performed_at >= (date_trunc('month', now() at time zone 'Asia/Kolkata')
                             - make_interval(months => greatest(p_months, 1) - 1)) at time zone 'Asia/Kolkata'
   group by 1, 2
   order by 1, 2
$$;

-- =====================================================================
-- Grants: anon gets nothing; authenticated is governed by RLS above
-- =====================================================================
revoke all on all tables    in schema public from anon;
revoke all on all functions in schema public from anon, public;
-- Supabase grants full table rights to `authenticated` by default; narrow them explicitly.
revoke insert, update, delete, truncate on all tables in schema public from authenticated;

grant usage on schema public to authenticated;
grant select on all tables in schema public to authenticated;
grant insert on public.service_entries, public.customers, public.customer_visits to authenticated;

grant execute on function public.current_org_id()       to authenticated;
grant execute on function public.current_app_role()     to authenticated;
grant execute on function public.current_employee_id()  to authenticated;
grant execute on function public.has_branch_access(uuid) to authenticated;
grant execute on function public.review_service_entry(uuid, public.entry_status, numeric, text) to authenticated;
grant execute on function public.branch_summary(timestamptz, timestamptz) to authenticated;
grant execute on function public.monthly_revenue(int) to authenticated;
