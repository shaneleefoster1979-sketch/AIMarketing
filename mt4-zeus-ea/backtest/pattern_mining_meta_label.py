#!/usr/bin/env python3
"""
pattern_mining_meta_label.py

Regime-filter / meta-labeling layer on top of PatternMiningEA's 35
validated pattern-mining rules (pattern_mining.py / pattern_rules.json).
Built per direct request, choosing this over scheduled re-mining as a
regime-adaptation strategy: re-mining only reacts to drift after a
scheduled re-check and re-risks the same pipeline mistakes on every
redeploy, while a meta-label gate responds live, sitting out specifically
when current conditions don't look like what was actually validated.

PRIMARY model: completely UNCHANGED -- the 35 hardcoded (shape,
CCI-bucket, RC-sign, Jerk-sign) -> (direction, R-multiple) rules, exactly
as validated and shipped in PatternMiningEA.mq4. This script never
invents a new direction or a new rule; it only decides whether to act on
an existing rule's firing.

SECONDARY (meta) model: a binary classifier trained on the REALIZED
R-outcome of every historical occurrence where one of the 35 rules
fired, using the exact same simulate_outcomes() R-multiple results (same
1-brick stop, same rule-specific target, same MAX_HORIZON_BRICKS, same
0.1R spread cost) the rules were themselves validated against -- no
re-derivation of the label, just reusing the verified ground truth.

This is the SAME general approach that failed catastrophically once
before on the live EA (ZeusAI_MetaLabelTest.mq4: "Horrific", profit
factor 0.72 inside its own validated window). In hindsight, that attempt
was very likely sunk by the duplicate-timestamp RC/Jerk alignment bug
and a stale/misaligned chart, not a flawed idea -- this script reuses
the now-fully-fixed, 100%-verified-against-real-MT4-output data pipeline
(pattern_mining.load_data(), pattern_mining_alignment.py) throughout.

FEATURES -- deliberately NOT just re-deriving what the primary rule
already conditioned on. The primary rule already hard-gates on shape,
CCI bucket, RC(16) sign, and Jerk(5) sign; a meta-model that only sees
those same four things again has nothing new to learn from. Instead:
  - rule_idx   : which of the 35 rules fired -- lets the model learn
                 some rules are more reliable than others (we already
                 found empirically that 27/35 rules are RC-sign-
                 dependent but 8/35 are not, so rules are NOT
                 interchangeable).
  - cci_value  : continuous CCI, not just its discrete bucket -- "just
                 barely in bucket 4" vs "deep in bucket 4" carries
                 information the hard gate throws away.
  - jerk_value : continuous Jerk, not just its sign, same reasoning.
  - rc96_value : a much SLOWER RC period (96, vs the primary rules'
                 16) as an independent broad-trend confirmation the
                 primary rule never sees at all.
  - h4_dist    : REAL H4 timeframe trend distance from its own moving
                 average, built from genuine M1->H4 resampled price
                 data -- the one feature already proven to help in real
                 MT4 testing (ZeusAI_H4TrendFilter.mq4: profit factor
                 1.00->1.20, max DD 78%->37%). NOT a Renko-based proxy.
  - brick_pace : real elapsed seconds across the current 4-brick shape
                 window -- a volatility/regime-speed proxy (fast =
                 choppy/trending hard right now, slow = quiet market).

DISCLOSED LIMITATION (same honest constraint as the earlier ZeusAI
meta-labeling attempt): real M1 data for the H4 feature only covers
2023-04-26 to 2026-07-20 (~3.25 years), excluding the 2022 rally
entirely. Training/validation here is necessarily restricted to that
shorter, modern-regime-only window -- not papered over with a worse
Renko-only H4 proxy, since the whole point of H4 here is that it's a
genuinely independent data source.
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

import numpy as np
import pandas as pd

sys.path.insert(0, str(Path(__file__).parent))
from pattern_mining import load_data, build_states, simulate_outcomes, SPREAD_COST_R
from pattern_mining_alignment import align_rc_period_exact
from meta_label_environment import build_h4_trend, M1_FILE

RULES_FILE = Path(__file__).parent / "pattern_rules.json"
RAW_DIR = Path(__file__).parent / "data" / "raw"
RC_MULTI_PERIOD_FILE = RAW_DIR / "rc_history_multiperiod.csv"
RC96_PERIOD = 96

FEATURE_NAMES = ["rule_idx", "cci_value", "jerk_value", "rc96_value", "h4_dist", "brick_pace"]


def load_full_dataset(h4_ma_period: int = None) -> pd.DataFrame:
    """pattern_mining.load_data()'s already-100%-verified 59,009-brick
    series, plus RC(96) (a second, independent RC period) and real H4
    trend distance layered on top with the same exact-alignment method.
    h4_ma_period overrides H4 feature's moving-average period (default:
    build_h4_trend's own default, 50) -- used by the H4_MA_Period sweep."""
    df = load_data()
    df = align_rc_period_exact(df, RC_MULTI_PERIOD_FILE, RC96_PERIOD, out_col="rc96_value")

    h4 = build_h4_trend(M1_FILE) if h4_ma_period is None else build_h4_trend(M1_FILE, ma_period=h4_ma_period)
    df = pd.merge_asof(df, h4, on="timestamp", direction="backward",
                        tolerance=pd.Timedelta(hours=60))

    df["brick_pace"] = (df["timestamp"] - df["timestamp"].shift(3)).dt.total_seconds()
    return df


