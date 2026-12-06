import Link from "next/link";
import { AppShell } from "@/components/ui/AppShell";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { istDate } from "@/lib/format";
import { PipelineBoard, type Card } from "@/components/crm/PipelineBoard";

export const dynamic = "force-dynamic";

export default async function PipelinePage({ searchParams }: { searchParams: Promise<{ branch?: string }> }) {
  const ctx = await requireRole("owner", "manager", "receptionist");
  const q = await searchParams;
  const sb = await createClient();
  const branch = ctx.branches.find((b) => b.code === q.branch);
  let query = sb.from("leads").select("id, full_name, stage, temperature, high_value, spam_flags, est_value, service_interest, service_category, next_action, next_action_at, closed_at")
    .or(`closed_at.is.null,closed_at.gte.${istDate(-14)}`).order("score", { ascending: false }).limit(400);
  if (branch) query = query.eq("branch_id", branch.id);
  const { data } = await query;
  const now = Date.now();
  const cards: Card[] = ((data ?? []) as { id: string; full_name: string; stage: string; temperature: string; high_value: boolean; spam_flags: string[]; est_value: number;
    service_interest: string | null; service_category: string | null; next_action: string | null; next_action_at: string | null }[]).map((l) => ({
    id: l.id, full_name: l.full_name, stage: l.stage, temperature: l.temperature, high_value: l.high_value, spam_flags: l.spam_flags, est_value: Number(l.est_value),
    interest: l.service_interest ?? l.service_category ?? "—", next: l.next_action,
    overdue: Boolean(l.next_action_at && new Date(l.next_action_at).getTime() < now),
  }));
  return (
    <AppShell ctx={ctx} title="Lead Pipeline" subtitle="OS 11 · Sales & Customer Engagement · drag a card to move it">
      <div className="mb-4 flex flex-wrap gap-2 text-xs">
        {ctx.branches.length > 1 && [{ code: "", name: "All branches" }, ...ctx.branches].map((b) => (
          <Link key={b.code} href={b.code ? `/sales/pipeline?branch=${b.code}` : "/sales/pipeline"}
            className={`rounded-full px-3 py-1 ${(branch?.code ?? "") === b.code ? "bg-charcoal text-ivory" : "border border-black/10 bg-white"}`}>{b.name}</Link>
        ))}
        <span className="ml-auto text-charcoal/50">Red edge hot · gold warm · grey cold. Closed column shows the last 14 days.</span>
      </div>
      <PipelineBoard cards={cards} />
    </AppShell>
  );
}
