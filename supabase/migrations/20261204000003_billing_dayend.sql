-- =====================================================================
-- Studio 25 AI Business OS — Phase 2
-- Consolidated invoices, payments (cash / UPI / card, split payments),
-- duplicate UTR/RRN rejection, payment verification, branch day-end
-- submission, owner approval and day locking.
-- All writes go through security-definer functions that check role,
-- branch access and the day lock. No direct insert/update policies.
-- =====================================================================

create type public.invoice_status as enum ('unpaid', 'partially_paid', 'paid', 'void');
create type public.payment_method as enum ('cash', 'upi', 'card');
create type public.payment_status as enum ('pending', 'verified', 'exception');
create type public.closing_status as enum ('submitted', 'returned', 'approved');

-- ---------- Tables ----------
create table public.invoices (
  id               uuid primary key default gen_random_uuid(),
  org_id           uuid not null references public.organisations(id),
  branch_id        uuid not null references public.branches(id),
  customer_id      uuid not null references public.customers(id),
  invoice_no       text not null,
  business_date    date not null,
  gross_amount     numeric(12,2) not null check (gross_amount >= 0),
  discount_amount  numeric(12,2) not null default 0,
  total            numeric(12,2) not null check (total >= 0),
  paid_amount      numeric(12,2) not null default 0 check (paid_amount >= 0),
  status           public.invoice_status not null default 'unpaid',
  created_by       uuid references public.profiles(id),
  created_at       timestamptz not null default now(),
  unique (org_id, invoice_no),
  constraint paid_within_total check (paid_amount <= total)
);
create index invoices_branch_date_idx on public.invoices (branch_id, business_date);
create index invoices_open_idx on public.invoices (branch_id) where status in ('unpaid', 'partially_paid');

create table public.invoice_items (
  id                uuid primary key default gen_random_uuid(),
  invoice_id        uuid not null references public.invoices(id) on delete cascade,
  service_entry_id  uuid not null unique references public.service_entries(id),
  description       text not null,
  gross_amount      numeric(12,2) not null,
  amount            numeric(12,2) not null
);
create index invoice_items_invoice_idx on public.invoice_items (invoice_id);

create table public.payments (
  id                 uuid primary key default gen_random_uuid(),
  org_id             uuid not null references public.organisations(id),
  branch_id          uuid not null references public.branches(id),
  invoice_id         uuid not null references public.invoices(id),
  method             public.payment_method not null,
  amount             numeric(12,2) not null check (amount > 0),
  reference          text,
  status             public.payment_status not null,
  business_date      date not null,
  received_by        uuid references public.profiles(id),
  received_at        timestamptz not null default now(),
  verified_by        uuid references public.profiles(id),
  verified_at        timestamptz,
  verification_note  text,
  constraint reference_for_digital check (method = 'cash' or reference is not null)
);
-- A UTR / RRN can be used once across the whole organisation.
create unique index payments_reference_uniq on public.payments (org_id, upper(reference)) where reference is not null;
create index payments_branch_date_idx on public.payments (branch_id, business_date);
create index payments_pending_idx on public.payments (branch_id) where status = 'pending';
create index payments_invoice_idx on public.payments (invoice_id);

create table public.daily_closings (
  id                    uuid primary key default gen_random_uuid(),
  org_id                uuid not null references public.organisations(id),
  branch_id             uuid not null references public.branches(id),
  business_date         date not null,
  status                public.closing_status not null,
  services_count        int not null default 0,
  gross_amount          numeric(12,2) not null default 0,
  discount_amount       numeric(12,2) not null default 0,
  net_sales             numeric(12,2) not null default 0,
  invoiced_amount       numeric(12,2) not null default 0,
  cash_collected        numeric(12,2) not null default 0,
  upi_collected         numeric(12,2) not null default 0,
  card_collected        numeric(12,2) not null default 0,
  pending_verification  numeric(12,2) not null default 0,
  outstanding           numeric(12,2) not null default 0,
  exceptions_count      int not null default 0,
  cash_counted          numeric(12,2),
  cash_variance         numeric(12,2),
  manager_note          text,
  submitted_by          uuid references public.profiles(id),
  submitted_at          timestamptz,
  reviewed_by           uuid references public.profiles(id),
  reviewed_at           timestamptz,
  owner_note            text,
  unique (branch_id, business_date)
);
create index daily_closings_status_idx on public.daily_closings (status);

