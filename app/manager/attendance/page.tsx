import Link from "next/link";
import { AppShell } from "@/components/ui/AppShell";
import { BranchSwitcher } from "@/components/ui/BranchSwitcher";
import { StatCard } from "@/components/ui/StatCard";
import { ActionForm, SubmitButton } from "@/components/forms/ActionForm";
import { DataTable } from "@/components/inventory/DataTable";
import { requireRole, type Branch } from "@/lib/auth/context";
import { pickBranch } from "@/lib/branch";
import { createClient } from "@/lib/supabase/server";
import { formatBusinessDate, formatINR, formatMonthYear, formatTime, istDate, istMonthStart } from "@/lib/format";
import { ATTENDANCE_STATUSES, RUN_STATUS_LABEL, STATUS_LABEL, STATUS_SHORT, WEEKDAYS } from "@/lib/payroll";
import { markAttendanceAction, requestLeaveAction, reviewLeaveAction, verifyBranchAction } from "@/lib/payroll/actions";

export const dynamic = "force-dynamic";

type Sb = Awaited<ReturnType<typeof createClient>>;
type RegEmp = { id: string; code: string; name: string; designation: string; weekly_off: number; days: Record<string, string>;
  present: number; leave: number; absent: number; unmarked: number; late: number };
type Register = { month: string; locked: boolean; late_grace_min: number; employees: RegEmp[] };

const TABS = [["day", "Mark a day"], ["month", "Month register"], ["leave", "Leave requests"], ["payroll", "Payroll check"]] as const;
type Tab = (typeof TABS)[number][0];
const DATE = /^\d{4}-\d{2}-\d{2}$/;

export default async function ManagerAttendancePage({ searchParams }: { searchParams: Promise<{ branch?: string; tab?: string; date?: string; month?: string; run?: string }> }) {
  const ctx = await requireRole("manager", "owner");
  const q = await searchParams;
  const branch = pickBranch(ctx, q.branch);
  if (!branch) return <AppShell ctx={ctx} title="Attendance"><div className="card p-6 text-sm">No branch is assigned to your login.</div></AppShell>;
  const tab: Tab = (TABS.map((t) => t[0]) as string[]).includes(q.tab ?? "") ? (q.tab as Tab) : "day";
  const sb = await createClient();
  const today = istDate();
  const { data: reg } = await sb.rpc("attendance_register", { p_branch: branch.id, p_month: today });
  const register = (reg ?? { employees: [] }) as Register;
  const todayCounts = register.employees.reduce((a, e) => { const s = e.days[today] ?? "unmarked"; a[s] = (a[s] ?? 0) + 1; return a; }, {} as Record<string, number>);
  const { count: pending } = await sb.from("leave_requests").select("id", { count: "exact", head: true }).eq("branch_id", branch.id).eq("status", "pending");
  const href = (t: string, extra = "") => `/manager/attendance?branch=${branch.code}&tab=${t}${extra}`;

  return (
    <AppShell ctx={ctx} title="Attendance & leave" subtitle={`OS 04 · People · ${branch.name}`}>
      <BranchSwitcher branches={ctx.branches} current={branch} basePath="/manager/attendance" />
      <section className="grid grid-cols-2 gap-3 lg:grid-cols-4">
        <StatCard label="Present today" value={`${(todayCounts.present ?? 0) + (todayCounts.half_day ?? 0)} of ${register.employees.length}`} />
        <StatCard label="On leave or off today" value={String((todayCounts.paid_leave ?? 0) + (todayCounts.unpaid_leave ?? 0) + (todayCounts.week_off ?? 0) + (todayCounts.holiday ?? 0))} />
        <StatCard label="Not marked today" value={String(todayCounts.unmarked ?? 0)} tone={todayCounts.unmarked ? "gold" : "default"} />
        <StatCard label="Leave requests waiting" value={String(pending ?? 0)} tone={pending ? "gold" : "default"} />
      </section>

      <nav className="my-5 flex flex-wrap gap-1 border-b border-black/10">
        {TABS.map(([k, label]) => (
          <Link key={k} href={href(k)} className={`-mb-px border-b-2 px-3 py-2 text-sm ${tab === k ? "border-charcoal font-medium" : "border-transparent text-charcoal/60 hover:text-charcoal"}`}>
            {label}{k === "leave" && pending ? ` (${pending})` : ""}
          </Link>
        ))}
      </nav>

      {tab === "day" && <DayTab sb={sb} branch={branch} date={DATE.test(q.date ?? "") && q.date! <= today ? q.date! : today} href={href} />}
      {tab === "month" && <MonthTab sb={sb} branch={branch} month={/^\d{4}-\d{2}$/.test(q.month ?? "") ? `${q.month}-01` : istMonthStart()} href={href} />}
      {tab === "leave" && <LeaveTab sb={sb} branch={branch} />}
      {tab === "payroll" && <PayrollTab sb={sb} branch={branch} runId={q.run} href={href} />}
    </AppShell>
  );
}

