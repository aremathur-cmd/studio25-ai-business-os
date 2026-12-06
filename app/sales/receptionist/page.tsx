import { headers } from "next/headers";
import { AppShell } from "@/components/ui/AppShell";
import { StatCard } from "@/components/ui/StatCard";
import { ActionForm, SubmitButton } from "@/components/forms/ActionForm";
import { MiraTest } from "@/components/crm/MiraTest";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatDate, formatTime } from "@/lib/format";
import { MIRA_TOOLS } from "@/lib/crm";
import { createTokenAction, revokeTokenAction, setMiraAction } from "@/lib/crm/actions";

export const dynamic = "force-dynamic";

type Token = { id: string; label: string; token_hint: string; active: boolean; created_at: string; last_used_at: string | null };
type ToolCall = { id: number; tool: string; test: boolean; ok: boolean; error: string | null; at: string };

const TOOL_HELP: Record<string, string> = {
  branches: "Addresses, landmarks, hours, phone and map link of each branch.",
  services: "Services with duration; starting prices only if you allow it. Flags bridal/premium.",
  offers: "Only approved offers and price lists that are currently valid.",
  treatment_info: "Approved treatment-guide answers: what a treatment is, who it suits, cautions, aftercare, comparisons.",
  availability: "Free times for a service at a branch on a date (needs branch, service, date).",
  book: "Books a slot for the caller. Bridal and premium are handed to staff instead.",
  callback: "Creates a lead and a callback task for the branch team.",
  escalate: "Hands over complaints, bridal, premium or 'speak to a person'. Returns the branch number to transfer to.",
  end_call: "Logs the call with a summary on the call log and the lead's timeline.",
};

