import { createClient } from "@supabase/supabase-js";
import { NextResponse, type NextRequest } from "next/server";
import { parseBankEmail, type RawEmail } from "@/lib/accounting/rules";

/**
 * Scheduled jobs called by n8n with the "x-automation-token" header (an owner-created automation token).
 *   POST /api/automation/queue-messages            hourly: booking confirmations, reminders, no-show notes
 *   POST /api/automation/import-spend  {rows:[…]}   daily: ad spend from Google Ads / Meta (via Windsor.ai)
 *   POST /api/automation/bank-emails {emails:[…]}   every few minutes: bank / gateway alert emails from the payments inbox
 *   POST /api/automation/match-payments            retries messages that arrived before their payment was recorded
 *   POST /api/automation/post-ledgers              nightly: posts approved day-ends and other finished records to the books
 * Rows: {"campaign":"CMP-18","date":"YYYY-MM-DD","amount":1200,"clicks":85,"impressions":4100}.
 * Emails: {"id":"<gmail id>","from":"alerts@bank","subject":"…","date":"<ISO>","text":"<plain text>"}; only amount, UTR / RRN,
 * date, channel, payer and a short masked excerpt are kept. Nothing is sent from here:
 * queued messages still pass the live switches, consent and do-not-contact checks in the database.
 */
const JOBS: Record<string, string> = {
  "queue-messages": "queue_messages",
  "import-spend": "import_spend",
  "bank-emails": "bank_emails",
  "match-payments": "match_payments",
  "post-ledgers": "post_ledgers",
};

export async function POST(req: NextRequest, { params }: { params: Promise<{ job: string }> }) {
  const job = JOBS[(await params).job];
  if (!job) return NextResponse.json({ ok: false, error: "Unknown job" }, { status: 404 });
  const raw = req.headers.get("x-automation-token") ?? req.headers.get("authorization")?.replace(/^Bearer\s+/i, "") ?? "";
  const token = raw.match(/auto_[a-f0-9]{32,}/i)?.[0] ?? raw.trim();
  if (!token) return NextResponse.json({ ok: false, error: "Not authorised" }, { status: 401 });
  let args: unknown = {};
  try {
    const text = await req.text();
    if (text.length > 300000) return NextResponse.json({ ok: false, error: "Body too large" }, { status: 413 });
    args = text ? JSON.parse(text) : {};
  } catch {
    return NextResponse.json({ ok: false, error: "Body must be JSON" }, { status: 400 });
  }
  let skipped = 0;
  if (job === "bank_emails") {
    const emails = (args as { emails?: unknown }).emails;
    if (!Array.isArray(emails)) return NextResponse.json({ ok: false, error: "Send {emails:[…]}" }, { status: 400 });
    if (emails.length > 200) return NextResponse.json({ ok: false, error: "At most 200 emails at a time" }, { status: 413 });
    const rows = [];
    for (const e of emails as RawEmail[]) {
      const r = parseBankEmail({ id: String(e?.id ?? ""), from: e?.from ?? null, subject: e?.subject ?? null, date: e?.date ?? null, text: e?.text ?? null });
      if ("row" in r) rows.push(r.row); else skipped++;
    }
    args = { rows };
  }
  const sb = createClient(process.env.NEXT_PUBLIC_SUPABASE_URL!, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY!, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data, error } = await sb.rpc("automation_run", { p_token: token, p_job: job, p_args: args });
  if (error) return NextResponse.json({ ok: false, error: "Could not run the job" }, { status: 500 });
  const out = { ...(data as { ok: boolean; error?: string }), ...(job === "bank_emails" ? { not_payment_messages: skipped } : {}) };
  return NextResponse.json(out, { status: out.ok ? 200 : out.error === "Not authorised" ? 401 : 422, headers: { "cache-control": "no-store" } });
}

export function GET() {
  return NextResponse.json({ ok: false, error: "Use POST" }, { status: 405 });
}
