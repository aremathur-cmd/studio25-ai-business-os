-- =====================================================================
-- Payment matching (Milestone 5, part 1)
-- Bank / payment-gateway alert emails (read by n8n from a dedicated Gmail inbox) and bank statement
-- lines become "evidence". Evidence is matched to recorded UPI / card payments on the exact UTR / RRN,
-- exact amount and a date window. Gmail is supporting evidence, not proof of settlement:
--   pending → email matched → (owner/accountant verifies) → bank reconciled (statement line), or exception.
-- Nothing here marks a payment verified on its own; verify_matched_payments is a deliberate click.
-- =====================================================================

create table public.finance_settings (
  org_id             uuid primary key references public.organisations(id),
  trusted_senders    text[] not null default '{}',     -- full addresses or @domain; others become exceptions
  match_window_days  int not null default 3 check (match_window_days between 0 and 10),
  books_locked_until date,                              -- used by the ledgers (migration 28)
  updated_by         uuid references public.profiles(id),
  updated_at         timestamptz not null default now()
);
insert into public.finance_settings (org_id) select id from public.organisations on conflict do nothing;

alter table public.payments
  add column if not exists match_status text not null default 'unmatched'
    check (match_status in ('unmatched', 'email_matched', 'bank_reconciled')),
  add column if not exists matched_at timestamptz;

create table public.payment_evidence (
  id           uuid primary key default gen_random_uuid(),
  org_id       uuid not null references public.organisations(id),
  source       text not null check (source in ('gmail', 'bank_csv')),
  external_id  text not null,                 -- Gmail message id, or a hash of the statement line
  sender       text,
  subject      text,
  received_at  timestamptz,
  txn_date     date not null,
  amount       numeric(12,2) not null check (amount > 0),
  reference    text,
  channel      text not null default 'unknown' check (channel in ('upi', 'card', 'bank', 'unknown')),
  payer        text,
  excerpt      text check (length(excerpt) <= 300),
  status       text not null default 'unmatched' check (status in ('unmatched', 'matched', 'exception', 'duplicate', 'ignored')),
  reason       text,
  payment_id   uuid references public.payments(id),
  matched_by   uuid references public.profiles(id),
  matched_at   timestamptz,
  created_at   timestamptz not null default now(),
  unique (org_id, source, external_id)
);
create index payment_evidence_ref_idx on public.payment_evidence (org_id, upper(reference));
create index payment_evidence_open_idx on public.payment_evidence (org_id) where status in ('unmatched', 'exception');
-- One message of each kind per payment
create unique index payment_evidence_one_per_source on public.payment_evidence (payment_id, source) where status = 'matched';
create index payments_digital_ref_idx on public.payments (org_id, upper(reference)) where method in ('upi', 'card');

-- ---------------------------------------------------------------------
-- Matching
-- ---------------------------------------------------------------------
create or replace function private.sender_trusted(p_org uuid, p_sender text) returns boolean
language sql stable security definer set search_path = public as $$
  -- Accepts "Name <alerts@bank.com>" or a bare address
  with s as (select lower(trim(coalesce(substring(p_sender from '<([^<>]+)>'), p_sender, ''))) a)
  select (select a from s) ~ '^[^@\s]+@[^@\s]+$' and exists (
    select 1 from public.finance_settings f, unnest(f.trusted_senders) t, s
     where f.org_id = p_org and (
       (left(t, 1) = '@' and right(s.a, length(t)) = lower(t)) or s.a = lower(t)))
$$;

create or replace function private.evidence_set(p_id uuid, p_status text, p_reason text, p_payment uuid default null)
returns text language plpgsql security definer set search_path = public as $$
begin
  update public.payment_evidence set status = p_status, reason = p_reason, payment_id = p_payment,
         matched_at = case when p_status = 'matched' then now() end
   where id = p_id;
  return p_status;
end $$;

