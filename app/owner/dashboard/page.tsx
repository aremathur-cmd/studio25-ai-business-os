import Link from "next/link";
import { AppShell } from "@/components/ui/AppShell";
import { StatCard } from "@/components/ui/StatCard";
import { BranchBars, BranchTable, type BranchSummaryRow } from "@/components/dashboards/BranchSummary";
import { MonthlyTrend, type MonthlyRow } from "@/components/dashboards/MonthlyTrend";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatINR, formatLakh, istDate, istStartOfMonth } from "@/lib/format";

export const dynamic = "force-dynamic";

export default async function OwnerDashboard() {
  const ctx = await requireRole("owner");
  const supabase = await createClient();
  const now = new Date().toISOString();

  const [{ data: summaryData }, { data: trendData }, { data: collectData }, { count: waitingDayEnds }] = await Promise.all([
    supabase.rpc("branch_summary", { p_from: istStartOfMonth(), p_to: now }),
    supabase.rpc("monthly_revenue", { p_months: 6 }),
    supabase.rpc("collections_summary", { p_from: istStartOfMonth().slice(0, 10), p_to: istDate() }),
    supabase.from("daily_closings").select("id", { count: "exact", head: true }).eq("status", "submitted"),
  ]);
  const collections = (collectData ?? []) as { method: string; status: string; amount: number }[];
  const collected = (m: string) =>
    collections.filter((c) => c.method === m && c.status !== "exception").reduce((s, c) => s + Number(c.amount), 0);
  const unverified = collections.filter((c) => c.status === "pending").reduce((s, c) => s + Number(c.amount), 0);

  const rows = (summaryData ?? []) as BranchSummaryRow[];
  const trend = (trendData ?? []) as MonthlyRow[];

  const revenue = rows.reduce((s, r) => s + Number(r.approved_revenue), 0);
  const services = rows.reduce((s, r) => s + Number(r.approved_count), 0);
  const pendingCount = rows.reduce((s, r) => s + Number(r.pending_count), 0);
  const pendingValue = rows.reduce((s, r) => s + Number(r.pending_value), 0);

  return (
    <AppShell ctx={ctx} title="Owner's Business Command Centre" subtitle="All branches · month to date">
      <section className="grid grid-cols-2 gap-3 lg:grid-cols-4">
        <StatCard label="Approved revenue" value={formatLakh(revenue)} hint="Service revenue, month to date" tone="gold" />
        <StatCard label="Services delivered" value={services.toLocaleString("en-IN")} />
        <StatCard label="Average ticket" value={formatINR(services ? revenue / services : 0)} />
        <StatCard label="Awaiting approval" value={String(pendingCount)} hint={formatINR(pendingValue)} tone="emerald" />
      </section>

      <section className="mt-3 grid grid-cols-2 gap-3 lg:grid-cols-4">
        <StatCard label="Cash collected" value={formatLakh(collected("cash"))} hint="Month to date" />
        <StatCard label="UPI + card collected" value={formatLakh(collected("upi") + collected("card"))} hint={`${formatINR(unverified)} not yet verified`} />
        <Link href="/owner/day-end" className="block">
          <StatCard label="Day-ends to approve" value={String(waitingDayEnds ?? 0)} hint="Open approvals →" tone={waitingDayEnds ? "gold" : "default"} />
        </Link>
        <StatCard label="Collection rate" value={`${revenue ? Math.round(((collected("cash") + collected("upi") + collected("card")) / revenue) * 100) : 0}%`} hint="Collected ÷ approved revenue" />
      </section>

      <section className="mt-6 grid gap-6 lg:grid-cols-5">
        <div className="card p-5 lg:col-span-2">
          <h2 className="mb-4 text-lg font-semibold">Branch revenue</h2>
          <BranchBars rows={rows} />
        </div>
        <div className="card p-5 lg:col-span-3">
          <h2 className="mb-4 text-lg font-semibold">Six-month trend</h2>
          <MonthlyTrend rows={trend} branches={ctx.branches} />
        </div>
      </section>

      <section className="card mt-6 p-5">
        <div className="mb-3 flex items-center justify-between">
          <h2 className="text-lg font-semibold">Branch detail</h2>
          <span className="text-xs text-charcoal/50">Open a branch to review its approval queue</span>
        </div>
        <BranchTable rows={rows} />
        <div className="mt-4 flex flex-wrap gap-2">
          {ctx.branches.map((b) => (
            <Link key={b.id} href={`/manager/dashboard?branch=${b.code}`} className="rounded-full border border-black/10 bg-white px-3 py-1 text-xs hover:border-gold">
              {b.name} →
            </Link>
          ))}
        </div>
      </section>

      <p className="mt-6 text-xs text-charcoal/45">
        Payroll, material cost and operating contribution appear here once the inventory and payroll modules are live.
      </p>
    </AppShell>
  );
}
