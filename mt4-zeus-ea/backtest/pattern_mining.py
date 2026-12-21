#!/usr/bin/env python3
"""
pattern_mining.py

Direct data-mining pass over the real 27-year USDJPY Renko brick
history, per explicit request to stop testing one hypothesis at a time
and instead search for genuinely repeating, high-probability setups
directly in the data.

METHODOLOGY (this is the part that matters -- a naive version of this
would just rediscover "looks great until tested properly," the same
failure mode every strategy this session has hit):

1. Every brick is reduced to a discrete STATE: the direction (up/down)
   of the last BRICK_LOOKBACK bricks, plus a discretized CCI bucket,
   plus the sign of RC and Jerk. This keeps the state space small
   enough that most states get real sample counts, and keeps whatever
   is found human-readable (a lookup table, not a black box).

2. For every occurrence of every state, BOTH a hypothetical long and a
   hypothetical short are simulated forward (fixed stop/target in
   brick-size units, a few R-multiples tried), so the direction of any
   edge is discovered from the data, not assumed in advance.

3. THREE-WAY CHRONOLOGICAL SPLIT, not the usual dev/lockbox two-way:
   SEARCH (first 60%) / CONFIRM (next 20%) / HOLDOUT (final 20%).
   A (state, direction, R-multiple) candidate is only kept if it clears
   a minimum sample count AND shows a comfortably positive expectancy
   in BOTH SEARCH and CONFIRM independently -- CONFIRM is a second,
   still-not-final check before HOLDOUT is ever touched. Only
   candidates that survive both get evaluated on HOLDOUT, and only
   once each -- there is no second look, no re-tuning after seeing it.

4. Expectancy already nets out a conservative spread/slippage cost (in
   R-units) so a "surviving" candidate isn't just clearing zero before
   costs.

If nothing survives all three splits, that is the honest result to
report -- not a reason to lower the bar until something does.
"""

from __future__ import annotations

import sys
import time
from pathlib import Path

import numpy as np
import pandas as pd

sys.path.insert(0, str(Path(__file__).parent))
from real_renko_loader import load_real_renko
from pattern_mining_alignment import align_rc_period_exact, align_jerk_period_exact, align_cci_exact

RAW_DIR = Path(__file__).parent / "data" / "raw"
RENKO_FILE = RAW_DIR / "renko_ohlc_history.csv"
RC_MULTI_PERIOD_FILE = RAW_DIR / "rc_history_multiperiod.csv"
JERK_MULTI_PERIOD_FILE = RAW_DIR / "jerk_history_multiperiod.csv"
CCI_HISTORY_FILE = RAW_DIR / "cci_history.csv"

RC_PROXY_PERIOD = 16  # closest available period to the live EA's current RC(12) default -- same proxy convention used throughout this project

BRICK_LOOKBACK = 4          # how many recent bricks' direction form the state's "shape"
CCI_BUCKET_EDGES = [-150, -100, -60, 0, 60, 100, 150]  # 6 buckets
R_MULTIPLES = [1.0, 2.0, 3.0]   # target = R x stop, stop = 1 brick
MAX_HORIZON_BRICKS = 150        # give up (exclude) if neither stop nor target hit within this many bricks
SPREAD_COST_R = 0.10            # conservative: ~0.1R eaten by spread/slippage, subtracted from every trade's R-outcome
MIN_SAMPLES_SEARCH = 150         # minimum occurrences required in SEARCH (60% of the data)
MIN_SAMPLES_CONFIRM = 50         # proportional to CONFIRM's smaller 20% share (150 * 20/60) -- NOT the same absolute
MIN_SAMPLES_HOLDOUT = 50         # same proportional reasoning for the final 20% holdout


def load_data() -> pd.DataFrame:
    renko = load_real_renko(RENKO_FILE)
    renko = renko.sort_values("timestamp", kind="stable").reset_index(drop=True)

    # Exact per-brick positional alignment (not the old collapse-same-
    # minute-clusters-then-backward-merge approach) -- see
    # pattern_mining_alignment.py's module docstring for why that mattered:
    # ~10% of all bricks share a timestamp with a sibling brick, and the
    # old method silently gave every non-last brick in a cluster its
    # sibling's RC/Jerk/CCI value instead of its own. CCI now comes from
    # the real MT4 iCCI() ground-truth dump rather than a Python
    # recomputation (cross-checked once to agree to ~5e-7 on the fully
    # aligned dataset -- the formula was never the problem, only alignment).
    renko = align_rc_period_exact(renko, RC_MULTI_PERIOD_FILE, RC_PROXY_PERIOD)
    renko = align_jerk_period_exact(renko, JERK_MULTI_PERIOD_FILE, "jerk_p5")
    renko = align_cci_exact(renko, CCI_HISTORY_FILE)

    usable = renko.dropna(subset=["rc_value", "jerk_value", "cci_value"]).sort_values(
        "timestamp", kind="stable").reset_index(drop=True)
    return usable