-- ---------- Helpers (private schema: not callable through the API) ----------
create or replace function private.ist_date(p_ts timestamptz) returns date
language sql immutable as $$ select (p_ts at time zone 'Asia/Kolkata')::date $$;

create or replace function private.is_day_locked(p_branch uuid, p_date date) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.daily_closings
                  where branch_id = p_branch and business_date = p_date and status = 'approved')
$$;

create or replace function private.require_role(variadic p_roles text[]) returns void
language plpgsql stable security definer set search_path = public as $$
begin
  if coalesce(private.current_app_role()::text, '') <> all (p_roles) then
    raise exception 'You do not have permission for this action' using errcode = '42501';
  end if;
end $$;

create or replace function private.require_branch(p_branch uuid) returns void
language plpgsql stable security definer set search_path = public as $$
begin
  if p_branch is null or not coalesce(private.has_branch_access(p_branch), false) then
    raise exception 'You do not have access to this branch' using errcode = '42501';
  end if;
end $$;

create or replace function private.audit(p_org uuid, p_action text, p_entity text, p_id uuid, p_details jsonb)
returns void language sql security definer set search_path = public as $$
  insert into public.audit_logs (org_id, actor, action, entity, entity_id, details)
  values (p_org, auth.uid(), p_action, p_entity, p_id, coalesce(p_details, '{}'::jsonb))
$$;

-- Figures for one branch-day. Used by the preview, the submission and the seed.
create or replace function private.compute_day_end(p_branch uuid, p_date date) returns jsonb
language sql stable security definer set search_path = public as $$
  with e as (
    select se.status, se.proposed_amount, se.approved_amount,
           exists (select 1 from public.invoice_items ii where ii.service_entry_id = se.id) as billed
      from public.service_entries se
     where se.branch_id = p_branch
       and se.performed_at >= (p_date::timestamp at time zone 'Asia/Kolkata')
       and se.performed_at <  ((p_date + 1)::timestamp at time zone 'Asia/Kolkata')
  ),
  p as (
    select method, status, amount from public.payments
     where branch_id = p_branch and business_date = p_date
  ),
  i as (
    select total, paid_amount from public.invoices
     where branch_id = p_branch and business_date = p_date and status <> 'void'
  )
  select jsonb_build_object(
    'services_count',       (select count(*) from e where status = 'approved'),
    'gross_amount',         (select coalesce(sum(proposed_amount), 0) from e where status = 'approved'),
    'net_sales',            (select coalesce(sum(approved_amount), 0) from e where status = 'approved'),
    'discount_amount',      (select coalesce(sum(proposed_amount - approved_amount), 0) from e where status = 'approved'),
    'pending_approvals',    (select count(*) from e where status = 'pending'),
    'unbilled_count',       (select count(*) from e where status = 'approved' and not billed),
    'invoiced_amount',      (select coalesce(sum(total), 0) from i),
    'outstanding',          (select coalesce(sum(total - paid_amount), 0) from i),
    'cash_collected',       (select coalesce(sum(amount), 0) from p where method = 'cash' and status <> 'exception'),
    'upi_collected',        (select coalesce(sum(amount), 0) from p where method = 'upi'  and status <> 'exception'),
    'card_collected',       (select coalesce(sum(amount), 0) from p where method = 'card' and status <> 'exception'),
    'pending_verification', (select coalesce(sum(amount), 0) from p where status = 'pending'),
    'exceptions_count',     (select count(*) from p where status = 'exception')
  )
$$;

