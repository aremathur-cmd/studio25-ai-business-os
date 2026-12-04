export type ActionState = { error?: string; success?: string };

export type OpResult<T> = { ok: true; data: T } | { ok: false; error: string; status: number };

/** Turns a Postgres / PostgREST error into a message fit for staff. */
export function friendlyError(message: string | undefined): string {
  if (!message) return "Something went wrong. Please try again.";
  return message.replace(/^.*?ERROR:\s*/i, "").split("\n")[0];
}

/** Maps a Supabase error to an HTTP-style failure result. */
export function fail(error: { message?: string; code?: string } | null | undefined, fallback = 400): { ok: false; error: string; status: number } {
  return {
    ok: false,
    error: friendlyError(error?.message),
    status: error?.code === "42501" ? 403 : fallback,
  };
}

export function invalid(message: string): { ok: false; error: string; status: number } {
  return { ok: false, error: message, status: 422 };
}
