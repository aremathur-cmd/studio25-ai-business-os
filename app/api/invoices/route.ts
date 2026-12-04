import { apiPost } from "@/lib/api";
import { createInvoice } from "@/lib/payments";

/** POST /api/invoices — consolidate approved services into one invoice. Body: { entryIds } */
export const POST = apiPost("/api/invoices", ({ sb, body }) => createInvoice(sb, body), { idempotent: true });
