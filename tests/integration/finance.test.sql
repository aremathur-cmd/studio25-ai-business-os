-- =====================================================================
-- Finance tests: payment matching (bank emails, statement lines, verify) and accounting ledgers
-- (automatic postings, balance, reports, manual entries, reversals, book lock).
-- Run against a LOCAL or throwaway copy with migrations 1–28 — never production.
-- =====================================================================
begin;

create temp table results (name text, ok boolean, detail text) on commit drop;
grant all on results to authenticated, anon;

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

insert into auth.users (id, email) values ('a0000000-0000-0000-0000-000000000006', 't-desk@test') on conflict do nothing;
insert into public.profiles (id, org_id, role, full_name)
values ('a0000000-0000-0000-0000-000000000006', '00000000-0000-0000-0000-000000000025', 'receptionist', 'T Desk') on conflict do nothing;
insert into public.user_branch_access (user_id, branch_id) select 'a0000000-0000-0000-0000-000000000006', id from public.branches where code = 'S25-002';

do $$
declare
  O   uuid := 'a0000000-0000-0000-0000-000000000001';
  M   uuid := 'a0000000-0000-0000-0000-000000000002';
  A   uuid := 'a0000000-0000-0000-0000-000000000003';
  ACC uuid := 'a0000000-0000-0000-0000-000000000005';
  b2 uuid := (select id from public.branches where code = 'S25-002');
  p1 public.payments; p2 public.payments; pv public.payments;
  v jsonb; tok text; e1 uuid; d public.daily_closings; je uuid; lock date; rent uuid; sales numeric; inv numeric;
