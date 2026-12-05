import Link from "next/link";
import { randomUUID } from "node:crypto";
import { AppShell } from "@/components/ui/AppShell";
import { BranchSwitcher } from "@/components/ui/BranchSwitcher";
import { StatCard } from "@/components/ui/StatCard";
import { ActionForm, SubmitButton } from "@/components/forms/ActionForm";
import { DataTable, fmtQty } from "@/components/inventory/DataTable";
import { requireRole, type Branch, type UserContext } from "@/lib/auth/context";
import { pickBranch } from "@/lib/branch";
import { createClient } from "@/lib/supabase/server";
import { formatBusinessDate, formatDate, formatINR, formatLakh, istDate, istMonthStart } from "@/lib/format";
import { VARIANT_LABEL, WASTAGE_REASONS } from "@/lib/inventory";
import {
  auditAction, levelsAction, moveTransferAction, receiveGoodsAction, requestTransferAction, requisitionAction,
  retailAction, reviewConsumptionAction, wastageAction,
} from "@/lib/inventory/actions";

export const dynamic = "force-dynamic";

type Sb = Awaited<ReturnType<typeof createClient>>;
type Product = { id: string; sku: string; name: string; category: string; unit: string; purchase_unit: string; pack_size: number; retail_price: number | null };
type Stock = { product_id: string; sku: string; name: string; brand: string; category: string; unit: string; purchase_unit: string;
  pack_size: number; quantity: number; min_level: number; max_level: number; avg_cost: number; stock_value: number; low: boolean;
  excess: boolean; nearest_expiry: string | null; expiring_qty: number; used_30d: number; cover_days: number | null; retail: boolean };

const TABS = [
  ["stock", "Stock"], ["receiving", "Receiving"], ["transfers", "Transfers"], ["wastage", "Wastage & retail"],
  ["count", "Stock count"], ["variance", "Consumption variance"], ["ledger", "Ledger"],
] as const;
type Tab = (typeof TABS)[number][0];

export default async function InventoryPage({ searchParams }: { searchParams: Promise<{ branch?: string; tab?: string; cat?: string; show?: string; from?: string; to?: string }> }) {
  const ctx = await requireRole("manager", "owner");
  const q = await searchParams;
  const branch = pickBranch(ctx, q.branch);
  if (!branch) return <AppShell ctx={ctx} title="Inventory"><div className="card p-6 text-sm">No branch is assigned to your login.</div></AppShell>;
  const tab: Tab = (TABS.map((t) => t[0]) as string[]).includes(q.tab ?? "") ? (q.tab as Tab) : "stock";
  const sb = await createClient();

  const [{ data: stockData }, { data: productData }, { data: branchData }] = await Promise.all([
    sb.rpc("stock_status", { p_branch: branch.id }),
    sb.from("products").select("id, sku, name, category, unit, purchase_unit, pack_size, retail_price").eq("active", true).order("category").order("name"),
    sb.from("branches").select("id, code, name").order("code"),
  ]);
  const allBranches = (branchData ?? []) as Branch[];
  const stock = (stockData ?? []) as Stock[];
  const products = (productData ?? []) as Product[];
  const value = stock.reduce((s, x) => s + Number(x.stock_value), 0);
  const low = stock.filter((s) => s.low).length;
  const href = (t: string, extra = "") => `/manager/inventory?branch=${branch.code}&tab=${t}${extra}`;

  return (
    <AppShell ctx={ctx} title="Inventory" subtitle={`OS 03 · Supply Chain · ${branch.name}`}>
      <BranchSwitcher branches={ctx.branches} current={branch} basePath={`/manager/inventory`} />
      <section className="grid grid-cols-2 gap-3 lg:grid-cols-4">
        <StatCard label="Stock value" value={formatLakh(value)} hint="Weighted-average cost" />
        <StatCard label="Below minimum" value={String(low)} tone={low ? "gold" : "default"} />
        <StatCard label="Expiring within alert window" value={formatINR(stock.reduce((s, x) => s + Number(x.expiring_qty) * Number(x.avg_cost), 0))} />
        <StatCard label="Used in the last 30 days" value={formatLakh(stock.reduce((s, x) => s + Number(x.used_30d) * Number(x.avg_cost), 0))} />
      </section>

      <nav className="my-5 flex flex-wrap gap-1 border-b border-black/10">
        {TABS.map(([k, label]) => (
          <Link key={k} href={href(k)} className={`-mb-px border-b-2 px-3 py-2 text-sm ${tab === k ? "border-charcoal font-medium" : "border-transparent text-charcoal/60 hover:text-charcoal"}`}>
            {label}
          </Link>
        ))}
      </nav>

      {tab === "stock" && <StockTab branch={branch} allBranches={allBranches} stock={stock} products={products} cat={q.cat} show={q.show} href={href} />}
      {tab === "receiving" && <ReceivingTab sb={sb} branch={branch} />}
      {tab === "transfers" && <TransfersTab sb={sb} branch={branch} allBranches={allBranches} products={products} />}
      {tab === "wastage" && <WastageTab sb={sb} branch={branch} products={products} stock={stock} />}
      {tab === "count" && <CountTab sb={sb} branch={branch} ctx={ctx} products={products} />}
      {tab === "variance" && <VarianceTab sb={sb} branch={branch} />}
      {tab === "ledger" && <LedgerTab sb={sb} branch={branch} from={q.from} to={q.to} />}
    </AppShell>
  );
}

