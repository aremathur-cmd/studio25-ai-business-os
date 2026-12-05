import { apiPost } from "@/lib/api";
import { dispatchTransfer, receiveTransfer, requestTransfer, reviewTransfer } from "@/lib/inventory";
import { invalid } from "@/lib/actions";

/**
 * POST /api/inventory/transfer  (Idempotency-Key required)
 *  { action: "request", fromBranch, toBranch, lines: [{ product_id, quantity, unit? }], note? }
 *  { action: "approve" | "reject", id, note? }   owner only
 *  { action: "dispatch", id }                     sending branch
 *  { action: "receive", id }                      receiving branch
 */
export const POST = apiPost("/api/inventory/transfer", ({ sb, body }) => {
  const b = (body ?? {}) as Record<string, unknown>;
  switch (b.action ?? "request") {
    case "request": return requestTransfer(sb, b);
    case "approve": return reviewTransfer(sb, { ...b, decision: "approved" });
    case "reject": return reviewTransfer(sb, { ...b, decision: "rejected" });
    case "dispatch": return dispatchTransfer(sb, b.id);
    case "receive": return receiveTransfer(sb, b.id);
    default: return Promise.resolve(invalid("Unknown action"));
  }
}, { idempotent: true });
