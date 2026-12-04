import Link from "next/link";
import { AppShell } from "@/components/ui/AppShell";
import { StatCard } from "@/components/ui/StatCard";
import { ReviewEntryForm } from "@/components/forms/ReviewEntryForm";
import type { BranchSummaryRow } from "@/components/dashboards/BranchSummary";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatINR, formatLakh, formatTime, istStartOfDay, istStartOfMonth } from "@/lib/format";

export const dynamic = "force-dynamic";

type Pending = {
  id: string;
  proposed_amount: number;
  performed_at: string;
  services: { name: string } | null;
  customers: { full_name: string; phone: string } | null;
  employees: { first_name: string; last_name: string } | null;
};

type TodayRow = {
  status: string;
  approved_amount: number | null;
  proposed_amount: number;
  employees: { id: string; first_name: string; last_name: string } | null;
};

export default async function ManagerDashboard({ searchParams }: { searchParams: Promise<{ branch?: string }> }) {
  const ctx = await requireRole("manager", "owner");
  const { branch: branchParam } = await searchParams;
  const branch = ctx.branches.find((b) => b.code === branchParam) ?? ctx.branches[0];

  if (!branch) {
    return (
      <AppShell ctx={ctx} title="Branch operations">
        <div className="card p-6 text-sm">No branch is assigned to your login.</div>
      </AppShell>
    );
  }

  const supabase = await createClient();
  const now = new Date().toISOString();
  const dayStart = istStartOfDay();

  const [{ data: daySummary }, { data: monthSummary }, { data: pendingData }, { data: todayData }] = await Promise.all([
    supabase.rpc("branch_summary", { p_from: dayStart, p_to: now }),
    supabase.rpc("branch_summary", { p_from: istStartOfMonth(), p_to: now }),
    supabase
      .from("service_entries")
      .select("id, proposed_amount, performed_at, services(name), customers(full_name, phone), employees(first_name, last_name)")
      .eq("branch_id", branch.id)
      .eq("status", "pending")
      .order("performed_at"),
    supabase
      .from("service_entries")
      .select("status, approved_amount, proposed_amount, employees(id, first_name, last_name)")
      .eq("branch_id", branch.id)
      .gte("performed_at", dayStart)
      .neq("status", "rejected"),
  ]);

  const day = ((daySummary ?? []) as BranchSummaryRow[]).find((r) => r.branch_id === branch.id);
  const month = ((monthSummary ?? []) as BranchSummaryRow[]).find((r) => r.branch_id === branch.id);
  const pending = (pendingData ?? []) as unknown as Pending[];

  const byEmployee = new Map<string, { name: string; count: number; approved: number; pending: number }>();
  for (const r of (todayData ?? []) as unknown as TodayRow[]) {
    if (!r.employees) continue;
    const row = byEmployee.get(r.employees.id) ?? { name: `${r.employees.first_name} ${r.employees.last_name}`, count: 0, approved: 0, pending: 0 };
    row.count += 1;
    if (r.status === "approved") row.approved += Number(r.approved_amount);
    else row.pending += Number(r.proposed_amount);
    byEmployee.set(r.employees.id, row);
  }
  const team = [...byEmployee.values()].sort((a, b) => b.approved + b.pending - (a.approved + a.pending));

  return (
    <AppShell ctx={ctx} title={branch.name} subtitle={`Branch operations · ${branch.code}`}>
      {ctx.branches.length > 1 && (
        <nav className="mb-5 flex flex-wrap gap-2">
          {ctx.branches.map((b) => (
            <Link key={b.id} href={`/manager/dashboard?branch=${b.code}`}
              className={`rounded-full px-3 py-1 text-xs ${b.id === branch.id ? "bg-charcoal text-ivory" : "bg-white border border-black/10"}`}>
              {b.name}
            </Link>
          ))}
        </nav>
      )}

      <section className="grid grid-cols-2 gap-3 lg:grid-cols-4">
        <StatCard label="Today approved" value={formatINR(day?.approved_revenue)} hint={`${day?.approved_count ?? 0} services`} tone="emerald" />
        <StatCard label="Awaiting approval" value={String(pending.length)} hint={formatINR(pending.reduce((s, p) => s + Number(p.proposed_amount), 0))} tone="gold" />
        <StatCard label="Month approved" value={formatLakh(month?.approved_revenue)} hint={`${month?.approved_count ?? 0} services`} />
        <StatCard label="Month avg ticket"
          value={formatINR(month && Number(month.approved_count) ? Number(month.approved_revenue) / Number(month.approved_count) : 0)} />
      </section>

      <section className="mt-6 grid gap-6 lg:grid-cols-3">
        <div className="card p-5 lg:col-span-2">
          <h2 className="mb-1 text-lg font-semibold">Service approvals</h2>
          <p className="mb-4 text-xs text-charcoal/50">Adjust the charge for any discount, then approve. Approved entries are locked.</p>
          {pending.length === 0 ? (
            <p className="text-sm text-charcoal/60">Nothing waiting for approval.</p>
          ) : (
            <ul className="space-y-4">
              {pending.map((p) => (
                <li key={p.id} className="rounded-xl border border-black/5 p-3">
                  <div className="mb-2 flex flex-wrap items-baseline justify-between gap-2 text-sm">
                    <p>
                      <span className="font-medium">{p.services?.name}</span>
                      <span className="text-charcoal/50"> by {p.employees?.first_name} {p.employees?.last_name}</span>
                    </p>
                    <p className="text-xs text-charcoal/50">
                      {p.customers?.full_name} · {formatTime(p.performed_at)} · proposed {formatINR(p.proposed_amount)}
                    </p>
                  </div>
                  <ReviewEntryForm entryId={p.id} proposed={Number(p.proposed_amount)} />
                </li>
              ))}
            </ul>
          )}
        </div>

        <div className="card p-5">
          <h2 className="mb-4 text-lg font-semibold">Team today</h2>
          {team.length === 0 ? (
            <p className="text-sm text-charcoal/60">No services logged yet today.</p>
          ) : (
            <ul className="divide-y divide-black/5 text-sm">
              {team.map((t) => (
                <li key={t.name} className="flex justify-between py-2">
                  <span>{t.name} <span className="text-xs text-charcoal/40">· {t.count}</span></span>
                  <span className="tabular-nums">
                    {formatINR(t.approved)}
                    {t.pending > 0 && <span className="ml-1 text-xs text-[#7a6440]">+{formatINR(t.pending)}</span>}
                  </span>
                </li>
              ))}
            </ul>
          )}
        </div>
      </section>
    </AppShell>
  );
}
