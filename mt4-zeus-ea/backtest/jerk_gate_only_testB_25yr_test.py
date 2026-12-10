#!/usr/bin/env python3
"""
jerk_gate_only_testB_25yr_test.py

Reruns jerk_gate_only_test.py's "Test B" (RC alone sets direction,
brick-confirmed; Jerk's raw sign is a pure on/off gate -- trade only
when Jerk < 0; exit is RC-flip+brick only, no Jerk in the exit at all)
on the full real 25-year offline Renko OHLC history, same 85/15 split
basis as every other 25yr test in this project, with drawdown tracked
(the original 3.2yr script never tracked it either -- added when this
was last run, same addition carried over here).

RC period 8 via the multiperiod dump + align_rc_period (the proven
pipeline used by every other 25yr test here), not rc_generator.py's
single-period rc_history.csv, to stay consistent with every other 25yr
comparison and avoid any ambiguity about which period that file holds.
"""
import sys
from pathlib import Path

import pandas as pd

sys.path.insert(0, str(Path(__file__).parent))
from real_renko_loader import load_real_renko
from rc_period_sweep import load_multiperiod_dump, align_rc_period
from rc96_wick_direction_test import max_drawdown
from jerk_gate_only_test import run_gate_only_backtest, load_period_col, summarize

RAW_DIR = Path(__file__).parent / "data" / "raw"
MULTI_PERIOD_FILE = RAW_DIR / "rc_history_multiperiod.csv"
JERK_MULTI_PERIOD_FILE = RAW_DIR / "jerk_history_multiperiod.csv"


def equity_curve_from_trade_log(trade_log, starting_balance):
    curve = [(None, starting_balance)]
    eq = starting_balance
    for t in trade_log:
        eq += t["pnl"]
        curve.append((t["exit_timestamp"], eq))
    return curve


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
print(f"usable: {len(usable)} bricks\n")

n = len(usable)
split = int(n * 0.85)
dev = usable.iloc[:split].reset_index(drop=True)
lockbox = usable.iloc[split:].reset_index(drop=True)
print(f"dev: {len(dev)} | lockbox: {len(lockbox)}\n")

print("=== TEST B (Jerk<0 pure gate, RC+brick direction, RC-flip exit) -- full real 25yr dataset ===")
dev_result = run_gate_only_backtest(dev, 1000.0, gate_sign=-1)
lb_result = run_gate_only_backtest(lockbox, 1000.0, gate_sign=-1)
dev_t, dev_wr, dev_e = summarize(dev_result)
lb_t, lb_wr, lb_e = summarize(lb_result)
print(f"  dev    : trades={dev_t} wr={dev_wr:.1f}% ending=${dev_e:,.2f}")
print(f"  lockbox: trades={lb_t} wr={lb_wr:.1f}% ending=${lb_e:,.2f}")

dev_curve = equity_curve_from_trade_log(dev_result["trade_log"], 1000.0)
lb_curve = equity_curve_from_trade_log(lb_result["trade_log"], 1000.0)
dev_dd_pct, dev_dd_dollars, dev_peak, dev_trough = max_drawdown(dev_curve)
lb_dd_pct, lb_dd_dollars, lb_peak, lb_trough = max_drawdown(lb_curve)
print(f"\nLargest drawdown (peak-to-trough decline in running equity):")
print(f"  dev    : -{dev_dd_pct:.1f}% (-${dev_dd_dollars:,.2f}), peak {dev_peak}, trough {dev_trough}")
print(f"  lockbox: -{lb_dd_pct:.1f}% (-${lb_dd_dollars:,.2f}), peak {lb_peak}, trough {lb_trough}")
