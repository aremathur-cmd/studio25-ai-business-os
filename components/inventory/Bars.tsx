import Link from "next/link";
import { formatLakh } from "@/lib/format";

export type BarItem = { label: string; value: number; href?: string; hint?: string };

/** Horizontal bars, largest first, for comparing a handful of values (e.g. stock value per branch). */
export function HBars({ items, format = formatLakh }: { items: BarItem[]; format?: (n: number) => string }) {
  const max = Math.max(1, ...items.map((i) => Math.abs(i.value)));
  return (
    <ul className="space-y-3">
      {items.map((i) => {
        const label = i.href ? <Link href={i.href} className="hover:underline">{i.label}</Link> : i.label;
        return (
          <li key={i.label}>
            <div className="mb-1 flex items-baseline justify-between gap-3 text-sm">
              <span className="truncate">{label}{i.hint && <span className="ml-2 text-xs text-charcoal/45">{i.hint}</span>}</span>
              <span className="tabular-nums font-medium">{format(i.value)}</span>
            </div>
            <div className="h-2 rounded-full bg-black/5">
              <div className="h-2 rounded-full bg-gold" style={{ width: `${(Math.abs(i.value) / max) * 100}%` }} />
            </div>
          </li>
        );
      })}
    </ul>
  );
}

/** Vertical monthly bars. `month` is YYYY-MM. */
export function MonthBars({ items }: { items: { month: string; value: number }[] }) {
  const max = Math.max(1, ...items.map((i) => i.value));
  const fmt = new Intl.DateTimeFormat("en-IN", { timeZone: "UTC", month: "short" });
  return (
    <div className="flex h-44 items-end gap-3">
      {items.map((i, idx) => (
        <div key={i.month} className="flex flex-1 flex-col items-center gap-1">
          <span className="text-[11px] tabular-nums text-charcoal/60">{formatLakh(i.value)}</span>
          <div className={`w-full max-w-12 rounded-t-md ${idx === items.length - 1 ? "bg-gold/60" : "bg-charcoal"}`}
            style={{ height: `${(i.value / max) * 130}px` }} title={`${i.month}: ${formatLakh(i.value)}`} />
          <span className="text-[11px] text-charcoal/60">{fmt.format(new Date(`${i.month}-01T00:00:00Z`))}</span>
        </div>
      ))}
    </div>
  );
}
