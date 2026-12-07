import { NextResponse, type NextRequest } from "next/server";
import { anonClient, jsonBody, reply, tokenFrom } from "../shared";

/**
 * n8n collects messages waiting to be sent (only ever filled when the owner's live switches are on).
 * POST {"limit": 20} with the "x-wa-token" header → {"ok":true,"messages":[{id,to,body,template,provider_template}]}.
 * After the provider accepts one, n8n calls /api/webhooks/whatsapp/sent with {id, provider_id}.
 */
export async function POST(req: NextRequest) {
  const token = tokenFrom(req);
  if (!token) return NextResponse.json({ ok: false, error: "Not authorised" }, { status: 401 });
  const parsed = await jsonBody(req);
  if (!parsed.ok) return parsed.res;
  const limit = Number((parsed.body as { limit?: unknown })?.limit ?? 20);
  const { data, error } = await anonClient().rpc("wa_outbox", { p_token: token, p_limit: Number.isFinite(limit) ? Math.trunc(limit) : 20 });
  if (error) return NextResponse.json({ ok: false, error: "Could not read the outbox" }, { status: 500 });
  return reply(data as { ok: boolean; error?: string });
}

export function GET() {
  return NextResponse.json({ ok: false, error: "Use POST" }, { status: 405 });
}
