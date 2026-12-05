import { AppShell } from "@/components/ui/AppShell";
import { ActionForm, SubmitButton } from "@/components/forms/ActionForm";
import { DataTable, fmtQty } from "@/components/inventory/DataTable";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatINR } from "@/lib/format";
import { VARIANT_LABEL, VARIANTS } from "@/lib/inventory";
import { bomAction } from "@/lib/inventory/actions";

export const dynamic = "force-dynamic";

type Cost = { service_id: string; service_code: string; service_name: string; category: string; variant: string; price: number;
  material_cost: number; material_pct: number | null; lines: number };
type Line = { service_id: string; variant: string; quantity: number; products: { id: string; name: string; unit: string; unit_cost: number } };

export default async function BomPage({ searchParams }: { searchParams: Promise<{ service?: string }> }) {
  const ctx = await requireRole("owner");
  const { service } = await searchParams;
  const sb = await createClient();
  const [{ data: costs }, { data: services }, { data: products }] = await Promise.all([
    sb.rpc("bom_costs"),
    sb.from("services").select("id, code, name, base_price, service_categories(name)").eq("active", true).order("name"),
    sb.from("products").select("id, name, unit, category").eq("active", true).order("category").order("name"),
  ]);
  const all = (costs ?? []) as Cost[];
  const svc = ((services ?? []) as unknown as { id: string; code: string; name: string; base_price: number; service_categories: { name: string } }[]);
  const selected = svc.find((s) => s.code === service) ?? svc.find((s) => s.code === "GHC") ?? svc[0];
  const { data: lineData } = selected
    ? await sb.from("service_bom").select("service_id, variant, quantity, products(id, name, unit, unit_cost)").eq("service_id", selected.id)
    : { data: [] };
  const lines = (lineData ?? []) as unknown as Line[];
  const variants = [...new Set(lines.map((l) => l.variant))];
  const cats = [...new Set(((products ?? []) as { category: string }[]).map((p) => p.category))];

  return (
    <AppShell ctx={ctx} title="Service bills of materials" subtitle="OS 03 · Supply Chain · standard product use per service">
      <section className="grid gap-6 lg:grid-cols-5">
        <div className="card p-5 lg:col-span-2">
          <h2 className="mb-3 text-lg font-semibold">Services with a BOM</h2>
          <ul className="max-h-[36rem] divide-y divide-black/5 overflow-y-auto text-sm">
            {[...new Map(all.map((c) => [c.service_id, c])).values()].map((c) => (
              <li key={c.service_id}>
                <a href={`/owner/inventory/bom?service=${c.service_code}`}
                  className={`flex justify-between gap-2 py-2 ${selected?.id === c.service_id ? "font-semibold" : ""}`}>
                  <span>{c.service_name} <span className="text-xs text-charcoal/45">{c.category}</span></span>
                  <span className="tabular-nums text-charcoal/60">{formatINR(c.material_cost)} · {c.material_pct ?? "—"}%</span>
                </a>
              </li>
            ))}
          </ul>
        </div>
        <div className="space-y-6 lg:col-span-3">
          {selected && (
            <section className="card p-5">
              <h2 className="mb-1 text-lg font-semibold">{selected.name}</h2>
              <p className="mb-3 text-xs text-charcoal/50">Price {formatINR(selected.base_price)} · {selected.service_categories?.name}. Quantities are per service, in each product&apos;s unit.</p>
              {(variants.length ? variants : ["standard"]).map((v) => {
                const vl = lines.filter((l) => l.variant === v);
                const cost = vl.reduce((s, l) => s + Number(l.quantity) * Number(l.products.unit_cost), 0);
                return (
                  <div key={v} className="mb-4">
                    <h3 className="mb-1 text-sm font-medium">{VARIANT_LABEL[v] ?? v} · {formatINR(cost)}</h3>
                    <DataTable head={["Product", "Unit", "Quantity", "Standard cost"]} rows={vl.map((l) => [
                      l.products.name, l.products.unit, fmtQty(l.quantity), formatINR(Number(l.quantity) * Number(l.products.unit_cost)),
                    ])} empty="No products." />
                  </div>
                );
              })}
            </section>
          )}
          {selected && (
            <section className="card p-5">
              <h3 className="mb-1 font-semibold">Add or change a line</h3>
              <p className="mb-3 text-xs text-charcoal/50">Set the quantity to 0 to remove a product. Changes apply to services logged from now on.</p>
              <ActionForm action={bomAction} className="grid gap-2 sm:grid-cols-2">
                <input type="hidden" name="serviceId" value={selected.id} />
                <select name="variant" className="field" defaultValue="standard">
                  {VARIANTS.map((v) => <option key={v} value={v}>{VARIANT_LABEL[v]}</option>)}
                </select>
                <select name="productId" required className="field" defaultValue="">
                  <option value="" disabled>Product</option>
                  {cats.map((c) => (
                    <optgroup key={c} label={c}>
                      {((products ?? []) as { id: string; name: string; unit: string; category: string }[]).filter((p) => p.category === c)
                        .map((p) => <option key={p.id} value={p.id}>{p.name} ({p.unit})</option>)}
                    </optgroup>
                  ))}
                </select>
                <input name="quantity" type="number" min={0} step="any" required placeholder="Quantity" className="field" />
                <select name="unit" className="field" defaultValue=""><option value="">Product unit</option><option value="g">g</option><option value="kg">kg</option><option value="ml">ml</option><option value="l">litres</option><option value="pc">pieces</option></select>
                <div className="sm:col-span-2"><SubmitButton>Save line</SubmitButton></div>
              </ActionForm>
            </section>
          )}
        </div>
      </section>
    </AppShell>
  );
}
