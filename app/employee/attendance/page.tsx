import { AppShell } from "@/components/ui/AppShell";
import { StatCard } from "@/components/ui/StatCard";
import { ActionForm, SubmitButton } from "@/components/forms/ActionForm";
import { DataTable } from "@/components/inventory/DataTable";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatBusinessDate, formatMonthYear, formatTime, istDate, istMonthStart } from "@/lib/format";
import { STATUS_LABEL, WEEKDAYS } from "@/lib/payroll";
import { cancelLeaveAction, clockAction, requestLeaveAction } from "@/lib/payroll/actions";

export const dynamic = "force-dynamic";

type Day = { work_date: string; status: string; clock_in: string | null; clock_out: string | null; late_minutes: number; note: string | null };
type Leave = { id: string; leave_type: string; from_date: string; to_date: string; days: number; half_day: boolean; reason: string | null;
  status: string; review_note: string | null };
type Balance = Record<string, { entitled: number | null; used: number; pending: number }>;

export default async function AttendancePage() {
  const ctx = await requireRole("employee", "receptionist", "manager");
  const sb = await createClient();
  if (!ctx.employeeId) {
    return <AppShell ctx={ctx} title="Attendance & leave"><div className="card p-6 text-sm">Your login is not linked to an employee record.</div></AppShell>;
  }
  const today = istDate();
  const monthStart = istMonthStart();
  const [{ data: days }, { data: leaves }, { data: balance }, { data: settings }, { data: me }] = await Promise.all([
    sb.from("attendance").select("work_date, status, clock_in, clock_out, late_minutes, note")
      .eq("employee_id", ctx.employeeId).gte("work_date", monthStart).order("work_date", { ascending: false }),
    sb.from("leave_requests").select("id, leave_type, from_date, to_date, days, half_day, reason, status, review_note")
      .eq("employee_id", ctx.employeeId).order("from_date", { ascending: false }).limit(12),
    sb.rpc("leave_balance", { p_employee: null, p_year: null }),
    sb.from("payroll_settings").select("shift_start, late_grace_min").maybeSingle(),
    sb.from("employees").select("weekly_off").eq("id", ctx.employeeId).maybeSingle(),
  ]);
  const rows = (days ?? []) as Day[];
  const todayRow = rows.find((d) => d.work_date === today);
  const bal = (balance ?? {}) as Balance;
  const grace = Number(settings?.late_grace_min ?? 15);
  const present = rows.reduce((s, d) => s + (d.status === "present" ? 1 : d.status === "half_day" ? 0.5 : 0), 0);
  const late = rows.filter((d) => d.late_minutes > grace).length;

  return (
    <AppShell ctx={ctx} title="Attendance & leave" subtitle={`OS 04 · People · ${formatMonthYear(monthStart)}`}>
      <section className="grid gap-6 lg:grid-cols-3">
        <div className="card p-5">
          <h2 className="mb-1 text-lg font-semibold">Today</h2>
          <p className="mb-4 text-xs text-charcoal/50">
            Shift starts {String(settings?.shift_start ?? "10:00").slice(0, 5)} · late after {grace} minutes
            {me ? ` · your weekly off is ${WEEKDAYS[Number(me.weekly_off)]}` : ""}
          </p>
          {todayRow?.status === "paid_leave" || todayRow?.status === "unpaid_leave" ? (
            <p className="text-sm">You are on approved leave today.</p>
          ) : todayRow?.clock_in && todayRow.clock_out ? (
            <p className="text-sm">In {formatTime(todayRow.clock_in)} · out {formatTime(todayRow.clock_out)}. See you tomorrow.</p>
          ) : (
            <ActionForm action={clockAction} className="space-y-2">
              {todayRow?.clock_in ? (
                <>
                  <p className="text-sm">Clocked in at {formatTime(todayRow.clock_in)}{todayRow.late_minutes > grace ? ` (${todayRow.late_minutes} min late)` : ""}.</p>
                  <input type="hidden" name="what" value="out" />
                  <SubmitButton>Clock out</SubmitButton>
                </>
              ) : (
                <>
                  <input type="hidden" name="what" value="in" />
                  <SubmitButton>Clock in</SubmitButton>
                </>
              )}
            </ActionForm>
          )}
        </div>
        <div className="grid grid-cols-2 gap-3 lg:col-span-2">
          <StatCard label="Days present this month" value={String(present)} />
          <StatCard label="Late arrivals" value={String(late)} tone={late > 2 ? "gold" : "default"} hint="More than 2 can cost the attendance bonus" />
          <StatCard label="Casual leave left" value={String(Number(bal.casual?.entitled ?? 0) - Number(bal.casual?.used ?? 0) - Number(bal.casual?.pending ?? 0))}
            hint={`${bal.casual?.used ?? 0} used · ${bal.casual?.pending ?? 0} pending of ${bal.casual?.entitled ?? 0}`} />
          <StatCard label="Sick leave left" value={String(Number(bal.sick?.entitled ?? 0) - Number(bal.sick?.used ?? 0) - Number(bal.sick?.pending ?? 0))}
            hint={`${bal.sick?.used ?? 0} used · ${bal.sick?.pending ?? 0} pending of ${bal.sick?.entitled ?? 0}`} />
        </div>
      </section>

      <section className="mt-6 grid gap-6 lg:grid-cols-3">
        <div className="card p-5">
          <h2 className="mb-1 text-lg font-semibold">Ask for leave</h2>
          <p className="mb-3 text-xs text-charcoal/50">Your manager approves it. Weekly offs and holidays are not counted.</p>
          <ActionForm action={requestLeaveAction} className="space-y-2">
            <select name="type" className="field" defaultValue="casual">
              <option value="casual">Casual leave</option>
              <option value="sick">Sick leave</option>
              <option value="unpaid">Unpaid leave</option>
            </select>
            <div className="flex gap-2">
              <label className="w-full text-xs text-charcoal/60">From<input name="from" type="date" required min={istDate(-7)} defaultValue={istDate(1)} className="field" /></label>
              <label className="w-full text-xs text-charcoal/60">To<input name="to" type="date" min={istDate(-7)} className="field" /></label>
            </div>
            <label className="flex items-center gap-2 text-sm"><input type="checkbox" name="halfDay" /> Half day (one date only)</label>
            <input name="reason" maxLength={300} placeholder="Reason" className="field" />
            <SubmitButton>Send request</SubmitButton>
          </ActionForm>
        </div>
        <div className="card p-5 lg:col-span-2">
          <h2 className="mb-3 text-lg font-semibold">My requests</h2>
          <DataTable head={["Dates", "Type", "Days", "Status", ""]} left={2}
            rows={((leaves ?? []) as Leave[]).map((l) => [
              l.from_date === l.to_date ? formatBusinessDate(l.from_date) : `${formatBusinessDate(l.from_date)} – ${formatBusinessDate(l.to_date)}`,
              <span key="t" className="capitalize">{l.leave_type}{l.half_day ? " (half)" : ""}</span>,
              String(Number(l.days)),
              <span key="s" title={l.review_note ?? undefined} className={l.status === "approved" ? "text-emerald" : l.status === "rejected" ? "text-rose" : ""}>
                {l.status}{l.review_note ? ` — ${l.review_note}` : ""}
              </span>,
              l.status === "pending" ? (
                <ActionForm key="c" action={cancelLeaveAction}><input type="hidden" name="id" value={l.id} /><SubmitButton className="text-xs underline">Cancel</SubmitButton></ActionForm>
              ) : "",
            ])} empty="No leave requests yet." />
        </div>
      </section>

      <section className="card mt-6 p-5">
        <h2 className="mb-3 text-lg font-semibold">This month</h2>
        <DataTable head={["Date", "Status", "In", "Out", "Late"]} left={2}
          rows={rows.map((d) => [
            formatBusinessDate(d.work_date),
            <span key="s" className={d.status === "absent" ? "text-rose" : ""}>{STATUS_LABEL[d.status] ?? d.status}{d.note && d.status !== "present" ? ` · ${d.note}` : ""}</span>,
            d.clock_in ? formatTime(d.clock_in) : "—",
            d.clock_out ? formatTime(d.clock_out) : "—",
            d.late_minutes > grace ? `${d.late_minutes} min` : "",
          ])} empty="Nothing recorded this month yet. Days you don't record show as weekly offs or wait for your manager." />
      </section>
    </AppShell>
  );
}
