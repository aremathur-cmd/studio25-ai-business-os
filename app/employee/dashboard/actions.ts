"use server";

import { revalidatePath } from "next/cache";
import { z } from "zod";
import { getUserContext } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";

const schema = z.object({
  customerPhone: z.string().trim().regex(/^\d{10}$/, "Enter the customer's 10-digit mobile number."),
  serviceId: z.string().uuid("Choose a service."),
  amount: z.coerce.number().min(0, "Amount cannot be negative.").max(500000, "Amount looks too high."),
});

export type LogServiceState = { error?: string; success?: string };

export async function logService(_prev: LogServiceState, formData: FormData): Promise<LogServiceState> {
  const ctx = await getUserContext();
  if (!ctx.employeeId) return { error: "Your login is not linked to an employee record." };

  const branchId = ctx.branches[0]?.id;
  if (!branchId) return { error: "You have no branch assigned. Contact your manager." };

  const parsed = schema.safeParse({
    customerPhone: formData.get("customerPhone"),
    serviceId: formData.get("serviceId"),
    amount: formData.get("amount"),
  });
  if (!parsed.success) return { error: parsed.error.issues[0]?.message ?? "Check the form." };

  const supabase = await createClient();

  const { data: customer } = await supabase
    .from("customers")
    .select("id")
    .eq("phone", parsed.data.customerPhone)
    .maybeSingle();
  if (!customer) {
    return { error: "No customer with that mobile number. Ask reception to register the customer first." };
  }

  const { error } = await supabase.from("service_entries").insert({
    org_id: ctx.orgId,
    branch_id: branchId,
    customer_id: customer.id,
    service_id: parsed.data.serviceId,
    performed_by: ctx.employeeId,
    logged_by: ctx.userId,
    proposed_amount: parsed.data.amount.toFixed(2),
  });
  if (error) return { error: "Could not log the service. " + error.message };

  revalidatePath("/employee/dashboard");
  return { success: "Service logged and sent to your manager for approval." };
}
