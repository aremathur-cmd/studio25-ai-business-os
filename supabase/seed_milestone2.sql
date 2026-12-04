-- =====================================================================
-- Demo data for customer visits and the compensation master (SYNTHETIC)
-- Salaries are the illustrative figures from blueprint section 9, not
-- actual Studio 25 salaries or validated minimum-wage rates.
-- =====================================================================

insert into public.salary_structures (org_id, designation_id, monthly_fixed, effective_from, note)
select d.org_id, d.id, v.salary, date '2026-04-01', 'Demo compensation master (blueprint s.9)'
  from (values ('MGR', 40000), ('SHS', 30000), ('HS', 22000), ('JS', 15000), ('BEA', 20000),
               ('MUA', 28000), ('NT', 22000), ('REC', 18000), ('SUP', 12000)) as v(code, salary)
  join public.designations d on d.code = v.code and d.org_id = '00000000-0000-0000-0000-000000000025'
on conflict (designation_id, effective_from) do nothing;

-- Three customers checked in at each branch right now, waiting for services
insert into public.customer_visits (org_id, branch_id, customer_id, opened_at)
select b.org_id, b.id, c.id, now() - (g * interval '25 minutes')
  from public.branches b
 cross join generate_series(1, 3) as g
  join public.customers c
    on c.org_id = b.org_id
   and c.customer_code = 'C' || lpad((100 + g * 7 + (substring(b.code from 5)::int) * 31)::text, 5, '0')
 where b.org_id = '00000000-0000-0000-0000-000000000025'
   and not exists (select 1 from public.customer_visits v
                    where v.branch_id = b.id and v.customer_id = c.id and v.status = 'open');

select (select count(*) from public.salary_structures) as salary_rows,
       (select count(*) from public.customer_visits where status = 'open') as open_visits;
