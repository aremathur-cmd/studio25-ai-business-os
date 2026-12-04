"use server";

import { revalidatePath } from "next/cache";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import type { ActionState } from "@/lib/actions";
import { reviewDayEnd as review } from "@/lib/operations";

export async function reviewDayEnd(_prev: ActionState, formData: FormData): Promise<ActionState> {
  await requireRole("owner");
  const r = await review(await createClient(), {
    closingId: formData.get("closingId"),
    decision: formData.get("decision"),
    note: formData.get("note") || undefined,
  });
  if (!r.ok) return { error: r.error };
  revalidatePath("/owner/finance");
  revalidatePath("/manager/day-end");
  return { success: r.data.status === "approved" ? "Approved and locked." : "Returned to the manager." };
}
