#!/usr/bin/env python3
"""
rc96_wick_direction_yearly_profit.py

Same full 25-year RC(96)+brick-direction run as the yearly win-rate
breakdown, but reporting the PROFIT side: dollar P&L per calendar year
(non-compounded, i.e. summing each year's own trade pnl in isolation)
AND the compounding equity curve's value at each year-end (the actual
account trajectory, one continuous $1,000-start compounding run across
all 25 years).
"""
import sys
from pathlib import Path

import pandas as pd

sys.path.insert(0, str(Path(__file__).parent))
from real_renko_loader import load_real_renko
from rc_period_sweep import load_multiperiod_dump, align_rc_period
from rc96_wick_direction_test import run_rc96_wick_backtest, RAW_DIR, MULTI_PERIOD_FILE, RC_PERIOD

renko = load_real_renko(RAW_DIR / "renko_ohlc_history.csv")
dump = load_multiperiod_dump(MULTI_PERIOD_FILE)
renko = align_rc_period(renko, dump, RC_PERIOD)
usable = renko.dropna(subset=["rc_value"]).sort_values("timestamp", kind="stable").reset_index(drop=True)

result = run_rc96_wick_backtest(usable, 1000.0)
trade_log = result["trade_log"]
equity_curve = result["equity_curve"]

# Non-compounded per-year pnl (each year's own trades' pnl summed in isolation)
by_year: dict[int, float] = {}
for r in trade_log:
    year = pd.Timestamp(r["exit_timestamp"]).year
    by_year[year] = by_year.get(year, 0.0) + r["pnl"]

# Compounding equity at each year-end (last equity value on or before Dec 31 of that year)
year_end_equity: dict[int, float] = {}
for ts, eq in equity_curve:
    if ts is None:
        continue
    year_end_equity[pd.Timestamp(ts).year] = eq  # overwritten by later entries within the year -> ends up last

print(f"{'Year':>6} | {'Non-compounded P&L':>20} | {'Equity at year-end':>20}")
print("-" * 54)
for year in sorted(by_year.keys()):
    print(f"{year:>6} | ${by_year[year]:>18,.2f} | ${year_end_equity.get(year, float('nan')):>18,.2f}")

print("-" * 54)
print(f"Final ending equity: ${result['ending_equity']:,.2f}")
