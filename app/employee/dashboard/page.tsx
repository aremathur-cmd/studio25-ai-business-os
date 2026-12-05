import { AppShell } from "@/components/ui/AppShell";
import { StatCard } from "@/components/ui/StatCard";
import { StatusBadge } from "@/components/ui/StatusBadge";
import Link from "next/link";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatDate, formatINR, formatLakh, formatTime, istStartOfDay, istStartOfMonth } from "@/lib/format";

function earningsTotal(e: unknown): number {
  const x = (e ?? {}) as Record<string, number>;
  return Number(x.service_incentive ?? 0) + Number(x.retail_incentive ?? 0) + Number(x.performance_bonus ?? 0) + Number(x.attendance_bonus ?? 0);
}

export const dynamic = "force-dynamic";

type Entry = {
  id: string;
  status: "pending" | "approved" | "rejected";
  proposed_amount: number;
  approved_amount: number | null;
  performed_at: string;
  services: { name: string } | null;
  customers: { full_name: string } | null;
};

export default async function EmployeeDashboard() {
  const ctx = await requireRole("employee", "receptionist");
  const supabase = await createClient();
  const branch = ctx.branches[0];

  if (!ctx.employeeId) {
    return (
      <AppShell ctx={ctx} title={`Welcome, ${ctx.fullName}`}>
        <div className="card p-6 text-sm">Your login is not linked to an employee record yet.</div>
      </AppShell>
    );
  }

  const monthStart = istStartOfMonth();
  const dayStart = istStartOfDay();

  const [{ data: employee }, { data: entriesData }, { data: earnings }] = await Promise.all([
    supabase.from("employees").select("first_name, designations(name, service_categories)").eq("id", ctx.employeeId).maybeSingle(),
    supabase
      .from("service_entries")
      .select("id, status, proposed_amount, approved_amount, performed_at, services(name), customers(full_name)")
      .eq("performed_by", ctx.employeeId)
      .gte("performed_at", monthStart)
      .order("performed_at", { ascending: false }),
    supabase.rpc("my_earnings", { p_month: null }),
  ]);

  const entries = (entriesData ?? []) as unknown as Entry[];
  const designation = (employee as unknown as { designations: { name: string; service_categories: string[] } | null })?.designations;
  const dayStartMs = new Date(dayStart).getTime();
  const today = entries.filter((e) => new Date(e.performed_at).getTime() >= dayStartMs && e.status !== "rejected");
  const approvedToday = today.filter((e) => e.status === "approved").reduce((s, e) => s + Number(e.approved_amount), 0);
  const pendingToday = today.filter((e) => e.status === "pending").reduce((s, e) => s + Number(e.proposed_amount), 0);
  const monthApproved = entries.filter((e) => e.status === "approved").reduce((s, e) => s + Number(e.approved_amount), 0);
  const monthCount = entries.filter((e) => e.status === "approved").length;

  return (
    <AppShell
      ctx={ctx}
      title={`Welcome, ${(employee as { first_name?: string } | null)?.first_name ?? ctx.fullName}`}
      subtitle={[designation?.name, branch?.name].filter(Boolean).join(" · ")}
    >
      <section className="grid grid-cols-2 gap-3 lg:grid-cols-4">
        <StatCard label="Today's services" value={String(today.length)} />
        <StatCard label="Today approved" value={formatINR(approvedToday)} hint={pendingToday ? `${formatINR(pendingToday)} awaiting approval` : undefined} tone="emerald" />
        <StatCard label="Month approved" value={formatLakh(monthApproved)} hint={`${monthCount} services`} tone="gold" />
        <StatCard label="Incentives so far" value={formatINR(earningsTotal(earnings))} hint="Provisional · paid and verified services" />
      </section>

      <section className="mt-6 grid gap-6 lg:grid-cols-5">
        <div className="card flex flex-col justify-between p-5 lg:col-span-2">
          <div>
            <h2 className="text-lg font-semibold">Finished a service?</h2>
            <p className="mt-1 text-sm text-charcoal/60">Log it against the customer&apos;s visit so your manager can approve it.</p>
          </div>
          <Link href="/employee/service-entry" className="btn-primary mt-4 w-full">Log a service</Link>
        </div>
        <div className="card p-5 lg:col-span-3">
          <h2 className="mb-4 text-lg font-semibold">My services this month</h2>
          {entries.length === 0 ? (
            <p className="text-sm text-charcoal/60">No services logged yet this month.</p>
          ) : (
            <ul className="divide-y divide-black/5">
              {entries.slice(0, 15).map((e) => (
                <li key={e.id} className="flex items-center justify-between gap-3 py-2.5 text-sm">
                  <div className="min-w-0">
                    <p className="truncate font-medium">{e.services?.name}</p>
                    <p className="truncate text-xs text-charcoal/50">
                      {e.customers?.full_name} · {formatDate(e.performed_at)}, {formatTime(e.performed_at)}
                    </p>
                  </div>
                  <div className="flex shrink-0 items-center gap-3">
                    <span className="tabular-nums">{formatINR(e.approved_amount ?? e.proposed_amount)}</span>
                    <StatusBadge status={e.status} />
                  </div>
                </li>
              ))}
            </ul>
          )}
        </div>
      </section>
    </AppShell>
  );
}
