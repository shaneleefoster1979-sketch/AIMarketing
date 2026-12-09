#!/usr/bin/env python3
"""
rc96_brick_cci_slow_period_sweep_3yr_test.py

Every CCI period sweep run against RC(96)+brick-direction so far
(rc96_wick_cci_period_sweep.py) only tried periods FASTER than the
default 14 (3, 5, 7, 10, 12) -- which makes CCI react even quicker
than the slow RC(96) line, worsening the speed mismatch. This sweeps
SLOWER periods instead, on the standard ~3.2-year dataset, to test
whether slowing CCI down enough to be closer to RC(96)'s own speed
removes the disagreement and lets the gate actually help.

Same CCI convention: CCI < 0 permits buy, CCI > 0 permits sell.
Same 4-leg risk/reward, same dev/lockbox split.
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from data_ingestion import load_time_series
from renko_generator import generate_renko_bricks, BRICK_SIZE_PIPS, PIP_SIZE_USDJPY, DECIMALS
from rc_period_sweep import load_multiperiod_dump, align_rc_period
from cci_generator import compute_cci
from rc96_wick_direction_test import run_rc96_wick_backtest, max_drawdown, RC_PERIOD
from rc96_wick_cci_test import run_rc96_wick_cci_backtest, summarize

RAW_DIR = Path(__file__).parent / "data" / "raw"
MULTI_PERIOD_FILE = RAW_DIR / "rc_history_multiperiod.csv"
CCI_PERIODS_TO_SWEEP = [14, 20, 30, 50, 70, 96, 120, 150]

print("Building dataset (standard ~3.2-year USDJPY_M1.csv, synthetic Renko)...")
raw = load_time_series(RAW_DIR / "USDJPY_M1.csv")
brick_size = BRICK_SIZE_PIPS * PIP_SIZE_USDJPY
renko_base = generate_renko_bricks(raw, brick_size, decimals=DECIMALS)

dump = load_multiperiod_dump(MULTI_PERIOD_FILE)
renko_base = align_rc_period(renko_base, dump, RC_PERIOD)

print("\n=== reference: same signal, NO CCI gate ===")
ref = renko_base.dropna(subset=["rc_value"]).sort_values("timestamp", kind="stable").reset_index(drop=True)
n_ref = len(ref)
split_ref = int(n_ref * 0.85)
dev_ref = ref.iloc[:split_ref].reset_index(drop=True)
lb_ref = ref.iloc[split_ref:].reset_index(drop=True)
dev_ref_result = run_rc96_wick_backtest(dev_ref, 1000.0)
lb_ref_result = run_rc96_wick_backtest(lb_ref, 1000.0)
dev_ref_t, dev_ref_wr, dev_ref_e = summarize(dev_ref_result)
lb_ref_t, lb_ref_wr, lb_ref_e = summarize(lb_ref_result)
print(f"  dev    : trades={dev_ref_t} wr={dev_ref_wr:.1f}% ending=${dev_ref_e:,.2f}")
print(f"  lockbox: trades={lb_ref_t} wr={lb_ref_wr:.1f}% ending=${lb_ref_e:,.2f}")

print(f"\n=== CCI period sweep (SLOW periods) on RC({RC_PERIOD}) + brick direction ===")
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
    print(f"CCI_Period={period:>4}  usable={n:>6}  "
          f"dev: trades={dev_t:>4} wr={dev_wr:>5.1f}% end=${dev_e:>14,.2f} dd=-{dev_dd_pct:>5.1f}%  |  "
          f"lockbox: trades={lb_t:>3} wr={lb_wr:>5.1f}% end=${lb_e:>10,.2f} dd=-{lb_dd_pct:>5.1f}%")

print()
print("=" * 130)
print(f"{'Period':>6} | {'Dev trades':>10} | {'Dev WR':>7} | {'Dev ending':>16} | {'Dev DD':>8} | "
      f"{'LB trades':>9} | {'LB WR':>7} | {'LB ending':>14} | {'LB DD':>8}")
for r in results:
    print(f"{r['period']:>6} | {r['dev_t']:>10} | {r['dev_wr']:>6.1f}% | ${r['dev_e']:>14,.2f} | -{r['dev_dd']:>6.1f}% | "
          f"{r['lb_t']:>9} | {r['lb_wr']:>6.1f}% | ${r['lb_e']:>12,.2f} | -{r['lb_dd']:>6.1f}%")
