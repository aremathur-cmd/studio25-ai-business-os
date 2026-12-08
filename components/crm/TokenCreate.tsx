"use client";

import { useActionState, useState } from "react";
import { createTokenAction, type TokenState } from "@/lib/crm/actions";
import { SubmitButton } from "@/components/forms/ActionForm";

/** Creates a connection token and shows it once, on its own, with a Copy button. */
export function TokenCreate({ scope = "mira" }: { scope?: "mira" | "whatsapp" | "automation" }) {
  const [state, action] = useActionState<TokenState, FormData>(createTokenAction, {});
  const [copied, setCopied] = useState(false);
  return (
    <div className="mb-3">
      <form action={action} className="flex gap-2">
        <input type="hidden" name="scope" value={scope} />
        <input name="label" required placeholder={scope === "whatsapp" ? "e.g. n8n WhatsApp" : scope === "automation" ? "e.g. n8n automations" : "e.g. ElevenLabs"} className="field" />
        <SubmitButton className="btn border border-black/10">Create</SubmitButton>
      </form>
      {state.error && <p role="alert" className="mt-2 text-xs text-rose">{state.error}</p>}
      {state.token && (
        <div className="mt-3 rounded-xl border border-gold/40 bg-gold-soft p-3">
          <p className="mb-1 text-xs font-medium text-[#7a6440]">Copy this token now. It will not be shown again.</p>
          <div className="flex items-center gap-2">
            <code className="block flex-1 select-all break-all rounded-lg bg-white px-2 py-1.5 text-[11px]">{state.token}</code>
            <button type="button" className="btn border border-black/10 text-xs"
              onClick={() => { navigator.clipboard?.writeText(state.token ?? ""); setCopied(true); }}>
              {copied ? "Copied" : "Copy"}
            </button>
          </div>
          <p className="mt-2 text-[11px] text-charcoal/60">{scope === "automation"
            ? <>In n8n, save it as a credential (Header Auth, name <b>x-automation-token</b>) used by the hourly messages and daily spend workflows. Then revoke any older automation token below.</>
            : scope === "whatsapp"
            ? <>In n8n, save it as a credential (Header Auth, name <b>x-wa-token</b>) used by the WhatsApp workflow. Then revoke any older WhatsApp token below.</>
            : <>In ElevenLabs → Agents → Secrets, create a new secret with exactly this text, point MIRA&apos;s tools at it, then revoke any older token below.</>}</p>
        </div>
      )}
    </div>
  );
}