-- ---------- Day lock also protects service entries ----------
create or replace function private.validate_service_entry() returns trigger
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
  if private.is_day_locked(new.branch_id, private.ist_date(new.performed_at)) then
    raise exception 'This day has been closed and approved; no new services can be logged for it';
  end if;
  return new;
end;
$$;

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

-- ---------- Invoicing ----------
create or replace function public.create_invoice(p_entry_ids uuid[])
returns public.invoices
language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := private.current_org_id();
  v_branch uuid; v_customer uuid; v_date date; v_code text; v_seq int;
  v_n int; v_found int;
  inv public.invoices;
begin
  perform private.require_role('manager', 'owner', 'receptionist');
  v_n := coalesce(array_length(p_entry_ids, 1), 0);
  if v_n = 0 then raise exception 'Select at least one service to bill'; end if;

  -- Lock the selected entries so two people cannot bill them at once
  perform 1 from public.service_entries where id = any (p_entry_ids) for update;

  select count(*), min(branch_id::text)::uuid, min(customer_id::text)::uuid, min(private.ist_date(performed_at))
    into v_found, v_branch, v_customer, v_date
    from public.service_entries
   where id = any (p_entry_ids) and org_id = v_org;

  if v_found <> v_n then raise exception 'One or more services were not found'; end if;
  perform private.require_branch(v_branch);

  if exists (select 1 from public.service_entries where id = any (p_entry_ids)
              and (branch_id <> v_branch or customer_id <> v_customer)) then
    raise exception 'All services on one invoice must be for the same customer and branch';
  end if;
  if exists (select 1 from public.service_entries where id = any (p_entry_ids)
              and private.ist_date(performed_at) <> v_date) then
    raise exception 'All services on one invoice must be from the same day';
  end if;
  if exists (select 1 from public.service_entries where id = any (p_entry_ids) and status <> 'approved') then
    raise exception 'Only manager-approved services can be billed';
  end if;
  if exists (select 1 from public.invoice_items where service_entry_id = any (p_entry_ids)) then
    raise exception 'One or more of these services has already been billed';
  end if;
  if private.is_day_locked(v_branch, v_date) then
    raise exception 'This day has been closed and approved; no new invoices can be raised for it';
  end if;

  select code into v_code from public.branches where id = v_branch;
  perform pg_advisory_xact_lock(hashtext(v_branch::text || v_date::text));
  select count(*) + 1 into v_seq from public.invoices where branch_id = v_branch and business_date = v_date;

  insert into public.invoices (org_id, branch_id, customer_id, invoice_no, business_date,
                               gross_amount, discount_amount, total, created_by)
  select v_org, v_branch, v_customer,
         v_code || '-' || to_char(v_date, 'YYMMDD') || '-' || lpad(v_seq::text, 3, '0'),
         v_date, sum(proposed_amount), sum(proposed_amount - approved_amount), sum(approved_amount), auth.uid()
    from public.service_entries where id = any (p_entry_ids)
  returning * into inv;

  insert into public.invoice_items (invoice_id, service_entry_id, description, gross_amount, amount)
  select inv.id, se.id, s.name, se.proposed_amount, se.approved_amount
    from public.service_entries se join public.services s on s.id = se.service_id
   where se.id = any (p_entry_ids);

  perform private.audit(v_org, 'invoice.create', 'invoices', inv.id,
          jsonb_build_object('invoice_no', inv.invoice_no, 'total', inv.total, 'items', v_n));
  return inv;
end;
$$;

-- ---------- Payments ----------
create or replace function private.refresh_invoice_paid(p_invoice uuid) returns void
language sql security definer set search_path = public as $$
  update public.invoices i
     set paid_amount = x.paid,
         status = case when i.status = 'void' then 'void'
                       when x.paid = 0 then 'unpaid'
                       when x.paid < i.total then 'partially_paid'
                       else 'paid' end::public.invoice_status
    from (select coalesce(sum(amount), 0) as paid from public.payments
           where invoice_id = p_invoice and status <> 'exception') x
   where i.id = p_invoice
$$;

