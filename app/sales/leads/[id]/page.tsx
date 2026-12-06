import Link from "next/link";
import { notFound } from "next/navigation";
import { AppShell } from "@/components/ui/AppShell";
import { ActionForm, SubmitButton } from "@/components/forms/ActionForm";
import { DataTable } from "@/components/inventory/DataTable";
import { LeadBadges } from "@/components/crm/LeadBadges";
import { ShareAsset } from "@/components/crm/ShareAsset";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatBusinessDate, formatDate, formatINR, formatTime } from "@/lib/format";
import { ASSET_LABEL, isOpen, STAGE_LABEL } from "@/lib/crm";
import {
  assignLeadAction, completeFollowupAction, consentAction, followupAction, logActivityAction, markSpamAction, moveLeadAction, notSpamAction,
} from "@/lib/crm/actions";

export const dynamic = "force-dynamic";

type Lead = { id: string; lead_no: string; full_name: string; phone: string; whatsapp: string | null; email: string | null; language: string;
  branch_id: string | null; source_code: string; ad_name: string | null; service_category: string | null; service_interest: string | null;
  budget: number | null; est_value: number; preferred_at: string | null; stage: string; score: number; temperature: string; high_value: boolean;
  assigned_to: string | null; next_action: string | null; next_action_at: string | null; last_contact_at: string | null; contact_attempts: number;
  inbound_replies: number; objections: string[]; is_spam: boolean; spam_flags: string[]; customer_id: string | null; lost_reason: string | null; is_demo: boolean; created_at: string;
  campaigns: { name: string; channel: string } | null; lead_sources: { name: string } | null };
type Activity = { id: number; kind: string; summary: string; created_at: string; actor: string | null; details: Record<string, unknown> };
type Task = { id: string; kind: string; due_at: string; status: string; note: string | null; outcome: string | null; assigned_to: string | null };

const ICON: Record<string, string> = { created: "✦", note: "✎", call_in: "☎↓", call_out: "☎↑", missed_call: "☎✕", whatsapp_in: "💬↓",
  whatsapp_out: "💬↑", info_shared: "↗", stage: "→", assignment: "👤", followup: "⏰", consent: "✓", conversion: "₹", system: "·" };

