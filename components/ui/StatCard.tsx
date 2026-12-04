export function StatCard({ label, value, hint, tone = "default" }: {
  label: string;
  value: string;
  hint?: string;
  tone?: "default" | "gold" | "emerald";
}) {
  const accent = tone === "gold" ? "border-l-gold" : tone === "emerald" ? "border-l-emerald" : "border-l-charcoal/20";
  return (
    <div className={`card border-l-4 ${accent} p-4`}>
      <p className="text-xs uppercase tracking-wide text-charcoal/55">{label}</p>
      <p className="mt-1 text-2xl font-semibold tabular-nums">{value}</p>
      {hint && <p className="mt-1 text-xs text-charcoal/50">{hint}</p>}
    </div>
  );
}
