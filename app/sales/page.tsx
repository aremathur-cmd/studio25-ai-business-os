import Link from "next/link";
import { AppShell } from "@/components/ui/AppShell";
import { StatCard } from "@/components/ui/StatCard";
import { ActionForm, SubmitButton } from "@/components/forms/ActionForm";
import { DataTable } from "@/components/inventory/DataTable";
import { HBars } from "@/components/inventory/Bars";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatINR, formatLakh, istDate } from "@/lib/format";
import { PIPELINE, STAGE_LABEL } from "@/lib/crm";
import { attributeAction } from "@/lib/crm/actions";

export const dynamic = "force-dynamic";

type Overview = {
  leads: number; today: number; spam?: number; possible_spam?: number; hot: number; high_value_open: number; contacted: number; qualified: number; booked: number; converted: number;
  lost: number; pipeline_value: number; invoiced: number; collected: number; refunded: number; avg_response_min: number | null;
  overdue_followups: number; unattended: number; calls: number; missed_calls: number; whatsapp: number; stages: Record<string, number>;
  by_source: { source: string; leads: number; converted: number; revenue: number }[];
  by_branch: { branch: string; leads: number; converted: number; revenue: number }[];
  by_campaign: { campaign: string; channel: string; spend: number; leads: number; converted: number; revenue: number }[];
  lost_reasons: { reason: string; n: number }[];
};
const DATE = /^\d{4}-\d{2}-\d{2}$/;

