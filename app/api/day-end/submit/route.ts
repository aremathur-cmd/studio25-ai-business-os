import { apiPost } from "@/lib/api";
import { submitDayEnd } from "@/lib/operations";

/** POST /api/day-end/submit — submit a branch closing. Body: { branchId, date, cashCounted, note? } */
export const POST = apiPost("/api/day-end/submit", ({ sb, body }) => submitDayEnd(sb, body), { idempotent: true });
