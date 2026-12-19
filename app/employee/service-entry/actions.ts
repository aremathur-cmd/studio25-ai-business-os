"use server";

import { revalidatePath } from "next/cache";
import { getUserContext } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { completeService } from "@/lib/inventory";
import { formatINR } from "@/lib/format";
import type { ActionState } from "@/lib/actions";

export type LogServiceState = ActionState;

/** Logs a completed service with the products actually used (stock is deducted once, atomically). */
export async function logService(_prev: LogServiceState, formData: FormData): Promise<LogServiceState> {
  await getUserContext();
  const sb = await createClient();
  const visitId = String(formData.get("visitId") ?? "");
  const phone = String(formData.get("customerPhone") ?? "").trim();

  const lines: { product_id: string; quantity: number }[] = [];
  for (const [k, v] of formData.entries()) {
    if (!k.startsWith("lp.")) continue;
    const q = Number(formData.get(`lq.${k.slice(3)}`) ?? 0);
    if (Number.isFinite(q) && q > 0) lines.push({ product_id: String(v), quantity: q });
  }
  const hasLines = [...formData.keys()].some((k) => k.startsWith("lp."));

  const result = await completeService(sb, {
    visitId: visitId || undefined,
    customerPhone: !visitId && phone ? phone : undefined,
    serviceId: formData.get("serviceId"),
    amount: formData.get("amount"),
    variant: String(formData.get("variant") ?? "standard"),
    lines: hasLines ? lines : undefined,
    clientKey: String(formData.get("clientKey") ?? "") || undefined,
    quantity: formData.get("quantity") ?? 1,
  });
  if (!result.ok) return { error: result.error };
  revalidatePath("/employee/service-entry");
  revalidatePath("/employee/dashboard");
  const r = result.data;
  if (r.replay) return { success: "Already submitted: nothing was deducted twice." };
  const below = r.below_menu && r.list_amount != null ? ` This is below the menu price (${formatINR(r.list_amount)}), so your manager will need a reason to approve it.` : "";
  const cost = r.material_cost > 0 ? ` Products used: ${formatINR(r.material_cost)}.` : "";
  return { success: `Service logged and sent to your manager for approval.${below}${cost}${r.flagged ? " The product use differs from standard, so your manager will review it." : ""}` };
}
