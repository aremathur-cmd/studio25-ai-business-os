# Milestone 3 — Inventory, procurement and service profitability

## Database (migrations 8–10)
- `20261206000008_inventory_procurement.sql` — units and conversion; batches with expiry; the immutable stock ledger
  (`stock_movements`, insert-only, posted only by `private.post_movement`); weighted-average cost; service consumption
  with variance; wastage; retail sales; physical counts; inter-branch transfers; requisitions, purchase orders, goods
  receipts (partial deliveries), supplier invoice three-way match; RLS; role- and branch-checked functions; audit log.
- `20261206000009_inventory_reports.sql` — stock status, ledger reconciliation, movement history, expiry, overview,
  consumption variance, service profitability, profit bridge, procurement spend, supplier price comparison,
  deterministic recommendations. On the live project it was applied in two steps (the three `drop function` lines first).
- `20261206000010_inventory_rls_performance.sql` — RLS evaluated once per query instead of once per row (same access rules).

Stock cannot go negative unless the owner enables the exception policy (Procurement → Inventory policy).
Consumption is recorded when the service is logged and does not depend on payment. A one-time form key makes
resubmission harmless.

## Demo data
The demo is kept small: one month (6 Nov – 5 Dec 2026), 250 customers, about 900 services and 16 staff (4 per
branch). `supabase/maintenance/2026-12-05_reduce_demo_data.sql` trimmed the earlier six-month set to this size.
`scripts/generate-inventory-seed.py` writes `supabase/seed_inventory_1_setup.sql`, one month file
(`seed_inventory_2_202611.sql`) and `seed_inventory_3_finish.sql`. Run once, in order, after migrations 8–10. On the
live project the month file was run through a temporary function with the same body
(`private.seed_inventory_month`), removed afterwards.

## Contribution vs profit
Service contribution = net revenue excl. GST − actual material cost − allocated direct labour (fixed salary shared by
revenue) − other direct costs (none recorded yet). Incentives are not in contribution (no double counting); the profit
bridge lists what still sits between contribution and net business profit.

## Tests
`npm test` (unit: unit conversion, CSV), `npm run test:db` against a local copy (30 + 96 database checks), `npm run lint`,
`npx tsc --noEmit`, `npm run build`.
