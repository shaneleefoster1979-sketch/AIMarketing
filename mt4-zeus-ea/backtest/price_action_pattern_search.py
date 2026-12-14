#!/usr/bin/env python3
"""
price_action_pattern_search.py

Systematic search for repeating price-action patterns on the REAL
~25-year offline Renko OHLC history (genuine wicks, genuine reversal-
brick doubling -- not the synthetic 3.2yr reconstruction), per request.
Tests a battery of brick-sequence, indicator-cross, and calendar-based
hypotheses, each reporting hit rate AND sample size (n) -- a "75%+"
result on n=12 is noise, not a pattern, so every result below is shown
with its n and anything under a reasonable minimum (30) is flagged.

This deliberately tests MANY hypotheses at once (a multiple-comparisons
situation): with enough patterns tried, some will clear 75% by chance
alone even on real data. Treat a high hit rate with large n and an
identifiable mechanism as a real finding; treat a high hit rate with
small n or no plausible mechanism as likely noise.
"""
import sys
from pathlib import Path
from collections import defaultdict

import numpy as np
import pandas as pd

sys.path.insert(0, str(Path(__file__).parent))
from real_renko_loader import load_real_renko
from rc_period_sweep import load_multiperiod_dump, align_rc_period
from cci_generator import compute_cci

RAW_DIR = Path(__file__).parent / "data" / "raw"
MIN_N = 30

results = []


def record(name, hits, n, note=""):
    if n == 0:
        return
    rate = hits / n * 100
    results.append((name, rate, hits, n, note))


print("Loading the REAL offline Renko chart's OHLC history (~25 years)...")
renko = load_real_renko(RAW_DIR / "renko_ohlc_history.csv")
print(f"  {len(renko)} real bricks after dropping the seed-fill rows\n")

close = renko["close"].to_numpy(dtype=float)
open_ = renko["open"].to_numpy(dtype=float)
high = renko["high"].to_numpy(dtype=float)
low = renko["low"].to_numpy(dtype=float)
ts = renko["timestamp"]
n_bricks = len(renko)
brick_dir = np.where(close > open_, 1, -1)

# ============================================================
# 1. Run-length continuation / reversal: after N consecutive
#    same-direction bricks, what does the NEXT brick do?
# ============================================================
for N in range(1, 7):
    cont_hits, cont_n = 0, 0
    for i in range(N, n_bricks - 1):
        run = brick_dir[i - N:i]
        if len(set(run)) != 1:
            continue
        run_dir = run[0]
        if brick_dir[i - 1] == run_dir:  # redundant guard, run already checked
            pass
        # the run is bricks[i-N : i]; the "current" brick is i; next is i+1
        if brick_dir[i] != run_dir:
            continue  # the Nth brick itself must also match (true run of length N+1 up to i)
        cont_n += 1
        if brick_dir[i + 1] == run_dir:
            cont_hits += 1
    record(f"After {N+1} consecutive same-direction bricks, next brick CONTINUES", cont_hits, cont_n)

# ============================================================
# 2. Reversal brick -> next brick continues the NEW direction
#    (does the single reversal brick's new direction hold for
#    one more brick?)
# ============================================================
rev_cont_hits, rev_cont_n = 0, 0
for i in range(1, n_bricks - 1):
    if brick_dir[i] == brick_dir[i - 1]:
        continue  # not a reversal brick
    rev_cont_n += 1
    if brick_dir[i + 1] == brick_dir[i]:
        rev_cont_hits += 1
record("Reversal brick (direction flip) -> very next brick continues new direction", rev_cont_hits, rev_cont_n)

# ============================================================
# 3. Reversal brick -> next 2 bricks BOTH continue new direction
# ============================================================
rev2_hits, rev2_n = 0, 0
for i in range(1, n_bricks - 2):
    if brick_dir[i] == brick_dir[i - 1]:
        continue
    rev2_n += 1
    if brick_dir[i + 1] == brick_dir[i] and brick_dir[i + 2] == brick_dir[i]:
        rev2_hits += 1
record("Reversal brick -> next 2 bricks BOTH continue new direction", rev2_hits, rev2_n)

# ============================================================
# 4. Single pullback brick within a run -> next brick resumes
#    the ORIGINAL run direction (classic "buy the dip" pattern):
#    up,up,up,DOWN,? -- does ? go back up?
# ============================================================
for N in [2, 3, 4, 5]:
    pb_hits, pb_n = 0, 0
    for i in range(N + 1, n_bricks - 1):
        run = brick_dir[i - N - 1:i - 1]
        if len(set(run)) != 1:
            continue
        run_dir = run[0]
        if brick_dir[i - 1] != run_dir:
            continue
        if brick_dir[i] != -run_dir:  # the pullback brick
            continue
        pb_n += 1
        if brick_dir[i + 1] == run_dir:
            pb_hits += 1
    record(f"{N}-brick run then 1 pullback brick -> next brick resumes original direction", pb_hits, pb_n)

# ============================================================
# 5. Wick-based: brick with a wick (against its own close
#    direction) longer than the brick body -> next brick reverses
# ============================================================
body = np.abs(close - open_)
# Wick-against-direction size: for an up brick, the wick against direction
# is (open - low) [how far price dipped below open before closing up]; for
# a down brick, it's (high - open).
wick_against = np.where(brick_dir == 1, open_ - low, high - open_)
long_wick = wick_against > body

lw_rev_hits, lw_rev_n = 0, 0
for i in range(n_bricks - 1):
    if not long_wick[i]:
        continue
    lw_rev_n += 1
    if brick_dir[i + 1] != brick_dir[i]:
        lw_rev_hits += 1
record("Brick's against-direction wick LONGER than its body -> next brick REVERSES", lw_rev_hits, lw_rev_n)

