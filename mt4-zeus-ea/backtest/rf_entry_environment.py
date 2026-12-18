#!/usr/bin/env python3
"""
rf_entry_environment.py

Entry-only Random Forest / fitted-Q attempt, per direct user request
("try the current ZeusAI EA but with Random Forest/fitted-Q") after
five straight DQN retrains (v2-v6) lost to the simple fixed-parameter
baseline on held-out lockbox data. Scope was narrowed by explicit user
choice: the model decides ONLY the entry-sizing action (skip, or a
SL/TP scale factor) -- the exit side (virtual SL/TP, breakeven, CCI
arm/trigger, T4 reversal) stays EXACTLY what the live ZeusAI.mq4
already does with UseZeusAI=false today. Every DQN variant's
reward-hacking problem (near-constant early-exit under v3's original
discounting, and again under v5's drawdown penalty) came from the
EXIT decision specifically -- removing it from scope removes that
whole failure mode, not just one symptom of it.

Because the exit side is now purely mechanical (deterministic given a
trade's SL/TP distance), the entry decision reduces to a genuine
CONTEXTUAL BANDIT: for a given historical entry opportunity, each
candidate scale choice has a single well-defined, directly computable
outcome (replay the known future price path forward under that
scale's SL/TP levels). That means training labels can be built by
DIRECT COUNTERFACTUAL SIMULATION instead of slow epsilon-greedy
rollouts -- for every entry point in dev, every one of the 6 actions
(skip + 5 scales) gets its own exact realized-outcome label, not just
the one action an online agent happened to try.

Disclosed simplification: the counterfactual labels are generated
under a "one-step deviation" assumption -- the SEQUENCE of which bars
are entry decision points (and the CCI latch value carried into each)
is fixed by first walking the data ONCE under the baseline policy
(always scale=1.0x, matching today's live defaults exactly, never
early-exit). Each decision point's 6 counterfactual rewards are then
computed as "what if I deviated only at this one decision, holding
everything upstream of it fixed." This avoids the combinatorial
explosion of letting every action change all downstream decision
timing, at the cost of not capturing second-order effects where a
scale choice changes how soon the NEXT entry opportunity appears. The
final reported numbers are NOT from this counterfactual dataset --
they come from a genuine full sequential rollout (evaluate_full,
train_rf_entry_agent.py) where the RF's chosen action really does
change the env's trajectory, exactly like v4/v5/v6's evaluate().

Reward is normalized P&L as a fraction of equity (NOT raw dollars),
which falls out of the lot-sizing formula being linear in equity:
given risk_frac=TOTAL_RISK_PERCENT/100 and each leg's weight_frac,

    pnl_pct = risk_frac * sum_i(weight_frac_i * pips_realized_i) / sl_pips

This is exactly equity-independent (ignoring the MAX_LOTS_PER_TRADE
cap and 0.01-lot floor, both irrelevant at the account sizes in this
backtest), so counterfactual labels don't need to track equity at
all -- only the full sequential rollout does, via the real env.
"""

from __future__ import annotations

import sys
from pathlib import Path

import numpy as np
import pandas as pd

sys.path.insert(0, str(Path(__file__).parent))
from quota_environment_v6 import (
    QuotaEnvV6, CCI_BUY_THRESHOLD, CCI_SELL_THRESHOLD, PIP_SIZE_USDJPY,
    TOTAL_RISK_PERCENT, ZEUS_WEIGHTS, BASE_SL_PIPS, BASE_TP_PIPS,
    SCALE_CHOICES, N_ENTRY_ACTIONS, EXIT_HOLD_ACTION, decode_entry_action,
    load_training_data,
)

BASELINE_ENTRY_ACTION = 1 + SCALE_CHOICES.index(1.0)  # scale=1.0x == today's exact defaults

# Hard drawdown cap, per user request ("and maximum 10% drawdown as
# well"). First built as a force-skip-forever rule (mirroring
# MaxDrawdownPercent in ZeusAI_DQNv4Test.mq4) and tested -- that froze
# trading permanently the first time drawdown ever touched 10%, since a
# full skip gives the account no way to ever win back below the cap.
# Per user correction, it instead SIZES DOWN rather than stopping: once
# drawdown-from-peak-equity reaches the cap, the smallest scale
# (0.5x) is forced regardless of what the model would otherwise have
# picked, so the account keeps trading (and can keep recovering) at
# minimum risk instead of freezing. Still enforced inside the AI's own
# decision function, not a separate MT4-side mechanism. Also exposed to
# the model as a normalized feature (dd_gap) below, so it can learn to
# size down gradually as drawdown approaches the cap, not just react at
# the exact boundary.
MAX_DRAWDOWN_CAP_PCT = 10.0
SMALLEST_SCALE_ACTION = 1  # action index for SCALE_CHOICES[0] == 0.5x

