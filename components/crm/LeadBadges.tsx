const TEMP: Record<string, string> = { hot: "bg-rose-soft text-rose", warm: "bg-gold-soft text-[#7a6440]", cold: "bg-black/5 text-charcoal/60" };

/** Priority pills shown next to a lead's name. */
export function LeadBadges({ lead }: { lead: { temperature: string; high_value: boolean; score: number; is_demo?: boolean; is_spam?: boolean; spam_flags?: string[] | null } }) {
  return (
    <span className="inline-flex flex-wrap gap-1 align-middle">
      <span className={`rounded-full px-1.5 py-0.5 text-[10px] font-medium capitalize ${TEMP[lead.temperature] ?? ""}`} title={`Score ${lead.score}`}>{lead.temperature} {lead.score}</span>
      {lead.high_value && <span className="rounded-full bg-emerald-soft px-1.5 py-0.5 text-[10px] font-medium text-emerald">High value</span>}
      {lead.is_spam && <span className="rounded-full bg-rose px-1.5 py-0.5 text-[10px] font-medium text-white">Spam · blocked</span>}
      {!lead.is_spam && (lead.spam_flags?.length ?? 0) > 0 && (
        <span className="rounded-full bg-rose-soft px-1.5 py-0.5 text-[10px] font-medium text-rose" title={lead.spam_flags?.join("; ")}>Possible spam</span>
      )}
      {lead.is_demo && <span className="rounded-full border border-black/10 px-1.5 py-0.5 text-[10px] text-charcoal/50">Demo</span>}
    </span>
  );
}
