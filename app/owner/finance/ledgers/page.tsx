import Link from "next/link";
import { AppShell } from "@/components/ui/AppShell";
import { StatCard } from "@/components/ui/StatCard";
import { ActionForm, SubmitButton } from "@/components/forms/ActionForm";
import { requireRole } from "@/lib/auth/context";
import { createClient } from "@/lib/supabase/server";
import { formatBusinessDate, formatDate, formatINR, istDate, istMonthStart } from "@/lib/format";
import {
  addAccountAction, lockBooksAction, manualJournalAction, postLedgersAction, recordExpenseAction, reverseJournalAction,
} from "@/lib/accounting/actions";

export const dynamic = "force-dynamic";

type Account = { id: string; code: string; name: string; type: string; grp: string | null; active: boolean };
type Status = { unposted_day_ends: number; unposted_receipts: number; days_awaiting_approval: number; entries: number;
  last_posted_at: string | null; books_locked_until: string | null; unbalanced_entries: number };
type PLRow = { code: string; name: string; type: string; grp: string | null; amount: number; by_branch: Record<string, number> };
type PL = { rows: PLRow[]; income: number; direct_costs: number; gross_profit: number; operating_costs: number; net_profit: number };
type BS = { rows: { code: string; name: string; type: string; amount: number }[]; profit_to_date: number; assets: number; liabilities: number; equity: number; difference: number };
type CF = { opening: number; closing: number; money_in: number; money_out: number; rows: { category: string; amount: number }[] };
type TB = { rows: { account_id: string; code: string; name: string; type: string; opening: number; debit: number; credit: number; closing: number }[];
  total_debit: number; total_credit: number; closing_debit: number; closing_credit: number };
type GL = { account: { code: string; name: string; type: string }; opening: number; closing: number;
  lines: { entry_no: string; date: string; narration: string; memo: string | null; branch: string | null; debit: number; credit: number; balance: number }[] };
type Entry = { id: string; entry_no: string; entry_date: string; source_type: string; narration: string; total: number; reversed_by: string | null; reverses: string | null;
  branches: { name: string } | null;
  journal_lines: { debit: number; credit: number; memo: string | null; accounts: { code: string; name: string } | null; branches: { code: string } | null }[] };

const DATE = /^\d{4}-\d{2}-\d{2}$/;
const TABS = [["pl", "Profit & loss"], ["bs", "Balance sheet"], ["cf", "Cash flow"], ["tb", "Trial balance"], ["gl", "Account ledger"],
  ["journal", "Journal"], ["entry", "Record"], ["settings", "Settings"]] as const;
const SOURCE: Record<string, string> = { day_end: "Day-end", opening_stock: "Opening stock", goods_receipt: "Goods received", supplier_payment: "Supplier paid",
  payroll: "Payroll", payroll_paid: "Salaries paid", salary_advance: "Advance", ad_spend: "Ad spend", manual: "Manual", reversal: "Reversal" };
const TYPE_LABEL: Record<string, string> = { asset: "Assets", liability: "Liabilities", equity: "Owner's equity" };

function fyStart(ymd: string, back = 0) {
  const [y, m] = ymd.split("-").map(Number);
  return `${(m >= 4 ? y : y - 1) - back}-04-01`;
}
const signed = (n: number) => (n < 0 ? `(${formatINR(-n)})` : formatINR(n));

