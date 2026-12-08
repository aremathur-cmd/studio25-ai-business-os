# Phase G — going live

The software side is ready (migration `20261219000023_go_live_groundwork.sql`). **Nothing has been bought and nothing is switched on.**
The owner does the sign-ups and payments in his own accounts; the live switches are turned on only after his written approval
and a compliance review.

Progress is tracked in the app: **Sales → Communication Settings → Going live: checklist** (owner).

## Design: one number for every enquiry
- One Exotel number for calls **and** WhatsApp, for all three branches. MIRA (or staff) asks which branch; the lead carries it.
- Answering: **staff first** (front desk rings for 20 s, then MIRA; MIRA alone after hours) — recommended — or **MIRA first**.
- Hand-overs (bridal, premium, complaint, "speak to a person") go to each branch's **hand-over mobile**.
- Google Business Profile: keep each branch's own number as the **primary** number and add the central number as an
  additional number, forwarding branch numbers to the central line (Google asks for a location's own local number where possible).

## Owner's steps (paid services — owner decides)
1. **Exotel**: ask for a written quote for one virtual number, ~3,000 inbound minutes/month, WhatsApp on the same number,
   and SIP/stream connection to ElevenLabs. Complete KYC. Enter the number in Settings.
2. **WhatsApp provider** (AiSensy recommended, or Exotel's own WhatsApp): register the central number on the WhatsApp Business API
   with *coexistence* if the front desk keeps the WhatsApp Business app. Submit the approved templates from the app to Meta
   exactly as worded; when Meta approves, enter each one's provider name on the template.
3. **ElevenLabs**: choose the plan by minutes (staff-first ≈ 900 min/month → Pro; MIRA-first ≈ 3,000 min/month → Pro + extra
   minutes). Import the Exotel number into the agent.
4. **Hosting**: move Supabase and Vercel to paid plans before real customer traffic (backups, no pausing, commercial use).
5. Fill in a **hand-over mobile** for each branch, and create the **WhatsApp** and **automation** tokens (shown once — paste
   them straight into n8n credentials).

## n8n workflows (built 8 Dec 2026, saved switched off, in Rohit's personal n8n project)
- C. Hourly booking messages — https://studio25.app.n8n.cloud/workflow/Z3Azh9APRRwUgkgA
- D. Daily ad spend import — https://studio25.app.n8n.cloud/workflow/uFJayguo7jDHboUJ
- A. WhatsApp in — https://studio25.app.n8n.cloud/workflow/ESZPLBe2FicZYsaY
- B. WhatsApp out — https://studio25.app.n8n.cloud/workflow/KgBsEPr2esGHRcj6 (provider send step still to fill)

Credentials to create in n8n (type "Custom Auth (templated)"):
`Studio 25 OS automation token` → header `x-automation-token`; `Studio 25 OS WhatsApp token` → header `x-wa-token`;
`Windsor.ai API key` → query `api_key`; `WhatsApp provider API key` → as the provider documents. Set each workflow's time zone to Asia/Kolkata.

### Overview
| Workflow | Trigger | Does |
|---|---|---|
| A. WhatsApp in | Provider webhook | Translate → `POST /api/webhooks/whatsapp` (header `x-wa-token`) |
| B. WhatsApp out | Every minute | `POST /api/webhooks/whatsapp/outbox` → send via provider → `POST /api/webhooks/whatsapp/sent` |
| C. Booking messages | Hourly, 9 am–8 pm | `POST /api/automation/queue-messages` (header `x-automation-token`) |
| D. Ad spend | Daily 7 am | Windsor.ai: yesterday's spend by campaign → `POST /api/automation/import-spend` `{rows:[…]}` |

Campaign rows need the app's campaign code (e.g. put `CMP-25` at the start of the Google Ads campaign name).

## At go-live: real ad campaigns (owner's decision, 9 Dec 2026: wait until go-live)
When the demo data is cleared, add the live Google Ads campaigns to the app and set each one's **ad-platform name**
to its exact Google Ads name (the daily import matches on it — no renaming needed):
- Studio 25 Wedding Season 2026 - Claude assisted
- Studio 25 Bridal Makeup 2026 - Claude assisted
- Studio 25 Diwali Party Looks 2026 - Claude assisted
Then switch on "Daily ad spend import". Until then it stays off, so real spend is never mixed with demo leads.
The Windsor.ai invoice must be paid for the import to keep working.

## Switching on (owner's written approval)
Pilot one branch for two weeks: `live_communications_enabled`, then `live_whatsapp_enabled` and `ai_receptionist_enabled`.
`live_marketing_campaigns_enabled` stays off until consent lists are checked. Remove `test: true` from MIRA's tools only then.
Compliance before that: TRAI/DLT registration for any SMS, WhatsApp commerce and template policy, call-recording consent wording.

## Running cost (estimate, Dec 2026 list prices, + 18% GST)
Staff-first ≈ ₹16,000–18,000/month; MIRA-first ≈ ₹30,000–35,000/month, mostly ElevenLabs minutes. WhatsApp under ₹5,000.
Confirm with the Exotel quote.

## Tests
`tests/integration/go-live.test.sql` — 34 checks (central number, hand-over mobiles and MIRA transfers, token kinds,
hourly messages and spend import by token, checklist).
