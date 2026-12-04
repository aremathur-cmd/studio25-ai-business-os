"use server";

import { revalidatePath } from "next/cache";
import { z } from "zod";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { friendlyError, type ActionState } from "@/lib/actions";
import { formatINR } from "@/lib/format";

export async function createInvoice(_prev: ActionState, formData: FormData): Promise<ActionState> {
  await requireRole("manager", "owner");
  const ids = formData.getAll("entryId").map(String);
  const parsed = z.array(z.string().uuid()).min(1, "Tick at least one service to bill.").safeParse(ids);
  if (!parsed.success) return { error: parsed.error.issues[0]?.message };

  const supabase = await createClient();
  const { data, error } = await supabase.rpc("create_invoice", { p_entry_ids: parsed.data });
  if (error) return { error: friendlyError(error.message) };

  revalidatePath("/manager/billing");
  const inv = data as { invoice_no: string; total: number };
  return { success: `Invoice ${inv.invoice_no} raised for ${formatINR(inv.total)}.` };
}

const paymentSchema = z.object({
  invoiceId: z.string().uuid(),
  method: z.enum(["cash", "upi", "card"]),
  amount: z.coerce.number().positive("Enter the amount received."),
  reference: z.string().trim().max(40).optional(),
});

export async function recordPayment(_prev: ActionState, formData: FormData): Promise<ActionState> {
  await requireRole("manager", "owner");
  const parsed = paymentSchema.safeParse({
    invoiceId: formData.get("invoiceId"),
    method: formData.get("method"),
    amount: formData.get("amount"),
    reference: formData.get("reference") || undefined,
  });
  if (!parsed.success) return { error: parsed.error.issues[0]?.message ?? "Check the payment details." };

  const supabase = await createClient();
  const { error } = await supabase.rpc("record_payment", {
    p_invoice_id: parsed.data.invoiceId,
    p_method: parsed.data.method,
    p_amount: parsed.data.amount.toFixed(2),
    p_reference: parsed.data.method === "cash" ? null : parsed.data.reference ?? null,
  });
  if (error) return { error: friendlyError(error.message) };

  revalidatePath("/manager/billing");
  return {
    success:
      parsed.data.method === "cash"
        ? `Cash ${formatINR(parsed.data.amount)} recorded.`
        : `${parsed.data.method.toUpperCase()} ${formatINR(parsed.data.amount)} recorded. It now needs verification.`,
  };
}

const verifySchema = z.object({
  paymentId: z.string().uuid(),
  decision: z.enum(["verified", "exception"]),
  note: z.string().trim().max(300).optional(),
});

export async function verifyPayment(_prev: ActionState, formData: FormData): Promise<ActionState> {
  await requireRole("manager", "owner", "accountant");
  const parsed = verifySchema.safeParse({
    paymentId: formData.get("paymentId"),
    decision: formData.get("decision"),
    note: formData.get("note") || undefined,
  });
  if (!parsed.success) return { error: "Check the details and try again." };

  const supabase = await createClient();
  const { error } = await supabase.rpc("verify_payment", {
    p_payment_id: parsed.data.paymentId,
    p_decision: parsed.data.decision,
    p_note: parsed.data.note ?? null,
  });
  if (error) return { error: friendlyError(error.message) };

  revalidatePath("/manager/billing");
  return { success: parsed.data.decision === "verified" ? "Payment verified." : "Marked as exception." };
}
