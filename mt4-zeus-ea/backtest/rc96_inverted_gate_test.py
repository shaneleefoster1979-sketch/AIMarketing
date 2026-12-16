#!/usr/bin/env python3
"""
rc96_inverted_gate_test.py

Answers: "have we tried looking for buys when RC(96) is red (bearish)
and sells when RC(96) is blue (bullish) -- reversing the RC96 gate's
polarity, leaving CCI, brick, and Jerk exactly as they currently are?"

Checked the repo first: every existing "*inverted*" backtest script
(rc6_rc96_jerk_inverted_*, rc_jerk_inverted_dual_agreement_*, etc.) is
from an EARLIER architecture where RC(6)/RC(8) + RC(96) + Jerk were the
direction source and CCI didn't exist yet. None of them test this
exact, CURRENT architecture (CCI with the +-75 latch as the direction
source, brick confirmation, RC96 as a trend-agreement GATE, Jerk as a
GATE) with RC96's gate polarity flipped. So: no, this specific test
hasn't been run before -- this script runs it now, on the real 25yr
dataset, against a NORMAL (non-inverted) baseline for direct comparison.

Entry (both variants): CCI (latched +-75, same rule as the live EA) must
agree with the just-closed brick's direction, and Jerk must agree
(gate). RC96 then either agrees (NORMAL, matching the live EA) or must
DISAGREE (INVERTED, this test) -- only this one thing differs.

Exit (both variants, identical, simplified vs. the live EA's exact CCI
arm/trigger mechanics for tractability): 80-pip SL, 80/160/240-pip TP
ladder on T1-T3 (T4 uncapped runner), breakeven after T1, and a shared
stop-and-reverse exit whenever a fresh valid entry signal fires in the
opposite direction. Same 4-leg weights (20/25/25/30) and position-sizing
convention as every other backtest in this project.
"""
import sys
from pathlib import Path

import numpy as np
import pandas as pd

sys.path.insert(0, str(Path(__file__).parent))
from real_renko_loader import load_real_renko
from rc_period_sweep import load_multiperiod_dump, align_rc_period
from cci_generator import compute_cci
from rc96_wick_direction_test import max_drawdown
import zeus_backtest as zb

RAW_DIR = Path(__file__).parent / "data" / "raw"
STARTING_BALANCE = 1000.0
SPREAD_PIPS = 1.0
PIP = zb.PIP_SIZE_USDJPY
JERK_CLAMP = 25.0

STOP_LOSS_PIPS = 80.0
TP_PIPS = [80.0, 160.0, 240.0, None]
WEIGHTS = zb.ZEUS_WEIGHTS
CCI_BUY_THRESHOLD = -75
CCI_SELL_THRESHOLD = 75

print("Loading the REAL offline Renko chart's OHLC history (~25 years)...")
renko = load_real_renko(RAW_DIR / "renko_ohlc_history.csv")
n = len(renko)
print(f"  {n} real bricks after dropping the seed-fill rows")

close = renko["close"].to_numpy(dtype=float)
open_ = renko["open"].to_numpy(dtype=float)
ts = renko["timestamp"]
brick_dir = np.where(close > open_, 1, -1)

dump = load_multiperiod_dump(RAW_DIR / "rc_history_multiperiod_p6.csv")
renko_sorted = renko.sort_values("timestamp", kind="stable").reset_index(drop=True)
renko_rc = align_rc_period(renko_sorted, dump, 96)
rc_val = renko_rc["rc_value"].to_numpy(dtype=float)
rc96_dir = np.where(np.isnan(rc_val), 0, np.where(rc_val > 0, 1, np.where(rc_val < 0, -1, 0)))

renko_cci = compute_cci(renko, period=14)
cci_val = renko_cci["cci_value"].to_numpy(dtype=float)

jerk_df = pd.read_csv(RAW_DIR / "jerk_history.csv", sep=";")
jerk_df["timestamp"] = pd.to_datetime(jerk_df["timestamp"], format="%Y.%m.%d %H:%M", errors="coerce")
jerk_df = jerk_df.dropna(subset=["timestamp"]).sort_values("timestamp", kind="stable")
jerk_df["timestamp"] = jerk_df["timestamp"].dt.tz_localize("UTC")
jerk_merged = pd.merge_asof(renko_sorted[["timestamp"]], jerk_df, on="timestamp", direction="backward")
jerk_raw = jerk_merged["jerk"].clip(-JERK_CLAMP, JERK_CLAMP).to_numpy(dtype=float)
jerk_dir = np.where(np.isnan(jerk_raw), 0, np.where(jerk_raw > 0, 1, np.where(jerk_raw < 0, -1, 0)))

