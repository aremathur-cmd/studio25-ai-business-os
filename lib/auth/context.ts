import { cache } from "react";
import { redirect } from "next/navigation";
import { createClient } from "@/lib/supabase/server";

export type AppRole = "owner" | "manager" | "employee" | "accountant" | "receptionist";

export type Branch = { id: string; code: string; name: string };

export type UserContext = {
  userId: string;
  email: string;
  role: AppRole;
  fullName: string;
  orgId: string;
  employeeId: string | null;
  branches: Branch[];
};

export const ROLE_LABEL: Record<AppRole, string> = {
  owner: "Owner",
  manager: "Manager",
  employee: "Employee",
  accountant: "Accountant",
  receptionist: "Receptionist",
};

export function homeFor(role: AppRole): string {
  switch (role) {
    case "owner":
      return "/owner/dashboard";
    case "manager":
      return "/manager/dashboard";
    case "accountant":
      return "/accountant/dashboard";
    default:
      return "/employee/dashboard";
  }
}

/** Loads the signed-in user's profile and branch access once per request. */
export const getUserContext = cache(async (): Promise<UserContext> => {
  const supabase = await createClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user) redirect("/login");

  const { data: profile } = await supabase
    .from("profiles")
    .select("role, full_name, org_id, employee_id")
    .eq("id", user.id)
    .maybeSingle();

  if (!profile) redirect("/login?error=no-profile");

  const role = profile.role as AppRole;
  let branches: Branch[];

  if (role === "owner" || role === "accountant") {
    const { data } = await supabase.from("branches").select("id, code, name").eq("active", true).order("code");
    branches = (data ?? []) as Branch[];
  } else {
    const { data } = await supabase
      .from("user_branch_access")
      .select("branches(id, code, name)")
      .eq("user_id", user.id);
    branches = ((data ?? []) as unknown as { branches: Branch | null }[])
      .map((r) => r.branches)
      .filter((b): b is Branch => b !== null)
      .sort((a, b) => a.code.localeCompare(b.code));
  }

  return {
    userId: user.id,
    email: user.email ?? "",
    role,
    fullName: profile.full_name as string,
    orgId: profile.org_id as string,
    employeeId: (profile.employee_id as string | null) ?? null,
    branches,
  };
});

/** Server-side gate for a page. Redirects users with other roles to their own home. */
export async function requireRole(...roles: AppRole[]): Promise<UserContext> {
  const ctx = await getUserContext();
  if (!roles.includes(ctx.role)) redirect(homeFor(ctx.role));
  return ctx;
}
