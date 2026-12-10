import { AppShell } from "@/components/ui/AppShell";
import { BranchSwitcher } from "@/components/ui/BranchSwitcher";
import { StatCard } from "@/components/ui/StatCard";
import { ActionForm, SubmitButton } from "@/components/forms/ActionForm";
import { requireRole } from "@/lib/auth/context";
import { pickBranch } from "@/lib/branch";
import { createClient } from "@/lib/supabase/server";
import { formatBusinessDate, formatINR, formatTime, istDate } from "@/lib/format";
import { createInvoice, recordPayment, verifyPayment } from "./actions";
import { redeemMembershipAction } from "@/lib/memberships/actions";

export const dynamic = "force-dynamic";

type Unbilled = {
  id: string;
  approved_amount: number;
  proposed_amount: number;
  performed_at: string;
  services: { name: string } | null;
  customers: { id: string; full_name: string; phone: string } | null;
  employees: { first_name: string; last_name: string } | null;
  invoice_items: { id: string } | { id: string }[] | null;
};

type OpenInvoice = {
  id: string;
  customer_id: string;
  invoice_no: string;
  business_date: string;
  total: number;
  paid_amount: number;
  status: string;
  customers: { full_name: string; phone: string } | null;
  invoice_items: { description: string; amount: number; service_entries: { services: { is_chemical: boolean } | null } | null }[];
};

type PendingPayment = {
  id: string;
  method: string;
  amount: number;
  reference: string | null;
  business_date: string;
  received_at: string;
  invoices: { invoice_no: string; customers: { full_name: string } | null } | null;
  sale: { membership_no: string; customers: { full_name: string } | null } | null;
};

type TodayPayment = { method: string; amount: number; status: string };

const isBilled = (x: Unbilled["invoice_items"]) => (Array.isArray(x) ? x.length > 0 : !!x);

function istDay(iso: string) {
  return new Intl.DateTimeFormat("en-CA", { timeZone: "Asia/Kolkata" }).format(new Date(iso));
}

