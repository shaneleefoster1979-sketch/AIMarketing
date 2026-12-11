#!/usr/bin/env python3
"""
rc_jerk_inverted_dual_agreement_3yr_test.py

RC(X) + Jerk dual-agreement (both must independently agree before
entry, brick-confirmed) -- same architecture as the original live rule
(zeus_backtest.run_zeus_backtest's default), but with Jerk's sign
convention INVERTED per request: Jerk < 0 -> buy side, Jerk > 0 ->
sell side (the mean-reversion read, opposite of jerk_dir()'s current
momentum convention). Applied consistently on both entry AND exit
(exit is RC-flip + brick + Jerk(inverted), mirroring the triple-check
exit the standard architecture uses) -- not reusing run_zeus_backtest,
since it only lets a custom direction_fn override entry, not exit's
jerk sign.

No CCI, no second RC period -- the plain two-indicator dual-agreement
rule, standard ~3.2yr dataset, dev/lockbox split, drawdown tracked.
Run once per RC period requested.
"""
import sys
from pathlib import Path

import pandas as pd

sys.path.insert(0, str(Path(__file__).parent))
from data_ingestion import load_time_series
from renko_generator import generate_renko_bricks, BRICK_SIZE_PIPS, PIP_SIZE_USDJPY, DECIMALS
from rc_period_sweep import load_multiperiod_dump, align_rc_period
from jerk_gate_only_test import load_period_col
from rc96_wick_direction_test import max_drawdown
import zeus_backtest as zb

RAW_DIR = Path(__file__).parent / "data" / "raw"
MULTI_PERIOD_FILE = RAW_DIR / "rc_history_multiperiod.csv"
RC6_DUMP_FILE = RAW_DIR / "rc_history_multiperiod_p6.csv"
JERK_MULTI_PERIOD_FILE = RAW_DIR / "jerk_history_multiperiod.csv"


def jerk_dir_inverted(jerk_value) -> int:
    if pd.isna(jerk_value):
        return 0
    if jerk_value < 0:
        return 1   # Jerk below zero -> buy side (inverted/mean-reversion read)
    if jerk_value > 0:
        return -1  # Jerk above zero -> sell side
    return 0


def run_rc_jerk_inverted_backtest(df: pd.DataFrame, starting_balance: float, spread_pips: float = 1.0) -> dict:
    equity = starting_balance
    slots: list[dict | None] = [None, None, None, None]
    t1_was_open = False
    breakeven_triggered = False
    trade_log: list[dict] = []
    equity_curve: list[tuple] = [(None, equity)]

    for i in range(len(df)):
        if equity <= 0:
            break
        row = df.iloc[i]
        close, open_ = float(row["close"]), float(row["open"])
        ts = row["timestamp"]
        brick_dir = 1 if close > open_ else -1
        rc = zb.rc_dir(row["rc_value"])
        jerk = jerk_dir_inverted(row["jerk_value"])

        # 1. Virtual SL
        for idx, leg in enumerate(slots):
            if leg is None:
                continue
            hit = (leg["direction"] == 1 and close <= leg["stop"]) or (leg["direction"] == -1 and close >= leg["stop"])
            if hit:
                pnl, record = zb._close_leg(leg, close, ts, "stop", spread_pips)
                equity += pnl
                trade_log.append(record)
                equity_curve.append((ts, equity))
                slots[idx] = None

        # 2. Break-even once T1 is gone
        if t1_was_open and not breakeven_triggered:
            t1_exists = any(leg is not None and leg["label"] == "T1" for leg in slots)
            if not t1_exists:
                for leg in slots:
                    if leg is not None:
                        leg["stop"] = leg["entry_price"]
                breakeven_triggered = True
                t1_was_open = False

        # 3. Virtual TP
        for idx, leg in enumerate(slots):
            if leg is None or leg["target"] is None:
                continue
            hit = (leg["direction"] == 1 and close >= leg["target"]) or (leg["direction"] == -1 and close <= leg["target"])
            if hit:
                pnl, record = zb._close_leg(leg, close, ts, "target", spread_pips)
                equity += pnl
                trade_log.append(record)
                equity_curve.append((ts, equity))
                slots[idx] = None

        # 4. Exit -- RC flips against the open direction, brick-confirmed,
        # Jerk(inverted) confirming the reversal too (same triple-check
        # pattern the standard architecture uses, just inverted sign).
        if any(leg is not None for leg in slots):
            for idx, leg in enumerate(slots):
                if leg is None:
                    continue
                rev_dir = -leg["direction"]
                if rc != rev_dir or brick_dir != rev_dir or jerk != rev_dir:
                    continue
                pnl, record = zb._close_leg(leg, close, ts, "rc_jerk_inv_exit", spread_pips)
                equity += pnl
                trade_log.append(record)
                equity_curve.append((ts, equity))
                slots[idx] = None

        if all(leg is None for leg in slots):
            breakeven_triggered = False
            t1_was_open = False

        # 5. Entry -- RC AND Jerk(inverted) must both agree, brick confirms.
        if all(leg is None for leg in slots) and rc != 0 and rc == jerk and brick_dir == rc:
            entry_dir = rc
            for idx, (weight, tp_pips) in enumerate(zip(zb.ZEUS_WEIGHTS, zb.ZEUS_TP_PIPS)):
                lots = zb.get_lot_size(equity, weight, close)
                stop = close - entry_dir * zb.ZEUS_STOP_LOSS_PIPS * zb.PIP_SIZE_USDJPY
                target = (close + entry_dir * tp_pips * zb.PIP_SIZE_USDJPY) if tp_pips is not None else None
                slots[idx] = {
                    "label": f"T{idx + 1}", "direction": entry_dir, "entry_price": close,
                    "entry_timestamp": ts, "lots": lots, "stop": stop, "target": target,
                }
            t1_was_open = True
            breakeven_triggered = False

    return {"trade_log": trade_log, "ending_equity": equity, "equity_curve": equity_curve}


