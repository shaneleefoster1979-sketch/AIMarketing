#!/usr/bin/env python3
"""
rc96_wick_reversal_3yr_test.py

The strategy actually requested: RC(96) + the real Wick Reversal pattern
(RenkoWickReversal.mq4 / wick_reversal_generator.py -- a brick that
wicks below/above the PREVIOUS opposite-type brick's close, then still
closes in its own direction) + brick direction (already baked into the
wick arrow condition itself). No Jerk, no CCI, no RC(8).

Entry : wick_buy_arrow fires AND RC(96) > 0 (agrees with buy).
Sell  : wick_sell_arrow fires AND RC(96) < 0 (agrees with sell).
Exit mirrors entry (opposite arrow + RC(96) agrees with the opposite
direction) -- same pattern as every other "signal + gate" test.

Needs genuine wicks (the synthetic ~3.2-year USDJPY_M1.csv reconstruction
has none, by construction -- proven earlier when the plain Wick Reversal
test returned zero signals on it), so this uses the REAL offline Renko
OHLC dump, but FILTERED down to the exact same ~3.2-year window as
USDJPY_M1.csv (2023-04-26 to 2026-07-20), for consistency with every
other test this session rather than the full 27-year span.

Same 4-leg risk/reward, same dev/lockbox split, max drawdown tracked.
"""
import sys
from pathlib import Path

import pandas as pd

sys.path.insert(0, str(Path(__file__).parent))
from real_renko_loader import load_real_renko
from wick_reversal_generator import compute_wick_reversal
from rc_period_sweep import load_multiperiod_dump, align_rc_period
from rc96_wick_direction_test import max_drawdown
import zeus_backtest as zb

RAW_DIR = Path(__file__).parent / "data" / "raw"
MULTI_PERIOD_FILE = RAW_DIR / "rc_history_multiperiod.csv"
RC_PERIOD = 96
WINDOW_START = pd.Timestamp("2023-04-26 10:20:00", tz="UTC")
WINDOW_END = pd.Timestamp("2026-07-20 03:59:00", tz="UTC")


def run_rc96_wick_reversal_backtest(df: pd.DataFrame, starting_balance: float, spread_pips: float = 1.0) -> dict:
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
        close = float(row["close"])
        ts = row["timestamp"]
        rc96 = zb.rc_dir(row["rc_value"])
        buy_arrow = bool(row["wick_buy_arrow"])
        sell_arrow = bool(row["wick_sell_arrow"])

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

        # 4. Exit -- opposite wick arrow + RC(96) agrees with the opposite direction.
        if any(leg is not None for leg in slots):
            for idx, leg in enumerate(slots):
                if leg is None:
                    continue
                if leg["direction"] == 1 and (not sell_arrow or rc96 != -1):
                    continue
                if leg["direction"] == -1 and (not buy_arrow or rc96 != 1):
                    continue
                pnl, record = zb._close_leg(leg, close, ts, "rc96_wick_reversal_exit", spread_pips)
                equity += pnl
                trade_log.append(record)
                equity_curve.append((ts, equity))
                slots[idx] = None

        if all(leg is None for leg in slots):
            breakeven_triggered = False
            t1_was_open = False

        # 5. Entry -- wick arrow + RC(96) agreement, all slots flat.
        if all(leg is None for leg in slots):
            entry_dir = 0
            if buy_arrow and rc96 == 1:
                entry_dir = 1
            elif sell_arrow and rc96 == -1:
                entry_dir = -1

            if entry_dir != 0:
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


print("Loading the REAL offline Renko chart's OHLC history (true wicks)...")
renko = load_real_renko(RAW_DIR / "renko_ohlc_history.csv")
print(f"  {len(renko)} real bricks total (full ~27yr history)")

renko = renko[(renko["timestamp"] >= WINDOW_START) & (renko["timestamp"] <= WINDOW_END)].reset_index(drop=True)
print(f"  {len(renko)} bricks after filtering to the standard ~3.2-year window ({WINDOW_START.date()} to {WINDOW_END.date()})")

renko = compute_wick_reversal(renko)
dump = load_multiperiod_dump(MULTI_PERIOD_FILE)
renko = align_rc_period(renko, dump, RC_PERIOD)

usable = renko.dropna(subset=["rc_value"]).sort_values("timestamp", kind="stable").reset_index(drop=True)
buy_signals = int((usable["wick_buy_arrow"] & (usable["rc_value"] > 0)).sum())
sell_signals = int((usable["wick_sell_arrow"] & (usable["rc_value"] < 0)).sum())
print(f"usable: {len(usable)} bricks, entry signals: buy={buy_signals} sell={sell_signals}\n")

n = len(usable)
split = int(n * 0.85)
dev = usable.iloc[:split].reset_index(drop=True)
lockbox = usable.iloc[split:].reset_index(drop=True)
print(f"dev: {len(dev)} ({dev['timestamp'].iloc[0]} to {dev['timestamp'].iloc[-1]}) | "
      f"lockbox: {len(lockbox)} ({lockbox['timestamp'].iloc[0]} to {lockbox['timestamp'].iloc[-1]})\n")

print(f"=== RC({RC_PERIOD}) + real Wick Reversal pattern -- no Jerk, no CCI, no RC(8) -- standard ~3.2yr window ===")
dev_result = run_rc96_wick_reversal_backtest(dev, 1000.0)
lb_result = run_rc96_wick_reversal_backtest(lockbox, 1000.0)
dev_t, dev_wr, dev_e = summarize(dev_result)
lb_t, lb_wr, lb_e = summarize(lb_result)
print(f"  dev    : trades={dev_t} wr={dev_wr:.1f}% ending=${dev_e:,.2f}")
print(f"  lockbox: trades={lb_t} wr={lb_wr:.1f}% ending=${lb_e:,.2f}")

dev_dd_pct, dev_dd_dollars, dev_peak_ts, dev_trough_ts = max_drawdown(dev_result["equity_curve"])
lb_dd_pct, lb_dd_dollars, lb_peak_ts, lb_trough_ts = max_drawdown(lb_result["equity_curve"])
print(f"\nLargest drawdown (peak-to-trough decline in running equity):")
print(f"  dev    : -{dev_dd_pct:.1f}% (-${dev_dd_dollars:,.2f}), peak at {dev_peak_ts}, trough at {dev_trough_ts}")
print(f"  lockbox: -{lb_dd_pct:.1f}% (-${lb_dd_dollars:,.2f}), peak at {lb_peak_ts}, trough at {lb_trough_ts}")
