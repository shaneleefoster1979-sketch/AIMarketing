#!/usr/bin/env python3
"""
price_action_pattern_profit_test.py

Takes every NON-RC pattern from price_action_pattern_search.py that beat
50% (i.e. has positive directional edge on its own), and runs each one as
a standalone, non-overlapping, single-leg trading rule on the real 25yr
dataset: enter at the signal brick's close in the predicted direction,
hold exactly the pattern's own prediction horizon (1 brick, or 2 for the
"next 2 bricks" variant), exit at that brick's close. Position sizing
reuses zeus_backtest.py's get_lot_size() exactly as every other backtest
in this project does (3% total risk, sized off the global
ZEUS_STOP_LOSS_PIPS=60 constant, NOT a per-pattern stop -- same
convention used everywhere else here, kept for direct comparability).
Starting balance $1,000, compounding, 1.0 pip spread per trade.
"""
import sys
from pathlib import Path

import numpy as np
import pandas as pd

sys.path.insert(0, str(Path(__file__).parent))
from real_renko_loader import load_real_renko
from cci_generator import compute_cci
from rc96_wick_direction_test import max_drawdown
import zeus_backtest as zb

RAW_DIR = Path(__file__).parent / "data" / "raw"
STARTING_BALANCE = 1000.0
SPREAD_PIPS = 1.0


def run_signals(signals: list[tuple[int, int, int]], close: np.ndarray, ts) -> dict:
    """signals: list of (entry_idx, direction, hold_bricks), sorted by entry_idx."""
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
    wins = sum(1 for t in trade_log if t["pnl"] > 0)
    wr = wins / len(trade_log) * 100 if trade_log else float("nan")
    dd_pct, dd_dollars, peak, trough = max_drawdown(equity_curve)
    return {"trades": len(trade_log), "wr": wr, "ending_equity": equity,
            "dd_pct": dd_pct, "dd_dollars": dd_dollars}


print("Loading the REAL offline Renko chart's OHLC history (~25 years)...")
renko = load_real_renko(RAW_DIR / "renko_ohlc_history.csv")
print(f"  {len(renko)} real bricks after dropping the seed-fill rows\n")

close = renko["close"].to_numpy(dtype=float)
open_ = renko["open"].to_numpy(dtype=float)
ts = renko["timestamp"]
n = len(renko)
brick_dir = np.where(close > open_, 1, -1)

patterns = {}

# A. Big gap (>=20h) -> continues pre-gap direction, hold 1 brick.
# Entry at close[i-1] (pre-gap brick), direction = brick_dir[i-1], exit close[i].
time_diffs = ts.diff()
sigs = []
for i in range(1, n - 1):
    if time_diffs.iloc[i] >= pd.Timedelta(hours=20):
        sigs.append((i - 1, int(brick_dir[i - 1]), 1))
patterns["Gap continuation (>=20h gap, hold 1 brick)"] = sigs

# B. Day D last brick -> Day D+1 first brick, hold = exit at D+1's first brick close.
df_days = pd.DataFrame({"idx": np.arange(n), "date": ts.dt.date, "dir": brick_dir})
day_groups = df_days.groupby("date").agg(first_idx=("idx", "first"), last_idx=("idx", "last"), last_dir=("dir", "last"))
day_groups = day_groups.sort_values("first_idx")
sigs = []
rows = day_groups.to_records()
for k in range(len(rows) - 1):
    last_idx0, last_dir0 = int(rows[k]["last_idx"]), int(rows[k]["last_dir"])
    first_idx1 = int(rows[k + 1]["first_idx"])
    hold = first_idx1 - last_idx0
    if hold > 0:
        sigs.append((last_idx0, last_dir0, hold))
patterns["Overnight continuation (day D last -> day D+1 first)"] = sigs

# C. Reversal brick -> next brick continues, hold 1 brick.
sigs = []
for i in range(1, n - 1):
    if brick_dir[i] != brick_dir[i - 1]:
        sigs.append((i, int(brick_dir[i]), 1))
patterns["Reversal-brick continuation (hold 1 brick)"] = sigs

# D. After 2 consecutive same-direction bricks -> next continues, hold 1 brick.
sigs = []
for i in range(2, n - 1):
    if brick_dir[i] == brick_dir[i - 1] == brick_dir[i - 2]:
        sigs.append((i, int(brick_dir[i]), 1))
patterns["After 2 consecutive bricks, continuation (hold 1 brick)"] = sigs

# E. CCI(14) zero-cross -> next brick agrees with new side, hold 1 brick.
renko_cci = compute_cci(renko)
cci_val = renko_cci["cci_value"].to_numpy(dtype=float)
cci_dir_arr = np.where(np.isnan(cci_val), 0, np.where(cci_val > 0, 1, np.where(cci_val < 0, -1, 0)))
sigs = []
for i in range(1, n - 1):
    if cci_dir_arr[i] == 0 or cci_dir_arr[i - 1] == 0:
        continue
    if cci_dir_arr[i] == cci_dir_arr[i - 1]:
        continue
    sigs.append((i, int(cci_dir_arr[i]), 1))
patterns["CCI(14) zero-cross continuation (hold 1 brick)"] = sigs

print(f"{'Pattern':<60} {'Trades':>7} {'WR':>7} {'Ending Equity':>20} {'Max DD':>18}")
print("-" * 118)
rows_out = []
for name, sigs in patterns.items():
    sigs_sorted = sorted(sigs, key=lambda s: s[0])
    r = run_signals(sigs_sorted, close, ts)
    rows_out.append((name, r))
    print(f"{name:<60} {r['trades']:>7} {r['wr']:>6.1f}% ${r['ending_equity']:>18,.2f} -{r['dd_pct']:>5.1f}% (-${r['dd_dollars']:,.2f})")

print("\nRanked by ending equity:")
for name, r in sorted(rows_out, key=lambda x: -x[1]["ending_equity"]):
    print(f"  ${r['ending_equity']:>18,.2f}  {name}")
