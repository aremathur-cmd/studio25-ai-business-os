import { z } from "zod";

/** Pure payroll rules and input schemas, shared by the server code and the unit tests. */

export const LEAVE_TYPES = ["casual", "sick", "unpaid"] as const;
export const uuid = z.string().uuid();
export const ymd = z.string().regex(/^\d{4}-\d{2}-\d{2}$/, "Choose a date.");
export const month = z.string().regex(/^\d{4}-\d{2}(-\d{2})?$/, "Choose a month.").transform((m) => (m.length === 7 ? `${m}-01` : m));
export const money = z.coerce.number().min(0).max(10_000_000);
export const note = z.string().trim().max(300).optional();

export const leaveInput = z.object({
  type: z.enum(LEAVE_TYPES), from: ymd, to: ymd.optional(), halfDay: z.coerce.boolean().default(false),
  reason: note, employeeId: uuid.optional(),
});

export type Slab = { from: number; to: number | null; rate_pct: number };

export const schemeInput = z.object({
  designationId: uuid, effectiveFrom: month, basis: z.enum(["slab", "flat", "none"]), scope: z.enum(["own", "branch"]).default("own"),
  flatRate: z.coerce.number().min(0).max(50).default(0), categories: z.array(z.string().max(20)).max(20).default([]),
  retailRate: z.coerce.number().min(0).max(50).default(0), target: money.default(0), performanceBonus: money.default(0),
  attendanceBonus: money.default(0), maxLateDays: z.coerce.number().int().min(0).max(31).default(2),
  slabs: z.array(z.object({ from: z.number().min(0), to: z.number().positive().nullable(), rate_pct: z.number().min(0).max(50) })).max(10).default([]),
  note,
});

/** "₹2L–₹4L at 1%" style description of a slab table. */
export function describeSlabs(slabs: Slab[], fmt: (n: number) => string): string {
  return slabs
    .slice()
    .sort((a, b) => a.from - b.from)
    .map((s) => `${fmt(s.from)}${s.to === null ? "+" : `–${fmt(s.to)}`} at ${Number(s.rate_pct)}%`)
    .join(" · ");
}

/** Progressive (marginal) slab amount, the same rule as the database. */
export function slabAmount(slabs: Slab[], basis: number): number {
  const b = Math.max(basis, 0);
  const total = slabs.reduce((s, x) => s + Math.max(Math.min(b, x.to ?? b) - x.from, 0) * (x.rate_pct / 100), 0);
  return Math.round(total * 100) / 100;
}