-- Tries one piece of evidence. Returns its new status.
create or replace function private.match_evidence(p_id uuid) returns text
language plpgsql security definer set search_path = public as $$
declare
  ev  public.payment_evidence;
  p   public.payments;
  w   int;
  n   int;
begin
  select * into ev from public.payment_evidence where id = p_id for update;
  if not found or ev.status not in ('unmatched') then return ev.status; end if;
  if ev.reference is null then return private.evidence_set(p_id, 'unmatched', 'No UTR / RRN in the message'); end if;
  select coalesce(match_window_days, 3) into w from public.finance_settings where org_id = ev.org_id;
  w := coalesce(w, 3);

  select count(*) into n from public.payments
   where org_id = ev.org_id and method in ('upi', 'card') and upper(trim(reference)) = upper(trim(ev.reference));
  if n = 0 then return private.evidence_set(p_id, 'unmatched', 'No payment with this reference yet'); end if;
  select * into p from public.payments
   where org_id = ev.org_id and method in ('upi', 'card') and upper(trim(reference)) = upper(trim(ev.reference))
   for update;

  if exists (select 1 from public.payment_evidence x where x.payment_id = p.id and x.source = ev.source and x.status = 'matched') then
    return private.evidence_set(p_id, 'duplicate', 'This payment already has a matched ' || case ev.source when 'gmail' then 'email' else 'statement line' end, p.id);
  end if;
  if p.amount <> ev.amount then
    return private.evidence_set(p_id, 'exception', 'Amount differs: payment ₹' || p.amount || ', message ₹' || ev.amount, p.id);
  end if;
  if abs(p.business_date - ev.txn_date) > w then
    return private.evidence_set(p_id, 'exception', 'Dates are ' || abs(p.business_date - ev.txn_date) || ' days apart', p.id);
  end if;
  if p.status = 'exception' then
    return private.evidence_set(p_id, 'exception', 'The payment was marked as an exception', p.id);
  end if;

  perform private.evidence_set(p_id, 'matched', null, p.id);
  update public.payments
     set match_status = case when ev.source = 'bank_csv' then 'bank_reconciled'
                             when match_status = 'unmatched' then 'email_matched' else match_status end,
         matched_at = now()
   where id = p.id;
  return 'matched';
end $$;

