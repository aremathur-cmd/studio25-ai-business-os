import Link from "next/link";
import { randomUUID } from "node:crypto";
import { AppShell } from "@/components/ui/AppShell";
import { ActionForm, SubmitButton } from "@/components/forms/ActionForm";
import { DataTable } from "@/components/inventory/DataTable";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatDate, formatINR } from "@/lib/format";
import { CLOSED, STAGE_LABEL } from "@/lib/crm";
import { createLeadAction } from "@/lib/crm/actions";
import { LeadBadges } from "@/components/crm/LeadBadges";

export const dynamic = "force-dynamic";

export type LeadRow = { id: string; lead_no: string; full_name: string; phone: string; stage: string; temperature: string; score: number;
  high_value: boolean; is_spam: boolean; spam_flags: string[]; est_value: number; service_interest: string | null; service_category: string | null; next_action: string | null;
  next_action_at: string | null; created_at: string; source_code: string; branch_id: string | null; assigned_to: string | null; is_demo: boolean };

export default async function LeadInbox({ searchParams }: { searchParams: Promise<{ stage?: string; temp?: string; branch?: string; q?: string; show?: string }> }) {
  const ctx = await requireRole("owner", "manager", "receptionist");
  const p = await searchParams;
  const sb = await createClient();
  let query = sb.from("leads").select("id, lead_no, full_name, phone, stage, temperature, score, high_value, is_spam, spam_flags, est_value, service_interest, service_category, next_action, next_action_at, created_at, source_code, branch_id, assigned_to, is_demo")
    .order("created_at", { ascending: false }).limit(300);
  if (p.stage) query = query.eq("stage", p.stage);
  else if (p.show !== "all") query = query.not("stage", "in", `(${CLOSED.join(",")})`);
  if (p.temp) query = query.eq("temperature", p.temp);
  const branch = ctx.branches.find((b) => b.code === p.branch);
  if (branch) query = query.eq("branch_id", branch.id);
  if (p.q) {
    const term = p.q.replace(/[^\p{L}\p{N} ]/gu, "").slice(0, 40);
    if (term) query = query.or(`full_name.ilike.%${term}%,phone.ilike.%${term.replace(/\D/g, "") || term}%,lead_no.ilike.%${term}%`);
  }
  const [{ data }, { data: sources }, { data: cats }, { data: camps }, { data: people }] = await Promise.all([
    query,
    sb.from("lead_sources").select("code, name").order("name"),
    sb.from("service_categories").select("code, name").order("name"),
    ctx.role === "owner" ? sb.from("campaigns").select("id, name").order("name") : Promise.resolve({ data: [] }),
    sb.from("profiles").select("id, full_name"),
  ]);
  const leads = (data ?? []) as LeadRow[];
  const name = new Map(((people ?? []) as { id: string; full_name: string }[]).map((x) => [x.id, x.full_name]));
  const bname = new Map(ctx.branches.map((b) => [b.id, b.name]));
  const now = Date.now();
  const link = (extra: Record<string, string | undefined>) => {
    const u = new URLSearchParams(Object.entries({ ...p, ...extra }).filter(([, v]) => v) as [string, string][]);
    return `/sales/leads?${u.toString()}`;
  };

  return (
    <AppShell ctx={ctx} title="Lead Inbox" subtitle="OS 11 · Sales & Customer Engagement">
      <div className="grid gap-6 xl:grid-cols-4">
        <section className="card p-5 xl:col-span-3">
          <form className="mb-3 flex flex-wrap items-end gap-2 text-sm" action="/sales/leads">
            <input name="q" defaultValue={p.q} placeholder="Name, phone or lead no." className="field max-w-xs" />
            <select name="temp" defaultValue={p.temp ?? ""} className="field max-w-[9rem]">
              <option value="">Any priority</option><option value="hot">Hot</option><option value="warm">Warm</option><option value="cold">Cold</option>
            </select>
            {ctx.branches.length > 1 && (
              <select name="branch" defaultValue={p.branch ?? ""} className="field max-w-[12rem]">
                <option value="">All branches</option>
                {ctx.branches.map((b) => <option key={b.id} value={b.code}>{b.name}</option>)}
              </select>
            )}
            <select name="stage" defaultValue={p.stage ?? ""} className="field max-w-[12rem]">
              <option value="">Open stages</option>
              {Object.entries(STAGE_LABEL).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
            </select>
            <button className="btn border border-black/10">Filter</button>
            <Link href={link({ show: p.show === "all" ? undefined : "all", stage: undefined })} className="underline">{p.show === "all" ? "Open only" : "Include closed"}</Link>
            <Link href="/sales/pipeline" className="ml-auto underline">Pipeline board →</Link>
          </form>
          <DataTable head={["Lead", "Interest", "Stage", "Next action", "Owner", "Value"]} left={5}
            rows={leads.map((l) => {
              const overdue = l.next_action_at && new Date(l.next_action_at).getTime() < now;
              return [
                <Link key="n" href={`/sales/leads/${l.id}`} className="block hover:underline">
                  <span className="font-medium">{l.full_name}</span> <LeadBadges lead={l} />
                  <span className="block text-xs text-charcoal/50">{l.lead_no} · {l.source_code.replace("_", " ")} · {bname.get(l.branch_id ?? "") ?? "—"} · {formatDate(l.created_at)}</span>
                </Link>,
                <span key="i" className="text-xs">{l.service_interest ?? l.service_category ?? "—"}</span>,
                <span key="s" className="text-xs">{STAGE_LABEL[l.stage]}</span>,
                <span key="a" className={`text-xs ${overdue ? "text-rose" : ""}`}>{l.next_action ?? "—"}{l.next_action_at ? ` · ${formatDate(l.next_action_at)}` : ""}{overdue ? " (overdue)" : ""}</span>,
                <span key="o" className="text-xs">{name.get(l.assigned_to ?? "") ?? "—"}</span>,
                formatINR(l.est_value),
              ];
            })} empty="No leads match." />
          <p className="mt-2 text-xs text-charcoal/50">{leads.length} shown{leads.length === 300 ? " (first 300)" : ""}. Demo leads are fictional except those that became paid business, which reconcile to real demo invoices.</p>
        </section>

        <section className="card p-5">
          <h2 className="mb-1 text-lg font-semibold">New enquiry</h2>
          <p className="mb-3 text-xs text-charcoal/50">Walk-ins, calls taken by hand, referrals. Repeat enquiries for the same service join the open lead.</p>
          <ActionForm action={createLeadAction} className="space-y-2">
            <input type="hidden" name="client_key" value={randomUUID()} />
            <input name="full_name" required maxLength={120} placeholder="Customer name" className="field" />
            <input name="phone" required inputMode="tel" placeholder="Mobile number" className="field" />
            <select name="source_code" required defaultValue="walk_in" className="field">
              {((sources ?? []) as { code: string; name: string }[]).map((s) => <option key={s.code} value={s.code}>{s.name}</option>)}
            </select>
            {ctx.branches.length > 1 && (
              <select name="branch_id" className="field">{ctx.branches.map((b) => <option key={b.id} value={b.id}>{b.name}</option>)}</select>
            )}
            {ctx.branches.length === 1 && <input type="hidden" name="branch_id" value={ctx.branches[0].id} />}
            <select name="service_category" className="field" defaultValue="">
              <option value="">Service category</option>
              {((cats ?? []) as { code: string; name: string }[]).map((c) => <option key={c.code} value={c.code}>{c.name}</option>)}
            </select>
            <input name="service_interest" maxLength={200} placeholder="What they asked for" className="field" />
            <div className="flex gap-2">
              <input name="est_value" type="number" min={0} step={100} placeholder="Est. value ₹" className="field" />
              <input name="budget" type="number" min={0} step={100} placeholder="Budget ₹" className="field" />
            </div>
            <label className="block text-xs text-charcoal/60">Preferred date and time<input name="preferred_at" type="datetime-local" className="field" /></label>
            <select name="language" className="field" defaultValue="hinglish"><option value="hinglish">Hinglish</option><option value="hindi">Hindi</option><option value="english">English</option></select>
            {ctx.role === "owner" && (
              <select name="campaign_id" className="field" defaultValue="">
                <option value="">No campaign</option>
                {((camps ?? []) as { id: string; name: string }[]).map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
              </select>
            )}
            <textarea name="note" maxLength={1000} rows={2} placeholder="Note" className="field" />
            <SubmitButton>Create lead</SubmitButton>
          </ActionForm>
        </section>
      </div>
    </AppShell>
  );
}
