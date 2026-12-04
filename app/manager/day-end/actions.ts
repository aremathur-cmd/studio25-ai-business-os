"use server";

import { revalidatePath } from "next/cache";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import type { ActionState } from "@/lib/actions";
import { formatINR } from "@/lib/format";
import { submitDayEnd as submit } from "@/lib/operations";

export async function submitDayEnd(_prev: ActionState, formData: FormData): Promise<ActionState> {
  await requireRole("manager", "owner");
  const r = await submit(await createClient(), {
    branchId: formData.get("branchId"),
    date: formData.get("date"),
    cashCounted: formData.get("cashCounted"),
    note: formData.get("note") || undefined,
  });
  if (!r.ok) return { error: r.error };
  revalidatePath("/manager/day-end");
  revalidatePath("/owner/finance");
  const v = Number(r.data.cash_variance);
  return {
    success: v === 0
      ? "Submitted to the owner for approval. Cash matches."
      : `Submitted to the owner. Cash ${v > 0 ? "over" : "short"} by ${formatINR(Math.abs(v))}.`,
  };
}
