import Link from "next/link";
import { AppShell } from "@/components/ui/AppShell";
import { BranchTable, type BranchSummaryRow } from "@/components/dashboards/BranchSummary";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { fixedPayrollByBranch } from "@/lib/payroll";
import { formatINR, formatMonthYear, formatPct, istMonthStart } from "@/lib/format";

export const dynamic = "force-dynamic";

export default async function BranchesPage() {
  const ctx = await requireRole("owner");
  const sb = await createClient();
  const from = istMonthStart(-1);
  const to = istMonthStart(0);

  const [{ data }, payroll] = await Promise.all([
    sb.rpc("branch_summary", { p_from: `${from}T00:00:00+05:30`, p_to: `${to}T00:00:00+05:30` }),
    fixedPayrollByBranch(sb),
  ]);
  const rows = (data ?? []) as BranchSummaryRow[];
  const pay = new Map(payroll.map((p) => [p.branch_id, p]));

  return (
    <AppShell ctx={ctx} title="Branches" subtitle={`OS 09 · Business Intelligence · ${formatMonthYear(from)}`}>
      <section className="card p-5">
        <BranchTable rows={rows} />
      </section>

      <section className="mt-6 grid gap-4 md:grid-cols-2">
        {rows.map((r) => {
          const p = pay.get(r.branch_id);
          return (
            <div key={r.branch_id} className="card p-5">
              <div className="mb-3 flex items-baseline justify-between">
                <h2 className="text-lg font-semibold">{r.branch_name}</h2>
                <span className="text-xs text-charcoal/50">{r.branch_code}</span>
              </div>
              <dl className="grid grid-cols-2 gap-2 text-sm">
                <dt className="text-charcoal/60">Net revenue</dt><dd className="text-right tabular-nums">{formatINR(r.approved_revenue)}</dd>
                <dt className="text-charcoal/60">Employees</dt><dd className="text-right tabular-nums">{p?.employees ?? "—"}</dd>
                <dt className="text-charcoal/60">Fixed payroll</dt><dd className="text-right tabular-nums">{formatINR(p?.monthly_fixed)}</dd>
                <dt className="text-charcoal/60">Payroll ratio</dt><dd className="text-right tabular-nums">{formatPct(p?.monthly_fixed ?? 0, Number(r.approved_revenue))}</dd>
                <dt className="text-charcoal/60">Revenue per employee</dt>
                <dd className="text-right tabular-nums">{p?.employees ? formatINR(Number(r.approved_revenue) / p.employees) : "—"}</dd>
              </dl>
              <div className="mt-4 flex flex-wrap gap-2 text-xs">
                {[["dashboard", "Dashboard"], ["salon-floor", "Salon floor"], ["approvals", "Approvals"], ["billing", "Billing"], ["day-end", "Day-end"]].map(([path, lbl]) => (
                  <Link key={path} href={`/manager/${path}?branch=${r.branch_code}`} className="rounded-full border border-black/10 px-3 py-1 hover:border-gold">{lbl}</Link>
                ))}
              </div>
            </div>
          );
        })}
      </section>
      {ctx.branches.some((b) => b.code === "S25-004") && (
        <p className="mt-6 text-xs text-charcoal/45">Sector 137 is an assumed demonstration location. Branch details to be validated against studio25salons.com.</p>
      )}
    </AppShell>
  );
}