create or replace function public.record_payment(
  p_invoice_id uuid,
  p_method     public.payment_method,
  p_amount     numeric,
  p_reference  text default null
) returns public.payments
language plpgsql security definer set search_path = public as $$
declare
  inv public.invoices;
  v_ref text := nullif(upper(regexp_replace(coalesce(p_reference, ''), '\s', '', 'g')), '');
  v_today date := private.ist_date(now());
  pay public.payments;
begin
  perform private.require_role('manager', 'owner', 'receptionist');

  select * into inv from public.invoices where id = p_invoice_id for update;
  if not found or inv.org_id <> private.current_org_id() then raise exception 'Invoice not found'; end if;
  perform private.require_branch(inv.branch_id);

  if inv.status = 'void' then raise exception 'This invoice is void'; end if;
  if p_amount is null or p_amount <= 0 then raise exception 'Payment amount must be more than zero'; end if;
  if round(p_amount, 2) > inv.total - inv.paid_amount then
    raise exception 'Payment of % is more than the % outstanding on this invoice',
      round(p_amount, 2), inv.total - inv.paid_amount;
  end if;
  if private.is_day_locked(inv.branch_id, v_today) then
    raise exception 'Today has already been closed for this branch';
  end if;

  if p_method <> 'cash' then
    if v_ref is null then
      raise exception 'Enter the UTR / transaction reference for % payments', upper(p_method::text);
    end if;
    if length(v_ref) < 6 then
      raise exception 'That reference looks too short. Check the UTR / RRN on the payment confirmation';
    end if;
    if exists (select 1 from public.payments where org_id = inv.org_id and upper(reference) = v_ref) then
      raise exception 'Duplicate payment reference: % has already been recorded against another payment', v_ref;
    end if;
  else
    v_ref := null;
  end if;

  insert into public.payments (org_id, branch_id, invoice_id, method, amount, reference, status,
                               business_date, received_by)
  values (inv.org_id, inv.branch_id, inv.id, p_method, round(p_amount, 2), v_ref,
          case when p_method = 'cash' then 'verified' else 'pending' end::public.payment_status,
          v_today, auth.uid())
  returning * into pay;

  perform private.refresh_invoice_paid(inv.id);
  perform private.audit(inv.org_id, 'payment.record', 'payments', pay.id,
          jsonb_build_object('invoice_no', inv.invoice_no, 'method', p_method, 'amount', pay.amount, 'reference', v_ref));
  return pay;
exception
  when unique_violation then
    raise exception 'Duplicate payment reference: % has already been recorded against another payment', v_ref;
end;
$$;

-- Manual verification for the demo. Gmail / gateway matching (Phase 3) will call the same rules.
create or replace function public.verify_payment(
  p_payment_id uuid,
  p_decision   public.payment_status,
  p_note       text default null
) returns public.payments
language plpgsql security definer set search_path = public as $$
declare
  pay public.payments;
begin
  perform private.require_role('manager', 'owner', 'accountant');
  if p_decision not in ('verified', 'exception') then
    raise exception 'Decision must be verified or exception';
  end if;

  select * into pay from public.payments where id = p_payment_id for update;
  if not found or pay.org_id <> private.current_org_id() then raise exception 'Payment not found'; end if;
  perform private.require_branch(pay.branch_id);
  if pay.status <> 'pending' then raise exception 'This payment has already been reviewed'; end if;
  if p_decision = 'exception' and nullif(trim(p_note), '') is null then
    raise exception 'Add a short reason when marking a payment as an exception';
  end if;
  if p_decision = 'exception' and private.is_day_locked(pay.branch_id, pay.business_date) then
    raise exception 'That day is closed. Record the problem as an adjustment instead';
  end if;

  update public.payments
     set status = p_decision, verified_by = auth.uid(), verified_at = now(),
         verification_note = nullif(trim(p_note), '')
   where id = p_payment_id
  returning * into pay;

  perform private.refresh_invoice_paid(pay.invoice_id);
  perform private.audit(pay.org_id, 'payment.' || p_decision, 'payments', pay.id,
          jsonb_build_object('amount', pay.amount, 'reference', pay.reference, 'note', pay.verification_note));
  return pay;
