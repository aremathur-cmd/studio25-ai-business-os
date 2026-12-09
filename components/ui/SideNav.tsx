"use client";

import Link from "next/link";
import { usePathname } from "next/navigation";
import { useEffect, useRef } from "react";

const SCROLL_KEY = "s25-sidenav-scroll";

export type NavGroup = {
  code: string;
  name: string;
  pages: { href: string; label: string; status: "live" | "partial" | "planned"; milestone: number }[];
};

function Groups({ groups, path }: { groups: NavGroup[]; path: string }) {
  return (
    <div className="space-y-4">
      {groups.map((g) => (
        <div key={g.code}>
          <p className="mb-1 px-2 text-[10px] uppercase tracking-[0.18em] text-gold">
            {g.code} · {g.name}
          </p>
          <ul>
            {g.pages.map((p) => {
              const active = path === p.href;
              return (
                <li key={p.href}>
                  <Link
                    href={p.href}
                    data-active={active ? "true" : undefined}
                    aria-current={active ? "page" : undefined}
                    className={`flex items-center justify-between rounded-lg px-2 py-1.5 text-sm ${
                      active ? "bg-white/10 text-ivory" : p.status === "planned" ? "text-ivory/40 hover:text-ivory/70" : "text-ivory/80 hover:bg-white/5"
                    }`}
                  >
                    <span>{p.label}</span>
                    {p.status !== "live" && (
                      <span className="ml-2 rounded bg-white/10 px-1.5 text-[10px] text-ivory/60">M{p.milestone}</span>
                    )}
                  </Link>
                </li>
              );
            })}
          </ul>
        </div>
      ))}
    </div>
  );
}

/** Sidebar on desktop, collapsible menu on mobile. Grouped by the ten operating systems. */
export function SideNav({ groups }: { groups: NavGroup[] }) {
  const path = usePathname();
  const aside = useRef<HTMLElement>(null);

  // The menu keeps its own scroll position from page to page, and the open page's item stays in view.
  useEffect(() => {
    const el = aside.current;
    if (!el) return;
    try {
      const saved = Number(sessionStorage.getItem(SCROLL_KEY));
      if (Number.isFinite(saved) && saved > 0) el.scrollTop = saved;
    } catch { /* storage unavailable: start at the top */ }
    const current = el.querySelector<HTMLElement>('[data-active="true"]');
    if (current) {
      const box = el.getBoundingClientRect();
      const item = current.getBoundingClientRect();
      if (item.top < box.top || item.bottom > box.bottom) current.scrollIntoView({ block: "center" });
    }
  }, [path]);

  const remember = () => {
    try { if (aside.current) sessionStorage.setItem(SCROLL_KEY, String(aside.current.scrollTop)); } catch { /* ignore */ }
  };

  return (
    <>
      <aside ref={aside} onScroll={remember}
        className="sticky top-0 hidden max-h-dvh w-64 shrink-0 self-start overflow-y-auto bg-charcoal px-3 py-5 lg:block">
        <Groups groups={groups} path={path} />
      </aside>
      <details className="border-b border-white/10 bg-charcoal px-4 py-2 text-ivory lg:hidden">
        <summary className="cursor-pointer text-sm">Menu</summary>
        <div className="mt-3 pb-2">
          <Groups groups={groups} path={path} />
        </div>
      </details>
    </>
  );
}