export default async function SalesCommandCentre({ searchParams }: { searchParams: Promise<{ from?: string; to?: string; branch?: string }> }) {
  const ctx = await requireRole("owner", "manager", "receptionist");
  const q = await searchParams;
  const from = DATE.test(q.from ?? "") ? q.from! : istDate(-30);
  const to = DATE.test(q.to ?? "") ? q.to! : istDate();
  const branch = ctx.branches.find((b) => b.code === q.branch);
  const sb = await createClient();
  const { data, error } = await sb.rpc("sales_overview", { p_from: from, p_to: to, p_branch: branch?.id ?? null });
  const o = (data ?? {}) as Overview;
  const rate = (a: number, b: number) => (b ? `${((a / b) * 100).toFixed(1)}%` : "—");
  const funnel = [
    ["Enquiries", o.leads], ["Contacted", o.contacted], ["Qualified", o.qualified], ["Booked", o.booked], ["Paid business", o.converted],
  ] as [string, number][];

  return (
    <AppShell ctx={ctx} title="Sales Command Centre" subtitle="OS 11 · Sales & Customer Engagement · demo data, no live calls or messages">
      <form className="mb-5 flex flex-wrap items-end gap-2 text-sm" action="/sales">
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
        <Link href="/sales/leads" className="ml-auto underline">Lead inbox →</Link>
      </form>
      {error && <p className="card mb-4 p-4 text-sm text-rose">{error.message}</p>}

      <section className="grid grid-cols-2 gap-3 lg:grid-cols-4">
        <StatCard label="Enquiries" value={String(o.leads ?? 0)} hint={`${o.today ?? 0} today`} />
        <StatCard label="Hot leads open" value={String(o.hot ?? 0)} tone="gold" hint={`${o.high_value_open ?? 0} high-value`} />
        <StatCard label="Paid conversions" value={String(o.converted ?? 0)} tone="emerald" hint={`${rate(o.converted, o.leads)} of enquiries`} />
        <StatCard label="Collected from leads" value={formatLakh(o.collected)} tone="emerald" hint={`Invoiced ${formatLakh(o.invoiced)}${o.refunded ? ` · refunds ${formatINR(o.refunded)}` : ""}`} />
        <StatCard label="Open pipeline value" value={formatLakh(o.pipeline_value)} hint="Estimated, not revenue" />
        <StatCard label="Average first response" value={o.avg_response_min === null || o.avg_response_min === undefined ? "—" : `${Math.round(o.avg_response_min / 60 * 10) / 10} h`} />
        <StatCard label="Overdue follow-ups" value={String(o.overdue_followups ?? 0)} tone={o.overdue_followups ? "gold" : "default"} hint={`${o.unattended ?? 0} new leads untouched > 30 min`} />
        <StatCard label="Calls · missed · WhatsApp" value={`${o.calls ?? 0} · ${o.missed_calls ?? 0} · ${o.whatsapp ?? 0}`} hint={`Recorded conversations${o.spam || o.possible_spam ? ` · ${o.spam ?? 0} spam blocked, ${o.possible_spam ?? 0} to check (not counted)` : ""}`} />
      </section>

      <section className="mt-6 grid gap-6 lg:grid-cols-3">
        <div className="card p-5">
          <h2 className="mb-3 font-semibold">Conversion funnel</h2>
          <HBars items={funnel.map(([label, v]) => ({ label, value: Number(v ?? 0), hint: rate(Number(v ?? 0), o.leads) }))} format={(n) => String(n)} />
          <p className="mt-3 text-xs text-charcoal/50">A lead counts as paid business only when its invoice is paid and every payment verified.</p>
          {(ctx.role === "owner" || ctx.role === "manager") && (
            <ActionForm action={attributeAction} className="mt-3">
              <SubmitButton className="text-xs underline">Match new paid invoices to leads</SubmitButton>
            </ActionForm>
          )}
        </div>
        <div className="card p-5">
          <h2 className="mb-3 font-semibold">Revenue by source</h2>
          <HBars items={(o.by_source ?? []).map((s) => ({ label: s.source, value: Number(s.revenue), hint: `${s.converted}/${s.leads}` }))} />
        </div>
        <div className="card p-5">
          <h2 className="mb-3 font-semibold">Why leads were lost</h2>
          <HBars items={(o.lost_reasons ?? []).map((s) => ({ label: s.reason, value: Number(s.n) }))} format={(n) => String(n)} />
        </div>
      </section>

      <section className="mt-6 grid gap-6 lg:grid-cols-2">
        <div className="card p-5">
          <h2 className="mb-3 font-semibold">Campaigns</h2>
          <DataTable head={["Campaign", "Channel", "Leads", "Paid", "Revenue", "Spend", "Cost / lead", "Cost / customer"]}
            rows={(o.by_campaign ?? []).map((c) => [
              c.campaign, c.channel, String(c.leads), String(c.converted), formatINR(c.revenue), formatINR(c.spend),
              c.leads ? formatINR(Number(c.spend) / c.leads) : "—", c.converted ? formatINR(Number(c.spend) / c.converted) : "—",
            ])} empty="No campaign-tagged leads in this period." />
          <p className="mt-2 text-xs text-charcoal/50">Spend is the campaign&apos;s total recorded spend (demo), not only this period.</p>
        </div>
        <div className="card p-5">
          <h2 className="mb-3 font-semibold">Branches</h2>
          <DataTable head={["Branch", "Leads", "Paid", "Rate", "Revenue"]}
            rows={(o.by_branch ?? []).map((b) => [b.branch, String(b.leads), String(b.converted), rate(b.converted, b.leads), formatINR(b.revenue)])}
            empty="No leads." />
          <h3 className="mb-2 mt-5 font-semibold">Pipeline stages</h3>
          <div className="flex flex-wrap gap-2 text-xs">
            {[...PIPELINE, "callback_requested", "followup_pending", "unreachable", "no_show", "negotiation", "lost", "not_interested", "opted_out"]
              .filter((s) => o.stages?.[s])
              .map((s) => <Link key={s} href={`/sales/leads?stage=${s}`} className="rounded-full border border-black/10 px-2.5 py-1">{STAGE_LABEL[s]} · {o.stages[s]}</Link>)}
          </div>
        </div>
      </section>
    </AppShell>
  );
}
