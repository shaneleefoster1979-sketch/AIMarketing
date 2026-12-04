#!/usr/bin/env python3
"""
current_strategy_cci_period_sweep.py

Sweeps CCI_Period across 16, 18, 21, 24, 28, 32, 35 for the current live
strategy (RC(8)+RC(96)+Jerk+CCI), RC_Period held at 8 as requested. Same
dev/lockbox split, standard ~3.2-year dataset.
"""
import sys
from pathlib import Path

import pandas as pd

sys.path.insert(0, str(Path(__file__).parent))
from data_ingestion import load_time_series
from renko_generator import generate_renko_bricks, BRICK_SIZE_PIPS, PIP_SIZE_USDJPY, DECIMALS
from cci_generator import compute_cci, cci_allows_direction
from rc_period_sweep import load_multiperiod_dump, align_rc_period
import zeus_backtest as zb

RAW_DIR = Path(__file__).parent / "data" / "raw"
MULTI_PERIOD_FILE = RAW_DIR / "rc_history_multiperiod.csv"
JERK_CLAMP_MAX = 25.0
RC_PRIMARY_PERIOD = 8
RC_SECONDARY_PERIOD = 96
CCI_PERIODS_TO_SWEEP = [16, 18, 21, 24, 28, 32, 35]


def load_period_col(path, col, tz="UTC"):
    df = pd.read_csv(path, sep=";")
    df["timestamp"] = pd.to_datetime(df["timestamp"], format="%Y.%m.%d %H:%M", errors="coerce")
    df = df.dropna(subset=["timestamp"])
    df["timestamp"] = df["timestamp"].dt.tz_localize(tz)
    df = df.sort_values("timestamp", kind="stable").drop_duplicates(subset=["timestamp"], keep="last")
    sub = df[["timestamp", col]].dropna(subset=[col]).copy()
    sub["jerk_value"] = sub[col].clip(-JERK_CLAMP_MAX, JERK_CLAMP_MAX)
    return sub[["timestamp", "jerk_value"]]


def make_direction_fn():
    def direction_fn(row, slots):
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
    return direction_fn


def summarize(result: dict) -> tuple[int, float, float]:
    tl = result["trade_log"]
    wins = sum(1 for t in tl if t["pnl"] > 0)
    wr = wins / len(tl) * 100 if tl else float("nan")
    return len(tl), wr, result["ending_equity"]


print(f"Building base dataset (RC primary={RC_PRIMARY_PERIOD}, RC secondary={RC_SECONDARY_PERIOD}, Jerk period=5)...")
raw = load_time_series(RAW_DIR / "USDJPY_M1.csv")
brick_size = BRICK_SIZE_PIPS * PIP_SIZE_USDJPY
renko = generate_renko_bricks(raw, brick_size, decimals=DECIMALS)

jerk5 = load_period_col(RAW_DIR / "jerk_history_multiperiod.csv", "jerk_p5")
left = renko.sort_values("timestamp", kind="stable").reset_index(drop=True)
right = jerk5.sort_values("timestamp", kind="stable").reset_index(drop=True)
renko = pd.merge_asof(left, right, on="timestamp", direction="backward")

dump = load_multiperiod_dump(MULTI_PERIOD_FILE)
renko_base = renko.sort_values("timestamp", kind="stable").reset_index(drop=True)
renko_p8 = align_rc_period(renko_base, dump, RC_PRIMARY_PERIOD)
renko_p96 = align_rc_period(renko_base, dump, RC_SECONDARY_PERIOD)
renko = renko_p8.copy()
renko["rc96_value"] = renko_p96["rc_value"].to_numpy()

direction_fn = make_direction_fn()
results = []
for period in CCI_PERIODS_TO_SWEEP:
    usable = compute_cci(renko, period=period)
    usable = usable.dropna(subset=["rc_value", "rc96_value", "jerk_value", "cci_value"]).sort_values(
        "timestamp", kind="stable").reset_index(drop=True)

    n = len(usable)
    split = int(n * 0.85)
    dev = usable.iloc[:split].reset_index(drop=True)
    lockbox = usable.iloc[split:].reset_index(drop=True)

    dev_t, dev_wr, dev_e = summarize(zb.run_zeus_backtest(dev, 1000.0, spread_pips=1.0, direction_fn=direction_fn))
    lb_t, lb_wr, lb_e = summarize(zb.run_zeus_backtest(lockbox, 1000.0, spread_pips=1.0, direction_fn=direction_fn))

    results.append({
        "period": period, "usable": n,
        "dev_t": dev_t, "dev_wr": dev_wr, "dev_e": dev_e,
        "lb_t": lb_t, "lb_wr": lb_wr, "lb_e": lb_e,
    })
    print(f"CCI_Period={period:>3}  usable={n:>6}  "
          f"dev: trades={dev_t:>5} wr={dev_wr:>5.1f}% end=${dev_e:>14,.2f}  |  "
          f"lockbox: trades={lb_t:>4} wr={lb_wr:>5.1f}% end=${lb_e:>12,.2f}")

print()
print("=" * 110)
print(f"{'Period':>6} | {'Dev trades':>10} | {'Dev WR':>7} | {'Dev ending':>16} | {'LB trades':>9} | {'LB WR':>7} | {'LB ending':>14}")
for r in results:
    print(f"{r['period']:>6} | {r['dev_t']:>10} | {r['dev_wr']:>6.1f}% | ${r['dev_e']:>14,.2f} | "
          f"{r['lb_t']:>9} | {r['lb_wr']:>6.1f}% | ${r['lb_e']:>12,.2f}")
