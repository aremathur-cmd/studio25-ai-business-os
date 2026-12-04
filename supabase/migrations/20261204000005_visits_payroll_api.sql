-- =====================================================================
-- Studio 25 AI Business OS — Milestone 2 completion + blueprint alignment
--  * Customer visits (salon floor): check-in by mobile, services logged
--    against a visit ID, visits close when fully billed
--  * Demo compensation master (blueprint section 9) for the owner's
--    payroll ratio; owner / accountant only
--  * API idempotency keys for financial endpoints (section 18)
-- =====================================================================

-- ---------- Visits ----------
create index if not exists customer_visits_open_idx on public.customer_visits (branch_id) where status = 'open';
create index if not exists service_entries_visit_idx on public.service_entries (visit_id) where visit_id is not null;

create or replace function public.open_visit(p_branch uuid, p_phone text, p_name text default null)
returns public.customer_visits
language plpgsql security definer set search_path = public as $$
declare
  v_org   uuid := private.current_org_id();
  v_phone text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
  v_cust  public.customers;
  v_next  int;
  vis     public.customer_visits;
begin
  perform private.require_role('manager', 'owner', 'receptionist');
  perform private.require_branch(p_branch);
  if length(v_phone) = 12 and left(v_phone, 2) = '91' then v_phone := right(v_phone, 10); end if;
  if length(v_phone) <> 10 then raise exception 'Enter a 10-digit mobile number'; end if;
  if private.is_day_locked(p_branch, private.ist_date(now())) then
    raise exception 'Today has already been closed for this branch';
  end if;

  select * into v_cust from public.customers where org_id = v_org and phone = v_phone;
  if not found then
    if nullif(trim(p_name), '') is null then
      raise exception 'New customer: enter their name to register them';
    end if;
    perform pg_advisory_xact_lock(hashtext('customer_code:' || v_org::text));
    select coalesce(max(substring(customer_code from 2)::int), 0) + 1 into v_next
      from public.customers where org_id = v_org and customer_code ~ '^C[0-9]+$';
    insert into public.customers (org_id, customer_code, full_name, phone, preferred_branch_id, lead_source)
    values (v_org, 'C' || lpad(v_next::text, 5, '0'), initcap(trim(p_name)), v_phone, p_branch, 'Walk-in')
    returning * into v_cust;
    perform private.audit(v_org, 'customer.create', 'customers', v_cust.id,
            jsonb_build_object('code', v_cust.customer_code));
  end if;

  -- Re-checking in the same customer returns the visit that is already open
  select * into vis from public.customer_visits
   where branch_id = p_branch and customer_id = v_cust.id and status = 'open'
     and private.ist_date(opened_at) = private.ist_date(now())
   limit 1;
  if found then return vis; end if;

  insert into public.customer_visits (org_id, branch_id, customer_id)
  values (v_org, p_branch, v_cust.id)
  returning * into vis;
  perform private.audit(v_org, 'visit.open', 'customer_visits', vis.id,
          jsonb_build_object('customer', v_cust.customer_code));
  return vis;
end;
$$;

create or replace function public.close_visit(p_visit uuid) returns public.customer_visits
language plpgsql security definer set search_path = public as $$
declare
  vis public.customer_visits;
begin
  perform private.require_role('manager', 'owner', 'receptionist');
  select * into vis from public.customer_visits where id = p_visit for update;
  if not found or vis.org_id <> private.current_org_id() then raise exception 'Visit not found'; end if;
  perform private.require_branch(vis.branch_id);
  if vis.status = 'closed' then return vis; end if;
  if exists (select 1 from public.service_entries se
              left join public.invoice_items ii on ii.service_entry_id = se.id
             where se.visit_id = p_visit and se.status in ('pending', 'approved') and ii.id is null) then
    raise exception 'This visit still has services that are not approved or billed';
  end if;
  update public.customer_visits set status = 'closed', closed_at = now() where id = p_visit returning * into vis;
  perform private.audit(vis.org_id, 'visit.close', 'customer_visits', vis.id, '{}'::jsonb);
  return vis;
end;
$$;

-- Service entries logged against a visit must match its branch and customer, and the visit must be open
create or replace function private.validate_service_entry() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  vis public.customer_visits;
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
  if new.visit_id is not null then
    select * into vis from public.customer_visits where id = new.visit_id;
    if not found or vis.org_id <> new.org_id or vis.branch_id <> new.branch_id or vis.customer_id <> new.customer_id then
      raise exception 'The visit does not match this customer and branch';
    end if;
    if vis.status <> 'open' then
      raise exception 'This visit is already closed';
    end if;
  end if;
  if private.is_day_locked(new.branch_id, private.ist_date(new.performed_at)) then
    raise exception 'This day has been closed and approved; no new services can be logged for it';
  end if;
  return new;
end;
$$;

