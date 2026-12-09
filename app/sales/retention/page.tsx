import Link from "next/link";
import { AppShell } from "@/components/ui/AppShell";
import { StatCard } from "@/components/ui/StatCard";
import { ActionForm, SubmitButton } from "@/components/forms/ActionForm";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatDate, formatINR, formatLakh } from "@/lib/format";
import type { DueRow, RetentionSummary } from "@/lib/crm";
import { retentionRuleAction, revisitAction, revisitAllAction } from "@/lib/crm/actions";

export const dynamic = "force-dynamic";

export default async function RetentionPage({ searchParams }: { searchParams: Promise<{ branch?: string; show?: string }> }) {
  const ctx = await requireRole("owner", "manager", "receptionist");
  const q = await searchParams;
  const owner = ctx.role === "owner";
  const canBulk = owner || ctx.role === "manager";
  const branch = ctx.branches.find((b) => b.code === q.branch);
  const showAll = q.show === "all";
  const sb = await createClient();
  const [{ data: sum, error }, { data: due }, { data: rules }, { data: cats }, { data: tpl }] = await Promise.all([
    sb.rpc("retention_summary", { p_branch: branch?.id ?? null }),
    sb.rpc("retention_due", { p_branch: branch?.id ?? null, p_ahead: 7 }),
    sb.from("retention_rules").select("category_id, revisit_days, active"),
    sb.from("service_categories").select("id, code, name").order("name"),
    sb.from("wa_templates").select("key, status").eq("purpose", "revisit").eq("status", "approved").limit(1),
  ]);
  const s = sum as RetentionSummary | null;
  const rows = (due ?? []) as DueRow[];
  const ready = rows.filter((r) => r.marketing_ok && r.whatsapp_ok && !r.reminded && !r.upcoming_appointment);
  const shown = showAll ? rows : rows.filter((r) => !r.upcoming_appointment);
  const ruleOf = (id: string) => ((rules ?? []) as { category_id: string; revisit_days: number; active: boolean }[]).find((r) => r.category_id === id);
  const hasTemplate = (tpl ?? []).length > 0;
  const link = (extra: Record<string, string>) => `/sales/retention?${new URLSearchParams({ ...(branch ? { branch: branch.code } : {}), ...extra })}`;

  return (
    <AppShell ctx={ctx} title="Customer Retention" subtitle="OS 11 · Sales & Customer Engagement · Phase F · demo figures">
      {error && <p className="card mb-4 p-4 text-sm text-rose">{error.message}</p>}
      {s && (
        <section className="mb-5 grid grid-cols-2 gap-3 lg:grid-cols-4">
          <StatCard label="Customers who came back" value={s.repeat_pct == null ? "—" : `${s.repeat_pct}%`} tone="emerald" hint={`${s.repeat_customers} of ${s.customers} paying customers`} />
          <StatCard label="Average gap between visits" value={s.avg_gap_days == null ? "—" : `${s.avg_gap_days} days`} />
          <StatCard label="Due for a visit this week" value={String(s.due_7)} tone={s.due_7 > 0 ? "gold" : "default"} hint={`${ready.length} can get a WhatsApp reminder`} />
          <StatCard label="Not seen for 60+ days" value={String(s.lapsed_60)} tone={s.lapsed_60 > 0 ? "gold" : "default"} />
          <StatCard label="Returning customers, last 30 days" value={formatLakh(s.last_30.returning_revenue)} tone="emerald" hint={`${s.last_30.returning_visits} visits`} />
          <StatCard label="New customers, last 30 days" value={formatLakh(s.last_30.new_revenue)} hint={`${s.last_30.new_customers} first visits`} />
          <StatCard label="Average spend per customer" value={s.avg_spend == null ? "—" : formatINR(s.avg_spend)} hint="All their paid visits" />
          <StatCard label="Reminders sent, last 30 days" value={String(s.reminders_30)} hint={`${s.came_back_after_reminder} came back within 30 days`} />
        </section>
      )}

      <div className="mb-3 flex flex-wrap items-center gap-2 text-xs">
        {ctx.branches.length > 1 && (
          <>
            <Link scroll={false} href="/sales/retention" className={`rounded-full px-2.5 py-1 ${!branch ? "bg-charcoal text-white" : "border border-black/10"}`}>All my branches</Link>
            {ctx.branches.map((b) => (
              <Link scroll={false} key={b.id} href={`/sales/retention?branch=${b.code}`} className={`rounded-full px-2.5 py-1 ${branch?.id === b.id ? "bg-charcoal text-white" : "border border-black/10"}`}>{b.name}</Link>
            ))}
          </>
        )}
        <Link scroll={false} href={link(showAll ? {} : { show: "all" })} className="ml-auto underline">{showAll ? "Hide customers already booked" : "Include customers already booked"}</Link>
      </div>

      <section className="card mb-6 p-5">
        <div className="mb-3 flex flex-wrap items-start justify-between gap-3">
          <div>
            <h2 className="font-semibold">Due for their next visit</h2>
            <p className="text-xs text-charcoal/50">Last paid visit plus the usual gap for that service, from 60 days overdue to a week ahead. A WhatsApp reminder needs the customer&apos;s marketing opt-in; for others, call them.</p>
          </div>
          {canBulk && (
            <ActionForm action={revisitAllAction}>
              {branch && <input type="hidden" name="branch" value={branch.id} />}
              <SubmitButton className={ready.length && hasTemplate ? "btn-primary text-xs" : "btn border border-black/10 text-xs"}>
                Remind all who opted in ({ready.length})
              </SubmitButton>
            </ActionForm>
          )}
        </div>
        {!hasTemplate && (
          <p className="mb-3 rounded-lg bg-gold-soft px-3 py-2 text-xs text-[#7a6440]">No approved &quot;Time for your next visit&quot; template yet. {owner ? "Approve it" : "The owner approves it"} under <Link className="underline" href="/sales/whatsapp?tab=templates">WhatsApp → Templates</Link>.</p>
        )}
        <div className="overflow-x-auto">
          <table className="w-full min-w-[760px] text-sm">
            <thead className="text-left text-xs text-charcoal/50">
              <tr><th className="py-2">Customer</th><th>Service</th><th>Last visit</th><th>Due</th><th>Visits · spend</th><th>Contact</th><th></th></tr>
            </thead>
            <tbody className="divide-y divide-black/5">
              {shown.length === 0 && <tr><td colSpan={7} className="py-6 text-center text-xs text-charcoal/50">Nobody is due right now.</td></tr>}
              {shown.map((r) => (
                <tr key={`${r.customer_id}-${r.category_id}`}>
                  <td className="py-2">{r.customer}<span className="block text-[11px] text-charcoal/50">…{r.phone_last4} · {r.branch}</span></td>
                  <td>{r.service}<span className="block text-[11px] text-charcoal/50">{r.category}</span></td>
                  <td>{formatDate(r.last_visit)}</td>
                  <td className={r.days_overdue > 0 ? "text-[#7a6440]" : ""}>{formatDate(r.due_date)}
                    <span className="block text-[11px] text-charcoal/50">{r.days_overdue > 0 ? `${r.days_overdue} days overdue` : r.days_overdue === 0 ? "today" : `in ${-r.days_overdue} days`}</span></td>
                  <td>{r.visits}× · {formatINR(r.lifetime_spend)}</td>
                  <td className="text-[11px]">
                    {r.upcoming_appointment ? <span className="text-emerald">Already booked</span>
                      : !r.whatsapp_ok ? <span className="text-rose">Opted out of WhatsApp</span>
                      : r.marketing_ok ? <span className="text-emerald">Marketing opt-in</span>
                      : <span className="text-charcoal/50">No opt-in: call</span>}
                  </td>
                  <td className="text-right">
                    {r.reminded ? <span className="text-[11px] text-charcoal/50">Reminded</span>
                      : r.marketing_ok && r.whatsapp_ok && !r.upcoming_appointment && hasTemplate ? (
                        <ActionForm action={revisitAction}>
                          <input type="hidden" name="customer" value={r.customer_id} /><input type="hidden" name="category" value={r.category_id} />
                          <SubmitButton className="btn border border-black/10 text-xs">Remind</SubmitButton>
                        </ActionForm>
                      ) : null}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </section>

      <div className="grid gap-6 xl:grid-cols-2">
        <section className="card p-5">
          <h2 className="mb-1 font-semibold">Usual gap between visits</h2>
          <p className="mb-3 text-xs text-charcoal/50">When each kind of service is usually due again. {owner ? "Leave a box empty to stop reminders for that service." : "The owner sets these."}</p>
          <ul className="divide-y divide-black/5 text-sm">
            {((cats ?? []) as { id: string; code: string; name: string }[]).map((c) => {
              const r = ruleOf(c.id);
              return (
                <li key={c.id} className="py-2">
                  <ActionForm action={retentionRuleAction} className="flex items-center justify-between gap-2">
                    <input type="hidden" name="category" value={c.id} />
                    <span>{c.name}</span>
                    <span className="flex items-center gap-2">
                      <input name="days" type="number" min={7} max={365} disabled={!owner} defaultValue={r?.active ? r.revisit_days : ""} placeholder="off" className="field w-20" />
                      <span className="text-xs text-charcoal/50">days</span>
                      {owner && <SubmitButton className="btn border border-black/10 text-xs">Save</SubmitButton>}
                    </span>
                  </ActionForm>
                </li>
              );
            })}
          </ul>
        </section>
        <section className="card p-5 text-xs text-charcoal/60">
          <h2 className="mb-1 text-sm font-semibold text-charcoal">Messages that go out by themselves</h2>
          <ul className="list-disc space-y-1 pl-4">
            <li><b>Thank-you and Google review request</b> the day after a paid visit, at most once a month per customer, with the branch&apos;s review link (template &quot;Google review request&quot;).</li>
            <li><b>Booking confirmations and reminders</b>, as before. Both run in the hourly n8n job.</li>
            <li>Revisit reminders are sent only when staff press <b>Remind</b> (or a manager sends to everyone who opted in), once per visit.</li>
            <li>In demo mode every message is saved in the WhatsApp inbox as &quot;Demo — not sent&quot;.</li>
          </ul>
          <h2 className="mb-1 mt-4 text-sm font-semibold text-charcoal">Getting more customers to opt in</h2>
          <p>Ask at billing: &quot;Can we send you offers and reminders on WhatsApp?&quot; and record a yes on their lead or customer record. Without it, a phone call is the right way to invite them back.</p>
        </section>
      </div>
    </AppShell>
  );
}
