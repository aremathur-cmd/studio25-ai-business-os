import { apiPost } from "@/lib/api";
import { verifyPayment } from "@/lib/payments";

/** POST /api/payments/verify — mark a UPI / card payment verified or exception. Body: { paymentId, decision, note? } */
export const POST = apiPost("/api/payments/verify", ({ sb, body }) => verifyPayment(sb, body), { idempotent: true });
