import { AppShell } from "@/components/ui/AppShell";
import { MilestoneNote } from "@/components/ui/ModulePage";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatDate } from "@/lib/format";

export const dynamic = "force-dynamic";

type Competitor = { code: string; name: string; distance_km: number; price_tier: string; rating: number; review_count: number;
  specialities: string[]; branches: { code: string; name: string } | null;
  competitor_observations: { observed_on: string; channel: string; observation: string; suggested_response: string | null; source: string }[] };

export default async function CompetitorsPage() {
  const ctx = await requireRole("owner");
  const sb = await createClient();
  const { data } = await sb.from("competitors")
    .select("code, name, distance_km, price_tier, rating, review_count, specialities, branches(code, name), competitor_observations(observed_on, channel, observation, suggested_response, source)")
    .order("distance_km");
  const list = (data ?? []) as unknown as Competitor[];

  return (
    <AppShell ctx={ctx} title="Competitors" subtitle="OS 07 · Market Intelligence · fictional demo data">
      <p className="mb-5 rounded-lg bg-gold-soft px-4 py-3 text-sm">
        These competitors and observations are invented for the demo. Live reports will cite real public sources and observation dates,
        and will never claim private revenue, budgets or conversion data.
      </p>
      <div className="grid gap-6 lg:grid-cols-2">
        {ctx.branches.map((b) => {
          const near = list.filter((c) => c.branches?.code === b.code);
          return (
            <section key={b.id} className="card p-5">
              <h2 className="mb-3 text-lg font-semibold">Near {b.name}</h2>
              <ul className="space-y-4">
                {near.map((c) => (
                  <li key={c.code}>
                    <div className="flex items-baseline justify-between gap-2 text-sm">
                      <p className="font-medium">{c.name}</p>
                      <p className="text-xs text-charcoal/50">{c.distance_km} km · {c.price_tier} · ★ {c.rating} ({c.review_count})</p>
                    </div>
                    <p className="text-xs text-charcoal/50">{c.specialities.join(", ")}</p>
                    {c.competitor_observations.map((o) => (
                      <div key={o.observation} className="mt-2 rounded-lg bg-ivory px-3 py-2 text-xs">
                        <p><span className="text-charcoal/50">{formatDate(o.observed_on)} · {o.channel}:</span> {o.observation}</p>
                        {o.suggested_response && <p className="mt-1 text-emerald">Suggested: {o.suggested_response}</p>}
                      </div>
                    ))}
                  </li>
                ))}
              </ul>
            </section>
          );
        })}
      </div>
      <MilestoneNote href="/owner/competitors" />
    </AppShell>
  );
}
