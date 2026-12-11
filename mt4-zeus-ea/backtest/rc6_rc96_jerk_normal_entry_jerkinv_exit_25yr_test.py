#!/usr/bin/env python3
"""
rc6_rc96_jerk_normal_entry_jerkinv_exit_25yr_test.py

Same strategy as rc6_rc96_jerk_normal_entry_jerkinv_exit_3yr_test.py
(entry = RC(6)+RC(96)+Jerk(normal) triple-agreement; exit = RC(6)+
Jerk(INVERTED sign)+brick, RC(96) excluded, otherwise matching the
live EA's exit shape) -- but on the REAL offline Renko chart's full
~25-year OHLC history instead of the standard 3.2yr synthetic
dataset, mirroring rc6_rc96_jerk_normal_25yr_test.py.
"""
import sys
from pathlib import Path

import pandas as pd

sys.path.insert(0, str(Path(__file__).parent))
from real_renko_loader import load_real_renko
from rc_period_sweep import load_multiperiod_dump, align_rc_period
from rc96_wick_direction_test import max_drawdown
from jerk_gate_only_test import load_period_col
from rc6_rc96_jerk_normal_entry_jerkinv_exit_3yr_test import run_rc6_rc96_jerk_entry_normal_exit_inverted_backtest, summarize, RC_DUMP_FILE, JERK_MULTI_PERIOD_FILE

RAW_DIR = Path(__file__).parent / "data" / "raw"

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
    print(f"usable: {len(usable)} bricks\n")

    n = len(usable)
    split = int(n * 0.85)
    dev = usable.iloc[:split].reset_index(drop=True)
    lockbox = usable.iloc[split:].reset_index(drop=True)
    print(f"dev: {len(dev)} | lockbox: {len(lockbox)}\n")

    print("=== Entry: RC6+RC96+Jerk(normal) all agree | Exit: RC6+Jerk(INVERTED) agree, brick-confirmed, 4-brick SL/TP, full real 25yr dataset ===")
    dev_result = run_rc6_rc96_jerk_entry_normal_exit_inverted_backtest(dev, 1000.0)
    lb_result = run_rc6_rc96_jerk_entry_normal_exit_inverted_backtest(lockbox, 1000.0)
    dev_t, dev_wr, dev_e = summarize(dev_result)
    lb_t, lb_wr, lb_e = summarize(lb_result)
    print(f"  dev    : trades={dev_t} wr={dev_wr:.1f}% ending=${dev_e:,.2f}")
    print(f"  lockbox: trades={lb_t} wr={lb_wr:.1f}% ending=${lb_e:,.2f}")

    dev_dd_pct, dev_dd_dollars, dev_peak, dev_trough = max_drawdown(dev_result["equity_curve"])
    lb_dd_pct, lb_dd_dollars, lb_peak, lb_trough = max_drawdown(lb_result["equity_curve"])
    print(f"  dev DD : -{dev_dd_pct:.1f}% (-${dev_dd_dollars:,.2f}), peak {dev_peak}, trough {dev_trough}")
    print(f"  lockbox DD: -{lb_dd_pct:.1f}% (-${lb_dd_dollars:,.2f}), peak {lb_peak}, trough {lb_trough}")
