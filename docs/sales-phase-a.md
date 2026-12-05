# Sales & Customer Engagement — Phase A (CRM foundation)

Source: the *AI Lead Conversion & Customer Engagement System* prompt. Implemented in phase order; this is Phase A.

## Audit: what was reused
Customers (phone is unique per organisation), branches, branch access (`private.accessible_branch_ids`), roles
(`owner`, `manager`, `receptionist`), campaigns (channel, spend), invoices and verified payments, the audit log,
document numbering (`next_doc_no`) and the server-action / RPC pattern. No appointments table exists yet (Phase B).

## Database (migration 12, `20261208000012_crm_foundation.sql`)
- `leads` — one open opportunity per phone and service category (unique index); a repeat enquiry joins it,
  a different service is a new opportunity; webhook replays are idempotent by `client_key`. Phone numbers are
  normalised to 10 digits. Every open lead has an owner and a next action.
- `lead_activities` — the chronological timeline (enquiries, calls, WhatsApp, information shared, stage changes,
  assignments, follow-ups, consent, conversion). Stage history lives here.
- `followup_tasks` — first contact within 5 minutes for hot or high-value leads, otherwise 2 hours; contact-attempt limit.
- `lead_sources`, `communication_consents`, `contact_suppression` (do-not-contact), `lead_conversions` (each invoice once).
- `comm_settings` — `LIVE_COMMUNICATIONS_ENABLED`, `LIVE_OUTBOUND_CALLS_ENABLED`, `LIVE_WHATSAPP_ENABLED`,
  `LIVE_MARKETING_CAMPAIGNS_ENABLED`, all **off** and not settable from the app; calling hours; attempt limit.
  `private.comm_block_reason` is the single server-side gate every later phase must call before sending anything.
- Scoring is deterministic (service, value, urgency, replies, existing customer, source, stage, attempts) → hot / warm / cold,
  plus high-value (≥ ₹15,000, or bridal ≥ ₹8,000).
- `attribute_conversions` — a lead becomes **paid business** only when the same phone has a paid invoice with every payment
  verified, within 60 days of the enquiry; the first such invoice is the conversion; a voided invoice shows as refunded.
  Nobody can set "paid business" by hand.
- `sales_overview` — the command centre figures, limited by RLS to the caller's branches.
- RLS: owner sees all leads; managers and receptionists only their branches; stylists and the accountant none.
  Tables are read-only to the app; every change goes through a role- and branch-checked function.

## Screens
`/sales` command centre · `/sales/leads` inbox and new enquiry · `/sales/pipeline` drag-and-drop board ·
`/sales/leads/[id]` lead with timeline, conversation log, stage, follow-ups, assignment, consent ·
`/sales/followups` calendar · `/sales/settings` safety switches and contact rules. The other submodules are listed
in the navigation as planned with their phase.

## Demo data (`supabase/seed_crm.sql`)
148 leads (6 Nov – today): 113 fictional (phones 99990xxxxx, matching no customer) across every stage, source and branch,
with timelines, objections, lost reasons, consent and one opt-out; 35 enquiries from existing demo customers that
became paid business only through their real paid, verified invoices. ~98 open follow-ups, some overdue. All marked `is_demo`.

## Tests
`tests/integration/crm.test.sql` — 47 checks (capture, de-duplication, webhook replay, scoring, follow-ups, replies,
opt-out, demo-mode block, branch isolation, no manual "paid", verified-payment conversion, campaign attribution,
refund adjustment). `tests/unit/crm.test.ts`. Earlier suites (30 + 96 + 60) still pass.

## Next phases and blockers
- **B** appointments (availability, no double-booking), missed-call recovery engine, follow-up automation.
- **C** digital asset library and branch information master — needs your real links (maps, Instagram, portfolios).
- **D** MIRA voice (ElevenLabs + Exotel) — needs an Exotel account, KYC and number; recording-consent wording.
- **E** WhatsApp Business Cloud API — needs a verified Meta Business account, number and approved templates.
- **F** campaign ROI with real ad-platform data; **G** one-branch live pilot only with your explicit approval and a
  compliance review (TRAI/DLT for commercial calls and SMS, WhatsApp opt-in policy, DPDP Act data handling).
No subscriptions were bought and nothing was sent.
