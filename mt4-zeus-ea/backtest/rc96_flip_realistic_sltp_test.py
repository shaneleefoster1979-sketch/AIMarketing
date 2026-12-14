#!/usr/bin/env python3
"""
rc96_flip_realistic_sltp_test.py

Re-tests RC(96) flip continuation (the standalone-pattern research probe
from price_action_pattern_profit_search2.py) with the live EA's ACTUAL
4-leg structure and real SL/TP distances, instead of the bare
"hold N bricks / ride to next reversal, no stop or target" toy exit used
there. This answers: does the signal still have edge once it has to pay
for protection (a real stop) and give up some upside to rungs (a real
TP ladder), the way ZeusAI.mq4 is actually built?

Structure, matching ZeusAI.mq4's current live settings:
  - Entry: RC(96) sign flip vs. the prior brick (same trigger as before).
    All 4 legs open simultaneously at the flip brick's close, in the
    new RC96 direction.
  - Weights: T1=20%, T2=25%, T3=25%, T4=30% (ZEUS_WEIGHTS, unchanged
    from the live EA).
  - Stop-loss: 80 pips (4 bricks) on every leg, checked on BRICK CLOSE
    only -- matching how CheckVirtualSL() actually evaluates in the
    live EA (Close[1], not intrabar wicks).
  - Take-profit: T1=80 / T2=160 / T3=240 pips (4/8/12 bricks), also
    close-based. T4 has no TP -- it's the uncapped runner.
  - Break-even: once T1 is gone (TP or SL), every remaining leg's stop
    moves to its own entry price -- same rule as the live EA.
  - Shared reversal exit: when RC(96) flips to the OPPOSITE of the open
    position's direction, every remaining open leg is closed at that
    flip brick's close (stop-and-reverse), and new legs open immediately
    in the new direction. This is the closest honest analog of the live
    EA's shared exit for an isolated single-signal test (no CCI/Jerk/
    brick-confirmation gates are part of this probe).

Position sizing: get_lot_size() (3% total risk, sized off the project's
global 60-pip constant -- same convention reused everywhere in this
project, kept for comparability, NOT the 80-pip distance actually used
for the stop here). $1,000 start, compounding, 1.0 pip spread per leg
close.
"""
import sys
from pathlib import Path

import numpy as np
import pandas as pd

sys.path.insert(0, str(Path(__file__).parent))
from real_renko_loader import load_real_renko
from rc_period_sweep import load_multiperiod_dump, align_rc_period
from rc96_wick_direction_test import max_drawdown
import zeus_backtest as zb

RAW_DIR = Path(__file__).parent / "data" / "raw"
STARTING_BALANCE = 1000.0
SPREAD_PIPS = 1.0
PIP = zb.PIP_SIZE_USDJPY

STOP_LOSS_PIPS = 80.0
TP_PIPS = [80.0, 160.0, 240.0, None]   # T1..T4
WEIGHTS = zb.ZEUS_WEIGHTS              # [20, 25, 25, 30] -- unchanged from the live EA

print("Loading the REAL offline Renko chart's OHLC history (~25 years)...")
renko = load_real_renko(RAW_DIR / "renko_ohlc_history.csv")
print(f"  {len(renko)} real bricks after dropping the seed-fill rows\n")

close = renko["close"].to_numpy(dtype=float)
open_ = renko["open"].to_numpy(dtype=float)
ts = renko["timestamp"]
n = len(renko)

dump = load_multiperiod_dump(RAW_DIR / "rc_history_multiperiod_p6.csv")
renko_rc = align_rc_period(renko.sort_values("timestamp", kind="stable").reset_index(drop=True), dump, 96)
rc_val = renko_rc["rc_value"].to_numpy(dtype=float)
rc_dir_arr = np.where(np.isnan(rc_val), 0, np.where(rc_val > 0, 1, np.where(rc_val < 0, -1, 0)))

equity = STARTING_BALANCE
slots = [None, None, None, None]
t1_was_open = False
breakeven_triggered = False
trade_log = []          # one row per LEG close
round_turns = 0         # one per flip signal that actually opened legs
equity_curve = [(None, equity)]


def close_leg(idx, exit_price, exit_ts, outcome):
    global equity
    leg = slots[idx]
    pips = (exit_price - leg["entry_price"]) * leg["direction"] / PIP - SPREAD_PIPS
    pnl = pips * zb.pip_value_per_lot(leg["entry_price"]) * leg["lots"]
    equity += pnl
    fixed_lots = zb.get_lot_size(STARTING_BALANCE, leg["weight"], leg["entry_price"])
    fixed_pnl = pips * zb.pip_value_per_lot(leg["entry_price"]) * fixed_lots
    trade_log.append({"leg": leg["label"], "direction": leg["direction"], "outcome": outcome,
                       "pnl": pnl, "fixed_pnl": fixed_pnl})
    equity_curve.append((exit_ts, equity))
    slots[idx] = None


