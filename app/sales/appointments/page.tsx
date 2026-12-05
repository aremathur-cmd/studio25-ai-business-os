import Link from "next/link";
import { randomUUID } from "node:crypto";
import { AppShell } from "@/components/ui/AppShell";
import { StatCard } from "@/components/ui/StatCard";
import { ActionForm, SubmitButton } from "@/components/forms/ActionForm";
import { requireRole } from "@/lib/auth/context";
import { pickBranch } from "@/lib/branch";
import { createClient } from "@/lib/supabase/server";
import { formatBusinessDate, formatINR, formatTime, istDate } from "@/lib/format";
import { appointmentStepAction, bookAppointmentAction, rescheduleAction } from "@/lib/crm/actions";

export const dynamic = "force-dynamic";

type Apt = { id: string; ref: string; customer_name: string; phone: string; starts_at: string; ends_at: string; status: string; est_value: number;
  notes: string | null; lead_id: string | null; employee_id: string; cancel_reason: string | null;
  services: { name: string } | null; employees: { first_name: string; last_name: string } | null; booking_resources: { name: string } | null };
type Slot = { starts_at: string; ends_at: string; employee_id: string; employee_name: string; resource_id: string; resource_name: string };

const DATE = /^\d{4}-\d{2}-\d{2}$/;
const STATUS: Record<string, string> = {
  booked: "bg-gold-soft text-[#7a6440]", confirmed: "bg-emerald-soft text-emerald", checked_in: "bg-charcoal text-ivory",
  completed: "bg-black/5 text-charcoal/60", cancelled: "bg-black/5 text-charcoal/40 line-through", no_show: "bg-rose-soft text-rose",
};

