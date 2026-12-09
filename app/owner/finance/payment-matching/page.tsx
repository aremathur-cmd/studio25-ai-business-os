import Link from "next/link";
import { AppShell } from "@/components/ui/AppShell";
import { StatCard } from "@/components/ui/StatCard";
import { ActionForm, SubmitButton } from "@/components/forms/ActionForm";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatBusinessDate, formatDate, formatINR } from "@/lib/format";
import {
  importStatementAction, rematchAction, resolveEvidenceAction, saveFinanceSettingsAction, verifyMatchedAction,
} from "@/lib/accounting/actions";

export const dynamic = "force-dynamic";

type Summary = {
  pending_total: number; pending_matched: number; pending_matched_amount: number; digital_30: number;
  email_matched_30: number; bank_reconciled_30: number; evidence: Record<string, number>;
  last_email_at: string | null; last_statement_at: string | null; trusted_senders: string[] | null; match_window_days: number | null;
};
type Pay = {
  id: string; method: string; amount: number; reference: string | null; business_date: string; status: string; match_status: string;
  branches: { name: string } | null; invoices: { invoice_no: string } | null;
};
type Ev = {
  id: string; source: string; sender: string | null; subject: string | null; txn_date: string; amount: number; reference: string | null;
  channel: string; payer: string | null; excerpt: string | null; status: string; reason: string | null; payment_id: string | null; created_at: string;
  payments: { reference: string | null; amount: number; business_date: string; status: string } | null;
};

const MATCH_LABEL: Record<string, string> = { unmatched: "No bank message yet", email_matched: "Email matched", bank_reconciled: "Bank reconciled" };
const EV_TONE: Record<string, string> = {
  matched: "bg-emerald/10 text-emerald", exception: "bg-rose/10 text-rose", duplicate: "bg-gold-soft text-[#7a6440]",
  unmatched: "bg-black/5 text-charcoal/70", ignored: "bg-black/5 text-charcoal/40",
};
const daysApart = (a: string, b: string) => Math.abs((Date.parse(a) - Date.parse(b)) / 86400000);