N_FEATURES = 6  # [cci_value, rc_now, jerk_now, pace, log_eq, dd_gap]


def extract_features(row, obs: np.ndarray, dd_pct: float) -> np.ndarray:
    """obs is QuotaEnvV6's own [rc_now, jerk_now, pace, log_eq, in_pos] --
    in_pos is always 0 at an entry decision (flat by definition), so it's
    dropped; cci_value (the raw indicator, not just its latched direction)
    is added since the live EA's entry gate only uses CCI's latched
    direction, but the magnitude may still carry useful signal for sizing.
    dd_gap is current drawdown-from-peak-equity as a fraction of the hard
    cap (0 = no drawdown, 1 = at the cap) -- same normalized-gap framing
    as "pace" below it."""
    dd_gap = dd_pct / MAX_DRAWDOWN_CAP_PCT
    return np.array([row["cci_value"], obs[0], obs[1], obs[2], obs[3], dd_gap], dtype=np.float64)


def apply_drawdown_cap(action: int, dd_pct: float) -> int:
    """Forces the smallest scale (0.5x) once drawdown-from-peak has
    reached the hard cap, regardless of what the model's raw argmax
    picked -- never a skip, so the account can still trade its way back
    out instead of freezing."""
    return SMALLEST_SCALE_ACTION if dd_pct >= MAX_DRAWDOWN_CAP_PCT else action


def collect_decision_points(df: pd.DataFrame) -> tuple[list[dict], dict]:
    """Walks df ONCE under the baseline policy (today's exact live
    defaults: always scale=1.0x, never AI early-exit) and records every
    entry decision point's features, direction, and the CCI latch value
    at that moment (needed to seed the counterfactual forward sim, since
    the latch persists across bars independent of position state)."""
    env = QuotaEnvV6(df)
    obs = env.reset()
    done = env._done_immediately
    points: list[dict] = []
    peak_equity = env.equity
    while not done:
        peak_equity = max(peak_equity, env.equity)
        dd_pct = (peak_equity - env.equity) / peak_equity * 100.0 if peak_equity > 0 else 0.0
        if env.pending_mode == "entry":
            row = env.df.iloc[env.i]
            points.append({
                "idx": env.i,
                "entry_dir": env._pending_entry_dir,
                "cci_latch": env.cci_latch,
                "dd_pct": dd_pct,
                "features": extract_features(row, obs, dd_pct),
            })
            # NOT capped here -- this walk's only job is to generate a
            # representative set of decision points/features/cci_latch
            # seeds to build counterfactual labels from. Capping THIS
            # walk would freeze it the first time baseline (uncapped)
            # drawdown ever crosses 10%, since a skip can't recover
            # equity -- truncating the rest of history. The cap is
            # enforced for real in evaluate_full()'s full rollout, where
            # the RF's own actions (which can avoid/soften drawdown)
            # determine whether the cap is ever actually reached.
            action = BASELINE_ENTRY_ACTION
        else:
            action = EXIT_HOLD_ACTION
        obs, reward, done, info = env.step(action)
    return points, info


