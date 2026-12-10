import Link from "next/link";
import { AppShell } from "@/components/ui/AppShell";
import { ActionForm, SubmitButton } from "@/components/forms/ActionForm";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatBusinessDate, formatINR, istDate } from "@/lib/format";
import { addObservationAction, addPriceAction, observationResponseAction, saveCompetitorAction } from "@/lib/marketing/actions";

export const dynamic = "force-dynamic";

type Obs = { id: string; observed_on: string; channel: string; kind: string; observation: string; suggested_response: string | null;
  source: string; source_url: string | null; response_status: string; response_note: string | null };
type Competitor = { id: string; code: string; name: string; nearest_branch: string; distance_km: number | null; price_tier: string; rating: number | null;
  review_count: number | null; specialities: string[]; is_demo: boolean; website: string | null; instagram: string | null; maps_url: string | null;
  notes: string | null; active: boolean; competitor_observations: Obs[] };
type Compare = { service_id: string; service: string; category: string; our_price: number; seen: number; min: number; max: number; median: number;
  gap_pct: number | null; quotes: { competitor: string; their_service: string; price: number; observed_on: string; source_url: string }[] };

const KINDS: Record<string, string> = { offer: "Offer", price: "Price change", new_service: "New service", reviews: "Reviews", content: "Content",
  ad: "Ad", opening: "New branch / opening", other: "Other" };
const TIERS = ["Budget", "Mid", "Premium", "Luxury"];

const research = (c: Competitor, area: string) => [
  ["Google Maps & reviews", c.maps_url ?? `https://www.google.com/maps/search/?api=1&query=${encodeURIComponent(`${c.name} ${area}`)}`],
  ...(c.instagram ? [["Instagram", `https://www.instagram.com/${c.instagram}/`]] : []),
  ...(c.website ? [["Website", c.website]] : []),
  ["Meta ad library", `https://www.facebook.com/ads/library/?active_status=active&ad_type=all&country=IN&q=${encodeURIComponent(c.name)}`],
  ["Google ads transparency", `https://adstransparency.google.com/?region=IN`],
];

