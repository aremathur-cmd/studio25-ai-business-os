# Milestone 5 — Payment matching and accounting ledgers

Screens: **Finance → Payment matching** (`/owner/finance/payment-matching`) and **Finance → Accounting ledgers** (`/owner/finance/ledgers`). Owner and accountant only.
Database: migrations 27 and 28. Tests: `tests/integration/finance.test.sql` (57), `tests/unit/bank-parsers.test.ts` (9).

## Payment matching

Matches UPI and card payments to two kinds of evidence:

| Evidence | Source | Effect when matched |
|---|---|---|
| Bank or gateway alert email | n8n "Bank emails in" reads a payments-only Gmail inbox | Payment shows **Email matched** |
| Bank statement credit line | CSV upload or paste on the Import tab | Payment shows **Bank reconciled** |

A message matches a payment only when all of these hold:

- The UTR / RRN is exactly the same.
- The amount is exactly the same.
- The dates are within the window (3 days by default).
- For emails, the sender is on the owner's trusted list.

What happens otherwise:

- **Different amount or date** → exception, with the reason shown.
- **Sender not trusted** → exception.
- **No payment with that reference yet** → waits. It is retried nightly and with "Try matching again".
- **Second email for the same payment** → marked duplicate.
- **Statement imported twice** → nothing is added the second time.

Verifying stays a person's decision. **Verify all matched** verifies only pending payments that a trusted message or statement line has matched. You can also:

- link a message to a payment by hand (a reason is required)
- unlink a message
- mark a message "Not a customer payment"

**Privacy.** Only these parts of an email are stored: the amount, UTR / RRN, date, payer and a masked excerpt of at most 300 characters. Account numbers are masked. The full email is not stored.

**Card settlements.** Banks usually credit card sales as one daily total net of charges, so card payments are matched from the gateway's own emails, not from the statement.

### Going live (owner)

1. Create a Gmail address used only for payment alerts. Ask the bank and the UPI / card provider to send credit alerts there.
2. In n8n, open "Studio 25 OS – Bank emails in" and connect a Gmail credential **for that inbox only**. On creation, n8n filled in an existing "Gmail account" credential: replace it.
3. In the app, go to Payment matching → Setup and add the bank's sender address or domain (for example `@hdfcbank.net`, or the gateway's alert address).
4. Activate the workflow.

## Accounting ledgers

Postings are automatic and idempotent, from records that can no longer change:

| Record | Entry |
|---|---|
| Approved day-end (per branch per day) | Dr Receivables / Cr Service sales + GST (prices are GST-inclusive, rate from inventory settings) |
| | Dr Cash / UPI / Card collections / Cr Receivables |
| | Retail sales: Dr collections / Cr Retail sales + GST |
| | Dr Products used, Cost of retail, Wastage & stock count / Cr Stock |
| | Transfers between branches go through "Stock in transit" |
| Opening stock | Dr Stock / Cr Opening balances |
| Goods received | Dr Stock / Cr Supplier payables (value = stock movements, so stock and books agree) |
| Supplier invoice paid | Dr Payables (received value) + price difference / Cr Bank |
| Payroll approved | Dr Salaries (by branch) / Cr Salaries payable, PF & ESI payable, Salary advances recovered |
| Payroll paid | Dr Salaries payable / Cr Bank |
| Salary advance | Dr Salary advances / Cr Bank |
| Real ad spend (finished months; demo excluded) | Dr Marketing / Cr Bank; later changes post as corrections |

When records post:

- **Post now** on the page posts them.
- The n8n workflow "Studio 25 OS – Nightly books" (11:40 pm) also posts them, once activated.
- Running either twice posts nothing new.

Manual entries:

- **Record expense**: rent, electricity and so on, paid from bank, branch cash or the owner's pocket.
- **Journal entry**: anything else, such as cash deposited, a UPI or card settlement received in the bank, or the owner putting money in.

Entries are never edited. A manual entry is corrected by reversing it. Automatic entries follow their source record.

**Book lock (owner).** Manual entries dated on or before the lock are refused. An automatic entry that arrives late, such as a day-end approved after the lock, is posted on the first open day and marked "late".

Reports (all branch-filterable, with periods "This month", "Last month", "This year (Apr–)" and "Last year"):

- profit & loss, with branch columns
- balance sheet, with a balance check
- cash flow (direct, by cause)
- trial balance
- account ledger with a running balance
- journal

CSV exports: the trial balance, and the journal with one line per row for Tally or Zoho.

**Checked in tests:**

- Every entry balances.
- The trial balance and balance sheet balance.
- Stock in the books equals the stock records.
- Day-end sales equal bills ÷ 1.18.
- Net profit in the P&L equals profit to date in the balance sheet.
- Cash-flow closing equals the cash accounts.

### Not yet / for the accountant to confirm

- GST input credit on purchases: stock is held at GST-inclusive cost, as the stock module does.
- Depreciation, fixed assets and loans.
- Card / UPI charges deducted at settlement: record these as a journal (Dr Bank and Bank & card charges / Cr collections).
- GST returns (GSTR-1 / 3B) are not produced.

These rules are a starting point. The accountant should review them before you rely on the books.

## Memberships (migration 30)

| Event | Entry |
|---|---|
| Membership sold (cash / UPI / card, in the day-end) | Dr Cash / UPI / Card collections, Cr 2300 Membership balances owed |
| Bill paid from a membership | Dr 2300 (paid share = amount × price ÷ value), Dr 4020 Membership bonus value used (the rest), Cr Customer receivables |
| Membership expires with value left | Dr 2300 (unused paid share), Cr 4900 Other income |
| Memberships sold before the OS | One opening entry: Dr 3100 Opening balances, Cr 2300 |

Example: Gold is ₹10,000 for ₹15,000 of services. Using ₹3,000 of it moves ₹2,000 out of 2300 and books ₹1,000 as bonus value (a discount on sales).
GST timing on membership advances should be confirmed by the accountant; prices are treated as GST-inclusive when the bill is raised.
Tests: `tests/integration/memberships.test.sql` (43).

**Rule (migration 31):** chemical services (all hair colour, smoothening / keratin / botox, bond repair; `services.is_chemical`) can be paid from a membership only if the plan covers them (`membership_plans.covers_chemical`, VIP only). Other plans can pay at most the non-chemical part of a bill.