export default async function ReceptionistPage() {
  const ctx = await requireRole("owner", "manager");
  const isOwner = ctx.role === "owner";
  const sb = await createClient();
  const [{ data: s }, { data: toks }, { data: calls }, { data: svc }] = await Promise.all([
    sb.from("comm_settings").select("live_communications_enabled, ai_receptionist_enabled, ai_quote_prices").maybeSingle(),
    sb.from("agent_tokens").select("id, label, token_hint, active, created_at, last_used_at").order("created_at", { ascending: false }),
    sb.from("mira_tool_calls").select("id, tool, test, ok, error, at").order("at", { ascending: false }).limit(15),
    sb.from("services").select("id, name").eq("active", true).ilike("name", "%cut%").order("base_price").limit(1),
  ]);
  const settings = (s ?? { live_communications_enabled: false, ai_receptionist_enabled: false, ai_quote_prices: false }) as
    { live_communications_enabled: boolean; ai_receptionist_enabled: boolean; ai_quote_prices: boolean };
  const tokens = (toks ?? []) as Token[];
  const recent = (calls ?? []) as ToolCall[];
  const svcId = (svc as { id: string }[] | null)?.[0]?.id ?? "SERVICE_ID";
  const branch = ctx.branches[0]?.code ?? "S25-001";
  const tomorrow = new Intl.DateTimeFormat("en-CA", { timeZone: "Asia/Kolkata" }).format(new Date(Date.now() + 86400000));
  const examples: Record<string, string> = {
    branches: "{}",
    services: JSON.stringify({ query: "smoothing" }, null, 1),
    offers: JSON.stringify({ branch_code: branch }, null, 1),
    treatment_info: JSON.stringify({ query: "protein treatment" }, null, 1),
    availability: JSON.stringify({ branch_code: branch, service_id: svcId, date: tomorrow }, null, 1),
    book: JSON.stringify({ branch_code: branch, service_id: svcId, starts_at: `${tomorrow}T11:00:00+05:30`, phone: "9999000111", name: "Test Caller" }, null, 1),
    callback: JSON.stringify({ branch_code: branch, phone: "9999000111", name: "Test Caller", reason: "Wants bridal package details" }, null, 1),
    escalate: JSON.stringify({ branch_code: branch, phone: "9999000111", reason: "complaint", details: "Unhappy with colour" }, null, 1),
    end_call: JSON.stringify({ call_id: "test-1", branch_code: branch, phone: "9999000111", outcome: "info_given", language: "hinglish", summary: "Asked opening hours" }, null, 1),
  };
  const h = await headers();
  const base = `${h.get("x-forwarded-proto") ?? "https"}://${h.get("host") ?? "studio25-ai-business-os.vercel.app"}`;
  const live = settings.live_communications_enabled && settings.ai_receptionist_enabled;

  return (
    <AppShell ctx={ctx} title="AI Receptionist" subtitle="OS 11 · Sales & Customer Engagement · Phase D · MIRA">
      <section className="mb-5 grid grid-cols-2 gap-3 lg:grid-cols-4">
        <StatCard label="MIRA" value={live ? "On" : "Off"} tone={live ? "emerald" : "default"} hint={live ? "Answering real calls" : "Test calls only"} />
        <StatCard label="Prices on calls" value={settings.ai_quote_prices ? "Quoted" : "Not quoted"} hint="Owner decides" />
        <StatCard label="Connections" value={String(tokens.filter((t) => t.active).length)} hint="Active tokens" />
        <StatCard label="Tool calls (latest)" value={String(recent.length)} hint={`${recent.filter((r) => !r.ok).length} failed`} />
      </section>

      <div className="grid gap-6 xl:grid-cols-3">
        <section className="space-y-6 xl:col-span-2">
          <div className="card p-5">
            <h2 className="mb-1 font-semibold">Try MIRA&apos;s tools</h2>
            <p className="mb-3 text-xs text-charcoal/50">Runs exactly what the voice agent would, as a test. Bookings, leads and tasks are rolled back: nothing is saved.</p>
            <MiraTest tools={MIRA_TOOLS} examples={examples} />
          </div>
          <div className="card p-5">
            <h2 className="mb-2 font-semibold">Tools for the voice agent</h2>
            <p className="mb-3 text-xs text-charcoal/50">In ElevenLabs, add each as a server (webhook) tool: method POST, URL below, header <code>x-mira-token</code> with your token, JSON body as listed in the setup guide (docs/mira-receptionist.md).</p>
            <ul className="space-y-2 text-sm">
              {MIRA_TOOLS.map((t) => (
                <li key={t}><code className="break-all text-xs">{base}/api/webhooks/mira/{t}</code><span className="block text-xs text-charcoal/60">{TOOL_HELP[t]}</span></li>
              ))}
            </ul>
          </div>
          <div className="card p-5">
            <h2 className="mb-2 font-semibold">Recent tool calls</h2>
            <ul className="divide-y divide-black/5 text-xs">
              {recent.length === 0 && <li className="py-2 text-charcoal/50">None yet.</li>}
              {recent.map((r) => (
                <li key={r.id} className="flex flex-wrap justify-between gap-2 py-2">
                  <span><span className="font-medium">{r.tool}</span> {r.test && <span className="text-charcoal/50">test</span>}</span>
                  <span className={r.ok ? "text-emerald" : "text-rose"}>{r.ok ? "ok" : r.error}</span>
                  <span className="text-charcoal/50">{formatDate(r.at)} {formatTime(r.at)}</span>
                </li>
              ))}
            </ul>
          </div>
        </section>

        <section className="space-y-6">
          <div className="card p-5">
            <h2 className="mb-1 font-semibold">Switches</h2>
            <p className="mb-3 text-xs text-charcoal/50">MIRA answers real calls only when live communications and this switch are both on, and a connection token exists. Turn on prices only after checking the service price list.</p>
            {isOwner ? (
              <ActionForm action={setMiraAction} className="space-y-2 text-sm">
                <label className="flex items-center gap-2"><input type="checkbox" name="enabled" defaultChecked={settings.ai_receptionist_enabled} /> MIRA answers real calls</label>
                <label className="flex items-center gap-2"><input type="checkbox" name="quotePrices" defaultChecked={settings.ai_quote_prices} /> MIRA may quote starting prices</label>
                {!settings.live_communications_enabled && <p className="text-xs text-[#7a6440]">Live communications are off (Communication Settings).</p>}
                <SubmitButton>Save</SubmitButton>
              </ActionForm>
            ) : <p className="text-sm">{live ? "On" : "Off"} · prices {settings.ai_quote_prices ? "quoted" : "not quoted"} (owner changes this)</p>}
          </div>
          {isOwner && (
            <div className="card p-5">
              <h2 className="mb-1 font-semibold">Connection tokens</h2>
              <p className="mb-3 text-xs text-charcoal/50">The voice platform sends this secret with every tool call. It is shown once; only a fingerprint is stored. Revoke it if it leaks.</p>
              <ActionForm action={createTokenAction} className="mb-3 flex gap-2">
                <input name="label" required placeholder="e.g. ElevenLabs" className="field" />
                <SubmitButton className="btn border border-black/10">Create</SubmitButton>
              </ActionForm>
              <ul className="divide-y divide-black/5 text-sm">
                {tokens.length === 0 && <li className="py-2 text-xs text-charcoal/50">No tokens yet.</li>}
                {tokens.map((t) => (
                  <li key={t.id} className="flex items-start justify-between gap-2 py-2">
                    <span>{t.label} <span className="text-xs text-charcoal/50">…{t.token_hint}</span>
                      <span className="block text-[11px] text-charcoal/50">{t.active ? `Last used ${t.last_used_at ? `${formatDate(t.last_used_at)} ${formatTime(t.last_used_at)}` : "never"}` : "Revoked"}</span></span>
                    {t.active && (
                      <ActionForm action={revokeTokenAction}><input type="hidden" name="id" value={t.id} />
                        <SubmitButton className="text-xs text-rose underline">Revoke</SubmitButton></ActionForm>
                    )}
                  </li>
                ))}
              </ul>
            </div>
          )}
          <div className="card p-5 text-xs text-charcoal/60">
            <h2 className="mb-1 text-sm font-semibold text-charcoal">What MIRA will never do</h2>
            <ul className="list-disc space-y-1 pl-4">
              <li>Invent prices, offers or free times: it only says what these tools return.</li>
              <li>Book bridal or premium services, or handle complaints: it hands over to the branch.</li>
              <li>Talk to numbers blocked as spam.</li>
              <li>Keep a recording link unless the caller agreed to recording.</li>
            </ul>
          </div>
        </section>
      </div>
    </AppShell>
  );
}
