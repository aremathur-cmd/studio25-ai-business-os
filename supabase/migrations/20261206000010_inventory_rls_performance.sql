-- =====================================================================
-- Faster row-level security for the large inventory tables.
-- The first policies called has_branch_access() and current_app_role()
-- once per row; with ~63,000 ledger rows the owner's overview exceeded
-- the API statement timeout. The caller's branches and role are now
-- worked out once per query (wrapped in a sub-select) and compared with
-- each row. Who can see what is unchanged.
-- =====================================================================

create or replace function private.accessible_branch_ids() returns uuid[]
language sql stable security definer set search_path = public as $$
  select coalesce(array_agg(b.id), '{}')
    from public.profiles p
    join public.branches b on b.org_id = p.org_id
   where p.id = auth.uid()
     and (p.role in ('owner', 'accountant')
          or exists (select 1 from public.user_branch_access u where u.user_id = p.id and u.branch_id = b.id))
$$;
revoke all on function private.accessible_branch_ids() from public, anon;
grant execute on function private.accessible_branch_ids() to authenticated;

alter policy batches_read on public.stock_batches
  using (branch_id = any ((select private.accessible_branch_ids())::uuid[]));

alter policy movements_read on public.stock_movements
  using (branch_id = any ((select private.accessible_branch_ids())::uuid[])
         and (select private.current_app_role()) <> 'employee');

alter policy consumption_read on public.service_consumptions
  using (org_id = (select private.current_org_id()) and (
    performed_by = (select private.current_employee_id())
    or ((select private.current_app_role()) <> 'employee' and branch_id = any ((select private.accessible_branch_ids())::uuid[]))));

alter policy consumption_line_read on public.service_consumption_lines
  using (consumption_id in (select c.id from public.service_consumptions c));

alter policy wastage_read on public.wastage_records
  using (branch_id = any ((select private.accessible_branch_ids())::uuid[]) and (select private.current_app_role()) <> 'employee');

alter policy retail_read on public.retail_sales
  using (branch_id = any ((select private.accessible_branch_ids())::uuid[]) and (select private.current_app_role()) <> 'employee');

alter policy audit_doc_read on public.stock_audits
  using (branch_id = any ((select private.accessible_branch_ids())::uuid[])
         and (select private.current_app_role()) in ('owner', 'manager', 'accountant'));

alter policy transfer_read on public.stock_transfers
  using (org_id = (select private.current_org_id()) and (select private.current_app_role()) in ('owner', 'manager', 'accountant')
         and (from_branch = any ((select private.accessible_branch_ids())::uuid[]) or to_branch = any ((select private.accessible_branch_ids())::uuid[])));

alter policy requisition_read on public.purchase_requisitions
  using (branch_id = any ((select private.accessible_branch_ids())::uuid[])
         and (select private.current_app_role()) in ('owner', 'manager', 'accountant'));

alter policy po_read on public.purchase_orders
  using (branch_id = any ((select private.accessible_branch_ids())::uuid[])
         and (select private.current_app_role()) in ('owner', 'manager', 'accountant'));

alter policy po_line_read on public.purchase_order_lines
  using (po_id in (select o.id from public.purchase_orders o));

alter policy grn_read on public.goods_receipts
  using (branch_id = any ((select private.accessible_branch_ids())::uuid[])
         and (select private.current_app_role()) in ('owner', 'manager', 'accountant'));

alter policy grn_line_read on public.goods_receipt_lines
  using (grn_id in (select g.id from public.goods_receipts g));

alter policy requisition_line_read on public.purchase_requisition_lines
  using (requisition_id in (select r.id from public.purchase_requisitions r));

alter policy transfer_line_read on public.stock_transfer_lines
  using (transfer_id in (select t.id from public.stock_transfers t));

alter policy audit_line_read on public.stock_audit_lines
  using (audit_id in (select a.id from public.stock_audits a));

alter policy supplier_invoice_read on public.supplier_invoices
  using (org_id = (select private.current_org_id()) and (select private.current_app_role()) in ('owner', 'accountant'));

create index if not exists service_consumptions_performer_idx on public.service_consumptions (performed_by);
create index if not exists stock_movements_type_date_idx on public.stock_movements (movement_type, business_date);

-- Same treatment for the busy Milestone 1–2 tables (identical access rules)
alter policy entry_read on public.service_entries
  using (org_id = (select private.current_org_id()) and (
    performed_by = (select private.current_employee_id())
    or ((select private.current_app_role()) <> 'employee' and branch_id = any ((select private.accessible_branch_ids())::uuid[]))));
alter policy visit_read on public.customer_visits
  using (org_id = (select private.current_org_id()) and branch_id = any ((select private.accessible_branch_ids())::uuid[]));
alter policy employee_read on public.employees
  using (org_id = (select private.current_org_id()) and (
    id = (select private.current_employee_id())
    or ((select private.current_app_role()) <> 'employee' and branch_id = any ((select private.accessible_branch_ids())::uuid[]))));
alter policy payment_read on public.payments
  using (org_id = (select private.current_org_id()) and (select private.current_app_role()) <> 'employee'
         and branch_id = any ((select private.accessible_branch_ids())::uuid[]));
alter policy closing_read on public.daily_closings
  using (org_id = (select private.current_org_id()) and (select private.current_app_role()) <> 'employee'
         and branch_id = any ((select private.accessible_branch_ids())::uuid[]));
alter policy invoice_read on public.invoices
  using (org_id = (select private.current_org_id()) and (select private.current_app_role()) <> 'employee'
         and branch_id = any ((select private.accessible_branch_ids())::uuid[]));
alter policy invoice_item_read on public.invoice_items
  using (invoice_id in (select i.id from public.invoices i));
alter policy customer_read on public.customers
  using (org_id = (select private.current_org_id()));
alter policy stock_read on public.branch_stock
  using (branch_id = any ((select private.accessible_branch_ids())::uuid[]));
