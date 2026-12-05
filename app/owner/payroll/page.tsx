import Link from "next/link";
import { AppShell } from "@/components/ui/AppShell";
import { StatCard } from "@/components/ui/StatCard";
import { ActionForm, SubmitButton } from "@/components/forms/ActionForm";
import { DataTable } from "@/components/inventory/DataTable";
import { requireRole, type UserContext } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { fixedPayrollByBranch, describeSlabs, RUN_STATUS_LABEL, WEEKDAYS, type Slab } from "@/lib/payroll";
import { formatBusinessDate, formatDate, formatINR, formatLakh, formatMonthYear, istMonthStart } from "@/lib/format";
import {
  advanceAction, calculateAction, holidayAction, runStepAction, saveSalaryAction, saveSchemeAction, settingsAction,
} from "@/lib/payroll/actions";

export const dynamic = "force-dynamic";

type Sb = Awaited<ReturnType<typeof createClient>>;
const TABS = [["runs", "Payroll runs"], ["schemes", "Incentive schemes"], ["setup", "Salaries & settings"]] as const;
type Tab = (typeof TABS)[number][0];

type Run = { id: string; run_no: string; period_month: string; status: string; calculated_at: string | null; verified_at: string | null;
  approved_at: string | null; paid_at: string | null; payment_reference: string | null; return_note: string | null;
  calculated_by: string | null; verified_by: string | null; approved_by: string | null; paid_by: string | null;
  totals: Record<string, number> };
type Designation = { id: string; code: string; name: string; service_categories: string[] };
type Scheme = { id: string; designation_id: string; effective_from: string; basis: string; revenue_scope: string; flat_rate_pct: number;
  categories: string[] | null; retail_rate_pct: number; monthly_target: number; performance_bonus: number; attendance_bonus: number;
  max_late_days: number; note: string | null; incentive_slabs: { from_amount: number; to_amount: number | null; rate_pct: number }[] };

export default async function PayrollPage({ searchParams }: { searchParams: Promise<{ tab?: string; run?: string; d?: string }> }) {
  const ctx = await requireRole("owner", "accountant");
  const q = await searchParams;
  const tab: Tab = (TABS.map((t) => t[0]) as string[]).includes(q.tab ?? "") ? (q.tab as Tab) : "runs";
  const sb = await createClient();
  return (
    <AppShell ctx={ctx} title="Payroll" subtitle="OS 04 · People · attendance → branch check → accountant → owner approval">
      <nav className="mb-5 flex flex-wrap gap-1 border-b border-black/10">
        {TABS.map(([k, label]) => (
          <Link key={k} href={`/owner/payroll?tab=${k}`} className={`-mb-px border-b-2 px-3 py-2 text-sm ${tab === k ? "border-charcoal font-medium" : "border-transparent text-charcoal/60 hover:text-charcoal"}`}>
            {label}
          </Link>
        ))}
      </nav>
      {tab === "runs" && <RunsTab sb={sb} ctx={ctx} runId={q.run} />}
      {tab === "schemes" && <SchemesTab sb={sb} ctx={ctx} code={q.d} />}
      {tab === "setup" && <SetupTab sb={sb} ctx={ctx} />}
    </AppShell>
  );
}

