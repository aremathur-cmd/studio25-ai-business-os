import Link from "next/link";
import { headers } from "next/headers";
import { AppShell } from "@/components/ui/AppShell";
import { StatCard } from "@/components/ui/StatCard";
import { ActionForm, SubmitButton } from "@/components/forms/ActionForm";
import { TokenCreate } from "@/components/crm/TokenCreate";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatDate, formatTime } from "@/lib/format";
import { WA_PURPOSES, WA_PURPOSE_LABEL, WA_STATUS_LABEL } from "@/lib/crm";
import {
  revokeTokenAction, saveWaTemplateAction, waMakeLeadAction, waQueueAction, waReplyAction, waSimulateAction,
  waTemplateAction, waTemplateStatusAction, waThreadAction,
} from "@/lib/crm/actions";

export const dynamic = "force-dynamic";

type Thread = { id: string; phone: string; name: string | null; branch_id: string | null; lead_id: string | null; status: string;
  assigned_to: string | null; last_in_at: string | null; last_message_at: string; last_preview: string | null; unread: number;
  is_spam: boolean; is_demo: boolean };
type Msg = { id: string; direction: "in" | "out"; body: string; template_key: string | null; purpose: string; status: string;
  status_note: string | null; sent_by: string | null; created_at: string };
type Template = { id: string; key: string; name: string; category: string; purpose: string; body: string; provider_name: string | null;
  status: string; approved_at: string | null };
type Person = { id: string; full_name: string; role: string };
type Appt = { id: string; ref: string; starts_at: string; status: string };
type Token = { id: string; label: string; token_hint: string; active: boolean; last_used_at: string | null };

const DAY = 24 * 60 * 60 * 1000;
const stamp = (iso: string) => `${formatDate(iso)} ${formatTime(iso)}`;

