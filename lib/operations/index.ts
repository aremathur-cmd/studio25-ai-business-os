import type { SupabaseClient } from "@supabase/supabase-js";
import { z } from "zod";
import type { UserContext } from "@/lib/auth/context";
import { fail, invalid, type OpResult } from "@/lib/actions";
import { completeService } from "@/lib/inventory";

/** Salon operations: visits, service logging, approvals and day-end. */

export const visitInput = z.object({
  branchId: z.string().uuid(),
  phone: z.string().trim().min(10, "Enter a 10-digit mobile number."),
  name: z.string().trim().max(80).optional(),
});

export async function openVisit(sb: SupabaseClient, raw: unknown): Promise<OpResult<{ id: string; customer_id: string }>> {
  const p = visitInput.safeParse(raw);
  if (!p.success) return invalid(p.error.issues[0]?.message ?? "Check the details.");
  const { data, error } = await sb.rpc("open_visit", { p_branch: p.data.branchId, p_phone: p.data.phone, p_name: p.data.name || null });
  return error ? fail(error) : { ok: true, data };
}

export const HEARD_FROM = [
  ["google_business", "Google search / Maps"],
  ["google_ads", "Google ad"],
  ["instagram", "Instagram"],
  ["meta_ads", "Facebook / Instagram ad"],
  ["referral", "Friend or family"],
  ["walk_in", "Passing by"],
  ["website", "Our website"],
  ["whatsapp", "WhatsApp"],
] as const;

const checkInDetailsInput = z.object({
  visitId: z.string().uuid(),
  whatsapp: z.boolean(),
  marketing: z.boolean(),
  heardFrom: z.enum(HEARD_FROM.map(([c]) => c) as [string, ...string[]]).optional(),
});

export async function recordCheckInDetails(sb: SupabaseClient, raw: unknown): Promise<OpResult<{ lead_id: string | null }>> {
  const p = checkInDetailsInput.safeParse(raw);
  if (!p.success) return invalid(p.error.issues[0]?.message ?? "Check the details.");
  const { data, error } = await sb.rpc("record_check_in_details", {
    p_visit: p.data.visitId, p_whatsapp: p.data.whatsapp, p_marketing: p.data.marketing, p_heard_from: p.data.heardFrom ?? null,
  });
  return error ? fail(error) : { ok: true, data };
}

export async function closeVisit(sb: SupabaseClient, visitId: unknown): Promise<OpResult<{ id: string; status: string }>> {
  const p = z.string().uuid().safeParse(visitId);
  if (!p.success) return invalid("Invalid visit.");
  const { data, error } = await sb.rpc("close_visit", { p_visit: p.data });
  return error ? fail(error) : { ok: true, data };
}

export const serviceInput = z.object({
  visitId: z.string().uuid().optional(),
  customerPhone: z.string().trim().regex(/^\d{10}$/, "Enter the customer's 10-digit mobile number.").optional(),
  serviceId: z.string().uuid("Choose a service."),
  amount: z.coerce.number().min(0, "Amount cannot be negative.").max(500000, "Amount looks too high."),
  employeeId: z.string().uuid().optional(),
}).refine((v) => v.visitId || v.customerPhone, { message: "Choose the customer's visit." });

/**
 * Logs a completed service. Employees always log for themselves; managers may name the stylist.
 * Material use is recorded in the same transaction: the standard bill of materials unless
 * `lines` lists what was actually used (see lib/inventory completeService).
 */
export async function logService(sb: SupabaseClient, ctx: UserContext, raw: unknown): Promise<OpResult<{ id: string; status: string; material_cost: number }>> {
  const p = serviceInput.safeParse(raw);
  if (!p.success) return invalid(p.error.issues[0]?.message ?? "Check the form.");
  if (ctx.role === "employee" && !ctx.employeeId) return invalid("Your login is not linked to an employee record.");
  const extra = (raw ?? {}) as { variant?: unknown; lines?: unknown; clientKey?: unknown };
  const r = await completeService(sb, {
    serviceId: p.data.serviceId, amount: p.data.amount, visitId: p.data.visitId, customerPhone: p.data.customerPhone,
    employeeId: ctx.role === "employee" ? undefined : p.data.employeeId, variant: extra.variant ?? "standard",
    lines: extra.lines, clientKey: extra.clientKey,
  });
  if (!r.ok) return r;
  return { ok: true, data: { id: r.data.entry_id, status: "pending", material_cost: r.data.material_cost } };
}

export const reviewInput = z.object({
  entryId: z.string().uuid(),
  decision: z.enum(["approved", "rejected"]),
  amount: z.coerce.number().min(0).max(500000).optional(),
  note: z.string().trim().max(300).optional(),
});

export async function reviewService(sb: SupabaseClient, raw: unknown): Promise<OpResult<{ id: string; status: string }>> {
  const p = reviewInput.safeParse(raw);
  if (!p.success) return invalid("Check the amount and try again.");
  if (p.data.decision === "rejected" && !p.data.note) return invalid("Add a short reason before rejecting.");
  const { data, error } = await sb.rpc("review_service_entry", {
    p_entry_id: p.data.entryId,
    p_decision: p.data.decision,
    p_approved_amount: p.data.decision === "approved" && p.data.amount !== undefined ? p.data.amount.toFixed(2) : null,
    p_note: p.data.note || null,
  });
  return error ? fail(error) : { ok: true, data };
}

export const dayEndInput = z.object({
  branchId: z.string().uuid(),
  date: z.string().regex(/^\d{4}-\d{2}-\d{2}$/),
  cashCounted: z.coerce.number().min(0, "Enter the cash you physically counted."),
  note: z.string().trim().max(500).optional(),
});

export async function submitDayEnd(sb: SupabaseClient, raw: unknown): Promise<OpResult<{ id: string; status: string; cash_variance: number }>> {
  const p = dayEndInput.safeParse(raw);
  if (!p.success) return invalid(p.error.issues[0]?.message ?? "Check the form.");
  const { data, error } = await sb.rpc("submit_day_end", {
    p_branch: p.data.branchId,
    p_date: p.data.date,
    p_cash_counted: p.data.cashCounted.toFixed(2),
    p_note: p.data.note || null,
  });
  return error ? fail(error) : { ok: true, data };
}

export const dayEndReviewInput = z.object({
  closingId: z.string().uuid(),
  decision: z.enum(["approved", "returned"]),
  note: z.string().trim().max(500).optional(),
});

export async function reviewDayEnd(sb: SupabaseClient, raw: unknown): Promise<OpResult<{ id: string; status: string }>> {
  const p = dayEndReviewInput.safeParse(raw);
  if (!p.success) return invalid("Check the details and try again.");
  const { data, error } = await sb.rpc("review_day_end", {
    p_closing_id: p.data.closingId,
    p_decision: p.data.decision,
    p_note: p.data.note || null,
  });
  return error ? fail(error) : { ok: true, data };
}
