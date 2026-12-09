-- =====================================================================
-- Accounting ledgers (Milestone 5, part 2)
-- Double-entry books posted automatically from records that can no longer change:
--   approved (locked) branch day-ends: service sales + GST, collections, retail sales, stock used,
--     wastage, stock-count differences, transfers between branches
--   opening stock, goods receipts (stock in / supplier payable), supplier invoices paid,
--   approved and paid payroll, salary advances, real ad spend (closed months)
-- plus manual entries (expenses, bank deposits, owner money) by owner / accountant.
-- Entries are never edited: a manual entry is corrected by reversing it. Books can be locked up to a date.
-- Postings are idempotent: running post_ledgers twice posts nothing new.
-- =====================================================================

create table public.accounts (
  id       uuid primary key default gen_random_uuid(),
  org_id   uuid not null references public.organisations(id),
  code     text not null check (code ~ '^[0-9]{4}$'),
  name     text not null,
  type     text not null check (type in ('asset', 'liability', 'equity', 'income', 'expense')),
  grp      text check (grp in ('cash', 'direct', 'operating')),
  system   boolean not null default false,
  active   boolean not null default true,
  unique (org_id, code)
);

create table public.journal_entries (
  id           uuid primary key default gen_random_uuid(),
  org_id       uuid not null references public.organisations(id),
  entry_no     text not null,
  entry_date   date not null,
  branch_id    uuid references public.branches(id),
  source_type  text not null check (source_type in ('day_end', 'opening_stock', 'goods_receipt', 'supplier_payment',
                 'payroll', 'payroll_paid', 'salary_advance', 'ad_spend', 'manual', 'reversal')),
  source_id    uuid,
  source_ref   text,
  narration    text not null,
  reverses     uuid references public.journal_entries(id),
  reversed_by  uuid references public.journal_entries(id),
  total        numeric(14,2) not null,
  created_by   uuid references public.profiles(id),
  created_at   timestamptz not null default now(),
  unique (org_id, entry_no)
);
create unique index journal_source_once on public.journal_entries (org_id, source_type, source_id, coalesce(source_ref, ''))
  where source_id is not null;
create index journal_entries_date_idx on public.journal_entries (org_id, entry_date);

create table public.journal_lines (
  id          uuid primary key default gen_random_uuid(),
  entry_id    uuid not null references public.journal_entries(id),
  org_id      uuid not null references public.organisations(id),
  account_id  uuid not null references public.accounts(id),
  branch_id   uuid references public.branches(id),
  debit       numeric(14,2) not null default 0 check (debit >= 0),
  credit      numeric(14,2) not null default 0 check (credit >= 0),
  memo        text,
  check ((debit > 0) <> (credit > 0))
);
create index journal_lines_entry_idx on public.journal_lines (entry_id);
create index journal_lines_account_idx on public.journal_lines (org_id, account_id);

-- ---------- Chart of accounts ----------
create or replace function private.seed_accounts(p_org uuid) returns void
language sql security definer set search_path = public as $$
  insert into public.accounts (org_id, code, name, type, grp, system)
  select p_org, c, n, t, g, true from (values
    ('1000', 'Cash in hand', 'asset', 'cash'),
    ('1010', 'UPI collections (to reach bank)', 'asset', 'cash'),
    ('1020', 'Card collections (to reach bank)', 'asset', 'cash'),
    ('1030', 'Bank account', 'asset', 'cash'),
    ('1100', 'Customer receivables', 'asset', null),
    ('1200', 'Stock', 'asset', null),
    ('1210', 'Stock in transit between branches', 'asset', null),
    ('1300', 'Salary advances', 'asset', null),
    ('2000', 'Supplier payables', 'liability', null),
    ('2100', 'GST payable', 'liability', null),
    ('2200', 'Salaries payable', 'liability', null),
    ('2210', 'PF and ESI payable', 'liability', null),
    ('2300', 'Membership balances owed', 'liability', null),
    ('3000', 'Owner''s capital', 'equity', null),
    ('3100', 'Opening balances', 'equity', null),
    ('4000', 'Service sales', 'income', null),
    ('4010', 'Retail product sales', 'income', null),
    ('4900', 'Other income', 'income', null),
    ('5000', 'Products used in services', 'expense', 'direct'),
    ('5010', 'Cost of retail products sold', 'expense', 'direct'),
    ('5020', 'Wastage and stock count differences', 'expense', 'direct'),
    ('5030', 'Supplier price differences', 'expense', 'direct'),
    ('6000', 'Salaries and incentives', 'expense', 'operating'),
    ('6100', 'Rent', 'expense', 'operating'),
    ('6110', 'Electricity and utilities', 'expense', 'operating'),
    ('6120', 'Marketing and ad spend', 'expense', 'operating'),
    ('6130', 'Repairs and maintenance', 'expense', 'operating'),
    ('6140', 'Software and subscriptions', 'expense', 'operating'),
    ('6150', 'Bank and card charges', 'expense', 'operating'),
    ('6190', 'Other expenses', 'expense', 'operating')
  ) v(c, n, t, g)
  on conflict (org_id, code) do nothing
