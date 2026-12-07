import { NextResponse, type NextRequest } from "next/server";
import { anonClient, jsonBody, reply, tokenFrom } from "./shared";

/**
 * Incoming WhatsApp messages and delivery receipts, posted by n8n after it translates the provider's
 * payload (AiSensy, Interakt or Meta Cloud API) into one simple shape:
 *   {"type":"message","from":"9198xxxxxxx","name":"Riya","text":"Hi","id":"wamid…"}
 *   {"type":"status","id":"wamid…","status":"delivered"}      (sent | delivered | read | failed, optional "error")
 * or {"events":[ …up to 50 of those… ]}. Header "x-wa-token" carries the WhatsApp connection token.
 * Every rule (token, consent, STOP, duplicates) lives in the database; this route only forwards.
 */
export async function POST(req: NextRequest) {
  const token = tokenFrom(req);
  if (!token) return NextResponse.json({ ok: false, error: "Not authorised" }, { status: 401 });
  const parsed = await jsonBody(req, 100000);
  if (!parsed.ok) return parsed.res;
  const body = parsed.body as { events?: unknown[] } | null;
  const events = Array.isArray(body?.events) ? body.events : [body];
  if (events.length === 0 || events.length > 50 || events.some((e) => typeof e !== "object" || e === null || Array.isArray(e))) {
    return NextResponse.json({ ok: false, error: "Send one event object, or {events: [...]} with up to 50" }, { status: 400 });
  }
  const sb = anonClient();
  const results: unknown[] = [];
  for (const e of events) {
    const { data, error } = await sb.rpc("wa_inbound", { p_token: token, p: e });
    if (error) return NextResponse.json({ ok: false, error: "Could not record the event" }, { status: 500 });
    const out = data as { ok: boolean; error?: string };
    if (!out.ok && out.error === "Not authorised") return reply(out);
    results.push(out);
  }
  return events.length === 1 ? reply(results[0] as { ok: boolean; error?: string })
    : NextResponse.json({ ok: true, results }, { headers: { "cache-control": "no-store" } });
}

export function GET() {
  return NextResponse.json({ ok: false, error: "Use POST" }, { status: 405 });
}