// ---------------------------------------------------------------- Stock
function StockTab({ branch, allBranches, stock, products, cat, show, href }: {
  branch: Branch; allBranches: Branch[]; stock: Stock[]; products: Product[]; cat?: string; show?: string; href: (t: string, e?: string) => string;
}) {
  const cats = [...new Set(stock.map((s) => s.category))].sort();
  const shown = stock.filter((s) => (!cat || s.category === cat) && (show !== "low" || s.low));
  const others = allBranches.filter((b) => b.id !== branch.id);
  return (
    <div className="space-y-6">
      <section className="card p-5">
        <div className="mb-3 flex flex-wrap items-center gap-2 text-xs">
          <Link href={href("stock", show === "low" ? "&show=low" : "")} className={`rounded-full px-3 py-1 ${!cat ? "bg-charcoal text-ivory" : "border border-black/10"}`}>All</Link>
          {cats.map((c) => (
            <Link key={c} href={href("stock", `&cat=${encodeURIComponent(c)}${show === "low" ? "&show=low" : ""}`)}
              className={`rounded-full px-3 py-1 ${cat === c ? "bg-charcoal text-ivory" : "border border-black/10"}`}>{c}</Link>
          ))}
          <Link href={href("stock", `${cat ? `&cat=${encodeURIComponent(cat)}` : ""}${show === "low" ? "" : "&show=low"}`)} className="ml-auto underline">
            {show === "low" ? "Show all" : "Below minimum only"}
          </Link>
          <a href={`/api/inventory/export?report=stock&branch=${branch.id}`} className="underline">Export CSV</a>
        </div>
        <DataTable head={["Product", "Brand · SKU", "On hand", "Min / max", "Cover", "Nearest expiry", "Value"]}
          rows={shown.map((s) => [
            <span key="n" className={s.low ? "font-medium text-rose" : ""}>{s.name}</span>,
            <span key="b" className="text-xs text-charcoal/50">{s.brand} · {s.sku}</span>,
            <span key="q" className={s.low ? "text-rose" : s.excess ? "text-gold" : ""}>
              {fmtQty(s.quantity, s.unit)}
              <span className="block text-[11px] text-charcoal/45">{fmtQty(Number(s.quantity) / Number(s.pack_size))} {s.purchase_unit}</span>
            </span>,
            `${fmtQty(s.min_level)} / ${fmtQty(s.max_level)}`,
            s.cover_days !== null ? `${s.cover_days} d` : "—",
            s.nearest_expiry ? formatBusinessDate(s.nearest_expiry) : "—",
            formatINR(s.stock_value),
          ])} empty="No products in this view." />
      </section>

      <section className="grid gap-6 lg:grid-cols-3">
        <div className="card p-5">
          <h3 className="mb-1 font-semibold">Raise a purchase requisition</h3>
          <p className="mb-3 text-xs text-charcoal/50">Check the other branches first (transfers tab). The owner approves before ordering.</p>
          <ActionForm action={requisitionAction} className="space-y-2">
            <input type="hidden" name="branchId" value={branch.id} />
            <input type="hidden" name="clientKey" value={randomUUID()} />
            <ProductSelect products={products} />
            <input name="packs" type="number" min={1} step={1} required placeholder="Packs" className="field" />
            <input name="reason" maxLength={300} placeholder="Reason (optional)" className="field" />
            <SubmitButton>Send for approval</SubmitButton>
          </ActionForm>
        </div>
        <div className="card p-5">
          <h3 className="mb-1 font-semibold">Ask another branch</h3>
          <p className="mb-3 text-xs text-charcoal/50">Request stock from a branch with surplus. Owner approves, they dispatch, you receive.</p>
          <ActionForm action={requestTransferAction} className="space-y-2">
            <input type="hidden" name="toBranch" value={branch.id} />
            <input type="hidden" name="clientKey" value={randomUUID()} />
            <select name="fromBranch" required className="field">
              {others.map((b) => <option key={b.id} value={b.id}>From {b.name}</option>)}
            </select>
            <ProductSelect products={products} />
            <QtyUnit />
            <SubmitButton>Request transfer</SubmitButton>
          </ActionForm>
        </div>
        <div className="card p-5">
          <h3 className="mb-1 font-semibold">Minimum and maximum levels</h3>
          <p className="mb-3 text-xs text-charcoal/50">In the product&apos;s own unit (g, ml or pieces). Below minimum raises an alert; orders fill to maximum.</p>
          <ActionForm action={levelsAction} className="space-y-2">
            <input type="hidden" name="branchId" value={branch.id} />
            <ProductSelect products={products} />
            <div className="flex gap-2">
              <input name="min" type="number" min={0} step="any" required placeholder="Minimum" className="field" />
              <input name="max" type="number" min={0} step="any" required placeholder="Maximum" className="field" />
            </div>
            <SubmitButton>Save levels</SubmitButton>
          </ActionForm>
        </div>
      </section>
    </div>
  );
}