def simulate_single_trade(df: pd.DataFrame, start_idx: int, entry_dir: int,
                           sl_pips: float, tp_pips_list: list,
                           initial_cci_latch: int, spread_pips: float = 1.0) -> float:
    """Replays ONE isolated 4-leg trade forward from start_idx+1, using
    the exact same mechanical exit rules as QuotaEnvV6._manage_open_legs
    (stop, breakeven-after-T1, target, CCI arm/trigger, T4 RC+CCI+brick
    reversal) -- just scoped to a single trade instead of the whole env,
    so a counterfactual scale choice can be evaluated independently of
    which action was actually taken historically. Returns pnl as a
    fraction of equity (see module docstring for the derivation)."""
    entry_price = float(df.iloc[start_idx]["close"])
    legs = [{"stop": entry_price - entry_dir * sl_pips * PIP_SIZE_USDJPY,
             "target": (entry_price + entry_dir * tp_pips * PIP_SIZE_USDJPY) if tp_pips is not None else None,
             "open": True, "pips": 0.0}
            for tp_pips in tp_pips_list]

    t1_pending_breakeven = True
    breakeven_done = False
    cci_armed = False
    cci_latch = initial_cci_latch
    n = len(df)
    i = start_idx + 1

    def close_leg(leg, close_price):
        leg["pips"] = (close_price - entry_price) * entry_dir / PIP_SIZE_USDJPY - spread_pips
        leg["open"] = False

    while i < n and any(leg["open"] for leg in legs):
        row = df.iloc[i]
        close = float(row["close"])
        brick_dir = 1 if close > float(row["open"]) else -1

        cci_val = row["cci_value"]
        if not pd.isna(cci_val):
            if cci_val <= CCI_BUY_THRESHOLD and cci_latch != 1:
                cci_latch = 1
            elif cci_val >= CCI_SELL_THRESHOLD and cci_latch != -1:
                cci_latch = -1

        for leg in legs:
            if leg["open"]:
                hit = (entry_dir == 1 and close <= leg["stop"]) or (entry_dir == -1 and close >= leg["stop"])
                if hit:
                    close_leg(leg, close)

        if t1_pending_breakeven and not breakeven_done and not legs[0]["open"]:
            for leg in legs:
                if leg["open"]:
                    leg["stop"] = entry_price
            breakeven_done = True
            t1_pending_breakeven = False

        for leg in legs:
            if leg["open"] and leg["target"] is not None:
                hit = (entry_dir == 1 and close >= leg["target"]) or (entry_dir == -1 and close <= leg["target"])
                if hit:
                    close_leg(leg, close)

        if any(leg["open"] for leg in legs) and cci_latch != 0:
            if not cci_armed:
                if cci_latch == -entry_dir:
                    cci_armed = True
            elif cci_latch == entry_dir and brick_dir == -entry_dir:
                for leg in legs:
                    if leg["open"]:
                        close_leg(leg, close)
                cci_armed = False

        leg4 = legs[3]
        if leg4["open"]:
            rc_val = row["rc_value"]
            rc_now = 0 if pd.isna(rc_val) else (1 if rc_val > 0 else (-1 if rc_val < 0 else 0))
            cci_live = 0
            if not pd.isna(cci_val):
                if cci_val <= CCI_BUY_THRESHOLD:
                    cci_live = 1
                elif cci_val >= CCI_SELL_THRESHOLD:
                    cci_live = -1
            if rc_now == -entry_dir and cci_live == -entry_dir and brick_dir == -entry_dir:
                close_leg(leg4, close)

        i += 1

    if any(leg["open"] for leg in legs):
        last_close = float(df.iloc[min(i, n - 1)]["close"])
        for leg in legs:
            if leg["open"]:
                close_leg(leg, last_close)

    risk_frac = TOTAL_RISK_PERCENT / 100.0
    pnl_pct = risk_frac * sum(w / 100.0 * leg["pips"] for w, leg in zip(ZEUS_WEIGHTS, legs)) / sl_pips
    return pnl_pct


def build_dataset(df: pd.DataFrame, points: list[dict]) -> tuple[np.ndarray, np.ndarray]:
    """Expands each decision point into 6 rows (one per action: skip +
    5 scales), X = [one-hot(action), *features], y = counterfactual
    reward_pct for that action at that point."""
    n_actions = N_ENTRY_ACTIONS
    rows_X = []
    rows_y = []
    for p in points:
        for a in range(n_actions):
            onehot = np.zeros(n_actions, dtype=np.float64)
            onehot[a] = 1.0
            x = np.concatenate([onehot, p["features"]])
            if a == 0:
                reward = 0.0
            else:
                sl_pips, tp_list = decode_entry_action(a)
                reward = simulate_single_trade(df, p["idx"], p["entry_dir"], sl_pips, tp_list, p["cci_latch"])
            rows_X.append(x)
            rows_y.append(reward)
    return np.array(rows_X), np.array(rows_y)


def action_rows_for_point(p: dict) -> np.ndarray:
    """Builds the 6-row [one-hot(action), *features] matrix for a single
    decision point, for predicting all actions' Q-values at once."""
    n_actions = N_ENTRY_ACTIONS
    out = np.zeros((n_actions, n_actions + N_FEATURES), dtype=np.float64)
    for a in range(n_actions):
        out[a, a] = 1.0
        out[a, n_actions:] = p["features"]
    return out
