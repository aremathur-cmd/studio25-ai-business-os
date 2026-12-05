-- Sales & Customer Engagement demo data (Phase A): about 150 leads from 6 Nov 2026 to today.
-- ~35 leads are real enquiries from existing synthetic customers and convert only through their
-- paid, verified invoices (attribute_conversions); the rest are fictional DEMO leads with phone
-- numbers starting 99990 that match no customer. Every lead is marked is_demo. Run once after migration 12.
do $seed$
declare
  v_org   uuid := '00000000-0000-0000-0000-000000000025';
  v_owner uuid := (select id from public.profiles where org_id = '00000000-0000-0000-0000-000000000025' and role = 'owner' order by id limit 1);
  v_now   timestamptz := now();
  v_start timestamptz := timestamptz '2026-11-06 10:00+05:30';
  firsts text[] := array['Aanya','Priya','Neha','Kavya','Riya','Simran','Pooja','Ananya','Ishita','Meera','Tanvi','Sneha','Nidhi','Shreya',
                         'Aditi','Divya','Kritika','Mansi','Pallavi','Ritu','Sakshi','Swati','Vidhi','Yashika','Arjun','Rahul','Karan',
                         'Rohan','Vikram','Aman','Nikhil','Siddharth'];
  lasts  text[] := array['Sharma','Verma','Gupta','Agarwal','Malhotra','Kapoor','Singh','Chauhan','Bansal','Jain','Mehta','Arora',
                         'Saxena','Tyagi','Rastogi','Bhatia','Khanna','Sethi','Chopra','Yadav'];
  cats   text[] := array['MAKEUP','COLOUR','TREAT','HAIR','SKIN','NAILS','LASH','AYUR','WAX','HAND'];
  interest jsonb := '{"MAKEUP":["Bridal makeup","Engagement makeup","Party makeup"],"COLOUR":["Balayage","Global colour","Highlights"],
                      "TREAT":["Keratin treatment","Hair botox","Smoothening"],"HAIR":["Haircut and styling","Hair spa"],
                      "SKIN":["Hydra facial","Clean-up"],"NAILS":["Gel extensions","Nail art"],"LASH":["Lash extensions"],
                      "AYUR":["Ayurvedic head massage","Shirodhara"],"WAX":["Full body waxing"],"HAND":["Pedicure and manicure"]}';
  vals   jsonb := '{"MAKEUP":[18000,35000],"COLOUR":[4500,9000],"TREAT":[5500,9500],"HAIR":[800,2500],"SKIN":[2000,4500],
                    "NAILS":[1500,3500],"LASH":[2500,4500],"AYUR":[2000,4000],"WAX":[1200,2500],"HAND":[900,1800]}';
  stages text[] := array['new','new','new','new','new','new','new','new','new','new',
                         'contact_attempted','contact_attempted','contact_attempted','contact_attempted','contact_attempted','contact_attempted',
                         'contact_attempted','contact_attempted','contact_attempted','contact_attempted','contact_attempted','contact_attempted',
                         'contacted','contacted','contacted','contacted','contacted','contacted','contacted','contacted','contacted','contacted',
                         'qualified','qualified','qualified','qualified','qualified','qualified','qualified','qualified','qualified','qualified',
                         'info_shared','info_shared','info_shared','info_shared','info_shared','info_shared','info_shared','info_shared','info_shared','info_shared',
                         'consultation_proposed','consultation_proposed','consultation_proposed','consultation_proposed','consultation_proposed','consultation_proposed',
                         'appointment_booked','appointment_booked','appointment_booked','appointment_booked','appointment_booked','appointment_booked','appointment_booked','appointment_booked',
                         'appointment_confirmed','appointment_confirmed','appointment_confirmed','appointment_confirmed','appointment_confirmed',
                         'callback_requested','callback_requested','callback_requested','callback_requested','callback_requested','callback_requested',
                         'followup_pending','followup_pending','followup_pending','followup_pending','followup_pending','followup_pending','followup_pending','followup_pending',
                         'unreachable','unreachable','unreachable','unreachable','unreachable','unreachable',
                         'no_show','no_show','no_show','negotiation','negotiation','negotiation','negotiation',
                         'lost','lost','lost','lost','lost','lost','lost','lost','lost','lost',
                         'not_interested','not_interested','not_interested','not_interested','opted_out'];
  sources text[] := array['instagram','instagram','instagram','meta_ads','meta_ads','fb_lead_form','google_ads','google_ads','website',
                          'whatsapp','whatsapp','call_in','call_in','missed_call','missed_call','google_business','referral','walk_in','manual'];
  objections text[] := array['Price feels high', 'Wants a weekend slot', 'Comparing with another salon', 'Needs to check with family',
                             'Worried about hair damage', 'Wants to see more bridal work first', 'Prefers a closer branch'];
  lost_reasons text[] := array['Chose another salon', 'Budget too low', 'Date not available', 'Postponed the event', 'No response after 6 attempts',
                               'Moved out of Noida'];
  i int; n int; h numeric; h2 numeric; v_cat text; v_src text; v_stage text; v_created timestamptz; v_branch uuid; v_id uuid;
  v_phone text; v_val numeric; v_campaign uuid; v_assignee uuid; r record; v_kind text;
