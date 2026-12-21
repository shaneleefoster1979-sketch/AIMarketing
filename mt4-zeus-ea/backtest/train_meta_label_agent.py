#!/usr/bin/env python3
"""
train_meta_label_agent.py

Trains the meta-labeling classifier described in meta_label_environment
.py's docstring: a RandomForestClassifier predicts P(this primary
signal ends up net profitable | features), trained on the REALIZED
outcome of every historical primary-gate signal (CCI+brick+RC+Jerk
agreement, unchanged) within the window real H4 data is available for
(2023-04-26 to 2026-07-20 -- see that module's docstring for why this
window, not the full 27 years, is used).

Reports classification metrics, then a genuine sequential comparison
(apples-to-apples with every other experiment this project has run):
baseline = take every primary signal at the live EA's own fixed ladder
(today's actual behavior); meta-filtered = only take signals the
classifier predicts P(win) >= PROB_THRESHOLD for. Both walks use the
SAME realized-outcome labels (since taking vs. skipping a given signal
doesn't change what price did -- these are independent, non-
overlapping-in-time trades by construction, same reasoning as
rf_entry_environment's counterfactual labels), so this is a direct,
honest comparison, not a prediction of one.
"""

from __future__ import annotations

import sys
from pathlib import Path

import numpy as np
from sklearn.ensemble import RandomForestClassifier
from sklearn.metrics import accuracy_score, precision_score, recall_score, confusion_matrix

sys.path.insert(0, str(Path(__file__).parent))
from meta_label_environment import (
    FEATURE_NAMES, load_training_data, collect_primary_signals, build_dataset,
)

PROB_THRESHOLD = 0.5


def equity_curve_stats(rewards: np.ndarray, taken: np.ndarray, starting_balance: float = 1000.0) -> dict:
    equity = starting_balance
    peak = equity
    max_dd = 0.0
    for r, t in zip(rewards, taken):
        if t:
            equity *= (1.0 + r)
        peak = max(peak, equity)
        dd = (peak - equity) / peak * 100.0 if peak > 0 else 0.0
        max_dd = max(max_dd, dd)
    n_taken = int(taken.sum())
    wins = int(((rewards > 0) & taken).sum())
    return {
        "n_signals": len(rewards), "n_taken": n_taken,
        "win_rate": wins / n_taken * 100 if n_taken else float("nan"),
        "ending_equity": equity, "max_dd_pct": max_dd,
    }


def _fmt(label: str, s: dict) -> str:
    return (f"{label:28s} signals={s['n_signals']:4d}  taken={s['n_taken']:4d}  "
            f"wr={s['win_rate']:5.1f}%  ending=${s['ending_equity']:>10,.2f}  maxDD=-{s['max_dd_pct']:.1f}%")


if __name__ == "__main__":
    print("Loading real Renko history + CCI(14) + RC(16, proxy for live RC(12)) + Jerk(5) "
          "+ real H4 trend (from M1 data, 2023-04-26 to 2026-07-20 only)...")
    usable = load_training_data()
    print(f"usable (H4-covered window): {len(usable)} bricks, "
          f"{usable['timestamp'].min()} to {usable['timestamp'].max()}\n")

    points = collect_primary_signals(usable)
    print(f"primary entry signals in this window: {len(points)}")

    X, y, rewards = build_dataset(usable, points)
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

    print("\n=== Sequential equity comparison (same realized labels, take-all vs meta-filtered) ===")
    for name, Xs, rs in [("DEV", X_dev, r_dev), ("LOCKBOX", X_lb, r_lb)]:
        print(f"\n--- {name} ---")
        taken_all = np.ones(len(rs), dtype=bool)
        print(_fmt("take every signal (today's live EA)", equity_curve_stats(rs, taken_all)))

        proba = model.predict_proba(Xs)[:, 1] if len(Xs) else np.array([])
        taken_meta = proba >= PROB_THRESHOLD
        print(_fmt(f"meta-filtered (P>={PROB_THRESHOLD})", equity_curve_stats(rs, taken_meta)))

    import joblib
    Path("data/processed").mkdir(parents=True, exist_ok=True)
    joblib.dump(model, "data/processed/meta_label_agent.joblib")
    print("\nSaved data/processed/meta_label_agent.joblib")
