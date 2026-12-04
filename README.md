# Studio 25 AI Business OS

Mobile-first salon ERP for Studio 25 Salons.

- **Phase 1:** employee logs a service → manager approves → owner sees it in branch reporting.
- **Phase 2:** approved services → consolidated invoice → cash / UPI / card payments (split payments,
  duplicate UTR/RRN rejected) → payment verification → manager day-end with cash count → owner approves
  and the day is locked.

> Demo environment. Every name, phone number, price and transaction in the seed is synthetic.
> Do not load real customer, bank or payroll data into this project.

## What's in Phase 1

| Area | Delivered |
|---|---|
| Database | Organisation, 4 branches, 9 designations, 48 employees, 48 services in 9 categories, 2,500 customers, ~20,000 service entries over 6 months, today's pending queue |
| Security | Row-level security on every table. Employees see only their own records, managers only their branch, owner and accountant see all. Approvals can only happen through a controlled database function, which writes an audit log |
| Employee portal | Today / month stats, log a completed service (customer mobile + service + charge), status of own entries |
| Manager portal | Approval queue with discount adjustment and mandatory reject reason, team performance today, month KPIs |
| Owner command centre | Month-to-date revenue, average ticket, pending approvals, branch comparison, 6-month trend, drill-down to any branch queue |
| Accountant | Read-only revenue by branch |

Stack: Next.js 15 (App Router, TypeScript), Tailwind CSS 4, Supabase (Postgres + Auth), Vercel.

## Setup (about 20 minutes)

### 1. Supabase project
1. Create project `studio25-demo` (region: Mumbai if offered). Save the database password in a password manager.
2. **SQL Editor → New query** → paste and **Run** each file in `supabase/migrations/`, in order (`…0001_foundation.sql`, then `…0002_private_helpers.sql`).
3. New query → paste all of `supabase/seed.sql` → **Run** (takes a few seconds).
4. **Project Settings → API keys**: copy the Project URL, the **publishable** key, and the **secret** key.

### 2. Local app
```bash
git clone https://github.com/YOUR-USERNAME/studio25-ai-business-os.git
cd studio25-ai-business-os
# copy the files from this package into the folder, then:
npm install
cp .env.example .env.local      # fill in URL, publishable key, secret key, DEMO_PASSWORD
npm run demo:users              # creates the demo logins below
npm run dev                     # http://localhost:3000
```

### 3. Demo logins (password = your `DEMO_PASSWORD`)
| Email | Sees |
|---|---|
| owner@studio25.demo | Owner command centre, all branches |
| manager.s119@studio25.demo | Gaur Grandeur, Sector 119 approvals |
| manager.s51@studio25.demo, manager.ace@…, manager.s137@… | Their own branch |
| arjun@studio25.demo | Arjun Mehta, Senior Hair Stylist, Sector 119 |
| accountant@studio25.demo | Read-only finance view |

**Try the workflow:** sign in as Arjun → log *Global hair colour* for customer mobile `7100003571`
→ sign in as manager.s119 → approve it with a discount → sign in as owner → see it in the numbers.

### 4. Deploy to Vercel
Import the GitHub repo at vercel.com/new and add **only** these environment variables:
`NEXT_PUBLIC_SUPABASE_URL`, `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY`, `APP_MODE=demo`.
Never add `SUPABASE_SECRET_KEY` to Vercel — it is only for the demo-user script on your computer.

## Project structure
```
app/
  login/                 sign-in page and server action
  employee/dashboard/    service logging
  manager/dashboard/     approvals and team view
  owner/dashboard/       consolidated reporting
  accountant/dashboard/  read-only finance
components/              shell, stat cards, forms, charts
lib/auth/context.ts      loads role + branch access; requireRole() page guard
lib/supabase/            browser-safe server client and session middleware
supabase/migrations/     schema, security rules, approval and reporting functions
supabase/seed.sql        synthetic demo data
scripts/create-demo-users.mjs
```

## Design rules carried from the blueprint
- Money is `numeric(12,2)`; never floating point.
- Permissions are enforced in the database, not by hiding menu items.
- Service entries are created as `pending`; there is no direct update path. Review happens only via `review_service_entry()`, which checks role and branch, locks the row, and writes `audit_logs`.
- Dates and months are calculated in Asia/Kolkata.
- Salary data is not in Phase 1 tables; payroll arrives in Phase 4 with stricter access.

## Known Phase 1 limits
- No receptionist screen: customers come from the seed. The receptionist role exists in the database.
- All staff can look up customers by mobile number, so they can log services. Tighten in the CRM phase.
- Branch details and Sector 137 are placeholders; verify against studio25salons.com before production.

## Phase 2 — billing, payments and day-end
| Screen | Who | What it does |
|---|---|---|
| Billing & payments | Manager, owner | Raise one invoice per customer visit from approved services, record cash / UPI / card payments, verify UPI and card references |
| Day-end | Manager, owner | Shows the day's figures; blocks submission while services are unapproved or unbilled; records physical cash count and variance |
| Day-end approvals | Owner | Approve and lock, or return with a reason |

Database rules (all in `supabase/migrations/20261204000003_billing_dayend.sql`):
- Every write goes through a function that checks role, branch and the day lock, and writes `audit_logs`.
- A UTR / RRN can be used once across all branches (case and spaces ignored).
- A payment can never exceed what is outstanding; an exception puts the amount back as due.
- After the owner approves a day, no services, invoices, approvals or payment exceptions can change it.

Demo history: run `supabase/seed_phase2.sql` once after the migration. Days older than two days are
closed and approved; the last two days stay open so the full flow can be tried.

## Next: Phase 3
Inventory and service bill of materials, Gmail payment matching, and the accounting ledger.
