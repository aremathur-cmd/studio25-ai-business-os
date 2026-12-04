export type ActionState = { error?: string; success?: string };

/** Turns a Postgres / PostgREST error into a message fit for staff. */
export function friendlyError(message: string | undefined): string {
  if (!message) return "Something went wrong. Please try again.";
  return message.replace(/^.*?ERROR:\s*/i, "").split("\n")[0];
}
