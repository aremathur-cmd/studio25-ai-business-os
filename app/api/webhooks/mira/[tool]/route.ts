import { createClient } from "@supabase/supabase-js";
import { NextResponse, type NextRequest } from "next/server";

/**
 * MIRA's server tools, called by the voice platform (ElevenLabs agent) during a call.
 * POST /api/webhooks/mira/{tool} with the JSON arguments as the body and the connection token in
 * the "x-mira-token" header (or "Authorization: Bearer …"). The token is checked in the database,
 * where every rule lives; this route only forwards. No service key is used.
 */
const TOOLS = new Set(["branches", "services", "offers", "treatment_info", "availability", "book", "callback", "escalate", "end_call"]);

export async function POST(req: NextRequest, { params }: { params: Promise<{ tool: string }> }) {
  const { tool } = await params;
  if (!TOOLS.has(tool)) return NextResponse.json({ ok: false, error: "Unknown tool" }, { status: 404 });
  const raw = req.headers.get("x-mira-token") ?? req.headers.get("authorization")?.replace(/^Bearer\s+/i, "") ?? "";
  // Tolerate copy-paste mistakes: spaces, line breaks, or the whole sentence the app showed around the token
  const token = raw.match(/mira_[a-f0-9]{32,}/i)?.[0] ?? raw.trim();
  if (!token) return NextResponse.json({ ok: false, error: "Not authorised" }, { status: 401 });

  let args: unknown = {};
  try {
    const text = await req.text();
    args = text ? JSON.parse(text) : {};
  } catch {
    return NextResponse.json({ ok: false, error: "Body must be JSON" }, { status: 400 });
  }
  if (typeof args !== "object" || args === null || Array.isArray(args) || JSON.stringify(args).length > 8000) {
    return NextResponse.json({ ok: false, error: "Arguments must be a small JSON object" }, { status: 400 });
  }

  const sb = createClient(process.env.NEXT_PUBLIC_SUPABASE_URL!, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY!, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data, error } = await sb.rpc("mira_tool", { p_token: token, p_tool: tool, p_args: args });
  if (error) return NextResponse.json({ ok: false, error: "Tool failed" }, { status: 500 });
  const out = data as { ok: boolean; error?: string };
  const status = out.ok ? 200 : out.error === "Not authorised" ? 401 : 422;
  return NextResponse.json(out, { status, headers: { "cache-control": "no-store" } });
}

export function GET() {
  return NextResponse.json({ ok: false, error: "Use POST" }, { status: 405 });
}
