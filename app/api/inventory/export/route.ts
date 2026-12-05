import { NextResponse, type NextRequest } from "next/server";
import { createClient } from "@/lib/supabase/server";
import { toCsv } from "@/lib/inventory/csv";
import { istDate } from "@/lib/format";

/**
 * GET /api/inventory/export?report=…  — CSV download of an inventory report.
 * Reports run as the signed-in user, so row-level security limits what is exported.
 *   report = stock | ledger | movements | expiry | consumption | profitability | recommendations | spend | prices
 *   branch = branch id (required for stock, ledger, movements), from / to = YYYY-MM-DD, group = service | employee | branch | category | customer | month
 */
const DATE = /^\d{4}-\d{2}-\d{2}$/;
const GROUPS = new Set(["service", "employee", "branch", "category", "customer", "month", "product"]);

export async function GET(req: NextRequest) {
  const sb = await createClient();
  const { data: auth } = await sb.auth.getUser();
  if (!auth.user) return NextResponse.json({ error: "Sign in required" }, { status: 401 });

  const q = req.nextUrl.searchParams;
  const report = q.get("report") ?? "";
  const branch = q.get("branch") || null;
  const from = DATE.test(q.get("from") ?? "") ? q.get("from")! : istDate(-30);
  const to = DATE.test(q.get("to") ?? "") ? q.get("to")! : istDate();
  const group = GROUPS.has(q.get("group") ?? "") ? q.get("group")! : "service";
  if (branch && !/^[0-9a-f-]{36}$/i.test(branch)) return NextResponse.json({ error: "Invalid branch" }, { status: 400 });

  const needsBranch = ["stock", "ledger", "movements"].includes(report);
  if (needsBranch && !branch) return NextResponse.json({ error: "Choose a branch" }, { status: 400 });

  const calls: Record<string, () => PromiseLike<{ data: unknown; error: { message: string } | null }>> = {
    stock: () => sb.rpc("stock_status", { p_branch: branch }),
    ledger: () => sb.rpc("stock_ledger_summary", { p_branch: branch, p_from: from, p_to: to }),
    movements: () => sb.rpc("stock_movement_history", { p_branch: branch, p_product: null, p_limit: 1000 }),
    expiry: () => sb.rpc("expiring_batches", { p_branch: branch, p_days: Number(q.get("days") ?? 60) || 60 }),
    consumption: () => sb.rpc("consumption_report", { p_from: from, p_to: to, p_group: group, p_branch: branch }),
    profitability: () => sb.rpc("service_profitability", { p_from: from, p_to: to, p_group: group, p_branch: branch }),
    recommendations: () => sb.rpc("procurement_recommendations", { p_branch: branch }),
    spend: () => sb.rpc("procurement_spend", { p_from: from, p_to: to }),
    prices: () => sb.rpc("supplier_price_comparison", { p_product: null }),
  };
  const call = calls[report];
  if (!call) return NextResponse.json({ error: "Unknown report" }, { status: 400 });

  const { data, error } = await call();
  if (error) return NextResponse.json({ error: error.message }, { status: 400 });
  const rows = (Array.isArray(data) ? data : []) as Record<string, unknown>[];
  return new NextResponse(toCsv(rows), {
    headers: {
      "Content-Type": "text/csv; charset=utf-8",
      "Content-Disposition": `attachment; filename="studio25-${report}-${to}.csv"`,
      "Cache-Control": "no-store",
    },
  });
}
