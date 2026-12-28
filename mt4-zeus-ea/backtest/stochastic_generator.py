#!/usr/bin/env python3
"""
stochastic_generator.py

Direct Python port of the uploaded Stochastic.mq4 (MetaQuotes' stock
Stochastic Oscillator): %K = 100 * sum(close - lowest_low) / sum(highest_high
- lowest_low) over the Slowing window (the "slow %K", already smoothed --
this is the main/colored line, ExtMainBuffer in the .mq4), %D = simple
moving average of %K over DPeriod (the signal line, ExtSignalBuffer).
Computed directly on the Renko series' own high/low/close, no MT4 dump
needed (open-source/standard formula, same approach as cci_generator.py
and rsi_generator.py). Defaults match the .mq4: K=5, D=3, Slowing=3.

The gate functions below use %K (the main line) as "the Stochastic value"
-- the primary plotted line a trader would mean by "Stochastic".

Operates on ascending-chronological rows (oldest first), same convention
as every other generator in this project.
"""
from __future__ import annotations

import numpy as np
import pandas as pd

K_PERIOD = 5
D_PERIOD = 3
SLOWING = 3


def compute_stochastic(df: pd.DataFrame, k_period: int = K_PERIOD, d_period: int = D_PERIOD,
                        slowing: int = SLOWING) -> pd.DataFrame:
    high = df["high"].to_numpy(dtype=float)
    low = df["low"].to_numpy(dtype=float)
    close = df["close"].to_numpy(dtype=float)
    n = len(close)

    lowest = np.full(n, np.nan)
    highest = np.full(n, np.nan)
    for i in range(k_period - 1, n):
        window_low = low[i - k_period + 1 : i + 1]
        window_high = high[i - k_period + 1 : i + 1]
        lowest[i] = window_low.min()
        highest[i] = window_high.max()

    k_main = np.full(n, np.nan)
    start_k = k_period - 1 + slowing - 1
    for i in range(start_k, n):
        sumlow = 0.0
        sumhigh = 0.0
        for k in range(i - slowing + 1, i + 1):
            sumlow += close[k] - lowest[k]
            sumhigh += highest[k] - lowest[k]
        k_main[i] = 100.0 if sumhigh == 0.0 else sumlow / sumhigh * 100.0

    d_signal = np.full(n, np.nan)
    start_d = start_k + d_period - 1
    for i in range(start_d, n):
        d_signal[i] = k_main[i - d_period + 1 : i + 1].mean()

    out = df.copy()
    out["stoch_k"] = k_main
    out["stoch_d"] = d_signal
    return out


def stoch_allows_direction(direction: int, stoch_k) -> bool:
    """A GATE, not a direction source -- same contract as
    cci_allows_direction()/rsi_allows_direction(). Per the requested test:
    Stochastic %K < 50 permits a BUY, %K > 50 permits a SELL."""
    if pd.isna(stoch_k):
        return False
    if direction == 1:
        return stoch_k < 50
    if direction == -1:
        return stoch_k > 50
    return False


def stoch_allows_direction_inverted(direction: int, stoch_k) -> bool:
    """Inverted gate, per the same request: Stochastic %K > 50 permits a
    BUY, %K < 50 permits a SELL -- the mirror of stoch_allows_direction()."""
    if pd.isna(stoch_k):
        return False
    if direction == 1:
        return stoch_k > 50
    if direction == -1:
        return stoch_k < 50
    return False


def stoch_bucket(stoch_k: float) -> int:
    """4 buckets -- oversold/lower-mid/upper-mid/overbought -- standard
    20/50/80 convention, richer than a single +-1 sign (mirrors
    cci_bucket()'s/bb_bucket()'s edge-based convention)."""
    edges = [20.0, 50.0, 80.0]
    if pd.isna(stoch_k):
        return -1
    for i, edge in enumerate(edges):
        if stoch_k <= edge:
            return i
    return len(edges)
