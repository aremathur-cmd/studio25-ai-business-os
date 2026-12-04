"use server";

import { revalidatePath } from "next/cache";
import { z } from "zod";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";

const schema = z.object({
  entryId: z.string().uuid(),
  decision: z.enum(["approved", "rejected"]),
  amount: z.coerce.number().min(0).max(500000),
  note: z.string().max(300).optional(),
});

export type ReviewState = { error?: string; done?: "approved" | "rejected" };

export async function reviewEntry(_prev: ReviewState, formData: FormData): Promise<ReviewState> {
  await requireRole("manager", "owner");

  const parsed = schema.safeParse({
    entryId: formData.get("entryId"),
    decision: formData.get("decision"),
    amount: formData.get("amount"),
    note: formData.get("note") || undefined,
  });
  if (!parsed.success) return { error: "Check the amount and try again." };
  if (parsed.data.decision === "rejected" && !parsed.data.note) {
    return { error: "Add a short reason before rejecting." };
  }

  const supabase = await createClient();
  const { error } = await supabase.rpc("review_service_entry", {
    p_entry_id: parsed.data.entryId,
    p_decision: parsed.data.decision,
    p_approved_amount: parsed.data.decision === "approved" ? parsed.data.amount.toFixed(2) : null,
    p_note: parsed.data.note ?? null,
  });
  if (error) return { error: error.message };

  revalidatePath("/manager/dashboard");
  return { done: parsed.data.decision };
}
