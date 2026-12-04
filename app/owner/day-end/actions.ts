"use server";

import { revalidatePath } from "next/cache";
import { z } from "zod";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { friendlyError, type ActionState } from "@/lib/actions";

const schema = z.object({
  closingId: z.string().uuid(),
  decision: z.enum(["approved", "returned"]),
  note: z.string().trim().max(500).optional(),
});

export async function reviewDayEnd(_prev: ActionState, formData: FormData): Promise<ActionState> {
  await requireRole("owner");
  const parsed = schema.safeParse({
    closingId: formData.get("closingId"),
    decision: formData.get("decision"),
    note: formData.get("note") || undefined,
  });
  if (!parsed.success) return { error: "Check the details and try again." };

  const supabase = await createClient();
  const { error } = await supabase.rpc("review_day_end", {
    p_closing_id: parsed.data.closingId,
    p_decision: parsed.data.decision,
    p_note: parsed.data.note ?? null,
  });
  if (error) return { error: friendlyError(error.message) };

  revalidatePath("/owner/day-end");
  revalidatePath("/manager/day-end");
  return { success: parsed.data.decision === "approved" ? "Approved and locked." : "Returned to the manager." };
}