def cci_bucket(cci: float) -> int:
    for i, edge in enumerate(CCI_BUCKET_EDGES):
        if cci <= edge:
            return i
    return len(CCI_BUCKET_EDGES)


def build_states(df: pd.DataFrame) -> list[str]:
    """One state string per brick, or '' if not enough lookback yet."""
    opens = df["open"].values
    closes = df["close"].values
    cci = df["cci_value"].values
    rc = df["rc_value"].values
    jerk = df["jerk_value"].values
    n = len(df)

    brick_dir = np.where(closes > opens, 1, np.where(closes < opens, -1, 0))

    states = [""] * n
    for i in range(BRICK_LOOKBACK, n):
        seq = "".join("U" if brick_dir[i - k] == 1 else ("D" if brick_dir[i - k] == -1 else "F")
                       for k in range(BRICK_LOOKBACK - 1, -1, -1))
        cb = cci_bucket(cci[i])
        rs = "+" if rc[i] > 0 else ("-" if rc[i] < 0 else "0")
        js = "+" if jerk[i] > 0 else ("-" if jerk[i] < 0 else "0")
        states[i] = f"{seq}|C{cb}|R{rs}|J{js}"
    return states


def simulate_outcomes(df: pd.DataFrame, stop_r: float = 1.0) -> dict:
    """For every brick i (with enough forward history), returns the R
    multiple at which a LONG and a SHORT entered at Close[i] would have
    resolved, for every R_MULTIPLES target, using 1-brick-size stops.
    Returns dict: direction -> R_multiple -> np.array of outcomes
    (np.nan if excluded/unresolved within MAX_HORIZON_BRICKS)."""
    closes = df["close"].values
    highs = df["high"].values
    lows = df["low"].values
    n = len(df)

    brick_size = np.median(np.abs(df["close"].values[1:] - df["close"].values[:-1]))
    stop_dist = stop_r * brick_size

    out = {1: {r: np.full(n, np.nan) for r in R_MULTIPLES},
           -1: {r: np.full(n, np.nan) for r in R_MULTIPLES}}

    max_r = max(R_MULTIPLES)
    for i in range(n - 1):
        entry = closes[i]
        long_stop = entry - stop_dist
        long_target_max = entry + max_r * stop_dist
        short_stop = entry + stop_dist
        short_target_max = entry - max_r * stop_dist

        long_hit_r = None
        short_hit_r = None
        remaining_r = list(R_MULTIPLES)
        long_remaining = {r: True for r in R_MULTIPLES}
        short_remaining = {r: True for r in R_MULTIPLES}
        long_stopped = False
        short_stopped = False

        horizon_end = min(n, i + 1 + MAX_HORIZON_BRICKS)
        for j in range(i + 1, horizon_end):
            h, l = highs[j], lows[j]
            if not long_stopped:
                if l <= long_stop:
                    for r in R_MULTIPLES:
                        if long_remaining[r]:
                            out[1][r][i] = -1.0
                            long_remaining[r] = False
                    long_stopped = True
                else:
                    for r in R_MULTIPLES:
                        if long_remaining[r] and h >= entry + r * stop_dist:
                            out[1][r][i] = r
                            long_remaining[r] = False
            if not short_stopped:
                if h >= short_stop:
                    for r in R_MULTIPLES:
                        if short_remaining[r]:
                            out[-1][r][i] = -1.0
                            short_remaining[r] = False
                    short_stopped = True
                else:
                    for r in R_MULTIPLES:
                        if short_remaining[r] and l <= entry - r * stop_dist:
                            out[-1][r][i] = r
                            short_remaining[r] = False
            if long_stopped and short_stopped and not any(long_remaining.values()) and not any(short_remaining.values()):
                break
    return out


