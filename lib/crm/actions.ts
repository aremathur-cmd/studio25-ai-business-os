"use server";

import { revalidatePath } from "next/cache";
import { redirect } from "next/navigation";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import type { ActionState } from "@/lib/actions";
import * as crm from "@/lib/crm";

/** Server actions for the Sales & Customer Engagement screens. */

const CRM_ROLES = ["owner", "manager", "receptionist"] as const;
const str = (f: FormData, k: string) => {
  const v = f.get(k);
  return v === null || v === "" ? undefined : String(v);
};
function refresh(id?: string) {
  for (const p of ["/sales", "/sales/leads", "/sales/pipeline", "/sales/followups"]) revalidatePath(p);
  if (id) revalidatePath(`/sales/leads/${id}`);
}

export async function createLeadAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole(...CRM_ROLES);
  const r = await crm.createLead(await createClient(), {
    full_name: str(f, "full_name"), phone: str(f, "phone"), email: str(f, "email") ?? "", language: str(f, "language"),
    branch_id: str(f, "branch_id"), source_code: str(f, "source_code"), campaign_id: str(f, "campaign_id"),
    service_category: str(f, "service_category"), service_interest: str(f, "service_interest"), budget: str(f, "budget"),
    est_value: str(f, "est_value"), preferred_at: str(f, "preferred_at"), note: str(f, "note"), client_key: str(f, "client_key"),
  });
  if (!r.ok) return { error: r.error };
  refresh(r.data.id);
  if (r.data.duplicate) return { success: `${r.data.lead_no} already exists for this number and service; the enquiry was added to it.` };
  redirect(`/sales/leads/${r.data.id}`);
}

export async function moveLeadAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole(...CRM_ROLES);
  const id = str(f, "id");
  const r = await crm.moveLead(await createClient(), {
    id, stage: str(f, "stage"), note: str(f, "note"), lostReason: str(f, "lostReason"), nextAction: str(f, "nextAction"), nextAt: str(f, "nextAt"),
  });
  if (!r.ok) return { error: r.error };
  refresh(id);
  return { success: "Stage updated." };
}

/** Called by the drag-and-drop board. */
export async function dropLead(id: string, stage: string): Promise<{ error?: string }> {
  await requireRole(...CRM_ROLES);
  const r = await crm.moveLead(await createClient(), { id, stage });
  if (!r.ok) return { error: r.error };
  refresh(id);
  return {};
}

export async function assignLeadAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner", "manager");
  const id = str(f, "id");
  const r = await crm.assignLead(await createClient(), { id, profileId: str(f, "profileId") });
  if (!r.ok) return { error: r.error };
  refresh(id);
  return { success: "Assigned." };
}

export async function logActivityAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole(...CRM_ROLES);
  const id = str(f, "id");
  const reached = str(f, "reached");
  const r = await crm.logActivity(await createClient(), {
    id, kind: str(f, "kind"), summary: str(f, "summary"), reached: reached === undefined ? undefined : reached === "yes", objection: str(f, "objection"),
  });
  if (!r.ok) return { error: r.error };
  refresh(id);
  return { success: "Added to the timeline." };
}

export async function followupAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole(...CRM_ROLES);
  const id = str(f, "id");
  const r = await crm.scheduleFollowup(await createClient(), { id, due: str(f, "due"), kind: str(f, "kind") ?? "call", note: str(f, "note") });
  if (!r.ok) return { error: r.error };
  refresh(id);
  return { success: "Follow-up scheduled." };
}

export async function completeFollowupAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole(...CRM_ROLES);
  const r = await crm.completeFollowup(await createClient(), { id: str(f, "taskId"), outcome: str(f, "outcome") ?? "", status: str(f, "status") ?? "done" });
  if (!r.ok) return { error: r.error };
  refresh(str(f, "leadId"));
  return { success: "Follow-up closed." };
}

export async function consentAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole(...CRM_ROLES);
  const id = str(f, "id");
  const r = await crm.setConsent(await createClient(), { id, channel: str(f, "channel"), granted: str(f, "granted") === "yes" });
  if (!r.ok) return { error: r.error };
  refresh(id);
  return { success: str(f, "channel") === "all" && str(f, "granted") !== "yes" ? "Opted out: added to do-not-contact and follow-ups cancelled." : "Consent recorded." };
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function attributeAction(_p: ActionState, _f: FormData): Promise<ActionState> {
  await requireRole("owner", "manager");
  const r = await crm.attributeConversions(await createClient());
  if (!r.ok) return { error: r.error };
  refresh();
  return { success: `${r.data.attributed} new paid conversion(s); ${r.data.refunds} refund(s) adjusted.` };
}