export default async function AppointmentsPage({ searchParams }: {
  searchParams: Promise<{ branch?: string; date?: string; service?: string; slotDate?: string; lead?: string; move?: string }>;
}) {
  const ctx = await requireRole("owner", "manager", "receptionist");
  const q = await searchParams;
  const sb = await createClient();
  const branch = pickBranch(ctx, q.branch);
  if (!branch) return <AppShell ctx={ctx} title="Appointments"><div className="card p-6 text-sm">No branch is assigned to your login.</div></AppShell>;
  const date = DATE.test(q.date ?? "") ? q.date! : istDate();
  const slotDate = DATE.test(q.slotDate ?? "") ? q.slotDate! : date < istDate() ? istDate() : date;

  const dayStart = `${date}T00:00:00+05:30`;
  const next = new Date(`${date}T00:00:00Z`); next.setUTCDate(next.getUTCDate() + 1);
  const dayEnd = `${next.toISOString().slice(0, 10)}T00:00:00+05:30`;
  const [{ data: apts }, { data: services }, { data: summary }, lead, moving] = await Promise.all([
    sb.from("appointments").select("id, ref, customer_name, phone, starts_at, ends_at, status, est_value, notes, lead_id, employee_id, cancel_reason, services(name), employees(first_name, last_name), booking_resources(name)")
      .eq("branch_id", branch.id).gte("starts_at", dayStart).lt("starts_at", dayEnd).order("starts_at"),
    sb.from("services").select("id, name, duration_min, base_price, service_categories(name)").eq("active", true).order("name"),
    sb.rpc("appointment_summary", { p_from: date, p_to: date, p_branch: branch.id }),
    q.lead ? sb.from("leads").select("id, full_name, phone, service_category").eq("id", q.lead).maybeSingle() : Promise.resolve({ data: null }),
    q.move ? sb.from("appointments").select("id, ref, customer_name, service_id, lead_id").eq("id", q.move).maybeSingle() : Promise.resolve({ data: null }),
  ]);
  const list = (apts ?? []) as unknown as Apt[];
  const svc = (services ?? []) as unknown as { id: string; name: string; duration_min: number; base_price: number; service_categories: { name: string } | null }[];
  const s = (summary ?? {}) as Record<string, number>;
  const mv = moving.data as { id: string; ref: string; customer_name: string; service_id: string; lead_id: string | null } | null;
  const serviceId = mv?.service_id ?? (svc.find((x) => x.id === q.service)?.id);
  const { data: slotData } = serviceId
    ? await sb.rpc("appointment_availability", { p_branch: branch.id, p_service: serviceId, p_date: slotDate, p_employee: null })
    : { data: null };
  const slots = (slotData ?? []) as Slot[];
  const byTime = new Map<string, Slot[]>();
  for (const x of slots) byTime.set(x.starts_at, [...(byTime.get(x.starts_at) ?? []), x]);
  const ld = lead.data as { id: string; full_name: string; phone: string } | null;
  const base = `/sales/appointments?branch=${branch.code}`;
  const shift = (d: string, n: number) => { const x = new Date(`${d}T00:00:00Z`); x.setUTCDate(x.getUTCDate() + n); return x.toISOString().slice(0, 10); };
  const today = date === istDate();

  return (
    <AppShell ctx={ctx} title="Appointments" subtitle={`OS 11 · Sales & Customer Engagement · ${branch.name}`}>
      {ctx.branches.length > 1 && (
        <nav className="mb-4 flex flex-wrap gap-2">
          {ctx.branches.map((b) => (
            <Link key={b.id} href={`/sales/appointments?branch=${b.code}&date=${date}`} className={`rounded-full px-3 py-1 text-xs ${b.id === branch.id ? "bg-charcoal text-ivory" : "border border-black/10 bg-white"}`}>{b.name}</Link>
          ))}
        </nav>
      )}
      <section className="mb-5 grid grid-cols-2 gap-3 lg:grid-cols-5">
        <StatCard label={today ? "Today" : formatBusinessDate(date)} value={String((s.booked ?? 0) - (s.cancelled ?? 0))} hint="Appointments" />
        <StatCard label="Confirmed" value={String(s.confirmed ?? 0)} tone="emerald" />
        <StatCard label="In salon · done" value={`${s.checked_in ?? 0} · ${s.completed ?? 0}`} />
        <StatCard label="No-shows" value={String(s.no_show ?? 0)} tone={s.no_show ? "gold" : "default"} />
        <StatCard label="Booked value" value={formatINR(s.value)} hint="Estimate; revenue counts at payment" />
      </section>

      <div className="grid gap-6 xl:grid-cols-3">
        <section className="card p-5 xl:col-span-2">
          <div className="mb-3 flex flex-wrap items-center gap-3 text-sm">
            <Link href={`${base}&date=${shift(date, -1)}`} className="underline">←</Link>
            <span className="font-semibold">{formatBusinessDate(date)}</span>
            <Link href={`${base}&date=${shift(date, 1)}`} className="underline">→</Link>
            {!today && <Link href={base} className="underline">Today</Link>}
          </div>
          {list.length === 0 ? <p className="text-sm text-charcoal/60">No appointments.</p> : (
            <ul className="divide-y divide-black/5">
              {list.map((a) => (
                <li key={a.id} className="py-3">
                  <div className="flex flex-wrap items-baseline gap-2 text-sm">
                    <span className="w-28 font-medium tabular-nums">{formatTime(a.starts_at)}–{formatTime(a.ends_at)}</span>
                    {a.lead_id ? <Link href={`/sales/leads/${a.lead_id}`} className="font-medium hover:underline">{a.customer_name}</Link> : <span className="font-medium">{a.customer_name}</span>}
                    <span className="text-charcoal/60">{a.services?.name} · {a.employees?.first_name} · {a.booking_resources?.name}</span>
                    <span className={`rounded-full px-2 py-0.5 text-[11px] capitalize ${STATUS[a.status] ?? ""}`}>{a.status.replace("_", " ")}</span>
                    <span className="ml-auto text-xs text-charcoal/50">{a.ref}</span>
                  </div>
                  {a.cancel_reason && <p className="ml-28 text-xs text-charcoal/50">{a.cancel_reason}</p>}
                  {["booked", "confirmed", "checked_in"].includes(a.status) && (
                    <div className="ml-28 mt-1 flex flex-wrap items-center gap-2">
                      {a.status === "booked" && <Step id={a.id} lead={a.lead_id} action="confirm" label="Confirm" />}
                      {a.status !== "checked_in" && today && <Step id={a.id} lead={a.lead_id} action="check_in" label="Check in" />}
                      {a.status === "checked_in" && <Step id={a.id} lead={a.lead_id} action="complete" label="Done" />}
                      {a.status !== "checked_in" && new Date(a.starts_at).getTime() < Date.now() && <Step id={a.id} lead={a.lead_id} action="no_show" label="No-show" />}
                      {a.status !== "checked_in" && <Link href={`${base}&date=${date}&move=${a.id}`} className="text-xs underline">Move</Link>}
                      {a.status !== "checked_in" && (
                        <ActionForm action={appointmentStepAction} className="flex gap-1">
                          <input type="hidden" name="id" value={a.id} /><input type="hidden" name="action" value="cancel" />
                          {a.lead_id && <input type="hidden" name="leadId" value={a.lead_id} />}
                          <input name="reason" required maxLength={200} placeholder="Cancel reason" className="field w-32 py-1 text-xs" />
                          <SubmitButton className="text-xs text-rose underline">Cancel</SubmitButton>
                        </ActionForm>
                      )}
                    </div>
                  )}
                </li>
              ))}
            </ul>
          )}
          <p className="mt-3 text-xs text-charcoal/50">Check-in opens the customer&apos;s salon visit, so stylists can log services against it. Confirmations and reminders are tasks for staff; nothing is sent in demo mode.</p>
        </section>

        <section className="card p-5">
          <h2 className="mb-1 text-lg font-semibold">{mv ? `Move ${mv.ref}` : "Book an appointment"}</h2>
          {mv && <p className="mb-2 text-sm">{mv.customer_name} · <Link href={`${base}&date=${date}`} className="underline">cancel move</Link></p>}
          {ld && !mv && <p className="mb-2 rounded-lg bg-gold-soft p-2 text-xs">For lead {ld.full_name} ({ld.phone})</p>}
          <form action="/sales/appointments" className="mb-3 space-y-2">
            <input type="hidden" name="branch" value={branch.code} />
            <input type="hidden" name="date" value={date} />
            {q.lead && <input type="hidden" name="lead" value={q.lead} />}
            {q.move && <input type="hidden" name="move" value={q.move} />}
            {!mv && (
              <select name="service" defaultValue={serviceId ?? ""} required className="field">
                <option value="" disabled>Choose a service</option>
                {svc.map((x) => <option key={x.id} value={x.id}>{x.name} · {x.duration_min} min · {formatINR(x.base_price)}</option>)}
              </select>
            )}
            <div className="flex gap-2">
              <input type="date" name="slotDate" min={istDate()} defaultValue={slotDate} className="field" />
              <button className="btn border border-black/10">Find slots</button>
            </div>
          </form>
          {serviceId && (
            byTime.size === 0 ? <p className="text-sm text-charcoal/60">No free slots that day. Try another date.</p> : (
              <ActionForm action={mv ? rescheduleAction : bookAppointmentAction} className="space-y-3">
                <input type="hidden" name="branchId" value={branch.id} />
                <input type="hidden" name="serviceId" value={serviceId} />
                <input type="hidden" name="clientKey" value={randomUUID()} />
                {mv && <input type="hidden" name="id" value={mv.id} />}
                {(mv?.lead_id ?? ld?.id) && <input type="hidden" name="leadId" value={mv?.lead_id ?? ld?.id} />}
                <div className="max-h-64 space-y-1 overflow-y-auto rounded-xl border border-black/5 p-2">
                  {[...byTime.entries()].map(([t, opts]) => (
                    <div key={t} className="flex flex-wrap items-center gap-2 text-sm">
                      <span className="w-16 tabular-nums text-charcoal/60">{formatTime(t)}</span>
                      {opts.slice(0, 4).map((o) => (
                        <label key={o.employee_id} className="flex items-center gap-1 rounded-full border border-black/10 px-2 py-0.5 text-xs">
                          <input type="radio" name="slot" value={`${o.starts_at}|${o.employee_id}`} required /> {o.employee_name.split(" ")[0]}
                        </label>
                      ))}
                    </div>
                  ))}
                </div>
                {!mv && (
                  <>
                    <input name="name" required maxLength={120} defaultValue={ld?.full_name ?? ""} placeholder="Customer name" className="field" />
                    <input name="phone" required inputMode="tel" defaultValue={ld?.phone ?? ""} placeholder="Mobile number" className="field" />
                    <input name="notes" maxLength={300} placeholder="Notes (hair length, preferences)" className="field" />
                  </>
                )}
                <SubmitButton>{mv ? "Move appointment" : "Book"}</SubmitButton>
              </ActionForm>
            )
          )}
          <p className="mt-3 text-xs text-charcoal/50">Slots respect opening hours, holidays, each person&apos;s skills, weekly off, leave and attendance, and chair or room availability. The database refuses double bookings.</p>
        </section>
      </div>
    </AppShell>
  );
}

function Step({ id, lead, action, label }: { id: string; lead: string | null; action: string; label: string }) {
  return (
    <ActionForm action={appointmentStepAction}>
      <input type="hidden" name="id" value={id} /><input type="hidden" name="action" value={action} />
      {lead && <input type="hidden" name="leadId" value={lead} />}
      <SubmitButton className="text-xs underline">{label}</SubmitButton>
    </ActionForm>
  );
}
