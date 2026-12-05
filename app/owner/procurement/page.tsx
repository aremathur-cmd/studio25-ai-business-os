import { AppShell } from "@/components/ui/AppShell";
import { StatCard } from "@/components/ui/StatCard";
import { MilestoneNote } from "@/components/ui/ModulePage";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatINR } from "@/lib/format";

export const dynamic = "force-dynamic";

type Suggestion = { branch_code: string; sku: string; name: string; unit: string; quantity: number; reorder_level: number;
  suggested_qty: number; transfer_from: string | null; est_cost: number; supplier: string | null };
type Supplier = { code: string; name: string; city: string; categories: string[]; payment_terms_days: number; rating: number };

export default async function ProcurementPage() {
  const ctx = await requireRole("owner");
  const sb = await createClient();
  const [{ data: sugData }, { data: supData }] = await Promise.all([
    sb.rpc("reorder_suggestions"),
    sb.from("suppliers").select("code, name, city, categories, payment_terms_days, rating").order("code"),
  ]);
  const sug = (sugData ?? []) as Suggestion[];
  const suppliers = (supData ?? []) as Supplier[];
  const transfers = sug.filter((s) => s.transfer_from);
  const purchases = sug.filter((s) => !s.transfer_from);
  const name = (code: string) => ctx.branches.find((b) => b.code === code)?.name ?? code;

  return (
    <AppShell ctx={ctx} title="Procurement" subtitle="OS 03 · Supply Chain · suggestions only, nothing is ordered">
      <section className="grid grid-cols-2 gap-3 lg:grid-cols-4">
        <StatCard label="Items below reorder" value={String(sug.length)} tone="gold" />
        <StatCard label="Can be transferred" value={String(transfers.length)} hint="Another branch holds 3× reorder level" />
        <StatCard label="To purchase" value={String(purchases.length)} />
        <StatCard label="Estimated purchase value" value={formatINR(purchases.reduce((s, p) => s + Number(p.est_cost), 0))} />
      </section>

      <section className="card mt-6 p-5">
        <h2 className="mb-1 text-lg font-semibold">Reorder suggestions</h2>
        <p className="mb-4 text-xs text-charcoal/50">Blueprint flow: check other branches first; transfer if possible, otherwise raise a purchase requisition for owner approval.</p>
        <div className="overflow-x-auto">
          <table className="w-full text-sm">
            <thead className="text-left text-xs uppercase tracking-wide text-charcoal/50">
              <tr><th className="py-2 pr-3">Branch</th><th className="py-2 pr-3">Product</th><th className="py-2 pr-3 text-right">On hand</th><th className="py-2 pr-3 text-right">Suggested</th><th className="py-2 pr-3">Action</th><th className="py-2 text-right">Est. cost</th></tr>
            </thead>
            <tbody className="divide-y divide-black/5">
              {sug.map((s) => (
                <tr key={s.branch_code + s.sku}>
                  <td className="py-2 pr-3">{name(s.branch_code)}</td>
                  <td className="py-2 pr-3">{s.name}</td>
                  <td className="py-2 pr-3 text-right tabular-nums text-rose">{Number(s.quantity).toLocaleString("en-IN")} {s.unit}</td>
                  <td className="py-2 pr-3 text-right tabular-nums">{Number(s.suggested_qty).toLocaleString("en-IN")} {s.unit}</td>
                  <td className="py-2 pr-3 text-xs">{s.transfer_from ? `Transfer from ${name(s.transfer_from)}` : `Buy · ${s.supplier ?? "—"}`}</td>
                  <td className="py-2 text-right tabular-nums">{s.transfer_from ? "—" : formatINR(s.est_cost)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </section>

      <section className="card mt-6 p-5">
        <h2 className="mb-3 text-lg font-semibold">Suppliers ({suppliers.length})</h2>
        <div className="overflow-x-auto">
          <table className="w-full text-sm">
            <thead className="text-left text-xs uppercase tracking-wide text-charcoal/50">
              <tr><th className="py-2 pr-3">Supplier</th><th className="py-2 pr-3">Supplies</th><th className="py-2 pr-3">City</th><th className="py-2 pr-3 text-right">Terms</th><th className="py-2 text-right">Rating</th></tr>
            </thead>
            <tbody className="divide-y divide-black/5">
              {suppliers.map((s) => (
                <tr key={s.code}>
                  <td className="py-2 pr-3">{s.name}</td>
                  <td className="py-2 pr-3 text-charcoal/60">{s.categories.join(", ")}</td>
                  <td className="py-2 pr-3 text-charcoal/60">{s.city}</td>
                  <td className="py-2 pr-3 text-right tabular-nums">{s.payment_terms_days} days</td>
                  <td className="py-2 text-right tabular-nums">{s.rating}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <p className="mt-3 text-xs text-charcoal/45">Supplier names are fictional demo placeholders.</p>
      </section>
      <MilestoneNote href="/owner/procurement" />
    </AppShell>
  );
}
