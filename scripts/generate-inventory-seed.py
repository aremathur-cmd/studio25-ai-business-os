#!/usr/bin/env python3
"""Builds the Milestone 3 inventory demo-data scripts from the templates in
scripts/inventory-seed/.  Output (run in this order, once, after migrations 8–9):

  supabase/seed_inventory_1_setup.sql      catalogue, BOMs, supplier prices, levels
  supabase/seed_inventory_2_YYYYMM.sql     one file per month, posted in date order
  supabase/seed_inventory_3_finish.sql     invoices, reviews and today's open work

Each file is small enough to run as one statement batch (e.g. the Supabase SQL
editor). All randomness is a hash of record ids, so a re-run of the generator
produces identical SQL.
"""
import datetime as dt
import pathlib
import re

ROOT = pathlib.Path(__file__).resolve().parent.parent
TPL = ROOT / "scripts" / "inventory-seed"
OUT = ROOT / "supabase"


def hashes(sql: str) -> str:
    """H[[expr]] → a deterministic number in [0, 1) derived from expr."""
    return re.sub(r"H\[\[(.*?)\]\]",
                  lambda m: f"(('x' || substr(md5(({m.group(1)})::text), 1, 8))::bit(32)::bigint / 4294967296.0)", sql)


def plan(frm: str, to: str, indent: str = "      ") -> str:
    body = (TPL / "plan.sql").read_text().strip().replace("@@FROM@@", frm).replace("@@TO@@", to)
    return "\n".join(indent + line for line in body.splitlines())


def render(sql: str) -> str:
    sql = re.sub(r"@@PLAN:(\d{4}-\d\d-\d\d):(\d{4}-\d\d-\d\d)@@", lambda m: plan(f"date '{m.group(1)}'", f"date '{m.group(2)}'", "  "), sql)
    return hashes(sql)


def main() -> None:
    (OUT / "seed_inventory_1_setup.sql").write_text(render((TPL / "setup.sql").read_text()))

    starts = [dt.date(2026, 11, 6), dt.date(2026, 12, 6)]   # one month of demo history (reduced on 5 Dec 2026)
    tpl = (TPL / "period.sql").read_text()
    for i in range(len(starts) - 1):
        a, b = starts[i], starts[i + 1]
        mid = dt.date(a.year, a.month, 21)
        sql = (tpl.replace("@@FIRST@@", "true" if i == 0 else "false")
                  .replace("@@AUDIT@@", "date '2026-11-20'")
                  .replace("@@FROM@@", a.isoformat()).replace("@@MID@@", mid.isoformat()).replace("@@TO@@", b.isoformat()))
        sql = sql.replace("@@PLAN@@", plan("v_s", "v_e"))
        (OUT / f"seed_inventory_2_{a:%Y%m}.sql").write_text(hashes(sql))

    (OUT / "seed_inventory_3_finish.sql").write_text((TPL / "finish.sql").read_text())


if __name__ == "__main__":
    main()
