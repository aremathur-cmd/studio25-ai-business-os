import Link from "next/link";
import { AppShell } from "@/components/ui/AppShell";
import { BranchSwitcher } from "@/components/ui/BranchSwitcher";
import { ActionForm, SubmitButton } from "@/components/forms/ActionForm";
import { requireRole } from "@/lib/auth/context";
import { pickBranch } from "@/lib/branch";
import { createClient } from "@/lib/supabase/server";
import { formatBusinessDate, formatINR, istDate } from "@/lib/format";
import { submitDayEnd } from "./actions";

export const dynamic = "force-dynamic";

type Preview = {
  services_count: number; gross_amount: number; discount_amount: number; net_sales: number;
  pending_approvals: number; unbilled_count: number; invoiced_amount: number; outstanding: number;
  cash_collected: number; upi_collected: number; card_collected: number;
  pending_verification: number; exceptions_count: number;
};

type Closing = {
  id: string; business_date: string; status: "submitted" | "returned" | "approved";
  net_sales: number; cash_variance: number | null; owner_note: string | null; manager_note: string | null;
};

const STATUS_STYLE: Record<string, string> = {
  submitted: "bg-gold-soft text-[#7a6440]",
  returned: "bg-rose-soft text-rose",
  approved: "bg-emerald-soft text-emerald",
};

