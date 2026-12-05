import Link from "next/link";
import { ActionForm, SubmitButton } from "@/components/forms/ActionForm";
import { requestTransferAction, requisitionAction } from "@/lib/inventory/actions";
import { formatINR, istDate } from "@/lib/format";

export type Recommendation = {
  kind: "transfer" | "reorder" | "expiry" | "excess" | "consumption" | "contribution";
  priority: number; branch_id: string | null; branch_code: string | null; product_id: string | null; sku: string | null;
  product: string | null; unit: string | null; quantity: number | null; packs: number | null; from_branch: string | null;
  from_code: string | null; supplier_id: string | null; supplier: string | null; est_value: number | null;
  title: string; detail: string; action: "transfer" | "requisition" | "review";
};

const KIND: Record<Recommendation["kind"], { label: string; tone: string }> = {
  transfer: { label: "Transfer first", tone: "bg-emerald-soft text-emerald" },
  reorder: { label: "Reorder", tone: "bg-gold-soft text-[#7a6440]" },
  expiry: { label: "Expiry risk", tone: "bg-rose-soft text-rose" },
  excess: { label: "Excess stock", tone: "bg-black/5 text-charcoal/70" },
  consumption: { label: "Unusual use", tone: "bg-rose-soft text-rose" },
  contribution: { label: "Contribution", tone: "bg-black/5 text-charcoal/70" },
};

/**
 * Deterministic recommendations. Accepting one only raises a request
 * (transfer request or purchase requisition); the owner still approves it
 * before any stock moves or any order is placed.
 */
export function Recommendations({ items, limit = 12, canAct }: { items: Recommendation[]; limit?: number; canAct: boolean }) {
  if (items.length === 0) return <p className="text-sm text-charcoal/60">No recommendations right now.</p>;
  const day = istDate();
  return (
    <ul className="divide-y divide-black/5">
      {items.slice(0, limit).map((r, i) => (
        <li key={`${r.kind}-${r.branch_code}-${r.sku}-${i}`} className="py-3">
          <div className="flex flex-wrap items-start justify-between gap-2">
            <div className="min-w-0 flex-1">
              <p className="text-sm font-medium">
                <span className={`mr-2 rounded-full px-2 py-0.5 text-[11px] font-medium ${KIND[r.kind].tone}`}>{KIND[r.kind].label}</span>
                {r.title}
              </p>
              <p className="mt-1 text-xs text-charcoal/60">{r.detail}</p>
            </div>
            {r.est_value !== null && <span className="text-sm tabular-nums text-charcoal/70">{formatINR(r.est_value)}</span>}
          </div>
          {canAct && r.action === "transfer" && r.from_branch && r.branch_id && r.product_id && (
            <ActionForm action={requestTransferAction} className="mt-2 flex flex-wrap items-center gap-2">
              <input type="hidden" name="fromBranch" value={r.from_branch} />
              <input type="hidden" name="toBranch" value={r.branch_id} />
              <input type="hidden" name="productId" value={r.product_id} />
              <input type="hidden" name="quantity" value={String(r.quantity)} />
              <input type="hidden" name="source" value="recommendation" />
              <input type="hidden" name="note" value={r.title} />
              <input type="hidden" name="clientKey" value={`rec-trf-${r.from_branch}-${r.branch_id}-${r.product_id}-${day}`} />
              <SubmitButton className="btn-approve py-1 text-xs">Request transfer of {Number(r.quantity).toLocaleString("en-IN")} {r.unit}</SubmitButton>
              <span className="text-[11px] text-charcoal/45">Needs owner approval before stock moves</span>
            </ActionForm>
          )}
          {canAct && r.action === "requisition" && r.branch_id && r.product_id && (
            <ActionForm action={requisitionAction} className="mt-2 flex flex-wrap items-center gap-2">
              <input type="hidden" name="branchId" value={r.branch_id} />
              <input type="hidden" name="productId" value={r.product_id} />
              <input type="hidden" name="packs" value={String(r.packs)} />
              <input type="hidden" name="source" value="recommendation" />
              <input type="hidden" name="reason" value={r.title} />
              <input type="hidden" name="clientKey" value={`rec-pr-${r.branch_id}-${r.product_id}-${day}`} />
              <SubmitButton className="btn-primary py-1 text-xs">Raise requisition for {r.packs} pack{Number(r.packs) === 1 ? "" : "s"}</SubmitButton>
              <span className="text-[11px] text-charcoal/45">Needs owner approval before ordering</span>
            </ActionForm>
          )}
          {r.action === "review" && r.kind === "consumption" && (
            <Link href={`/manager/inventory?tab=variance${r.branch_code ? `&branch=${r.branch_code}` : ""}`} className="mt-2 inline-block text-xs underline">Review variances</Link>
          )}
          {r.action === "review" && r.kind === "contribution" && (
            <Link href="/owner/profitability" className="mt-2 inline-block text-xs underline">Open profitability</Link>
          )}
        </li>
      ))}
    </ul>
  );
}
