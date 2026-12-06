import Link from "next/link";
import { randomUUID } from "node:crypto";
import { AppShell } from "@/components/ui/AppShell";
import { StatCard } from "@/components/ui/StatCard";
import { ActionForm, SubmitButton } from "@/components/forms/ActionForm";
import { DataTable } from "@/components/inventory/DataTable";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatDate, formatTime } from "@/lib/format";
import { markSpamAction, missedCallAction, unblockAction } from "@/lib/crm/actions";

export const dynamic = "force-dynamic";

type Ev = { id: string; provider: string; from_phone: string; called_at: string; outcome: string; callback_at: string | null; is_demo: boolean; spam_flags: string[];
  branch_id: string | null; leads: { id: string; full_name: string; stage: string } | null;
  followup_tasks: { status: string; outcome: string | null } | null };

const OUTCOME: Record<string, string> = {
  callback_scheduled: "Callback scheduled", merged: "Repeat ring — added to existing callback", suppressed: "Do not contact",
  invalid_number: "Invalid number", blocked_spam: "Blocked as spam — no callback", resolved: "Resolved", escalated: "Escalated",
};

export default async function MissedCallsPage() {
  const ctx = await requireRole("owner", "manager", "receptionist");
  const sb = await createClient();
  const { data } = await sb.from("missed_call_events")
    .select("id, provider, from_phone, called_at, outcome, callback_at, is_demo, spam_flags, branch_id, leads(id, full_name, stage), followup_tasks(status, outcome)")
    .order("called_at", { ascending: false }).limit(200);
  const events = (data ?? []) as unknown as Ev[];
  const { data: blockedRows } = await sb.from("spam_numbers").select("phone, reason, marked_at").order("marked_at", { ascending: false });
  const blocked = (blockedRows ?? []) as { phone: string; reason: string; marked_at: string }[];
  const canUnblock = ctx.role === "owner" || ctx.role === "manager";
  const open = events.filter((e) => e.followup_tasks?.status === "open");
  const bname = new Map(ctx.branches.map((b) => [b.id, b.name]));

  return (
    <AppShell ctx={ctx} title="Missed Calls" subtitle="OS 11 · Sales & Customer Engagement · recovery">
      <section className="mb-5 grid grid-cols-2 gap-3 lg:grid-cols-4">
        <StatCard label="Missed calls" value={String(events.length)} />
        <StatCard label="Callbacks waiting" value={String(open.length)} tone={open.length ? "gold" : "default"} />
        <StatCard label="Overdue callbacks" value={String(open.filter((e) => e.callback_at && new Date(e.callback_at).getTime() < Date.now()).length)} />
        <StatCard label="Spam blocked · to check" value={`${events.filter((e) => e.outcome === "blocked_spam").length} · ${events.filter((e) => e.spam_flags?.length && e.outcome !== "blocked_spam").length}`} hint={`${blocked.length} numbers on the block list`} />
      </section>
      <div className="grid gap-6 xl:grid-cols-4">
        <section className="card p-5 xl:col-span-3">
          <DataTable head={["When", "Caller", "Lead", "What happened", "Callback", ""]} left={6}
            rows={events.map((e) => [
              <span key="w" className="text-xs">{formatDate(e.called_at)} {formatTime(e.called_at)}{e.branch_id ? ` · ${bname.get(e.branch_id) ?? ""}` : ""}</span>,
              <span key="c" className="tabular-nums">{e.from_phone}{e.is_demo ? <span className="ml-1 text-[10px] text-charcoal/40">demo</span> : null}</span>,
              e.leads ? <Link key="l" href={`/sales/leads/${e.leads.id}`} className="underline">{e.leads.full_name}</Link> : "—",
              <span key="o" className={["suppressed", "blocked_spam"].includes(e.outcome) ? "text-rose" : ""}>{OUTCOME[e.outcome] ?? e.outcome}
                {e.spam_flags?.length > 0 && e.outcome !== "blocked_spam" && <span className="mt-0.5 block text-[11px] text-rose" title={e.spam_flags.join("; ")}>Possible spam: {e.spam_flags.join("; ")}</span>}</span>,
              <span key="b" className="text-xs">{e.followup_tasks ? `${e.followup_tasks.status}${e.callback_at ? ` · due ${formatDate(e.callback_at)} ${formatTime(e.callback_at)}` : ""}${e.followup_tasks.outcome ? ` — ${e.followup_tasks.outcome}` : ""}` : "—"}</span>,
              e.outcome === "blocked_spam" || blocked.some((b) => b.phone === e.from_phone.replace(/\D/g, "").slice(-10)) ? <span key="s" className="text-[11px] text-charcoal/40">blocked</span> : (
                <ActionForm key="s" action={markSpamAction}>
                  <input type="hidden" name="phone" value={e.from_phone} />
                  <input type="hidden" name="reason" value="Unwanted call (marked from missed calls)" />
                  <SubmitButton className="text-[11px] text-rose underline">Spam</SubmitButton>
                </ActionForm>
              ),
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
          <h2 className="mb-1 mt-6 font-semibold">Blocked numbers</h2>
          <p className="mb-3 text-xs text-charcoal/50">Calls from these are logged but get no callback or follow-up, and they are left out of sales figures. Only the owner or a manager can unblock.</p>
          <ul className="space-y-2 text-sm">
            {blocked.length === 0 && <li className="text-xs text-charcoal/50">None yet.</li>}
            {blocked.map((b) => (
              <li key={b.phone} className="flex items-start justify-between gap-2 border-b border-black/5 pb-2">
                <span><span className="tabular-nums">{b.phone}</span><span className="block text-[11px] text-charcoal/50">{b.reason} · {formatDate(b.marked_at)}</span></span>
                {canUnblock && (
                  <ActionForm action={unblockAction}>
                    <input type="hidden" name="phone" value={b.phone} />
                    <SubmitButton className="text-[11px] underline">Unblock</SubmitButton>
                  </ActionForm>
                )}
              </li>
            ))}
          </ul>
          <h2 className="mb-1 mt-6 font-semibold">Block a number</h2>
          <ActionForm action={markSpamAction} className="space-y-2">
            <input name="phone" required inputMode="tel" placeholder="Number" className="field" />
            <input name="reason" required placeholder="Why (e.g. telemarketing)" className="field" />
            <SubmitButton className="btn border border-rose/30 text-rose">Block</SubmitButton>
          </ActionForm>
        </section>
      </div>
    </AppShell>
  );
}
