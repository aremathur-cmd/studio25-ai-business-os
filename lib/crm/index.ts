import type { SupabaseClient } from "@supabase/supabase-js";
import { z } from "zod";
import { fail, invalid, type OpResult } from "@/lib/actions";
import { leadInput } from "./rules";

export * from "./rules";

/**
 * Sales & Customer Engagement (Phase A). Every change goes through one database function
 * that checks the caller's role and branch and writes the lead's timeline. Nothing here
 * sends a call or message: live communication switches are off and enforced in the database.
 */

async function rpc<T>(sb: SupabaseClient, fn: string, args: Record<string, unknown>): Promise<OpResult<T>> {
  const { data, error } = await sb.rpc(fn, args);
  return error ? fail(error) : { ok: true, data: data as T };
}
const uuid = z.string().uuid();
const text = z.string().trim().max(1000);

export async function createLead(sb: SupabaseClient, raw: unknown) {
  const p = leadInput.safeParse(raw);
  if (!p.success) return invalid(p.error.issues[0]?.message ?? "Check the form.");
  const d = { ...p.data, preferred_at: p.data.preferred_at ? new Date(p.data.preferred_at).toISOString() : undefined };
  return rpc<{ id: string; lead_no: string; duplicate?: boolean; replay?: boolean; temperature?: string }>(sb, "create_lead", { p: d });
}

export async function moveLead(sb: SupabaseClient, raw: unknown) {
  const p = z.object({ id: uuid, stage: z.string().max(40), note: text.optional(), lostReason: text.optional(),
    nextAction: text.optional(), nextAt: z.string().max(40).optional() }).safeParse(raw);
  if (!p.success) return invalid("Check the form.");
  return rpc(sb, "move_lead", {
    p_lead: p.data.id, p_stage: p.data.stage, p_note: p.data.note ?? null, p_lost_reason: p.data.lostReason ?? null,
    p_next_action: p.data.nextAction ?? null, p_next_at: p.data.nextAt ? new Date(p.data.nextAt).toISOString() : null,
  });
}

export async function assignLead(sb: SupabaseClient, raw: unknown) {
  const p = z.object({ id: uuid, profileId: uuid }).safeParse(raw);
  if (!p.success) return invalid("Choose a person.");
  return rpc(sb, "assign_lead", { p_lead: p.data.id, p_profile: p.data.profileId });
}

export async function logActivity(sb: SupabaseClient, raw: unknown) {
  const p = z.object({ id: uuid, kind: z.enum(["note", "call_in", "call_out", "missed_call", "whatsapp_in", "whatsapp_out", "info_shared"]),
    summary: text.min(1, "Write a short summary."), reached: z.boolean().optional(), objection: text.optional() }).safeParse(raw);
  if (!p.success) return invalid(p.error.issues[0]?.message ?? "Check the form.");
  return rpc(sb, "log_lead_activity", { p_lead: p.data.id, p_kind: p.data.kind, p_summary: p.data.summary,
    p_reached: p.data.reached ?? null, p_objection: p.data.objection ?? null });
}

export async function scheduleFollowup(sb: SupabaseClient, raw: unknown) {
  const p = z.object({ id: uuid, due: z.string().min(10), kind: z.enum(["call", "whatsapp", "callback", "visit_reminder", "review"]), note: text.optional() }).safeParse(raw);
  if (!p.success) return invalid("Choose when to follow up.");
  return rpc(sb, "schedule_followup", { p_lead: p.data.id, p_due: new Date(p.data.due).toISOString(), p_kind: p.data.kind, p_note: p.data.note ?? null });
}

export async function completeFollowup(sb: SupabaseClient, raw: unknown) {
  const p = z.object({ id: uuid, outcome: text, status: z.enum(["done", "skipped"]).default("done") }).safeParse(raw);
  if (!p.success) return invalid("Check the form.");
  return rpc(sb, "complete_followup", { p_task: p.data.id, p_outcome: p.data.outcome, p_status: p.data.status });
}

export async function setConsent(sb: SupabaseClient, raw: unknown) {
  const p = z.object({ id: uuid, channel: z.enum(["call", "whatsapp", "sms", "email", "marketing", "all"]), granted: z.boolean() }).safeParse(raw);
  if (!p.success) return invalid("Check the form.");
  return rpc(sb, "set_consent", { p_lead: p.data.id, p_channel: p.data.channel, p_granted: p.data.granted, p_source: "staff" });
}

export const attributeConversions = (sb: SupabaseClient) => rpc<{ attributed: number; refunds: number }>(sb, "attribute_conversions", {});

