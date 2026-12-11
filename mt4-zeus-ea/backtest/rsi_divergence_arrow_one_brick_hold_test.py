#!/usr/bin/env python3
"""
rsi_divergence_arrow_one_brick_hold_test.py

Tests the specific claim: "if I enter on the brick the RSI_Divergence.mq4
arrow appears on and hold for exactly one more brick, it wins 100% of the
time." Ports the indicator's own swing-detection + divergence-comparison
logic (OnCalculate in RSI_Divergence.mq4) onto the standard ~3.2yr
synthetic Renko dataset, generates the actual Bull/Bear/HiddenBull/
HiddenBear arrows under its DEFAULT inputs, then simulates: enter in the
arrow's direction at the close of the confirmation brick, hold exactly
one more brick, exit at that next brick's close. Reports trade count and
win rate per arrow type.

Renko bricks here are wickless (high=max(open,close), low=min(open,close))
per renko_generator.py, so the indicator's High[]/Low[]-based swing-size
filter is approximated using close prices over the same forward window
the .mq4 uses (GetSwingHighSize/GetSwingLowSize) -- the only place this
port isn't 1:1 with real wick data. Continuation bricks move by exactly
1x BRICK_SIZE_PIPS; reversal bricks move by 2x (renko_generator.py's
documented rule), which is the structural reason a literal 1-brick hold
is NOT guaranteed to win: the very next brick can itself be a reversal.
"""
import sys
from pathlib import Path

import numpy as np
import pandas as pd

sys.path.insert(0, str(Path(__file__).parent))
from data_ingestion import load_time_series
from renko_generator import generate_renko_bricks, BRICK_SIZE_PIPS, PIP_SIZE_USDJPY, DECIMALS
from rsi_generator import compute_rsi

RAW_DIR = Path(__file__).parent / "data" / "raw"

# Indicator defaults
RSI_PERIOD = 14
MIN_SWING_BRICKS = 2
LOOKBACK_SWINGS = 5
USE_TREND_FILTER = True
TREND_MA_PERIOD = 50
USE_RSI_DELTA_FILTER = True
MIN_RSI_DELTA = 3.0
USE_DISTANCE_FILTER = True
MAX_SWING_DISTANCE = 30
USE_SWING_SIZE_FILTER = True
MIN_SWING_PIPS = 40.0
REQUIRE_OBOS = False
RSI_OB = 70.0
RSI_OS = 30.0


def find_swings(brick_dir: np.ndarray, close: np.ndarray):
    """Returns two lists of (confirmation_idx, peak_idx) for swing highs
    and swing lows, ascending-chronological indices, mirroring
    IsRenkoSwingHigh/IsRenkoSwingLow (MinSwingBricks consecutive bricks
    the OTHER way, immediately followed by one reversal brick)."""
    n = len(brick_dir)
    highs, lows = [], []
    for p in range(1, n):
        if brick_dir[p] == -1 and brick_dir[p - 1] == 1:
            run_start = p - 1
            while run_start - 1 >= 0 and brick_dir[run_start - 1] == 1:
                run_start -= 1
            run_len = (p - 1) - run_start + 1
            if run_len >= MIN_SWING_BRICKS:
                highs.append((p, p - 1))
        elif brick_dir[p] == 1 and brick_dir[p - 1] == -1:
            run_start = p - 1
            while run_start - 1 >= 0 and brick_dir[run_start - 1] == -1:
                run_start -= 1
            run_len = (p - 1) - run_start + 1
            if run_len >= MIN_SWING_BRICKS:
                lows.append((p, p - 1))
    return highs, lows


def swing_size_pips(close: np.ndarray, peak_idx: int, is_high: bool) -> float:
    window = close[peak_idx: peak_idx + MIN_SWING_BRICKS * 2]
    if len(window) == 0:
        return 0.0
    if is_high:
        return (close[peak_idx] - window.min()) / PIP_SIZE_USDJPY
    return (window.max() - close[peak_idx]) / PIP_SIZE_USDJPY


