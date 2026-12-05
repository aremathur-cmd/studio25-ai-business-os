import { NextResponse, type NextRequest } from "next/server";
import { createClient } from "@/lib/supabase/server";
import { toCsv } from "@/lib/inventory/csv";

/**
 * GET /api/payroll/export?run=<id>&kind=register|bank — CSV of a payroll run.
 * Runs as the signed-in user: row-level security limits payslips to the owner and accountant.
 * The bank file has no account numbers; staff bank details stay in the bank's own portal.
 */
type Slip = {
  period_month: string; scheduled_days: number; payable_days: number; lop_days: number; late_days: number; monthly_fixed: number;
  lop_deduction: number; service_basis: number; service_incentive: number; retail_incentive: number; performance_bonus: number;
  attendance_bonus: number; gross: number; advance_recovery: number; pf: number; esi: number; net_pay: number;
  employees: { employee_code: string; first_name: string; last_name: string } | null; designations: { name: string } | null;
  branches: { code: string; name: string } | null; payroll_runs: { run_no: string; status: string } | null;
};

export async function GET(req: NextRequest) {
  const sb = await createClient();
  const { data: auth } = await sb.auth.getUser();
  if (!auth.user) return NextResponse.json({ error: "Sign in required" }, { status: 401 });
  const run = req.nextUrl.searchParams.get("run") ?? "";
  const kind = req.nextUrl.searchParams.get("kind") === "bank" ? "bank" : "register";
  if (!/^[0-9a-f-]{36}$/i.test(run)) return NextResponse.json({ error: "Choose a payroll run" }, { status: 400 });

  const { data: r } = await sb.from("payroll_runs").select("run_no, status, period_month").eq("id", run).maybeSingle();
  if (!r) return NextResponse.json({ error: "Payroll run not found" }, { status: 404 });
  if (kind === "bank" && !["approved", "paid"].includes(r.status)) {
    return NextResponse.json({ error: "The bank file is available once the owner approves the payroll" }, { status: 409 });
  }
  const { data, error } = await sb.from("payslips")
    .select("period_month, scheduled_days, payable_days, lop_days, late_days, monthly_fixed, lop_deduction, service_basis, service_incentive, retail_incentive, performance_bonus, attendance_bonus, gross, advance_recovery, pf, esi, net_pay, employees(employee_code, first_name, last_name), designations(name), branches(code, name), payroll_runs(run_no, status)")
    .eq("run_id", run);
  if (error) return NextResponse.json({ error: error.message }, { status: 400 });
  const slips = ((data ?? []) as unknown as Slip[]).sort((a, b) => (a.employees?.employee_code ?? "").localeCompare(b.employees?.employee_code ?? ""));

  const rows = kind === "bank"
    ? slips.map((s) => ({
        employee_code: s.employees?.employee_code, name: `${s.employees?.first_name} ${s.employees?.last_name}`,
        branch: s.branches?.code, amount: Number(s.net_pay).toFixed(2), narration: `Salary ${r.period_month.slice(0, 7)} ${r.run_no}`,
      }))
    : slips.map((s) => ({
        run_no: s.payroll_runs?.run_no, month: s.period_month, employee_code: s.employees?.employee_code,
        name: `${s.employees?.first_name} ${s.employees?.last_name}`, branch: s.branches?.name, designation: s.designations?.name,
        scheduled_days: s.scheduled_days, payable_days: s.payable_days, lop_days: s.lop_days, late_days: s.late_days,
        monthly_fixed: s.monthly_fixed, lop_deduction: s.lop_deduction, eligible_service_revenue: s.service_basis,
        service_incentive: s.service_incentive, retail_incentive: s.retail_incentive, performance_bonus: s.performance_bonus,
        attendance_bonus: s.attendance_bonus, gross: s.gross, advance_recovery: s.advance_recovery, pf: s.pf, esi: s.esi, net_pay: s.net_pay,
      }));
  return new NextResponse(toCsv(rows as Record<string, unknown>[]), {
    headers: {
      "Content-Type": "text/csv; charset=utf-8",
      "Content-Disposition": `attachment; filename="studio25-${kind === "bank" ? "bank-file" : "salary-register"}-${r.period_month.slice(0, 7)}.csv"`,
      "Cache-Control": "no-store",
    },
  });
}
