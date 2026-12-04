import { apiPost } from "@/lib/api";
import { recordPayment } from "@/lib/payments";

/** POST /api/payments — record a payment. Body: { invoiceId, method, amount, reference? } */
export const POST = apiPost("/api/payments", ({ sb, body }) => recordPayment(sb, body), { idempotent: true });
