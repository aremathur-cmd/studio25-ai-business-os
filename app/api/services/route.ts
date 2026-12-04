import { apiPost } from "@/lib/api";
import { logService } from "@/lib/operations";

/** POST /api/services — record a completed service. Body: { visitId | customerPhone, serviceId, amount, employeeId? } */
export const POST = apiPost("/api/services", ({ sb, ctx, body }) => logService(sb, ctx, body));
