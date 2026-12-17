#!/usr/bin/env python3
"""
train_quota_agent_v2.py

Retrains the quota-settings DQN against quota_environment_v2.QuotaEnvV2 --
the CURRENT live ZeusAI.mq4 architecture (CCI-latched direction source,
RC(16)-as-RC(14)-proxy agreement gate, Jerk gate, CCI arm/trigger+brick
exit, T4's RC+CCI(live)+brick reversal exit), on the real 27-year offline
Renko history. Same DQN architecture, hyperparameters, and walk-forward
85/15 dev/lockbox split as the original train_quota_agent.py -- only the
environment and the feature values it produces have changed.

Baseline comparison: "always take the user's own manually-optimized fixed
settings" (SL=40 pips, tight TP ladder = action 1, the exact default now
in ZeusAI.mq4 when UseZeusAI=false) run through the SAME environment, so
the DQN is judged against the thing it would actually be replacing.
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
from quota_environment_v2 import QuotaEnvV2, N_ACTIONS, decode_action, load_training_data
from rc96_wick_direction_test import max_drawdown

OBS_DIM = 5
GAMMA = 0.95
LR = 1e-3
BATCH_SIZE = 64
REPLAY_CAPACITY = 20_000
TARGET_SYNC_EVERY = 500
EPS_START, EPS_END, EPS_DECAY_STEPS = 1.0, 0.05, 20_000
N_EPISODES = 30

FIXED_BASELINE_ACTION = 1  # SL=40 pips, tight TP (40/80/120) -- the user's own optimized default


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
        env = QuotaEnvV2(df)
        obs = env.reset()
        done = env._done_immediately
        while not done:
            eps = max(EPS_END, EPS_START - step_count / EPS_DECAY_STEPS * (EPS_START - EPS_END))
            if random.random() < eps:
                action = random.randint(0, N_ACTIONS - 1)
            else:
                with torch.no_grad():
                    q = policy(torch.tensor(obs).unsqueeze(0))
                    action = int(q.argmax(dim=1).item())

            next_obs, reward, done, _ = env.step(action)
            replay.append((obs, action, reward, next_obs, done))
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

                q_vals = policy(obs_b).gather(1, act_b.unsqueeze(1)).squeeze(1)
                with torch.no_grad():
                    next_q = target(next_b).max(dim=1).values
                    target_vals = rew_b + GAMMA * next_q * (1 - done_b)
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


def evaluate(policy: QNet, df) -> dict:
    env = QuotaEnvV2(df)
    obs = env.reset()
    done = env._done_immediately
    action_counts: dict[int, int] = {}
    while not done:
        with torch.no_grad():
            q = policy(torch.tensor(obs).unsqueeze(0))
            action = int(q.argmax(dim=1).item())
        action_counts[action] = action_counts.get(action, 0) + 1
        obs, reward, done, info = env.step(action)
    tl = info["trade_log"]
    wins = sum(1 for t in tl if t["pnl"] > 0)
    dd_pct, dd_dollars, peak_ts, trough_ts = max_drawdown(equity_curve(tl, env.starting_balance))

    settings_used = {}
    for action, count in sorted(action_counts.items()):
        if action == 0:
            settings_used["skip"] = count
        else:
            sl_pips, tp_list = decode_action(action)
            settings_used[f"sl={sl_pips:.0f} tp={tp_list}"] = count

    return {
        "trades": len(tl), "win_rate": wins / len(tl) * 100 if tl else float("nan"),
        "ending_equity": info["equity"], "max_dd_pct": dd_pct, "max_dd_dollars": dd_dollars,
        "settings_used": settings_used,
    }


def evaluate_fixed_baseline(df, fixed_action: int) -> dict:
    """Always takes the SAME fixed SL/TP profile Zeus's own gate allows,
    never skips -- exactly what the live EA does today with
    UseZeusAI=false and the user's optimized defaults."""
    env = QuotaEnvV2(df)
    obs = env.reset()
    done = env._done_immediately
    while not done:
        obs, reward, done, info = env.step(fixed_action)
    tl = info["trade_log"]
    wins = sum(1 for t in tl if t["pnl"] > 0)
    dd_pct, dd_dollars, peak_ts, trough_ts = max_drawdown(equity_curve(tl, env.starting_balance))
    return {
        "trades": len(tl), "win_rate": wins / len(tl) * 100 if tl else float("nan"),
        "ending_equity": info["equity"], "max_dd_pct": dd_pct, "max_dd_dollars": dd_dollars,
    }


if __name__ == "__main__":
    print("Loading real 27-year offline Renko history + CCI(14) + RC(16, proxy for RC(14)) + Jerk(5)...")
    usable = load_training_data()
    print(f"usable: {len(usable)} bricks\n")

    n = len(usable)
    split = int(n * 0.85)
    dev = usable.iloc[:split].reset_index(drop=True)
    lockbox = usable.iloc[split:].reset_index(drop=True)
    print(f"dev: {len(dev)} bricks | lockbox: {len(lockbox)} bricks (untouched)\n")

    print("Training quota-shaped DQN on dev (current live architecture)...")
    policy = train_dqn(dev, n_episodes=N_EPISODES, seed=0)

    print("\n=== DEV evaluation (greedy policy) ===")
    dev_eval = evaluate(policy, dev)
    print(dev_eval)

    print("\n=== LOCKBOX evaluation (one-touch) ===")
    lb_eval = evaluate(policy, lockbox)
    print(lb_eval)

    print("\n=== Baseline: always-take the user's optimized fixed settings (SL=40, tight TP) ===")
    dev_base = evaluate_fixed_baseline(dev, FIXED_BASELINE_ACTION)
    lb_base = evaluate_fixed_baseline(lockbox, FIXED_BASELINE_ACTION)
    print(f"dev:     trades={dev_base['trades']}  wr={dev_base['win_rate']:.1f}%  ending=${dev_base['ending_equity']:,.2f}  maxDD=-{dev_base['max_dd_pct']:.1f}% (-${dev_base['max_dd_dollars']:,.2f})")
    print(f"lockbox: trades={lb_base['trades']}  wr={lb_base['win_rate']:.1f}%  ending=${lb_base['ending_equity']:,.2f}  maxDD=-{lb_base['max_dd_pct']:.1f}% (-${lb_base['max_dd_dollars']:,.2f})")

    Path("data/processed").mkdir(parents=True, exist_ok=True)
    torch.save(policy.state_dict(), "data/processed/quota_dqn.pt")
    print("\nSaved data/processed/quota_dqn.pt")
