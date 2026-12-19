import type { SupabaseClient } from "@supabase/supabase-js";
import { z } from "zod";
import { fail, invalid, type OpResult } from "@/lib/actions";

/**
 * Supply chain (OS 03): consumption, wastage, retail, audits, transfers and
 * procurement. Every function validates its input and calls one database
 * function, which checks the caller's role and branch, runs atomically,
 * moves stock only through the immutable ledger and writes the audit log.
 */

const uuid = z.string().uuid();
const key = z.string().trim().min(8).max(120).optional();
const qty = z.coerce.number().positive("Enter a quantity above zero.").max(1_000_000);

export const VARIANTS = ["standard", "short", "long", "extra_long", "complex"] as const;
export const VARIANT_LABEL: Record<string, string> = {
  standard: "Standard / medium", short: "Short hair", medium: "Medium hair", long: "Long hair",
  extra_long: "Extra long hair", complex: "Complex / heavy",
};
export const WASTAGE_REASONS = ["damaged", "spillage", "expired", "contaminated", "transit_loss", "other"] as const;

const line = z.object({ product_id: uuid, quantity: z.coerce.number().min(0).max(100_000), unit: z.string().max(10).optional() });

async function rpc<T>(sb: SupabaseClient, fn: string, args: Record<string, unknown>): Promise<OpResult<T>> {
  const { data, error } = await sb.rpc(fn, args);
  return error ? fail(error) : { ok: true, data: data as T };
}

export const completeServiceInput = z.object({
  serviceId: uuid,
  amount: z.coerce.number().min(0, "Amount cannot be negative.").max(500000, "Amount looks too high."),
  visitId: uuid.optional(),
  customerPhone: z.string().trim().regex(/^\d{10}$/, "Enter the customer's 10-digit mobile number.").optional(),
  employeeId: uuid.optional(),
  variant: z.string().max(20).default("standard"),
  lines: z.array(line).max(40).optional(),
  clientKey: key,
  quantity: z.coerce.number().int("Enter a whole number.").min(1).max(200).default(1),
}).refine((v) => v.visitId || v.customerPhone, { message: "Choose the customer's visit." });

export type CompleteServiceResult = { entry_id: string; consumption_id: string | null; material_cost: number; flagged: boolean; replay: boolean;
  list_amount?: number; below_menu?: boolean };

/** Logs a completed service and its actual material use in one transaction (no double deduction on resubmit). */
export async function completeService(sb: SupabaseClient, raw: unknown): Promise<OpResult<CompleteServiceResult>> {
  const p = completeServiceInput.safeParse(raw);
  if (!p.success) return invalid(p.error.issues[0]?.message ?? "Check the form.");
  return rpc(sb, "complete_service", {
    p_service: p.data.serviceId, p_amount: p.data.amount.toFixed(2), p_visit: p.data.visitId ?? null,
    p_customer_phone: p.data.customerPhone ?? null, p_performed_by: p.data.employeeId ?? null,
    p_variant: p.data.variant, p_lines: p.data.lines ?? null, p_client_key: p.data.clientKey ?? null,
    p_quantity: p.data.quantity,
  });
}

export const consumptionInput = z.object({ entryId: uuid, variant: z.string().max(20).default("standard"), lines: z.array(line).max(40).optional() });
export async function recordConsumption(sb: SupabaseClient, raw: unknown) {
  const p = consumptionInput.safeParse(raw);
  if (!p.success) return invalid("Check the materials entered.");
  return rpc(sb, "record_service_consumption", { p_entry: p.data.entryId, p_variant: p.data.variant, p_lines: p.data.lines ?? null });
}

export const reviewConsumptionInput = z.object({ id: uuid, decision: z.enum(["accepted", "investigate"]), note: z.string().trim().max(300).optional() });
export async function reviewConsumption(sb: SupabaseClient, raw: unknown) {
  const p = reviewConsumptionInput.safeParse(raw);
  if (!p.success) return invalid("Choose accept or investigate.");
  return rpc(sb, "review_consumption", { p_id: p.data.id, p_decision: p.data.decision, p_note: p.data.note || null });
}

