#!/usr/bin/env python3
"""
pattern_mining_v2_meta_label.py

Regime-filter / meta-labeling layer on top of PatternMiningEA_V2's 16
Bollinger/ATR/Stochastic rules -- same reasoning as pattern_mining_
meta_label.py (built for the original 35-rule CCI/RC/Jerk EA): a
frozen rule table has no way to notice the market has shifted
underneath it, and a live meta-label gate is a better fix than
scheduled re-mining since it responds live instead of only catching
drift after a scheduled re-check.

PRIMARY model: completely UNCHANGED -- the 16 hardcoded (shape,
BB-bucket, ATR-zone, Stoch-bucket) -> (direction, R-multiple) rules.

SECONDARY (meta) model: same RandomForestClassifier recipe as the
first meta-label layer, trained on the REALIZED R-outcome of every
historical occurrence where one of the 16 rules fired. Features again
deliberately avoid re-deriving what the primary rule already hard-
gates on -- instead:
  - rule_idx    : which of the 16 rules fired
  - bb_position : continuous Bollinger position, not just its bucket
  - atr_value   : continuous ATR, not just its zone
  - stoch_k     : continuous Stochastic %K, not just its bucket
  - rc16_value  : the ORIGINAL model's own RC(16) -- genuinely
                  independent regime information the V2 primary rule
                  never looks at, reusing pattern_mining.py's already-
                  100%-verified exact alignment
  - h4_dist     : REAL H4 trend distance (M1->H4 resampled), the one
                  feature already proven to help in real MT4 testing
  - brick_pace  : real elapsed seconds across the current 4-brick
                  window, same volatility/regime-speed proxy as before

Restricted to the same real-M1-data window as the first meta-label
layer (2023-04-26 to 2026-07-20 for H4), same disclosed limitation.
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

import numpy as np
import pandas as pd

sys.path.insert(0, str(Path(__file__).parent))
from pattern_mining_v2 import load_data as load_data_v2, build_states as build_states_v2, simulate_outcomes, SPREAD_COST_R
from pattern_mining import load_data as load_data_v1
from pattern_mining_alignment import align_rc_period_exact
from meta_label_environment import build_h4_trend, M1_FILE

RULES_FILE = Path(__file__).parent / "pattern_rules_v2_bb_atr_stoch.json"
RAW_DIR = Path(__file__).parent / "data" / "raw"
RC_MULTI_PERIOD_FILE = RAW_DIR / "rc_history_multiperiod.csv"
RC16_PERIOD = 16

FEATURE_NAMES = ["rule_idx", "bb_position", "atr_value", "stoch_k", "rc16_value", "h4_dist", "brick_pace"]


def load_full_dataset(h4_ma_period: int = None) -> pd.DataFrame:
    """pattern_mining_v2.load_data()'s Bollinger/ATR/Stochastic series,
    plus RC(16) (the ORIGINAL model's own indicator, reused here purely
    as independent regime context) and real H4 trend distance, same
    exact-alignment method as the first meta-label layer."""
    df = load_data_v2()
    df = align_rc_period_exact(df, RC_MULTI_PERIOD_FILE, RC16_PERIOD, out_col="rc16_value")

    h4 = build_h4_trend(M1_FILE) if h4_ma_period is None else build_h4_trend(M1_FILE, ma_period=h4_ma_period)
    df = pd.merge_asof(df, h4, on="timestamp", direction="backward",
                        tolerance=pd.Timedelta(hours=60))

    df["brick_pace"] = (df["timestamp"] - df["timestamp"].shift(3)).dt.total_seconds()
    return df


def collect_primary_signals(df: pd.DataFrame, states: list[str], rules: list[dict]) -> list[dict]:
    rule_lookup = {r["state"]: (i, r["direction"], r["r"]) for i, r in enumerate(rules)}
    points = []
    for idx, st in enumerate(states):
        if st not in rule_lookup:
            continue
        rule_idx, direction, rmult = rule_lookup[st]
        row = df.iloc[idx]
        if (pd.isna(row["h4_dist"]) or pd.isna(row["brick_pace"]) or pd.isna(row["rc16_value"])
                or pd.isna(row["bb_position"]) or pd.isna(row["atr_value"]) or pd.isna(row["stoch_k"])):
            continue
        points.append({
            "idx": idx,
            "rule_idx": rule_idx,
            "direction": direction,
            "rmult": rmult,
            "features": np.array([
                rule_idx, row["bb_position"], row["atr_value"], row["stoch_k"],
                row["rc16_value"], row["h4_dist"], row["brick_pace"],
            ], dtype=np.float64),
            "timestamp": row["timestamp"],
        })
    return points


def build_dataset(df: pd.DataFrame, points: list[dict]) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    out = {1.0: simulate_outcomes(df, stop_r=1.0)}
    X = np.array([p["features"] for p in points])
    rewards = np.empty(len(points))
    for i, p in enumerate(points):
        rewards[i] = out[1.0][p["direction"]][p["rmult"]][p["idx"]] - SPREAD_COST_R
    y = (rewards > 0).astype(int)
    return X, y, rewards


if __name__ == "__main__":
    print("Loading Bollinger/ATR/Stochastic + RC(16) + real H4 data...")
    df = load_full_dataset()
    print(f"usable bricks (incl. H4 coverage): {df['h4_dist'].notna().sum()} of {len(df)}")

    with open(RULES_FILE) as f:
        rules = json.load(f)
    states = build_states_v2(df)

    points = collect_primary_signals(df, states, rules)
    print(f"primary signal occurrences within H4-covered window: {len(points)}")
    if points:
        print(f"  date range: {points[0]['timestamp']} to {points[-1]['timestamp']}")

    X, y, rewards = build_dataset(df, points)
    print(f"label balance: {y.mean():.3f} positive  (baseline: every signal taken blind, "
          f"mean reward {rewards.mean():+.3f}R)")
