"use server";

import { revalidatePath } from "next/cache";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import type { ActionState } from "@/lib/actions";
import { closeVisit as close, openVisit as open, recordCheckInDetails } from "@/lib/operations";

export async function checkIn(_prev: ActionState, formData: FormData): Promise<ActionState> {
  await requireRole("manager", "owner");
  const r = await open(await createClient(), {
    branchId: formData.get("branchId"),
    phone: formData.get("phone"),
    name: formData.get("name") || undefined,
  });
  if (!r.ok) return { error: r.error };
  const whatsapp = formData.get("waConsent") === "on";
  const marketing = formData.get("mkConsent") === "on";
  const heardFrom = String(formData.get("heardFrom") ?? "") || undefined;
  let note = "";
  if (whatsapp || marketing || heardFrom) {
    const d = await recordCheckInDetails(await createClient(), { visitId: r.data.id, whatsapp, marketing, heardFrom });
    if (!d.ok) note = ` (Details not saved: ${d.error})`;
  }
  revalidatePath("/manager/salon-floor");
  return { success: "Customer checked in. Stylists can now log services against this visit." + note };
}

export async function closeVisit(_prev: ActionState, formData: FormData): Promise<ActionState> {
  await requireRole("manager", "owner");
  const r = await close(await createClient(), formData.get("visitId"));
  if (!r.ok) return { error: r.error };
  revalidatePath("/manager/salon-floor");
  return { success: "Visit closed." };
}