// ---------------------------------------------------------------- Receiving
async function ReceivingTab({ sb, branch }: { sb: Sb; branch: Branch }) {
  const { data } = await sb.from("purchase_orders")
    .select("id, po_no, status, order_date, expected_date, total, suppliers(name), purchase_order_lines(id, packs, received_packs, price_per_pack, products(name, sku, purchase_unit, pack_size, unit, tracks_expiry))")
    .eq("branch_id", branch.id).in("status", ["issued", "partially_received"]).order("order_date");
  const { data: recent } = await sb.from("goods_receipts").select("grn_no, received_on, value, supplier_invoice_no, purchase_orders(po_no, suppliers(name))")
    .eq("branch_id", branch.id).order("created_at", { ascending: false }).limit(10);
  type Line = { id: string; packs: number; received_packs: number; price_per_pack: number;
    products: { name: string; sku: string; purchase_unit: string; pack_size: number; unit: string; tracks_expiry: boolean } };
  type Po = { id: string; po_no: string; status: string; order_date: string; expected_date: string | null; total: number; suppliers: { name: string }; purchase_order_lines: Line[] };
  const pos = (data ?? []) as unknown as Po[];
  type Grn = { grn_no: string; received_on: string; value: number; supplier_invoice_no: string | null; purchase_orders: { po_no: string; suppliers: { name: string } } };

  return (
    <div className="space-y-6">
      {pos.length === 0 && <div className="card p-5 text-sm text-charcoal/60">No purchase orders are waiting for delivery at {branch.name}.</div>}
      {pos.map((po) => (
        <section key={po.id} className="card p-5">
          <div className="mb-3 flex flex-wrap items-baseline justify-between gap-2">
            <h3 className="font-semibold">{po.po_no} · {po.suppliers?.name}</h3>
            <span className="text-xs text-charcoal/60">
              Ordered {formatBusinessDate(po.order_date)}{po.expected_date ? ` · expected ${formatBusinessDate(po.expected_date)}` : ""} · {formatINR(po.total)}
              {po.status === "partially_received" && <span className="ml-2 rounded-full bg-gold-soft px-2 py-0.5 text-[#7a6440]">Part received</span>}
            </span>
          </div>
          <ActionForm action={receiveGoodsAction}>
            <input type="hidden" name="poId" value={po.id} />
            <input type="hidden" name="clientKey" value={randomUUID()} />
            <DataTable left={1} head={["Product", "Ordered", "Received", "Receiving now", "Batch no.", "Expiry"]}
              rows={po.purchase_order_lines.map((l) => {
                const open = Number(l.packs) - Number(l.received_packs);
                return [
                  <span key="p">{l.products.name}<span className="block text-[11px] text-charcoal/45">{l.products.pack_size} {l.products.unit} per {l.products.purchase_unit}</span></span>,
                  `${fmtQty(l.packs)} ${l.products.purchase_unit}`,
                  fmtQty(l.received_packs),
                  open > 0 ? <input key="q" name={`packs.${l.id}`} type="number" min={0} max={open} step={1} defaultValue={open}
                    aria-label={`Packs of ${l.products.name} received`} className="field w-20 py-1 text-right text-sm" /> : "—",
                  open > 0 ? <input key="b" name={`batch.${l.id}`} maxLength={40} placeholder="Optional" aria-label="Batch number" className="field w-28 py-1 text-sm" /> : "",
                  open > 0 && l.products.tracks_expiry ? <input key="e" name={`expiry.${l.id}`} type="date" aria-label="Expiry date" className="field w-36 py-1 text-sm" /> : "",
                ];
              })} empty="" />
            <div className="mt-3 flex flex-wrap items-center gap-2">
              <input name="supplierInvoiceNo" maxLength={40} placeholder="Supplier invoice / challan no." className="field w-60 py-1.5 text-sm" />
              <SubmitButton>Post goods receipt</SubmitButton>
              <span className="text-xs text-charcoal/50">Receive less than ordered for a partial delivery; the balance stays open.</span>
            </div>
          </ActionForm>
        </section>
      ))}
      <section className="card p-5">
        <h3 className="mb-3 font-semibold">Recent goods receipts</h3>
        <DataTable head={["GRN", "Order · supplier", "Received", "Value"]} rows={((recent ?? []) as unknown as Grn[]).map((g) => [
          g.grn_no, `${g.purchase_orders?.po_no} · ${g.purchase_orders?.suppliers?.name}`, formatBusinessDate(g.received_on), formatINR(g.value),
        ])} empty="No receipts yet." />
      </section>
    </div>
  );
}

