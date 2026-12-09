-- Check-in details: WhatsApp / marketing consent and "How did you hear about us?" captured at the desk.
-- Ticked boxes record consent; unticked boxes record nothing (they never withdraw an earlier yes).
-- For a first-time customer, the answer becomes the customer's lead source and, if no enquiry is already
-- open for that phone, a 'visited' lead so the first paid invoice is attributed to that source.

create or replace function public.record_check_in_details(p_visit uuid, p_whatsapp boolean, p_marketing boolean, p_heard_from text default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_org   uuid := private.current_org_id();
  vis     public.customer_visits;
  c       public.customers;
  v_src   text := nullif(trim(coalesce(p_heard_from, '')), '');
  v_name  text;
  v_new   boolean;
  v_lead  uuid;
  v_r     jsonb;
  v_chans text[] := array[]::text[];
begin
  perform private.require_role('manager', 'owner', 'receptionist');
  select * into vis from public.customer_visits where id = p_visit and org_id = v_org;
  if not found then raise exception 'Visit not found'; end if;
  perform private.require_branch(vis.branch_id);
  select * into c from public.customers where id = vis.customer_id;

  if coalesce(p_whatsapp, false) or coalesce(p_marketing, false) then v_chans := array_append(v_chans, 'whatsapp'); end if;
  if coalesce(p_marketing, false) then v_chans := array_append(v_chans, 'marketing'); end if;
  if array_length(v_chans, 1) > 0 and c.phone ~ '^[6-9][0-9]{9}$' then
    insert into public.communication_consents (org_id, phone, channel, granted, source, recorded_by)
    select v_org, c.phone, ch, true, 'check-in', auth.uid() from unnest(v_chans) ch
    on conflict (org_id, phone, channel) do update set granted = true, source = 'check-in', recorded_by = auth.uid(), recorded_at = now();
  end if;

  if v_src is not null then
    select name into v_name from public.lead_sources where org_id = v_org and code = v_src;
    if v_name is null then raise exception 'Unknown answer for "How did you hear about us?"'; end if;
    v_new := not exists (select 1 from public.invoices i where i.customer_id = c.id and i.status = 'paid');
    if v_new then
      update public.customers set lead_source = v_name where id = c.id;
      select id into v_lead from public.leads where org_id = v_org and phone = c.phone and private.lead_open(stage)
       order by created_at desc limit 1;
      if v_lead is null and c.phone ~ '^[6-9][0-9]{9}$' then
        begin
          v_r := public.create_lead(jsonb_build_object('full_name', coalesce(nullif(trim(c.full_name), ''), 'Walk-in customer'),
                   'phone', c.phone, 'branch_id', vis.branch_id, 'source_code', v_src, 'note', 'Walk-in check-in',
                   'client_key', 'checkin:' || vis.id));
          v_lead := (v_r->>'id')::uuid;
          update public.leads set stage = 'visited', customer_id = c.id, next_action = null, next_action_at = null, updated_at = now()
           where id = v_lead and stage = 'new';
          update public.followup_tasks set status = 'cancelled', outcome = 'Customer already in the salon'
           where lead_id = v_lead and status = 'open';
        exception when others then v_lead := null;  -- consent and source are still kept
        end;
      end if;
    end if;
  end if;

  perform private.audit(v_org, 'visit.check_in_details', 'customer_visits', vis.id,
          jsonb_build_object('consents', v_chans, 'heard_from', v_src, 'lead', v_lead));
  return jsonb_build_object('consents', to_jsonb(v_chans), 'heard_from', v_src, 'lead_id', v_lead);
end $$;

revoke all on function public.record_check_in_details(uuid, boolean, boolean, text) from public, anon;
grant execute on function public.record_check_in_details(uuid, boolean, boolean, text) to authenticated;
