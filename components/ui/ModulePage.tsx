import { notFound } from "next/navigation";
import { AppShell } from "@/components/ui/AppShell";
import { requireRole } from "@/lib/auth/context";
import { findPage, MILESTONES } from "@/lib/modules";

/** Status note shown on modules that are partly built. */
export function MilestoneNote({ href }: { href: string }) {
  const found = findPage(href);
  if (!found || !found.page.features) return null;
  const { page } = found;
  return (
    <section className="card mt-6 p-5">
      <p className="text-xs uppercase tracking-wide text-gold">
        {page.status === "live" ? "Coming next" : `Coming in Milestone ${page.milestone} · ${MILESTONES[page.milestone]}`}
      </p>
      {page.features && (
        <ul className="mt-3 list-disc space-y-1 pl-5 text-sm text-charcoal/80">
          {page.features.map((f) => <li key={f}>{f}</li>)}
        </ul>
      )}
    </section>
  );
}

/** Full page for a module that is planned but not yet built. */
export async function PlannedModulePage({ href }: { href: string }) {
  const found = findPage(href);
  if (!found) notFound();
  const { os, page } = found;
  const ctx = await requireRole(...page.roles);

  return (
    <AppShell ctx={ctx} title={page.label} subtitle={`${os.code} · ${os.name}`}>
      <section className="card p-6">
        <span className="rounded-full bg-gold-soft px-2.5 py-1 text-xs font-medium text-[#7a6440]">
          Planned · Milestone {page.milestone} · {MILESTONES[page.milestone]}
        </span>
        <p className="mt-4 text-base">{page.summary}</p>
        {page.features && (
          <>
            <h2 className="mt-6 text-sm font-semibold uppercase tracking-wide text-charcoal/60">What this module will do</h2>
            <ul className="mt-2 list-disc space-y-1.5 pl-5 text-sm">
              {page.features.map((f) => <li key={f}>{f}</li>)}
            </ul>
          </>
        )}
        <p className="mt-6 text-xs text-charcoal/50">
          Part of {os.code} {os.name}: {os.scope}. Built in the order set out in the project blueprint.
        </p>
      </section>
    </AppShell>
  );
}