// ---------------------------------------------------------------- Mark a day
async function DayTab({ sb, branch, date, href }: { sb: Sb; branch: Branch; date: string; href: (t: string, e?: string) => string }) {
  const [{ data: reg }, { data: rows }] = await Promise.all([
    sb.rpc("attendance_register", { p_branch: branch.id, p_month: date }),
    sb.from("attendance").select("employee_id, clock_in, clock_out, late_minutes, note, source").eq("branch_id", branch.id).eq("work_date", date),
  ]);
  const register = (reg ?? { employees: [], locked: false, late_grace_min: 15 }) as Register;
  const byEmp = new Map(((rows ?? []) as { employee_id: string; clock_in: string | null; clock_out: string | null; late_minutes: number; note: string | null; source: string }[]).map((r) => [r.employee_id, r]));
  return (
    <section className="card p-5">
      <form className="mb-4 flex flex-wrap items-end gap-2" action="/manager/attendance">
        <input type="hidden" name="branch" value={branch.code} />
        <input type="hidden" name="tab" value="day" />
        <label className="text-xs text-charcoal/60">Date<input type="date" name="date" defaultValue={date} max={istDate()} className="field" /></label>
        <button className="btn border border-black/10">Show</button>
        <Link href={href("day", `&date=${istDate(-1)}`)} className="text-sm underline">Yesterday</Link>
      </form>
      {register.locked ? (
        <p className="text-sm text-charcoal/60">Payroll for this month is approved, so its attendance is locked.</p>
      ) : (
        <ActionForm action={markAttendanceAction} className="space-y-3">
          <input type="hidden" name="branchId" value={branch.id} />
          <input type="hidden" name="date" value={date} />
          <DataTable head={["Employee", "Clock", "Status", "Note"]} left={4}
            rows={register.employees.map((e) => {
              const st = e.days[date] ?? "unmarked";
              const r = byEmp.get(e.id);
              const onLeave = st === "paid_leave" || st === "unpaid_leave";
              return [
                <span key="n">{e.name}<span className="block text-xs text-charcoal/50">{e.designation} · off {WEEKDAYS[e.weekly_off].slice(0, 3)}</span></span>,
                <span key="c" className="text-xs">
                  {r?.clock_in ? `${formatTime(r.clock_in)}${r.clock_out ? ` – ${formatTime(r.clock_out)}` : ""}` : "—"}
                  {r && r.late_minutes > register.late_grace_min ? <span className="block text-rose">{r.late_minutes} min late</span> : null}
                </span>,
                onLeave ? <span key="s">{STATUS_LABEL[st]}</span> : (
                  <select key="s" name={`status.${e.id}`} defaultValue={st === "unmarked" ? "" : st} className="field py-1.5 text-sm">
                    <option value="">{st === "unmarked" ? "— not marked —" : "Keep"}</option>
                    {ATTENDANCE_STATUSES.map((s) => <option key={s} value={s}>{STATUS_LABEL[s]}</option>)}
                  </select>
                ),
                onLeave ? <span key="o" className="text-xs text-charcoal/50">{r?.note}</span> : <input key="o" name={`note.${e.id}`} maxLength={200} defaultValue={r?.source === "manager" ? r?.note ?? "" : ""} className="field py-1.5 text-sm" />,
              ];
            })} empty="No active employees in this branch." />
          <SubmitButton>Save attendance for {formatBusinessDate(date)}</SubmitButton>
          <p className="text-xs text-charcoal/50">Staff clock in from their own phone; you correct or complete the day here. Leave is set by approving a request.</p>
        </ActionForm>
      )}
    </section>
  );
}

