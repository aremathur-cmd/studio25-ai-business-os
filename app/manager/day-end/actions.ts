"use server";

import { revalidatePath } from "next/cache";
import { z } from "zod";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { friendlyError, type ActionState } from "@/lib/actions";
import { formatINR } from "@/lib/format";

const schema = z.object({
  branchId: z.string().uuid(),
  date: z.string().regex(/^\d{4}-\d{2}-\d{2}$/),
  cashCounted: z.coerce.number().min(0, "Enter the cash you physically counted."),
  note: z.string().trim().max(500).optional(),
});

export async function submitDayEnd(_prev: ActionState, formData: FormData): Promise<ActionState> {
  await requireRole("manager", "owner");
  const parsed = schema.safeParse({
    branchId: formData.get("branchId"),
    date: formData.get("date"),
    cashCounted: formData.get("cashCounted"),
    note: formData.get("note") || undefined,
  });
  if (!parsed.success) return { error: parsed.error.issues[0]?.message ?? "Check the form." };

  const supabase = await createClient();
  const { data, error } = await supabase.rpc("submit_day_end", {
    p_branch: parsed.data.branchId,
    p_date: parsed.data.date,
    p_cash_counted: parsed.data.cashCounted.toFixed(2),
    p_note: parsed.data.note ?? null,
  });
  if (error) return { error: friendlyError(error.message) };

  revalidatePath("/manager/day-end");
  revalidatePath("/owner/day-end");
  const variance = Number((data as { cash_variance: number }).cash_variance);
  return {
    success:
      variance === 0
        ? "Submitted to the owner for approval. Cash matches."
        : `Submitted to the owner. Cash ${variance > 0 ? "over" : "short"} by ${formatINR(Math.abs(variance))}.`,
  };
}