-- Close visits automatically once everything on them is billed
create or replace function private.close_billed_visits(p_entry_ids uuid[]) returns void
language sql security definer set search_path = public as $$
  update public.customer_visits v
     set status = 'closed', closed_at = now()
   where v.status = 'open'
     and v.id in (select visit_id from public.service_entries where id = any (p_entry_ids) and visit_id is not null)
     and not exists (select 1 from public.service_entries se
                      left join public.invoice_items ii on ii.service_entry_id = se.id
                     where se.visit_id = v.id and se.status in ('pending', 'approved') and ii.id is null)
$$;

create or replace function private.after_invoice_item() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform private.close_billed_visits(array[new.service_entry_id]);
  return null;
end;
$$;

create trigger trg_close_billed_visits
  after insert on public.invoice_items
  for each row execute function private.after_invoice_item();

-- ---------- Rejections must carry a reason (enforced in the database, not only the app) ----------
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
  if coalesce(private.current_app_role()::text, '') not in ('manager', 'owner') then
    raise exception 'Not authorised to review service entries' using errcode = '42501';
  end if;
  if p_decision not in ('approved', 'rejected') then
    raise exception 'Decision must be approved or rejected';
  end if;
  if p_decision = 'rejected' and nullif(trim(p_note), '') is null then
    raise exception 'Add a short reason before rejecting';
  end if;

  select * into r from public.service_entries where id = p_entry_id for update;
  if not found or r.org_id <> private.current_org_id() or not private.has_branch_access(r.branch_id) then
    raise exception 'Service entry not found';
  end if;
  if r.status <> 'pending' then
    raise exception 'This entry has already been reviewed';
  end if;
  if private.is_day_locked(r.branch_id, private.ist_date(r.performed_at)) then
    raise exception 'This day has been closed and approved; it can no longer be changed';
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

  perform private.audit(r.org_id, 'service_entry.' || p_decision, 'service_entries', r.id,
          jsonb_build_object('proposed', r.proposed_amount, 'approved', r.approved_amount, 'note', r.review_note));
  return r;
end;
$$;

-- ---------- Demo compensation master (section 9) ----------
create table public.salary_structures (
  id              uuid primary key default gen_random_uuid(),
  org_id          uuid not null references public.organisations(id),
  designation_id  uuid not null references public.designations(id),
  monthly_fixed   numeric(12,2) not null check (monthly_fixed >= 0),
  effective_from  date not null,
  note            text,
  unique (designation_id, effective_from)
);
alter table public.salary_structures enable row level security;
create policy salary_structure_read on public.salary_structures for select to authenticated
  using (org_id = private.current_org_id() and private.current_app_role() in ('owner', 'accountant'));

-- Monthly fixed payroll by branch from the policy in force on p_on (versioned by effective date)
create or replace function public.fixed_payroll_by_branch(p_on date default null)
returns table (branch_id uuid, branch_code text, employees bigint, monthly_fixed numeric)
language sql stable security invoker set search_path = public as $$
  select b.id, b.code, count(e.id), coalesce(sum(s.monthly_fixed), 0)
    from public.branches b
    join public.employees e on e.branch_id = b.id and e.active
    left join lateral (
      select ss.monthly_fixed from public.salary_structures ss
       where ss.designation_id = e.designation_id
         and ss.effective_from <= coalesce(p_on, private.ist_date(now()))
       order by ss.effective_from desc limit 1
    ) s on true
   where b.org_id = private.current_org_id()
   group by b.id, b.code
   order by b.code
$$;

-- ---------- API idempotency (section 18) ----------
create table public.api_idempotency (
  user_id     uuid not null default auth.uid() references auth.users(id) on delete cascade,
  key         text not null check (length(key) between 8 and 120),
  endpoint    text not null,
  status      int not null,
  response    jsonb not null,
  created_at  timestamptz not null default now(),
  primary key (user_id, key)
);
alter table public.api_idempotency enable row level security;
create policy idem_read   on public.api_idempotency for select to authenticated using (user_id = auth.uid());
create policy idem_insert on public.api_idempotency for insert to authenticated with check (user_id = auth.uid());

-- ---------- Grants ----------
revoke all on public.salary_structures, public.api_idempotency from anon;
revoke insert, update, delete, truncate on public.salary_structures from authenticated;
grant select on public.salary_structures to authenticated;
revoke update, delete, truncate on public.api_idempotency from authenticated;
grant select, insert on public.api_idempotency to authenticated;

revoke all on all functions in schema public  from anon, public;
revoke all on all functions in schema private from anon, public;
revoke execute on function private.close_billed_visits(uuid[]), private.after_invoice_item(),
  private.validate_service_entry() from authenticated;
grant execute on function public.review_service_entry(uuid, public.entry_status, numeric, text) to authenticated;
grant execute on function public.open_visit(uuid, text, text), public.close_visit(uuid),
  public.fixed_payroll_by_branch(date) to authenticated;
