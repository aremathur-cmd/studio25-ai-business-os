import { AppShell } from "@/components/ui/AppShell";
import { ActionForm, SubmitButton } from "@/components/forms/ActionForm";
import { DataTable } from "@/components/inventory/DataTable";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatINR } from "@/lib/format";
import { TokenCreate } from "@/components/crm/TokenCreate";
import type { GoLive } from "@/lib/crm";
import { centralLineAction, commSettingsAction, revokeTokenAction, transferPhoneAction } from "@/lib/crm/actions";

export const dynamic = "force-dynamic";

type S = { live_communications_enabled: boolean; live_outbound_calls_enabled: boolean; live_whatsapp_enabled: boolean;
  live_marketing_campaigns_enabled: boolean; calling_hours_start: string; calling_hours_end: string; max_contact_attempts: number;
  high_value_threshold: number; updated_at: string };

export default async function CommunicationSettings() {
  const ctx = await requireRole("owner", "manager");
  const sb = await createClient();
  const [{ data }, { count: suppressed }] = await Promise.all([
    sb.from("comm_settings").select("*").maybeSingle(),
    sb.from("contact_suppression").select("phone", { count: "exact", head: true }),
  ]);
  const s = (data ?? {}) as S;
  const owner = ctx.role === "owner";
  const [{ data: gl }, { data: profiles }, { data: toks }] = await Promise.all([
    owner ? sb.rpc("go_live_checklist") : Promise.resolve({ data: null }),
    sb.from("branch_profiles").select("branch_id, phone, transfer_phone"),
    owner ? sb.from("agent_tokens").select("id, label, token_hint, active, last_used_at").eq("scope", "automation").order("created_at", { ascending: false })
      : Promise.resolve({ data: [] }),
  ]);
  const golive = gl as GoLive | null;
  const prof = (profiles ?? []) as { branch_id: string; phone: string | null; transfer_phone: string | null }[];
  const tokens = (toks ?? []) as { id: string; label: string; token_hint: string; active: boolean; last_used_at: string | null }[];
  const branches = ctx.branches.filter((b) => !b.name.includes("demo"));
  const switches: [string, string, boolean][] = [
    ["LIVE_COMMUNICATIONS_ENABLED", "Master switch for any real call or message", s.live_communications_enabled],
    ["LIVE_OUTBOUND_CALLS_ENABLED", "MIRA or staff calls placed through Exotel", s.live_outbound_calls_enabled],
    ["LIVE_WHATSAPP_ENABLED", "Messages through the WhatsApp Business API", s.live_whatsapp_enabled],
    ["LIVE_MARKETING_CAMPAIGNS_ENABLED", "Promotional sends and paid campaigns", s.live_marketing_campaigns_enabled],
  ];
  return (
    <AppShell ctx={ctx} title="Communication Settings" subtitle="OS 11 · Sales & Customer Engagement">
      <div className="grid gap-6 lg:grid-cols-2">
        <section className="card p-5">
          <h2 className="mb-1 text-lg font-semibold">Safety switches</h2>
          <p className="mb-3 text-xs text-charcoal/50">Enforced in the database: every outbound action checks them, plus the do-not-contact list, consent and calling hours.</p>
          <DataTable head={["Switch", "", "State"]} left={2}
            rows={switches.map(([k, d, on]) => [<code key="k" className="text-xs">{k}</code>, <span key="d" className="text-xs text-charcoal/60">{d}</span>,
              <span key="s" className={on ? "font-semibold text-rose" : "font-semibold text-emerald"}>{on ? "ON" : "Off (demo)"}</span>])}
            empty="" />
          <p className="mt-3 text-xs text-charcoal/50">These cannot be switched on from the app. Going live is Phase G: one branch, after demo testing, a compliance review (TRAI/DLT, WhatsApp policy, recording consent) and your written approval.</p>
        </section>
        <section className="card p-5">
          <h2 className="mb-3 text-lg font-semibold">Contact rules</h2>
          <ActionForm action={commSettingsAction} className="space-y-2">
            <div className="grid grid-cols-2 gap-2">
              <label className="text-xs text-charcoal/60">Calls allowed from<input name="start" type="time" defaultValue={String(s.calling_hours_start ?? "10:00").slice(0, 5)} disabled={!owner} className="field" /></label>
              <label className="text-xs text-charcoal/60">until<input name="end" type="time" defaultValue={String(s.calling_hours_end ?? "20:00").slice(0, 5)} disabled={!owner} className="field" /></label>
              <label className="text-xs text-charcoal/60">Max contact attempts<input name="maxAttempts" type="number" min={1} max={20} defaultValue={s.max_contact_attempts ?? 6} disabled={!owner} className="field" /></label>
              <label className="text-xs text-charcoal/60">High-value from ₹<input name="highValue" type="number" min={0} step={1000} defaultValue={Number(s.high_value_threshold ?? 15000)} disabled={!owner} className="field" /></label>
            </div>
            {owner && <SubmitButton>Save rules</SubmitButton>}
          </ActionForm>
          <p className="mt-3 text-sm">Numbers on the do-not-contact list: <b>{suppressed ?? 0}</b></p>
          <p className="mt-1 text-xs text-charcoal/50">High-value threshold now {formatINR(s.high_value_threshold)}. Bridal enquiries from ₹8,000 are always high-value.</p>
        </section>
      </div>

      <div className="mt-6 grid gap-6 lg:grid-cols-2">
        {owner && golive && (
          <section className="card p-5">
            <h2 className="mb-1 text-lg font-semibold">Going live: checklist</h2>
            <p className="mb-3 text-xs text-charcoal/50">Everything here must be ticked before the owner&apos;s written approval switches anything on. Guide: docs/phase-g-go-live.md.</p>
            <ul className="space-y-2 text-sm">
              {golive.items.map((i) => (
                <li key={i.key} className="flex items-start gap-2">
                  <span className={`mt-0.5 inline-block w-4 text-center ${i.done ? "text-emerald" : "text-charcoal/30"}`}>{i.done ? "✓" : "○"}</span>
                  <span>{i.label}<span className="block text-xs text-charcoal/50">{i.detail}</span></span>
                </li>
              ))}
            </ul>
            <p className={`mt-3 text-xs font-medium ${golive.ready ? "text-emerald" : "text-[#7a6440]"}`}>
              {golive.ready ? "Ready for the owner's approval." : "Not ready yet."}</p>
          </section>
        )}
        <section className="card p-5">
          <h2 className="mb-1 text-lg font-semibold">One number for every enquiry</h2>
          <p className="mb-3 text-xs text-charcoal/50">Calls and WhatsApp for all branches arrive on one number; MIRA or staff set the branch. Recording this changes nothing until going live.</p>
          <ActionForm action={centralLineAction} className="space-y-2 text-sm">
            <label className="block text-xs text-charcoal/60">Central number
              <input name="number" defaultValue={golive?.central_number ?? ""} disabled={!owner} placeholder="From Exotel, e.g. 0120 456 7890" className="field w-full" /></label>
            <label className="block text-xs text-charcoal/60">How MIRA answers
              <select name="mode" defaultValue={golive?.ai_answer_mode ?? "fallback"} disabled={!owner} className="field w-full">
                <option value="fallback">Staff first; MIRA if nobody answers, or after hours</option>
                <option value="first">MIRA answers every call and transfers when needed</option>
              </select></label>
            <label className="block text-xs text-charcoal/60">Ring staff for (seconds) before MIRA answers
              <input name="ring" type="number" min={10} max={60} defaultValue={golive?.ring_seconds ?? 20} disabled={!owner} className="field w-28" /></label>
            {owner && <SubmitButton>Save</SubmitButton>}
          </ActionForm>
        </section>
        <section className="card p-5">
          <h2 className="mb-1 text-lg font-semibold">Hand-over mobile per branch</h2>
          <p className="mb-3 text-xs text-charcoal/50">MIRA transfers bridal, premium, complaint and &quot;speak to a person&quot; calls here. Use a staff mobile that is answered during opening hours.</p>
          <ul className="space-y-3">
            {branches.map((b) => {
              const p = prof.find((x) => x.branch_id === b.id);
              return (
                <li key={b.id}>
                  <ActionForm action={transferPhoneAction} className="flex flex-wrap items-end gap-2 text-sm">
                    <input type="hidden" name="branch" value={b.id} />
                    <label className="text-xs text-charcoal/60">{b.name}
                      <input name="phone" defaultValue={p?.transfer_phone ?? ""} placeholder="10-digit mobile" inputMode="numeric" className="field w-44" /></label>
                    <SubmitButton className="btn border border-black/10 text-xs">Save</SubmitButton>
                    {!p?.transfer_phone && p?.phone && <span className="text-[11px] text-charcoal/50">Until set: branch number {p.phone}</span>}
                  </ActionForm>
                </li>
              );
            })}
          </ul>
        </section>
        {owner && (
          <section className="card p-5">
            <h2 className="mb-1 text-lg font-semibold">n8n automation tokens</h2>
            <p className="mb-3 text-xs text-charcoal/50">For the hourly booking messages and the daily ad-spend import. Shown once; only a fingerprint is stored.</p>
            <TokenCreate scope="automation" />
            <ul className="divide-y divide-black/5 text-sm">
              {tokens.length === 0 && <li className="py-2 text-xs text-charcoal/50">No tokens yet.</li>}
              {tokens.map((t) => (
                <li key={t.id} className="flex items-start justify-between gap-2 py-2">
                  <span>{t.label} <span className="text-xs text-charcoal/50">…{t.token_hint}</span>
                    <span className="block text-[11px] text-charcoal/50">{t.active ? `Last used ${t.last_used_at ? new Date(t.last_used_at).toLocaleString("en-IN") : "never"}` : "Revoked"}</span></span>
                  {t.active && <ActionForm action={revokeTokenAction}><input type="hidden" name="id" value={t.id} /><SubmitButton className="text-xs text-rose underline">Revoke</SubmitButton></ActionForm>}
                </li>
              ))}
            </ul>
          </section>
        )}
      </div>
    </AppShell>
  );
}
