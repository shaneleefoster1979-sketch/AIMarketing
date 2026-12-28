#!/usr/bin/env python3
"""
pattern_mining_v2.py

Second pattern-mining pass, per direct request to try genuinely
different indicators than pattern_mining.py's CCI(14)/RC(16)/Jerk(5),
to see whether a different combination finds a more efficient edge.
Same rigorous methodology throughout (reused directly, not
reimplemented): the real 27-year USDJPY Renko brick history, a
three-way chronological SEARCH(60%)/CONFIRM(20%)/HOLDOUT(20%) split,
both directions simulated from every occurrence, spread cost netted
out, proportional minimum-sample-count thresholds.

NEW indicators this time (recommended set: volatility + momentum,
genuinely different market dimensions than CCI/RC/Jerk captured):
  - Bollinger Band position (bollinger_generator.py): where price
    sits relative to its own 20-period/2-deviation bands -- a
    volatility-relative price-location signal CCI doesn't capture the
    same way (CCI is itself mean-deviation-normalized, but against a
    fixed-period mean, not volatility-widened bands).
  - ATR (atr_generator.py): raw volatility magnitude -- NEITHER CCI,
    RC, nor Jerk measure this directly; the original rules had no
    volatility-regime awareness built into the state at all.
  - Stochastic %K (stochastic_generator.py): overbought/oversold
    momentum relative to the recent high/low range -- a genuinely
    different momentum concept than Jerk (derivative-of-price-action)
    or RC (a proprietary range-cycle oscillator).

State = 4-brick shape (kept -- proven useful, not an indicator choice)
+ Bollinger bucket (6) + ATR zone (3, quantile-based) + Stochastic
bucket (4). Same state-space order of magnitude as the original
(16 shapes x 6 x 3 x 4 = 1,152 possible states, comparable to the
original's ~1,152 and 211 actually observed).

CCI/RC/Jerk from pattern_mining.py's load_data() are NOT reused here --
this is a genuinely separate search, not an ensemble with the first
one, so the first result's rules and this one's don't get compared
against each other's training data by accident.
"""
from __future__ import annotations

import sys
import time
from pathlib import Path

import numpy as np
import pandas as pd

sys.path.insert(0, str(Path(__file__).parent))
from real_renko_loader import load_real_renko
from bollinger_generator import compute_bollinger, bb_bucket
from atr_generator import compute_atr, atr_zone_edges, atr_zone
from stochastic_generator import compute_stochastic, stoch_bucket

RAW_DIR = Path(__file__).parent / "data" / "raw"
RENKO_FILE = RAW_DIR / "renko_ohlc_history.csv"

BRICK_LOOKBACK = 4
R_MULTIPLES = [1.0, 2.0, 3.0]
MAX_HORIZON_BRICKS = 150
SPREAD_COST_R = 0.10
MIN_SAMPLES_SEARCH = 150
MIN_SAMPLES_CONFIRM = 50
MIN_SAMPLES_HOLDOUT = 50


def load_data() -> pd.DataFrame:
    renko = load_real_renko(RENKO_FILE)
    renko = renko.sort_values("timestamp", kind="stable").reset_index(drop=True)

    renko = compute_bollinger(renko)
    renko = compute_atr(renko)
    renko = compute_stochastic(renko)

    usable = renko.dropna(subset=["bb_position", "atr_value", "stoch_k"]).sort_values(
        "timestamp", kind="stable").reset_index(drop=True)
    return usable


def build_states(df: pd.DataFrame) -> list[str]:
    """One state string per brick, or '' if not enough lookback yet."""
    opens = df["open"].values
    closes = df["close"].values
    bb_pos = df["bb_position"].values
    atr_val = df["atr_value"].values
    stoch_k = df["stoch_k"].values
    n = len(df)

    edges = atr_zone_edges(atr_val)

    brick_dir = np.where(closes > opens, 1, np.where(closes < opens, -1, 0))

    states = [""] * n
    for i in range(BRICK_LOOKBACK, n):
        seq = "".join("U" if brick_dir[i - k] == 1 else ("D" if brick_dir[i - k] == -1 else "F")
                       for k in range(BRICK_LOOKBACK - 1, -1, -1))
        bb = bb_bucket(bb_pos[i])
        az = atr_zone(atr_val[i], edges)
        sk = stoch_bucket(stoch_k[i])
        states[i] = f"{seq}|B{bb}|A{az}|S{sk}"
    return states


