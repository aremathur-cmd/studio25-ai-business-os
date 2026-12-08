import { createClient } from "@supabase/supabase-js";
import { NextResponse, type NextRequest } from "next/server";

/**
 * Scheduled jobs called by n8n with the "x-automation-token" header (an owner-created automation token).
 *   POST /api/automation/queue-messages            hourly: booking confirmations, reminders, no-show notes
 *   POST /api/automation/import-spend  {rows:[…]}   daily: ad spend from Google Ads / Meta (via Windsor.ai)
 * Rows: {"campaign":"CMP-18","date":"YYYY-MM-DD","amount":1200,"clicks":85,"impressions":4100}. Nothing is sent from here:
 * queued messages still pass the live switches, consent and do-not-contact checks in the database.
 */
const JOBS: Record<string, string> = { "queue-messages": "queue_messages", "import-spend": "import_spend" };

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
  const sb = createClient(process.env.NEXT_PUBLIC_SUPABASE_URL!, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY!, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data, error } = await sb.rpc("automation_run", { p_token: token, p_job: job, p_args: args });
  if (error) return NextResponse.json({ ok: false, error: "Could not run the job" }, { status: 500 });
  const out = data as { ok: boolean; error?: string };
  return NextResponse.json(out, { status: out.ok ? 200 : out.error === "Not authorised" ? 401 : 422, headers: { "cache-control": "no-store" } });
}

export function GET() {
  return NextResponse.json({ ok: false, error: "Use POST" }, { status: 405 });
}