-- Adds evidence rows (already parsed) and matches them. Rows:
-- {external_id, txn_date 'YYYY-MM-DD', amount, reference, channel, payer, sender, subject, received_at, excerpt}
create or replace function private.evidence_rows(p_org uuid, p_rows jsonb, p_source text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  r jsonb; v_id uuid; v_status text; v_date date; v_amt numeric; v_ref text;
  added int := 0; dup int := 0; bad int := 0; c_m int := 0; c_e int := 0; c_u int := 0;
  errs jsonb := '[]'::jsonb; i int := 0;
begin
  if jsonb_typeof(p_rows) <> 'array' then raise exception 'Rows must be a list'; end if;
  if jsonb_array_length(p_rows) > 2000 then raise exception 'At most 2,000 rows at a time'; end if;
  for r in select * from jsonb_array_elements(p_rows) loop
    i := i + 1;
    begin
      if coalesce(r->>'txn_date', '') !~ '^\d{4}-\d{2}-\d{2}$' then raise exception 'date must be YYYY-MM-DD'; end if;
      v_date := (r->>'txn_date')::date;
      if v_date > private.ist_date(now()) + 1 or v_date < date '2020-01-01' then raise exception 'date out of range'; end if;
      v_amt := round((r->>'amount')::numeric, 2);
      if v_amt is null or v_amt <= 0 then raise exception 'amount must be above zero'; end if;
      if coalesce(r->>'external_id', '') = '' then raise exception 'missing id'; end if;
      v_ref := nullif(upper(regexp_replace(coalesce(r->>'reference', ''), '[^A-Za-z0-9]', '', 'g')), '');
      if v_ref is not null and length(v_ref) not between 6 and 30 then v_ref := null; end if;
    exception when others then
      bad := bad + 1;
      if jsonb_array_length(errs) < 20 then errs := errs || jsonb_build_object('row', i, 'error', sqlerrm); end if;
      continue;
    end;
    insert into public.payment_evidence (org_id, source, external_id, sender, subject, received_at, txn_date, amount, reference,
                                         channel, payer, excerpt)
    values (p_org, p_source, left(r->>'external_id', 200), left(nullif(r->>'sender', ''), 200), left(nullif(r->>'subject', ''), 200),
            nullif(r->>'received_at', '')::timestamptz, v_date, v_amt, v_ref,
            case when r->>'channel' in ('upi', 'card', 'bank') then r->>'channel' else 'unknown' end,
            left(nullif(r->>'payer', ''), 120), left(nullif(r->>'excerpt', ''), 300))
    on conflict (org_id, source, external_id) do nothing
    returning id into v_id;
    if v_id is null then dup := dup + 1; continue; end if;
    added := added + 1;
    if p_source = 'gmail' and not private.sender_trusted(p_org, r->>'sender') then
      v_status := private.evidence_set(v_id, 'exception', 'Sender is not on the trusted list');
    else
      v_status := private.match_evidence(v_id);
    end if;
    if v_status = 'matched' then c_m := c_m + 1; elsif v_status in ('exception', 'duplicate') then c_e := c_e + 1; else c_u := c_u + 1; end if;
    v_id := null;
  end loop;
  return jsonb_build_object('added', added, 'already_had', dup, 'invalid', bad, 'matched', c_m, 'exceptions', c_e,
                            'unmatched', c_u, 'errors', errs);
end $$;

create or replace function private.rematch_core(p_org uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r record; m int := 0; t int := 0;
begin
  for r in select id from public.payment_evidence where org_id = p_org and status = 'unmatched' and reference is not null
            and created_at > now() - interval '60 days' order by created_at loop
    t := t + 1;
    if private.match_evidence(r.id) = 'matched' then m := m + 1; end if;
  end loop;
  return jsonb_build_object('tried', t, 'matched', m);
end $$;

-- ---------------------------------------------------------------------
-- Staff functions (owner and accountant)
-- ---------------------------------------------------------------------
create or replace function public.import_bank_statement(p_rows jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v jsonb;
begin
  perform private.require_role('owner', 'accountant');
  v := private.evidence_rows(v_org, p_rows, 'bank_csv');
  perform private.audit(v_org, 'finance.bank_statement_import', 'organisation', v_org, v - 'errors');
  return v;
end $$;

create or replace function public.run_payment_matching() returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform private.require_role('owner', 'accountant');
  return private.rematch_core(private.current_org_id());
end $$;

-- Verifies pending UPI / card payments that a trusted bank message has matched. Branch day locks do not apply:
-- verifying never changes a locked day's figures (the payment was already counted as pending).
create or replace function public.verify_matched_payments(p_branch uuid default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); r record; n int := 0;
begin
  perform private.require_role('owner', 'accountant');
  for r in select id, invoice_id, amount, reference from public.payments
            where org_id = v_org and status = 'pending' and match_status in ('email_matched', 'bank_reconciled')
              and (p_branch is null or branch_id = p_branch)
            for update loop
    update public.payments set status = 'verified', verified_by = auth.uid(), verified_at = now(),
           verification_note = 'Matched to bank message' where id = r.id;
    perform private.refresh_invoice_paid(r.invoice_id);
    perform private.audit(v_org, 'payment.verified', 'payments', r.id,
            jsonb_build_object('amount', r.amount, 'reference', r.reference, 'note', 'Matched to bank message'));
    n := n + 1;
  end loop;
  return jsonb_build_object('verified', n);
end $$;

-- Ignore a message (not a customer payment), send it back for matching, or link it by hand with a reason.
create or replace function public.resolve_evidence(p_id uuid, p_action text, p_note text default null, p_payment uuid default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); ev public.payment_evidence; p public.payments; v text;
begin
  perform private.require_role('owner', 'accountant');
  select * into ev from public.payment_evidence where id = p_id and org_id = v_org for update;
  if not found then raise exception 'Message not found'; end if;
  if p_action = 'ignore' then
    if ev.status = 'matched' then raise exception 'Unlink it first'; end if;
    v := private.evidence_set(p_id, 'ignored', coalesce(nullif(trim(p_note), ''), 'Not a customer payment'));
  elsif p_action = 'retry' then
    if ev.status = 'matched' then raise exception 'Already matched'; end if;
    update public.payment_evidence set status = 'unmatched', reason = null, payment_id = null where id = p_id;
    v := private.match_evidence(p_id);
  elsif p_action = 'link' then
    if nullif(trim(p_note), '') is null then raise exception 'Add a short reason for linking by hand'; end if;
    if ev.status = 'matched' then raise exception 'Already matched'; end if;
    select * into p from public.payments where id = p_payment and org_id = v_org and method in ('upi', 'card') for update;
    if not found then raise exception 'Payment not found'; end if;
    if exists (select 1 from public.payment_evidence x where x.payment_id = p.id and x.source = ev.source and x.status = 'matched') then
      raise exception 'That payment already has a matched message of this kind';
    end if;
    update public.payment_evidence set status = 'matched', reason = 'Linked by hand: ' || trim(p_note), payment_id = p.id,
           matched_by = auth.uid(), matched_at = now() where id = p_id;
    update public.payments set match_status = case when ev.source = 'bank_csv' then 'bank_reconciled'
                                                   when match_status = 'unmatched' then 'email_matched' else match_status end,
           matched_at = now() where id = p.id;
    v := 'matched';
  elsif p_action = 'unlink' then
    if ev.status <> 'matched' then raise exception 'Not matched'; end if;
    update public.payment_evidence set status = 'exception', reason = 'Unlinked: ' || coalesce(nullif(trim(p_note), ''), 'by staff'),
           payment_id = null, matched_by = null, matched_at = null where id = p_id;
    update public.payments pm set match_status = case
             when exists (select 1 from public.payment_evidence x where x.payment_id = pm.id and x.status = 'matched' and x.source = 'bank_csv') then 'bank_reconciled'
             when exists (select 1 from public.payment_evidence x where x.payment_id = pm.id and x.status = 'matched') then 'email_matched'
             else 'unmatched' end
     where pm.id = ev.payment_id;
    v := 'exception';
  else
    raise exception 'Unknown action';
  end if;
  perform private.audit(v_org, 'finance.evidence_' || p_action, 'payment_evidence', p_id,
          jsonb_build_object('note', p_note, 'payment', coalesce(p_payment, ev.payment_id)));
  return jsonb_build_object('id', p_id, 'status', v);
end $$;

create or replace function public.save_finance_settings(p_trusted text[], p_window int) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v_list text[];
begin
  perform private.require_role('owner');
  select coalesce(array_agg(distinct lower(trim(t))), '{}') into v_list
    from unnest(coalesce(p_trusted, '{}')) t where trim(t) <> '';
  if exists (select 1 from unnest(v_list) t where t !~ '^([a-z0-9._%+-]+)?@[a-z0-9.-]+\.[a-z]{2,}$') then
    raise exception 'Each trusted sender must be an email address or @domain';
  end if;
  if p_window not between 0 and 10 then raise exception 'Date window must be 0 to 10 days'; end if;
  insert into public.finance_settings (org_id, trusted_senders, match_window_days, updated_by, updated_at)
  values (v_org, v_list, p_window, auth.uid(), now())
  on conflict (org_id) do update set trusted_senders = excluded.trusted_senders, match_window_days = excluded.match_window_days,
     updated_by = excluded.updated_by, updated_at = now();
  perform private.audit(v_org, 'finance.settings', 'organisation', v_org, jsonb_build_object('trusted', v_list, 'window', p_window));
  return jsonb_build_object('trusted_senders', to_jsonb(v_list), 'match_window_days', p_window);
end $$;

create or replace function public.payment_matching_summary() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := private.current_org_id();
begin
  perform private.require_role('owner', 'accountant');
  return jsonb_build_object(
    'pending_total', (select count(*) from public.payments where org_id = v_org and status = 'pending' and method in ('upi', 'card')),
    'pending_matched', (select count(*) from public.payments where org_id = v_org and status = 'pending' and match_status <> 'unmatched'),
    'pending_matched_amount', (select coalesce(sum(amount), 0) from public.payments where org_id = v_org and status = 'pending' and match_status <> 'unmatched'),
    'digital_30', (select count(*) from public.payments where org_id = v_org and method in ('upi', 'card') and business_date > private.ist_date(now()) - 30),
    'email_matched_30', (select count(*) from public.payments where org_id = v_org and method in ('upi', 'card') and business_date > private.ist_date(now()) - 30 and match_status <> 'unmatched'),
    'bank_reconciled_30', (select count(*) from public.payments where org_id = v_org and method in ('upi', 'card') and business_date > private.ist_date(now()) - 30 and match_status = 'bank_reconciled'),
    'evidence', (select coalesce(jsonb_object_agg(status, n), '{}') from (select status, count(*) n from public.payment_evidence where org_id = v_org group by status) s),
    'last_email_at', (select max(created_at) from public.payment_evidence where org_id = v_org and source = 'gmail'),
    'last_statement_at', (select max(created_at) from public.payment_evidence where org_id = v_org and source = 'bank_csv'),
    'trusted_senders', (select to_jsonb(trusted_senders) from public.finance_settings where org_id = v_org),
    'match_window_days', (select match_window_days from public.finance_settings where org_id = v_org));
end $$;

-- ---------------------------------------------------------------------
-- Automation: n8n posts parsed bank emails (job bank_emails) and asks for re-matching
-- ---------------------------------------------------------------------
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
    else raise exception 'Unknown job';
    end if;
  exception when others then
    return jsonb_build_object('ok', false, 'error', sqlerrm);
  end;
  perform private.audit(tk.org_id, 'automation.' || p_job, 'agent_token', tk.id, coalesce(v, '{}'::jsonb) - 'errors' - 'skipped');
  return jsonb_build_object('ok', true) || v;
end $$;

-- ---------------------------------------------------------------------
-- Access: read-only tables, owner + accountant
-- ---------------------------------------------------------------------
alter table public.finance_settings enable row level security;
alter table public.payment_evidence enable row level security;
create policy finance_settings_read on public.finance_settings for select to authenticated
  using (org_id = (select private.current_org_id()) and (select private.current_app_role()) in ('owner', 'accountant'));
create policy payment_evidence_read on public.payment_evidence for select to authenticated
  using (org_id = (select private.current_org_id()) and (select private.current_app_role()) in ('owner', 'accountant'));
revoke all on public.finance_settings, public.payment_evidence from anon, authenticated;
grant select on public.finance_settings, public.payment_evidence to authenticated;

revoke all on function private.sender_trusted(uuid, text), private.evidence_set(uuid, text, text, uuid), private.match_evidence(uuid),
  private.evidence_rows(uuid, jsonb, text), private.rematch_core(uuid) from public, anon, authenticated;
revoke all on function public.import_bank_statement(jsonb), public.run_payment_matching(), public.verify_matched_payments(uuid),
  public.resolve_evidence(uuid, text, text, uuid), public.save_finance_settings(text[], int), public.payment_matching_summary()
  from public, anon;
grant execute on function public.import_bank_statement(jsonb), public.run_payment_matching(), public.verify_matched_payments(uuid),
  public.resolve_evidence(uuid, text, text, uuid), public.save_finance_settings(text[], int), public.payment_matching_summary()
  to authenticated;
revoke all on function public.automation_run(text, text, jsonb) from public;
grant execute on function public.automation_run(text, text, jsonb) to anon, authenticated;
