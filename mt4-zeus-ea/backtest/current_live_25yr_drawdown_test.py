#!/usr/bin/env python3
"""
current_live_25yr_drawdown_test.py

Current live rule (RC(8)+RC(96)+Jerk(5)+CCI(14)) on the full real 25-year
offline Renko OHLC history, same 85/15 dev/lockbox split basis as
rc96_brick_4bricksl_25yr_test.py, WITH max drawdown tracked -- this
number was never computed anywhere else in the project (every prior
current-live backtest either didn't track drawdown or only ran on the
standard 3.2yr dataset). Built for a direct, full side-by-side against
rc96_brick_4bricksl_25yr_test.py's already-recorded numbers.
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


def rc8_rc96_cci_direction(row, slots):
    rc8 = zb.rc_dir(row["rc_value"])
    rc96 = zb.rc_dir(row["rc96_value"])
    jerk = zb.jerk_dir(row["jerk_value"])
    entry_dir = 0
    if rc8 < 0 and jerk == -1:
        entry_dir = -1
    elif rc8 > 0 and jerk == 1:
        entry_dir = 1
    if entry_dir == 0:
        return 0
    if rc96 != entry_dir:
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


print("Loading the REAL offline Renko chart's OHLC history (~25 years)...")
renko = load_real_renko(RAW_DIR / "renko_ohlc_history.csv")
print(f"  {len(renko)} real bricks after dropping the seed-fill rows")

jerk5 = load_period_col(JERK_MULTI_PERIOD_FILE, "jerk_p5")
left = renko.sort_values("timestamp", kind="stable").reset_index(drop=True)
right = jerk5.sort_values("timestamp", kind="stable").reset_index(drop=True)
renko = pd.merge_asof(left, right, on="timestamp", direction="backward")
renko = compute_cci(renko)

dump = load_multiperiod_dump(MULTI_PERIOD_FILE)
renko_base = renko.sort_values("timestamp", kind="stable").reset_index(drop=True)
renko_p8 = align_rc_period(renko_base, dump, 8)
renko_p96 = align_rc_period(renko_base, dump, 96)
renko = renko_p8.copy()
renko["rc96_value"] = renko_p96["rc_value"].to_numpy()

usable = renko.dropna(subset=["rc_value", "rc96_value", "jerk_value", "cci_value"]).sort_values(
    "timestamp", kind="stable").reset_index(drop=True)
print(f"usable: {len(usable)} bricks\n")

n = len(usable)
split = int(n * 0.85)
dev = usable.iloc[:split].reset_index(drop=True)
lockbox = usable.iloc[split:].reset_index(drop=True)
print(f"dev: {len(dev)} | lockbox: {len(lockbox)}\n")

print("=== Current live (RC8+RC96+Jerk+CCI) -- full real 25yr dataset ===")
dev_result = zb.run_zeus_backtest(dev, 1000.0, direction_fn=rc8_rc96_cci_direction)
lb_result = zb.run_zeus_backtest(lockbox, 1000.0, direction_fn=rc8_rc96_cci_direction)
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