begin
  if exists (select 1 from public.leads where org_id = v_org) then raise exception 'CRM demo data is already loaded'; end if;
  perform set_config('request.jwt.claim.sub', v_owner::text, true);

  -- ---------- 1. Fictional enquiries ----------
  n := array_length(stages, 1);
  for i in 1..n loop
    h  := ('x' || substr(md5('lead' || i), 1, 8))::bit(32)::bigint / 4294967296.0;
    h2 := ('x' || substr(md5('lead2' || i), 1, 8))::bit(32)::bigint / 4294967296.0;
    v_stage := stages[i];
    v_cat := cats[1 + floor(h * h * 10)::int];                         -- skewed towards makeup, colour and treatments
    v_src := sources[1 + floor(h2 * array_length(sources, 1))::int];
    -- New and just-attempted leads are recent; closed ones are older
    v_created := case
      when v_stage = 'new' then v_now - (h2 * 20) * interval '1 hour'
      when v_stage in ('contact_attempted', 'contacted') then v_now - (1 + h2 * 6) * interval '1 day'
      else v_start + (h2 * extract(epoch from (v_now - interval '2 days') - v_start)) * interval '1 second' end;
    select id into v_branch from public.branches where org_id = v_org order by code offset floor(h * 4)::int % 4 limit 1;
    v_phone := '99990' || lpad((10000 + i * 37)::text, 5, '0');
    v_val := round(((vals->v_cat->>0)::numeric + h2 * ((vals->v_cat->>1)::numeric - (vals->v_cat->>0)::numeric)) / 100) * 100;
    select id into v_campaign from public.campaigns where org_id = v_org
       and channel = case v_src when 'instagram' then 'Instagram' when 'meta_ads' then 'Meta Ads' when 'fb_lead_form' then 'Facebook'
                                when 'google_ads' then 'Google Ads' when 'website' then 'Website' when 'whatsapp' then 'WhatsApp'
                                when 'google_business' then 'Google Business Profile' end
     order by md5(code || i) limit 1;
    v_assignee := private.default_assignee(v_org, v_branch);
    insert into public.leads (org_id, lead_no, full_name, phone, whatsapp, language, branch_id, source_code, campaign_id, service_category,
                              service_interest, budget, est_value, preferred_at, stage, assigned_to, next_action, next_action_at,
                              last_contact_at, contact_attempts, inbound_replies, objections, lost_reason, is_demo, created_by,
                              created_at, updated_at, closed_at)
    values (v_org, 'LD-DEMO-' || lpad(i::text, 4, '0'),
            firsts[1 + floor(h2 * 997)::int % array_length(firsts, 1)] || ' ' || lasts[1 + floor(h * 991)::int % array_length(lasts, 1)],
            v_phone, v_phone, (array['hinglish','hinglish','hindi','english'])[1 + floor(h * 4)::int], v_branch, v_src, v_campaign, v_cat,
            (select x from jsonb_array_elements_text(interest->v_cat) x order by md5(x || i) limit 1),
            case when h > 0.5 then round(v_val * (0.7 + h2 * 0.4) / 100) * 100 end, v_val,
            case when v_cat = 'MAKEUP' then v_created + (10 + h * 60) * interval '1 day'
                 when v_stage in ('appointment_booked', 'appointment_confirmed') then v_now + (1 + h * 6) * interval '1 day' end,
            v_stage, v_assignee,
            case when v_stage in ('lost', 'not_interested', 'opted_out') then null
                 when v_stage = 'new' then 'First contact'
                 when v_stage = 'callback_requested' then 'Call back at the time asked'
                 when v_stage in ('appointment_booked', 'appointment_confirmed') then 'Confirm the appointment the day before'
                 when v_stage = 'no_show' then 'Offer a new slot'
                 when v_stage = 'info_shared' then 'Ask if they liked the portfolio'
                 else 'Follow up' end,
            null,
            case when v_stage not in ('new', 'contact_attempted', 'unreachable') then v_created + (h * 3) * interval '1 hour' end,
            case when v_stage = 'new' then 0 when v_stage in ('contact_attempted') then 1 + floor(h * 2)::int
                 when v_stage = 'unreachable' then 4 + floor(h * 3)::int else 1 + floor(h * 3)::int end,
            case when v_stage in ('new', 'contact_attempted', 'unreachable') then 0 else floor(h2 * 4)::int end,
            case when h2 < 0.35 and v_stage not in ('new', 'contact_attempted') then array[objections[1 + floor(h * 7)::int]] else '{}' end,
            case when v_stage in ('lost', 'not_interested') then lost_reasons[1 + floor(h2 * 6)::int] end,
            true, v_owner, v_created, v_created + interval '2 hours',
            case when v_stage in ('lost', 'not_interested', 'opted_out') then v_created + (2 + h * 8) * interval '1 day' end)
    returning id into v_id;

    -- Timeline
    insert into public.lead_activities (org_id, lead_id, kind, summary, details, actor, created_at)
    values (v_org, v_id, 'created', 'New enquiry from ' || (select name from public.lead_sources where org_id = v_org and code = v_src),
            jsonb_build_object('demo', true), v_owner, v_created);
    if v_src = 'missed_call' then
      insert into public.lead_activities (org_id, lead_id, kind, summary, actor, created_at)
      values (v_org, v_id, 'missed_call', 'Missed call from the customer; callback task created', v_owner, v_created);
    end if;
    if v_stage <> 'new' then
      insert into public.lead_activities (org_id, lead_id, kind, summary, details, actor, created_at)
      values (v_org, v_id, case when h > 0.4 then 'call_out' else 'whatsapp_out' end,
              case when v_stage in ('contact_attempted', 'unreachable') then 'No answer; will try again'
                   else 'Spoke to the customer about ' || lower(coalesce((select service_interest from public.leads where id = v_id), 'services')) end,
              jsonb_build_object('reached', v_stage not in ('contact_attempted', 'unreachable'), 'demo', true), v_owner, v_created + (h * 3) * interval '1 hour');
    end if;
    if v_stage in ('info_shared', 'consultation_proposed', 'appointment_booked', 'appointment_confirmed', 'negotiation', 'no_show') then
      insert into public.lead_activities (org_id, lead_id, kind, summary, actor, created_at)
      values (v_org, v_id, 'info_shared', case v_cat when 'MAKEUP' then 'Bridal portfolio and branch location shared'
                                                     when 'COLOUR' then 'Colour transformation reels and price range shared'
                                                     else 'Service details and branch location shared' end || ' (recorded; demo mode sends nothing)',
              v_owner, v_created + (4 + h * 20) * interval '1 hour');
    end if;
    if v_stage in ('lost', 'not_interested', 'opted_out', 'appointment_booked', 'appointment_confirmed', 'no_show', 'qualified', 'negotiation') then
      insert into public.lead_activities (org_id, lead_id, kind, summary, actor, created_at)
      values (v_org, v_id, 'stage', 'new → ' || replace(v_stage, '_', ' ') ||
              coalesce(': ' || (select lost_reason from public.leads where id = v_id), ''), v_owner, v_created + (1 + h * 5) * interval '1 day');
    end if;

    -- Follow-ups: open leads have one open task (some overdue); older ones also have a completed task
    if v_stage not in ('lost', 'not_interested', 'opted_out') then
      insert into public.followup_tasks (org_id, lead_id, branch_id, kind, due_at, assigned_to, note, created_at)
      values (v_org, v_id, v_branch,
              case when v_stage = 'callback_requested' or v_src = 'missed_call' then 'callback'
                   when v_stage in ('appointment_booked', 'appointment_confirmed') then 'visit_reminder'
                   when h2 > 0.6 then 'whatsapp' else 'call' end,
              greatest(v_created + interval '5 minutes', v_now + ((h2 * 6) - 1.2) * interval '1 day'),
              v_assignee, (select next_action from public.leads where id = v_id), v_created);
      update public.leads set next_action_at = (select min(due_at) from public.followup_tasks where lead_id = v_id and status = 'open') where id = v_id;
    end if;
    if v_stage not in ('new', 'contact_attempted') then
      insert into public.followup_tasks (org_id, lead_id, branch_id, kind, due_at, assigned_to, status, note, outcome, done_by, done_at, created_at)
      values (v_org, v_id, v_branch, 'call', v_created + interval '2 hours', v_assignee, 'done', 'First contact',
              case when v_stage = 'unreachable' then 'No answer' else 'Reached the customer' end, v_assignee,
              v_created + (h * 3) * interval '1 hour', v_created);
    end if;

    -- Consent as given during the conversation
    if v_stage not in ('new', 'contact_attempted', 'unreachable') then
      insert into public.communication_consents (org_id, phone, channel, granted, source, recorded_by, recorded_at)
      values (v_org, v_phone, 'whatsapp', h2 < 0.75, 'call', v_owner, v_created + interval '3 hours'),
             (v_org, v_phone, 'marketing', h2 < 0.4, 'call', v_owner, v_created + interval '3 hours');
    end if;
    if v_stage = 'opted_out' then
      insert into public.contact_suppression (org_id, phone, reason, created_by, created_at)
      values (v_org, v_phone, 'Asked not to be contacted again', v_owner, v_created + interval '1 day');
      insert into public.lead_activities (org_id, lead_id, kind, summary, actor, created_at)
      values (v_org, v_id, 'consent', 'Customer asked not to be contacted; added to the do-not-contact list', v_owner, v_created + interval '1 day');
    end if;
  end loop;

  -- ---------- 2. Enquiries from existing customers that became paid business ----------
  i := 0;
  for r in
    select c.id as customer_id, c.full_name, c.phone, c.lead_source, inv.branch_id, inv.business_date,
           (select sc.code from public.invoice_items ii join public.service_entries se on se.id = ii.service_entry_id
              join public.services s on s.id = se.service_id join public.service_categories sc on sc.id = s.category_id
             where ii.invoice_id = inv.id order by ii.amount desc limit 1) as cat,
           inv.total
      from public.customers c
      join lateral (select i.* from public.invoices i where i.customer_id = c.id and i.status = 'paid'
                     and i.business_date between date '2026-11-10' and private.ist_date(v_now) - 1
                     and not exists (select 1 from public.payments p where p.invoice_id = i.id and p.status <> 'verified')
                     order by i.business_date limit 1) inv on true
     where c.org_id = v_org and c.phone ~ '^[6-9][0-9]{9}$'
     order by md5(c.id::text || 'crm') limit 35
  loop
    i := i + 1;
    h := ('x' || substr(md5(r.customer_id::text || 'lc'), 1, 8))::bit(32)::bigint / 4294967296.0;
    v_src := case r.lead_source when 'Instagram' then 'instagram' when 'Google' then 'google_ads' when 'Website' then 'website'
                                when 'Referral' then 'referral' else 'walk_in' end;
    v_created := (r.business_date - (1 + floor(h * 6))::int + time '11:00')::timestamp at time zone 'Asia/Kolkata' + (h * 300) * interval '1 minute';
    select id into v_campaign from public.campaigns where org_id = v_org
       and channel = case v_src when 'instagram' then 'Instagram' when 'google_ads' then 'Google Ads' when 'website' then 'Website' end
     order by md5(code || r.customer_id::text) limit 1;
    v_assignee := private.default_assignee(v_org, r.branch_id);
    insert into public.leads (org_id, lead_no, full_name, phone, whatsapp, language, branch_id, source_code, campaign_id, service_category,
                              service_interest, est_value, stage, assigned_to, next_action, next_action_at, last_contact_at,
                              contact_attempts, inbound_replies, customer_id, is_demo, created_by, created_at, updated_at)
    values (v_org, 'LD-DEMO-C' || lpad(i::text, 3, '0'), r.full_name, r.phone, r.phone, 'hinglish', r.branch_id, v_src, v_campaign, r.cat,
            (select x from jsonb_array_elements_text(interest->coalesce(r.cat, 'HAIR')) x order by md5(x || i) limit 1),
            round(r.total / 100) * 100, 'appointment_confirmed', v_assignee, 'Customer expected at the salon',
            (r.business_date + time '11:00')::timestamp at time zone 'Asia/Kolkata', v_created + interval '1 hour', 1, 1, r.customer_id,
            true, v_owner, v_created, v_created + interval '1 day')
    returning id into v_id;
    insert into public.lead_activities (org_id, lead_id, kind, summary, details, actor, created_at) values
      (v_org, v_id, 'created', 'New enquiry from ' || (select name from public.lead_sources where org_id = v_org and code = v_src), '{"demo":true}', v_owner, v_created),
      (v_org, v_id, 'call_out', 'Explained the service and price; customer chose a slot', '{"reached":true,"demo":true}', v_owner, v_created + interval '1 hour'),
      (v_org, v_id, 'stage', 'new → appointment confirmed', '{}', v_owner, v_created + interval '2 hours');
    insert into public.communication_consents (org_id, phone, channel, granted, source, recorded_by, recorded_at)
    values (v_org, r.phone, 'whatsapp', true, 'call', v_owner, v_created + interval '1 hour')
    on conflict do nothing;
  end loop;

  update public.leads l set score = private.score_lead(l) where org_id = v_org;
  update public.leads l set temperature = case when score >= 65 then 'hot' when score >= 40 then 'warm' else 'cold' end,
         high_value = est_value >= 15000 or (service_category = 'MAKEUP' and est_value >= 8000)
   where org_id = v_org;

  -- Paid, verified invoices make the customer leads paid business (and nothing else)
  perform public.attribute_conversions();

  insert into public.doc_counters (org_id, prefix, period, last_no)
  values (v_org, 'LD', to_char(private.ist_date(now()), 'YYMM'), 0) on conflict do nothing;
  perform set_config('request.jwt.claim.sub', '', true);
end $seed$;

select (select count(*) from public.leads) as leads,
       (select count(*) from public.leads where stage = 'converted') as converted,
       (select count(*) from public.lead_conversions) as invoices_attributed,
       (select sum(collected) from public.lead_conversions) as collected,
       (select count(*) from public.followup_tasks where status = 'open') as open_followups,
       (select count(*) from public.followup_tasks where status = 'open' and due_at < now()) as overdue,
       (select count(*) from public.lead_activities) as activities,
       (select count(*) from public.leads where temperature = 'hot') as hot;
