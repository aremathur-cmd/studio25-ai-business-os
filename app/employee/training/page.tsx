import { AppShell } from "@/components/ui/AppShell";
import { MilestoneNote } from "@/components/ui/ModulePage";
import { getUserContext } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";

export const dynamic = "force-dynamic";

type Course = { code: string; department: string; title: string; level: string; roles: string[];
  training_resources: { kind: string; title: string; minutes: number; sort_order: number }[] };

const KIND: Record<string, string> = { video: "▶", reading: "📄", quiz: "?", assignment: "✎", assessment: "✓" };

export default async function TrainingPage() {
  const ctx = await getUserContext();
  const sb = await createClient();
  const [{ data }, { data: emp }] = await Promise.all([
    sb.from("courses").select("code, department, title, level, roles, training_resources(kind, title, minutes, sort_order)").order("department").order("level"),
    ctx.employeeId ? sb.from("employees").select("designations(code)").eq("id", ctx.employeeId).maybeSingle() : Promise.resolve({ data: null }),
  ]);
  const courses = (data ?? []) as unknown as Course[];
  const myRole = (emp as unknown as { designations: { code: string } | null } | null)?.designations?.code;
  const mine = myRole ? courses.filter((c) => c.roles.includes(myRole)) : [];
  const depts = [...new Set(courses.map((c) => c.department))];

  const card = (c: Course) => {
    const res = [...c.training_resources].sort((a, b) => a.sort_order - b.sort_order);
    return (
      <div key={c.code} className="rounded-xl border border-black/5 p-3">
        <div className="flex items-baseline justify-between gap-2">
          <p className="font-medium">{c.title}</p>
          <span className="text-xs text-charcoal/50">{c.level} · {res.reduce((s, r) => s + r.minutes, 0)} min</span>
        </div>
        <ul className="mt-2 space-y-1 text-xs text-charcoal/70">
          {res.map((r) => <li key={r.title}><span className="mr-1.5 inline-block w-4 text-center">{KIND[r.kind]}</span>{r.title} · {r.minutes} min</li>)}
        </ul>
      </div>
    );
  };

  return (
    <AppShell ctx={ctx} title="Training academy" subtitle="OS 08 · Learning · catalogue preview">
      {mine.length > 0 && (
        <section className="card mb-6 p-5">
          <h2 className="mb-3 text-lg font-semibold">Recommended for your role</h2>
          <div className="grid gap-3 md:grid-cols-2">{mine.map(card)}</div>
        </section>
      )}
      {depts.map((d) => (
        <section key={d} className="card mb-4 p-5">
          <h2 className="mb-3 text-sm font-semibold uppercase tracking-wide text-gold">{d}</h2>
          <div className="grid gap-3 md:grid-cols-2">{courses.filter((c) => c.department === d).map(card)}</div>
        </section>
      ))}
      <MilestoneNote href="/employee/training" />
    </AppShell>
  );
}
