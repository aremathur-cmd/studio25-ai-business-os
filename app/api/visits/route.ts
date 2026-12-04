import { apiPost } from "@/lib/api";
import { openVisit } from "@/lib/operations";

/** POST /api/visits — check a customer in. Body: { branchId, phone, name? } */
export const POST = apiPost("/api/visits", ({ sb, body }) => openVisit(sb, body));
