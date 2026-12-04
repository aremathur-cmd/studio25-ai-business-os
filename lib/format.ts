const TZ = "Asia/Kolkata";

const inr = new Intl.NumberFormat("en-IN", { style: "currency", currency: "INR", maximumFractionDigits: 0 });

export function formatINR(value: number | string | null | undefined): string {
  return inr.format(Number(value ?? 0));
}

/** ₹1.85L / ₹42.65L / ₹1.2Cr style, as used in Indian business reporting. */
export function formatLakh(value: number | string | null | undefined): string {
  const v = Number(value ?? 0);
  if (Math.abs(v) >= 1e7) return `₹${(v / 1e7).toFixed(2)}Cr`;
  if (Math.abs(v) >= 1e5) return `₹${(v / 1e5).toFixed(2)}L`;
  return formatINR(v);
}

function istYmd(d: Date = new Date()): [string, string, string] {
  const s = new Intl.DateTimeFormat("en-CA", { timeZone: TZ, year: "numeric", month: "2-digit", day: "2-digit" }).format(d);
  const [y, m, day] = s.split("-");
  return [y, m, day];
}

/** Midnight today in India, as an ISO timestamp with offset. */
export function istStartOfDay(d: Date = new Date()): string {
  const [y, m, day] = istYmd(d);
  return `${y}-${m}-${day}T00:00:00+05:30`;
}

/** First day of the current month in India. */
export function istStartOfMonth(d: Date = new Date()): string {
  const [y, m] = istYmd(d);
  return `${y}-${m}-01T00:00:00+05:30`;
}

export function formatTime(iso: string): string {
  return new Intl.DateTimeFormat("en-IN", { timeZone: TZ, hour: "2-digit", minute: "2-digit", hour12: true }).format(new Date(iso));
}

export function formatDate(iso: string): string {
  return new Intl.DateTimeFormat("en-IN", { timeZone: TZ, day: "2-digit", month: "short" }).format(new Date(iso));
}

export function formatMonth(isoDate: string): string {
  return new Intl.DateTimeFormat("en-IN", { timeZone: "UTC", month: "short", year: "2-digit" }).format(new Date(isoDate));
}

/** Today's date in India as YYYY-MM-DD, optionally shifted by whole days. */
export function istDate(offsetDays = 0): string {
  const d = new Date(Date.now() + offsetDays * 86_400_000);
  return new Intl.DateTimeFormat("en-CA", { timeZone: TZ, year: "numeric", month: "2-digit", day: "2-digit" }).format(d);
}

/** "Thu, 3 Dec" for a YYYY-MM-DD business date. */
export function formatBusinessDate(ymd: string): string {
  return new Intl.DateTimeFormat("en-IN", { timeZone: "UTC", weekday: "short", day: "numeric", month: "short" })
    .format(new Date(`${ymd}T00:00:00Z`));
}

/** First day of the month (YYYY-MM-DD) in India, `offset` months from now. */
export function istMonthStart(offset = 0): string {
  const [y, m] = istDate().split("-").map(Number);
  const d = new Date(Date.UTC(y, m - 1 + offset, 1));
  return d.toISOString().slice(0, 10);
}

export function formatMonthYear(ymd: string): string {
  return new Intl.DateTimeFormat("en-IN", { timeZone: "UTC", month: "long", year: "numeric" }).format(new Date(`${ymd}T00:00:00Z`));
}

export function formatPct(part: number, whole: number, digits = 1): string {
  return whole ? `${((part / whole) * 100).toFixed(digits)}%` : "—";
}
