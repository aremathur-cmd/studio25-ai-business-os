import Link from "next/link";
import { randomUUID } from "node:crypto";
import { AppShell } from "@/components/ui/AppShell";
import { StatCard } from "@/components/ui/StatCard";
import { ActionForm, SubmitButton } from "@/components/forms/ActionForm";
import { DataTable } from "@/components/inventory/DataTable";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatDate, formatTime } from "@/lib/format";
import { missedCallAction } from "@/lib/crm/actions";

export const dynamic = "force-dynamic";

type Ev = { id: string; provider: string; from_phone: string; called_at: string; outcome: string; callback_at: string | null; is_demo: boolean;
  branch_id: string | null; leads: { id: string; full_name: string; stage: string } | null;
  followup_tasks: { status: string; outcome: string | null } | null };

const OUTCOME: Record<string, string> = {
  callback_scheduled: "Callback scheduled", merged: "Repeat ring — added to existing callback", suppressed: "Do not contact",
  invalid_number: "Invalid number", resolved: "Resolved", escalated: "Escalated",
};

export default async function MissedCallsPage() {
  const ctx = await requireRole("owner", "manager", "receptionist");
  const sb = await createClient();
  const { data } = await sb.from("missed_call_events")
    .select("id, provider, from_phone, called_at, outcome, callback_at, is_demo, branch_id, leads(id, full_name, stage), followup_tasks(status, outcome)")
    .order("called_at", { ascending: false }).limit(200);
  const events = (data ?? []) as unknown as Ev[];
  const open = events.filter((e) => e.followup_tasks?.status === "open");
  const bname = new Map(ctx.branches.map((b) => [b.id, b.name]));

  return (
    <AppShell ctx={ctx} title="Missed Calls" subtitle="OS 11 · Sales & Customer Engagement · recovery">
      <section className="mb-5 grid grid-cols-2 gap-3 lg:grid-cols-4">
        <StatCard label="Missed calls" value={String(events.length)} />
        <StatCard label="Callbacks waiting" value={String(open.length)} tone={open.length ? "gold" : "default"} />
        <StatCard label="Overdue callbacks" value={String(open.filter((e) => e.callback_at && new Date(e.callback_at).getTime() < Date.now()).length)} />
        <StatCard label="Repeat rings merged" value={String(events.filter((e) => e.outcome === "merged").length)} hint="No duplicate calls" />
      </section>
      <div className="grid gap-6 xl:grid-cols-4">
        <section className="card p-5 xl:col-span-3">
          <DataTable head={["When", "Caller", "Lead", "What happened", "Callback"]} left={5}
            rows={events.map((e) => [
              <span key="w" className="text-xs">{formatDate(e.called_at)} {formatTime(e.called_at)}{e.branch_id ? ` · ${bname.get(e.branch_id) ?? ""}` : ""}</span>,
              <span key="c" className="tabular-nums">{e.from_phone}{e.is_demo ? <span className="ml-1 text-[10px] text-charcoal/40">demo</span> : null}</span>,
              e.leads ? <Link key="l" href={`/sales/leads/${e.leads.id}`} className="underline">{e.leads.full_name}</Link> : "—",
              <span key="o" className={e.outcome === "suppressed" ? "text-rose" : ""}>{OUTCOME[e.outcome] ?? e.outcome}</span>,
              <span key="b" className="text-xs">{e.followup_tasks ? `${e.followup_tasks.status}${e.callback_at ? ` · due ${formatDate(e.callback_at)} ${formatTime(e.callback_at)}` : ""}${e.followup_tasks.outcome ? ` — ${e.followup_tasks.outcome}` : ""}` : "—"}</span>,
            ])} empty="No missed calls." />
          <p className="mt-3 text-xs text-charcoal/50">Each event is recorded once by its call id. A number gets one open callback at a time, only within calling hours, and never if it is on the do-not-contact list. Callbacks are done by staff from the follow-up calendar; MIRA calls come in Phase D.</p>
        </section>
        <section className="card p-5">
          <h2 className="mb-1 font-semibold">Record a missed call</h2>
          <p className="mb-3 text-xs text-charcoal/50">Until Exotel is connected, enter missed calls from the salon phone here. This is what the telephony webhook will do automatically.</p>
          <ActionForm action={missedCallAction} className="space-y-2">
            <input type="hidden" name="callId" value={`manual-${randomUUID()}`} />
            <input name="phone" required inputMode="tel" placeholder="Caller's number" className="field" />
            {ctx.branches.length > 1 ? (
              <select name="branchId" className="field">{ctx.branches.map((b) => <option key={b.id} value={b.id}>{b.name}</option>)}</select>
            ) : <input type="hidden" name="branchId" value={ctx.branches[0]?.id ?? ""} />}
            <SubmitButton>Record</SubmitButton>
          </ActionForm>
        </section>
      </div>
    </AppShell>
  );
}
