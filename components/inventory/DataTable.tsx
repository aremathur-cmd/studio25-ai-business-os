/** Compact report table: first two columns left-aligned, the rest right-aligned numbers (override with `left`). */
export function DataTable({ head, rows, empty, left = 2 }: { head: string[]; rows: React.ReactNode[][]; empty: string; left?: number }) {
  if (rows.length === 0) return <p className="text-sm text-charcoal/60">{empty}</p>;
  return (
    <div className="overflow-x-auto">
      <table className="w-full text-sm">
        <thead className="text-left text-xs uppercase tracking-wide text-charcoal/50">
          <tr>{head.map((h, i) => <th key={h + i} className={`py-2 pr-3 ${i >= left ? "text-right" : ""}`}>{h}</th>)}</tr>
        </thead>
        <tbody className="divide-y divide-black/5">
          {rows.map((r, i) => (
            <tr key={i} className="align-top">
              {r.map((c, j) => <td key={j} className={`py-2 pr-3 ${j >= left ? "text-right tabular-nums" : ""}`}>{c}</td>)}
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

export function fmtQty(n: number | string | null | undefined, unit?: string) {
  const s = Number(n ?? 0).toLocaleString("en-IN", { maximumFractionDigits: 1 });
  return unit ? `${s} ${unit}` : s;
}
