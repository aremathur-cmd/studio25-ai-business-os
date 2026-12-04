# Architecture and conventions

## Layers (blueprint section 2)
- **Next.js on Vercel** — role-based screens (`app/`) and the REST API (`app/api/`).
- **Supabase Postgres** — single source of truth. Every business rule that touches money lives here.
- **n8n** — integrations, notifications, schedules. Never writes financial records directly.
- **OpenAI + ElevenLabs (MIRA)** — analyses and recommends; cannot approve payments, payroll or spend.

## Write path
Screens (server actions) and the API call the same functions in `lib/operations` and `lib/payments`,
which call Postgres functions (`open_visit`, `review_service_entry`, `create_invoice`, `record_payment`,
`verify_payment`, `submit_day_end`, `review_day_end`). Each function checks role, branch access and the
day lock, runs in one transaction and writes `audit_logs`. Tables have read-only row-level security for
signed-in users; there are no direct update or delete permissions.

## Folder map (blueprint section 17)
| Path | Contents |
|---|---|
| `app/employee/*` | dashboard, service-entry, attendance, incentives, training |
| `app/manager/*` | dashboard, salon-floor, approvals, billing, inventory, day-end |
| `app/owner/*` | dashboard, branches, finance, payroll, procurement, marketing, competitors, settings, customers, mira |
| `app/accountant/*` | finance overview |
| `app/api/*` | section 18 endpoints; planned ones answer 501 with their milestone |
| `lib/modules.ts` | the 10 operating systems, their pages, roles and milestones — drives navigation |
| `lib/operations`, `lib/payments` | shared business logic for screens and API |
| `lib/permissions` | section 4 access matrix (display only; enforcement is in the database) |
| `lib/payroll`, `lib/accounting`, `lib/inventory`, `lib/integrations` | module code as each milestone lands |
| `supabase/migrations` | schema, security and business rules, in order |
| `supabase/seed*.sql` | synthetic demo data |
| `n8n/workflows` | exported n8n workflows (WF-01 to WF-35) |
| `tests/unit`, `tests/integration`, `tests/e2e` | automated checks |

## API conventions (section 18)
- JSON in, `{ data }` or `{ error }` out. 401 when signed out, 403 for role/branch denial, 422 for invalid input, 501 for planned endpoints.
- Financial endpoints (`/api/services/approve`, `/api/invoices`, `/api/payments`, `/api/payments/verify`, `/api/day-end/*`) require an `Idempotency-Key` header; a repeated key returns the first response with `Idempotent-Replay: true`.

## Engineering rules (section 16)
Organisation-scoped tables, branch access enforced in the database, `numeric(12,2)` for money, atomic
transactions, unique identifiers, duplicate prevention, audit history, and policies versioned by effective date.