def summarize(result: dict) -> tuple[int, float, float]:
    tl = result["trade_log"]
    wins = sum(1 for t in tl if t["pnl"] > 0)
    wr = wins / len(tl) * 100 if tl else float("nan")
    return len(tl), wr, result["ending_equity"]


def run_for_period(rc_period: int):
    print(f"Building dataset (standard ~3.2-year USDJPY_M1.csv, synthetic Renko, RC period {rc_period})...")
    raw = load_time_series(RAW_DIR / "USDJPY_M1.csv")
    brick_size = BRICK_SIZE_PIPS * PIP_SIZE_USDJPY
    renko = generate_renko_bricks(raw, brick_size, decimals=DECIMALS)

    jerk5 = load_period_col(JERK_MULTI_PERIOD_FILE, "jerk_p5")
    left = renko.sort_values("timestamp", kind="stable").reset_index(drop=True)
    right = jerk5.sort_values("timestamp", kind="stable").reset_index(drop=True)
    renko = pd.merge_asof(left, right, on="timestamp", direction="backward")

    # Period 6 only exists in the newer dump (rc_history_multiperiod_p6.csv);
    # every other period uses the original rc_history_multiperiod.csv.
    rc_dump_file = RC6_DUMP_FILE if rc_period == 6 else MULTI_PERIOD_FILE
    dump = load_multiperiod_dump(rc_dump_file)
    renko = align_rc_period(renko.sort_values("timestamp", kind="stable").reset_index(drop=True), dump, rc_period)

    usable = renko.dropna(subset=["rc_value", "jerk_value"]).sort_values("timestamp", kind="stable").reset_index(drop=True)
    print(f"usable: {len(usable)} bricks")

    n = len(usable)
    split = int(n * 0.85)
    dev = usable.iloc[:split].reset_index(drop=True)
    lockbox = usable.iloc[split:].reset_index(drop=True)
    print(f"dev: {len(dev)} | lockbox: {len(lockbox)}\n")

    print(f"=== RC({rc_period}) + Jerk(inverted: Jerk<0=buy, Jerk>0=sell) dual-agreement, brick-confirmed ===")
    dev_result = run_rc_jerk_inverted_backtest(dev, 1000.0)
    lb_result = run_rc_jerk_inverted_backtest(lockbox, 1000.0)
    dev_t, dev_wr, dev_e = summarize(dev_result)
    lb_t, lb_wr, lb_e = summarize(lb_result)
    print(f"  dev    : trades={dev_t} wr={dev_wr:.1f}% ending=${dev_e:,.2f}")
    print(f"  lockbox: trades={lb_t} wr={lb_wr:.1f}% ending=${lb_e:,.2f}")

    dev_dd_pct, dev_dd_dollars, dev_peak, dev_trough = max_drawdown(dev_result["equity_curve"])
    lb_dd_pct, lb_dd_dollars, lb_peak, lb_trough = max_drawdown(lb_result["equity_curve"])
    print(f"  dev DD : -{dev_dd_pct:.1f}% (-${dev_dd_dollars:,.2f}), peak {dev_peak}, trough {dev_trough}")
    print(f"  lockbox DD: -{lb_dd_pct:.1f}% (-${lb_dd_dollars:,.2f}), peak {lb_peak}, trough {lb_trough}")
    print()


if __name__ == "__main__":
    for period in [6, 96]:
        run_for_period(period)
