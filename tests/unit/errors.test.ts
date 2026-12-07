import { test } from "node:test";
import assert from "node:assert/strict";
import { friendlyError } from "../../lib/actions.ts";

test("raw database rule messages become plain English", () => {
  assert.match(friendlyError('ERROR: duplicate key value violates unique constraint "marketing_assets_url_once"'), /already exists/);
  assert.match(friendlyError('new row for relation "leads" violates check constraint "leads_phone_check"'), /not in the right format/);
  assert.match(friendlyError('insert or update on table "x" violates foreign key constraint "y"'), /no longer exists/);
  assert.match(friendlyError('null value in column "title" violates not-null constraint'), /required detail is missing/);
});

test("our own clear messages pass through unchanged", () => {
  assert.equal(friendlyError('This link is already in the library as "Gallery" (approved). Edit that entry instead, or retire it first.'),
    'This link is already in the library as "Gallery" (approved). Edit that entry instead, or retire it first.');
  assert.equal(friendlyError("Enter the link"), "Enter the link");
  assert.equal(friendlyError(undefined), "Something went wrong. Please try again.");
});
