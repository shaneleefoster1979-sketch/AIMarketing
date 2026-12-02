#!/usr/bin/env python3
"""
strategy_comparison_yearly_3yr.py

Side-by-side year-by-year account balance for two strategies, both run
as ONE continuous backtest (not split into dev/lockbox) over the full
standard ~3.2-year dataset (USDJPY_M1.csv, synthetic Renko), so the
comparison is apples-to-apples on the exact same bricks:

  1. Current live strategy: RC(8) + Jerk dual-agreement, gated by
     RC(96) agreement + CCI, brick-confirmed (rc8_rc96_jerk_cci_test.py's
     rc8_rc96_cci_direction, via zeus_backtest.run_zeus_backtest).
  2. RC(96) + brick-direction alone, no Jerk/CCI/RC(8)
     (rc96_wick_direction_test.py's run_rc96_wick_backtest).

Both start at $1,000. Equity curve reconstructed from each trade log,
then year-end equity + that year's own non-compounded pnl reported.
"""
import sys
from pathlib import Path

import pandas as pd

sys.path.insert(0, str(Path(__file__).parent))
from data_ingestion import load_time_series
from renko_generator import generate_renko_bricks, BRICK_SIZE_PIPS, PIP_SIZE_USDJPY, DECIMALS
from cci_generator import compute_cci, cci_allows_direction
from rc_period_sweep import load_multiperiod_dump, align_rc_period
from rc96_wick_direction_test import run_rc96_wick_backtest, RC_PERIOD as RC96_PERIOD
import zeus_backtest as zb

RAW_DIR = Path(__file__).parent / "data" / "raw"
MULTI_PERIOD_FILE = RAW_DIR / "rc_history_multiperiod.csv"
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
        print(f"  {year}: pnl=${by_year_pnl[year]:>14,.2f}  year-end equity=${year_end_equity[year]:>16,.2f}")
    return year_end_equity


print("Building shared dataset (standard ~3.2-year USDJPY_M1.csv, synthetic Renko)...")
raw = load_time_series(RAW_DIR / "USDJPY_M1.csv")
brick_size = BRICK_SIZE_PIPS * PIP_SIZE_USDJPY
renko = generate_renko_bricks(raw, brick_size, decimals=DECIMALS)

# --- Strategy 1: current live (RC(8)+RC(96)+Jerk+CCI) ---
jerk5 = load_period_col(RAW_DIR / "jerk_history_multiperiod.csv", "jerk_p5")
left = renko.sort_values("timestamp", kind="stable").reset_index(drop=True)
right = jerk5.sort_values("timestamp", kind="stable").reset_index(drop=True)
renko_live = pd.merge_asof(left, right, on="timestamp", direction="backward")
renko_live = compute_cci(renko_live)

dump = load_multiperiod_dump(MULTI_PERIOD_FILE)
renko_base = renko_live.sort_values("timestamp", kind="stable").reset_index(drop=True)
renko_p8 = align_rc_period(renko_base, dump, RC_PRIMARY_PERIOD)
renko_p96 = align_rc_period(renko_base, dump, RC96_PERIOD)
renko_live = renko_p8.copy()
renko_live["rc96_value"] = renko_p96["rc_value"].to_numpy()

usable_live = renko_live.dropna(subset=["rc_value", "rc96_value", "jerk_value", "cci_value"]).sort_values(
    "timestamp", kind="stable").reset_index(drop=True)

result_live = zb.run_zeus_backtest(usable_live, starting_balance=1000.0, spread_pips=1.0,
                                    direction_fn=rc8_rc96_cci_direction)
curve_live = equity_curve_from_log(result_live["trade_log"], 1000.0)

# --- Strategy 2: RC(96) + brick-direction alone ---
renko_96 = align_rc_period(renko.sort_values("timestamp", kind="stable").reset_index(drop=True), dump, RC96_PERIOD)
usable_96 = renko_96.dropna(subset=["rc_value"]).sort_values("timestamp", kind="stable").reset_index(drop=True)
result_96 = run_rc96_wick_backtest(usable_96, 1000.0)
curve_96 = result_96["equity_curve"]

print(f"\nDataset span: {usable_live['timestamp'].iloc[0]} to {usable_live['timestamp'].iloc[-1]}\n")

le = yearly_report(curve_live, "Current live strategy (RC(8)+RC(96)+Jerk+CCI)")
print()
e96 = yearly_report(curve_96, "RC(96) + brick-direction alone")

print(f"\nFinal ending equity -- current live: ${result_live['ending_equity']:,.2f}  |  "
      f"RC(96)+brick: ${result_96['ending_equity']:,.2f}")
