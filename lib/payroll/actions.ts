"use server";

import { revalidatePath } from "next/cache";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import type { ActionState } from "@/lib/actions";
import { formatINR } from "@/lib/format";
import * as pay from "@/lib/payroll";

/** Server actions for attendance, leave, incentive schemes and payroll runs. */

const str = (f: FormData, k: string) => {
  const v = f.get(k);
  return v === null || v === "" ? undefined : String(v);
};

function refresh() {
  for (const p of ["/employee/attendance", "/employee/incentives", "/manager/attendance", "/owner/payroll", "/owner/profitability"]) {
    revalidatePath(p);
  }
}

export async function clockAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("employee", "receptionist", "manager");
  const sb = await createClient();
  if (str(f, "what") === "out") {
    const r = await pay.clockOut(sb);
    if (!r.ok) return { error: r.error };
    refresh();
    return { success: `Clocked out after ${r.data.hours} hours.` };
  }
  const r = await pay.clockIn(sb);
  if (!r.ok) return { error: r.error };
  refresh();
  return { success: r.data.late ? `Clocked in, ${r.data.late_minutes} minutes after the shift start.` : "Clocked in. Have a good day." };
}

export async function markAttendanceAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("manager", "owner");
  const rows: { employee_id: string; status: string; note?: string }[] = [];
  for (const [k, v] of f.entries()) {
    if (!k.startsWith("status.") || !v) continue;
    const id = k.slice(7);
    rows.push({ employee_id: id, status: String(v), ...(str(f, `note.${id}`) ? { note: str(f, `note.${id}`) } : {}) });
  }
  if (rows.length === 0) return { error: "Nothing to save." };
  const r = await pay.markAttendance(await createClient(), { branchId: str(f, "branchId"), date: str(f, "date"), rows });
  if (!r.ok) return { error: r.error };
  refresh();
  return { success: r.data.updated ? `Saved ${r.data.updated} change(s).` : "No changes — days on approved leave are kept." };
}

export async function requestLeaveAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("employee", "receptionist", "manager", "owner");
  const r = await pay.requestLeave(await createClient(), {
    type: str(f, "type"), from: str(f, "from"), to: str(f, "to"), halfDay: f.get("halfDay") === "on",
    reason: str(f, "reason"), employeeId: str(f, "employeeId"),
  });
  if (!r.ok) return { error: r.error };
  refresh();
  return { success: `Request for ${r.data.days} day(s) sent for approval.` };
}

export async function reviewLeaveAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("manager", "owner");
  const r = await pay.reviewLeave(await createClient(), { id: str(f, "id"), decision: str(f, "decision"), note: str(f, "note") });
  if (!r.ok) return { error: r.error };
  refresh();
  return { success: str(f, "decision") === "approved" ? "Approved; attendance updated." : "Rejected." };
}

export async function cancelLeaveAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("employee", "receptionist", "manager", "owner");
  const r = await pay.cancelLeave(await createClient(), { id: str(f, "id") });
  if (!r.ok) return { error: r.error };
  refresh();
  return { success: "Request cancelled." };
}

export async function calculateAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner", "accountant");
  const r = await pay.calculatePayroll(await createClient(), { month: str(f, "month") });
  if (!r.ok) return { error: r.error };
  refresh();
  return { success: `${r.data.run_no}: ${r.data.employees} payslips, net ${formatINR(r.data.totals?.net_pay)}. Branch managers can now check it.` };
}

export async function verifyBranchAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("manager", "owner");
  const r = await pay.verifyBranch(await createClient(), { runId: str(f, "runId"), branchId: str(f, "branchId"), note: str(f, "note") });
  if (!r.ok) return { error: r.error };
  refresh();
  return { success: "Branch verified. The accountant has been cleared to check the register." };
}

export async function runStepAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner", "accountant");
  const step = str(f, "step");
  const r = await pay.runStep(await createClient(), { runId: str(f, "runId"), step, note: str(f, "note"), reference: str(f, "reference") });
  if (!r.ok) return { error: r.error };
  refresh();
  const msg: Record<string, string> = {
    verify: "Verified and sent to the owner for approval.", return: "Sent back to draft.",
    approve: "Approved. Payslips are now visible to staff and the month is locked.", paid: "Marked as paid.",
  };
  return { success: msg[step ?? ""] ?? "Done." };
}

export async function saveSchemeAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner");
  const slabs: pay.Slab[] = [];
  for (let i = 0; i < 6; i++) {
    const from = str(f, `slab.from.${i}`), rate = str(f, `slab.rate.${i}`);
    if (from === undefined || rate === undefined) continue;
    const to = str(f, `slab.to.${i}`);
    slabs.push({ from: Number(from), to: to === undefined ? null : Number(to), rate_pct: Number(rate) });
  }
  const r = await pay.saveScheme(await createClient(), {
    designationId: str(f, "designationId"), effectiveFrom: str(f, "effectiveFrom"), basis: str(f, "basis"), scope: str(f, "scope"),
    flatRate: str(f, "flatRate"), categories: f.getAll("cat").map(String), retailRate: str(f, "retailRate"),
    target: str(f, "target"), performanceBonus: str(f, "performanceBonus"), attendanceBonus: str(f, "attendanceBonus"),
    maxLateDays: str(f, "maxLateDays"), slabs, note: str(f, "note"),
  });
  if (!r.ok) return { error: r.error };
  refresh();
  return { success: "Scheme saved. It applies from the month you chose; earlier months keep their own rules." };
}

export async function saveSalaryAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner");
  const r = await pay.saveSalary(await createClient(), {
    designationId: str(f, "designationId"), monthlyFixed: str(f, "monthlyFixed"), effectiveFrom: str(f, "effectiveFrom"), note: str(f, "note"),
  });
  if (!r.ok) return { error: r.error };
  refresh();
  return { success: "Salary saved from that month." };
}

export async function settingsAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner");
  const r = await pay.updateSettings(await createClient(), {
    shift_start: str(f, "shift_start"), late_grace_min: str(f, "late_grace_min"), divisor_days: str(f, "divisor_days"),
    casual_leave_per_year: str(f, "casual_leave_per_year"), sick_leave_per_year: str(f, "sick_leave_per_year"),
    pf_enabled: f.get("pf_enabled") === "on", esi_enabled: f.get("esi_enabled") === "on",
    incentive_needs_verified_payment: f.get("incentive_needs_verified_payment") === "on",
  });
  if (!r.ok) return { error: r.error };
  refresh();
  return { success: "Settings saved." };
}

export async function holidayAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner");
  const r = await pay.setHoliday(await createClient(), { date: str(f, "date"), name: str(f, "name"), remove: f.get("remove") === "1" });
  if (!r.ok) return { error: r.error };
  refresh();
  return { success: f.get("remove") === "1" ? "Holiday removed." : "Holiday saved." };
}

export async function advanceAction(_p: ActionState, f: FormData): Promise<ActionState> {
  await requireRole("owner", "accountant");
  const r = await pay.recordAdvance(await createClient(), {
    employeeId: str(f, "employeeId"), amount: str(f, "amount"), recovery: str(f, "recovery"), note: str(f, "note"),
  });
  if (!r.ok) return { error: r.error };
  refresh();
  return { success: "Advance recorded; it will be recovered through payroll." };
}
