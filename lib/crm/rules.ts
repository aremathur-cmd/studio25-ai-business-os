import { z } from "zod";

/** Pure CRM rules shared by server code and unit tests. */

export const PIPELINE = [
  "new", "contact_attempted", "contacted", "qualified", "info_shared", "consultation_proposed",
  "appointment_booked", "appointment_confirmed", "visited", "service_completed", "converted",
] as const;
export const SIDE_STATUSES = [
  "callback_requested", "followup_pending", "unreachable", "appointment_cancelled", "no_show", "negotiation",
  "lost", "not_interested", "opted_out",
] as const;
export const CLOSED = ["converted", "lost", "not_interested", "opted_out"] as const;

export const STAGE_LABEL: Record<string, string> = {
  new: "New enquiry", contact_attempted: "Contact attempted", contacted: "Contacted", qualified: "Qualified",
  info_shared: "Information shared", consultation_proposed: "Consultation proposed", appointment_booked: "Appointment booked",
  appointment_confirmed: "Appointment confirmed", visited: "Customer visited", service_completed: "Service completed",
  converted: "Paid business", callback_requested: "Callback requested", followup_pending: "Follow-up pending",
  unreachable: "Unreachable", appointment_cancelled: "Appointment cancelled", no_show: "No-show", negotiation: "Negotiation",
  lost: "Lost", not_interested: "Not interested", opted_out: "Opted out",
};

/** Kanban columns: the pipeline, with side statuses grouped where they belong. */
export const BOARD: { key: string; label: string; stages: string[] }[] = [
  { key: "new", label: "New", stages: ["new"] },
  { key: "reach", label: "Reaching out", stages: ["contact_attempted", "unreachable", "callback_requested"] },
  { key: "talking", label: "Talking", stages: ["contacted", "qualified", "followup_pending", "negotiation"] },
  { key: "info", label: "Info & consultation", stages: ["info_shared", "consultation_proposed"] },
  { key: "booked", label: "Booked", stages: ["appointment_booked", "appointment_confirmed", "appointment_cancelled", "no_show"] },
  { key: "visit", label: "Visited", stages: ["visited", "service_completed"] },
  { key: "won", label: "Paid business", stages: ["converted"] },
  { key: "closed", label: "Closed", stages: ["lost", "not_interested", "opted_out"] },
];
/** The stage a card lands in when dropped on a column. */
export const DROP_STAGE: Record<string, string> = {
  new: "new", reach: "contact_attempted", talking: "contacted", info: "info_shared", booked: "appointment_booked", visit: "visited",
};

export const isOpen = (stage: string) => !(CLOSED as readonly string[]).includes(stage);

/** Indian mobile number to 10 digits, or null. */
export function normalisePhone(raw: string | null | undefined): string | null {
  const d = String(raw ?? "").replace(/\D/g, "");
  const last = d.slice(-10);
  return d.length >= 10 && /^[6-9]\d{9}$/.test(last) ? last : null;
}

export const leadInput = z.object({
  full_name: z.string().trim().min(1, "Enter the customer's name.").max(120),
  phone: z.string().transform((v, ctx) => {
    const n = normalisePhone(v);
    if (!n) ctx.addIssue({ code: z.ZodIssueCode.custom, message: "Enter a valid 10-digit mobile number." });
    return n ?? "";
  }),
  email: z.string().trim().email("Check the email.").max(120).optional().or(z.literal("").transform(() => undefined)),
  language: z.enum(["english", "hindi", "hinglish"]).default("hinglish"),
  branch_id: z.string().uuid().optional(),
  source_code: z.string().min(2).max(30),
  campaign_id: z.string().uuid().optional(),
  service_category: z.string().max(20).optional(),
  service_interest: z.string().trim().max(200).optional(),
  budget: z.coerce.number().min(0).max(10_000_000).optional(),
  est_value: z.coerce.number().min(0).max(10_000_000).optional(),
  preferred_at: z.string().max(40).optional(),
  note: z.string().trim().max(1000).optional(),
  client_key: z.string().min(8).max(120).optional(),
});

/** Parses pasted lines: campaign code, date (YYYY-MM-DD), amount, clicks?, impressions? — comma or tab separated.
 *  A header row is skipped; `offset` turns a data-row number back into the pasted line number. */
export function parseSpendCsv(text: string): { rows: Record<string, string>[]; offset: number; error?: string } {
  const lines = text.split(/\r?\n/).map((l) => l.trim()).filter(Boolean);
  if (lines.length === 0) return { rows: [], offset: 0, error: "Paste at least one line." };
  if (lines.length > 1001) return { rows: [], offset: 0, error: "Paste at most 1,000 lines at a time." };
  const split = (l: string) => l.split(l.includes("\t") ? "\t" : ",").map((c) => c.trim().replace(/^"(.*)"$/, "$1"));
  const header = /campaign|code/i.test(split(lines[0])[0] ?? "");
  const rows = (header ? lines.slice(1) : lines).map((l) => {
    const [campaign = "", date = "", amount = "", clicks = "", impressions = ""] = split(l);
    return { campaign, date, amount: amount.replace(/[₹\s]/g, ""), clicks, impressions };
  });
  return { rows, offset: header ? 1 : 0 };
}