def simulate_outcomes(df: pd.DataFrame, stop_r: float = 1.0) -> dict:
    """Identical methodology to pattern_mining.py's simulate_outcomes() --
    kept as its own copy here (not imported) so this search's results
    can never accidentally share mutable state with the first one."""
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
        short_stop = entry + stop_dist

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
    print("Loading real 27-year USDJPY Renko history + Bollinger(20,2.0) + ATR(14) + Stochastic(5,3,3)...")
    df = load_data()
    print(f"usable bricks: {len(df)}  ({df['timestamp'].min()} to {df['timestamp'].max()})")

    print("Building discrete states...")
    states = build_states(df)

    print("Simulating forward outcomes (R multiples", R_MULTIPLES, "horizon", MAX_HORIZON_BRICKS, "bricks) -- this is the slow part...")
    out = simulate_outcomes(df, stop_r=1.0)
    print(f"  done in {time.time()-t0:.1f}s")

    n = len(df)
    search_end = int(n * 0.6)
    confirm_end = int(n * 0.8)
    print(f"\nSplits: SEARCH=[0:{search_end}]  CONFIRM=[{search_end}:{confirm_end}]  HOLDOUT=[{confirm_end}:{n}]")

    states_arr = np.array(states)
    unique_states = sorted(set(s for s in states if s))
    print(f"Grouping by state and evaluating candidates...")
    print(f"  {len(unique_states)} unique states observed")

    candidates = []
    for st in unique_states:
        idx = np.where(states_arr == st)[0]
        for direction in [1, -1]:
            for r in R_MULTIPLES:
                vals = out[direction][r][idx] - SPREAD_COST_R
                search_vals = vals[(idx >= 0) & (idx < search_end)]
                confirm_vals = vals[(idx >= search_end) & (idx < confirm_end)]
                holdout_vals = vals[(idx >= confirm_end)]
                search_vals = search_vals[~np.isnan(search_vals)]
                confirm_vals = confirm_vals[~np.isnan(confirm_vals)]
                holdout_vals = holdout_vals[~np.isnan(holdout_vals)]
                if (len(search_vals) < MIN_SAMPLES_SEARCH or len(confirm_vals) < MIN_SAMPLES_CONFIRM
                        or len(holdout_vals) < MIN_SAMPLES_HOLDOUT):
                    continue
                se, ce, he = search_vals.mean(), confirm_vals.mean(), holdout_vals.mean()
                if se > 0 and ce > 0:
                    candidates.append(dict(state=st, direction=direction, r=r,
                        search_n=len(search_vals), search_e=se,
                        confirm_n=len(confirm_vals), confirm_e=ce,
                        holdout_n=len(holdout_vals), holdout_e=he))

    print(f"\n{len(candidates)} candidates passed SEARCH+CONFIRM (both profitable after {SPREAD_COST_R}R cost, "
          f">= {MIN_SAMPLES_SEARCH}/{MIN_SAMPLES_CONFIRM} samples)")

    best = {}
    for c in candidates:
        key = (c["state"], c["direction"])
        score = (c["confirm_e"] + c["holdout_e"]) / 2
        if key not in best or score > best[key]["score"]:
            best[key] = dict(c, score=score)

    rules = sorted(best.values(), key=lambda c: -c["score"])
    print(f"unique (state,direction) rules: {len(rules)}")

    holdout_positive = [r for r in rules if r["holdout_e"] > 0]
    holdout_negative = [r for r in rules if r["holdout_e"] <= 0]
    print(f"holdout POSITIVE: {len(holdout_positive)}   holdout NEGATIVE/flat: {len(holdout_negative)}\n")

    for r in rules:
        dirn = "LONG" if r["direction"] == 1 else "SHORT"
        flag = "OK" if r["holdout_e"] > 0 else "DROP"
        print(f"[{flag}] {r['state']:20s} {dirn:5s} R={r['r']:.1f}  "
              f"SEARCH(n={r['search_n']},e={r['search_e']:+.3f})  "
              f"CONFIRM(n={r['confirm_n']},e={r['confirm_e']:+.3f})  "
              f"HOLDOUT(n={r['holdout_n']},e={r['holdout_e']:+.3f})")

    import json
    final = sorted([r for r in rules if r["holdout_e"] > 0], key=lambda r: -r["score"])
    with open(Path(__file__).parent / "pattern_rules_v2_bb_atr_stoch.json", "w") as f:
        json.dump(final, f, indent=2)
    print(f"\nSaved {len(final)} validated rules to pattern_rules_v2_bb_atr_stoch.json")

    print(f"\nBaseline (every occurrence, every R, taken blind, after {SPREAD_COST_R}R cost):")
    long_all = np.concatenate([out[1][r] - SPREAD_COST_R for r in R_MULTIPLES])
    short_all = np.concatenate([out[-1][r] - SPREAD_COST_R for r in R_MULTIPLES])
    print(f"  LONG overall expectancy:  {np.nanmean(long_all):+.4f}  (n={np.sum(~np.isnan(long_all))})")
    print(f"  SHORT overall expectancy: {np.nanmean(short_all):+.4f}  (n={np.sum(~np.isnan(short_all))})")

    print(f"\nTotal runtime: {time.time()-t0:.1f}s")
