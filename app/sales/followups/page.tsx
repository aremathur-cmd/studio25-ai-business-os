import Link from "next/link";
import { AppShell } from "@/components/ui/AppShell";
import { StatCard } from "@/components/ui/StatCard";
import { ActionForm, SubmitButton } from "@/components/forms/ActionForm";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatBusinessDate, formatTime, istDate } from "@/lib/format";
import { STAGE_LABEL } from "@/lib/crm";
import { completeFollowupAction, followupEngineAction } from "@/lib/crm/actions";

export const dynamic = "force-dynamic";

type Task = { id: string; kind: string; due_at: string; note: string | null; assigned_to: string | null;
  leads: { id: string; full_name: string; phone: string; stage: string; temperature: string; high_value: boolean; spam_flags: string[]; service_interest: string | null } | null };

const ymd = (iso: string) => new Intl.DateTimeFormat("en-CA", { timeZone: "Asia/Kolkata" }).format(new Date(iso));

export default async function FollowupCalendar({ searchParams }: { searchParams: Promise<{ mine?: string }> }) {
  const ctx = await requireRole("owner", "manager", "receptionist");
  const q = await searchParams;
  const sb = await createClient();
  let query = sb.from("followup_tasks")
    .select("id, kind, due_at, note, assigned_to, leads(id, full_name, phone, stage, temperature, high_value, spam_flags, service_interest)")
    .eq("status", "open").lte("due_at", `${istDate(14)}T23:59:59+05:30`).order("due_at").limit(400);
  if (q.mine) query = query.eq("assigned_to", ctx.userId);
  const [{ data }, { data: people }] = await Promise.all([query, sb.from("profiles").select("id, full_name")]);
  // Possible-spam callbacks go to the bottom of each day so real customers are called first
  const flagged = (t: Task) => ((t.leads?.spam_flags?.length ?? 0) > 0 ? 1 : 0);
  const tasks = ((data ?? []) as unknown as Task[]).map((t, i) => ({ t, i }))
    .sort((a, b) => flagged(a.t) - flagged(b.t) || a.i - b.i).map((x) => x.t);
  const pname = new Map(((people ?? []) as { id: string; full_name: string }[]).map((p) => [p.id, p.full_name]));
  const today = istDate();
  const overdue = tasks.filter((t) => new Date(t.due_at).getTime() < Date.now());
  const groups = new Map<string, Task[]>();
  for (const t of tasks) {
    const key = new Date(t.due_at).getTime() < Date.now() ? "overdue" : ymd(t.due_at);
    groups.set(key, [...(groups.get(key) ?? []), t]);
  }

  return (
    <AppShell ctx={ctx} title="Follow-up Calendar" subtitle="OS 11 · Sales & Customer Engagement · next 14 days">
      <section className="mb-5 grid grid-cols-2 gap-3 lg:grid-cols-4">
        <StatCard label="Overdue" value={String(overdue.length)} tone={overdue.length ? "gold" : "default"} />
        <StatCard label="Due today" value={String(tasks.filter((t) => ymd(t.due_at) === today && new Date(t.due_at).getTime() >= Date.now()).length)} />
        <StatCard label="Hot leads waiting" value={String(tasks.filter((t) => t.leads?.temperature === "hot").length)} />
        <StatCard label="Callbacks requested" value={String(tasks.filter((t) => t.kind === "callback").length)} />
      </section>
      <div className="mb-4 flex flex-wrap items-center gap-4 text-sm">
        <Link href={q.mine ? "/sales/followups" : "/sales/followups?mine=1"} className="underline">{q.mine ? "Show everyone's" : "Only mine"}</Link>
        {(ctx.role === "owner" || ctx.role === "manager") && (
          <ActionForm action={followupEngineAction} className="flex items-center gap-2">
            <SubmitButton className="text-sm underline">Schedule next follow-ups</SubmitButton>
            <span className="text-xs text-charcoal/50">Adds the next step of each lead&apos;s sequence; stops at the attempt limit.</span>
          </ActionForm>
        )}
      </div>
      <div className="space-y-6">
        {[...groups.entries()].map(([day, list]) => (
          <section key={day} className="card p-5">
            <h2 className={`mb-3 font-semibold ${day === "overdue" ? "text-rose" : ""}`}>
              {day === "overdue" ? "Overdue" : day === today ? "Today" : formatBusinessDate(day)} <span className="text-sm font-normal text-charcoal/50">· {list.length}</span>
            </h2>
            <ul className="divide-y divide-black/5">
              {list.map((t) => (
                <li key={t.id} className="flex flex-wrap items-center gap-3 py-2 text-sm">
                  <span className="w-28 text-xs text-charcoal/60">{day === "overdue" ? formatBusinessDate(ymd(t.due_at)) + " " : ""}{formatTime(t.due_at)} · {t.kind.replace("_", " ")}</span>
                  <Link href={`/sales/leads/${t.leads?.id}`} className="min-w-[10rem] flex-1 hover:underline">
                    <span className={`font-medium ${t.leads?.temperature === "hot" ? "text-rose" : ""}`}>{t.leads?.full_name}</span>
                    {t.leads?.high_value && <span className="ml-1 rounded-full bg-emerald-soft px-1.5 text-[10px] text-emerald">High value</span>}
                    {(t.leads?.spam_flags?.length ?? 0) > 0 && <span className="ml-1 rounded-full bg-rose-soft px-1.5 text-[10px] text-rose" title={t.leads?.spam_flags.join("; ")}>Possible spam</span>}
                    <span className="block text-xs text-charcoal/50">{t.note ?? ""} · {t.leads?.service_interest ?? ""} · {STAGE_LABEL[t.leads?.stage ?? ""]} · {pname.get(t.assigned_to ?? "") ?? ""}</span>
                  </Link>
                  <ActionForm action={completeFollowupAction} className="flex gap-1">
                    <input type="hidden" name="taskId" value={t.id} /><input type="hidden" name="leadId" value={t.leads?.id ?? ""} />
                    <input name="outcome" required maxLength={300} placeholder="Outcome" className="field w-40 py-1 text-xs" />
                    <SubmitButton className="text-xs underline" name="status" value="done">Done</SubmitButton>
                  </ActionForm>
                </li>
              ))}
            </ul>
          </section>
        ))}
        {tasks.length === 0 && <p className="card p-5 text-sm text-charcoal/60">Nothing due in the next 14 days.</p>}
      </div>
    </AppShell>
  );
}
