/**
 * Pure parsers for payment matching (no imports, so unit tests and the API route share them).
 *  - parseBankEmail: one bank / gateway alert email → an evidence row, or a reason it was skipped
 *  - parseBankStatement: a pasted or uploaded bank statement (CSV / tab-separated) → credit lines
 * Only what matching needs is kept: amount, UTR / RRN, date, channel, payer and a short masked excerpt.
 */

export type EvidenceRow = {
  external_id: string;
  txn_date: string; // YYYY-MM-DD
  amount: number;
  reference: string | null;
  channel: "upi" | "card" | "bank" | "unknown";
  payer: string | null;
  sender?: string | null;
  subject?: string | null;
  received_at?: string | null;
  excerpt: string | null;
};

const MONTHS: Record<string, number> = { jan: 1, feb: 2, mar: 3, apr: 4, may: 5, jun: 6, jul: 7, aug: 8, sep: 9, sept: 9, oct: 10, nov: 11, dec: 12 };

const pad = (n: number) => String(n).padStart(2, "0");

function validDate(y: number, m: number, d: number): string | null {
  if (y < 100) y += 2000;
  if (m < 1 || m > 12 || d < 1 || d > 31) return null;
  const dt = new Date(Date.UTC(y, m - 1, d));
  if (dt.getUTCMonth() !== m - 1) return null;
  return `${y}-${pad(m)}-${pad(d)}`;
}

/** Indian formats: dd-mm-yy(yy), dd/mm/yyyy, dd.mm.yyyy, dd Mon yyyy, dd-Mon-yy, yyyy-mm-dd. Day first, never month first. */
export function parseIndianDate(s: string): string | null {
  const t = s.trim();
  let m = t.match(/\b(\d{4})-(\d{1,2})-(\d{1,2})\b/);
  if (m) return validDate(+m[1], +m[2], +m[3]);
  m = t.match(/\b(\d{1,2})[-/.](\d{1,2})[-/.](\d{2}|\d{4})\b/);
  if (m) return validDate(+m[3], +m[2], +m[1]);
  m = t.match(/\b(\d{1,2})[\s-]*([A-Za-z]{3,4})[a-z]*[\s,-]*(\d{2}|\d{4})\b/);
  if (m && MONTHS[m[2].toLowerCase()]) return validDate(+m[3], MONTHS[m[2].toLowerCase()], +m[1]);
  return null;
}

function istDate(iso: string | null | undefined): string | null {
  if (!iso) return null;
  const t = Date.parse(iso);
  if (Number.isNaN(t)) return null;
  const d = new Date(t + 5.5 * 3600 * 1000);
  return `${d.getUTCFullYear()}-${pad(d.getUTCMonth() + 1)}-${pad(d.getUTCDate())}`;
}

export function parseAmount(s: string): number | null {
  const v = Number(s.replace(/[₹,\s]/g, "").replace(/^(rs\.?|inr)/i, ""));
  return Number.isFinite(v) && v > 0 ? Math.round(v * 100) / 100 : null;
}

