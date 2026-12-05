import { AppShell } from "@/components/ui/AppShell";
import { ActionForm, SubmitButton } from "@/components/forms/ActionForm";
import { DataTable } from "@/components/inventory/DataTable";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatINR } from "@/lib/format";
import { commSettingsAction } from "@/lib/crm/actions";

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
    </AppShell>
  );
}
