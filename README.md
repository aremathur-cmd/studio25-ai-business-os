# Studio 25 AI Business OS

AI-enabled, multi-branch salon ERP for Studio 25 Salons — built to the master blueprint in
[`docs/blueprint.md`](docs/blueprint.md).

> Demo environment. Every name, phone number, price, salary and transaction in the seed data is synthetic.
> Do not load real customer, bank or payroll data into this project.

**Live:** https://studio25-ai-business-os.vercel.app · Stack: Next.js 15 · TypeScript · Tailwind · Supabase · Vercel · n8n

## Where we are (blueprint section 21)
| Milestone | Scope | Status |
|---|---|---|
| 1 · Foundation | GitHub, Next.js, Vercel, Supabase, login, navigation | ✅ |
| 2 · Salon operations | Customer visits, service logging, approvals, invoices, payments, day-end | ✅ |
| 3 · Inventory and financial control | Stock ledger, BOM, procurement, Gmail verification | ⏭ Next |
| 4 · HR and payroll | Attendance, salary structures, incentives, payroll | Compensation master live |
| 5 · Accounting and CRM | Ledgers, memberships, customer passport, reports | Planned |
| 6 · Marketing and intelligence | Website, campaigns, Meta, Google, competitors | Planned |
| 7 · Training and MIRA | Academy, AI tools, ElevenLabs voice | Planned |
| 8 · Validation and rollout | Testing, security, data migration, branch pilot | Planned |

All ten operating systems appear in the app's menu; modules not yet built show their scope and milestone.
Progress against the 20 acceptance items: [`docs/acceptance-checklist.md`](docs/acceptance-checklist.md) (9 done, 1 partial).

## Structure
See [`docs/architecture.md`](docs/architecture.md) for the folder map, write path and API conventions.

```
app/            employee · manager · owner · accountant screens, and api/ (section 18 endpoints)
components/     ui · dashboards · charts · forms · mira
lib/            modules (10-OS registry) · operations · payments · permissions · payroll · accounting · inventory · integrations · supabase · auth
supabase/       migrations (run in order) · seed*.sql demo data
n8n/workflows/  WF-01 … WF-35 as they are built
tests/          unit · integration (database rules) · e2e
docs/           blueprint · architecture · acceptance checklist
```

## Demo logins
Password for all: shared separately by the owner.

| Email | Role |
|---|---|
| owner@studio25.demo | Owner — command centre, finance, all branches |
| manager.s119@studio25.demo (also .s51, .ace, .s137) | Branch manager |
| arjun@studio25.demo | Senior hair stylist, Sector 119 |
| accountant@studio25.demo | Accountant — read-only finance |

## Database setup (new environment)
Run, in order, in the Supabase SQL editor: every file in `supabase/migrations/`, then `seed.sql`,
`seed_phase2.sql`, `seed_milestone2.sql`, `seed_dataset.sql`, `seed_history_12m.sql`, `seed_recent_days.sql`
(the last one during salon hours; it builds today's activity relative to the current time). Create logins with `npm run demo:users` (needs the secret key in
`.env.local`, never in Vercel).

## Tests
```bash
npm test                                   # unit tests
DATABASE_URL=postgres://… npm run test:db  # 30 database rule checks; runs in a transaction and rolls back
```
Run database tests only against a local or throwaway copy, never production.
