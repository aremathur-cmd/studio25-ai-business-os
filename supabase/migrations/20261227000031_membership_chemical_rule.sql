-- =====================================================================
-- Membership rule: chemical services (all hair colour, smoothening / keratin / botox, bond repair) can be paid
-- from a membership only if its plan covers them. Only VIP (₹25,000) does.
-- =====================================================================

alter table public.services add column if not exists is_chemical boolean not null default false;
update public.services s set is_chemical = true
  from public.service_categories sc
 where sc.id = s.category_id and (sc.code = 'COLOUR' or s.code in ('SMT', 'KER', 'BTX', 'OLP'));

alter table public.membership_plans add column if not exists covers_chemical boolean not null default false;
update public.membership_plans set covers_chemical = (code = 'VIP');

create or replace function public.redeem_membership(p_invoice uuid, p_membership uuid, p_amount numeric) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_org uuid := private.current_org_id(); v_today date := private.ist_date(now()); inv public.invoices; m public.customer_memberships;
  v_amt numeric := round(coalesce(p_amount, 0), 2); pay public.payments; v_sale_status text;
  v_covers boolean; v_plan text; v_chem numeric; v_used_basic numeric; v_basic_room numeric;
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
  -- Chemical services (colour, smoothening / keratin / botox, bond repair) can only be paid from plans that cover them (VIP)
  select covers_chemical, name into v_covers, v_plan from public.membership_plans where id = m.plan_id;
  if not v_covers then
    select coalesce(sum(ii.amount), 0) into v_chem
      from public.invoice_items ii join public.service_entries se on se.id = ii.service_entry_id join public.services s on s.id = se.service_id
     where ii.invoice_id = inv.id and s.is_chemical;
    select coalesce(sum(p.amount), 0) into v_used_basic
      from public.payments p join public.customer_memberships cm on cm.id = p.redeemed_from join public.membership_plans pl on pl.id = cm.plan_id
     where p.invoice_id = inv.id and p.status <> 'exception' and not pl.covers_chemical;
    v_basic_room := greatest(inv.total - v_chem - v_used_basic, 0);
    if v_basic_room = 0 then
      raise exception 'The % membership does not cover colour and chemical treatments. Only the VIP membership does', v_plan;
    end if;
    if v_amt > v_basic_room then
      raise exception 'The % membership can pay up to % of this bill; colour and chemical treatments need VIP or another payment', v_plan, v_basic_room;
    end if;
  end if;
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
