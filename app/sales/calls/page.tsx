import Link from "next/link";
import { AppShell } from "@/components/ui/AppShell";
import { StatCard } from "@/components/ui/StatCard";
import { ActionForm, SubmitButton } from "@/components/forms/ActionForm";
import { DataTable } from "@/components/inventory/DataTable";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatDate, formatTime } from "@/lib/format";
import { CALL_OUTCOMES, OUTCOME_LABEL } from "@/lib/crm";
import { logCallAction } from "@/lib/crm/actions";

export const dynamic = "force-dynamic";

type Call = { id: string; branch_id: string | null; direction: string; handled_by: string; phone: string | null; started_at: string;
  duration_sec: number | null; language: string | null; intent: string | null; outcome: string; escalation_reason: string | null;
  summary: string | null; recording_url: string | null; is_demo: boolean; leads: { id: string; full_name: string } | null };

export default async function CallsPage({ searchParams }: { searchParams: Promise<{ who?: string }> }) {
  const ctx = await requireRole("owner", "manager", "receptionist");
  const q = await searchParams;
  const sb = await createClient();
  let query = sb.from("call_logs")
    .select("id, branch_id, direction, handled_by, phone, started_at, duration_sec, language, intent, outcome, escalation_reason, summary, recording_url, is_demo, leads(id, full_name)")
    .order("started_at", { ascending: false }).limit(200);
  if (q.who === "mira" || q.who === "staff") query = query.eq("handled_by", q.who);
  const { data } = await query;
  const calls = (data ?? []) as unknown as Call[];
  const bname = new Map(ctx.branches.map((b) => [b.id, b.name]));
  const mira = calls.filter((c) => c.handled_by === "mira");
  const mins = (c: Call) => (c.duration_sec ? `${Math.max(1, Math.round(c.duration_sec / 60))} min` : "");

  return (
    <AppShell ctx={ctx} title="Calls" subtitle="OS 11 · Sales & Customer Engagement · incoming and outgoing">
      <section className="mb-5 grid grid-cols-2 gap-3 lg:grid-cols-4">
        <StatCard label="Calls" value={String(calls.length)} hint={`${mira.length} by MIRA`} />
        <StatCard label="Booked on the call" value={String(calls.filter((c) => c.outcome === "booked").length)} tone="emerald" />
        <StatCard label="Handed to staff" value={String(calls.filter((c) => ["transferred", "escalated"].includes(c.outcome)).length)} tone="gold" />
        <StatCard label="Callbacks arranged" value={String(calls.filter((c) => c.outcome === "callback").length)} />
      </section>
      <div className="grid gap-6 xl:grid-cols-4">
        <section className="card p-5 xl:col-span-3">
          <div className="mb-3 flex gap-3 text-xs">
            {[["", "All"], ["mira", "MIRA"], ["staff", "Staff"]].map(([k, l]) => (
              <Link key={k} href={k ? `/sales/calls?who=${k}` : "/sales/calls"} className={(q.who ?? "") === k ? "font-semibold underline" : "underline text-charcoal/60"}>{l}</Link>
            ))}
          </div>
          <DataTable head={["When", "Caller", "By", "Outcome", "Summary"]} left={5}
            rows={calls.map((c) => [
              <span key="w" className="text-xs">{formatDate(c.started_at)} {formatTime(c.started_at)}{c.branch_id ? ` · ${bname.get(c.branch_id) ?? ""}` : ""}</span>,
              <span key="c" className="text-xs">{c.direction === "inbound" ? "↓" : "↑"} {c.leads ? <Link href={`/sales/leads/${c.leads.id}`} className="underline">{c.leads.full_name}</Link> : c.phone ?? "—"}{c.is_demo ? <span className="ml-1 text-[10px] text-charcoal/40">demo</span> : null}</span>,
              <span key="b" className="text-xs">{c.handled_by === "mira" ? "MIRA" : "Staff"}{c.language ? ` · ${c.language}` : ""}{mins(c) ? ` · ${mins(c)}` : ""}</span>,
              <span key="o" className={`text-xs ${["escalated", "transferred"].includes(c.outcome) ? "text-[#7a6440]" : c.outcome === "spam" ? "text-rose" : ""}`}>{OUTCOME_LABEL[c.outcome] ?? c.outcome}{c.escalation_reason ? ` (${c.escalation_reason.replace("_", " ")})` : ""}</span>,
              <span key="s" className="text-xs">{c.summary ?? c.intent ?? "—"}{c.recording_url ? <> · <a href={c.recording_url} target="_blank" rel="noopener noreferrer" className="underline">recording</a></> : null}</span>,
            ])} empty="No calls yet. MIRA's calls appear here once it is connected; staff can record their own calls on the right." />
          <p className="mt-3 text-xs text-charcoal/50">Recordings are linked only when the caller agreed to be recorded.</p>
        </section>
        <section className="card p-5">
          <h2 className="mb-1 font-semibold">Record a call</h2>
          <p className="mb-3 text-xs text-charcoal/50">For calls you handled yourself. From a lead&apos;s page the call also goes on their timeline.</p>
          <ActionForm action={logCallAction} className="space-y-2">
            <select name="direction" className="field"><option value="inbound">Incoming</option><option value="outbound">Outgoing</option></select>
            <input name="phone" required inputMode="tel" placeholder="Number" className="field" />
            {ctx.branches.length > 1 ? (
              <select name="branchId" className="field">{ctx.branches.map((b) => <option key={b.id} value={b.id}>{b.name}</option>)}</select>
            ) : <input type="hidden" name="branchId" value={ctx.branches[0]?.id ?? ""} />}
            <select name="outcome" className="field">{CALL_OUTCOMES.map((o) => <option key={o} value={o}>{OUTCOME_LABEL[o]}</option>)}</select>
            <input name="durationMin" type="number" min={0} max={240} placeholder="Minutes" className="field" />
            <textarea name="summary" required rows={3} placeholder="What was discussed" className="field" />
            <SubmitButton>Record</SubmitButton>
          </ActionForm>
        </section>
      </div>
    </AppShell>
  );
}
