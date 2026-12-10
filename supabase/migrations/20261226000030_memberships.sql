-- =====================================================================
-- Customers & memberships (Milestone 5)
-- Selling a membership is a payment (cash / UPI / card) like any other: it counts in the day-end, UPI / card sales go
-- through verification and payment matching, and the books show the balance owed to the customer.
-- Redeeming is a "membership" payment on a bill, at any branch, limited to the customer's own unexpired balance.
-- The bonus part of a membership (e.g. pay 10,000, get 15,000) is booked as a discount when it is used.
-- =====================================================================

alter type public.payment_method add value if not exists 'membership';

alter table public.payments alter column invoice_id drop not null;
alter table public.payments
  add column if not exists membership_sale_id uuid references public.customer_memberships(id),
  add column if not exists redeemed_from      uuid references public.customer_memberships(id);
alter table public.payments drop constraint if exists reference_for_digital;
alter table public.payments
  add constraint payment_target check ((invoice_id is null) <> (membership_sale_id is null)),
  add constraint redemption_shape check ((method::text = 'membership') = (redeemed_from is not null) and (redeemed_from is null or invoice_id is not null)),
  add constraint reference_for_digital check (method::text in ('cash', 'membership') or reference is not null);
create index if not exists payments_redeemed_idx on public.payments (redeemed_from) where redeemed_from is not null;
create unique index if not exists payments_membership_sale_once on public.payments (membership_sale_id) where membership_sale_id is not null;

alter table public.customer_memberships
  add column if not exists membership_no text,
  add column if not exists sold_by       uuid references public.profiles(id),
  add column if not exists created_at    timestamptz not null default now();
update public.customer_memberships m set membership_no = 'MEM-' || lpad(x.n::text, 4, '0')
  from (select id, row_number() over (order by purchased_on, id) n from public.customer_memberships) x
 where x.id = m.id and m.membership_no is null;
create unique index if not exists customer_memberships_no on public.customer_memberships (org_id, membership_no);

create table public.customer_notes (
  id           uuid primary key default gen_random_uuid(),
  org_id       uuid not null references public.organisations(id),
  customer_id  uuid not null references public.customers(id),
  kind         text not null default 'preference' check (kind in ('preference', 'consultation', 'other')),
  note         text not null check (length(trim(note)) between 3 and 500),
  branch_id    uuid references public.branches(id),
  created_by   uuid references public.profiles(id),
  created_at   timestamptz not null default now()
);
create index customer_notes_customer_idx on public.customer_notes (customer_id, created_at desc);

-- Ledger: new sources and the bonus-value account
alter table public.journal_entries drop constraint if exists journal_entries_source_type_check;
alter table public.journal_entries add constraint journal_entries_source_type_check check (source_type in ('day_end', 'opening_stock', 'goods_receipt',
  'supplier_payment', 'payroll', 'payroll_paid', 'salary_advance', 'ad_spend', 'manual', 'reversal', 'membership_opening', 'membership_expiry'));
insert into public.accounts (org_id, code, name, type, grp, system)
select id, '4020', 'Membership bonus value used', 'income', null, true from public.organisations
on conflict (org_id, code) do nothing;

-- ---------- Shared customer lookup / registration ----------
create or replace function private.customer_for_phone(p_org uuid, p_phone text, p_name text, p_branch uuid) returns public.customers
language plpgsql security definer set search_path = public as $$
declare v_phone text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g'); v_cust public.customers; v_next int;
begin
  if length(v_phone) = 12 and left(v_phone, 2) = '91' then v_phone := right(v_phone, 10); end if;
  if length(v_phone) <> 10 then raise exception 'Enter a 10-digit mobile number'; end if;
  select * into v_cust from public.customers where org_id = p_org and phone = v_phone;
  if found then return v_cust; end if;
  if nullif(trim(p_name), '') is null then raise exception 'New customer: enter their name to register them'; end if;
  perform pg_advisory_xact_lock(hashtext('customer_code:' || p_org::text));
  select coalesce(max(substring(customer_code from 2)::int), 0) + 1 into v_next
    from public.customers where org_id = p_org and customer_code ~ '^C[0-9]+$';
  insert into public.customers (org_id, customer_code, full_name, phone, preferred_branch_id, lead_source)
  values (p_org, 'C' || lpad(v_next::text, 5, '0'), initcap(trim(p_name)), v_phone, p_branch, 'Walk-in')
  returning * into v_cust;
  perform private.audit(p_org, 'customer.create', 'customers', v_cust.id, jsonb_build_object('code', v_cust.customer_code));
  return v_cust;
end $$;

