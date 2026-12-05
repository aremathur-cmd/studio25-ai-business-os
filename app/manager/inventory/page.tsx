import { AppShell } from "@/components/ui/AppShell";
import { BranchSwitcher } from "@/components/ui/BranchSwitcher";
import { StatCard } from "@/components/ui/StatCard";
import { MilestoneNote } from "@/components/ui/ModulePage";
import { requireRole } from "@/lib/auth/context";
import { pickBranch } from "@/lib/branch";
import { createClient } from "@/lib/supabase/server";
import { formatINR, formatLakh } from "@/lib/format";

export const dynamic = "force-dynamic";

type Stock = { product_id: string; sku: string; name: string; category: string; unit: string; pack_size: number;
  quantity: number; reorder_level: number; unit_cost: number; stock_value: number; low: boolean };
type Bom = { service_code: string; service_name: string; price: number; material_cost: number; lines: number };

const qty = (n: number, unit: string) => `${Number(n).toLocaleString("en-IN")} ${unit}`;

export default async function InventoryPage({ searchParams }: { searchParams: Promise<{ branch?: string; show?: string }> }) {
  const ctx = await requireRole("manager", "owner");
  const { branch: code, show } = await searchParams;
  const branch = pickBranch(ctx, code);
  if (!branch) return <AppShell ctx={ctx} title="Inventory"><div className="card p-6 text-sm">No branch is assigned to your login.</div></AppShell>;

  const sb = await createClient();
  const [{ data: stockData }, { data: bomData }] = await Promise.all([
    sb.rpc("stock_status", { p_branch: branch.id }),
    sb.rpc("bom_costs"),
  ]);
  const stock = (stockData ?? []) as Stock[];
  const bom = (bomData ?? []) as Bom[];
  const low = stock.filter((s) => s.low);
  const shown = show === "all" ? stock : low;
  const value = stock.reduce((s, x) => s + Number(x.stock_value), 0);

  return (
    <AppShell ctx={ctx} title="Inventory" subtitle={`OS 03 · Supply Chain · ${branch.name} · read-only demo stock`}>
      <BranchSwitcher branches={ctx.branches} current={branch} basePath="/manager/inventory" />
      <section className="grid grid-cols-2 gap-3 lg:grid-cols-3">
        <StatCard label="Products stocked" value={String(stock.length)} />
        <StatCard label="Below reorder level" value={String(low.length)} tone="gold" hint="Shown first" />
        <StatCard label="Stock value" value={formatLakh(value)} hint="At weighted-average cost" />
      </section>

      <section className="card mt-6 p-5">
        <div className="mb-3 flex items-center justify-between">
          <h2 className="text-lg font-semibold">{show === "all" ? "All stock" : "Below reorder level"}</h2>
          <a href={`/manager/inventory?branch=${branch.code}${show === "all" ? "" : "&show=all"}`} className="text-xs text-charcoal/60 underline">
            {show === "all" ? "Show low stock only" : `Show all ${stock.length} products`}
          </a>
        </div>
        <div className="overflow-x-auto">
          <table className="w-full text-sm">
            <thead className="text-left text-xs uppercase tracking-wide text-charcoal/50">
              <tr><th className="py-2 pr-3">Product</th><th className="py-2 pr-3">Category</th><th className="py-2 pr-3 text-right">On hand</th><th className="py-2 pr-3 text-right">Reorder at</th><th className="py-2 text-right">Value</th></tr>
            </thead>
            <tbody className="divide-y divide-black/5">
              {shown.map((s) => (
                <tr key={s.product_id}>
                  <td className="py-2 pr-3">{s.name} <span className="text-xs text-charcoal/40">{s.sku}</span></td>
                  <td className="py-2 pr-3 text-charcoal/60">{s.category}</td>
                  <td className={`py-2 pr-3 text-right tabular-nums ${s.low ? "font-semibold text-rose" : ""}`}>{qty(s.quantity, s.unit)}</td>
                  <td className="py-2 pr-3 text-right tabular-nums text-charcoal/60">{qty(s.reorder_level, s.unit)}</td>
                  <td className="py-2 text-right tabular-nums">{formatINR(s.stock_value)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </section>

      <section className="card mt-6 p-5">
        <h2 className="mb-1 text-lg font-semibold">Service bill of materials</h2>
        <p className="mb-4 text-xs text-charcoal/50">Standard product use per service and its material cost. Labour and overheads are not included.</p>
        <div className="overflow-x-auto">
          <table className="w-full text-sm">
            <thead className="text-left text-xs uppercase tracking-wide text-charcoal/50">
              <tr><th className="py-2 pr-3">Service</th><th className="py-2 pr-3 text-right">Price</th><th className="py-2 pr-3 text-right">Material cost</th><th className="py-2 text-right">Material %</th></tr>
            </thead>
            <tbody className="divide-y divide-black/5">
              {bom.map((b) => (
                <tr key={b.service_code}>
                  <td className="py-2 pr-3">{b.service_name} <span className="text-xs text-charcoal/40">{b.lines} items</span></td>
                  <td className="py-2 pr-3 text-right tabular-nums">{formatINR(b.price)}</td>
                  <td className="py-2 pr-3 text-right tabular-nums">{formatINR(b.material_cost)}</td>
                  <td className="py-2 text-right tabular-nums">{((Number(b.material_cost) / Number(b.price)) * 100).toFixed(1)}%</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </section>
      <MilestoneNote href="/manager/inventory" />
    </AppShell>
  );
}