// ---------------------------------------------------------------- Runs
async function RunsTab({ sb, ctx, runId }: { sb: Sb; ctx: UserContext; runId?: string }) {
  const { data: runsData } = await sb.from("payroll_runs").select("*").order("period_month", { ascending: false });
  const runs = (runsData ?? []) as Run[];
  const run = runs.find((r) => r.id === runId) ?? runs[0];
  const lastMonth = istMonthStart(-1).slice(0, 7);

  return (
    <div className="space-y-6">
      <section className="card flex flex-wrap items-end gap-4 p-5">
        <div className="flex-1">
          <h2 className="text-lg font-semibold">Calculate a month</h2>
          <p className="text-xs text-charcoal/50">After the month ends. Uses marked attendance, approved leave, and services that are paid with verified payments. Recalculating a draft clears the branch checks.</p>
        </div>
        <ActionForm action={calculateAction} className="flex items-end gap-2">
          <label className="text-xs text-charcoal/60">Month<input type="month" name="month" defaultValue={run?.status === "draft" ? run.period_month.slice(0, 7) : lastMonth} max={lastMonth} className="field" /></label>
          <SubmitButton>{run?.status === "draft" ? "Calculate / recalculate" : "Calculate"}</SubmitButton>
        </ActionForm>
      </section>

      {runs.length > 0 && (
        <div className="flex flex-wrap gap-2 text-sm">
          {runs.map((r) => (
            <Link key={r.id} href={`/owner/payroll?run=${r.id}`} className={`rounded-full px-3 py-1 ${r.id === run?.id ? "bg-charcoal text-ivory" : "border border-black/10"}`}>
              {formatMonthYear(r.period_month)} · {r.status}
            </Link>
          ))}
        </div>
      )}
      {run ? <RunDetail sb={sb} ctx={ctx} run={run} /> : <p className="card p-5 text-sm text-charcoal/60">No payroll has been calculated yet.</p>}
    </div>
  );
}

