import Link from "next/link";
import { AppShell } from "@/components/ui/AppShell";
import { ActionForm, SubmitButton } from "@/components/forms/ActionForm";
import { requireRole } from "@/lib/auth/context";
import { pickBranch } from "@/lib/branch";
import { createClient } from "@/lib/supabase/server";
import { formatBusinessDate, formatDate, formatINR } from "@/lib/format";
import { addCustomerNoteAction, sellMembershipAction } from "@/lib/memberships/actions";

export const dynamic = "force-dynamic";

type Hit = { id: string; code: string; name: string; phone: string; balance: number; last_visit: string | null };
type Plan = { code: string; name: string; price: number; entitlement: number; validity_months: number; covers_chemical: boolean };
type Profile = {
  customer: { id: string; code: string; name: string; phone: string; email: string | null; since: string; lead_source: string | null; preferred_branch: string | null };
  stats: { visits: number; first_visit: string | null; last_visit: string | null; branches: number };
  spend: { billed: number; paid: number; due: number; bills: number };
  memberships: { id: string; no: string; plan: string; paid: number; value: number; used: number; left: number; purchased_on: string; expires_on: string;
    branch: string; status: string; payment: string | null }[];
  services: { at: string; service: string; by: string | null; branch: string; amount: number }[];
  favourites: { service: string; times: number }[];
  stylists: { name: string; times: number }[];
  notes: { kind: string; note: string; at: string; branch: string | null }[];
  consents: Record<string, boolean>;
};

const STATUS_TONE: Record<string, string> = { active: "bg-emerald-soft text-emerald", exhausted: "bg-black/5 text-charcoal/60", expired: "bg-rose-soft text-rose" };

