import { AppShell } from "@/components/ui/AppShell";
import { ActionForm, SubmitButton } from "@/components/forms/ActionForm";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatBusinessDate, formatINR, istDate, istStartOfMonth } from "@/lib/format";
import { StatCard } from "@/components/ui/StatCard";
import { MilestoneNote } from "@/components/ui/ModulePage";
import { reviewDayEnd } from "./actions";

export const dynamic = "force-dynamic";

type Closing = {
  id: string; business_date: string; status: string;
  services_count: number; gross_amount: number; discount_amount: number; net_sales: number; invoiced_amount: number;
  cash_collected: number; upi_collected: number; card_collected: number; pending_verification: number;
  outstanding: number; exceptions_count: number; cash_counted: number | null; cash_variance: number | null;
  manager_note: string | null; owner_note: string | null; submitted_at: string | null;
  branches: { code: string; name: string } | null;
  submitter: { full_name: string } | null;
};

const FIELDS = "id, business_date, status, services_count, gross_amount, discount_amount, net_sales, invoiced_amount, cash_collected, upi_collected, card_collected, pending_verification, outstanding, exceptions_count, cash_counted, cash_variance, manager_note, owner_note, submitted_at, branches(code, name), submitter:profiles!daily_closings_submitted_by_fkey(full_name)";

export default async function OwnerFinancePage() {
  const ctx = await requireRole("owner");
  const supabase = await createClient();

  const [{ data: waitingData }, { data: recentData }, { data: collectData }] = await Promise.all([
    supabase.from("daily_closings").select(FIELDS).eq("status", "submitted").order("business_date"),
    supabase.from("daily_closings").select(FIELDS).neq("status", "submitted").order("reviewed_at", { ascending: false, nullsFirst: false }).limit(12),
    supabase.rpc("collections_summary", { p_from: istStartOfMonth().slice(0, 10), p_to: istDate() }),
  ]);
  const col = (collectData ?? []) as { method: string; status: string; amount: number; payments: number }[];
  const sum = (f: (c: (typeof col)[number]) => boolean) => col.filter(f).reduce((s, c) => s + Number(c.amount), 0);
  const online = sum((c) => c.method !== "cash");
  const onlineVerified = sum((c) => c.method !== "cash" && c.status === "verified");
  const waiting = (waitingData ?? []) as unknown as Closing[];
  const recent = (recentData ?? []) as unknown as Closing[];

  const cell = (label: string, value: string, warn = false) => (
    <div className="rounded-lg bg-ivory px-3 py-2">
      <p className="text-[11px] uppercase tracking-wide text-charcoal/50">{label}</p>
      <p className={`tabular-nums font-medium ${warn ? "text-rose" : ""}`}>{value}</p>
    </div>
  );

  return (
    <AppShell ctx={ctx} title="Finance & day-end approvals" subtitle="OS 02 · Financial Control · month to date">
      <section className="mb-6 grid grid-cols-2 gap-3 lg:grid-cols-4">
        <StatCard label="Cash collected" value={formatINR(sum((c) => c.method === "cash" && c.status !== "exception"))} />
        <StatCard label="UPI collected" value={formatINR(sum((c) => c.method === "upi" && c.status !== "exception"))} tone="emerald" />
        <StatCard label="Card collected" value={formatINR(sum((c) => c.method === "card" && c.status !== "exception"))} />
        <StatCard label="Payment verification rate" value={`${online ? ((onlineVerified / online) * 100).toFixed(1) : "0.0"}%`}
          hint={`${formatINR(sum((c) => c.status === "pending"))} pending · ${formatINR(sum((c) => c.status === "exception"))} exceptions`} tone="gold" />
      </section>

      <h2 className="mb-3 text-lg font-semibold">Day-ends waiting for approval</h2>
      <p className="mb-3 text-xs text-charcoal/50">Approving a day locks its services, invoices and payments.</p>
      {waiting.length === 0 ? (
        <div className="card p-6 text-sm text-charcoal/60">No day-end reports are waiting for you.</div>
      ) : (
        <ul className="space-y-5">
          {waiting.map((c) => {
            const variance = Number(c.cash_variance ?? 0);
            return (
              <li key={c.id} className="card p-5">
                <div className="mb-3 flex flex-wrap items-baseline justify-between gap-2">
                  <h2 className="text-lg font-semibold">
                    {c.branches?.name} <span className="text-sm font-normal text-charcoal/50">· {formatBusinessDate(c.business_date)}</span>
                  </h2>
                  <p className="text-xs text-charcoal/50">Submitted by {c.submitter?.full_name ?? "manager"}</p>
                </div>
                <div className="grid grid-cols-2 gap-2 text-sm sm:grid-cols-4">
                  {cell("Net sales", formatINR(c.net_sales))}
                  {cell("Services", String(c.services_count))}
                  {cell("Discounts", formatINR(c.discount_amount))}
                  {cell("Outstanding", formatINR(c.outstanding), Number(c.outstanding) > 0)}
                  {cell("Cash (system)", formatINR(c.cash_collected))}
                  {cell("Cash counted", formatINR(c.cash_counted))}
                  {cell("Cash variance", formatINR(variance), variance !== 0)}
                  {cell("UPI + card", formatINR(Number(c.upi_collected) + Number(c.card_collected)))}
                  {cell("Unverified UPI/card", formatINR(c.pending_verification), Number(c.pending_verification) > 0)}
                  {cell("Payment exceptions", String(c.exceptions_count), Number(c.exceptions_count) > 0)}
                </div>
                {c.manager_note && <p className="mt-3 text-sm"><span className="text-charcoal/50">Manager:</span> {c.manager_note}</p>}
                <ActionForm action={reviewDayEnd} className="mt-4 flex flex-wrap items-end gap-2">
                  <input type="hidden" name="closingId" value={c.id} />
                  <input name="note" maxLength={500} placeholder="Note (required to return)" className="field min-w-56 flex-1 py-1.5 text-sm" />
                  <SubmitButton name="decision" value="approved" className="btn-approve py-1.5">Approve & lock</SubmitButton>
                  <SubmitButton name="decision" value="returned" className="btn-reject py-1.5">Return for correction</SubmitButton>
                </ActionForm>
              </li>
            );
          })}
        </ul>
      )}

      <section className="card mt-6 p-5">
        <h2 className="mb-3 text-lg font-semibold">Recently reviewed</h2>
        <table className="w-full text-sm">
          <thead className="text-left text-xs uppercase tracking-wide text-charcoal/50">
            <tr><th className="py-2">Branch</th><th className="py-2">Date</th><th className="py-2 text-right">Net sales</th><th className="py-2 text-right">Cash variance</th><th className="py-2 text-right">Status</th></tr>
          </thead>
          <tbody className="divide-y divide-black/5">
            {recent.map((c) => (
              <tr key={c.id}>
                <td className="py-2">{c.branches?.name}</td>
                <td className="py-2">{formatBusinessDate(c.business_date)}</td>
                <td className="py-2 text-right tabular-nums">{formatINR(c.net_sales)}</td>
                <td className={`py-2 text-right tabular-nums ${Number(c.cash_variance) !== 0 ? "text-rose" : ""}`}>{formatINR(c.cash_variance)}</td>
                <td className="py-2 text-right capitalize">{c.status}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </section>
      <MilestoneNote href="/owner/finance/payment-matching" />
    </AppShell>
  );
}
