import Link from "next/link";
import { ROLE_LABEL, type AppRole, type UserContext } from "@/lib/auth/context";
import { NavLinks } from "@/components/ui/NavLinks";

const NAV: Record<AppRole, { href: string; label: string }[]> = {
  owner: [
    { href: "/owner/dashboard", label: "Command centre" },
    { href: "/owner/day-end", label: "Day-end approvals" },
    { href: "/manager/dashboard", label: "Branch floor" },
    { href: "/manager/billing", label: "Billing" },
    { href: "/manager/day-end", label: "Close a day" },
  ],
  manager: [
    { href: "/manager/dashboard", label: "Approvals" },
    { href: "/manager/billing", label: "Billing & payments" },
    { href: "/manager/day-end", label: "Day-end" },
  ],
  accountant: [{ href: "/accountant/dashboard", label: "Finance" }],
  employee: [{ href: "/employee/dashboard", label: "My day" }],
  receptionist: [{ href: "/employee/dashboard", label: "My day" }],
};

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
    <div className="min-h-dvh">
      <header className="bg-charcoal text-ivory">
        <div className="mx-auto flex max-w-6xl items-center justify-between gap-4 px-4 py-3">
          <Link href="/" className="leading-tight">
            <span className="brand-mark block text-lg font-semibold">STUDIO 25</span>
            <span className="block text-[10px] uppercase tracking-[0.3em] text-gold">AI Business OS</span>
          </Link>
          <div className="flex items-center gap-3">
            <div className="hidden text-right text-xs sm:block">
              <p className="font-medium">{ctx.fullName}</p>
              <p className="text-ivory/60">{ROLE_LABEL[ctx.role]}</p>
            </div>
            <form action="/auth/signout" method="post">
              <button className="rounded-lg border border-ivory/20 px-3 py-1.5 text-xs hover:bg-white/10">Sign out</button>
            </form>
          </div>
        </div>
        {NAV[ctx.role].length > 1 && <NavLinks links={NAV[ctx.role]} />}
      </header>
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
  );
}