export default async function BillingPage({ searchParams }: { searchParams: Promise<{ branch?: string }> }) {
  const ctx = await requireRole("manager", "owner");
  const { branch: code } = await searchParams;
  const branch = pickBranch(ctx, code);
  if (!branch) {
    return (
      <AppShell ctx={ctx} title="Billing">
        <div className="card p-6 text-sm">No branch is assigned to your login.</div>
      </AppShell>
    );
  }

  const supabase = await createClient();
  const today = istDate();
  const since = `${istDate(-7)}T00:00:00+05:30`;

  const [{ data: entryData }, { data: invoiceData }, { data: pendingData }, { data: todayData }] = await Promise.all([
    supabase
      .from("service_entries")
      .select("id, approved_amount, proposed_amount, performed_at, services(name), customers(id, full_name, phone), employees(first_name, last_name), invoice_items(id)")
      .eq("branch_id", branch.id)
      .eq("status", "approved")
      .gte("performed_at", since)
      .order("performed_at"),
    supabase
      .from("invoices")
      .select("id, customer_id, invoice_no, business_date, total, paid_amount, status, customers(full_name, phone), invoice_items(description, amount, service_entries(services(is_chemical))))")
      .eq("branch_id", branch.id)
      .in("status", ["unpaid", "partially_paid"])
      .order("business_date", { ascending: false })
      .order("invoice_no")
      .limit(50),
    supabase
      .from("payments")
      .select("id, method, amount, reference, business_date, received_at, invoices(invoice_no, customers(full_name)), sale:customer_memberships!payments_membership_sale_id_fkey(membership_no, customers(full_name))")
      .eq("branch_id", branch.id)
      .eq("status", "pending")
      .order("received_at")
      .limit(100),
    supabase.from("payments").select("method, amount, status").eq("branch_id", branch.id).eq("business_date", today),
  ]);

  // Group unbilled services by customer and day: one invoice per customer visit
  const unbilled = ((entryData ?? []) as unknown as Unbilled[]).filter((e) => !isBilled(e.invoice_items));
  const groups = new Map<string, { customer: Unbilled["customers"]; day: string; entries: Unbilled[] }>();
  for (const e of unbilled) {
    const day = istDay(e.performed_at);
    const key = `${e.customers?.id}|${day}`;
    const g = groups.get(key) ?? { customer: e.customers, day, entries: [] };
    g.entries.push(e);
    groups.set(key, g);
  }

  const invoices = (invoiceData ?? []) as unknown as OpenInvoice[];
  const custIds = [...new Set(invoices.map((i) => i.customer_id))];
  const { data: memData } = custIds.length
    ? await supabase.from("customer_memberships").select("id, customer_id, membership_no, entitlement, redeemed, expires_on, membership_plans(name, covers_chemical)")
        .in("customer_id", custIds).eq("status", "active").gte("expires_on", today)
    : { data: [] };
  const memberships = ((memData ?? []) as unknown as { id: string; customer_id: string; membership_no: string; entitlement: number; redeemed: number;
    expires_on: string; membership_plans: { name: string; covers_chemical: boolean } | null }[]).filter((m) => Number(m.entitlement) > Number(m.redeemed));
  const pending = (pendingData ?? []) as unknown as PendingPayment[];
  const todayPayments = ((todayData ?? []) as TodayPayment[]).filter((p) => p.status !== "exception");
  const sumBy = (m: string) => todayPayments.filter((p) => p.method === m).reduce((s, p) => s + Number(p.amount), 0);

  return (
    <AppShell ctx={ctx} title="Billing & payments" subtitle={`${branch.name} · ${branch.code}`}>
      <BranchSwitcher branches={ctx.branches} current={branch} basePath="/manager/billing" />

      <section className="grid grid-cols-2 gap-3 lg:grid-cols-4">
        <StatCard label="Cash today" value={formatINR(sumBy("cash"))} />
        <StatCard label="UPI today" value={formatINR(sumBy("upi"))} tone="emerald" />
        <StatCard label="Card today" value={formatINR(sumBy("card"))} />
        <StatCard label="Awaiting verification" value={String(pending.length)}
          hint={formatINR(pending.reduce((s, p) => s + Number(p.amount), 0))} tone="gold" />
      </section>

      {/* 1. Ready to bill */}
      <section className="card mt-6 p-5">
        <h2 className="text-lg font-semibold">1 · Ready to bill</h2>
        <p className="mb-4 text-xs text-charcoal/50">Approved services not yet on an invoice. One invoice per customer visit.</p>
        {groups.size === 0 ? (
          <p className="text-sm text-charcoal/60">Nothing to bill. Approve services on the Approvals page first.</p>
        ) : (
          <ul className="grid gap-4 md:grid-cols-2">
            {[...groups.values()].map((g) => {
              const total = g.entries.reduce((s, e) => s + Number(e.approved_amount), 0);
              return (
                <li key={`${g.customer?.id}-${g.day}`} className="rounded-xl border border-black/5 p-3">
                  <ActionForm action={createInvoice}>
                    <div className="mb-2 flex items-baseline justify-between gap-2">
                      <p className="font-medium">{g.customer?.full_name}</p>
                      <p className="text-xs text-charcoal/50">{g.customer?.phone} · {formatBusinessDate(g.day)}</p>
                    </div>
                    <ul className="mb-3 space-y-1 text-sm">
                      {g.entries.map((e) => (
                        <li key={e.id}>
                          <label className="flex items-center justify-between gap-2">
                            <span className="flex items-center gap-2">
                              <input type="checkbox" name="entryId" value={e.id} defaultChecked className="accent-charcoal" />
                              {e.services?.name}
                              <span className="text-xs text-charcoal/40">by {e.employees?.first_name}</span>
                            </span>
                            <span className="tabular-nums">
                              {Number(e.approved_amount) < Number(e.proposed_amount) && (
                                <s className="mr-1 text-xs text-charcoal/40">{formatINR(e.proposed_amount)}</s>
                              )}
                              {formatINR(e.approved_amount)}
                            </span>
                          </label>
                        </li>
                      ))}
                    </ul>
                    <div className="flex items-center justify-between">
                      <span className="text-sm font-semibold tabular-nums">{formatINR(total)}</span>
                      <SubmitButton>Raise invoice</SubmitButton>
                    </div>
                  </ActionForm>
                </li>
              );
            })}
          </ul>
        )}
      </section>

      {/* 2. Collect payment */}
      <section className="card mt-6 p-5">
        <h2 className="text-lg font-semibold">2 · Collect payment</h2>
        <p className="mb-4 text-xs text-charcoal/50">
          Split payments are fine: record each part separately. UPI and card need the UTR / RRN from the payment
          confirmation; a reference can only be used once.
        </p>
        {invoices.length === 0 ? (
          <p className="text-sm text-charcoal/60">No unpaid invoices.</p>
        ) : (
          <ul className="space-y-4">
            {invoices.map((inv) => {
              const due = Number(inv.total) - Number(inv.paid_amount);
              return (
                <li key={inv.id} className="rounded-xl border border-black/5 p-3">
                  <div className="mb-2 flex flex-wrap items-baseline justify-between gap-2 text-sm">
                    <p>
                      <span className="font-medium">{inv.invoice_no}</span>
                      <span className="text-charcoal/50"> · {inv.customers?.full_name} · {formatBusinessDate(inv.business_date)}</span>
                    </p>
                    <p className="tabular-nums">
                      Total {formatINR(inv.total)}
                      {Number(inv.paid_amount) > 0 && <span className="text-charcoal/50"> · paid {formatINR(inv.paid_amount)}</span>}
                      <span className="ml-2 font-semibold">Due {formatINR(due)}</span>
                    </p>
                  </div>
                  <p className="mb-2 text-xs text-charcoal/50">{inv.invoice_items.map((i) => i.description).join(", ")}</p>
                  <ActionForm action={recordPayment} className="flex flex-wrap items-end gap-2">
                    <input type="hidden" name="invoiceId" value={inv.id} />
                    <label className="text-xs">
                      <span className="mb-1 block text-charcoal/50">Method</span>
                      <select name="method" defaultValue="upi" className="field w-28 py-1.5 text-sm">
                        <option value="upi">UPI</option>
                        <option value="cash">Cash</option>
                        <option value="card">Card</option>
                      </select>
                    </label>
                    <label className="text-xs">
                      <span className="mb-1 block text-charcoal/50">Amount ₹</span>
                      <input name="amount" type="number" min={1} step="0.01" defaultValue={due} className="field w-28 py-1.5 text-sm" />
                    </label>
                    <label className="min-w-44 flex-1 text-xs">
                      <span className="mb-1 block text-charcoal/50">UTR / RRN (UPI & card)</span>
                      <input name="reference" maxLength={40} placeholder="e.g. 412345678901" className="field py-1.5 text-sm" />
                    </label>
                    <SubmitButton className="btn-approve py-1.5">Record payment</SubmitButton>
                  </ActionForm>
                  {memberships.filter((m) => m.customer_id === inv.customer_id).map((m) => {
                    const left = Number(m.entitlement) - Number(m.redeemed);
                    const chem = inv.invoice_items.filter((i) => i.service_entries?.services?.is_chemical).reduce((t, i) => t + Number(i.amount), 0);
                    const room = m.membership_plans?.covers_chemical ? due : Math.max(0, Math.min(due, Number(inv.total) - chem - Number(inv.paid_amount)));
                    if (room <= 0) {
                      return (
                        <p key={m.id} className="mt-2 rounded-lg bg-black/[0.03] px-2 py-1.5 text-xs text-charcoal/60">
                          {m.membership_plans?.name} membership {m.membership_no} ({formatINR(left)} left) does not cover colour and chemical treatments — only VIP does.
                        </p>
                      );
                    }
                    return (
                      <ActionForm key={m.id} action={redeemMembershipAction} className="mt-2 flex flex-wrap items-end gap-2 rounded-lg bg-gold-soft/50 px-2 py-1.5">
                        <input type="hidden" name="invoiceId" value={inv.id} />
                        <input type="hidden" name="membership" value={m.id} />
                        <span className="text-xs">{m.membership_plans?.name} membership {m.membership_no}: <strong>{formatINR(left)}</strong> left · valid till {formatBusinessDate(m.expires_on)}</span>
                        <input name="amount" type="number" min={1} step="0.01" defaultValue={Math.min(room, left)} className="field w-28 py-1 text-sm" />
                        {!m.membership_plans?.covers_chemical && chem > 0 && <span className="text-xs text-charcoal/50">colour / chemical part ({formatINR(chem)}) needs another payment</span>}
                        <SubmitButton className="btn border border-black/10 py-1 text-xs">Pay from membership</SubmitButton>
                      </ActionForm>
                    );
                  })}
                </li>
              );
            })}
          </ul>
        )}
      </section>

      {/* 3. Verify */}
      <section className="card mt-6 p-5">
        <h2 className="text-lg font-semibold">3 · Verify UPI & card payments</h2>
        <p className="mb-4 text-xs text-charcoal/50">
          Check each reference against the bank or merchant confirmation. Mark an exception if the money has not arrived;
          that puts the amount back as due on the invoice. Gmail-based matching replaces this step in Phase 3.
        </p>
        {pending.length === 0 ? (
          <p className="text-sm text-charcoal/60">Everything is verified.</p>
        ) : (
          <ul className="divide-y divide-black/5">
            {pending.map((p) => (
              <li key={p.id} className="py-3">
                <ActionForm action={verifyPayment} className="flex flex-wrap items-end gap-2">
                  <input type="hidden" name="paymentId" value={p.id} />
                  <div className="min-w-56 flex-1 text-sm">
                    <p>
                      <span className="font-medium">{p.method.toUpperCase()} {formatINR(p.amount)}</span>
                      <span className="ml-2 font-mono text-xs">{p.reference}</span>
                    </p>
                    <p className="text-xs text-charcoal/50">
                      {p.invoices ? `${p.invoices.invoice_no} · ${p.invoices.customers?.full_name}` : `Membership ${p.sale?.membership_no} · ${p.sale?.customers?.full_name}`} · {formatBusinessDate(p.business_date)}, {formatTime(p.received_at)}
                    </p>
                  </div>
                  <input name="note" maxLength={300} placeholder="Note (required for exception)" className="field w-56 py-1.5 text-sm" />
                  <SubmitButton name="decision" value="verified" className="btn-approve py-1.5">Verified</SubmitButton>
                  <SubmitButton name="decision" value="exception" className="btn-reject py-1.5">Exception</SubmitButton>
                </ActionForm>
              </li>
            ))}
          </ul>
        )}
      </section>
    </AppShell>
  );
}
