import { AppShell } from "@/components/ui/AppShell";
import { BranchSwitcher } from "@/components/ui/BranchSwitcher";
import { ReviewEntryForm } from "@/components/forms/ReviewEntryForm";
import { requireRole } from "@/lib/auth/context";
import { pickBranch } from "@/lib/branch";
import { createClient } from "@/lib/supabase/server";
import { formatDate, formatINR, formatTime } from "@/lib/format";

export const dynamic = "force-dynamic";

type Pending = {
  id: string;
  proposed_amount: number;
  quantity: number;
  list_amount: number | null;
  performed_at: string;
  visit_id: string | null;
  services: { name: string; unit_label: string | null } | null;
  customers: { full_name: string; phone: string } | null;
  employees: { first_name: string; last_name: string } | null;
};

export default async function ApprovalsPage({ searchParams }: { searchParams: Promise<{ branch?: string }> }) {
  const ctx = await requireRole("manager", "owner");
  const { branch: code } = await searchParams;
  const branch = pickBranch(ctx, code);
  if (!branch) {
    return (
      <AppShell ctx={ctx} title="Service approvals">
        <div className="card p-6 text-sm">No branch is assigned to your login.</div>
      </AppShell>
    );
  }

  const sb = await createClient();
  const { data } = await sb
    .from("service_entries")
    .select("id, proposed_amount, quantity, list_amount, performed_at, visit_id, services(name, unit_label), customers(full_name, phone), employees(first_name, last_name)")
    .eq("branch_id", branch.id)
    .eq("status", "pending")
    .order("performed_at");
  const pending = (data ?? []) as unknown as Pending[];

  return (
    <AppShell ctx={ctx} title="Service approvals" subtitle={`${branch.name} · ${branch.code}`}>
      <BranchSwitcher branches={ctx.branches} current={branch} basePath="/manager/approvals" />
      <section className="card p-5">
        <p className="mb-4 text-xs text-charcoal/50">
          Adjust the charge for any discount, then approve. Going below the menu price needs a reason. A reason is required to reject. Approved services move to Billing.
        </p>
        {pending.length === 0 ? (
          <p className="text-sm text-charcoal/60">Nothing waiting for approval.</p>
        ) : (
          <ul className="space-y-4">
            {pending.map((p) => (
              <li key={p.id} className="rounded-xl border border-black/5 p-3">
                <div className="mb-2 flex flex-wrap items-baseline justify-between gap-2 text-sm">
                  <p>
                    <span className="font-medium">{p.services?.name}</span>
                    {p.services?.unit_label && <span className="text-charcoal/60"> × {Number(p.quantity)} {p.services.unit_label}s</span>}
                    <span className="text-charcoal/50"> by {p.employees?.first_name} {p.employees?.last_name}</span>
                    {!p.visit_id && <span className="ml-2 rounded bg-black/5 px-1.5 text-[10px] text-charcoal/50">no visit</span>}
                  </p>
                  <p className="text-xs text-charcoal/50">
                    {p.customers?.full_name} · {formatDate(p.performed_at)}, {formatTime(p.performed_at)} · proposed {formatINR(p.proposed_amount)}
                    {p.list_amount != null && <> · menu {formatINR(p.list_amount)}</>}
                  </p>
                </div>
                <ReviewEntryForm entryId={p.id} proposed={Number(p.proposed_amount)} menu={p.list_amount == null ? null : Number(p.list_amount)} />
              </li>
            ))}
          </ul>
        )}
      </section>
    </AppShell>
  );
}