// ---------------------------------------------------------------- Transfers
async function TransfersTab({ sb, branch, allBranches, products }: { sb: Sb; branch: Branch; allBranches: Branch[]; products: Product[] }) {
  const { data } = await sb.from("stock_transfers")
    .select("id, transfer_no, status, from_branch, to_branch, requested_at, note, stock_transfer_lines(quantity, dispatched_qty, received_qty, products(name, unit))")
    .or(`from_branch.eq.${branch.id},to_branch.eq.${branch.id}`).order("requested_at", { ascending: false }).limit(25);
  type T = { id: string; transfer_no: string; status: string; from_branch: string; to_branch: string; requested_at: string; note: string | null;
    stock_transfer_lines: { quantity: number; dispatched_qty: number | null; received_qty: number | null; products: { name: string; unit: string } }[] };
  const rows = (data ?? []) as unknown as T[];
  const name = (id: string) => allBranches.find((b) => b.id === id)?.name ?? "Another branch";
  const others = allBranches.filter((b) => b.id !== branch.id);

  return (
    <div className="space-y-6">
      <section className="card p-5">
        <h3 className="mb-3 font-semibold">Transfers in and out</h3>
        {rows.length === 0 && <p className="text-sm text-charcoal/60">No transfers yet.</p>}
        <ul className="divide-y divide-black/5">
          {rows.map((t) => {
            const outgoing = t.from_branch === branch.id;
            return (
              <li key={t.id} className="flex flex-wrap items-start justify-between gap-3 py-3 text-sm">
                <div className="min-w-0">
                  <p className="font-medium">{t.transfer_no} · {outgoing ? `to ${name(t.to_branch)}` : `from ${name(t.from_branch)}`}
                    <span className="ml-2 rounded-full bg-black/5 px-2 py-0.5 text-[11px] capitalize">{t.status.replace("_", " ")}</span></p>
                  <p className="text-xs text-charcoal/60">
                    {t.stock_transfer_lines.map((l) => `${l.products.name} ${fmtQty(l.received_qty ?? l.dispatched_qty ?? l.quantity, l.products.unit)}`).join(" · ")}
                    {" · "}{formatDate(t.requested_at)}{t.note ? ` · ${t.note}` : ""}
                  </p>
                </div>
                {outgoing && t.status === "approved" && (
                  <ActionForm action={moveTransferAction}>
                    <input type="hidden" name="id" value={t.id} /><input type="hidden" name="step" value="dispatch" />
                    <SubmitButton className="btn-primary py-1 text-xs">Dispatch</SubmitButton>
                  </ActionForm>
                )}
                {!outgoing && t.status === "in_transit" && (
                  <ActionForm action={moveTransferAction}>
                    <input type="hidden" name="id" value={t.id} /><input type="hidden" name="step" value="receive" />
                    <SubmitButton className="btn-approve py-1 text-xs">Receive</SubmitButton>
                  </ActionForm>
                )}
                {t.status === "requested" && <span className="text-xs text-charcoal/50">Waiting for owner approval</span>}
              </li>
            );
          })}
        </ul>
      </section>
      <section className="card max-w-xl p-5">
        <h3 className="mb-1 font-semibold">Send stock to another branch</h3>
        <p className="mb-3 text-xs text-charcoal/50">The owner approves before anything moves.</p>
        <ActionForm action={requestTransferAction} className="space-y-2">
          <input type="hidden" name="fromBranch" value={branch.id} />
          <input type="hidden" name="clientKey" value={randomUUID()} />
          <select name="toBranch" required className="field">
            {others.map((b) => <option key={b.id} value={b.id}>To {b.name}</option>)}
          </select>
          <ProductSelect products={products} />
          <QtyUnit />
          <SubmitButton>Request transfer</SubmitButton>
        </ActionForm>
      </section>
    </div>
  );
}

