"use client";

import { useActionState, useEffect, useRef, useState } from "react";
import { logService, type LogServiceState } from "@/app/employee/service-entry/actions";

export type ServiceOption = { id: string; name: string; base_price: number; category: string };
export type VisitOption = { id: string; label: string };

export function LogServiceForm({ services, visits }: { services: ServiceOption[]; visits: VisitOption[] }) {
  const [state, action, pending] = useActionState<LogServiceState, FormData>(logService, {});
  const [amount, setAmount] = useState("");
  const [visitId, setVisitId] = useState(visits[0]?.id ?? "");
  const formRef = useRef<HTMLFormElement>(null);

  useEffect(() => {
    if (state.success) {
      formRef.current?.reset();
      setAmount("");
    }
  }, [state]);

  const grouped = services.reduce<Record<string, ServiceOption[]>>((acc, s) => {
    (acc[s.category] ||= []).push(s);
    return acc;
  }, {});

  return (
    <form ref={formRef} action={action} className="space-y-3">
      <div>
        <label htmlFor="visitId" className="mb-1 block text-sm font-medium">Customer visit</label>
        <select id="visitId" name="visitId" className="field" value={visitId} onChange={(e) => setVisitId(e.target.value)}>
          {visits.map((v) => <option key={v.id} value={v.id}>{v.label}</option>)}
          <option value="">Not checked in: use mobile number</option>
        </select>
      </div>
      {visitId === "" && (
        <div>
          <label htmlFor="customerPhone" className="mb-1 block text-sm font-medium">Customer mobile</label>
          <input id="customerPhone" name="customerPhone" inputMode="numeric" pattern="\d{10}" maxLength={10}
            placeholder="10-digit number" required className="field" />
        </div>
      )}
      <div>
        <label htmlFor="serviceId" className="mb-1 block text-sm font-medium">Service performed</label>
        <select id="serviceId" name="serviceId" required className="field" defaultValue=""
          onChange={(e) => {
            const s = services.find((x) => x.id === e.target.value);
            if (s) setAmount(String(s.base_price));
          }}>
          <option value="" disabled>Choose a service</option>
          {Object.entries(grouped).map(([cat, list]) => (
            <optgroup key={cat} label={cat}>
              {list.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}
            </optgroup>
          ))}
        </select>
      </div>
      <div>
        <label htmlFor="amount" className="mb-1 block text-sm font-medium">Proposed charge (₹)</label>
        <input id="amount" name="amount" type="number" min={0} step="1" required className="field"
          value={amount} onChange={(e) => setAmount(e.target.value)} />
      </div>
      {state.error && <p role="alert" className="rounded-lg bg-rose-soft px-3 py-2 text-sm text-rose">{state.error}</p>}
      {state.success && <p role="status" className="rounded-lg bg-emerald-soft px-3 py-2 text-sm text-emerald">{state.success}</p>}
      <button type="submit" disabled={pending} className="btn-primary w-full">
        {pending ? "Submitting…" : "Submit for approval"}
      </button>
    </form>
  );
}