$$;
select private.seed_accounts(id) from public.organisations;

create or replace function private.acct(p_org uuid, p_code text) returns uuid
language sql stable security definer set search_path = public as $$
  select id from public.accounts where org_id = p_org and code = p_code
$$;

-- GST divisor for GST-inclusive prices (1 when prices exclude GST: nothing is split out)
create or replace function private.gst_div(p_org uuid) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce((select case when prices_include_gst then 1 + gst_rate_pct / 100 else 1 end
                     from public.inventory_settings where org_id = p_org), 1.18)
$$;

-- ---------- Posting ----------
-- Lines: [{code, branch_id, dr, cr, memo}] — zero lines are dropped; equal-and-opposite lines on one account are kept.
-- Auto postings dated inside locked books move to the first open day (and say so); manual ones are refused.
create or replace function private.post_entry(p_org uuid, p_date date, p_branch uuid, p_source text, p_source_id uuid,
                                              p_source_ref text, p_narration text, p_lines jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_lock date; v_date date := p_date; v_narr text := p_narration; v_id uuid; v_dr numeric; v_cr numeric; l jsonb; v_acc uuid;
begin
  select books_locked_until into v_lock from public.finance_settings where org_id = p_org;
  if v_lock is not null and v_date <= v_lock then
    if p_source in ('manual', 'reversal') then raise exception 'The books are locked up to %', to_char(v_lock, 'DD Mon YYYY'); end if;
    v_narr := v_narr || ' (late: belongs to ' || to_char(p_date, 'DD Mon YYYY') || ')';
    v_date := v_lock + 1;
  end if;
  select coalesce(sum(round(coalesce((x->>'dr')::numeric, 0), 2)), 0), coalesce(sum(round(coalesce((x->>'cr')::numeric, 0), 2)), 0)
    into v_dr, v_cr from jsonb_array_elements(p_lines) x;
  if v_dr <> v_cr then raise exception 'Entry does not balance (debits %, credits %)', v_dr, v_cr; end if;
  if v_dr = 0 then return null; end if;
  insert into public.journal_entries (org_id, entry_no, entry_date, branch_id, source_type, source_id, source_ref, narration, total, created_by)
  values (p_org, private.next_doc_no(p_org, 'JV'), v_date, p_branch, p_source, p_source_id, p_source_ref, v_narr, v_dr, auth.uid())
  returning id into v_id;
  for l in select * from jsonb_array_elements(p_lines) loop
    v_dr := round(coalesce((l->>'dr')::numeric, 0), 2); v_cr := round(coalesce((l->>'cr')::numeric, 0), 2);
    if v_dr < 0 then v_cr := v_cr - v_dr; v_dr := 0; end if;
    if v_cr < 0 then v_dr := v_dr - v_cr; v_cr := 0; end if;
    if v_dr = v_cr then continue; end if;
    if v_dr > 0 and v_cr > 0 then
      if v_dr > v_cr then v_dr := v_dr - v_cr; v_cr := 0; else v_cr := v_cr - v_dr; v_dr := 0; end if;
    end if;
    v_acc := coalesce(nullif(l->>'account_id', '')::uuid, private.acct(p_org, l->>'code'));
    if v_acc is null then raise exception 'Unknown account %', coalesce(l->>'code', l->>'account_id'); end if;
    insert into public.journal_lines (entry_id, org_id, account_id, branch_id, debit, credit, memo)
    values (v_id, p_org, v_acc, coalesce(nullif(l->>'branch_id', '')::uuid, p_branch), v_dr, v_cr, left(l->>'memo', 200));
  end loop;
  select coalesce(sum(debit), 0), coalesce(sum(credit), 0) into v_dr, v_cr from public.journal_lines where entry_id = v_id;
  if v_dr <> v_cr then raise exception 'Entry does not balance (debits %, credits %)', v_dr, v_cr; end if;
  if v_dr = 0 then delete from public.journal_entries where id = v_id; return null; end if;
  update public.journal_entries set total = v_dr where id = v_id;
  return v_id;
end $$;

-- One branch-day, from the approved day-end
create or replace function private.post_day_end(p_closing uuid) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  d public.daily_closings; v_div numeric; v_lines jsonb := '[]'::jsonb;
  inv numeric; csh numeric; upi numeric; crd numeric;
  r_amt numeric; r_cash numeric; r_upi numeric; r_card numeric;
  m_cons numeric; m_retail numeric; m_waste numeric; m_audit numeric; m_out numeric; m_in numeric;
begin
  select * into d from public.daily_closings where id = p_closing and status = 'approved';
  if not found then return null; end if;
  if exists (select 1 from public.journal_entries where org_id = d.org_id and source_type = 'day_end' and source_id = d.id) then return null; end if;
  v_div := private.gst_div(d.org_id);

  select coalesce(sum(total), 0) into inv from public.invoices
   where branch_id = d.branch_id and business_date = d.business_date and status <> 'void';
  select coalesce(sum(amount) filter (where method = 'cash'), 0), coalesce(sum(amount) filter (where method = 'upi'), 0),
         coalesce(sum(amount) filter (where method = 'card'), 0)
    into csh, upi, crd from public.payments
   where branch_id = d.branch_id and business_date = d.business_date and status <> 'exception';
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
  r record; n_day int := 0; n_open int := 0; n_grn int := 0; n_sup int := 0; n_pay int := 0; n_paid int := 0; n_adv int := 0; n_ad int := 0;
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

  return jsonb_build_object('day_ends', n_day, 'opening_stock', n_open, 'goods_receipts', n_grn, 'supplier_payments', n_sup,
                            'payroll', n_pay, 'payroll_paid', n_paid, 'salary_advances', n_adv, 'ad_spend', n_ad);
end $$;

-- ---------- Staff functions ----------
create or replace function public.post_ledgers() returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v jsonb;
begin
  perform private.require_role('owner', 'accountant');
  v := private.post_pending_core(v_org);
  perform private.audit(v_org, 'ledgers.post', 'organisation', v_org, v);
  return v;
end $$;

-- Manual entry: [{account_id or code, branch_id, dr, cr, memo}]
create or replace function public.post_manual_journal(p_date date, p_narration text, p_lines jsonb, p_branch uuid default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v_id uuid; l jsonb;
begin
  perform private.require_role('owner', 'accountant');
  if p_date is null or p_date > private.ist_date(now()) then raise exception 'Choose a date up to today'; end if;
  if nullif(trim(p_narration), '') is null then raise exception 'Add a short description'; end if;
  if jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) < 2 or jsonb_array_length(p_lines) > 40 then
    raise exception 'An entry needs 2 to 40 lines';
  end if;
  for l in select * from jsonb_array_elements(p_lines) loop
    if coalesce((l->>'dr')::numeric, 0) < 0 or coalesce((l->>'cr')::numeric, 0) < 0 then raise exception 'Amounts cannot be negative'; end if;
    if nullif(l->>'account_id', '') is not null and not exists (select 1 from public.accounts where id = (l->>'account_id')::uuid and org_id = v_org and active) then
      raise exception 'Unknown account';
    end if;
    if nullif(l->>'branch_id', '') is not null and not exists (select 1 from public.branches where id = (l->>'branch_id')::uuid and org_id = v_org) then
      raise exception 'Unknown branch';
    end if;
  end loop;
  if p_branch is not null and not exists (select 1 from public.branches where id = p_branch and org_id = v_org) then raise exception 'Unknown branch'; end if;
  v_id := private.post_entry(v_org, p_date, p_branch, 'manual', null, null, trim(p_narration), p_lines);
  if v_id is null then raise exception 'Enter an amount'; end if;
  perform private.audit(v_org, 'ledgers.manual', 'journal_entries', v_id, jsonb_build_object('narration', p_narration));
  return jsonb_build_object('id', v_id, 'entry_no', (select entry_no from public.journal_entries where id = v_id));
end $$;

-- Simple expense: one expense account, paid from cash / bank / owner's pocket
create or replace function public.record_expense(p_date date, p_account uuid, p_amount numeric, p_paid_from text, p_note text, p_branch uuid default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); a public.accounts; v_from text;
begin
  perform private.require_role('owner', 'accountant');
  select * into a from public.accounts where id = p_account and org_id = v_org and active;
  if not found or a.type <> 'expense' then raise exception 'Choose an expense account'; end if;
  if coalesce(p_amount, 0) <= 0 then raise exception 'Enter an amount above zero'; end if;
  v_from := case p_paid_from when 'cash' then '1000' when 'bank' then '1030' when 'owner' then '3000' end;
  if v_from is null then raise exception 'Choose how it was paid'; end if;
  return public.post_manual_journal(p_date, a.name || coalesce(' · ' || nullif(trim(p_note), ''), ''),
           jsonb_build_array(jsonb_build_object('account_id', a.id, 'dr', p_amount, 'branch_id', p_branch),
                             jsonb_build_object('code', v_from, 'cr', p_amount, 'branch_id', p_branch)), p_branch);
end $$;

create or replace function public.reverse_journal(p_entry uuid, p_reason text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); e public.journal_entries; v_id uuid; v_lines jsonb;
begin
  perform private.require_role('owner', 'accountant');
  if nullif(trim(p_reason), '') is null then raise exception 'Add a reason'; end if;
  select * into e from public.journal_entries where id = p_entry and org_id = v_org for update;
  if not found then raise exception 'Entry not found'; end if;
  if e.source_type <> 'manual' then raise exception 'Only manual entries can be reversed. Automatic entries follow their source record'; end if;
  if e.reversed_by is not null then raise exception 'Already reversed'; end if;
  select jsonb_agg(jsonb_build_object('account_id', account_id, 'branch_id', branch_id, 'dr', credit, 'cr', debit, 'memo', memo))
    into v_lines from public.journal_lines where entry_id = e.id;
  v_id := private.post_entry(v_org, private.ist_date(now()), e.branch_id, 'reversal', e.id, null,
            'Reversal of ' || e.entry_no || ': ' || trim(p_reason), v_lines);
  update public.journal_entries set reverses = e.id where id = v_id;
  update public.journal_entries set reversed_by = v_id where id = e.id;
  perform private.audit(v_org, 'ledgers.reverse', 'journal_entries', e.id, jsonb_build_object('reason', p_reason, 'reversal', v_id));
  return jsonb_build_object('id', v_id, 'entry_no', (select entry_no from public.journal_entries where id = v_id));
end $$;

create or replace function public.lock_books(p_until date) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v_old date;
begin
  perform private.require_role('owner');
  if p_until is not null and p_until >= private.ist_date(now()) then raise exception 'Lock only past dates'; end if;
  select books_locked_until into v_old from public.finance_settings where org_id = v_org;
  insert into public.finance_settings (org_id, books_locked_until, updated_by, updated_at) values (v_org, p_until, auth.uid(), now())
  on conflict (org_id) do update set books_locked_until = excluded.books_locked_until, updated_by = auth.uid(), updated_at = now();
  perform private.audit(v_org, 'ledgers.lock', 'organisation', v_org, jsonb_build_object('from', v_old, 'to', p_until));
  return jsonb_build_object('books_locked_until', p_until);
end $$;

create or replace function public.add_account(p_code text, p_name text, p_type text, p_grp text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v_id uuid;
begin
  perform private.require_role('owner', 'accountant');
  if coalesce(p_code, '') !~ '^[0-9]{4}$' then raise exception 'Code must be 4 digits'; end if;
  if nullif(trim(p_name), '') is null then raise exception 'Enter a name'; end if;
  if p_type not in ('asset', 'liability', 'equity', 'income', 'expense') then raise exception 'Unknown type'; end if;
  if p_type = 'expense' and coalesce(p_grp, 'operating') not in ('direct', 'operating') then raise exception 'Unknown group'; end if;
  insert into public.accounts (org_id, code, name, type, grp)
  values (v_org, p_code, trim(p_name), p_type, case when p_type = 'expense' then coalesce(p_grp, 'operating') when p_grp = 'cash' and p_type = 'asset' then 'cash' end)
  returning id into v_id;
  perform private.audit(v_org, 'ledgers.account_add', 'accounts', v_id, jsonb_build_object('code', p_code, 'name', p_name));
  return jsonb_build_object('id', v_id);
exception when unique_violation then raise exception 'That code is already used';
end $$;

-- ---------- Reports ----------
-- Balances use the account's natural side: debit-minus-credit for assets and expenses, the reverse otherwise.
create or replace function public.trial_balance(p_from date, p_to date, p_branch uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v jsonb;
begin
  perform private.require_role('owner', 'accountant');
  select coalesce(jsonb_agg(jsonb_build_object('account_id', a.id, 'code', a.code, 'name', a.name, 'type', a.type,
           'opening', s.op, 'debit', s.dr, 'credit', s.cr, 'closing', s.op + s.dr - s.cr) order by a.code), '[]'::jsonb) into v
    from public.accounts a
    join lateral (
      select coalesce(sum(l.debit - l.credit) filter (where j.entry_date < p_from), 0) op,
             coalesce(sum(l.debit) filter (where j.entry_date between p_from and p_to), 0) dr,
             coalesce(sum(l.credit) filter (where j.entry_date between p_from and p_to), 0) cr
        from public.journal_lines l join public.journal_entries j on j.id = l.entry_id
       where l.account_id = a.id and j.entry_date <= p_to and (p_branch is null or l.branch_id = p_branch)) s on true
   where a.org_id = v_org and (s.op <> 0 or s.dr <> 0 or s.cr <> 0);
  return jsonb_build_object('rows', v,
    'total_debit', (select coalesce(sum((x->>'debit')::numeric), 0) from jsonb_array_elements(v) x),
    'total_credit', (select coalesce(sum((x->>'credit')::numeric), 0) from jsonb_array_elements(v) x),
    'closing_debit', (select coalesce(sum(greatest((x->>'closing')::numeric, 0)), 0) from jsonb_array_elements(v) x),
    'closing_credit', (select coalesce(sum(greatest(-(x->>'closing')::numeric, 0)), 0) from jsonb_array_elements(v) x));
end $$;

create or replace function public.account_ledger(p_account uuid, p_from date, p_to date, p_branch uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); a public.accounts; v_op numeric; v jsonb;
begin
  perform private.require_role('owner', 'accountant');
  select * into a from public.accounts where id = p_account and org_id = v_org;
  if not found then raise exception 'Account not found'; end if;
  select coalesce(sum(l.debit - l.credit), 0) into v_op from public.journal_lines l join public.journal_entries j on j.id = l.entry_id
   where l.account_id = a.id and j.entry_date < p_from and (p_branch is null or l.branch_id = p_branch);
  select coalesce(jsonb_agg(jsonb_build_object('entry_id', j.id, 'entry_no', j.entry_no, 'date', j.entry_date, 'narration', j.narration,
           'memo', l.memo, 'branch', b.name, 'debit', l.debit, 'credit', l.credit,
           'balance', v_op + sum(l.debit - l.credit) over (order by j.entry_date, j.entry_no, l.id)) order by j.entry_date, j.entry_no, l.id), '[]'::jsonb)
    into v
    from public.journal_lines l join public.journal_entries j on j.id = l.entry_id left join public.branches b on b.id = l.branch_id
   where l.account_id = a.id and j.entry_date between p_from and p_to and (p_branch is null or l.branch_id = p_branch);
  return jsonb_build_object('account', jsonb_build_object('code', a.code, 'name', a.name, 'type', a.type), 'opening', v_op, 'lines', v,
                            'closing', v_op + coalesce((select sum((x->>'debit')::numeric - (x->>'credit')::numeric) from jsonb_array_elements(v) x), 0));
end $$;

-- P&L by account and branch (amounts positive = income earned / cost incurred)
create or replace function public.profit_and_loss(p_from date, p_to date, p_branch uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v jsonb; inc numeric; dir numeric; opx numeric;
begin
  perform private.require_role('owner', 'accountant');
  select coalesce(jsonb_agg(r order by r->>'code'), '[]'::jsonb) into v from (
    select jsonb_build_object('code', a.code, 'name', a.name, 'type', a.type, 'grp', a.grp,
             'amount', sum(case when a.type = 'income' then l.credit - l.debit else l.debit - l.credit end),
             'by_branch', jsonb_object_agg(coalesce(b.code, 'Head office'), x.amt)) r
      from public.accounts a
      join (select l.account_id, l.branch_id, sum(l.debit) debit, sum(l.credit) credit from public.journal_lines l
              join public.journal_entries j on j.id = l.entry_id
             where j.org_id = v_org and j.entry_date between p_from and p_to and (p_branch is null or l.branch_id = p_branch)
             group by 1, 2) l on l.account_id = a.id
      left join public.branches b on b.id = l.branch_id
      cross join lateral (select case when a.type = 'income' then l.credit - l.debit else l.debit - l.credit end amt) x
     where a.org_id = v_org and a.type in ('income', 'expense')
     group by a.id, a.code, a.name, a.type, a.grp) q;
  select coalesce(sum((x->>'amount')::numeric) filter (where x->>'type' = 'income'), 0),
         coalesce(sum((x->>'amount')::numeric) filter (where x->>'grp' = 'direct'), 0),
         coalesce(sum((x->>'amount')::numeric) filter (where x->>'type' = 'expense' and coalesce(x->>'grp', 'operating') <> 'direct'), 0)
    into inc, dir, opx from jsonb_array_elements(v) x;
  return jsonb_build_object('rows', v, 'income', inc, 'direct_costs', dir, 'gross_profit', inc - dir, 'operating_costs', opx,
                            'net_profit', inc - dir - opx);
end $$;

create or replace function public.balance_sheet(p_as_of date, p_branch uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v jsonb; earn numeric; ast numeric; liab numeric; eq numeric;
begin
  perform private.require_role('owner', 'accountant');
  select coalesce(jsonb_agg(jsonb_build_object('code', a.code, 'name', a.name, 'type', a.type,
           'amount', case when a.type = 'asset' then s.b else -s.b end) order by a.code), '[]'::jsonb) into v
    from public.accounts a
    join lateral (select coalesce(sum(l.debit - l.credit), 0) b from public.journal_lines l join public.journal_entries j on j.id = l.entry_id
                   where l.account_id = a.id and j.entry_date <= p_as_of and (p_branch is null or l.branch_id = p_branch)) s on true
   where a.org_id = v_org and a.type in ('asset', 'liability', 'equity') and s.b <> 0;
  select coalesce(sum(l.credit - l.debit), 0) into earn from public.journal_lines l join public.journal_entries j on j.id = l.entry_id
    join public.accounts a on a.id = l.account_id
   where j.org_id = v_org and a.type in ('income', 'expense') and j.entry_date <= p_as_of and (p_branch is null or l.branch_id = p_branch);
  select coalesce(sum((x->>'amount')::numeric) filter (where x->>'type' = 'asset'), 0),
         coalesce(sum((x->>'amount')::numeric) filter (where x->>'type' = 'liability'), 0),
         coalesce(sum((x->>'amount')::numeric) filter (where x->>'type' = 'equity'), 0)
    into ast, liab, eq from jsonb_array_elements(v) x;
  return jsonb_build_object('rows', v, 'profit_to_date', earn, 'assets', ast, 'liabilities', liab, 'equity', eq + earn,
                            'difference', ast - liab - eq - earn);
end $$;

-- Cash flow (direct): money in and out of cash, UPI / card collections and bank, by what caused it.
-- Moves between those accounts (e.g. depositing cash) cancel out.
create or replace function public.cash_flow(p_from date, p_to date, p_branch uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v jsonb; v_open numeric; v_close numeric;
begin
  perform private.require_role('owner', 'accountant');
  select coalesce(sum(l.debit - l.credit), 0) into v_open from public.journal_lines l join public.journal_entries j on j.id = l.entry_id
    join public.accounts a on a.id = l.account_id
   where j.org_id = v_org and a.grp = 'cash' and j.entry_date < p_from and (p_branch is null or l.branch_id = p_branch);
  select coalesce(jsonb_agg(jsonb_build_object('category', c, 'amount', amt) order by amt desc), '[]'::jsonb) into v from (
    select case j.source_type
             when 'day_end' then 'Collected from customers'
             when 'supplier_payment' then 'Paid to suppliers'
             when 'payroll_paid' then 'Salaries paid'
             when 'salary_advance' then 'Salary advances'
             when 'ad_spend' then 'Ad spend'
             else coalesce((select string_agg(distinct a2.name, ', ') from public.journal_lines l2 join public.accounts a2 on a2.id = l2.account_id
                             where l2.entry_id = j.id and coalesce(a2.grp, '') <> 'cash'), 'Moved between cash and bank') end c,
           sum(l.debit - l.credit) amt
      from public.journal_lines l join public.journal_entries j on j.id = l.entry_id join public.accounts a on a.id = l.account_id
     where j.org_id = v_org and a.grp = 'cash' and j.entry_date between p_from and p_to and (p_branch is null or l.branch_id = p_branch)
     group by 1 having sum(l.debit - l.credit) <> 0) q;
  v_close := v_open + coalesce((select sum((x->>'amount')::numeric) from jsonb_array_elements(v) x), 0);
  return jsonb_build_object('opening', v_open, 'rows', v, 'closing', v_close,
    'money_in', (select coalesce(sum((x->>'amount')::numeric) filter (where (x->>'amount')::numeric > 0), 0) from jsonb_array_elements(v) x),
    'money_out', (select coalesce(-sum((x->>'amount')::numeric) filter (where (x->>'amount')::numeric < 0), 0) from jsonb_array_elements(v) x));
end $$;

create or replace function public.ledger_status() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := private.current_org_id();
begin
  perform private.require_role('owner', 'accountant');
  return jsonb_build_object(
    'unposted_day_ends', (select count(*) from public.daily_closings c where c.org_id = v_org and c.status = 'approved'
                           and not exists (select 1 from public.journal_entries j where j.org_id = v_org and j.source_type = 'day_end' and j.source_id = c.id)),
    'unposted_receipts', (select count(*) from public.goods_receipts g where g.org_id = v_org
                           and not exists (select 1 from public.journal_entries j where j.org_id = v_org and j.source_type = 'goods_receipt' and j.source_id = g.id)),
    'days_awaiting_approval', (select count(*) from public.daily_closings where org_id = v_org and status = 'submitted'),
    'entries', (select count(*) from public.journal_entries where org_id = v_org),
    'last_posted_at', (select max(created_at) from public.journal_entries where org_id = v_org and source_type not in ('manual', 'reversal')),
    'books_locked_until', (select books_locked_until from public.finance_settings where org_id = v_org),
    'unbalanced_entries', (select count(*) from (select l.entry_id from public.journal_lines l where l.org_id = v_org
                            group by l.entry_id having sum(l.debit) <> sum(l.credit)) z));
end $$;

-- ---------- Automation: nightly posting ----------
create or replace function public.automation_run(p_token text, p_job text, p_args jsonb default '{}'::jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare tk public.agent_tokens; v jsonb;
begin
  select * into tk from public.agent_tokens where token_hash = private.token_hash(p_token) and active and scope = 'automation';
  if not found then perform pg_sleep(0.3); return jsonb_build_object('ok', false, 'error', 'Not authorised'); end if;
  update public.agent_tokens set last_used_at = now() where id = tk.id;
  begin
    if p_job = 'queue_messages' then v := private.wa_queue_core(tk.org_id, true);
    elsif p_job = 'import_spend' then v := private.spend_rows(tk.org_id, coalesce(p_args->'rows', '[]'::jsonb), 'import');
    elsif p_job = 'bank_emails' then v := private.evidence_rows(tk.org_id, coalesce(p_args->'rows', '[]'::jsonb), 'gmail');
    elsif p_job = 'match_payments' then v := private.rematch_core(tk.org_id);
    elsif p_job = 'post_ledgers' then v := private.post_pending_core(tk.org_id);
    else raise exception 'Unknown job';
    end if;
  exception when others then
    return jsonb_build_object('ok', false, 'error', sqlerrm);
  end;
  perform private.audit(tk.org_id, 'automation.' || p_job, 'agent_token', tk.id, coalesce(v, '{}'::jsonb) - 'errors' - 'skipped');
  return jsonb_build_object('ok', true) || v;
end $$;

-- ---------- Access ----------
alter table public.accounts enable row level security;
alter table public.journal_entries enable row level security;
alter table public.journal_lines enable row level security;
create policy accounts_read on public.accounts for select to authenticated
  using (org_id = (select private.current_org_id()) and (select private.current_app_role()) in ('owner', 'accountant'));
create policy journal_entries_read on public.journal_entries for select to authenticated
  using (org_id = (select private.current_org_id()) and (select private.current_app_role()) in ('owner', 'accountant'));
create policy journal_lines_read on public.journal_lines for select to authenticated
  using (org_id = (select private.current_org_id()) and (select private.current_app_role()) in ('owner', 'accountant'));
revoke all on public.accounts, public.journal_entries, public.journal_lines from anon, authenticated;
grant select on public.accounts, public.journal_entries, public.journal_lines to authenticated;

revoke all on function private.seed_accounts(uuid), private.acct(uuid, text), private.gst_div(uuid),
  private.post_entry(uuid, date, uuid, text, uuid, text, text, jsonb), private.post_day_end(uuid), private.post_pending_core(uuid)
  from public, anon, authenticated;
revoke all on function public.post_ledgers(), public.post_manual_journal(date, text, jsonb, uuid),
  public.record_expense(date, uuid, numeric, text, text, uuid), public.reverse_journal(uuid, text), public.lock_books(date),
  public.add_account(text, text, text, text), public.trial_balance(date, date, uuid), public.account_ledger(uuid, date, date, uuid),
  public.profit_and_loss(date, date, uuid), public.balance_sheet(date, uuid), public.cash_flow(date, date, uuid), public.ledger_status()
  from public, anon;
grant execute on function public.post_ledgers(), public.post_manual_journal(date, text, jsonb, uuid),
  public.record_expense(date, uuid, numeric, text, text, uuid), public.reverse_journal(uuid, text), public.lock_books(date),
  public.add_account(text, text, text, text), public.trial_balance(date, date, uuid), public.account_ledger(uuid, date, date, uuid),
  public.profit_and_loss(date, date, uuid), public.balance_sheet(date, uuid), public.cash_flow(date, date, uuid), public.ledger_status()
  to authenticated;
revoke all on function public.automation_run(text, text, jsonb) from public;
grant execute on function public.automation_run(text, text, jsonb) to anon, authenticated;