// ---------------------------------------------------------------- Wastage and retail
async function WastageTab({ sb, branch, products, stock }: { sb: Sb; branch: Branch; products: Product[]; stock: Stock[] }) {
  const [{ data: w }, { data: r }] = await Promise.all([
    sb.from("wastage_records").select("business_date, quantity, reason, value, note, products(name, unit)").eq("branch_id", branch.id)
      .order("created_at", { ascending: false }).limit(15),
    sb.from("retail_sales").select("business_date, packs, amount, method, products(name)").eq("branch_id", branch.id)
      .order("created_at", { ascending: false }).limit(15),
  ]);
  type W = { business_date: string; quantity: number; reason: string; value: number; note: string | null; products: { name: string; unit: string } };
  type R = { business_date: string; packs: number; amount: number; method: string; products: { name: string } };
  const retail = products.filter((p) => p.retail_price !== null);
  const onHand = new Map(stock.map((s) => [s.product_id, s]));

  return (
    <div className="grid gap-6 lg:grid-cols-2">
      <section className="card p-5">
        <h3 className="mb-1 font-semibold">Record wastage or damage</h3>
        <p className="mb-3 text-xs text-charcoal/50">Removed from stock at average cost. Expired stock is taken from the earliest-expiring batch.</p>
        <ActionForm action={wastageAction} className="space-y-2">
          <input type="hidden" name="branchId" value={branch.id} />
          <input type="hidden" name="clientKey" value={randomUUID()} />
          <ProductSelect products={products} />
          <QtyUnit />
          <select name="reason" className="field" defaultValue="damaged">
            {WASTAGE_REASONS.map((x) => <option key={x} value={x}>{x.replace("_", " ")}</option>)}
          </select>
          <input name="note" maxLength={300} placeholder="Note (required for “other”)" className="field" />
          <SubmitButton>Record wastage</SubmitButton>
        </ActionForm>
        <h4 className="mb-2 mt-6 text-sm font-semibold">Recent wastage</h4>
        <DataTable head={["Date", "Product · reason", "Quantity", "Value"]} rows={((w ?? []) as unknown as W[]).map((x) => [
          formatBusinessDate(x.business_date), `${x.products.name} · ${x.reason}`, fmtQty(x.quantity, x.products.unit), formatINR(x.value),
        ])} empty="No wastage recorded." />
      </section>
      <section className="card p-5">
        <h3 className="mb-1 font-semibold">Retail product sale</h3>
        <p className="mb-3 text-xs text-charcoal/50">Over-the-counter sale at list price (GST inclusive). Stock is deducted immediately.</p>
        <ActionForm action={retailAction} className="space-y-2">
          <input type="hidden" name="branchId" value={branch.id} />
          <input type="hidden" name="clientKey" value={randomUUID()} />
          <select name="productId" required className="field">
            {retail.map((p) => <option key={p.id} value={p.id}>{p.name} · {formatINR(p.retail_price)} · {fmtQty(onHand.get(p.id)?.quantity ?? 0)} in stock</option>)}
          </select>
          <div className="flex gap-2">
            <input name="packs" type="number" min={1} step={1} defaultValue={1} required className="field" aria-label="Quantity" />
            <select name="method" className="field" defaultValue="upi"><option value="cash">Cash</option><option value="upi">UPI</option><option value="card">Card</option></select>
          </div>
          <SubmitButton>Record sale</SubmitButton>
        </ActionForm>
        <h4 className="mb-2 mt-6 text-sm font-semibold">Recent sales</h4>
        <DataTable head={["Date", "Product", "Qty", "Amount"]} rows={((r ?? []) as unknown as R[]).map((x) => [
          formatBusinessDate(x.business_date), `${x.products.name} · ${x.method.toUpperCase()}`, fmtQty(x.packs), formatINR(x.amount),
        ])} empty="No retail sales yet." />
      </section>
    </div>
  );
}

