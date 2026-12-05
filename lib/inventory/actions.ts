"use server";

import { revalidatePath } from "next/cache";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import type { ActionState } from "@/lib/actions";
import { formatINR } from "@/lib/format";
import * as inv from "@/lib/inventory";

/** Server actions for the inventory and procurement screens. */

const str = (f: FormData, k: string) => {
  const v = f.get(k);
  return v === null || v === "" ? undefined : String(v);
};

function refresh() {
  for (const p of ["/manager/inventory", "/owner/inventory", "/owner/procurement", "/owner/profitability", "/manager/approvals"]) {
    revalidatePath(p);
  }
}

/** Rows posted as name="line.<productId>" value="<qty>" (and optional unit.<productId>). */
function linesFrom(f: FormData, prefix: string, field: "quantity" | "packs") {
  const out: Record<string, unknown>[] = [];
  for (const [k, v] of f.entries()) {
    if (!k.startsWith(prefix) || String(v).trim() === "") continue;
    const id = k.slice(prefix.length);
    const n = Number(v);
    if (!Number.isFinite(n) || n <= 0) continue;
    out.push({ product_id: id, [field]: n, ...(f.get(`unit.${id}`) ? { unit: String(f.get(`unit.${id}`)) } : {}) });
  }
  return out;
}

export async function wastageAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("manager", "owner");
  const r = await inv.recordWastage(await createClient(), {
    branchId: str(f, "branchId"), productId: str(f, "productId"), quantity: str(f, "quantity"), unit: str(f, "unit"),
    reason: str(f, "reason"), batchId: str(f, "batchId"), note: str(f, "note"), clientKey: str(f, "clientKey"),
  });
  if (!r.ok) return { error: r.error };
  refresh();
  return { success: r.data.replay ? "Already recorded." : `Wastage of ${formatINR(r.data.value)} recorded.` };
}

export async function retailAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("manager", "owner", "receptionist");
  const r = await inv.recordRetailSale(await createClient(), {
    branchId: str(f, "branchId"), productId: str(f, "productId"), packs: str(f, "packs"), method: str(f, "method"),
    clientKey: str(f, "clientKey"),
  });
  if (!r.ok) return { error: r.error };
  refresh();
  return { success: `Sale of ${formatINR(r.data.amount)} recorded; stock updated.` };
}

export async function levelsAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("manager", "owner");
  const r = await inv.setStockLevels(await createClient(), {
    branchId: str(f, "branchId"), productId: str(f, "productId"), min: str(f, "min"), max: str(f, "max"),
  });
  if (!r.ok) return { error: r.error };
  refresh();
  return { success: "Levels saved." };
}

export async function reviewConsumptionAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("manager", "owner");
  const r = await inv.reviewConsumption(await createClient(), { id: str(f, "id"), decision: str(f, "decision"), note: str(f, "note") });
  if (!r.ok) return { error: r.error };
  refresh();
  return { success: "Review saved." };
}

export async function requestTransferAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("manager", "owner");
  const lines = f.get("productId")
    ? [{ product_id: str(f, "productId"), quantity: str(f, "quantity"), ...(str(f, "unit") ? { unit: str(f, "unit") } : {}) }]
    : linesFrom(f, "line.", "quantity");
  const r = await inv.requestTransfer(await createClient(), {
    fromBranch: str(f, "fromBranch"), toBranch: str(f, "toBranch"), lines, note: str(f, "note"),
    source: str(f, "source") ?? "manual", clientKey: str(f, "clientKey"),
  });
  if (!r.ok) return { error: r.error };
  refresh();
  return { success: r.data.replay ? `Already requested as ${r.data.transfer_no}.` : `Transfer ${r.data.transfer_no} requested; it now needs owner approval.` };
}

export async function reviewTransferAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner");
  const r = await inv.reviewTransfer(await createClient(), { id: str(f, "id"), decision: str(f, "decision"), note: str(f, "note") });
  if (!r.ok) return { error: r.error };
  refresh();
  return { success: "Saved." };
}

export async function moveTransferAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("manager", "owner");
  const sb = await createClient();
  const r = str(f, "step") === "receive" ? await inv.receiveTransfer(sb, str(f, "id")) : await inv.dispatchTransfer(sb, str(f, "id"));
  if (!r.ok) return { error: r.error };
  refresh();
  return { success: str(f, "step") === "receive" ? "Received; stock added." : "Dispatched; stock deducted." };
}

export async function requisitionAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("manager", "owner");
  const lines = f.get("productId")
    ? [{ product_id: str(f, "productId"), packs: str(f, "packs") }]
    : linesFrom(f, "packs.", "packs");
  const r = await inv.createRequisition(await createClient(), {
    branchId: str(f, "branchId"), lines, reason: str(f, "reason"), source: str(f, "source") ?? "manual", clientKey: str(f, "clientKey"),
  });
  if (!r.ok) return { error: r.error };
  refresh();
  return { success: r.data.replay ? `Already raised as ${r.data.requisition_no}.` : `Requisition ${r.data.requisition_no} sent for owner approval.` };
}