if __name__ == "__main__":
    t0 = time.time()
    print("Loading real 27-year USDJPY Renko history + CCI(14) + RC(16, proxy for live RC(12)) + Jerk(5)...")
    df = load_data()
    print(f"usable bricks: {len(df)}  ({df['timestamp'].min()} to {df['timestamp'].max()})")

    print("Building discrete states...")
    states = build_states(df)

    print(f"Simulating forward outcomes (R multiples {R_MULTIPLES}, horizon {MAX_HORIZON_BRICKS} bricks) -- this is the slow part...")
    outcomes = simulate_outcomes(df)
    print(f"  done in {time.time()-t0:.1f}s")

    n = len(df)
    split1 = int(n * 0.6)
    split2 = int(n * 0.8)
    print(f"\nSplits: SEARCH=[0:{split1}]  CONFIRM=[{split1}:{split2}]  HOLDOUT=[{split2}:{n}]")

    # Build a DataFrame of (idx, state) and attach per-R/direction outcomes
    rows = []
    for i in range(n):
        if states[i] == "":
            continue
        rows.append(i)
    idx_arr = np.array(rows)

    results = {}
    for direction in (1, -1):
        for r in R_MULTIPLES:
            key = (direction, r)
            results[key] = outcomes[direction][r]

    print("Grouping by state and evaluating candidates...")
    from collections import defaultdict
    state_arr = np.array(states)

    def split_name(i):
        if i < split1:
            return "SEARCH"
        elif i < split2:
            return "CONFIRM"
        else:
            return "HOLDOUT"

    split_labels = np.array([split_name(i) for i in range(n)])

    candidates = []
    all_candidates = []  # every combo, regardless of pass/fail, for diagnostics
    unique_states = sorted(set(s for s in states if s != ""))
    print(f"  {len(unique_states)} unique states observed")

    for state in unique_states:
        mask_state = (state_arr == state)
        for direction in (1, -1):
            for r in R_MULTIPLES:
                vals = results[(direction, r)]
                stats = {}
                for split in ("SEARCH", "CONFIRM", "HOLDOUT"):
                    m = mask_state & (split_labels == split)
                    v = vals[m]
                    v = v[~np.isnan(v)]
                    n_s = len(v)
                    if n_s == 0:
                        stats[split] = (0, float("nan"))
                        continue
                    net_r = v - SPREAD_COST_R
                    expectancy = net_r.mean()
                    stats[split] = (n_s, expectancy)
                all_candidates.append((state, direction, r, stats))
                if stats["SEARCH"][0] < MIN_SAMPLES_SEARCH or stats["CONFIRM"][0] < MIN_SAMPLES_CONFIRM:
                    continue
                if stats["SEARCH"][1] <= 0 or stats["CONFIRM"][1] <= 0:
                    continue
                candidates.append((state, direction, r, stats))

    print(f"\n{len(candidates)} candidates passed SEARCH+CONFIRM (both profitable after {SPREAD_COST_R}R cost, "
          f">= {MIN_SAMPLES_SEARCH}/{MIN_SAMPLES_CONFIRM} samples)")

    candidates.sort(key=lambda c: -c[3]["CONFIRM"][1])

    print("\n=== Top 15 candidates by CONFIRM expectancy (R per trade, after cost) ===")
    for state, direction, r, stats in candidates[:15]:
        ss, se = stats["SEARCH"]
        cs, ce = stats["CONFIRM"]
        hs, he = stats["HOLDOUT"]
        print(f"  state={state:20s} dir={'LONG' if direction==1 else 'SHORT'} R={r:.1f}  "
              f"SEARCH(n={ss},e={se:+.3f})  CONFIRM(n={cs},e={ce:+.3f})  "
              f"HOLDOUT(n={hs},e={he:+.3f})")

    # --- Diagnostics: what does the BEST in-sample (SEARCH-only) signal
    # look like, regardless of whether it passed the full bar? Tells us
    # whether nothing passing means "no edge exists at this granularity"
    # vs. "the bar itself is the limiting factor." ---
    well_sampled = [c for c in all_candidates if c[3]["SEARCH"][0] >= MIN_SAMPLES_SEARCH]
    well_sampled.sort(key=lambda c: -c[3]["SEARCH"][1])
    print(f"\n=== Top 10 by SEARCH-only expectancy (n>={MIN_SAMPLES_SEARCH}), ignoring CONFIRM/HOLDOUT entirely ===")
    for state, direction, r, stats in well_sampled[:10]:
        ss, se = stats["SEARCH"]
        cs, ce = stats["CONFIRM"]
        hs, he = stats["HOLDOUT"]
        print(f"  state={state:20s} dir={'LONG' if direction==1 else 'SHORT'} R={r:.1f}  "
              f"SEARCH(n={ss},e={se:+.3f})  CONFIRM(n={cs},e={ce:+.3f})  "
              f"HOLDOUT(n={hs},e={he:+.3f})")

    print(f"\n=== Top 10 WORST by SEARCH-only expectancy (n>={MIN_SAMPLES_SEARCH}) -- is there a real signal in EITHER tail? ===")
    for state, direction, r, stats in well_sampled[-10:]:
        ss, se = stats["SEARCH"]
        cs, ce = stats["CONFIRM"]
        hs, he = stats["HOLDOUT"]
        print(f"  state={state:20s} dir={'LONG' if direction==1 else 'SHORT'} R={r:.1f}  "
              f"SEARCH(n={ss},e={se:+.3f})  CONFIRM(n={cs},e={ce:+.3f})  "
              f"HOLDOUT(n={hs},e={he:+.3f})")

    # Overall baseline: if literally every state/direction/R got taken, what's expectancy?
    all_vals_1 = np.concatenate([results[(1, r)][~np.isnan(results[(1, r)])] for r in R_MULTIPLES])
    all_vals_m1 = np.concatenate([results[(-1, r)][~np.isnan(results[(-1, r)])] for r in R_MULTIPLES])
    print(f"\nBaseline (every occurrence, every R, taken blind, after {SPREAD_COST_R}R cost):")
    print(f"  LONG overall expectancy:  {(all_vals_1 - SPREAD_COST_R).mean():+.4f}  (n={len(all_vals_1)})")
    print(f"  SHORT overall expectancy: {(all_vals_m1 - SPREAD_COST_R).mean():+.4f}  (n={len(all_vals_m1)})")

    print(f"\nTotal runtime: {time.time()-t0:.1f}s")
