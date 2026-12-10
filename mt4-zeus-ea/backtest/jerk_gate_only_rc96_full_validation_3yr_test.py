#!/usr/bin/env python3
"""
jerk_gate_only_rc96_full_validation_3yr_test.py

RC(96)-corrected rerun of every 3.2yr Jerk-gate-only test previously
run on RC(8) by mistake: original 3-brick SL/TP (Test A and Test B)
and the 4-brick SL/TP variant (Test A and Test B), all on the standard
~3.2yr dataset, dev/lockbox split, drawdown tracked. This is the real
validation of what's actually live in ZeusAI.mq4 now (RC8 removed).
"""
import sys
from pathlib import Path

import pandas as pd

sys.path.insert(0, str(Path(__file__).parent))
from data_ingestion import load_time_series
from renko_generator import generate_renko_bricks, BRICK_SIZE_PIPS, PIP_SIZE_USDJPY, DECIMALS
from rc_period_sweep import load_multiperiod_dump, align_rc_period
from rc96_wick_direction_test import max_drawdown
from jerk_gate_only_test import run_gate_only_backtest, load_period_col, summarize as summarize_3brick
from jerk_gate_only_4bricksl_3yr_test import run_gate_only_4bricksl_backtest, SL_BRICKS, TP_BRICKS, SL_PIPS, TP_PIPS

RAW_DIR = Path(__file__).parent / "data" / "raw"
MULTI_PERIOD_FILE = RAW_DIR / "rc_history_multiperiod.csv"
JERK_MULTI_PERIOD_FILE = RAW_DIR / "jerk_history_multiperiod.csv"
RC_PERIOD = 96


def equity_curve_from_trade_log(trade_log, starting_balance):
    curve = [(None, starting_balance)]
    eq = starting_balance
    for t in trade_log:
        eq += t["pnl"]
        curve.append((t["exit_timestamp"], eq))
    return curve


print("Building dataset (standard ~3.2-year USDJPY_M1.csv, synthetic Renko, RC period 96)...")
raw = load_time_series(RAW_DIR / "USDJPY_M1.csv")
brick_size = BRICK_SIZE_PIPS * PIP_SIZE_USDJPY
renko = generate_renko_bricks(raw, brick_size, decimals=DECIMALS)

jerk5 = load_period_col(JERK_MULTI_PERIOD_FILE, "jerk_p5")
left = renko.sort_values("timestamp", kind="stable").reset_index(drop=True)
right = jerk5.sort_values("timestamp", kind="stable").reset_index(drop=True)
renko = pd.merge_asof(left, right, on="timestamp", direction="backward")

dump = load_multiperiod_dump(MULTI_PERIOD_FILE)
renko = align_rc_period(renko.sort_values("timestamp", kind="stable").reset_index(drop=True), dump, RC_PERIOD)

usable = renko.dropna(subset=["rc_value", "jerk_value"]).sort_values(
    "timestamp", kind="stable").reset_index(drop=True)
print(f"usable: {len(usable)} bricks")

n = len(usable)
split = int(n * 0.85)
dev = usable.iloc[:split].reset_index(drop=True)
lockbox = usable.iloc[split:].reset_index(drop=True)
print(f"dev: {len(dev)} | lockbox: {len(lockbox)}\n")


def report(label, dev_result, lb_result, summarize_fn):
    dev_t, dev_wr, dev_e = summarize_fn(dev_result)
    lb_t, lb_wr, lb_e = summarize_fn(lb_result)
    print(f"  dev    : trades={dev_t} wr={dev_wr:.1f}% ending=${dev_e:,.2f}")
    print(f"  lockbox: trades={lb_t} wr={lb_wr:.1f}% ending=${lb_e:,.2f}")

    dev_curve = dev_result.get("equity_curve") or equity_curve_from_trade_log(dev_result["trade_log"], 1000.0)
    lb_curve = lb_result.get("equity_curve") or equity_curve_from_trade_log(lb_result["trade_log"], 1000.0)
    dev_dd_pct, dev_dd_dollars, dev_peak, dev_trough = max_drawdown(dev_curve)
    lb_dd_pct, lb_dd_dollars, lb_peak, lb_trough = max_drawdown(lb_curve)
    print(f"  dev DD : -{dev_dd_pct:.1f}% (-${dev_dd_dollars:,.2f}), peak {dev_peak}, trough {dev_trough}")
    print(f"  lockbox DD: -{lb_dd_pct:.1f}% (-${lb_dd_dollars:,.2f}), peak {lb_peak}, trough {lb_trough}")
    print()


print("=" * 70)
print("3-BRICK (original SL/TP: SL=60 pips, TP=60/120/180, T4 runner)")
print("=" * 70)
for label, gate_sign in [("TEST A (Jerk>0)", 1), ("TEST B (Jerk<0)", -1)]:
    print(f"\n--- {label} ---")
    dev_result = run_gate_only_backtest(dev, 1000.0, gate_sign=gate_sign)
    lb_result = run_gate_only_backtest(lockbox, 1000.0, gate_sign=gate_sign)
    dev_result["equity_curve"] = equity_curve_from_trade_log(dev_result["trade_log"], 1000.0)
    lb_result["equity_curve"] = equity_curve_from_trade_log(lb_result["trade_log"], 1000.0)
    report(label, dev_result, lb_result, summarize_3brick)

print("=" * 70)
print(f"4-BRICK (SL={SL_BRICKS} bricks/{SL_PIPS:.0f} pips, TP bricks={TP_BRICKS}, TP pips={TP_PIPS})")
print("=" * 70)
for label, gate_sign in [("TEST A (Jerk>0)", 1), ("TEST B (Jerk<0)", -1)]:
    print(f"\n--- {label} ---")
    dev_result = run_gate_only_4bricksl_backtest(dev, 1000.0, gate_sign=gate_sign)
    lb_result = run_gate_only_4bricksl_backtest(lockbox, 1000.0, gate_sign=gate_sign)
    report(label, dev_result, lb_result, summarize_3brick)
