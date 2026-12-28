#!/usr/bin/env python3
"""
ema_generator.py

Standard Exponential Moving Average, matching MT4's native iMA(...,
MODE_EMA) exactly: the first value (at the bar where `period` bars of
history first become available) is seeded as a plain SMA of the first
`period` prices, then every subsequent bar applies EMA[i] = EMA[i-1] +
alpha*(price[i]-EMA[i-1]), alpha = 2/(period+1). This is the universal,
textbook EMA formula (unlike ATR, where MT4's native indicator turned
out to be a quiet exception to "textbook" behavior) -- computed
directly on the Renko series' own close prices, no MT4 dump needed.

ema_dist is a continuous, signed distance of price from its own EMA,
normalized by price itself (not by a volatility measure, since EMA has
no natural "band width" the way Bollinger does) -- 0.0 = price sitting
exactly on the EMA, positive = price above (uptrend lean), negative =
price below (downtrend lean). Same normalized-distance convention as
h4_dist/bb_position elsewhere in this project.

Operates on ascending-chronological rows (oldest first), same
convention as every other generator in this project.
"""
from __future__ import annotations

import numpy as np
import pandas as pd

EMA_PERIOD = 20


def compute_ema(df: pd.DataFrame, period: int = EMA_PERIOD) -> pd.DataFrame:
    close = df["close"].to_numpy(dtype=float)
    n = len(close)

    ema = np.full(n, np.nan)
    ema_dist = np.full(n, np.nan)
    alpha = 2.0 / (period + 1.0)

    if n >= period:
        ema[period - 1] = close[:period].mean()
        for i in range(period, n):
            ema[i] = ema[i - 1] + alpha * (close[i] - ema[i - 1])

    for i in range(period - 1, n):
        ema_dist[i] = 0.0 if ema[i] == 0.0 else (close[i] - ema[i]) / ema[i]

    out = df.copy()
    out["ema_value"] = ema
    out["ema_dist"] = ema_dist
    return out


def ema_dist_bucket(ema_dist: float) -> int:
    """6 buckets, same edge-based convention as bb_bucket()/cci_bucket() --
    edges chosen as round fractions of a typical brick-size-scale move
    (0.20 price units on a ~130-165 USDJPY level is roughly 0.15%, so
    these edges span a few bricks' worth of distance either side)."""
    edges = [-0.004, -0.0015, 0.0, 0.0015, 0.004]
    if pd.isna(ema_dist):
        return -1
    for i, edge in enumerate(edges):
        if ema_dist <= edge:
            return i
    return len(edges)
