import { AppShell } from "@/components/ui/AppShell";
import { MilestoneNote } from "@/components/ui/ModulePage";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { fixedPayrollByBranch } from "@/lib/payroll";
import { formatINR } from "@/lib/format";

export const dynamic = "force-dynamic";

type Structure = { monthly_fixed: number; effective_from: string; designations: { code: string; name: string; service_categories: string[] } | null };

export default async function PayrollPage() {
  const ctx = await requireRole("owner", "accountant");
  const sb = await createClient();
  const [{ data }, byBranch] = await Promise.all([
    sb.from("salary_structures").select("monthly_fixed, effective_from, designations(code, name, service_categories)").order("monthly_fixed", { ascending: false }),
    fixedPayrollByBranch(sb),
  ]);
  const structures = (data ?? []) as unknown as Structure[];
  const total = byBranch.reduce((s, b) => s + b.monthly_fixed, 0);

  return (
    <AppShell ctx={ctx} title="Payroll" subtitle="OS 04 · People · compensation master live, payroll runs in Milestone 4">
      <section className="grid gap-6 lg:grid-cols-2">
        <div className="card p-5">
          <h2 className="mb-1 text-lg font-semibold">Compensation master</h2>
          <p className="mb-4 text-xs text-charcoal/50">Illustrative demo figures from the blueprint, not actual Studio 25 salaries or validated minimum-wage rates.</p>
          <table className="w-full text-sm">
            <thead className="text-left text-xs uppercase tracking-wide text-charcoal/50">
              <tr><th className="py-2">Designation</th><th className="py-2 text-right">Monthly fixed</th><th className="py-2 text-right">From</th></tr>
            </thead>
            <tbody className="divide-y divide-black/5">
              {structures.map((s) => (
                <tr key={s.designations?.code}>
                  <td className="py-2">{s.designations?.name}</td>
                  <td className="py-2 text-right tabular-nums">{formatINR(s.monthly_fixed)}</td>
                  <td className="py-2 text-right text-charcoal/50">{s.effective_from}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <div className="card p-5">
          <h2 className="mb-4 text-lg font-semibold">Monthly fixed payroll by branch</h2>
          <table className="w-full text-sm">
            <thead className="text-left text-xs uppercase tracking-wide text-charcoal/50">
              <tr><th className="py-2">Branch</th><th className="py-2 text-right">Employees</th><th className="py-2 text-right">Fixed salaries</th></tr>
            </thead>
            <tbody className="divide-y divide-black/5">
              {byBranch.map((b) => (
                <tr key={b.branch_id}>
                  <td className="py-2">{ctx.branches.find((x) => x.id === b.branch_id)?.name ?? b.branch_code}</td>
                  <td className="py-2 text-right tabular-nums">{b.employees}</td>
                  <td className="py-2 text-right tabular-nums">{formatINR(b.monthly_fixed)}</td>
                </tr>
              ))}
              <tr className="font-semibold">
                <td className="py-2">Total</td>
                <td className="py-2 text-right tabular-nums">{byBranch.reduce((s, b) => s + b.employees, 0)}</td>
                <td className="py-2 text-right tabular-nums">{formatINR(total)}</td>
              </tr>
            </tbody>
          </table>
          <p className="mt-3 text-xs text-charcoal/50">Only the owner and accountant can see this page. Employees will see only their own earnings.</p>
        </div>
      </section>
      <MilestoneNote href="/owner/payroll" />
    </AppShell>
  );
}
