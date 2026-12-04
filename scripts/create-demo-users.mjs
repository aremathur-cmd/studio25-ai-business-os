// Creates demo logins in Supabase Auth and links them to Studio 25 profiles.
// Run on your own computer AFTER the migration and seed:  npm run demo:users
// Needs in .env.local: NEXT_PUBLIC_SUPABASE_URL, SUPABASE_SECRET_KEY, DEMO_PASSWORD
// The secret key bypasses security rules — never put it in Vercel or GitHub.

import { createClient } from "@supabase/supabase-js";

const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
const secret = process.env.SUPABASE_SECRET_KEY;
const password = process.env.DEMO_PASSWORD;

if (!url || !secret || !password) {
  console.error("Missing NEXT_PUBLIC_SUPABASE_URL, SUPABASE_SECRET_KEY or DEMO_PASSWORD in .env.local");
  process.exit(1);
}
if (password.length < 10) {
  console.error("DEMO_PASSWORD should be at least 10 characters.");
  process.exit(1);
}

const ORG_ID = "00000000-0000-0000-0000-000000000025";
const sb = createClient(url, secret, { auth: { persistSession: false, autoRefreshToken: false } });

const USERS = [
  { email: "owner@studio25.demo",       role: "owner",      fullName: "Studio 25 Owner",      branches: "all" },
  { email: "accountant@studio25.demo",  role: "accountant", fullName: "Demo Accountant",      branches: "all" },
  { email: "manager.s51@studio25.demo", role: "manager",    employeeCode: "S25-001-E01", branches: ["S25-001"] },
  { email: "manager.s119@studio25.demo",role: "manager",    employeeCode: "S25-002-E01", branches: ["S25-002"] },
  { email: "manager.ace@studio25.demo", role: "manager",    employeeCode: "S25-003-E01", branches: ["S25-003"] },
  { email: "manager.s137@studio25.demo",role: "manager",    employeeCode: "S25-004-E01", branches: ["S25-004"] },
  { email: "arjun@studio25.demo",       role: "employee",   employeeCode: "S25-002-E04", branches: ["S25-002"] },
];

async function findUserId(email) {
  for (let page = 1; page <= 20; page++) {
    const { data, error } = await sb.auth.admin.listUsers({ page, perPage: 200 });
    if (error) throw error;
    const hit = data.users.find((u) => u.email?.toLowerCase() === email.toLowerCase());
    if (hit) return hit.id;
    if (data.users.length < 200) return null;
  }
  return null;
}

async function ensureAuthUser(email) {
  const { data, error } = await sb.auth.admin.createUser({ email, password, email_confirm: true });
  if (!error) return data.user.id;
  const existing = await findUserId(email);
  if (!existing) throw error;
  await sb.auth.admin.updateUserById(existing, { password });
  return existing;
}

const { data: branches, error: bErr } = await sb.from("branches").select("id, code").eq("org_id", ORG_ID);
if (bErr || !branches?.length) {
  console.error("Branches not found. Run the migration and seed.sql first.", bErr?.message ?? "");
  process.exit(1);
}
const branchId = Object.fromEntries(branches.map((b) => [b.code, b.id]));

for (const u of USERS) {
  let employee = null;
  if (u.employeeCode) {
    const { data, error } = await sb
      .from("employees")
      .select("id, first_name, last_name")
      .eq("org_id", ORG_ID)
      .eq("employee_code", u.employeeCode)
      .single();
    if (error) throw new Error(`Employee ${u.employeeCode} not found: ${error.message}`);
    employee = data;
  }

  const id = await ensureAuthUser(u.email);
  const fullName = u.fullName ?? `${employee.first_name} ${employee.last_name}`;

  const { error: pErr } = await sb.from("profiles").upsert({
    id, org_id: ORG_ID, role: u.role, employee_id: employee?.id ?? null, full_name: fullName,
  });
  if (pErr) throw pErr;

  await sb.from("user_branch_access").delete().eq("user_id", id);
  const codes = u.branches === "all" ? Object.keys(branchId) : u.branches;
  const { error: aErr } = await sb
    .from("user_branch_access")
    .insert(codes.map((c) => ({ user_id: id, branch_id: branchId[c] })));
  if (aErr) throw aErr;

  console.log(`✓ ${u.role.padEnd(10)} ${u.email.padEnd(30)} ${fullName}`);
}

console.log("\nDone. Sign in with any email above and your DEMO_PASSWORD.");