// ---------------------------------------------------------------- Month register
async function MonthTab({ sb, branch, month, href }: { sb: Sb; branch: Branch; month: string; href: (t: string, e?: string) => string }) {
  const { data } = await sb.rpc("attendance_register", { p_branch: branch.id, p_month: month });
  const r = (data ?? { employees: [] }) as Register;
  const days = r.employees[0] ? Object.keys(r.employees[0].days).sort() : [];
  const prev = new Date(`${month}T00:00:00Z`); prev.setUTCMonth(prev.getUTCMonth() - 1);
  const next = new Date(`${month}T00:00:00Z`); next.setUTCMonth(next.getUTCMonth() + 1);
  const ym = (d: Date) => d.toISOString().slice(0, 7);
  const tone: Record<string, string> = { absent: "text-rose font-semibold", unmarked: "text-gold font-semibold", paid_leave: "text-emerald", unpaid_leave: "text-rose", week_off: "text-charcoal/35", holiday: "text-charcoal/35" };
  return (
    <section className="card p-5">
      <div className="mb-3 flex items-center gap-3 text-sm">
        <Link href={href("month", `&month=${ym(prev)}`)} className="underline">←</Link>
        <span className="font-medium">{formatMonthYear(month)}</span>
        {month < istMonthStart() && <Link href={href("month", `&month=${ym(next)}`)} className="underline">→</Link>}
        {r.locked && <span className="rounded-full bg-emerald-soft px-2 py-0.5 text-xs text-emerald">Payroll approved · locked</span>}
      </div>
      <div className="overflow-x-auto">
        <table className="text-xs">
          <thead>
            <tr>
              <th className="sticky left-0 bg-white py-1 pr-3 text-left">Employee</th>
              {days.map((d) => <th key={d} className="w-6 px-0.5 text-center font-normal text-charcoal/50">{Number(d.slice(8))}</th>)}
              <th className="px-2">P</th><th className="px-2">L</th><th className="px-2">A</th><th className="px-2">?</th><th className="px-2">Late</th>
            </tr>
          </thead>
          <tbody className="divide-y divide-black/5">
            {r.employees.map((e) => (
              <tr key={e.id}>
                <td className="sticky left-0 whitespace-nowrap bg-white py-1 pr-3">{e.name}</td>
                {days.map((d) => <td key={d} title={`${d}: ${STATUS_LABEL[e.days[d]] ?? ""}`} className={`text-center ${tone[e.days[d]] ?? ""}`}>{STATUS_SHORT[e.days[d]] ?? ""}</td>)}
                <td className="px-2 text-center tabular-nums">{e.present}</td>
                <td className="px-2 text-center tabular-nums">{e.leave}</td>
                <td className="px-2 text-center tabular-nums">{e.absent}</td>
                <td className={`px-2 text-center tabular-nums ${e.unmarked ? "text-gold font-semibold" : ""}`}>{e.unmarked}</td>
                <td className="px-2 text-center tabular-nums">{e.late}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <p className="mt-3 text-xs text-charcoal/50">P present · ½ half day · L paid leave · U unpaid leave · A absent · W weekly off · H holiday · ? not marked (counts as loss of pay until marked).</p>
    </section>
  );
}

// ---------------------------------------------------------------- Leave
async function LeaveTab({ sb, branch }: { sb: Sb; branch: Branch }) {
  type L = { id: string; leave_type: string; from_date: string; to_date: string; days: number; half_day: boolean; reason: string | null;
    status: string; review_note: string | null; employees: { first_name: string; last_name: string; employee_code: string } | null };
  const [{ data: open }, { data: done }, { data: staff }] = await Promise.all([
    sb.from("leave_requests").select("id, leave_type, from_date, to_date, days, half_day, reason, status, review_note, employees(first_name, last_name, employee_code)")
      .eq("branch_id", branch.id).eq("status", "pending").order("from_date"),
    sb.from("leave_requests").select("id, leave_type, from_date, to_date, days, half_day, reason, status, review_note, employees(first_name, last_name, employee_code)")
      .eq("branch_id", branch.id).neq("status", "pending").order("reviewed_at", { ascending: false }).limit(15),
    sb.from("employees").select("id, first_name, last_name").eq("branch_id", branch.id).eq("active", true).order("first_name"),
  ]);
  const dates = (l: L) => (l.from_date === l.to_date ? formatBusinessDate(l.from_date) : `${formatBusinessDate(l.from_date)} – ${formatBusinessDate(l.to_date)}`);
  return (
    <div className="grid gap-6 lg:grid-cols-3">
      <section className="card p-5 lg:col-span-2">
        <h3 className="mb-3 font-semibold">Waiting for you</h3>
        {((open ?? []) as unknown as L[]).length === 0 ? <p className="text-sm text-charcoal/60">No requests waiting.</p> : (
          <ul className="divide-y divide-black/5">
            {((open ?? []) as unknown as L[]).map((l) => (
              <li key={l.id} className="py-3">
                <p className="text-sm"><b>{l.employees?.first_name} {l.employees?.last_name}</b> · <span className="capitalize">{l.leave_type}</span>{l.half_day ? " (half day)" : ""} · {dates(l)} · {Number(l.days)} day(s)</p>
                {l.reason && <p className="text-xs text-charcoal/60">{l.reason}</p>}
                <ActionForm action={reviewLeaveAction} className="mt-2 flex flex-wrap items-center gap-2">
                  <input type="hidden" name="id" value={l.id} />
                  <input name="note" maxLength={300} placeholder="Note (needed to reject)" className="field max-w-xs py-1.5 text-sm" />
                  <SubmitButton name="decision" value="approved" className="btn-approve">Approve</SubmitButton>
                  <SubmitButton name="decision" value="rejected" className="btn-reject">Reject</SubmitButton>
                </ActionForm>
              </li>
            ))}
          </ul>
        )}
        <h3 className="mb-2 mt-6 font-semibold">Recently decided</h3>
        <DataTable head={["Employee", "Dates", "Type", "Days", "Decision"]} left={3}
          rows={((done ?? []) as unknown as L[]).map((l) => [
            `${l.employees?.first_name} ${l.employees?.last_name}`, dates(l), <span key="t" className="capitalize">{l.leave_type}</span>, String(Number(l.days)),
            <span key="s" className={l.status === "approved" ? "text-emerald" : "text-rose"}>{l.status}{l.review_note ? ` — ${l.review_note}` : ""}</span>,
          ])} empty="Nothing yet." />
      </section>
      <section className="card p-5">
        <h3 className="mb-1 font-semibold">Record leave for someone</h3>
        <p className="mb-3 text-xs text-charcoal/50">For staff who asked in person. You still approve it on the left.</p>
        <ActionForm action={requestLeaveAction} className="space-y-2">
          <select name="employeeId" required className="field">
            {((staff ?? []) as { id: string; first_name: string; last_name: string }[]).map((s) => <option key={s.id} value={s.id}>{s.first_name} {s.last_name}</option>)}
          </select>
          <select name="type" className="field"><option value="casual">Casual</option><option value="sick">Sick</option><option value="unpaid">Unpaid</option></select>
          <div className="flex gap-2">
            <input name="from" type="date" required className="field" />
            <input name="to" type="date" className="field" />
          </div>
          <label className="flex items-center gap-2 text-sm"><input type="checkbox" name="halfDay" /> Half day</label>
          <input name="reason" maxLength={300} placeholder="Reason" className="field" />
          <SubmitButton>Create request</SubmitButton>
        </ActionForm>
      </section>
    </div>
  );
}

// ---------------------------------------------------------------- Payroll check
async function PayrollTab({ sb, branch, runId, href }: { sb: Sb; branch: Branch; runId?: string; href: (t: string, e?: string) => string }) {
  type Run = { id: string; run_no: string; period_month: string; status: string; verified_at: string | null; return_note: string | null };
  type Row = { employee: string; code: string; designation: string; scheduled_days: number; payable_days: number; lop_days: number;
    unmarked_days: number; late_days: number; service_basis: number; services_counted: number; service_incentive: number;
    retail_incentive: number; bonuses: number };
  type Review = { run_no: string; period_month: string; status: string; calculated_at: string; verified_at: string | null; verified_by: string | null;
    note: string | null; attendance_changed_since: boolean; pending_leave: number; rows: Row[] };
  const { data: runsData } = await sb.rpc("payroll_runs_for_branch", { p_branch: branch.id });
  const runs = (runsData ?? []) as Run[];
  const run = runs.find((r) => r.id === runId) ?? runs[0];
  if (!run) return <section className="card p-5 text-sm text-charcoal/60">No payroll has been calculated yet. The accountant starts it after month end.</section>;
  const { data } = await sb.rpc("payroll_branch_review", { p_run: run.id, p_branch: branch.id });
  const r = data as Review;
  const unmarked = r.rows.reduce((s, x) => s + Number(x.unmarked_days), 0);
  const blocked = unmarked > 0 || r.pending_leave > 0 || r.attendance_changed_since;
  return (
    <section className="card p-5">
      <div className="mb-3 flex flex-wrap items-center gap-2 text-sm">
        {runs.map((x) => (
          <Link key={x.id} href={href("payroll", `&run=${x.id}`)} className={`rounded-full px-3 py-1 ${x.id === run.id ? "bg-charcoal text-ivory" : "border border-black/10"}`}>
            {formatMonthYear(x.period_month)}
          </Link>
        ))}
      </div>
      <p className="mb-1 text-sm"><b>{r.run_no}</b> · {RUN_STATUS_LABEL[r.status] ?? r.status}
        {r.verified_at ? ` · your branch verified by ${r.verified_by ?? "—"}` : ""}</p>
      {run.return_note && <p className="mb-2 text-sm text-rose">Sent back: {run.return_note}</p>}
      <p className="mb-4 text-xs text-charcoal/50">Check each person&apos;s days and the services that count towards incentives. Salaries are not shown here.</p>
      <DataTable head={["Employee", "Role", "Paid days", "Loss of pay", "Late", "Services", "Eligible revenue", "Incentive", "Bonuses"]}
        rows={r.rows.map((x) => [
          x.employee, x.designation,
          `${Number(x.payable_days)} / ${Number(x.scheduled_days)}`,
          <span key="l" className={Number(x.lop_days) ? "text-rose" : ""}>{Number(x.lop_days)}{Number(x.unmarked_days) ? ` (${x.unmarked_days} unmarked)` : ""}</span>,
          String(x.late_days), String(x.services_counted ?? 0), formatINR(x.service_basis),
          formatINR(Number(x.service_incentive) + Number(x.retail_incentive)), formatINR(x.bonuses),
        ])} empty="Nobody from this branch is in this payroll." />
      {r.status === "draft" && !r.verified_at && (
        <div className="mt-4">
          {blocked ? (
            <ul className="mb-3 list-disc pl-5 text-sm text-rose">
              {unmarked > 0 && <li>{unmarked} day(s) are not marked. Mark them in the month register, then ask the accountant to recalculate.</li>}
              {r.pending_leave > 0 && <li>Decide the {r.pending_leave} pending leave request(s) for this month.</li>}
              {r.attendance_changed_since && <li>Attendance changed after the payroll was calculated; ask the accountant to recalculate.</li>}
            </ul>
          ) : null}
          <ActionForm action={verifyBranchAction} className="flex flex-wrap items-center gap-2">
            <input type="hidden" name="runId" value={run.id} />
            <input type="hidden" name="branchId" value={branch.id} />
            <input name="note" maxLength={300} placeholder="Note for the accountant (optional)" className="field max-w-sm py-1.5 text-sm" />
            <SubmitButton className="btn-approve">Verify {branch.name}</SubmitButton>
          </ActionForm>
        </div>
      )}
    </section>
  );
}
