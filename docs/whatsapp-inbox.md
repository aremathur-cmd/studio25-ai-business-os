# Sales Phase E — WhatsApp inbox

Screen: **Sales → WhatsApp Conversations** (`/sales/whatsapp`): Inbox · Templates · Setup & demo.
Owner, managers and the front desk use it; a manager or receptionist sees their branches plus conversations not yet given a branch.
Stylists and the accountant see nothing.

## What it does
- One conversation per customer number, linked to their open lead (or "Make lead" from the chat, source *WhatsApp*).
  Every message in or out appears on the lead's timeline.
- **Replies**: free text only within 24 hours of the customer's last message (WhatsApp's service window); after that, only an
  owner-approved template.
- **Templates**: managers draft, the owner approves; any edit returns a template to draft. Placeholders
  (`{{name}} {{date}} {{time}} {{service}} {{ref}} {{branch}} {{address}} {{map}} {{review}} {{branch_phone}}`) are filled from the
  appointment and branch details. If a detail is missing the send is refused, so a message never goes out with a blank link.
  Marketing templates need the customer's marketing opt-in. Seven starter drafts: `supabase/seed_wa_templates.sql`.
- **Booking messages**: "Prepare messages now" makes a confirmation for each upcoming booking, a reminder the day before and a
  note after a no-show, each once (a database rule prevents duplicates). These do not count as contact attempts.
- **STOP**: "stop", "unsubscribe", "band karo", "mat bhejo"… withdraws WhatsApp and marketing consent immediately.
- Spam and do-not-contact numbers are never messaged.

## Demo mode (now)
`live_communications_enabled` and `live_whatsapp_enabled` are off, so every outgoing message is saved with status
**simulated** and the reason ("Demo — not sent"). Use *Setup & demo → Try it* to add a message as if a customer wrote.

## Going live (Phase G — needs the owner's written approval)
1. Choose a provider (AiSensy / Interakt / Meta Cloud API) on the salon's own Meta Business number. Have the templates
   approved there and enter each one's provider name in the template.
2. Owner creates a **WhatsApp connection token** (Setup & demo). Store it in n8n as a Header Auth credential `x-wa-token`.
3. n8n workflow A (provider webhook → app): translate each event and `POST /api/webhooks/whatsapp`
   - message: `{"type":"message","from":"9198…","name":"Riya","text":"Hi","id":"wamid…"}`
   - receipt: `{"type":"status","id":"wamid…","status":"sent|delivered|read|failed","error":"…"}`
   - or `{"events":[…]}` (up to 50). Duplicate message ids are ignored; receipts never move backwards.
4. n8n workflow B (every minute): `POST /api/webhooks/whatsapp/outbox` → send each message through the provider
   (template messages by `provider_template`) → `POST /api/webhooks/whatsapp/sent` with `{"id","provider_id"}`.
5. n8n workflow C (hourly): call `wa_queue_appointment_messages` through a signed server endpoint (to be added with Phase G).
6. Owner turns on live communications and live WhatsApp in Communication Settings for one branch first.

## Database
Migration `20261217000021_whatsapp_inbox.sql`: `wa_templates`, `wa_threads`, `wa_messages`; tokens gain a `scope`
(`mira` | `whatsapp`, each refused by the other's endpoint). Tables are read-only to the app; all changes go through
`wa_reply`, `wa_send_template`, `wa_update_thread`, `wa_make_lead`, `wa_simulate_inbound`, `wa_queue_appointment_messages`,
`save_wa_template`, `set_wa_template_status`, and for n8n `wa_inbound`, `wa_outbox`, `wa_mark_sent`.

## Tests
`tests/integration/whatsapp.test.sql` — 74 checks (tokens and scopes, branch access, demo sending, 24-hour window, templates and
approval, missing details, marketing consent, lead link, STOP, spam, live queue, outbox and receipts, booking messages once).
