#!/usr/bin/env python3
"""
price_action_pattern_profit_search2.py

Follow-up to price_action_pattern_profit_test.py. That test showed
"Gap continuation" was the only profitable pattern among five tested,
and that high hit-rate alone doesn't predict profit (reversal bricks
tend to run bigger than continuation bricks, so flat 1-brick-hold
patterns that bet on continuation get eaten by that asymmetry at high
trade frequency).

This round searches for MORE profitable patterns by:
  1. Sweeping the gap-continuation idea across gap-size thresholds and
     hold lengths (is there a better selectivity/hold combo than the
     original 20h/1-brick?).
  2. Testing a "ride until a reversal brick prints (capped at a max
     hold)" exit instead of a flat fixed-bar hold, on the same
     gap-continuation entries -- lets winners run instead of forcing
     an exit after exactly 1 brick.
  3. Profit-testing RC(96) flip continuation standalone (78.8% hit
     rate in the original hypothesis search, but NOT profit-tested
     there since that round excluded RC by request).
  4. Splitting gap continuation into weekend-only vs weekday-only gaps
     to see which is actually driving the edge.

Same conventions as every other backtest here: real 25yr Renko data,
zb.get_lot_size() position sizing (3% total risk off the global
60-pip constant), $1,000 start, compounding, 1.0 pip spread/trade,
non-overlapping signals only.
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


def run_fixed_hold(signals, close, ts):
    """signals: list of (entry_idx, direction, hold_bricks)."""
    equity = STARTING_BALANCE
    trade_log = []
    equity_curve = [(None, equity)]
    for entry_idx, direction, hold in signals:
        exit_idx = entry_idx + hold
        entry_price = float(close[entry_idx])
        exit_price = float(close[exit_idx])
        lots = zb.get_lot_size(equity, 100, entry_price)
        pips = direction * (exit_price - entry_price) / zb.PIP_SIZE_USDJPY - SPREAD_PIPS
        pnl = pips * zb.pip_value_per_lot(entry_price) * lots
        equity += pnl
        trade_log.append({"pnl": pnl})
        equity_curve.append((ts.iloc[exit_idx], equity))
    return summarize(trade_log, equity, equity_curve)


def run_ride_until_reversal(signal_idxs, direction_of, close, brick_dir, ts, max_hold, n):
    """
    Enter at close[entry_idx] in the signalled direction. Hold until a
    REVERSAL brick (brick_dir != direction) closes, or max_hold bricks
    pass, whichever comes first -- exit at that brick's close.
    Non-overlapping: a trade's own hold blocks later signals until it exits.
    """
    equity = STARTING_BALANCE
    trade_log = []
    equity_curve = [(None, equity)]
    blocked_until = -1
    for entry_idx in signal_idxs:
        if entry_idx <= blocked_until:
            continue
        direction = direction_of(entry_idx)
        exit_idx = entry_idx
        for step in range(1, max_hold + 1):
            j = entry_idx + step
            if j >= n:
                exit_idx = j - 1
                break
            exit_idx = j
            if brick_dir[j] != direction:
                break
        if exit_idx <= entry_idx:
            continue
        entry_price = float(close[entry_idx])
        exit_price = float(close[exit_idx])
        lots = zb.get_lot_size(equity, 100, entry_price)
        pips = direction * (exit_price - entry_price) / zb.PIP_SIZE_USDJPY - SPREAD_PIPS
        pnl = pips * zb.pip_value_per_lot(entry_price) * lots
        equity += pnl
        trade_log.append({"pnl": pnl})
        equity_curve.append((ts.iloc[exit_idx], equity))
        blocked_until = exit_idx
    return summarize(trade_log, equity, equity_curve)


def summarize(trade_log, equity, equity_curve):
    wins = sum(1 for t in trade_log if t["pnl"] > 0)
    wr = wins / len(trade_log) * 100 if trade_log else float("nan")
    dd_pct, dd_dollars, peak, trough = max_drawdown(equity_curve)
    return {"trades": len(trade_log), "wr": wr, "ending_equity": equity,
            "dd_pct": dd_pct, "dd_dollars": dd_dollars}


def print_table(rows_out, title):
    print(f"\n{title}")
    print(f"{'Pattern':<66} {'Trades':>7} {'WR':>7} {'Ending Equity':>20} {'Max DD':>18}")
    print("-" * 124)
    for name, r in rows_out:
        print(f"{name:<66} {r['trades']:>7} {r['wr']:>6.1f}% ${r['ending_equity']:>18,.2f} -{r['dd_pct']:>5.1f}% (-${r['dd_dollars']:,.2f})")


print("Loading the REAL offline Renko chart's OHLC history (~25 years)...")
renko = load_real_renko(RAW_DIR / "renko_ohlc_history.csv")
print(f"  {len(renko)} real bricks after dropping the seed-fill rows\n")

close = renko["close"].to_numpy(dtype=float)
open_ = renko["open"].to_numpy(dtype=float)
ts = renko["timestamp"]
n = len(renko)
brick_dir = np.where(close > open_, 1, -1)
time_diffs = ts.diff()
weekday = ts.dt.weekday.to_numpy()  # 0=Mon .. 4=Fri, 5=Sat, 6=Sun

# ============================================================
# 1. Gap-continuation sweep: threshold x fixed hold length.
# ============================================================
rows1 = []
for threshold_h in [20, 24, 30, 40, 48]:
    sigs = []
    for i in range(1, n - 1):
        if time_diffs.iloc[i] >= pd.Timedelta(hours=threshold_h):
            sigs.append((i - 1, int(brick_dir[i - 1])))
    for hold in [1, 2, 3, 5]:
        valid = [(idx, d, hold) for idx, d in sigs if idx + hold < n]
        r = run_fixed_hold(valid, close, ts)
        rows1.append((f"Gap >= {threshold_h}h, hold {hold} brick(s)", r))
print_table(rows1, "1. GAP-CONTINUATION SWEEP (threshold x fixed hold)")

# ============================================================
# 2. Gap continuation (20h) -- ride until reversal brick, capped.
# ============================================================
rows2 = []
gap_entry_idxs = [i - 1 for i in range(1, n - 1) if time_diffs.iloc[i] >= pd.Timedelta(hours=20)]
gap_entry_idxs = sorted(set(gap_entry_idxs))
dir_lookup = {idx: int(brick_dir[idx]) for idx in gap_entry_idxs}
for max_hold in [1, 2, 3, 5, 10, 20]:
    r = run_ride_until_reversal(gap_entry_idxs, lambda idx: dir_lookup[idx], close, brick_dir, ts, max_hold, n)
    rows2.append((f"Gap >= 20h, ride until reversal (cap {max_hold} bricks)", r))
print_table(rows2, "2. GAP CONTINUATION (20h) -- RIDE UNTIL REVERSAL, VARYING CAP")

# ============================================================
# 3. Weekend-only vs weekday-only gaps (20h threshold, hold 1).
# ============================================================
rows3 = []
weekend_sigs, weekday_sigs = [], []
for i in range(1, n - 1):
    if time_diffs.iloc[i] >= pd.Timedelta(hours=20):
        is_weekend_gap = weekday[i - 1] >= 4  # gap starts Fri or later
        entry = (i - 1, int(brick_dir[i - 1]), 1)
        (weekend_sigs if is_weekend_gap else weekday_sigs).append(entry)
rows3.append(("Gap continuation, WEEKEND gaps only (hold 1 brick)", run_fixed_hold(weekend_sigs, close, ts)))
rows3.append(("Gap continuation, WEEKDAY/news gaps only (hold 1 brick)", run_fixed_hold(weekday_sigs, close, ts)))
print_table(rows3, "3. GAP CONTINUATION SPLIT: WEEKEND VS WEEKDAY GAPS")

# ============================================================
# 4. RC(96) flip continuation -- profit test (not done before).
# ============================================================
dump = load_multiperiod_dump(RAW_DIR / "rc_history_multiperiod_p6.csv")
renko_rc = align_rc_period(renko.sort_values("timestamp", kind="stable").reset_index(drop=True), dump, 96)
rc_val = renko_rc["rc_value"].to_numpy(dtype=float)
rc_dir_arr = np.where(np.isnan(rc_val), 0, np.where(rc_val > 0, 1, np.where(rc_val < 0, -1, 0)))

rows4 = []
flip_sigs_fixed = []
flip_idxs = []
for i in range(1, n - 1):
    if rc_dir_arr[i] == 0 or rc_dir_arr[i - 1] == 0 or rc_dir_arr[i] == rc_dir_arr[i - 1]:
        continue
    flip_idxs.append(i)
    flip_sigs_fixed.append((i, int(rc_dir_arr[i]), 1))
rows4.append(("RC(96) flip continuation, hold 1 brick", run_fixed_hold(flip_sigs_fixed, close, ts)))
rc_dir_lookup = {idx: int(rc_dir_arr[idx]) for idx in flip_idxs}
for max_hold in [1, 3, 5, 10, 20]:
    r = run_ride_until_reversal(flip_idxs, lambda idx: rc_dir_lookup[idx], close, brick_dir, ts, max_hold, n)
    rows4.append((f"RC(96) flip, ride until reversal (cap {max_hold} bricks)", r))
print_table(rows4, "4. RC(96) FLIP CONTINUATION -- PROFIT TEST")

# ============================================================
# Overall ranking across everything tested here.
# ============================================================
all_rows = rows1 + rows2 + rows3 + rows4
print("\n" + "=" * 70)
print("OVERALL RANKING BY ENDING EQUITY (this script's patterns only)")
print("=" * 70)
for name, r in sorted(all_rows, key=lambda x: -x[1]["ending_equity"])[:15]:
    print(f"  ${r['ending_equity']:>18,.2f}  ({r['trades']:>6} trades, {r['wr']:>5.1f}% WR, -{r['dd_pct']:>5.1f}% DD)  {name}")
