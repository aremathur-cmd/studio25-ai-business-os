-- Move RLS helper functions out of the public API schema so they cannot be
-- called directly via /rest/v1/rpc. Policies keep working (they reference functions by id).
create schema if not exists private;
revoke all on schema private from public, anon;
grant usage on schema private to authenticated;

alter function public.current_org_id()        set schema private;
alter function public.current_app_role()      set schema private;
alter function public.current_employee_id()   set schema private;
alter function public.has_branch_access(uuid) set schema private;
alter function public.validate_service_entry() set schema private;

revoke all on all functions in schema private from public, anon;
revoke execute on function private.validate_service_entry() from authenticated;
grant execute on function private.current_org_id(), private.current_app_role(),
                          private.current_employee_id(), private.has_branch_access(uuid) to authenticated;

-- Recreate functions whose bodies referenced the helpers by name
create or replace function public.review_service_entry(
  p_entry_id        uuid,
  p_decision        public.entry_status,
  p_approved_amount numeric default null,
  p_note            text    default null
) returns public.service_entries
language plpgsql security definer set search_path = public as $$
declare
  r public.service_entries;
begin
  if coalesce(private.current_app_role()::text, '') not in ('manager', 'owner') then
    raise exception 'Not authorised to review service entries' using errcode = '42501';
  end if;
  if p_decision not in ('approved', 'rejected') then
    raise exception 'Decision must be approved or rejected';
  end if;

  select * into r from public.service_entries where id = p_entry_id for update;
  if not found or r.org_id <> private.current_org_id() or not private.has_branch_access(r.branch_id) then
    raise exception 'Service entry not found';
  end if;
  if r.status <> 'pending' then
    raise exception 'This entry has already been reviewed';
  end if;
  if p_approved_amount is not null and p_approved_amount < 0 then
    raise exception 'Approved amount cannot be negative';
  end if;

  update public.service_entries
     set status          = p_decision,
         approved_amount = case when p_decision = 'approved'
                                then round(coalesce(p_approved_amount, r.proposed_amount), 2) end,
         reviewed_by     = auth.uid(),
         reviewed_at     = now(),
         review_note     = nullif(trim(p_note), '')
   where id = p_entry_id
  returning * into r;

  insert into public.audit_logs (org_id, actor, action, entity, entity_id, details)
  values (r.org_id, auth.uid(), 'service_entry.' || p_decision, 'service_entries', r.id,
          jsonb_build_object('proposed', r.proposed_amount, 'approved', r.approved_amount, 'note', r.review_note));

  return r;
end;
$$;

create or replace function public.branch_summary(p_from timestamptz, p_to timestamptz)
returns table (
  branch_id        uuid,
  branch_code      text,
  branch_name      text,
  approved_revenue numeric,
  approved_count   bigint,
  pending_count    bigint,
  pending_value    numeric,
  rejected_count   bigint
)
language sql stable security invoker set search_path = public as $$
  select b.id, b.code, b.name,
         coalesce(sum(se.approved_amount) filter (where se.status = 'approved'), 0),
         count(se.id) filter (where se.status = 'approved'),
         count(se.id) filter (where se.status = 'pending'),
         coalesce(sum(se.proposed_amount) filter (where se.status = 'pending'), 0),
         count(se.id) filter (where se.status = 'rejected')
    from public.branches b
    left join public.service_entries se
           on se.branch_id = b.id and se.performed_at >= p_from and se.performed_at < p_to
   where b.org_id = private.current_org_id() and private.has_branch_access(b.id)
   group by b.id, b.code, b.name
   order by b.code
$$;
