#!/usr/bin/env python3
"""
quota_environment_v2.py

Retrain of quota_environment.py against the CURRENT live ZeusAI.mq4
architecture (CCI-latched direction source, RC(RC_SecondaryPeriod)
agreement gate, Jerk gate, CCI arm/trigger + brick batch exit, T4's own
RC+CCI(live)+brick reversal exit), using the user's own manually-optimized
default settings (StopLossPoints=400, TP1/TP2/TP3=400/800/1200,
RC_SecondaryPeriod=14, CCI thresholds unchanged at +-100).

Same contract as the original quota_environment.py: Zeus's own entry gate,
4-leg structure, 20/25/25/30 weight split, and 3% total risk cap are
unchanged and untouchable. The agent only chooses WHICH stop-loss
distance and take-profit profile to use for each signal Zeus's own gate
already validated (or to skip it) -- position size is always recomputed
so total dollar risk stays pinned to 3% of equity regardless of which
stop distance is picked. The action space itself is UNCHANGED from the
original (SL 40/60/80 pips x TP tight/standard/wide, + skip) -- the
user's optimized SL=40/TP=40-80-120 setting is exactly action 1 (SL
index 0, "tight" TP profile) in this same space, so no action-space
change was needed, only the entry/exit rules and the feature values used
to decide among them.

Known, disclosed simplification: RC_SecondaryPeriod is 14 in the live EA,
but no RC(14) history dump exists (the multi-period dumps in this project
cover periods 96/86/76/66/56/46/36/26/16/8/6 -- 14 was never captured).
RC(16), the closest available period, is used here as a stand-in for the
RC leg of the entry gate and for the rc feature AI_Decide() reads. If a
true RC(14) dump is ever captured (RC_HistoryDump_MultiPeriod.mq4 with
14 added to its period list), this environment can be repointed at it by
changing RC_PROXY_PERIOD below.

Another disclosed simplification, carried over unchanged from
quota_environment.py and every other Python backtest in this project:
virtual SL/TP are checked by PRICE level (closed-brick close vs. a fixed
pip distance from entry), not the live EA's exact brick-COUNT /
reversal-brick-weighted mechanics (SLBricksFromPoints()). This keeps the
simulation tractable; it is not expected to change which SL/TP profile
the agent should prefer, only the precise bar a stop/target fires on.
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

RC_PROXY_PERIOD = 16     # stand-in for the live EA's RC_SecondaryPeriod=14 -- see module docstring
CCI_PERIOD = 14
JERK_CLAMP_MAX = 25.0
CCI_BUY_THRESHOLD = -100.0
CCI_SELL_THRESHOLD = 100.0

PIP_SIZE_USDJPY = 0.01
CONTRACT_SIZE = 100_000
TOTAL_RISK_PERCENT = 3.0
MAX_LOTS_PER_TRADE = 50.0
ZEUS_WEIGHTS = [20, 25, 25, 30]

QUOTA_WINDOW_DAYS = 30
QUOTA_TARGET = 0.10
SKIP_PENALTY_ALPHA = 1.0

# The settings the agent may choose per trade -- IDENTICAL to the
# original quota_environment.py and to AI_DecodeAction()'s SL/TP tables
# in ZeusAI.mq4 (400/600/800 points = 40/60/80 pips; tight/standard/wide
# TP ladders). Position size is always recomputed to keep total risk at
# exactly 3% regardless of which of these is picked.
SL_CHOICES_PIPS = [40.0, 60.0, 80.0]
TP_PROFILES_PIPS = {
    "tight":    [40.0, 80.0, 120.0, None],
    "standard": [60.0, 120.0, 180.0, None],
    "wide":     [80.0, 160.0, 240.0, None],
}
TP_PROFILE_NAMES = list(TP_PROFILES_PIPS.keys())

N_SETTINGS_ACTIONS = len(SL_CHOICES_PIPS) * len(TP_PROFILE_NAMES)
N_ACTIONS = 1 + N_SETTINGS_ACTIONS  # action 0 = skip


def decode_action(action: int) -> tuple[float, list] | None:
    """Returns (sl_pips, tp_pips_list) for a take action, or None for skip.
    Exactly mirrors AI_DecodeAction() in ZeusAI.mq4."""
    if action == 0:
        return None
    idx = action - 1
    sl_idx, tp_idx = divmod(idx, len(TP_PROFILE_NAMES))
    return SL_CHOICES_PIPS[sl_idx], TP_PROFILES_PIPS[TP_PROFILE_NAMES[tp_idx]]


def pip_value_per_lot(price: float) -> float:
    return PIP_SIZE_USDJPY * CONTRACT_SIZE / price


def get_lot_size_dynamic(equity: float, weight_pct: int, price: float, sl_pips: float) -> float:
    risk_dollars = equity * (TOTAL_RISK_PERCENT / 100.0) * (weight_pct / 100.0)
    lots = risk_dollars / (sl_pips * pip_value_per_lot(price))
    lots = min(lots, MAX_LOTS_PER_TRADE)
    return max(round(lots, 2), 0.01)


def load_training_data() -> pd.DataFrame:
    """Real offline Renko OHLC history + CCI(14) computed in-process +
    RC(RC_PROXY_PERIOD) + Jerk(5), aligned onto the Renko series the same
    way every other real-data backtest in this project does it."""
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


class QuotaEnvV2:
    """Mirrors ZeusAI.mq4's CURRENT entry/exit architecture, parametrized
    by which SL/TP profile the agent picks per signal. One row = one
    closed Renko brick = one potential decision point, same convention
    every backtest in this project uses."""

    def __init__(self, df: pd.DataFrame, starting_balance: float = 1000.0, spread_pips: float = 1.0):
        self.df = df.reset_index(drop=True)
        self.starting_balance = starting_balance
        self.spread_pips = spread_pips

    def reset(self):
        self.i = 0
        self.equity = self.starting_balance
        self.slots: list[dict | None] = [None, None, None, None]
        self.t1_was_open = False
        self.breakeven_triggered = False
        self.cci_armed_for_exit = False
        self.cci_latch = 0          # mirrors CCILatchedDir
        self.blocked_dir = 0        # mirrors BlockedDir
        self.trade_log: list[dict] = []
        self.equity_history: list[tuple] = [(self.df.iloc[0]["timestamp"], self.equity)]
        obs, done, _ = self._advance_to_next_decision()
        self._done_immediately = done
        return obs

    # --- direction readers, mirroring ZeusAI.mq4 exactly ---

    def _update_cci_latch(self, cci: float) -> int:
        """Mirrors CCI_Dir(): latches +1 the moment cci<=BUY, -1 the
        moment cci>=SELL, holds through the neutral zone in between."""
        if pd.isna(cci):
            return self.cci_latch
        if cci <= CCI_BUY_THRESHOLD and self.cci_latch != 1:
            self.cci_latch = 1
        elif cci >= CCI_SELL_THRESHOLD and self.cci_latch != -1:
            self.cci_latch = -1
        return self.cci_latch

    @staticmethod
    def _cci_live_dir(cci: float) -> int:
        """Mirrors CCI_LiveDir(): instantaneous, non-latching, used only
        by the T4 reversal exit."""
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
        """Feature order matches AI_Decide() exactly: [rc, jerk, pace,
        logEq, inPos]."""
        trailing_ret = self._trailing_30d_return(row["timestamp"])
        pace = trailing_ret - QUOTA_TARGET
        log_eq = np.log(max(self.equity, 1.0) / self.starting_balance)
        in_pos = 1.0 if any(s is not None for s in self.slots) else 0.0
        return np.array([rc_now, jerk_now, pace, log_eq, in_pos], dtype=np.float32)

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

    def _manage_open_legs(self, row) -> float:
        close = float(row["close"])
        ts = row["timestamp"]
        brick_dir = 1 if close > float(row["open"]) else -1
        cci_now_latched = self._update_cci_latch(row["cci_value"])
        pnl_this_bar = 0.0

        # 1. Virtual SL (price-level simplification -- see module docstring)
        for idx, leg in enumerate(self.slots):
            if leg is None:
                continue
            hit = (leg["direction"] == 1 and close <= leg["stop"]) or (leg["direction"] == -1 and close >= leg["stop"])
            if hit:
                pnl_this_bar += self._close_leg(leg, close, ts, "stop")
                self.slots[idx] = None

        # 2. Breakeven once T1 is gone (either way)
        if self.t1_was_open and not self.breakeven_triggered:
            if not any(s is not None and s["label"] == "T1" for s in self.slots):
                for leg in self.slots:
                    if leg is not None:
                        leg["stop"] = leg["entry_price"]
                self.breakeven_triggered = True
                self.t1_was_open = False

        # 3. Virtual TP (T1-T3 only -- T4 has no target, matches tp=None)
        for idx, leg in enumerate(self.slots):
            if leg is None or leg["target"] is None:
                continue
            hit = (leg["direction"] == 1 and close >= leg["target"]) or (leg["direction"] == -1 and close <= leg["target"])
            if hit:
                pnl_this_bar += self._close_leg(leg, close, ts, "target")
                self.slots[idx] = None

        # 4. CCI ARM/TRIGGER + BRICK EXIT -- batch close of every leg still
        # open, mirroring ZeusAI.mq4's exact two-crossing mechanic exactly
        # (armed on the first cross to the opposite side, closes on the
        # return cross confirmed by a reversal brick).
        open_dir = next((leg["direction"] for leg in self.slots if leg is not None), 0)
        if open_dir != 0 and cci_now_latched != 0:
            if not self.cci_armed_for_exit:
                if cci_now_latched == -open_dir:
                    self.cci_armed_for_exit = True
            elif cci_now_latched == open_dir and brick_dir == -open_dir:
                for idx, leg in enumerate(self.slots):
                    if leg is not None:
                        pnl_this_bar += self._close_leg(leg, close, ts, "cci_arm_trigger")
                        self.slots[idx] = None
                self.cci_armed_for_exit = False
                self.blocked_dir = open_dir  # only this exit blocks same-dir re-entry, per the live EA

        # 5. T4 RC+CCI(live)+brick reversal exit -- T4 alone, if it's the
        # only leg left (or still open) and RC/live-CCI/brick are ALL
        # against T4's direction.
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
        """Mirrors the ENTRY CHECK block exactly: CCI (latched) + brick +
        RC(RC_PROXY_PERIOD) three-way agreement, Jerk gate. BlockedDir
        vetoes a same-direction re-entry right after a CCI arm/trigger
        exit, same as the live EA."""
        close, open_ = float(row["close"]), float(row["open"])
        brick_dir = 1 if close > open_ else -1
        cci_dir = self.cci_latch  # already updated this bar by _manage_open_legs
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
        self.blocked_dir = 0  # cleared the instant any new batch opens, same as OpenAll() in the live EA

    def _advance_to_next_decision(self):
        pnl_accum = 0.0
        while self.i < len(self.df):
            row = self.df.iloc[self.i]
            pnl_accum += self._manage_open_legs(row)
            self.equity_history.append((row["timestamp"], self.equity))

            flat = all(s is None for s in self.slots)
            if flat:
                entry_dir = self._entry_dir_at(row)
                if entry_dir != 0:
                    self._pending_entry_dir = entry_dir
                    rc_now = self._rc_dir(row["rc_value"])
                    jerk_now = row["jerk_value"] if not pd.isna(row["jerk_value"]) else 0.0
                    return self._obs(row, rc_now, jerk_now), False, pnl_accum
            self.i += 1
        return None, True, pnl_accum

    def step(self, action: int):
        """action 0 = skip. actions 1..N_SETTINGS_ACTIONS = take, using
        decode_action(action)'s (sl_pips, tp_profile) -- sized so total
        risk is still exactly 3%, whichever combination."""
        row = self.df.iloc[self.i]
        trailing_ret = self._trailing_30d_return(row["timestamp"])
        behind_pace = max(0.0, QUOTA_TARGET - trailing_ret)

        settings = decode_action(action)
        if settings is not None:
            sl_pips, tp_pips_list = settings
            equity_before = self.equity
            self._open_trade(row, self._pending_entry_dir, sl_pips, tp_pips_list)
            self.i += 1
            obs, done, pnl_accum = self._advance_to_next_decision()
            reward = pnl_accum / equity_before if equity_before > 0 else 0.0
        else:
            self.i += 1
            obs, done, pnl_accum = self._advance_to_next_decision()
            equity_ref = self.equity if self.equity > 0 else 1.0
            reward = (pnl_accum / equity_ref) - SKIP_PENALTY_ALPHA * behind_pace

        return obs, reward, done, {"equity": self.equity, "trade_log": self.trade_log}
