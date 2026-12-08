import { test } from "node:test";
import assert from "node:assert/strict";
import { parseSpendCsv } from "../../lib/crm/rules.ts";

test("header row is skipped and counted for line numbers", () => {
  const r = parseSpendCsv("campaign,date,amount,clicks\nCMP-18,2026-11-02,1200,85\n");
  assert.equal(r.offset, 1);
  assert.deepEqual(r.rows, [{ campaign: "CMP-18", date: "2026-11-02", amount: "1200", clicks: "85", impressions: "" }]);
});

test("tab-separated paste from a spreadsheet, rupee sign removed", () => {
  const r = parseSpendCsv("CMP-18\t2026-11-02\t₹ 1500\nCMP-19\t2026-11-03\t900");
  assert.equal(r.offset, 0);
  assert.equal(r.rows.length, 2);
  assert.equal(r.rows[0].amount, "1500");
});

test("empty paste is refused", () => {
  assert.ok(parseSpendCsv("  \n ").error);
});
