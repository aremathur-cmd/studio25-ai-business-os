"use client";

import { useActionState, useState } from "react";
import { shareAssetAction, type ShareState } from "@/lib/crm/actions";
import { SubmitButton } from "@/components/forms/ActionForm";

type Asset = { id: string; title: string; kind: string };

/**
 * Staff pick an approved asset; the server checks it is still valid and that the person may be contacted,
 * records it on the timeline and returns the message. The staff member sends it from their own WhatsApp.
 */
export function ShareAsset({ leadId, assets, labels }: { leadId: string; assets: Asset[]; labels: Record<string, string> }) {
  const [state, action] = useActionState<ShareState, FormData>(shareAssetAction, {});
  const [copied, setCopied] = useState(false);
  if (assets.length === 0) return <p className="text-xs text-charcoal/50">No approved assets yet. The owner adds them under Assets & Branch Info.</p>;
  return (
    <div>
      <form action={action} className="space-y-2">
        <input type="hidden" name="leadId" value={leadId} />
        <select name="assetId" required className="field" defaultValue="">
          <option value="" disabled>Choose what to share</option>
          {assets.map((a) => <option key={a.id} value={a.id}>{labels[a.kind] ?? a.kind} · {a.title}</option>)}
        </select>
        <SubmitButton className="btn border border-black/10">Prepare message</SubmitButton>
      </form>
      {state.error && <p role="alert" className="mt-2 text-xs text-rose">{state.error}</p>}
      {state.message && (
        <div className="mt-3 rounded-xl bg-black/[0.03] p-3 text-sm">
          <p className="whitespace-pre-wrap break-words">{state.message}</p>
          <div className="mt-2 flex flex-wrap gap-3 text-xs">
            <a className="underline" target="_blank" rel="noopener noreferrer"
               href={`https://wa.me/91${state.whatsapp}?text=${encodeURIComponent(state.message)}`}>Open in my WhatsApp</a>
            <button type="button" className="underline" onClick={() => { navigator.clipboard?.writeText(state.message ?? ""); setCopied(true); }}>
              {copied ? "Copied" : "Copy"}
            </button>
          </div>
          <p className="mt-2 text-[11px] text-charcoal/50">Recorded on the timeline. Nothing was sent automatically; you send it from your phone.</p>
        </div>
      )}
    </div>
  );
}