print("Computing latched CCI direction (+-75 trigger, same as the live EA)...")
cci_dir = np.zeros(n, dtype=int)
latch = 0
for i in range(n):
    c = cci_val[i]
    if not np.isnan(c):
        if c <= CCI_BUY_THRESHOLD and latch != 1:
            latch = 1
        elif c >= CCI_SELL_THRESHOLD and latch != -1:
            latch = -1
    cci_dir[i] = latch


def entry_dir_at(i, invert_rc96):
    cd = cci_dir[i]
    if cd == 0 or cd != brick_dir[i]:
        return 0
    rc = rc96_dir[i]
    if invert_rc96:
        if rc == 0 or rc != -cd:
            return 0
    else:
        if rc == 0 or rc != cd:
            return 0
    if jerk_dir[i] != cd:
        return 0
    return cd


def run_variant(invert_rc96: bool):
    equity = STARTING_BALANCE
    slots = [None, None, None, None]
    t1_was_open = False
    breakeven_triggered = False
    trade_log = []
    equity_curve = [(None, equity)]

    for i in range(n):
        if equity <= 0:
            break
        c = float(close[i])
        row_ts = ts.iloc[i]

        for idx, leg in enumerate(slots):
            if leg is None:
                continue
            hit = (leg["direction"] == 1 and c <= leg["stop"]) or (leg["direction"] == -1 and c >= leg["stop"])
            if hit:
                pips = (c - leg["entry_price"]) * leg["direction"] / PIP - SPREAD_PIPS
                pnl = pips * zb.pip_value_per_lot(leg["entry_price"]) * leg["lots"]
                equity += pnl
                trade_log.append({"leg": leg["label"], "pnl": pnl})
                equity_curve.append((row_ts, equity))
                slots[idx] = None

        if t1_was_open and not breakeven_triggered:
            if not any(leg is not None and leg["label"] == "T1" for leg in slots):
                for leg in slots:
                    if leg is not None:
                        leg["stop"] = leg["entry_price"]
                breakeven_triggered = True
                t1_was_open = False

        for idx, leg in enumerate(slots):
            if leg is None or leg["target"] is None:
                continue
            hit = (leg["direction"] == 1 and c >= leg["target"]) or (leg["direction"] == -1 and c <= leg["target"])
            if hit:
                pips = (c - leg["entry_price"]) * leg["direction"] / PIP - SPREAD_PIPS
                pnl = pips * zb.pip_value_per_lot(leg["entry_price"]) * leg["lots"]
                equity += pnl
                trade_log.append({"leg": leg["label"], "pnl": pnl})
                equity_curve.append((row_ts, equity))
                slots[idx] = None

        sig = entry_dir_at(i, invert_rc96)

        if sig != 0:
            open_dir = next((leg["direction"] for leg in slots if leg is not None), None)
            if open_dir is not None and sig == -open_dir:
                for idx, leg in enumerate(slots):
                    if leg is not None:
                        pips = (c - leg["entry_price"]) * leg["direction"] / PIP - SPREAD_PIPS
                        pnl = pips * zb.pip_value_per_lot(leg["entry_price"]) * leg["lots"]
                        equity += pnl
                        trade_log.append({"leg": leg["label"], "pnl": pnl})
                        equity_curve.append((row_ts, equity))
                        slots[idx] = None

        if all(leg is None for leg in slots):
            breakeven_triggered = False
            t1_was_open = False

        if sig != 0 and all(leg is None for leg in slots):
            for idx, (weight, tp_pips) in enumerate(zip(WEIGHTS, TP_PIPS)):
                lots = zb.get_lot_size(equity, weight, c)
                stop = c - sig * STOP_LOSS_PIPS * PIP
                target = (c + sig * tp_pips * PIP) if tp_pips is not None else None
                slots[idx] = {"label": f"T{idx+1}", "direction": sig, "entry_price": c,
                              "lots": lots, "stop": stop, "target": target}
            t1_was_open = True
            breakeven_triggered = False

    wins = sum(1 for t in trade_log if t["pnl"] > 0)
    wr = wins / len(trade_log) * 100 if trade_log else float("nan")
    dd_pct, dd_dollars, peak, trough = max_drawdown(equity_curve)
    return {"trades": len(trade_log), "wr": wr, "ending_equity": equity,
            "dd_pct": dd_pct, "dd_dollars": dd_dollars}


print("\nRunning NORMAL (RC96 agrees -- matches the live EA)...")
normal = run_variant(invert_rc96=False)
print("Running INVERTED (RC96 must disagree)...")
inverted = run_variant(invert_rc96=True)

print(f"\n{'Variant':<12} {'Trades':>7} {'WR':>7} {'Ending Equity':>18} {'Max DD':>18}")
print("-" * 68)
for name, r in [("NORMAL", normal), ("INVERTED", inverted)]:
    print(f"{name:<12} {r['trades']:>7} {r['wr']:>6.1f}% ${r['ending_equity']:>16,.2f} -{r['dd_pct']:>5.1f}% (-${r['dd_dollars']:,.2f})")
