#!/usr/bin/env python3
"""
rc6_rc96_jerk_normal_25yr_withdrawals_test.py

Same strategy and dataset as rc6_rc96_jerk_normal_25yr_test.py (RC(6)
AND RC(96) AND Jerk(normal) triple-agreement entry, RC(6)+Jerk-only
exit, 4-brick SL/TP, full real ~25-year history), but with a profit
withdrawal rule applied per explicit request: every time account
equity has grown by another $100k since the last withdrawal milestone,
$50k is pulled out of the account (so growth compounds on only half of
each $100k milestone gained). This directly reduces the equity used
for position sizing on every later trade -- NOT just a cosmetic
subtraction at the end -- since get_lot_size() sizes every leg off the
live equity value.

Withdrawal rule (a ratchet, not a running-balance check): a
`checkpoint` starts at the account's starting balance. After every
trade that changes equity, while equity - checkpoint >= $100,000:
withdraw $50,000 from equity and raise checkpoint by $100,000. Raising
the checkpoint by the full $100k (not resetting it to the new,
post-withdrawal equity) means a later drawdown back under checkpoint
doesn't let the same milestone trigger a second withdrawal, and the
next withdrawal still requires another full $100k of fresh growth
above the previous milestone -- the natural reading of "every time the
balance increases by at least 100k, withdraw 50k."
"""
import sys
from pathlib import Path

import pandas as pd

sys.path.insert(0, str(Path(__file__).parent))
from real_renko_loader import load_real_renko
from rc_period_sweep import load_multiperiod_dump, align_rc_period
from rc96_wick_direction_test import max_drawdown
from jerk_gate_only_test import load_period_col
from renko_generator import BRICK_SIZE_PIPS
import zeus_backtest as zb

RAW_DIR = Path(__file__).parent / "data" / "raw"
RC_DUMP_FILE = RAW_DIR / "rc_history_multiperiod_p6.csv"
JERK_MULTI_PERIOD_FILE = RAW_DIR / "jerk_history_multiperiod.csv"

SL_BRICKS = 4
TP_BRICKS = [4, 8, 12, None]
SL_PIPS = SL_BRICKS * BRICK_SIZE_PIPS
TP_PIPS = [b * BRICK_SIZE_PIPS if b is not None else None for b in TP_BRICKS]

WITHDRAWAL_THRESHOLD = 100_000.0
WITHDRAWAL_AMOUNT = 50_000.0


def apply_withdrawals(equity: float, checkpoint: float) -> tuple[float, float, float]:
    withdrawn = 0.0
    while equity - checkpoint >= WITHDRAWAL_THRESHOLD:
        equity -= WITHDRAWAL_AMOUNT
        checkpoint += WITHDRAWAL_THRESHOLD
        withdrawn += WITHDRAWAL_AMOUNT
    return equity, checkpoint, withdrawn


def run_rc6_rc96_jerk_normal_backtest_withdrawals(df: pd.DataFrame, starting_balance: float, spread_pips: float = 1.0) -> dict:
    equity = starting_balance
    checkpoint = starting_balance
    total_withdrawn = 0.0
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
                equity, checkpoint, w = apply_withdrawals(equity, checkpoint)
                total_withdrawn += w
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
                equity, checkpoint, w = apply_withdrawals(equity, checkpoint)
                total_withdrawn += w
                trade_log.append(record)
                equity_curve.append((ts, equity))
                slots[idx] = None

        # 4. Exit -- RC(6) AND Jerk(normal) agree on the reversal, brick
        # confirms. RC(96) dropped from the exit condition (entry-only).
        if any(leg is not None for leg in slots):
            for idx, leg in enumerate(slots):
                if leg is None:
                    continue
                rev_dir = -leg["direction"]
                if rc6 != rev_dir or jerk != rev_dir or brick_dir != rev_dir:
                    continue
                pnl, record = zb._close_leg(leg, close, ts, "rc6_jerk_exit", spread_pips)
                equity += pnl
                equity, checkpoint, w = apply_withdrawals(equity, checkpoint)
                total_withdrawn += w
                trade_log.append(record)
                equity_curve.append((ts, equity))
                slots[idx] = None

        if all(leg is None for leg in slots):
            breakeven_triggered = False
            t1_was_open = False

        # 5. Entry -- RC(6) AND RC(96) AND Jerk(normal) must ALL agree, brick confirms.
        if all(leg is None for leg in slots) and rc6 != 0 and rc6 == rc96 and rc6 == jerk and brick_dir == rc6:
            entry_dir = rc6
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

    return {"trade_log": trade_log, "ending_equity": equity, "equity_curve": equity_curve,
            "total_withdrawn": total_withdrawn}


def summarize(result: dict) -> tuple[int, float, float]:
    tl = result["trade_log"]
    wins = sum(1 for t in tl if t["pnl"] > 0)
    wr = wins / len(tl) * 100 if tl else float("nan")
    return len(tl), wr, result["ending_equity"]


if __name__ == "__main__":
    print("Loading the REAL offline Renko chart's OHLC history (~25 years)...")
    renko = load_real_renko(RAW_DIR / "renko_ohlc_history.csv")
    print(f"  {len(renko)} real bricks after dropping the seed-fill rows")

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
    print(f"usable: {len(usable)} bricks\n")

    n = len(usable)
    split = int(n * 0.85)
    dev = usable.iloc[:split].reset_index(drop=True)
    lockbox = usable.iloc[split:].reset_index(drop=True)
    print(f"dev: {len(dev)} | lockbox: {len(lockbox)}\n")

    print("=== RC(6)+RC(96)+Jerk(normal), 4-brick SL/TP, full real 25yr dataset, $50k withdrawn per $100k of growth ===")
    dev_result = run_rc6_rc96_jerk_normal_backtest_withdrawals(dev, 1000.0)
    lb_result = run_rc6_rc96_jerk_normal_backtest_withdrawals(lockbox, 1000.0)
    dev_t, dev_wr, dev_e = summarize(dev_result)
    lb_t, lb_wr, lb_e = summarize(lb_result)
    print(f"  dev    : trades={dev_t} wr={dev_wr:.1f}% ending=${dev_e:,.2f} withdrawn=${dev_result['total_withdrawn']:,.2f}")
    print(f"  lockbox: trades={lb_t} wr={lb_wr:.1f}% ending=${lb_e:,.2f} withdrawn=${lb_result['total_withdrawn']:,.2f}")

    dev_dd_pct, dev_dd_dollars, dev_peak, dev_trough = max_drawdown(dev_result["equity_curve"])
    lb_dd_pct, lb_dd_dollars, lb_peak, lb_trough = max_drawdown(lb_result["equity_curve"])
    print(f"  dev DD : -{dev_dd_pct:.1f}% (-${dev_dd_dollars:,.2f}), peak {dev_peak}, trough {dev_trough}")
    print(f"  lockbox DD: -{lb_dd_pct:.1f}% (-${lb_dd_dollars:,.2f}), peak {lb_peak}, trough {lb_trough}")
