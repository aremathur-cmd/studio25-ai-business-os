import Link from "next/link";
import { AppShell } from "@/components/ui/AppShell";
import { StatCard } from "@/components/ui/StatCard";
import { ActionForm, SubmitButton } from "@/components/forms/ActionForm";
import { DataTable } from "@/components/inventory/DataTable";
import { HBars } from "@/components/inventory/Bars";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatINR, formatLakh, istDate } from "@/lib/format";
import type { AttrReport } from "@/lib/crm";
import { attributeAction, importSpendAction, recordSpendAction } from "@/lib/crm/actions";

export const dynamic = "force-dynamic";

const DATE = /^\d{4}-\d{2}-\d{2}$/;
const PRESETS: [string, number][] = [["Last 7 days", 6], ["Last 30 days", 29], ["Last 90 days", 89]];
const money = (n: number | null | undefined) => (n == null ? "—" : formatINR(n));
const pct = (n: number | null | undefined) => (n == null ? "—" : `${n}%`);
const roas = (n: number | null | undefined) => (n == null ? "—" : `${Number(n).toFixed(2)}×`);
const days = (n: number | null | undefined) => (n == null ? "—" : `${n} d`);

export default async function AttributionPage({ searchParams }: { searchParams: Promise<{ from?: string; to?: string; branch?: string }> }) {
  const ctx = await requireRole("owner", "accountant");
  const q = await searchParams;
  const from = DATE.test(q.from ?? "") ? q.from! : istDate(-29);
  const to = DATE.test(q.to ?? "") ? q.to! : istDate();
  const branch = ctx.branches.find((b) => b.code === q.branch);
  const sb = await createClient();
  const [{ data, error }, { data: camps }, { data: life }] = await Promise.all([
    sb.rpc("attribution_report", { p_from: from, p_to: to, p_branch: branch?.id ?? null }),
    sb.from("campaigns").select("id, code, name, status").in("status", ["live", "completed", "approved"]).order("code", { ascending: false }),
    sb.rpc("attribution_lifetime", { p_from: from, p_to: to, p_branch: branch?.id ?? null }),
  ]);
  const lifetime = (life ?? {}) as Record<string, { customers: number; lifetime_revenue: number }>;
  const lifeTotal = Object.values(lifetime).reduce((a, x) => a + Number(x.lifetime_revenue), 0);
  const r = data as AttrReport | null;
  const t = r?.totals;
  const campaigns = (camps ?? []) as { id: string; code: string; name: string; status: string }[];
  const qs = (extra: Record<string, string>) => new URLSearchParams({ from, to, ...(branch ? { branch: branch.code } : {}), ...extra }).toString();
  const funnel: [string, number][] = t ? [["Enquiries", t.leads], ["Reached", t.reached], ["Booked", t.booked], ["Paid customers", t.won]] : [];

  return (
    <AppShell ctx={ctx} title="Campaign Attribution & Analytics" subtitle="OS 11 · Sales & Customer Engagement · Phase F · demo figures">
      <form className="mb-3 flex flex-wrap items-end gap-2 text-sm" action="/sales/attribution">
        <label className="text-xs text-charcoal/60">From<input type="date" name="from" defaultValue={from} className="field" /></label>
        <label className="text-xs text-charcoal/60">To<input type="date" name="to" defaultValue={to} className="field" /></label>
        {ctx.branches.length > 1 && (
          <label className="text-xs text-charcoal/60">Branch
            <select name="branch" defaultValue={branch?.code ?? ""} className="field">
              <option value="">All branches</option>
              {ctx.branches.map((b) => <option key={b.id} value={b.code}>{b.name}</option>)}
            </select>
          </label>
        )}
        <button className="btn border border-black/10">Apply</button>
        <span className="flex gap-1 text-xs">
          {PRESETS.map(([label, n]) => (
            <Link scroll={false} key={label} className="rounded-full border border-black/10 px-2.5 py-1" href={`/sales/attribution?${new URLSearchParams({ from: istDate(-n), to: istDate(), ...(branch ? { branch: branch.code } : {}) })}`}>{label}</Link>
          ))}
        </span>
        <a href={`/sales/attribution/export?${qs({})}`} className="ml-auto btn border border-black/10 text-xs">Download CSV</a>
      </form>
      {error && <p className="card mb-4 p-4 text-sm text-rose">{error.message}</p>}

      {t && (
        <>
          <section className="mb-5 grid grid-cols-2 gap-3 lg:grid-cols-4">
            <StatCard label="Ad spend" value={formatLakh(t.spend)} hint={branch && r?.shared_spend_note ? `+ ${formatINR(r.shared_spend_note)} on all-branch campaigns, not split` : "Spent in this period"} />
            <StatCard label="Cost per lead" value={money(t.cost_per_lead)} hint={`${t.campaign_leads} leads from campaigns`} />
            <StatCard label="Cost per paying customer" value={money(t.cost_per_customer)} tone="gold" hint={`${t.campaign_won} customers from campaigns`} />
            <StatCard label="Return on ad spend" value={roas(t.roas)} tone={t.roas != null && t.roas >= 1 ? "emerald" : "gold"}
              hint={`${formatLakh(t.campaign_revenue)} from campaign leads`} />
            <StatCard label="Enquiries" value={String(t.leads)} hint={t.paid_untagged ? `${t.paid_untagged} from ads without a campaign tag` : "All sources"} />
            <StatCard label="Paying customers" value={String(t.won)} tone="emerald" hint={`${pct(t.conversion_pct)} of enquiries`} />
            <StatCard label="Revenue from new customers" value={formatLakh(t.revenue)} tone="emerald" hint={t.refunded ? `after ${formatINR(t.refunded)} refunded` : "Collected, less refunds"} />
            <StatCard label="Time to first payment" value={days(t.days_to_convert)} hint="Average, enquiry to paid invoice" />
          </section>

          <div className="mb-6 grid gap-6 xl:grid-cols-3">
            <section className="card p-5">
              <h2 className="mb-3 font-semibold">Funnel</h2>
              <ul className="space-y-3">
                {funnel.map(([label, n], i) => (
                  <li key={label}>
                    <div className="mb-1 flex justify-between text-sm"><span>{label}</span>
                      <span className="tabular-nums">{n}{i > 0 && t.leads ? <span className="ml-2 text-xs text-charcoal/50">{((n / t.leads) * 100).toFixed(0)}%</span> : null}</span></div>
                    <div className="h-2 rounded-full bg-black/5"><div className="h-2 rounded-full bg-emerald" style={{ width: `${t.leads ? (n / t.leads) * 100 : 0}%` }} /></div>
                  </li>
                ))}
              </ul>
            </section>
            <section className="card p-5 xl:col-span-2">
              <h2 className="mb-3 font-semibold">Week by week</h2>
              <DataTable head={["Week of", "Enquiries", "Customers", "Revenue", "Spend", "ROAS"]} left={1} empty="No data in this period."
                rows={(r?.weeks ?? []).map((w) => [
                  new Date(w.week).toLocaleDateString("en-IN", { day: "2-digit", month: "short" }), w.leads, w.won, formatINR(w.revenue), formatINR(w.spend),
                  w.spend > 0 ? roas(Math.round((w.revenue / w.spend) * 100) / 100) : "—",
                ])} />
            </section>
          </div>

          <section className="card mb-6 p-5">
            <h2 className="mb-1 font-semibold">Campaigns</h2>
            <p className="mb-3 text-xs text-charcoal/50">Leads are counted by the day they enquired; spend by the day it was spent. Revenue is the first paid, verified invoice of each lead, less refunds.</p>
            <DataTable head={["Campaign", "Channel", "Spend", "Leads", "Booked", "Customers", "Revenue", "Cost / lead", "Cost / customer", "ROAS", "With repeat visits", "Days"]}
              empty="No campaign spend or campaign leads in this period."
              rows={(r?.campaigns ?? []).map((c) => {
                const lt = lifetime[c.code];
                const ltRoas = lt && c.spend > 0 ? Math.round((Number(lt.lifetime_revenue) / c.spend) * 100) / 100 : null;
                return [
                  <span key="n">{c.name}<span className="block text-[11px] text-charcoal/50">{c.code} · {c.status}</span></span>, c.channel,
                  money(c.spend), c.leads, c.booked, c.won, money(c.revenue), money(c.cost_per_lead), money(c.cost_per_customer),
                  <span key="r" className={c.roas == null ? "" : c.roas >= 1 ? "text-emerald" : "text-rose"}>{roas(c.roas)}</span>,
                  <span key="l" title="Everything these customers have paid since their first visit">{lt ? money(lt.lifetime_revenue) : "—"}
                    {ltRoas != null && <span className={`block text-[11px] ${ltRoas >= 1 ? "text-emerald" : "text-rose"}`}>{roas(ltRoas)}</span>}</span>,
                  days(c.days_to_convert),
                ];
              })} />
            {t && t.spend > 0 && lifeTotal > 0 && (
              <p className="mt-2 text-xs text-charcoal/60">Counting their repeat visits too, customers from these campaigns have paid {formatLakh(lifeTotal)} so far: a return of {roas(Math.round((lifeTotal / t.spend) * 100) / 100)} on the spend.</p>
            )}
          </section>

          <div className="mb-6 grid gap-6 xl:grid-cols-2">
            <section className="card p-5">
              <h2 className="mb-3 font-semibold">Where enquiries come from</h2>
              <DataTable head={["Source", "Type", "Leads", "Booked", "Customers", "Conversion", "Revenue"]}
                empty="No enquiries in this period."
                rows={(r?.sources ?? []).map((s) => [s.name, s.kind, s.leads, s.booked, s.won, pct(s.conversion_pct), formatINR(s.revenue)])} />
            </section>
            <section className="card p-5">
              <h2 className="mb-3 font-semibold">Revenue from new customers by branch</h2>
              <HBars items={(r?.branches ?? []).map((b) => ({ label: b.name, value: Number(b.revenue), hint: `${b.won}/${b.leads} · ${pct(b.conversion_pct)}` }))} />
              {(r?.lost_reasons?.length ?? 0) > 0 && (
                <>
                  <h3 className="mb-2 mt-5 text-sm font-semibold">Why leads were lost</h3>
                  <ul className="space-y-1 text-sm">{r!.lost_reasons.map((x) => <li key={x.reason} className="flex justify-between"><span>{x.reason}</span><span className="tabular-nums">{x.n}</span></li>)}</ul>
                </>
              )}
            </section>
          </div>
        </>
      )}

      <div className="grid gap-6 xl:grid-cols-3">
        <section className="card p-5">
          <h2 className="mb-1 font-semibold">Record ad spend</h2>
          <p className="mb-3 text-xs text-charcoal/50">One day, one campaign. Saving the same day again replaces it.</p>
          <ActionForm action={recordSpendAction} className="space-y-2 text-sm">
            <select name="campaign" required className="field w-full" defaultValue="">
              <option value="" disabled>Campaign…</option>
              {campaigns.map((c) => <option key={c.id} value={c.id}>{c.code} · {c.name}</option>)}
            </select>
            <div className="grid grid-cols-2 gap-2">
              <input type="date" name="date" required defaultValue={istDate(-1)} max={istDate()} className="field" />
              <input name="amount" required inputMode="decimal" placeholder="Amount ₹" className="field" />
              <input name="clicks" inputMode="numeric" placeholder="Clicks (optional)" className="field" />
              <input name="impressions" inputMode="numeric" placeholder="Impressions (optional)" className="field" />
            </div>
            <SubmitButton>Save spend</SubmitButton>
          </ActionForm>
        </section>
        <section className="card p-5">
          <h2 className="mb-1 font-semibold">Paste spend from a report</h2>
          <p className="mb-3 text-xs text-charcoal/50">One line per campaign per day: <code>campaign code, YYYY-MM-DD, amount, clicks, impressions</code>. Copying columns straight from a spreadsheet works. Numbers without commas.</p>
          <ActionForm action={importSpendAction} className="space-y-2 text-sm">
            <textarea name="csv" rows={5} required className="field w-full font-mono text-xs" placeholder={"campaign,date,amount,clicks,impressions\nCMP-21,2026-12-06,450,38,2100"} />
            <SubmitButton className="btn border border-black/10">Import</SubmitButton>
          </ActionForm>
        </section>
        <section className="card p-5 text-xs text-charcoal/60">
          <h2 className="mb-1 text-sm font-semibold text-charcoal">How the numbers work</h2>
          <ul className="list-disc space-y-1 pl-4">
            <li><b>Cost per lead</b>: spend ÷ leads tagged to a campaign.</li>
            <li><b>Cost per paying customer</b>: spend ÷ campaign leads who paid.</li>
            <li><b>ROAS</b>: revenue from campaign leads ÷ spend. Above 1× pays for itself on the first visit.</li>
            <li>A lead counts as a customer only when an invoice is paid and verified (online payments checked), within 60 days.</li>
            <li>ROAS counts the first visit; &quot;With repeat visits&quot; adds everything those customers paid since (see Customer Retention).</li>
          </ul>
          {ctx.role === "owner" && (
            <ActionForm action={attributeAction} className="mt-3">
              <SubmitButton className="btn border border-black/10 text-xs">Match new paid invoices to leads</SubmitButton>
            </ActionForm>
          )}
        </section>
      </div>
    </AppShell>
  );
}
