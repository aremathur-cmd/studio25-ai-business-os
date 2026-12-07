import { NextResponse, type NextRequest } from "next/server";
import { anonClient, jsonBody, reply, tokenFrom } from "../shared";

/** n8n reports that the provider accepted a queued message: POST {"id":"<message id>","provider_id":"wamid…"}. */
export async function POST(req: NextRequest) {
  const token = tokenFrom(req);
  if (!token) return NextResponse.json({ ok: false, error: "Not authorised" }, { status: 401 });
  const parsed = await jsonBody(req);
  if (!parsed.ok) return parsed.res;
  const b = parsed.body as { id?: unknown; provider_id?: unknown };
  if (typeof b?.id !== "string" || !/^[0-9a-f-]{36}$/i.test(b.id)) return NextResponse.json({ ok: false, error: "Give the message id" }, { status: 400 });
  const { data, error } = await anonClient().rpc("wa_mark_sent", { p_token: token, p_message: b.id, p_provider_id: String(b.provider_id ?? "") });
  if (error) return NextResponse.json({ ok: false, error: "Could not update the message" }, { status: 500 });
  return reply(data as { ok: boolean; error?: string });
}

export function GET() {
  return NextResponse.json({ ok: false, error: "Use POST" }, { status: 405 });
}
