import { apiPost } from "@/lib/api";
import { reviewService } from "@/lib/operations";

/** POST /api/services/approve — approve or reject a service charge. Body: { entryId, decision, amount?, note? } */
export const POST = apiPost("/api/services/approve", ({ sb, body }) => reviewService(sb, body), { idempotent: true });
