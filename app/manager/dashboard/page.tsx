import Link from "next/link";
import { BranchSwitcher } from "@/components/ui/BranchSwitcher";
import { AppShell } from "@/components/ui/AppShell";
import { StatCard } from "@/components/ui/StatCard";
import type { BranchSummaryRow } from "@/components/dashboards/BranchSummary";
import { requireRole } from "@/lib/auth/context";
import { pickBranch } from "@/lib/branch";
import { createClient } from "@/lib/supabase/server";
import { formatINR, formatLakh, istDate, istStartOfDay, istStartOfMonth } from "@/lib/format";

export const dynamic = "force-dynamic";

type TodayRow = {
  status: string;
  approved_amount: number | null;
  proposed_amount: number;
  employees: { id: string; first_name: string; last_name: string } | null;
};

export default async function ManagerDashboard({ searchParams }: { searchParams: Promise<{ branch?: string }> }) {
  const ctx = await requireRole("manager", "owner");
  const { branch: code } = await searchParams;
  const branch = pickBranch(ctx, code);
  if (!branch) {
    return (
      <AppShell ctx={ctx} title="Branch dashboard">
        <div className="card p-6 text-sm">No branch is assigned to your login.</div>
      </AppShell>
    );
  }

  const sb = await createClient();
  const now = new Date().toISOString();
  const dayStart = istStartOfDay();

  const [day, month, today, pending, visits, unpaid, closings] = await Promise.all([
    sb.rpc("branch_summary", { p_from: dayStart, p_to: now }),
    sb.rpc("branch_summary", { p_from: istStartOfMonth(), p_to: now }),
    sb.from("service_entries").select("status, approved_amount, proposed_amount, employees(id, first_name, last_name)")
      .eq("branch_id", branch.id).gte("performed_at", dayStart).neq("status", "rejected"),
    sb.from("service_entries").select("id", { count: "exact", head: true }).eq("branch_id", branch.id).eq("status", "pending"),
    sb.from("customer_visits").select("id", { count: "exact", head: true }).eq("branch_id", branch.id).eq("status", "open"),
    sb.from("invoices").select("id", { count: "exact", head: true }).eq("branch_id", branch.id).in("status", ["unpaid", "partially_paid"]),
    sb.from("daily_closings").select("business_date, status").eq("branch_id", branch.id).gte("business_date", istDate(-6)),
  ]);

  const d = ((day.data ?? []) as BranchSummaryRow[]).find((r) => r.branch_id === branch.id);
  const m = ((month.data ?? []) as BranchSummaryRow[]).find((r) => r.branch_id === branch.id);
  const approvedDays = new Set(((closings.data ?? []) as { business_date: string; status: string }[])
    .filter((c) => c.status === "approved").map((c) => c.business_date));
  const openDays = [-1, -2, -3, -4, -5, -6].map((o) => istDate(o)).filter((x) => !approvedDays.has(x)).length;

  const byEmployee = new Map<string, { name: string; count: number; approved: number; pending: number }>();
  for (const r of (today.data ?? []) as unknown as TodayRow[]) {
    if (!r.employees) continue;
    const row = byEmployee.get(r.employees.id) ?? { name: `${r.employees.first_name} ${r.employees.last_name}`, count: 0, approved: 0, pending: 0 };
    row.count += 1;
    if (r.status === "approved") row.approved += Number(r.approved_amount);
    else row.pending += Number(r.proposed_amount);
    byEmployee.set(r.employees.id, row);
  }
  const team = [...byEmployee.values()].sort((a, b) => b.approved + b.pending - (a.approved + a.pending));
  const q = `?branch=${branch.code}`;

  const tile = (href: string, label: string, value: number, hint: string) => (
    <Link href={href + q} className={`card block p-4 hover:border-gold ${value > 0 ? "border-l-4 border-l-gold" : ""}`}>
      <p className="text-xs uppercase tracking-wide text-charcoal/55">{label}</p>
      <p className="mt-1 text-2xl font-semibold tabular-nums">{value}</p>
      <p className="mt-1 text-xs text-charcoal/50">{hint} →</p>
    </Link>
  );

  return (
    <AppShell ctx={ctx} title={branch.name} subtitle={`Branch dashboard · ${branch.code}`}>
      <BranchSwitcher branches={ctx.branches} current={branch} basePath="/manager/dashboard" />

      <section className="grid grid-cols-2 gap-3 lg:grid-cols-3">
        <StatCard label="Today approved" value={formatINR(d?.approved_revenue)} hint={`${d?.approved_count ?? 0} services`} tone="emerald" />
        <StatCard label="Month approved" value={formatLakh(m?.approved_revenue)} hint={`${m?.approved_count ?? 0} services`} tone="gold" />
        <StatCard label="Month avg ticket"
          value={formatINR(m && Number(m.approved_count) ? Number(m.approved_revenue) / Number(m.approved_count) : 0)} />
      </section>

      <h2 className="mb-3 mt-6 text-sm font-semibold uppercase tracking-wide text-charcoal/60">Work to do</h2>
      <section className="grid grid-cols-2 gap-3 lg:grid-cols-4">
        {tile("/manager/salon-floor", "Customers in salon", visits.count ?? 0, "Salon floor")}
        {tile("/manager/approvals", "Services to approve", pending.count ?? 0, "Approvals")}
        {tile("/manager/billing", "Unpaid invoices", unpaid.count ?? 0, "Billing & payments")}
        {tile("/manager/day-end", "Days not yet closed", openDays, "Day-end (last 6 days)")}
      </section>

      <section className="card mt-6 p-5">
        <h2 className="mb-4 text-lg font-semibold">Team today</h2>
        {team.length === 0 ? (
          <p className="text-sm text-charcoal/60">No services logged yet today.</p>
        ) : (
          <ul className="divide-y divide-black/5 text-sm">
            {team.map((t) => (
              <li key={t.name} className="flex justify-between py-2">
                <span>{t.name} <span className="text-xs text-charcoal/40">· {t.count} services</span></span>
                <span className="tabular-nums">
                  {formatINR(t.approved)}
                  {t.pending > 0 && <span className="ml-1 text-xs text-[#7a6440]">+{formatINR(t.pending)} pending</span>}
                </span>
              </li>
            ))}
          </ul>
        )}
      </section>
    </AppShell>
  );
}
