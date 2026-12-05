import { AppShell } from "@/components/ui/AppShell";
import { StatCard } from "@/components/ui/StatCard";
import { MilestoneNote } from "@/components/ui/ModulePage";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatDate, formatINR, formatLakh } from "@/lib/format";

export const dynamic = "force-dynamic";

type Campaign = { code: string; name: string; channel: string; objective: string; status: string; start_date: string | null; end_date: string | null;
  budget: number; spend: number; leads: number; bookings: number; attributed_revenue: number; branches: { name: string } | null };

const STATUS: Record<string, string> = {
  completed: "bg-black/5 text-charcoal/70", live: "bg-emerald-soft text-emerald", approved: "bg-gold-soft text-[#7a6440]",
  awaiting_approval: "bg-rose-soft text-rose", draft: "bg-black/5 text-charcoal/50",
};

export default async function MarketingPage() {
  const ctx = await requireRole("owner");
  const sb = await createClient();
  const { data } = await sb.from("campaigns")
    .select("code, name, channel, objective, status, start_date, end_date, budget, spend, leads, bookings, attributed_revenue, branches(name)")
    .order("start_date", { ascending: false, nullsFirst: true });
  const c = (data ?? []) as unknown as Campaign[];
  const spend = c.reduce((s, x) => s + Number(x.spend), 0);
  const revenue = c.reduce((s, x) => s + Number(x.attributed_revenue), 0);
  const leads = c.reduce((s, x) => s + x.leads, 0);
  const waiting = c.filter((x) => x.status === "awaiting_approval").length;

  return (
    <AppShell ctx={ctx} title="Marketing" subtitle="OS 06 · Growth & Marketing · last 12 months · read-only demo campaigns">
      <section className="grid grid-cols-2 gap-3 lg:grid-cols-4">
        <StatCard label="Ad spend" value={formatLakh(spend)} />
        <StatCard label="Attributed revenue" value={formatLakh(revenue)} tone="emerald" />
        <StatCard label="ROAS" value={spend ? `${(revenue / spend).toFixed(1)}×` : "—"} hint="Attributed revenue ÷ spend" tone="gold" />
        <StatCard label="Awaiting your approval" value={String(waiting)} hint={`${leads.toLocaleString("en-IN")} leads in total`} />
      </section>
      <section className="card mt-6 p-5">
        <h2 className="mb-3 text-lg font-semibold">Campaigns ({c.length})</h2>
        <div className="overflow-x-auto">
          <table className="w-full text-sm">
            <thead className="text-left text-xs uppercase tracking-wide text-charcoal/50">
              <tr><th className="py-2 pr-3">Campaign</th><th className="py-2 pr-3">Status</th><th className="py-2 pr-3">Dates</th><th className="py-2 pr-3 text-right">Spend</th><th className="py-2 pr-3 text-right">Leads</th><th className="py-2 pr-3 text-right">Bookings</th><th className="py-2 text-right">ROAS</th></tr>
            </thead>
            <tbody className="divide-y divide-black/5">
              {c.map((x) => (
                <tr key={x.code}>
                  <td className="py-2 pr-3">{x.name}<span className="block text-xs text-charcoal/40">{x.branches?.name ?? "All branches"} · {x.objective}</span></td>
                  <td className="py-2 pr-3"><span className={`rounded-full px-2 py-0.5 text-xs ${STATUS[x.status]}`}>{x.status.replace("_", " ")}</span></td>
                  <td className="py-2 pr-3 text-xs text-charcoal/60">{x.start_date ? `${formatDate(x.start_date)} – ${formatDate(x.end_date!)}` : "—"}</td>
                  <td className="py-2 pr-3 text-right tabular-nums">{formatINR(x.spend)}</td>
                  <td className="py-2 pr-3 text-right tabular-nums">{x.leads}</td>
                  <td className="py-2 pr-3 text-right tabular-nums">{x.bookings}</td>
                  <td className="py-2 text-right tabular-nums">{Number(x.spend) ? `${(Number(x.attributed_revenue) / Number(x.spend)).toFixed(1)}×` : "organic"}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </section>
      <MilestoneNote href="/owner/marketing" />
    </AppShell>
  );
}
