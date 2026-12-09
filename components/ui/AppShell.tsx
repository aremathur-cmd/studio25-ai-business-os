import Link from "next/link";
import { ROLE_LABEL, type UserContext } from "@/lib/auth/context";
import { navFor } from "@/lib/modules";
import { SideNav } from "@/components/ui/SideNav";

export function AppShell({
  ctx,
  title,
  subtitle,
  children,
}: {
  ctx: UserContext;
  title: string;
  subtitle?: string;
  children: React.ReactNode;
}) {
  return (
    <div className="flex min-h-dvh flex-col">
      <header className="bg-charcoal text-ivory">
        <div className="flex items-center justify-between gap-4 px-4 py-3">
          <Link href="/" className="leading-tight">
            <span className="brand-mark block text-lg font-semibold">STUDIO 25</span>
            <span className="block text-[10px] uppercase tracking-[0.3em] text-gold">AI Business OS</span>
          </Link>
          <div className="flex items-center gap-3">
            <div className="text-right text-xs">
              <p className="font-medium">{ctx.fullName}</p>
              <p className="text-ivory/60">
                {ROLE_LABEL[ctx.role]}
                {ctx.branches.length === 1 && ` · ${ctx.branches[0].name}`}
              </p>
            </div>
            <form action="/auth/signout" method="post">
              <button className="rounded-lg border border-ivory/20 px-3 py-1.5 text-xs hover:bg-white/10">Sign out</button>
            </form>
          </div>
        </div>
      </header>
      <div className="flex flex-1 flex-col bg-charcoal lg:flex-row">
        <SideNav groups={navFor(ctx.role)} />
        <div className="min-w-0 flex-1 bg-ivory">
          <main className="mx-auto max-w-6xl px-4 py-6">
            <div className="mb-6">
              <h1 className="text-2xl font-semibold">{title}</h1>
              {subtitle && <p className="mt-1 text-sm text-charcoal/60">{subtitle}</p>}
            </div>
            {children}
          </main>
          <footer className="mx-auto max-w-6xl px-4 pb-8 text-xs text-charcoal/40">
            Demo environment · all figures are synthetic
          </footer>
        </div>
      </div>
    </div>
  );
}
