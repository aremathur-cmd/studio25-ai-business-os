import Link from "next/link";
import { notFound } from "next/navigation";
import { getUserContext, homeFor } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatINR, formatMonthYear } from "@/lib/format";
import { PrintButton } from "@/components/payroll/PrintButton";

export const dynamic = "force-dynamic";

type Slip = {
  id: string; period_month: string; calendar_days: number; scheduled_days: number; payable_days: number; lop_days: number; late_days: number;
  monthly_fixed: number; lop_deduction: number; service_basis: number; service_incentive: number; retail_basis: number; retail_incentive: number;
  performance_bonus: number; attendance_bonus: number; gross: number; advance_recovery: number; pf: number; esi: number; net_pay: number;
  details: { services_counted?: number; per_day_rate?: number; statutory_note?: string; scheme?: { basis: string } | null };
  employees: { employee_code: string; first_name: string; last_name: string; joined_on: string | null } | null;
  designations: { name: string } | null; branches: { name: string } | null;
  payroll_runs: { run_no: string; status: string; approved_at: string | null; payment_reference: string | null } | null;
};

/** One payslip. Row-level security decides who may open it: owner, accountant, or the employee once approved. */
export default async function PayslipPage({ params }: { params: Promise<{ id: string }> }) {
  const ctx = await getUserContext();
  const { id } = await params;
  if (!/^[0-9a-f-]{36}$/i.test(id)) notFound();
  const sb = await createClient();
  const { data } = await sb.from("payslips")
    .select("*, employees(employee_code, first_name, last_name, joined_on), designations(name), branches(name), payroll_runs(run_no, status, approved_at, payment_reference)")
    .eq("id", id).maybeSingle();
  if (!data) notFound();
  const s = data as unknown as Slip;
  const earn: [string, number][] = [
    ["Fixed salary", s.monthly_fixed], ["Service incentive", s.service_incentive], ["Retail commission", s.retail_incentive],
    ["Performance bonus", s.performance_bonus], ["Attendance bonus", s.attendance_bonus],
  ];
  const ded: [string, number][] = [
    [`Loss of pay (${Number(s.lop_days)} day${Number(s.lop_days) === 1 ? "" : "s"})`, s.lop_deduction], ["Salary advance recovery", s.advance_recovery],
    ["Provident fund (employee)", s.pf], ["ESI (employee)", s.esi],
  ];
  const back = ctx.role === "owner" || ctx.role === "accountant" ? "/owner/payroll" : ctx.role === "manager" || ctx.role === "employee" || ctx.role === "receptionist" ? "/employee/incentives" : homeFor(ctx.role);

  return (
    <main className="mx-auto max-w-3xl p-6 print:p-0">
      <div className="mb-4 flex items-center justify-between print:hidden">
        <Link href={back} className="text-sm underline">← Back</Link>
        <PrintButton />
      </div>
      <article className="card p-8 print:border-0 print:shadow-none">
        <header className="mb-6 flex items-start justify-between border-b border-black/10 pb-4">
          <div>
            <p className="brand-mark text-xl font-semibold">STUDIO 25</p>
            <p className="text-xs text-charcoal/60">Payslip for {formatMonthYear(s.period_month)}</p>
          </div>
          <div className="text-right text-xs text-charcoal/60">
            <p>{s.payroll_runs?.run_no} · <span className="capitalize">{s.payroll_runs?.status}</span></p>
            {s.payroll_runs?.payment_reference && <p>Bank ref. {s.payroll_runs.payment_reference}</p>}
          </div>
        </header>
        <section className="mb-6 grid grid-cols-2 gap-2 text-sm">
          <p><span className="text-charcoal/50">Employee</span><br />{s.employees?.first_name} {s.employees?.last_name} ({s.employees?.employee_code})</p>
          <p><span className="text-charcoal/50">Designation · branch</span><br />{s.designations?.name} · {s.branches?.name}</p>
          <p><span className="text-charcoal/50">Days</span><br />{Number(s.payable_days)} paid of {Number(s.scheduled_days)} working days ({s.calendar_days} calendar)</p>
          <p><span className="text-charcoal/50">Incentive basis</span><br />{formatINR(s.service_basis)} from {s.details?.services_counted ?? 0} verified services{Number(s.retail_basis) ? ` · ${formatINR(s.retail_basis)} retail` : ""}</p>
        </section>
        <section className="grid gap-6 sm:grid-cols-2">
          <table className="w-full text-sm">
            <thead><tr className="text-left text-xs uppercase tracking-wide text-charcoal/50"><th className="py-1">Earnings</th><th className="py-1 text-right">₹</th></tr></thead>
            <tbody className="divide-y divide-black/5">
              {earn.map(([k, v]) => <tr key={k}><td className="py-1.5">{k}</td><td className="py-1.5 text-right tabular-nums">{formatINR(v)}</td></tr>)}
            </tbody>
          </table>
          <table className="w-full text-sm">
            <thead><tr className="text-left text-xs uppercase tracking-wide text-charcoal/50"><th className="py-1">Deductions</th><th className="py-1 text-right">₹</th></tr></thead>
            <tbody className="divide-y divide-black/5">
              {ded.map(([k, v]) => <tr key={k}><td className="py-1.5">{k}</td><td className="py-1.5 text-right tabular-nums">{formatINR(v)}</td></tr>)}
            </tbody>
          </table>
        </section>
        <footer className="mt-6 flex items-center justify-between border-t border-black/10 pt-4">
          <p className="text-sm">Gross {formatINR(s.gross)}</p>
          <p className="text-lg font-semibold">Net pay {formatINR(s.net_pay)}</p>
        </footer>
        <p className="mt-4 text-[11px] text-charcoal/50">
          Demo payslip from synthetic data. {s.details?.statutory_note ?? ""} Salary figures are illustrative, not actual Studio 25 salaries.
        </p>
      </article>
    </main>
  );
}
