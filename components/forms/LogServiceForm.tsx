"use client";

import { useActionState, useEffect, useMemo, useRef, useState } from "react";
import { logService, type LogServiceState } from "@/app/employee/service-entry/actions";

export type ServiceOption = { id: string; name: string; base_price: number; price_type: "fixed" | "from" | "per_unit";
  unit_label: string | null; category: string };
export type VisitOption = { id: string; label: string };
export type BomLine = { service_id: string; variant: string; product_id: string; quantity: number };
export type ProductOption = { id: string; name: string; sku: string; unit: string; category: string };

const VARIANT_LABEL: Record<string, string> = {
  standard: "Standard / medium", short: "Short hair", long: "Long hair", extra_long: "Extra long hair", complex: "Complex / heavy",
};
const ORDER = ["short", "standard", "long", "extra_long", "complex"];

function newKey() {
  return typeof crypto !== "undefined" && "randomUUID" in crypto ? crypto.randomUUID() : `k-${Date.now()}-${Math.random().toString(36).slice(2)}`;
}

/**
 * Log a completed service and confirm the products actually used. The
 * standard bill of materials is pre-filled; the stylist can change the
 * quantity or pick another shade before submitting. A one-time key makes a
 * double click or a retried submission harmless: stock is deducted once.
 */
export function LogServiceForm({ services, visits, bom, products }: {
  services: ServiceOption[]; visits: VisitOption[]; bom: BomLine[]; products: ProductOption[];
}) {
  const [state, action, pending] = useActionState<LogServiceState, FormData>(logService, {});
  const [amount, setAmount] = useState("");
  const [visitId, setVisitId] = useState(visits[0]?.id ?? "");
  const [serviceId, setServiceId] = useState("");
  const [variant, setVariant] = useState("standard");
  const [quantity, setQuantity] = useState("1");
  const [clientKey, setClientKey] = useState("");
  const formRef = useRef<HTMLFormElement>(null);

  useEffect(() => setClientKey(newKey()), []);
  useEffect(() => {
    if (state.success) {
      formRef.current?.reset();
      setAmount("");
      setServiceId("");
      setVariant("standard");
      setQuantity("1");
      setClientKey(newKey());
    }
  }, [state]);

  const chosen = services.find((x) => x.id === serviceId);
  const qty = chosen?.price_type === "per_unit" ? Math.max(1, Math.floor(Number(quantity) || 1)) : 1;
  const menu = chosen ? chosen.base_price * qty : 0;
  const below = chosen && amount !== "" && Number(amount) < menu;

  const byId = useMemo(() => new Map(products.map((p) => [p.id, p])), [products]);
  const variants = useMemo(
    () => [...new Set(bom.filter((b) => b.service_id === serviceId).map((b) => b.variant))].sort((a, b) => ORDER.indexOf(a) - ORDER.indexOf(b)),
    [bom, serviceId],
  );
  const lines = bom.filter((b) => b.service_id === serviceId && b.variant === (variants.includes(variant) ? variant : "standard"));

  const grouped = services.reduce<Record<string, ServiceOption[]>>((acc, s) => {
    (acc[s.category] ||= []).push(s);
    return acc;
  }, {});

  return (
    <form ref={formRef} action={action} className="space-y-3">
      <input type="hidden" name="clientKey" value={clientKey} />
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
        <select id="serviceId" name="serviceId" required className="field" value={serviceId}
          onChange={(e) => {
            setServiceId(e.target.value);
            setVariant("standard");
            setQuantity("1");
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
      {chosen?.price_type === "per_unit" && (
        <div>
          <label htmlFor="quantity" className="mb-1 block text-sm font-medium">Number of {chosen.unit_label}s</label>
          <input id="quantity" name="quantity" type="number" min={1} max={200} step="1" required className="field"
            value={quantity}
            onChange={(e) => {
              setQuantity(e.target.value);
              const n = Math.max(1, Math.floor(Number(e.target.value) || 1));
              setAmount(String(chosen.base_price * n));
            }} />
        </div>
      )}
      {chosen?.price_type !== "per_unit" && <input type="hidden" name="quantity" value="1" />}
      <div>
        <label htmlFor="amount" className="mb-1 block text-sm font-medium">Proposed charge (₹)</label>
        <input id="amount" name="amount" type="number" min={0} step="1" required className="field"
          value={amount} onChange={(e) => setAmount(e.target.value)} aria-describedby="price-hint" />
        {chosen && (
          <p id="price-hint" className={`mt-1 text-xs ${below ? "text-rose" : "text-charcoal/50"}`}>
            {chosen.price_type === "from" && `Base price ₹${chosen.base_price}. Raise it for length, texture or thickness.`}
            {chosen.price_type === "per_unit" && `₹${chosen.base_price} per ${chosen.unit_label} × ${qty} = ₹${menu}.`}
            {chosen.price_type === "fixed" && `Menu price ₹${chosen.base_price}.`}
            {below && " Below the menu price: your manager will need a reason to approve it."}
          </p>
        )}
      </div>

      {serviceId && (variants.length > 0 ? (
        <fieldset className="rounded-xl border border-black/10 p-3">
          <legend className="px-1 text-sm font-medium">Products used</legend>
          {variants.length > 1 && (
            <div className="mb-3">
              <label htmlFor="variant" className="mb-1 block text-xs text-charcoal/60">Hair length / complexity</label>
              <select id="variant" name="variant" className="field py-1.5 text-sm" value={variant} onChange={(e) => setVariant(e.target.value)}>
                {variants.map((v) => <option key={v} value={v}>{VARIANT_LABEL[v] ?? v}</option>)}
              </select>
            </div>
          )}
          {variants.length <= 1 && <input type="hidden" name="variant" value="standard" />}
          <ul className="space-y-2" key={`${serviceId}-${variant}`}>
            {lines.map((l, i) => {
              const p = byId.get(l.product_id);
              const alternatives = products.filter((x) => p && x.category === p.category && x.unit === p.unit);
              return (
                <li key={l.product_id} className="flex items-center gap-2">
                  <select name={`lp.${i}`} defaultValue={l.product_id} className="field min-w-0 flex-1 py-1.5 text-sm"
                    aria-label={`Product ${i + 1}`}>
                    {(alternatives.length ? alternatives : p ? [p] : []).map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}
                  </select>
                  <input name={`lq.${i}`} type="number" min={0} step="any" defaultValue={Number(l.quantity)}
                    aria-label={`Quantity of ${p?.name ?? "product"}`} className="field w-24 py-1.5 text-right text-sm tabular-nums" />
                  <span className="w-8 text-xs text-charcoal/60">{p?.unit}</span>
                </li>
              );
            })}
          </ul>
          <p className="mt-2 text-xs text-charcoal/50">Standard quantities are filled in. Change them if you used more or less; large differences go to your manager.</p>
        </fieldset>
      ) : (
        <p className="text-xs text-charcoal/50">No products are tracked for this service.</p>
      ))}

      {state.error && <p role="alert" className="rounded-lg bg-rose-soft px-3 py-2 text-sm text-rose">{state.error}</p>}
      {state.success && <p role="status" className="rounded-lg bg-emerald-soft px-3 py-2 text-sm text-emerald">{state.success}</p>}
      <button type="submit" disabled={pending || !clientKey} className="btn-primary w-full">
        {pending ? "Submitting…" : "Submit for approval"}
      </button>
    </form>
  );
}
