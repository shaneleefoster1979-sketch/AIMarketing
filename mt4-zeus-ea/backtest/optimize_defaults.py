#!/usr/bin/env python3
"""
optimize_defaults.py

Grid search over ZeusAI.mq4's rule-based settings, scored for a STABLE
equity curve (drawdown-adjusted), not raw profit -- the user's complaint
was specifically that the current curve "looks horrible" (volatile /
deep drawdowns), not that it's unprofitable. This is a parameter sweep
over the EXACT current entry/exit architecture (CCI latch + optional
soft-relatch + brick + RC agreement + Jerk gate, CCI arm/trigger+brick
exit, T4's RC+CCI(live)+brick reversal exit, breakeven after T1) --
no DQN, no per-trade learned decisions, just "which fixed defaults
produce the smoothest real equity curve."

Swept:
  - SL/TP scale (0.5x-2.0x the user's current 40/40/80/120-pip ladder,
    ratio preserved)
  - CCI threshold magnitude (60/80/100/120, i.e. +-that value)
  - RC_Period, restricted to periods actually captured in this project's
    multi-period dump (96/86/76/66/56/46/36/26/16/8/6 -- 14 itself was
    never dumped, see quota_environment_v2.py's docstring)
  - UseCCISoftRelatch on/off

Scored on DEV by a Calmar-like ratio (equity growth multiple per % of
max drawdown) among candidates with a minimum trade count and net
profit, so a near-zero-trade "flat line" can't win by default. The
top candidates are then re-run on the untouched LOCKBOX split to check
the result isn't just dev-overfit before anything gets recommended.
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
from rc96_wick_direction_test import max_drawdown

RAW_DIR = Path(__file__).parent / "data" / "raw"
RENKO_FILE = RAW_DIR / "renko_ohlc_history.csv"
RC_MULTI_PERIOD_FILE = RAW_DIR / "rc_history_multiperiod.csv"
JERK_MULTI_PERIOD_FILE = RAW_DIR / "jerk_history_multiperiod.csv"

CCI_PERIOD = 14
PIP_SIZE_USDJPY = 0.01
CONTRACT_SIZE = 100_000
TOTAL_RISK_PERCENT = 3.0
MAX_LOTS_PER_TRADE = 50.0
ZEUS_WEIGHTS = [20, 25, 25, 30]
STARTING_BALANCE = 1000.0
SPREAD_PIPS = 1.0

BASE_SL_PIPS = 40.0
BASE_TP_PIPS = [40.0, 80.0, 120.0, None]

AVAILABLE_RC_PERIODS = [96, 86, 76, 66, 56, 46, 36, 26, 16, 8]  # periods in rc_history_multiperiod.csv (period 6 lives only in the separate _p6 dump, skipped for a single consistent source)
SL_SCALE_GRID = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]
CCI_THRESHOLD_GRID = [60.0, 80.0, 100.0, 120.0]
SOFT_RELATCH_GRID = [True, False]

MIN_TRADES_DEV = 30


def pip_value_per_lot(price: float) -> float:
    return PIP_SIZE_USDJPY * CONTRACT_SIZE / price


def get_lot_size(equity: float, weight_pct: int, price: float, sl_pips: float) -> float:
    risk_dollars = equity * (TOTAL_RISK_PERCENT / 100.0) * (weight_pct / 100.0)
    lots = risk_dollars / (sl_pips * pip_value_per_lot(price))
    lots = min(lots, MAX_LOTS_PER_TRADE)
    return max(round(lots, 2), 0.01)


def load_base_frame() -> pd.DataFrame:
    """Real Renko OHLC + CCI(14) + Jerk(5), WITHOUT an RC column -- RC is
    attached per-candidate from the precomputed per-period table below."""
    renko = load_real_renko(RENKO_FILE)
    renko = compute_cci(renko, period=CCI_PERIOD)

    jerk5 = load_period_col(JERK_MULTI_PERIOD_FILE, "jerk_p5")
    left = renko.sort_values("timestamp", kind="stable").reset_index(drop=True)
    right = jerk5.sort_values("timestamp", kind="stable").reset_index(drop=True)
    renko = pd.merge_asof(left, right, on="timestamp", direction="backward")
    return renko


def precompute_rc_periods(base: pd.DataFrame) -> dict[int, np.ndarray]:
    dump = load_multiperiod_dump(RC_MULTI_PERIOD_FILE)
    base_sorted = base.sort_values("timestamp", kind="stable").reset_index(drop=True)
    out = {}
    for period in AVAILABLE_RC_PERIODS:
        aligned = align_rc_period(base_sorted, dump, period)
        out[period] = aligned["rc_value"].to_numpy(dtype=float)
    return out


def run_backtest(close, open_, cci, jerk, rc, sl_pips, tp_pips_list, cci_buy_thr, cci_sell_thr, soft_relatch):
    n = len(close)
    equity = STARTING_BALANCE
    slots = [None, None, None, None]
    t1_was_open = False
    breakeven_triggered = False
    cci_armed_for_exit = False
    cci_latch = 0
    blocked_dir = 0
    trade_log = []
    equity_curve = [equity]

    for i in range(n):
        c = close[i]
        o = open_[i]
        brick_dir = 1 if c > o else -1
        cci_v = cci[i]
        rc_v = rc[i]
        jerk_v = jerk[i]
        rc_dir = 0 if np.isnan(rc_v) else (1 if rc_v > 0 else (-1 if rc_v < 0 else 0))
        jerk_dir = 0 if np.isnan(jerk_v) else (1 if jerk_v > 0 else (-1 if jerk_v < 0 else 0))

        # CCI latch update
        if not np.isnan(cci_v):
            if cci_v <= cci_buy_thr and cci_latch != 1:
                cci_latch = 1
            elif cci_v >= cci_sell_thr and cci_latch != -1:
                cci_latch = -1
            # soft relatch
            if soft_relatch and brick_dir == rc_dir and rc_dir != 0:
                cci_sign = 1 if cci_v > 0 else (-1 if cci_v < 0 else 0)
                if cci_sign == brick_dir and cci_latch != brick_dir:
                    cci_latch = brick_dir
        cci_dir_latched = cci_latch
        cci_dir_live = 0
        if not np.isnan(cci_v):
            if cci_v <= cci_buy_thr:
                cci_dir_live = 1
            elif cci_v >= cci_sell_thr:
                cci_dir_live = -1

        # 1. SL
        for idx, leg in enumerate(slots):
            if leg is None:
                continue
            hit = (leg["dir"] == 1 and c <= leg["stop"]) or (leg["dir"] == -1 and c >= leg["stop"])
            if hit:
                pips = (c - leg["entry"]) * leg["dir"] / PIP_SIZE_USDJPY - SPREAD_PIPS
                pnl = pips * pip_value_per_lot(leg["entry"]) * leg["lots"]
                equity += pnl
                trade_log.append(pnl)
                slots[idx] = None

        # 2. breakeven
        if t1_was_open and not breakeven_triggered:
            if not any(s is not None and s["label"] == "T1" for s in slots):
                for s in slots:
                    if s is not None:
                        s["stop"] = s["entry"]
                breakeven_triggered = True
                t1_was_open = False

        # 3. TP
        for idx, leg in enumerate(slots):
            if leg is None or leg["target"] is None:
                continue
            hit = (leg["dir"] == 1 and c >= leg["target"]) or (leg["dir"] == -1 and c <= leg["target"])
            if hit:
                pips = (c - leg["entry"]) * leg["dir"] / PIP_SIZE_USDJPY - SPREAD_PIPS
                pnl = pips * pip_value_per_lot(leg["entry"]) * leg["lots"]
                equity += pnl
                trade_log.append(pnl)
                slots[idx] = None

        # 4. CCI arm/trigger + brick batch exit
        open_dir = next((s["dir"] for s in slots if s is not None), 0)
        if open_dir != 0 and cci_dir_latched != 0:
            if not cci_armed_for_exit:
                if cci_dir_latched == -open_dir:
                    cci_armed_for_exit = True
            elif cci_dir_latched == open_dir and brick_dir == -open_dir:
                for idx, leg in enumerate(slots):
                    if leg is not None:
                        pips = (c - leg["entry"]) * leg["dir"] / PIP_SIZE_USDJPY - SPREAD_PIPS
                        pnl = pips * pip_value_per_lot(leg["entry"]) * leg["lots"]
                        equity += pnl
                        trade_log.append(pnl)
                        slots[idx] = None
                cci_armed_for_exit = False
                blocked_dir = open_dir

        # 5. T4 RC+CCI(live)+brick reversal
        for idx, leg in enumerate(slots):
            if leg is None or leg["label"] != "T4":
                continue
            t4_flip = (rc_dir == -leg["dir"]) and (cci_dir_live == -leg["dir"]) and (brick_dir == -leg["dir"])
            if t4_flip:
                pips = (c - leg["entry"]) * leg["dir"] / PIP_SIZE_USDJPY - SPREAD_PIPS
                pnl = pips * pip_value_per_lot(leg["entry"]) * leg["lots"]
                equity += pnl
                trade_log.append(pnl)
                slots[idx] = None

        if all(s is None for s in slots):
            breakeven_triggered = False
            t1_was_open = False
            cci_armed_for_exit = False

        equity_curve.append(equity)

        # 6. entry
        if all(s is None for s in slots):
            entry_dir = 0
            if cci_dir_latched != 0 and cci_dir_latched == brick_dir and cci_dir_latched == rc_dir:
                entry_dir = cci_dir_latched
            if entry_dir != 0 and jerk_dir != entry_dir:
                entry_dir = 0
            if entry_dir != 0 and entry_dir == blocked_dir:
                entry_dir = 0
            if entry_dir != 0:
                for idx, (weight, tp_pips) in enumerate(zip(ZEUS_WEIGHTS, tp_pips_list)):
                    lots = get_lot_size(equity, weight, c, sl_pips)
                    stop = c - entry_dir * sl_pips * PIP_SIZE_USDJPY
                    target = (c + entry_dir * tp_pips * PIP_SIZE_USDJPY) if tp_pips is not None else None
                    slots[idx] = {"label": f"T{idx+1}", "dir": entry_dir, "entry": c, "lots": lots,
                                  "stop": stop, "target": target}
                t1_was_open = True
                breakeven_triggered = False
                blocked_dir = 0

    wins = sum(1 for p in trade_log if p > 0)
    dd_pct, dd_dollars, _, _ = max_drawdown([(None, e) for e in equity_curve])
    return {
        "trades": len(trade_log), "win_rate": wins / len(trade_log) * 100 if trade_log else float("nan"),
        "ending_equity": equity, "max_dd_pct": dd_pct, "max_dd_dollars": dd_dollars,
    }


def calmar_score(result: dict) -> float:
    growth_multiple = result["ending_equity"] / STARTING_BALANCE
    return growth_multiple / max(result["max_dd_pct"], 1.0)


if __name__ == "__main__":
    print("Loading real 27-year offline Renko history + CCI(14) + Jerk(5)...")
    base = load_base_frame()
    print("Precomputing all available RC periods...")
    rc_by_period = precompute_rc_periods(base)

    # usable mask: needs cci + jerk always; RC NaN rows are fine (that
    # candidate's rc_dir() just reads 0 there, same as live EA's EMPTY_VALUE handling)
    usable_mask = base["cci_value"].notna() & base["jerk_value"].notna()
    base = base[usable_mask].reset_index(drop=True)
    for period in rc_by_period:
        rc_by_period[period] = rc_by_period[period][usable_mask.to_numpy()]

    n = len(base)
    split = int(n * 0.85)
    print(f"usable: {n} bricks | dev: {split} | lockbox: {n - split}\n")

    close = base["close"].to_numpy(dtype=float)
    open_ = base["open"].to_numpy(dtype=float)
    cci = base["cci_value"].to_numpy(dtype=float)
    jerk = base["jerk_value"].to_numpy(dtype=float)

    close_dev, open_dev, cci_dev, jerk_dev = close[:split], open_[:split], cci[:split], jerk[:split]
    close_lb, open_lb, cci_lb, jerk_lb = close[split:], open_[split:], cci[split:], jerk[split:]

    combos = [(sl, cci_t, rc_p, sr)
              for sl in SL_SCALE_GRID
              for cci_t in CCI_THRESHOLD_GRID
              for rc_p in AVAILABLE_RC_PERIODS
              for sr in SOFT_RELATCH_GRID]
    print(f"Grid size: {len(combos)} combinations -- running on DEV...\n")

    results = []
    for k, (sl_scale, cci_thr, rc_p, sr) in enumerate(combos):
        sl_pips = BASE_SL_PIPS * sl_scale
        tp_pips_list = [p * sl_scale if p is not None else None for p in BASE_TP_PIPS]
        rc_dev = rc_by_period[rc_p][:split]
        r = run_backtest(close_dev, open_dev, cci_dev, jerk_dev, rc_dev,
                          sl_pips, tp_pips_list, -cci_thr, cci_thr, sr)
        r.update({"sl_scale": sl_scale, "cci_thr": cci_thr, "rc_period": rc_p, "soft_relatch": sr})
        results.append(r)
        if (k + 1) % 50 == 0:
            print(f"  {k+1}/{len(combos)} combos done...")

    qualified = [r for r in results if r["trades"] >= MIN_TRADES_DEV and r["ending_equity"] > STARTING_BALANCE]
    qualified.sort(key=calmar_score, reverse=True)

    print(f"\n{len(qualified)}/{len(results)} candidates qualify (>= {MIN_TRADES_DEV} trades, net profitable) on DEV.\n")
    print("=== TOP 10 by DEV stability (Calmar-like: growth multiple / maxDD%) ===")
    header = f"{'SLx':>5} {'CCI':>5} {'RC':>4} {'SoftRL':>7} {'Trades':>7} {'WR%':>6} {'Ending':>14} {'MaxDD%':>8} {'Score':>8}"
    print(header)
    print("-" * len(header))
    top10 = qualified[:10]
    for r in top10:
        print(f"{r['sl_scale']:>5.2f} {r['cci_thr']:>5.0f} {r['rc_period']:>4d} {str(r['soft_relatch']):>7} "
              f"{r['trades']:>7d} {r['win_rate']:>6.1f} ${r['ending_equity']:>12,.2f} "
              f"{r['max_dd_pct']:>7.1f}% {calmar_score(r):>8.3f}")

    # Baseline for comparison: today's exact live defaults (SL scale 1.0,
    # CCI +-100, RC period -- closest available to 14 is 16, soft relatch on)
    baseline_dev = run_backtest(close_dev, open_dev, cci_dev, jerk_dev, rc_by_period[16][:split],
                                 BASE_SL_PIPS, BASE_TP_PIPS, -100.0, 100.0, True)
    print(f"\nBaseline (today's defaults, RC(16)-as-proxy, soft relatch on) on DEV:")
    print(f"  trades={baseline_dev['trades']} wr={baseline_dev['win_rate']:.1f}% "
          f"ending=${baseline_dev['ending_equity']:,.2f} maxDD=-{baseline_dev['max_dd_pct']:.1f}% "
          f"score={calmar_score(baseline_dev):.3f}")

    print("\n=== Re-running top 10 DEV candidates on the untouched LOCKBOX split ===")
    lb_header = f"{'SLx':>5} {'CCI':>5} {'RC':>4} {'SoftRL':>7} {'Trades':>7} {'WR%':>6} {'Ending':>14} {'MaxDD%':>8} {'Score':>8}"
    print(lb_header)
    print("-" * len(lb_header))
    for r in top10:
        rc_lb = rc_by_period[r["rc_period"]][split:]
        sl_pips = BASE_SL_PIPS * r["sl_scale"]
        tp_pips_list = [p * r["sl_scale"] if p is not None else None for p in BASE_TP_PIPS]
        lb = run_backtest(close_lb, open_lb, cci_lb, jerk_lb, rc_lb,
                           sl_pips, tp_pips_list, -r["cci_thr"], r["cci_thr"], r["soft_relatch"])
        print(f"{r['sl_scale']:>5.2f} {r['cci_thr']:>5.0f} {r['rc_period']:>4d} {str(r['soft_relatch']):>7} "
              f"{lb['trades']:>7d} {lb['win_rate']:>6.1f} ${lb['ending_equity']:>12,.2f} "
              f"{lb['max_dd_pct']:>7.1f}% {calmar_score(lb):>8.3f}")

    baseline_lb = run_backtest(close_lb, open_lb, cci_lb, jerk_lb, rc_by_period[16][split:],
                                BASE_SL_PIPS, BASE_TP_PIPS, -100.0, 100.0, True)
    print(f"\nBaseline on LOCKBOX: trades={baseline_lb['trades']} wr={baseline_lb['win_rate']:.1f}% "
          f"ending=${baseline_lb['ending_equity']:,.2f} maxDD=-{baseline_lb['max_dd_pct']:.1f}% "
          f"score={calmar_score(baseline_lb):.3f}")
