#!/usr/bin/env python3
"""
train_quota_agent_v5.py

Retrain #4: adds a drawdown target the AI is actually TOLD about via a
6th input feature (dd_gap), randomized per training episode (10-40%),
with a reward penalty for exceeding it -- see quota_environment_v5.py's
docstring. This mirrors how AI_QuotaTargetPct already works (a runtime
input feeding a trained feature), but trains across a REAL range of
targets instead of one fixed value, so it generalizes to whatever
MaxDrawdownPercent the live EA is set to. No hard override anywhere --
the trained Q-values decide what to do with the information, exactly
like every other feature.

Same 8-action, action-MASKED Q-network as v3/v4: at an entry decision
only actions 0-5 (skip / scale 0.5-1.5x the user's current SL/TP) are
valid; at an in-position exit decision only actions 6-7 (hold / exit
now) are valid.

Baseline: "always take at scale 1.0x (today's defaults exactly), never
early-exit" -- i.e. exactly matches live ZeusAI.mq4 with UseZeusAI=false
today -- run through the SAME environment (with a fixed, not randomized,
dd_target, since the baseline doesn't use the dd feature at all) so the
comparison is apples to apples.

Evaluation sweeps a few FIXED dd_target values (15/25/35%) on lockbox to
check the trained policy actually responds differently/sensibly to
different targets, not just superficially.
"""

from __future__ import annotations

import random
import sys
from collections import deque
from pathlib import Path

import numpy as np
import torch
import torch.nn as nn
import torch.optim as optim

sys.path.insert(0, str(Path(__file__).parent))
from quota_environment_v5 import (
    QuotaEnvV5, N_ACTIONS, N_ENTRY_ACTIONS, EXIT_HOLD_ACTION, EXIT_NOW_ACTION,
    ENTRY_VALID_ACTIONS, EXIT_VALID_ACTIONS, SCALE_CHOICES, decode_entry_action,
    load_training_data,
)
from rc96_wick_direction_test import max_drawdown

OBS_DIM = 6
GAMMA = 0.95
LR = 1e-3
BATCH_SIZE = 64
REPLAY_CAPACITY = 20_000
TARGET_SYNC_EVERY = 500
EPS_START, EPS_END, EPS_DECAY_STEPS = 1.0, 0.05, 20_000
N_EPISODES = 30

BASELINE_ENTRY_ACTION = 1 + SCALE_CHOICES.index(1.0)  # scale=1.0x == today's exact defaults
BASELINE_EXIT_ACTION = EXIT_HOLD_ACTION               # never early-exit


def _mask_vector(valid: list[int]) -> np.ndarray:
    m = np.full(N_ACTIONS, False)
    m[valid] = True
    return m


class QNet(nn.Module):
    def __init__(self):
        super().__init__()
        self.net = nn.Sequential(
            nn.Linear(OBS_DIM, 64), nn.ReLU(),
            nn.Linear(64, 64), nn.ReLU(),
            nn.Linear(64, N_ACTIONS),
        )

    def forward(self, x):
        return self.net(x)


def _masked_argmax(q_row: torch.Tensor, valid: list[int]) -> int:
    masked = torch.full_like(q_row, float("-inf"))
    masked[valid] = q_row[valid]
    return int(torch.argmax(masked).item())


def train_dqn(df, n_episodes: int, seed: int = 0) -> QNet:
    torch.manual_seed(seed)
    random.seed(seed)
    np.random.seed(seed)

    policy = QNet()
    target = QNet()
    target.load_state_dict(policy.state_dict())
    opt = optim.Adam(policy.parameters(), lr=LR)
    replay = deque(maxlen=REPLAY_CAPACITY)

    step_count = 0
    for ep in range(n_episodes):
        env = QuotaEnvV5(df)  # dd_target randomized per episode (10-40%) -- see reset()
        obs = env.reset()
        done = env._done_immediately
        while not done:
            valid = env.valid_actions()
            eps = max(EPS_END, EPS_START - step_count / EPS_DECAY_STEPS * (EPS_START - EPS_END))
            if random.random() < eps:
                action = random.choice(valid)
            else:
                with torch.no_grad():
                    q = policy(torch.tensor(obs).unsqueeze(0))[0]
                    action = _masked_argmax(q, valid)

            next_obs, reward, done, _ = env.step(action)
            next_valid = None if done else env.valid_actions()
            replay.append((obs, action, reward, next_obs, done, _mask_vector(next_valid if next_valid else ENTRY_VALID_ACTIONS)))
            obs = next_obs if next_obs is not None else obs
            step_count += 1

            if len(replay) >= BATCH_SIZE:
                batch = random.sample(replay, BATCH_SIZE)
                obs_b = torch.tensor(np.array([b[0] for b in batch], dtype=np.float32))
                act_b = torch.tensor([b[1] for b in batch]).long()
                rew_b = torch.tensor([b[2] for b in batch]).float()
                next_b = torch.tensor(np.array(
                    [b[3] if b[3] is not None else np.zeros(OBS_DIM, dtype=np.float32) for b in batch],
                    dtype=np.float32,
                ))
                done_b = torch.tensor([b[4] for b in batch]).float()
                next_mask_b = torch.tensor(np.array([b[5] for b in batch]))  # (BATCH, N_ACTIONS) bool

                q_vals = policy(obs_b).gather(1, act_b.unsqueeze(1)).squeeze(1)
                with torch.no_grad():
                    next_q = target(next_b)
                    next_q_masked = next_q.masked_fill(~next_mask_b, float("-inf"))
                    next_q_max = next_q_masked.max(dim=1).values
                    target_vals = rew_b + GAMMA * next_q_max * (1 - done_b)
                loss = nn.functional.smooth_l1_loss(q_vals, target_vals)
                opt.zero_grad()
                loss.backward()
                opt.step()

                if step_count % TARGET_SYNC_EVERY == 0:
                    target.load_state_dict(policy.state_dict())

        if (ep + 1) % 5 == 0:
            print(f"  episode {ep+1}/{n_episodes}  ending_equity=${env.equity:,.2f}  trades={len(env.trade_log)}  eps={eps:.3f}")

    return policy


