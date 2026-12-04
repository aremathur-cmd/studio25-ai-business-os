"use server";

import { revalidatePath } from "next/cache";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import type { ActionState } from "@/lib/actions";
import { formatINR } from "@/lib/format";
import * as payments from "@/lib/payments";

export async function createInvoice(_prev: ActionState, formData: FormData): Promise<ActionState> {
  await requireRole("manager", "owner");
  const r = await payments.createInvoice(await createClient(), { entryIds: formData.getAll("entryId").map(String) });
  if (!r.ok) return { error: r.error };
  revalidatePath("/manager/billing");
  return { success: `Invoice ${r.data.invoice_no} raised for ${formatINR(r.data.total)}.` };
}

export async function recordPayment(_prev: ActionState, formData: FormData): Promise<ActionState> {
  await requireRole("manager", "owner");
  const r = await payments.recordPayment(await createClient(), {
    invoiceId: formData.get("invoiceId"),
    method: formData.get("method"),
    amount: formData.get("amount"),
    reference: formData.get("reference") || undefined,
  });
  if (!r.ok) return { error: r.error };
  revalidatePath("/manager/billing");
  return {
    success: r.data.method === "cash"
      ? `Cash ${formatINR(r.data.amount)} recorded.`
      : `${r.data.method.toUpperCase()} ${formatINR(r.data.amount)} recorded. It now needs verification.`,
  };
}

export async function verifyPayment(_prev: ActionState, formData: FormData): Promise<ActionState> {
  await requireRole("manager", "owner", "accountant");
  const r = await payments.verifyPayment(await createClient(), {
    paymentId: formData.get("paymentId"),
    decision: formData.get("decision"),
    note: formData.get("note") || undefined,
  });
  if (!r.ok) return { error: r.error };
  revalidatePath("/manager/billing");
  return { success: r.data.status === "verified" ? "Payment verified." : "Marked as exception." };
}