# ============================================================
# 6. Calendar: last brick before a weekend gap -> first brick
#    after the gap (same direction = "gap continuation")
# ============================================================
gap_cont_hits, gap_cont_n = 0, 0
gap_rev_hits = 0
time_diffs = ts.diff()
for i in range(1, n_bricks):
    if time_diffs.iloc[i] >= pd.Timedelta(hours=20):  # weekend/holiday gap
        gap_cont_n += 1
        if brick_dir[i] == brick_dir[i - 1]:
            gap_cont_hits += 1
        else:
            gap_rev_hits += 1
record("Big time gap (>=20h, e.g. weekend): brick AFTER gap continues brick BEFORE gap's direction", gap_cont_hits, gap_cont_n)
record("Big time gap (>=20h): brick AFTER gap REVERSES brick BEFORE gap's direction", gap_rev_hits, gap_cont_n)

# ============================================================
# 7. Day-of-week: each calendar day's FIRST brick direction vs
#    that SAME day's LAST brick direction (does the day "finish
#    the way it started"?)
# ============================================================
df_days = pd.DataFrame({"date": ts.dt.date, "dir": brick_dir})
day_groups = df_days.groupby("date")["dir"].agg(list)
day_first_last_hits, day_first_last_n = 0, 0
for dirs in day_groups:
    if len(dirs) < 2:
        continue
    day_first_last_n += 1
    if dirs[0] == dirs[-1]:
        day_first_last_hits += 1
record("Day's FIRST brick direction == that SAME day's LAST brick direction", day_first_last_hits, day_first_last_n)

# ============================================================
# 8. Overnight: day D's LAST brick direction -> day D+1's FIRST
#    brick direction (the user's literal example, adapted)
# ============================================================
day_dates = list(day_groups.index)
overnight_hits, overnight_n = 0, 0
for k in range(len(day_dates) - 1):
    d0, d1 = day_dates[k], day_dates[k + 1]
    last0 = day_groups[d0][-1]
    first1 = day_groups[d1][0]
    overnight_n += 1
    if last0 == first1:
        overnight_hits += 1
record("Day D's LAST brick direction -> Day D+1's FIRST brick direction (same)", overnight_hits, overnight_n)

# ============================================================
# 9. RC(96) flip -> very next brick agrees with the NEW RC96 side
# ============================================================
dump = load_multiperiod_dump(RAW_DIR / "rc_history_multiperiod_p6.csv")
renko_rc = align_rc_period(renko.sort_values("timestamp", kind="stable").reset_index(drop=True), dump, 96)
rc_val = renko_rc["rc_value"].to_numpy(dtype=float)
rc_dir_arr = np.where(np.isnan(rc_val), 0, np.where(rc_val > 0, 1, np.where(rc_val < 0, -1, 0)))

rc_flip_hits, rc_flip_n = 0, 0
for i in range(1, n_bricks - 1):
    if rc_dir_arr[i] == 0 or rc_dir_arr[i - 1] == 0:
        continue
    if rc_dir_arr[i] == rc_dir_arr[i - 1]:
        continue  # not a flip
    rc_flip_n += 1
    if brick_dir[i + 1] == rc_dir_arr[i]:
        rc_flip_hits += 1
record("RC(96) just flipped -> very next brick agrees with RC96's NEW direction", rc_flip_hits, rc_flip_n)

# ============================================================
# 10. CCI zero-line cross -> very next brick agrees with CCI's new side
# ============================================================
renko_cci = compute_cci(renko)
cci_val = renko_cci["cci_value"].to_numpy(dtype=float)
cci_dir_arr = np.where(np.isnan(cci_val), 0, np.where(cci_val > 0, 1, np.where(cci_val < 0, -1, 0)))

cci_cross_hits, cci_cross_n = 0, 0
for i in range(1, n_bricks - 1):
    if cci_dir_arr[i] == 0 or cci_dir_arr[i - 1] == 0:
        continue
    if cci_dir_arr[i] == cci_dir_arr[i - 1]:
        continue
    cci_cross_n += 1
    if brick_dir[i + 1] == cci_dir_arr[i]:
        cci_cross_hits += 1
record("CCI(14) just crossed zero -> very next brick agrees with CCI's NEW side", cci_cross_hits, cci_cross_n)

# ============================================================
# 11. RC(96) + brick agree -> stays agreeing N bricks later (trend persistence)
# ============================================================
for N in [5, 10, 20]:
    persist_hits, persist_n = 0, 0
    for i in range(n_bricks - N):
        if rc_dir_arr[i] == 0 or brick_dir[i] != rc_dir_arr[i]:
            continue
        persist_n += 1
        if brick_dir[i + N] == rc_dir_arr[i]:
            persist_hits += 1
    record(f"RC(96)+brick agree -> brick {N} bricks later still matches that direction", persist_hits, persist_n)

# ============================================================
# Print results sorted by hit rate, flagging n < MIN_N
# ============================================================
print(f"{'Pattern':<78} {'Rate':>7} {'Hits':>7} {'n':>8}")
print("-" * 104)
for name, rate, hits, n, note in sorted(results, key=lambda r: -r[1]):
    flag = "  <-- LOW n, likely noise" if n < MIN_N else ""
    print(f"{name:<78} {rate:6.1f}% {hits:7d} {n:8d}{flag}")

print(f"\n>= 75% hit rate AND n >= {MIN_N}:")
qualifying = [r for r in results if r[1] >= 75.0 and r[3] >= MIN_N]
if not qualifying:
    print("  (none)")
for name, rate, hits, n, note in sorted(qualifying, key=lambda r: -r[1]):
    print(f"  {rate:5.1f}%  (n={n:>6})  {name}")
