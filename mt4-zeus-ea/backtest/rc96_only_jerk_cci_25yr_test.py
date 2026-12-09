#!/usr/bin/env python3
"""
rc96_only_jerk_cci_25yr_test.py

Same as rc96_only_jerk_cci_3yr_test.py (current live rule with RC(8)
removed entirely, RC(96) standing in everywhere) but on the full real
25-year offline Renko OHLC history, same 85/15 split basis as the
other 25yr tests in this project, for direct comparison.
"""
import sys
from pathlib import Path

import pandas as pd

sys.path.insert(0, str(Path(__file__).parent))
from real_renko_loader import load_real_renko
from cci_generator import compute_cci, cci_allows_direction
from rc_period_sweep import load_multiperiod_dump, align_rc_period
from rc96_wick_direction_test import max_drawdown
import zeus_backtest as zb
from rc96_only_jerk_cci_3yr_test import rc96_cci_direction, equity_curve_from_trade_log, summarize, load_period_col

RAW_DIR = Path(__file__).parent / "data" / "raw"
MULTI_PERIOD_FILE = RAW_DIR / "rc_history_multiperiod.csv"
JERK_MULTI_PERIOD_FILE = RAW_DIR / "jerk_history_multiperiod.csv"

print("Loading the REAL offline Renko chart's OHLC history (~25 years)...")
renko = load_real_renko(RAW_DIR / "renko_ohlc_history.csv")
print(f"  {len(renko)} real bricks after dropping the seed-fill rows")

jerk5 = load_period_col(JERK_MULTI_PERIOD_FILE, "jerk_p5")
left = renko.sort_values("timestamp", kind="stable").reset_index(drop=True)
right = jerk5.sort_values("timestamp", kind="stable").reset_index(drop=True)
renko = pd.merge_asof(left, right, on="timestamp", direction="backward")
renko = compute_cci(renko)

dump = load_multiperiod_dump(MULTI_PERIOD_FILE)
renko = align_rc_period(renko.sort_values("timestamp", kind="stable").reset_index(drop=True), dump, 96)

usable = renko.dropna(subset=["rc_value", "jerk_value", "cci_value"]).sort_values(
    "timestamp", kind="stable").reset_index(drop=True)
print(f"usable: {len(usable)} bricks\n")

n = len(usable)
split = int(n * 0.85)
dev = usable.iloc[:split].reset_index(drop=True)
lockbox = usable.iloc[split:].reset_index(drop=True)
print(f"dev: {len(dev)} | lockbox: {len(lockbox)}\n")

print("=== RC(96) + Jerk + CCI -- RC(8) removed entirely, full real 25yr dataset ===")
dev_result = zb.run_zeus_backtest(dev, 1000.0, direction_fn=rc96_cci_direction)
lb_result = zb.run_zeus_backtest(lockbox, 1000.0, direction_fn=rc96_cci_direction)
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