export const wastageInput = z.object({
  branchId: uuid, productId: uuid, quantity: qty, unit: z.string().max(10).optional(),
  reason: z.enum(WASTAGE_REASONS), batchId: uuid.optional(), note: z.string().trim().max(300).optional(), clientKey: key,
});
export async function recordWastage(sb: SupabaseClient, raw: unknown) {
  const p = wastageInput.safeParse(raw);
  if (!p.success) return invalid(p.error.issues[0]?.message ?? "Check the wastage details.");
  return rpc<{ id: string; value: number; replay: boolean }>(sb, "record_wastage", {
    p_branch: p.data.branchId, p_product: p.data.productId, p_quantity: p.data.quantity, p_unit: p.data.unit || null,
    p_reason: p.data.reason, p_batch: p.data.batchId ?? null, p_note: p.data.note || null, p_client_key: p.data.clientKey ?? null,
  });
}

export const retailInput = z.object({
  branchId: uuid, productId: uuid, packs: z.coerce.number().int("Whole packs only.").positive().max(100),
  method: z.enum(["cash", "upi", "card"]), unitPrice: z.coerce.number().min(0).optional(), clientKey: key,
});
export async function recordRetailSale(sb: SupabaseClient, raw: unknown) {
  const p = retailInput.safeParse(raw);
  if (!p.success) return invalid(p.error.issues[0]?.message ?? "Check the sale.");
  return rpc<{ id: string; amount: number }>(sb, "record_retail_sale", {
    p_branch: p.data.branchId, p_product: p.data.productId, p_packs: p.data.packs, p_method: p.data.method,
    p_unit_price: p.data.unitPrice ?? null, p_customer: null, p_client_key: p.data.clientKey ?? null,
  });
}

export const levelsInput = z.object({ branchId: uuid, productId: uuid, min: z.coerce.number().min(0), max: z.coerce.number().min(0) });
export async function setStockLevels(sb: SupabaseClient, raw: unknown) {
  const p = levelsInput.safeParse(raw);
  if (!p.success) return invalid("Enter minimum and maximum levels.");
  return rpc(sb, "set_stock_levels", { p_branch: p.data.branchId, p_product: p.data.productId, p_min: p.data.min, p_max: p.data.max });
}

export const transferInput = z.object({
  fromBranch: uuid, toBranch: uuid, lines: z.array(line.extend({ quantity: qty })).min(1, "Add a product.").max(30),
  note: z.string().trim().max(300).optional(), source: z.enum(["manual", "recommendation"]).default("manual"), clientKey: key,
});
export async function requestTransfer(sb: SupabaseClient, raw: unknown) {
  const p = transferInput.safeParse(raw);
  if (!p.success) return invalid(p.error.issues[0]?.message ?? "Check the transfer.");
  return rpc<{ id: string; transfer_no: string; replay: boolean }>(sb, "request_stock_transfer", {
    p_from: p.data.fromBranch, p_to: p.data.toBranch, p_lines: p.data.lines, p_note: p.data.note || null,
    p_source: p.data.source, p_client_key: p.data.clientKey ?? null,
  });
}

export const decisionInput = z.object({ id: uuid, decision: z.enum(["approved", "rejected"]), note: z.string().trim().max(300).optional() });
export async function reviewTransfer(sb: SupabaseClient, raw: unknown) {
  const p = decisionInput.safeParse(raw);
  if (!p.success) return invalid("Choose approve or reject.");
  return rpc(sb, "review_stock_transfer", { p_id: p.data.id, p_decision: p.data.decision, p_note: p.data.note || null });
}
export async function dispatchTransfer(sb: SupabaseClient, id: unknown) {
  const p = uuid.safeParse(id);
  return p.success ? rpc(sb, "dispatch_stock_transfer", { p_id: p.data }) : invalid("Invalid transfer.");
}
export async function receiveTransfer(sb: SupabaseClient, id: unknown) {
  const p = uuid.safeParse(id);
  return p.success ? rpc(sb, "receive_stock_transfer", { p_id: p.data, p_lines: null }) : invalid("Invalid transfer.");
}