// ---------------------------------------------------------------- Stock count
async function CountTab({ sb, branch, ctx, products }: { sb: Sb; branch: Branch; ctx: UserContext; products: Product[] }) {
  const { data } = await sb.from("stock_audits").select("id, audit_no, status, category, started_at, submitted_at, reviewed_at")
    .eq("branch_id", branch.id).order("started_at", { ascending: false }).limit(8);
  type A = { id: string; audit_no: string; status: string; category: string | null; started_at: string; submitted_at: string | null; reviewed_at: string | null };
  const audits = (data ?? []) as A[];
  const open = audits.find((a) => a.status === "counting");
  const cats = [...new Set(products.map((p) => p.category))].sort();
  let lines: { product_id: string; system_qty: number; counted_qty: number | null; products: { name: string; unit: string; sku: string } }[] = [];
  if (open) {
    const { data: l } = await sb.from("stock_audit_lines").select("product_id, system_qty, counted_qty, products(name, unit, sku)").eq("audit_id", open.id);
    lines = ((l ?? []) as unknown as typeof lines).sort((a, b) => a.products.name.localeCompare(b.products.name));
  }
  return (
    <div className="space-y-6">
      {open ? (
        <section className="card p-5">
          <h3 className="mb-1 font-semibold">Count sheet {open.audit_no}{open.category ? ` · ${open.category}` : ""}</h3>
          <p className="mb-3 text-xs text-charcoal/50">Count what is physically on the shelf. Differences are posted only after the owner approves.</p>
          <ActionForm action={auditAction}>
            <input type="hidden" name="id" value={open.id} /><input type="hidden" name="step" value="submit" />
            <DataTable head={["Product", "SKU", "System", "Counted"]} rows={lines.map((l) => [
              l.products.name, <span key="s" className="text-xs text-charcoal/50">{l.products.sku}</span>, fmtQty(l.system_qty, l.products.unit),
              <input key="c" name={`count.${l.product_id}`} type="number" min={0} step="any" required defaultValue={l.counted_qty ?? undefined}
                aria-label={`Counted ${l.products.name}`} className="field w-28 py-1 text-right text-sm" />,
            ])} empty="No products." />
            <div className="mt-3"><SubmitButton>Submit count for approval</SubmitButton></div>
          </ActionForm>
        </section>
      ) : (
        <section className="card max-w-xl p-5">
          <h3 className="mb-1 font-semibold">Start a physical count</h3>
          <p className="mb-3 text-xs text-charcoal/50">Snapshots system stock now. Count one category at a time or the whole store.</p>
          <ActionForm action={auditAction} className="flex flex-wrap gap-2">
            <input type="hidden" name="branchId" value={branch.id} /><input type="hidden" name="step" value="start" />
            <select name="category" className="field flex-1"><option value="">Whole store</option>{cats.map((c) => <option key={c} value={c}>{c}</option>)}</select>
            <SubmitButton>Start count</SubmitButton>
          </ActionForm>
        </section>
      )}
      <section className="card p-5">
        <h3 className="mb-3 font-semibold">Recent counts</h3>
        <DataTable head={["Count", "Scope", "Started", "Status"]} rows={audits.map((a) => [
          a.audit_no, a.category ?? "Whole store", formatDate(a.started_at),
          <span key="s" className="capitalize">{a.status === "submitted" ? (ctx.role === "owner" ? <Link className="underline" href="/owner/procurement#approvals">Awaiting your approval</Link> : "Awaiting owner") : a.status}</span>,
        ])} empty="No counts yet." />
      </section>
    </div>
  );
}