export default async function PaymentMatchingPage({ searchParams }: { searchParams: Promise<{ tab?: string; show?: string }> }) {
  const ctx = await requireRole("owner", "accountant");
  const owner = ctx.role === "owner";
  const q = await searchParams;
  const tab = ["messages", "statement", "setup"].includes(q.tab ?? "") ? q.tab! : "payments";
  const show = ["matched", "ignored", "all"].includes(q.show ?? "") ? q.show! : "open";
  const sb = await createClient();

  const { data: sum, error } = await sb.rpc("payment_matching_summary");
  const s = sum as Summary | null;

  let pays: Pay[] = [];
  let evs: Ev[] = [];
  let candidates: Pay[] = [];
  if (tab === "payments") {
    const { data } = await sb.from("payments")
      .select("id, method, amount, reference, business_date, status, match_status, branches(name), invoices(invoice_no)")
      .in("method", ["upi", "card"]).eq("status", "pending").order("business_date", { ascending: false }).limit(200);
    pays = (data ?? []) as unknown as Pay[];
  }
  if (tab === "messages") {
    let qb = sb.from("payment_evidence")
      .select("id, source, sender, subject, txn_date, amount, reference, channel, payer, excerpt, status, reason, payment_id, created_at, payments(reference, amount, business_date, status)")
      .order("created_at", { ascending: false }).limit(150);
    if (show === "open") qb = qb.in("status", ["unmatched", "exception"]);
    else if (show === "matched") qb = qb.in("status", ["matched", "duplicate"]);
    else if (show === "ignored") qb = qb.eq("status", "ignored");
    const { data } = await qb;
    evs = (data ?? []) as unknown as Ev[];
    const open = evs.filter((e) => e.status === "unmatched" || e.status === "exception");
    if (open.length) {
      const dates = open.map((e) => e.txn_date).sort();
      const lo = new Date(Date.parse(dates[0]) - 7 * 86400000).toISOString().slice(0, 10);
      const hi = new Date(Date.parse(dates[dates.length - 1]) + 7 * 86400000).toISOString().slice(0, 10);
      const { data: c } = await sb.from("payments")
        .select("id, method, amount, reference, business_date, status, match_status, branches(name), invoices(invoice_no)")
        .in("method", ["upi", "card"]).eq("match_status", "unmatched").neq("status", "exception")
        .gte("business_date", lo).lte("business_date", hi).limit(500);
      candidates = (c ?? []) as unknown as Pay[];
    }
  }

  const tabLink = (t: string, label: string) => (
    <Link scroll={false} href={`/owner/finance/payment-matching${t === "payments" ? "" : `?tab=${t}`}`}
      className={`rounded-full px-3 py-1.5 text-sm ${tab === t ? "bg-charcoal text-white" : "border border-black/10"}`}>{label}</Link>
  );
  const openCount = (s?.evidence?.unmatched ?? 0) + (s?.evidence?.exception ?? 0);
  const matchedPending = pays.filter((p) => p.match_status !== "unmatched");

  return (
    <AppShell ctx={ctx} title="Payment matching" subtitle="OS 02 · Financial Control · bank messages matched to UPI and card payments">
      {error && <p className="card mb-4 p-4 text-sm text-rose">{error.message}</p>}
      {s && (
        <section className="mb-5 grid grid-cols-2 gap-3 lg:grid-cols-4">
          <StatCard label="UPI / card awaiting verification" value={String(s.pending_total)} tone={s.pending_total ? "gold" : "default"}
            hint={`${s.pending_matched} already matched to a bank message`} />
          <StatCard label="Matched and ready to verify" value={formatINR(s.pending_matched_amount)} tone={s.pending_matched ? "emerald" : "default"} />
          <StatCard label="Matched, last 30 days" value={s.digital_30 ? `${Math.round((s.email_matched_30 / s.digital_30) * 100)}%` : "—"}
            hint={`${s.email_matched_30} of ${s.digital_30} UPI / card payments · ${s.bank_reconciled_30} bank reconciled`} />
          <StatCard label="Messages needing a look" value={String(openCount)} tone={openCount ? "gold" : "default"}
            hint={s.last_email_at ? `Last email ${formatDate(s.last_email_at)}` : "No bank emails received yet"} />
        </section>
      )}

      <div className="mb-4 flex flex-wrap gap-2">
        {tabLink("payments", "Payments to verify")}
        {tabLink("messages", `Bank messages${openCount ? ` (${openCount})` : ""}`)}
        {tabLink("statement", "Import bank statement")}
        {tabLink("setup", "Setup")}
      </div>

      {tab === "payments" && (
        <section className="card p-5">
          <div className="mb-3 flex flex-wrap items-start justify-between gap-3">
            <div>
              <h2 className="font-semibold">UPI and card payments not yet verified</h2>
              <p className="text-xs text-charcoal/50">A payment is matched when a trusted bank message has the same UTR / RRN, the same amount and a date within {s?.match_window_days ?? 3} days. A matched email is supporting evidence; you still verify.</p>
            </div>
            <ActionForm action={verifyMatchedAction}>
              <SubmitButton className={matchedPending.length ? "btn-primary text-xs" : "btn border border-black/10 text-xs"}>
                Verify all matched ({matchedPending.length})
              </SubmitButton>
            </ActionForm>
          </div>
          <div className="overflow-x-auto">
            <table className="w-full text-sm">
              <thead className="text-left text-xs text-charcoal/50">
                <tr><th className="py-2">Date</th><th>Branch</th><th>Bill</th><th>Method</th><th>UTR / RRN</th><th className="text-right">Amount</th><th>Bank message</th></tr>
              </thead>
              <tbody>
                {pays.length === 0 && <tr><td colSpan={7} className="py-6 text-center text-xs text-charcoal/50">Nothing waiting. Every UPI and card payment is verified.</td></tr>}
                {pays.map((p) => (
                  <tr key={p.id} className="border-t border-black/5">
                    <td className="py-2">{formatBusinessDate(p.business_date)}</td>
                    <td>{p.branches?.name}</td>
                    <td className="text-xs">{p.invoices?.invoice_no}</td>
                    <td className="uppercase text-xs">{p.method}</td>
                    <td className="font-mono text-xs">{p.reference}</td>
                    <td className="text-right">{formatINR(p.amount)}</td>
                    <td><span className={`rounded-full px-2 py-0.5 text-xs ${p.match_status === "unmatched" ? "bg-black/5 text-charcoal/60" : "bg-emerald/10 text-emerald"}`}>{MATCH_LABEL[p.match_status]}</span></td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <p className="mt-3 text-xs text-charcoal/50">Payments with a problem are marked as exceptions on <Link className="underline" href="/owner/finance">Finance &amp; day-end approvals</Link>.</p>
        </section>
      )}

      {tab === "messages" && (
        <section className="card p-5">
          <div className="mb-3 flex flex-wrap items-center gap-2 text-xs">
            {([["open", "Needs a look"], ["matched", "Matched"], ["ignored", "Ignored"], ["all", "All"]] as const).map(([k, l]) => (
              <Link scroll={false} key={k} href={`/owner/finance/payment-matching?tab=messages${k === "open" ? "" : `&show=${k}`}`}
                className={`rounded-full px-2.5 py-1 ${show === k ? "bg-charcoal text-white" : "border border-black/10"}`}>{l}</Link>
            ))}
            <ActionForm action={rematchAction} className="ml-auto">
              <SubmitButton className="btn border border-black/10 text-xs">Try matching again</SubmitButton>
            </ActionForm>
          </div>
          {evs.length === 0 && <p className="py-6 text-center text-xs text-charcoal/50">No messages here.</p>}
          <ul className="divide-y divide-black/5">
            {evs.map((e) => {
              const open = e.status === "unmatched" || e.status === "exception";
              const cands = open ? candidates.filter((p) => Number(p.amount) === Number(e.amount) && daysApart(p.business_date, e.txn_date) <= 7).slice(0, 8) : [];
              return (
                <li key={e.id} className="py-3">
                  <div className="flex flex-wrap items-baseline gap-x-3 gap-y-1">
                    <span className={`rounded-full px-2 py-0.5 text-xs ${EV_TONE[e.status]}`}>{e.status}</span>
                    <span className="font-medium">{formatINR(e.amount)}</span>
                    <span className="text-xs text-charcoal/60">{formatBusinessDate(e.txn_date)} · {e.source === "gmail" ? "Email" : "Statement"} · {e.channel.toUpperCase()}</span>
                    <span className="font-mono text-xs">{e.reference ?? "no UTR / RRN"}</span>
                    {e.payer && <span className="text-xs text-charcoal/60">from {e.payer}</span>}
                  </div>
                  {e.reason && <p className="mt-1 text-xs text-charcoal/70">{e.reason}</p>}
                  {(e.subject || e.sender) && <p className="mt-1 text-xs text-charcoal/50">{e.sender}{e.subject ? ` — ${e.subject}` : ""}</p>}
                  {e.excerpt && <p className="mt-1 text-xs text-charcoal/40">{e.excerpt}</p>}
                  {e.payments && <p className="mt-1 text-xs text-charcoal/60">Payment: {formatINR(e.payments.amount)} on {formatBusinessDate(e.payments.business_date)} · {e.payments.reference} · {e.payments.status}</p>}
                  {open && (
                    <div className="mt-2 flex flex-wrap items-end gap-2">
                      {cands.length > 0 && (
                        <ActionForm action={resolveEvidenceAction} className="flex flex-wrap items-end gap-2">
                          <input type="hidden" name="id" value={e.id} />
                          <input type="hidden" name="action" value="link" />
                          <select name="payment" className="field w-auto text-xs" required>
                            {cands.map((p) => <option key={p.id} value={p.id}>{formatBusinessDate(p.business_date)} · {p.branches?.name} · {p.invoices?.invoice_no} · {p.reference}</option>)}
                          </select>
                          <input name="note" placeholder="Why (e.g. UTR typed wrong)" className="field w-56 text-xs" required />
                          <SubmitButton className="btn border border-black/10 text-xs">Link</SubmitButton>
                        </ActionForm>
                      )}
                      <ActionForm action={resolveEvidenceAction} className="flex items-end gap-2">
                        <input type="hidden" name="id" value={e.id} />
                        <input type="hidden" name="action" value="ignore" />
                        <input name="note" placeholder="Reason (optional)" className="field w-44 text-xs" />
                        <SubmitButton className="btn border border-black/10 text-xs">Not a customer payment</SubmitButton>
                      </ActionForm>
                      <ActionForm action={resolveEvidenceAction}>
                        <input type="hidden" name="id" value={e.id} />
                        <input type="hidden" name="action" value="retry" />
                        <SubmitButton className="btn border border-black/10 text-xs">Retry</SubmitButton>
                      </ActionForm>
                    </div>
                  )}
                  {e.status === "matched" && (
                    <ActionForm action={resolveEvidenceAction} className="mt-2 flex items-end gap-2">
                      <input type="hidden" name="id" value={e.id} />
                      <input type="hidden" name="action" value="unlink" />
                      <input name="note" placeholder="Reason" className="field w-44 text-xs" />
                      <SubmitButton className="btn border border-black/10 text-xs">Unlink</SubmitButton>
                    </ActionForm>
                  )}
                </li>
              );
            })}
          </ul>
        </section>
      )}

      {tab === "statement" && (
        <section className="card max-w-3xl p-5">
          <h2 className="font-semibold">Import a bank statement</h2>
          <p className="mb-4 text-xs text-charcoal/50">
            Download the statement from net banking as CSV (or copy the table from Excel and paste it). Only credit lines are read; debits and the
            account details above the table are ignored. A line whose UTR / RRN matches a payment marks it <strong>bank reconciled</strong> — the
            strongest proof. Importing the same statement twice adds nothing.
          </p>
          <ActionForm action={importStatementAction} className="space-y-3">
            <input type="file" name="file" accept=".csv,.txt,.tsv,text/csv" className="block text-sm" />
            <textarea name="paste" rows={6} className="field font-mono text-xs" placeholder={"…or paste here, e.g.\nDate,Narration,Chq./Ref.No.,Withdrawal Amt.,Deposit Amt.\n09/12/26,UPI-NEHA-434512345678,0000434512345678,,1250.00"} />
            <SubmitButton>Import</SubmitButton>
          </ActionForm>
          {s?.last_statement_at && <p className="mt-3 text-xs text-charcoal/50">Last import {formatDate(s.last_statement_at)}.</p>}
          <p className="mt-3 text-xs text-charcoal/50">Card settlements usually reach the bank as one total per day, net of charges, so card payments are matched from the gateway&apos;s emails rather than the statement.</p>
        </section>
      )}

      {tab === "setup" && (
        <section className="grid gap-5 lg:grid-cols-2">
          <div className="card p-5">
            <h2 className="font-semibold">Trusted senders</h2>
            <p className="mb-3 text-xs text-charcoal/50">Only emails from these addresses or domains can match a payment. Anything else is kept as an exception, so a forged email can never mark a payment as paid.</p>
            {owner ? (
              <ActionForm action={saveFinanceSettingsAction} className="space-y-3">
                <textarea name="trusted" rows={4} className="field font-mono text-xs" defaultValue={(s?.trusted_senders ?? []).join("\n")}
                  placeholder={"@hdfcbank.net\nalerts@razorpay.com"} />
                <label className="block text-sm">Date window
                  <input name="window" type="number" min={0} max={10} defaultValue={s?.match_window_days ?? 3} className="field mt-1 w-24" /> days
                </label>
                <SubmitButton>Save</SubmitButton>
              </ActionForm>
            ) : (
              <p className="text-sm">{(s?.trusted_senders ?? []).join(", ") || "None yet — the owner adds them."}</p>
            )}
          </div>
          <div className="card space-y-2 p-5 text-sm">
            <h2 className="font-semibold">How bank emails arrive</h2>
            <ol className="list-decimal space-y-1 pl-5 text-xs text-charcoal/70">
              <li>Use a separate Gmail address only for payment alerts (e.g. payments.studio25@gmail.com). Ask the bank and the card / UPI provider to send credit alerts there.</li>
              <li>In n8n, the &quot;Bank emails in&quot; workflow reads that inbox (read-only Gmail permission) every 5 minutes and sends each new email here with your automation token.</li>
              <li>Each email is reduced to amount, UTR / RRN, date and payer; account numbers are masked. The full email is not stored.</li>
              <li>Matched payments show &quot;Email matched&quot;; verify them in one click on the first tab.</li>
            </ol>
            <p className="text-xs text-charcoal/50">The automation token is created under <Link className="underline" href="/sales/settings">Sales → Settings</Link>.</p>
          </div>
        </section>
      )}
    </AppShell>
  );
}