export default async function CompetitorsPage({ searchParams }: { searchParams: Promise<{ tab?: string; branch?: string; edit?: string; c?: string }> }) {
  const ctx = await requireRole("owner", "manager");
  const owner = ctx.role === "owner";
  const q = await searchParams;
  const tab = q.tab === "prices" ? "prices" : "watch";
  const branch = ctx.branches.find((b) => b.code === q.branch) ?? (owner ? null : ctx.branches[0]);
  const sb = await createClient();
  const today = istDate();

  const [{ data }, { data: svc }] = await Promise.all([
    sb.from("competitors").select("id, code, name, nearest_branch, distance_km, price_tier, rating, review_count, specialities, is_demo, website, instagram, maps_url, notes, active, competitor_observations(id, observed_on, channel, kind, observation, suggested_response, source, source_url, response_status, response_note)")
      .order("is_demo").order("distance_km", { nullsFirst: false }),
    sb.from("services").select("id, name, base_price, service_categories(name)").eq("active", true).order("name"),
  ]);
  const list = (data ?? []) as unknown as Competitor[];
  const services = (svc ?? []) as unknown as { id: string; name: string; base_price: number; service_categories: { name: string } | null }[];
  let compare: Compare[] = [];
  if (tab === "prices") {
    const { data: cmp } = await sb.rpc("price_comparison", { p_branch: branch?.id ?? null });
    compare = (cmp ?? []) as Compare[];
  }
  const editing = q.edit === "new" ? null : list.find((c) => c.id === q.edit) ?? null;
  const shownBranches = branch ? [branch] : ctx.branches;
  const real = list.filter((c) => !c.is_demo).length;

  const tabHref = (t: string, b?: string) => `/owner/competitors?${new URLSearchParams({ ...(t !== "watch" ? { tab: t } : {}), ...(b ? { branch: b } : {}) })}`;

  return (
    <AppShell ctx={ctx} title="Competitors" subtitle="OS 07 · Market Intelligence · public information only, every note with its source and date">
      {real === 0 && (
        <p className="mb-4 rounded-lg bg-gold-soft px-4 py-3 text-sm">
          The salons listed now are invented demo examples. Add the real salons near each branch with <strong>+ Competitor</strong>; demo ones can be marked inactive.
        </p>
      )}
      <div className="mb-4 flex flex-wrap items-center gap-2">
        <Link scroll={false} href={tabHref("watch", branch?.code)} className={`rounded-full px-3 py-1.5 text-sm ${tab === "watch" ? "bg-charcoal text-white" : "border border-black/10"}`}>Watchlist</Link>
        <Link scroll={false} href={tabHref("prices", branch?.code)} className={`rounded-full px-3 py-1.5 text-sm ${tab === "prices" ? "bg-charcoal text-white" : "border border-black/10"}`}>Price check</Link>
        <span className="mx-2 h-5 w-px bg-black/10" />
        {owner && <Link scroll={false} href={tabHref(tab)} className={`rounded-full px-2.5 py-1 text-xs ${!branch ? "bg-charcoal text-white" : "border border-black/10"}`}>All branches</Link>}
        {ctx.branches.map((b) => (
          <Link scroll={false} key={b.id} href={tabHref(tab, b.code)} className={`rounded-full px-2.5 py-1 text-xs ${branch?.id === b.id ? "bg-charcoal text-white" : "border border-black/10"}`}>{b.name}</Link>
        ))}
        <Link scroll={false} href={`${tabHref(tab, branch?.code)}&edit=new`} className="btn ml-auto border border-black/10 text-xs">+ Competitor</Link>
      </div>

      {(q.edit === "new" || editing) && (
        <section className="card mb-5 p-5">
          <h2 className="mb-3 font-semibold">{editing ? `Edit ${editing.name}` : "Add a competitor"}</h2>
          <ActionForm action={saveCompetitorAction} className="grid gap-3 text-sm sm:grid-cols-2 lg:grid-cols-4">
            {editing && <input type="hidden" name="id" value={editing.id} />}
            <label className="sm:col-span-2">Salon name<input name="name" required maxLength={120} defaultValue={editing?.name} className="field mt-1" /></label>
            <label>Competes with<select name="nearest_branch" defaultValue={editing?.nearest_branch ?? branch?.id ?? ctx.branches[0]?.id} className="field mt-1">
              {ctx.branches.map((b) => <option key={b.id} value={b.id}>{b.name}</option>)}</select></label>
            <label>Price level<select name="price_tier" defaultValue={editing?.price_tier ?? "Premium"} className="field mt-1">{TIERS.map((t) => <option key={t}>{t}</option>)}</select></label>
            <label>Distance (km)<input name="distance_km" inputMode="decimal" defaultValue={editing?.distance_km ?? ""} className="field mt-1" /></label>
            <label>Google rating<input name="rating" inputMode="decimal" defaultValue={editing?.rating ?? ""} placeholder="4.6" className="field mt-1" /></label>
            <label>Reviews<input name="review_count" inputMode="numeric" defaultValue={editing?.review_count ?? ""} className="field mt-1" /></label>
            <label>Instagram<input name="instagram" defaultValue={editing?.instagram ?? ""} placeholder="@handle" className="field mt-1" /></label>
            <label className="sm:col-span-2">Website<input name="website" defaultValue={editing?.website ?? ""} placeholder="https://…" className="field mt-1" /></label>
            <label className="sm:col-span-2">Google Maps link<input name="maps_url" defaultValue={editing?.maps_url ?? ""} placeholder="https://maps.app.goo.gl/…" className="field mt-1" /></label>
            <label className="sm:col-span-2">Known for<input name="specialities" defaultValue={editing?.specialities.join(", ") ?? ""} placeholder="Bridal, keratin, nails" className="field mt-1" /></label>
            <label className="sm:col-span-2">Notes<input name="notes" maxLength={1000} defaultValue={editing?.notes ?? ""} className="field mt-1" /></label>
            {editing && <label className="flex items-center gap-2 self-end"><input type="checkbox" name="inactive" defaultChecked={!editing.active} /> No longer tracking</label>}
            <div className="sm:col-span-4 flex gap-2"><SubmitButton>Save</SubmitButton><Link scroll={false} href={tabHref(tab, branch?.code)} className="btn border border-black/10">Close</Link></div>
          </ActionForm>
          <p className="mt-2 text-xs text-charcoal/50">Rating and review count as shown on Google today. Don&apos;t record guesses about their revenue, profit, salaries or ad budgets — the system refuses them.</p>
        </section>
      )}

      {tab === "watch" && (
        <div className="grid gap-6 lg:grid-cols-2">
          {shownBranches.map((b) => {
            const near = list.filter((c) => c.nearest_branch === b.id && c.active);
            return (
              <section key={b.id} className="card p-5">
                <h2 className="mb-3 text-lg font-semibold">Near {b.name} <span className="text-sm font-normal text-charcoal/40">({near.length})</span></h2>
                {near.length === 0 && <p className="text-sm text-charcoal/50">No competitors tracked yet.</p>}
                <ul className="space-y-4">
                  {near.map((c) => {
                    const obs = [...c.competitor_observations].sort((x, y) => y.observed_on.localeCompare(x.observed_on));
                    return (
                      <li key={c.id} className="border-t border-black/5 pt-3 first:border-0 first:pt-0">
                        <div className="flex flex-wrap items-baseline justify-between gap-2 text-sm">
                          <p className="font-medium">{c.name}{c.is_demo && <span className="ml-1 text-xs font-normal text-charcoal/40">demo</span>}</p>
                          <p className="text-xs text-charcoal/50">{c.distance_km != null ? `${c.distance_km} km · ` : ""}{c.price_tier}{c.rating != null ? ` · ★ ${c.rating} (${c.review_count ?? 0})` : ""}
                            <Link scroll={false} href={`${tabHref("watch", branch?.code)}&edit=${c.id}`} className="ml-2 underline">edit</Link></p>
                        </div>
                        {c.specialities.length > 0 && <p className="text-xs text-charcoal/50">{c.specialities.join(", ")}</p>}
                        {!c.is_demo && (
                          <p className="mt-1 flex flex-wrap gap-x-3 text-xs">
                            {research(c, b.name).map(([l, u]) => <a key={l} href={u} target="_blank" rel="noreferrer" className="text-[#7a6440] underline">{l}</a>)}
                          </p>
                        )}
                        {obs.slice(0, 4).map((o) => (
                          <div key={o.id} className={`mt-2 rounded-lg px-3 py-2 text-xs ${o.response_status === "open" ? "bg-ivory" : "bg-black/[0.03] text-charcoal/60"}`}>
                            <p><span className="text-charcoal/50">{formatBusinessDate(o.observed_on)} · {KINDS[o.kind] ?? o.channel}{o.channel && o.kind !== "other" ? ` · ${o.channel}` : ""}:</span> {o.observation}
                              {o.source_url ? <a href={o.source_url} target="_blank" rel="noreferrer" className="ml-1 underline">source</a> : <span className="ml-1 text-charcoal/40">({o.source})</span>}</p>
                            {o.suggested_response && <p className="mt-1 text-emerald">Response idea: {o.suggested_response}</p>}
                            {o.response_status !== "open" && <p className="mt-1">{o.response_status === "acted" ? "✓ Acted" : "Ignored"}{o.response_note ? `: ${o.response_note}` : ""}</p>}
                            {owner && o.response_status === "open" && (
                              <ActionForm action={observationResponseAction} className="mt-1 flex flex-wrap items-center gap-1">
                                <input type="hidden" name="id" value={o.id} />
                                <input name="note" placeholder="What we did (optional)" className="field w-48 py-0.5 text-xs" />
                                <SubmitButton name="status" value="acted" className="btn border border-black/10 py-0.5 text-xs">Acted</SubmitButton>
                                <SubmitButton name="status" value="ignored" className="btn border border-black/10 py-0.5 text-xs">Ignore</SubmitButton>
                              </ActionForm>
                            )}
                          </div>
                        ))}
                        {q.c === c.id ? (
                          <ActionForm action={addObservationAction} className="mt-2 grid gap-2 rounded-lg border border-black/10 p-3 text-xs sm:grid-cols-3">
                            <input type="hidden" name="competitor_id" value={c.id} />
                            <label>Seen on<input type="date" name="observed_on" max={today} defaultValue={today} className="field mt-1 py-1 text-xs" /></label>
                            <label>What<select name="kind" className="field mt-1 py-1 text-xs">{Object.entries(KINDS).map(([k, l]) => <option key={k} value={k}>{l}</option>)}</select></label>
                            <label>Where<input name="channel" placeholder="Instagram, Google…" className="field mt-1 py-1 text-xs" /></label>
                            <label className="sm:col-span-3">What you saw<textarea name="observation" required rows={2} maxLength={600} className="field mt-1 text-xs" /></label>
                            <label className="sm:col-span-3">Public link (post, listing, ad)<input name="source_url" required placeholder="https://…" className="field mt-1 py-1 text-xs" /></label>
                            <label className="sm:col-span-3">Our response idea (optional)<input name="suggested_response" maxLength={300} className="field mt-1 py-1 text-xs" /></label>
                            <div className="sm:col-span-3 flex gap-2"><SubmitButton className="btn-primary text-xs">Save</SubmitButton>
                              <Link scroll={false} href={tabHref("watch", branch?.code)} className="btn border border-black/10 text-xs">Close</Link></div>
                          </ActionForm>
                        ) : (
                          <Link scroll={false} href={`${tabHref("watch", branch?.code)}&c=${c.id}`} className="mt-2 inline-block text-xs underline">+ Note something new</Link>
                        )}
                      </li>
                    );
                  })}
                </ul>
              </section>
            );
          })}
        </div>
      )}

      {tab === "prices" && (
        <div className="grid gap-5 lg:grid-cols-3">
          <section className="card p-5 lg:col-span-2">
            <h2 className="mb-1 font-semibold">Our prices against nearby salons{branch ? ` · ${branch.name}` : ""}</h2>
            <p className="mb-3 text-xs text-charcoal/50">Latest price seen at each competitor in the last 6 months. A positive gap means we charge more than their middle price.</p>
            {compare.length === 0 ? <p className="py-6 text-center text-xs text-charcoal/50">No prices recorded yet. Add what you see on their menus, websites or Google listings.</p> : (
              <table className="w-full text-sm">
                <thead className="text-left text-xs text-charcoal/50"><tr><th className="py-2">Our service</th><th className="text-right">Ours</th><th className="text-right">Their range</th><th className="text-right">Middle</th><th className="text-right">Gap</th></tr></thead>
                <tbody>
                  {compare.map((r) => (
                    <tr key={r.service_id} className="border-t border-black/5 align-top">
                      <td className="py-2">{r.service}<span className="block text-xs text-charcoal/40">{r.category} · {r.seen} salon{r.seen === 1 ? "" : "s"}</span>
                        <details className="text-xs text-charcoal/60"><summary className="cursor-pointer">quotes</summary>
                          {r.quotes.map((x, i) => <p key={i}>{x.competitor}: {x.their_service} {formatINR(x.price)} · {formatBusinessDate(x.observed_on)} · <a className="underline" href={x.source_url} target="_blank" rel="noreferrer">source</a></p>)}
                        </details></td>
                      <td className="text-right tabular-nums">{formatINR(r.our_price)}</td>
                      <td className="text-right tabular-nums text-xs">{formatINR(r.min)} – {formatINR(r.max)}</td>
                      <td className="text-right tabular-nums">{formatINR(r.median)}</td>
                      <td className={`text-right tabular-nums ${r.gap_pct == null ? "" : r.gap_pct > 15 ? "text-rose" : r.gap_pct < -15 ? "text-emerald" : ""}`}>{r.gap_pct == null ? "—" : `${r.gap_pct > 0 ? "+" : ""}${r.gap_pct}%`}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            )}
          </section>
          <section className="card p-5">
            <h2 className="mb-3 font-semibold">Record a price</h2>
            <ActionForm action={addPriceAction} className="space-y-2 text-sm">
              <label className="block">Competitor<select name="competitor_id" required className="field mt-1">
                {list.filter((c) => c.active && (!branch || c.nearest_branch === branch.id)).map((c) => <option key={c.id} value={c.id}>{c.name}{c.is_demo ? " (demo)" : ""}</option>)}</select></label>
              <label className="block">Their service name<input name="their_service" required maxLength={120} placeholder="e.g. Hydra facial" className="field mt-1" /></label>
              <label className="block">Our closest service<select name="service_id" required className="field mt-1">
                {services.map((s) => <option key={s.id} value={s.id}>{s.name} ({formatINR(s.base_price)})</option>)}</select></label>
              <div className="grid grid-cols-2 gap-2">
                <label>Their price (₹)<input name="price" required inputMode="decimal" className="field mt-1" /></label>
                <label>Seen on<input type="date" name="observed_on" max={today} defaultValue={today} className="field mt-1" /></label>
              </div>
              <label className="block">Public link<input name="source_url" required placeholder="https://… menu, website or listing" className="field mt-1" /></label>
              <SubmitButton>Save price</SubmitButton>
            </ActionForm>
          </section>
        </div>
      )}
    </AppShell>
  );
}