begin
  select * into p1 from payments where method = 'upi' and status = 'pending' order by business_date, id limit 1;
  select * into p2 from payments where method = 'upi' and status = 'pending' and id <> p1.id order by business_date, id limit 1;
  select * into pv from payments where method = 'card' and status = 'verified' order by business_date desc limit 1;

  -- ---------- Settings and access ----------
  perform pg_temp.check('manager cannot see matching', M, $q$select public.payment_matching_summary()$q$, 'permission');
  perform pg_temp.check('accountant cannot change trusted senders', ACC, $q$select public.save_finance_settings(array['@hdfcbank.net'], 3)$q$, 'permission');
  perform pg_temp.check('bad sender refused', O, $q$select public.save_finance_settings(array['hdfc bank'], 3)$q$, 'email address');
  perform pg_temp.check('owner sets trusted senders', O, $q$select public.save_finance_settings(array['@HDFCBANK.net', 'alerts@razorpay.com'], 3)$q$);
  perform pg_temp.check_value('senders stored lower-case', null, $q$select string_agg(x, ',' order by x) from finance_settings, unnest(trusted_senders) x$q$, '@hdfcbank.net,alerts@razorpay.com');

  perform set_config('request.jwt.claim.sub', O::text, true);
  execute 'set local role authenticated';
  tok := public.create_agent_token('Test automation', 'automation')->>'token';
  execute 'reset role';

  -- ---------- Bank emails via automation ----------
  v := public.automation_run('auto_wrong', 'bank_emails', '{}');
  insert into results values ('wrong token refused', v->>'error' = 'Not authorised', v::text);
  v := public.automation_run(tok, 'bank_emails', jsonb_build_object('rows', jsonb_build_array(
    jsonb_build_object('external_id', 'm1', 'sender', 'Alerts <alerts@hdfcbank.net>', 'txn_date', p1.business_date, 'amount', p1.amount, 'reference', p1.reference, 'channel', 'upi'),
    jsonb_build_object('external_id', 'm2', 'sender', 'fraud@hdfcbank-alerts.com', 'txn_date', p2.business_date, 'amount', p2.amount, 'reference', p2.reference),
    jsonb_build_object('external_id', 'm3', 'sender', 'alerts@hdfcbank.net', 'txn_date', p2.business_date, 'amount', p2.amount + 1, 'reference', p2.reference),
    jsonb_build_object('external_id', 'm4', 'sender', 'alerts@hdfcbank.net', 'txn_date', current_date, 'amount', 777, 'reference', '999888777666'),
    jsonb_build_object('external_id', 'm5', 'sender', 'alerts@hdfcbank.net', 'txn_date', '07/12/2026', 'amount', 10),
    jsonb_build_object('external_id', 'm1', 'sender', 'alerts@hdfcbank.net', 'txn_date', p1.business_date, 'amount', p1.amount, 'reference', p1.reference),
    jsonb_build_object('external_id', 'm6', 'sender', 'alerts@razorpay.com', 'txn_date', p1.business_date, 'amount', p1.amount, 'reference', p1.reference))));
  insert into results values ('email batch counts', v->>'ok' = 'true' and (v->>'added')::int = 5 and (v->>'matched')::int = 1 and (v->>'invalid')::int = 1
    and (v->>'already_had')::int = 1 and (v->>'exceptions')::int = 3 and (v->>'unmatched')::int = 1, v::text);
  perform pg_temp.check_value('trusted exact match', null, $q$select status from payment_evidence where external_id = 'm1'$q$, 'matched');
  perform pg_temp.check_value('untrusted sender is an exception', null, $q$select reason from payment_evidence where external_id = 'm2'$q$, 'Sender is not on the trusted list');
  perform pg_temp.check_value('amount mismatch is an exception', null, $q$select left(reason, 15) from payment_evidence where external_id = 'm3'$q$, 'Amount differs:');
  perform pg_temp.check_value('second email for same payment is duplicate', null, $q$select status from payment_evidence where external_id = 'm6'$q$, 'duplicate');
  perform pg_temp.check_value('unknown reference waits', null, $q$select status || ':' || reason from payment_evidence where external_id = 'm4'$q$, 'unmatched:No payment with this reference yet');
  perform pg_temp.check_value('matched payment flagged but still pending', null,
    format($q$select status || ':' || match_status from payments where id = %L$q$, p1.id), 'pending:email_matched');

  -- ---------- Bank statement (accountant) ----------
  perform pg_temp.check('manager cannot import statement', M, $q$select public.import_bank_statement('[]')$q$, 'permission');
  perform pg_temp.check('accountant imports statement', ACC, format($q$select public.import_bank_statement(%L)$q$,
    jsonb_build_array(jsonb_build_object('external_id', 's1', 'txn_date', pv.business_date + 1, 'amount', pv.amount, 'reference', pv.reference, 'channel', 'card'),
                      jsonb_build_object('external_id', 's2', 'txn_date', p1.business_date, 'amount', p1.amount, 'reference', lower(p1.reference)))));
  perform pg_temp.check_value('statement reconciles verified payment', null, format($q$select match_status from payments where id = %L$q$, pv.id), 'bank_reconciled');
  perform pg_temp.check_value('statement upgrades email match', null, format($q$select match_status from payments where id = %L$q$, p1.id), 'bank_reconciled');

  -- ---------- Resolving ----------
  select id into e1 from payment_evidence where external_id = 'm4';
  perform pg_temp.check('link by hand needs a reason', ACC, format($q$select public.resolve_evidence(%L, 'link', '', %L)$q$, e1, p2.id), 'reason');
  perform pg_temp.check('link by hand', ACC, format($q$select public.resolve_evidence(%L, 'link', 'Customer paid from spouse phone', %L)$q$, e1, p2.id));
  perform pg_temp.check_value('hand link marks payment', null, format($q$select match_status from payments where id = %L$q$, p2.id), 'email_matched');
  perform pg_temp.check('unlink', ACC, format($q$select public.resolve_evidence(%L, 'unlink', 'Wrong payment')$q$, e1));
  perform pg_temp.check_value('unlink clears payment', null, format($q$select match_status from payments where id = %L$q$, p2.id), 'unmatched');
  perform pg_temp.check('ignore', ACC, format($q$select public.resolve_evidence(%L, 'ignore', 'Refund from supplier')$q$, e1));
  perform pg_temp.check_value('ignored', null, format($q$select status from payment_evidence where id = %L$q$, e1), 'ignored');

  -- ---------- Verify ----------
  perform pg_temp.check('manager cannot bulk verify', M, $q$select public.verify_matched_payments()$q$, 'permission');
  perform pg_temp.check_value('bulk verify only matched', ACC, $q$select public.verify_matched_payments()->>'verified'$q$, '1');
  perform pg_temp.check_value('matched payment verified', null, format($q$select status::text from payments where id = %L$q$, p1.id), 'verified');
  perform pg_temp.check_value('unmatched payment untouched', null, format($q$select status::text from payments where id = %L$q$, p2.id), 'pending');
  perform pg_temp.check('stylist sees no messages', A, $q$do $x$ begin if (select count(*) from payment_evidence) > 0 then raise exception 'leak'; end if; end $x$ $q$);
  perform pg_temp.check('nobody writes evidence directly', ACC, $q$update payment_evidence set status = 'matched'$q$, 'permission denied');

  -- ---------- Ledgers ----------
  perform pg_temp.check('manager cannot post ledgers', M, $q$select public.post_ledgers()$q$, 'permission');
  perform pg_temp.check_value('accountant posts day-ends', ACC, $q$select ((public.post_ledgers()->>'day_ends')::int > 0)::text$q$, 'true');
  perform pg_temp.check_value('posting again adds nothing', ACC,
    $q$select (select sum(value::int) from jsonb_each_text(public.post_ledgers()))::text$q$, '0');
  perform pg_temp.check_value('every entry balances', null,
    $q$select count(*)::text from (select entry_id from journal_lines group by 1 having sum(debit) <> sum(credit)) z$q$, '0');
  perform pg_temp.check_value('trial balance balances', O,
    $q$select (v->>'total_debit' = v->>'total_credit' and v->>'closing_debit' = v->>'closing_credit')::text from public.trial_balance('2020-01-01', current_date) v$q$, 'true');
  perform pg_temp.check_value('balance sheet balances', O, $q$select (public.balance_sheet(current_date)->>'difference')::numeric::text$q$, '0.00');
  perform pg_temp.check_value('books stock equals stock records', null,
    $q$select ((select sum(l.debit - l.credit) from journal_lines l join accounts a on a.id = l.account_id where a.code = '1200')
      = (select sum(m.value) from stock_movements m where m.movement_type in ('opening', 'receipt')
          or exists (select 1 from daily_closings c where c.branch_id = m.branch_id and c.business_date = m.business_date and c.status = 'approved')))::text$q$, 'true');

  select * into d from daily_closings where status = 'approved' and branch_id = b2 order by business_date desc limit 1;
  select coalesce(sum(total), 0) into inv from invoices where branch_id = d.branch_id and business_date = d.business_date and status <> 'void';
  select coalesce(sum(l.credit), 0) into sales from journal_lines l join journal_entries j on j.id = l.entry_id join accounts a on a.id = l.account_id
   where j.source_type = 'day_end' and j.source_id = d.id and a.code in ('4000') ;
  insert into results values ('day-end sales exclude 18% GST', sales = round(inv / 1.18, 2), sales || ' vs ' || inv);
  perform pg_temp.check_value('profit matches books', O,
    $q$select ((public.profit_and_loss('2020-01-01', current_date)->>'net_profit')::numeric = (public.balance_sheet(current_date)->>'profit_to_date')::numeric)::text$q$, 'true');
  perform pg_temp.check_value('cash flow closes on cash accounts', O,
    $q$select ((public.cash_flow('2020-01-01', current_date)->>'closing')::numeric = (select sum(l.debit - l.credit) from journal_lines l join accounts a on a.id = l.account_id where a.grp = 'cash'))::text$q$, 'true');
  perform pg_temp.check('manager cannot read the books', M, $q$select public.trial_balance(current_date - 30, current_date)$q$, 'permission');
  perform pg_temp.check('nobody writes journal lines directly', O, $q$delete from journal_lines$q$, 'permission denied');

  -- Manual entries
  select id into rent from accounts where code = '6100';
  perform pg_temp.check('expense must be an expense account', ACC,
    format($q$select public.record_expense(current_date, %L, 100, 'bank', 'x')$q$, (select id from accounts where code = '4000')), 'expense account');
  perform pg_temp.check('rent recorded', ACC, format($q$select public.record_expense(current_date - 1, %L, 50000, 'bank', 'December', %L)$q$, rent, b2));
  perform pg_temp.check_value('rent in operating costs for branch', O,
    format($q$select (x->>'amount')::numeric::text from jsonb_array_elements(public.profit_and_loss(current_date - 1, current_date, %L)->'rows') x where x->>'code' = '6100'$q$, b2), '50000.00');
  perform pg_temp.check('unbalanced manual refused', ACC,
    $q$select public.post_manual_journal(current_date, 'Bad', '[{"code":"1030","dr":100},{"code":"1000","cr":90}]')$q$, 'does not balance');
  perform pg_temp.check('future date refused', ACC,
    $q$select public.post_manual_journal(current_date + 1, 'Deposit', '[{"code":"1030","dr":100},{"code":"1000","cr":100}]')$q$, 'up to today');
  select id into je from journal_entries where source_type = 'manual' order by created_at desc limit 1;
  perform pg_temp.check('automatic entries cannot be reversed', ACC,
    format($q$select public.reverse_journal(%L, 'x')$q$, (select id from journal_entries where source_type = 'day_end' limit 1)), 'Only manual');
  perform pg_temp.check('manual entry reversed', ACC, format($q$select public.reverse_journal(%L, 'Wrong branch')$q$, je));
  perform pg_temp.check('reversed only once', ACC, format($q$select public.reverse_journal(%L, 'again')$q$, je), 'Already reversed');
  perform pg_temp.check_value('reversal nets to zero', null,
    $q$select sum(l.debit - l.credit)::text from journal_lines l join accounts a on a.id = l.account_id where a.code = '6100'$q$, '0.00');

  -- Book lock
  perform pg_temp.check('accountant cannot lock books', ACC, $q$select public.lock_books(current_date - 1)$q$, 'permission');
  perform pg_temp.check('cannot lock today or later', O, $q$select public.lock_books(current_date)$q$, 'past dates');
  lock := d.business_date + 1;
  perform pg_temp.check('owner locks books', O, format($q$select public.lock_books(%L)$q$, lock));
  perform pg_temp.check('manual entry in locked period refused', ACC,
    format($q$select public.post_manual_journal(%L, 'Deposit', '[{"code":"1030","dr":100},{"code":"1000","cr":100}]')$q$, lock), 'locked');
  -- a late day-end lands on the first open day
  delete from journal_lines where entry_id = (select id from journal_entries where source_type = 'day_end' and source_id = d.id);
  delete from journal_entries where source_type = 'day_end' and source_id = d.id;
  v := public.automation_run(tok, 'post_ledgers', '{}');
  insert into results values ('automation posts ledgers', v->>'ok' = 'true' and (v->>'day_ends')::int = 1, v::text);
  perform pg_temp.check_value('late day-end moved past the lock', null,
    format($q$select (entry_date = %L::date + 1 and narration like '%%(late:%%')::text from journal_entries where source_type = 'day_end' and source_id = %L$q$, lock, d.id), 'true');
end $$;

select case when ok then 'PASS' else 'FAIL' end as result, name, detail from results order by ok, name;
select count(*) filter (where ok) as passed, count(*) filter (where not ok) as failed from results;
rollback;
