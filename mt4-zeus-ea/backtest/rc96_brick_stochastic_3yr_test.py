#!/usr/bin/env python3
"""
rc96_brick_stochastic_3yr_test.py

Reruns both Stochastic gate polarities on RC(96)+brick-direction, on
the STANDARD ~3.2-year dataset: %K<50=buy/%K>50=sell, and the inverted
%K>50=buy/%K<50=sell. Same 4-leg risk/reward, same dev/lockbox split,
Stochastic(5,3,3) matching the uploaded indicator's defaults.
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from data_ingestion import load_time_series
from renko_generator import generate_renko_bricks, BRICK_SIZE_PIPS, PIP_SIZE_USDJPY, DECIMALS
from rc_period_sweep import load_multiperiod_dump, align_rc_period
from stochastic_generator import compute_stochastic
from rc96_wick_direction_test import max_drawdown, run_rc96_wick_backtest, RC_PERIOD
from rc96_wick_stochastic_test import run_rc96_wick_stochastic_backtest
from rc96_wick_stochastic_inverted_test import run_rc96_wick_stochastic_inverted_backtest

RAW_DIR = Path(__file__).parent / "data" / "raw"
MULTI_PERIOD_FILE = RAW_DIR / "rc_history_multiperiod.csv"


def summarize(result: dict) -> tuple[int, float, float]:
    tl = result["trade_log"]
    wins = sum(1 for t in tl if t["pnl"] > 0)
    wr = wins / len(tl) * 100 if tl else float("nan")
    return len(tl), wr, result["ending_equity"]


def report(label, dev_result, lb_result):
    dev_t, dev_wr, dev_e = summarize(dev_result)
    lb_t, lb_wr, lb_e = summarize(lb_result)
    print(f"  dev    : trades={dev_t} wr={dev_wr:.1f}% ending=${dev_e:,.2f}")
    print(f"  lockbox: trades={lb_t} wr={lb_wr:.1f}% ending=${lb_e:,.2f}")
    dev_dd_pct, dev_dd_dollars, dev_peak_ts, dev_trough_ts = max_drawdown(dev_result["equity_curve"])
    lb_dd_pct, lb_dd_dollars, lb_peak_ts, lb_trough_ts = max_drawdown(lb_result["equity_curve"])
    print(f"  dev DD : -{dev_dd_pct:.1f}% (-${dev_dd_dollars:,.2f}), peak at {dev_peak_ts}, trough at {dev_trough_ts}")
    print(f"  lockbox DD: -{lb_dd_pct:.1f}% (-${lb_dd_dollars:,.2f}), peak at {lb_peak_ts}, trough at {lb_trough_ts}")
    print()


print("Building dataset (standard ~3.2-year USDJPY_M1.csv, synthetic Renko)...")
raw = load_time_series(RAW_DIR / "USDJPY_M1.csv")
brick_size = BRICK_SIZE_PIPS * PIP_SIZE_USDJPY
renko = generate_renko_bricks(raw, brick_size, decimals=DECIMALS)

dump = load_multiperiod_dump(MULTI_PERIOD_FILE)
renko = align_rc_period(renko, dump, RC_PERIOD)
renko = compute_stochastic(renko)

usable = renko.dropna(subset=["rc_value", "stoch_k"]).sort_values("timestamp", kind="stable").reset_index(drop=True)
print(f"usable: {len(usable)} bricks\n")

n = len(usable)
split = int(n * 0.85)
dev = usable.iloc[:split].reset_index(drop=True)
lockbox = usable.iloc[split:].reset_index(drop=True)
print(f"dev: {len(dev)} | lockbox: {len(lockbox)}\n")

print(f"=== reference: RC({RC_PERIOD}) + brick direction, NO gate ===")
dev_ref = run_rc96_wick_backtest(dev, 1000.0)
lb_ref = run_rc96_wick_backtest(lockbox, 1000.0)
report("reference", dev_ref, lb_ref)

print(f"=== RC({RC_PERIOD}) + brick direction + Stochastic gate (%K<50=buy, %K>50=sell) ===")
dev_result = run_rc96_wick_stochastic_backtest(dev, 1000.0)
lb_result = run_rc96_wick_stochastic_backtest(lockbox, 1000.0)
report("stochastic", dev_result, lb_result)

print(f"=== RC({RC_PERIOD}) + brick direction + INVERTED Stochastic gate (%K>50=buy, %K<50=sell) ===")
dev_result_inv = run_rc96_wick_stochastic_inverted_backtest(dev, 1000.0)
lb_result_inv = run_rc96_wick_stochastic_inverted_backtest(lockbox, 1000.0)
report("stochastic inverted", dev_result_inv, lb_result_inv)
