"use client";

import Link from "next/link";
import { useState, useTransition } from "react";
import { BOARD, DROP_STAGE, STAGE_LABEL } from "@/lib/crm/rules";
import { dropLead } from "@/lib/crm/actions";

export type Card = { id: string; full_name: string; stage: string; temperature: string; high_value: boolean; spam_flags?: string[]; est_value: number;
  interest: string; next: string | null; overdue: boolean };

const TEMP: Record<string, string> = { hot: "border-l-rose", warm: "border-l-gold", cold: "border-l-charcoal/20" };
const inr = new Intl.NumberFormat("en-IN", { style: "currency", currency: "INR", maximumFractionDigits: 0 });

/**
 * Drag a card to another column to move the lead. Dropping sets the column's first stage; the database
 * refuses anything that breaks a rule (closing needs a reason, paid business only through a paid invoice),
 * so Lost and Paid business are not drop targets — use the lead page for those.
 */
export function PipelineBoard({ cards: initial }: { cards: Card[] }) {
  const [cards, setCards] = useState(initial);
  const [error, setError] = useState<string | null>(null);
  const [pending, start] = useTransition();
  const [over, setOver] = useState<string | null>(null);

  function onDrop(col: string, id: string) {
    setOver(null);
    const stage = DROP_STAGE[col];
    const card = cards.find((c) => c.id === id);
    if (!stage || !card || BOARD.find((b) => b.key === col)?.stages.includes(card.stage)) return;
    const before = cards;
    setCards(cards.map((c) => (c.id === id ? { ...c, stage } : c)));
    start(async () => {
      const r = await dropLead(id, stage);
      if (r.error) { setCards(before); setError(`${card.full_name}: ${r.error}`); } else setError(null);
    });
  }

  return (
    <div>
      {error && <p role="alert" className="mb-3 rounded-lg bg-rose-soft px-3 py-2 text-sm text-rose">{error}</p>}
      {pending && <p className="mb-2 text-xs text-charcoal/50">Saving…</p>}
      <div className="flex gap-3 overflow-x-auto pb-4">
        {BOARD.map((col) => {
          const list = cards.filter((c) => col.stages.includes(c.stage));
          const droppable = Boolean(DROP_STAGE[col.key]);
          return (
            <section key={col.key}
              onDragOver={(e) => { if (droppable) { e.preventDefault(); setOver(col.key); } }}
              onDragLeave={() => setOver(null)}
              onDrop={(e) => { e.preventDefault(); onDrop(col.key, e.dataTransfer.getData("text/plain")); }}
              className={`flex w-64 shrink-0 flex-col rounded-2xl p-2 ${over === col.key ? "bg-gold-soft" : "bg-black/[0.03]"}`}>
              <h3 className="mb-2 flex items-baseline justify-between px-1 text-sm font-semibold">
                {col.label}
                <span className="text-xs font-normal text-charcoal/50">{list.length} · {inr.format(list.reduce((s, c) => s + c.est_value, 0))}</span>
              </h3>
              <ul className="space-y-2">
                {list.map((c) => (
                  <li key={c.id} draggable={col.key !== "won" && col.key !== "closed"}
                    onDragStart={(e) => e.dataTransfer.setData("text/plain", c.id)}
                    className={`cursor-grab rounded-xl border-l-4 bg-white p-2.5 text-sm shadow-sm ${TEMP[c.temperature] ?? ""}`}>
                    <Link href={`/sales/leads/${c.id}`} className="font-medium hover:underline">{c.full_name}</Link>
                    {c.high_value && <span className="ml-1 rounded-full bg-emerald-soft px-1.5 text-[10px] text-emerald">High value</span>}
                    {(c.spam_flags?.length ?? 0) > 0 && <span className="ml-1 rounded-full bg-rose-soft px-1.5 text-[10px] text-rose" title={c.spam_flags?.join("; ")}>Possible spam</span>}
                    <p className="text-xs text-charcoal/60">{c.interest} · {inr.format(c.est_value)}</p>
                    <p className="text-[11px] text-charcoal/50">{STAGE_LABEL[c.stage]}</p>
                    {c.next && <p className={`text-[11px] ${c.overdue ? "text-rose" : "text-charcoal/50"}`}>{c.next}</p>}
                  </li>
                ))}
              </ul>
            </section>
          );
        })}
      </div>
    </div>
  );
}
