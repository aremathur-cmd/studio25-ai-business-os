import Link from "next/link";
import { AppShell } from "@/components/ui/AppShell";
import { StatCard } from "@/components/ui/StatCard";
import { ActionForm, SubmitButton } from "@/components/forms/ActionForm";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatBusinessDate, formatDate } from "@/lib/format";
import { ASSET_KINDS, ASSET_LABEL } from "@/lib/crm";
import { assetStatusAction, branchProfileAction, guideStatusAction, saveAssetAction, saveGuideAction } from "@/lib/crm/actions";

export const dynamic = "force-dynamic";

type Asset = { id: string; branch_id: string | null; kind: string; title: string; url: string; service_category: string | null; language: string;
  share_text: string | null; valid_from: string | null; valid_to: string | null; status: string; source: string | null; share_count: number;
  approved_at: string | null; notes: string | null };
type Guide = { id: string; topic: string; aliases: string[]; service_category: string | null; related_services: string[]; what_it_is: string;
  good_for: string | null; not_for: string | null; session: string | null; lasts: string | null; aftercare: string | null; compare: string | null;
  status: string; source: string | null; approved_at: string | null };
type Profile = { branch_id: string; address: string | null; landmark: string | null; maps_url: string | null; review_url: string | null;
  phone: string | null; whatsapp: string | null; email: string | null; hours_note: string | null; parking: string | null; directions: string | null;
  source: string | null; verified_at: string | null; updated_at: string };

const istToday = () => new Intl.DateTimeFormat("en-CA", { timeZone: "Asia/Kolkata" }).format(new Date());

function state(a: Asset, today: string): { label: string; tone: string } {
  if (a.status === "retired") return { label: "Retired", tone: "text-charcoal/40" };
  if (a.status === "draft") return { label: "Draft — needs owner approval", tone: "text-[#7a6440]" };
  if (a.valid_to && a.valid_to < today) return { label: "Expired — not shared", tone: "text-rose" };
  if (a.valid_from && a.valid_from > today) return { label: `Starts ${formatBusinessDate(a.valid_from)}`, tone: "text-charcoal/60" };
  return { label: a.valid_to ? `Live until ${formatBusinessDate(a.valid_to)}` : "Live", tone: "text-emerald" };
}

