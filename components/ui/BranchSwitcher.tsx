import Link from "next/link";
import type { Branch } from "@/lib/auth/context";

export function BranchSwitcher({ branches, current, basePath }: { branches: Branch[]; current: Branch; basePath: string }) {
  if (branches.length < 2) return null;
  return (
    <nav className="mb-5 flex flex-wrap gap-2">
      {branches.map((b) => (
        <Link key={b.id} href={`${basePath}?branch=${b.code}`}
          className={`rounded-full px-3 py-1 text-xs ${b.id === current.id ? "bg-charcoal text-ivory" : "border border-black/10 bg-white"}`}>
          {b.name}
        </Link>
      ))}
    </nav>
  );
}
