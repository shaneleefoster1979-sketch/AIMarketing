#!/usr/bin/env python3
"""
current_strategy_jerk_period_sweep_3yr_test.py

Sweeps Jerk_LPD_Period across 3, 7, 9, 11, 14 for the CURRENT live
strategy (Jerk Test B, matching ZeusAI.mq4 exactly as rewritten):
RC(96) alone sets entry direction, brick-confirmed; Jerk's raw sign is
a pure on/off gate (Jerk < 0 permits the trade, either direction);
exit is RC(96)-flip + brick only, no Jerk/CCI in the exit. SL/TP
widened to the 4-brick base (SL=4 bricks/80 pips, TP1/2/3=4/8/12
bricks/80/160/240 pips, TP4 uncapped runner) -- the live EA's current
defaults. Standard ~3.2yr dataset, dev/lockbox split, drawdown tracked.

Periods 3/7/9/11 come from a fresh MT4 dump (jerk_history_multiperiod_
p3_7_9_11.csv); period 14 from a separate single-period dump
(jerk_history_p14.csv) -- the existing jerk_history_multiperiod.csv
only ever had periods 5/16/20/25/32/45, none of which are in this sweep.
"""
import sys
from pathlib import Path

import pandas as pd

sys.path.insert(0, str(Path(__file__).parent))
from data_ingestion import load_time_series
from renko_generator import generate_renko_bricks, BRICK_SIZE_PIPS, PIP_SIZE_USDJPY, DECIMALS
from rc_period_sweep import load_multiperiod_dump, align_rc_period
from rc96_wick_direction_test import max_drawdown
from jerk_gate_only_4bricksl_3yr_test import run_gate_only_4bricksl_backtest, SL_BRICKS, TP_BRICKS, SL_PIPS, TP_PIPS

RAW_DIR = Path(__file__).parent / "data" / "raw"
MULTI_PERIOD_FILE = RAW_DIR / "rc_history_multiperiod.csv"
JERK_CLAMP_MAX = 25.0


def load_multiperiod_jerk_col(path, col, tz="UTC"):
    df = pd.read_csv(path, sep=";")
    df["timestamp"] = pd.to_datetime(df["timestamp"], format="%Y.%m.%d %H:%M", errors="coerce")
    df = df.dropna(subset=["timestamp"])
    df["timestamp"] = df["timestamp"].dt.tz_localize(tz)
    df = df.sort_values("timestamp", kind="stable").drop_duplicates(subset=["timestamp"], keep="last")
    sub = df[["timestamp", col]].dropna(subset=[col]).copy()
    sub["jerk_value"] = sub[col].clip(-JERK_CLAMP_MAX, JERK_CLAMP_MAX)
    return sub[["timestamp", "jerk_value"]]


def load_single_period_jerk(path, tz="UTC"):
    df = pd.read_csv(path, sep=";")
    df["timestamp"] = pd.to_datetime(df["timestamp"], format="%Y.%m.%d %H:%M", errors="coerce")
    df = df.dropna(subset=["timestamp"])
    df["timestamp"] = df["timestamp"].dt.tz_localize(tz)
    df = df.sort_values("timestamp", kind="stable").drop_duplicates(subset=["timestamp"], keep="last")
    sub = df[["timestamp", "jerk"]].dropna(subset=["jerk"]).copy()
    sub["jerk_value"] = sub["jerk"].clip(-JERK_CLAMP_MAX, JERK_CLAMP_MAX)
    return sub[["timestamp", "jerk_value"]]


def summarize(result: dict) -> tuple[int, float, float]:
    tl = result["trade_log"]
    wins = sum(1 for t in tl if t["pnl"] > 0)
    wr = wins / len(tl) * 100 if tl else float("nan")
    return len(tl), wr, result["ending_equity"]


print("Building dataset (standard ~3.2-year USDJPY_M1.csv, synthetic Renko, RC period 96)...")
raw = load_time_series(RAW_DIR / "USDJPY_M1.csv")
brick_size = BRICK_SIZE_PIPS * PIP_SIZE_USDJPY
renko_base = generate_renko_bricks(raw, brick_size, decimals=DECIMALS)

