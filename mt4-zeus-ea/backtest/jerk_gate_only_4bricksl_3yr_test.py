#!/usr/bin/env python3
"""
jerk_gate_only_4bricksl_3yr_test.py

jerk_gate_only_test.py's Test A and Test B (RC+brick direction, Jerk's
raw sign as a pure on/off entry gate, RC-flip+brick exit with no Jerk
involvement), with SL/TP widened to the same 4-brick base used in
rc96_brick_4bricksl_3yr_test.py: SL=4 bricks (80 pips), TP1/2/3=4/8/12
bricks (80/160/240 pips, same 1x/2x/3x ratio), TP4 still the uncapped
runner. Standard ~3.2yr dataset, dev/lockbox split, drawdown tracked.
"""
import sys
from pathlib import Path

import pandas as pd

sys.path.insert(0, str(Path(__file__).parent))
from data_ingestion import load_time_series
from renko_generator import generate_renko_bricks, BRICK_SIZE_PIPS, PIP_SIZE_USDJPY, DECIMALS
from rc_generator import load_rc_dump, align_to_renko
from rc96_wick_direction_test import max_drawdown
from jerk_gate_only_test import load_period_col
import zeus_backtest as zb

RAW_DIR = Path(__file__).parent / "data" / "raw"

SL_BRICKS = 4
TP_BRICKS = [4, 8, 12, None]
SL_PIPS = SL_BRICKS * BRICK_SIZE_PIPS
TP_PIPS = [b * BRICK_SIZE_PIPS if b is not None else None for b in TP_BRICKS]


def run_gate_only_4bricksl_backtest(df: pd.DataFrame, starting_balance: float, gate_sign: int, spread_pips: float = 1.0) -> dict:
    """Same as jerk_gate_only_test.run_gate_only_backtest, SL/TP widened to
    the 4-brick base. gate_sign=+1: trade only when jerk_value > 0.
    gate_sign=-1: trade only when jerk_value < 0. Direction from RC alone,
    brick-confirmed. Exit is RC-flip+brick only, no Jerk involvement."""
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
        jerk_raw = row["jerk_value"]
        gate_open = (not pd.isna(jerk_raw)) and (
            (gate_sign > 0 and jerk_raw > 0) or (gate_sign < 0 and jerk_raw < 0)
        )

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

        # 4. RC-flip exit -- RC + brick confirmation only, no Jerk gate.
        if any(leg is not None for leg in slots):
            for idx, leg in enumerate(slots):
                if leg is None:
                    continue
                flip = (leg["direction"] == 1 and rc < 0) or (leg["direction"] == -1 and rc > 0)
                if not flip:
                    continue
                if leg["direction"] == 1 and brick_dir != -1:
                    continue
                if leg["direction"] == -1 and brick_dir != 1:
                    continue
                pnl, record = zb._close_leg(leg, close, ts, "rc_exit", spread_pips)
                equity += pnl
                trade_log.append(record)
                equity_curve.append((ts, equity))
                slots[idx] = None

        if all(leg is None for leg in slots):
            breakeven_triggered = False
            t1_was_open = False

        # 5. Entry -- RC alone sets direction, brick must confirm, gated on/off by Jerk's raw sign.
        if all(leg is None for leg in slots) and gate_open:
            entry_dir = rc
            if entry_dir != 0 and brick_dir == entry_dir:
                for idx, (weight, tp_pips) in enumerate(zip(zb.ZEUS_WEIGHTS, TP_PIPS)):
                    lots = zb.get_lot_size(equity, weight, close)
                    stop = close - entry_dir * SL_PIPS * zb.PIP_SIZE_USDJPY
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


if __name__ == "__main__":
    print("Building dataset (standard ~3.2-year USDJPY_M1.csv, synthetic Renko)...")
    raw = load_time_series(RAW_DIR / "USDJPY_M1.csv")
    brick_size = BRICK_SIZE_PIPS * PIP_SIZE_USDJPY
    renko = generate_renko_bricks(raw, brick_size, decimals=DECIMALS)
    rc = load_rc_dump(RAW_DIR / "rc_history.csv")
    renko = align_to_renko(renko, rc)

    jerk5 = load_period_col(RAW_DIR / "jerk_history_multiperiod.csv", "jerk_p5")
    left = renko.sort_values("timestamp", kind="stable").reset_index(drop=True)
    right = jerk5.sort_values("timestamp", kind="stable").reset_index(drop=True)
    renko = pd.merge_asof(left, right, on="timestamp", direction="backward")

    usable = renko.dropna(subset=["rc_value", "jerk_value"]).reset_index(drop=True)
    n = len(usable)
    split = int(n * 0.85)
    dev = usable.iloc[:split].reset_index(drop=True)
    lockbox = usable.iloc[split:].reset_index(drop=True)
    print(f"usable: {n} bricks  (SL={SL_BRICKS} bricks/{SL_PIPS:.0f} pips, "
          f"TP bricks={TP_BRICKS}, TP pips={TP_PIPS})")
    print(f"dev: {len(dev)} | lockbox: {len(lockbox)}\n")

    for label, gate_sign in [("TEST A (Jerk>0)", 1), ("TEST B (Jerk<0)", -1)]:
        print(f"=== {label}, 4-brick SL/TP ===")
        dev_result = run_gate_only_4bricksl_backtest(dev, 1000.0, gate_sign=gate_sign)
        lb_result = run_gate_only_4bricksl_backtest(lockbox, 1000.0, gate_sign=gate_sign)
        dev_t, dev_wr, dev_e = summarize(dev_result)
        lb_t, lb_wr, lb_e = summarize(lb_result)
        print(f"  dev    : trades={dev_t} wr={dev_wr:.1f}% ending=${dev_e:,.2f}")
        print(f"  lockbox: trades={lb_t} wr={lb_wr:.1f}% ending=${lb_e:,.2f}")

        dev_dd_pct, dev_dd_dollars, dev_peak, dev_trough = max_drawdown(dev_result["equity_curve"])
        lb_dd_pct, lb_dd_dollars, lb_peak, lb_trough = max_drawdown(lb_result["equity_curve"])
        print(f"  dev DD : -{dev_dd_pct:.1f}% (-${dev_dd_dollars:,.2f}), peak {dev_peak}, trough {dev_trough}")
        print(f"  lockbox DD: -{lb_dd_pct:.1f}% (-${lb_dd_dollars:,.2f}), peak {lb_peak}, trough {lb_trough}")
        print()
