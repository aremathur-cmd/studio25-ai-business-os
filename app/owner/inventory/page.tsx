import Link from "next/link";
import { AppShell } from "@/components/ui/AppShell";
import { StatCard } from "@/components/ui/StatCard";
import { HBars, MonthBars } from "@/components/inventory/Bars";
import { DataTable, fmtQty } from "@/components/inventory/DataTable";
import { Recommendations, type Recommendation } from "@/components/inventory/Recommendations";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatINR, formatLakh, istDate } from "@/lib/format";

export const dynamic = "force-dynamic";

type Overview = {
  valuation: number; by_branch: { id: string; code: string; name: string; value: number; low: number }[];
  consumption_30d: number; service_revenue_30d_net: number; material_pct: number | null;
  monthly_consumption: { month: string; value: number }[]; low_stock: number; out_of_stock: number; excess_value: number;
  expiring_value: number; expired_value: number; wastage_30d: number; pending_requisitions: number; approved_requisitions: number;
  pending_transfers: number; open_pos: number; open_po_value: number; pending_audits: number; variance_pending: number;
  variance_30d_value: number; settings: { expiry_alert_days: number; variance_threshold_pct: number };
};
type Stock = { product_id: string; sku: string; name: string; unit: string; quantity: number; min_level: number; max_level: number;
  avg_cost: number; stock_value: number; low: boolean; cover_days: number | null };
type Expiring = { batch_id: string; branch_code: string; sku: string; product: string; unit: string; batch_no: string;
  expiry_date: string; days_left: number; qty_remaining: number; value: number; will_use_in_time: boolean };
type Usage = { key: string; label: string; services: number; standard_cost: number; actual_cost: number; variance_cost: number;
  variance_pct: number | null; flagged: number };
type Profit = { key: string; label: string; services: number; net_revenue: number; material_cost: number; labour_cost: number;
  contribution: number; contribution_pct: number | null; material_pct: number | null };

const PERIODS = [30, 90, 180];

