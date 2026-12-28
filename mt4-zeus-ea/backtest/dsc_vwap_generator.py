#!/usr/bin/env python3
"""
dsc_vwap_generator.py

Loads DSC_VWAP_HistoryDump.mq4's dump of "Dsc Vwap Channel Mt4" (a
compiled-only .ex4 custom indicator -- no source available, hence a
real MT4 dump rather than a Python reimplementation, same category as
RC/Jerk earlier in this project).

Buffer layout, determined EMPIRICALLY from the real 27-year dump (not
documented anywhere -- the indicator's Inputs dialog only names the
3 multiplier settings, Canal Scalper=0.15/Canal Tendencia=0.5/
Volatilidade Mercado=1.5, not which of its 9 plotted buffers is which):
  - buf1 sits almost exactly on price (mean distance ~0 across all
    59,009 bricks) -- this is the VWAP centerline.
  - buf7 is essentially unused (1 non-null value out of 97,080 rows) --
    not a real plotted line, skipped entirely.
  - buf6/buf8 form the narrowest, most time-stable band pair (std of
    distance-from-price = 0.175, smallest of the three pairs) --
    almost certainly the Scalper (0.15) channel, the smallest
    multiplier. Used here as THE channel (same role Bollinger's single
    20/2.0 band pair played in pattern_mining_v2.py) since it's the
    cleanest, most consistently-scaled pair relative to the centerline.
  - buf0/buf2 and buf3/buf5 are two wider, more time-variable band
    pairs (likely Tendencia and Volatilidade Mercado, in some order --
    not resolved, and not needed for this feature).

vwap_position is a continuous, signed distance of close from the VWAP
centerline (buf1), normalized by the Scalper band's own half-width
(buf6-buf1) -- same normalized-distance convention as bb_position in
bollinger_generator.py.

Operates on ascending-chronological rows (oldest first), same
convention as every other generator in this project.
"""
from __future__ import annotations

from pathlib import Path

import numpy as np
import pandas as pd


def load_vwap_dump(path: Path, tz: str = "UTC") -> pd.DataFrame:
    """Raw dump, NOT deduplicated by timestamp -- ~10% of all Renko
    bricks share a timestamp with a sibling brick (multiple bricks can
    close within the same minute), and collapsing to one row per
    timestamp here would repeat exactly the RC/Jerk alignment bug this
    project already found and fixed once (see pattern_mining_alignment
    .py's module docstring). align_vwap_exact() below does the correct
    exact-per-cluster positional merge instead."""
    df = pd.read_csv(path, sep=";")
    df["timestamp"] = pd.to_datetime(df["timestamp"], format="%Y.%m.%d %H:%M", errors="coerce")
    df = df.dropna(subset=["timestamp"])
    df["timestamp"] = df["timestamp"].dt.tz_localize(tz)
    df = df.sort_values("timestamp", kind="stable").reset_index(drop=True)
    return df[["timestamp", "buf0", "buf1", "buf2", "buf3", "buf5", "buf6", "buf8"]]


def align_vwap_exact(renko_df: pd.DataFrame, raw_dump_path: Path, tz: str = "UTC",
                      verbose: bool = True) -> pd.DataFrame:
    """Exact per-cluster positional merge of buf1 (centerline) and the
    Scalper band pair (buf6/buf8) onto renko_df -- same method as
    pattern_mining_alignment.py's align_rc_period_exact()/align_cci_
    exact(), reused here rather than imported since this dump's column
    set is different (3 value columns at once, not 1)."""
    import sys
    sys.path.insert(0, str(Path(__file__).parent))
    from pattern_mining_alignment import _exact_then_fallback_merge

    df = load_vwap_dump(raw_dump_path, tz=tz)
    out = renko_df.copy()
    for col in ["buf1", "buf6", "buf8"]:
        sub = df[["timestamp", col]].dropna(subset=[col])
        values, n_exact, n_fallback, n_missing = _exact_then_fallback_merge(renko_df, sub, col)
        out[col] = values.values
        if verbose:
            total = len(out)
            print(f"  VWAP({col}) alignment: {n_exact}/{total} exact per-brick matches, "
                  f"{n_fallback} fell back to nearest-prior, {n_missing} still missing.")
    return out


def compute_vwap_position(close: np.ndarray, vwap_mid: np.ndarray, vwap_upper: np.ndarray) -> np.ndarray:
    half_width = vwap_upper - vwap_mid
    with np.errstate(divide="ignore", invalid="ignore"):
        pos = np.where(half_width != 0, (close - vwap_mid) / half_width, 0.0)
    return pos


def vwap_bucket(vwap_position: float) -> int:
    """6 buckets, same edge-based convention as bb_bucket()/cci_bucket()."""
    edges = [-1.5, -1.0, 0.0, 1.0, 1.5]
    if pd.isna(vwap_position):
        return -1
    for i, edge in enumerate(edges):
        if vwap_position <= edge:
            return i
    return len(edges)
