import Link from "next/link";
import { AppShell } from "@/components/ui/AppShell";
import { StatCard } from "@/components/ui/StatCard";
import { ActionForm, SubmitButton } from "@/components/forms/ActionForm";
import { DataTable, fmtQty } from "@/components/inventory/DataTable";
import { Recommendations, type Recommendation } from "@/components/inventory/Recommendations";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatBusinessDate, formatDate, formatINR, formatLakh, istDate } from "@/lib/format";
import {
  auditAction, orderRequisitionAction, payInvoiceAction, reviewRequisitionAction, reviewTransferAction,
  settingsAction, supplierInvoiceAction,
} from "@/lib/inventory/actions";

export const dynamic = "force-dynamic";

type ReqLine = { packs: number; available_elsewhere: number; est_price_per_pack: number | null; products: { name: string; unit: string; pack_size: number; purchase_unit: string }; suppliers: { name: string } | null };
type Req = { id: string; requisition_no: string; status: string; source: string; reason: string | null; requested_at: string;
  branches: { name: string }; purchase_requisition_lines: ReqLine[] };
type Trf = { id: string; transfer_no: string; requested_at: string; note: string | null; source: string; from: { name: string }; to: { name: string };
  stock_transfer_lines: { quantity: number; products: { name: string; unit: string } }[] };
type Aud = { id: string; audit_no: string; category: string | null; submitted_at: string; branches: { name: string };
  stock_audit_lines: { system_qty: number; counted_qty: number; unit_cost: number; products: { name: string; unit: string } }[] };
type Po = { id: string; po_no: string; status: string; order_date: string; expected_date: string | null; total: number; payment_terms_days: number;
  branches: { name: string }; suppliers: { name: string };
  purchase_order_lines: { packs: number; received_packs: number; price_per_pack: number }[]; supplier_invoices: { id: string }[] };
type Inv = { id: string; invoice_no: string; invoice_date: string; due_date: string; amount: number; received_value: number; difference: number;
  status: string; paid_on: string | null; suppliers: { name: string }; purchase_orders: { po_no: string } };
type Price = { product_id: string; sku: string; product: string; purchase_unit: string; supplier: string; price_per_pack: number;
  lead_time_days: number; payment_terms_days: number; cheapest: boolean; premium_pct: number };
type Spend = { month: string; supplier: string; ordered: number; received: number; invoiced: number; paid: number; outstanding: number };

