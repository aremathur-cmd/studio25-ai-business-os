import { AppShell } from "@/components/ui/AppShell";
import { MilestoneNote } from "@/components/ui/ModulePage";
import { requireRole, ROLE_LABEL, type AppRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { ACCESS_MATRIX } from "@/lib/permissions";
import { formatINR } from "@/lib/format";

export const dynamic = "force-dynamic";

type Branch = { code: string; name: string; city: string | null; is_demo_location: boolean };
type Service = { code: string; name: string; base_price: number; price_type: string; unit_label: string | null; duration_min: number; service_categories: { name: string } | null };
type Profile = { full_name: string; role: AppRole };

const ROLES: AppRole[] = ["employee", "manager", "owner", "accountant"];

export default async function SettingsPage() {
  const ctx = await requireRole("owner");
  const sb = await createClient();
  const [b, s, p] = await Promise.all([
    sb.from("branches").select("code, name, city, is_demo_location").order("code"),
    sb.from("services").select("code, name, base_price, price_type, unit_label, duration_min, service_categories(name)").eq("active", true).order("name"),
    sb.from("profiles").select("full_name, role").order("role"),
  ]);
  const branches = (b.data ?? []) as Branch[];
  const services = (s.data ?? []) as unknown as Service[];
  const users = (p.data ?? []) as Profile[];
  const byCat = services.reduce<Record<string, Service[]>>((acc, x) => {
    (acc[x.service_categories?.name ?? "Other"] ||= []).push(x);
    return acc;
  }, {});

  return (
    <AppShell ctx={ctx} title="Settings & master data" subtitle="OS 10 · Administration · read-only for now">
      <section className="grid gap-6 lg:grid-cols-2">
        <div className="card p-5">
          <h2 className="mb-3 text-lg font-semibold">Branches</h2>
          <ul className="divide-y divide-black/5 text-sm">
            {branches.map((x) => (
              <li key={x.code} className="flex justify-between py-2">
                <span>{x.name}{x.is_demo_location && <span className="ml-2 text-xs text-gold">demo location</span>}</span>
                <span className="text-charcoal/50">{x.code} · {x.city}</span>
              </li>
            ))}
          </ul>
        </div>
        <div className="card p-5">
          <h2 className="mb-3 text-lg font-semibold">Users ({users.length})</h2>
          <ul className="divide-y divide-black/5 text-sm">
            {users.map((u) => (
              <li key={u.full_name + u.role} className="flex justify-between py-2">
                <span>{u.full_name}</span><span className="text-charcoal/50">{ROLE_LABEL[u.role]}</span>
              </li>
            ))}
          </ul>
        </div>
      </section>

      <section className="card mt-6 p-5">
        <h2 className="mb-3 text-lg font-semibold">Service catalogue ({services.length})</h2>
        <div className="grid gap-4 md:grid-cols-2 lg:grid-cols-3">
          {Object.entries(byCat).map(([cat, list]) => (
            <div key={cat}>
              <p className="mb-1 text-xs uppercase tracking-wide text-gold">{cat}</p>
              <ul className="text-sm">
                {list.map((x) => (
                  <li key={x.code} className="flex justify-between py-0.5">
                    <span>{x.name}</span><span className="tabular-nums text-charcoal/60">
                      {x.price_type === "from" && "from "}{formatINR(x.base_price)}{x.price_type === "per_unit" && ` / ${x.unit_label}`}
                    </span>
                  </li>
                ))}
              </ul>
            </div>
          ))}
        </div>
      </section>

      <section className="card mt-6 p-5">
        <h2 className="mb-1 text-lg font-semibold">Access control</h2>
        <p className="mb-3 text-xs text-charcoal/50">Blueprint section 4. Enforced in the database, not by hiding menu items.</p>
        <div className="overflow-x-auto">
          <table className="w-full text-sm">
            <thead className="text-left text-xs uppercase tracking-wide text-charcoal/50">
              <tr><th className="py-2 pr-3">Function</th>{ROLES.map((r) => <th key={r} className="py-2 pr-3">{ROLE_LABEL[r]}</th>)}</tr>
            </thead>
            <tbody className="divide-y divide-black/5">
              {ACCESS_MATRIX.map((row) => (
                <tr key={row.fn}>
                  <td className="py-2 pr-3 font-medium">{row.fn}</td>
                  {ROLES.map((r) => <td key={r} className="py-2 pr-3 text-charcoal/70">{row.access[r] ?? "—"}</td>)}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </section>
      <MilestoneNote href="/owner/settings" />
    </AppShell>
  );
}