// ---------------------------------------------------------------- Variance
async function VarianceTab({ sb, branch }: { sb: Sb; branch: Branch }) {
  const { data } = await sb.from("service_consumptions")
    .select("id, business_date, variant, standard_cost, actual_cost, variance_pct, review_status, review_note, services(name), employees(first_name, last_name), service_consumption_lines(standard_qty, actual_qty, products(name, unit))")
    .eq("branch_id", branch.id).in("review_status", ["pending", "investigate"]).order("business_date", { ascending: false }).limit(40);
  type C = { id: string; business_date: string; variant: string; standard_cost: number; actual_cost: number; variance_pct: number | null;
    review_status: string; review_note: string | null; services: { name: string }; employees: { first_name: string; last_name: string };
    service_consumption_lines: { standard_qty: number; actual_qty: number; products: { name: string; unit: string } }[] };
  const rows = (data ?? []) as unknown as C[];
  return (
    <section className="card p-5">
      <h3 className="mb-1 font-semibold">Material use outside the standard</h3>
      <p className="mb-3 text-xs text-charcoal/50">Accept a justified difference (e.g. very thick hair) or mark it for investigation with a note.</p>
      {rows.length === 0 && <p className="text-sm text-charcoal/60">Nothing to review.</p>}
      <ul className="divide-y divide-black/5">
        {rows.map((c) => (
          <li key={c.id} className="py-3 text-sm">
            <div className="flex flex-wrap items-baseline justify-between gap-2">
              <p className="font-medium">{c.services.name} · {c.employees.first_name} {c.employees.last_name}
                <span className="ml-2 text-xs text-charcoal/50">{formatBusinessDate(c.business_date)} · {VARIANT_LABEL[c.variant] ?? c.variant}</span></p>
              <p className="tabular-nums">{formatINR(c.actual_cost)} vs {formatINR(c.standard_cost)}
                <span className="ml-2 text-rose">{c.variance_pct !== null ? `${Number(c.variance_pct) > 0 ? "+" : ""}${c.variance_pct}%` : "no standard"}</span></p>
            </div>
            <p className="mt-1 text-xs text-charcoal/60">
              {c.service_consumption_lines.filter((l) => Number(l.actual_qty) !== Number(l.standard_qty)).map((l) =>
                `${l.products.name}: ${fmtQty(l.actual_qty)} vs ${fmtQty(l.standard_qty)} ${l.products.unit}`).join(" · ") || "Same products, different cost"}
            </p>
            {c.review_status === "investigate" ? (
              <p className="mt-1 text-xs text-rose">Under investigation: {c.review_note}</p>
            ) : (
              <ActionForm action={reviewConsumptionAction} className="mt-2 flex flex-wrap items-center gap-2">
                <input type="hidden" name="id" value={c.id} />
                <input name="note" maxLength={300} placeholder="Note (required to investigate)" className="field min-w-56 flex-1 py-1 text-sm" />
                <SubmitButton name="decision" value="accepted" className="btn-approve py-1 text-xs">Accept</SubmitButton>
                <SubmitButton name="decision" value="investigate" className="btn-reject py-1 text-xs">Investigate</SubmitButton>
              </ActionForm>
            )}
          </li>
        ))}
      </ul>
    </section>
  );
}