export async function updateCommSettings(sb: SupabaseClient, raw: unknown) {
  const p = z.object({ start: z.string().regex(/^\d{2}:\d{2}$/), end: z.string().regex(/^\d{2}:\d{2}$/),
    maxAttempts: z.coerce.number().int().min(1).max(20), highValue: z.coerce.number().min(0).max(10_000_000) }).safeParse(raw);
  if (!p.success) return invalid("Check the settings.");
  return rpc(sb, "update_comm_settings", { p_calling_start: p.data.start, p_calling_end: p.data.end,
    p_max_attempts: p.data.maxAttempts, p_high_value: p.data.highValue });
}

// ---------------------------------------------------------------- Phase B: appointments, missed calls, engine
export async function bookAppointment(sb: SupabaseClient, raw: unknown) {
  const p = z.object({ branchId: uuid, serviceId: uuid, slot: z.string().min(20, "Choose a time slot."), phone: z.string().min(10, "Enter the mobile number."),
    name: z.string().trim().min(1, "Enter the customer's name.").max(120), leadId: uuid.optional(), notes: text.optional(),
    clientKey: z.string().min(8).max(120).optional() }).safeParse(raw);
  if (!p.success) return invalid(p.error.issues[0]?.message ?? "Check the form.");
  const [startsAt, employeeId] = p.data.slot.split("|");
  return rpc<{ id: string; ref: string; replay?: boolean }>(sb, "book_appointment", { p: {
    branch_id: p.data.branchId, service_id: p.data.serviceId, starts_at: startsAt, employee_id: employeeId || null, phone: p.data.phone,
    customer_name: p.data.name, lead_id: p.data.leadId ?? null, notes: p.data.notes ?? null, client_key: p.data.clientKey ?? null } });
}

export async function updateAppointment(sb: SupabaseClient, raw: unknown) {
  const p = z.object({ id: uuid, action: z.enum(["confirm", "check_in", "complete", "no_show", "cancel"]), reason: text.optional() }).safeParse(raw);
  if (!p.success) return invalid("Check the form.");
  return rpc<{ status: string }>(sb, "update_appointment", { p_id: p.data.id, p_action: p.data.action, p_reason: p.data.reason ?? null });
}

export async function rescheduleAppointment(sb: SupabaseClient, raw: unknown) {
  const p = z.object({ id: uuid, slot: z.string().min(20, "Choose a new slot.") }).safeParse(raw);
  if (!p.success) return invalid(p.error.issues[0]?.message ?? "Check the form.");
  const [startsAt, employeeId] = p.data.slot.split("|");
  return rpc<{ ref: string }>(sb, "reschedule_appointment", { p_id: p.data.id, p_starts_at: startsAt, p_employee: employeeId || null });
}

export async function ingestMissedCall(sb: SupabaseClient, raw: unknown) {
  const p = z.object({ phone: z.string().min(3).max(20), branchId: uuid.optional(), callId: z.string().min(4).max(120) }).safeParse(raw);
  if (!p.success) return invalid("Enter the caller's number.");
  return rpc<{ outcome: string; lead_id: string | null; callback_at: string | null; replay?: boolean }>(sb, "ingest_missed_call", { p: {
    provider: "simulated", provider_call_id: p.data.callId, from_phone: p.data.phone, branch_id: p.data.branchId ?? null, demo: true } });
}

export const runFollowupEngine = (sb: SupabaseClient) => rpc<{ scheduled: number; stopped: number }>(sb, "run_followup_engine", {});

// ---------------------------------------------------------------- Spam and unwanted calls
export async function markSpam(sb: SupabaseClient, raw: unknown) {
  const p = z.object({ phone: z.string().max(20).optional(), leadId: uuid.optional(),
    reason: z.string().trim().min(2, "Say why it is spam.").max(200) }).safeParse(raw);
  if (!p.success) return invalid(p.error.issues[0]?.message ?? "Check the form.");
  if (!p.data.phone && !p.data.leadId) return invalid("Enter the number to block.");
  return rpc<{ phone: string; leads_closed: number }>(sb, "mark_spam", { p_phone: p.data.phone ?? null, p_reason: p.data.reason, p_lead: p.data.leadId ?? null });
}

export async function unblockNumber(sb: SupabaseClient, raw: unknown) {
  const p = z.object({ phone: z.string().min(3).max(20) }).safeParse(raw);
  if (!p.success) return invalid("Choose a number.");
  return rpc<{ phone: string }>(sb, "unblock_number", { p_phone: p.data.phone });
}

export async function clearSpamFlags(sb: SupabaseClient, raw: unknown) {
  const p = z.object({ id: uuid }).safeParse(raw);
  if (!p.success) return invalid("Check the form.");
  return rpc(sb, "clear_spam_flags", { p_lead: p.data.id });
}
