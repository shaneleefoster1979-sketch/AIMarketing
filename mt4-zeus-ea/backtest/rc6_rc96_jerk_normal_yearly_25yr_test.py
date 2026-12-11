#!/usr/bin/env python3
"""
rc6_rc96_jerk_normal_yearly_25yr_test.py

Current live strategy (RC(6)+RC(96)+Jerk(normal) triple-agreement
entry, RC(6)+Jerk-only exit, 4-brick SL/TP) run as ONE continuous
compounding pass over the full real ~25-year offline Renko OHLC
history (no dev/lockbox split -- matches the yearly-breakdown pattern
used by jerk_gate_only_rc96_yearly_25yr_test.py). Per calendar year:
trade count, win rate, P&L, year-end equity, and max drawdown confined
to that year's own equity-curve slice.
"""
import sys
from pathlib import Path
from collections import defaultdict

import pandas as pd

sys.path.insert(0, str(Path(__file__).parent))
from real_renko_loader import load_real_renko
from rc_period_sweep import load_multiperiod_dump, align_rc_period
from rc96_wick_direction_test import max_drawdown
from jerk_gate_only_test import load_period_col
from rc6_rc96_jerk_normal_3yr_test import run_rc6_rc96_jerk_normal_backtest, RC_DUMP_FILE, JERK_MULTI_PERIOD_FILE

RAW_DIR = Path(__file__).parent / "data" / "raw"
STARTING_BALANCE = 1000.0


def equity_curve_from_trade_log(trade_log, starting_balance):
    curve = [(None, starting_balance)]
    eq = starting_balance
    for t in trade_log:
        eq += t["pnl"]
        curve.append((t["exit_timestamp"], eq))
    return curve


def yearly_breakdown(trade_log, starting_balance):
    curve = equity_curve_from_trade_log(trade_log, starting_balance)

    by_year_trades = defaultdict(list)
    for t in trade_log:
        by_year_trades[t["exit_timestamp"].year].append(t)
    years = sorted(by_year_trades.keys())

    rows = []
    entering_equity = starting_balance
    for year in years:
        year_curve_points = [p for p in curve if p[0] is not None and p[0].year == year]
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


if __name__ == "__main__":
    print("Loading the REAL offline Renko chart's OHLC history (~25 years)...")
    renko = load_real_renko(RAW_DIR / "renko_ohlc_history.csv")
    print(f"  {len(renko)} real bricks after dropping the seed-fill rows")

    jerk5 = load_period_col(JERK_MULTI_PERIOD_FILE, "jerk_p5")
    left = renko.sort_values("timestamp", kind="stable").reset_index(drop=True)
    right = jerk5.sort_values("timestamp", kind="stable").reset_index(drop=True)
    renko = pd.merge_asof(left, right, on="timestamp", direction="backward")

    dump = load_multiperiod_dump(RC_DUMP_FILE)
    renko_base = renko.sort_values("timestamp", kind="stable").reset_index(drop=True)
    renko_rc6 = align_rc_period(renko_base, dump, 6)
    renko_rc96 = align_rc_period(renko_base, dump, 96)
    renko = renko_rc6.rename(columns={"rc_value": "rc6_value"})
    renko["rc96_value"] = renko_rc96["rc_value"].to_numpy()

    usable = renko.dropna(subset=["rc6_value", "rc96_value", "jerk_value"]).sort_values(
        "timestamp", kind="stable").reset_index(drop=True)
    print(f"usable: {len(usable)} bricks, continuous run, no dev/lockbox split\n")

    result = run_rc6_rc96_jerk_normal_backtest(usable, STARTING_BALANCE)
    rows = yearly_breakdown(result["trade_log"], STARTING_BALANCE)

    print_table("=== RC(6)+RC(96)+Jerk(normal), RC6+Jerk exit, 4-brick SL/TP -- year by year (full real 25yr dataset) ===", rows)
    print(f"\nFinal ending equity: ${result['ending_equity']:,.2f}")
