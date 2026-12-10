#!/usr/bin/env python3
"""
jerk_gate_only_yearly_25yr_test.py

Year-by-year breakdown of Jerk-gate-only Test A (Jerk>0) and Test B
(Jerk<0) on the full real 25-year offline Renko OHLC history -- one
continuous compounding run each (not dev/lockbox split), matching the
style of strategy_comparison_yearly_25yr.py / rc96_wick_direction_
yearly_profit.py. For each calendar year: trade count, win rate, P&L,
year-end (cumulative) equity, and max drawdown confined to that year
(the equity curve sliced to that year's own points, seeded with the
entering balance from the prior year-end so a drop right at the start
of the year is still captured).
"""
import sys
from pathlib import Path
from collections import defaultdict

import pandas as pd

sys.path.insert(0, str(Path(__file__).parent))
from real_renko_loader import load_real_renko
from rc_period_sweep import load_multiperiod_dump, align_rc_period
from rc96_wick_direction_test import max_drawdown
from jerk_gate_only_test import run_gate_only_backtest, load_period_col

RAW_DIR = Path(__file__).parent / "data" / "raw"
MULTI_PERIOD_FILE = RAW_DIR / "rc_history_multiperiod.csv"
JERK_MULTI_PERIOD_FILE = RAW_DIR / "jerk_history_multiperiod.csv"
STARTING_BALANCE = 1000.0


def equity_curve_from_trade_log(trade_log, starting_balance):
    curve = [(None, starting_balance)]
    eq = starting_balance
    for t in trade_log:
        eq += t["pnl"]
        curve.append((t["exit_timestamp"], eq))
    return curve


def yearly_breakdown(trade_log, starting_balance):
    curve = equity_curve_from_trade_log(trade_log, starting_balance)  # [(None, start)] + [(exit_ts, equity), ...]

    by_year_trades = defaultdict(list)
    for t in trade_log:
        by_year_trades[t["exit_timestamp"].year].append(t)
    years = sorted(by_year_trades.keys())

    rows = []
    entering_equity = starting_balance
    for year in years:
        year_curve_points = [p for p in curve if p[0] is not None and p[0].year == year]
        # seed with the entering balance so a drawdown right at the start of
        # the year (measured against the equity carried in from last year) is
        # still captured, not just drawdowns relative to this year's own first trade.
        slice_for_dd = [(None, entering_equity)] + year_curve_points

        tl = by_year_trades[year]
        wins = sum(1 for t in tl if t["pnl"] > 0)
        wr = wins / len(tl) * 100 if tl else float("nan")
        pnl = sum(t["pnl"] for t in tl)
        year_end_equity = year_curve_points[-1][1] if year_curve_points else entering_equity

        dd_pct, dd_dollars, peak_ts, trough_ts = max_drawdown(slice_for_dd)
        rows.append({
            "year": year, "trades": len(tl), "wr": wr, "pnl": pnl,
            "year_end_equity": year_end_equity, "dd_pct": dd_pct, "dd_dollars": dd_dollars,
        })
        entering_equity = year_end_equity
    return rows


def print_table(label, rows):
    print(f"\n{label}")
    print(f"{'Year':>6} | {'Trades':>7} | {'WR':>6} | {'P&L':>18} | {'Year-end equity':>20} | {'Max DD':>18}")
    for r in rows:
        print(f"{r['year']:>6} | {r['trades']:>7} | {r['wr']:>5.1f}% | ${r['pnl']:>16,.2f} | "
              f"${r['year_end_equity']:>18,.2f} | -{r['dd_pct']:>5.1f}% (-${r['dd_dollars']:,.2f})")


print("Loading the REAL offline Renko chart's OHLC history (~25 years)...")
renko = load_real_renko(RAW_DIR / "renko_ohlc_history.csv")
print(f"  {len(renko)} real bricks after dropping the seed-fill rows")

jerk5 = load_period_col(JERK_MULTI_PERIOD_FILE, "jerk_p5")
left = renko.sort_values("timestamp", kind="stable").reset_index(drop=True)
right = jerk5.sort_values("timestamp", kind="stable").reset_index(drop=True)
renko = pd.merge_asof(left, right, on="timestamp", direction="backward")

dump = load_multiperiod_dump(MULTI_PERIOD_FILE)
renko = align_rc_period(renko.sort_values("timestamp", kind="stable").reset_index(drop=True), dump, 8)

usable = renko.dropna(subset=["rc_value", "jerk_value"]).sort_values(
    "timestamp", kind="stable").reset_index(drop=True)
print(f"usable: {len(usable)} bricks, continuous run, no dev/lockbox split\n")

result_a = run_gate_only_backtest(usable, STARTING_BALANCE, gate_sign=1)
result_b = run_gate_only_backtest(usable, STARTING_BALANCE, gate_sign=-1)

rows_a = yearly_breakdown(result_a["trade_log"], STARTING_BALANCE)
rows_b = yearly_breakdown(result_b["trade_log"], STARTING_BALANCE)

print_table("=== TEST A (Jerk>0) -- year by year ===", rows_a)
print(f"\nFinal ending equity -- Test A: ${result_a['ending_equity']:,.2f}")

print_table("=== TEST B (Jerk<0) -- year by year ===", rows_b)
print(f"\nFinal ending equity -- Test B: ${result_b['ending_equity']:,.2f}")
