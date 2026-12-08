-- =====================================================================
-- Phase G groundwork (nothing here sends, calls or spends anything)
--   * One central number for every enquiry (calls and WhatsApp); how MIRA answers it
--     ('fallback': staff first, MIRA after N seconds or after hours; 'first': MIRA answers every call).
--   * A hand-over mobile per branch: MIRA transfers bridal, premium and complaint calls there.
--   * 'automation' tokens for n8n: hourly booking messages and daily ad-spend import, without a person signed in.
--   * go_live_checklist(): what is ready and what is missing before the owner switches anything on.
--   The live switches themselves stay off; they are turned on only with the owner's written approval.
-- =====================================================================

alter table public.comm_settings
  add column if not exists central_number text check (central_number is null or central_number ~ '^[0-9]{10,12}$'),
  add column if not exists ai_answer_mode text not null default 'fallback' check (ai_answer_mode in ('fallback', 'first')),
  add column if not exists ring_seconds int not null default 20 check (ring_seconds between 10 and 60);

alter table public.branch_profiles
  add column if not exists transfer_phone text check (transfer_phone is null or transfer_phone ~ '^[6-9][0-9]{9}$');

alter table public.agent_tokens drop constraint if exists agent_tokens_scope_check;
alter table public.agent_tokens add constraint agent_tokens_scope_check check (scope in ('mira', 'whatsapp', 'automation'));

-- ---------- Settings ----------
create or replace function public.set_central_line(p_number text, p_mode text, p_ring int) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v_num text := nullif(regexp_replace(coalesce(p_number, ''), '[^0-9]', '', 'g'), '');
begin
  perform private.require_role('owner');
  if v_num is not null and length(v_num) = 12 and v_num like '91%' then v_num := right(v_num, 10); end if;
  if v_num is not null and v_num !~ '^[0-9]{10,12}$' then raise exception 'Enter the 10-digit number (a landline with its STD code is fine)'; end if;
  if p_mode not in ('fallback', 'first') then raise exception 'Choose how MIRA answers'; end if;
  if p_ring is null or p_ring < 10 or p_ring > 60 then raise exception 'Ring time must be 10 to 60 seconds'; end if;
  update public.comm_settings set central_number = v_num, ai_answer_mode = p_mode, ring_seconds = p_ring, updated_by = auth.uid(), updated_at = now()
   where org_id = v_org;
  perform private.audit(v_org, 'comm_settings.central_line', 'comm_settings', v_org,
    jsonb_build_object('number', v_num, 'mode', p_mode, 'ring', p_ring));
  return jsonb_build_object('number', v_num, 'mode', p_mode, 'ring', p_ring);
end $$;

