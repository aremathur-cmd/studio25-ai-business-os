// Run with: npm test   (uses Node's built-in test runner and TypeScript stripping)
import { test } from "node:test";
import assert from "node:assert/strict";
import { formatINR, formatLakh, formatPct, istDate, istMonthStart } from "../../lib/format.ts";

test("formats rupees in Indian grouping", () => {
  assert.equal(formatINR(1234567), "₹12,34,567");
});

test("formats lakhs and crores", () => {
  assert.equal(formatLakh(4265000), "₹42.65L");
  assert.equal(formatLakh(12500000), "₹1.25Cr");
  assert.equal(formatLakh(12500), "₹12,500");
});

test("percentages handle zero denominators", () => {
  assert.equal(formatPct(311, 1000), "31.1%");
  assert.equal(formatPct(5, 0), "—");
});

test("India dates are YYYY-MM-DD and month starts on the 1st", () => {
  assert.match(istDate(), /^\d{4}-\d{2}-\d{2}$/);
  assert.match(istMonthStart(-1), /^\d{4}-\d{2}-01$/);
});
