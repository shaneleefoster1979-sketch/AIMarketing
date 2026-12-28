#!/usr/bin/env python3
"""
atr_generator.py

Direct Python port of MetaQuotes' stock ATR indicator (ATR.mq4). IMPORTANT
QUIRK, verified from the actual native source rather than assumed from
generic "ATR" theory: MT4's native iATR() is a PLAIN SIMPLE MOVING
AVERAGE of True Range, NOT Wilder's exponential-style smoothing that
most other platforms (and most textbook descriptions of "ATR") use --
getting this wrong would silently produce a different indicator that
happens to also be called "ATR". True Range[i] = max(High[i]-Low[i],
|High[i]-Close[i-1]|, |Low[i]-Close[i-1]|); ATR[i] = SMA(TrueRange,
period) evaluated AT i (MT4's own iMAOnArray(..., MODE_SMA, i) call on
the TR buffer).

Computed directly on the Renko series' own high/low/close, no MT4 dump
needed for the formula itself (open-source/standard formula, same
approach as cci_generator.py/stochastic_generator.py/bollinger_
generator.py) -- though, as with every other feature in this project,
a real ground-truth MT4 dump is still the only way to be CERTAIN this
reimplementation matches live behavior exactly (see ATR_HistoryDump.mq4).

atr_zone buckets the resulting ATR value into quantile-based (not
fixed-edge) terciles, computed over the WHOLE dataset -- unlike CCI/
Bollinger-position (which are already scale-normalized), ATR's raw
value is in price units and genuinely drifted over 27 years as
USDJPY's price level itself drifted (roughly 100-165), so fixed edges
picked for one era would misclassify another; quantile buckets stay
meaningful across the whole history.

Operates on ascending-chronological rows (oldest first), same
convention as every other generator in this project.
"""
from __future__ import annotations

import numpy as np
import pandas as pd

ATR_PERIOD = 14


def compute_atr(df: pd.DataFrame, period: int = ATR_PERIOD) -> pd.DataFrame:
    high = df["high"].to_numpy(dtype=float)
    low = df["low"].to_numpy(dtype=float)
    close = df["close"].to_numpy(dtype=float)
    n = len(close)

    true_range = np.full(n, np.nan)
    true_range[0] = high[0] - low[0]  # no prior close for bar 0
    for i in range(1, n):
        true_range[i] = max(
            high[i] - low[i],
            abs(high[i] - close[i - 1]),
            abs(low[i] - close[i - 1]),
        )

    atr = np.full(n, np.nan)
    for i in range(period - 1, n):
        atr[i] = true_range[i - period + 1 : i + 1].mean()

    out = df.copy()
    out["atr_value"] = atr
    return out


def atr_zone_edges(atr_values: np.ndarray) -> list[float]:
    """Tercile edges computed over all non-NaN ATR values in the dataset --
    call once on the full series, reuse the same edges for every row's
    atr_zone() call (and for the live EA's hardcoded equivalent)."""
    valid = atr_values[~np.isnan(atr_values)]
    return [float(np.quantile(valid, 1 / 3)), float(np.quantile(valid, 2 / 3))]


def atr_zone(atr_value: float, edges: list[float]) -> int:
    """3 buckets: low/medium/high volatility, via precomputed tercile
    edges (see atr_zone_edges())."""
    if pd.isna(atr_value):
        return -1
    if atr_value <= edges[0]:
        return 0
    if atr_value <= edges[1]:
        return 1
    return 2