export default async function LeadPage({ params }: { params: Promise<{ id: string }> }) {
  const ctx = await requireRole("owner", "manager", "receptionist");
  const { id } = await params;
  if (!/^[0-9a-f-]{36}$/i.test(id)) notFound();
  const sb = await createClient();
  const { data } = await sb.from("leads").select("*, campaigns(name, channel), lead_sources(name)").eq("id", id).maybeSingle();
  if (!data) notFound();
  const l = data as unknown as Lead;
  const [{ data: acts }, { data: tasks }, { data: consents }, { data: supp }, { data: conv }, { data: people }, { data: staff }] = await Promise.all([
    sb.from("lead_activities").select("id, kind, summary, created_at, actor, details").eq("lead_id", id).order("created_at", { ascending: false }),
    sb.from("followup_tasks").select("id, kind, due_at, status, note, outcome, assigned_to").eq("lead_id", id).order("due_at", { ascending: false }),
    sb.from("communication_consents").select("channel, granted, recorded_at").eq("phone", l.phone),
    sb.from("contact_suppression").select("reason, created_at").eq("phone", l.phone).maybeSingle(),
    sb.from("lead_conversions").select("invoiced, collected, refunded, business_date, invoices(invoice_no)").eq("lead_id", id),
    sb.from("profiles").select("id, full_name, role"),
    l.branch_id ? sb.from("user_branch_access").select("user_id").eq("branch_id", l.branch_id) : Promise.resolve({ data: [] }),
  ]);
  const istToday = new Intl.DateTimeFormat("en-CA", { timeZone: "Asia/Kolkata" }).format(new Date());
  const { data: assetRows } = await sb.from("marketing_assets").select("id, title, kind, branch_id, service_category, valid_from, valid_to")
    .eq("status", "approved").order("title");
  // Shareable now: approved, inside its dates, for this lead's branch or every branch; this service first
  const shareable = ((assetRows ?? []) as { id: string; title: string; kind: string; branch_id: string | null; service_category: string | null;
      valid_from: string | null; valid_to: string | null }[])
    .filter((a) => (!a.valid_from || a.valid_from <= istToday) && (!a.valid_to || a.valid_to >= istToday) && (!a.branch_id || !l.branch_id || a.branch_id === l.branch_id))
    .sort((a, b) => Number(b.service_category === l.service_category) - Number(a.service_category === l.service_category));
  const pname = new Map(((people ?? []) as { id: string; full_name: string }[]).map((p) => [p.id, p.full_name]));
  const assignable = ((people ?? []) as { id: string; full_name: string; role: string }[]).filter((p) =>
    p.role === "owner" || (["manager", "receptionist"].includes(p.role) && ((staff ?? []) as { user_id: string }[]).some((s) => s.user_id === p.id)));
  const open = isOpen(l.stage);
  const branch = ctx.branches.find((b) => b.id === l.branch_id);
  const consentMap = new Map(((consents ?? []) as { channel: string; granted: boolean }[]).map((c) => [c.channel, c.granted]));
  const conversions = (conv ?? []) as unknown as { invoiced: number; collected: number; refunded: number; business_date: string; invoices: { invoice_no: string } | null }[];

  return (
    <AppShell ctx={ctx} title={l.full_name} subtitle={`${l.lead_no} · ${STAGE_LABEL[l.stage]} · ${branch?.name ?? "no branch"}`}>
      <Link href="/sales/leads" className="mb-4 inline-block text-sm underline">← Lead inbox</Link>
      <div className="grid gap-6 lg:grid-cols-3">
        <section className="space-y-6 lg:col-span-2">
          <div className="card p-5">
            <div className="mb-3 flex flex-wrap items-center gap-2"><LeadBadges lead={l} /></div>
            {!l.is_spam && l.spam_flags.length > 0 && (
              <div className="mb-3 rounded-xl bg-rose-soft p-3 text-sm text-rose">
                <p className="font-medium">Possible spam — please check before calling back</p>
                <ul className="mt-1 list-disc pl-5 text-xs">{l.spam_flags.map((f) => <li key={f}>{f}</li>)}</ul>
                <p className="mt-1 text-xs">The app never blocks on its own. If it is a real customer, clear the warning; if not, mark it as spam below.</p>
                <ActionForm action={notSpamAction} className="mt-2">
                  <input type="hidden" name="id" value={l.id} />
                  <SubmitButton className="btn border border-rose/30 bg-white text-rose">Not spam — clear warning</SubmitButton>
                </ActionForm>
              </div>
            )}
            {l.is_spam && <p className="mb-3 rounded-xl bg-rose-soft p-3 text-sm text-rose">This number is blocked as spam. No callbacks or follow-ups are made. An owner or manager can unblock it on the Missed Calls page.</p>}
            <dl className="grid grid-cols-2 gap-x-6 gap-y-2 text-sm sm:grid-cols-3">
              <div><dt className="text-xs text-charcoal/50">Mobile · WhatsApp</dt><dd>{l.phone}{l.whatsapp && l.whatsapp !== l.phone ? ` · ${l.whatsapp}` : ""}</dd></div>
              <div><dt className="text-xs text-charcoal/50">Source</dt><dd>{l.lead_sources?.name}{l.campaigns ? ` · ${l.campaigns.name}` : ""}</dd></div>
              <div><dt className="text-xs text-charcoal/50">Language</dt><dd className="capitalize">{l.language}</dd></div>
              <div><dt className="text-xs text-charcoal/50">Interest</dt><dd>{l.service_interest ?? l.service_category ?? "—"}</dd></div>
              <div><dt className="text-xs text-charcoal/50">Estimated value · budget</dt><dd>{formatINR(l.est_value)}{l.budget ? ` · ${formatINR(l.budget)}` : ""}</dd></div>
              <div><dt className="text-xs text-charcoal/50">Preferred</dt><dd>{l.preferred_at ? `${formatBusinessDate(l.preferred_at.slice(0, 10))} ${formatTime(l.preferred_at)}` : "—"}</dd></div>
              <div><dt className="text-xs text-charcoal/50">Owner</dt><dd>{pname.get(l.assigned_to ?? "") ?? "—"}</dd></div>
              <div><dt className="text-xs text-charcoal/50">Next action</dt><dd>{l.next_action ?? "—"}{l.next_action_at ? ` · ${formatDate(l.next_action_at)} ${formatTime(l.next_action_at)}` : ""}</dd></div>
              <div><dt className="text-xs text-charcoal/50">Attempts · replies</dt><dd>{l.contact_attempts} · {l.inbound_replies}</dd></div>
              {l.customer_id && <div><dt className="text-xs text-charcoal/50">Customer</dt><dd>Existing customer</dd></div>}
              {l.lost_reason && <div><dt className="text-xs text-charcoal/50">Lost because</dt><dd>{l.lost_reason}</dd></div>}
              {l.objections.length > 0 && <div className="col-span-2"><dt className="text-xs text-charcoal/50">Objections</dt><dd>{l.objections.join(" · ")}</dd></div>}
            </dl>
            {conversions.length > 0 && (
              <div className="mt-4 rounded-xl bg-emerald-soft p-3 text-sm text-emerald">
                {conversions.map((c) => (
                  <p key={c.invoices?.invoice_no}>Paid business: {c.invoices?.invoice_no} on {formatBusinessDate(c.business_date)} — invoiced {formatINR(c.invoiced)}, collected {formatINR(c.collected)}{Number(c.refunded) ? `, refunded ${formatINR(c.refunded)}` : ""}</p>
                ))}
              </div>
            )}
          </div>

          <div className="card p-5">
            <h2 className="mb-3 font-semibold">Timeline</h2>
            <ol className="space-y-3">
              {((acts ?? []) as Activity[]).map((a) => (
                <li key={a.id} className="flex gap-3 text-sm">
                  <span className="w-8 shrink-0 text-center text-charcoal/50">{ICON[a.kind] ?? "·"}</span>
                  <div>
                    <p>{a.summary}</p>
                    <p className="text-xs text-charcoal/45">{formatDate(a.created_at)} {formatTime(a.created_at)}{a.actor ? ` · ${pname.get(a.actor) ?? ""}` : ""}
                      {a.details?.demo ? " · demo record" : ""}</p>
                  </div>
                </li>
              ))}
            </ol>
          </div>

          <div className="card p-5">
            <h2 className="mb-3 font-semibold">Follow-ups</h2>
            <DataTable head={["When", "Type", "Note", "Status"]} left={4}
              rows={((tasks ?? []) as Task[]).map((t) => [
                `${formatDate(t.due_at)} ${formatTime(t.due_at)}`, t.kind.replace("_", " "), t.note ?? "",
                t.status === "open" ? (
                  <ActionForm key="c" action={completeFollowupAction} className="flex flex-wrap gap-1">
                    <input type="hidden" name="taskId" value={t.id} /><input type="hidden" name="leadId" value={l.id} />
                    <input name="outcome" required maxLength={300} placeholder="What happened" className="field py-1 text-xs" />
                    <SubmitButton className="text-xs underline" name="status" value="done">Done</SubmitButton>
                    <SubmitButton className="text-xs underline" name="status" value="skipped">Skip</SubmitButton>
                  </ActionForm>
                ) : <span key="s" className="text-xs text-charcoal/60">{t.status}{t.outcome ? ` — ${t.outcome}` : ""}</span>,
              ])} empty="No follow-ups." />
          </div>
        </section>

        <aside className="space-y-6">
          {open && (
            <Link href={`/sales/appointments?branch=${branch?.code ?? ""}&lead=${l.id}`} className="btn-primary w-full">Book an appointment</Link>
          )}
          {open && (
            <div className="card p-5">
              <h3 className="mb-2 font-semibold">Record a conversation</h3>
              <p className="mb-2 text-xs text-charcoal/50">For calls and chats that already happened. Demo mode sends nothing.</p>
              <ActionForm action={logActivityAction} className="space-y-2">
                <input type="hidden" name="id" value={l.id} />
                <select name="kind" className="field">
                  <option value="call_out">Called the customer</option><option value="call_in">Customer called</option>
                  <option value="whatsapp_out">WhatsApp sent</option><option value="whatsapp_in">Customer replied on WhatsApp</option>
                  <option value="info_shared">Shared information</option><option value="note">Note</option>
                </select>
                <select name="reached" className="field" defaultValue=""><option value="">Reached? (calls)</option><option value="yes">Reached</option><option value="no">No answer</option></select>
                <textarea name="summary" required maxLength={1000} rows={2} placeholder="What was said or shared" className="field" />
                <input name="objection" maxLength={200} placeholder="Objection, if any" className="field" />
                <SubmitButton>Add to timeline</SubmitButton>
              </ActionForm>
            </div>
          )}
          {open && (
            <div className="card p-5">
              <h3 className="mb-2 font-semibold">Move stage</h3>
              <ActionForm action={moveLeadAction} className="space-y-2">
                <input type="hidden" name="id" value={l.id} />
                <select name="stage" defaultValue={l.stage} className="field">
                  {Object.entries(STAGE_LABEL).filter(([k]) => k !== "converted").map(([k, v]) => <option key={k} value={k}>{v}</option>)}
                </select>
                <input name="nextAction" maxLength={200} defaultValue={l.next_action ?? ""} placeholder="Next action" className="field" />
                <input name="nextAt" type="datetime-local" className="field" />
                <input name="lostReason" maxLength={200} placeholder="Reason (needed for lost / not interested)" className="field" />
                <SubmitButton>Save</SubmitButton>
              </ActionForm>
              <p className="mt-2 text-xs text-charcoal/50">Paid business is set automatically when the invoice is paid and verified.</p>
            </div>
          )}
          {open && (
            <div className="card p-5">
              <h3 className="mb-2 font-semibold">Schedule a follow-up</h3>
              <ActionForm action={followupAction} className="space-y-2">
                <input type="hidden" name="id" value={l.id} />
                <input name="due" type="datetime-local" required className="field" />
                <select name="kind" className="field">
                  <option value="call">Call</option><option value="whatsapp">WhatsApp</option><option value="callback">Callback requested</option>
                  <option value="visit_reminder">Visit reminder</option>
                </select>
                <input name="note" maxLength={200} placeholder="What to do" className="field" />
                <SubmitButton>Schedule</SubmitButton>
              </ActionForm>
            </div>
          )}
          {open && (ctx.role === "owner" || ctx.role === "manager") && (
            <div className="card p-5">
              <h3 className="mb-2 font-semibold">Assign</h3>
              <ActionForm action={assignLeadAction} className="flex gap-2">
                <input type="hidden" name="id" value={l.id} />
                <select name="profileId" defaultValue={l.assigned_to ?? ""} className="field">
                  {assignable.map((p) => <option key={p.id} value={p.id}>{p.full_name}</option>)}
                </select>
                <SubmitButton>Assign</SubmitButton>
              </ActionForm>
            </div>
          )}
          {!l.is_spam && (
            <div className="card p-5">
              <h3 className="mb-1 font-semibold">Share info</h3>
              <p className="mb-2 text-xs text-charcoal/50">Approved portfolios, pages and offers only. You send it from your own WhatsApp.</p>
              <ShareAsset leadId={l.id} assets={shareable} labels={ASSET_LABEL} />
            </div>
          )}
          {open && !l.customer_id && (
            <div className="card p-5">
              <h3 className="mb-1 font-semibold">Spam or unwanted call?</h3>
              <p className="mb-2 text-xs text-charcoal/50">Blocks the number, closes this lead and cancels its follow-ups. Future calls from it are logged but get no callback. Separate from opt-out, which is for customers who asked not to be contacted.</p>
              <ActionForm action={markSpamAction} className="space-y-2">
                <input type="hidden" name="leadId" value={l.id} />
                <select name="reason" required className="field" defaultValue="">
                  <option value="" disabled>Why?</option>
                  <option>Telemarketing or sales call</option><option>Wrong number</option><option>Robocall or silent call</option>
                  <option>Abusive or prank caller</option><option>Job seeker or vendor, not a customer</option>
                </select>
                <SubmitButton className="btn border border-rose/30 text-rose">Mark as spam</SubmitButton>
              </ActionForm>
            </div>
          )}
          <div className="card p-5">
            <h3 className="mb-2 font-semibold">Consent</h3>
            {supp && <p className="mb-2 rounded-lg bg-rose-soft p-2 text-xs text-rose">Do not contact: {(supp as { reason: string }).reason}</p>}
            <ul className="mb-3 space-y-1 text-sm">
              {["call", "whatsapp", "marketing"].map((c) => (
                <li key={c} className="flex items-center justify-between">
                  <span className="capitalize">{c}</span>
                  <span className={consentMap.get(c) === true ? "text-emerald" : consentMap.get(c) === false ? "text-rose" : "text-charcoal/40"}>
                    {consentMap.get(c) === true ? "Yes" : consentMap.get(c) === false ? "No" : "Not asked"}
                  </span>
                </li>
              ))}
            </ul>
            <ActionForm action={consentAction} className="flex flex-wrap gap-2">
              <input type="hidden" name="id" value={l.id} />
              <select name="channel" className="field py-1.5 text-sm">
                <option value="whatsapp">WhatsApp</option><option value="call">Calls</option><option value="marketing">Marketing</option><option value="all">Everything</option>
              </select>
              <SubmitButton className="btn-approve" name="granted" value="yes">Consents</SubmitButton>
              <SubmitButton className="btn-reject" name="granted" value="no">Opts out</SubmitButton>
            </ActionForm>
          </div>
        </aside>
      </div>
    </AppShell>
  );
}
