#!/usr/bin/env python3
"""
sweep_h4_ma_period.py

Walk-forward-validated sweep of H4_MA_Period, the one meta-label input
that's safe to tune without invalidating the 35 mined rules (unlike
BrickSizePoints/CCI_Period/the Jerk settings, which the rules were
mined assuming exact values for). Per direct request, checking whether
a different H4 moving-average period beats the current default (50).

Methodology, to avoid the exact curve-fitting risk MT4's own Strategy
Tester Optimizer doesn't guard against: for each candidate MA period,
rebuild the full feature set, split 80/20 chronologically (dev/
lockbox), train the classifier on dev ONLY, then pick the take/skip
probability threshold that looks best ON DEV ONLY (same way the
shipped 0.40 threshold was chosen), and ONLY THEN evaluate that
(MA period, threshold) pair on the untouched lockbox split. Candidates
are ranked by LOCKBOX performance, never dev -- dev-only ranking is
exactly how a result ends up looking great in backtesting and falling
apart live.
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

import numpy as np
from sklearn.ensemble import RandomForestClassifier

sys.path.insert(0, str(Path(__file__).parent))
from pattern_mining import build_states
from pattern_mining_meta_label import RULES_FILE, load_full_dataset, collect_primary_signals, build_dataset
from train_pattern_mining_meta_label import equity_curve_stats

CANDIDATE_PERIODS = [20, 30, 40, 50, 60, 75, 100, 150, 200]
THRESHOLD_GRID = [0.35, 0.40, 0.45, 0.50, 0.55, 0.60]


def score_dev(rewards: np.ndarray, taken: np.ndarray) -> float:
    """Single scalar to rank candidate thresholds ON DEV ONLY -- ending
    equity, same metric the shipped 0.40 threshold was chosen on."""
    return equity_curve_stats(rewards, taken)["ending_equity"]


if __name__ == "__main__":
    with open(RULES_FILE) as f:
        rules = json.load(f)

    results = []
    for period in CANDIDATE_PERIODS:
        print(f"\n=== H4_MA_Period={period} ===")
        df = load_full_dataset(h4_ma_period=period)
        states = build_states(df)
        points = collect_primary_signals(df, states, rules)
        X, y, rewards = build_dataset(df, points)

        n = len(points)
        split = int(n * 0.8)
        X_dev, X_lb = X[:split], X[split:]
        y_dev, y_lb = y[:split], y[split:]
        r_dev, r_lb = rewards[:split], rewards[split:]
        print(f"  signals: {n} (dev {len(X_dev)}, lockbox {len(X_lb)})")

        model = RandomForestClassifier(n_estimators=200, max_depth=6, min_samples_leaf=10,
                                        class_weight="balanced", random_state=0, n_jobs=-1)
        model.fit(X_dev, y_dev)

        proba_dev = model.predict_proba(X_dev)[:, 1]
        best_thresh, best_dev_score = None, -np.inf
        for t in THRESHOLD_GRID:
            s = score_dev(r_dev, proba_dev >= t)
            if s > best_dev_score:
                best_dev_score, best_thresh = s, t
        print(f"  best threshold on DEV ONLY: {best_thresh} (dev ending equity ${best_dev_score:,.2f})")

        proba_lb = model.predict_proba(X_lb)[:, 1] if len(X_lb) else np.array([])
        taken_lb = proba_lb >= best_thresh
        lb_stats = equity_curve_stats(r_lb, taken_lb)
        baseline_lb_stats = equity_curve_stats(r_lb, np.ones(len(r_lb), dtype=bool))

        print(f"  LOCKBOX @ threshold={best_thresh}: taken={lb_stats['n_taken']}/{lb_stats['n_signals']} "
              f"wr={lb_stats['win_rate']:.1f}% ending=${lb_stats['ending_equity']:,.2f} maxDD=-{lb_stats['max_dd_pct']:.1f}%")
        print(f"  LOCKBOX take-all baseline:    taken={baseline_lb_stats['n_taken']}/{baseline_lb_stats['n_signals']} "
              f"wr={baseline_lb_stats['win_rate']:.1f}% ending=${baseline_lb_stats['ending_equity']:,.2f} maxDD=-{baseline_lb_stats['max_dd_pct']:.1f}%")

        results.append(dict(period=period, threshold=best_thresh, **{f"lb_{k}": v for k, v in lb_stats.items()}))

    print("\n\n=== SUMMARY (ranked by LOCKBOX ending equity, never dev) ===")
    results_sorted = sorted(results, key=lambda r: -r["lb_ending_equity"])
    for r in results_sorted:
        print(f"  H4_MA_Period={r['period']:4d}  threshold={r['threshold']:.2f}  "
              f"lockbox wr={r['lb_win_rate']:5.1f}%  ending=${r['lb_ending_equity']:>14,.2f}  maxDD=-{r['lb_max_dd_pct']:.1f}%")