def detect_arrows(df: pd.DataFrame) -> list[dict]:
    close = df["close"].to_numpy(dtype=float)
    open_ = df["open"].to_numpy(dtype=float)
    brick_dir = np.where(close > open_, 1, -1)
    rsi = df["rsi_value"].to_numpy(dtype=float)
    ema = df["close"].ewm(span=TREND_MA_PERIOD, adjust=False).mean().to_numpy()

    swing_highs, swing_lows = find_swings(brick_dir, close)
    arrows = []

    for n_idx, (conf_idx, peak_idx) in enumerate(swing_highs):
        if np.isnan(rsi[peak_idx]):
            continue
        if USE_SWING_SIZE_FILTER and swing_size_pips(close, peak_idx, True) < MIN_SWING_PIPS:
            continue
        price_now, rsi_now = close[peak_idx], rsi[peak_idx]
        for back in range(1, LOOKBACK_SWINGS + 1):
            prev_n = n_idx - back
            if prev_n < 0:
                break
            prev_conf, prev_peak = swing_highs[prev_n]
            if USE_DISTANCE_FILTER and (peak_idx - prev_peak) > MAX_SWING_DISTANCE:
                break
            if np.isnan(rsi[prev_peak]):
                continue
            price_prev, rsi_prev = close[prev_peak], rsi[prev_peak]
            if USE_RSI_DELTA_FILTER and abs(rsi_now - rsi_prev) < MIN_RSI_DELTA:
                continue
            if price_now > price_prev and rsi_now < rsi_prev:
                if REQUIRE_OBOS and not (rsi_now >= RSI_OB or rsi_prev >= RSI_OB):
                    continue
                if USE_TREND_FILTER and close[peak_idx] < ema[peak_idx]:
                    continue
                arrows.append({"confirmation_idx": conf_idx, "type": "bear_div", "direction": -1})
                break
            if price_now < price_prev and rsi_now > rsi_prev:
                if USE_TREND_FILTER and close[peak_idx] > ema[peak_idx]:
                    continue
                arrows.append({"confirmation_idx": conf_idx, "type": "hidden_bear", "direction": -1})
                break

    for n_idx, (conf_idx, peak_idx) in enumerate(swing_lows):
        if np.isnan(rsi[peak_idx]):
            continue
        if USE_SWING_SIZE_FILTER and swing_size_pips(close, peak_idx, False) < MIN_SWING_PIPS:
            continue
        price_now, rsi_now = close[peak_idx], rsi[peak_idx]
        for back in range(1, LOOKBACK_SWINGS + 1):
            prev_n = n_idx - back
            if prev_n < 0:
                break
            prev_conf, prev_peak = swing_lows[prev_n]
            if USE_DISTANCE_FILTER and (peak_idx - prev_peak) > MAX_SWING_DISTANCE:
                break
            if np.isnan(rsi[prev_peak]):
                continue
            price_prev, rsi_prev = close[prev_peak], rsi[prev_peak]
            if USE_RSI_DELTA_FILTER and abs(rsi_now - rsi_prev) < MIN_RSI_DELTA:
                continue
            if price_now < price_prev and rsi_now > rsi_prev:
                if REQUIRE_OBOS and not (rsi_now <= RSI_OS or rsi_prev <= RSI_OS):
                    continue
                if USE_TREND_FILTER and close[peak_idx] > ema[peak_idx]:
                    continue
                arrows.append({"confirmation_idx": conf_idx, "type": "bull_div", "direction": 1})
                break
            if price_now > price_prev and rsi_now < rsi_prev:
                if USE_TREND_FILTER and close[peak_idx] < ema[peak_idx]:
                    continue
                arrows.append({"confirmation_idx": conf_idx, "type": "hidden_bull", "direction": 1})
                break

    return arrows


def simulate_one_brick_hold(df: pd.DataFrame, arrows: list[dict]) -> dict:
    close = df["close"].to_numpy(dtype=float)
    n = len(close)
    by_type: dict[str, list[bool]] = {}
    for a in arrows:
        i = a["confirmation_idx"]
        if i + 1 >= n:
            continue
        entry = close[i]
        exit_ = close[i + 1]
        win = (exit_ > entry) if a["direction"] == 1 else (exit_ < entry)
        by_type.setdefault(a["type"], []).append(win)
    return by_type


if __name__ == "__main__":
    print("Building dataset (standard ~3.2-year USDJPY_M1.csv, synthetic Renko)...")
    raw = load_time_series(RAW_DIR / "USDJPY_M1.csv")
    brick_size = BRICK_SIZE_PIPS * PIP_SIZE_USDJPY
    renko = generate_renko_bricks(raw, brick_size, decimals=DECIMALS)
    renko = compute_rsi(renko, period=RSI_PERIOD)
    print(f"bricks: {len(renko)}\n")

    arrows = detect_arrows(renko)
    counts = {}
    for a in arrows:
        counts[a["type"]] = counts.get(a["type"], 0) + 1
    print("Arrows fired (default indicator settings):")
    for t, c in counts.items():
        print(f"  {t}: {c}")

    results = simulate_one_brick_hold(renko, arrows)
    print("\nEnter on the arrow's confirmation brick, hold EXACTLY ONE more brick, exit:")
    total_trades = 0
    total_wins = 0
    for t, wins in results.items():
        n_t = len(wins)
        w_t = sum(wins)
        wr = w_t / n_t * 100 if n_t else float("nan")
        print(f"  {t:12s}: trades={n_t:4d}  wins={w_t:4d}  losses={n_t - w_t:4d}  win_rate={wr:.1f}%")
        total_trades += n_t
        total_wins += w_t
    overall_wr = total_wins / total_trades * 100 if total_trades else float("nan")
    print(f"\n  ALL ARROWS COMBINED: trades={total_trades}  wins={total_wins}  win_rate={overall_wr:.1f}%")
