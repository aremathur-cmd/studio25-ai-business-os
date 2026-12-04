import type { SupabaseClient } from "@supabase/supabase-js";
import { z } from "zod";
import { fail, invalid, type OpResult } from "@/lib/actions";

/** Billing and payments: consolidated invoices, cash / UPI / card, verification. */

export const invoiceInput = z.object({
  entryIds: z.array(z.string().uuid()).min(1, "Tick at least one service to bill."),
});

export async function createInvoice(sb: SupabaseClient, raw: unknown): Promise<OpResult<{ id: string; invoice_no: string; total: number }>> {
  const p = invoiceInput.safeParse(raw);
  if (!p.success) return invalid(p.error.issues[0]?.message ?? "Invalid invoice request.");
  const { data, error } = await sb.rpc("create_invoice", { p_entry_ids: p.data.entryIds });
  return error ? fail(error) : { ok: true, data };
}

export const paymentInput = z.object({
  invoiceId: z.string().uuid(),
  method: z.enum(["cash", "upi", "card"]),
  amount: z.coerce.number().positive("Enter the amount received."),
  reference: z.string().trim().max(40).optional(),
});

export async function recordPayment(sb: SupabaseClient, raw: unknown): Promise<OpResult<{ id: string; method: string; amount: number; status: string }>> {
  const p = paymentInput.safeParse(raw);
  if (!p.success) return invalid(p.error.issues[0]?.message ?? "Check the payment details.");
  const { data, error } = await sb.rpc("record_payment", {
    p_invoice_id: p.data.invoiceId,
    p_method: p.data.method,
    p_amount: p.data.amount.toFixed(2),
    p_reference: p.data.method === "cash" ? null : p.data.reference || null,
  });
  return error ? fail(error) : { ok: true, data };
}

export const verifyInput = z.object({
  paymentId: z.string().uuid(),
  decision: z.enum(["verified", "exception"]),
  note: z.string().trim().max(300).optional(),
});

export async function verifyPayment(sb: SupabaseClient, raw: unknown): Promise<OpResult<{ id: string; status: string }>> {
  const p = verifyInput.safeParse(raw);
  if (!p.success) return invalid("Check the verification details.");
  const { data, error } = await sb.rpc("verify_payment", {
    p_payment_id: p.data.paymentId,
    p_decision: p.data.decision,
    p_note: p.data.note || null,
  });
  return error ? fail(error) : { ok: true, data };
}
