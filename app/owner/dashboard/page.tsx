import Link from "next/link";
import { AppShell } from "@/components/ui/AppShell";
import { StatCard } from "@/components/ui/StatCard";
import { BranchBars, type BranchSummaryRow } from "@/components/dashboards/BranchSummary";
import { MonthlyTrend, type MonthlyRow } from "@/components/charts/MonthlyTrend";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { fixedPayrollByBranch } from "@/lib/payroll";
import { formatINR, formatLakh, formatMonthYear, formatPct, istDate, istMonthStart } from "@/lib/format";

export const dynamic = "force-dynamic";

type Period = "last" | "mtd";

export default async function OwnerDashboard({ searchParams }: { searchParams: Promise<{ period?: string }> }) {
  const ctx = await requireRole("owner");
  const { period: p } = await searchParams;
  const period: Period = p === "mtd" ? "mtd" : "last";
  const sb = await createClient();

  // Period: last full month (default) or this month to date, in India time
  const from = period === "last" ? istMonthStart(-1) : istMonthStart(0);
  const toExclusive = period === "last" ? istMonthStart(0) : null;
  const today = istDate();
  const lastDay = toExclusive ? new Date(new Date(`${toExclusive}T00:00:00Z`).getTime() - 86_400_000).toISOString().slice(0, 10) : today;
  const daysInMonth = new Date(Date.UTC(Number(from.slice(0, 4)), Number(from.slice(5, 7)), 0)).getUTCDate();
  const daysCovered = period === "last" ? daysInMonth : Number(today.slice(8, 10));

  const [summary, trend, payroll, collections, invoices, waiting, bridgeRes] = await Promise.all([
    sb.rpc("branch_summary", { p_from: `${from}T00:00:00+05:30`, p_to: toExclusive ? `${toExclusive}T00:00:00+05:30` : new Date().toISOString() }),
    sb.rpc("monthly_revenue", { p_months: 6 }),
    fixedPayrollByBranch(sb),
    sb.rpc("collections_summary", { p_from: from, p_to: lastDay }),
    sb.from("invoices").select("id", { count: "exact", head: true }).gte("business_date", from).lte("business_date", lastDay).neq("status", "void"),
    sb.from("daily_closings").select("id", { count: "exact", head: true }).eq("status", "submitted"),
    sb.rpc("profit_bridge", { p_from: from, p_to: lastDay, p_branch: null }),
  ]);
  const bridge = (bridgeRes.data ?? null) as { material_cost: number; direct_contribution: number; stock_count_adjustments: number;
    service_net_revenue: number } | null;
  const materials = Number(bridge?.material_cost ?? 0);

  const rows = (summary.data ?? []) as BranchSummaryRow[];
  const revenue = rows.reduce((s, r) => s + Number(r.approved_revenue), 0);
  const services = rows.reduce((s, r) => s + Number(r.approved_count), 0);
  const employees = payroll.reduce((s, r) => s + r.employees, 0);
  const payrollMonthly = payroll.reduce((s, r) => s + r.monthly_fixed, 0);
  const payrollPeriod = Math.round((payrollMonthly * daysCovered) / daysInMonth);
  const contributionAfterPayroll = revenue - payrollPeriod - materials;

  const col = (collections.data ?? []) as { method: string; status: string; amount: number }[];
  const online = col.filter((c) => c.method !== "cash").reduce((s, c) => s + Number(c.amount), 0);
  const onlineVerified = col.filter((c) => c.method !== "cash" && c.status === "verified").reduce((s, c) => s + Number(c.amount), 0);
  const invoiceCount = invoices.count ?? 0;

  const pct = (x: number) => (revenue ? Math.max(0, Math.min(100, (x / revenue) * 100)) : 0);
  const payrollPct = pct(payrollPeriod);
  const materialsPct = pct(materials);
  const contributionPct = Math.max(0, 100 - payrollPct - materialsPct);

  const label = period === "last" ? formatMonthYear(from) : `${formatMonthYear(from)} to date`;

  const KPIS: { kpi: string; calc: string; value: string | null; milestone?: number }[] = [
    { kpi: "Net revenue", calc: "Approved service sales, after discounts, excluding GST", value: formatLakh(revenue) },
    { kpi: "Average bill value", calc: "Net sales ÷ completed invoices", value: invoiceCount ? formatINR(revenue / invoiceCount) : "—" },
    { kpi: "Revenue per employee", calc: "Net revenue ÷ employees", value: employees ? formatINR(revenue / employees) : "—" },
    { kpi: "Revenue per working hour", calc: "Revenue ÷ productive hours", value: null, milestone: 4 },
    { kpi: "Chair utilisation", calc: "Occupied chair hours ÷ available hours", value: null, milestone: 5 },
    { kpi: "Material cost ratio", calc: "Consumed material cost ÷ service revenue", value: formatPct(materials, revenue) },
    { kpi: "Payroll ratio", calc: "Gross payroll ÷ net revenue (fixed salaries only for now)", value: formatPct(payrollPeriod, revenue) },
    { kpi: "Customer retention", calc: "Returning customers ÷ eligible customer cohort", value: null, milestone: 5 },
    { kpi: "Lead conversion", calc: "Paying customers ÷ attributable leads", value: null, milestone: 6 },
    { kpi: "ROAS", calc: "Attributed revenue ÷ advertising spend", value: null, milestone: 6 },
    { kpi: "Inventory variance", calc: "Physical stock less recorded stock (approved counts)", value: formatINR(bridge?.stock_count_adjustments ?? 0) },
    { kpi: "Payment verification rate", calc: "Verified online payments ÷ online payments", value: formatPct(onlineVerified, online) },
    { kpi: "Service contribution", calc: "Net revenue excl. GST less actual materials and allocated direct labour", value: bridge ? formatLakh(bridge.direct_contribution) : "—" },
  ];

  return (
    <AppShell ctx={ctx} title="Owner's Business Command Centre" subtitle={`All branches · ${label} · demo data`}>
      <nav className="mb-5 flex gap-2 text-xs">
        {(["last", "mtd"] as Period[]).map((k) => (
          <Link key={k} href={`/owner/dashboard?period=${k}`}
            className={`rounded-full px-3 py-1 ${period === k ? "bg-charcoal text-ivory" : "border border-black/10 bg-white"}`}>
            {k === "last" ? "Last month" : "This month to date"}
          </Link>
        ))}
        {(waiting.count ?? 0) > 0 && (
          <Link href="/owner/finance" className="ml-auto rounded-full bg-gold px-3 py-1 text-charcoal">
            {waiting.count} day-end{waiting.count === 1 ? "" : "s"} to approve →
          </Link>
        )}
      </nav>

      <section className="grid grid-cols-2 gap-3 lg:grid-cols-4">
        <StatCard label="Net revenue" value={formatLakh(revenue)} hint={`${services.toLocaleString("en-IN")} services`} tone="gold" />
        <StatCard label="Gross payroll" value={formatLakh(payrollPeriod)}
          hint={`Fixed salaries${period === "mtd" ? ", pro-rated" : ""}; incentives from M4`} />
        <StatCard label="Material costs" value={formatLakh(materials)} hint={`${formatPct(materials, revenue)} of revenue · actual consumption`} />
        <StatCard label="Contribution after payroll & materials" value={formatLakh(contributionAfterPayroll)} hint="Before other operating expenses" tone="emerald" />
      </section>

      <section className="mt-6 grid gap-6 lg:grid-cols-5">
        <div className="card p-5 lg:col-span-3">
          <h2 className="mb-1 text-lg font-semibold">Revenue utilisation</h2>
          <p className="mb-4 text-xs text-charcoal/50">Share of net revenue. Other operating expenses join in Milestone 5.</p>
          <div className="flex h-5 overflow-hidden rounded-full bg-black/5">
            <div className="bg-charcoal" style={{ width: `${payrollPct}%` }} title="Payroll" />
            <div className="bg-gold" style={{ width: `${materialsPct}%` }} title="Materials" />
            <div className="bg-emerald" style={{ width: `${contributionPct}%` }} title="Contribution after payroll" />
          </div>
          <dl className="mt-4 grid grid-cols-2 gap-3 text-sm sm:grid-cols-4">
            <div><dt className="flex items-center gap-1.5 text-charcoal/60"><span className="h-2.5 w-2.5 rounded-sm bg-charcoal" />Payroll</dt><dd className="font-semibold tabular-nums">{payrollPct.toFixed(1)}%</dd></div>
            <div><dt className="flex items-center gap-1.5 text-charcoal/60"><span className="h-2.5 w-2.5 rounded-sm bg-gold" /><Link href="/owner/inventory" className="hover:underline">Materials</Link></dt><dd className="font-semibold tabular-nums">{materialsPct.toFixed(1)}%</dd></div>
            <div><dt className="text-charcoal/60">Other operating expenses</dt><dd className="text-charcoal/40">Milestone 5</dd></div>
            <div><dt className="flex items-center gap-1.5 text-charcoal/60"><span className="h-2.5 w-2.5 rounded-sm bg-emerald" />Contribution after payroll &amp; materials</dt><dd className="font-semibold tabular-nums">{contributionPct.toFixed(1)}%</dd></div>
          </dl>
        </div>
        <div className="card p-5 lg:col-span-2">
          <div className="mb-4 flex items-baseline justify-between">
            <h2 className="text-lg font-semibold">Branch revenue comparison</h2>
            <Link href="/owner/branches" className="text-xs text-charcoal/50 hover:underline">Details →</Link>
          </div>
          <BranchBars rows={rows} />
        </div>
      </section>

      <section className="card mt-6 p-5">
        <h2 className="mb-4 text-lg font-semibold">Six-month trend</h2>
        <MonthlyTrend rows={(trend.data ?? []) as MonthlyRow[]} branches={ctx.branches} />
      </section>

      <section className="card mt-6 p-5">
        <h2 className="mb-1 text-lg font-semibold">Key performance indicators</h2>
        <p className="mb-4 text-xs text-charcoal/50">{label}. Each KPI goes live with the module that provides its data.</p>
        <div className="overflow-x-auto">
          <table className="w-full text-sm">
            <thead className="text-left text-xs uppercase tracking-wide text-charcoal/50">
              <tr><th className="py-2 pr-3">KPI</th><th className="py-2 pr-3">Calculation</th><th className="py-2 text-right">Value</th></tr>
            </thead>
            <tbody className="divide-y divide-black/5">
              {KPIS.map((k) => (
                <tr key={k.kpi}>
                  <td className="py-2 pr-3 font-medium">{k.kpi}</td>
                  <td className="py-2 pr-3 text-charcoal/60">{k.calc}</td>
                  <td className="py-2 text-right tabular-nums">
                    {k.value ?? <span className="rounded bg-black/5 px-1.5 text-xs text-charcoal/50">M{k.milestone}</span>}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </section>
      <p className="mt-6 text-xs text-charcoal/45">
        Synthetic figures. Payroll uses the demo compensation master (blueprint section 9), not actual salaries.
      </p>
    </AppShell>
  );
}