export default async function LedgersPage({ searchParams }: {
  searchParams: Promise<{ tab?: string; from?: string; to?: string; branch?: string; account?: string; src?: string }>;
}) {
  const ctx = await requireRole("owner", "accountant");
  const owner = ctx.role === "owner";
  const q = await searchParams;
  const tab = (TABS.find(([k]) => k === q.tab)?.[0] ?? "pl") as (typeof TABS)[number][0];
  const today = istDate();
  const from = q.from && DATE.test(q.from) ? q.from : istMonthStart();
  const to = q.to && DATE.test(q.to) && q.to >= from ? q.to : today;
  const branch = ctx.branches.find((b) => b.code === q.branch);
  const bid = branch?.id ?? null;
  const sb = await createClient();

  const [{ data: st, error }, { data: accs }] = await Promise.all([
    sb.rpc("ledger_status"),
    sb.from("accounts").select("id, code, name, type, grp, active").order("code"),
  ]);
  const status = st as Status | null;
  const accounts = (accs ?? []) as Account[];
  const accountId = accounts.find((a) => a.id === q.account || a.code === q.account)?.id ?? accounts.find((a) => a.code === "1030")?.id;

  let pl: PL | null = null, bs: BS | null = null, cf: CF | null = null, tb: TB | null = null, gl: GL | null = null;
  let entries: Entry[] = [];
  let rpcError: string | null = null;
  const run = async <T,>(fn: string, args: Record<string, unknown>) => {
    const { data, error: e } = await sb.rpc(fn, args);
    if (e) rpcError = e.message;
    return data as T | null;
  };
  if (tab === "pl") pl = await run<PL>("profit_and_loss", { p_from: from, p_to: to, p_branch: bid });
  if (tab === "bs") bs = await run<BS>("balance_sheet", { p_as_of: to, p_branch: bid });
  if (tab === "cf") cf = await run<CF>("cash_flow", { p_from: from, p_to: to, p_branch: bid });
  if (tab === "tb") tb = await run<TB>("trial_balance", { p_from: from, p_to: to, p_branch: bid });
  if (tab === "gl" && accountId) gl = await run<GL>("account_ledger", { p_account: accountId, p_from: from, p_to: to, p_branch: bid });
  if (tab === "journal") {
    let jq = sb.from("journal_entries")
      .select("id, entry_no, entry_date, source_type, narration, total, reversed_by, reverses, branches(name), journal_lines(debit, credit, memo, accounts(code, name), branches(code))")
      .gte("entry_date", from).lte("entry_date", to).order("entry_date", { ascending: false }).order("entry_no", { ascending: false }).limit(150);
    if (q.src && SOURCE[q.src]) jq = jq.eq("source_type", q.src);
    if (bid) jq = jq.eq("branch_id", bid);
    const { data } = await jq;
    entries = (data ?? []) as unknown as Entry[];
  }

  const params = (extra: Record<string, string | undefined>) => {
    const p = new URLSearchParams();
    const all = { tab, from: q.from ? from : undefined, to: q.to ? to : undefined, branch: branch?.code, account: q.account, src: q.src, ...extra };
    for (const [k, v] of Object.entries(all)) if (v && !(k === "tab" && v === "pl")) p.set(k, v);
    const s = p.toString();
    return `/owner/finance/ledgers${s ? `?${s}` : ""}`;
  };
  const periods: [string, string, string][] = [
    ["This month", istMonthStart(), today],
    ["Last month", istMonthStart(-1), new Date(Date.parse(istMonthStart()) - 86400000).toISOString().slice(0, 10)],
    ["This year (Apr–)", fyStart(today), today],
    ["Last year", fyStart(today, 1), `${Number(fyStart(today).slice(0, 4))}-03-31`],
  ];
  const expenseAccts = accounts.filter((a) => a.type === "expense" && a.active);
  const pending = (status?.unposted_day_ends ?? 0) + (status?.unposted_receipts ?? 0);

  return (
    <AppShell ctx={ctx} title="Accounting ledgers" subtitle="OS 02 · Financial Control · double-entry books from locked day-ends · demo figures">
      {(error || rpcError) && <p className="card mb-4 p-4 text-sm text-rose">{error?.message ?? rpcError}</p>}
      {status && (
        <section className="mb-4 flex flex-wrap items-center gap-3 rounded-2xl bg-white/60 px-4 py-3 text-xs">
          <span>{status.entries} entries · last automatic posting {status.last_posted_at ? formatDate(status.last_posted_at) : "never"}</span>
          {status.days_awaiting_approval > 0 && <span className="text-[#7a6440]">{status.days_awaiting_approval} day-ends waiting for approval (not in the books yet)</span>}
          {status.books_locked_until && <span>Books locked up to {formatBusinessDate(status.books_locked_until)}</span>}
          {status.unbalanced_entries > 0 && <span className="text-rose">{status.unbalanced_entries} entries do not balance — tell support</span>}
          <ActionForm action={postLedgersAction} className="ml-auto">
            <SubmitButton className={pending ? "btn-primary text-xs" : "btn border border-black/10 text-xs"}>
              {pending ? `Post ${pending} new record${pending === 1 ? "" : "s"}` : "Post now"}
            </SubmitButton>
          </ActionForm>
        </section>
      )}

      <div className="mb-3 flex flex-wrap gap-2">
        {TABS.map(([k, l]) => (
          <Link scroll={false} key={k} href={params({ tab: k })}
            className={`rounded-full px-3 py-1.5 text-sm ${tab === k ? "bg-charcoal text-white" : "border border-black/10"}`}>{l}</Link>
        ))}
      </div>

      {!["entry", "settings"].includes(tab) && (
        <form className="mb-4 flex flex-wrap items-end gap-2 text-xs" action="/owner/finance/ledgers">
          {tab !== "pl" && <input type="hidden" name="tab" value={tab} />}
          {tab === "gl" && accountId && <input type="hidden" name="account" value={q.account ?? ""} />}
          {periods.map(([l, f, t]) => (
            <Link scroll={false} key={l} href={params({ from: f, to: t })}
              className={`rounded-full px-2.5 py-1 ${from === f && to === t ? "bg-charcoal text-white" : "border border-black/10"}`}>{l}</Link>
          ))}
          {tab !== "bs" && <label>From <input type="date" name="from" defaultValue={from} className="field w-auto py-1 text-xs" /></label>}
          <label>{tab === "bs" ? "As on" : "To"} <input type="date" name="to" defaultValue={to} className="field w-auto py-1 text-xs" /></label>
          <select name="branch" defaultValue={branch?.code ?? ""} className="field w-auto py-1 text-xs">
            <option value="">All branches</option>
            {ctx.branches.map((b) => <option key={b.id} value={b.code}>{b.name}</option>)}
          </select>
          <button className="btn border border-black/10 text-xs">Show</button>
          {tab === "tb" && <a className="ml-auto underline" href={`/owner/finance/ledgers/export?kind=tb&from=${from}&to=${to}${branch ? `&branch=${branch.code}` : ""}`}>Download CSV</a>}
          {tab === "journal" && <a className="ml-auto underline" href={`/owner/finance/ledgers/export?kind=journal&from=${from}&to=${to}${branch ? `&branch=${branch.code}` : ""}`}>Download CSV (for Tally / Zoho)</a>}
        </form>
      )}

      {tab === "pl" && pl && (
        <>
          <section className="mb-4 grid grid-cols-2 gap-3 lg:grid-cols-4">
            <StatCard label="Sales (excl. GST)" value={formatINR(pl.income)} />
            <StatCard label="Gross profit" value={formatINR(pl.gross_profit)} hint={pl.income ? `${Math.round((pl.gross_profit / pl.income) * 100)}% after products used` : undefined} />
            <StatCard label="Running costs" value={formatINR(pl.operating_costs)} />
            <StatCard label="Net profit" value={signed(pl.net_profit)} tone={pl.net_profit >= 0 ? "emerald" : "gold"} hint={pl.income ? `${Math.round((pl.net_profit / pl.income) * 100)}% of sales` : undefined} />
          </section>
          <PLTable pl={pl} branches={branch ? [] : ctx.branches.map((b) => b.code)} />
          <p className="mt-2 text-xs text-charcoal/50">Rent, electricity and other running costs appear once recorded under <Link className="underline" href={params({ tab: "entry" })}>Record</Link>. Prices include {`GST`}, which is moved to GST payable.</p>
        </>
      )}

      {tab === "bs" && bs && (
        <section className="grid gap-4 lg:grid-cols-2">
          {(["asset", "liability", "equity"] as const).map((t) => {
            const rows = bs!.rows.filter((r) => r.type === t);
            return (
              <div key={t} className={`card p-5 ${t === "asset" ? "lg:row-span-2" : ""}`}>
                <h2 className="mb-2 font-semibold">{TYPE_LABEL[t]}</h2>
                <table className="w-full text-sm"><tbody>
                  {rows.map((r) => <tr key={r.code} className="border-t border-black/5"><td className="py-1.5">{r.name}</td><td className="text-right">{signed(r.amount)}</td></tr>)}
                  {t === "equity" && <tr className="border-t border-black/5"><td className="py-1.5">Profit to date</td><td className="text-right">{signed(bs!.profit_to_date)}</td></tr>}
                  <tr className="border-t border-black/20 font-semibold"><td className="py-1.5">Total</td>
                    <td className="text-right">{formatINR(t === "asset" ? bs!.assets : t === "liability" ? bs!.liabilities : bs!.equity)}</td></tr>
                </tbody></table>
              </div>
            );
          })}
          <p className={`text-xs ${bs.difference === 0 ? "text-emerald" : "text-rose"}`}>
            {bs.difference === 0 ? "Assets = liabilities + owner's equity." : `Out of balance by ${formatINR(bs.difference)}.`}
            {branch && " Branch view: money shared across branches (payroll paid, ad spend) appears only where it was recorded."}
          </p>
        </section>
      )}

      {tab === "cf" && cf && (
        <section className="card max-w-2xl p-5">
          <table className="w-full text-sm"><tbody>
            <tr><td className="py-1.5 text-charcoal/60">Cash, UPI / card collections and bank at the start</td><td className="text-right">{formatINR(cf.opening)}</td></tr>
            {cf.rows.map((r) => (
              <tr key={r.category} className="border-t border-black/5"><td className="py-1.5">{r.category}</td>
                <td className={`text-right ${r.amount < 0 ? "text-rose" : "text-emerald"}`}>{r.amount < 0 ? "−" : "+"}{formatINR(Math.abs(r.amount))}</td></tr>
            ))}
            <tr className="border-t border-black/20 font-semibold"><td className="py-1.5">At the end</td><td className="text-right">{formatINR(cf.closing)}</td></tr>
          </tbody></table>
          <p className="mt-2 text-xs text-charcoal/50">Money in {formatINR(cf.money_in)} · money out {formatINR(cf.money_out)}. Moving money between cash and bank does not count as in or out.</p>
        </section>
      )}

      {tab === "tb" && tb && (
        <section className="card overflow-x-auto p-5">
          <table className="w-full text-sm">
            <thead className="text-left text-xs text-charcoal/50"><tr><th className="py-2">Account</th><th className="text-right">Opening</th><th className="text-right">Debit</th><th className="text-right">Credit</th><th className="text-right">Closing</th></tr></thead>
            <tbody>
              {tb.rows.map((r) => (
                <tr key={r.code} className="border-t border-black/5">
                  <td className="py-1.5"><Link className="hover:underline" href={params({ tab: "gl", account: r.code })}>{r.code} · {r.name}</Link></td>
                  <td className="text-right">{dc(r.opening)}</td><td className="text-right">{r.debit ? formatINR(r.debit) : ""}</td>
                  <td className="text-right">{r.credit ? formatINR(r.credit) : ""}</td><td className="text-right">{dc(r.closing)}</td>
                </tr>
              ))}
              <tr className="border-t border-black/20 font-semibold"><td className="py-1.5">Total</td><td />
                <td className="text-right">{formatINR(tb.total_debit)}</td><td className="text-right">{formatINR(tb.total_credit)}</td>
                <td className="text-right text-xs">{formatINR(tb.closing_debit)} Dr / {formatINR(tb.closing_credit)} Cr</td></tr>
            </tbody>
          </table>
        </section>
      )}

      {tab === "gl" && (
        <section className="card p-5">
          <form action="/owner/finance/ledgers" className="mb-3 flex flex-wrap items-end gap-2 text-xs">
            <input type="hidden" name="tab" value="gl" />
            <input type="hidden" name="from" value={from} /><input type="hidden" name="to" value={to} />
            {branch && <input type="hidden" name="branch" value={branch.code} />}
            <select name="account" defaultValue={accounts.find((a) => a.id === accountId)?.code} className="field w-auto py-1 text-xs">
              {accounts.map((a) => <option key={a.id} value={a.code}>{a.code} · {a.name}</option>)}
            </select>
            <button className="btn border border-black/10 text-xs">Open</button>
          </form>
          {gl && (
            <div className="overflow-x-auto">
              <table className="w-full text-sm">
                <thead className="text-left text-xs text-charcoal/50"><tr><th className="py-2">Date</th><th>Entry</th><th>Details</th><th>Branch</th><th className="text-right">Debit</th><th className="text-right">Credit</th><th className="text-right">Balance</th></tr></thead>
                <tbody>
                  <tr className="text-charcoal/60"><td className="py-1.5" colSpan={6}>Opening balance</td><td className="text-right">{dc(gl.opening)}</td></tr>
                  {gl.lines.map((l, i) => (
                    <tr key={i} className="border-t border-black/5">
                      <td className="py-1.5 whitespace-nowrap">{formatBusinessDate(l.date)}</td><td className="text-xs">{l.entry_no}</td>
                      <td className="text-xs">{l.narration}{l.memo ? ` · ${l.memo}` : ""}</td><td className="text-xs">{l.branch}</td>
                      <td className="text-right">{l.debit ? formatINR(l.debit) : ""}</td><td className="text-right">{l.credit ? formatINR(l.credit) : ""}</td>
                      <td className="text-right">{dc(l.balance)}</td>
                    </tr>
                  ))}
                  <tr className="border-t border-black/20 font-semibold"><td className="py-1.5" colSpan={6}>Closing balance</td><td className="text-right">{dc(gl.closing)}</td></tr>
                </tbody>
              </table>
              {gl.lines.length === 0 && <p className="py-4 text-center text-xs text-charcoal/50">No entries in this period.</p>}
            </div>
          )}
        </section>
      )}

      {tab === "journal" && (
        <section className="card p-5">
          <div className="mb-3 flex flex-wrap gap-2 text-xs">
            <Link scroll={false} href={params({ src: undefined })} className={`rounded-full px-2.5 py-1 ${!q.src ? "bg-charcoal text-white" : "border border-black/10"}`}>All</Link>
            {Object.entries(SOURCE).map(([k, l]) => (
              <Link scroll={false} key={k} href={params({ src: k })} className={`rounded-full px-2.5 py-1 ${q.src === k ? "bg-charcoal text-white" : "border border-black/10"}`}>{l}</Link>
            ))}
          </div>
          {entries.length === 0 && <p className="py-6 text-center text-xs text-charcoal/50">No entries in this period.</p>}
          <ul className="divide-y divide-black/5">
            {entries.map((e) => (
              <li key={e.id} className="py-2">
                <details>
                  <summary className="flex cursor-pointer flex-wrap items-baseline gap-x-3 text-sm">
                    <span className="text-xs text-charcoal/50">{formatBusinessDate(e.entry_date)}</span>
                    <span className="font-mono text-xs">{e.entry_no}</span>
                    <span className="rounded-full bg-black/5 px-2 py-0.5 text-xs">{SOURCE[e.source_type]}</span>
                    <span>{e.narration}</span>
                    {e.reversed_by && <span className="text-xs text-rose">reversed</span>}
                    <span className="ml-auto">{formatINR(e.total)}</span>
                  </summary>
                  <table className="mt-2 w-full text-xs">
                    <tbody>
                      {e.journal_lines.map((l, i) => (
                        <tr key={i} className="border-t border-black/5">
                          <td className={`py-1 ${l.credit ? "pl-6" : ""}`}>{l.accounts?.code} · {l.accounts?.name}{l.memo ? <span className="text-charcoal/50"> · {l.memo}</span> : null}</td>
                          <td className="text-charcoal/50">{l.branches?.code}</td>
                          <td className="text-right">{l.debit ? formatINR(l.debit) : ""}</td><td className="text-right">{l.credit ? formatINR(l.credit) : ""}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                  {e.source_type === "manual" && !e.reversed_by && (
                    <ActionForm action={reverseJournalAction} className="mt-2 flex items-end gap-2">
                      <input type="hidden" name="id" value={e.id} />
                      <input name="reason" required placeholder="Why reverse it?" className="field w-56 py-1 text-xs" />
                      <SubmitButton className="btn border border-black/10 text-xs">Reverse</SubmitButton>
                    </ActionForm>
                  )}
                </details>
              </li>
            ))}
          </ul>
        </section>
      )}

      {tab === "entry" && (
        <section className="grid gap-5 lg:grid-cols-2">
          <div className="card p-5">
            <h2 className="font-semibold">Record an expense</h2>
            <p className="mb-3 text-xs text-charcoal/50">Rent, electricity, repairs, software… Choose the branch it belongs to, or leave it for head office.</p>
            <ActionForm action={recordExpenseAction} className="grid grid-cols-2 gap-3 text-sm">
              <label className="col-span-2">Expense
                <select name="account" required className="field mt-1">{expenseAccts.filter((a) => a.grp === "operating").map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}</select>
              </label>
              <label>Amount (₹)<input name="amount" inputMode="decimal" required className="field mt-1" /></label>
              <label>Date<input name="date" type="date" defaultValue={today} max={today} required className="field mt-1" /></label>
              <label>Paid from
                <select name="paid_from" className="field mt-1"><option value="bank">Bank</option><option value="cash">Cash at the branch</option><option value="owner">Owner paid personally</option></select>
              </label>
              <label>Branch
                <select name="branch" className="field mt-1"><option value="">Head office</option>{ctx.branches.map((b) => <option key={b.id} value={b.id}>{b.name}</option>)}</select>
              </label>
              <label className="col-span-2">Note<input name="note" maxLength={120} placeholder="e.g. December rent" className="field mt-1" /></label>
              <div className="col-span-2"><SubmitButton>Record expense</SubmitButton></div>
            </ActionForm>
          </div>

          <div className="card p-5">
            <h2 className="font-semibold">Journal entry</h2>
            <p className="mb-3 text-xs text-charcoal/50">For anything else: cash deposited in the bank (Dr Bank, Cr Cash in hand), UPI settlement received (Dr Bank, Cr UPI collections), owner putting money in (Dr Bank, Cr Owner&apos;s capital). Debits must equal credits.</p>
            <ActionForm action={manualJournalAction} className="space-y-2 text-sm">
              <div className="grid grid-cols-2 gap-2">
                <label>Date<input name="date" type="date" defaultValue={today} max={today} required className="field mt-1" /></label>
                <label>Description<input name="narration" required maxLength={160} className="field mt-1" /></label>
              </div>
              <table className="w-full text-xs">
                <thead className="text-left text-charcoal/50"><tr><th>Account</th><th>Branch</th><th>Debit</th><th>Credit</th></tr></thead>
                <tbody>
                  {[0, 1, 2, 3].map((i) => (
                    <tr key={i}>
                      <td className="pr-1"><select name={`acc${i}`} className="field py-1 text-xs"><option value="" />{accounts.filter((a) => a.active).map((a) => <option key={a.id} value={a.id}>{a.code} · {a.name}</option>)}</select></td>
                      <td className="pr-1"><select name={`br${i}`} className="field py-1 text-xs"><option value="">—</option>{ctx.branches.map((b) => <option key={b.id} value={b.id}>{b.code}</option>)}</select></td>
                      <td className="pr-1"><input name={`dr${i}`} inputMode="decimal" className="field py-1 text-xs" /></td>
                      <td><input name={`cr${i}`} inputMode="decimal" className="field py-1 text-xs" /></td>
                    </tr>
                  ))}
                </tbody>
              </table>
              <SubmitButton>Post entry</SubmitButton>
            </ActionForm>
          </div>

          <div className="card p-5 lg:col-span-2">
            <h2 className="font-semibold">Chart of accounts</h2>
            <div className="mt-2 grid gap-x-6 text-xs sm:grid-cols-2 lg:grid-cols-3">
              {accounts.map((a) => <p key={a.id} className="py-0.5"><span className="font-mono text-charcoal/50">{a.code}</span> {a.name} <span className="text-charcoal/40">· {a.type}</span></p>)}
            </div>
            <ActionForm action={addAccountAction} className="mt-3 flex flex-wrap items-end gap-2 text-xs">
              <input name="code" placeholder="6160" pattern="[0-9]{4}" required className="field w-20 py-1 text-xs" />
              <input name="name" placeholder="New account name" required className="field w-56 py-1 text-xs" />
              <select name="type" className="field w-auto py-1 text-xs">
                <option value="expense">Expense</option><option value="income">Income</option><option value="asset">Asset</option><option value="liability">Liability</option><option value="equity">Equity</option>
              </select>
              <select name="grp" className="field w-auto py-1 text-xs"><option value="operating">Running cost</option><option value="direct">Direct cost</option><option value="cash">Cash / bank (assets)</option></select>
              <SubmitButton className="btn border border-black/10 text-xs">Add account</SubmitButton>
            </ActionForm>
          </div>
        </section>
      )}

      {tab === "settings" && (
        <section className="grid gap-5 lg:grid-cols-2">
          <div className="card p-5">
            <h2 className="font-semibold">Lock the books</h2>
            <p className="mb-3 text-xs text-charcoal/50">After your accountant closes a month, lock it so nobody can post a manual entry dated in it. A day-end approved late is posted on the first open day and marked &quot;late&quot;.</p>
            {owner ? (
              <ActionForm action={lockBooksAction} className="flex items-end gap-2 text-sm">
                <label>Locked up to<input name="until" type="date" max={istDate(-1)} defaultValue={status?.books_locked_until ?? ""} className="field mt-1" /></label>
                <SubmitButton>Save</SubmitButton>
              </ActionForm>
            ) : <p className="text-sm">{status?.books_locked_until ? `Locked up to ${formatBusinessDate(status.books_locked_until)}.` : "Not locked."} The owner changes this.</p>}
          </div>
          <div className="card space-y-2 p-5 text-xs text-charcoal/70">
            <h2 className="text-sm font-semibold text-charcoal">What posts automatically</h2>
            <ul className="list-disc space-y-1 pl-5">
              <li><strong>Approved day-ends:</strong> bills (sales + GST), cash / UPI / card collected, retail sales, products used, wastage, stock count differences and transfers.</li>
              <li><strong>Goods received</strong> (stock in, owed to supplier) and <strong>supplier invoices paid</strong> (from bank).</li>
              <li><strong>Payroll</strong> when approved and when paid; <strong>salary advances</strong> when given.</li>
              <li><strong>Real ad spend</strong> for each finished month (demo figures are left out).</li>
              <li><strong>Memberships:</strong> money received is owed to the customer until used; the bonus part counts as a discount when used; unused paid value is released on expiry.</li>
            </ul>
            <p>Not yet: GST input credit on purchases, and depreciation. Ask your accountant to review these rules before you rely on the books.</p>
            <p>n8n can post every night with the automation token (job <code>post-ledgers</code>).</p>
          </div>
        </section>
      )}
    </AppShell>
  );
}

function dc(n: number) {
  if (!n) return "—";
  return n > 0 ? `${formatINR(n)} Dr` : `${formatINR(-n)} Cr`;
}

function PLTable({ pl, branches }: { pl: PL; branches: string[] }) {
  const cols = branches.length > 1 ? [...branches, "Head office"].filter((c) => pl.rows.some((r) => r.by_branch[c])) : [];
  const group = (label: string, rows: PLRow[], total: number) => (
    <>
      <tr><td colSpan={2 + cols.length} className="pt-4 pb-1 text-xs font-semibold uppercase tracking-wide text-charcoal/50">{label}</td></tr>
      {rows.map((r) => (
        <tr key={r.code} className="border-t border-black/5">
          <td className="py-1.5">{r.name}</td>
          {cols.map((c) => <td key={c} className="text-right text-xs text-charcoal/70">{r.by_branch[c] ? formatINR(r.by_branch[c]) : ""}</td>)}
          <td className="text-right">{formatINR(r.amount)}</td>
        </tr>
      ))}
      <tr className="border-t border-black/20 font-semibold"><td className="py-1.5">Total {label.toLowerCase()}</td>{cols.map((c) => <td key={c} />)}<td className="text-right">{formatINR(total)}</td></tr>
    </>
  );
  const sumBy = (rows: PLRow[], c: string) => rows.reduce((a, r) => a + (r.by_branch[c] ?? 0), 0);
  const inc = pl.rows.filter((r) => r.type === "income"), dir = pl.rows.filter((r) => r.grp === "direct"),
    opx = pl.rows.filter((r) => r.type === "expense" && r.grp !== "direct");
  return (
    <section className="card overflow-x-auto p-5">
      <table className="w-full text-sm">
        {cols.length > 0 && <thead className="text-xs text-charcoal/50"><tr><th /> {cols.map((c) => <th key={c} className="text-right font-normal">{c}</th>)}<th className="text-right">Total</th></tr></thead>}
        <tbody>
          {group("Sales", inc, pl.income)}
          {group("Direct costs", dir, pl.direct_costs)}
          <tr className="font-semibold"><td className="py-2">Gross profit</td>{cols.map((c) => <td key={c} className="text-right text-xs">{formatINR(sumBy(inc, c) - sumBy(dir, c))}</td>)}<td className="text-right">{formatINR(pl.gross_profit)}</td></tr>
          {group("Running costs", opx, pl.operating_costs)}
          <tr className="border-t-2 border-charcoal/30 font-semibold"><td className="py-2">Net profit</td>
            {cols.map((c) => <td key={c} className="text-right text-xs">{signed(sumBy(inc, c) - sumBy(dir, c) - sumBy(opx, c))}</td>)}<td className="text-right">{signed(pl.net_profit)}</td></tr>
        </tbody>
      </table>
    </section>
  );
}
