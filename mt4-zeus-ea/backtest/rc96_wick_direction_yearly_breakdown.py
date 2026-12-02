#!/usr/bin/env python3
"""
rc96_wick_direction_yearly_breakdown.py

Breaks the full 25-year RC(96)+brick-direction backtest down by calendar
year, to see whether the recent 79% win rate (3.2yr window) is part of a
consistent trend or just one strong year among many fluctuating ones.
Win rate and trade count computed per year from the trade log; equity
NOT compounded across years here (each year's win rate is independent of
where equity happened to be), since the question is about hit-rate
stability, not dollar growth.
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

by_year: dict[int, list] = {}
for r in trade_log:
    year = pd.Timestamp(r["exit_timestamp"]).year
    by_year.setdefault(year, []).append(r)

print(f"{'Year':>6} | {'Trades':>7} | {'Wins':>6} | {'WR':>6}")
print("-" * 36)
rates = []
for year in sorted(by_year.keys()):
    recs = by_year[year]
    wins = sum(1 for r in recs if r["pnl"] > 0)
    wr = wins / len(recs) * 100
    rates.append(wr)
    print(f"{year:>6} | {len(recs):>7} | {wins:>6} | {wr:>5.1f}%")

print("-" * 36)
print(f"Overall: {sum(len(v) for v in by_year.values())} trades, "
      f"{sum(1 for r in trade_log if r['pnl']>0)/len(trade_log)*100:.1f}% WR")
print(f"Per-year WR range: {min(rates):.1f}% to {max(rates):.1f}%  (std dev: {pd.Series(rates).std():.1f} pts)")

# Also: trailing 3-year windows, to directly compare against the recent 3.2yr figure.
print("\nTrailing 3-calendar-year windows:")
years_sorted = sorted(by_year.keys())
for end_idx in range(2, len(years_sorted)):
    window_years = years_sorted[end_idx - 2: end_idx + 1]
    recs = [r for y in window_years for r in by_year[y]]
    if not recs:
        continue
    wins = sum(1 for r in recs if r["pnl"] > 0)
    wr = wins / len(recs) * 100
    print(f"  {window_years[0]}-{window_years[-1]}: {len(recs)} trades, {wr:.1f}% WR")
