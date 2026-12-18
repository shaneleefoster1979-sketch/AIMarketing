#!/usr/bin/env python3
"""
quota_environment_v5.py

Retrain #4: adds a drawdown target the AI is actually TOLD about and
trained to respond to, instead of a hard MQL4-side override. Exactly
mirroring how AI_QuotaTargetPct already works (an input that feeds the
"pace" feature -- the network was trained once with a fixed 10% target,
so the live EA can adjust it later and the network reacts according to
whatever it learned about that feature), but done properly this time:
MaxDrawdownPercent is RANDOMIZED per training episode (10-40%) rather
than fixed, so the network learns a genuine relationship across a
realistic range, not just whatever narrow slice one fixed value produces.

New 6th feature: ddGap = (current_drawdown_pct - episode_dd_target) / 100,
positive when currently OVER the target (bad), mirroring pace's sign
convention (negative = behind the profit target, bad). New reward term:
a penalty proportional to how far current drawdown exceeds the episode's
target, on EVERY step (entry or exit), so breaching the target is
discouraged no matter what the agent is doing when it happens -- but
nothing forces an action; the trained Q-values decide, same as every
other feature.

Action space, masking, and entry/exit mechanics are otherwise UNCHANGED
from v4: ENTRY (flat, Zeus's gate fired) picks skip (0) or a scale
factor 0.5-1.5x applied to the user's current SL/TP (1-5); EXIT
(in-position, asked every bar) picks hold (6) or exit now (7), evaluated
strictly after the mechanical SL/breakeven/TP/CCI-arm-trigger/T4-
reversal checks, so it can only exit earlier than the mechanical rules,
never override the hard stop. Reward is still v4's mark-to-market
equity change (the reward-hacking fix), with the drawdown penalty added
on top.

Matches the live EA's CURRENT defaults (after optimize_defaults.py's
stability sweep): CCI threshold +-60, RC_SecondaryPeriod=8 (directly in
the multi-period dump, no longer a proxy). Virtual SL/TP are still
checked by price level rather than exact brick-count weighting -- same
disclosed simplification as v2/v3/v4.
"""

from __future__ import annotations

import sys
from pathlib import Path

import numpy as np
import pandas as pd

sys.path.insert(0, str(Path(__file__).parent))
from real_renko_loader import load_real_renko
from cci_generator import compute_cci
from rc_period_sweep import load_multiperiod_dump, align_rc_period, load_period_col

RAW_DIR = Path(__file__).parent / "data" / "raw"
RENKO_FILE = RAW_DIR / "renko_ohlc_history.csv"
RC_MULTI_PERIOD_FILE = RAW_DIR / "rc_history_multiperiod.csv"
JERK_MULTI_PERIOD_FILE = RAW_DIR / "jerk_history_multiperiod.csv"

RC_PROXY_PERIOD = 8  # matches the live EA's current RC_SecondaryPeriod exactly (updated by optimize_defaults.py's stability sweep, 14->8 via its own RC-period proxy reasoning) -- no longer a proxy, period 8 is directly in the multi-period dump
CCI_PERIOD = 14
CCI_BUY_THRESHOLD = -60.0   # matches the live EA's current CCI_BuyThreshold (updated by the same stability sweep, -100 -> -60)
CCI_SELL_THRESHOLD = 60.0   # matches CCI_SellThreshold (100 -> 60)

PIP_SIZE_USDJPY = 0.01
CONTRACT_SIZE = 100_000
TOTAL_RISK_PERCENT = 3.0
MAX_LOTS_PER_TRADE = 50.0
ZEUS_WEIGHTS = [20, 25, 25, 30]

QUOTA_WINDOW_DAYS = 30
QUOTA_TARGET = 0.10
SKIP_PENALTY_ALPHA = 1.0

# Drawdown target: randomized PER EPISODE across this range during
# training (not fixed, unlike QUOTA_TARGET above -- see module
# docstring for why), so the network learns a real relationship it can
# generalize to whatever MaxDrawdownPercent the live EA is actually set
# to, not just react however it happens to react to one fixed value.
DD_TARGET_RANGE = (10.0, 40.0)
DD_PENALTY_ALPHA = 2.0

