/**
 * Unit conversion, mirroring private.to_product_qty() in the database (which
 * is authoritative). Used by forms to show what a quantity means before it
 * is submitted.
 */
export const UNITS: Record<string, { dimension: "mass" | "volume" | "count"; factor: number }> = {
  mg: { dimension: "mass", factor: 0.001 }, g: { dimension: "mass", factor: 1 }, kg: { dimension: "mass", factor: 1000 },
  ml: { dimension: "volume", factor: 1 }, l: { dimension: "volume", factor: 1000 },
  pc: { dimension: "count", factor: 1 }, set: { dimension: "count", factor: 1 }, pair: { dimension: "count", factor: 1 },
};

export type UnitProduct = { unit: string; purchase_unit: string; pack_size: number };

/** Quantity in the product's own unit, or null when the units cannot be converted. */
export function toProductQty(product: UnitProduct, qty: number, unit?: string | null): number | null {
  if (!Number.isFinite(qty)) return null;
  if (!unit || unit === product.unit) return qty;
  if (unit === product.purchase_unit || unit === "pack") return round3(qty * Number(product.pack_size));
  const from = UNITS[unit];
  const to = UNITS[product.unit];
  if (!from || !to || from.dimension !== to.dimension) return null;
  return round3((qty * from.factor) / to.factor);
}

function round3(n: number): number {
  return Math.round(n * 1000) / 1000;
}
