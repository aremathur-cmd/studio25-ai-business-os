"use server";

import { revalidatePath } from "next/cache";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { fail, type ActionState } from "@/lib/actions";
import { formatINR } from "@/lib/format";

/** Desk actions: sell and redeem memberships, customer notes. The database checks roles, branches, balances and expiry. */

const str = (f: FormData, k: string) => {
  const v = f.get(k);
  return v === null || String(v).trim() === "" ? undefined : String(v).trim();
};

export async function sellMembershipAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner", "manager", "receptionist");
  const p = { phone: str(f, "phone") ?? "", name: str(f, "name") ?? "", plan_code: str(f, "plan") ?? "", branch_id: str(f, "branch") ?? "",
    method: str(f, "method") ?? "", reference: str(f, "reference") ?? "" };
  const { data, error } = await (await createClient()).rpc("sell_membership", { p });
  if (error) return { error: fail(error).error };
  const d = data as { membership_no: string; customer: string; plan: string; paid: number; value: number; expires_on: string; payment_status: string };
  revalidatePath("/manager/customers");
  revalidatePath("/manager/billing");
  return { success: `${d.plan} sold to ${d.customer} (${d.membership_no}): paid ${formatINR(d.paid)}, worth ${formatINR(d.value)}, valid till ${d.expires_on}.` +
    (d.payment_status === "pending" ? " The UPI / card payment now needs verification." : "") };
}

export async function redeemMembershipAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner", "manager", "receptionist");
  const amount = Number(str(f, "amount") ?? "");
  if (!(amount > 0)) return { error: "Enter the amount to take from the membership." };
  const { data, error } = await (await createClient()).rpc("redeem_membership", {
    p_invoice: str(f, "invoiceId"), p_membership: str(f, "membership"), p_amount: amount,
  });
  if (error) return { error: fail(error).error };
  const d = data as { paid: number; left: number; membership_no: string };
  revalidatePath("/manager/billing");
  revalidatePath("/manager/customers");
  return { success: `${formatINR(d.paid)} paid from ${d.membership_no}. ${formatINR(d.left)} left on it.` };
}

export async function addCustomerNoteAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner", "manager", "receptionist");
  const { error } = await (await createClient()).rpc("add_customer_note", {
    p_customer: str(f, "customer"), p_kind: str(f, "kind") ?? "preference", p_note: str(f, "note") ?? "", p_branch: str(f, "branch") ?? null,
  });
  if (error) return { error: fail(error).error };
  revalidatePath("/manager/customers");
  return { success: "Note saved." };
}