export default async function CustomersDeskPage({ searchParams }: { searchParams: Promise<{ q?: string; c?: string; branch?: string; sell?: string }> }) {
  const ctx = await requireRole("owner", "manager", "receptionist");
  const q = await searchParams;
  const branch = pickBranch(ctx, q.branch);
  const sb = await createClient();
  const [{ data: plansData }, hitsRes, profRes] = await Promise.all([
    sb.from("membership_plans").select("code, name, price, entitlement, validity_months, covers_chemical").order("price"),
    q.q ? sb.rpc("customer_search", { p_q: q.q }) : Promise.resolve({ data: null, error: null }),
    q.c ? sb.rpc("customer_profile", { p_customer: q.c }) : Promise.resolve({ data: null, error: null }),
  ]);
  const plans = (plansData ?? []) as Plan[];
  const hits = (hitsRes.data ?? []) as Hit[];
  const prof = profRes.data as Profile | null;
  const bq = branch && ctx.branches.length > 1 ? `&branch=${branch.code}` : "";

  return (
    <AppShell ctx={ctx} title="Customers" subtitle={`OS 05 · Customer passport and memberships${branch ? ` · ${branch.name}` : ""}`}>
      <div className="mb-5 flex flex-wrap items-center gap-3">
        <form action="/manager/customers" className="flex flex-1 gap-2">
          {branch && ctx.branches.length > 1 && <input type="hidden" name="branch" value={branch.code} />}
          <input name="q" defaultValue={q.q ?? ""} placeholder="Mobile number, name or customer code" className="field max-w-md" autoFocus={!q.c} />
          <button className="btn-primary">Search</button>
        </form>
        <Link href={`/manager/customers?sell=new${bq}`} className="btn border border-black/10 text-sm">+ Sell membership</Link>
      </div>

      {q.q && (
        <section className="card mb-5 p-4">
          {hits.length === 0 ? <p className="text-sm text-charcoal/50">No customer found for “{q.q}”. Enter at least 3 characters, or sell a membership to register them.</p> : (
            <ul className="divide-y divide-black/5 text-sm">
              {hits.map((h) => (
                <li key={h.id} className="flex flex-wrap items-baseline gap-x-3 py-2">
                  <Link href={`/manager/customers?c=${h.id}${bq}`} className="font-medium hover:underline">{h.name}</Link>
                  <span className="text-xs text-charcoal/50">{h.code} · {h.phone}</span>
                  {Number(h.balance) > 0 && <span className="rounded-full bg-gold-soft px-2 py-0.5 text-xs text-[#7a6440]">Membership {formatINR(h.balance)}</span>}
                  <span className="ml-auto text-xs text-charcoal/40">{h.last_visit ? `Last visit ${formatDate(h.last_visit)}` : "No visits yet"}</span>
                </li>
              ))}
            </ul>
          )}
        </section>
      )}

      {(q.sell === "new" || (prof && q.sell === "1")) && branch && (
        <section className="card mb-5 p-5">
          <h2 className="mb-1 font-semibold">Sell a membership{prof ? ` to ${prof.customer.name}` : ""}</h2>
          <p className="mb-3 text-xs text-charcoal/50">The customer pays now; the value can be used at any Studio 25 branch until it expires. Hair colour, smoothening / keratin / botox and bond repair are covered only by VIP.</p>
          <ActionForm action={sellMembershipAction} className="grid gap-3 text-sm sm:grid-cols-2 lg:grid-cols-4">
            <input type="hidden" name="branch" value={branch.id} />
            {prof ? (
              <input type="hidden" name="phone" value={prof.customer.phone} />
            ) : (<>
              <label>Mobile<input name="phone" required inputMode="tel" maxLength={14} className="field mt-1" /></label>
              <label>Name (new customers)<input name="name" maxLength={80} className="field mt-1" /></label>
            </>)}
            <label className={prof ? "sm:col-span-2" : ""}>Plan<select name="plan" className="field mt-1">
              {plans.map((p) => <option key={p.code} value={p.code}>{p.name}: pay {formatINR(p.price)}, get {formatINR(p.entitlement)} · {p.validity_months} months{p.covers_chemical ? " · includes colour & chemical" : ""}</option>)}</select></label>
            <label>Paid by<select name="method" defaultValue="upi" className="field mt-1"><option value="upi">UPI</option><option value="cash">Cash</option><option value="card">Card</option></select></label>
            <label>UTR / RRN (UPI & card)<input name="reference" maxLength={40} className="field mt-1" /></label>
            <div className="sm:col-span-4 flex gap-2"><SubmitButton className="btn-approve">Sell membership</SubmitButton>
              <Link href={prof ? `/manager/customers?c=${prof.customer.id}${bq}` : `/manager/customers${bq ? `?${bq.slice(1)}` : ""}`} className="btn border border-black/10">Close</Link></div>
          </ActionForm>
        </section>
      )}

      {profRes.error && <p className="card mb-5 p-4 text-sm text-rose">{profRes.error.message}</p>}
      {prof && (
        <div className="grid gap-5 lg:grid-cols-3">
          <section className="card p-5 lg:col-span-2">
            <div className="flex flex-wrap items-baseline gap-3">
              <h2 className="text-xl font-semibold">{prof.customer.name}</h2>
              <span className="text-sm text-charcoal/50">{prof.customer.code} · {prof.customer.phone}</span>
              {q.sell !== "1" && <Link href={`/manager/customers?c=${prof.customer.id}&sell=1${bq}`} className="btn ml-auto border border-black/10 text-xs">+ Sell membership</Link>}
            </div>
            <p className="mt-1 text-xs text-charcoal/50">
              Customer since {formatDate(prof.customer.since)}{prof.customer.lead_source ? ` · came via ${prof.customer.lead_source}` : ""}
              {prof.customer.preferred_branch ? ` · usually ${prof.customer.preferred_branch}` : ""}
              {" · "}WhatsApp {prof.consents.whatsapp ? "✓" : "✗"} · offers {prof.consents.marketing ? "✓" : "✗"}
            </p>
            <div className="mt-4 grid grid-cols-2 gap-3 text-sm sm:grid-cols-4">
              <div><p className="text-xs text-charcoal/50">Visits</p><p className="text-lg font-semibold">{prof.stats.visits}</p></div>
              <div><p className="text-xs text-charcoal/50">Last visit</p><p className="font-semibold">{prof.stats.last_visit ? formatDate(prof.stats.last_visit) : "—"}</p></div>
              <div><p className="text-xs text-charcoal/50">Billed in total</p><p className="font-semibold">{formatINR(prof.spend.billed)}</p></div>
              <div><p className="text-xs text-charcoal/50">Due now</p><p className={`font-semibold ${prof.spend.due > 0 ? "text-rose" : ""}`}>{formatINR(prof.spend.due)}</p></div>
            </div>
            {(prof.favourites.length > 0 || prof.stylists.length > 0) && (
              <p className="mt-3 text-xs text-charcoal/60">
                Usually has: {prof.favourites.map((f) => `${f.service} (${f.times})`).join(", ") || "—"}
                {prof.stylists.length > 0 && <> · with {prof.stylists.map((s) => s.name).join(", ")}</>}
              </p>
            )}
            <h3 className="mt-5 mb-2 font-semibold">Recent services</h3>
            {prof.services.length === 0 ? <p className="text-xs text-charcoal/50">No services yet.</p> : (
              <table className="w-full text-sm"><tbody>
                {prof.services.map((s, i) => (
                  <tr key={i} className="border-t border-black/5">
                    <td className="py-1.5 text-xs text-charcoal/60">{formatDate(s.at)}</td><td>{s.service}</td>
                    <td className="text-xs text-charcoal/60">{s.by ?? ""} · {s.branch}</td><td className="text-right tabular-nums">{formatINR(s.amount)}</td>
                  </tr>
                ))}
              </tbody></table>
            )}
          </section>

          <div className="space-y-5">
            <section className="card p-5">
              <h3 className="mb-2 font-semibold">Memberships</h3>
              {prof.memberships.length === 0 && <p className="text-xs text-charcoal/50">None yet.</p>}
              <ul className="space-y-3">
                {prof.memberships.map((m) => (
                  <li key={m.id} className="rounded-lg border border-black/5 p-3 text-sm">
                    <div className="flex items-baseline justify-between gap-2">
                      <span className="font-medium">{m.plan} <span className="text-xs text-charcoal/40">{m.no}</span></span>
                      <span className={`rounded-full px-2 py-0.5 text-xs ${STATUS_TONE[m.status] ?? ""}`}>{m.status}</span>
                    </div>
                    <p className="mt-1 text-lg font-semibold">{formatINR(m.left)} <span className="text-xs font-normal text-charcoal/50">left of {formatINR(m.value)}</span></p>
                    <div className="mt-1 h-1.5 rounded-full bg-black/5"><div className="h-1.5 rounded-full bg-gold" style={{ width: `${Math.min(100, (m.used / m.value) * 100)}%` }} /></div>
                    <p className="mt-1 text-xs text-charcoal/50">Paid {formatINR(m.paid)} on {formatBusinessDate(m.purchased_on)} at {m.branch} · valid till {formatBusinessDate(m.expires_on)}
                      {m.payment === "pending" && <span className="text-[#7a6440]"> · payment awaiting verification</span>}
                      {m.payment === "exception" && <span className="text-rose"> · payment did not arrive</span>}</p>
                  </li>
                ))}
              </ul>
              <p className="mt-2 text-xs text-charcoal/40">To use a balance, open the bill under Billing and choose “Pay from membership”.</p>
            </section>
            <section className="card p-5">
              <h3 className="mb-2 font-semibold">Notes</h3>
              <ul className="mb-3 space-y-2 text-sm">
                {prof.notes.map((n, i) => <li key={i}><span className="text-xs text-charcoal/40">{formatDate(n.at)} · {n.kind}{n.branch ? ` · ${n.branch}` : ""}</span><br />{n.note}</li>)}
                {prof.notes.length === 0 && <li className="text-xs text-charcoal/50">No notes yet.</li>}
              </ul>
              <ActionForm action={addCustomerNoteAction} className="space-y-2 text-sm">
                <input type="hidden" name="customer" value={prof.customer.id} />
                {branch && <input type="hidden" name="branch" value={branch.id} />}
                <select name="kind" className="field py-1 text-xs"><option value="preference">Preference</option><option value="consultation">Consultation</option><option value="other">Other</option></select>
                <textarea name="note" rows={2} maxLength={500} placeholder="e.g. Prefers Armaan; likes a darker shade; sensitive scalp — patch test first" className="field text-sm" />
                <SubmitButton className="btn border border-black/10 text-xs">Save note</SubmitButton>
              </ActionForm>
              <p className="mt-2 text-xs text-charcoal/40">Keep notes to service preferences and consultation details; customers can ask to see them.</p>
            </section>
          </div>
        </div>
      )}

      {!q.q && !prof && q.sell !== "new" && (
        <section className="card p-6 text-sm text-charcoal/60">
          Search a customer to see their visits, favourite services, membership balances and notes. Membership balances work at every branch.
        </section>
      )}
    </AppShell>
  );
}
