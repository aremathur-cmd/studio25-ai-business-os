# Milestone 4 — HR and payroll

## Database (migration 11)
`20261207000011_hr_payroll.sql`
- **Attendance**: one row per person per day (`present`, `half_day`, `absent`, `paid_leave`, `unpaid_leave`, `week_off`,
  `holiday`). Staff clock in and out themselves (`clock_in`, `clock_out`, late minutes against the shift start); managers
  mark or correct a day (`mark_attendance`). Days with no record fall back to the person's weekly off or a holiday;
  any other past day is *not marked* and counts as loss of pay until it is marked.
- **Leave**: casual, sick and unpaid requests with yearly entitlements (`payroll_settings`), overlap and balance checks.
  Approval by the branch manager or owner writes the days into attendance. Nobody approves their own leave.
- **Incentive schemes**, one per designation, versioned by month: progressive slabs (each rate applies only to the revenue
  inside its band) or a flat rate or none; own or whole-branch revenue; earning service categories; retail commission;
  a target bonus; an attendance bonus (full attendance and no more than *n* late days).
- **Payroll engine** (`private.payslip_calc`): fixed salary from the compensation master; loss of pay = fixed ÷ 26 per
  unpaid day; incentives only on **approved services whose invoice is paid and every payment verified** by month end,
  net of GST; a service is counted once (`incentive_items`); a payment verified after month end counts next month;
  a voided invoice reverses next month; advances recovered in instalments; PF and ESI are illustrative.
- **Workflow**: `calculate_payroll` (owner or accountant, after month end, months in order) → each branch manager
  checks attendance and incentive figures without seeing salaries (`payroll_branch_review`, `verify_payroll_branch`;
  refused while days are unmarked, leave is pending or attendance changed after calculation) → the accountant verifies
  (`verify_payroll_run`) → the owner approves (`approve_payroll_run`, recovers advances, locks the month) → paid with a
  bank reference. Approved months refuse attendance, leave and policy changes.
- **Access (RLS)**: owner and accountant see all payroll; an employee sees only their own attendance, leave, advances
  and approved payslips; managers see their branches' attendance and leave, never payslips of others.
- `profit_bridge` now deducts incentives from approved payroll.

## Screens
- `/employee/attendance` — clock in / out, the month, leave balance, requests.
- `/employee/incentives` — *My earnings*: provisional incentive with slab breakdown, payslips.
- `/manager/attendance` — mark a day, month register, leave approvals, branch payroll check.
- `/owner/payroll` — runs (register, approvals, accounting entry, CSV register and bank file), incentive schemes,
  salaries, rules, holidays, advances. Accountant uses the same page.
- `/payslip/[id]` — printable payslip.

## Demo data
`supabase/seed_payroll.sql`, run once after migration 11: weekly offs, schemes from November 2026 (slabs for managers,
senior stylists, stylists and makeup artists; flat rates for juniors, beauticians and nail technicians; attendance
bonus only for reception and support), attendance and leave from 1 November to today, two advances, and November's
payroll taken through the full workflow to **approved** (not yet paid). Three leave requests are left for managers.

## Tests
`tests/integration/payroll.test.sql` (60 checks) and `tests/unit/payroll.test.ts`.

## Not yet
Membership sales commission (memberships have no seller until Milestone 5); posting the payroll journal to ledgers
(Milestone 5); employer PF/ESI contributions; validated statutory rules.
