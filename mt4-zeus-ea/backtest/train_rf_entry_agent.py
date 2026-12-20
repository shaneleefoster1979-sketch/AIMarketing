#!/usr/bin/env python3
"""
train_rf_entry_agent.py

Trains the entry-only Random Forest / fitted-Q model described in
rf_entry_environment.py's docstring: a RandomForestRegressor predicts
the counterfactual reward (pnl as a fraction of equity) of each of the
6 entry actions (skip, or scale 0.5/0.75/1.0/1.25/1.5x) at every entry
decision point in dev, trained on labels built by direct forward
simulation (not online rollouts). The model is then evaluated with a
genuine full SEQUENTIAL rollout (evaluate_full) on both dev and
lockbox, where its own choices really do change the trajectory -- this
is what's actually comparable to the DQN v4/v5/v6 numbers and to the
fixed baseline.

Also enforces the user's hard 10%-max-drawdown requirement during that
rollout (apply_drawdown_cap: forces the smallest 0.5x scale, never a
skip, once drawdown-from-peak-equity reaches 10% -- a force-skip
version was tried first and froze trading permanently after the first
breach, since skip gives no way to recover; sizing down instead lets
the account keep trading its way back out) -- baked into the decision
function itself, same scoping as ZeusAI_DQNv4Test.mq4's
MaxDrawdownPercent, not a separate MT4-side mechanism. Reports three
comparisons per dataset: today's live EA exactly as-is (no cap),
today's live EA WITH the 10% cap bolted on (to isolate the cap's own
effect), and the RF policy WITH the same cap.
"""

from __future__ import annotations

import sys
from pathlib import Path

import joblib
import numpy as np
from sklearn.ensemble import RandomForestRegressor
from sklearn.metrics import r2_score

sys.path.insert(0, str(Path(__file__).parent))
from quota_environment_v6 import QuotaEnvV6, N_ENTRY_ACTIONS, EXIT_HOLD_ACTION, EXIT_NOW_ACTION
from rf_entry_environment import (
    N_FEATURES, MAX_DRAWDOWN_CAP_PCT, BASELINE_ENTRY_ACTION,
    collect_decision_points, build_dataset, extract_features, apply_drawdown_cap,
)
from train_quota_agent_v6 import equity_curve, evaluate_fixed_baseline, load_training_data
from rc96_wick_direction_test import max_drawdown

FEATURE_NAMES = ["cci_value", "rc_now", "jerk_now", "pace", "log_eq", "dd_gap"]


def train_rf(dev_df) -> RandomForestRegressor:
    print("Collecting decision points from dev (baseline walk: scale=1.0x, no early-exit)...")
    points, _ = collect_decision_points(dev_df)
    print(f"  {len(points)} entry decision points")

    print("Building counterfactual training set (6 actions x each point via direct forward simulation)...")
    X, y = build_dataset(dev_df, points)
    print(f"  {X.shape[0]} rows, {X.shape[1]} columns")

    # Tree count/depth constrained for MQL4 portability -- a full
    # unconstrained forest (400 trees, no depth limit) would be
    # thousands of nodes per tree, impractical to port faithfully.
    # Trained and reported on THIS exact model (not a larger "research"
    # model evaluated separately) so what gets tested in MT4 matches
    # what's reported here -- the whole point of building a real test
    # EA instead of trusting Python numbers alone.
    model = RandomForestRegressor(n_estimators=50, max_depth=8, min_samples_leaf=10,
                                   random_state=0, n_jobs=-1)
    model.fit(X, y)

    pred = model.predict(X)
    print(f"  in-sample R^2 on counterfactual labels: {r2_score(y, pred):.4f}")

    importances = model.feature_importances_
    action_names = ["skip"] + [f"scale_{i}" for i in range(1, N_ENTRY_ACTIONS)]
    names = action_names + FEATURE_NAMES
    print("  feature importances:")
    for name, imp in sorted(zip(names, importances), key=lambda t: -t[1]):
        print(f"    {name:12s} {imp:.4f}")

    return model


def rf_choose_action(model: RandomForestRegressor, features: np.ndarray) -> int:
    n_actions = N_ENTRY_ACTIONS
    X = np.zeros((n_actions, n_actions + N_FEATURES))
    for a in range(n_actions):
        X[a, a] = 1.0
        X[a, n_actions:] = features
    preds = model.predict(X)
    return int(np.argmax(preds))


