#!/usr/bin/env python3
"""
bollinger_generator.py

Direct Python port of MetaQuotes' stock Bollinger Bands indicator:
middle band = SMA(close, period), bands = middle +/- deviation *
StdDev(close, period) (population standard deviation, matching MT4's
own iBands()/Bands.mq4 convention -- NOT the sample stddev with a
Bessel correction). Computed directly on the Renko series' own close
prices, no MT4 dump needed (open-source/standard formula, same
approach as cci_generator.py/stochastic_generator.py). Defaults match
the project's established convention (BollingerRSIMeanReversionEA.mq4):
period=20, deviation=2.0.

bb_position is a continuous, signed distance of close from the middle
band, normalized by the band's own half-width (deviation*stddev) --
0.0 = sitting on the middle band, +-1.0 = sitting exactly on the
upper/lower band, beyond +-1.0 = price has pierced a band. Richer
signal for a classifier/state than a binary "inside/outside the
bands" flag.

Operates on ascending-chronological rows (oldest first), same
convention as every other generator in this project.
"""
from __future__ import annotations

import numpy as np
import pandas as pd

BB_PERIOD = 20
BB_DEVIATION = 2.0


def compute_bollinger(df: pd.DataFrame, period: int = BB_PERIOD, deviation: float = BB_DEVIATION) -> pd.DataFrame:
    close = df["close"].to_numpy(dtype=float)
    n = len(close)

    middle = np.full(n, np.nan)
    bb_position = np.full(n, np.nan)

    for i in range(period - 1, n):
        window = close[i - period + 1 : i + 1]
        mov = window.mean()
        # population stddev (ddof=0), matching MT4's iBands()/Bands.mq4 --
        # NOT numpy's default sample stddev.
        stddev = window.std(ddof=0)
        middle[i] = mov
        half_width = deviation * stddev
        bb_position[i] = 0.0 if half_width == 0.0 else (close[i] - mov) / half_width

    out = df.copy()
    out["bb_middle"] = middle
    out["bb_position"] = bb_position
    return out


def bb_bucket(bb_position: float) -> int:
    """6 buckets, richer than a binary inside/outside-bands flag:
    edges at -1.5, -1.0, 0.0, 1.0, 1.5 (price well below the lower
    band, at/near the lower band, lower-middle, upper-middle, at/near
    the upper band, well above the upper band). Mirrors cci_bucket()'s
    edge-based convention in cci_generator.py."""
    edges = [-1.5, -1.0, 0.0, 1.0, 1.5]
    if pd.isna(bb_position):
        return -1
    for i, edge in enumerate(edges):
        if bb_position <= edge:
            return i
    return len(edges)
