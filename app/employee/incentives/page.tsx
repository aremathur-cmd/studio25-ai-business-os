import Link from "next/link";
import { AppShell } from "@/components/ui/AppShell";
import { StatCard } from "@/components/ui/StatCard";
import { DataTable } from "@/components/inventory/DataTable";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatINR, formatMonthYear, istMonthStart } from "@/lib/format";
import { describeSlabs, type Earnings } from "@/lib/payroll";

export const dynamic = "force-dynamic";

type Slip = { id: string; period_month: string; gross: number; net_pay: number; service_incentive: number; retail_incentive: number;
  performance_bonus: number; attendance_bonus: number; payroll_runs: { status: string; run_no: string } | null };

export default async function EarningsPage() {
  const ctx = await requireRole("employee", "receptionist", "manager");
  if (!ctx.employeeId) {
    return <AppShell ctx={ctx} title="My earnings"><div className="card p-6 text-sm">Your login is not linked to an employee record.</div></AppShell>;
  }
  const sb = await createClient();
  const [{ data: now, error }, { data: slips }] = await Promise.all([
    sb.rpc("my_earnings", { p_month: null }),
    sb.from("payslips").select("id, period_month, gross, net_pay, service_incentive, retail_incentive, performance_bonus, attendance_bonus, payroll_runs(status, run_no)")
      .eq("employee_id", ctx.employeeId).order("period_month", { ascending: false }).limit(12),
  ]);
  const e = now as Earnings | null;
  const scheme = e?.details?.scheme;
  const incentives = e ? Number(e.service_incentive) + Number(e.retail_incentive) + Number(e.performance_bonus) + Number(e.attendance_bonus) : 0;

  return (
    <AppShell ctx={ctx} title="My earnings" subtitle={`OS 04 · People · ${formatMonthYear(istMonthStart())} so far`}>
      {error || !e || e.skip ? (
        <div className="card p-6 text-sm">{error?.message ?? e?.reason ?? "Your earnings are not available yet."}</div>
      ) : (
        <>
          <section className="grid grid-cols-2 gap-3 lg:grid-cols-4">
            <StatCard label="Incentives so far" value={formatINR(incentives)} tone="gold" hint={`${e.details.services_counted} paid and verified services`} />
            <StatCard label="Eligible revenue" value={formatINR(e.service_basis)} hint={scheme?.revenue_scope === "branch" ? "Your branch, excluding GST" : "Excluding GST"} />
            <StatCard label="Days paid so far" value={`${Number(e.payable_days)} of ${Number(e.scheduled_days)}`} hint={Number(e.lop_days) ? `${Number(e.lop_days)} day(s) without pay` : "No loss of pay"} />
            <StatCard label="Estimated take-home" value={formatINR(e.net_pay)} tone="emerald" hint="Provisional until payroll is approved" />
          </section>

          <section className="mt-6 grid gap-6 lg:grid-cols-2">
            <div className="card p-5">
              <h2 className="mb-1 text-lg font-semibold">How your incentive works</h2>
              {!scheme ? <p className="text-sm text-charcoal/60">No incentive scheme applies to your role yet.</p> : (
                <ul className="space-y-1 text-sm">
                  {scheme.basis === "slab" && <li>Progressive slabs on {scheme.revenue_scope === "branch" ? "your branch's" : "your"} revenue: {describeSlabs(e.details.slabs, formatINR)}. Each rate applies only to the part of revenue inside its slab.</li>}
                  {scheme.basis === "flat" && <li>{Number(scheme.flat_rate_pct)}% of {scheme.revenue_scope === "branch" ? "your branch's" : "your"} revenue{scheme.categories ? ` from ${scheme.categories.join(", ").toLowerCase()} services` : ""}.</li>}
                  {scheme.basis === "none" && <li>No service incentive for your role.</li>}
                  {Number(scheme.retail_rate_pct) > 0 && <li>{Number(scheme.retail_rate_pct)}% on products you sell.</li>}
                  {Number(scheme.monthly_target) > 0 && <li>{formatINR(scheme.performance_bonus)} bonus when you reach {formatINR(scheme.monthly_target)} in the month.</li>}
                  {Number(scheme.attendance_bonus) > 0 && <li>{formatINR(scheme.attendance_bonus)} for full attendance with no more than {scheme.max_late_days} late days.</li>}
                  <li className="text-xs text-charcoal/50">Only services that are approved, paid and verified count. A payment verified after month end counts in the next month.</li>
                </ul>
              )}
              {e.details.slabs.length > 0 && (
                <div className="mt-4">
                  <DataTable head={["Slab", "Rate", "Earned"]} left={1}
                    rows={e.details.slabs.map((s) => [
                      `${formatINR(s.from)}${s.to === null ? " and above" : ` – ${formatINR(s.to)}`}`, `${Number(s.rate_pct)}%`, formatINR(s.amount),
                    ])} empty="" />
                </div>
              )}
            </div>
            <div className="card p-5">
              <h2 className="mb-3 text-lg font-semibold">This month, provisional</h2>
              <DataTable head={["", "Amount"]} left={1} rows={[
                ["Fixed salary", formatINR(e.monthly_fixed)],
                ["Loss of pay", `−${formatINR(e.lop_deduction)}`],
                ["Service incentive", formatINR(e.service_incentive)],
                ["Retail commission", formatINR(e.retail_incentive)],
                ["Bonuses", formatINR(Number(e.performance_bonus) + Number(e.attendance_bonus))],
                [<b key="g">Gross</b>, <b key="gv">{formatINR(e.gross)}</b>],
                ["Advance recovery", `−${formatINR(e.advance_recovery)}`],
                ["PF and ESI (illustrative)", `−${formatINR(Number(e.pf) + Number(e.esi))}`],
                [<b key="n">Estimated net</b>, <b key="nv">{formatINR(e.net_pay)}</b>],
              ]} empty="" />
              <p className="mt-2 text-xs text-charcoal/50">The attendance bonus is decided at month end. You see only your own earnings.</p>
            </div>
          </section>
        </>
      )}

      <section className="card mt-6 p-5">
        <h2 className="mb-3 text-lg font-semibold">Payslips</h2>
        <DataTable head={["Month", "Status", "Incentives", "Gross", "Net pay", ""]}
          rows={((slips ?? []) as unknown as Slip[]).map((s) => [
            formatMonthYear(s.period_month),
            <span key="s" className="capitalize">{s.payroll_runs?.status}</span>,
            formatINR(Number(s.service_incentive) + Number(s.retail_incentive) + Number(s.performance_bonus) + Number(s.attendance_bonus)),
            formatINR(s.gross), formatINR(s.net_pay),
            <Link key="l" href={`/payslip/${s.id}`} className="underline">View</Link>,
          ])} empty="Payslips appear here once the owner approves the month's payroll." />
      </section>
    </AppShell>
  );
}