export default async function InventoryCommandCentre({ searchParams }: { searchParams: Promise<{ branch?: string; days?: string }> }) {
  const ctx = await requireRole("owner");
  const q = await searchParams;
  const branch = ctx.branches.find((b) => b.code === q.branch);
  const days = PERIODS.includes(Number(q.days)) ? Number(q.days) : 30;
  const from = istDate(-days + 1);
  const to = istDate();
  const sb = await createClient();
  const branchId = branch?.id ?? null;

  const [ov, recs, exp, byEmp, bySvc, prof, ...stocks] = await Promise.all([
    sb.rpc("inventory_overview", { p_branch: branchId }),
    sb.rpc("procurement_recommendations", { p_branch: branchId }),
    sb.rpc("expiring_batches", { p_branch: branchId, p_days: null }),
    sb.rpc("consumption_report", { p_from: from, p_to: to, p_group: "employee", p_branch: branchId }),
    sb.rpc("consumption_report", { p_from: from, p_to: to, p_group: "service", p_branch: branchId }),
    sb.rpc("service_profitability", { p_from: from, p_to: to, p_group: "service", p_branch: branchId }),
    ...(branch ? [branch] : ctx.branches).map((b) => sb.rpc("stock_status", { p_branch: b.id }).then((r) => ({ b, rows: (r.data ?? []) as Stock[] }))),
  ]);
  const o = (ov.data ?? {}) as Overview;
  const recommendations = (recs.data ?? []) as Recommendation[];
  const expiring = (exp.data ?? []) as Expiring[];
  const employees = (byEmp.data ?? []) as Usage[];
  const services = (bySvc.data ?? []) as Usage[];
  const profit = ((prof.data ?? []) as Profit[]).filter((p) => p.services >= 5);
  const low = (stocks as { b: { code: string; name: string }; rows: Stock[] }[])
    .flatMap(({ b, rows }) => rows.filter((s) => s.low).map((s) => ({ ...s, branch: b.code })))
    .sort((a, b) => (b.min_level - b.quantity) * b.avg_cost - (a.min_level - a.quantity) * a.avg_cost);
  const pendingApprovals = (o.pending_requisitions ?? 0) + (o.pending_transfers ?? 0) + (o.pending_audits ?? 0);
  const qs = (extra: Record<string, string>) =>
    new URLSearchParams({ ...(branch ? { branch: branch.code } : {}), days: String(days), ...extra }).toString();
  const csv = (report: string, extra: Record<string, string> = {}) =>
    `/api/inventory/export?${new URLSearchParams({ report, from, to, ...(branchId ? { branch: branchId } : {}), ...extra })}`;

  return (
    <AppShell ctx={ctx} title="Inventory command centre"
      subtitle={`OS 03 · Supply Chain · ${branch ? branch.name : "All four branches"} · last ${days} days · demo data`}>
      <form className="mb-5 flex flex-wrap items-end gap-2" method="get">
        <label className="text-xs text-charcoal/60">Branch
          <select name="branch" defaultValue={branch?.code ?? ""} className="field mt-1 py-1.5 text-sm">
            <option value="">All branches</option>
            {ctx.branches.map((b) => <option key={b.id} value={b.code}>{b.name}</option>)}
          </select>
        </label>
        <label className="text-xs text-charcoal/60">Period
          <select name="days" defaultValue={String(days)} className="field mt-1 py-1.5 text-sm">
            {PERIODS.map((d) => <option key={d} value={d}>Last {d} days</option>)}
          </select>
        </label>
        <button className="btn-primary py-1.5 text-sm">Apply</button>
        <span className="ml-auto flex flex-wrap gap-3 text-xs">
          <Link href="/owner/procurement" className="underline">Procurement & approvals</Link>
          <Link href="/owner/profitability" className="underline">Service profitability</Link>
          <Link href="/owner/inventory/bom" className="underline">Bills of materials</Link>
        </span>
      </form>

      <section className="grid grid-cols-2 gap-3 lg:grid-cols-4">
        <StatCard label="Total stock valuation" value={formatLakh(o.valuation)} hint="Weighted-average cost" />
        <StatCard label="Consumption, last 30 days" value={formatLakh(o.consumption_30d)}
          hint={o.material_pct !== null ? `${o.material_pct}% of net service revenue` : undefined} />
        <StatCard label="Low-stock products" value={String(o.low_stock ?? 0)} tone="gold" hint={`${o.out_of_stock ?? 0} out of stock`} />
        <StatCard label="Expiring stock value" value={formatINR(o.expiring_value)} tone="gold"
          hint={`Within ${o.settings?.expiry_alert_days ?? 60} days · ${formatINR(o.expired_value)} already expired`} />
        <StatCard label="Pending purchase orders" value={String(o.open_pos ?? 0)} hint={`${formatINR(o.open_po_value)} still to arrive`} />
        <StatCard label="Wastage, last 30 days" value={formatINR(o.wastage_30d)} />
        <StatCard label="Awaiting your approval" value={String(pendingApprovals)} tone={pendingApprovals ? "gold" : "default"}
          hint={`${o.pending_requisitions ?? 0} requisitions · ${o.pending_transfers ?? 0} transfers · ${o.pending_audits ?? 0} counts`} />
        <StatCard label="Excess inventory" value={formatINR(o.excess_value)} hint="Above maximum level" />
      </section>

      <section className="mt-6 grid gap-6 lg:grid-cols-2">
        <div className="card p-5">
          <h2 className="mb-4 text-lg font-semibold">Stock value by branch</h2>
          <HBars items={(o.by_branch ?? []).map((b) => ({
            label: b.name, value: Number(b.value), hint: `${b.low} low`, href: `/owner/inventory?${qs({ branch: b.code })}`,
          }))} />
        </div>
        <div className="card p-5">
          <h2 className="mb-1 text-lg font-semibold">Monthly consumption</h2>
          <p className="mb-4 text-xs text-charcoal/50">Material used in services, at cost. Current month to date.</p>
          <MonthBars items={(o.monthly_consumption ?? []).slice(-6).map((m) => ({ month: m.month, value: Number(m.value) }))} />
        </div>
      </section>

      <section className="card mt-6 p-5">
        <div className="mb-1 flex flex-wrap items-center justify-between gap-2">
          <h2 className="text-lg font-semibold">Procurement recommendations</h2>
          <a href={csv("recommendations")} className="text-xs underline">Export CSV</a>
        </div>
        <p className="mb-3 text-xs text-charcoal/50">
          Rule-based: transfers between branches are suggested before new purchases. Nothing is executed until you approve it.
        </p>
        <Recommendations items={recommendations} limit={10} canAct />
        {recommendations.length > 10 && (
          <p className="mt-3 text-xs text-charcoal/50">{recommendations.length - 10} more in <Link href="/owner/procurement" className="underline">Procurement</Link>.</p>
        )}
      </section>

      <section className="mt-6 grid gap-6 lg:grid-cols-2">
        <div className="card p-5">
          <div className="mb-3 flex items-center justify-between">
            <h2 className="text-lg font-semibold">Low stock</h2>
            {branchId && <a href={csv("stock")} className="text-xs underline">Export CSV</a>}
          </div>
          <DataTable head={["Branch", "Product", "On hand", "Minimum", "Cover"]} rows={low.slice(0, 12).map((s) => [
            s.branch, s.name, `${fmtQty(s.quantity)} ${s.unit}`, `${fmtQty(s.min_level)} ${s.unit}`, s.cover_days !== null ? `${s.cover_days} days` : "—",
          ])} empty="Nothing below minimum." />
        </div>
        <div className="card p-5">
          <div className="mb-3 flex items-center justify-between">
            <h2 className="text-lg font-semibold">Stock approaching expiry</h2>
            <a href={csv("expiry")} className="text-xs underline">Export CSV</a>
          </div>
          <DataTable head={["Branch", "Product · batch", "Expires", "Qty", "Value"]} rows={expiring.slice(0, 12).map((e) => [
            e.branch_code, `${e.product} · ${e.batch_no}`,
            e.days_left < 0 ? <span className="text-rose">Expired {-e.days_left}d ago</span> : `${e.days_left} days${e.will_use_in_time ? "" : " ⚠"}`,
            `${fmtQty(e.qty_remaining)} ${e.unit}`, formatINR(e.value),
          ])} empty="No batches expiring soon." />
          <p className="mt-2 text-xs text-charcoal/45">⚠ will not be used up in time at the current rate.</p>
        </div>
      </section>

      <section className="mt-6 grid gap-6 lg:grid-cols-2">
        <div className="card p-5">
          <div className="mb-3 flex items-center justify-between">
            <h2 className="text-lg font-semibold">Top-consuming services</h2>
            <a href={csv("consumption", { group: "service" })} className="text-xs underline">Export CSV</a>
          </div>
          <DataTable head={["Service", "Services", "Material", "vs standard"]} rows={services.slice(0, 8).map((s) => [
            s.label, String(s.services), formatINR(s.actual_cost), variance(s.variance_pct),
          ])} empty="No consumption in this period." />
        </div>
        <div className="card p-5">
          <div className="mb-3 flex items-center justify-between">
            <h2 className="text-lg font-semibold">Consumption variance by employee</h2>
            <a href={csv("consumption", { group: "employee" })} className="text-xs underline">Export CSV</a>
          </div>
          <DataTable head={["Employee", "Services", "Material", "vs standard", "Flagged"]}
            rows={[...employees].sort((a, b) => Number(b.variance_cost) - Number(a.variance_cost)).slice(0, 8).map((e) => [
              e.label, String(e.services), formatINR(e.actual_cost), variance(e.variance_pct), String(e.flagged),
            ])} empty="No consumption in this period." />
          <p className="mt-2 text-xs text-charcoal/45">
            {o.variance_pending ?? 0} services await a manager&apos;s review (threshold ±{o.settings?.variance_threshold_pct ?? 15}%).
          </p>
        </div>
      </section>

      <section className="mt-6 grid gap-6 lg:grid-cols-2">
        <div className="card p-5">
          <div className="mb-3 flex items-center justify-between">
            <h2 className="text-lg font-semibold">Most profitable services</h2>
            <a href={csv("profitability", { group: "service" })} className="text-xs underline">Export CSV</a>
          </div>
          <DataTable head={["Service", "Net revenue", "Contribution", "Margin"]} rows={profit.slice(0, 6).map((p) => [
            p.label, formatLakh(p.net_revenue), formatLakh(p.contribution), `${p.contribution_pct ?? "—"}%`,
          ])} empty="No approved services in this period." />
        </div>
        <div className="card p-5">
          <h2 className="mb-3 text-lg font-semibold">Least profitable services</h2>
          <DataTable head={["Service", "Net revenue", "Material", "Margin"]}
            rows={[...profit].sort((a, b) => Number(a.contribution_pct ?? 0) - Number(b.contribution_pct ?? 0)).slice(0, 6).map((p) => [
              p.label, formatLakh(p.net_revenue), `${p.material_pct ?? "—"}%`, `${p.contribution_pct ?? "—"}%`,
            ])} empty="No approved services in this period." />
          <p className="mt-2 text-xs text-charcoal/45">Direct contribution only: net revenue excl. GST − materials − allocated direct labour. Not net business profit.</p>
        </div>
      </section>
      <p className="mt-6 text-xs text-charcoal/45">All figures are simulated demo data.</p>
    </AppShell>
  );
}

function variance(pct: number | null) {
  if (pct === null) return "—";
  const v = Number(pct);
  return <span className={v > 10 ? "text-rose" : v < -10 ? "text-gold" : ""}>{v > 0 ? "+" : ""}{v}%</span>;
}
