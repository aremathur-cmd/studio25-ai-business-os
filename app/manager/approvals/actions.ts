"use server";

import { revalidatePath } from "next/cache";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { reviewService } from "@/lib/operations";

export type ReviewState = { error?: string; done?: "approved" | "rejected" };

export async function reviewEntry(_prev: ReviewState, formData: FormData): Promise<ReviewState> {
  await requireRole("manager", "owner");
  const decision = formData.get("decision") === "rejected" ? "rejected" : "approved";
  const result = await reviewService(await createClient(), {
    entryId: formData.get("entryId"),
    decision,
    amount: formData.get("amount"),
    note: formData.get("note") || undefined,
  });
  if (!result.ok) return { error: result.error };
  revalidatePath("/manager/approvals");
  revalidatePath("/manager/dashboard");
  return { done: decision };
}