export async function commSettingsAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner");
  const r = await crm.updateCommSettings(await createClient(), {
    start: str(f, "start"), end: str(f, "end"), maxAttempts: str(f, "maxAttempts"), highValue: str(f, "highValue"),
  });
  if (!r.ok) return { error: r.error };
  revalidatePath("/sales/settings");
  return { success: "Saved." };
}

// ---------------------------------------------------------------- Phase B
function refreshB(leadId?: string) {
  for (const p of ["/sales/appointments", "/sales/missed-calls"]) revalidatePath(p);
  refresh(leadId);
}

export async function bookAppointmentAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole(...CRM_ROLES);
  const leadId = str(f, "leadId");
  const r = await crm.bookAppointment(await createClient(), {
    branchId: str(f, "branchId"), serviceId: str(f, "serviceId"), slot: str(f, "slot") ?? "", phone: str(f, "phone") ?? "",
    name: str(f, "name") ?? "", leadId, notes: str(f, "notes"), clientKey: str(f, "clientKey"),
  });
  if (!r.ok) return { error: r.error };
  refreshB(leadId);
  return { success: r.data.replay ? `Already booked: ${r.data.ref}.` : `Booked ${r.data.ref}. No message is sent in demo mode.` };
}

export async function appointmentStepAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole(...CRM_ROLES);
  const r = await crm.updateAppointment(await createClient(), { id: str(f, "id"), action: str(f, "action"), reason: str(f, "reason") });
  if (!r.ok) return { error: r.error };
  refreshB(str(f, "leadId"));
  return { success: `Marked ${r.data.status.replace("_", " ")}.` };
}

export async function rescheduleAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole(...CRM_ROLES);
  const r = await crm.rescheduleAppointment(await createClient(), { id: str(f, "id"), slot: str(f, "slot") ?? "" });
  if (!r.ok) return { error: r.error };
  refreshB(str(f, "leadId"));
  return { success: `Moved: new reference ${r.data.ref}.` };
}

export async function missedCallAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole(...CRM_ROLES);
  const r = await crm.ingestMissedCall(await createClient(), { phone: str(f, "phone") ?? "", branchId: str(f, "branchId"), callId: str(f, "callId") ?? "" });
  if (!r.ok) return { error: r.error };
  refreshB(r.data.lead_id ?? undefined);
  const msg: Record<string, string> = {
    callback_scheduled: "Lead updated and a callback task created.", merged: "Added to the existing callback; no second call.",
    suppressed: "Number is on the do-not-contact list; no callback.", blocked_spam: "Blocked as spam; recorded only, no callback.", invalid_number: "Not a valid mobile number; recorded only.",
  };
  return { success: r.data.replay ? "Already recorded." : msg[r.data.outcome] ?? r.data.outcome };
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function followupEngineAction(_p: ActionState, _f: FormData): Promise<ActionState> {
  await requireRole("owner", "manager");
  const r = await crm.runFollowupEngine(await createClient());
  if (!r.ok) return { error: r.error };
  refresh();
  return { success: `${r.data.scheduled} follow-up(s) scheduled; ${r.data.stopped} lead(s) stopped at the attempt limit.` };
}

// ---------------------------------------------------------------- Spam and unwanted calls
function refreshSpam(id?: string) {
  refresh(id);
  revalidatePath("/sales/missed-calls");
}

export async function markSpamAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole(...CRM_ROLES);
  const r = await crm.markSpam(await createClient(), { phone: str(f, "phone"), leadId: str(f, "leadId"), reason: str(f, "reason") ?? "" });
  if (!r.ok) return { error: r.error };
  refreshSpam(str(f, "leadId"));
  return { success: `${r.data.phone} blocked. ${r.data.leads_closed} open lead(s) closed; no callbacks will be made.` };
}

export async function unblockAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner", "manager");
  const r = await crm.unblockNumber(await createClient(), { phone: str(f, "phone") ?? "" });
  if (!r.ok) return { error: r.error };
  refreshSpam();
  return { success: `${r.data.phone} unblocked. A new call or enquiry will create a fresh lead.` };
}

export async function notSpamAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole(...CRM_ROLES);
  const r = await crm.clearSpamFlags(await createClient(), { id: str(f, "id") });
  if (!r.ok) return { error: r.error };
  refreshSpam(str(f, "id"));
  return { success: "Warning cleared." };
}

