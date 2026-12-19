"use client";

import { useActionState, useState } from "react";
import { reviewEntry, type ReviewState } from "@/app/manager/approvals/actions";

export function ReviewEntryForm({ entryId, proposed, menu = null }: { entryId: string; proposed: number; menu?: number | null }) {
  const [state, action, pending] = useActionState<ReviewState, FormData>(reviewEntry, {});
  const [charge, setCharge] = useState(String(proposed));
  const below = menu != null && charge !== "" && Number(charge) < menu;

  if (state.done) {
    return <p className="text-sm text-charcoal/60">Marked {state.done}.</p>;
  }

  return (
    <form action={action} className="flex flex-wrap items-end gap-2">
      <input type="hidden" name="entryId" value={entryId} />
      <label className="text-xs">
        <span className="mb-1 block text-charcoal/50">Charge ₹</span>
        <input name="amount" type="number" min={0} step="1" value={charge} onChange={(e) => setCharge(e.target.value)}
          className="field w-28 py-1.5 text-sm" />
      </label>
      <label className="min-w-40 flex-1 text-xs">
        <span className={`mb-1 block ${below ? "text-rose" : "text-charcoal/50"}`}>
          {below ? "Reason for charging below the menu price (required)" : "Note (required to reject)"}
        </span>
        <input name="note" maxLength={300} placeholder="e.g. 10% loyalty discount" required={below} className="field py-1.5 text-sm" />
      </label>
      <button name="decision" value="approved" disabled={pending} className="btn-approve py-1.5">Approve</button>
      <button name="decision" value="rejected" disabled={pending} className="btn-reject py-1.5">Reject</button>
      {state.error && <p role="alert" className="w-full text-xs text-rose">{state.error}</p>}
    </form>
  );
}
