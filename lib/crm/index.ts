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

// ---------------------------------------------------------------- Phase C: assets and branch information
export const ASSET_KINDS = ["portfolio", "reel", "brochure", "price_list", "offer", "social", "review", "website", "other"] as const;
export const ASSET_LABEL: Record<string, string> = {
  portfolio: "Portfolio", reel: "Reel / video", brochure: "Brochure", price_list: "Price list", offer: "Offer",
  social: "Social page", review: "Reviews", website: "Website page", other: "Other",
};
const https = z.string().trim().max(500).regex(/^https:\/\/\S+$/, "Links must start with https://");

export async function saveAsset(sb: SupabaseClient, raw: unknown) {
  const p = z.object({ id: uuid.optional(), branchId: uuid.optional(), kind: z.enum(ASSET_KINDS), title: z.string().trim().min(2, "Give it a title.").max(120),
    url: https, category: z.string().max(20).optional(), language: z.enum(["en", "hi", "both"]).default("en"), shareText: z.string().trim().max(500).optional(),
    validFrom: z.string().max(10).optional(), validTo: z.string().max(10).optional(), notes: text.optional(), approve: z.boolean().default(false) }).safeParse(raw);
  if (!p.success) return invalid(p.error.issues[0]?.message ?? "Check the form.");
  if (p.data.kind === "offer" && !p.data.validTo) return invalid("An offer needs an end date.");
  const d = p.data;
  return rpc<{ id: string; status: string }>(sb, "save_asset", { p: { id: d.id ?? null, branch_id: d.branchId ?? null, kind: d.kind, title: d.title, url: d.url,
    service_category: d.category ?? null, language: d.language, share_text: d.shareText ?? null, valid_from: d.validFrom ?? null,
    valid_to: d.validTo ?? null, notes: d.notes ?? null, approve: d.approve } });
}

export async function setAssetStatus(sb: SupabaseClient, raw: unknown) {
  const p = z.object({ id: uuid, status: z.enum(["approved", "retired"]) }).safeParse(raw);
  if (!p.success) return invalid("Check the form.");
  return rpc<{ status: string }>(sb, "set_asset_status", { p_id: p.data.id, p_status: p.data.status });
}

export async function shareAsset(sb: SupabaseClient, raw: unknown) {
  const p = z.object({ leadId: uuid, assetId: uuid }).safeParse(raw);
  if (!p.success) return invalid("Choose what to share.");
  return rpc<{ message: string; whatsapp: string; title: string }>(sb, "share_asset", { p_lead: p.data.leadId, p_asset: p.data.assetId });
}

export async function saveBranchProfile(sb: SupabaseClient, raw: unknown) {
  const opt = (n: number) => z.string().trim().max(n).optional();
  const p = z.object({ branchId: uuid, address: opt(300), landmark: opt(200), mapsUrl: https.optional(), reviewUrl: https.optional(),
    phone: opt(20), whatsapp: opt(20), email: z.string().trim().email("Check the email.").max(120).optional(), hoursNote: opt(200),
    parking: opt(200), directions: opt(500) }).safeParse(raw);
  if (!p.success) return invalid(p.error.issues[0]?.message ?? "Check the form.");
  const d = p.data;
  return rpc<{ verified: boolean }>(sb, "save_branch_profile", { p: { branch_id: d.branchId, address: d.address, landmark: d.landmark,
    maps_url: d.mapsUrl, review_url: d.reviewUrl, phone: d.phone, whatsapp: d.whatsapp, email: d.email, hours_note: d.hoursNote,
    parking: d.parking, directions: d.directions } });
}

// ---------------------------------------------------------------- Phase D: MIRA and the call log
export const MIRA_TOOLS = ["branches", "services", "offers", "treatment_info", "availability", "book", "callback", "escalate", "end_call"] as const;
export const CALL_OUTCOMES = ["booked", "info_given", "callback", "transferred", "escalated", "no_answer", "spam", "other"] as const;
export const OUTCOME_LABEL: Record<string, string> = {
  booked: "Booked", info_given: "Information given", callback: "Callback arranged", transferred: "Transferred to staff",
  escalated: "Escalated", no_answer: "No answer", spam: "Spam", other: "Other",
};

export const createAgentToken = (sb: SupabaseClient, label: string, scope: "mira" | "whatsapp" | "automation" = "mira") =>
  label.trim().length < 2 ? Promise.resolve(invalid("Name the connection, e.g. ElevenLabs.")) :
    rpc<{ id: string; token: string }>(sb, "create_agent_token", { p_label: label.trim(), p_scope: scope });

export async function revokeAgentToken(sb: SupabaseClient, raw: unknown) {
  const p = uuid.safeParse(raw);
  if (!p.success) return invalid("Choose a token.");
  return rpc(sb, "revoke_agent_token", { p_id: p.data });
}

