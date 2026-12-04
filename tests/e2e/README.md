# End-to-end tests — Milestone 8

Browser tests (Playwright) will walk the acceptance checklist in `docs/acceptance-checklist.md` against a
staging deployment with the demo logins: check-in → service entry → approval → invoice → split payment →
verification → day-end → owner lock. Until then, the database rules are covered by
`tests/integration/db-rules.test.sql` and the checklist is walked manually.
