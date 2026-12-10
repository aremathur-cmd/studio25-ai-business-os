import type { AppRole } from "@/lib/auth/context";

/**
 * The ten business operating systems from the blueprint (section 3) and
 * every page under them (section 17). Navigation, page access and the
 * "planned" screens are all driven from this one registry.
 */

export type ModuleStatus = "live" | "partial" | "planned";

export type ModulePage = {
  href: string;
  label: string;
  roles: AppRole[];
  status: ModuleStatus;
  milestone: number;
  summary: string;
  features?: string[];
};

export type OperatingSystem = {
  code: string;
  name: string;
  scope: string;
  pages: ModulePage[];
};

export const MILESTONES: Record<number, string> = {
  1: "Foundation",
  2: "Salon operations",
  3: "Inventory and financial control",
  4: "HR and payroll",
  5: "Accounting and CRM",
  6: "Marketing and intelligence",
  7: "Training and MIRA",
  8: "Validation and rollout",
  9: "Sales A · CRM foundation",
  10: "Sales B · appointments and follow-up engine",
  11: "Sales C · digital asset library",
  12: "Sales D · MIRA voice receptionist",
  13: "Sales E · WhatsApp",
  14: "Sales F · conversion analytics",
};

const ALL: AppRole[] = ["owner", "manager", "employee", "accountant", "receptionist"];
const OPS: AppRole[] = ["owner", "manager"];
const DESK: AppRole[] = ["owner", "manager", "receptionist"];

