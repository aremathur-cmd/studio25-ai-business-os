export type ActionState = { error?: string; success?: string };

export type OpResult<T> = { ok: true; data: T } | { ok: false; error: string; status: number };

/** Turns a Postgres / PostgREST error into a message fit for staff. */
/** Database rule messages that should never reach a person in their raw form. */
const RAW_DB_ERRORS: [RegExp, string][] = [
  [/duplicate key value violates unique constraint/i, "This already exists. Check the list for the existing entry and edit that one instead."],
  [/violates check constraint/i, "Some details are not in the right format. Check the form and try again."],
  [/violates foreign key constraint/i, "This refers to something that no longer exists. Refresh the page and try again."],
  [/violates not-null constraint|null value in column/i, "A required detail is missing. Check the form and try again."],
  [/invalid input syntax|invalid input value/i, "Some details are not in the right format. Check the form and try again."],
  [/permission denied/i, "You do not have permission for this action."],
];

export function friendlyError(message: string | undefined): string {
  if (!message) return "Something went wrong. Please try again.";
  const text = message.replace(/^.*?ERROR:\s*/i, "").split("\n")[0];
  for (const [pattern, friendly] of RAW_DB_ERRORS) if (pattern.test(text)) return friendly;
  return text;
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
