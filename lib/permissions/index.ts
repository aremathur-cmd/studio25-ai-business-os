import type { AppRole } from "@/lib/auth/context";
import { findPage } from "@/lib/modules";

/**
 * Blueprint section 4 access matrix, for display and for UI decisions.
 * Enforcement lives in the database (row-level security and the
 * security-definer functions); this file never grants anything by itself.
 */
export const ACCESS_MATRIX: { fn: string; access: Partial<Record<AppRole, string>> }[] = [
  { fn: "Log services", access: { employee: "Own", manager: "Branch", owner: "All" } },
  { fn: "Approve service charges", access: { manager: "Branch", owner: "All" } },
  { fn: "Generate invoices", access: { manager: "Branch", owner: "All", accountant: "View" } },
  { fn: "Verify payments", access: { employee: "View own status", manager: "Branch", owner: "All", accountant: "All" } },
  { fn: "Submit day-end", access: { manager: "Branch", owner: "All", accountant: "View" } },
  { fn: "Approve day-end", access: { owner: "All", accountant: "View" } },
  { fn: "Inventory consumption", access: { employee: "Own", manager: "Branch", owner: "All", accountant: "View" } },
  { fn: "Purchase approval", access: { manager: "Request", owner: "Approve", accountant: "View" } },
  { fn: "Salary information", access: { employee: "Own", manager: "Restricted", owner: "All", accountant: "Authorised" } },
  { fn: "Payroll approval", access: { manager: "Verify", owner: "Approve", accountant: "Prepare" } },
  { fn: "Financial reports", access: { manager: "Branch summary", owner: "All", accountant: "All" } },
  { fn: "Master configuration", access: { manager: "Restricted", owner: "All", accountant: "Restricted" } },
];

export function canOpen(role: AppRole, href: string): boolean {
  return findPage(href)?.page.roles.includes(role) ?? false;
}
