#!/usr/bin/env python3
"""
strategy_comparison_yearly_25yr.py

One-off exception, per explicit request: same side-by-side comparison as
strategy_comparison_yearly_3yr.py (current live RC(8)+RC(96)+Jerk+CCI vs.
RC(96)+brick-direction alone), but run on the full ~25-year real offline
Renko OHLC history instead of the standard ~3.2-year dataset. Both
strategies run as ONE continuous backtest over the same real bricks.
"""
import sys
from pathlib import Path

import pandas as pd

sys.path.insert(0, str(Path(__file__).parent))
from real_renko_loader import load_real_renko
from cci_generator import compute_cci, cci_allows_direction
from rc_period_sweep import load_multiperiod_dump, align_rc_period
from rc96_wick_direction_test import run_rc96_wick_backtest, RAW_DIR, MULTI_PERIOD_FILE, RC_PERIOD as RC96_PERIOD
import zeus_backtest as zb

JERK_CLAMP_MAX = 25.0
RC_PRIMARY_PERIOD = 8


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


def equity_curve_from_log(trade_log, starting_balance):
    equity = starting_balance
    curve = [(None, equity)]
    for r in trade_log:
        equity += r["pnl"]
        curve.append((r["exit_timestamp"], equity))
    return curve


def yearly_report(equity_curve, label):
    by_year_pnl: dict[int, float] = {}
    year_end_equity: dict[int, float] = {}
    prev_equity = equity_curve[0][1]
    for ts, eq in equity_curve[1:]:
        year = pd.Timestamp(ts).year
        by_year_pnl[year] = by_year_pnl.get(year, 0.0) + (eq - prev_equity)
        year_end_equity[year] = eq
        prev_equity = eq
    print(f"--- {label} ---")
    for year in sorted(year_end_equity.keys()):
        print(f"  {year}: pnl=${by_year_pnl[year]:>16,.2f}  year-end equity=${year_end_equity[year]:>18,.2f}")
    return year_end_equity


print("Loading the REAL offline Renko chart's OHLC history (~25 years)...")
renko = load_real_renko(RAW_DIR / "renko_ohlc_history.csv")
print(f"  {len(renko)} real bricks after dropping the seed-fill rows")

dump = load_multiperiod_dump(MULTI_PERIOD_FILE)
jerk5 = load_period_col(RAW_DIR / "jerk_history_multiperiod.csv", "jerk_p5")

# --- Strategy 1: current live (RC(8)+RC(96)+Jerk+CCI) ---
renko_base = renko.sort_values("timestamp", kind="stable").reset_index(drop=True)
renko_live = compute_cci(renko_base)
left = renko_live.sort_values("timestamp", kind="stable").reset_index(drop=True)
right = jerk5.sort_values("timestamp", kind="stable").reset_index(drop=True)
renko_live = pd.merge_asof(left, right, on="timestamp", direction="backward")

renko_p8 = align_rc_period(renko_live, dump, RC_PRIMARY_PERIOD)
renko_p96 = align_rc_period(renko_live, dump, RC96_PERIOD)
renko_live = renko_p8.copy()
renko_live["rc96_value"] = renko_p96["rc_value"].to_numpy()

usable_live = renko_live.dropna(subset=["rc_value", "rc96_value", "jerk_value", "cci_value"]).sort_values(
    "timestamp", kind="stable").reset_index(drop=True)
print(f"  usable (current live, needs RC8+RC96+Jerk+CCI all present): {len(usable_live)} bricks")

result_live = zb.run_zeus_backtest(usable_live, starting_balance=1000.0, spread_pips=1.0,
                                    direction_fn=rc8_rc96_cci_direction)
curve_live = equity_curve_from_log(result_live["trade_log"], 1000.0)

# --- Strategy 2: RC(96) + brick-direction alone ---
renko_96 = align_rc_period(renko_base, dump, RC96_PERIOD)
usable_96 = renko_96.dropna(subset=["rc_value"]).sort_values("timestamp", kind="stable").reset_index(drop=True)
print(f"  usable (RC(96)+brick alone, needs only RC96): {len(usable_96)} bricks")
result_96 = run_rc96_wick_backtest(usable_96, 1000.0)
curve_96 = result_96["equity_curve"]

print(f"\nDataset span: {usable_live['timestamp'].iloc[0]} to {usable_live['timestamp'].iloc[-1]}\n")

le = yearly_report(curve_live, "Current live strategy (RC(8)+RC(96)+Jerk+CCI)")
print()
e96 = yearly_report(curve_96, "RC(96) + brick-direction alone")

print(f"\nFinal ending equity -- current live: ${result_live['ending_equity']:,.2f}  |  "
      f"RC(96)+brick: ${result_96['ending_equity']:,.2f}")
