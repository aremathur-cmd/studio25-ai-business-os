import { AppShell } from "@/components/ui/AppShell";
import { StatCard } from "@/components/ui/StatCard";
import { BranchTable, type BranchSummaryRow } from "@/components/dashboards/BranchSummary";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatINR, formatLakh, istStartOfMonth } from "@/lib/format";

export const dynamic = "force-dynamic";

export default async function AccountantDashboard() {
  const ctx = await requireRole("accountant");
  const supabase = await createClient();
  const { data } = await supabase.rpc("branch_summary", { p_from: istStartOfMonth(), p_to: new Date().toISOString() });
  const rows = (data ?? []) as BranchSummaryRow[];

  const revenue = rows.reduce((s, r) => s + Number(r.approved_revenue), 0);
  const pendingValue = rows.reduce((s, r) => s + Number(r.pending_value), 0);

  return (
    <AppShell ctx={ctx} title="Finance overview" subtitle="Read-only · month to date">
      <section className="grid grid-cols-2 gap-3 lg:grid-cols-3">
        <StatCard label="Approved service revenue" value={formatLakh(revenue)} tone="gold" />
        <StatCard label="Unapproved (not yet revenue)" value={formatINR(pendingValue)} />
        <StatCard label="Ledgers & GST" value="Phase 5" hint="Journal entries post from locked day-ends" />
      </section>
      <section className="card mt-6 p-5">
        <h2 className="mb-4 text-lg font-semibold">Revenue by branch</h2>
        <BranchTable rows={rows} />
      </section>
    </AppShell>
  );
}
