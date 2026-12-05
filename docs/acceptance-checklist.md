# Acceptance checklist (blueprint section 22)

"We will not consider the OS ready merely because its dashboards look good."

Status as of 5 December 2026. **Automated** = covered by `tests/integration/db-rules.test.sql` (30 checks), `tests/integration/inventory.test.sql` (96 checks) and `tests/integration/payroll.test.sql` (60 checks), all passing.

| # | Item | Status | How it is checked |
|---|---|---|---|
| 1 | Employee can log in and access only authorised records | ✅ Done | Automated: own entries only; no invoices, salaries or other branches |
| 2 | Employee can create a service entry | ✅ Done | Automated: entry against a customer visit; cannot log for a colleague |
| 3 | Manager can approve service charges and discounts | ✅ Done | Automated: approve with discount; reject needs a reason; other branches blocked |
| 4 | Multiple services can be consolidated into one invoice | ✅ Done | Automated: one invoice per visit; no double billing |
| 5 | Product consumption correctly reduces inventory | ✅ Done | Automated: standard and actual BOM deduction, weighted-average cost, no double deduction on resubmit, refused when stock is short, ledger = stock on hand |
| 6 | Duplicate payment references are rejected | ✅ Done | Automated: case- and space-insensitive, across branches, even after an exception |
| 7 | Gmail evidence can be matched to a simulated payment | ⏳ Gmail integration milestone | Manual verification screen is live now |
| 8 | Split payments reconcile correctly | ✅ Done | Automated: cash + UPI → paid; exception → partially paid |
| 9 | Membership redemption reduces available entitlement | ⏳ Milestone 5 | |
| 10 | Refunds correctly reverse relevant accounting and incentives | 🟡 Partial | Automated: a voided invoice reverses its incentive in the next payroll; accounting reversal in Milestone 5 |
| 11 | Manager can submit a reconciled day-end report | ✅ Done | Blocks unapproved / unbilled services; records cash count and variance |
| 12 | Owner can approve and lock the day-end report | ✅ Done | Return with reason, resubmit, approve; locked days refuse changes |
| 13 | Salary and incentives calculate according to configured policies | ✅ Done | Automated: progressive slabs and flat rates per role, versioned by month; only paid, verified services; each service counted once; loss of pay from attendance |
| 14 | Payroll approval generates correct salary statements | ✅ Done | Automated: branch check → accountant → owner; payslips add up; advances recovered; approved months locked; staff see only their own payslip |
| 15 | Stock transfers reconcile across both branches | ✅ Done | Automated: owner approval, sender dispatches (stock out), receiver receives (stock in), units converted |
| 16 | Accounting journal entries balance | ⏳ Milestone 5 | |
| 17 | Unauthorised users cannot access confidential salary data | ✅ Done | Automated: employees and managers see no salary rows |
| 18 | Marketing campaigns require owner approval | ⏳ Milestone 6 | |
| 19 | MIRA retrieves correct authorised business data | ⏳ Milestone 7 | |
| 20 | Backup and restoration procedures are tested | ⏳ Milestone 8 | |

**Done: 13 · Partial: 1 · Planned: 6**
