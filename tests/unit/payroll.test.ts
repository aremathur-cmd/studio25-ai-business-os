import { test } from "node:test";
import assert from "node:assert/strict";
import { slabAmount, describeSlabs, schemeInput, leaveInput, type Slab } from "../../lib/payroll/rules.ts";

const shs: Slab[] = [
  { from: 0, to: 60000, rate_pct: 0 },
  { from: 60000, to: 100000, rate_pct: 5 },
  { from: 100000, to: null, rate_pct: 8 },
];

test("progressive slabs charge each rate only on its own band", () => {
  assert.equal(slabAmount(shs, 120000), 3600);
  assert.equal(slabAmount(shs, 100000), 2000);
  assert.equal(slabAmount(shs, 55000), 0);
  assert.equal(slabAmount(shs, -500), 0);
});

test("slab description reads in order", () => {
  assert.equal(describeSlabs(shs, (n) => String(n)), "0–60000 at 0% · 60000–100000 at 5% · 100000+ at 8%");
});

test("scheme input accepts a month and caps rates", () => {
  const ok = schemeInput.safeParse({ designationId: "6f1c1b2e-6a43-4b8a-9d7e-2c1c6f0a9b11", effectiveFrom: "2027-01", basis: "flat", flatRate: "4" });
  assert.ok(ok.success && ok.data.effectiveFrom === "2027-01-01");
  assert.equal(schemeInput.safeParse({ designationId: "6f1c1b2e-6a43-4b8a-9d7e-2c1c6f0a9b11", effectiveFrom: "2027-01", basis: "flat", flatRate: "80" }).success, false);
});

test("leave input needs a known type and a date", () => {
  assert.equal(leaveInput.safeParse({ type: "holiday", from: "2026-12-10" }).success, false);
  assert.equal(leaveInput.safeParse({ type: "casual", from: "10/12/2026" }).success, false);
  assert.ok(leaveInput.safeParse({ type: "sick", from: "2026-12-10", halfDay: true }).success);
});
