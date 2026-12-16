#!/usr/bin/env python3
"""
session_open_continuation_run_test.py

Extends session_open_continuation_test.py: for each of the 4 major FX
session opens, finds the first real brick at/after that session's open
on each calendar day (same crossing logic as the indicator), then checks
-- for N = 1..6 -- whether the NEXT N bricks ALL continue in that
session-open brick's direction (a clean run, not just "does the very
next one match"). Reports hit rate + n per session per N on the real
25yr dataset.
"""
import sys
from pathlib import Path

import numpy as np
import pandas as pd

sys.path.insert(0, str(Path(__file__).parent))
from real_renko_loader import load_real_renko

RAW_DIR = Path(__file__).parent / "data" / "raw"
MIN_N = 30
MAX_RUN = 6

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

session_open_idxs = {}
for session_name, (hour, minute) in SESSIONS.items():
    idxs = []
    last_day_found = None
    for i in range(n - 1):
        day = dates[i]
        if day == last_day_found:
            continue
        target = pd.Timestamp(day, tz="UTC") + pd.Timedelta(hours=hour, minutes=minute)
        if ts.iloc[i] >= target and (i == 0 or ts.iloc[i - 1] < target):
            last_day_found = day
            idxs.append(i)
    session_open_idxs[session_name] = idxs

header = f"{'Session':<12}" + "".join(f"{('N='+str(k)+' bricks'):>16}" for k in range(1, MAX_RUN + 1))
print(header)
print("-" * len(header))

rows_out = {name: [] for name in SESSIONS}
for session_name, idxs in session_open_idxs.items():
    line = f"{session_name:<12}"
    for run_len in range(1, MAX_RUN + 1):
        hits, total = 0, 0
        for i in idxs:
            if i + run_len >= n:
                continue
            total += 1
            d = brick_dir[i]
            if all(brick_dir[i + k] == d for k in range(1, run_len + 1)):
                hits += 1
        rate = hits / total * 100 if total else float("nan")
        rows_out[session_name].append((run_len, rate, hits, total))
        flag = "*" if total < MIN_N else " "
        line += f"{rate:14.1f}%{flag}"
    print(line)

print(f"\n(n for each session/N -- * flags n < {MIN_N})")
for session_name, rows in rows_out.items():
    print(f"  {session_name}: " + ", ".join(f"N={r[0]} n={r[3]}" for r in rows))
