#!/usr/bin/env python3
"""
session_open_continuation_test.py

For each of the 4 major FX session opens (Sydney, Tokyo, London, New
York -- same set SessionOpenLines.mq4 draws, same UTC times), finds the
first real brick at or after that session's open time on each calendar
day (identical "crossing" logic to the indicator: first brick whose
timestamp >= target, where the previous brick's timestamp < target --
works correctly on irregularly-spaced Renko bricks, not just regular
time bars). For that session-open brick, checks whether the VERY NEXT
brick closes in the SAME direction (continuation) or the opposite
(reversal). Reports hit rate + n per session on the real 25yr dataset,
to see which session open (if any) has the highest same-direction
continuation probability.

Session times are plain UTC (matching real_renko_loader's UTC-localized
timestamps directly -- no broker GMT offset needed here, unlike the
live indicator, since this works straight off the source data's own
UTC timestamps). Defaults are standard/winter-time approximations,
same caveat as the indicator: London/New York shift 1 hour during
their respective DST periods, not accounted for here.
"""
import sys
from pathlib import Path

import numpy as np
import pandas as pd

sys.path.insert(0, str(Path(__file__).parent))
from real_renko_loader import load_real_renko

RAW_DIR = Path(__file__).parent / "data" / "raw"
MIN_N = 30

SESSIONS = {
    "Sydney":   (22, 0),
    "Tokyo":    (0, 0),
    "London":   (8, 0),
    "New York": (13, 0),
}

print("Loading the REAL offline Renko chart's OHLC history (~25 years)...")
renko = load_real_renko(RAW_DIR / "renko_ohlc_history.csv")
print(f"  {len(renko)} real bricks after dropping the seed-fill rows\n")

close = renko["close"].to_numpy(dtype=float)
open_ = renko["open"].to_numpy(dtype=float)
ts = renko["timestamp"]
n = len(renko)
brick_dir = np.where(close > open_, 1, -1)

dates = ts.dt.date.to_numpy()
times = ts.to_numpy()

results = []
for session_name, (hour, minute) in SESSIONS.items():
    hits, total = 0, 0
    last_day_found = None
    for i in range(n - 1):
        day = dates[i]
        if day == last_day_found:
            continue
        target = pd.Timestamp(day, tz="UTC") + pd.Timedelta(hours=hour, minutes=minute)
        if ts.iloc[i] >= target and (i == 0 or ts.iloc[i - 1] < target):
            # i is the first brick at/after this session's open on this day
            last_day_found = day
            total += 1
            if brick_dir[i + 1] == brick_dir[i]:
                hits += 1
    rate = hits / total * 100 if total else float("nan")
    results.append((session_name, rate, hits, total))

print(f"{'Session':<12} {'Continuation Rate':>18} {'Hits':>7} {'n':>7}")
print("-" * 48)
for name, rate, hits, total in sorted(results, key=lambda r: -r[1]):
    flag = "  <-- LOW n, likely noise" if total < MIN_N else ""
    print(f"{name:<12} {rate:17.1f}% {hits:7d} {total:7d}{flag}")

best = max(results, key=lambda r: r[1])
print(f"\nHighest same-direction continuation probability: {best[0]} at {best[1]:.1f}% (n={best[3]})")
