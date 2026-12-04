import { apiPost } from "@/lib/api";
import { reviewDayEnd } from "@/lib/operations";

/** POST /api/day-end/approve — owner approves or returns a closing. Body: { closingId, decision, note? } */
export const POST = apiPost("/api/day-end/approve", ({ sb, body }) => reviewDayEnd(sb, body), { idempotent: true });
