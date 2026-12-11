#!/usr/bin/env python3
"""
rc96_brick_rsi_3yr_test.py

Reruns rc96_wick_rsi_test.py's strategy (RC(96) + brick direction,
gated by RSI: RSI<50 permits buy, RSI>50 permits sell) on the
STANDARD ~3.2-year dataset (USDJPY_M1.csv -> synthetic wickless Renko),
for direct comparison against the un-gated RC(96)+brick-direction
baseline (rc96_wick_direction_3yr_test.py) and every other gate tried
on this same signal (CCI plain/armed/cross-trigger/cross-exit).

Same 4-leg risk/reward, same dev/lockbox split, RSI_Period=14.
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from data_ingestion import load_time_series
from renko_generator import generate_renko_bricks, BRICK_SIZE_PIPS, PIP_SIZE_USDJPY, DECIMALS
from rc_period_sweep import load_multiperiod_dump, align_rc_period
from rsi_generator import compute_rsi
from rc96_wick_direction_test import max_drawdown, run_rc96_wick_backtest, RC_PERIOD
from rc96_wick_rsi_test import run_rc96_wick_rsi_backtest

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
renko = compute_rsi(renko)

usable = renko.dropna(subset=["rc_value", "rsi_value"]).sort_values("timestamp", kind="stable").reset_index(drop=True)
print(f"usable: {len(usable)} bricks\n")

n = len(usable)
split = int(n * 0.85)
dev = usable.iloc[:split].reset_index(drop=True)
lockbox = usable.iloc[split:].reset_index(drop=True)
print(f"dev: {len(dev)} | lockbox: {len(lockbox)}\n")

print(f"=== RC({RC_PERIOD}) + brick direction + RSI gate -- standard ~3.2yr dataset ===")
dev_result = run_rc96_wick_rsi_backtest(dev, 1000.0)
lb_result = run_rc96_wick_rsi_backtest(lockbox, 1000.0)
dev_t, dev_wr, dev_e = summarize(dev_result)
lb_t, lb_wr, lb_e = summarize(lb_result)
print(f"  dev    : trades={dev_t} wr={dev_wr:.1f}% ending=${dev_e:,.2f}")
print(f"  lockbox: trades={lb_t} wr={lb_wr:.1f}% ending=${lb_e:,.2f}")

dev_dd_pct, dev_dd_dollars, dev_peak_ts, dev_trough_ts = max_drawdown(dev_result["equity_curve"])
lb_dd_pct, lb_dd_dollars, lb_peak_ts, lb_trough_ts = max_drawdown(lb_result["equity_curve"])
print(f"\nLargest drawdown (peak-to-trough decline in running equity):")
print(f"  dev    : -{dev_dd_pct:.1f}% (-${dev_dd_dollars:,.2f}), peak at {dev_peak_ts}, trough at {dev_trough_ts}")
print(f"  lockbox: -{lb_dd_pct:.1f}% (-${lb_dd_dollars:,.2f}), peak at {lb_peak_ts}, trough at {lb_trough_ts}")

# How many RC(96)+brick-direction signals did the RSI gate actually veto?
dev_unfiltered = run_rc96_wick_backtest(dev, 1000.0)
lb_unfiltered = run_rc96_wick_backtest(lockbox, 1000.0)
dev_ut, dev_uwr, dev_ue = summarize(dev_unfiltered)
lb_ut, lb_uwr, lb_ue = summarize(lb_unfiltered)
print(f"\n=== reference: same signal, NO RSI gate ===")
print(f"  dev    : trades={dev_ut} wr={dev_uwr:.1f}% ending=${dev_ue:,.2f}")
print(f"  lockbox: trades={lb_ut} wr={lb_uwr:.1f}% ending=${lb_ue:,.2f}")