for i in range(n):
    if equity <= 0:
        break
    c = float(close[i])
    rc = int(rc_dir_arr[i])
    prev_rc = int(rc_dir_arr[i - 1]) if i > 0 else 0
    flipped = rc != 0 and prev_rc != 0 and rc != prev_rc
    row_ts = ts.iloc[i]

    # 1. Virtual SL -- brick close only.
    for idx, leg in enumerate(slots):
        if leg is None:
            continue
        hit = (leg["direction"] == 1 and c <= leg["stop"]) or (leg["direction"] == -1 and c >= leg["stop"])
        if hit:
            close_leg(idx, c, row_ts, "stop")

    # 2. Break-even once T1 is gone.
    if t1_was_open and not breakeven_triggered:
        t1_exists = any(leg is not None and leg["label"] == "T1" for leg in slots)
        if not t1_exists:
            for leg in slots:
                if leg is not None:
                    leg["stop"] = leg["entry_price"]
            breakeven_triggered = True
            t1_was_open = False

    # 3. Virtual TP -- brick close only (T4 has none).
    for idx, leg in enumerate(slots):
        if leg is None or leg["target"] is None:
            continue
        hit = (leg["direction"] == 1 and c >= leg["target"]) or (leg["direction"] == -1 and c <= leg["target"])
        if hit:
            close_leg(idx, c, row_ts, "target")

    # 4. Shared reversal exit: RC(96) flipped against the open position -> close everything left.
    if flipped:
        for idx, leg in enumerate(slots):
            if leg is not None and leg["direction"] != rc:
                close_leg(idx, c, row_ts, "rc_flip")

    if all(leg is None for leg in slots):
        breakeven_triggered = False
        t1_was_open = False

    # 5. Entry: a flip just happened and we're flat -> open all 4 legs in the new direction.
    if flipped and all(leg is None for leg in slots):
        round_turns += 1
        for idx, (weight, tp_pips) in enumerate(zip(WEIGHTS, TP_PIPS)):
            lots = zb.get_lot_size(equity, weight, c)
            stop = c - rc * STOP_LOSS_PIPS * PIP
            target = (c + rc * tp_pips * PIP) if tp_pips is not None else None
            slots[idx] = {"label": f"T{idx + 1}", "direction": rc, "entry_price": c,
                           "lots": lots, "weight": weight, "stop": stop, "target": target}
        t1_was_open = True
        breakeven_triggered = False

wins = sum(1 for t in trade_log if t["pnl"] > 0)
wr = wins / len(trade_log) * 100 if trade_log else float("nan")
dd_pct, dd_dollars, peak, trough = max_drawdown(equity_curve)

outcome_counts = {}
for t in trade_log:
    outcome_counts[t["outcome"]] = outcome_counts.get(t["outcome"], 0) + 1

print(f"{'Metric':<40} {'Value':>20}")
print("-" * 62)
print(f"{'Flip signals (round turns, 4 legs each)':<40} {round_turns:>20}")
print(f"{'Individual leg closes (trades)':<40} {len(trade_log):>20}")
print(f"{'Leg win rate':<40} {wr:>19.1f}%")
print(f"{'Ending equity':<40} ${equity:>19,.2f}")
print(f"{'Max drawdown':<40} {'-' + format(dd_pct, '.1f') + '% (-$' + format(dd_dollars, ',.2f') + ')':>20}")
print()
print("Leg close outcomes:")
for outcome, cnt in sorted(outcome_counts.items(), key=lambda x: -x[1]):
    print(f"  {outcome:<12} {cnt:>6}  ({cnt/len(trade_log)*100:5.1f}%)")

print("\nPer-leg breakdown (compounding):")
print(f"{'Leg':<6} {'Trades':>7} {'WR':>7} {'Total PnL':>15}")
for label in ["T1", "T2", "T3", "T4"]:
    leg_trades = [t for t in trade_log if t["leg"] == label]
    if not leg_trades:
        continue
    leg_wins = sum(1 for t in leg_trades if t["pnl"] > 0)
    leg_wr = leg_wins / len(leg_trades) * 100
    leg_pnl = sum(t["pnl"] for t in leg_trades)
    print(f"{label:<6} {len(leg_trades):>7} {leg_wr:>6.1f}% ${leg_pnl:>14,.2f}")

# Non-compounding comparison: every leg sized off the FIXED $1,000 starting
# balance (same weight %), instead of the running/compounding equity. Same
# trade sequence/outcomes (SL/TP/flip triggers are price-based, not
# equity-based) -- only the lot size, and therefore the $ P&L, differs.
fixed_total = sum(t["fixed_pnl"] for t in trade_log)
fixed_ending = STARTING_BALANCE + fixed_total
print(f"\n{'NON-COMPOUNDING comparison (fixed $1,000-equity lot sizing throughout)':<70}")
print(f"{'Total P&L':<40} ${fixed_total:>19,.2f}")
print(f"{'Ending balance (not compounded)':<40} ${fixed_ending:>19,.2f}")
print("\nPer-leg breakdown (non-compounding):")
print(f"{'Leg':<6} {'Trades':>7} {'WR':>7} {'Total PnL':>15}")
for label in ["T1", "T2", "T3", "T4"]:
    leg_trades = [t for t in trade_log if t["leg"] == label]
    if not leg_trades:
        continue
    leg_wins = sum(1 for t in leg_trades if t["pnl"] > 0)
    leg_wr = leg_wins / len(leg_trades) * 100
    leg_pnl = sum(t["fixed_pnl"] for t in leg_trades)
    print(f"{label:<6} {len(leg_trades):>7} {leg_wr:>6.1f}% ${leg_pnl:>14,.2f}")