# Base = the user's CURRENT live defaults (ZeusAI.mq4: SL=300,
# TP1/2/3=300/600/900 points = 30/30/60/90 pips -- the stability sweep's
# 0.75x-scale winner, applied after this constant was first set to the
# old 40-pip default). The agent dials a single scale factor up or down
# from this, preserving the 1x/2x/3x-of-SL TP ratio -- this IS
# "deviation from the current settings."
BASE_SL_PIPS = 30.0
BASE_TP_PIPS = [30.0, 60.0, 90.0, None]
SCALE_CHOICES = [0.5, 0.75, 1.0, 1.25, 1.5]

N_ENTRY_ACTIONS = 1 + len(SCALE_CHOICES)   # 0=skip, 1..5=scale choices
EXIT_HOLD_ACTION = N_ENTRY_ACTIONS          # 6
EXIT_NOW_ACTION = N_ENTRY_ACTIONS + 1       # 7
N_ACTIONS = N_ENTRY_ACTIONS + 2             # 8

ENTRY_VALID_ACTIONS = list(range(N_ENTRY_ACTIONS))
EXIT_VALID_ACTIONS = [EXIT_HOLD_ACTION, EXIT_NOW_ACTION]


def decode_entry_action(action: int) -> tuple[float, list] | None:
    """Returns (sl_pips, tp_pips_list) for a take action, or None for skip."""
    if action == 0:
        return None
    scale = SCALE_CHOICES[action - 1]
    sl_pips = BASE_SL_PIPS * scale
    tp_pips_list = [p * scale if p is not None else None for p in BASE_TP_PIPS]
    return sl_pips, tp_pips_list


def pip_value_per_lot(price: float) -> float:
    return PIP_SIZE_USDJPY * CONTRACT_SIZE / price


def get_lot_size_dynamic(equity: float, weight_pct: int, price: float, sl_pips: float) -> float:
    risk_dollars = equity * (TOTAL_RISK_PERCENT / 100.0) * (weight_pct / 100.0)
    lots = risk_dollars / (sl_pips * pip_value_per_lot(price))
    lots = min(lots, MAX_LOTS_PER_TRADE)
    return max(round(lots, 2), 0.01)


def load_training_data() -> pd.DataFrame:
    renko = load_real_renko(RENKO_FILE)
    renko = compute_cci(renko, period=CCI_PERIOD)

    dump = load_multiperiod_dump(RC_MULTI_PERIOD_FILE)
    renko_sorted = renko.sort_values("timestamp", kind="stable").reset_index(drop=True)
    renko = align_rc_period(renko_sorted, dump, RC_PROXY_PERIOD)

    jerk5 = load_period_col(JERK_MULTI_PERIOD_FILE, "jerk_p5")
    left = renko.sort_values("timestamp", kind="stable").reset_index(drop=True)
    right = jerk5.sort_values("timestamp", kind="stable").reset_index(drop=True)
    renko = pd.merge_asof(left, right, on="timestamp", direction="backward")

    usable = renko.dropna(subset=["rc_value", "jerk_value", "cci_value"]).sort_values(
        "timestamp", kind="stable").reset_index(drop=True)
    return usable


