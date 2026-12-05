import type { SupabaseClient } from "@supabase/supabase-js";
import { z } from "zod";
import { fail, invalid, type OpResult } from "@/lib/actions";
import { leaveInput, month, money, note, schemeInput, uuid, ymd } from "./rules";

export * from "./rules";

/**
 * People (OS 04): attendance, leave, incentive schemes and the monthly payroll run.
 * Every change goes through one database function, which checks the caller's role and
 * branch, refuses changes to approved months and writes the audit log. Employees see
 * only their own earnings; managers see attendance and incentive figures, never salaries.
 */

export type BranchPayroll = { branch_id: string; branch_code: string; employees: number; monthly_fixed: number };

/** Monthly fixed payroll by branch from the compensation master in force today (owner / accountant). */
export async function fixedPayrollByBranch(sb: SupabaseClient): Promise<BranchPayroll[]> {
  const { data } = await sb.rpc("fixed_payroll_by_branch", { p_on: null });
  return ((data ?? []) as BranchPayroll[]).map((r) => ({ ...r, monthly_fixed: Number(r.monthly_fixed), employees: Number(r.employees) }));
}

export const ATTENDANCE_STATUSES = ["present", "half_day", "absent", "week_off", "holiday"] as const;
export const STATUS_LABEL: Record<string, string> = {
  present: "Present", half_day: "Half day", absent: "Absent", paid_leave: "Paid leave", unpaid_leave: "Unpaid leave",
  week_off: "Weekly off", holiday: "Holiday", unmarked: "Not marked", future: "", not_employed: "Not employed",
};
export const STATUS_SHORT: Record<string, string> = {
  present: "P", half_day: "½", absent: "A", paid_leave: "L", unpaid_leave: "U", week_off: "W", holiday: "H",
  unmarked: "?", future: "", not_employed: "–",
};
export const WEEKDAYS = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"];
export const RUN_STATUS_LABEL: Record<string, string> = {
  draft: "Draft — branch checks", verified: "Verified by accountant", approved: "Approved by owner", paid: "Paid",
};

export type Earnings = {
  source: "payslip" | "provisional"; run_status: string | null; run_no?: string; provisional?: boolean; period_month: string;
  calendar_days: number; scheduled_days: number; payable_days: number; lop_days: number; unmarked_days: number; late_days: number;
  monthly_fixed: number; lop_deduction: number; service_basis: number; service_incentive: number; retail_basis: number;
  retail_incentive: number; performance_bonus: number; attendance_bonus: number; gross: number; advance_recovery: number;
  pf: number; esi: number; net_pay: number;
  details: {
    scheme: null | { basis: string; revenue_scope: string; flat_rate_pct: number; categories: string[] | null; retail_rate_pct: number;
      monthly_target: number; performance_bonus: number; attendance_bonus: number; max_late_days: number; effective_from: string };
    slabs: { from: number; to: number | null; rate_pct: number; amount: number }[];
    services_counted: number; per_day_rate: number; statutory_note: string;
  };
  skip?: boolean; reason?: string;
};


async function rpc<T>(sb: SupabaseClient, fn: string, args: Record<string, unknown>): Promise<OpResult<T>> {
  const { data, error } = await sb.rpc(fn, args);
  return error ? fail(error) : { ok: true, data: data as T };
}
function parse<S extends z.ZodTypeAny>(schema: S, raw: unknown): { ok: true; data: z.infer<S> } | ReturnType<typeof invalid> {
  const p = schema.safeParse(raw);
  return p.success ? { ok: true, data: p.data } : invalid(p.error.issues[0]?.message ?? "Check the form.");
}

// ---------------------------------------------------------------- Attendance
export const clockIn = (sb: SupabaseClient) => rpc<{ work_date: string; late_minutes: number; late: boolean }>(sb, "clock_in", { p_note: null });
export const clockOut = (sb: SupabaseClient) => rpc<{ work_date: string; hours: number }>(sb, "clock_out", {});

export const markInput = z.object({
  branchId: uuid, date: ymd,
  rows: z.array(z.object({ employee_id: uuid, status: z.enum(ATTENDANCE_STATUSES), note: z.string().max(200).optional() })).min(1).max(80),
});
export async function markAttendance(sb: SupabaseClient, raw: unknown) {
  const p = parse(markInput, raw);
  if (!p.ok) return p;
  return rpc<{ updated: number }>(sb, "mark_attendance", { p_branch: p.data.branchId, p_date: p.data.date, p_rows: p.data.rows });
}