export default async function WhatsAppPage({ searchParams }: {
  searchParams: Promise<{ t?: string; tab?: string; f?: string; edit?: string }>;
}) {
  const ctx = await requireRole("owner", "manager", "receptionist");
  const q = await searchParams;
  const tab = q.tab === "templates" ? "templates" : q.tab === "setup" ? "setup" : "inbox";
  const filter = ["unread", "mine", "closed"].includes(q.f ?? "") ? q.f! : "open";
  const isOwner = ctx.role === "owner";
  const canManage = isOwner || ctx.role === "manager";
  const sb = await createClient();

  let threadQ = sb.from("wa_threads").select("id, phone, name, branch_id, lead_id, status, assigned_to, last_in_at, last_message_at, last_preview, unread, is_spam, is_demo")
    .order("last_message_at", { ascending: false }).limit(60);
  threadQ = filter === "closed" ? threadQ.eq("status", "closed") : threadQ.eq("status", "open");
  if (filter === "unread") threadQ = threadQ.gt("unread", 0);
  if (filter === "mine") threadQ = threadQ.eq("assigned_to", ctx.userId);

  const [{ data: tRows }, { data: sum }, { data: tplRows }, { data: people }, { data: s }] = await Promise.all([
    threadQ,
    sb.rpc("wa_summary"),
    sb.from("wa_templates").select("id, key, name, category, purpose, body, provider_name, status, approved_at").order("purpose").order("name"),
    sb.from("profiles").select("id, full_name, role").in("role", ["owner", "manager", "receptionist"]).order("full_name"),
    sb.from("comm_settings").select("live_communications_enabled, live_whatsapp_enabled").maybeSingle(),
  ]);
  const threads = (tRows ?? []) as Thread[];
  const summary = (sum ?? { open: 0, unread: 0, unanswered: 0, window_open: 0 }) as { open: number; unread: number; unanswered: number; window_open: number };
  const templates = (tplRows ?? []) as Template[];
  const approved = templates.filter((t) => t.status === "approved");
  const staff = ((people ?? []) as Person[]).filter((p) => p.full_name !== "MIRA (AI receptionist)");
  const live = Boolean(s?.live_communications_enabled && s?.live_whatsapp_enabled);
  const branchName = (id: string | null) => ctx.branches.find((b) => b.id === id)?.name ?? "No branch yet";
  const personName = (id: string | null) => staff.find((p) => p.id === id)?.full_name ?? "Unassigned";

  // The open conversation
  let current: Thread | null = null;
  let messages: Msg[] = [];
  let appts: Appt[] = [];
  let consent: { channel: string; granted: boolean }[] = [];
  if (tab === "inbox" && q.t) {
    const { data: one } = await sb.from("wa_threads").select("id, phone, name, branch_id, lead_id, status, assigned_to, last_in_at, last_message_at, last_preview, unread, is_spam, is_demo")
      .eq("id", q.t).maybeSingle();
    current = (one as Thread | null) ?? null;
    if (current) {
      const [{ data: m }, { data: a }, { data: c }] = await Promise.all([
        sb.from("wa_messages").select("id, direction, body, template_key, purpose, status, status_note, sent_by, created_at")
          .eq("thread_id", current.id).order("created_at").limit(200),
        sb.from("appointments").select("id, ref, starts_at, status").eq("phone", current.phone).gte("starts_at", new Date(Date.now() - 3 * DAY).toISOString())
          .order("starts_at").limit(10),
        sb.from("communication_consents").select("channel, granted").eq("phone", current.phone),
      ]);
      messages = (m ?? []) as Msg[];
      appts = (a ?? []) as Appt[];
      consent = (c ?? []) as { channel: string; granted: boolean }[];
    }
  }
  const windowOpen = Boolean(current?.last_in_at && Date.now() - new Date(current.last_in_at).getTime() < DAY);
  const waOptOut = consent.some((c) => c.channel === "whatsapp" && !c.granted);
  const mktOk = consent.some((c) => c.channel === "marketing" && c.granted);

  const h = await headers();
  const base = `${h.get("x-forwarded-proto") ?? "https"}://${h.get("host") ?? "studio25-ai-business-os.vercel.app"}`;
  const [{ data: toks }] = isOwner && tab === "setup"
    ? await Promise.all([sb.from("agent_tokens").select("id, label, token_hint, active, last_used_at").eq("scope", "whatsapp").order("created_at", { ascending: false })])
    : [{ data: [] }];
  const tokens = (toks ?? []) as Token[];
  const editing = templates.find((t) => t.id === q.edit);

  const tabLink = (t: string, label: string) => (
    <Link scroll={false} href={`/sales/whatsapp${t === "inbox" ? "" : `?tab=${t}`}`}
      className={`rounded-full px-3 py-1.5 text-sm ${tab === t ? "bg-charcoal text-white" : "border border-black/10"}`}>{label}</Link>
  );

  return (
    <AppShell ctx={ctx} title="WhatsApp Conversations" subtitle="OS 11 · Sales & Customer Engagement · Phase E">
      <section className="mb-5 grid grid-cols-2 gap-3 lg:grid-cols-4">
        <StatCard label="Open conversations" value={String(summary.open)} />
        <StatCard label="Unread messages" value={String(summary.unread)} tone={summary.unread > 0 ? "gold" : "default"} />
        <StatCard label="Waiting for a reply" value={String(summary.unanswered)} tone={summary.unanswered > 0 ? "gold" : "default"} hint="Customer wrote last" />
        <StatCard label="Sending" value={live ? "Live" : "Demo"} tone={live ? "emerald" : "default"} hint={live ? "Messages are sent through n8n" : "Saved here, nothing is sent"} />
      </section>

      {!live && (
        <p className="mb-4 rounded-xl border border-gold/40 bg-gold-soft px-4 py-2 text-xs text-[#7a6440]">
          Demo mode: replies and templates are saved in the conversation and the lead&apos;s timeline, marked &quot;Demo — not sent&quot;. Nothing reaches a customer until the owner turns on live WhatsApp (Phase G).
        </p>
      )}

      <nav className="mb-4 flex flex-wrap gap-2">
        {tabLink("inbox", "Inbox")}
        {tabLink("templates", `Templates (${approved.length} approved)`)}
        {canManage && tabLink("setup", "Setup & demo")}
      </nav>

      {tab === "inbox" && (
        <div className="grid gap-4 xl:grid-cols-3">
          <section className="card p-3">
            <div className="mb-2 flex flex-wrap gap-1 text-xs">
              {[["open", "Open"], ["unread", "Unread"], ["mine", "Mine"], ["closed", "Closed"]].map(([k, l]) => (
                <Link scroll={false} key={k} href={`/sales/whatsapp?f=${k}`} className={`rounded-full px-2.5 py-1 ${filter === k ? "bg-charcoal text-white" : "border border-black/10"}`}>{l}</Link>
              ))}
            </div>
            <ul className="divide-y divide-black/5">
              {threads.length === 0 && <li className="py-6 text-center text-xs text-charcoal/50">No conversations here.{canManage && <> Try one from <Link className="underline" href="/sales/whatsapp?tab=setup">Setup &amp; demo</Link>.</>}</li>}
              {threads.map((t) => {
                const waiting = t.last_preview && !t.last_preview.startsWith("You: ") && t.last_preview !== "Opted out (STOP)";
                return (
                  <li key={t.id}>
                    <Link scroll={false} href={`/sales/whatsapp?f=${filter}&t=${t.id}`} className={`block rounded-lg px-2 py-2 ${current?.id === t.id ? "bg-black/5" : "hover:bg-black/[0.03]"}`}>
                      <div className="flex items-center justify-between gap-2">
                        <span className="truncate text-sm font-medium">{t.name ?? `+91 ${t.phone}`}</span>
                        <span className="shrink-0 text-[11px] text-charcoal/50">{formatTime(t.last_message_at)}</span>
                      </div>
                      <div className="flex items-center justify-between gap-2">
                        <span className="truncate text-xs text-charcoal/60">{t.last_preview}</span>
                        {t.unread > 0 && <span className="shrink-0 rounded-full bg-emerald px-1.5 text-[10px] text-white">{t.unread}</span>}
                      </div>
                      <div className="mt-0.5 flex flex-wrap gap-1 text-[10px] text-charcoal/50">
                        <span>{branchName(t.branch_id)}</span>
                        {waiting && <span className="text-[#7a6440]">· waiting</span>}
                        {t.is_spam && <span className="text-rose">· spam</span>}
                        {t.is_demo && <span>· demo</span>}
                      </div>
                    </Link>
                  </li>
                );
              })}
            </ul>
          </section>

          <section className="card p-4 xl:col-span-2">
            {!current ? (
              <p className="py-16 text-center text-sm text-charcoal/50">Choose a conversation.</p>
            ) : (
              <>
                <header className="mb-3 flex flex-wrap items-start justify-between gap-3 border-b border-black/5 pb-3">
                  <div>
                    <h2 className="font-semibold">{current.name ?? "Unknown"} <span className="text-sm font-normal text-charcoal/60">+91 {current.phone}</span></h2>
                    <p className="text-xs text-charcoal/60">
                      {branchName(current.branch_id)} · {personName(current.assigned_to)} ·{" "}
                      {current.lead_id ? <Link className="underline" href={`/sales/leads/${current.lead_id}`}>Open lead</Link> : "No lead yet"}
                    </p>
                    <p className="mt-1 text-[11px]">
                      {waOptOut ? <span className="text-rose">Opted out of WhatsApp — no messages</span>
                        : windowOpen ? <span className="text-emerald">Reply window open until {stamp(new Date(new Date(current.last_in_at!).getTime() + DAY).toISOString())}</span>
                        : <span className="text-[#7a6440]">Reply window closed — approved templates only</span>}
                      {" · "}{mktOk ? "Marketing consent given" : "No marketing consent"}
                    </p>
                  </div>
                  <div className="flex flex-wrap gap-2">
                    {current.unread > 0 && (
                      <ActionForm action={waThreadAction}><input type="hidden" name="thread" value={current.id} /><input type="hidden" name="action" value="read" />
                        <SubmitButton className="btn border border-black/10 text-xs">Mark read</SubmitButton></ActionForm>
                    )}
                    <ActionForm action={waThreadAction}><input type="hidden" name="thread" value={current.id} />
                      <input type="hidden" name="action" value={current.status === "open" ? "close" : "reopen"} />
                      <SubmitButton className="btn border border-black/10 text-xs">{current.status === "open" ? "Close" : "Reopen"}</SubmitButton></ActionForm>
                  </div>
                </header>

                <ol className="mb-4 max-h-[28rem] space-y-2 overflow-y-auto pr-1">
                  {messages.map((m) => (
                    <li key={m.id} className={`flex ${m.direction === "out" ? "justify-end" : "justify-start"}`}>
                      <div className={`max-w-[80%] rounded-2xl px-3 py-2 text-sm ${m.direction === "out" ? (m.status === "simulated" ? "border border-dashed border-black/20 bg-white" : "bg-emerald/10") : "bg-black/5"}`}>
                        <p className="whitespace-pre-wrap break-words">{m.body}</p>
                        <p className="mt-1 text-[10px] text-charcoal/50">
                          {formatTime(m.created_at)} {formatDate(m.created_at)}
                          {m.direction === "out" && <> · {WA_STATUS_LABEL[m.status] ?? m.status}{m.template_key && ` · ${m.template_key}`}{m.sent_by && ` · ${personName(m.sent_by)}`}</>}
                          {m.purpose === "opt_out" && <span className="text-rose"> · opted out</span>}
                        </p>
                        {m.status === "failed" && m.status_note && <p className="text-[10px] text-rose">{m.status_note}</p>}
                      </div>
                    </li>
                  ))}
                </ol>

                {current.is_spam ? <p className="text-xs text-rose">This number is blocked as spam. Messages are kept but cannot be answered.</p>
                : waOptOut ? <p className="text-xs text-rose">This customer opted out. Do not message them unless they write again and agree.</p>
                : (
                  <div className="grid gap-3 lg:grid-cols-2">
                    <ActionForm action={waReplyAction} className="space-y-2">
                      <input type="hidden" name="thread" value={current.id} /><input type="hidden" name="leadId" value={current.lead_id ?? ""} />
                      <textarea name="body" rows={3} required disabled={!windowOpen} className="field w-full"
                        placeholder={windowOpen ? "Type a reply…" : "More than 24 hours since the customer wrote. Use a template."} />
                      <SubmitButton>{live ? "Send" : "Save reply (demo)"}</SubmitButton>
                    </ActionForm>
                    <ActionForm action={waTemplateAction} className="space-y-2">
                      <input type="hidden" name="thread" value={current.id} /><input type="hidden" name="leadId" value={current.lead_id ?? ""} />
                      <select name="template" required className="field w-full" defaultValue="">
                        <option value="" disabled>Choose an approved template…</option>
                        {approved.map((t) => (
                          <option key={t.key} value={t.key} disabled={t.category === "marketing" && !mktOk}>
                            {t.name}{t.category === "marketing" ? (mktOk ? " (marketing)" : " (needs marketing consent)") : ""}
                          </option>
                        ))}
                      </select>
                      <select name="appointment" className="field w-full" defaultValue="">
                        <option value="">No appointment</option>
                        {appts.map((a) => <option key={a.id} value={a.id}>{a.ref} · {stamp(a.starts_at)} · {a.status}</option>)}
                      </select>
                      <SubmitButton className="btn border border-black/10">Use template</SubmitButton>
                      {approved.length === 0 && <p className="text-[11px] text-charcoal/50">No approved templates yet. The owner approves them under Templates.</p>}
                    </ActionForm>
                  </div>
                )}

                <details className="mt-4 rounded-xl border border-black/5 p-3 text-sm">
                  <summary className="cursor-pointer text-xs font-medium">Branch, owner and lead</summary>
                  <div className="mt-3 grid gap-3 md:grid-cols-3">
                    <ActionForm action={waThreadAction} className="space-y-1">
                      <input type="hidden" name="thread" value={current.id} /><input type="hidden" name="action" value="branch" />
                      <select name="value" className="field w-full" defaultValue={current.branch_id ?? ""} required>
                        <option value="" disabled>Branch…</option>
                        {ctx.branches.map((b) => <option key={b.id} value={b.id}>{b.name}</option>)}
                      </select>
                      <SubmitButton className="btn border border-black/10 text-xs">Set branch</SubmitButton>
                    </ActionForm>
                    <ActionForm action={waThreadAction} className="space-y-1">
                      <input type="hidden" name="thread" value={current.id} /><input type="hidden" name="action" value="assign" />
                      <select name="value" className="field w-full" defaultValue={current.assigned_to ?? ""}>
                        <option value="">Unassigned</option>
                        {staff.map((p) => <option key={p.id} value={p.id}>{p.full_name}</option>)}
                      </select>
                      <SubmitButton className="btn border border-black/10 text-xs">Assign</SubmitButton>
                    </ActionForm>
                    {!current.lead_id && !current.is_spam && (
                      <ActionForm action={waMakeLeadAction} className="space-y-1">
                        <input type="hidden" name="thread" value={current.id} />
                        <input name="name" defaultValue={current.name ?? ""} placeholder="Name" className="field w-full" />
                        <input name="interest" placeholder="Interested in, e.g. keratin" className="field w-full" />
                        <select name="branch" required className="field w-full" defaultValue={current.branch_id ?? ""}>
                          <option value="" disabled>Branch…</option>
                          {ctx.branches.map((b) => <option key={b.id} value={b.id}>{b.name}</option>)}
                        </select>
                        <SubmitButton className="btn border border-black/10 text-xs">Make lead</SubmitButton>
                      </ActionForm>
                    )}
                  </div>
                </details>
              </>
            )}
          </section>
        </div>
      )}

      {tab === "templates" && (
        <div className="grid gap-6 xl:grid-cols-3">
          <section className="space-y-3 xl:col-span-2">
            <p className="text-xs text-charcoal/60">
              WhatsApp needs a pre-approved template to start a conversation or to write after 24 hours. Placeholders such as {"{{name}}"}, {"{{date}}"}, {"{{time}}"}, {"{{service}}"}, {"{{ref}}"}, {"{{branch}}"}, {"{{address}}"}, {"{{map}}"}, {"{{review}}"} and {"{{branch_phone}}"} are filled in automatically; a template is refused if a detail is missing.
              Any edit sends a template back to draft until the owner approves it again.
            </p>
            {templates.length === 0 && <p className="card p-5 text-sm text-charcoal/60">No templates yet.</p>}
            {templates.map((t) => (
              <article key={t.id} className="card p-4">
                <div className="mb-1 flex flex-wrap items-center justify-between gap-2">
                  <h3 className="font-medium">{t.name} <span className="text-xs font-normal text-charcoal/50">{t.key}</span></h3>
                  <span className={`text-xs ${t.status === "approved" ? "text-emerald" : t.status === "draft" ? "text-[#7a6440]" : "text-charcoal/40"}`}>
                    {t.status === "approved" ? "Approved" : t.status === "draft" ? "Draft — needs owner approval" : "Retired"}
                  </span>
                </div>
                <p className="mb-2 text-[11px] text-charcoal/50">{t.category === "marketing" ? "Marketing (needs opt-in)" : "Utility"} · {WA_PURPOSE_LABEL[t.purpose] ?? t.purpose}
                  {t.provider_name ? ` · provider name ${t.provider_name}` : " · provider name not set (needed to go live)"}</p>
                <p className="whitespace-pre-wrap rounded-lg bg-black/[0.03] p-3 text-sm">{t.body}</p>
                {canManage && (
                  <div className="mt-2 flex flex-wrap gap-2">
                    {isOwner && t.status !== "approved" && (
                      <ActionForm action={waTemplateStatusAction}><input type="hidden" name="id" value={t.id} /><input type="hidden" name="status" value="approved" />
                        <SubmitButton className="btn-primary text-xs">Approve</SubmitButton></ActionForm>
                    )}
                    {t.status !== "retired" && (
                      <ActionForm action={waTemplateStatusAction}><input type="hidden" name="id" value={t.id} /><input type="hidden" name="status" value="retired" />
                        <SubmitButton className="btn border border-black/10 text-xs">Retire</SubmitButton></ActionForm>
                    )}
                    <Link href={`/sales/whatsapp?tab=templates&edit=${t.id}`} className="btn border border-black/10 text-xs">Edit</Link>
                  </div>
                )}
              </article>
            ))}
          </section>
          {canManage && (
            <section className="card h-fit p-5">
              <h2 className="mb-3 font-semibold">{editing ? `Edit “${editing.name}”` : "New template"}</h2>
              <ActionForm action={saveWaTemplateAction} className="space-y-2 text-sm" key={editing?.id ?? "new"}>
                {editing && <input type="hidden" name="id" value={editing.id} />}
                {!editing && <input name="key" required placeholder="Key, e.g. spa_followup" className="field w-full" />}
                <input name="name" required defaultValue={editing?.name} placeholder="Name" className="field w-full" />
                <div className="grid grid-cols-2 gap-2">
                  <select name="category" defaultValue={editing?.category ?? "utility"} className="field">
                    <option value="utility">Utility</option><option value="marketing">Marketing</option>
                  </select>
                  <select name="purpose" defaultValue={editing?.purpose ?? "general"} className="field">
                    {WA_PURPOSES.map((p) => <option key={p} value={p}>{WA_PURPOSE_LABEL[p]}</option>)}
                  </select>
                </div>
                <textarea name="body" required rows={6} defaultValue={editing?.body} placeholder="Hi {{name}}, …" className="field w-full" />
                <input name="providerName" defaultValue={editing?.provider_name ?? ""} placeholder="Name approved at the provider (optional)" className="field w-full" />
                <SubmitButton>Save draft</SubmitButton>
                {editing && <Link href="/sales/whatsapp?tab=templates" className="ml-2 text-xs underline">Cancel</Link>}
              </ActionForm>
            </section>
          )}
        </div>
      )}

      {tab === "setup" && canManage && (
        <div className="grid gap-6 xl:grid-cols-3">
          <section className="space-y-6 xl:col-span-2">
            <div className="card p-5">
              <h2 className="mb-1 font-semibold">Try it: a message from a customer</h2>
              <p className="mb-3 text-xs text-charcoal/50">Adds a conversation as if this person had written on WhatsApp. It is marked as demo. Write &quot;STOP&quot; to see an opt-out.</p>
              <ActionForm action={waSimulateAction} className="grid gap-2 text-sm md:grid-cols-2">
                <input name="phone" required placeholder="10-digit mobile" className="field" inputMode="numeric" />
                <input name="name" placeholder="Name" className="field" />
                <select name="branch" className="field" defaultValue={ctx.branches[0]?.id ?? ""}>
                  {isOwner && <option value="">No branch yet</option>}
                  {ctx.branches.map((b) => <option key={b.id} value={b.id}>{b.name}</option>)}
                </select>
                <input name="text" required placeholder="e.g. Hi, how much is keratin?" className="field" />
                <div><SubmitButton>Add message</SubmitButton></div>
              </ActionForm>
            </div>
            <div className="card p-5">
              <h2 className="mb-1 font-semibold">Booking confirmations and reminders</h2>
              <p className="mb-3 text-xs text-charcoal/50">Prepares a confirmation for each upcoming booking, a reminder the day before and a note after a no-show, using the approved templates. Each is prepared once. In demo mode they are saved, not sent; when live, n8n runs this every hour.</p>
              <ActionForm action={waQueueAction}><SubmitButton>Prepare messages now</SubmitButton></ActionForm>
            </div>
            <div className="card p-5">
              <h2 className="mb-2 font-semibold">Connecting a WhatsApp provider (via n8n)</h2>
              <p className="mb-3 text-xs text-charcoal/50">n8n receives the provider&apos;s webhook (AiSensy, Interakt or Meta Cloud API), turns it into the simple shape below and posts it here with header <code>x-wa-token</code>. Setup guide: docs/whatsapp-inbox.md.</p>
              <ul className="space-y-2 text-sm">
                <li><code className="break-all text-xs">{base}/api/webhooks/whatsapp</code><span className="block text-xs text-charcoal/60">Incoming messages and delivery receipts.</span></li>
                <li><code className="break-all text-xs">{base}/api/webhooks/whatsapp/outbox</code><span className="block text-xs text-charcoal/60">Messages waiting to be sent (empty in demo mode).</span></li>
                <li><code className="break-all text-xs">{base}/api/webhooks/whatsapp/sent</code><span className="block text-xs text-charcoal/60">Tell the app the provider accepted a message.</span></li>
              </ul>
            </div>
          </section>
          <section className="space-y-6">
            {isOwner && (
              <div className="card p-5">
                <h2 className="mb-1 font-semibold">WhatsApp connection tokens</h2>
                <p className="mb-3 text-xs text-charcoal/50">Separate from MIRA&apos;s tokens. Shown once; only a fingerprint is stored.</p>
                <TokenCreate scope="whatsapp" />
                <ul className="divide-y divide-black/5 text-sm">
                  {tokens.length === 0 && <li className="py-2 text-xs text-charcoal/50">No tokens yet.</li>}
                  {tokens.map((t) => (
                    <li key={t.id} className="flex items-start justify-between gap-2 py-2">
                      <span>{t.label} <span className="text-xs text-charcoal/50">…{t.token_hint}</span>
                        <span className="block text-[11px] text-charcoal/50">{t.active ? `Last used ${t.last_used_at ? stamp(t.last_used_at) : "never"}` : "Revoked"}</span></span>
                      {t.active && (
                        <ActionForm action={revokeTokenAction}><input type="hidden" name="id" value={t.id} />
                          <SubmitButton className="text-xs text-rose underline">Revoke</SubmitButton></ActionForm>
                      )}
                    </li>
                  ))}
                </ul>
              </div>
            )}
            <div className="card p-5 text-xs text-charcoal/60">
              <h2 className="mb-1 text-sm font-semibold text-charcoal">Rules the inbox always keeps</h2>
              <ul className="list-disc space-y-1 pl-4">
                <li>Nothing is sent while live WhatsApp is off.</li>
                <li>Free text only within 24 hours of the customer&apos;s message; otherwise an approved template.</li>
                <li>Promotional templates only to customers who opted in to marketing.</li>
                <li>&quot;STOP&quot; (or &quot;band karo&quot;) withdraws consent at once; do-not-contact and spam numbers are never messaged.</li>
                <li>Every message appears on the lead&apos;s timeline.</li>
              </ul>
            </div>
          </section>
        </div>
      )}
    </AppShell>
  );
}
