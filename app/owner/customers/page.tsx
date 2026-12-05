import { AppShell } from "@/components/ui/AppShell";
import { StatCard } from "@/components/ui/StatCard";
import { MilestoneNote } from "@/components/ui/ModulePage";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatDate, formatINR, formatLakh } from "@/lib/format";

export const dynamic = "force-dynamic";

type Top = { customer_id: string; customer_code: string; full_name: string; visits: number; lifetime_value: number; last_visit: string; member_plan: string | null };
type Membership = { status: string; entitlement: number; redeemed: number; amount_paid: number; membership_plans: { code: string; name: string } | null };
type Plan = { code: string; name: string; price: number; entitlement: number; validity_months: number };

export default async function CustomersPage() {
  const ctx = await requireRole("owner");
  const sb = await createClient();
  const [{ data: topData }, { data: memData }, { data: planData }, { count: customers }] = await Promise.all([
    sb.rpc("top_customers", { p_limit: 20 }),
    sb.from("customer_memberships").select("status, entitlement, redeemed, amount_paid, membership_plans(code, name)"),
    sb.from("membership_plans").select("code, name, price, entitlement, validity_months").order("price"),
    sb.from("customers").select("id", { count: "exact", head: true }),
  ]);
  const top = (topData ?? []) as Top[];
  const mem = (memData ?? []) as unknown as Membership[];
  const plans = (planData ?? []) as Plan[];
  const active = mem.filter((m) => m.status === "active");
  const liability = active.reduce((s, m) => s + Number(m.entitlement) - Number(m.redeemed), 0);

  return (
    <AppShell ctx={ctx} title="Customers & memberships" subtitle="OS 05 · Customer Experience · read-only">
      <section className="grid grid-cols-2 gap-3 lg:grid-cols-4">
        <StatCard label="Customers" value={(customers ?? 0).toLocaleString("en-IN")} />
        <StatCard label="Memberships sold" value={String(mem.length)} hint={`${active.length} active`} tone="gold" />
        <StatCard label="Membership receipts" value={formatLakh(mem.reduce((s, m) => s + Number(m.amount_paid), 0))} />
        <StatCard label="Unused entitlement" value={formatLakh(liability)} hint="Service value still owed on active memberships" tone="emerald" />
      </section>

      <section className="card mt-6 p-5">
        <h2 className="mb-3 text-lg font-semibold">Membership plans</h2>
        <div className="overflow-x-auto">
          <table className="w-full text-sm">
            <thead className="text-left text-xs uppercase tracking-wide text-charcoal/50">
              <tr><th className="py-2 pr-3">Plan</th><th className="py-2 pr-3 text-right">Customer pays</th><th className="py-2 pr-3 text-right">Entitlement</th><th className="py-2 pr-3 text-right">Validity</th><th className="py-2 pr-3 text-right">Sold</th><th className="py-2 text-right">Active</th></tr>
            </thead>
            <tbody className="divide-y divide-black/5">
              {plans.map((p) => {
                const ofPlan = mem.filter((m) => m.membership_plans?.code === p.code);
                return (
                  <tr key={p.code}>
                    <td className="py-2 pr-3 font-medium">{p.name}</td>
                    <td className="py-2 pr-3 text-right tabular-nums">{formatINR(p.price)}</td>
                    <td className="py-2 pr-3 text-right tabular-nums">{formatINR(p.entitlement)}</td>
                    <td className="py-2 pr-3 text-right">{p.validity_months} months</td>
                    <td className="py-2 pr-3 text-right tabular-nums">{ofPlan.length}</td>
                    <td className="py-2 text-right tabular-nums">{ofPlan.filter((m) => m.status === "active").length}</td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
        <p className="mt-3 text-xs text-charcoal/50">Plan values follow the blueprint and need confirming against the current website. Entitlement and accounting liability will be tracked separately to avoid double-counting revenue.</p>
      </section>

      <section className="card mt-6 p-5">
        <h2 className="mb-3 text-lg font-semibold">Top customers by lifetime value</h2>
        <div className="overflow-x-auto">
          <table className="w-full text-sm">
            <thead className="text-left text-xs uppercase tracking-wide text-charcoal/50">
              <tr><th className="py-2 pr-3">Customer</th><th className="py-2 pr-3 text-right">Visits</th><th className="py-2 pr-3 text-right">Lifetime value</th><th className="py-2 pr-3 text-right">Last visit</th><th className="py-2 text-right">Membership</th></tr>
            </thead>
            <tbody className="divide-y divide-black/5">
              {top.map((c) => (
                <tr key={c.customer_id}>
                  <td className="py-2 pr-3">{c.full_name} <span className="text-xs text-charcoal/40">{c.customer_code}</span></td>
                  <td className="py-2 pr-3 text-right tabular-nums">{c.visits}</td>
                  <td className="py-2 pr-3 text-right tabular-nums">{formatINR(c.lifetime_value)}</td>
                  <td className="py-2 pr-3 text-right">{formatDate(c.last_visit)}</td>
                  <td className="py-2 text-right">{c.member_plan ?? "—"}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </section>
      <MilestoneNote href="/owner/customers" />
    </AppShell>
  );
}