// ---------------------------------------------------------------- Leave
export async function requestLeave(sb: SupabaseClient, raw: unknown) {
  const p = parse(leaveInput, raw);
  if (!p.ok) return p;
  return rpc<{ id: string; days: number }>(sb, "request_leave", {
    p_type: p.data.type, p_from: p.data.from, p_to: p.data.to ?? p.data.from, p_half_day: p.data.halfDay,
    p_reason: p.data.reason ?? null, p_employee: p.data.employeeId ?? null,
  });
}
export async function reviewLeave(sb: SupabaseClient, raw: unknown) {
  const p = parse(z.object({ id: uuid, decision: z.enum(["approved", "rejected"]), note }), raw);
  if (!p.ok) return p;
  return rpc(sb, "review_leave", { p_id: p.data.id, p_decision: p.data.decision, p_note: p.data.note ?? null });
}
export async function cancelLeave(sb: SupabaseClient, raw: unknown) {
  const p = parse(z.object({ id: uuid }), raw);
  if (!p.ok) return p;
  return rpc(sb, "cancel_leave", { p_id: p.data.id });
}

// ---------------------------------------------------------------- Payroll run
export async function calculatePayroll(sb: SupabaseClient, raw: unknown) {
  const p = parse(z.object({ month }), raw);
  if (!p.ok) return p;
  return rpc<{ id: string; run_no: string; employees: number; totals: Record<string, number> }>(sb, "calculate_payroll", { p_month: p.data.month });
}
export async function verifyBranch(sb: SupabaseClient, raw: unknown) {
  const p = parse(z.object({ runId: uuid, branchId: uuid, note }), raw);
  if (!p.ok) return p;
  return rpc(sb, "verify_payroll_branch", { p_run: p.data.runId, p_branch: p.data.branchId, p_note: p.data.note ?? null });
}
export async function runStep(sb: SupabaseClient, raw: unknown) {
  const p = parse(z.object({ runId: uuid, step: z.enum(["verify", "return", "approve", "paid"]), note, reference: z.string().trim().max(80).optional() }), raw);
  if (!p.ok) return p;
  const { runId, step } = p.data;
  if (step === "verify") return rpc(sb, "verify_payroll_run", { p_run: runId, p_note: p.data.note ?? null });
  if (step === "return") return rpc(sb, "return_payroll_run", { p_run: runId, p_note: p.data.note ?? "" });
  if (step === "approve") return rpc(sb, "approve_payroll_run", { p_run: runId });
  return rpc(sb, "mark_payroll_paid", { p_run: runId, p_reference: p.data.reference ?? "" });
}

// ---------------------------------------------------------------- Owner settings
export async function saveScheme(sb: SupabaseClient, raw: unknown) {
  const p = parse(schemeInput, raw);
  if (!p.ok) return p;
  const d = p.data;
  return rpc(sb, "save_incentive_scheme", {
    p_designation: d.designationId, p_effective_from: d.effectiveFrom, p_basis: d.basis, p_revenue_scope: d.scope,
    p_flat_rate_pct: d.flatRate, p_categories: d.categories.length ? d.categories : null, p_retail_rate_pct: d.retailRate,
    p_monthly_target: d.target, p_performance_bonus: d.performanceBonus, p_attendance_bonus: d.attendanceBonus,
    p_max_late_days: d.maxLateDays, p_slabs: d.basis === "slab" ? d.slabs : null, p_note: d.note ?? null,
  });
}
export async function saveSalary(sb: SupabaseClient, raw: unknown) {
  const p = parse(z.object({ designationId: uuid, monthlyFixed: money, effectiveFrom: month, note }), raw);
  if (!p.ok) return p;
  return rpc(sb, "save_salary_structure", {
    p_designation: p.data.designationId, p_monthly_fixed: p.data.monthlyFixed, p_effective_from: p.data.effectiveFrom, p_note: p.data.note ?? null,
  });
}
export async function updateSettings(sb: SupabaseClient, raw: Record<string, unknown>) {
  const p = parse(z.object({
    shift_start: z.string().regex(/^\d{2}:\d{2}$/).optional(), late_grace_min: z.coerce.number().int().min(0).max(120).optional(),
    divisor_days: z.coerce.number().int().min(20).max(31).optional(), casual_leave_per_year: z.coerce.number().min(0).max(60).optional(),
    sick_leave_per_year: z.coerce.number().min(0).max(60).optional(), pf_enabled: z.boolean().optional(),
    esi_enabled: z.boolean().optional(), incentive_needs_verified_payment: z.boolean().optional(),
  }), raw);
  if (!p.ok) return p;
  return rpc(sb, "update_payroll_settings", { p: p.data });
}
export async function setHoliday(sb: SupabaseClient, raw: unknown) {
  const p = parse(z.object({ date: ymd, name: z.string().trim().max(80).optional(), remove: z.coerce.boolean().default(false) }), raw);
  if (!p.ok) return p;
  return rpc(sb, "set_holiday", { p_date: p.data.date, p_name: p.data.name ?? "", p_remove: p.data.remove });
}
export async function recordAdvance(sb: SupabaseClient, raw: unknown) {
  const p = parse(z.object({ employeeId: uuid, amount: z.coerce.number().positive("Enter the amount."), recovery: z.coerce.number().positive("Enter the monthly recovery."), note }), raw);
  if (!p.ok) return p;
  return rpc(sb, "record_salary_advance", { p_employee: p.data.employeeId, p_amount: p.data.amount, p_monthly_recovery: p.data.recovery, p_note: p.data.note ?? null });
}