class QuotaEnvV5:
    def __init__(self, df: pd.DataFrame, starting_balance: float = 1000.0, spread_pips: float = 1.0,
                 dd_target: float | None = None):
        self.df = df.reset_index(drop=True)
        self.starting_balance = starting_balance
        self.spread_pips = spread_pips
        # Fixed dd_target for EVALUATION (so we can test the trained
        # policy's response at a specific MaxDrawdownPercent, mirroring
        # how the live EA's input is a single fixed value at any given
        # time). None (the default) means "randomize per episode", used
        # only during TRAINING -- see reset().
        self._fixed_dd_target = dd_target

    def reset(self):
        self.i = 0
        self.equity = self.starting_balance
        self.peak_equity = self.starting_balance
        self.dd_target = (self._fixed_dd_target if self._fixed_dd_target is not None
                           else float(np.random.uniform(*DD_TARGET_RANGE)))
        self.slots: list[dict | None] = [None, None, None, None]
        self.t1_was_open = False
        self.breakeven_triggered = False
        self.cci_armed_for_exit = False
        self.cci_latch = 0
        self.blocked_dir = 0
        self.pending_mode = None   # "entry" or "exit"
        self.trade_log: list[dict] = []
        self.equity_history: list[tuple] = [(self.df.iloc[0]["timestamp"], self.equity)]
        obs, done, _ = self._advance_to_next_decision()
        self._done_immediately = done
        return obs

    def _current_dd_pct(self, mtm_now: float) -> float:
        self.peak_equity = max(self.peak_equity, mtm_now)
        if self.peak_equity <= 0:
            return 0.0
        return max(0.0, (self.peak_equity - mtm_now) / self.peak_equity * 100.0)

    def valid_actions(self) -> list[int]:
        return ENTRY_VALID_ACTIONS if self.pending_mode == "entry" else EXIT_VALID_ACTIONS

    # --- direction readers, mirroring ZeusAI.mq4 exactly ---

    def _update_cci_latch(self, cci: float) -> int:
        if pd.isna(cci):
            return self.cci_latch
        if cci <= CCI_BUY_THRESHOLD and self.cci_latch != 1:
            self.cci_latch = 1
        elif cci >= CCI_SELL_THRESHOLD and self.cci_latch != -1:
            self.cci_latch = -1
        return self.cci_latch

    @staticmethod
    def _cci_live_dir(cci: float) -> int:
        if pd.isna(cci):
            return 0
        if cci <= CCI_BUY_THRESHOLD:
            return 1
        if cci >= CCI_SELL_THRESHOLD:
            return -1
        return 0

    @staticmethod
    def _rc_dir(rc_value: float) -> int:
        if pd.isna(rc_value):
            return 0
        return 1 if rc_value > 0 else (-1 if rc_value < 0 else 0)

    @staticmethod
    def _jerk_dir(jerk_value: float) -> int:
        if pd.isna(jerk_value):
            return 0
        if jerk_value > 0:
            return 1
        if jerk_value < 0:
            return -1
        return 0

    def _trailing_30d_return(self, now_ts) -> float:
        cutoff = now_ts - pd.Timedelta(days=QUOTA_WINDOW_DAYS)
        past_equity = self.starting_balance
        for ts, eq in reversed(self.equity_history):
            if ts <= cutoff:
                past_equity = eq
                break
        else:
            past_equity = self.equity_history[0][1]
        if past_equity <= 0:
            return 0.0
        return self.equity / past_equity - 1.0

    def _obs(self, row, rc_now: float, jerk_now: float) -> np.ndarray:
        trailing_ret = self._trailing_30d_return(row["timestamp"])
        pace = trailing_ret - QUOTA_TARGET
        log_eq = np.log(max(self.equity, 1.0) / self.starting_balance)
        in_pos = 1.0 if any(s is not None for s in self.slots) else 0.0
        mtm_now = self._mtm_equity(float(row["close"]))
        dd_gap = (self._current_dd_pct(mtm_now) - self.dd_target) / 100.0
        return np.array([rc_now, jerk_now, pace, log_eq, in_pos, dd_gap], dtype=np.float32)

    def _close_leg(self, leg: dict, exit_price: float, exit_ts, outcome: str) -> float:
        pips = (exit_price - leg["entry_price"]) * leg["direction"] / PIP_SIZE_USDJPY - self.spread_pips
        pnl = pips * pip_value_per_lot(leg["entry_price"]) * leg["lots"]
        self.equity += pnl
        self.trade_log.append({
            "leg": leg["label"], "direction": "LONG" if leg["direction"] == 1 else "SHORT",
            "entry_timestamp": leg["entry_timestamp"], "exit_timestamp": exit_ts,
            "outcome": outcome, "lots": leg["lots"], "pnl": pnl,
        })
        return pnl

    def _close_all_open(self, row, outcome: str) -> float:
        close, ts = float(row["close"]), row["timestamp"]
        pnl = 0.0
        for idx, leg in enumerate(self.slots):
            if leg is not None:
                pnl += self._close_leg(leg, close, ts, outcome)
                self.slots[idx] = None
        return pnl

    def _total_unrealized(self, close_price: float) -> float:
        """Mark-to-market P&L of every currently open leg at close_price,
        NOT realized -- no spread deducted, nothing added to equity or
        trade_log. Used only to compute the reward fix (see module
        docstring): crediting a held position's favorable move
        immediately removes the per-bar-discounting bias toward early
        exits that broke v3."""
        total = 0.0
        for leg in self.slots:
            if leg is None:
                continue
            pips = (close_price - leg["entry_price"]) * leg["direction"] / PIP_SIZE_USDJPY
            total += pips * pip_value_per_lot(leg["entry_price"]) * leg["lots"]
        return total

    def _mtm_equity(self, close_price: float) -> float:
        return self.equity + self._total_unrealized(close_price)

    def _manage_open_legs(self, row) -> float:
        """Mechanical exits ONLY (SL/breakeven/TP/CCI arm-trigger/T4
        reversal) -- the AI's hold/exit-now decision is handled separately
        in step(), AFTER this has already run for the bar, so it can
        never bypass the hard stop-loss floor."""
        close = float(row["close"])
        ts = row["timestamp"]
        brick_dir = 1 if close > float(row["open"]) else -1
        cci_now_latched = self._update_cci_latch(row["cci_value"])
        pnl_this_bar = 0.0

        for idx, leg in enumerate(self.slots):
            if leg is None:
                continue
            hit = (leg["direction"] == 1 and close <= leg["stop"]) or (leg["direction"] == -1 and close >= leg["stop"])
            if hit:
                pnl_this_bar += self._close_leg(leg, close, ts, "stop")
                self.slots[idx] = None

        if self.t1_was_open and not self.breakeven_triggered:
            if not any(s is not None and s["label"] == "T1" for s in self.slots):
                for leg in self.slots:
                    if leg is not None:
                        leg["stop"] = leg["entry_price"]
                self.breakeven_triggered = True
                self.t1_was_open = False

        for idx, leg in enumerate(self.slots):
            if leg is None or leg["target"] is None:
                continue
            hit = (leg["direction"] == 1 and close >= leg["target"]) or (leg["direction"] == -1 and close <= leg["target"])
            if hit:
                pnl_this_bar += self._close_leg(leg, close, ts, "target")
                self.slots[idx] = None

        open_dir = next((leg["direction"] for leg in self.slots if leg is not None), 0)
        if open_dir != 0 and cci_now_latched != 0:
            if not self.cci_armed_for_exit:
                if cci_now_latched == -open_dir:
                    self.cci_armed_for_exit = True
            elif cci_now_latched == open_dir and brick_dir == -open_dir:
                pnl_this_bar += self._close_all_open(row, "cci_arm_trigger")
                self.cci_armed_for_exit = False
                self.blocked_dir = open_dir

        for idx, leg in enumerate(self.slots):
            if leg is None or leg["label"] != "T4":
                continue
            rc_now = self._rc_dir(row["rc_value"])
            cci_live = self._cci_live_dir(row["cci_value"])
            t4_flip = (rc_now == -leg["direction"]) and (cci_live == -leg["direction"]) and (brick_dir == -leg["direction"])
            if t4_flip:
                pnl_this_bar += self._close_leg(leg, close, ts, "t4_rc_cci_reversal")
                self.slots[idx] = None

        if all(s is None for s in self.slots):
            self.breakeven_triggered = False
            self.t1_was_open = False
            self.cci_armed_for_exit = False

        return pnl_this_bar

    def _entry_dir_at(self, row) -> int:
        close, open_ = float(row["close"]), float(row["open"])
        brick_dir = 1 if close > open_ else -1
        cci_dir = self.cci_latch
        rc_now = self._rc_dir(row["rc_value"])

        entry_dir = 0
        if cci_dir != 0 and cci_dir == brick_dir and cci_dir == rc_now:
            entry_dir = cci_dir

        if entry_dir != 0:
            jerk_now = self._jerk_dir(row["jerk_value"])
            if jerk_now != entry_dir:
                return 0
            if entry_dir == self.blocked_dir:
                return 0
        return entry_dir

    def _open_trade(self, row, entry_dir: int, sl_pips: float, tp_pips_list: list) -> None:
        close, ts = float(row["close"]), row["timestamp"]
        for idx, (weight, tp_pips) in enumerate(zip(ZEUS_WEIGHTS, tp_pips_list)):
            lots = get_lot_size_dynamic(self.equity, weight, close, sl_pips)
            stop = close - entry_dir * sl_pips * PIP_SIZE_USDJPY
            target = (close + entry_dir * tp_pips * PIP_SIZE_USDJPY) if tp_pips is not None else None
            self.slots[idx] = {
                "label": f"T{idx + 1}", "direction": entry_dir, "entry_price": close,
                "entry_timestamp": ts, "lots": lots, "stop": stop, "target": target,
            }
        self.t1_was_open = True
        self.breakeven_triggered = False
        self.blocked_dir = 0

    def _advance_to_next_decision(self):
        """Fast-forwards while flat with no valid signal. The moment
        ANYTHING is open, STOPS every single bar (after that bar's
        mechanical management) to offer the hold/exit-now decision --
        unlike v2, bars in-position are never silently skipped."""
        pnl_accum = 0.0
        while self.i < len(self.df):
            row = self.df.iloc[self.i]
            pnl_accum += self._manage_open_legs(row)
            self.equity_history.append((row["timestamp"], self.equity))

            flat = all(s is None for s in self.slots)
            if not flat:
                self.pending_mode = "exit"
                rc_now = self._rc_dir(row["rc_value"])
                jerk_now = row["jerk_value"] if not pd.isna(row["jerk_value"]) else 0.0
                return self._obs(row, rc_now, jerk_now), False, pnl_accum

            entry_dir = self._entry_dir_at(row)
            if entry_dir != 0:
                self.pending_mode = "entry"
                self._pending_entry_dir = entry_dir
                rc_now = self._rc_dir(row["rc_value"])
                jerk_now = row["jerk_value"] if not pd.isna(row["jerk_value"]) else 0.0
                return self._obs(row, rc_now, jerk_now), False, pnl_accum
            self.i += 1
        return None, True, pnl_accum

    def step(self, action: int):
        row = self.df.iloc[self.i]
        mtm_before = self._mtm_equity(float(row["close"]))

        if self.pending_mode == "exit":
            if action == EXIT_NOW_ACTION:
                self._close_all_open(row, "ai_early_exit")
            # action == EXIT_HOLD_ACTION: nothing extra -- mechanical
            # management already ran this bar inside _manage_open_legs().
            self.i += 1
            obs, done, _ = self._advance_to_next_decision()
            mtm_after = self.equity if done else self._mtm_equity(float(self.df.iloc[self.i]["close"]))
            dd_penalty = DD_PENALTY_ALPHA * max(0.0, self._current_dd_pct(mtm_after) - self.dd_target) / 100.0
            reward = (mtm_after - mtm_before) / mtm_before if mtm_before > 0 else 0.0
            reward -= dd_penalty
            return obs, reward, done, {"equity": self.equity, "trade_log": self.trade_log}

        # pending_mode == "entry"
        trailing_ret = self._trailing_30d_return(row["timestamp"])
        behind_pace = max(0.0, QUOTA_TARGET - trailing_ret)

        settings = decode_entry_action(action)
        skip_penalty = 0.0
        if settings is not None:
            sl_pips, tp_pips_list = settings
            self._open_trade(row, self._pending_entry_dir, sl_pips, tp_pips_list)
            self.i += 1
            obs, done, _ = self._advance_to_next_decision()
        else:
            skip_penalty = SKIP_PENALTY_ALPHA * behind_pace
            self.i += 1
            obs, done, _ = self._advance_to_next_decision()

        mtm_after = self.equity if done else self._mtm_equity(float(self.df.iloc[self.i]["close"]))
        dd_penalty = DD_PENALTY_ALPHA * max(0.0, self._current_dd_pct(mtm_after) - self.dd_target) / 100.0
        reward = ((mtm_after - mtm_before) / mtm_before if mtm_before > 0 else 0.0) - skip_penalty - dd_penalty
        return obs, reward, done, {"equity": self.equity, "trade_log": self.trade_log}
