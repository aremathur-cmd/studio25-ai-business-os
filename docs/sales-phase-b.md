# Sales & Customer Engagement — Phase B (appointments, missed calls, follow-up engine)

## Database (migration 13, `20261209000013_sales_appointments.sql`)
- `branch_hours` (10:00–20:00 every day by default) and `booking_resources` per branch: 4 chairs (hair, colour,
  treatments), a treatment room (skin, wax, Ayurveda), a makeup studio and a nail/lash station.
- `appointments` with a unique reference (APT-YYMM-####). Two **exclusion constraints** make double-booking of a person
  or a chair/room impossible in the database itself; bookings for a branch are also serialised.
- `appointment_availability` — 30-minute slots inside opening hours, only for staff with the service's skill, not on their
  weekly off, leave, absence or a holiday, and only where a suitable chair or room is free.
- `book_appointment` (idempotent by client key), `update_appointment` (confirm · check in · complete · no-show · cancel with
  reason), `reschedule_appointment` (atomic: frees the old slot, books the new one). Check-in opens the salon visit so
  stylists can log services against it. Booking moves the lead to *appointment booked*, stops its sales follow-ups and sets a
  day-before reminder; a no-show starts a recovery task. Paid business is still only set by a paid, verified invoice.
- `missed_call_events` + `ingest_missed_call` — idempotent by provider call id; finds or creates the lead; one open callback
  per number (repeat rings are merged), scheduled at the next permitted calling time; do-not-contact and invalid numbers get
  no callback. This is the function the Exotel webhook will call in Phase D.
- `followup_sequences` (bridal, colour/treatments, beauty, default) and `run_followup_engine` — schedules the next step for
  open leads with nothing pending, switches WhatsApp steps to calls where WhatsApp consent was refused, stops at the
  attempt limit (lead → unreachable) and never touches converted, lost or opted-out leads. Tasks only; nothing is sent.
- RLS: owner all; managers and receptionists their branches; a stylist sees only their own appointments.

## Screens
`/sales/appointments` (day view with confirm / check-in / done / no-show / move / cancel, and booking from live slots,
also from a lead's page) · `/sales/missed-calls` (log, outcomes, manual entry until telephony is connected) ·
"Schedule next follow-ups" on the follow-up calendar.

## Demo data (`supabase/seed_sales_b.sql`)
35 completed appointments behind the leads that became paid business (same stylist and day as their invoice), 3 no-shows,
~28 upcoming bookings (leads and regular customers) through the real booking function, 12 missed calls
(new numbers, known leads, a repeat ring, an opted-out number, an invalid number).

## Tests
`tests/integration/sales-b.test.sql` — 44 checks: skills, hours, weekly offs, double-booking (function and raw insert),
idempotency, lifecycle and lead stages, reschedule, no-show recovery, check-in → visit, missed-call dedupe / merge /
suppression / calling hours, sequence engine and attempt limit, access. All earlier suites still pass (30 + 96 + 60 + 47).

## Not yet
Confirmations and reminders are staff tasks until WhatsApp (Phase E); Google Calendar sync is optional and not built;
the engine and missed-call webhook will be triggered by n8n through a signed server endpoint in Phase D.
