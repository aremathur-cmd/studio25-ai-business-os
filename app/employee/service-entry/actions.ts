"use server";

import { revalidatePath } from "next/cache";
import { getUserContext } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { logService as logServiceOp } from "@/lib/operations";
import type { ActionState } from "@/lib/actions";

export type LogServiceState = ActionState;

export async function logService(_prev: LogServiceState, formData: FormData): Promise<LogServiceState> {
  const ctx = await getUserContext();
  const sb = await createClient();
  const visitId = String(formData.get("visitId") ?? "");
  const phone = String(formData.get("customerPhone") ?? "").trim();
  const result = await logServiceOp(sb, ctx, {
    visitId: visitId || undefined,
    customerPhone: !visitId && phone ? phone : undefined,
    serviceId: formData.get("serviceId"),
    amount: formData.get("amount"),
  });
  if (!result.ok) return { error: result.error };
  revalidatePath("/employee/service-entry");
  revalidatePath("/employee/dashboard");
  return { success: "Service logged and sent to your manager for approval." };
}