export const setMira = (sb: SupabaseClient, enabled: boolean, quotePrices: boolean) =>
  rpc<{ enabled: boolean; quote_prices: boolean }>(sb, "set_mira", { p_enabled: enabled, p_quote_prices: quotePrices });

export async function miraTest(sb: SupabaseClient, raw: unknown) {
  const p = z.object({ tool: z.enum(MIRA_TOOLS), args: z.string().max(4000) }).safeParse(raw);
  if (!p.success) return invalid("Choose a tool.");
  let args: unknown;
  try { args = p.data.args.trim() ? JSON.parse(p.data.args) : {}; } catch { return invalid("Arguments must be valid JSON."); }
  if (typeof args !== "object" || args === null || Array.isArray(args)) return invalid("Arguments must be a JSON object.");
  return rpc<Record<string, unknown>>(sb, "mira_test", { p_tool: p.data.tool, p_args: args });
}

export async function logCall(sb: SupabaseClient, raw: unknown) {
  const p = z.object({ direction: z.enum(["inbound", "outbound"]), leadId: uuid.optional(), phone: z.string().max(20).optional(),
    branchId: uuid.optional(), outcome: z.enum(CALL_OUTCOMES), durationMin: z.coerce.number().int().min(0).max(240).optional(),
    summary: z.string().trim().min(2, "Write a short summary.").max(2000) }).safeParse(raw);
  if (!p.success) return invalid(p.error.issues[0]?.message ?? "Check the form.");
  if (!p.data.leadId && !p.data.phone) return invalid("Enter the number or open the call from a lead.");
  const d = p.data;
  return rpc<{ id: string }>(sb, "log_call", { p: { direction: d.direction, lead_id: d.leadId ?? null, phone: d.phone ?? null,
    branch_id: d.branchId ?? null, outcome: d.outcome, duration_min: d.durationMin ?? null, summary: d.summary } });
}

// ---------------------------------------------------------------- Treatment guide (MIRA's technical answers)
const list = (s?: string) => (s ?? "").split(",").map((x) => x.trim()).filter(Boolean);

export async function saveGuide(sb: SupabaseClient, raw: unknown) {
  const t = (n: number) => z.string().trim().max(n).optional();
  const p = z.object({ id: uuid.optional(), topic: z.string().trim().min(2, "Give the topic.").max(80), aliases: t(500),
    category: z.string().max(20).optional(), related: t(500), whatItIs: z.string().trim().min(10, "Explain what it is.").max(800),
    goodFor: t(500), notFor: t(500), session: t(200), lasts: t(200), aftercare: t(600), compare: t(600), approve: z.boolean().default(false) }).safeParse(raw);
  if (!p.success) return invalid(p.error.issues[0]?.message ?? "Check the form.");
  const d = p.data;
  return rpc<{ id: string; status: string }>(sb, "save_treatment_guide", { p: { id: d.id ?? null, topic: d.topic, aliases: list(d.aliases),
    service_category: d.category ?? null, related_services: list(d.related), what_it_is: d.whatItIs, good_for: d.goodFor, not_for: d.notFor,
    session: d.session, lasts: d.lasts, aftercare: d.aftercare, compare: d.compare, approve: d.approve } });
}

export async function setGuideStatus(sb: SupabaseClient, raw: unknown) {
  const p = z.object({ id: uuid, status: z.enum(["approved", "retired"]) }).safeParse(raw);
  if (!p.success) return invalid("Check the form.");
  return rpc(sb, "set_guide_status", { p_id: p.data.id, p_status: p.data.status });
}

// ---------------------------------------------------------------- WhatsApp inbox (Phase E)
// Nothing here sends a message: the database keeps it as "simulated" in demo mode, or queues it for n8n when live.
export const WA_PURPOSES = ["general", "confirmation", "reminder", "no_show", "review", "info", "campaign", "revisit"] as const;
export const WA_PURPOSE_LABEL: Record<string, string> = {
  general: "General", confirmation: "Booking confirmation", reminder: "Reminder (day before)", no_show: "Missed appointment",
  review: "Review request", info: "Information", campaign: "Campaign (marketing)", revisit: "Time for next visit (marketing)",
};
export const WA_STATUS_LABEL: Record<string, string> = {
  received: "Received", simulated: "Demo — not sent", queued: "Queued", sent: "Sent", delivered: "Delivered", read: "Read", failed: "Failed",
};