export const OPERATING_SYSTEMS: OperatingSystem[] = [
  {
    code: "OS 01",
    name: "Salon Operations",
    scope: "Appointments, digital salon floor, employee service logging, billing and day-end closing",
    pages: [
      { href: "/employee/dashboard", label: "My day", roles: ["employee", "receptionist"], status: "live", milestone: 2,
        summary: "Today's and this month's services and business." },
      { href: "/employee/service-entry", label: "Log a service", roles: ["employee"], status: "live", milestone: 2,
        summary: "Record a completed service and the products used, for manager approval." },
      { href: "/manager/dashboard", label: "Branch dashboard", roles: OPS, status: "live", milestone: 2,
        summary: "Today's branch performance, team and pending work." },
      { href: "/manager/salon-floor", label: "Salon floor", roles: OPS, status: "live", milestone: 2,
        summary: "Check customers in, see who is in the salon and what has been done.",
        features: ["Appointment booking and chair allocation follow in Milestone 5 with the CRM"] },
      { href: "/manager/approvals", label: "Service approvals", roles: OPS, status: "live", milestone: 2,
        summary: "Approve service charges and discounts." },
      { href: "/manager/billing", label: "Billing & payments", roles: OPS, status: "live", milestone: 2,
        summary: "Consolidated invoices, cash / UPI / card payments, verification." },
      { href: "/manager/day-end", label: "Day-end", roles: OPS, status: "live", milestone: 2,
        summary: "Reconcile the day and submit it for owner approval." },
    ],
  },
  {
    code: "OS 02",
    name: "Financial Control",
    scope: "Accounting, payment verification, bank reconciliation, expenses and audit controls",
    pages: [
      { href: "/owner/finance", label: "Finance & day-end approvals", roles: ["owner"], status: "live", milestone: 2,
        summary: "Approve and lock day-ends; collections and payment verification." },
      { href: "/owner/profitability", label: "Service profitability", roles: ["owner"], status: "live", milestone: 3,
        summary: "Direct contribution by service, category, branch, employee, customer and month, and the bridge to business profit." },
      { href: "/accountant/dashboard", label: "Finance overview", roles: ["accountant"], status: "live", milestone: 2,
        summary: "Read-only revenue and collections by branch." },
      { href: "/owner/finance/payment-matching", label: "Payment matching", roles: ["owner", "accountant"], status: "live", milestone: 5,
        summary: "Match bank and gateway emails and bank statement lines to recorded UPI and card payments.",
        features: [
          "Dedicated Gmail inbox read by n8n with read-only permission; only amount, UTR / RRN, date and payer are kept",
          "Match on exact UTR / RRN, exact amount, a date window and a trusted sender",
          "pending → email matched → verified → bank reconciled (statement import), or exception",
          "Gmail is supporting evidence, not proof of settlement: verifying stays a deliberate click",
        ] },
      { href: "/owner/finance/ledgers", label: "Accounting ledgers", roles: ["owner", "accountant"], status: "live", milestone: 5,
        summary: "Double-entry books posted from locked day-ends, purchases, payroll and ad spend.",
        features: [
          "Sales, GST, cash, UPI / card, bank, stock, supplier, payroll and expense accounts",
          "Trial balance, account ledger, branch-wise P&L, balance sheet and cash flow",
          "Expenses and journal entries, reversals, book lock, CSV export for Tally / Zoho",
          "Rules to be reviewed by your accountant; memberships and GST input credit follow",
        ] },
    ],
  },
  {
    code: "OS 03",
    name: "Supply Chain",
    scope: "Inventory, service consumption, procurement, suppliers and stock transfers",
    pages: [
      { href: "/owner/inventory", label: "Inventory command centre", roles: ["owner"], status: "live", milestone: 3,
        summary: "Stock value by branch, consumption, low stock, expiry, wastage, variance, profitability and recommendations." },
      { href: "/manager/inventory", label: "Inventory", roles: OPS, status: "live", milestone: 3,
        summary: "Branch stock, receiving, transfers, wastage, retail sales, physical counts, consumption variance and the stock ledger.",
        features: [
          "Product master with SKU, barcode, brand, purchase and consumption units, batch and expiry",
          "Weighted-average valuation; immutable stock ledger that reconciles opening to closing",
          "Consumption recorded when the service is logged, independent of payment",
        ] },
      { href: "/owner/procurement", label: "Procurement", roles: ["owner"], status: "live", milestone: 3,
        summary: "Approvals, purchase orders, goods receipts, supplier invoices, price comparison and spend." },
      { href: "/owner/inventory/bom", label: "Bills of materials", roles: ["owner"], status: "live", milestone: 3,
        summary: "Standard product use per service, by hair length and complexity." },
    ],
  },
  {
    code: "OS 04",
    name: "People",
    scope: "Employee management, attendance, leave, payroll and incentives",
    pages: [
      { href: "/employee/attendance", label: "Attendance & leave", roles: ["employee", "receptionist", "manager"], status: "live", milestone: 4,
        summary: "Clock in and out, see your month, ask for leave and check your balance." },
      { href: "/employee/incentives", label: "My earnings", roles: ["employee", "receptionist", "manager"], status: "live", milestone: 4,
        summary: "Provisional incentives from approved, paid and verified services, and your payslips.",
        features: ["Employees see only their own earnings", "Late verifications count in the next month; voided invoices reverse"] },
      { href: "/manager/attendance", label: "Team attendance", roles: OPS, status: "live", milestone: 4,
        summary: "Mark the day, month register, leave approvals and the branch payroll check." },
      { href: "/owner/payroll", label: "Payroll", roles: ["owner", "accountant"], status: "live", milestone: 4,
        summary: "Monthly payroll runs, incentive schemes (slabs or flat per role), salaries, advances and settings.",
        features: [
          "Attendance → payroll engine → branch check → accountant verification → owner approval → paid",
          "Payslips, salary register, bank payment file and the accounting entry",
          "Policies versioned by effective date; approved months are locked",
        ] },
    ],
  },
  {
    code: "OS 11",
    name: "Sales & Customer Engagement",
    scope: "Lead capture, conversion pipeline, MIRA receptionist, follow-ups, appointments, WhatsApp and attribution",
    pages: [
      { href: "/sales", label: "Sales Command Centre", roles: DESK, status: "live", milestone: 9,
        summary: "Enquiries, response, funnel, paid conversions, revenue by source, branch and campaign, lost reasons." },
      { href: "/sales/leads", label: "Lead Inbox", roles: DESK, status: "live", milestone: 9,
        summary: "Every enquiry with priority, owner and next action; new walk-in and phone enquiries." },
      { href: "/sales/pipeline", label: "Lead Pipeline", roles: DESK, status: "live", milestone: 9,
        summary: "Drag-and-drop board from new enquiry to paid business." },
      { href: "/sales/followups", label: "Follow-up Calendar", roles: DESK, status: "live", milestone: 9,
        summary: "Overdue, today's and upcoming follow-ups and callbacks." },
      { href: "/sales/appointments", label: "Appointment Management", roles: DESK, status: "live", milestone: 10,
        summary: "Book, confirm, reschedule and cancel with chair, staff and skill availability.",
        features: ["Availability from opening hours, attendance, skills, service duration, chairs and rooms",
          "Transactional booking that cannot double-book; unique booking reference",
          "Confirmation and reminder messages with address and map link (WhatsApp inbox)", "Optional Google Calendar for staff"] },
      { href: "/sales/missed-calls", label: "Missed Calls", roles: DESK, status: "live", milestone: 10,
        summary: "Missed-call recovery: lead creation, callback eligibility and escalation.",
        features: ["Duplicate missed-call events never trigger repeated calls", "AI callback or receptionist task within permitted hours"] },
      { href: "/sales/receptionist", label: "AI Receptionist", roles: OPS, status: "live", milestone: 12,
        summary: "MIRA voice agent on ElevenLabs with Exotel telephony, in English, Hindi and Hinglish.",
        features: ["Secure server tools for prices, offers, branches, availability and booking", "Never invents prices, offers or availability",
          "Transfers to staff; escalates bridal, premium and complaints", "Structured post-call summaries"] },
      { href: "/sales/calls", label: "Incoming & Outgoing Calls", roles: DESK, status: "live", milestone: 12,
        summary: "Call log with summaries; recordings only with consent." },
      { href: "/sales/whatsapp", label: "WhatsApp Conversations", roles: DESK, status: "live", milestone: 13,
        summary: "Shared WhatsApp inbox with owner-approved templates, booking confirmations and reminders; provider connects through n8n.",
        features: ["Opt-in, approved templates and the 24-hour service window respected", "STOP / band karo withdraws consent instantly",
          "Delivery and read status, failure monitoring", "Demo mode: saved, never sent, until the owner goes live"] },
      { href: "/sales/assets", label: "Assets & Branch Info", roles: DESK, status: "live", milestone: 11,
        summary: "Approved portfolios, reels, brochures, price lists and offers with validity dates, plus each branch's address, map and contacts.",
        features: ["Expired and unapproved assets are never shared", "No fabricated links: official URLs entered by you"] },
      { href: "/sales/retention", label: "Customer Retention", roles: DESK, status: "live", milestone: 14,
        summary: "Who is due for their next visit, revisit reminders with consent, next-day thank-you and review requests, repeat rate and returning revenue.",
        features: ["Revisit reminders only with marketing opt-in, once per visit", "Usual gap per service set by the owner",
          "Lifetime value of campaign customers in attribution"] },
      { href: "/sales/attribution", label: "Campaign Attribution & Analytics", roles: ["owner", "accountant"], status: "live", milestone: 14,
        summary: "Cost per lead and per customer, ROAS by campaign, source and branch, refund-adjusted revenue, weekly trend and CSV export.",
        features: ["Daily ad spend entered or pasted from ad-platform reports", "Only paid, verified invoices count as conversions",
          "Lead-level export without names or phone numbers"] },
      { href: "/sales/settings", label: "Communication Settings", roles: OPS, status: "live", milestone: 9,
        summary: "Live-communication safety switches (off), calling hours, contact limits." },
    ],
  },
  {
    code: "OS 05",
    name: "Customer Experience",
    scope: "Customer passport, CRM, memberships, loyalty and feedback",
    pages: [
      { href: "/owner/customers", label: "Customers & memberships", roles: ["owner"], status: "live", milestone: 5,
        summary: "Membership money owed, sales and use this month, memberships about to expire, top customers.",
        features: [
          "Memberships: Beginner ₹1,000→₹1,100 · Silver ₹3,000→₹3,600 · Pro ₹5,000→₹6,500 · Gold ₹10,000→₹15,000 · VIP ₹25,000→₹50,000",
          "Sold at the desk by cash, UPI or card; used at any branch; expiry and bonus value booked correctly in the ledgers",
          "Chemical services (colour, smoothening / keratin / botox, bond repair) only from VIP",
          "Expiring-soon list for reminder calls",
        ] },
      { href: "/manager/customers", label: "Customer desk", roles: ["owner", "manager", "receptionist"], status: "live", milestone: 5,
        summary: "Look up a customer, see their history and balances, sell a membership, add notes.",
        features: [
          "Search by mobile, name or code",
          "Visits, favourite services and stylists, bills due, WhatsApp consent",
          "Membership balances across branches; sell with cash, UPI (UTR) or card (RRN)",
          "Preference and consultation notes",
        ] },
    ],
  },
  {
    code: "OS 06",
    name: "Growth & Marketing",
    scope: "Campaign creation, content calendar, Meta, Google and website enquiries",
    pages: [
      { href: "/owner/marketing", label: "Marketing", roles: ["owner"], status: "live", milestone: 6,
        summary: "Campaign plans and a content calendar with owner approval; results from attribution.",
        features: [
          "Campaigns: draft → owner approval → live → completed; any change goes back to draft",
          "Content calendar for Instagram, Facebook, Google Business, WhatsApp status, YouTube and website",
          "Owner-run: plan, approve and record each post; publishing stays manual with the live link recorded",
          "Spend, leads, customers and ROAS per campaign from Attribution",
        ] },
    ],
  },
  {
    code: "OS 07",
    name: "Market Intelligence",
    scope: "Competitor monitoring, public offers, local SEO and market opportunities",
    pages: [
      { href: "/owner/competitors", label: "Competitors", roles: ["owner"], status: "live", milestone: 6,
        summary: "Nearby salons, their public offers and prices against ours, each with its source and date.",
        features: [
          "Watchlist per branch with research links (Google Maps, Instagram, Meta and Google ad libraries)",
          "Observations need a public link and a date; claims about private revenue, profit or budgets are refused",
          "Price check: our list price against the latest prices seen nearby",
          "Owner marks each move as acted on or ignored",
        ] },
    ],
  },
  {
    code: "OS 08",
    name: "Learning",
    scope: "Training academy, quizzes, skill assessments and career pathways",
    pages: [
      { href: "/employee/training", label: "Training academy", roles: ALL, status: "partial", milestone: 7,
        summary: "Course catalogue is loaded. Enrolment, progress and assessments come in Milestone 7.",
        features: [
          "Hair, beauty, makeup, nails, lashes, Ayurveda, reception, management, sales",
          "Videos, quizzes, practical assignments, manager evaluations",
          "MIRA recommends training from skill gaps, with manager review",
        ] },
    ],
  },
  {
    code: "OS 09",
    name: "Business Intelligence",
    scope: "Dashboards, profitability, targets, forecasting and expansion planning",
    pages: [
      { href: "/owner/dashboard", label: "Command centre", roles: ["owner"], status: "live", milestone: 2,
        summary: "Consolidated performance across all branches." },
      { href: "/owner/branches", label: "Branches", roles: ["owner"], status: "live", milestone: 2,
        summary: "Branch-by-branch revenue, collections and payroll ratio." },
    ],
  },
  {
    code: "OS 10",
    name: "Administration & AI",
    scope: "Master data, user permissions, MIRA, integrations and technology cost monitoring",
    pages: [
      { href: "/owner/settings", label: "Settings & master data", roles: ["owner"], status: "partial", milestone: 8,
        summary: "Branches, services, designations and users. Editing and integrations follow.",
        features: ["Edit master data with audit trail", "Integration settings and technology cost monitoring"] },
      { href: "/owner/mira", label: "MIRA assistant", roles: ["owner"], status: "planned", milestone: 7,
        summary: "Conversational assistant in English, Hindi and Hinglish.",
        features: [
          "One orchestrating agent with role-restricted tools",
          "Never invents figures; separates actual, simulated, estimated and recommended",
          "Prepares actions for human approval; never approves payments or payroll itself",
          "ElevenLabs voice",
        ] },
    ],
  },
];

export function findPage(href: string): { os: OperatingSystem; page: ModulePage } | undefined {
  for (const os of OPERATING_SYSTEMS) {
    const page = os.pages.find((p) => p.href === href);
    if (page) return { os, page };
  }
  return undefined;
}

/** Navigation groups for a role: only the OS areas and pages that role may open. */
export function navFor(role: AppRole) {
  return OPERATING_SYSTEMS.map((os) => ({
    code: os.code,
    name: os.name,
    pages: os.pages
      .filter((p) => p.roles.includes(role))
      .map(({ href, label, status, milestone }) => ({ href, label, status, milestone })),
  })).filter((g) => g.pages.length > 0);
}
