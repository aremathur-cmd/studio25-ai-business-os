import { test } from "node:test";
import assert from "node:assert/strict";
import { parseBankEmail, parseBankStatement, parseIndianDate, findReference, maskText } from "../../lib/accounting/rules.ts";

test("dates are read day first", () => {
  assert.equal(parseIndianDate("07/12/2026"), "2026-12-07");
  assert.equal(parseIndianDate("on 09-12-26 at 14:05"), "2026-12-09");
  assert.equal(parseIndianDate("09 Dec 2026"), "2026-12-09");
  assert.equal(parseIndianDate("09-Dec-26"), "2026-12-09");
  assert.equal(parseIndianDate("2026-12-09"), "2026-12-09");
  assert.equal(parseIndianDate("31/02/2026"), null);
});

test("UPI credit alert", () => {
  const r = parseBankEmail({
    id: "18c1",
    from: "HDFC Bank InstaAlerts <alerts@hdfcbank.net>",
    subject: "You have received a payment",
    date: "Wed, 09 Dec 2026 08:40:00 +0000",
    text: "Dear Customer, Rs.1,250.00 has been credited to account **4421 on 09-12-26 by VPA neha.s@okaxis (UPI Ref No 434512345678).",
  });
  assert.ok("row" in r);
  assert.equal(r.row.amount, 1250);
  assert.equal(r.row.reference, "434512345678");
  assert.equal(r.row.txn_date, "2026-12-09");
  assert.equal(r.row.channel, "upi");
  assert.equal(r.row.payer, "neha.s@okaxis");
});

test("card settlement with RRN", () => {
  const r = parseBankEmail({ id: "x2", subject: "Payment successful", text: "Payment of INR 3500 received on card ending 1234. RRN: 612345678901. Date 08/12/2026" });
  assert.ok("row" in r);
  assert.equal(r.row.reference, "612345678901");
  assert.equal(r.row.channel, "card");
  assert.equal(r.row.txn_date, "2026-12-08");
});

test("debit alerts and newsletters are skipped", () => {
  assert.ok("skip" in parseBankEmail({ id: "d", text: "Rs 500 debited from your account on 09-12-26 UPI Ref 434512345678" }));
  assert.ok("skip" in parseBankEmail({ id: "n", subject: "Festive offers", text: "Get 10% cashback on cards" }));
});

test("email date is the fallback, in India time", () => {
  const r = parseBankEmail({ id: "f", date: "2026-12-08T20:00:00Z", text: "₹ 999 received via UPI. UTR 434500000001" });
  assert.ok("row" in r);
  assert.equal(r.row.txn_date, "2026-12-09");
});

test("account numbers are masked, the reference is kept", () => {
  assert.equal(maskText("A/c 50100123456789 ref 434512345678", "434512345678"), "A/c XXXX6789 ref 434512345678");
  assert.equal(findReference("UPI/CR/434512345678/NEHA/okaxis"), "434512345678");
});

test("HDFC-style statement with header lines above the table", () => {
  const csv = [
    "Account statement,,,,,",
    "Date,Narration,Chq./Ref.No.,Value Dt,Withdrawal Amt.,Deposit Amt.,Closing Balance",
    "09/12/26,UPI-NEHA S-neha.s@okaxis-HDFC0001-434512345678-PAYMENT,0000434512345678,09/12/26,,1250.00,51250.00",
    '08/12/26,"POS SETTLEMENT, RAZORPAY",RZP88123456,08/12/26,,"3,500.00",50000.00',
    "08/12/26,ATM WDL,000000,08/12/26,2000.00,,46500.00",
  ].join("\n");
  const r = parseBankStatement(csv);
  assert.equal(r.error, undefined);
  assert.equal(r.rows.length, 2);
  assert.equal(r.skipped, 1);
  assert.equal(r.rows[0].reference, "434512345678");
  assert.equal(r.rows[0].txn_date, "2026-12-09");
  assert.equal(r.rows[1].amount, 3500);
  assert.equal(r.rows[1].reference, "RZP88123456");
  assert.notEqual(r.rows[0].external_id, r.rows[1].external_id);
  assert.equal(parseBankStatement(csv).rows[0].external_id, r.rows[0].external_id);
});

test("amount + Cr/Dr column statements", () => {
  const r = parseBankStatement("Txn Date\tDescription\tAmount\tDr / Cr\n09-12-2026\tUPI/434512345678/neha\t1250\tCR\n09-12-2026\tRent\t40000\tDR");
  assert.equal(r.rows.length, 1);
  assert.equal(r.rows[0].reference, "434512345678");
});

test("statement without a header is refused", () => {
  assert.ok(parseBankStatement("09/12/26,1250").error);
});
