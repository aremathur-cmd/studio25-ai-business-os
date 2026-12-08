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
