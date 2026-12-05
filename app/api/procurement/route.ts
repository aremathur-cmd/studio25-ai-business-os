import { NextResponse } from "next/server";
import { apiPost } from "@/lib/api";
import { createClient } from "@/lib/supabase/server";
import { invalid } from "@/lib/actions";
import { createRequisition, orderRequisition, receiveGoods, recordSupplierInvoice, reviewRequisition } from "@/lib/inventory";

/** GET /api/procurement?branch=<id> — deterministic procurement recommendations (nothing is executed). */
export async function GET(req: Request) {
  const sb = await createClient();
  const { data: auth } = await sb.auth.getUser();
  if (!auth.user) return NextResponse.json({ error: "Sign in required" }, { status: 401 });
  const branch = new URL(req.url).searchParams.get("branch");
  const { data, error } = await sb.rpc("procurement_recommendations", { p_branch: branch && /^[0-9a-f-]{36}$/i.test(branch) ? branch : null });
  return error ? NextResponse.json({ error: error.message }, { status: 400 }) : NextResponse.json({ data });
}

/**
 * POST /api/procurement  (Idempotency-Key required)
 *  { action: "requisition", branchId, lines: [{ product_id, packs }], reason? }
 *  { action: "approve" | "reject", id, note? }           owner
 *  { action: "order", id }                                owner: one PO per supplier from an approved requisition
 *  { action: "receive", poId, lines: [{ po_line_id, packs, batch_no?, expiry_date? }], supplierInvoiceNo? }
 *  { action: "invoice", poId, invoiceNo, invoiceDate, amount }   owner / accountant
 */
export const POST = apiPost("/api/procurement", ({ sb, body }) => {
  const b = (body ?? {}) as Record<string, unknown>;
  switch (b.action) {
    case "requisition": return createRequisition(sb, b);
    case "approve": return reviewRequisition(sb, { ...b, decision: "approved" });
    case "reject": return reviewRequisition(sb, { ...b, decision: "rejected" });
    case "order": return orderRequisition(sb, b.id);
    case "receive": return receiveGoods(sb, b);
    case "invoice": return recordSupplierInvoice(sb, b);
    default: return Promise.resolve(invalid("Unknown action"));
  }
}, { idempotent: true });
