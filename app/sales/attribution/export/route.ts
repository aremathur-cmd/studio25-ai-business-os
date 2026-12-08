import { NextResponse, type NextRequest } from "next/server";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";

/** Lead-level attribution rows as CSV for the owner and accountant. Lead numbers only — no names or phone numbers. */
const DATE = /^\d{4}-\d{2}-\d{2}$/;
const cell = (v: unknown) => {
  const s = v == null ? "" : String(v);
  // Quote everything; neutralise spreadsheet formulas
  return `"${(/^[=+\-@]/.test(s) ? `'${s}` : s).replace(/"/g, '""')}"`;
};

export async function GET(req: NextRequest) {
  const ctx = await requireRole("owner", "accountant");
  const p = req.nextUrl.searchParams;
  const from = p.get("from") ?? "", to = p.get("to") ?? "";
  if (!DATE.test(from) || !DATE.test(to)) return NextResponse.json({ error: "Choose a period" }, { status: 400 });
  const branch = ctx.branches.find((b) => b.code === p.get("branch"));
  const sb = await createClient();
  const { data, error } = await sb.rpc("attribution_leads", { p_from: from, p_to: to, p_branch: branch?.id ?? null });
  if (error) return NextResponse.json({ error: error.message }, { status: 400 });
  const head = ["lead_no", "enquired", "source", "campaign", "branch", "service", "stage", "converted_on", "days_to_convert", "revenue_net", "refunded"];
  const rows = (data ?? []) as Record<string, unknown>[];
  const csv = [head.join(","), ...rows.map((r) => [r.lead_no, r.enquired, r.source, r.campaign, r.branch, r.service, r.stage,
    r.converted_on, r.days_to_convert, r.revenue, r.refunded].map(cell).join(","))].join("\r\n");
  return new NextResponse("﻿" + csv, {
    headers: {
      "content-type": "text/csv; charset=utf-8",
      "content-disposition": `attachment; filename="studio25-attribution-${from}-to-${to}${branch ? `-${branch.code}` : ""}.csv"`,
      "cache-control": "no-store",
    },
  });
}
