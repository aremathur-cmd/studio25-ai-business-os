import { formatINR, formatLakh } from "@/lib/format";

export type BranchSummaryRow = {
  branch_id: string;
  branch_code: string;
  branch_name: string;
  approved_revenue: number;
  approved_count: number;
  pending_count: number;
  pending_value: number;
  rejected_count: number;
};

/** Horizontal bar comparison of approved revenue by branch. */
export function BranchBars({ rows }: { rows: BranchSummaryRow[] }) {
  const max = Math.max(1, ...rows.map((r) => Number(r.approved_revenue)));
  return (
    <ul className="space-y-3">
      {rows.map((r) => {
        const pct = (Number(r.approved_revenue) / max) * 100;
        return (
          <li key={r.branch_id}>
            <div className="mb-1 flex justify-between text-sm">
              <span>{r.branch_name}</span>
              <span className="font-medium tabular-nums">{formatLakh(r.approved_revenue)}</span>
            </div>
            <div className="h-2.5 rounded-full bg-black/5">
              <div className="h-2.5 rounded-full bg-gold" style={{ width: `${pct}%` }} />
            </div>
          </li>
        );
      })}
    </ul>
  );
}

export function BranchTable({ rows }: { rows: BranchSummaryRow[] }) {
  return (
    <div className="overflow-x-auto">
      <table className="w-full text-sm">
        <thead className="text-left text-xs uppercase tracking-wide text-charcoal/50">
          <tr>
            <th className="py-2 pr-3">Branch</th>
            <th className="py-2 pr-3 text-right">Approved revenue</th>
            <th className="py-2 pr-3 text-right">Services</th>
            <th className="py-2 pr-3 text-right">Avg ticket</th>
            <th className="py-2 pr-3 text-right">Pending</th>
            <th className="py-2 text-right">Rejected</th>
          </tr>
        </thead>
        <tbody className="divide-y divide-black/5">
          {rows.map((r) => (
            <tr key={r.branch_id}>
              <td className="py-2 pr-3">
                <span className="font-medium">{r.branch_name}</span>
                <span className="ml-2 text-xs text-charcoal/40">{r.branch_code}</span>
              </td>
              <td className="py-2 pr-3 text-right tabular-nums">{formatINR(r.approved_revenue)}</td>
              <td className="py-2 pr-3 text-right tabular-nums">{r.approved_count}</td>
              <td className="py-2 pr-3 text-right tabular-nums">
                {formatINR(Number(r.approved_count) ? Number(r.approved_revenue) / Number(r.approved_count) : 0)}
              </td>
              <td className="py-2 pr-3 text-right tabular-nums">
                {r.pending_count} <span className="text-xs text-charcoal/40">({formatINR(r.pending_value)})</span>
              </td>
              <td className="py-2 text-right tabular-nums">{r.rejected_count}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}