def evaluate_full(df, choose_action_fn) -> dict:
    """Genuine sequential rollout -- unlike the counterfactual training
    labels, the chosen action here really does change env state, equity,
    and which bars become future decision points. Two drawdown
    mechanisms, both keyed off the SAME peak-equity tracker (peak is
    tracked from MARK-TO-MARKET equity -- realized + floating P&L of
    any open legs -- every bar, not just realized equity; the two only
    ever differ while a trade is open, exactly where the earlier
    skip/size-only version had a gap):
      1. Entry-time: forces the smallest 0.5x scale once the cap is hit
         (apply_drawdown_cap), same as before.
      2. NEW -- mid-trade circuit breaker: checked every bar while ANY
         leg is open (the env's "exit" decision point), not just at new
         entries. If MTM drawdown has crossed the cap, force-closes the
         whole batch immediately via EXIT_NOW_ACTION, even though this
         is otherwise an entry-only model with no learned exit --
         this is a deterministic, rule-based safety valve (identical in
         spirit to the mechanical SL itself), not something the model
         decides, so it can't reintroduce the exit-side reward-hacking
         that sank the DQN variants. Closes the gap where a trade
         already open before drawdown crossed 10% could previously ride
         all the way to its own stop regardless of the cap."""
    env = QuotaEnvV6(df)
    obs = env.reset()
    done = env._done_immediately
    peak_mtm_equity = env.equity
    cap_overrides = 0
    mtm_stops = 0
    entry_action_counts: dict[int, int] = {}
    while not done:
        row = env.df.iloc[env.i]
        mtm_equity_now = env._mtm_equity(float(row["close"]))
        peak_mtm_equity = max(peak_mtm_equity, mtm_equity_now)
        dd_pct = (peak_mtm_equity - mtm_equity_now) / peak_mtm_equity * 100.0 if peak_mtm_equity > 0 else 0.0

        if env.pending_mode == "entry":
            features = extract_features(row, obs, dd_pct)
            raw_action = choose_action_fn(features)
            action = apply_drawdown_cap(raw_action, dd_pct)
            if action != raw_action:
                cap_overrides += 1
            entry_action_counts[action] = entry_action_counts.get(action, 0) + 1
        else:
            if dd_pct >= MAX_DRAWDOWN_CAP_PCT:
                action = EXIT_NOW_ACTION
                mtm_stops += 1
            else:
                action = EXIT_HOLD_ACTION
        obs, reward, done, info = env.step(action)

    tl = info["trade_log"]
    wins = sum(1 for t in tl if t["pnl"] > 0)
    dd_pct_final, dd_dollars, _, _ = max_drawdown(equity_curve(tl, env.starting_balance))
    return {
        "trades": len(tl), "win_rate": wins / len(tl) * 100 if tl else float("nan"),
        "ending_equity": info["equity"], "max_dd_pct": dd_pct_final, "max_dd_dollars": dd_dollars,
        "entry_actions": entry_action_counts, "cap_overrides": cap_overrides,
        "mtm_stops": mtm_stops,
    }


def _fmt(label: str, r: dict) -> str:
    return (f"{label:28s} trades={r['trades']:4d}  wr={r['win_rate']:5.1f}%  "
            f"ending=${r['ending_equity']:>14,.2f}  maxDD=-{r['max_dd_pct']:.1f}% (-${r['max_dd_dollars']:,.2f})")


if __name__ == "__main__":
    print("Loading real 27-year offline Renko history + CCI(14) + RC(8) + Jerk(5)...")
    usable = load_training_data()
    print(f"usable: {len(usable)} bricks\n")

    n = len(usable)
    split = int(n * 0.85)
    dev = usable.iloc[:split].reset_index(drop=True)
    lockbox = usable.iloc[split:].reset_index(drop=True)
    print(f"dev: {len(dev)} bricks | lockbox: {len(lockbox)} bricks (untouched)\n")

    model = train_rf(dev)

    print("\n=== Full sequential rollouts (apples-to-apples with v4/v5/v6) ===")
    for name, df in [("DEV", dev), ("LOCKBOX", lockbox)]:
        print(f"\n--- {name} ---")
        base = evaluate_fixed_baseline(df)
        print(_fmt("today's live EA (no cap)", base))

        base_capped = evaluate_full(df, lambda f: BASELINE_ENTRY_ACTION)
        print(_fmt(f"today's live EA (+{MAX_DRAWDOWN_CAP_PCT:.0f}% cap)", base_capped))

        rf_eval = evaluate_full(df, lambda f: rf_choose_action(model, f))
        print(_fmt(f"RF entry-sizing (+{MAX_DRAWDOWN_CAP_PCT:.0f}% cap)", rf_eval))

        action_names = {0: "skip"}
        from rf_entry_environment import SCALE_CHOICES
        for a in range(1, N_ENTRY_ACTIONS):
            action_names[a] = f"scale={SCALE_CHOICES[a-1]:.2f}x"
        summary = {action_names[a]: c for a, c in sorted(rf_eval["entry_actions"].items())}
        print(f"  RF entry action distribution: {summary}  "
              f"(cap-forced 0.5x overrides: {rf_eval['cap_overrides']}, mid-trade MTM stops: {rf_eval['mtm_stops']})")
        print(f"  baseline+cap mid-trade MTM stops: {base_capped['mtm_stops']}")

    Path("data/processed").mkdir(parents=True, exist_ok=True)
    joblib.dump(model, "data/processed/rf_entry_agent.joblib")
    print("\nSaved data/processed/rf_entry_agent.joblib")