const REF_PATTERNS = [
  /\b(?:UTR|RRN)\s*(?:no\.?|number)?\s*[:#.-]?\s*([A-Z0-9]{8,22})\b/i,
  /\bUPI\s*(?:Ref(?:erence)?|Txn|Transaction)\.?\s*(?:ID|No\.?|Number)?\s*[:#.-]?\s*([A-Z0-9]{8,22})\b/i,
  /\b(?:Ref(?:erence)?|Txn|Transaction)\.?\s*(?:ID|No\.?|Number)\s*[:#.-]?\s*([A-Z0-9]{8,22})\b/i,
  /\bUPI\/(?:CR|P2M|P2A)?\/?(\d{12})\b/i,
];

export function findReference(text: string): string | null {
  for (const re of REF_PATTERNS) {
    const m = text.match(re);
    if (m && /\d{6,}/.test(m[1])) return m[1].toUpperCase();
  }
  const twelve = text.match(/(?<![\d])(\d{12})(?![\d])/);
  return twelve ? twelve[1] : null;
}

/** Masks account and card numbers (keeps the last 4) and drops long whitespace. */
export function maskText(text: string, keep: string | null): string {
  return text
    .replace(/\s+/g, " ")
    .replace(/\b(?:\d[ -]?){9,18}\d\b/g, (m) => (keep && m.replace(/\D/g, "") === keep ? m : "XXXX" + m.replace(/\D/g, "").slice(-4)))
    .trim();
}

function channelOf(text: string): EvidenceRow["channel"] {
  if (/\bUPI\b|\bVPA\b|@ok|@ybl|@paytm|@upi/i.test(text)) return "upi";
  if (/\bcard\b|\bRRN\b|\bPOS\b|\bswipe/i.test(text)) return "card";
  if (/\bNEFT\b|\bIMPS\b|\bRTGS\b/i.test(text)) return "bank";
  return "unknown";
}

function payerOf(text: string): string | null {
  const vpa = text.match(/\b([a-z0-9._-]{2,}@[a-z]{2,})\b/i);
  if (vpa && !/\.(com|in|net|org)$/i.test(vpa[1])) return vpa[1].toLowerCase();
  const from = text.match(/\b(?:from|by)\s+([A-Z][A-Za-z .]{2,40}?)(?:\s+(?:on|via|UPI|ref|vpa)\b|[.,]|$)/);
  return from ? from[1].trim() : null;
}

export function stableId(parts: string[]): string {
  let h1 = 0x811c9dc5, h2 = 0x01000193;
  const s = parts.join("|");
  for (let i = 0; i < s.length; i++) {
    h1 = Math.imul(h1 ^ s.charCodeAt(i), 16777619) >>> 0;
    h2 = Math.imul(h2 ^ s.charCodeAt(i), 2246822519) >>> 0;
  }
  return "st_" + h1.toString(16).padStart(8, "0") + h2.toString(16).padStart(8, "0");
}

export type RawEmail = { id: string; from?: string | null; subject?: string | null; date?: string | null; text?: string | null };

export function parseBankEmail(e: RawEmail): { row: EvidenceRow } | { skip: string } {
  if (!e.id) return { skip: "No message id" };
  const text = `${e.subject ?? ""}\n${e.text ?? ""}`.slice(0, 20000);
  const credit = /\b(credited|received|deposited|has been added|payment (?:of .* )?successful|successfully received|settled)\b/i.test(text);
  const debit = /\b(debited|withdrawn|spent|paid to|deducted)\b/i.test(text);
  if (!credit || (debit && !/\bcredited\b/i.test(text))) return { skip: "Not a money-received message" };
  const amt = text.match(/(?:₹|\bRs\.?|\bINR)\s*([\d,]+(?:\.\d{1,2})?)/i);
  const amount = amt ? parseAmount(amt[1]) : null;
  if (!amount) return { skip: "No amount found" };
  const reference = findReference(text);
  const txn_date = parseIndianDate(text) ?? istDate(e.date);
  if (!txn_date) return { skip: "No date found" };
  return {
    row: {
      external_id: e.id.slice(0, 200),
      txn_date,
      amount,
      reference,
      channel: channelOf(text),
      payer: payerOf(text),
      sender: e.from?.slice(0, 200) ?? null,
      subject: e.subject?.slice(0, 200) ?? null,
      received_at: e.date && !Number.isNaN(Date.parse(e.date)) ? new Date(e.date).toISOString() : null,
      excerpt: maskText((e.text ?? "").slice(0, 600), reference).slice(0, 240) || null,
    },
  };
}

// ---------- Bank statements ----------
function splitLine(line: string, sep: string): string[] {
  if (sep === "\t") return line.split("\t").map((c) => c.trim());
  const out: string[] = [];
  let cur = "", q = false;
  for (let i = 0; i < line.length; i++) {
    const ch = line[i];
    if (ch === '"') { if (q && line[i + 1] === '"') { cur += '"'; i++; } else q = !q; }
    else if (ch === sep && !q) { out.push(cur.trim()); cur = ""; }
    else cur += ch;
  }
  out.push(cur.trim());
  return out;
}

const COLS = {
  date: /^(txn\.?\s*|transaction\s*|value\s*)?date$|^date$/i,
  narration: /narration|description|particulars|remarks|details/i,
  credit: /^(credit|deposit)(\s*amount|\s*amt\.?)?(\s*\(inr\))?$|^cr$|deposits?/i,
  debit: /^(debit|withdrawal)(\s*amount|\s*amt\.?)?(\s*\(inr\))?$|^dr$|withdrawals?/i,
  ref: /ref|chq|cheque|utr/i,
  amount: /^amount(\s*\(inr\))?$/i,
  type: /^(dr\s*\/\s*cr|cr\s*\/\s*dr|type)$/i,
};

export function parseBankStatement(text: string): { rows: EvidenceRow[]; skipped: number; error?: string } {
  const lines = text.replace(/\r/g, "").split("\n").filter((l) => l.trim());
  if (!lines.length) return { rows: [], skipped: 0, error: "The statement is empty." };
  const sep = lines.some((l) => l.includes("\t")) ? "\t" : ",";
  // Banks put a few lines of account details above the table: find the header row
  const hIdx = lines.findIndex((l) => {
    const c = splitLine(l, sep);
    return c.some((x) => COLS.date.test(x)) && c.some((x) => COLS.credit.test(x) || COLS.amount.test(x));
  });
  if (hIdx < 0) return { rows: [], skipped: 0, error: "Could not find the header row (needs a Date column and a Credit / Deposit column)." };
  const h = splitLine(lines[hIdx], sep);
  const idx = (re: RegExp) => h.findIndex((x) => re.test(x));
  const iDate = idx(COLS.date), iNarr = idx(COLS.narration), iCr = idx(COLS.credit), iDr = idx(COLS.debit);
  const iRef = h.findIndex((x, i) => i !== iNarr && COLS.ref.test(x));
  const iAmt = iCr < 0 ? idx(COLS.amount) : -1, iType = idx(COLS.type);
  const rows: EvidenceRow[] = [];
  let skipped = 0;
  for (const line of lines.slice(hIdx + 1)) {
    const c = splitLine(line, sep);
    const date = parseIndianDate(c[iDate] ?? "");
    let amount: number | null = null;
    if (iCr >= 0) amount = parseAmount(c[iCr] ?? "");
    else if (iAmt >= 0 && iType >= 0 && /^c/i.test(c[iType] ?? "")) amount = parseAmount(c[iAmt] ?? "");
    if (!date || !amount || (iDr >= 0 && iCr >= 0 && parseAmount(c[iDr] ?? "") && !parseAmount(c[iCr] ?? ""))) { skipped++; continue; }
    const narr = iNarr >= 0 ? c[iNarr] ?? "" : "";
    const refCell = iRef >= 0 ? (c[iRef] ?? "").replace(/^0+$/, "") : "";
    const reference = findReference(narr) ?? (refCell && /\d{6,}/.test(refCell) ? refCell.replace(/[^A-Za-z0-9]/g, "").toUpperCase() : null);
    rows.push({
      external_id: stableId([date, String(amount), reference ?? "", narr, refCell]),
      txn_date: date,
      amount,
      reference,
      channel: channelOf(narr),
      payer: payerOf(narr),
      excerpt: maskText(narr, reference).slice(0, 160) || null,
    });
  }
  if (!rows.length) return { rows, skipped, error: "No credit lines found in the statement." };
  return { rows, skipped };
}
