#!/usr/bin/env python3
"""
rc96_brick_4bricksl_25yr_test.py

One-off exception, per explicit request ("run the 55 million one"):
reruns the 4-brick SL/TP variant (rc96_brick_4bricksl_3yr_test.py) on
the full ~25-year real offline Renko OHLC history and the SAME
dev/lockbox split as the original 3-brick test (rc96_wick_direction_test.py,
which produced the $55.6M dev / $67,223 lockbox numbers), for direct
comparison. Standard going forward remains the ~3.2-year dataset.
"""
import sys
from pathlib import Path

from rc96_brick_4bricksl_3yr_test import run_rc96_brick_4bricksl_backtest, summarize, SL_BRICKS, TP_BRICKS, SL_PIPS, TP_PIPS
from real_renko_loader import load_real_renko
from rc_period_sweep import load_multiperiod_dump, align_rc_period
from rc96_wick_direction_test import max_drawdown, run_rc96_wick_backtest, RAW_DIR, MULTI_PERIOD_FILE, RC_PERIOD

print("Loading the REAL offline Renko chart's OHLC history (~25 years)...")
renko = load_real_renko(RAW_DIR / "renko_ohlc_history.csv")
print(f"  {len(renko)} real bricks after dropping the seed-fill rows")

dump = load_multiperiod_dump(MULTI_PERIOD_FILE)
renko = align_rc_period(renko, dump, RC_PERIOD)

usable = renko.dropna(subset=["rc_value"]).sort_values("timestamp", kind="stable").reset_index(drop=True)
print(f"usable: {len(usable)} bricks  (SL={SL_BRICKS} bricks/{SL_PIPS:.0f} pips, "
      f"TP bricks={TP_BRICKS}, TP pips={TP_PIPS})\n")

n = len(usable)
split = int(n * 0.85)
dev = usable.iloc[:split].reset_index(drop=True)
lockbox = usable.iloc[split:].reset_index(drop=True)
print(f"dev: {len(dev)} | lockbox: {len(lockbox)}\n")

print("=== 3-brick original (reference) ===")
dev_ref = run_rc96_wick_backtest(dev, 1000.0)
lb_ref = run_rc96_wick_backtest(lockbox, 1000.0)
dev_rt, dev_rwr, dev_re = summarize(dev_ref)
lb_rt, lb_rwr, lb_re = summarize(lb_ref)
print(f"  dev    : trades={dev_rt} wr={dev_rwr:.1f}% ending=${dev_re:,.2f}")
print(f"  lockbox: trades={lb_rt} wr={lb_rwr:.1f}% ending=${lb_re:,.2f}")
dev_rdd_pct, dev_rdd_dollars, _, _ = max_drawdown(dev_ref["equity_curve"])
lb_rdd_pct, lb_rdd_dollars, _, _ = max_drawdown(lb_ref["equity_curve"])
print(f"  dev DD : -{dev_rdd_pct:.1f}% (-${dev_rdd_dollars:,.2f})  |  lockbox DD: -{lb_rdd_pct:.1f}% (-${lb_rdd_dollars:,.2f})")

print("\n=== 4-brick SL/TP variant ===")
dev_result = run_rc96_brick_4bricksl_backtest(dev, 1000.0)
lb_result = run_rc96_brick_4bricksl_backtest(lockbox, 1000.0)
dev_t, dev_wr, dev_e = summarize(dev_result)
lb_t, lb_wr, lb_e = summarize(lb_result)
print(f"  dev    : trades={dev_t} wr={dev_wr:.1f}% ending=${dev_e:,.2f}")
print(f"  lockbox: trades={lb_t} wr={lb_wr:.1f}% ending=${lb_e:,.2f}")
dev_dd_pct, dev_dd_dollars, dev_peak_ts, dev_trough_ts = max_drawdown(dev_result["equity_curve"])
lb_dd_pct, lb_dd_dollars, lb_peak_ts, lb_trough_ts = max_drawdown(lb_result["equity_curve"])
print(f"  dev DD : -{dev_dd_pct:.1f}% (-${dev_dd_dollars:,.2f}), peak {dev_peak_ts}, trough {dev_trough_ts}")
print(f"  lockbox DD: -{lb_dd_pct:.1f}% (-${lb_dd_dollars:,.2f}), peak {lb_peak_ts}, trough {lb_trough_ts}")
