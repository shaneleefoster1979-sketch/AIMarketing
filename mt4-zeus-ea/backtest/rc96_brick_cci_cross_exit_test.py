#!/usr/bin/env python3
"""
rc96_brick_cci_cross_exit_test.py

RC(96) + brick-direction entry (unchanged -- RC(96) sets direction,
brick confirms, no CCI gate on entry this time). The EXIT rule changes
completely, per request: no TP at all -- a position closes ONLY when
CCI crosses against it (a long closes the bar CCI crosses from >=0 to
<0; a short closes the bar CCI crosses from <=0 to >0), or else it
just rides until SL is hit. No Jerk, no RC(8), no CCI gate on entry --
CCI is purely an exit trigger here.

Standard ~3.2-year dataset. Same 4-leg weight split and SL distance as
every other RC(96) test (60 pips, flat price-based), but TP targets
are removed entirely (set to None) since there's no TP in this design.
"""
import sys
from pathlib import Path

import pandas as pd

sys.path.insert(0, str(Path(__file__).parent))
from data_ingestion import load_time_series
from renko_generator import generate_renko_bricks, BRICK_SIZE_PIPS, PIP_SIZE_USDJPY, DECIMALS
from cci_generator import compute_cci
from rc_period_sweep import load_multiperiod_dump, align_rc_period
from rc96_wick_direction_test import max_drawdown, RC_PERIOD
import zeus_backtest as zb

RAW_DIR = Path(__file__).parent / "data" / "raw"
MULTI_PERIOD_FILE = RAW_DIR / "rc_history_multiperiod.csv"


def run_rc96_cci_cross_exit_backtest(df: pd.DataFrame, starting_balance: float, spread_pips: float = 1.0) -> dict:
    equity = starting_balance
    slots: list[dict | None] = [None, None, None, None]
    t1_was_open = False
    breakeven_triggered = False
    trade_log: list[dict] = []
    equity_curve: list[tuple] = [(None, equity)]

    prev_cci = None

    for i in range(len(df)):
        if equity <= 0:
            break
        row = df.iloc[i]
        close, open_ = float(row["close"]), float(row["open"])
        ts = row["timestamp"]
        brick_dir = 1 if close > open_ else -1
        rc96 = zb.rc_dir(row["rc_value"])
        cci = row["cci_value"]

        cross_under_zero = (prev_cci is not None and not pd.isna(cci) and not pd.isna(prev_cci)
                             and prev_cci >= 0 and cci < 0)
        cross_over_zero = (prev_cci is not None and not pd.isna(cci) and not pd.isna(prev_cci)
                            and prev_cci <= 0 and cci > 0)
        if not pd.isna(cci):
            prev_cci = cci

        # 1. Virtual SL -- the only "automatic" close besides the CCI-cross exit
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

        # 3. No Virtual TP step -- targets are always None in this design.

        # 4. Exit -- CCI crosses against the position's direction.
        if any(leg is not None for leg in slots):
            for idx, leg in enumerate(slots):
                if leg is None:
                    continue
                if leg["direction"] == 1 and not cross_under_zero:
                    continue
                if leg["direction"] == -1 and not cross_over_zero:
                    continue
                pnl, record = zb._close_leg(leg, close, ts, "cci_cross_exit", spread_pips)
                equity += pnl
                trade_log.append(record)
                equity_curve.append((ts, equity))
                slots[idx] = None

        if all(leg is None for leg in slots):
            breakeven_triggered = False
            t1_was_open = False

        # 5. Entry -- RC(96) sets direction, brick confirms. No CCI gate on entry.
        if all(leg is None for leg in slots) and rc96 != 0 and brick_dir == rc96:
            entry_dir = rc96
            for idx, weight in enumerate(zb.ZEUS_WEIGHTS):
                lots = zb.get_lot_size(equity, weight, close)
                stop = close - entry_dir * zb.ZEUS_STOP_LOSS_PIPS * zb.PIP_SIZE_USDJPY
                slots[idx] = {
                    "label": f"T{idx + 1}", "direction": entry_dir, "entry_price": close,
                    "entry_timestamp": ts, "lots": lots, "stop": stop, "target": None,
                }
            t1_was_open = True
            breakeven_triggered = False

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

usable = renko.dropna(subset=["rc_value", "cci_value"]).sort_values("timestamp", kind="stable").reset_index(drop=True)
print(f"usable: {len(usable)} bricks\n")

n = len(usable)
split = int(n * 0.85)
dev = usable.iloc[:split].reset_index(drop=True)
lockbox = usable.iloc[split:].reset_index(drop=True)
print(f"dev: {len(dev)} | lockbox: {len(lockbox)}\n")

print(f"=== RC({RC_PERIOD}) + brick direction entry, CCI-cross-zero exit (no TP, SL otherwise) ===")
dev_result = run_rc96_cci_cross_exit_backtest(dev, 1000.0)
lb_result = run_rc96_cci_cross_exit_backtest(lockbox, 1000.0)
dev_t, dev_wr, dev_e = summarize(dev_result)
lb_t, lb_wr, lb_e = summarize(lb_result)
print(f"  dev    : trades={dev_t} wr={dev_wr:.1f}% ending=${dev_e:,.2f}")
print(f"  lockbox: trades={lb_t} wr={lb_wr:.1f}% ending=${lb_e:,.2f}")

dev_dd_pct, dev_dd_dollars, dev_peak_ts, dev_trough_ts = max_drawdown(dev_result["equity_curve"])
lb_dd_pct, lb_dd_dollars, lb_peak_ts, lb_trough_ts = max_drawdown(lb_result["equity_curve"])
print(f"\nLargest drawdown (peak-to-trough decline in running equity):")
print(f"  dev    : -{dev_dd_pct:.1f}% (-${dev_dd_dollars:,.2f}), peak at {dev_peak_ts}, trough at {dev_trough_ts}")
print(f"  lockbox: -{lb_dd_pct:.1f}% (-${lb_dd_dollars:,.2f}), peak at {lb_peak_ts}, trough at {lb_trough_ts}")