export async function waReply(sb: SupabaseClient, raw: unknown) {
  const p = z.object({ thread: uuid, body: z.string().trim().min(1, "Type a message.").max(4000) }).safeParse(raw);
  if (!p.success) return invalid(p.error.issues[0]?.message ?? "Check the message.");
  return rpc<{ id: string; status: string; note: string | null }>(sb, "wa_reply", { p_thread: p.data.thread, p_body: p.data.body });
}

export async function waSendTemplate(sb: SupabaseClient, raw: unknown) {
  const p = z.object({ thread: uuid, template: z.string().min(3, "Choose a template.").max(41), appointment: uuid.optional() }).safeParse(raw);
  if (!p.success) return invalid(p.error.issues[0]?.message ?? "Choose a template.");
  return rpc<{ id: string; status: string; note: string | null }>(sb, "wa_send_template",
    { p_thread: p.data.thread, p_template: p.data.template, p_appointment: p.data.appointment ?? null });
}

export async function waUpdateThread(sb: SupabaseClient, raw: unknown) {
  const p = z.object({ thread: uuid, action: z.enum(["read", "close", "reopen", "assign", "branch"]), value: uuid.optional() }).safeParse(raw);
  if (!p.success) return invalid("Check the form.");
  return rpc(sb, "wa_update_thread", { p_thread: p.data.thread, p_action: p.data.action, p_value: p.data.value ?? null });
}

export async function waMakeLead(sb: SupabaseClient, raw: unknown) {
  const p = z.object({ thread: uuid, branch: uuid, name: z.string().trim().max(120).optional(), interest: z.string().trim().max(200).optional() })
    .safeParse(raw);
  if (!p.success) return invalid("Choose the branch.");
  return rpc<{ lead_id: string }>(sb, "wa_make_lead",
    { p_thread: p.data.thread, p_branch: p.data.branch, p_name: p.data.name ?? null, p_interest: p.data.interest ?? null });
}

export async function waSimulate(sb: SupabaseClient, raw: unknown) {
  const p = z.object({ phone: z.string().trim().max(20), name: z.string().trim().max(120).optional(), text: z.string().trim().min(1, "Type the customer's message.").max(1000),
    branch: uuid.optional() }).safeParse(raw);
  if (!p.success) return invalid(p.error.issues[0]?.message ?? "Check the form.");
  return rpc<{ thread_id: string; opted_out: boolean }>(sb, "wa_simulate_inbound",
    { p_phone: p.data.phone, p_name: p.data.name ?? null, p_text: p.data.text, p_branch: p.data.branch ?? null });
}

export const waQueueAppointments = (sb: SupabaseClient) =>
  rpc<{ queued: number; skipped: { ref: string; reason: string }[] }>(sb, "wa_queue_appointment_messages", {});

export async function saveWaTemplate(sb: SupabaseClient, raw: unknown) {
  const p = z.object({ id: uuid.optional(), key: z.string().trim().toLowerCase().regex(/^[a-z][a-z0-9_]{2,40}$/, "Key: lower-case letters, numbers and _ (e.g. spa_followup).").optional(),
    name: z.string().trim().min(3, "Name the template.").max(80), category: z.enum(["utility", "marketing"]),
    purpose: z.enum(WA_PURPOSES), body: z.string().trim().min(10, "Write the message.").max(1000), providerName: z.string().trim().max(80).optional() })
    .safeParse(raw);
  if (!p.success) return invalid(p.error.issues[0]?.message ?? "Check the form.");
  if (!p.data.id && !p.data.key) return invalid("Give the template a key, e.g. spa_followup.");
  const d = p.data;
  return rpc<{ id: string; status: string }>(sb, "save_wa_template", { p: { id: d.id ?? null, key: d.key ?? null, name: d.name,
    category: d.category, purpose: d.purpose, body: d.body, provider_name: d.providerName ?? null } });
}

export async function setWaTemplateStatus(sb: SupabaseClient, raw: unknown) {
  const p = z.object({ id: uuid, status: z.enum(["draft", "approved", "retired"]) }).safeParse(raw);
  if (!p.success) return invalid("Check the form.");
  return rpc(sb, "set_wa_template_status", { p_id: p.data.id, p_status: p.data.status });
}

// ---------------------------------------------------------------- Conversion analytics (Phase F)
export type AttrRow = { leads: number; booked: number; won: number; revenue: number; conversion_pct: number | null };
export type AttrCampaign = AttrRow & { code: string; name: string; channel: string; status: string; spend: number; clicks: number | null;
  impressions: number | null; reached: number; refunded: number; days_to_convert: number | null; cost_per_lead: number | null;
  cost_per_customer: number | null; roas: number | null };