export const requisitionInput = z.object({
  branchId: uuid, lines: z.array(z.object({ product_id: uuid, packs: z.coerce.number().positive().max(10_000) })).min(1, "Add a product.").max(40),
  reason: z.string().trim().max(300).optional(), source: z.enum(["manual", "recommendation"]).default("manual"), clientKey: key,
});
export async function createRequisition(sb: SupabaseClient, raw: unknown) {
  const p = requisitionInput.safeParse(raw);
  if (!p.success) return invalid(p.error.issues[0]?.message ?? "Check the requisition.");
  return rpc<{ id: string; requisition_no: string; replay: boolean }>(sb, "create_purchase_requisition", {
    p_branch: p.data.branchId, p_lines: p.data.lines, p_reason: p.data.reason || null, p_source: p.data.source,
    p_client_key: p.data.clientKey ?? null,
  });
}
export async function reviewRequisition(sb: SupabaseClient, raw: unknown) {
  const p = decisionInput.safeParse(raw);
  if (!p.success) return invalid("Choose approve or reject.");
  return rpc(sb, "review_purchase_requisition", { p_id: p.data.id, p_decision: p.data.decision, p_note: p.data.note || null });
}
export async function orderRequisition(sb: SupabaseClient, id: unknown) {
  const p = uuid.safeParse(id);
  return p.success ? rpc<{ orders: { po_no: string; total: number }[] }>(sb, "order_requisition", { p_requisition: p.data }) : invalid("Invalid requisition.");
}

export const receiveInput = z.object({
  poId: uuid,
  lines: z.array(z.object({ po_line_id: uuid, packs: z.coerce.number().min(0).max(10_000), batch_no: z.string().trim().max(40).optional(),
    expiry_date: z.string().regex(/^\d{4}-\d{2}-\d{2}$/).optional() })).min(1),
  supplierInvoiceNo: z.string().trim().max(40).optional(), note: z.string().trim().max(300).optional(), clientKey: key,
});
export async function receiveGoods(sb: SupabaseClient, raw: unknown) {
  const p = receiveInput.safeParse(raw);
  if (!p.success) return invalid(p.error.issues[0]?.message ?? "Check the quantities received.");
  return rpc<{ grn_no: string; value: number; po_status: string; replay: boolean }>(sb, "receive_goods", {
    p_po: p.data.poId, p_lines: p.data.lines.filter((l) => l.packs > 0), p_supplier_invoice_no: p.data.supplierInvoiceNo || null,
    p_note: p.data.note || null, p_client_key: p.data.clientKey ?? null, p_received_on: null,
  });
}

export const supplierInvoiceInput = z.object({
  poId: uuid, invoiceNo: z.string().trim().min(1, "Enter the invoice number.").max(40),
  invoiceDate: z.string().regex(/^\d{4}-\d{2}-\d{2}$/, "Enter the invoice date."), amount: z.coerce.number().min(0),
});
export async function recordSupplierInvoice(sb: SupabaseClient, raw: unknown) {
  const p = supplierInvoiceInput.safeParse(raw);
  if (!p.success) return invalid(p.error.issues[0]?.message ?? "Check the invoice.");
  return rpc<{ status: string; difference: number; received_value: number }>(sb, "record_supplier_invoice", {
    p_po: p.data.poId, p_invoice_no: p.data.invoiceNo, p_invoice_date: p.data.invoiceDate, p_amount: p.data.amount,
  });
}

export { toCsv } from "./csv";
export { toProductQty, UNITS } from "./units";
