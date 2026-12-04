const STYLES: Record<string, string> = {
  pending: "bg-gold-soft text-[#7a6440]",
  approved: "bg-emerald-soft text-emerald",
  rejected: "bg-rose-soft text-rose",
  billed: "bg-charcoal/10 text-charcoal",
};

export function StatusBadge({ status }: { status: string }) {
  return (
    <span className={`rounded-full px-2 py-0.5 text-xs font-medium capitalize ${STYLES[status] ?? "bg-black/5"}`}>
      {status}
    </span>
  );
}
