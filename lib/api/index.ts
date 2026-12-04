import { NextResponse, type NextRequest } from "next/server";
import type { SupabaseClient } from "@supabase/supabase-js";
import { createClient } from "@/lib/supabase/server";
import { getUserContext, type UserContext } from "@/lib/auth/context";
import type { OpResult } from "@/lib/actions";

type Handler = (args: { sb: SupabaseClient; ctx: UserContext; body: unknown; req: NextRequest }) => Promise<OpResult<unknown>>;

/**
 * Wraps a POST endpoint: requires a signed-in user, parses JSON, and for
 * financial endpoints requires an Idempotency-Key header so a retried
 * request returns the first response instead of acting twice.
 */
export function apiPost(endpoint: string, handler: Handler, opts: { idempotent?: boolean } = {}) {
  return async function POST(req: NextRequest) {
    const sb = await createClient();
    const { data: auth } = await sb.auth.getUser();
    if (!auth.user) return NextResponse.json({ error: "Sign in required" }, { status: 401 });
    const ctx = await getUserContext();

    let body: unknown;
    try {
      body = await req.json();
    } catch {
      return NextResponse.json({ error: "Body must be JSON" }, { status: 400 });
    }

    const key = req.headers.get("idempotency-key")?.trim();
    if (opts.idempotent) {
      if (!key || key.length < 8 || key.length > 120) {
        return NextResponse.json({ error: "Idempotency-Key header (8–120 characters) is required for this endpoint" }, { status: 400 });
      }
      const { data: prior } = await sb.from("api_idempotency").select("endpoint, status, response").eq("key", key).maybeSingle();
      if (prior) {
        if (prior.endpoint !== endpoint) {
          return NextResponse.json({ error: "This Idempotency-Key was already used for a different endpoint" }, { status: 409 });
        }
        return NextResponse.json(prior.response, { status: prior.status, headers: { "Idempotent-Replay": "true" } });
      }
    }

    const result = await handler({ sb, ctx, body, req });
    const status = result.ok ? 200 : result.status;
    const payload = result.ok ? { data: result.data } : { error: result.error };

    if (opts.idempotent && key && result.ok) {
      await sb.from("api_idempotency").insert({ key, endpoint, status, response: payload });
    }
    return NextResponse.json(payload, { status });
  };
}

/** Endpoint from the blueprint that is scheduled for a later milestone. */
export function plannedEndpoint(endpoint: string, milestone: number) {
  const respond = () =>
    NextResponse.json(
      { error: `${endpoint} is planned for Milestone ${milestone} and is not available yet` },
      { status: 501 },
    );
  return { GET: respond, POST: respond };
}
