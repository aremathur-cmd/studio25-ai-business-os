import { NextResponse, type NextRequest } from "next/server";
import { createClient } from "@/lib/supabase/server";

/** GET /api/analytics?from=YYYY-MM-DD&to=YYYY-MM-DD — branch revenue and collections the caller may see. */
export async function GET(req: NextRequest) {
  const sb = await createClient();
  const { data: auth } = await sb.auth.getUser();
  if (!auth.user) return NextResponse.json({ error: "Sign in required" }, { status: 401 });

  const from = req.nextUrl.searchParams.get("from");
  const to = req.nextUrl.searchParams.get("to");
  const ymd = /^\d{4}-\d{2}-\d{2}$/;
  if (!from || !to || !ymd.test(from) || !ymd.test(to)) {
    return NextResponse.json({ error: "Pass from and to as YYYY-MM-DD" }, { status: 400 });
  }

  const [revenue, collections] = await Promise.all([
    sb.rpc("branch_summary", { p_from: `${from}T00:00:00+05:30`, p_to: `${to}T23:59:59.999+05:30` }),
    sb.rpc("collections_summary", { p_from: from, p_to: to }),
  ]);
  if (revenue.error || collections.error) {
    return NextResponse.json({ error: "Could not load analytics" }, { status: 400 });
  }
  return NextResponse.json({ data: { period: { from, to }, revenue: revenue.data, collections: collections.data } });
}