export default async function AssetsPage({ searchParams }: { searchParams: Promise<{ tab?: string; kind?: string; edit?: string; g?: string }> }) {
  const ctx = await requireRole("owner", "manager", "receptionist");
  const q = await searchParams;
  const tab = q.tab === "branches" ? "branches" : q.tab === "guide" ? "guide" : "library";
  const canEdit = ctx.role === "owner" || ctx.role === "manager";
  const isOwner = ctx.role === "owner";
  const sb = await createClient();
  const [{ data: aRows }, { data: pRows }, { data: cats }, { data: gRows }] = await Promise.all([
    sb.from("marketing_assets").select("id, branch_id, kind, title, url, service_category, language, share_text, valid_from, valid_to, status, source, share_count, approved_at, notes")
      .neq("status", "retired").order("kind").order("title"),
    sb.from("branch_profiles").select("*"),
    sb.from("service_categories").select("code, name").order("name"),
    sb.from("treatment_guides").select("id, topic, aliases, service_category, related_services, what_it_is, good_for, not_for, session, lasts, aftercare, compare, status, source, approved_at")
      .neq("status", "retired").order("topic"),
  ]);
  const guides = (gRows ?? []) as Guide[];
  const editGuide = q.g ? guides.find((g) => g.id === q.g) : undefined;
  const assets = (aRows ?? []) as Asset[];
  const profiles = new Map(((pRows ?? []) as Profile[]).map((p) => [p.branch_id, p]));
  const catName = new Map(((cats ?? []) as { code: string; name: string }[]).map((c) => [c.code, c.name]));
  const bname = new Map(ctx.branches.map((b) => [b.id, b.name]));
  const today = istToday();
  const live = assets.filter((a) => a.status === "approved" && (!a.valid_to || a.valid_to >= today) && (!a.valid_from || a.valid_from <= today));
  const shown = q.kind ? assets.filter((a) => a.kind === q.kind) : assets;
  const editing = q.edit ? assets.find((a) => a.id === q.edit) : undefined;
  const ownBranches = ctx.branches;

  return (
    <AppShell ctx={ctx} title="Assets & Branch Info" subtitle="OS 11 · Sales & Customer Engagement · Phase C">
      <nav className="mb-5 flex gap-4 text-sm">
        <Link scroll={false} href="/sales/assets" className={tab === "library" ? "font-semibold underline" : "text-charcoal/60"}>Asset library</Link>
        <Link scroll={false} href="/sales/assets?tab=branches" className={tab === "branches" ? "font-semibold underline" : "text-charcoal/60"}>Branch information</Link>
        <Link scroll={false} href="/sales/assets?tab=guide" className={tab === "guide" ? "font-semibold underline" : "text-charcoal/60"}>Treatment guide</Link>
      </nav>

      {tab === "guide" ? (
        <div className="grid gap-6 xl:grid-cols-3">
          <section className="card p-5 xl:col-span-2">
            <div className="mb-3 flex flex-wrap items-baseline justify-between gap-2">
              <h2 className="font-semibold">Treatment guide</h2>
              <span className="text-xs text-charcoal/50">{guides.filter((g) => g.status === "approved").length} approved · {guides.filter((g) => g.status === "draft").length} drafts</span>
            </div>
            <p className="mb-3 text-xs text-charcoal/50">What MIRA says when callers ask about a treatment (e.g. &ldquo;protein treatment kya hota hai?&rdquo;). She uses approved entries only, gives general information, mentions the cautions, and offers a consultation. Read each draft before approving.</p>
            <ul className="divide-y divide-black/5">
              {guides.length === 0 && <li className="py-3 text-sm text-charcoal/50">No entries yet.</li>}
              {guides.map((g) => (
                <li key={g.id} className="py-3 text-sm">
                  <div className="flex flex-wrap items-start justify-between gap-2">
                    <p className="font-medium">{g.topic} <span className={`ml-1 rounded-full px-1.5 py-0.5 text-[10px] ${g.status === "approved" ? "bg-emerald-soft text-emerald" : "bg-gold-soft text-[#7a6440]"}`}>{g.status === "approved" ? "Approved" : "Draft"}</span></p>
                    {canEdit && (
                      <div className="flex gap-2 text-xs">
                        <Link href={`/sales/assets?tab=guide&g=${g.id}`} className="underline">Edit</Link>
                        {isOwner && g.status === "draft" && (
                          <ActionForm action={guideStatusAction}><input type="hidden" name="id" value={g.id} /><input type="hidden" name="status" value="approved" />
                            <SubmitButton className="text-xs text-emerald underline">Approve</SubmitButton></ActionForm>
                        )}
                        {isOwner && (
                          <ActionForm action={guideStatusAction}><input type="hidden" name="id" value={g.id} /><input type="hidden" name="status" value="retired" />
                            <SubmitButton className="text-xs text-rose underline">Retire</SubmitButton></ActionForm>
                        )}
                      </div>
                    )}
                  </div>
                  <p className="mt-1 text-charcoal/80">{g.what_it_is}</p>
                  <dl className="mt-1 grid gap-x-4 gap-y-0.5 text-xs text-charcoal/60 sm:grid-cols-2">
                    {g.good_for && <div><dt className="inline font-medium">Good for: </dt><dd className="inline">{g.good_for}</dd></div>}
                    {g.not_for && <div><dt className="inline font-medium text-rose">Check first: </dt><dd className="inline">{g.not_for}</dd></div>}
                    {g.session && <div><dt className="inline font-medium">Visit: </dt><dd className="inline">{g.session}</dd></div>}
                    {g.lasts && <div><dt className="inline font-medium">Lasts: </dt><dd className="inline">{g.lasts}</dd></div>}
                    {g.aftercare && <div className="sm:col-span-2"><dt className="inline font-medium">Aftercare: </dt><dd className="inline">{g.aftercare}</dd></div>}
                    {g.compare && <div className="sm:col-span-2"><dt className="inline font-medium">Compared with others: </dt><dd className="inline">{g.compare}</dd></div>}
                    <div className="sm:col-span-2 text-[11px] text-charcoal/40">Callers may say: {g.aliases.join(", ") || "—"}{g.related_services.length ? ` · services: ${g.related_services.join(", ")}` : ""}{g.source ? ` · ${g.source}` : ""}</div>
                  </dl>
                </li>
              ))}
            </ul>
          </section>
          {canEdit && (
            <section className="card p-5">
              <h2 className="mb-1 font-semibold">{editGuide ? `Edit: ${editGuide.topic}` : "Add an entry"}</h2>
              <p className="mb-3 text-xs text-charcoal/50">Simple words, no prices, no promises. {isOwner ? "Tick approve to let MIRA use it." : "The owner approves it."}</p>
              <ActionForm key={editGuide?.id ?? "new"} action={saveGuideAction} className="space-y-2">
                {editGuide && <input type="hidden" name="id" value={editGuide.id} />}
                <input name="topic" required placeholder="Topic, e.g. Protein treatment" defaultValue={editGuide?.topic} className="field" />
                <input name="aliases" placeholder="Words callers use, comma separated (protein, baal kamzor)" defaultValue={editGuide?.aliases.join(", ")} className="field" />
                <select name="category" className="field" defaultValue={editGuide?.service_category ?? ""}>
                  <option value="">No category</option>
                  {((cats ?? []) as { code: string; name: string }[]).map((c) => <option key={c.code} value={c.code}>{c.name}</option>)}
                </select>
                <input name="related" placeholder="Our services, comma separated (Hair spa, Bond-repair treatment)" defaultValue={editGuide?.related_services.join(", ")} className="field" />
                <textarea name="whatItIs" required rows={3} placeholder="What it is" defaultValue={editGuide?.what_it_is} className="field" />
                <textarea name="goodFor" rows={2} placeholder="Good for" defaultValue={editGuide?.good_for ?? ""} className="field" />
                <textarea name="notFor" rows={2} placeholder="Check first / not for (pregnancy, allergies, scalp problems…)" defaultValue={editGuide?.not_for ?? ""} className="field" />
                <input name="session" placeholder="How long the visit takes" defaultValue={editGuide?.session ?? ""} className="field" />
                <input name="lasts" placeholder="How long results last" defaultValue={editGuide?.lasts ?? ""} className="field" />
                <textarea name="aftercare" rows={2} placeholder="Aftercare" defaultValue={editGuide?.aftercare ?? ""} className="field" />
                <textarea name="compare" rows={2} placeholder="How it differs from similar treatments" defaultValue={editGuide?.compare ?? ""} className="field" />
                {isOwner && <label className="flex items-center gap-2 text-sm"><input type="checkbox" name="approve" defaultChecked={editGuide?.status === "approved"} /> Approve for MIRA</label>}
                <SubmitButton>{editGuide ? "Save changes" : "Add entry"}</SubmitButton>
                {editGuide && <Link href="/sales/assets?tab=guide" className="ml-3 text-xs underline">Cancel</Link>}
              </ActionForm>
            </section>
          )}
        </div>
      ) : tab === "library" ? (
        <>
          <section className="mb-5 grid grid-cols-2 gap-3 lg:grid-cols-4">
            <StatCard label="Live, can be shared" value={String(live.length)} tone="emerald" />
            <StatCard label="Drafts waiting" value={String(assets.filter((a) => a.status === "draft").length)} tone={assets.some((a) => a.status === "draft") ? "gold" : "default"} hint="Owner approves" />
            <StatCard label="Expired" value={String(assets.filter((a) => a.status === "approved" && a.valid_to && a.valid_to < today).length)} hint="Never shared" />
            <StatCard label="Times shared" value={String(assets.reduce((n, a) => n + a.share_count, 0))} />
          </section>
          <div className="grid gap-6 xl:grid-cols-3">
            <section className="card p-5 xl:col-span-2">
              <div className="mb-3 flex flex-wrap gap-2 text-xs">
                <Link scroll={false} href="/sales/assets" className={!q.kind ? "font-semibold underline" : "underline text-charcoal/60"}>All</Link>
                {ASSET_KINDS.map((k) => <Link scroll={false} key={k} href={`/sales/assets?kind=${k}`} className={q.kind === k ? "font-semibold underline" : "underline text-charcoal/60"}>{ASSET_LABEL[k]}</Link>)}
              </div>
              <ul className="divide-y divide-black/5">
                {shown.length === 0 && <li className="py-4 text-sm text-charcoal/50">Nothing here yet.</li>}
                {shown.map((a) => {
                  const st = state(a, today);
                  const mine = isOwner || (a.branch_id !== null && ctx.branches.some((b) => b.id === a.branch_id));
                  return (
                    <li key={a.id} className="flex flex-wrap items-start justify-between gap-3 py-3">
                      <div className="min-w-0">
                        <p className="font-medium">{a.title} <span className="text-xs font-normal text-charcoal/50">· {ASSET_LABEL[a.kind]}{a.service_category ? ` · ${catName.get(a.service_category) ?? a.service_category}` : ""} · {a.branch_id ? bname.get(a.branch_id) ?? "branch" : "All branches"}</span></p>
                        <a href={a.url} target="_blank" rel="noopener noreferrer" className="block truncate text-xs underline text-charcoal/60">{a.url}</a>
                        {a.share_text && <p className="text-xs text-charcoal/50">Message: “…{a.share_text}”</p>}
                        <p className={`text-xs ${st.tone}`}>{st.label}{a.share_count ? ` · shared ${a.share_count}×` : ""}{a.source ? ` · source: ${a.source}` : ""}</p>
                      </div>
                      {canEdit && mine && (
                        <div className="flex gap-2 text-xs">
                          <Link href={`/sales/assets?edit=${a.id}`} className="underline">Edit</Link>
                          {isOwner && a.status === "draft" && (
                            <ActionForm action={assetStatusAction}><input type="hidden" name="id" value={a.id} /><input type="hidden" name="status" value="approved" />
                              <SubmitButton className="text-xs text-emerald underline">Approve</SubmitButton></ActionForm>
                          )}
                          <ActionForm action={assetStatusAction}><input type="hidden" name="id" value={a.id} /><input type="hidden" name="status" value="retired" />
                            <SubmitButton className="text-xs text-rose underline">Retire</SubmitButton></ActionForm>
                        </div>
                      )}
                    </li>
                  );
                })}
              </ul>
              <p className="mt-3 text-xs text-charcoal/50">Staff share an asset from a lead&apos;s page. Only approved assets inside their dates can be shared, and never with someone who opted out or is blocked. Nothing is sent automatically.</p>
            </section>
            {canEdit && (
              <section className="card p-5">
                <h2 className="mb-1 font-semibold">{editing ? "Edit asset" : "Add an asset"}</h2>
                <p className="mb-3 text-xs text-charcoal/50">Paste the real link (Instagram post, Drive folder, YouTube, your website). {isOwner ? "Tick approve to make it shareable now." : "It stays a draft until the owner approves it."}</p>
                <ActionForm key={editing?.id ?? "new"} action={saveAssetAction} className="space-y-2">
                  {editing && <input type="hidden" name="id" value={editing.id} />}
                  <select name="kind" className="field" defaultValue={editing?.kind ?? "portfolio"}>{ASSET_KINDS.map((k) => <option key={k} value={k}>{ASSET_LABEL[k]}</option>)}</select>
                  <input name="title" required placeholder="Title, e.g. Bridal looks 2026" defaultValue={editing?.title} className="field" />
                  <input name="url" required type="url" placeholder="https://…" defaultValue={editing?.url} className="field" />
                  <select name="branchId" className="field" defaultValue={editing?.branch_id ?? (isOwner ? "" : ownBranches[0]?.id)}>
                    {isOwner && <option value="">All branches</option>}
                    {ownBranches.map((b) => <option key={b.id} value={b.id}>{b.name}</option>)}
                  </select>
                  <select name="category" className="field" defaultValue={editing?.service_category ?? ""}>
                    <option value="">General (no service)</option>
                    {((cats ?? []) as { code: string; name: string }[]).map((c) => <option key={c.code} value={c.code}>{c.name}</option>)}
                  </select>
                  <input name="shareText" maxLength={500} placeholder="Message line, e.g. here are our bridal looks" defaultValue={editing?.share_text ?? ""} className="field" />
                  <div className="grid grid-cols-2 gap-2">
                    <label className="text-xs text-charcoal/60">From<input name="validFrom" type="date" defaultValue={editing?.valid_from ?? ""} className="field" /></label>
                    <label className="text-xs text-charcoal/60">Until (offers: required)<input name="validTo" type="date" defaultValue={editing?.valid_to ?? ""} className="field" /></label>
                  </div>
                  <select name="language" className="field" defaultValue={editing?.language ?? "en"}><option value="en">English</option><option value="hi">Hindi</option><option value="both">Both</option></select>
                  <input name="notes" placeholder="Notes (internal)" defaultValue={editing?.notes ?? ""} className="field" />
                  {isOwner && <label className="flex items-center gap-2 text-sm"><input type="checkbox" name="approve" defaultChecked={!editing || editing.status === "approved"} /> Approve now</label>}
                  <SubmitButton>{editing ? "Save changes" : "Add asset"}</SubmitButton>
                  {editing && <Link href="/sales/assets" className="ml-3 text-xs underline">Cancel</Link>}
                </ActionForm>
              </section>
            )}
          </div>
        </>
      ) : (
        <div className="grid gap-6 lg:grid-cols-2">
          {ctx.branches.map((b) => {
            const p = profiles.get(b.id);
            const editable = isOwner || (ctx.role === "manager");
            return (
              <section key={b.id} className="card p-5">
                <div className="mb-2 flex items-center justify-between gap-2">
                  <h2 className="font-semibold">{b.name}</h2>
                  {p?.verified_at
                    ? <span className="rounded-full bg-emerald-soft px-2 py-0.5 text-[11px] text-emerald">Confirmed {formatDate(p.verified_at)}</span>
                    : <span className="rounded-full bg-gold-soft px-2 py-0.5 text-[11px] text-[#7a6440]">{p ? "Not confirmed by owner" : "No details yet"}</span>}
                </div>
                {p?.source && <p className="mb-2 text-[11px] text-charcoal/50">Source: {p.source}</p>}
                {p?.maps_url && <a href={p.maps_url} target="_blank" rel="noopener noreferrer" className="mb-2 inline-block text-xs underline">Open map</a>}
                {editable ? (
                  <ActionForm action={branchProfileAction} className="space-y-2">
                    <input type="hidden" name="branchId" value={b.id} />
                    <textarea name="address" rows={2} placeholder="Full address" defaultValue={p?.address ?? ""} className="field" />
                    <input name="landmark" placeholder="Landmark" defaultValue={p?.landmark ?? ""} className="field" />
                    <input name="mapsUrl" type="url" placeholder="Google Maps link (https://…)" defaultValue={p?.maps_url ?? ""} className="field" />
                    <input name="reviewUrl" type="url" placeholder="Google review link (https://…)" defaultValue={p?.review_url ?? ""} className="field" />
                    <div className="grid grid-cols-2 gap-2">
                      <input name="phone" inputMode="tel" placeholder="Phone" defaultValue={p?.phone ?? ""} className="field" />
                      <input name="whatsapp" inputMode="tel" placeholder="WhatsApp" defaultValue={p?.whatsapp ?? ""} className="field" />
                    </div>
                    <input name="email" type="email" placeholder="Email" defaultValue={p?.email ?? ""} className="field" />
                    <input name="hoursNote" placeholder="Opening hours as told to customers" defaultValue={p?.hours_note ?? ""} className="field" />
                    <input name="parking" placeholder="Parking" defaultValue={p?.parking ?? ""} className="field" />
                    <textarea name="directions" rows={2} placeholder="How to find us" defaultValue={p?.directions ?? ""} className="field" />
                    <SubmitButton>{isOwner ? (p && !p.verified_at ? "Confirm and save" : "Save") : "Save (owner confirms)"}</SubmitButton>
                  </ActionForm>
                ) : (
                  <dl className="space-y-1 text-sm">
                    {[["Address", p?.address], ["Landmark", p?.landmark], ["Phone", p?.phone], ["WhatsApp", p?.whatsapp], ["Email", p?.email],
                      ["Hours", p?.hours_note], ["Parking", p?.parking], ["Directions", p?.directions]].map(([k, v]) => (
                      <div key={k}><dt className="text-xs text-charcoal/50">{k}</dt><dd>{v || "—"}</dd></div>
                    ))}
                  </dl>
                )}
              </section>
            );
          })}
          <p className="text-xs text-charcoal/50 lg:col-span-2">Details and hours come from your Google Business Profile. Booking slots follow the same hours. If you change hours on Google, ask for a re-sync.</p>
        </div>
      )}
    </AppShell>
  );
}
