# Sales Phase F — campaign attribution & conversion analytics

Screen: **Sales → Campaign Attribution & Analytics** (`/sales/attribution`). Owner and accountant only.

## What it shows (any period, all branches or one)
- Ad spend, cost per lead, cost per paying customer, return on ad spend (ROAS), enquiries, paying customers,
  revenue from new customers (after refunds) and average days from enquiry to first payment.
- Funnel: enquiries → reached → booked → paid.
- Week-by-week leads, customers, revenue, spend and ROAS.
- Campaign table (spend, leads, booked, customers, revenue, cost/lead, cost/customer, ROAS, days to convert).
- Sources, branches and reasons leads were lost.
- **Download CSV**: one row per lead (lead number, dates, source, campaign, branch, service, stage, revenue).
  No names or phone numbers. Spreadsheet formulas are neutralised.

## Definitions
- Leads are counted by the day they enquired; spend by the day it was spent.
- A lead becomes a customer only through its first paid, verified invoice within 60 days of the enquiry
  ("Match new paid invoices to leads"). Voided invoices count as refunds and come off revenue.
- Cost ratios use only campaign-tagged leads, since only those can come from the spend.
- First-visit value only: repeat visits are retention, so ROAS here is conservative.
- In a single-branch view, spend on all-branch campaigns is shown separately, not split.

## Recording spend
- **Record ad spend**: one campaign, one day. Saving the same day again replaces it.
- **Paste spend**: `campaign code, YYYY-MM-DD, amount, clicks, impressions`, comma or tab separated, header optional,
  up to 1,000 lines. Dates must be YYYY-MM-DD (07/12/2026 is ambiguous and refused). Good lines are saved; bad lines
  are reported by line number.
- Demo campaigns' old totals were spread evenly over their run (source "demo").
- Later (with Phase G): n8n can pull daily spend from Google Ads / Meta through Windsor.ai and post it with source "import".

## Database
Migration `20261218000022_attribution.sql`: `campaign_spend`; `record_campaign_spend`, `import_campaign_spend`,
`attribution_report`, `attribution_leads`. The accountant can now read campaigns (needed to record spend).
Also: a WhatsApp STOP no longer leaves the conversation marked "waiting".

## Tests
`tests/integration/attribution.test.sql` — 40 checks; `tests/unit/spend-csv.test.ts`.

# Phase F, second half — customer retention

Screen: **Sales → Customer Retention** (`/sales/retention`). Owner, managers and the front desk (their branches).

- **Due for their next visit**: last paid visit of a service type + its usual gap (haircut 35 days, colour 42, treatments 90,
  facials 30, waxing 28, hands & feet 30, nails 21, lashes 21, ayurveda 30; makeup none). The owner changes the gaps.
  Shows 60 days overdue to a week ahead; customers already booked are hidden unless asked.
- **Revisit reminders by WhatsApp** only with the customer's marketing opt-in (WhatsApp treats rebooking reminders as marketing),
  from the owner-approved "Time for your next visit" template, once per visit; STOP, do-not-contact and spam are respected.
  Staff press **Remind**; managers can remind everyone who opted in. Without opt-in: call.
- **Thank-you + Google review request** the day after a paid visit, at most once a month per customer, with the branch's
  review link — added to the hourly n8n job (needs the "Google review request" template approved).
- **Numbers**: repeat rate, average gap between visits, lapsed (60+ days), revenue from returning vs new customers,
  reminders sent and how many came back within 30 days.
- **Attribution**: new column "With repeat visits" — everything campaign customers have paid since their first visit, and its return on spend.

Migration `20261221000025_retention.sql`. Tests: `tests/integration/retention.test.sql` (32 checks).

## Check-in details (consent and "How did you hear about us?")

The salon floor check-in form now has:

- **How did you hear about us?** (optional, for new customers): Google search / Maps, Google ad, Instagram, Facebook / Instagram ad, Friend or family, Passing by, Our website, WhatsApp.
- Two boxes, ticked only when the customer says yes: **WhatsApp updates about their bookings** and **Offers and revisit reminders** (offers imply WhatsApp yes).

What happens (`record_check_in_details`, migration 26):

- Ticked boxes record consent with source `check-in`. Unticked boxes record nothing and never withdraw an earlier yes; STOP on WhatsApp still opts a customer out.
- For a customer with no earlier paid bill, the answer becomes their lead source. If no enquiry is open for that phone, a lead is created at stage *visited* (no call task), so the first paid bill is attributed to that source on the Attribution page.
- If an enquiry is already open (for example from a Google ad), that enquiry keeps its own source.
- Returning customers get no new lead.
- Owner, manager and receptionist of that branch only. Tests: `tests/integration/check-in.test.sql` (21).