dump = load_multiperiod_dump(MULTI_PERIOD_FILE)
renko_base = align_rc_period(renko_base.sort_values("timestamp", kind="stable").reset_index(drop=True), dump, 96)

jerk_sources = {
    3:  ("multiperiod", "jerk_p3"),
    7:  ("multiperiod", "jerk_p7"),
    9:  ("multiperiod", "jerk_p9"),
    11: ("multiperiod", "jerk_p11"),
    14: ("single", None),
}

multiperiod_jerk = pd.read_csv(RAW_DIR / "jerk_history_multiperiod_p3_7_9_11.csv", sep=";", nrows=0)
print(f"multiperiod jerk columns available: {list(multiperiod_jerk.columns)}")

print(f"\n=== Jerk LPD period sweep -- current strategy (RC96 Test B, 4-brick SL/TP) ===")
print(f"SL={SL_BRICKS} bricks/{SL_PIPS:.0f} pips, TP bricks={TP_BRICKS}, TP pips={TP_PIPS}\n")

results = []
for period in [3, 7, 9, 11, 14]:
    kind, col = jerk_sources[period]
    if kind == "multiperiod":
        jerk = load_multiperiod_jerk_col(RAW_DIR / "jerk_history_multiperiod_p3_7_9_11.csv", col)
    else:
        jerk = load_single_period_jerk(RAW_DIR / "jerk_history_p14.csv")

    left = renko_base.sort_values("timestamp", kind="stable").reset_index(drop=True)
    right = jerk.sort_values("timestamp", kind="stable").reset_index(drop=True)
    renko = pd.merge_asof(left, right, on="timestamp", direction="backward")

    usable = renko.dropna(subset=["rc_value", "jerk_value"]).sort_values(
        "timestamp", kind="stable").reset_index(drop=True)

    n = len(usable)
    split = int(n * 0.85)
    dev = usable.iloc[:split].reset_index(drop=True)
    lockbox = usable.iloc[split:].reset_index(drop=True)

    dev_result = run_gate_only_4bricksl_backtest(dev, 1000.0, gate_sign=-1)
    lb_result = run_gate_only_4bricksl_backtest(lockbox, 1000.0, gate_sign=-1)
    dev_t, dev_wr, dev_e = summarize(dev_result)
    lb_t, lb_wr, lb_e = summarize(lb_result)
    dev_dd_pct, dev_dd_dollars, _, _ = max_drawdown(dev_result["equity_curve"])
    lb_dd_pct, lb_dd_dollars, _, _ = max_drawdown(lb_result["equity_curve"])

    results.append({
        "period": period, "usable": n,
        "dev_t": dev_t, "dev_wr": dev_wr, "dev_e": dev_e, "dev_dd": dev_dd_pct, "dev_dd_d": dev_dd_dollars,
        "lb_t": lb_t, "lb_wr": lb_wr, "lb_e": lb_e, "lb_dd": lb_dd_pct, "lb_dd_d": lb_dd_dollars,
    })
    print(f"Jerk_LPD_Period={period:>3}  usable={n:>6}  "
          f"dev: trades={dev_t:>4} wr={dev_wr:>5.1f}% end=${dev_e:>14,.2f} dd=-{dev_dd_pct:>5.1f}%  |  "
          f"lockbox: trades={lb_t:>3} wr={lb_wr:>5.1f}% end=${lb_e:>12,.2f} dd=-{lb_dd_pct:>5.1f}%")

print()
print("=" * 130)
print(f"{'Period':>6} | {'Dev trades':>10} | {'Dev WR':>7} | {'Dev ending':>16} | {'Dev DD':>8} | "
      f"{'LB trades':>9} | {'LB WR':>7} | {'LB ending':>14} | {'LB DD':>8}")
for r in results:
    print(f"{r['period']:>6} | {r['dev_t']:>10} | {r['dev_wr']:>6.1f}% | ${r['dev_e']:>14,.2f} | -{r['dev_dd']:>6.1f}% | "
          f"{r['lb_t']:>9} | {r['lb_wr']:>6.1f}% | ${r['lb_e']:>12,.2f} | -{r['lb_dd']:>6.1f}%")
