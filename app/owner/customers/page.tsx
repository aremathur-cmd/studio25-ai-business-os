import { AppShell } from "@/components/ui/AppShell";
import { StatCard } from "@/components/ui/StatCard";
import Link from "next/link";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatBusinessDate, formatDate, formatINR, formatLakh } from "@/lib/format";

export const dynamic = "force-dynamic";

type Top = { customer_id: string; customer_code: string; full_name: string; visits: number; lifetime_value: number; last_visit: string; member_plan: string | null };
type Membership = { status: string; entitlement: number; redeemed: number; amount_paid: number; membership_plans: { code: string; name: string } | null };
type Overview = { active: number; value_left: number; owed: number; sold_month: { count: number; amount: number }; redeemed_month: number;
  expiring: { customer_id: string; name: string; phone: string; no: string; plan: string; left: number; expires_on: string; branch: string }[] };
type Plan = { code: string; name: string; price: number; entitlement: number; validity_months: number };

export default async function CustomersPage() {
  const ctx = await requireRole("owner");
  const sb = await createClient();
  const [{ data: topData }, { data: memData }, { data: planData }, { count: customers }, { data: ovData }] = await Promise.all([
    sb.rpc("top_customers", { p_limit: 20 }),
    sb.from("customer_memberships").select("status, entitlement, redeemed, amount_paid, membership_plans(code, name)"),
    sb.from("membership_plans").select("code, name, price, entitlement, validity_months").order("price"),
    sb.from("customers").select("id", { count: "exact", head: true }),
    sb.rpc("membership_overview"),
  ]);
  const ov = ovData as Overview | null;
  const top = (topData ?? []) as Top[];
  const mem = (memData ?? []) as unknown as Membership[];
  const plans = (planData ?? []) as Plan[];
  const active = mem.filter((m) => m.status === "active");
  const liability = active.reduce((s, m) => s + Number(m.entitlement) - Number(m.redeemed), 0);

  return (
    <AppShell ctx={ctx} title="Customers & memberships" subtitle="OS 05 · Customer Experience · memberships and customer value">
      <section className="grid grid-cols-2 gap-3 lg:grid-cols-4">
        <StatCard label="Customers" value={(customers ?? 0).toLocaleString("en-IN")} hint={`${mem.length} memberships sold in total`} />
        <StatCard label="Active memberships" value={String(ov?.active ?? active.length)} hint={ov ? `${formatINR(ov.value_left)} of services still to be used` : undefined} tone="gold" />
        <StatCard label="Owed to members" value={formatLakh(ov?.owed ?? liability)} hint="Paid but not yet used (excludes bonus value)" tone="emerald" />
        <StatCard label="This month" value={ov ? `${ov.sold_month.count} sold` : "—"} hint={ov ? `${formatINR(ov.sold_month.amount)} received · ${formatINR(ov.redeemed_month)} used` : undefined} />
      </section>
      <p className="mt-3 text-sm"><Link href="/manager/customers" className="underline">Open the customer desk</Link> to look up a customer, sell a membership or add notes. Balances are used from Billing → “Pay from membership”.</p>

      {ov && ov.expiring.length > 0 && (
        <section className="card mt-6 p-5">
          <h2 className="mb-1 text-lg font-semibold">Expiring in the next 30 days ({ov.expiring.length})</h2>
          <p className="mb-3 text-xs text-charcoal/50">Unused value lapses on expiry. A reminder call or WhatsApp now usually brings the customer in.</p>
          <table className="w-full text-sm"><tbody>
            {ov.expiring.map((e) => (
              <tr key={e.no} className="border-t border-black/5">
                <td className="py-1.5"><Link href={`/manager/customers?c=${e.customer_id}`} className="hover:underline">{e.name}</Link> <span className="text-xs text-charcoal/40">{e.phone}</span></td>
                <td className="text-xs text-charcoal/60">{e.plan} · {e.no} · {e.branch}</td>
                <td className="text-right tabular-nums">{formatINR(e.left)} left</td>
                <td className="text-right text-xs">{formatBusinessDate(e.expires_on)}</td>
              </tr>
            ))}
          </tbody></table>
        </section>
      )}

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
        <p className="mt-3 text-xs text-charcoal/50">Plan values follow the blueprint; confirm them against the current website. Only VIP covers hair colour, smoothening / keratin / botox and bond repair. In the books, the paid part of an unused balance is owed to the customer; the bonus part is counted as a discount only when it is used.</p>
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
    </AppShell>
  );
}
