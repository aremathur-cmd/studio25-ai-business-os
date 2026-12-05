import { test } from "node:test";
import assert from "node:assert/strict";
import { normalisePhone, leadInput, isOpen, BOARD, DROP_STAGE, PIPELINE, SIDE_STATUSES, STAGE_LABEL } from "../../lib/crm/rules.ts";

test("Indian mobile numbers are normalised to 10 digits", () => {
  assert.equal(normalisePhone("+91 98111 22333"), "9811122333");
  assert.equal(normalisePhone("098111-22333"), "9811122333");
  assert.equal(normalisePhone("12345"), null);
  assert.equal(normalisePhone("+91 5811122333"), null);
});

test("lead input validates name and phone", () => {
  assert.equal(leadInput.safeParse({ full_name: "", phone: "9811122333", source_code: "manual" }).success, false);
  assert.equal(leadInput.safeParse({ full_name: "Riya", phone: "12", source_code: "manual" }).success, false);
  const ok = leadInput.safeParse({ full_name: "Riya", phone: "+91 98111 22333", source_code: "walk_in", email: "" });
  assert.ok(ok.success && ok.data.phone === "9811122333" && ok.data.email === undefined);
});

test("every stage has a label and a board column", () => {
  for (const s of [...PIPELINE, ...SIDE_STATUSES]) {
    assert.ok(STAGE_LABEL[s], s);
    assert.equal(BOARD.filter((c) => c.stages.includes(s)).length, 1, s);
  }
});

test("paid business and closed columns are not drop targets", () => {
  assert.equal(DROP_STAGE.won, undefined);
  assert.equal(DROP_STAGE.closed, undefined);
  assert.equal(isOpen("converted"), false);
  assert.equal(isOpen("negotiation"), true);
});
