#!/usr/bin/env python3
"""
rc96_only_jerk_cci_3yr_test.py

Current live rule with RC(8) removed entirely, per request: RC(96)
takes over as the ONLY RC source -- Jerk dual-agreement direction,
RC(96)+brick+Jerk exit (same structure as the real live rule, just
RC(96) standing in for RC(8) everywhere, no separate RC8/RC96
agreement gate since there's only one RC period now), CCI(14) entry
gate unchanged. Standard ~3.2yr dataset.
"""
import sys
from pathlib import Path

import pandas as pd

sys.path.insert(0, str(Path(__file__).parent))
from data_ingestion import load_time_series
from renko_generator import generate_renko_bricks, BRICK_SIZE_PIPS, PIP_SIZE_USDJPY, DECIMALS
from cci_generator import compute_cci, cci_allows_direction
from rc_period_sweep import load_multiperiod_dump, align_rc_period
from rc96_wick_direction_test import max_drawdown
import zeus_backtest as zb

RAW_DIR = Path(__file__).parent / "data" / "raw"
MULTI_PERIOD_FILE = RAW_DIR / "rc_history_multiperiod.csv"
JERK_MULTI_PERIOD_FILE = RAW_DIR / "jerk_history_multiperiod.csv"
JERK_CLAMP_MAX = 25.0


def load_period_col(path, col, tz="UTC"):
    df = pd.read_csv(path, sep=";")
    df["timestamp"] = pd.to_datetime(df["timestamp"], format="%Y.%m.%d %H:%M", errors="coerce")
    df = df.dropna(subset=["timestamp"])
    df["timestamp"] = df["timestamp"].dt.tz_localize(tz)
    df = df.sort_values("timestamp", kind="stable").drop_duplicates(subset=["timestamp"], keep="last")
    sub = df[["timestamp", col]].dropna(subset=[col]).copy()
    sub["jerk_value"] = sub[col].clip(-JERK_CLAMP_MAX, JERK_CLAMP_MAX)
    return sub[["timestamp", "jerk_value"]]


def rc96_cci_direction(row, slots):
    rc = zb.rc_dir(row["rc_value"])  # rc_value IS rc96 in this script
    jerk = zb.jerk_dir(row["jerk_value"])
    entry_dir = 0
    if rc < 0 and jerk == -1:
        entry_dir = -1
    elif rc > 0 and jerk == 1:
        entry_dir = 1
    if entry_dir == 0:
        return 0
    if not cci_allows_direction(entry_dir, row["cci_value"]):
        return 0
    return entry_dir


def equity_curve_from_trade_log(trade_log, starting_balance):
    curve = [(None, starting_balance)]
    eq = starting_balance
    for t in trade_log:
        eq += t["pnl"]
        curve.append((t["exit_timestamp"], eq))
    return curve


def summarize(result: dict) -> tuple[int, float, float]:
    tl = result["trade_log"]
    wins = sum(1 for t in tl if t["pnl"] > 0)
    wr = wins / len(tl) * 100 if tl else float("nan")
    return len(tl), wr, result["ending_equity"]


if __name__ == "__main__":
    print("Building dataset (standard ~3.2-year USDJPY_M1.csv, synthetic Renko)...")
    raw = load_time_series(RAW_DIR / "USDJPY_M1.csv")
    brick_size = BRICK_SIZE_PIPS * PIP_SIZE_USDJPY
    renko = generate_renko_bricks(raw, brick_size, decimals=DECIMALS)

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

    print("=== RC(96) + Jerk + CCI -- RC(8) removed entirely, standard ~3.2yr dataset ===")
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
