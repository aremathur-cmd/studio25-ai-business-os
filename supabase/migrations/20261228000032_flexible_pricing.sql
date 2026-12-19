-- =====================================================================
-- Flexible pricing: how Studio 25's real menu is priced.
--   fixed    : the menu price is the charge (threading, waxing, facials)
--   from     : "base price"; the stylist raises it for length, texture or thickness (hair, chemical, colour)
--   per_unit : price per unit, e.g. highlighting at ₹350 per foil; the stylist enters the number of foils
-- Senior and junior artist prices are separate services (one row each), so no extra column is needed.
-- Every service entry now keeps its quantity and the menu price at the time (list_amount).
-- A manager may approve below the menu price only with a written reason.
-- =====================================================================

alter table public.services
  add column if not exists price_type text not null default 'fixed',
  add column if not exists unit_label text;
alter table public.services drop constraint if exists services_price_type_check;
alter table public.services add constraint services_price_type_check
  check (price_type in ('fixed', 'from', 'per_unit'));
alter table public.services drop constraint if exists services_unit_label_check;
alter table public.services add constraint services_unit_label_check
  check ((price_type = 'per_unit') = (nullif(trim(unit_label), '') is not null));

alter table public.service_entries
  add column if not exists quantity    numeric(8,2) not null default 1,
  add column if not exists list_amount numeric(12,2);
alter table public.service_entries drop constraint if exists service_entries_quantity_check;
alter table public.service_entries add constraint service_entries_quantity_check check (quantity > 0 and quantity <= 200);

-- Existing entries: the menu price is unknown in hindsight, so it stays empty (no below-menu warning on old work).

