import { createClient } from "@supabase/supabase-js";
import { NextResponse, type NextRequest } from "next/server";

/** Shared by the WhatsApp webhook routes: token from the header, a small JSON body, and an anonymous client. */
export function tokenFrom(req: NextRequest): string {
  const raw = req.headers.get("x-wa-token") ?? req.headers.get("authorization")?.replace(/^Bearer\s+/i, "") ?? "";
  return raw.match(/wa_[a-f0-9]{32,}/i)?.[0] ?? raw.trim();
}

export async function jsonBody(req: NextRequest, max = 20000): Promise<{ ok: true; body: unknown } | { ok: false; res: NextResponse }> {
  try {
    const text = await req.text();
    if (text.length > max) return { ok: false, res: NextResponse.json({ ok: false, error: "Body too large" }, { status: 413 }) };
    return { ok: true, body: text ? JSON.parse(text) : {} };
  } catch {
    return { ok: false, res: NextResponse.json({ ok: false, error: "Body must be JSON" }, { status: 400 }) };
  }
}

export const anonClient = () =>
  createClient(process.env.NEXT_PUBLIC_SUPABASE_URL!, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY!, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

export function reply(out: { ok: boolean; error?: string }) {
  const status = out.ok ? 200 : out.error === "Not authorised" ? 401 : 422;
  return NextResponse.json(out, { status, headers: { "cache-control": "no-store" } });
}
