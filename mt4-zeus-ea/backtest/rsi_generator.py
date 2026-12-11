#!/usr/bin/env python3
"""
rsi_generator.py

Direct Python port of the uploaded RSI.mq4 (MetaQuotes' stock RSI,
Wilder's smoothing): first value is a simple average of gains/losses
over the period, every value after that uses the recursive
((prev*(period-1) + gain_or_loss) / period) smoothing, same as the
.mq4 source. Computed directly on the Renko series' own close price,
no MT4 dump needed (open-source/standard formula, same approach as
cci_generator.py).

Operates on ascending-chronological rows (oldest first), same
convention as every other generator in this project.
"""
from __future__ import annotations

import numpy as np
import pandas as pd

RSI_PERIOD = 14


def compute_rsi(df: pd.DataFrame, period: int = RSI_PERIOD) -> pd.DataFrame:
    close = df["close"].to_numpy(dtype=float)
    n = len(close)

    rsi = np.full(n, np.nan)
    pos = np.zeros(n)
    neg = np.zeros(n)

    if n > period:
        sump = 0.0
        sumn = 0.0
        for i in range(1, period + 1):
            diff = close[i] - close[i - 1]
            if diff > 0:
                sump += diff
            else:
                sumn -= diff
        pos[period] = sump / period
        neg[period] = sumn / period
        if neg[period] != 0.0:
            rsi[period] = 100.0 - (100.0 / (1.0 + pos[period] / neg[period]))
        else:
            rsi[period] = 100.0 if pos[period] != 0.0 else 50.0

        for i in range(period + 1, n):
            diff = close[i] - close[i - 1]
            gain = diff if diff > 0.0 else 0.0
            loss = -diff if diff < 0.0 else 0.0
            pos[i] = (pos[i - 1] * (period - 1) + gain) / period
            neg[i] = (neg[i - 1] * (period - 1) + loss) / period
            if neg[i] != 0.0:
                rsi[i] = 100.0 - 100.0 / (1 + pos[i] / neg[i])
            else:
                rsi[i] = 100.0 if pos[i] != 0.0 else 50.0

    out = df.copy()
    out["rsi_value"] = rsi
    return out


def rsi_allows_direction(direction: int, rsi_value) -> bool:
    """A GATE, not a direction source -- same contract as
    cci_allows_direction(). Per the requested test: RSI < 50 permits a
    BUY, RSI > 50 permits a SELL. RSI == 50 permits neither."""
    if pd.isna(rsi_value):
        return False
    if direction == 1:
        return rsi_value < 50
    if direction == -1:
        return rsi_value > 50
    return False


def rsi_allows_direction_inverted(direction: int, rsi_value) -> bool:
    """Inverted gate, per follow-up request: RSI > 50 permits a BUY,
    RSI < 50 permits a SELL -- the mirror of rsi_allows_direction()."""
    if pd.isna(rsi_value):
        return False
    if direction == 1:
        return rsi_value > 50
    if direction == -1:
        return rsi_value < 50
    return False