def collect_primary_signals(df: pd.DataFrame, states: list[str], rules: list[dict]) -> list[dict]:
    """Every brick where one of the 35 rules' exact state fires is a
    primary signal -- unlike the live EA's meta-labeling attempt, there's
    no position-state machine to replay here: PatternMiningEA checks for
    a match on every new bar regardless of whether a previous match's
    trade has since closed (CurrentDirection()!=0 only blocks a NEW
    entry while one is OPEN, it doesn't suppress which bars COUNT as a
    signal), so every matching bar is a genuine signal occurrence,
    exactly mirroring pattern_mining.py's own candidate-counting."""
    rule_lookup = {r["state"]: (i, r["direction"], r["r"]) for i, r in enumerate(rules)}
    points = []
    for idx, st in enumerate(states):
        if st not in rule_lookup:
            continue
        rule_idx, direction, rmult = rule_lookup[st]
        row = df.iloc[idx]
        if pd.isna(row["h4_dist"]) or pd.isna(row["brick_pace"]) or pd.isna(row["rc96_value"]):
            continue
        points.append({
            "idx": idx,
            "rule_idx": rule_idx,
            "direction": direction,
            "rmult": rmult,
            "features": np.array([
                rule_idx, row["cci_value"], row["jerk_value"],
                row["rc96_value"], row["h4_dist"], row["brick_pace"],
            ], dtype=np.float64),
            "timestamp": row["timestamp"],
        })
    return points


def build_dataset(df: pd.DataFrame, points: list[dict]) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    out = {}
    for stop_r in [1.0]:
        out[stop_r] = simulate_outcomes(df, stop_r=stop_r)

    X = np.array([p["features"] for p in points])
    rewards = np.empty(len(points))
    for i, p in enumerate(points):
        rewards[i] = out[1.0][p["direction"]][p["rmult"]][p["idx"]] - SPREAD_COST_R
    y = (rewards > 0).astype(int)
    return X, y, rewards


if __name__ == "__main__":
    print("Loading fully-verified Renko + CCI(14) + RC(16) + Jerk(5) + RC(96) + real H4 data...")
    df = load_full_dataset()
    print(f"usable bricks (incl. H4 coverage): {df['h4_dist'].notna().sum()} of {len(df)}")

    with open(RULES_FILE) as f:
        rules = json.load(f)
    states = build_states(df)

    points = collect_primary_signals(df, states, rules)
    print(f"primary signal occurrences within H4-covered window: {len(points)}")
    if points:
        print(f"  date range: {points[0]['timestamp']} to {points[-1]['timestamp']}")

    X, y, rewards = build_dataset(df, points)
    print(f"label balance: {y.mean():.3f} positive  (baseline: every signal taken blind, "
          f"mean reward {rewards.mean():+.3f}R)")