// ---------------------------------------------------------------- Phase C: assets and branch information
function refreshAssets() {
  revalidatePath("/sales/assets");
}

export async function saveAssetAction(_p: ActionState, f: FormData): Promise<ActionState> {
  const ctx = await requireRole("owner", "manager");
  const r = await crm.saveAsset(await createClient(), {
    id: str(f, "id"), branchId: str(f, "branchId"), kind: str(f, "kind"), title: str(f, "title"), url: str(f, "url"),
    category: str(f, "category"), language: str(f, "language"), shareText: str(f, "shareText"), validFrom: str(f, "validFrom"),
    validTo: str(f, "validTo"), notes: str(f, "notes"), approve: ctx.role === "owner" && f.get("approve") === "on",
  });
  if (!r.ok) return { error: r.error };
  refreshAssets();
  return { success: r.data.status === "approved" ? "Saved and approved: staff can share it now." : "Saved as a draft: the owner needs to approve it before anyone can share it." };
}

export async function assetStatusAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner", "manager");
  const r = await crm.setAssetStatus(await createClient(), { id: str(f, "id"), status: str(f, "status") });
  if (!r.ok) return { error: r.error };
  refreshAssets();
  return { success: r.data.status === "approved" ? "Approved." : "Retired: it can no longer be shared." };
}

export async function branchProfileAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner", "manager");
  const r = await crm.saveBranchProfile(await createClient(), {
    branchId: str(f, "branchId"), address: str(f, "address"), landmark: str(f, "landmark"), mapsUrl: str(f, "mapsUrl"),
    reviewUrl: str(f, "reviewUrl"), phone: str(f, "phone"), whatsapp: str(f, "whatsapp"), email: str(f, "email"),
    hoursNote: str(f, "hoursNote"), parking: str(f, "parking"), directions: str(f, "directions"),
  });
  if (!r.ok) return { error: r.error };
  refreshAssets();
  return { success: r.data.verified ? "Saved and confirmed." : "Saved. The owner will confirm the changes." };
}

export type ShareState = { error?: string; message?: string; whatsapp?: string };

export async function shareAssetAction(_p: ShareState, f: FormData): Promise<ShareState> {
  await requireRole(...CRM_ROLES);
  const r = await crm.shareAsset(await createClient(), { leadId: str(f, "leadId"), assetId: str(f, "assetId") });
  if (!r.ok) return { error: r.error };
  refresh(str(f, "leadId"));
  revalidatePath("/sales/assets");
  return { message: r.data.message, whatsapp: r.data.whatsapp };
}

// ---------------------------------------------------------------- Phase D: MIRA and the call log
export type TokenState = { error?: string; token?: string };

export async function createTokenAction(_p: TokenState, f: FormData): Promise<TokenState> {
  await requireRole("owner");
  const scope = str(f, "scope") === "whatsapp" ? "whatsapp" : str(f, "scope") === "automation" ? "automation" : "mira";
  const r = await crm.createAgentToken(await createClient(), str(f, "label") ?? "", scope);
  if (!r.ok) return { error: r.error };
  revalidatePath(scope === "whatsapp" ? "/sales/whatsapp" : scope === "automation" ? "/sales/settings" : "/sales/receptionist");
  return { token: r.data.token };
}

export async function revokeTokenAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner");
  const r = await crm.revokeAgentToken(await createClient(), str(f, "id"));
  if (!r.ok) return { error: r.error };
  revalidatePath("/sales/receptionist");
  revalidatePath("/sales/whatsapp");
  revalidatePath("/sales/settings");
  return { success: "Revoked. Requests using it are refused from now on." };
}

export async function setMiraAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner");
  const r = await crm.setMira(await createClient(), f.get("enabled") === "on", f.get("quotePrices") === "on");
  if (!r.ok) return { error: r.error };
  revalidatePath("/sales/receptionist");
  return { success: r.data.enabled ? "MIRA is on: it answers real calls through the connected voice platform." : "MIRA is off: only test calls work." };
}

export type TestState = { error?: string; result?: string };

export async function miraTestAction(_p: TestState, f: FormData): Promise<TestState> {
  await requireRole("owner", "manager");
  const r = await crm.miraTest(await createClient(), { tool: str(f, "tool"), args: String(f.get("args") ?? "") });
  if (!r.ok) return { error: r.error };
  revalidatePath("/sales/receptionist");
  return { result: JSON.stringify(r.data, null, 2) };
}

