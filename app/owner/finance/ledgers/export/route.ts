import { NextResponse, type NextRequest } from "next/server";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";

/** Trial balance or journal (one row per line, Tally / Zoho import friendly) as CSV, owner and accountant. */
const DATE = /^\d{4}-\d{2}-\d{2}$/;
const cell = (v: unknown) => {
  const s = v == null ? "" : String(v);
  return `"${(/^[=+\-@]/.test(s) ? `'${s}` : s).replace(/"/g, '""')}"`;
};
type Line = { debit: number; credit: number; memo: string | null; accounts: { code: string; name: string } | null; branches: { code: string } | null };
type Entry = { entry_no: string; entry_date: string; source_type: string; narration: string; journal_lines: Line[] };

export async function GET(req: NextRequest) {
  const ctx = await requireRole("owner", "accountant");
  const p = req.nextUrl.searchParams;
  const from = p.get("from") ?? "", to = p.get("to") ?? "", kind = p.get("kind");
  if (!DATE.test(from) || !DATE.test(to)) return NextResponse.json({ error: "Choose a period" }, { status: 400 });
  const branch = ctx.branches.find((b) => b.code === p.get("branch"));
  const sb = await createClient();
  let head: string[];
  let rows: unknown[][];
  if (kind === "tb") {
    const { data, error } = await sb.rpc("trial_balance", { p_from: from, p_to: to, p_branch: branch?.id ?? null });
    if (error) return NextResponse.json({ error: error.message }, { status: 400 });
    head = ["code", "account", "type", "opening", "debit", "credit", "closing"];
    rows = ((data as { rows: Record<string, unknown>[] }).rows ?? []).map((r) => [r.code, r.name, r.type, r.opening, r.debit, r.credit, r.closing]);
  } else if (kind === "journal") {
    let q = sb.from("journal_entries")
      .select("entry_no, entry_date, source_type, narration, journal_lines(debit, credit, memo, accounts(code, name), branches(code))")
      .gte("entry_date", from).lte("entry_date", to).order("entry_date").order("entry_no").limit(5000);
    if (branch) q = q.eq("branch_id", branch.id);
    const { data, error } = await q;
    if (error) return NextResponse.json({ error: error.message }, { status: 400 });
    head = ["date", "voucher_no", "source", "narration", "account_code", "account", "branch", "debit", "credit", "memo"];
    rows = ((data ?? []) as unknown as Entry[]).flatMap((e) => e.journal_lines.map((l) =>
      [e.entry_date, e.entry_no, e.source_type, e.narration, l.accounts?.code, l.accounts?.name, l.branches?.code, l.debit || "", l.credit || "", l.memo]));
  } else {
    return NextResponse.json({ error: "Unknown export" }, { status: 400 });
  }
  const csv = [head.join(","), ...rows.map((r) => r.map(cell).join(","))].join("\r\n");
  return new NextResponse("﻿" + csv, {
    headers: {
      "content-type": "text/csv; charset=utf-8",
      "content-disposition": `attachment; filename="studio25-${kind === "tb" ? "trial-balance" : "journal"}-${from}-to-${to}${branch ? `-${branch.code}` : ""}.csv"`,
      "cache-control": "no-store",
    },
  });
}