export default async function ProcurementPage() {
  const ctx = await requireRole("owner");
  const sb = await createClient();
  const from = istDate(-180);
  const to = istDate();

  const [reqs, trfs, auds, pos, invs, recs, prices, spend, sups, settings] = await Promise.all([
    sb.from("purchase_requisitions").select("id, requisition_no, status, source, reason, requested_at, branches(name), purchase_requisition_lines(packs, available_elsewhere, est_price_per_pack, products(name, unit, pack_size, purchase_unit), suppliers(name))")
      .in("status", ["submitted", "approved"]).order("requested_at"),
    sb.from("stock_transfers").select("id, transfer_no, requested_at, note, source, from:branches!stock_transfers_from_branch_fkey(name), to:branches!stock_transfers_to_branch_fkey(name), stock_transfer_lines(quantity, products(name, unit))")
      .eq("status", "requested").order("requested_at"),
    sb.from("stock_audits").select("id, audit_no, category, submitted_at, branches(name), stock_audit_lines(system_qty, counted_qty, unit_cost, products(name, unit))")
      .eq("status", "submitted").order("submitted_at"),
    sb.from("purchase_orders").select("id, po_no, status, order_date, expected_date, total, payment_terms_days, branches(name), suppliers(name), purchase_order_lines(packs, received_packs, price_per_pack), supplier_invoices(id)")
      .in("status", ["issued", "partially_received", "received", "closed"]).gte("order_date", istDate(-45)).order("order_date", { ascending: false }),
    sb.from("supplier_invoices").select("id, invoice_no, invoice_date, due_date, amount, received_value, difference, status, paid_on, suppliers(name), purchase_orders(po_no)")
      .order("invoice_date", { ascending: false }).limit(60),
    sb.rpc("procurement_recommendations", { p_branch: null }),
    sb.rpc("supplier_price_comparison", { p_product: null }),
    sb.rpc("procurement_spend", { p_from: from, p_to: to }),
    sb.from("suppliers").select("code, name, city, categories, payment_terms_days, rating").order("code"),
    sb.from("inventory_settings").select("allow_negative_stock, variance_threshold_pct, expiry_alert_days").maybeSingle(),
  ]);

  const requisitions = (reqs.data ?? []) as unknown as Req[];
  const pendingReq = requisitions.filter((r) => r.status === "submitted");
  const approvedReq = requisitions.filter((r) => r.status === "approved");
  const transfers = (trfs.data ?? []) as unknown as Trf[];
  const audits = (auds.data ?? []) as unknown as Aud[];
  const orders = (pos.data ?? []) as unknown as Po[];
  const open = orders.filter((o) => o.status === "issued" || o.status === "partially_received");
  const toInvoice = orders.filter((o) => o.status !== "issued" && o.supplier_invoices.length === 0);
  const invoices = (invs.data ?? []) as unknown as Inv[];
  const recommendations = (recs.data ?? []) as Recommendation[];
  const priceRows = (prices.data ?? []) as Price[];
  const spendRows = (spend.data ?? []) as Spend[];
  const cfg = settings.data as { allow_negative_stock: boolean; variance_threshold_pct: number; expiry_alert_days: number } | null;

  const outstanding = (o: Po) => o.purchase_order_lines.reduce((s, l) => s + (Number(l.packs) - Number(l.received_packs)) * Number(l.price_per_pack), 0);
  const unpaid = invoices.filter((i) => i.status !== "paid");
  const months = [...new Set(spendRows.map((s) => s.month))].sort().reverse();
  const comparisons = Object.values(priceRows.reduce<Record<string, Price[]>>((acc, p) => ((acc[p.product_id] ||= []).push(p), acc), {}))
    .filter((g) => g.length > 1);

  return (
    <AppShell ctx={ctx} title="Procurement" subtitle="OS 03 · Supply Chain · approvals, orders, receipts and supplier invoices">
      <section className="grid grid-cols-2 gap-3 lg:grid-cols-4">
        <StatCard label="Awaiting your approval" value={String(pendingReq.length + transfers.length + audits.length)} tone="gold"
          hint={`${pendingReq.length} requisitions · ${transfers.length} transfers · ${audits.length} counts`} />
        <StatCard label="Open purchase orders" value={String(open.length)} hint={`${formatINR(open.reduce((s, o) => s + outstanding(o), 0))} to arrive`} />
        <StatCard label="Supplier invoices unpaid" value={formatINR(unpaid.reduce((s, i) => s + Number(i.amount), 0))}
          hint={`${unpaid.filter((i) => i.status === "mismatch").length} with a difference`} />
        <StatCard label="Purchases, last 6 months" value={formatLakh(spendRows.reduce((s, r) => s + Number(r.ordered), 0))} />
      </section>

      <section id="approvals" className="card mt-6 p-5">
        <h2 className="mb-1 text-lg font-semibold">Approvals</h2>
        <p className="mb-4 text-xs text-charcoal/50">Blueprint flow: low stock → check other branches → transfer or requisition → your approval → purchase order → goods receipt → supplier invoice.</p>
        {pendingReq.length + transfers.length + audits.length === 0 && <p className="text-sm text-charcoal/60">Nothing waiting.</p>}
        <ul className="divide-y divide-black/5">
          {pendingReq.map((r) => {
            const est = r.purchase_requisition_lines.reduce((s, l) => s + Number(l.packs) * Number(l.est_price_per_pack ?? 0), 0);
            return (
              <li key={r.id} className="py-4">
                <p className="text-sm font-medium">Purchase requisition {r.requisition_no} · {r.branches.name}
                  <span className="ml-2 text-xs font-normal text-charcoal/50">{formatDate(r.requested_at)}{r.source === "recommendation" ? " · from a recommendation" : ""}{r.reason ? ` · ${r.reason}` : ""}</span></p>
                <ul className="mt-1 text-xs text-charcoal/70">
                  {r.purchase_requisition_lines.map((l, i) => (
                    <li key={i}>{l.products.name}: {fmtQty(l.packs)} {l.products.purchase_unit} × {formatINR(l.est_price_per_pack)} from {l.suppliers?.name ?? "—"}
                      {Number(l.available_elsewhere) > 0 && <span className="ml-1 text-gold">· {fmtQty(l.available_elsewhere, l.products.unit)} surplus at other branches — consider a transfer</span>}
                    </li>
                  ))}
                </ul>
                <ActionForm action={reviewRequisitionAction} className="mt-2 flex flex-wrap items-center gap-2">
                  <input type="hidden" name="id" value={r.id} /><input type="hidden" name="order" value="yes" />
                  <input name="note" maxLength={300} placeholder="Note (required to reject)" className="field min-w-56 flex-1 py-1 text-sm" />
                  <SubmitButton name="decision" value="approved" className="btn-approve py-1 text-xs">Approve & order ({formatINR(est)})</SubmitButton>
                  <SubmitButton name="decision" value="rejected" className="btn-reject py-1 text-xs">Reject</SubmitButton>
                </ActionForm>
              </li>
            );
          })}
          {transfers.map((t) => (
            <li key={t.id} className="py-4">
              <p className="text-sm font-medium">Stock transfer {t.transfer_no} · {t.from.name} → {t.to.name}
                <span className="ml-2 text-xs font-normal text-charcoal/50">{formatDate(t.requested_at)}{t.note ? ` · ${t.note}` : ""}</span></p>
              <p className="mt-1 text-xs text-charcoal/70">{t.stock_transfer_lines.map((l) => `${l.products.name} ${fmtQty(l.quantity, l.products.unit)}`).join(" · ")}</p>
              <ActionForm action={reviewTransferAction} className="mt-2 flex flex-wrap items-center gap-2">
                <input type="hidden" name="id" value={t.id} />
                <SubmitButton name="decision" value="approved" className="btn-approve py-1 text-xs">Approve transfer</SubmitButton>
                <SubmitButton name="decision" value="rejected" className="btn-reject py-1 text-xs">Reject</SubmitButton>
              </ActionForm>
            </li>
          ))}
          {audits.map((a) => {
            const diffs = a.stock_audit_lines.filter((l) => Number(l.counted_qty) !== Number(l.system_qty));
            const net = diffs.reduce((s, l) => s + (Number(l.counted_qty) - Number(l.system_qty)) * Number(l.unit_cost), 0);
            return (
              <li key={a.id} className="py-4">
                <p className="text-sm font-medium">Stock count {a.audit_no} · {a.branches.name} · {a.category ?? "whole store"}
                  <span className="ml-2 text-xs font-normal text-charcoal/50">{a.stock_audit_lines.length} products · {diffs.length} differences · net {formatINR(net)}</span></p>
                <p className="mt-1 text-xs text-charcoal/70">{diffs.slice(0, 8).map((l) => `${l.products.name}: counted ${fmtQty(l.counted_qty)} vs ${fmtQty(l.system_qty, l.products.unit)}`).join(" · ") || "No differences"}</p>
                <ActionForm action={auditAction} className="mt-2 flex flex-wrap items-center gap-2">
                  <input type="hidden" name="id" value={a.id} /><input type="hidden" name="step" value="review" />
                  <SubmitButton name="decision" value="approved" className="btn-approve py-1 text-xs">Approve & adjust stock</SubmitButton>
                  <SubmitButton name="decision" value="rejected" className="btn-reject py-1 text-xs">Reject (recount)</SubmitButton>
                </ActionForm>
              </li>
            );
          })}
        </ul>
      </section>

      {approvedReq.length > 0 && (
        <section className="card mt-6 p-5">
          <h2 className="mb-3 text-lg font-semibold">Approved, not yet ordered</h2>
          <ul className="divide-y divide-black/5">
            {approvedReq.map((r) => (
              <li key={r.id} className="flex flex-wrap items-center justify-between gap-2 py-3 text-sm">
                <span>{r.requisition_no} · {r.branches.name} · {r.purchase_requisition_lines.length} products</span>
                <ActionForm action={orderRequisitionAction}>
                  <input type="hidden" name="id" value={r.id} />
                  <SubmitButton className="btn-primary py-1 text-xs">Issue purchase orders</SubmitButton>
                </ActionForm>
              </li>
            ))}
          </ul>
          <p className="mt-2 text-xs text-charcoal/50">One order per supplier, at the cheapest listed price.</p>
        </section>
      )}

      <section className="card mt-6 p-5">
        <div className="mb-1 flex items-center justify-between">
          <h2 className="text-lg font-semibold">Recommendations ({recommendations.length})</h2>
          <a href="/api/inventory/export?report=recommendations" className="text-xs underline">Export CSV</a>
        </div>
        <p className="mb-3 text-xs text-charcoal/50">Transfers before purchases, reorder quantities, expiry and excess stock, unusual consumption and weak contribution. Each one only raises a request.</p>
        <Recommendations items={recommendations} limit={40} canAct />
      </section>

      <section className="card mt-6 p-5">
        <h2 className="mb-3 text-lg font-semibold">Purchase orders, last 45 days</h2>
        <DataTable head={["Order", "Branch · supplier", "Ordered", "Expected", "Total", "To arrive", "Status"]} rows={orders.map((o) => [
          o.po_no, `${o.branches.name} · ${o.suppliers.name}`, formatBusinessDate(o.order_date), o.expected_date ? formatBusinessDate(o.expected_date) : "—",
          formatINR(o.total), formatINR(outstanding(o)),
          <span key="s" className={`capitalize ${o.status === "issued" ? "text-gold" : ""}`}>{o.status.replace("_", " ")}</span>,
        ])} empty="No purchase orders." />
        <p className="mt-2 text-xs text-charcoal/50">Branch managers post goods receipts in <Link href="/manager/inventory?tab=receiving" className="underline">Inventory → Receiving</Link>.</p>
      </section>

      <section className="mt-6 grid gap-6 lg:grid-cols-2">
        <div className="card p-5">
          <h2 className="mb-1 text-lg font-semibold">Record a supplier invoice</h2>
          <p className="mb-3 text-xs text-charcoal/50">Matched against the order price × quantity actually received. A difference blocks payment.</p>
          {toInvoice.length === 0 ? <p className="text-sm text-charcoal/60">Every received order has an invoice.</p> : (
            <ActionForm action={supplierInvoiceAction} className="space-y-2">
              <select name="poId" required className="field">
                {toInvoice.map((o) => <option key={o.id} value={o.id}>{o.po_no} · {o.suppliers.name} · {o.branches.name}</option>)}
              </select>
              <div className="flex gap-2">
                <input name="invoiceNo" required maxLength={40} placeholder="Invoice no." className="field" />
                <input name="invoiceDate" type="date" required defaultValue={istDate()} className="field" />
              </div>
              <input name="amount" type="number" min={0} step="0.01" required placeholder="Invoice amount (₹)" className="field" />
              <SubmitButton>Match invoice</SubmitButton>
            </ActionForm>
          )}
        </div>
        <div className="card p-5">
          <h2 className="mb-3 text-lg font-semibold">Supplier invoices</h2>
          <DataTable left={2} head={["Invoice", "Supplier", "Due", "Amount", "Status"]} rows={invoices.slice(0, 15).map((i) => [
            `${i.invoice_no} · ${i.purchase_orders.po_no}`, i.suppliers.name, formatBusinessDate(i.due_date), formatINR(i.amount),
            i.status === "matched" ? (
              <ActionForm key="p" action={payInvoiceAction}><input type="hidden" name="id" value={i.id} />
                <SubmitButton className="btn-approve py-0.5 text-[11px]">Mark paid</SubmitButton></ActionForm>
            ) : i.status === "mismatch" ? <span key="m" className="text-rose">Differs by {formatINR(i.difference)}</span>
              : <span key="d" className="text-emerald">Paid {i.paid_on ? formatBusinessDate(i.paid_on) : ""}</span>,
          ])} empty="No supplier invoices yet." />
        </div>
      </section>

      <section className="mt-6 grid gap-6 lg:grid-cols-2">
        <div className="card p-5">
          <div className="mb-3 flex items-center justify-between">
            <h2 className="text-lg font-semibold">Procurement spend</h2>
            <a href={`/api/inventory/export?report=spend&from=${from}&to=${to}`} className="text-xs underline">Export CSV</a>
          </div>
          <DataTable head={["Month", "Suppliers", "Ordered", "Received", "Invoiced", "Unpaid"]} rows={months.map((m) => {
            const r = spendRows.filter((s) => s.month === m);
            const sum = (k: keyof Spend) => r.reduce((s, x) => s + Number(x[k]), 0);
            return [m, String(r.length), formatLakh(sum("ordered")), formatLakh(sum("received")), formatLakh(sum("invoiced")), formatINR(sum("outstanding"))];
          })} empty="No purchases in this period." />
        </div>
        <div className="card p-5">
          <div className="mb-3 flex items-center justify-between">
            <h2 className="text-lg font-semibold">Supplier price comparison</h2>
            <a href="/api/inventory/export?report=prices" className="text-xs underline">Export CSV</a>
          </div>
          <DataTable left={2} head={["Product", "Best price", "Alternative", "Premium"]} rows={comparisons.slice(0, 14).map((g) => {
            const [best, alt] = g;
            return [`${best.product}`, `${best.supplier.replace("Demo Supplier ", "S")} · ${formatINR(best.price_per_pack)} / ${best.purchase_unit} · ${best.lead_time_days}d`,
              `${formatINR(alt.price_per_pack)} · ${alt.lead_time_days}d`, `+${alt.premium_pct}%`];
          })} empty="No alternative suppliers listed." />
          <p className="mt-2 text-xs text-charcoal/45">{comparisons.length} products have more than one supplier. Supplier names are fictional.</p>
        </div>
      </section>

      <section className="mt-6 grid gap-6 lg:grid-cols-2">
        <div className="card p-5">
          <h2 className="mb-3 text-lg font-semibold">Suppliers ({(sups.data ?? []).length})</h2>
          <DataTable head={["Supplier", "Supplies", "Terms", "Rating"]} rows={((sups.data ?? []) as { name: string; categories: string[]; payment_terms_days: number; rating: number }[]).map((s) => [
            s.name, s.categories.join(", "), `${s.payment_terms_days} days`, String(s.rating),
          ])} empty="" />
        </div>
        <div className="card p-5">
          <h2 className="mb-1 text-lg font-semibold">Inventory policy</h2>
          <p className="mb-3 text-xs text-charcoal/50">Stock cannot go below zero unless you allow the exception here. Every change is logged.</p>
          <ActionForm action={settingsAction} className="space-y-3 text-sm">
            <label className="flex items-center gap-2">
              <input type="checkbox" name="allowNegative" defaultChecked={cfg?.allow_negative_stock ?? false} />
              Allow negative stock (exception policy — not recommended)
            </label>
            <label className="block">Flag consumption that differs from standard by more than
              <input name="threshold" type="number" min={0} max={100} step={1} defaultValue={cfg?.variance_threshold_pct ?? 15} className="field mt-1 w-28" /> %
            </label>
            <label className="block">Warn about expiry this many days ahead
              <input name="expiryDays" type="number" min={1} max={365} step={1} defaultValue={cfg?.expiry_alert_days ?? 60} className="field mt-1 w-28" />
            </label>
            <SubmitButton>Save policy</SubmitButton>
          </ActionForm>
        </div>
      </section>
    </AppShell>
  );
}