-- ---------- Sell ----------
create or replace function public.sell_membership(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := private.current_org_id(); v_branch uuid := nullif(p->>'branch_id', '')::uuid; v_today date := private.ist_date(now());
  v_method text := p->>'method'; v_ref text := nullif(upper(regexp_replace(coalesce(p->>'reference', ''), '\s', '', 'g')), '');
  pl public.membership_plans; c public.customers; m public.customer_memberships; pay public.payments; v_no text;
begin
  perform private.require_role('manager', 'owner', 'receptionist');
  if v_branch is null then raise exception 'Choose the branch'; end if;
  perform private.require_branch(v_branch);
  if private.is_day_locked(v_branch, v_today) then raise exception 'Today has already been closed for this branch'; end if;
  select * into pl from public.membership_plans where org_id = v_org and code = p->>'plan_code';
  if not found then raise exception 'Choose a membership plan'; end if;
  if v_method not in ('cash', 'upi', 'card') then raise exception 'Choose cash, UPI or card'; end if;
  if v_method <> 'cash' then
    if v_ref is null or length(v_ref) < 6 then raise exception 'Enter the UTR / RRN for % payments', upper(v_method); end if;
    if exists (select 1 from public.payments where org_id = v_org and upper(reference) = v_ref) then
      raise exception 'Duplicate payment reference: % has already been recorded', v_ref;
    end if;
  else
    v_ref := null;
  end if;
  c := private.customer_for_phone(v_org, p->>'phone', p->>'name', v_branch);
  v_no := private.next_doc_no(v_org, 'MEM');
  insert into public.customer_memberships (org_id, customer_id, plan_id, sold_at_branch, purchased_on, expires_on, amount_paid, entitlement,
                                           status, membership_no, sold_by)
  values (v_org, c.id, pl.id, v_branch, v_today, (v_today + make_interval(months => pl.validity_months))::date - 1, pl.price, pl.entitlement,
          'active', v_no, auth.uid())
  returning * into m;
  insert into public.payments (org_id, branch_id, invoice_id, membership_sale_id, method, amount, reference, status, business_date, received_by)
  values (v_org, v_branch, null, m.id, v_method::public.payment_method, pl.price, v_ref,
          case when v_method = 'cash' then 'verified' else 'pending' end::public.payment_status, v_today, auth.uid())
  returning * into pay;
  perform private.audit(v_org, 'membership.sell', 'customer_memberships', m.id,
          jsonb_build_object('no', v_no, 'plan', pl.code, 'customer', c.customer_code, 'method', v_method, 'amount', pl.price, 'reference', v_ref));
  return jsonb_build_object('membership_no', v_no, 'customer', c.full_name, 'customer_id', c.id, 'plan', pl.name,
                            'paid', pl.price, 'value', pl.entitlement, 'expires_on', m.expires_on, 'payment_status', pay.status);
exception when unique_violation then
  raise exception 'Duplicate payment reference: % has already been recorded', v_ref;
end $$;

-- ---------- Redeem ----------
create or replace function public.redeem_membership(p_invoice uuid, p_membership uuid, p_amount numeric) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := private.current_org_id(); v_today date := private.ist_date(now()); inv public.invoices; m public.customer_memberships;
  v_amt numeric := round(coalesce(p_amount, 0), 2); pay public.payments; v_sale_status text;
begin
  perform private.require_role('manager', 'owner', 'receptionist');
  select * into inv from public.invoices where id = p_invoice and org_id = v_org for update;
  if not found then raise exception 'Invoice not found'; end if;
  perform private.require_branch(inv.branch_id);
  if inv.status = 'void' then raise exception 'This invoice is void'; end if;
  if private.is_day_locked(inv.branch_id, v_today) then raise exception 'Today has already been closed for this branch'; end if;
  if v_amt <= 0 then raise exception 'Enter an amount above zero'; end if;
  if v_amt > inv.total - inv.paid_amount then raise exception 'Only % is due on this bill', inv.total - inv.paid_amount; end if;
  select * into m from public.customer_memberships where id = p_membership and org_id = v_org for update;
  if not found then raise exception 'Membership not found'; end if;
  if m.customer_id <> inv.customer_id then raise exception 'This membership belongs to a different customer'; end if;
  if m.status <> 'active' or m.expires_on < v_today then raise exception 'This membership is % ', case when m.expires_on < v_today then 'expired' else m.status end; end if;
  select status::text into v_sale_status from public.payments where membership_sale_id = m.id;
  if v_sale_status = 'exception' then raise exception 'The payment for this membership did not arrive. Sort that out first'; end if;
  if v_amt > m.entitlement - m.redeemed then raise exception 'Only % is left on this membership', m.entitlement - m.redeemed; end if;
  insert into public.payments (org_id, branch_id, invoice_id, method, amount, reference, status, business_date, received_by, redeemed_from)
  values (v_org, inv.branch_id, inv.id, 'membership'::public.payment_method, v_amt, null, 'verified', v_today, auth.uid(), m.id)
  returning * into pay;
  update public.customer_memberships set redeemed = redeemed + v_amt,
         status = case when redeemed + v_amt >= entitlement then 'exhausted' else status end
   where id = m.id;
  perform private.refresh_invoice_paid(inv.id);
  perform private.audit(v_org, 'membership.redeem', 'payments', pay.id,
          jsonb_build_object('invoice_no', inv.invoice_no, 'membership', m.membership_no, 'amount', v_amt));
  return jsonb_build_object('paid', v_amt, 'left', m.entitlement - m.redeemed - v_amt, 'membership_no', m.membership_no);
end $$;

-- ---------- Customer passport ----------
create or replace function public.customer_search(p_q text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v_q text := trim(coalesce(p_q, '')); v_digits text := regexp_replace(coalesce(p_q, ''), '\D', '', 'g');
begin
  perform private.require_role('manager', 'owner', 'receptionist', 'accountant');
  if length(v_q) < 3 then return '[]'::jsonb; end if;
  return coalesce((select jsonb_agg(x order by x->>'name') from (
    select jsonb_build_object('id', c.id, 'code', c.customer_code, 'name', c.full_name, 'phone', c.phone,
             'balance', (select coalesce(sum(m.entitlement - m.redeemed), 0) from public.customer_memberships m
                          where m.customer_id = c.id and m.status = 'active' and m.expires_on >= private.ist_date(now())),
             'last_visit', (select max(v.opened_at) from public.customer_visits v where v.customer_id = c.id)) x
      from public.customers c
     where c.org_id = v_org and (
       (length(v_digits) >= 4 and c.phone like '%' || right(v_digits, 10) || '%')
       or c.full_name ilike '%' || v_q || '%' or upper(c.customer_code) = upper(v_q))
     limit 20) q), '[]'::jsonb);
end $$;

create or replace function public.customer_profile(p_customer uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); c public.customers; v_today date := private.ist_date(now());
begin
  perform private.require_role('manager', 'owner', 'receptionist', 'accountant');
  select * into c from public.customers where id = p_customer and org_id = v_org;
  if not found then raise exception 'Customer not found'; end if;
  return jsonb_build_object(
    'customer', jsonb_build_object('id', c.id, 'code', c.customer_code, 'name', c.full_name, 'phone', c.phone, 'email', c.email,
                  'since', c.created_at, 'lead_source', c.lead_source,
                  'preferred_branch', (select name from public.branches where id = c.preferred_branch_id)),
    'stats', (select jsonb_build_object('visits', count(*), 'first_visit', min(v.opened_at), 'last_visit', max(v.opened_at),
                  'branches', count(distinct v.branch_id)) from public.customer_visits v where v.customer_id = c.id),
    'spend', (select jsonb_build_object('billed', coalesce(sum(total), 0), 'paid', coalesce(sum(paid_amount), 0),
                  'due', coalesce(sum(total - paid_amount) filter (where status in ('unpaid', 'partially_paid')), 0), 'bills', count(*))
                from public.invoices where customer_id = c.id and status <> 'void'),
    'memberships', coalesce((select jsonb_agg(jsonb_build_object('id', m.id, 'no', m.membership_no, 'plan', pl.name, 'paid', m.amount_paid,
                  'value', m.entitlement, 'used', m.redeemed, 'left', m.entitlement - m.redeemed, 'purchased_on', m.purchased_on,
                  'expires_on', m.expires_on, 'branch', b.name,
                  'status', case when m.status = 'active' and m.expires_on < v_today then 'expired' else m.status end,
                  'payment', (select p.status::text from public.payments p where p.membership_sale_id = m.id))
                  order by m.purchased_on desc)
                from public.customer_memberships m join public.membership_plans pl on pl.id = m.plan_id join public.branches b on b.id = m.sold_at_branch
               where m.customer_id = c.id), '[]'::jsonb),
    'services', coalesce((select jsonb_agg(x order by x->>'at' desc) from (
                  select jsonb_build_object('at', se.performed_at, 'service', s.name, 'by', e.first_name, 'branch', b.name, 'amount', se.approved_amount) x
                    from public.service_entries se join public.services s on s.id = se.service_id join public.branches b on b.id = se.branch_id
                    left join public.employees e on e.id = se.performed_by
                   where se.customer_id = c.id and se.status = 'approved' order by se.performed_at desc limit 25) q), '[]'::jsonb),
    'favourites', coalesce((select jsonb_agg(x) from (
                  select jsonb_build_object('service', s.name, 'times', count(*)) x
                    from public.service_entries se join public.services s on s.id = se.service_id
                   where se.customer_id = c.id and se.status = 'approved' group by s.name order by count(*) desc limit 5) q), '[]'::jsonb),
    'stylists', coalesce((select jsonb_agg(x) from (
                  select jsonb_build_object('name', e.first_name, 'times', count(*)) x
                    from public.service_entries se join public.employees e on e.id = se.performed_by
                   where se.customer_id = c.id and se.status = 'approved' group by e.first_name order by count(*) desc limit 3) q), '[]'::jsonb),
    'notes', coalesce((select jsonb_agg(jsonb_build_object('kind', n.kind, 'note', n.note, 'at', n.created_at, 'branch', b.name) order by n.created_at desc)
                from public.customer_notes n left join public.branches b on b.id = n.branch_id where n.customer_id = c.id), '[]'::jsonb),
    'consents', coalesce((select jsonb_object_agg(channel, granted) from public.communication_consents where org_id = v_org and phone = c.phone), '{}'::jsonb));
end $$;

create or replace function public.add_customer_note(p_customer uuid, p_kind text, p_note text, p_branch uuid default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v_id uuid;
begin
  perform private.require_role('manager', 'owner', 'receptionist');
  if not exists (select 1 from public.customers where id = p_customer and org_id = v_org) then raise exception 'Customer not found'; end if;
  if p_branch is not null then perform private.require_branch(p_branch); end if;
  if length(trim(coalesce(p_note, ''))) not between 3 and 500 then raise exception 'Write the note (3–500 characters)'; end if;
  insert into public.customer_notes (org_id, customer_id, kind, note, branch_id, created_by)
  values (v_org, p_customer, coalesce(nullif(p_kind, ''), 'preference'), trim(p_note), p_branch, auth.uid()) returning id into v_id;
  return jsonb_build_object('id', v_id);
exception when check_violation then raise exception 'Choose preference, consultation or other';
end $$;

create or replace function public.membership_overview() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v_today date := private.ist_date(now()); v_m date := date_trunc('month', private.ist_date(now()))::date;
begin
  perform private.require_role('owner', 'accountant');
  return jsonb_build_object(
    'active', (select count(*) from public.customer_memberships where org_id = v_org and status = 'active' and expires_on >= v_today),
    'value_left', (select coalesce(sum(entitlement - redeemed), 0) from public.customer_memberships where org_id = v_org and status = 'active' and expires_on >= v_today),
    'owed', (select coalesce(sum(round((entitlement - redeemed) * amount_paid / nullif(entitlement, 0), 2)), 0) from public.customer_memberships
              where org_id = v_org and status = 'active' and expires_on >= v_today),
    'sold_month', (select jsonb_build_object('count', count(*), 'amount', coalesce(sum(amount_paid), 0)) from public.customer_memberships
                    where org_id = v_org and purchased_on >= v_m),
    'redeemed_month', (select coalesce(sum(amount), 0) from public.payments where org_id = v_org and method::text = 'membership'
                        and status <> 'exception' and business_date >= v_m),
    'by_plan', coalesce((select jsonb_agg(x order by (x->>'price')::numeric) from (
                  select jsonb_build_object('plan', pl.name, 'price', pl.price, 'value', pl.entitlement,
                           'active', count(m.id) filter (where m.status = 'active' and m.expires_on >= v_today),
                           'sold', count(m.id), 'left', coalesce(sum(m.entitlement - m.redeemed) filter (where m.status = 'active' and m.expires_on >= v_today), 0)) x
                    from public.membership_plans pl left join public.customer_memberships m on m.plan_id = pl.id
                   where pl.org_id = v_org group by pl.id) q), '[]'::jsonb),
    'expiring', coalesce((select jsonb_agg(x order by x->>'expires_on') from (
                  select jsonb_build_object('customer_id', c.id, 'name', c.full_name, 'phone', c.phone, 'no', m.membership_no, 'plan', pl.name,
                           'left', m.entitlement - m.redeemed, 'expires_on', m.expires_on, 'branch', b.name) x
                    from public.customer_memberships m join public.customers c on c.id = m.customer_id
                    join public.membership_plans pl on pl.id = m.plan_id join public.branches b on b.id = m.sold_at_branch
                   where m.org_id = v_org and m.status = 'active' and m.expires_on between v_today and v_today + 30 and m.entitlement > m.redeemed) q), '[]'::jsonb));
end $$;

-- ---------- Existing functions updated ----------
-- record_payment: a membership balance is spent only through redeem_membership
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
  if p_method::text = 'membership' then raise exception 'Use "Pay from membership" to redeem a membership balance'; end if;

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

create or replace function private.post_day_end(p_closing uuid) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  d public.daily_closings; v_div numeric; v_lines jsonb := '[]'::jsonb;
  inv numeric; csh numeric; upi numeric; crd numeric; s_csh numeric; s_upi numeric; s_crd numeric; red numeric; red_paid numeric;
  r_amt numeric; r_cash numeric; r_upi numeric; r_card numeric;
  m_cons numeric; m_retail numeric; m_waste numeric; m_audit numeric; m_out numeric; m_in numeric;
begin
  select * into d from public.daily_closings where id = p_closing and status = 'approved';
  if not found then return null; end if;
  if exists (select 1 from public.journal_entries where org_id = d.org_id and source_type = 'day_end' and source_id = d.id) then return null; end if;
  v_div := private.gst_div(d.org_id);

  select coalesce(sum(total), 0) into inv from public.invoices
   where branch_id = d.branch_id and business_date = d.business_date and status <> 'void';
  select coalesce(sum(amount) filter (where method::text = 'cash' and invoice_id is not null), 0),
         coalesce(sum(amount) filter (where method::text = 'upi' and invoice_id is not null), 0),
         coalesce(sum(amount) filter (where method::text = 'card' and invoice_id is not null), 0),
         coalesce(sum(amount) filter (where method::text = 'cash' and membership_sale_id is not null), 0),
         coalesce(sum(amount) filter (where method::text = 'upi' and membership_sale_id is not null), 0),
         coalesce(sum(amount) filter (where method::text = 'card' and membership_sale_id is not null), 0)
    into csh, upi, crd, s_csh, s_upi, s_crd from public.payments
   where branch_id = d.branch_id and business_date = d.business_date and status <> 'exception';
  -- Redemptions: the paid share of the value used comes out of the membership balance owed; the bonus share is a discount
  select coalesce(sum(p.amount), 0), coalesce(sum(round(p.amount * m.amount_paid / nullif(m.entitlement, 0), 2)), 0)
    into red, red_paid from public.payments p join public.customer_memberships m on m.id = p.redeemed_from
   where p.branch_id = d.branch_id and p.business_date = d.business_date and p.method::text = 'membership' and p.status <> 'exception';
  select coalesce(sum(amount), 0), coalesce(sum(amount) filter (where method = 'cash'), 0),
         coalesce(sum(amount) filter (where method = 'upi'), 0), coalesce(sum(amount) filter (where method = 'card'), 0)
    into r_amt, r_cash, r_upi, r_card from public.retail_sales
   where branch_id = d.branch_id and business_date = d.business_date;
  select coalesce(-sum(value) filter (where movement_type = 'consumption'), 0),
         coalesce(-sum(value) filter (where movement_type = 'retail_sale'), 0),
         coalesce(-sum(value) filter (where movement_type = 'wastage'), 0),
         coalesce(-sum(value) filter (where movement_type = 'audit_adjustment'), 0),
         coalesce(-sum(value) filter (where movement_type = 'transfer_out'), 0),
         coalesce(sum(value) filter (where movement_type = 'transfer_in'), 0)
    into m_cons, m_retail, m_waste, m_audit, m_out, m_in from public.stock_movements
   where branch_id = d.branch_id and business_date = d.business_date;

  v_lines := jsonb_build_array(
    -- Services billed (GST-inclusive prices split into sales and GST)
    jsonb_build_object('code', '1100', 'dr', inv, 'memo', 'Bills raised'),
    jsonb_build_object('code', '4000', 'cr', round(inv / v_div, 2), 'memo', 'Services'),
    jsonb_build_object('code', '2100', 'cr', inv - round(inv / v_div, 2), 'memo', 'GST on services'),
    -- Collected against bills
    jsonb_build_object('code', '1000', 'dr', csh, 'memo', 'Cash collected'),
    jsonb_build_object('code', '1010', 'dr', upi, 'memo', 'UPI collected'),
    jsonb_build_object('code', '1020', 'dr', crd, 'memo', 'Card collected'),
    jsonb_build_object('code', '1100', 'cr', csh + upi + crd, 'memo', 'Collected against bills'),
    -- Memberships sold: money in, balance owed to the customer
    jsonb_build_object('code', '1000', 'dr', s_csh, 'memo', 'Membership sold (cash)'),
    jsonb_build_object('code', '1010', 'dr', s_upi, 'memo', 'Membership sold (UPI)'),
    jsonb_build_object('code', '1020', 'dr', s_crd, 'memo', 'Membership sold (card)'),
    jsonb_build_object('code', '2300', 'cr', s_csh + s_upi + s_crd, 'memo', 'Memberships sold'),
    -- Bills paid from memberships
    jsonb_build_object('code', '2300', 'dr', red_paid, 'memo', 'Paid from memberships'),
    jsonb_build_object('code', '4020', 'dr', red - red_paid, 'memo', 'Membership bonus value used'),
    jsonb_build_object('code', '1100', 'cr', red, 'memo', 'Paid from memberships'),
    -- Retail sales (paid at the counter)
    jsonb_build_object('code', '1000', 'dr', r_cash, 'memo', 'Retail cash'),
    jsonb_build_object('code', '1010', 'dr', r_upi, 'memo', 'Retail UPI'),
    jsonb_build_object('code', '1020', 'dr', r_card, 'memo', 'Retail card'),
    jsonb_build_object('code', '4010', 'cr', round(r_amt / v_div, 2), 'memo', 'Retail products'),
    jsonb_build_object('code', '2100', 'cr', r_amt - round(r_amt / v_div, 2), 'memo', 'GST on retail'),
    -- Stock leaving the shelf
    jsonb_build_object('code', '5000', 'dr', m_cons, 'memo', 'Products used in services'),
    jsonb_build_object('code', '5010', 'dr', m_retail, 'memo', 'Cost of retail products'),
    jsonb_build_object('code', '5020', 'dr', m_waste + m_audit, 'memo', 'Wastage and stock count'),
    jsonb_build_object('code', '1210', 'dr', m_out, 'memo', 'Sent to another branch'),
    jsonb_build_object('code', '1200', 'dr', m_in, 'memo', 'Received from another branch'),
    jsonb_build_object('code', '1210', 'cr', m_in, 'memo', 'Received from another branch'),
    jsonb_build_object('code', '1200', 'cr', m_cons + m_retail + m_waste + m_audit + m_out, 'memo', 'Stock out')
  );
  return private.post_entry(d.org_id, d.business_date, d.branch_id, 'day_end', d.id, null,
           'Day-end ' || to_char(d.business_date, 'DD Mon YYYY') || ' · ' || (select name from public.branches where id = d.branch_id),
           v_lines);
end $$;

create or replace function private.post_pending_core(p_org uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  r record; n_mem_open int := 0; n_mem_exp int := 0; n_day int := 0; n_open int := 0; n_grn int := 0; n_sup int := 0; n_pay int := 0; n_paid int := 0; n_adv int := 0; n_ad int := 0;
  v_lines jsonb; v_id uuid; v_posted numeric; v_want numeric;
begin
  perform pg_advisory_xact_lock(hashtext('post_ledgers:' || p_org::text));

  -- Opening stock: one entry per branch
  for r in select branch_id, min(business_date) d, sum(value) v from public.stock_movements
            where org_id = p_org and movement_type = 'opening' group by branch_id loop
    if exists (select 1 from public.journal_entries where org_id = p_org and source_type = 'opening_stock' and source_id = r.branch_id) then continue; end if;
    v_id := private.post_entry(p_org, r.d, r.branch_id, 'opening_stock', r.branch_id, null, 'Opening stock',
              jsonb_build_array(jsonb_build_object('code', '1200', 'dr', r.v), jsonb_build_object('code', '3100', 'cr', r.v)));
    if v_id is not null then n_open := n_open + 1; end if;
  end loop;

  -- Approved day-ends
  for r in select id from public.daily_closings c where org_id = p_org and status = 'approved'
            and not exists (select 1 from public.journal_entries j where j.org_id = p_org and j.source_type = 'day_end' and j.source_id = c.id)
            order by business_date loop
    if private.post_day_end(r.id) is not null then n_day := n_day + 1; end if;
  end loop;

  -- Goods received: stock in, owed to the supplier (value from the stock movements, so stock and books agree)
  for r in select g.id, g.grn_no, g.received_on, g.branch_id, coalesce(m.v, g.value) v, s.name supplier
             from public.goods_receipts g
             join public.purchase_orders po on po.id = g.po_id
             join public.suppliers s on s.id = po.supplier_id
             left join (select ref_id, sum(value) v from public.stock_movements where org_id = p_org and movement_type = 'receipt' group by ref_id) m on m.ref_id = g.id
            where g.org_id = p_org
              and not exists (select 1 from public.journal_entries j where j.org_id = p_org and j.source_type = 'goods_receipt' and j.source_id = g.id) loop
    v_id := private.post_entry(p_org, r.received_on, r.branch_id, 'goods_receipt', r.id, null, 'Goods received ' || r.grn_no || ' · ' || r.supplier,
              jsonb_build_array(jsonb_build_object('code', '1200', 'dr', r.v), jsonb_build_object('code', '2000', 'cr', r.v)));
    if v_id is not null then n_grn := n_grn + 1; end if;
  end loop;

  -- Supplier invoices paid: clears what was owed for goods received; any difference is a price difference
  for r in select si.id, si.invoice_no, si.paid_on, si.amount, si.received_value, po.branch_id, s.name supplier
             from public.supplier_invoices si join public.purchase_orders po on po.id = si.po_id join public.suppliers s on s.id = si.supplier_id
            where si.org_id = p_org and si.status = 'paid' and si.paid_on is not null
              and not exists (select 1 from public.journal_entries j where j.org_id = p_org and j.source_type = 'supplier_payment' and j.source_id = si.id) loop
    v_id := private.post_entry(p_org, r.paid_on, r.branch_id, 'supplier_payment', r.id, null, 'Paid ' || r.supplier || ' invoice ' || r.invoice_no,
              jsonb_build_array(jsonb_build_object('code', '2000', 'dr', r.received_value),
                                jsonb_build_object('code', '5030', 'dr', r.amount - r.received_value, 'memo', 'Invoice vs goods received'),
                                jsonb_build_object('code', '1030', 'cr', r.amount)));
    if v_id is not null then n_sup := n_sup + 1; end if;
  end loop;

  -- Payroll approved: salary cost by branch; owed to staff, PF/ESI, advances recovered
  for r in select pr.id, pr.run_no, pr.period_month from public.payroll_runs pr
            where pr.org_id = p_org and pr.status in ('approved', 'paid')
              and not exists (select 1 from public.journal_entries j where j.org_id = p_org and j.source_type = 'payroll' and j.source_id = pr.id) loop
    select coalesce(jsonb_agg(x), '[]'::jsonb) into v_lines from (
      select jsonb_build_object('code', '6000', 'branch_id', branch_id, 'dr', sum(net_pay + advance_recovery + pf + esi)) x
        from public.payslips where run_id = r.id group by branch_id
      union all select jsonb_build_object('code', '2200', 'branch_id', branch_id, 'cr', sum(net_pay)) from public.payslips where run_id = r.id group by branch_id
      union all select jsonb_build_object('code', '1300', 'branch_id', branch_id, 'cr', sum(advance_recovery)) from public.payslips where run_id = r.id group by branch_id
      union all select jsonb_build_object('code', '2210', 'branch_id', branch_id, 'cr', sum(pf + esi)) from public.payslips where run_id = r.id group by branch_id) q;
    v_id := private.post_entry(p_org, (r.period_month + interval '1 month - 1 day')::date, null, 'payroll', r.id, null,
              'Payroll ' || to_char(r.period_month, 'Mon YYYY') || ' (' || r.run_no || ')', v_lines);
    if v_id is not null then n_pay := n_pay + 1; end if;
  end loop;

  -- Payroll paid
  for r in select pr.id, pr.run_no, pr.period_month, private.ist_date(pr.paid_at) d from public.payroll_runs pr
            where pr.org_id = p_org and pr.status = 'paid' and pr.paid_at is not null
              and exists (select 1 from public.journal_entries j where j.org_id = p_org and j.source_type = 'payroll' and j.source_id = pr.id)
              and not exists (select 1 from public.journal_entries j where j.org_id = p_org and j.source_type = 'payroll_paid' and j.source_id = pr.id) loop
    select coalesce(jsonb_agg(x), '[]'::jsonb) into v_lines from (
      select jsonb_build_object('code', '2200', 'branch_id', branch_id, 'dr', sum(net_pay)) x from public.payslips where run_id = r.id group by branch_id
      union all select jsonb_build_object('code', '1030', 'branch_id', branch_id, 'cr', sum(net_pay)) from public.payslips where run_id = r.id group by branch_id) q;
    v_id := private.post_entry(p_org, r.d, null, 'payroll_paid', r.id, null, 'Salaries paid for ' || to_char(r.period_month, 'Mon YYYY'), v_lines);
    if v_id is not null then n_paid := n_paid + 1; end if;
  end loop;

  -- Salary advances given (paid from the bank)
  for r in select a.id, a.amount, a.given_on, e.branch_id, e.first_name from public.salary_advances a join public.employees e on e.id = a.employee_id
            where a.org_id = p_org
              and not exists (select 1 from public.journal_entries j where j.org_id = p_org and j.source_type = 'salary_advance' and j.source_id = a.id) loop
    v_id := private.post_entry(p_org, r.given_on, r.branch_id, 'salary_advance', r.id, null, 'Salary advance · ' || r.first_name,
              jsonb_build_array(jsonb_build_object('code', '1300', 'dr', r.amount), jsonb_build_object('code', '1030', 'cr', r.amount)));
    if v_id is not null then n_adv := n_adv + 1; end if;
  end loop;

  -- Real ad spend (demo figures excluded), one entry per finished month; later changes post as a correction
  for r in select date_trunc('month', s.spend_date)::date m, sum(s.amount) v from public.campaign_spend s
            where s.org_id = p_org and s.source <> 'demo' and s.spend_date < date_trunc('month', private.ist_date(now()))::date
            group by 1 loop
    select coalesce(sum(l.debit - l.credit), 0) into v_posted from public.journal_lines l join public.journal_entries j on j.id = l.entry_id
     where j.org_id = p_org and j.source_type = 'ad_spend' and j.source_ref like to_char(r.m, 'YYYY-MM') || '%' and l.account_id = private.acct(p_org, '6120');
    v_want := r.v - v_posted;
    if v_want = 0 then continue; end if;
    v_id := private.post_entry(p_org, (r.m + interval '1 month - 1 day')::date, null, 'ad_spend', null,
              to_char(r.m, 'YYYY-MM') || case when v_posted = 0 then '' else '#' || to_char(now(), 'YYYYMMDDHH24MISS') end,
              'Ad spend ' || to_char(r.m, 'Mon YYYY') || case when v_posted = 0 then '' else ' (correction)' end,
              jsonb_build_array(jsonb_build_object('code', '6120', 'dr', v_want), jsonb_build_object('code', '1030', 'cr', v_want)));
    if v_id is not null then n_ad := n_ad + 1; end if;
  end loop;

  -- Memberships sold before the OS recorded their payment: their unused paid value, once, as an opening balance
  if not exists (select 1 from public.journal_entries where org_id = p_org and source_type = 'membership_opening') then
    select coalesce(jsonb_agg(x), '[]'::jsonb) into v_lines from (
      select jsonb_build_object('code', '2300', 'branch_id', m.sold_at_branch, 'cr',
               sum(round((m.entitlement - m.redeemed + coalesce((select sum(p.amount) from public.payments p where p.redeemed_from = m.id and p.status <> 'exception'), 0)) * m.amount_paid / nullif(m.entitlement, 0), 2))) x
        from public.customer_memberships m
       where m.org_id = p_org and not exists (select 1 from public.payments p where p.membership_sale_id = m.id)
       group by m.sold_at_branch
      union all
      select jsonb_build_object('code', '3100', 'branch_id', m.sold_at_branch, 'dr',
               sum(round((m.entitlement - m.redeemed + coalesce((select sum(p.amount) from public.payments p where p.redeemed_from = m.id and p.status <> 'exception'), 0)) * m.amount_paid / nullif(m.entitlement, 0), 2)))
        from public.customer_memberships m
       where m.org_id = p_org and not exists (select 1 from public.payments p where p.membership_sale_id = m.id)
       group by m.sold_at_branch) q;
    v_id := private.post_entry(p_org, private.ist_date(now()), null, 'membership_opening', p_org, null,
              'Membership balances owed when the books started', v_lines);
    if v_id is not null then n_mem_open := 1; end if;
  end if;

  -- Expired memberships: the unused paid value is no longer owed
  for r in select m.id, m.membership_no, m.sold_at_branch, m.expires_on,
                  round((m.entitlement - m.redeemed) * m.amount_paid / nullif(m.entitlement, 0), 2) owed
             from public.customer_memberships m
            where m.org_id = p_org and m.status = 'active' and m.expires_on < private.ist_date(now()) for update loop
    update public.customer_memberships set status = 'expired' where id = r.id;
    if r.owed > 0 and not exists (select 1 from public.journal_entries j where j.org_id = p_org and j.source_type = 'membership_expiry' and j.source_id = r.id) then
      v_id := private.post_entry(p_org, r.expires_on + 1, r.sold_at_branch, 'membership_expiry', r.id, null,
                'Membership expired unused · ' || coalesce(r.membership_no, ''),
                jsonb_build_array(jsonb_build_object('code', '2300', 'dr', r.owed), jsonb_build_object('code', '4900', 'cr', r.owed, 'memo', 'Unused membership value')));
      if v_id is not null then n_mem_exp := n_mem_exp + 1; end if;
    end if;
  end loop;

  return jsonb_build_object('membership_opening', n_mem_open, 'memberships_expired', n_mem_exp, 'day_ends', n_day, 'opening_stock', n_open, 'goods_receipts', n_grn, 'supplier_payments', n_sup,
                            'payroll', n_pay, 'payroll_paid', n_paid, 'salary_advances', n_adv, 'ad_spend', n_ad);
end $$;
-- ---------- Access ----------
alter table public.customer_notes enable row level security;
create policy customer_note_read on public.customer_notes for select to authenticated
  using (org_id = (select private.current_org_id()) and (select private.current_app_role())::text in ('owner', 'manager', 'receptionist', 'accountant'));
revoke all on public.customer_notes from anon, authenticated;
grant select on public.customer_notes to authenticated;

revoke all on function private.customer_for_phone(uuid, text, text, uuid) from public, anon, authenticated;
revoke all on function public.sell_membership(jsonb), public.redeem_membership(uuid, uuid, numeric), public.customer_search(text),
  public.customer_profile(uuid), public.add_customer_note(uuid, text, text, uuid), public.membership_overview() from public, anon;
grant execute on function public.sell_membership(jsonb), public.redeem_membership(uuid, uuid, numeric), public.customer_search(text),
  public.customer_profile(uuid), public.add_customer_note(uuid, text, text, uuid), public.membership_overview() to authenticated;