async function RunDetail({ sb, ctx, run }: { sb: Sb; ctx: UserContext; run: Run }) {
  type Slip = { id: string; scheduled_days: number; payable_days: number; lop_days: number; late_days: number; monthly_fixed: number;
    lop_deduction: number; service_basis: number; service_incentive: number; retail_incentive: number; performance_bonus: number;
    attendance_bonus: number; gross: number; advance_recovery: number; pf: number; esi: number; net_pay: number; branch_id: string;
    employees: { employee_code: string; first_name: string; last_name: string } | null; designations: { name: string } | null };
  const [{ data: slipData }, { data: rb }, { data: people }, { data: br }] = await Promise.all([
    sb.from("payslips").select("id, scheduled_days, payable_days, lop_days, late_days, monthly_fixed, lop_deduction, service_basis, service_incentive, retail_incentive, performance_bonus, attendance_bonus, gross, advance_recovery, pf, esi, net_pay, branch_id, employees(employee_code, first_name, last_name), designations(name)")
      .eq("run_id", run.id),
    sb.from("payroll_run_branches").select("branch_id, verified_by, verified_at, note").eq("run_id", run.id),
    sb.from("profiles").select("id, full_name"),
    sb.from("branches").select("id, code, name").order("code"),
  ]);
  const slips = ((slipData ?? []) as unknown as Slip[]).sort((a, b) => (a.employees?.employee_code ?? "").localeCompare(b.employees?.employee_code ?? ""));
  const name = new Map(((people ?? []) as { id: string; full_name: string }[]).map((p) => [p.id, p.full_name]));
  const branches = (br ?? []) as { id: string; code: string; name: string }[];
  const bname = new Map(branches.map((b) => [b.id, b.name]));
  const checks = (rb ?? []) as { branch_id: string; verified_by: string | null; verified_at: string | null; note: string | null }[];
  const t = run.totals ?? {};
  const incentives = Number(t.service_incentive ?? 0) + Number(t.retail_incentive ?? 0) + Number(t.bonuses ?? 0);
  const allChecked = checks.length > 0 && checks.every((c) => c.verified_at);
  const step = (label: string, who: string | null, at: string | null) => (
    <li className={at ? "text-charcoal" : "text-charcoal/40"}>{at ? "✓" : "○"} {label}{at ? ` — ${who ? name.get(who) ?? "" : ""}, ${formatDate(at)}` : ""}</li>
  );

  return (
    <>
      <section className="grid grid-cols-2 gap-3 lg:grid-cols-4">
        <StatCard label={`${run.run_no} · ${formatMonthYear(run.period_month)}`} value={formatLakh(t.net_pay)} hint={`Net pay to ${t.employees ?? 0} staff`} tone="emerald" />
        <StatCard label="Fixed salaries" value={formatLakh(t.fixed)} hint={`Loss of pay −${formatINR(t.lop_deduction)}`} />
        <StatCard label="Incentives and bonuses" value={formatINR(incentives)} tone="gold" hint={t.fixed ? `${((incentives / Number(t.fixed)) * 100).toFixed(1)}% of fixed pay` : undefined} />
        <StatCard label="Deductions" value={formatINR(Number(t.advance_recovery ?? 0) + Number(t.pf ?? 0) + Number(t.esi ?? 0))}
          hint={`Advances ${formatINR(t.advance_recovery)} · PF ${formatINR(t.pf)} · ESI ${formatINR(t.esi)}`} />
      </section>

      <section className="grid gap-6 lg:grid-cols-3">
        <div className="card p-5">
          <h3 className="mb-2 font-semibold">{RUN_STATUS_LABEL[run.status] ?? run.status}</h3>
          <ul className="space-y-1 text-sm">
            {step("Calculated", run.calculated_by, run.calculated_at)}
            <li className={allChecked ? "" : "text-charcoal/40"}>{allChecked ? "✓" : "○"} Branch managers checked ({checks.filter((c) => c.verified_at).length}/{checks.length})</li>
            {step("Verified by accountant", run.verified_by, run.verified_at)}
            {step("Approved by owner", run.approved_by, run.approved_at)}
            {step(`Paid${run.payment_reference ? ` (ref. ${run.payment_reference})` : ""}`, run.paid_by, run.paid_at)}
          </ul>
          {run.return_note && <p className="mt-2 text-sm text-rose">Sent back: {run.return_note}</p>}
          <div className="mt-4 space-y-3">
            {run.status === "draft" && ctx.role === "accountant" && (
              <ActionForm action={runStepAction} className="space-y-2">
                <input type="hidden" name="runId" value={run.id} />
                <input type="hidden" name="step" value="verify" />
                <SubmitButton className="btn-approve">{allChecked ? "Verify and send to owner" : "Verify (waiting for branches)"}</SubmitButton>
              </ActionForm>
            )}
            {run.status === "draft" && ctx.role === "owner" && <p className="text-xs text-charcoal/50">The accountant verifies once every branch has checked its figures.</p>}
            {run.status === "verified" && ctx.role === "owner" && (
              <ActionForm action={runStepAction}>
                <input type="hidden" name="runId" value={run.id} />
                <input type="hidden" name="step" value="approve" />
                <SubmitButton className="btn-approve">Approve payroll and lock {formatMonthYear(run.period_month)}</SubmitButton>
              </ActionForm>
            )}
            {run.status === "verified" && (
              <ActionForm action={runStepAction} className="flex gap-2">
                <input type="hidden" name="runId" value={run.id} />
                <input type="hidden" name="step" value="return" />
                <input name="note" required maxLength={300} placeholder="What needs to change" className="field py-1.5 text-sm" />
                <SubmitButton className="btn-reject">Send back</SubmitButton>
              </ActionForm>
            )}
            {run.status === "approved" && (
              <ActionForm action={runStepAction} className="flex gap-2">
                <input type="hidden" name="runId" value={run.id} />
                <input type="hidden" name="step" value="paid" />
                <input name="reference" required maxLength={80} placeholder="Bank batch reference" className="field py-1.5 text-sm" />
                <SubmitButton>Mark paid</SubmitButton>
              </ActionForm>
            )}
          </div>
        </div>
        <div className="card p-5">
          <h3 className="mb-2 font-semibold">Branch checks</h3>
          <DataTable head={["Branch", "Checked by", ""]} left={3}
            rows={checks.map((c) => [
              bname.get(c.branch_id) ?? "",
              c.verified_at ? `${name.get(c.verified_by ?? "") ?? ""}, ${formatDate(c.verified_at)}` : <span key="w" className="text-gold">Waiting</span>,
              c.note ? <span key="n" className="text-xs text-charcoal/50">{c.note}</span> : "",
            ])} empty="No branches." />
        </div>
        <div className="card p-5">
          <h3 className="mb-2 font-semibold">Accounting entry</h3>
          <DataTable head={["Account", "Debit", "Credit"]} left={1} rows={[
            ["Salaries (fixed, net of loss of pay)", formatINR(Number(t.fixed ?? 0) - Number(t.lop_deduction ?? 0)), ""],
            ["Incentives and bonuses", formatINR(incentives), ""],
            ["Employee PF payable", "", formatINR(t.pf)],
            ["Employee ESI payable", "", formatINR(t.esi)],
            ["Salary advances (recovered)", "", formatINR(t.advance_recovery)],
            ["Salaries payable (bank)", "", formatINR(t.net_pay)],
          ]} empty="" />
          <p className="mt-2 text-xs text-charcoal/50">Posted to the ledgers in Milestone 5. Employer PF/ESI contributions are not included.</p>
          <div className="mt-3 flex gap-3 text-sm">
            <a href={`/api/payroll/export?run=${run.id}&kind=register`} className="underline">Salary register (CSV)</a>
            {(run.status === "approved" || run.status === "paid") && <a href={`/api/payroll/export?run=${run.id}&kind=bank`} className="underline">Bank payment file (CSV)</a>}
          </div>
        </div>
      </section>

      <section className="card p-5">
        <h3 className="mb-3 font-semibold">Salary register</h3>
        <DataTable head={["Employee", "Branch · role", "Days", "Fixed", "LOP", "Eligible revenue", "Incentive", "Bonus", "Gross", "Deductions", "Net", ""]}
          rows={slips.map((s) => [
            <span key="n">{s.employees?.first_name} {s.employees?.last_name}<span className="block text-xs text-charcoal/50">{s.employees?.employee_code}</span></span>,
            <span key="b" className="text-xs">{bname.get(s.branch_id)}<span className="block text-charcoal/50">{s.designations?.name}</span></span>,
            `${Number(s.payable_days)}/${Number(s.scheduled_days)}${s.late_days ? ` · ${s.late_days} late` : ""}`,
            formatINR(s.monthly_fixed),
            Number(s.lop_deduction) ? <span key="l" className="text-rose">−{formatINR(s.lop_deduction)}</span> : "—",
            formatINR(s.service_basis),
            formatINR(Number(s.service_incentive) + Number(s.retail_incentive)),
            formatINR(Number(s.performance_bonus) + Number(s.attendance_bonus)),
            formatINR(s.gross),
            formatINR(Number(s.advance_recovery) + Number(s.pf) + Number(s.esi)),
            <b key="net">{formatINR(s.net_pay)}</b>,
            <Link key="v" href={`/payslip/${s.id}`} className="underline">Payslip</Link>,
          ])} empty="No payslips." />
        <p className="mt-3 text-xs text-charcoal/50">Illustrative salaries and statutory deductions (PF 12% of basic up to ₹15,000; ESI 0.75% where gross ≤ ₹21,000). Validate with your accountant before real use.</p>
      </section>
    </>
  );
}

