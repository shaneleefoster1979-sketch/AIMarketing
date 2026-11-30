#!/usr/bin/env python3
"""
rc96_wick_cci_period_sweep.py

Sweeps CCI_Period across 3, 5, 7, 10, 12 for the RC(96) + real wick
direction + CCI strategy (rc96_wick_cci_test.py), same CCI convention as
every other test: CCI < 0 permits buy, CCI > 0 permits sell. Still no
Jerk, no RC(8). Same dev/lockbox split, max drawdown tracked the same
way as the other RC(96) tests.
"""
import sys
from pathlib import Path

import pandas as pd

sys.path.insert(0, str(Path(__file__).parent))
from real_renko_loader import load_real_renko
from cci_generator import compute_cci
from rc_period_sweep import load_multiperiod_dump, align_rc_period
from rc96_wick_direction_test import max_drawdown
from rc96_wick_cci_test import run_rc96_wick_cci_backtest, summarize
import zeus_backtest as zb

RAW_DIR = Path(__file__).parent / "data" / "raw"
MULTI_PERIOD_FILE = RAW_DIR / "rc_history_multiperiod.csv"
RC_PERIOD = 96
CCI_PERIODS_TO_SWEEP = [3, 5, 7, 10, 12]

print("Loading the REAL offline Renko chart's OHLC history (true wicks)...")
renko_base = load_real_renko(RAW_DIR / "renko_ohlc_history.csv")
print(f"  {len(renko_base)} real bricks after dropping the seed-fill rows")

print(f"Aligning RC(period={RC_PERIOD})...")
dump = load_multiperiod_dump(MULTI_PERIOD_FILE)
renko_base = align_rc_period(renko_base, dump, RC_PERIOD)

results = []
for period in CCI_PERIODS_TO_SWEEP:
    usable = compute_cci(renko_base, period=period)
    usable = usable.dropna(subset=["rc_value", "cci_value"]).sort_values(
        "timestamp", kind="stable").reset_index(drop=True)

    n = len(usable)
    split = int(n * 0.85)
    dev = usable.iloc[:split].reset_index(drop=True)
    lockbox = usable.iloc[split:].reset_index(drop=True)

    dev_result = run_rc96_wick_cci_backtest(dev, 1000.0)
    lb_result = run_rc96_wick_cci_backtest(lockbox, 1000.0)
    dev_t, dev_wr, dev_e = summarize(dev_result)
    lb_t, lb_wr, lb_e = summarize(lb_result)
    dev_dd_pct, dev_dd_dollars, _, _ = max_drawdown(dev_result["equity_curve"])
    lb_dd_pct, lb_dd_dollars, _, _ = max_drawdown(lb_result["equity_curve"])

    results.append({
        "period": period, "usable": n,
        "dev_t": dev_t, "dev_wr": dev_wr, "dev_e": dev_e, "dev_dd": dev_dd_pct,
        "lb_t": lb_t, "lb_wr": lb_wr, "lb_e": lb_e, "lb_dd": lb_dd_pct,
    })
    print(f"CCI_Period={period:>3}  usable={n:>6}  "
          f"dev: trades={dev_t:>5} wr={dev_wr:>5.1f}% end=${dev_e:>14,.2f} dd=-{dev_dd_pct:>5.1f}%  |  "
          f"lockbox: trades={lb_t:>4} wr={lb_wr:>5.1f}% end=${lb_e:>12,.2f} dd=-{lb_dd_pct:>5.1f}%")

print()
print("=" * 130)
print(f"{'Period':>6} | {'Dev trades':>10} | {'Dev WR':>7} | {'Dev ending':>16} | {'Dev DD':>8} | "
      f"{'LB trades':>9} | {'LB WR':>7} | {'LB ending':>14} | {'LB DD':>8}")
for r in results:
    print(f"{r['period']:>6} | {r['dev_t']:>10} | {r['dev_wr']:>6.1f}% | ${r['dev_e']:>14,.2f} | -{r['dev_dd']:>6.1f}% | "
          f"{r['lb_t']:>9} | {r['lb_wr']:>6.1f}% | ${r['lb_e']:>12,.2f} | -{r['lb_dd']:>6.1f}%")
