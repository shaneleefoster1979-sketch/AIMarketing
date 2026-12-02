#!/usr/bin/env python3
"""
rc96_wick_direction_3yr_test.py

Reruns rc96_wick_direction_test.py's strategy (RC(96) sets direction,
confirmed by the brick's own Close-vs-Open direction -- no Jerk, no CCI,
no RC(8)) on the STANDARD ~3.2-year dataset (USDJPY_M1.csv -> synthetic
wickless Renko via renko_generator.py), the same dataset every other
RC(8)/Jerk/CCI test this session has used, for consistency.

Note: this signal only needs the brick's Close-vs-Open direction, which
is identical on the synthetic wickless reconstruction and the real
offline chart (wicks only affected the separate Wick Reversal arrow
pattern, which needed a real wick to fire at all) -- so unlike that
test, this one is NOT dependent on the real-OHLC dump, and rerunning it
on the standard dataset is straightforward.

Same 4-leg risk/reward, same dev/lockbox split, max drawdown tracked
the same way as the 27-year version.
"""
import sys
from pathlib import Path

import pandas as pd

sys.path.insert(0, str(Path(__file__).parent))
from data_ingestion import load_time_series
from renko_generator import generate_renko_bricks, BRICK_SIZE_PIPS, PIP_SIZE_USDJPY, DECIMALS
from rc_period_sweep import load_multiperiod_dump, align_rc_period
from rc96_wick_direction_test import run_rc96_wick_backtest, max_drawdown, RC_PERIOD

RAW_DIR = Path(__file__).parent / "data" / "raw"
MULTI_PERIOD_FILE = RAW_DIR / "rc_history_multiperiod.csv"


def summarize(result: dict) -> tuple[int, float, float]:
    tl = result["trade_log"]
    wins = sum(1 for t in tl if t["pnl"] > 0)
    wr = wins / len(tl) * 100 if tl else float("nan")
    return len(tl), wr, result["ending_equity"]


print("Building dataset (standard ~3.2-year USDJPY_M1.csv, synthetic Renko)...")
raw = load_time_series(RAW_DIR / "USDJPY_M1.csv")
brick_size = BRICK_SIZE_PIPS * PIP_SIZE_USDJPY
renko = generate_renko_bricks(raw, brick_size, decimals=DECIMALS)

dump = load_multiperiod_dump(MULTI_PERIOD_FILE)
renko = align_rc_period(renko, dump, RC_PERIOD)

usable = renko.dropna(subset=["rc_value"]).sort_values("timestamp", kind="stable").reset_index(drop=True)
print(f"usable: {len(usable)} bricks")
print(f"  date range: {usable['timestamp'].iloc[0]} to {usable['timestamp'].iloc[-1]} "
      f"({(usable['timestamp'].iloc[-1] - usable['timestamp'].iloc[0]).days / 365.25:.2f} years)\n")

n = len(usable)
split = int(n * 0.85)
dev = usable.iloc[:split].reset_index(drop=True)
lockbox = usable.iloc[split:].reset_index(drop=True)
print(f"dev: {len(dev)} ({dev['timestamp'].iloc[0]} to {dev['timestamp'].iloc[-1]}) | "
      f"lockbox: {len(lockbox)} ({lockbox['timestamp'].iloc[0]} to {lockbox['timestamp'].iloc[-1]})\n")

print(f"=== RC({RC_PERIOD}) + brick direction ONLY -- no Jerk, no CCI, no RC(8) -- standard ~3.2yr dataset ===")
dev_result = run_rc96_wick_backtest(dev, 1000.0)
lb_result = run_rc96_wick_backtest(lockbox, 1000.0)
dev_t, dev_wr, dev_e = summarize(dev_result)
lb_t, lb_wr, lb_e = summarize(lb_result)
print(f"  dev    : trades={dev_t} wr={dev_wr:.1f}% ending=${dev_e:,.2f}")
print(f"  lockbox: trades={lb_t} wr={lb_wr:.1f}% ending=${lb_e:,.2f}")

dev_dd_pct, dev_dd_dollars, dev_peak_ts, dev_trough_ts = max_drawdown(dev_result["equity_curve"])
lb_dd_pct, lb_dd_dollars, lb_peak_ts, lb_trough_ts = max_drawdown(lb_result["equity_curve"])
print(f"\nLargest drawdown (peak-to-trough decline in running equity):")
print(f"  dev    : -{dev_dd_pct:.1f}% (-${dev_dd_dollars:,.2f}), peak at {dev_peak_ts}, trough at {dev_trough_ts}")
print(f"  lockbox: -{lb_dd_pct:.1f}% (-${lb_dd_dollars:,.2f}), peak at {lb_peak_ts}, trough at {lb_trough_ts}")