// ---------------------------------------------------------------- Schemes
async function SchemesTab({ sb, ctx, code }: { sb: Sb; ctx: UserContext; code?: string }) {
  const [{ data: des }, { data: sch }, { data: cats }, { data: lastApproved }] = await Promise.all([
    sb.from("designations").select("id, code, name, service_categories").order("name"),
    sb.from("incentive_schemes").select("*, incentive_slabs(from_amount, to_amount, rate_pct)").order("effective_from", { ascending: false }),
    sb.from("service_categories").select("code, name").order("name"),
    sb.from("payroll_runs").select("period_month").in("status", ["approved", "paid"]).order("period_month", { ascending: false }).limit(1),
  ]);
  const designations = (des ?? []) as Designation[];
  const schemes = (sch ?? []) as Scheme[];
  const current = (id: string) => schemes.find((s) => s.designation_id === id && s.effective_from <= istMonthStart());
  const sel = designations.find((d) => d.code === code) ?? designations[0];
  const cur = sel ? schemes.find((s) => s.designation_id === sel.id) : undefined;   // latest version, including future
  const slabs: Slab[] = (cur?.incentive_slabs ?? []).map((x) => ({ from: Number(x.from_amount), to: x.to_amount === null ? null : Number(x.to_amount), rate_pct: Number(x.rate_pct) })).sort((a, b) => a.from - b.from);
  const lastLocked = (lastApproved ?? [])[0]?.period_month as string | undefined;
  const minMonth = (() => {
    const base = lastLocked ? new Date(`${lastLocked}T00:00:00Z`) : new Date(`${istMonthStart()}T00:00:00Z`);
    if (lastLocked) base.setUTCMonth(base.getUTCMonth() + 1);
    const cm = new Date(`${istMonthStart()}T00:00:00Z`);
    return (base > cm ? base : cm).toISOString().slice(0, 7);
  })();
  const owner = ctx.role === "owner";

  return (
    <div className="grid gap-6 lg:grid-cols-5">
      <section className="card p-5 lg:col-span-3">
        <h2 className="mb-1 text-lg font-semibold">Schemes in force</h2>
        <p className="mb-3 text-xs text-charcoal/50">Choose per role: progressive slabs, a flat rate, or none. Only paid services with verified payments count. Changes apply from a month that is not yet approved.</p>
        <DataTable head={["Role", "Rule", "Extras", ""]} left={3}
          rows={designations.map((d) => {
            const s = current(d.id);
            const sl = (s?.incentive_slabs ?? []).map((x) => ({ from: Number(x.from_amount), to: x.to_amount === null ? null : Number(x.to_amount), rate_pct: Number(x.rate_pct) }));
            return [
              <span key="d" className="font-medium">{d.name}</span>,
              !s ? <span key="r" className="text-charcoal/40">No scheme</span> : (
                <span key="r" className="text-xs">
                  {s.basis === "slab" && <>Slabs on {s.revenue_scope === "branch" ? "branch" : "own"} revenue: {describeSlabs(sl, formatLakh)}</>}
                  {s.basis === "flat" && <>{Number(s.flat_rate_pct)}% of {s.revenue_scope === "branch" ? "branch" : "own"} revenue</>}
                  {s.basis === "none" && <>No service incentive</>}
                  {s.categories ? <span className="block text-charcoal/50">{s.categories.join(", ")}</span> : null}
                </span>
              ),
              s ? (
                <span key="e" className="text-xs">
                  {Number(s.retail_rate_pct) ? `Retail ${Number(s.retail_rate_pct)}% · ` : ""}
                  {Number(s.monthly_target) ? `${formatINR(s.performance_bonus)} at ${formatLakh(s.monthly_target)} · ` : ""}
                  {Number(s.attendance_bonus) ? `Attendance ${formatINR(s.attendance_bonus)}` : ""}
                </span>
              ) : "",
              owner ? <Link key="e" href={`/owner/payroll?tab=schemes&d=${d.code}`} className="underline">Edit</Link> : "",
            ];
          })} empty="No designations." />
        <h3 className="mb-2 mt-6 font-semibold">History</h3>
        <DataTable head={["From", "Role", "Rule"]} left={3}
          rows={schemes.map((s) => [
            formatMonthYear(s.effective_from), designations.find((d) => d.id === s.designation_id)?.name ?? "",
            `${s.basis}${s.basis === "flat" ? ` ${Number(s.flat_rate_pct)}%` : ""}${s.note ? ` — ${s.note}` : ""}`,
          ])} empty="None." />
      </section>

      {owner && sel && (
        <section className="card p-5 lg:col-span-2">
          <h2 className="mb-1 text-lg font-semibold">Edit: {sel.name}</h2>
          <p className="mb-3 text-xs text-charcoal/50">Saving creates a new version from the chosen month; earlier months keep their own rules.</p>
          <ActionForm action={saveSchemeAction} className="space-y-3">
            <input type="hidden" name="designationId" value={sel.id} />
            <label className="block text-xs text-charcoal/60">Applies from<input type="month" name="effectiveFrom" min={minMonth} defaultValue={minMonth} required className="field" /></label>
            <div className="grid grid-cols-2 gap-2">
              <label className="text-xs text-charcoal/60">Incentive type
                <select name="basis" defaultValue={cur?.basis ?? "flat"} className="field">
                  <option value="slab">Progressive slabs</option><option value="flat">Flat rate</option><option value="none">None</option>
                </select>
              </label>
              <label className="text-xs text-charcoal/60">Revenue counted
                <select name="scope" defaultValue={cur?.revenue_scope ?? "own"} className="field">
                  <option value="own">Their own services</option><option value="branch">Whole branch</option>
                </select>
              </label>
            </div>
            <label className="block text-xs text-charcoal/60">Flat rate % (for flat)<input name="flatRate" type="number" step="0.1" min={0} max={50} defaultValue={Number(cur?.flat_rate_pct ?? 0)} className="field" /></label>
            <fieldset>
              <legend className="mb-1 text-xs text-charcoal/60">Slabs (for progressive) — leave the last “up to” empty</legend>
              {[0, 1, 2, 3, 4].map((i) => (
                <div key={i} className="mb-1 grid grid-cols-3 gap-1">
                  <input name={`slab.from.${i}`} type="number" min={0} step={1000} placeholder="From ₹" defaultValue={slabs[i]?.from ?? (i === 0 ? 0 : "")} className="field py-1.5 text-sm" />
                  <input name={`slab.to.${i}`} type="number" min={0} step={1000} placeholder="Up to ₹" defaultValue={slabs[i]?.to ?? ""} className="field py-1.5 text-sm" />
                  <input name={`slab.rate.${i}`} type="number" min={0} max={50} step="0.1" placeholder="Rate %" defaultValue={slabs[i]?.rate_pct ?? ""} className="field py-1.5 text-sm" />
                </div>
              ))}
            </fieldset>
            <fieldset>
              <legend className="mb-1 text-xs text-charcoal/60">Service categories that earn (none ticked = all)</legend>
              <div className="flex flex-wrap gap-x-3 gap-y-1 text-sm">
                {((cats ?? []) as { code: string; name: string }[]).map((c) => (
                  <label key={c.code} className="flex items-center gap-1">
                    <input type="checkbox" name="cat" value={c.code} defaultChecked={cur?.categories?.includes(c.code) ?? false} /> {c.name}
                  </label>
                ))}
              </div>
            </fieldset>
            <div className="grid grid-cols-2 gap-2">
              <label className="text-xs text-charcoal/60">Retail commission %<input name="retailRate" type="number" step="0.1" min={0} max={50} defaultValue={Number(cur?.retail_rate_pct ?? 0)} className="field" /></label>
              <label className="text-xs text-charcoal/60">Monthly target ₹<input name="target" type="number" min={0} step={1000} defaultValue={Number(cur?.monthly_target ?? 0)} className="field" /></label>
              <label className="text-xs text-charcoal/60">Bonus at target ₹<input name="performanceBonus" type="number" min={0} step={100} defaultValue={Number(cur?.performance_bonus ?? 0)} className="field" /></label>
              <label className="text-xs text-charcoal/60">Attendance bonus ₹<input name="attendanceBonus" type="number" min={0} step={100} defaultValue={Number(cur?.attendance_bonus ?? 0)} className="field" /></label>
              <label className="text-xs text-charcoal/60">Late days allowed<input name="maxLateDays" type="number" min={0} max={31} defaultValue={cur?.max_late_days ?? 2} className="field" /></label>
            </div>
            <input name="note" maxLength={300} placeholder="Note (optional)" defaultValue={cur?.note ?? ""} className="field" />
            <SubmitButton>Save scheme</SubmitButton>
          </ActionForm>
        </section>
      )}
    </div>
  );
}