def equity_curve(trade_log, starting_balance):
    curve = [(None, starting_balance)]
    eq = starting_balance
    for t in trade_log:
        eq += t["pnl"]
        curve.append((t["exit_timestamp"], eq))
    return curve


def evaluate(policy: QNet, df, dd_target: float = 25.0) -> dict:
    env = QuotaEnvV5(df, dd_target=dd_target)
    obs = env.reset()
    done = env._done_immediately
    entry_action_counts: dict[int, int] = {}
    exit_action_counts: dict[int, int] = {}
    while not done:
        valid = env.valid_actions()
        with torch.no_grad():
            q = policy(torch.tensor(obs).unsqueeze(0))[0]
            action = _masked_argmax(q, valid)
        if env.pending_mode == "entry":
            entry_action_counts[action] = entry_action_counts.get(action, 0) + 1
        else:
            exit_action_counts[action] = exit_action_counts.get(action, 0) + 1
        obs, reward, done, info = env.step(action)
    tl = info["trade_log"]
    wins = sum(1 for t in tl if t["pnl"] > 0)
    dd_pct, dd_dollars, peak_ts, trough_ts = max_drawdown(equity_curve(tl, env.starting_balance))

    entry_summary = {}
    for action, count in sorted(entry_action_counts.items()):
        if action == 0:
            entry_summary["skip"] = count
        else:
            sl_pips, tp_list = decode_entry_action(action)
            entry_summary[f"scale={SCALE_CHOICES[action-1]:.2f}x (sl={sl_pips:.0f}p)"] = count
    exit_summary = {
        "hold": exit_action_counts.get(EXIT_HOLD_ACTION, 0),
        "ai_early_exit": exit_action_counts.get(EXIT_NOW_ACTION, 0),
    }

    return {
        "trades": len(tl), "win_rate": wins / len(tl) * 100 if tl else float("nan"),
        "ending_equity": info["equity"], "max_dd_pct": dd_pct, "max_dd_dollars": dd_dollars,
        "entry_actions": entry_summary, "exit_actions": exit_summary,
    }


def evaluate_fixed_baseline(df) -> dict:
    """Always takes scale=1.0x (today's exact defaults) and never
    early-exits -- precisely what the live EA does today with
    UseZeusAI=false. dd_target is irrelevant here (fixed actions ignore
    the feature entirely), held at 25.0 just for a stable env config."""
    env = QuotaEnvV5(df, dd_target=25.0)
    obs = env.reset()
    done = env._done_immediately
    while not done:
        action = BASELINE_ENTRY_ACTION if env.pending_mode == "entry" else BASELINE_EXIT_ACTION
        obs, reward, done, info = env.step(action)
    tl = info["trade_log"]
    wins = sum(1 for t in tl if t["pnl"] > 0)
    dd_pct, dd_dollars, peak_ts, trough_ts = max_drawdown(equity_curve(tl, env.starting_balance))
    return {
        "trades": len(tl), "win_rate": wins / len(tl) * 100 if tl else float("nan"),
        "ending_equity": info["equity"], "max_dd_pct": dd_pct, "max_dd_dollars": dd_dollars,
    }


if __name__ == "__main__":
    print("Loading real 27-year offline Renko history + CCI(14) + RC(8) + Jerk(5)...")
    usable = load_training_data()
    print(f"usable: {len(usable)} bricks\n")

    n = len(usable)
    split = int(n * 0.85)
    dev = usable.iloc[:split].reset_index(drop=True)
    lockbox = usable.iloc[split:].reset_index(drop=True)
    print(f"dev: {len(dev)} bricks | lockbox: {len(lockbox)} bricks (untouched)\n")

    print("Training masked-action quota DQN on dev (entry scale + early-exit + randomized dd_target 10-40%)...")
    policy = train_dqn(dev, n_episodes=N_EPISODES, seed=0)

    print("\n=== Sweeping dd_target at evaluation time (does the SAME trained policy respond sensibly?) ===")
    for dd_t in (15.0, 25.0, 35.0):
        print(f"\n--- dd_target={dd_t:.0f}% ---")
        dev_eval = evaluate(policy, dev, dd_target=dd_t)
        lb_eval = evaluate(policy, lockbox, dd_target=dd_t)
        print(f"  DEV    : {dev_eval}")
        print(f"  LOCKBOX: {lb_eval}")

    print("\n=== Baseline: always scale=1.0x, never early-exit (== current UseZeusAI=false exactly) ===")
    dev_base = evaluate_fixed_baseline(dev)
    lb_base = evaluate_fixed_baseline(lockbox)
    print(f"dev:     trades={dev_base['trades']}  wr={dev_base['win_rate']:.1f}%  ending=${dev_base['ending_equity']:,.2f}  maxDD=-{dev_base['max_dd_pct']:.1f}% (-${dev_base['max_dd_dollars']:,.2f})")
    print(f"lockbox: trades={lb_base['trades']}  wr={lb_base['win_rate']:.1f}%  ending=${lb_base['ending_equity']:,.2f}  maxDD=-{lb_base['max_dd_pct']:.1f}% (-${lb_base['max_dd_dollars']:,.2f})")

    Path("data/processed").mkdir(parents=True, exist_ok=True)
    torch.save(policy.state_dict(), "data/processed/quota_dqn_v5.pt")
    print("\nSaved data/processed/quota_dqn_v5.pt")
