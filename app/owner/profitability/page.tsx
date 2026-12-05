import { AppShell } from "@/components/ui/AppShell";
import { StatCard } from "@/components/ui/StatCard";
import { DataTable } from "@/components/inventory/DataTable";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatINR, formatLakh, istDate, istMonthStart } from "@/lib/format";

export const dynamic = "force-dynamic";

const GROUPS = [["service", "Service"], ["category", "Service category"], ["branch", "Branch"], ["employee", "Employee"],
  ["customer", "Customer"], ["month", "Month"]] as const;

type Row = { key: string; label: string; services: number; gross_revenue: number; net_revenue: number; material_cost: number;
  labour_cost: number; other_cost: number; contribution: number; contribution_pct: number | null; material_pct: number | null };
type Bridge = { service_net_revenue: number; material_cost: number; allocated_labour: number; direct_contribution: number;
  retail_margin: number; unallocated_staff_cost: number; incentives: number; wastage: number; stock_count_adjustments: number;
  operating_result_before_overheads: number; not_yet_recorded: string[] };

export default async function ProfitabilityPage({ searchParams }: { searchParams: Promise<{ from?: string; to?: string; group?: string; branch?: string }> }) {
  const ctx = await requireRole("owner");
  const q = await searchParams;
  const ymd = /^\d{4}-\d{2}-\d{2}$/;
  const from = ymd.test(q.from ?? "") ? q.from! : istMonthStart(-1);
  const to = ymd.test(q.to ?? "") ? q.to! : istDate();
  const group = GROUPS.some(([g]) => g === q.group) ? q.group! : "service";
  const branch = ctx.branches.find((b) => b.code === q.branch);
  const sb = await createClient();

  const [{ data: rowsData, error }, { data: bridgeData }] = await Promise.all([
    sb.rpc("service_profitability", { p_from: from, p_to: to, p_group: group, p_branch: branch?.id ?? null }),
    sb.rpc("profit_bridge", { p_from: from, p_to: to, p_branch: branch?.id ?? null }),
  ]);
  const rows = ((rowsData ?? []) as Row[]).slice(0, group === "customer" ? 100 : 500);
  const b = (bridgeData ?? null) as Bridge | null;
  const sum = (k: keyof Row) => rows.reduce((s, r) => s + Number(r[k] ?? 0), 0);
  const csv = `/api/inventory/export?${new URLSearchParams({ report: "profitability", from, to, group, ...(branch ? { branch: branch.id } : {}) })}`;

  return (
    <AppShell ctx={ctx} title="Service profitability" subtitle={`${branch?.name ?? "All branches"} · ${from} to ${to} · demo data`}>
      <form method="get" className="mb-5 flex flex-wrap items-end gap-2">
        <label className="text-xs text-charcoal/60">From<input type="date" name="from" defaultValue={from} className="field mt-1 py-1.5 text-sm" /></label>
        <label className="text-xs text-charcoal/60">To<input type="date" name="to" defaultValue={to} className="field mt-1 py-1.5 text-sm" /></label>
        <label className="text-xs text-charcoal/60">Group by
          <select name="group" defaultValue={group} className="field mt-1 py-1.5 text-sm">{GROUPS.map(([g, l]) => <option key={g} value={g}>{l}</option>)}</select>
        </label>
        <label className="text-xs text-charcoal/60">Branch
          <select name="branch" defaultValue={branch?.code ?? ""} className="field mt-1 py-1.5 text-sm">
            <option value="">All branches</option>{ctx.branches.map((x) => <option key={x.id} value={x.code}>{x.name}</option>)}
          </select>
        </label>
        <button className="btn-primary py-1.5 text-sm">Show</button>
        <a href={csv} className="ml-auto text-xs underline">Export CSV</a>
      </form>

      <section className="grid grid-cols-2 gap-3 lg:grid-cols-4">
        <StatCard label="Net service revenue (excl. GST)" value={formatLakh(sum("net_revenue"))} hint={`${sum("services").toLocaleString("en-IN")} approved services`} />
        <StatCard label="Actual material cost" value={formatLakh(sum("material_cost"))} hint={pct(sum("material_cost"), sum("net_revenue"))} />
        <StatCard label="Allocated direct labour" value={formatLakh(sum("labour_cost"))} hint="Fixed salaries of the stylists who did the work" />
        <StatCard label="Direct contribution" value={formatLakh(sum("contribution"))} tone="emerald" hint={pct(sum("contribution"), sum("net_revenue"))} />
      </section>

      <section className="card mt-6 p-5">
        <h2 className="mb-1 text-lg font-semibold">Contribution by {GROUPS.find(([g]) => g === group)?.[1].toLowerCase()}</h2>
        <p className="mb-3 text-xs text-charcoal/50">
          Contribution = net revenue excl. GST − actual material cost − allocated direct labour − other direct costs.
          Labour is each stylist&apos;s fixed monthly salary shared across their services in proportion to revenue; incentives are left
          out here so labour is never counted twice.
        </p>
        {error ? <p className="text-sm text-rose">{error.message}</p> : (
          <DataTable head={["", "Name", "Services", "Net revenue", "Material", "Labour", "Contribution", "Margin", "Material %"]}
            rows={rows.map((r) => [
              <span key="k" className="text-xs text-charcoal/45">{r.key}</span>, r.label, r.services.toLocaleString("en-IN"),
              formatINR(r.net_revenue), formatINR(r.material_cost), formatINR(r.labour_cost),
              <span key="c" className={Number(r.contribution) < 0 ? "text-rose" : ""}>{formatINR(r.contribution)}</span>,
              r.contribution_pct !== null ? `${r.contribution_pct}%` : "—", r.material_pct !== null ? `${r.material_pct}%` : "—",
            ])} empty="No approved services in this period." left={2} />
        )}
      </section>

      {b && (
        <section className="card mt-6 max-w-2xl p-5">
          <h2 className="mb-1 text-lg font-semibold">From direct contribution to business profit</h2>
          <p className="mb-3 text-xs text-charcoal/50">Direct contribution is not net profit. These are the costs it does not include.</p>
          <dl className="divide-y divide-black/5 text-sm">
            {[
              ["Service net revenue (excl. GST)", b.service_net_revenue],
              ["− Actual material cost", -b.material_cost],
              ["− Allocated direct labour", -b.allocated_labour],
              ["= Direct service contribution", b.direct_contribution, true],
              ["+ Retail product margin", b.retail_margin],
              ["− Staff cost not allocated to services (managers, reception, idle time)", -b.unallocated_staff_cost],
              ["− Incentives and bonuses (approved payroll)", -Number(b.incentives ?? 0)],
              ["− Wastage", -b.wastage],
              ["± Stock count adjustments", b.stock_count_adjustments],
              ["= Operating result before overheads", b.operating_result_before_overheads, true],
            ].map(([label, v, strong]) => (
              <div key={String(label)} className={`flex justify-between py-2 ${strong ? "font-semibold" : ""}`}>
                <dt>{label}</dt><dd className="tabular-nums">{formatINR(Number(v))}</dd>
              </div>
            ))}
          </dl>
          <p className="mt-3 text-xs text-charcoal/50">Not yet recorded in the OS, so not deducted: {b.not_yet_recorded.join(", ")}. Net business profit comes after these.</p>
        </section>
      )}
    </AppShell>
  );
}

function pct(part: number, whole: number) {
  return whole ? `${((part / whole) * 100).toFixed(1)}% of net revenue` : "";
}