// ---------------------------------------------------------------- Salaries & settings
async function SetupTab({ sb, ctx }: { sb: Sb; ctx: UserContext }) {
  type Structure = { monthly_fixed: number; effective_from: string; designation_id: string; designations: { name: string } | null };
  type Advance = { id: string; amount: number; monthly_recovery: number; recovered: number; given_on: string; status: string; note: string | null;
    employees: { first_name: string; last_name: string; employee_code: string } | null };
  const [{ data: st }, byBranch, { data: des }, { data: settings }, { data: hol }, { data: adv }, { data: emps }] = await Promise.all([
    sb.from("salary_structures").select("monthly_fixed, effective_from, designation_id, designations(name)").order("effective_from", { ascending: false }),
    fixedPayrollByBranch(sb),
    sb.from("designations").select("id, code, name").order("name"),
    sb.from("payroll_settings").select("*").maybeSingle(),
    sb.from("holidays").select("holiday_date, name").gte("holiday_date", istMonthStart(-1)).order("holiday_date"),
    sb.from("salary_advances").select("id, amount, monthly_recovery, recovered, given_on, status, note, employees(first_name, last_name, employee_code)").order("given_on", { ascending: false }),
    sb.from("employees").select("id, first_name, last_name, employee_code, weekly_off").eq("active", true).order("employee_code"),
  ]);
  const structures = (st ?? []) as unknown as Structure[];
  const latest = new Map<string, Structure>();
  for (const s of structures) if (!latest.has(s.designation_id)) latest.set(s.designation_id, s);
  const s = (settings ?? {}) as Record<string, unknown>;
  const owner = ctx.role === "owner";
  const total = byBranch.reduce((a, b) => a + b.monthly_fixed, 0);

  return (
    <div className="space-y-6">
      <section className="grid gap-6 lg:grid-cols-2">
        <div className="card p-5">
          <h2 className="mb-1 text-lg font-semibold">Compensation master</h2>
          <p className="mb-3 text-xs text-charcoal/50">Illustrative demo figures, not actual Studio 25 salaries or validated minimum-wage rates.</p>
          <DataTable head={["Designation", "Monthly fixed", "From"]} left={1}
            rows={[...latest.values()].sort((a, b) => b.monthly_fixed - a.monthly_fixed).map((x) => [x.designations?.name ?? "", formatINR(x.monthly_fixed), formatMonthYear(x.effective_from)])}
            empty="No salaries set." />
          {owner && (
            <ActionForm action={saveSalaryAction} className="mt-4 flex flex-wrap items-end gap-2">
              <select name="designationId" className="field max-w-[12rem]">{((des ?? []) as Designation[]).map((d) => <option key={d.id} value={d.id}>{d.name}</option>)}</select>
              <input name="monthlyFixed" type="number" min={0} step={500} required placeholder="Monthly ₹" className="field max-w-[8rem]" />
              <input name="effectiveFrom" type="month" required min={istMonthStart().slice(0, 7)} defaultValue={istMonthStart().slice(0, 7)} className="field max-w-[10rem]" />
              <SubmitButton>Set salary</SubmitButton>
            </ActionForm>
          )}
        </div>
        <div className="card p-5">
          <h2 className="mb-3 text-lg font-semibold">Monthly fixed payroll by branch</h2>
          <DataTable head={["Branch", "Employees", "Fixed salaries"]} left={1}
            rows={[...byBranch.map((b) => [ctx.branches.find((x) => x.id === b.branch_id)?.name ?? b.branch_code, String(b.employees), formatINR(b.monthly_fixed)]),
              [<b key="t">Total</b>, <b key="e">{byBranch.reduce((a, b) => a + b.employees, 0)}</b>, <b key="f">{formatINR(total)}</b>]]}
            empty="No employees." />
          <h3 className="mb-2 mt-5 font-semibold">Weekly offs</h3>
          <p className="text-xs text-charcoal/60">
            {((emps ?? []) as { first_name: string; employee_code: string; weekly_off: number }[]).map((e) => `${e.first_name} (${WEEKDAYS[e.weekly_off].slice(0, 3)})`).join(" · ")}
          </p>
        </div>
      </section>

      <section className="grid gap-6 lg:grid-cols-3">
        <div className="card p-5">
          <h2 className="mb-3 text-lg font-semibold">Rules</h2>
          <ActionForm action={settingsAction} className="space-y-2">
            <div className="grid grid-cols-2 gap-2">
              <label className="text-xs text-charcoal/60">Shift starts<input name="shift_start" type="time" defaultValue={String(s.shift_start ?? "10:00").slice(0, 5)} disabled={!owner} className="field" /></label>
              <label className="text-xs text-charcoal/60">Late after (min)<input name="late_grace_min" type="number" min={0} max={120} defaultValue={Number(s.late_grace_min ?? 15)} disabled={!owner} className="field" /></label>
              <label className="text-xs text-charcoal/60">Pay-day divisor<input name="divisor_days" type="number" min={20} max={31} defaultValue={Number(s.divisor_days ?? 26)} disabled={!owner} className="field" /></label>
              <label className="text-xs text-charcoal/60">Casual leave / year<input name="casual_leave_per_year" type="number" step="0.5" min={0} max={60} defaultValue={Number(s.casual_leave_per_year ?? 12)} disabled={!owner} className="field" /></label>
              <label className="text-xs text-charcoal/60">Sick leave / year<input name="sick_leave_per_year" type="number" step="0.5" min={0} max={60} defaultValue={Number(s.sick_leave_per_year ?? 6)} disabled={!owner} className="field" /></label>
            </div>
            <label className="flex items-center gap-2 text-sm"><input type="checkbox" name="incentive_needs_verified_payment" defaultChecked={s.incentive_needs_verified_payment !== false} disabled={!owner} /> Incentives only after payment is verified</label>
            <label className="flex items-center gap-2 text-sm"><input type="checkbox" name="pf_enabled" defaultChecked={s.pf_enabled !== false} disabled={!owner} /> Deduct employee PF (illustrative)</label>
            <label className="flex items-center gap-2 text-sm"><input type="checkbox" name="esi_enabled" defaultChecked={s.esi_enabled !== false} disabled={!owner} /> Deduct employee ESI (illustrative)</label>
            <p className="text-xs text-charcoal/50">Loss of pay per day = monthly fixed ÷ divisor.</p>
            {owner && <SubmitButton>Save rules</SubmitButton>}
          </ActionForm>
        </div>
        <div className="card p-5">
          <h2 className="mb-3 text-lg font-semibold">Holidays</h2>
          <DataTable head={["Date", "Holiday", ""]} left={2}
            rows={((hol ?? []) as { holiday_date: string; name: string }[]).map((h) => [
              formatBusinessDate(h.holiday_date), h.name,
              owner ? <ActionForm key="r" action={holidayAction}><input type="hidden" name="date" value={h.holiday_date} /><input type="hidden" name="remove" value="1" /><SubmitButton className="text-xs underline">Remove</SubmitButton></ActionForm> : "",
            ])} empty="No holidays set. Salons usually stay open; add closures here." />
          {owner && (
            <ActionForm action={holidayAction} className="mt-3 flex flex-wrap gap-2">
              <input name="date" type="date" required className="field max-w-[10rem]" />
              <input name="name" required maxLength={80} placeholder="Name" className="field max-w-[10rem]" />
              <SubmitButton>Add</SubmitButton>
            </ActionForm>
          )}
        </div>
        <div className="card p-5">
          <h2 className="mb-3 text-lg font-semibold">Salary advances</h2>
          <DataTable head={["Employee", "Advance", "Recovered", "Monthly"]} left={1}
            rows={((adv ?? []) as unknown as Advance[]).map((a) => [
              <span key="e">{a.employees?.first_name} {a.employees?.last_name}<span className="block text-xs text-charcoal/50">{formatBusinessDate(a.given_on)} · {a.status}</span></span>,
              formatINR(a.amount), formatINR(a.recovered), formatINR(a.monthly_recovery),
            ])} empty="No advances." />
          <ActionForm action={advanceAction} className="mt-3 space-y-2">
            <select name="employeeId" className="field">
              {((emps ?? []) as { id: string; first_name: string; last_name: string; employee_code: string }[]).map((e) => <option key={e.id} value={e.id}>{e.first_name} {e.last_name} ({e.employee_code})</option>)}
            </select>
            <div className="flex gap-2">
              <input name="amount" type="number" min={1} required placeholder="Amount ₹" className="field" />
              <input name="recovery" type="number" min={1} required placeholder="Per month ₹" className="field" />
            </div>
            <input name="note" maxLength={300} placeholder="Reason" className="field" />
            <SubmitButton>Record advance</SubmitButton>
          </ActionForm>
        </div>
      </section>
    </div>
  );
}
