# lib/accounting — Milestone 5

- `rules.ts` — pure parsers: bank / gateway alert emails and bank statements → evidence rows (unit tested in `tests/unit/bank-parsers.test.ts`).
- `actions.ts` — server actions for `/owner/finance/payment-matching` and `/owner/finance/ledgers`.

Database: migrations 27 (payment matching) and 28 (ledgers). Tests: `tests/integration/finance.test.sql`. Guide: `docs/finance-milestone-5.md`.
Posting rules are a starting point and must be reviewed by the accountant before production.
