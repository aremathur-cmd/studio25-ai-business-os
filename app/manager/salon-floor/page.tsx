import { AppShell } from "@/components/ui/AppShell";
import { BranchSwitcher } from "@/components/ui/BranchSwitcher";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { ActionForm, SubmitButton } from "@/components/forms/ActionForm";
import { MilestoneNote } from "@/components/ui/ModulePage";
import { requireRole } from "@/lib/auth/context";
import { pickBranch } from "@/lib/branch";
import { createClient } from "@/lib/supabase/server";
import { formatINR, formatTime } from "@/lib/format";
import { checkIn, closeVisit } from "./actions";
import { HEARD_FROM } from "@/lib/operations";

export const dynamic = "force-dynamic";

type Visit = {
  id: string;
  opened_at: string;
  customers: { full_name: string; phone: string; customer_code: string } | null;
  service_entries: {
    id: string; status: string; proposed_amount: number; approved_amount: number | null;
    services: { name: string } | null; employees: { first_name: string } | null;
    invoice_items: { id: string } | { id: string }[] | null;
  }[];
};

const billed = (x: Visit["service_entries"][number]["invoice_items"]) => (Array.isArray(x) ? x.length > 0 : !!x);

export default async function SalonFloorPage({ searchParams }: { searchParams: Promise<{ branch?: string }> }) {
  const ctx = await requireRole("manager", "owner");
  const { branch: code } = await searchParams;
  const branch = pickBranch(ctx, code);
  if (!branch) {
    return (
      <AppShell ctx={ctx} title="Salon floor">
        <div className="card p-6 text-sm">No branch is assigned to your login.</div>
      </AppShell>
    );
  }

  const sb = await createClient();
  const { data } = await sb
    .from("customer_visits")
    .select("id, opened_at, customers(full_name, phone, customer_code), service_entries(id, status, proposed_amount, approved_amount, services(name), employees(first_name), invoice_items(id))")
    .eq("branch_id", branch.id)
    .eq("status", "open")
    .order("opened_at");
  const visits = (data ?? []) as unknown as Visit[];

  return (
    <AppShell ctx={ctx} title="Salon floor" subtitle={`${branch.name} · ${visits.length} customer${visits.length === 1 ? "" : "s"} in the salon`}>
      <BranchSwitcher branches={ctx.branches} current={branch} basePath="/manager/salon-floor" />

      <section className="grid gap-6 lg:grid-cols-3">
        <div className="card p-5">
          <h2 className="mb-1 text-lg font-semibold">Check a customer in</h2>
          <p className="mb-4 text-xs text-charcoal/50">Opens a visit. New customers are registered with their name.</p>
          <ActionForm action={checkIn} className="space-y-3">
            <input type="hidden" name="branchId" value={branch.id} />
            <div>
              <label htmlFor="phone" className="mb-1 block text-sm font-medium">Mobile number</label>
              <input id="phone" name="phone" inputMode="numeric" maxLength={14} required placeholder="10-digit number" className="field" />
            </div>
            <div>
              <label htmlFor="name" className="mb-1 block text-sm font-medium">Name <span className="font-normal text-charcoal/50">(new customers)</span></label>
              <input id="name" name="name" maxLength={80} className="field" />
            </div>
            <div>
              <label htmlFor="heardFrom" className="mb-1 block text-sm font-medium">How did you hear about us? <span className="font-normal text-charcoal/50">(new customers)</span></label>
              <select id="heardFrom" name="heardFrom" defaultValue="" className="field">
                <option value="">— Not asked —</option>
                {HEARD_FROM.map(([code, label]) => <option key={code} value={code}>{label}</option>)}
              </select>
            </div>
            <fieldset className="space-y-2 rounded-md border border-charcoal/10 p-3 text-sm">
              <legend className="px-1 text-xs text-charcoal/60">Ask the customer — tick only if they say yes</legend>
              <label className="flex items-start gap-2"><input type="checkbox" name="waConsent" className="mt-0.5" /> WhatsApp updates about their bookings</label>
              <label className="flex items-start gap-2"><input type="checkbox" name="mkConsent" className="mt-0.5" /> Offers and revisit reminders on WhatsApp</label>
            </fieldset>
            <SubmitButton className="btn-primary w-full">Check in</SubmitButton>
          </ActionForm>
        </div>

        <div className="space-y-4 lg:col-span-2">
          {visits.length === 0 && <div className="card p-5 text-sm text-charcoal/60">No customers checked in right now.</div>}
          {visits.map((v) => {
            const total = v.service_entries.reduce((s, e) => s + Number(e.approved_amount ?? e.proposed_amount), 0);
            const allBilled = v.service_entries.every((e) => e.status === "rejected" || billed(e.invoice_items));
            return (
              <div key={v.id} className="card p-4">
                <div className="mb-2 flex flex-wrap items-baseline justify-between gap-2">
                  <p className="font-medium">
                    {v.customers?.full_name}
                    <span className="ml-2 text-xs font-normal text-charcoal/50">{v.customers?.customer_code} · {v.customers?.phone}</span>
                  </p>
                  <p className="text-xs text-charcoal/50">In at {formatTime(v.opened_at)}</p>
                </div>
                {v.service_entries.length === 0 ? (
                  <p className="text-sm text-charcoal/50">No services logged yet.</p>
                ) : (
                  <ul className="divide-y divide-black/5 text-sm">
                    {v.service_entries.map((e) => (
                      <li key={e.id} className="flex items-center justify-between py-1.5">
                        <span>{e.services?.name} <span className="text-xs text-charcoal/40">by {e.employees?.first_name}</span></span>
                        <span className="flex items-center gap-2">
                          <span className="tabular-nums">{formatINR(e.approved_amount ?? e.proposed_amount)}</span>
                          <StatusBadge status={billed(e.invoice_items) ? "billed" : e.status} />
                        </span>
                      </li>
                    ))}
                  </ul>
                )}
                <div className="mt-3 flex items-center justify-between">
                  <span className="text-sm font-semibold tabular-nums">{formatINR(total)}</span>
                  {allBilled && (
                    <ActionForm action={closeVisit} className="flex flex-col items-end">
                      <input type="hidden" name="visitId" value={v.id} />
                      <SubmitButton className="btn-reject py-1.5">{v.service_entries.length === 0 ? "Left without service" : "Close visit"}</SubmitButton>
                    </ActionForm>
                  )}
                </div>
              </div>
            );
          })}
        </div>
      </section>
      <MilestoneNote href="/manager/salon-floor" />
    </AppShell>
  );
}