export async function reviewRequisitionAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner");
  const sb = await createClient();
  const r = await inv.reviewRequisition(sb, { id: str(f, "id"), decision: str(f, "decision"), note: str(f, "note") });
  if (!r.ok) return { error: r.error };
  if (str(f, "decision") === "approved" && str(f, "order") === "yes") {
    const o = await inv.orderRequisition(sb, str(f, "id"));
    if (!o.ok) return { error: `Approved, but ordering failed: ${o.error}` };
    refresh();
    return { success: `Approved and ordered: ${o.data.orders.map((x) => x.po_no).join(", ")}.` };
  }
  refresh();
  return { success: str(f, "decision") === "approved" ? "Approved." : "Rejected." };
}

export async function orderRequisitionAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner");
  const o = await inv.orderRequisition(await createClient(), str(f, "id"));
  if (!o.ok) return { error: o.error };
  refresh();
  return { success: `Purchase orders issued: ${o.data.orders.map((x) => `${x.po_no} (${formatINR(x.total)})`).join(", ")}.` };
}

export async function receiveGoodsAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("manager", "owner");
  const lines: Record<string, unknown>[] = [];
  for (const [k, v] of f.entries()) {
    if (!k.startsWith("packs.")) continue;
    const id = k.slice(6);
    if (String(v).trim() === "" || Number(v) <= 0) continue;
    lines.push({ po_line_id: id, packs: Number(v), batch_no: str(f, `batch.${id}`), expiry_date: str(f, `expiry.${id}`) });
  }
  if (lines.length === 0) return { error: "Enter the packs received." };
  const r = await inv.receiveGoods(await createClient(), {
    poId: str(f, "poId"), lines, supplierInvoiceNo: str(f, "supplierInvoiceNo"), clientKey: str(f, "clientKey"),
  });
  if (!r.ok) return { error: r.error };
  refresh();
  return { success: r.data.replay ? "Already received." : `${r.data.grn_no} posted (${formatINR(r.data.value)}); order ${r.data.po_status.replace("_", " ")}.` };
}

export async function supplierInvoiceAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner", "accountant");
  const r = await inv.recordSupplierInvoice(await createClient(), {
    poId: str(f, "poId"), invoiceNo: str(f, "invoiceNo"), invoiceDate: str(f, "invoiceDate"), amount: str(f, "amount"),
  });
  if (!r.ok) return { error: r.error };
  refresh();
  return r.data.status === "matched"
    ? { success: "Matched to goods received." }
    : { error: `Recorded with a difference of ${formatINR(r.data.difference)} against goods received (${formatINR(r.data.received_value)}). Resolve before paying.` };
}

export async function payInvoiceAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner", "accountant");
  const sb = await createClient();
  const { error } = await sb.rpc("mark_supplier_invoice_paid", { p_id: str(f, "id"), p_paid_on: null });
  if (error) return { error: error.message };
  refresh();
  return { success: "Marked paid." };
}

export async function auditAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("manager", "owner");
  const sb = await createClient();
  const step = str(f, "step");
  if (step === "start") {
    const { data, error } = await sb.rpc("start_stock_audit", { p_branch: str(f, "branchId"), p_category: str(f, "category") ?? null });
    if (error) return { error: error.message };
    refresh();
    return { success: `Count ${data.audit_no} started with ${data.lines} products.` };
  }
  if (step === "submit") {
    const counts: { product_id: string; counted_qty: number }[] = [];
    for (const [k, v] of f.entries()) {
      if (k.startsWith("count.") && String(v).trim() !== "") counts.push({ product_id: k.slice(6), counted_qty: Number(v) });
    }
    const { error } = await sb.rpc("submit_stock_audit", { p_audit: str(f, "id"), p_counts: counts });
    if (error) return { error: error.message };
    refresh();
    return { success: "Count submitted for owner approval." };
  }
  await requireRole("owner");
  const { data, error } = await sb.rpc("review_stock_audit", { p_audit: str(f, "id"), p_decision: str(f, "decision"), p_note: str(f, "note") ?? null });
  if (error) return { error: error.message };
  refresh();
  return { success: data.status === "approved" ? `Approved: ${data.adjustments} adjustments posted.` : "Rejected." };
}

export async function settingsAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner");
  const sb = await createClient();
  const { error } = await sb.rpc("update_inventory_settings", {
    p_allow_negative: f.get("allowNegative") === "on",
    p_variance_threshold: Number(str(f, "threshold") ?? 15),
    p_expiry_alert_days: Number(str(f, "expiryDays") ?? 60),
  });
  if (error) return { error: error.message };
  refresh();
  return { success: "Inventory policy saved." };
}

export async function bomAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner");
  const sb = await createClient();
  const { error } = await sb.rpc("set_bom_line", {
    p_service: str(f, "serviceId"), p_variant: str(f, "variant") ?? "standard", p_product: str(f, "productId"),
    p_quantity: Number(str(f, "quantity") ?? 0), p_unit: str(f, "unit") ?? null,
  });
  if (error) return { error: error.message };
  refresh();
  revalidatePath("/owner/inventory/bom");
  return { success: Number(str(f, "quantity") ?? 0) === 0 ? "Line removed." : "Saved." };
}