create or replace function public.set_transfer_phone(p_branch uuid, p_phone text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v_phone text := nullif(trim(coalesce(p_phone, '')), '');
begin
  perform private.require_branch_role(p_branch, 'owner', 'manager');
  if v_phone is not null then
    v_phone := private.normalise_phone(v_phone);
    if v_phone is null then raise exception 'Enter a 10-digit mobile number for hand-overs'; end if;
  end if;
  insert into public.branch_profiles (branch_id, org_id, transfer_phone, source, updated_by, updated_at)
  values (p_branch, v_org, v_phone, 'Entered in the app', auth.uid(), now())
  on conflict (branch_id) do update set transfer_phone = excluded.transfer_phone, updated_by = excluded.updated_by, updated_at = now();
  perform private.audit(v_org, 'branch_profile.transfer_phone', 'branch', p_branch, jsonb_build_object('set', v_phone is not null));
  return jsonb_build_object('branch_id', p_branch, 'transfer_phone', v_phone);
end $$;

-- ---------- MIRA hands over to the branch's hand-over mobile ----------
create or replace function private.mira_dispatch(p_org uuid, p_tool text, a jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v jsonb; v_phone text := private.normalise_phone(a->>'phone'); v_branch uuid; v_to text;
begin
  if p_tool = 'treatment_info' then
    if v_phone is not null and private.is_blocked(p_org, v_phone) then
      return jsonb_build_object('blocked', true, 'say', 'Thank you for calling. Goodbye.');
    end if;
    v := private.guide_search(p_org, a->>'query');
    return jsonb_build_object('guides', v,
      'rules', 'General information only, in simple words; never medical advice and never promise results. '
            || 'If not_for applies (pregnancy, allergy, scalp or skin condition, recent chemical treatment) say a stylist must check first, or a doctor for medical concerns. '
            || 'The right treatment is decided in a consultation: offer to book one or a callback.',
      'say_if_empty', case when jsonb_array_length(v) = 0
        then 'I do not have details on that; our stylist can explain it in a consultation. Shall I arrange a callback?' end);
  end if;
  v := private.mira_dispatch_core(p_org, p_tool, a);
  if p_tool = 'escalate' and v->>'action' = 'transfer' then
    select coalesce((select branch_id from public.leads where id = nullif(v->>'lead_id', '')::uuid),
                    (select id from public.branches where org_id = p_org and code = upper(trim(a->>'branch_code'))),
                    (select id from public.branches where org_id = p_org and active and not is_demo_location order by code limit 1))
      into v_branch;
    select transfer_phone into v_to from public.branch_profiles where branch_id = v_branch;
    if v_to is not null then v := v || jsonb_build_object('transfer_to', v_to); end if;
  end if;
  return v;
end $$;

-- ---------- Booking messages: shared core, used by staff and by n8n ----------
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
  return jsonb_build_object('queued', v_done, 'skipped', v_skipped);
end $$;

create or replace function public.wa_queue_appointment_messages() returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform private.require_role('owner', 'manager');
  return private.wa_queue_core(private.current_org_id(), private.current_app_role() = 'owner');
end $$;

-- ---------- Ad spend: shared core, used by staff, CSV and n8n ----------
create or replace function private.spend_core(v_org uuid, p_campaign uuid, p_date date, p_amount numeric,
                                              p_clicks int, p_impressions int, p_source text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare c public.campaigns;
begin
  select * into c from public.campaigns where id = p_campaign and org_id = v_org;
  if not found then raise exception 'Campaign not found'; end if;
  if p_date is null or p_date > private.ist_date(now()) then raise exception 'Spend can only be recorded for today or earlier'; end if;
  if p_date < private.ist_date(now()) - 730 then raise exception 'That date is more than two years ago'; end if;
  if p_amount is null or p_amount < 0 or p_amount > 1000000 then raise exception 'Enter an amount between ₹0 and ₹10,00,000'; end if;
  if c.start_date is not null and p_date < c.start_date - 7 then
    raise exception 'That date is before the campaign started (%)', to_char(c.start_date, 'DD Mon YYYY');
  end if;
  if p_source not in ('manual', 'csv', 'import') then raise exception 'Unknown source'; end if;
  insert into public.campaign_spend (org_id, campaign_id, spend_date, amount, clicks, impressions, source, entered_by)
  values (v_org, p_campaign, p_date, round(p_amount, 2), p_clicks, p_impressions, p_source, auth.uid())
  on conflict (campaign_id, spend_date) do update set amount = excluded.amount, clicks = excluded.clicks,
     impressions = excluded.impressions, source = excluded.source, entered_by = excluded.entered_by, updated_at = now();
  perform private.sync_campaign_spend(p_campaign);
  perform private.audit(v_org, 'campaign_spend.record', 'campaign', p_campaign,
    jsonb_build_object('date', p_date, 'amount', p_amount, 'source', p_source));
  return jsonb_build_object('campaign', c.code, 'date', p_date, 'amount', round(p_amount, 2));
end $$;

create or replace function public.record_campaign_spend(p_campaign uuid, p_date date, p_amount numeric,
                                                        p_clicks int default null, p_impressions int default null,
                                                        p_source text default 'manual') returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform private.require_role('owner', 'accountant');
  return private.spend_core(private.current_org_id(), p_campaign, p_date, p_amount, p_clicks, p_impressions, p_source);
end $$;

-- Rows from n8n: [{campaign: "CMP-18", date: "YYYY-MM-DD", amount, clicks?, impressions?}] — same rules as the CSV import
create or replace function private.spend_rows(v_org uuid, p_rows jsonb, p_source text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r jsonb; i int := 0; v_ok int := 0; v_err jsonb := '[]'::jsonb; v_id uuid;
begin
  if jsonb_typeof(p_rows) <> 'array' then raise exception 'Send a list of rows'; end if;
  if jsonb_array_length(p_rows) = 0 then raise exception 'No rows to import'; end if;
  if jsonb_array_length(p_rows) > 1000 then raise exception 'Import at most 1,000 rows at a time'; end if;
  for r in select value from jsonb_array_elements(p_rows) loop
    i := i + 1;
    begin
      select id into v_id from public.campaigns where org_id = v_org and upper(code) = upper(trim(r->>'campaign'));
      if v_id is null then raise exception 'Unknown campaign code "%"', coalesce(r->>'campaign', ''); end if;
      if coalesce(r->>'date', '') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then raise exception 'Date must be YYYY-MM-DD, e.g. 2026-12-07'; end if;
      perform private.spend_core(v_org, v_id, (r->>'date')::date, (r->>'amount')::numeric,
        nullif(r->>'clicks', '')::int, nullif(r->>'impressions', '')::int, p_source);
      v_ok := v_ok + 1;
    exception when others then
      v_err := v_err || jsonb_build_object('line', i, 'error',
        case when sqlstate in ('22007', '22008') then 'Date must be a real date in YYYY-MM-DD'
             when sqlstate = '22P02' then 'Amount, clicks and impressions must be numbers'
             else sqlerrm end);
    end;
  end loop;
  return jsonb_build_object('imported', v_ok, 'errors', v_err);
end $$;

create or replace function public.import_campaign_spend(p_rows jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform private.require_role('owner', 'accountant');
  return private.spend_rows(private.current_org_id(), p_rows, 'csv');
end $$;

-- ---------- Entry point for n8n automations ----------
-- p_job: 'queue_messages' (hourly) | 'import_spend' (daily; p_args = {rows: [...]})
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
    else raise exception 'Unknown job';
    end if;
  exception when others then
    return jsonb_build_object('ok', false, 'error', sqlerrm);
  end;
  perform private.audit(tk.org_id, 'automation.' || p_job, 'agent_token', tk.id, coalesce(v, '{}'::jsonb) - 'errors' - 'skipped');
  return jsonb_build_object('ok', true) || v;
end $$;

-- Tokens: three kinds
create or replace function public.create_agent_token(p_label text, p_scope text default 'mira') returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); v_token text; v_id uuid;
begin
  perform private.require_role('owner');
  if p_scope not in ('mira', 'whatsapp', 'automation') then raise exception 'Unknown token type'; end if;
  v_token := case p_scope when 'whatsapp' then 'wa_' when 'automation' then 'auto_' else 'mira_' end
             || replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
  insert into public.agent_tokens (org_id, label, token_hash, token_hint, agent_profile, created_by, scope)
  values (v_org, trim(p_label), private.token_hash(v_token), right(v_token, 4), '00000000-0000-0000-0000-00000000a125', auth.uid(), p_scope)
  returning id into v_id;
  perform private.audit(v_org, 'agent_token.create', 'agent_token', v_id, jsonb_build_object('label', p_label, 'scope', p_scope));
  return jsonb_build_object('id', v_id, 'token', v_token);
end $$;

-- ---------- Go-live checklist (owner) ----------
create or replace function public.go_live_checklist() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := private.current_org_id(); s public.comm_settings; v jsonb := '[]'::jsonb;
  n_branches int; n_transfer int; n_tpl int; n_tpl_provider int;
  t_mira timestamptz; t_wa timestamptz; t_auto timestamptz;
begin
  perform private.require_role('owner');
  select * into s from public.comm_settings where org_id = v_org;
  select count(*) into n_branches from public.branches where org_id = v_org and active and not is_demo_location;
  select count(*) into n_transfer from public.branch_profiles p join public.branches b on b.id = p.branch_id
   where b.org_id = v_org and b.active and not b.is_demo_location and p.transfer_phone is not null;
  select count(*), count(*) filter (where provider_name is not null) into n_tpl, n_tpl_provider
    from public.wa_templates where org_id = v_org and status = 'approved';
  select max(last_used_at) filter (where scope = 'mira'), max(last_used_at) filter (where scope = 'whatsapp'),
         max(last_used_at) filter (where scope = 'automation')
    into t_mira, t_wa, t_auto from public.agent_tokens where org_id = v_org and active;
  v := jsonb_build_array(
    jsonb_build_object('key', 'central_number', 'label', 'Central number entered', 'done', s.central_number is not null,
      'detail', coalesce('Number ' || s.central_number, 'Enter it once Exotel gives you the number')),
    jsonb_build_object('key', 'transfer', 'label', 'Hand-over mobile for every branch', 'done', n_transfer >= n_branches,
      'detail', n_transfer || ' of ' || n_branches || ' branches'),
    jsonb_build_object('key', 'mira', 'label', 'MIRA connected and tested', 'done', coalesce(t_mira is not null, false),
      'detail', coalesce('Last used ' || to_char(t_mira at time zone 'Asia/Kolkata', 'DD Mon HH24:MI'), 'No calls yet')),
    jsonb_build_object('key', 'templates', 'label', 'Templates approved by Meta (provider name entered)', 'done', n_tpl > 0 and n_tpl_provider = n_tpl,
      'detail', n_tpl_provider || ' of ' || n_tpl || ' approved templates'),
    jsonb_build_object('key', 'whatsapp', 'label', 'WhatsApp provider connected (n8n)', 'done', coalesce(t_wa > now() - interval '7 days', false),
      'detail', coalesce('Last message ' || to_char(t_wa at time zone 'Asia/Kolkata', 'DD Mon HH24:MI'), 'Nothing received yet')),
    jsonb_build_object('key', 'automation', 'label', 'n8n automations running', 'done', coalesce(t_auto > now() - interval '2 days', false),
      'detail', coalesce('Last run ' || to_char(t_auto at time zone 'Asia/Kolkata', 'DD Mon HH24:MI'), 'Not yet')),
    jsonb_build_object('key', 'approval', 'label', 'Owner''s written approval and compliance review', 'done', coalesce(s.live_communications_enabled, false),
      'detail', case when s.live_communications_enabled then 'Live' else 'Switches stay off until then' end));
  return jsonb_build_object('items', v, 'ready', not exists (
    select 1 from jsonb_array_elements(v) x where x->>'key' <> 'approval' and not coalesce((x->>'done')::boolean, false)),
    'central_number', s.central_number, 'ai_answer_mode', s.ai_answer_mode, 'ring_seconds', s.ring_seconds);
end $$;

-- ---------- Access ----------
revoke all on function private.wa_queue_core(uuid, boolean), private.spend_core(uuid, uuid, date, numeric, int, int, text),
  private.spend_rows(uuid, jsonb, text) from public, anon, authenticated;
revoke all on function public.automation_run(text, text, jsonb) from public;
grant execute on function public.automation_run(text, text, jsonb) to anon, authenticated;
revoke all on function public.set_central_line(text, text, int), public.set_transfer_phone(uuid, text), public.go_live_checklist()
  from public, anon;
grant execute on function public.set_central_line(text, text, int), public.set_transfer_phone(uuid, text), public.go_live_checklist()
  to authenticated;
