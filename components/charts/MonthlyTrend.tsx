import { formatLakh, formatMonth } from "@/lib/format";

export type MonthlyRow = { month: string; branch_code: string; revenue: number };

/** Stacked monthly bars of approved revenue, one colour per branch. */
export function MonthlyTrend({ rows, branches }: { rows: MonthlyRow[]; branches: { code: string; name: string }[] }) {
  const colours = ["#242424", "#b49a70", "#438c7b", "#8c7a5b"];
  const months = [...new Set(rows.map((r) => r.month))].sort();
  const totals = months.map((m) => rows.filter((r) => r.month === m).reduce((s, r) => s + Number(r.revenue), 0));
  const max = Math.max(1, ...totals);

  return (
    <div>
      <div className="flex h-48 items-end gap-3">
        {months.map((m, i) => (
          <div key={m} className="flex flex-1 flex-col items-center gap-1">
            <span className="text-[11px] tabular-nums text-charcoal/60">{formatLakh(totals[i])}</span>
            <div className="flex w-full max-w-14 flex-col-reverse overflow-hidden rounded-t-md" style={{ height: `${(totals[i] / max) * 150}px` }}>
              {branches.map((b, bi) => {
                const v = Number(rows.find((r) => r.month === m && r.branch_code === b.code)?.revenue ?? 0);
                return <div key={b.code} title={`${b.name}: ${formatLakh(v)}`} style={{ height: `${(v / totals[i]) * 100}%`, background: colours[bi % colours.length] }} />;
              })}
            </div>
            <span className="text-[11px] text-charcoal/60">{formatMonth(m)}</span>
          </div>
        ))}
      </div>
      <ul className="mt-4 flex flex-wrap gap-4 text-xs text-charcoal/70">
        {branches.map((b, bi) => (
          <li key={b.code} className="flex items-center gap-1.5">
            <span className="inline-block h-2.5 w-2.5 rounded-sm" style={{ background: colours[bi % colours.length] }} />
            {b.name}
          </li>
        ))}
      </ul>
      <p className="mt-2 text-xs text-charcoal/40">Current month is month-to-date.</p>
    </div>
  );
}
