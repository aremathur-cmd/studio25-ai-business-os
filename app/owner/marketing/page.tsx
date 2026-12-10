import Link from "next/link";
import { AppShell } from "@/components/ui/AppShell";
import { StatCard } from "@/components/ui/StatCard";
import { ActionForm, SubmitButton } from "@/components/forms/ActionForm";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatBusinessDate, formatINR, istDate } from "@/lib/format";
import { campaignAction, contentAction, contentResultsAction, saveCampaignAction, saveContentAction } from "@/lib/marketing/actions";

export const dynamic = "force-dynamic";

type Campaign = { id: string; code: string; name: string; channel: string; objective: string; status: string; start_date: string | null;
  end_date: string | null; budget: number; spend: number; leads: number; bookings: number; attributed_revenue: number; branch_id: string | null;
  brief: string | null; offer: string | null; audience: string | null; landing_url: string | null; review_note: string | null;
  branches: { name: string } | null };
type Post = { id: string; campaign_id: string | null; branch_id: string | null; channel: string; format: string; planned_for: string; title: string;
  caption: string | null; script: string | null; hashtags: string | null; asset_url: string | null; language: string; status: string;
  review_note: string | null; published_url: string | null; published_on: string | null; reach: number | null; engagement: number | null;
  enquiries: number | null; is_demo: boolean; branches: { name: string } | null; campaigns: { code: string; name: string } | null };
type Overview = { campaigns_waiting: number; campaigns_live: number; posts_waiting: number; posts_next_7: number; posts_overdue: number;
  published_30: number; observations_open: number };
type AttrCampaign = { code: string; spend: number; leads: number; won: number; revenue: number; roas: number | null; cost_per_lead: number | null };

const CHANNELS = ["Instagram", "Facebook", "Meta Ads", "Google Ads", "Google Business Profile", "WhatsApp", "Website", "YouTube", "Offline"];
const POST_CHANNELS: Record<string, string> = { instagram: "Instagram", facebook: "Facebook", google_business: "Google Business", whatsapp_status: "WhatsApp status", youtube: "YouTube", website: "Website" };
const FORMATS: Record<string, string> = { reel: "Reel", post: "Post", carousel: "Carousel", story: "Story", offer_post: "Offer post", short: "Short", blog: "Blog" };
const TONE: Record<string, string> = {
  idea: "bg-black/5 text-charcoal/50", draft: "bg-black/5 text-charcoal/70", awaiting_approval: "bg-rose-soft text-rose",
  approved: "bg-gold-soft text-[#7a6440]", live: "bg-emerald-soft text-emerald", published: "bg-emerald-soft text-emerald",
  completed: "bg-black/5 text-charcoal/60", skipped: "bg-black/5 text-charcoal/40 line-through",
};
const label = (s: string) => s.replace(/_/g, " ");

function monthDays(ym: string) {
  const [y, m] = ym.split("-").map(Number);
  const first = new Date(Date.UTC(y, m - 1, 1));
  const days = new Date(Date.UTC(y, m, 0)).getUTCDate();
  const lead = (first.getUTCDay() + 6) % 7; // Monday first
  return { lead, days, iso: (d: number) => `${ym}-${String(d).padStart(2, "0")}` };
}
const shiftMonth = (ym: string, n: number) => {
  const [y, m] = ym.split("-").map(Number);
  const d = new Date(Date.UTC(y, m - 1 + n, 1));
  return `${d.getUTCFullYear()}-${String(d.getUTCMonth() + 1).padStart(2, "0")}`;
};

