import { test } from "node:test";
import assert from "node:assert/strict";
import { toProductQty } from "../../lib/inventory/units.ts";
import { toCsv } from "../../lib/inventory/csv.ts";

const developer = { unit: "ml", purchase_unit: "bottle", pack_size: 1000 };
const colour = { unit: "g", purchase_unit: "tube", pack_size: 60 };

test("converts purchase packs into consumption units", () => {
  assert.equal(toProductQty(developer, 2, "bottle"), 2000);
  assert.equal(toProductQty(colour, 1.5, "tube"), 90);
  assert.equal(toProductQty(colour, 1, "pack"), 60);
});

test("converts within a dimension", () => {
  assert.equal(toProductQty(developer, 1.25, "l"), 1250);
  assert.equal(toProductQty(colour, 0.06, "kg"), 60);
  assert.equal(toProductQty(colour, 500, "mg"), 0.5);
  assert.equal(toProductQty(colour, 45, "g"), 45);
  assert.equal(toProductQty(colour, 45), 45);
});

test("refuses conversions across dimensions", () => {
  assert.equal(toProductQty(colour, 10, "ml"), null);
  assert.equal(toProductQty(developer, 1, "kg"), null);
  assert.equal(toProductQty(developer, 1, "bucket"), null);
});

test("CSV quotes, escapes and neutralises formulas", () => {
  const csv = toCsv([{ a: "plain", b: 'say "hi", ok', c: -12.5, d: "=SUM(A1)", e: null }]);
  assert.equal(csv, 'a,b,c,d,e\r\nplain,"say ""hi"", ok",-12.5,\'=SUM(A1),');
  assert.equal(toCsv([]), "");
});
