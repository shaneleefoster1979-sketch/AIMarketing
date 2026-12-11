#!/usr/bin/env python3
"""
rc6_rc96_divergence_jerk_3yr_test.py

New rule per request: a DIVERGENCE entry instead of the agreement rule
used by every other RC6/RC96 test in this project. RC(6) and RC(96)
must DISAGREE (opposite colors), with Jerk(normal: Jerk>0=buy,
Jerk<0=sell) confirming:

  BUY  when RC(6) is RED/maroon (rc6 < 0) AND RC(96) is BLUE (rc96 > 0)
       AND Jerk > 0, brick-confirmed (bull brick).
  SELL when RC(6) is BLUE (rc6 > 0) AND RC(96) is RED/maroon (rc96 < 0)
       AND Jerk < 0, brick-confirmed (bear brick).

i.e. buy the short-term RC(6) pullback within an RC(96) uptrend (and
mirror for sells), with Jerk required to confirm the trade direction
(not the RC96 direction).

Exit uses the SAME matching rule, mirrored: a long position closes the
moment the SELL-side condition above becomes true (RC6 blue, RC96 red,
Jerk<0, bear brick), and a short closes the moment the BUY-side
condition becomes true -- the standard same-bar-reversal pattern used
throughout this project, just built on the divergence rule instead of
the agreement rule.

Both RC periods read from the same rc_history_multiperiod_p6.csv dump
(has periods 6 and 96 together). Standard ~3.2yr dataset, 85/15 dev/
lockbox split, drawdown tracked, 4-brick SL/TP.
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
RC_DUMP_FILE = RAW_DIR / "rc_history_multiperiod_p6.csv"
JERK_MULTI_PERIOD_FILE = RAW_DIR / "jerk_history_multiperiod.csv"

SL_BRICKS = 4
TP_BRICKS = [4, 8, 12, None]
SL_PIPS = SL_BRICKS * BRICK_SIZE_PIPS
TP_PIPS = [b * BRICK_SIZE_PIPS if b is not None else None for b in TP_BRICKS]


def run_rc6_rc96_divergence_jerk_backtest(df: pd.DataFrame, starting_balance: float, spread_pips: float = 1.0) -> dict:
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
        rc6 = zb.rc_dir(row["rc6_value"])
        rc96 = zb.rc_dir(row["rc96_value"])
        jerk = zb.jerk_dir(row["jerk_value"])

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

        # 4. Exit -- the divergence+Jerk condition for the OPPOSITE
        # direction becomes true (RC6/RC96 colors flip apart the other
        # way, Jerk confirms the reversal, brick confirms).
        if any(leg is not None for leg in slots):
            buy_cond  = (rc6 < 0 and rc96 > 0 and jerk > 0 and brick_dir == 1)
            sell_cond = (rc6 > 0 and rc96 < 0 and jerk < 0 and brick_dir == -1)
            for idx, leg in enumerate(slots):
                if leg is None:
                    continue
                reversal = sell_cond if leg["direction"] == 1 else buy_cond
                if not reversal:
                    continue
                pnl, record = zb._close_leg(leg, close, ts, "divergence_exit", spread_pips)
                equity += pnl
                trade_log.append(record)
                equity_curve.append((ts, equity))
                slots[idx] = None

        if all(leg is None for leg in slots):
            breakeven_triggered = False
            t1_was_open = False

        # 5. Entry -- RC6/RC96 diverge (opposite colors), Jerk(normal) confirms, brick confirms.
        if all(leg is None for leg in slots):
            entry_dir = 0
            if rc6 < 0 and rc96 > 0 and jerk > 0 and brick_dir == 1:
                entry_dir = 1
            elif rc6 > 0 and rc96 < 0 and jerk < 0 and brick_dir == -1:
                entry_dir = -1

            if entry_dir != 0:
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
    print(f"usable: {len(usable)} bricks")

    n = len(usable)
    split = int(n * 0.85)
    dev = usable.iloc[:split].reset_index(drop=True)
    lockbox = usable.iloc[split:].reset_index(drop=True)
    print(f"dev: {len(dev)} | lockbox: {len(lockbox)}\n")

    print("=== RC(6)/RC(96) DIVERGENCE + Jerk(normal) confirm, brick-confirmed, 4-brick SL/TP ===")
    dev_result = run_rc6_rc96_divergence_jerk_backtest(dev, 1000.0)
    lb_result = run_rc6_rc96_divergence_jerk_backtest(lockbox, 1000.0)
    dev_t, dev_wr, dev_e = summarize(dev_result)
    lb_t, lb_wr, lb_e = summarize(lb_result)
    print(f"  dev    : trades={dev_t} wr={dev_wr:.1f}% ending=${dev_e:,.2f}")
    print(f"  lockbox: trades={lb_t} wr={lb_wr:.1f}% ending=${lb_e:,.2f}")

    dev_dd_pct, dev_dd_dollars, dev_peak, dev_trough = max_drawdown(dev_result["equity_curve"])
    lb_dd_pct, lb_dd_dollars, lb_peak, lb_trough = max_drawdown(lb_result["equity_curve"])
    print(f"  dev DD : -{dev_dd_pct:.1f}% (-${dev_dd_dollars:,.2f}), peak {dev_peak}, trough {dev_trough}")
    print(f"  lockbox DD: -{lb_dd_pct:.1f}% (-${lb_dd_dollars:,.2f}), peak {lb_peak}, trough {lb_trough}")