// ---------------------------------------------------------------- Ledger
async function LedgerTab({ sb, branch, from, to }: { sb: Sb; branch: Branch; from?: string; to?: string }) {
  const f = /^\d{4}-\d{2}-\d{2}$/.test(from ?? "") ? from! : istMonthStart();
  const t = /^\d{4}-\d{2}-\d{2}$/.test(to ?? "") ? to! : istDate();
  const [{ data: summary }, { data: history }] = await Promise.all([
    sb.rpc("stock_ledger_summary", { p_branch: branch.id, p_from: f, p_to: t }),
    sb.rpc("stock_movement_history", { p_branch: branch.id, p_product: null, p_limit: 60 }),
  ]);
  type S = { sku: string; name: string; unit: string; opening: number; receipts: number; transfers_in: number; consumption: number;
    retail_sales: number; wastage: number; transfers_out: number; adjustments: number; closing: number; closing_value: number; reconciles: boolean };
  type H = { seq: number; business_date: string; product: string; unit: string; movement_type: string; quantity: number; value: number;
    balance_after: number; batch_no: string | null; note: string | null };
  const rows = ((summary ?? []) as S[]).filter((s) => Number(s.opening) || Number(s.closing) || Number(s.receipts) || Number(s.consumption));
  const allReconcile = rows.every((r) => r.reconciles);
  return (
    <div className="space-y-6">
      <section className="card p-5">
        <form method="get" className="mb-3 flex flex-wrap items-end gap-2">
          <input type="hidden" name="branch" value={branch.code} /><input type="hidden" name="tab" value="ledger" />
          <label className="text-xs text-charcoal/60">From<input type="date" name="from" defaultValue={f} className="field mt-1 py-1.5 text-sm" /></label>
          <label className="text-xs text-charcoal/60">To<input type="date" name="to" defaultValue={t} className="field mt-1 py-1.5 text-sm" /></label>
          <button className="btn-primary py-1.5 text-sm">Show</button>
          <a href={`/api/inventory/export?report=ledger&branch=${branch.id}&from=${f}&to=${t}`} className="ml-auto text-xs underline">Export CSV</a>
        </form>
        <p className={`mb-3 text-xs ${allReconcile ? "text-emerald" : "text-rose"}`}>
          {allReconcile ? "✓ Every product reconciles: opening + receipts + transfers in − consumption − sales − wastage − transfers out ± counts = closing = stock on hand."
                        : "Some products do not reconcile — investigate."}
        </p>
        <DataTable head={["Product", "Unit", "Opening", "Received", "Transfer in", "Used", "Sold", "Wasted", "Transfer out", "Count adj.", "Closing", "Value"]}
          rows={rows.map((r) => [r.name, r.unit, fmtQty(r.opening), fmtQty(r.receipts), fmtQty(r.transfers_in), fmtQty(r.consumption), fmtQty(r.retail_sales),
            fmtQty(r.wastage), fmtQty(r.transfers_out), fmtQty(r.adjustments), fmtQty(r.closing), formatINR(r.closing_value)])}
          empty="No movements in this period." />
      </section>
      <section className="card p-5">
        <div className="mb-3 flex items-center justify-between">
          <h3 className="font-semibold">Latest stock movements</h3>
          <a href={`/api/inventory/export?report=movements&branch=${branch.id}`} className="text-xs underline">Export last 1,000</a>
        </div>
        <DataTable left={3} head={["Date", "Product", "Type", "Quantity", "Balance", "Value"]}
          rows={((history ?? []) as H[]).map((h) => [
            formatBusinessDate(h.business_date), `${h.product}${h.batch_no ? ` · ${h.batch_no}` : ""}`,
            <span key="t" className="capitalize">{h.movement_type.replace("_", " ")}</span>,
            <span key="q" className={Number(h.quantity) < 0 ? "text-rose" : "text-emerald"}>{Number(h.quantity) > 0 ? "+" : ""}{fmtQty(h.quantity, h.unit)}</span>,
            fmtQty(h.balance_after), formatINR(h.value),
          ])} empty="No movements yet." />
        <p className="mt-2 text-xs text-charcoal/45">The ledger is permanent: entries cannot be edited or deleted; corrections are new entries.</p>
      </section>
    </div>
  );
}

// ---------------------------------------------------------------- shared inputs
function ProductSelect({ products, name = "productId" }: { products: Product[]; name?: string }) {
  const cats = [...new Set(products.map((p) => p.category))];
  return (
    <select name={name} required className="field" defaultValue="">
      <option value="" disabled>Choose a product</option>
      {cats.map((c) => (
        <optgroup key={c} label={c}>
          {products.filter((p) => p.category === c).map((p) => (
            <option key={p.id} value={p.id}>{p.name} ({p.pack_size} {p.unit} {p.purchase_unit})</option>
          ))}
        </optgroup>
      ))}
    </select>
  );
}

function QtyUnit() {
  return (
    <div className="flex gap-2">
      <input name="quantity" type="number" min={0} step="any" required placeholder="Quantity" className="field" />
      <select name="unit" className="field w-36" defaultValue="" aria-label="Unit">
        <option value="">Product unit</option>
        <option value="pack">Packs / bottles</option>
        <option value="g">g</option><option value="kg">kg</option><option value="ml">ml</option><option value="l">litres</option><option value="pc">pieces</option>
      </select>
    </div>
  );
}