export type AttrReport = {
  totals: { spend: number; leads: number; reached: number; booked: number; won: number; revenue: number; refunded: number;
    days_to_convert: number | null; campaign_leads: number; campaign_won: number; campaign_revenue: number; paid_untagged: number;
    cost_per_lead: number | null; cost_per_customer: number | null; roas: number | null; conversion_pct: number | null };
  campaigns: AttrCampaign[];
  sources: (AttrRow & { code: string; name: string; kind: string; reached: number })[];
  branches: (AttrRow & { name: string })[];
  weeks: { week: string; leads: number; won: number; revenue: number; spend: number }[];
  lost_reasons: { reason: string; n: number }[];
  shared_spend_note: number | null;
};

const ymd = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);

export async function recordSpend(sb: SupabaseClient, raw: unknown) {
  const p = z.object({ campaign: uuid, date: ymd, amount: z.coerce.number().min(0, "Amount cannot be negative.").max(1000000),
    clicks: z.coerce.number().int().min(0).optional(), impressions: z.coerce.number().int().min(0).optional() }).safeParse(raw);
  if (!p.success) return invalid(p.error.issues[0]?.message ?? "Choose the campaign, date and amount.");
  const d = p.data;
  return rpc<{ campaign: string; date: string; amount: number }>(sb, "record_campaign_spend",
    { p_campaign: d.campaign, p_date: d.date, p_amount: d.amount, p_clicks: d.clicks ?? null, p_impressions: d.impressions ?? null, p_source: "manual" });
}

export const importSpend = (sb: SupabaseClient, rows: Record<string, string>[]) =>
  rpc<{ imported: number; errors: { line: number; error: string }[] }>(sb, "import_campaign_spend", { p_rows: rows });

// ---------------------------------------------------------------- Going live (Phase G groundwork)
export type GoLiveItem = { key: string; label: string; done: boolean; detail: string };
export type GoLive = { items: GoLiveItem[]; ready: boolean; central_number: string | null; ai_answer_mode: "fallback" | "first"; ring_seconds: number };

export async function setCentralLine(sb: SupabaseClient, raw: unknown) {
  const p = z.object({ number: z.string().trim().max(20).optional(), mode: z.enum(["fallback", "first"]),
    ring: z.coerce.number().int().min(10, "Ring time must be 10 to 60 seconds.").max(60, "Ring time must be 10 to 60 seconds.") }).safeParse(raw);
  if (!p.success) return invalid(p.error.issues[0]?.message ?? "Check the form.");
  return rpc<{ number: string | null }>(sb, "set_central_line", { p_number: p.data.number ?? null, p_mode: p.data.mode, p_ring: p.data.ring });
}

export async function setTransferPhone(sb: SupabaseClient, raw: unknown) {
  const p = z.object({ branch: uuid, phone: z.string().trim().max(20).optional() }).safeParse(raw);
  if (!p.success) return invalid("Choose the branch.");
  return rpc(sb, "set_transfer_phone", { p_branch: p.data.branch, p_phone: p.data.phone ?? null });
}

// ---------------------------------------------------------------- Retention (Phase F, second half)
export type DueRow = { customer_id: string; customer: string; phone_last4: string; branch: string; category: string; category_id: string;
  service: string; last_visit: string; due_date: string; days_overdue: number; visits: number; lifetime_spend: number;
  whatsapp_ok: boolean; marketing_ok: boolean; reminded: boolean; upcoming_appointment: boolean };
export type RetentionSummary = { customers: number; repeat_customers: number; repeat_pct: number | null; avg_gap_days: number | null;
  avg_spend: number | null; lapsed_60: number; due_7: number; reminders_30: number; came_back_after_reminder: number;
  last_30: { new_revenue: number; returning_revenue: number; new_customers: number; returning_visits: number } };

export async function sendRevisit(sb: SupabaseClient, raw: unknown) {
  const p = z.object({ customer: uuid, category: uuid }).safeParse(raw);
  if (!p.success) return invalid("Choose the customer.");
  return rpc<{ id: string; status: string; note: string | null; thread_id: string }>(sb, "send_revisit_reminder",
    { p_customer: p.data.customer, p_category: p.data.category });
}

export const queueRevisits = (sb: SupabaseClient, branch?: string) =>
  rpc<{ queued: number; skipped: { customer: string; reason: string }[] }>(sb, "queue_revisit_reminders", { p_branch: branch ?? null });

export async function setRetentionRule(sb: SupabaseClient, raw: unknown) {
  const p = z.object({ category: uuid, days: z.string().trim().optional() }).safeParse(raw);
  if (!p.success) return invalid("Choose the service type.");
  const days = p.data.days ? Number(p.data.days) : null;
  if (days !== null && (!Number.isInteger(days) || days < 7 || days > 365)) return invalid("Choose 7 to 365 days, or leave it empty to switch reminders off.");
  return rpc(sb, "set_retention_rule", { p_category: p.data.category, p_days: days });
}