export default async function DayEndPage({ searchParams }: { searchParams: Promise<{ branch?: string; date?: string }> }) {
  const ctx = await requireRole("manager", "owner");
  const { branch: code, date: dateParam } = await searchParams;
  const branch = pickBranch(ctx, code);
  if (!branch) {
    return (
      <AppShell ctx={ctx} title="Day-end">
        <div className="card p-6 text-sm">No branch is assigned to your login.</div>
      </AppShell>
    );
  }

  const supabase = await createClient();
  const { data: closingData } = await supabase
    .from("daily_closings")
    .select("id, business_date, status, net_sales, cash_variance, owner_note, manager_note")
    .eq("branch_id", branch.id)
    .order("business_date", { ascending: false })
    .limit(14);
  const closings = (closingData ?? []) as Closing[];
  const byDate = new Map(closings.map((c) => [c.business_date, c]));

  // Offer the last few days that are not yet approved
  const candidates = [0, -1, -2, -3, -4, -5, -6].map((o) => istDate(o)).filter((d) => byDate.get(d)?.status !== "approved");
  const date = dateParam && /^\d{4}-\d{2}-\d{2}$/.test(dateParam) ? dateParam : candidates[candidates.length - 1] ?? istDate();
  const existing = byDate.get(date);

  const { data: previewData, error } = await supabase.rpc("day_end_preview", { p_branch: branch.id, p_date: date });
  const v = previewData as Preview | null;
  const blocked = v ? Number(v.pending_approvals) > 0 || Number(v.unbilled_count) > 0 : true;
  const canSubmit = !blocked && existing?.status !== "submitted" && existing?.status !== "approved";

  const row = (label: string, value: string, strong = false) => (
    <div className="flex justify-between py-1.5">
      <dt className="text-charcoal/60">{label}</dt>
      <dd className={`tabular-nums ${strong ? "font-semibold" : ""}`}>{value}</dd>
    </div>
  );

  return (
    <AppShell ctx={ctx} title="Day-end closing" subtitle={`${branch.name} · ${branch.code}`}>
      <BranchSwitcher branches={ctx.branches} current={branch} basePath="/manager/day-end" />

      <div className="mb-5 flex flex-wrap items-center gap-2 text-xs">
        <span className="text-charcoal/50">Open days:</span>
        {candidates.length === 0 && <span>none, all caught up</span>}
        {candidates.map((d) => (
          <Link key={d} href={`/manager/day-end?branch=${branch.code}&date=${d}`}
            className={`rounded-full px-3 py-1 ${d === date ? "bg-charcoal text-ivory" : "border border-black/10 bg-white"}`}>
            {formatBusinessDate(d)}{byDate.get(d) ? ` · ${byDate.get(d)!.status}` : ""}
          </Link>
        ))}
      </div>

      <section className="grid gap-6 lg:grid-cols-5">
        <div className="card p-5 lg:col-span-3">
          <div className="mb-3 flex items-center justify-between">
            <h2 className="text-lg font-semibold">{formatBusinessDate(date)}</h2>
            {existing && (
              <span className={`rounded-full px-2 py-0.5 text-xs font-medium capitalize ${STATUS_STYLE[existing.status]}`}>
                {existing.status}
              </span>
            )}
          </div>
          {error || !v ? (
            <p className="text-sm text-rose">Could not load the day&apos;s figures.</p>
          ) : (
            <dl className="divide-y divide-black/5 text-sm">
              {row("Services delivered", String(v.services_count))}
              {row("Gross business (before discounts)", formatINR(v.gross_amount))}
              {row("Discounts approved", `− ${formatINR(v.discount_amount)}`)}
              {row("Net service sales", formatINR(v.net_sales), true)}
              {row("Invoiced", formatINR(v.invoiced_amount))}
              {row("Cash collected", formatINR(v.cash_collected))}
              {row("UPI collected", formatINR(v.upi_collected))}
              {row("Card collected", formatINR(v.card_collected))}
              {row("UPI / card awaiting verification", formatINR(v.pending_verification))}
              {row("Outstanding on invoices", formatINR(v.outstanding))}
              {row("Payment exceptions", String(v.exceptions_count))}
            </dl>
          )}
          {existing?.status === "returned" && existing.owner_note && (
            <p className="mt-4 rounded-lg bg-rose-soft px-3 py-2 text-sm text-rose">Returned by owner: {existing.owner_note}</p>
          )}
        </div>

        <div className="card p-5 lg:col-span-2">
          <h2 className="mb-3 text-lg font-semibold">Submit for owner approval</h2>
          {v && Number(v.pending_approvals) > 0 && (
            <p className="mb-3 rounded-lg bg-gold-soft px-3 py-2 text-sm">
              {v.pending_approvals} service(s) still need approval.{" "}
              <Link className="underline" href={`/manager/dashboard?branch=${branch.code}`}>Approve them</Link>
            </p>
          )}
          {v && Number(v.unbilled_count) > 0 && (
            <p className="mb-3 rounded-lg bg-gold-soft px-3 py-2 text-sm">
              {v.unbilled_count} approved service(s) are not billed.{" "}
              <Link className="underline" href={`/manager/billing?branch=${branch.code}`}>Bill them</Link>
            </p>
          )}
          {existing?.status === "submitted" && <p className="text-sm text-charcoal/70">Waiting for the owner to approve.</p>}
          {existing?.status === "approved" && <p className="text-sm text-emerald">Approved and locked.</p>}
          {canSubmit && v && (
            <ActionForm action={submitDayEnd} className="space-y-3">
              <input type="hidden" name="branchId" value={branch.id} />
              <input type="hidden" name="date" value={date} />
              <div>
                <label htmlFor="cashCounted" className="mb-1 block text-sm font-medium">Cash physically counted (₹)</label>
                <input id="cashCounted" name="cashCounted" type="number" min={0} step="0.01" required className="field"
                  placeholder={`System expects ${Number(v.cash_collected).toFixed(0)}`} />
                <p className="mt-1 text-xs text-charcoal/50">Count the drawer before entering. Any difference is shown to the owner.</p>
              </div>
              <div>
                <label htmlFor="note" className="mb-1 block text-sm font-medium">Note for the owner</label>
                <textarea id="note" name="note" rows={3} maxLength={500} className="field" placeholder="Optional" />
              </div>
              <SubmitButton className="btn-primary w-full">Submit day-end</SubmitButton>
            </ActionForm>
          )}
        </div>
      </section>

      <section className="card mt-6 p-5">
        <h2 className="mb-3 text-lg font-semibold">Recent day-ends</h2>
        <table className="w-full text-sm">
          <thead className="text-left text-xs uppercase tracking-wide text-charcoal/50">
            <tr><th className="py-2">Date</th><th className="py-2 text-right">Net sales</th><th className="py-2 text-right">Cash variance</th><th className="py-2 text-right">Status</th></tr>
          </thead>
          <tbody className="divide-y divide-black/5">
            {closings.map((c) => (
              <tr key={c.id}>
                <td className="py-2">{formatBusinessDate(c.business_date)}</td>
                <td className="py-2 text-right tabular-nums">{formatINR(c.net_sales)}</td>
                <td className={`py-2 text-right tabular-nums ${Number(c.cash_variance) !== 0 ? "text-rose" : ""}`}>{formatINR(c.cash_variance)}</td>
                <td className="py-2 text-right">
                  <span className={`rounded-full px-2 py-0.5 text-xs font-medium capitalize ${STATUS_STYLE[c.status]}`}>{c.status}</span>
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </section>
    </AppShell>
  );
}
