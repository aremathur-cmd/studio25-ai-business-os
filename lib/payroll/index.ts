import type { SupabaseClient } from "@supabase/supabase-js";

export type BranchPayroll = { branch_id: string; branch_code: string; employees: number; monthly_fixed: number };

/**
 * Monthly fixed payroll by branch from the compensation master in force today.
 * Owner / accountant only (enforced by row-level security). Incentives,
 * attendance deductions and statutory items arrive with the payroll engine (Milestone 4).
 */
export async function fixedPayrollByBranch(sb: SupabaseClient): Promise<BranchPayroll[]> {
  const { data } = await sb.rpc("fixed_payroll_by_branch", { p_on: null });
  return ((data ?? []) as BranchPayroll[]).map((r) => ({ ...r, monthly_fixed: Number(r.monthly_fixed), employees: Number(r.employees) }));
}