export async function logCallAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole(...CRM_ROLES);
  const r = await crm.logCall(await createClient(), {
    direction: str(f, "direction") ?? "inbound", leadId: str(f, "leadId"), phone: str(f, "phone"), branchId: str(f, "branchId"),
    outcome: str(f, "outcome") ?? "other", durationMin: str(f, "durationMin"), summary: str(f, "summary") ?? "",
  });
  if (!r.ok) return { error: r.error };
  revalidatePath("/sales/calls");
  refresh(str(f, "leadId"));
  return { success: "Call recorded." };
}

// ---------------------------------------------------------------- Treatment guide
export async function saveGuideAction(_p: ActionState, f: FormData): Promise<ActionState> {
  const ctx = await requireRole("owner", "manager");
  const r = await crm.saveGuide(await createClient(), {
    id: str(f, "id"), topic: str(f, "topic"), aliases: str(f, "aliases"), category: str(f, "category"), related: str(f, "related"),
    whatItIs: str(f, "whatItIs"), goodFor: str(f, "goodFor"), notFor: str(f, "notFor"), session: str(f, "session"), lasts: str(f, "lasts"),
    aftercare: str(f, "aftercare"), compare: str(f, "compare"), approve: ctx.role === "owner" && f.get("approve") === "on",
  });
  if (!r.ok) return { error: r.error };
  revalidatePath("/sales/assets");
  return { success: r.data.status === "approved" ? "Saved and approved: MIRA can use it." : "Saved as a draft: the owner approves it before MIRA uses it." };
}

export async function guideStatusAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner");
  const r = await crm.setGuideStatus(await createClient(), { id: str(f, "id"), status: str(f, "status") });
  if (!r.ok) return { error: r.error };
  revalidatePath("/sales/assets");
  return { success: str(f, "status") === "approved" ? "Approved: MIRA can use it." : "Retired." };
}

// ---------------------------------------------------------------- WhatsApp inbox (Phase E)
function waRefresh(leadId?: string) {
  revalidatePath("/sales/whatsapp");
  refresh(leadId);
}
const sentNote = (status: string, note: string | null) =>
  status === "simulated" ? `Saved in the conversation. Not sent: ${note?.replace(/^Not sent — /, "") ?? "demo mode"}.` :
  status === "queued" ? "Queued: n8n sends it within a minute." : "Done.";

export async function waReplyAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole(...CRM_ROLES);
  const r = await crm.waReply(await createClient(), { thread: str(f, "thread"), body: str(f, "body") ?? "" });
  if (!r.ok) return { error: r.error };
  waRefresh(str(f, "leadId"));
  return { success: sentNote(r.data.status, r.data.note) };
}

export async function waTemplateAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole(...CRM_ROLES);
  const r = await crm.waSendTemplate(await createClient(), { thread: str(f, "thread"), template: str(f, "template") ?? "", appointment: str(f, "appointment") });
  if (!r.ok) return { error: r.error };
  waRefresh(str(f, "leadId"));
  return { success: sentNote(r.data.status, r.data.note) };
}

export async function waThreadAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole(...CRM_ROLES);
  const r = await crm.waUpdateThread(await createClient(), { thread: str(f, "thread"), action: str(f, "action"), value: str(f, "value") });
  if (!r.ok) return { error: r.error };
  revalidatePath("/sales/whatsapp");
  return { success: "Updated." };
}

export async function waMakeLeadAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole(...CRM_ROLES);
  const r = await crm.waMakeLead(await createClient(), { thread: str(f, "thread"), branch: str(f, "branch"), name: str(f, "name"), interest: str(f, "interest") });
  if (!r.ok) return { error: r.error };
  waRefresh(r.data.lead_id);
  return { success: "Lead created and linked. Its timeline now shows this conversation." };
}

export async function waSimulateAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner", "manager");
  const r = await crm.waSimulate(await createClient(), { phone: str(f, "phone") ?? "", name: str(f, "name"), text: str(f, "text") ?? "", branch: str(f, "branch") });
  if (!r.ok) return { error: r.error };
  revalidatePath("/sales/whatsapp");
  redirect(`/sales/whatsapp?t=${r.data.thread_id}`);
}

export async function waQueueAction(): Promise<ActionState> {
  await requireRole("owner", "manager");
  const r = await crm.waQueueAppointments(await createClient());
  if (!r.ok) return { error: r.error };
  revalidatePath("/sales/whatsapp");
  const skipped = r.data.skipped ?? [];
  return { success: `${r.data.queued} confirmation/reminder message${r.data.queued === 1 ? "" : "s"} prepared.` +
    (skipped.length ? ` Skipped ${skipped.length}: ${[...new Set(skipped.map((x) => x.reason))].slice(0, 3).join("; ")}.` : "") };
}

