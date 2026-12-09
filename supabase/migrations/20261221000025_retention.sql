-- =====================================================================
-- Sales Phase F (second half): customer retention
--   * retention_rules: the usual gap between visits for each service category (owner sets them).
--   * retention_due(): customers now due for their next visit of a category, with consent flags.
--   * Revisit reminders by WhatsApp: only with marketing consent (WhatsApp treats rebooking reminders as marketing),
--     once per customer, category and due date; demo mode keeps them as "not sent".
--   * Thank-you + review request the day after a paid visit, added to the hourly booking-messages job,
--     at most once per customer every 30 days.
--   * retention_summary(): repeat rate, gap between visits, lapsed customers, revenue from returning customers.
--   * attribution_lifetime(): revenue from campaign customers including their repeat visits (lifetime ROAS).
-- =====================================================================

create table public.retention_rules (
  org_id       uuid not null references public.organisations(id),
  category_id  uuid not null references public.service_categories(id) on delete cascade,
  revisit_days int not null check (revisit_days between 7 and 365),
  active       boolean not null default true,
  updated_by   uuid references public.profiles(id),
  updated_at   timestamptz not null default now(),
  primary key (org_id, category_id)
);

-- Starting points; the owner adjusts them. Makeup has none (event-based, not recurring).
insert into public.retention_rules (org_id, category_id, revisit_days)
select c.org_id, c.id, d.days from public.service_categories c
join (values ('HAIR', 35), ('COLOUR', 42), ('TREAT', 90), ('SKIN', 30), ('WAX', 28), ('HAND', 30),
             ('NAILS', 21), ('LASH', 21), ('AYUR', 30)) d(code, days) on d.code = c.code
on conflict do nothing;

-- One reminder per customer, category and due date
create table public.retention_contacts (
  id           uuid primary key default gen_random_uuid(),
  org_id       uuid not null references public.organisations(id),
  customer_id  uuid not null references public.customers(id) on delete cascade,
  category_id  uuid not null references public.service_categories(id),
  due_date     date not null,
  message_id   uuid references public.wa_messages(id) on delete set null,
  sent_by      uuid references public.profiles(id),
  created_at   timestamptz not null default now(),
  unique (customer_id, category_id, due_date)
);

alter table public.wa_templates drop constraint wa_templates_purpose_check;
alter table public.wa_templates add constraint wa_templates_purpose_check
  check (purpose in ('general', 'confirmation', 'reminder', 'no_show', 'review', 'info', 'campaign', 'revisit'));
alter table public.wa_messages drop constraint wa_messages_purpose_check;
alter table public.wa_messages add constraint wa_messages_purpose_check
  check (purpose in ('chat', 'reply', 'confirmation', 'reminder', 'no_show', 'review', 'info', 'campaign', 'opt_out', 'revisit'));
alter table public.wa_messages add column if not exists invoice_id uuid references public.invoices(id) on delete set null;
create unique index if not exists wa_messages_invoice_once on public.wa_messages (invoice_id, purpose) where invoice_id is not null;

