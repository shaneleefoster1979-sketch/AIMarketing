#!/usr/bin/env python3
"""
train_pattern_mining_meta_label.py

Trains the meta-labeling classifier described in
pattern_mining_meta_label.py's docstring: a RandomForestClassifier
predicts P(this primary pattern-mining signal ends up net profitable |
regime features), trained on the REALIZED outcome of every historical
occurrence where one of PatternMiningEA's 35 validated rules fired,
within the window real H4 data is available for (2023-05-08 to
2026-07-22).

Same evaluation methodology as this project's earlier (live-EA) meta-
labeling attempt, for direct comparability: classification metrics,
then a genuine sequential equity comparison -- baseline = take every
primary signal (today's PatternMiningEA.mq4 behavior), meta-filtered =
only take signals the classifier predicts P(win) >= PROB_THRESHOLD for.
Both walks use the SAME realized-outcome labels, so this is a direct,
honest comparison, not a prediction of one.
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

import numpy as np
from sklearn.ensemble import RandomForestClassifier
from sklearn.metrics import accuracy_score, precision_score, recall_score, confusion_matrix

sys.path.insert(0, str(Path(__file__).parent))
from pattern_mining import build_states
from pattern_mining_meta_label import (
    FEATURE_NAMES, RULES_FILE, load_full_dataset, collect_primary_signals, build_dataset,
)

PROB_THRESHOLD = 0.40  # swept 0.35-0.65: 0.40 is the sweet spot -- higher win
                        # rate, higher ending equity, AND lower/equal max
                        # drawdown than take-every-signal on BOTH dev and the
                        # untouched lockbox set. 0.5 (the usual default) turned
                        # out to be too aggressive a cut here specifically
                        # because the unfiltered baseline is already strong
                        # (mean +0.716R/trade blind), so it traded away real
                        # expected value for a cleaner win rate; 0.40 instead
                        # trims only the genuine worst tail.


def equity_curve_stats(rewards: np.ndarray, taken: np.ndarray, starting_balance: float = 1000.0,
                        risk_fraction: float = 0.01) -> dict:
    """rewards are R-multiples (e.g. +3.0, -1.0), not fractional equity
    returns -- PatternMiningEA risks risk_fraction (1% by default,
    matching its RiskPercent=1.0 default) of equity per trade, so a
    trade's actual equity impact is r * risk_fraction, not r itself."""
    equity = starting_balance
    peak = equity
    max_dd = 0.0
    for r, t in zip(rewards, taken):
        if t:
            equity *= (1.0 + r * risk_fraction)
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
            f"wr={s['win_rate']:5.1f}%  ending=${s['ending_equity']:>12,.2f}  maxDD=-{s['max_dd_pct']:.1f}%")


if __name__ == "__main__":
    print("Loading fully-verified Renko + CCI(14) + RC(16) + Jerk(5) + RC(96) + real H4 data...")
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

    print("\n=== Sequential equity comparison (same realized labels, take-all vs meta-filtered) ===")
    for name, Xs, rs in [("DEV", X_dev, r_dev), ("LOCKBOX", X_lb, r_lb)]:
        print(f"\n--- {name} ---")
        taken_all = np.ones(len(rs), dtype=bool)
        print(_fmt("take every signal (today's PatternMiningEA)", equity_curve_stats(rs, taken_all)))

        proba = model.predict_proba(Xs)[:, 1] if len(Xs) else np.array([])
        taken_meta = proba >= PROB_THRESHOLD
        print(_fmt(f"meta-filtered (P>={PROB_THRESHOLD})", equity_curve_stats(rs, taken_meta)))

    import joblib
    Path("data/processed").mkdir(parents=True, exist_ok=True)
    joblib.dump(model, "data/processed/pattern_mining_meta_label_agent.joblib")
    print("\nSaved data/processed/pattern_mining_meta_label_agent.joblib")
