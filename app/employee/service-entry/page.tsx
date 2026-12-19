import { AppShell } from "@/components/ui/AppShell";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { LogServiceForm, type BomLine, type ProductOption, type ServiceOption, type VisitOption } from "@/components/forms/LogServiceForm";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatINR, formatTime, istStartOfDay } from "@/lib/format";

export const dynamic = "force-dynamic";

type Visit = { id: string; opened_at: string; customers: { full_name: string; customer_code: string } | null };
type Entry = { id: string; status: string; proposed_amount: number; approved_amount: number | null; performed_at: string;
  services: { name: string } | null; customers: { full_name: string } | null };

export default async function ServiceEntryPage() {
  const ctx = await requireRole("employee");
  const sb = await createClient();
  const branch = ctx.branches[0];

  const [{ data: employee }, { data: servicesData }, { data: visitData }, { data: todayData }, { data: bomData }, { data: productData }] = await Promise.all([
    ctx.employeeId
      ? sb.from("employees").select("designations(service_categories)").eq("id", ctx.employeeId).maybeSingle()
      : Promise.resolve({ data: null }),
    sb.from("services").select("id, name, base_price, price_type, unit_label, service_categories(code, name)").eq("active", true).order("name"),
    branch
      ? sb.from("customer_visits").select("id, opened_at, customers(full_name, customer_code)").eq("branch_id", branch.id).eq("status", "open").order("opened_at", { ascending: false })
      : Promise.resolve({ data: [] }),
    ctx.employeeId
      ? sb.from("service_entries").select("id, status, proposed_amount, approved_amount, performed_at, services(name), customers(full_name)")
          .eq("performed_by", ctx.employeeId).gte("performed_at", istStartOfDay()).order("performed_at", { ascending: false })
      : Promise.resolve({ data: [] }),
    sb.from("service_bom").select("service_id, variant, product_id, quantity"),
    sb.from("products").select("id, name, sku, unit, category").eq("active", true).order("name"),
  ]);

  const allowed = new Set(((employee as unknown as { designations: { service_categories: string[] } | null })?.designations?.service_categories) ?? []);
  const services: ServiceOption[] = ((servicesData ?? []) as unknown as {
    id: string; name: string; base_price: number; price_type: "fixed" | "from" | "per_unit"; unit_label: string | null;
    service_categories: { code: string; name: string } | null;
  }[])
    .filter((s) => allowed.size === 0 || allowed.has(s.service_categories?.code ?? ""))
    .map((s) => ({ id: s.id, name: s.name, base_price: Number(s.base_price), price_type: s.price_type, unit_label: s.unit_label,
      category: s.service_categories?.name ?? "Other" }));

  const visits: VisitOption[] = ((visitData ?? []) as unknown as Visit[]).map((v) => ({
    id: v.id,
    label: `${v.customers?.full_name} · ${v.customers?.customer_code} · in at ${formatTime(v.opened_at)}`,
  }));
  const today = (todayData ?? []) as unknown as Entry[];

  return (
    <AppShell ctx={ctx} title="Log a service" subtitle={branch?.name}>
      <section className="grid gap-6 lg:grid-cols-5">
        <div className="card p-5 lg:col-span-2">
          <h2 className="mb-1 text-lg font-semibold">Completed service</h2>
          <p className="mb-4 text-xs text-charcoal/50">Pick the customer from today&apos;s visits and confirm the products you used. Your manager approves the charge.</p>
          <LogServiceForm services={services} visits={visits}
            bom={((bomData ?? []) as BomLine[]).filter((b) => services.some((s) => s.id === b.service_id))}
            products={(productData ?? []) as ProductOption[]} />
        </div>
        <div className="card p-5 lg:col-span-3">
          <h2 className="mb-4 text-lg font-semibold">Logged today</h2>
          {today.length === 0 ? (
            <p className="text-sm text-charcoal/60">Nothing logged yet today.</p>
          ) : (
            <ul className="divide-y divide-black/5">
              {today.map((e) => (
                <li key={e.id} className="flex items-center justify-between gap-3 py-2.5 text-sm">
                  <div className="min-w-0">
                    <p className="truncate font-medium">{e.services?.name}</p>
                    <p className="truncate text-xs text-charcoal/50">{e.customers?.full_name} · {formatTime(e.performed_at)}</p>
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
