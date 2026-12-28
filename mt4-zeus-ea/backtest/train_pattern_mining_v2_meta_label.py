#!/usr/bin/env python3
"""
train_pattern_mining_v2_meta_label.py

Trains the meta-labeling classifier for PatternMiningEA_V2's 16 rules
(see pattern_mining_v2_meta_label.py's docstring for the feature set).
Same evaluation methodology as the original meta-label layer: dev/
lockbox 80/20 chronological split, classification metrics, then a
genuine sequential equity comparison with the SAME realized-outcome
labels, and a threshold sweep picked on DEV ONLY before ever touching
lockbox (same discipline as the H4_MA_Period sweep for the first
meta-label layer).
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

import numpy as np
from sklearn.ensemble import RandomForestClassifier
from sklearn.metrics import accuracy_score, precision_score, recall_score, confusion_matrix

sys.path.insert(0, str(Path(__file__).parent))
from pattern_mining_v2 import build_states
from pattern_mining_v2_meta_label import (
    FEATURE_NAMES, RULES_FILE, load_full_dataset, collect_primary_signals, build_dataset,
)
from train_pattern_mining_meta_label import equity_curve_stats, _fmt

THRESHOLD_GRID = [0.35, 0.40, 0.45, 0.50, 0.55, 0.60]


if __name__ == "__main__":
    print("Loading Bollinger/ATR/Stochastic + RC(16) + real H4 data...")
    df = load_full_dataset()

    with open(RULES_FILE) as f:
        rules = json.load(f)
    states = build_states(df)

    points = collect_primary_signals(df, states, rules)
    print(f"primary signal occurrences (H4-covered window): {len(points)}")
    if points:
        print(f"  date range: {points[0]['timestamp']} to {points[-1]['timestamp']}\n")

    X, y, rewards = build_dataset(df, points)
    print(f"label base rate (fraction profitable): {y.mean():.3f}\n")

    n = len(points)
    split = int(n * 0.8)
    X_dev, X_lb = X[:split], X[split:]
    y_dev, y_lb = y[:split], y[split:]
    r_dev, r_lb = rewards[:split], rewards[split:]
    print(f"dev: {len(X_dev)} signals | lockbox: {len(X_lb)} signals (untouched)\n")

    model = RandomForestClassifier(n_estimators=200, max_depth=6, min_samples_leaf=10,
                                    class_weight="balanced", random_state=0, n_jobs=-1)
    model.fit(X_dev, y_dev)

    for name, Xs, ys in [("DEV", X_dev, y_dev), ("LOCKBOX", X_lb, y_lb)]:
        pred = model.predict(Xs)
        print(f"--- {name} classification ---")
        print(f"  accuracy={accuracy_score(ys, pred):.3f}  "
              f"precision(win)={precision_score(ys, pred, zero_division=0):.3f}  "
              f"recall(win)={recall_score(ys, pred, zero_division=0):.3f}")
        print(f"  confusion matrix [[TN,FP],[FN,TP]]:\n{confusion_matrix(ys, pred)}")

    importances = model.feature_importances_
    print("\nfeature importances:")
    for name, imp in sorted(zip(FEATURE_NAMES, importances), key=lambda t: -t[1]):
        print(f"  {name:12s} {imp:.4f}")

    proba_dev = model.predict_proba(X_dev)[:, 1]
    best_thresh, best_dev_score = None, -np.inf
    for t in THRESHOLD_GRID:
        s = equity_curve_stats(r_dev, proba_dev >= t)["ending_equity"]
        if s > best_dev_score:
            best_dev_score, best_thresh = s, t
    print(f"\nbest threshold on DEV ONLY: {best_thresh} (dev ending equity ${best_dev_score:,.2f})")

    print("\n=== Sequential equity comparison (same realized labels, take-all vs meta-filtered) ===")
    for name, Xs, rs in [("DEV", X_dev, r_dev), ("LOCKBOX", X_lb, r_lb)]:
        print(f"\n--- {name} ---")
        taken_all = np.ones(len(rs), dtype=bool)
        print(_fmt("take every signal (today's PatternMiningEA_V2)", equity_curve_stats(rs, taken_all)))

        proba = model.predict_proba(Xs)[:, 1] if len(Xs) else np.array([])
        taken_meta = proba >= best_thresh
        print(_fmt(f"meta-filtered (P>={best_thresh})", equity_curve_stats(rs, taken_meta)))

    import joblib
    Path("data/processed").mkdir(parents=True, exist_ok=True)
    joblib.dump(model, "data/processed/pattern_mining_v2_meta_label_agent.joblib")
    print("\nSaved data/processed/pattern_mining_v2_meta_label_agent.joblib")
    print(f"CHOSEN THRESHOLD: {best_thresh}")