export default async function MarketingPage({ searchParams }: {
  searchParams: Promise<{ tab?: string; month?: string; edit?: string; post?: string; show?: string; new?: string; date?: string }>;
}) {
  const ctx = await requireRole("owner", "manager");
  const owner = ctx.role === "owner";
  const q = await searchParams;
  const tab = ["campaigns", "content"].includes(q.tab ?? "") ? q.tab! : "calendar";
  const today = istDate();
  const month = /^\d{4}-\d{2}$/.test(q.month ?? "") ? q.month! : today.slice(0, 7);
  const sb = await createClient();

  const [{ data: ov }, { data: camps }, { data: postsData }] = await Promise.all([
    sb.rpc("marketing_overview"),
    sb.from("campaigns").select("id, code, name, channel, objective, status, start_date, end_date, budget, spend, leads, bookings, attributed_revenue, branch_id, brief, offer, audience, landing_url, review_note, branches(name)")
      .order("start_date", { ascending: false, nullsFirst: true }),
    sb.from("content_posts").select("id, campaign_id, branch_id, channel, format, planned_for, title, caption, script, hashtags, asset_url, language, status, review_note, published_url, published_on, reach, engagement, enquiries, is_demo, branches(name), campaigns(code, name)")
      .gte("planned_for", tab === "calendar" ? `${shiftMonth(month, 0)}-01` : istDate(-90))
      .lt("planned_for", tab === "calendar" ? `${shiftMonth(month, 1)}-01` : istDate(200))
      .order("planned_for"),
  ]);
  const o = ov as Overview | null;
  const campaigns = (camps ?? []) as unknown as Campaign[];
  const posts = (postsData ?? []) as unknown as Post[];
  let attr: Record<string, AttrCampaign> = {};
  if (owner && tab === "campaigns") {
    const { data } = await sb.rpc("attribution_report", { p_from: istDate(-365), p_to: today, p_branch: null });
    attr = Object.fromEntries(((data as { campaigns?: AttrCampaign[] } | null)?.campaigns ?? []).map((c) => [c.code, c]));
  }
  const editCampaign = q.edit === "new" ? null : campaigns.find((c) => c.id === q.edit);
  const showCampaignForm = q.edit === "new" || (editCampaign && ["draft", "awaiting_approval"].includes(editCampaign.status));
  const selected = q.post && q.post !== "new" ? posts.find((p) => p.id === q.post) ?? null : null;
  let selectedPost = selected;
  if (q.post && q.post !== "new" && !selected) {
    const { data } = await sb.from("content_posts").select("id, campaign_id, branch_id, channel, format, planned_for, title, caption, script, hashtags, asset_url, language, status, review_note, published_url, published_on, reach, engagement, enquiries, is_demo, branches(name), campaigns(code, name)").eq("id", q.post).maybeSingle();
    selectedPost = (data as unknown as Post) ?? null;
  }
  const openCampaigns = campaigns.filter((c) => c.status !== "completed");
  const branchOptions = ctx.branches;

  const href = (extra: Record<string, string | undefined>) => {
    const p = new URLSearchParams();
    const all = { tab: tab === "calendar" ? undefined : tab, month: q.month, ...extra };
    for (const [k, v] of Object.entries(all)) if (v) p.set(k, v);
    const s = p.toString();
    return `/owner/marketing${s ? `?${s}` : ""}`;
  };
  const tabLink = (t: string, l: string) => (
    <Link scroll={false} href={`/owner/marketing${t === "calendar" ? "" : `?tab=${t}`}`}
      className={`rounded-full px-3 py-1.5 text-sm ${tab === t ? "bg-charcoal text-white" : "border border-black/10"}`}>{l}</Link>
  );

  return (
    <AppShell ctx={ctx} title="Marketing" subtitle="OS 06 · Growth & Marketing · plan, approve, publish, measure">
      {o && (
        <section className="mb-5 grid grid-cols-2 gap-3 lg:grid-cols-4">
          <StatCard label={owner ? "Waiting for your approval" : "Waiting for the owner"} value={String(o.campaigns_waiting + o.posts_waiting)}
            hint={`${o.campaigns_waiting} campaigns · ${o.posts_waiting} posts`} tone={o.campaigns_waiting + o.posts_waiting ? "gold" : "default"} />
          <StatCard label="Posts in the next 7 days" value={String(o.posts_next_7)} hint={o.posts_overdue ? `${o.posts_overdue} approved posts are overdue` : "Nothing overdue"} />
          <StatCard label="Published, last 30 days" value={String(o.published_30)} tone="emerald" />
          <StatCard label="Live campaigns" value={String(o.campaigns_live)}
            hint={o.observations_open ? `${o.observations_open} competitor moves to look at` : undefined} />
        </section>
      )}

      <div className="mb-4 flex flex-wrap items-center gap-2">
        {tabLink("calendar", "Calendar")}
        {tabLink("content", "Posts")}
        {tabLink("campaigns", "Campaigns")}
        <span className="ml-auto flex gap-2">
          <Link scroll={false} href={href({ post: "new" })} className="btn border border-black/10 text-xs">+ Post</Link>
          <Link scroll={false} href={`/owner/marketing?tab=campaigns&edit=new`} className="btn border border-black/10 text-xs">+ Campaign</Link>
        </span>
      </div>

      {/* ---------- Post editor / detail ---------- */}
      {(q.post === "new" || selectedPost) && (
        <PostPanel post={q.post === "new" ? null : selectedPost} owner={owner} branches={branchOptions} campaigns={openCampaigns}
          date={q.date && /^\d{4}-\d{2}-\d{2}$/.test(q.date) ? q.date : istDate(1)} close={href({ post: undefined, date: undefined })} />
      )}

      {tab === "calendar" && (
        <section className="card p-4">
          <div className="mb-3 flex items-center gap-3">
            <Link scroll={false} href={href({ month: shiftMonth(month, -1) })} className="btn border border-black/10 text-xs">←</Link>
            <h2 className="font-semibold">{new Intl.DateTimeFormat("en-IN", { month: "long", year: "numeric", timeZone: "UTC" }).format(new Date(`${month}-01T00:00:00Z`))}</h2>
            <Link scroll={false} href={href({ month: shiftMonth(month, 1) })} className="btn border border-black/10 text-xs">→</Link>
            {month !== today.slice(0, 7) && <Link scroll={false} href="/owner/marketing" className="text-xs underline">Today</Link>}
          </div>
          {(() => {
            const running = campaigns.filter((c) => c.start_date && c.end_date && c.start_date < `${shiftMonth(month, 1)}-01` && c.end_date >= `${month}-01` && c.status !== "draft");
            return running.length > 0 && (
              <div className="mb-3 flex flex-wrap gap-2 text-xs">
                {running.map((c) => (
                  <Link key={c.id} href={`/owner/marketing?tab=campaigns&edit=${c.id}`} className={`rounded-full px-2.5 py-1 ${TONE[c.status]}`}>
                    {c.name} · {formatBusinessDate(c.start_date!)}–{formatBusinessDate(c.end_date!)}
                  </Link>
                ))}
              </div>
            );
          })()}
          <Calendar month={month} today={today} posts={posts} href={href} />
          <p className="mt-2 text-xs text-charcoal/50">Click a day to add a post, or a post to open it. Demo posts are marked ◦ — edit or skip them.</p>
        </section>
      )}

      {tab === "content" && (
        <section className="card p-5">
          <div className="mb-3 flex flex-wrap gap-2 text-xs">
            {[["", "Upcoming"], ["waiting", "Waiting for approval"], ["published", "Published"], ["all", "All"]].map(([k, l]) => (
              <Link scroll={false} key={k} href={`/owner/marketing?tab=content${k ? `&show=${k}` : ""}`}
                className={`rounded-full px-2.5 py-1 ${(q.show ?? "") === k ? "bg-charcoal text-white" : "border border-black/10"}`}>{l}</Link>
            ))}
          </div>
          <table className="w-full text-sm">
            <thead className="text-left text-xs text-charcoal/50"><tr><th className="py-2">Date</th><th>Post</th><th>Where</th><th>Status</th><th className="text-right">Reach</th><th className="text-right">Enquiries</th></tr></thead>
            <tbody>
              {posts.filter((p) => q.show === "all" ? true : q.show === "waiting" ? p.status === "awaiting_approval"
                : q.show === "published" ? p.status === "published" : p.planned_for >= today && !["published", "skipped"].includes(p.status))
                .map((p) => (
                  <tr key={p.id} className="border-t border-black/5">
                    <td className="py-2 whitespace-nowrap">{formatBusinessDate(p.planned_for)}</td>
                    <td><Link scroll={false} className="hover:underline" href={`/owner/marketing?tab=content${q.show ? `&show=${q.show}` : ""}&post=${p.id}`}>{p.title}</Link>
                      {p.is_demo && <span className="ml-1 text-xs text-charcoal/40">demo</span>}
                      <span className="block text-xs text-charcoal/40">{FORMATS[p.format]} · {p.branches?.name ?? "All branches"}{p.campaigns ? ` · ${p.campaigns.code}` : ""}</span></td>
                    <td className="text-xs">{POST_CHANNELS[p.channel]}</td>
                    <td><span className={`rounded-full px-2 py-0.5 text-xs ${TONE[p.status]}`}>{label(p.status)}</span></td>
                    <td className="text-right tabular-nums">{p.reach ?? ""}</td>
                    <td className="text-right tabular-nums">{p.enquiries ?? ""}</td>
                  </tr>
                ))}
            </tbody>
          </table>
        </section>
      )}

      {tab === "campaigns" && (
        <>
          {showCampaignForm && (
            <section className="card mb-5 p-5">
              <h2 className="mb-1 font-semibold">{editCampaign ? `Edit ${editCampaign.code}` : "New campaign"}</h2>
              <p className="mb-3 text-xs text-charcoal/50">Saved as a draft. {owner ? "" : "Send it to the owner when ready."} Any change sends it back to draft for approval. Nothing is published or spent from here.</p>
              {editCampaign?.review_note && <p className="mb-3 rounded-lg bg-rose-soft px-3 py-2 text-xs text-rose">Owner&apos;s note: {editCampaign.review_note}</p>}
              <ActionForm action={saveCampaignAction} className="grid gap-3 text-sm sm:grid-cols-2 lg:grid-cols-4">
                {editCampaign && <input type="hidden" name="id" value={editCampaign.id} />}
                <label className="sm:col-span-2">Name<input name="name" required maxLength={120} defaultValue={editCampaign?.name} className="field mt-1" /></label>
                <label>Channel<select name="channel" defaultValue={editCampaign?.channel ?? "Instagram"} className="field mt-1">{CHANNELS.map((c) => <option key={c}>{c}</option>)}</select></label>
                <label>Branch<select name="branch_id" defaultValue={editCampaign?.branch_id ?? (owner ? "" : branchOptions[0]?.id)} className="field mt-1">
                  {owner && <option value="">All branches</option>}{branchOptions.map((b) => <option key={b.id} value={b.id}>{b.name}</option>)}</select></label>
                <label className="sm:col-span-2">Goal<input name="objective" required maxLength={200} defaultValue={editCampaign?.objective} placeholder="e.g. Fill weekday facial slots" className="field mt-1" /></label>
                <label>Starts<input type="date" name="start_date" defaultValue={editCampaign?.start_date ?? ""} className="field mt-1" /></label>
                <label>Ends<input type="date" name="end_date" defaultValue={editCampaign?.end_date ?? ""} className="field mt-1" /></label>
                <label>Budget (₹)<input name="budget" inputMode="decimal" defaultValue={editCampaign ? String(editCampaign.budget) : ""} className="field mt-1" /></label>
                <label className="sm:col-span-3">Offer<input name="offer" maxLength={300} defaultValue={editCampaign?.offer ?? ""} placeholder="e.g. Free toner with global colour, Tue–Thu" className="field mt-1" /></label>
                <label className="sm:col-span-2">Who it is for<input name="audience" maxLength={300} defaultValue={editCampaign?.audience ?? ""} placeholder="e.g. Women 25–45 within 5 km of Sector 119" className="field mt-1" /></label>
                <label className="sm:col-span-2">Landing page<input name="landing_url" defaultValue={editCampaign?.landing_url ?? ""} placeholder="https://www.studio25salons.com/…" className="field mt-1" /></label>
                <label className="sm:col-span-4">Brief<textarea name="brief" rows={3} maxLength={2000} defaultValue={editCampaign?.brief ?? ""} placeholder="Message, creatives needed, what success looks like" className="field mt-1" /></label>
                <div className="sm:col-span-4 flex gap-2"><SubmitButton>Save draft</SubmitButton><Link href="/owner/marketing?tab=campaigns" className="btn border border-black/10">Close</Link></div>
              </ActionForm>
            </section>
          )}
          {editCampaign && !showCampaignForm && (
            <section className="card mb-5 p-5 text-sm">
              <h2 className="font-semibold">{editCampaign.code} · {editCampaign.name}</h2>
              <p className="text-xs text-charcoal/60">{editCampaign.channel} · {editCampaign.branches?.name ?? "All branches"} · {editCampaign.objective} · budget {formatINR(editCampaign.budget)}</p>
              {editCampaign.offer && <p className="mt-2">Offer: {editCampaign.offer}</p>}
              {editCampaign.brief && <p className="mt-1 whitespace-pre-line text-charcoal/70">{editCampaign.brief}</p>}
              <Link href="/owner/marketing?tab=campaigns" className="mt-2 inline-block text-xs underline">Close</Link>
            </section>
          )}
          <section className="card p-5">
            <div className="overflow-x-auto">
              <table className="w-full text-sm">
                <thead className="text-left text-xs text-charcoal/50"><tr><th className="py-2">Campaign</th><th>Status</th><th>Dates</th><th className="text-right">Budget</th>
                  {owner && <><th className="text-right">Spend</th><th className="text-right">Leads</th><th className="text-right">Customers</th><th className="text-right">ROAS</th></>}<th /></tr></thead>
                <tbody>
                  {campaigns.map((c) => {
                    const a = attr[c.code];
                    return (
                      <tr key={c.id} className="border-t border-black/5 align-top">
                        <td className="py-2 pr-2"><Link className="hover:underline" scroll={false} href={`/owner/marketing?tab=campaigns&edit=${c.id}`}>{c.name}</Link>
                          <span className="block text-xs text-charcoal/40">{c.code} · {c.channel} · {c.branches?.name ?? "All branches"}</span>
                          {c.review_note && c.status === "draft" && <span className="block text-xs text-rose">Note: {c.review_note}</span>}</td>
                        <td><span className={`rounded-full px-2 py-0.5 text-xs ${TONE[c.status]}`}>{label(c.status)}</span></td>
                        <td className="whitespace-nowrap text-xs text-charcoal/60">{c.start_date ? `${formatBusinessDate(c.start_date)} – ${formatBusinessDate(c.end_date!)}` : "—"}</td>
                        <td className="text-right tabular-nums">{formatINR(c.budget)}</td>
                        {owner && <>
                          <td className="text-right tabular-nums">{formatINR(a?.spend ?? c.spend)}</td>
                          <td className="text-right tabular-nums">{a?.leads ?? c.leads}</td>
                          <td className="text-right tabular-nums">{a?.won ?? c.bookings}</td>
                          <td className="text-right tabular-nums">{a?.roas != null ? `${a.roas}×` : Number(c.spend) ? `${(Number(c.attributed_revenue) / Number(c.spend)).toFixed(1)}×` : "—"}</td>
                        </>}
                        <td className="pl-2"><CampaignButtons c={c} owner={owner} /></td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
            {owner && <p className="mt-2 text-xs text-charcoal/50">Spend, leads, customers and ROAS come from <Link className="underline" href="/sales/attribution">Attribution</Link> for the last 12 months where the campaign has tagged leads; older demo campaigns show their loaded figures.</p>}
          </section>
        </>
      )}
    </AppShell>
  );
}

function CampaignButtons({ c, owner }: { c: Campaign; owner: boolean }) {
  const btn = (action: string, text: string, primary = false, note = false) => (
    <ActionForm key={action} action={campaignAction} className="flex items-center gap-1">
      <input type="hidden" name="id" value={c.id} /><input type="hidden" name="action" value={action} />
      {note && <input name="note" placeholder="What to change" className="field w-36 py-1 text-xs" />}
      <SubmitButton className={primary ? "btn-primary text-xs" : "btn border border-black/10 text-xs"}>{text}</SubmitButton>
    </ActionForm>
  );
  const out: React.ReactNode[] = [];
  if (c.status === "draft") out.push(btn("submit", owner ? "Send for approval" : "Send to owner"));
  if (owner && c.status === "awaiting_approval") out.push(btn("approve", "Approve", true), btn("reject", "Send back", false, true));
  if (owner && c.status === "approved") out.push(btn("go_live", "Mark live", true), btn("withdraw", "Withdraw"));
  if (owner && c.status === "live") out.push(btn("complete", "Complete"));
  return <div className="flex flex-col items-end gap-1">{out}</div>;
}

function Calendar({ month, today, posts, href }: { month: string; today: string; posts: Post[]; href: (e: Record<string, string | undefined>) => string }) {
  const { lead, days, iso } = monthDays(month);
  const cells = [...Array(lead).fill(null), ...Array.from({ length: days }, (_, i) => i + 1)];
  return (
    <div className="grid grid-cols-7 gap-px overflow-hidden rounded-xl bg-black/10 text-xs">
      {["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"].map((d) => <div key={d} className="bg-ivory px-2 py-1 text-charcoal/50">{d}</div>)}
      {cells.map((d, i) => {
        if (!d) return <div key={`x${i}`} className="bg-white/50" />;
        const day = iso(d);
        const list = posts.filter((p) => p.planned_for === day);
        return (
          <div key={day} className={`min-h-24 bg-white p-1.5 ${day === today ? "ring-2 ring-inset ring-gold" : ""}`}>
            <Link scroll={false} href={href({ post: "new", date: day })} className={`block text-right ${day < today ? "text-charcoal/30" : "text-charcoal/60"} hover:underline`}>{d}</Link>
            {list.map((p) => (
              <Link key={p.id} scroll={false} href={href({ post: p.id })} className={`mt-1 block truncate rounded px-1.5 py-0.5 ${TONE[p.status]}`} title={`${p.title} · ${label(p.status)}`}>
                {p.is_demo ? "◦ " : ""}{POST_CHANNELS[p.channel].split(" ")[0]} · {p.title}
              </Link>
            ))}
          </div>
        );
      })}
    </div>
  );
}

function PostPanel({ post, owner, branches, campaigns, date, close }: {
  post: Post | null; owner: boolean; branches: { id: string; name: string }[]; campaigns: Campaign[]; date: string; close: string;
}) {
  const editable = !post || ["idea", "draft"].includes(post.status) || (owner && ["awaiting_approval", "approved"].includes(post.status));
  const act = (action: string, text: string, opts: { primary?: boolean; note?: string; url?: boolean } = {}) => (
    <ActionForm key={action} action={contentAction} className="flex flex-wrap items-center gap-1">
      <input type="hidden" name="id" value={post!.id} /><input type="hidden" name="action" value={action} />
      {opts.note && <input name="note" placeholder={opts.note} className="field w-44 py-1 text-xs" />}
      {opts.url && <input name="url" required placeholder="https://… link to the live post" className="field w-64 py-1 text-xs" />}
      <SubmitButton className={opts.primary ? "btn-primary text-xs" : "btn border border-black/10 text-xs"}>{text}</SubmitButton>
    </ActionForm>
  );
  return (
    <section className="card mb-5 p-5">
      <div className="mb-3 flex items-baseline gap-2">
        <h2 className="font-semibold">{post ? post.title : "New post"}</h2>
        {post && <span className={`rounded-full px-2 py-0.5 text-xs ${TONE[post.status]}`}>{label(post.status)}</span>}
        {post?.is_demo && <span className="text-xs text-charcoal/40">demo idea — edit or skip</span>}
        <Link scroll={false} href={close} className="ml-auto text-xs underline">Close</Link>
      </div>
      {post?.review_note && <p className="mb-3 rounded-lg bg-rose-soft px-3 py-2 text-xs text-rose">Note: {post.review_note}</p>}
      {editable ? (
        <ActionForm action={saveContentAction} className="grid gap-3 text-sm sm:grid-cols-2 lg:grid-cols-4">
          {post && <input type="hidden" name="id" value={post.id} />}
          <label className="sm:col-span-2">Title<input name="title" required maxLength={120} defaultValue={post?.title} className="field mt-1" /></label>
          <label>Goes out on<input type="date" name="planned_for" required defaultValue={post?.planned_for ?? date} className="field mt-1" /></label>
          <label>Stage<select name="status" defaultValue={post?.status === "idea" ? "idea" : "draft"} className="field mt-1"><option value="idea">Idea</option><option value="draft">Draft</option></select></label>
          <label>Channel<select name="channel" defaultValue={post?.channel ?? "instagram"} className="field mt-1">{Object.entries(POST_CHANNELS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          <label>Format<select name="format" defaultValue={post?.format ?? "reel"} className="field mt-1">{Object.entries(FORMATS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          <label>Branch<select name="branch_id" defaultValue={post?.branch_id ?? (owner ? "" : branches[0]?.id)} className="field mt-1">
            {owner && <option value="">All branches</option>}{branches.map((b) => <option key={b.id} value={b.id}>{b.name}</option>)}</select></label>
          <label>Language<select name="language" defaultValue={post?.language ?? "en"} className="field mt-1"><option value="en">English</option><option value="hi">Hindi / Hinglish</option><option value="both">Both</option></select></label>
          <label className="sm:col-span-2">Campaign<select name="campaign_id" defaultValue={post?.campaign_id ?? ""} className="field mt-1"><option value="">None</option>{campaigns.map((c) => <option key={c.id} value={c.id}>{c.code} · {c.name}</option>)}</select></label>
          <label className="sm:col-span-2">Photo / video link<input name="asset_url" defaultValue={post?.asset_url ?? ""} placeholder="https://drive.google.com/…" className="field mt-1" /></label>
          <label className="sm:col-span-2">Caption<textarea name="caption" rows={4} maxLength={2200} defaultValue={post?.caption ?? ""} className="field mt-1" /></label>
          <label className="sm:col-span-2">Reel script / shot list<textarea name="script" rows={4} maxLength={4000} defaultValue={post?.script ?? ""} className="field mt-1" /></label>
          <label className="sm:col-span-4">Hashtags<input name="hashtags" maxLength={500} defaultValue={post?.hashtags ?? ""} className="field mt-1" /></label>
          <div className="sm:col-span-4"><SubmitButton>{post ? "Save (needs approval again)" : "Add to calendar"}</SubmitButton></div>
        </ActionForm>
      ) : post && (
        <div className="space-y-1 text-sm">
          <p className="text-xs text-charcoal/60">{formatBusinessDate(post.planned_for)} · {POST_CHANNELS[post.channel]} · {FORMATS[post.format]} · {post.branches?.name ?? "All branches"}</p>
          {post.caption && <p className="whitespace-pre-line">{post.caption}</p>}
          {post.script && <p className="whitespace-pre-line text-charcoal/70">{post.script}</p>}
          {post.hashtags && <p className="text-xs text-charcoal/50">{post.hashtags}</p>}
          {post.asset_url && <a className="text-xs underline" href={post.asset_url} target="_blank" rel="noreferrer">Open photo / video</a>}
          {post.published_url && <p className="text-xs">Published {post.published_on && formatBusinessDate(post.published_on)}: <a className="underline" href={post.published_url} target="_blank" rel="noreferrer">view post</a></p>}
        </div>
      )}
      {post && (
        <div className="mt-3 flex flex-wrap items-center gap-2 border-t border-black/5 pt-3">
          {["idea", "draft"].includes(post.status) && act("submit", owner ? "Send for approval" : "Send to owner")}
          {owner && post.status === "awaiting_approval" && act("approve", "Approve", { primary: true })}
          {owner && post.status === "awaiting_approval" && act("reject", "Send back", { note: "What to change" })}
          {post.status === "approved" && act("publish", "Mark published", { primary: true, url: true })}
          {owner && !["published", "skipped"].includes(post.status) && act("skip", "Skip", { note: "Why (optional)" })}
          {owner && post.status === "skipped" && act("reopen", "Reopen")}
          {post.status === "published" && (
            <ActionForm action={contentResultsAction} className="flex flex-wrap items-end gap-2 text-xs">
              <input type="hidden" name="id" value={post.id} />
              <label>Reach<input name="reach" inputMode="numeric" defaultValue={post.reach ?? ""} className="field w-24 py-1 text-xs" /></label>
              <label>Likes + comments + saves<input name="engagement" inputMode="numeric" defaultValue={post.engagement ?? ""} className="field w-24 py-1 text-xs" /></label>
              <label>Enquiries<input name="enquiries" inputMode="numeric" defaultValue={post.enquiries ?? ""} className="field w-20 py-1 text-xs" /></label>
              <SubmitButton className="btn border border-black/10 text-xs">Save results</SubmitButton>
            </ActionForm>
          )}
        </div>
      )}
      <p className="mt-3 text-xs text-charcoal/40">Posting itself is done in Instagram / Facebook / Google by your team; paste the live link here afterwards.</p>
    </section>
  );
}
