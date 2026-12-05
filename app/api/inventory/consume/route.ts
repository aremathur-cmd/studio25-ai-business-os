import { apiPost } from "@/lib/api";
import { completeService, recordConsumption } from "@/lib/inventory";

/**
 * POST /api/inventory/consume  (Idempotency-Key required)
 *  - { entryId, variant?, lines? }  record material use for a service already logged
 *  - { serviceId, amount, visitId | customerPhone, variant?, lines?, clientKey? }  log a service and its material use together
 * lines: [{ product_id, quantity, unit? }]; omit to use the standard bill of materials.
 * A second call for the same service never deducts stock twice.
 */
export const POST = apiPost("/api/inventory/consume", ({ sb, body }) => {
  const b = (body ?? {}) as Record<string, unknown>;
  return b.entryId ? recordConsumption(sb, b) : completeService(sb, b);
}, { idempotent: true });