-- Demo menu: colour and chemical work is priced "from" (matches the real menu's "base price" wording).
update public.services s set price_type = 'from'
  from public.service_categories c
 where c.id = s.category_id and (c.code = 'COLOUR' or s.code in ('SMT', 'KER', 'BTX'));

-- ---------------------------------------------------------------------
-- complete_service: adds the quantity; works out the menu price.
-- ---------------------------------------------------------------------
drop function if exists public.complete_service(uuid, numeric, uuid, text, uuid, text, jsonb, text);

create or replace function public.complete_service(
  p_service uuid, p_amount numeric, p_visit uuid default null, p_customer_phone text default null,
  p_performed_by uuid default null, p_variant text default 'standard', p_lines jsonb default null,
  p_client_key text default null, p_quantity numeric default 1
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := private.current_org_id(); v_role text := private.current_app_role()::text;
  v_emp uuid := private.current_employee_id(); v_branch uuid; v_customer uuid; v_entry uuid;
  v_performer uuid; v_cons public.service_consumptions; vis public.customer_visits;
  sv public.services; v_qty numeric := coalesce(p_quantity, 1); v_list numeric;
begin
  perform private.require_role('employee', 'manager', 'owner');
  if p_client_key is not null and length(p_client_key) not between 8 and 120 then
    raise exception 'Invalid submission key';
  end if;
  if p_client_key is not null then
    select id into v_entry from public.service_entries where org_id = v_org and client_key = p_client_key;
    if v_entry is not null then
      select * into v_cons from public.service_consumptions where service_entry_id = v_entry;
      return jsonb_build_object('entry_id', v_entry, 'consumption_id', v_cons.id, 'material_cost', v_cons.actual_cost,
                                'flagged', v_cons.flagged, 'replay', true);
    end if;
  end if;

  select * into sv from public.services where id = p_service and org_id = v_org and active;
  if not found then raise exception 'Choose a service from the menu'; end if;
  if sv.price_type = 'per_unit' then
    if v_qty <> trunc(v_qty) or v_qty < 1 or v_qty > 200 then
      raise exception 'Enter the number of % (1 to 200)', sv.unit_label || 's';
    end if;
  else
    v_qty := 1;
  end if;
  v_list := round(sv.base_price * v_qty, 2);

  if p_amount is null or p_amount < 0 or p_amount > 500000 then raise exception 'Enter a valid amount'; end if;

  if p_visit is not null then
    select * into vis from public.customer_visits where id = p_visit and org_id = v_org;
    if not found then raise exception 'That visit was not found'; end if;
    v_branch := vis.branch_id; v_customer := vis.customer_id;
  else
    select id into v_customer from public.customers where org_id = v_org and phone = p_customer_phone;
    if v_customer is null then raise exception 'No customer with that mobile number. Ask reception to check them in first.'; end if;
    select branch_id into v_branch from public.user_branch_access where user_id = auth.uid() order by branch_id limit 1;
  end if;
  perform private.require_branch(v_branch);

  v_performer := case when v_role = 'employee' then v_emp else coalesce(p_performed_by, v_emp) end;
  if v_performer is null then raise exception 'Choose who performed the service'; end if;
  if not exists (select 1 from public.employees where id = v_performer and branch_id = v_branch and active) and v_role = 'employee' then
    raise exception 'You can only log services at your own branch';
  end if;

  insert into public.service_entries (org_id, branch_id, visit_id, customer_id, service_id, performed_by, logged_by,
                                      proposed_amount, client_key, quantity, list_amount)
  values (v_org, v_branch, p_visit, v_customer, p_service, v_performer, auth.uid(), round(p_amount, 2), p_client_key,
          v_qty, v_list)
  returning id into v_entry;

  perform private.record_consumption(v_entry, p_variant, p_lines);
  select * into v_cons from public.service_consumptions where service_entry_id = v_entry;
  perform private.audit(v_org, 'service.completed', 'service_entry', v_entry,
    jsonb_build_object('material_cost', v_cons.actual_cost, 'variance_pct', v_cons.variance_pct, 'variant', v_cons.variant,
                       'quantity', v_qty, 'list_amount', v_list, 'proposed', round(p_amount, 2)));
  return jsonb_build_object('entry_id', v_entry, 'consumption_id', v_cons.id, 'material_cost', v_cons.actual_cost,
                            'flagged', v_cons.flagged, 'replay', false, 'list_amount', v_list,
                            'below_menu', round(p_amount, 2) < v_list);
end $$;

-- ---------------------------------------------------------------------
-- review_service_entry: approving below the menu price needs a reason.
-- ---------------------------------------------------------------------
create or replace function public.review_service_entry(
  p_entry_id        uuid,
  p_decision        public.entry_status,
  p_approved_amount numeric default null,
  p_note            text    default null
) returns public.service_entries
language plpgsql security definer set search_path = public as $$
declare
  r public.service_entries; v_amount numeric;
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

  v_amount := round(coalesce(p_approved_amount, r.proposed_amount), 2);
  if p_decision = 'approved' and r.list_amount is not null and v_amount < r.list_amount
     and nullif(trim(p_note), '') is null then
    raise exception 'The charge is below the menu price (₹%). Add the reason, e.g. a discount', r.list_amount;
  end if;

  update public.service_entries
     set status          = p_decision,
         approved_amount = case when p_decision = 'approved' then v_amount end,
         reviewed_by     = auth.uid(),
         reviewed_at     = now(),
         review_note     = nullif(trim(p_note), '')
   where id = p_entry_id
  returning * into r;

  perform private.audit(r.org_id, 'service_entry.' || p_decision, 'service_entries', r.id,
          jsonb_build_object('proposed', r.proposed_amount, 'approved', r.approved_amount, 'list', r.list_amount,
                             'note', r.review_note));
  return r;
end;
$$;

-- ---------------------------------------------------------------------
-- set_service_price: owner changes a menu price and how it is charged.
-- Past entries keep the menu price they were logged at.
-- ---------------------------------------------------------------------
create or replace function public.set_service_price(
  p_service uuid, p_price numeric, p_price_type text default null, p_unit_label text default null
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare sv public.services; v_type text; v_unit text;
begin
  perform private.require_role('owner');
  select * into sv from public.services where id = p_service and org_id = private.current_org_id() for update;
  if not found then raise exception 'Service not found'; end if;
  if p_price is null or p_price < 0 or p_price > 500000 then raise exception 'Enter a valid price'; end if;
  v_type := coalesce(p_price_type, sv.price_type);
  if v_type not in ('fixed', 'from', 'per_unit') then raise exception 'Choose fixed, from or per unit'; end if;
  v_unit := case when v_type = 'per_unit' then coalesce(nullif(trim(p_unit_label), ''), sv.unit_label) end;
  if v_type = 'per_unit' and v_unit is null then raise exception 'Say what one unit is, e.g. foil'; end if;

  update public.services set base_price = round(p_price, 2), price_type = v_type, unit_label = v_unit
   where id = p_service;
  perform private.audit(sv.org_id, 'service.price_changed', 'services', p_service,
    jsonb_build_object('from', jsonb_build_object('price', sv.base_price, 'type', sv.price_type, 'unit', sv.unit_label),
                       'to',   jsonb_build_object('price', round(p_price, 2), 'type', v_type, 'unit', v_unit)));
  return jsonb_build_object('id', p_service, 'price', round(p_price, 2), 'price_type', v_type, 'unit_label', v_unit);
end $$;

revoke all on function
  public.complete_service(uuid, numeric, uuid, text, uuid, text, jsonb, text, numeric),
  public.set_service_price(uuid, numeric, text, text)
  from public, anon;
grant execute on function
  public.complete_service(uuid, numeric, uuid, text, uuid, text, jsonb, text, numeric),
  public.set_service_price(uuid, numeric, text, text)
  to authenticated;
