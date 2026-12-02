#!/usr/bin/env python3
"""
rc96_brick_cci_cross_trigger_test.py

RC(96) + brick-direction (plain Close-vs-Open confirmation, no wick
pattern), gated by a one-shot CCI cross trigger, per request: the
moment CCI crosses below 0, a buy becomes "armed" -- that arming
PERSISTS (even if CCI wobbles back above 0 in the meantime) until the
next buy actually fires, at which point it's consumed and a FRESH
cross below 0 is required to arm the next one. Sell is the mirror at
the cross above 0. Entry-only gate; exit unchanged (RC(96)+brick). No
Jerk, no RC(8). Standard ~3.2-year dataset.
"""
import sys
from pathlib import Path

import pandas as pd

sys.path.insert(0, str(Path(__file__).parent))
from data_ingestion import load_time_series
from renko_generator import generate_renko_bricks, BRICK_SIZE_PIPS, PIP_SIZE_USDJPY, DECIMALS
from cci_generator import compute_cci, compute_cci_cross_events
from rc_period_sweep import load_multiperiod_dump, align_rc_period
from rc96_wick_direction_test import max_drawdown, RC_PERIOD
import zeus_backtest as zb

RAW_DIR = Path(__file__).parent / "data" / "raw"
MULTI_PERIOD_FILE = RAW_DIR / "rc_history_multiperiod.csv"


def run_rc96_brick_cci_cross_backtest(df: pd.DataFrame, starting_balance: float, spread_pips: float = 1.0) -> dict:
    equity = starting_balance
    slots: list[dict | None] = [None, None, None, None]
    t1_was_open = False
    breakeven_triggered = False
    trade_log: list[dict] = []
    equity_curve: list[tuple] = [(None, equity)]

    buy_pending = False
    sell_pending = False

    for i in range(len(df)):
        if equity <= 0:
            break
        row = df.iloc[i]
        close, open_ = float(row["close"]), float(row["open"])
        ts = row["timestamp"]
        brick_dir = 1 if close > open_ else -1
        rc96 = zb.rc_dir(row["rc_value"])

        if row["cci_buy_cross"]:
            buy_pending = True
        if row["cci_sell_cross"]:
            sell_pending = True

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

        # 4. Exit -- RC(96) flips to the opposite direction, brick-confirmed. No CCI gate on exit.
        if any(leg is not None for leg in slots):
            for idx, leg in enumerate(slots):
                if leg is None:
                    continue
                rev_dir = -leg["direction"]
                if rc96 != rev_dir or brick_dir != rev_dir:
                    continue
                pnl, record = zb._close_leg(leg, close, ts, "rc96_brick_exit", spread_pips)
                equity += pnl
                trade_log.append(record)
                equity_curve.append((ts, equity))
                slots[idx] = None

        if all(leg is None for leg in slots):
            breakeven_triggered = False
            t1_was_open = False

        # 5. Entry -- RC(96) sets direction, brick confirms, one-shot CCI cross trigger must
        # still be pending (consumed on fire). No Jerk/RC8.
        if all(leg is None for leg in slots) and rc96 != 0 and brick_dir == rc96:
            if (rc96 == 1 and buy_pending) or (rc96 == -1 and sell_pending):
                entry_dir = rc96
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
                if entry_dir == 1:
                    buy_pending = False
                else:
                    sell_pending = False

    return {"trade_log": trade_log, "ending_equity": equity, "equity_curve": equity_curve}


def summarize(result: dict) -> tuple[int, float, float]:
    tl = result["trade_log"]
    wins = sum(1 for t in tl if t["pnl"] > 0)
    wr = wins / len(tl) * 100 if tl else float("nan")
    return len(tl), wr, result["ending_equity"]


print("Building dataset (standard ~3.2-year USDJPY_M1.csv, synthetic Renko)...")
raw = load_time_series(RAW_DIR / "USDJPY_M1.csv")
brick_size = BRICK_SIZE_PIPS * PIP_SIZE_USDJPY
renko = generate_renko_bricks(raw, brick_size, decimals=DECIMALS)

dump = load_multiperiod_dump(MULTI_PERIOD_FILE)
renko = align_rc_period(renko, dump, RC_PERIOD)
renko = compute_cci(renko)
renko = compute_cci_cross_events(renko)

usable = renko.dropna(subset=["rc_value", "cci_value"]).sort_values("timestamp", kind="stable").reset_index(drop=True)
print(f"usable: {len(usable)} bricks, buy crosses: {usable['cci_buy_cross'].sum()}, "
      f"sell crosses: {usable['cci_sell_cross'].sum()}\n")

n = len(usable)
split = int(n * 0.85)
dev = usable.iloc[:split].reset_index(drop=True)
lockbox = usable.iloc[split:].reset_index(drop=True)
print(f"dev: {len(dev)} | lockbox: {len(lockbox)}\n")

print(f"=== RC({RC_PERIOD}) + brick direction, gated by one-shot CCI cross trigger ===")
dev_result = run_rc96_brick_cci_cross_backtest(dev, 1000.0)
lb_result = run_rc96_brick_cci_cross_backtest(lockbox, 1000.0)
dev_t, dev_wr, dev_e = summarize(dev_result)
lb_t, lb_wr, lb_e = summarize(lb_result)
print(f"  dev    : trades={dev_t} wr={dev_wr:.1f}% ending=${dev_e:,.2f}")
print(f"  lockbox: trades={lb_t} wr={lb_wr:.1f}% ending=${lb_e:,.2f}")

dev_dd_pct, dev_dd_dollars, dev_peak_ts, dev_trough_ts = max_drawdown(dev_result["equity_curve"])
lb_dd_pct, lb_dd_dollars, lb_peak_ts, lb_trough_ts = max_drawdown(lb_result["equity_curve"])
print(f"\nLargest drawdown (peak-to-trough decline in running equity):")
print(f"  dev    : -{dev_dd_pct:.1f}% (-${dev_dd_dollars:,.2f}), peak at {dev_peak_ts}, trough at {dev_trough_ts}")
print(f"  lockbox: -{lb_dd_pct:.1f}% (-${lb_dd_dollars:,.2f}), peak at {lb_peak_ts}, trough at {lb_trough_ts}")
