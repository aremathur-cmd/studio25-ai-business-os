"use server";

import { revalidatePath } from "next/cache";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { fail, type ActionState } from "@/lib/actions";
import { parseBankStatement } from "@/lib/accounting/rules";

/** Server actions for payment matching and the accounting ledgers (owner and accountant). */

const str = (f: FormData, k: string) => {
  const v = f.get(k);
  return v === null || String(v).trim() === "" ? undefined : String(v).trim();
};
const num = (f: FormData, k: string) => {
  const v = str(f, k);
  if (v === undefined) return 0;
  const n = Number(v.replace(/[₹,\s]/g, ""));
  return Number.isFinite(n) ? n : NaN;
};
const DATE = /^\d{4}-\d{2}-\d{2}$/;
const plural = (n: number, w: string) => `${n} ${w}${n === 1 ? "" : "s"}`;
const matching = () => revalidatePath("/owner/finance/payment-matching");
const books = () => revalidatePath("/owner/finance/ledgers");

// ---------- Payment matching ----------
export async function saveFinanceSettingsAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner");
  const trusted = (str(f, "trusted") ?? "").split(/[\s,;]+/).filter(Boolean);
  const { error } = await (await createClient()).rpc("save_finance_settings", { p_trusted: trusted, p_window: num(f, "window") });
  if (error) return { error: fail(error).error };
  matching();
  return { success: `Saved. ${plural(trusted.length, "trusted sender")}.` };
}

export async function importStatementAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner", "accountant");
  let text = str(f, "paste") ?? "";
  const file = f.get("file");
  if (file instanceof File && file.size > 0) {
    if (file.size > 2_000_000) return { error: "The file is larger than 2 MB. Export a shorter period." };
    if (!/\.(csv|txt|tsv)$/i.test(file.name)) return { error: "Upload the statement as CSV (in your bank's net banking: Download → CSV)." };
    text = await file.text();
  }
  if (!text.trim()) return { error: "Upload a CSV or paste the statement." };
  const parsed = parseBankStatement(text);
  if (parsed.error) return { error: parsed.error };
  const { data, error } = await (await createClient()).rpc("import_bank_statement", { p_rows: parsed.rows });
  if (error) return { error: fail(error).error };
  const d = data as { added: number; already_had: number; matched: number; exceptions: number; unmatched: number; invalid: number };
  matching();
  return { success: `${plural(d.added, "credit line")} added (${d.already_had} already imported, ${parsed.skipped} debits or blank lines ignored). ` +
    `${d.matched} reconciled to payments, ${d.exceptions} need a look, ${d.unmatched} had no matching payment.` };
}

export async function rematchAction(): Promise<ActionState> {
  await requireRole("owner", "accountant");
  const { data, error } = await (await createClient()).rpc("run_payment_matching");
  if (error) return { error: fail(error).error };
  matching();
  const d = data as { tried: number; matched: number };
  return { success: `Tried ${plural(d.tried, "waiting message")}; ${d.matched} matched.` };
}

export async function verifyMatchedAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner", "accountant");
  const { data, error } = await (await createClient()).rpc("verify_matched_payments", { p_branch: str(f, "branch") ?? null });
  if (error) return { error: fail(error).error };
  matching();
  revalidatePath("/owner/finance");
  return { success: `${plural((data as { verified: number }).verified, "payment")} verified.` };
}

export async function resolveEvidenceAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner", "accountant");
  const action = str(f, "action");
  const { error } = await (await createClient()).rpc("resolve_evidence", {
    p_id: str(f, "id"), p_action: action, p_note: str(f, "note") ?? null, p_payment: str(f, "payment") ?? null,
  });
  if (error) return { error: fail(error).error };
  matching();
  return { success: action === "link" ? "Linked." : action === "ignore" ? "Ignored." : action === "unlink" ? "Unlinked." : "Tried again." };
}

// ---------- Ledgers ----------
export async function postLedgersAction(): Promise<ActionState> {
  await requireRole("owner", "accountant");
  const { data, error } = await (await createClient()).rpc("post_ledgers");
  if (error) return { error: fail(error).error };
  books();
  const d = data as Record<string, number>;
  const n = Object.values(d).reduce((a, b) => a + b, 0);
  return { success: n === 0 ? "Nothing new to post." : `Posted ${plural(n, "entry")}: ${d.day_ends} day-ends, ${d.goods_receipts} goods receipts, ` +
    `${d.supplier_payments} supplier payments, ${d.payroll + d.payroll_paid} payroll, ${d.salary_advances} advances, ${d.ad_spend} ad spend, ${d.opening_stock} opening stock.` };
}

export async function recordExpenseAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner", "accountant");
  const date = str(f, "date") ?? "";
  if (!DATE.test(date)) return { error: "Choose a date." };
  const amount = num(f, "amount");
  if (!(amount > 0)) return { error: "Enter an amount above zero." };
  const { data, error } = await (await createClient()).rpc("record_expense", {
    p_date: date, p_account: str(f, "account"), p_amount: amount, p_paid_from: str(f, "paid_from"), p_note: str(f, "note") ?? null,
    p_branch: str(f, "branch") ?? null,
  });
  if (error) return { error: fail(error).error };
  books();
  return { success: `Recorded as ${(data as { entry_no: string }).entry_no}.` };
}

export async function manualJournalAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner", "accountant");
  const date = str(f, "date") ?? "";
  if (!DATE.test(date)) return { error: "Choose a date." };
  const lines = [];
  for (let i = 0; i < 6; i++) {
    const account = str(f, `acc${i}`);
    const dr = num(f, `dr${i}`), cr = num(f, `cr${i}`);
    if (Number.isNaN(dr) || Number.isNaN(cr)) return { error: `Line ${i + 1}: amounts must be numbers.` };
    if (!account && !dr && !cr) continue;
    if (!account) return { error: `Line ${i + 1}: choose an account.` };
    if (dr && cr) return { error: `Line ${i + 1}: enter either a debit or a credit, not both.` };
    lines.push({ account_id: account, dr, cr, branch_id: str(f, `br${i}`) ?? null });
  }
  const { data, error } = await (await createClient()).rpc("post_manual_journal", {
    p_date: date, p_narration: str(f, "narration") ?? "", p_lines: lines, p_branch: null,
  });
  if (error) return { error: fail(error).error };
  books();
  return { success: `Posted ${(data as { entry_no: string }).entry_no}.` };
}

export async function reverseJournalAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner", "accountant");
  const { data, error } = await (await createClient()).rpc("reverse_journal", { p_entry: str(f, "id"), p_reason: str(f, "reason") ?? "" });
  if (error) return { error: fail(error).error };
  books();
  return { success: `Reversed by ${(data as { entry_no: string }).entry_no}.` };
}

export async function lockBooksAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner");
  const until = str(f, "until") ?? null;
  if (until && !DATE.test(until)) return { error: "Choose a date." };
  const { error } = await (await createClient()).rpc("lock_books", { p_until: until });
  if (error) return { error: fail(error).error };
  books();
  return { success: until ? `Books locked up to ${until}.` : "Books unlocked." };
}

export async function addAccountAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner", "accountant");
  const { error } = await (await createClient()).rpc("add_account", {
    p_code: str(f, "code") ?? "", p_name: str(f, "name") ?? "", p_type: str(f, "type") ?? "", p_grp: str(f, "grp") ?? null,
  });
  if (error) return { error: fail(error).error };
  books();
  return { success: "Account added." };
}