create or replace function public.save_wa_template(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v_id uuid := nullif(p->>'id', '')::uuid; w public.wa_templates;
begin
  perform private.require_role('owner', 'manager');
  if coalesce(p->>'category', '') not in ('utility', 'marketing') then raise exception 'Choose utility or marketing'; end if;
  if coalesce(p->>'purpose', 'general') not in ('general', 'confirmation', 'reminder', 'no_show', 'review', 'info', 'campaign', 'revisit') then
    raise exception 'Unknown purpose';
  end if;
  if (p->>'purpose') in ('campaign', 'revisit') and (p->>'category') <> 'marketing' then
    raise exception 'Campaign and revisit-reminder templates are marketing (WhatsApp treats rebooking reminders as marketing)';
  end if;
  if length(coalesce(trim(p->>'body'), '')) < 10 then raise exception 'Write the message (at least 10 characters)'; end if;
  if (p->>'body') ~* '(guarantee|100% result|permanent(ly)? (cure|fix))' then
    raise exception 'Avoid promising results (guaranteed, 100%%, permanent) in customer messages';
  end if;
  if v_id is null then
    insert into public.wa_templates (org_id, key, name, category, purpose, body, provider_name, updated_by)
    values (v_org, lower(trim(p->>'key')), trim(p->>'name'), p->>'category', coalesce(p->>'purpose', 'general'), trim(p->>'body'),
            nullif(trim(p->>'provider_name'), ''), auth.uid())
    returning * into w;
  else
    update public.wa_templates set name = trim(p->>'name'), category = p->>'category', purpose = coalesce(p->>'purpose', 'general'),
           body = trim(p->>'body'), provider_name = nullif(trim(p->>'provider_name'), ''), status = 'draft',
           approved_by = null, approved_at = null, updated_by = auth.uid(), updated_at = now()
     where id = v_id and org_id = v_org returning * into w;
    if not found then raise exception 'Template not found'; end if;
  end if;
  return jsonb_build_object('id', w.id, 'status', w.status);
end $$;

-- ---------------------------------------------------------------------
-- Last paid visit per customer and category
-- ---------------------------------------------------------------------
create or replace function private.last_visits(v_org uuid)
returns table (customer_id uuid, category_id uuid, last_date date, branch_id uuid, service_name text, visits int)
language sql stable security definer set search_path = public as $$
  select distinct on (i.customer_id, s.category_id)
         i.customer_id, s.category_id, i.business_date, i.branch_id, s.name,
         (count(*) over (partition by i.customer_id, s.category_id))::int
    from public.invoices i
    join public.invoice_items ii on ii.invoice_id = i.id
    join public.service_entries se on se.id = ii.service_entry_id
    join public.services s on s.id = se.service_id
   where i.org_id = v_org and i.status = 'paid'
   order by i.customer_id, s.category_id, i.business_date desc
$$;

-- Customers due (or overdue up to 60 days) for their next visit of a category
create or replace function public.retention_due(p_branch uuid default null, p_ahead int default 7)
returns table (customer_id uuid, customer text, phone_last4 text, branch text, category text, category_id uuid, service text,
               last_visit date, due_date date, days_overdue int, visits int, lifetime_spend numeric,
               whatsapp_ok boolean, marketing_ok boolean, reminded boolean, upcoming_appointment boolean)
language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v_today date := private.ist_date(now());
begin
  if private.current_app_role() not in ('owner', 'manager', 'receptionist') then
    raise exception 'Only the owner, managers and the front desk see retention lists' using errcode = '42501';
  end if;
  if p_branch is not null then perform private.require_branch(p_branch); end if;
  return query
    select c.id, c.full_name, right(c.phone, 4), b.name, sc.name, sc.id, lv.service_name,
           lv.last_date, lv.last_date + r.revisit_days, (v_today - (lv.last_date + r.revisit_days))::int, lv.visits,
           (select coalesce(sum(x.total), 0) from public.invoices x where x.customer_id = c.id and x.status = 'paid'),
           not exists (select 1 from public.communication_consents cc where cc.org_id = v_org and cc.phone = c.phone and cc.channel = 'whatsapp' and not cc.granted),
           exists (select 1 from public.communication_consents cc where cc.org_id = v_org and cc.phone = c.phone and cc.channel = 'marketing' and cc.granted),
           exists (select 1 from public.retention_contacts rc where rc.customer_id = c.id and rc.category_id = sc.id and rc.due_date = lv.last_date + r.revisit_days),
           exists (select 1 from public.appointments ap where ap.org_id = v_org and ap.phone = c.phone and ap.status in ('booked', 'confirmed') and ap.starts_at > now())
      from private.last_visits(v_org) lv
      join public.retention_rules r on r.org_id = v_org and r.category_id = lv.category_id and r.active
      join public.customers c on c.id = lv.customer_id
      join public.service_categories sc on sc.id = lv.category_id
      join public.branches b on b.id = lv.branch_id
     where lv.last_date + r.revisit_days between v_today - 60 and v_today + greatest(least(p_ahead, 30), 0)
       and (p_branch is null or lv.branch_id = p_branch)
       and (private.current_app_role() = 'owner' or private.has_branch_access(lv.branch_id))
       and c.phone ~ '^[6-9][0-9]{9}$'
       and not private.is_blocked(v_org, c.phone)
       and not exists (select 1 from public.contact_suppression s where s.org_id = v_org and s.phone = c.phone)
     order by lv.last_date + r.revisit_days, c.full_name;
end $$;

-- One revisit reminder (WhatsApp, marketing template, needs marketing consent)
create or replace function public.send_revisit_reminder(p_customer uuid, p_category uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); d record; t public.wa_threads; w public.wa_templates; v jsonb; v_body text;
begin
  if private.current_app_role() not in ('owner', 'manager', 'receptionist') then
    raise exception 'Only the owner, managers and the front desk send reminders' using errcode = '42501';
  end if;
  select * into d from public.retention_due(null, 30) x where x.customer_id = p_customer and x.category_id = p_category limit 1;
  if not found then raise exception 'This customer is not due for that service (or not in your branches)'; end if;
  if d.reminded then raise exception 'Already reminded for this visit'; end if;
  if d.upcoming_appointment then raise exception 'They already have an upcoming appointment'; end if;
  if not d.marketing_ok then raise exception 'No marketing consent: revisit reminders need the customer''s opt-in. Ask at their next visit or call them'; end if;
  select * into w from public.wa_templates where org_id = v_org and purpose = 'revisit' and status = 'approved' order by updated_at desc limit 1;
  if not found then raise exception 'No approved revisit-reminder template yet: the owner approves one under WhatsApp → Templates'; end if;
  t := private.wa_thread_for(v_org, (select phone from public.customers where id = p_customer), d.customer,
                             (select branch_id from private.last_visits(v_org) lv where lv.customer_id = p_customer and lv.category_id = p_category), false);
  v_body := private.wa_render(w.body, private.wa_vars(t, null) || jsonb_build_object('name', split_part(d.customer, ' ', 1), 'service', d.service));
  if v_body ~ '\{\{[a-z_]+\}\}' then raise exception 'The template needs details this customer does not have yet'; end if;
  v := private.wa_out(t, v_body, w.key, 'revisit', true, null);
  insert into public.retention_contacts (org_id, customer_id, category_id, due_date, message_id, sent_by)
  values (v_org, p_customer, p_category, d.due_date, (v->>'id')::uuid, auth.uid());
  return v || jsonb_build_object('thread_id', t.id);
end $$;

-- All due customers with marketing consent in one go (owner / manager)
create or replace function public.queue_revisit_reminders(p_branch uuid default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare d record; v_done int := 0; v_skipped jsonb := '[]'::jsonb;
begin
  perform private.require_role('owner', 'manager');
  for d in select * from public.retention_due(p_branch, 7) x
            where x.marketing_ok and x.whatsapp_ok and not x.reminded and not x.upcoming_appointment and x.days_overdue >= -3
  loop
    begin
      perform public.send_revisit_reminder(d.customer_id, d.category_id);
      v_done := v_done + 1;
    exception when others then
      v_skipped := v_skipped || jsonb_build_object('customer', d.customer, 'reason', sqlerrm);
    end;
  end loop;
  return jsonb_build_object('queued', v_done, 'skipped', v_skipped);
end $$;

-- Owner sets a category's revisit gap (null days switches it off)
create or replace function public.set_retention_rule(p_category uuid, p_days int) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id();
begin
  perform private.require_role('owner');
  if not exists (select 1 from public.service_categories where id = p_category and org_id = v_org) then raise exception 'Category not found'; end if;
  if p_days is null then
    update public.retention_rules set active = false, updated_by = auth.uid(), updated_at = now() where org_id = v_org and category_id = p_category;
  else
    if p_days < 7 or p_days > 365 then raise exception 'Choose 7 to 365 days'; end if;
    insert into public.retention_rules (org_id, category_id, revisit_days, active, updated_by)
    values (v_org, p_category, p_days, true, auth.uid())
    on conflict (org_id, category_id) do update set revisit_days = excluded.revisit_days, active = true, updated_by = excluded.updated_by, updated_at = now();
  end if;
  perform private.audit(v_org, 'retention_rule.set', 'service_category', p_category, jsonb_build_object('days', p_days));
  return jsonb_build_object('category', p_category, 'days', p_days);
end $$;

-- ---------------------------------------------------------------------
-- Loyalty numbers
-- ---------------------------------------------------------------------
create or replace function public.retention_summary(p_branch uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v_today date := private.ist_date(now()); v jsonb;
begin
  if private.current_app_role() not in ('owner', 'manager', 'receptionist') then
    raise exception 'Only the owner, managers and the front desk see retention numbers' using errcode = '42501';
  end if;
  if p_branch is not null then perform private.require_branch(p_branch); end if;
  with inv as (
    select i.*, row_number() over (partition by i.customer_id order by i.business_date, i.created_at) as nth,
           lag(i.business_date) over (partition by i.customer_id order by i.business_date, i.created_at) as prev_date
      from public.invoices i
     where i.org_id = v_org and i.status = 'paid'
  ), scoped as (
    select * from inv where (p_branch is null or branch_id = p_branch)
      and (private.current_app_role() = 'owner' or private.has_branch_access(branch_id))
  ), cust as (
    select customer_id, count(*) as visits, max(business_date) as last_date, sum(total) as spend from scoped group by customer_id
  )
  select jsonb_build_object(
    'customers', (select count(*) from cust),
    'repeat_customers', (select count(*) from cust where visits >= 2),
    'repeat_pct', (select round(100.0 * count(*) filter (where visits >= 2) / nullif(count(*), 0), 1) from cust),
    'avg_gap_days', (select round(avg(business_date - prev_date), 1) from scoped where prev_date is not null and business_date > prev_date),
    'avg_spend', (select round(avg(spend)) from cust),
    'lapsed_60', (select count(*) from cust where last_date < v_today - 60),
    'due_7', (select count(*) from public.retention_due(p_branch, 7)),
    'last_30', jsonb_build_object(
      'new_revenue', (select coalesce(sum(total), 0) from scoped where nth = 1 and business_date > v_today - 30),
      'returning_revenue', (select coalesce(sum(total), 0) from scoped where nth > 1 and business_date > v_today - 30),
      'new_customers', (select count(*) from scoped where nth = 1 and business_date > v_today - 30),
      'returning_visits', (select count(*) from scoped where nth > 1 and business_date > v_today - 30)),
    'reminders_30', (select count(*) from public.retention_contacts rc where rc.org_id = v_org and rc.created_at > now() - interval '30 days'),
    'came_back_after_reminder', (select count(*) from public.retention_contacts rc
        where rc.org_id = v_org and exists (select 1 from public.invoices x where x.customer_id = rc.customer_id and x.status = 'paid'
                                             and x.business_date >= private.ist_date(rc.created_at) and x.business_date <= private.ist_date(rc.created_at) + 30))
  ) into v;
  return v;
end $$;

-- Campaign customers' revenue including repeat visits, up to today (for "lifetime ROAS")
create or replace function public.attribution_lifetime(p_from date, p_to date, p_branch uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := private.current_org_id();
begin
  perform private.require_role('owner', 'accountant');
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 400 then raise exception 'Choose a valid period'; end if;
  return coalesce((select jsonb_object_agg(code, jsonb_build_object('customers', n, 'lifetime_revenue', rev)) from (
    select cp.code, count(distinct lc.customer_id) as n,
           coalesce(sum(i.total) filter (where i.id is not null), 0) as rev
      from public.leads l
      join public.lead_conversions lc on lc.lead_id = l.id
      join public.campaigns cp on cp.id = l.campaign_id
      left join public.invoices i on i.customer_id = lc.customer_id and i.status = 'paid' and i.business_date >= lc.business_date
     where l.org_id = v_org and private.ist_date(l.created_at) between p_from and p_to
       and (p_branch is null or l.branch_id = p_branch)
     group by cp.code) x), '{}'::jsonb);
end $$;

-- Booking messages job now also sends next-day thank-you / review requests
create or replace function private.wa_queue_core(v_org uuid, v_all boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  a record; t public.wa_threads; w public.wa_templates; v jsonb;
  v_done int := 0; v_skipped jsonb := '[]'::jsonb; v_purpose text; v_body text;
  v_tomorrow date := private.ist_date(now()) + 1;
begin
  for a in
    select x.*, p.purpose from public.appointments x
    cross join lateral (values
      (case when x.status in ('booked', 'confirmed') and x.starts_at > now() then 'confirmation' end),
      (case when x.status in ('booked', 'confirmed') and private.ist_date(x.starts_at) = v_tomorrow then 'reminder' end),
      (case when x.status = 'no_show' and x.starts_at > now() - interval '3 days' then 'no_show' end)) p(purpose)
    where x.org_id = v_org and p.purpose is not null
      and (v_all or private.has_branch_access(x.branch_id))
      and not exists (select 1 from public.wa_messages m where m.appointment_id = x.id and m.purpose = p.purpose)
      -- a reminder makes a separate confirmation for tomorrow's booking unnecessary
      and not (p.purpose = 'confirmation' and private.ist_date(x.starts_at) <= v_tomorrow
               and exists (select 1 from public.wa_templates where org_id = v_org and purpose = 'reminder' and status = 'approved'))
    order by x.starts_at
  loop
    select * into w from public.wa_templates where org_id = v_org and purpose = a.purpose and status = 'approved' order by updated_at desc limit 1;
    if not found then
      v_skipped := v_skipped || jsonb_build_object('ref', a.ref, 'reason', 'No approved ' || a.purpose || ' template');
      continue;
    end if;
    t := private.wa_thread_for(v_org, a.phone, a.customer_name, a.branch_id, false);
    if t.lead_id is null and a.lead_id is not null then update public.wa_threads set lead_id = a.lead_id where id = t.id; t.lead_id := a.lead_id; end if;
    v_body := private.wa_render(w.body, private.wa_vars(t, a.id));
    if v_body ~ '\{\{[a-z_]+\}\}' then
      v_skipped := v_skipped || jsonb_build_object('ref', a.ref, 'reason', 'Branch details missing for this template');
      continue;
    end if;
    begin
      v := private.wa_out(t, v_body, w.key, a.purpose, false, a.id);
      v_done := v_done + 1;
    exception when others then
      v_skipped := v_skipped || jsonb_build_object('ref', a.ref, 'reason', sqlerrm);
    end;
  end loop;

  -- Thank-you and review request the day after a paid visit (once per invoice; only with an approved review template)
  select * into w from public.wa_templates where org_id = v_org and purpose = 'review' and status = 'approved' order by updated_at desc limit 1;
  if found then
    for a in
      select i.id, i.invoice_no as ref, i.branch_id, c.phone, c.full_name as customer_name
        from public.invoices i join public.customers c on c.id = i.customer_id
       where i.org_id = v_org and i.status = 'paid' and i.business_date = private.ist_date(now()) - 1
         and (v_all or private.has_branch_access(i.branch_id))
         and c.phone ~ '^[6-9][0-9]{9}$'
         and not exists (select 1 from public.wa_messages m where m.invoice_id = i.id and m.purpose = 'review')
         -- one review request per customer per 30 days, however many visits
         and not exists (select 1 from public.wa_messages m join public.wa_threads th on th.id = m.thread_id
                          where th.org_id = v_org and th.phone = c.phone and m.purpose = 'review' and m.created_at > now() - interval '30 days')
       order by i.business_date, i.invoice_no
    loop
      t := private.wa_thread_for(v_org, a.phone, a.customer_name, a.branch_id, false);
      v_body := private.wa_render(w.body, private.wa_vars(t, null) || jsonb_strip_nulls(jsonb_build_object(
        'name', split_part(a.customer_name, ' ', 1),
        'review', (select review_url from public.branch_profiles where branch_id = a.branch_id),
        'branch', 'Studio 25, ' || (select name from public.branches where id = a.branch_id))));
      if v_body ~ '\{\{[a-z_]+\}\}' then
        v_skipped := v_skipped || jsonb_build_object('ref', a.ref, 'reason', 'Review link missing for this branch');
        continue;
      end if;
      begin
        v := private.wa_out(t, v_body, w.key, 'review', false, null);
        update public.wa_messages set invoice_id = a.id where id = (v->>'id')::uuid;
        v_done := v_done + 1;
      exception when others then
        v_skipped := v_skipped || jsonb_build_object('ref', a.ref, 'reason', sqlerrm);
      end;
    end loop;
  end if;
  return jsonb_build_object('queued', v_done, 'skipped', v_skipped);
end $$;

-- Starter revisit template (draft: the owner approves)
insert into public.wa_templates (org_id, key, name, category, purpose, body)
select id, 'revisit_reminder', 'Time for your next visit', 'marketing', 'revisit',
       'Hi {{name}}, it has been a while since your {{service}} at {{branch}}. Would you like us to book your next visit? Reply with a day that suits you. Reply STOP to opt out.'
  from public.organisations
on conflict (org_id, key) do nothing;

-- ---------------------------------------------------------------------
-- Access
-- ---------------------------------------------------------------------
alter table public.retention_rules enable row level security;
alter table public.retention_contacts enable row level security;
create policy retention_rules_read on public.retention_rules for select to authenticated
  using (org_id = (select private.current_org_id()) and (select private.current_app_role()) in ('owner', 'manager', 'receptionist'));
create policy retention_contacts_read on public.retention_contacts for select to authenticated
  using (org_id = (select private.current_org_id()) and (select private.current_app_role()) in ('owner', 'manager'));
revoke all on public.retention_rules, public.retention_contacts from anon, authenticated;
grant select on public.retention_rules, public.retention_contacts to authenticated;

revoke all on function private.last_visits(uuid) from public, anon, authenticated;
revoke all on function public.retention_due(uuid, int), public.send_revisit_reminder(uuid, uuid), public.queue_revisit_reminders(uuid),
  public.set_retention_rule(uuid, int), public.retention_summary(uuid), public.attribution_lifetime(date, date, uuid) from public, anon;
grant execute on function public.retention_due(uuid, int), public.send_revisit_reminder(uuid, uuid), public.queue_revisit_reminders(uuid),
  public.set_retention_rule(uuid, int), public.retention_summary(uuid), public.attribution_lifetime(date, date, uuid) to authenticated;