end;
$$;

-- ---------- Day-end ----------
create or replace function public.day_end_preview(p_branch uuid, p_date date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform private.require_role('manager', 'owner', 'accountant');
  perform private.require_branch(p_branch);
  return private.compute_day_end(p_branch, p_date);
end;
$$;

create or replace function public.submit_day_end(
  p_branch       uuid,
  p_date         date,
  p_cash_counted numeric,
  p_note         text default null
) returns public.daily_closings
language plpgsql security definer set search_path = public as $$
declare
  v jsonb;
  c public.daily_closings;
  v_org uuid := private.current_org_id();
begin
  perform private.require_role('manager', 'owner');
  perform private.require_branch(p_branch);
  if p_date > private.ist_date(now()) then raise exception 'You cannot close a future date'; end if;
  if p_cash_counted is null or p_cash_counted < 0 then raise exception 'Enter the physical cash counted'; end if;

  select * into c from public.daily_closings where branch_id = p_branch and business_date = p_date for update;
  if found and c.status = 'submitted' then raise exception 'This day-end is already waiting for owner approval'; end if;
  if found and c.status = 'approved'  then raise exception 'This day has already been approved and locked'; end if;

  v := private.compute_day_end(p_branch, p_date);
  if (v->>'pending_approvals')::int > 0 then
    raise exception '% service(s) still need your approval before closing the day', v->>'pending_approvals';
  end if;
  if (v->>'unbilled_count')::int > 0 then
    raise exception '% approved service(s) have not been billed yet', v->>'unbilled_count';
  end if;

  insert into public.daily_closings as d (
    org_id, branch_id, business_date, status,
    services_count, gross_amount, discount_amount, net_sales, invoiced_amount,
    cash_collected, upi_collected, card_collected, pending_verification, outstanding, exceptions_count,
    cash_counted, cash_variance, manager_note, submitted_by, submitted_at,
    reviewed_by, reviewed_at, owner_note)
  values (
    v_org, p_branch, p_date, 'submitted',
    (v->>'services_count')::int, (v->>'gross_amount')::numeric, (v->>'discount_amount')::numeric,
    (v->>'net_sales')::numeric, (v->>'invoiced_amount')::numeric,
    (v->>'cash_collected')::numeric, (v->>'upi_collected')::numeric, (v->>'card_collected')::numeric,
    (v->>'pending_verification')::numeric, (v->>'outstanding')::numeric, (v->>'exceptions_count')::int,
    round(p_cash_counted, 2), round(p_cash_counted, 2) - (v->>'cash_collected')::numeric,
    nullif(trim(p_note), ''), auth.uid(), now(), null, null, null)
  on conflict (branch_id, business_date) do update set
    status = 'submitted',
    services_count = excluded.services_count, gross_amount = excluded.gross_amount,
    discount_amount = excluded.discount_amount, net_sales = excluded.net_sales,
    invoiced_amount = excluded.invoiced_amount, cash_collected = excluded.cash_collected,
    upi_collected = excluded.upi_collected, card_collected = excluded.card_collected,
    pending_verification = excluded.pending_verification, outstanding = excluded.outstanding,
    exceptions_count = excluded.exceptions_count, cash_counted = excluded.cash_counted,
    cash_variance = excluded.cash_variance, manager_note = excluded.manager_note,
    submitted_by = excluded.submitted_by, submitted_at = excluded.submitted_at
  returning * into c;

  perform private.audit(v_org, 'day_end.submit', 'daily_closings', c.id,
          jsonb_build_object('date', p_date, 'net_sales', c.net_sales, 'cash_variance', c.cash_variance));
  return c;
end;
$$;

create or replace function public.review_day_end(
  p_closing_id uuid,
  p_decision   public.closing_status,
  p_note       text default null
) returns public.daily_closings
language plpgsql security definer set search_path = public as $$
declare
  c public.daily_closings;
begin
  perform private.require_role('owner');
  if p_decision not in ('approved', 'returned') then
    raise exception 'Decision must be approved or returned';
  end if;

  select * into c from public.daily_closings where id = p_closing_id for update;
  if not found or c.org_id <> private.current_org_id() then raise exception 'Day-end report not found'; end if;
  if c.status <> 'submitted' then raise exception 'Only submitted reports can be reviewed'; end if;
  if p_decision = 'returned' and nullif(trim(p_note), '') is null then
    raise exception 'Tell the manager what to correct before returning the report';
  end if;

  update public.daily_closings
     set status = p_decision, reviewed_by = auth.uid(), reviewed_at = now(), owner_note = nullif(trim(p_note), '')
   where id = p_closing_id
  returning * into c;

  perform private.audit(c.org_id, 'day_end.' || p_decision, 'daily_closings', c.id,
          jsonb_build_object('date', c.business_date, 'note', c.owner_note));
  return c;
end;
$$;

-- ---------- Reporting ----------
create or replace function public.collections_summary(p_from date, p_to date)
returns table (branch_code text, method public.payment_method, status public.payment_status, amount numeric, payments bigint)
language sql stable security invoker set search_path = public as $$
  select b.code, p.method, p.status, sum(p.amount), count(*)
    from public.payments p join public.branches b on b.id = p.branch_id
   where p.business_date between p_from and p_to
   group by 1, 2, 3
   order by 1, 2, 3
$$;

-- ---------- Row-level security (read only; writes via functions) ----------
alter table public.invoices       enable row level security;
alter table public.invoice_items  enable row level security;
alter table public.payments       enable row level security;
alter table public.daily_closings enable row level security;

create policy invoice_read on public.invoices for select to authenticated
  using (org_id = private.current_org_id() and private.current_app_role() <> 'employee'
         and private.has_branch_access(branch_id));

create policy invoice_item_read on public.invoice_items for select to authenticated
  using (exists (select 1 from public.invoices i where i.id = invoice_id));

create policy payment_read on public.payments for select to authenticated
  using (org_id = private.current_org_id() and private.current_app_role() <> 'employee'
         and private.has_branch_access(branch_id));

create policy closing_read on public.daily_closings for select to authenticated
  using (org_id = private.current_org_id() and private.current_app_role() <> 'employee'
         and private.has_branch_access(branch_id));

-- ---------- Grants ----------
revoke all on public.invoices, public.invoice_items, public.payments, public.daily_closings from anon;
revoke insert, update, delete, truncate on public.invoices, public.invoice_items, public.payments, public.daily_closings from authenticated;
grant select on public.invoices, public.invoice_items, public.payments, public.daily_closings to authenticated;

revoke all on all functions in schema public  from anon, public;
revoke all on all functions in schema private from anon, public;
revoke execute on function private.validate_service_entry(), private.compute_day_end(uuid, date),
  private.refresh_invoice_paid(uuid), private.audit(uuid, text, text, uuid, jsonb) from authenticated;
grant execute on function private.ist_date(timestamptz), private.is_day_locked(uuid, date),
  private.require_role(text[]), private.require_branch(uuid) to authenticated;

grant execute on function public.review_service_entry(uuid, public.entry_status, numeric, text) to authenticated;
grant execute on function public.branch_summary(timestamptz, timestamptz) to authenticated;
grant execute on function public.monthly_revenue(int) to authenticated;
grant execute on function public.create_invoice(uuid[]) to authenticated;
grant execute on function public.record_payment(uuid, public.payment_method, numeric, text) to authenticated;
grant execute on function public.verify_payment(uuid, public.payment_status, text) to authenticated;
grant execute on function public.day_end_preview(uuid, date) to authenticated;
grant execute on function public.submit_day_end(uuid, date, numeric, text) to authenticated;
grant execute on function public.review_day_end(uuid, public.closing_status, text) to authenticated;
grant execute on function public.collections_summary(date, date) to authenticated;
