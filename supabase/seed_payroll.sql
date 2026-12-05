-- Milestone 4 demo data: weekly offs, incentive schemes, attendance and leave from 1 Nov 2026 to today,
-- two salary advances, and the November 2026 payroll taken through the real workflow
-- (calculated by the accountant, verified by each branch, verified by the accountant, approved by the owner).
-- Run once, after migration 11. Deterministic: the same data gives the same result.
do $seed$
declare
  v_org   uuid := '00000000-0000-0000-0000-000000000025';
  v_owner uuid := (select id from public.profiles where org_id = '00000000-0000-0000-0000-000000000025' and role = 'owner' order by id limit 1);
  v_acct  uuid := (select id from public.profiles where org_id = '00000000-0000-0000-0000-000000000025' and role = 'accountant' order by id limit 1);
  v_today date := private.ist_date(now());
  v_from  date := date '2026-11-01';
  r_emp record; v_day date; v_h numeric; v_in timestamptz; v_late int; v_lr uuid; v_run jsonb; b record; v_mgr uuid;
begin
  if exists (select 1 from public.attendance where org_id = v_org) then raise exception 'Payroll demo data is already loaded'; end if;
  if v_owner is null then raise exception 'Create the demo owner first'; end if;

  -- Weekly off: the weekday (Mon–Fri) on which each person did the fewest services
  update public.employees upd set weekly_off = x.dow
    from (select em.id,
                 (select g.dow from generate_series(1, 5) g(dow)
                   order by (select count(*) from public.service_entries se
                              where se.performed_by = em.id and extract(dow from se.performed_at at time zone 'Asia/Kolkata') = g.dow),
                            md5(em.id::text || g.dow) limit 1) as dow
            from public.employees em where em.org_id = v_org) x
   where x.id = upd.id;

  -- Incentive schemes from November 2026, chosen per role (slabs for some, flat rates for others)
  perform set_config('request.jwt.claim.sub', v_owner::text, true);
  perform public.save_incentive_scheme(d.id, date '2026-11-01', x.basis, x.scope, x.flat, x.cats, x.retail, x.target, x.perf, x.att, 2, x.slabs, x.note)
     from public.designations d
     join (values
       ('MGR', 'slab', 'branch', 0, null::text[], 0, 0, 0, 0,
        '[{"from":0,"to":200000,"rate_pct":0},{"from":200000,"to":400000,"rate_pct":1},{"from":400000,"to":null,"rate_pct":1.5}]'::jsonb,
        'Branch achievement: progressive on the branch''s verified service revenue'),
       ('SHS', 'slab', 'own', 0, null, 5, 100000, 1000, 0,
        '[{"from":0,"to":60000,"rate_pct":0},{"from":60000,"to":100000,"rate_pct":5},{"from":100000,"to":null,"rate_pct":8}]',
        'Progressive slabs on own verified service revenue'),
       ('HS', 'slab', 'own', 0, null, 5, 80000, 750, 0,
        '[{"from":0,"to":50000,"rate_pct":0},{"from":50000,"to":80000,"rate_pct":4},{"from":80000,"to":null,"rate_pct":7}]',
        'Progressive slabs on own verified service revenue'),
       ('JS', 'flat', 'own', 3, array['HAIR'], 3, 0, 0, 500, null, 'Flat rate on hair services'),
       ('BEA', 'flat', 'own', 5, array['SKIN', 'WAX', 'HAND', 'AYUR'], 5, 25000, 500, 500, null, 'Flat rate on beauty services'),
       ('MUA', 'slab', 'own', 0, array['MAKEUP'], 0, 0, 0, 0,
        '[{"from":0,"to":50000,"rate_pct":0},{"from":50000,"to":150000,"rate_pct":6},{"from":150000,"to":null,"rate_pct":10}]',
        'Progressive slabs on makeup and bridal'),
       ('NT', 'flat', 'own', 6, array['NAILS', 'LASH'], 5, 0, 0, 500, null, 'Flat rate on nails and lashes'),
       ('REC', 'none', 'own', 0, null, 3, 0, 0, 500, null, 'Retail commission and attendance bonus'),
       ('SUP', 'none', 'own', 0, null, 0, 0, 0, 1000, null, 'Attendance bonus')
     ) x(code, basis, scope, flat, cats, retail, target, perf, att, slabs, note) on x.code = d.code
    where d.org_id = v_org;

  -- Attendance from 1 Nov to today. Anyone who did a service that day was present.
  for r_emp in select em.* from public.employees em where em.org_id = v_org and em.active order by em.employee_code loop
    v_day := v_from;
    while v_day <= v_today loop
      v_h := ('x' || substr(md5(r_emp.id::text || v_day::text || 'att'), 1, 8))::bit(32)::bigint / 4294967296.0;
      if exists (select 1 from public.service_entries se where se.performed_by = r_emp.id
                  and private.ist_date(se.performed_at) = v_day)
         or (extract(dow from v_day) <> r_emp.weekly_off and v_h >= 0.06) then
        v_in := (v_day + time '09:35')::timestamp at time zone 'Asia/Kolkata'
                + ((('x' || substr(md5(r_emp.id::text || v_day::text || 'in'), 1, 8))::bit(32)::bigint / 4294967296.0) * 38) * interval '1 minute';
        if (('x' || substr(md5(r_emp.id::text || v_day::text || 'late'), 1, 8))::bit(32)::bigint / 4294967296.0) < 0.06 then
          v_in := v_in + interval '30 minutes';
        end if;
        v_in := least(v_in, coalesce((select min(se.performed_at) from public.service_entries se
                                        where se.performed_by = r_emp.id and private.ist_date(se.performed_at) = v_day) - interval '10 minutes', v_in));
        v_late := greatest(0, floor(extract(epoch from v_in - (v_day + time '10:00')::timestamp at time zone 'Asia/Kolkata') / 60))::int;
        insert into public.attendance (org_id, branch_id, employee_id, work_date, status, clock_in, clock_out, late_minutes, source, marked_by, updated_at)
        values (v_org, r_emp.branch_id, r_emp.id, v_day, 'present', v_in,
                case when v_day < v_today or v_h > 0.3 then (v_day + time '20:05')::timestamp at time zone 'Asia/Kolkata'
                       + (v_h * 70) * interval '1 minute' end,
                v_late, 'self', v_owner, v_in);
      elsif extract(dow from v_day) <> r_emp.weekly_off then
        -- The 6% not present: approved casual leave, sick leave, or absent
        if v_h < 0.03 then
          insert into public.leave_requests (org_id, branch_id, employee_id, leave_type, from_date, to_date, days, reason, status,
                                             requested_by, requested_at, reviewed_by, reviewed_at)
          values (v_org, r_emp.branch_id, r_emp.id, 'casual', v_day, v_day, 1, 'Family function', 'approved', v_owner,
                  (v_day - 3 + time '18:00')::timestamp at time zone 'Asia/Kolkata', v_owner, (v_day - 2 + time '11:00')::timestamp at time zone 'Asia/Kolkata');
          insert into public.attendance (org_id, branch_id, employee_id, work_date, status, source, note, marked_by, updated_at)
          values (v_org, r_emp.branch_id, r_emp.id, v_day, 'paid_leave', 'leave', 'Casual leave', v_owner, (v_day - 2 + time '11:00')::timestamp at time zone 'Asia/Kolkata');
        elsif v_h < 0.045 then
          insert into public.leave_requests (org_id, branch_id, employee_id, leave_type, from_date, to_date, days, reason, status,
                                             requested_by, requested_at, reviewed_by, reviewed_at)
          values (v_org, r_emp.branch_id, r_emp.id, 'sick', v_day, v_day, 1, 'Fever', 'approved', v_owner,
                  (v_day + time '08:30')::timestamp at time zone 'Asia/Kolkata', v_owner, (v_day + time '10:00')::timestamp at time zone 'Asia/Kolkata');
          insert into public.attendance (org_id, branch_id, employee_id, work_date, status, source, note, marked_by, updated_at)
          values (v_org, r_emp.branch_id, r_emp.id, v_day, 'paid_leave', 'leave', 'Sick leave', v_owner, (v_day + time '10:00')::timestamp at time zone 'Asia/Kolkata');
        else
          insert into public.attendance (org_id, branch_id, employee_id, work_date, status, source, note, marked_by, updated_at)
          values (v_org, r_emp.branch_id, r_emp.id, v_day, 'absent', 'manager', 'Did not report', v_owner, (v_day + time '21:00')::timestamp at time zone 'Asia/Kolkata');
        end if;
      end if;
      v_day := v_day + 1;
    end loop;
  end loop;

  -- Salary advances, recovered through payroll
  insert into public.salary_advances (org_id, employee_id, amount, monthly_recovery, given_on, note, created_by, created_at)
  select v_org, id, x.amt, x.rec, date '2026-11-10', x.note, v_owner, timestamptz '2026-11-10 12:00+05:30'
    from public.employees join (values ('S25-002-E04', 6000, 2000, 'Festival advance'), ('S25-004-E09', 10000, 2500, 'Medical expenses at home'))
         x(code, amt, rec, note) on x.code = employee_code
   where org_id = v_org;

  -- November payroll through the workflow
  if v_acct is not null then
    perform set_config('request.jwt.claim.sub', v_acct::text, true);
    v_run := public.calculate_payroll(date '2026-11-01');
    for b in select branch_id from public.payroll_run_branches where run_id = (v_run->>'id')::uuid loop
      select p.id into v_mgr from public.profiles p join public.user_branch_access u on u.user_id = p.id
       where p.role = 'manager' and u.branch_id = b.branch_id order by p.id limit 1;
      perform set_config('request.jwt.claim.sub', coalesce(v_mgr, v_owner)::text, true);
      perform public.verify_payroll_branch((v_run->>'id')::uuid, b.branch_id, 'Attendance and services checked');
    end loop;
    perform set_config('request.jwt.claim.sub', v_acct::text, true);
    perform public.verify_payroll_run((v_run->>'id')::uuid, 'Register checked against attendance and verified collections');
    perform set_config('request.jwt.claim.sub', v_owner::text, true);
    perform public.approve_payroll_run((v_run->>'id')::uuid);
  end if;

  -- Open leave requests for the managers to decide
  perform set_config('request.jwt.claim.sub', v_owner::text, true);
  insert into public.leave_requests (org_id, branch_id, employee_id, leave_type, from_date, to_date, half_day, days, reason, requested_by)
  select v_org, branch_id, id, x.t, x.f, x.tt, x.half, x.days, x.reason, v_owner
    from public.employees join (values
      ('S25-002-E04', 'casual', v_today + 5, v_today + 5, false, 1.0, 'Cousin''s wedding'),
      ('S25-001-E09', 'casual', v_today + 9, v_today + 10, false, 2.0, 'Travelling home'),
      ('S25-003-E10', 'sick', v_today + 1, v_today + 1, true, 0.5, 'Dentist appointment in the morning')
    ) x(code, t, f, tt, half, days, reason) on x.code = employee_code
   where org_id = v_org;
  update public.leave_requests l set days = greatest(private.scheduled_days(l.employee_id, l.from_date, l.to_date), 1)
   where l.status = 'pending' and not l.half_day;

  perform set_config('request.jwt.claim.sub', '', true);
end $seed$;

select (select count(*) from public.attendance) as attendance_days,
       (select count(*) from public.leave_requests) as leave_requests,
       (select count(*) from public.incentive_schemes) as schemes,
       (select status || ' ' || run_no from public.payroll_runs order by period_month desc limit 1) as latest_run,
       (select totals from public.payroll_runs order by period_month desc limit 1) as totals;