export async function saveWaTemplateAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner", "manager");
  const r = await crm.saveWaTemplate(await createClient(), {
    id: str(f, "id"), key: str(f, "key"), name: str(f, "name"), category: str(f, "category"), purpose: str(f, "purpose") ?? "general",
    body: str(f, "body") ?? "", providerName: str(f, "providerName"),
  });
  if (!r.ok) return { error: r.error };
  revalidatePath("/sales/whatsapp");
  return { success: "Saved as a draft. The owner approves it before it can be sent." };
}

export async function waTemplateStatusAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner", "manager");
  const r = await crm.setWaTemplateStatus(await createClient(), { id: str(f, "id"), status: str(f, "status") });
  if (!r.ok) return { error: r.error };
  revalidatePath("/sales/whatsapp");
  return { success: str(f, "status") === "approved" ? "Approved: staff can send it." : "Updated." };
}

// ---------------------------------------------------------------- Conversion analytics (Phase F)
export async function recordSpendAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner", "accountant");
  const r = await crm.recordSpend(await createClient(), { campaign: str(f, "campaign"), date: str(f, "date"), amount: str(f, "amount"),
    clicks: str(f, "clicks"), impressions: str(f, "impressions") });
  if (!r.ok) return { error: r.error };
  revalidatePath("/sales/attribution");
  return { success: `Saved ₹${Number(r.data.amount).toLocaleString("en-IN")} for ${r.data.campaign} on ${r.data.date}. Any earlier figure for that day was replaced.` };
}

export async function importSpendAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner", "accountant");
  const parsed = crm.parseSpendCsv(String(f.get("csv") ?? ""));
  if (parsed.error) return { error: parsed.error };
  const r = await crm.importSpend(await createClient(), parsed.rows);
  if (!r.ok) return { error: r.error };
  revalidatePath("/sales/attribution");
  const errs = r.data.errors ?? [];
  const msg = `${r.data.imported} line${r.data.imported === 1 ? "" : "s"} saved.`;
  return errs.length ? { error: `${msg} ${errs.length} not saved: ${errs.slice(0, 5).map((e) => `line ${e.line + parsed.offset}: ${e.error}`).join("; ")}${errs.length > 5 ? "…" : ""}` }
    : { success: msg };
}

// ---------------------------------------------------------------- Going live (Phase G groundwork)
export async function centralLineAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner");
  const r = await crm.setCentralLine(await createClient(), { number: str(f, "number"), mode: str(f, "mode"), ring: str(f, "ring") });
  if (!r.ok) return { error: r.error };
  revalidatePath("/sales/settings");
  return { success: "Saved. Nothing is switched on: this only records how the line will work." };
}

export async function transferPhoneAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner", "manager");
  const r = await crm.setTransferPhone(await createClient(), { branch: str(f, "branch"), phone: str(f, "phone") });
  if (!r.ok) return { error: r.error };
  revalidatePath("/sales/settings");
  return { success: "Saved. MIRA hands this branch's calls to that number." };
}

// ---------------------------------------------------------------- Retention (Phase F, second half)
export async function revisitAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner", "manager", "receptionist");
  const r = await crm.sendRevisit(await createClient(), { customer: str(f, "customer"), category: str(f, "category") });
  if (!r.ok) return { error: r.error };
  revalidatePath("/sales/retention");
  revalidatePath("/sales/whatsapp");
  return { success: r.data.status === "simulated" ? "Reminder saved in WhatsApp (demo, not sent)." : "Reminder queued to send." };
}

export async function revisitAllAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner", "manager");
  const r = await crm.queueRevisits(await createClient(), str(f, "branch"));
  if (!r.ok) return { error: r.error };
  revalidatePath("/sales/retention");
  revalidatePath("/sales/whatsapp");
  const sk = r.data.skipped ?? [];
  return { success: `${r.data.queued} reminder${r.data.queued === 1 ? "" : "s"} prepared for customers who opted in to marketing.` +
    (sk.length ? ` Skipped ${sk.length}: ${[...new Set(sk.map((x) => x.reason))].slice(0, 2).join("; ")}.` : "") };
}

export async function retentionRuleAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner");
  const r = await crm.setRetentionRule(await createClient(), { category: str(f, "category"), days: str(f, "days") });
  if (!r.ok) return { error: r.error };
  revalidatePath("/sales/retention");
  return { success: "Saved." };
}
