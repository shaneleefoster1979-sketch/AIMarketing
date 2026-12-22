#!/usr/bin/env python3
"""
pattern_mining_alignment.py

Fixes a real data-corruption bug found while debugging PatternMiningEA's
catastrophic live result (97.66% max drawdown, win rate at the noise
floor) against the MT4 Journal log: Renko bricks legitimately share a
timestamp whenever several form within the same minute (confirmed: 4,623
of 46,699 bricks -- about 10% -- are in a same-minute cluster with at
least one sibling). rc_period_sweep.py's load_multiperiod_dump()/
load_period_col() collapse each such cluster down to ONE row (keep=
"last") before merge_asof-ing onto the brick series. That discards real,
distinct per-brick RC/Jerk values that DO exist in the dump files, and
silently gives every non-last brick in a cluster its LAST sibling's
value instead of its own -- a real mismatch, confirmed directly: renko's
same-minute cluster sizes match rc_history_multiperiod.csv's 1-for-1 in
42,074 of 42,075 overlapping timestamps (the one exception is the known
1999-03-05 seed-fill artifact), meaning RC's true per-brick values are
sitting right there in the dump, just discarded by the dedup step.

This module does an EXACT per-cluster positional merge instead: within
each shared timestamp, the k-th renko brick is matched to the k-th row
of the same timestamp in the dump (via a cumcount() "dup_rank"), so nothing
genuine gets discarded. Any renko row with no exact (timestamp, dup_rank)
match in the dump (the dump doesn't cover that moment at all, or -- rare
after the check above -- a genuine cluster-size mismatch) falls back to
the original backward-merge-onto-last-of-cluster behavior, so coverage
never gets WORSE than the old method, only more accurate where an exact
match exists.

Deliberately a SEPARATE module from rc_period_sweep.py rather than a
change to load_multiperiod_dump()/load_period_col()/align_rc_period()
themselves -- those functions are imported by a couple dozen other
historical analysis scripts in this directory, and changing their
behavior would silently change results already reported on throughout
this project. Only pattern_mining.py uses this module.
"""
from __future__ import annotations

from pathlib import Path

import numpy as np
import pandas as pd

RC_EMPTY_SENTINEL = 2147483647.0
JERK_CLAMP_MAX = 25.0


def _add_dup_rank(df: pd.DataFrame) -> pd.DataFrame:
    df = df.sort_values("timestamp", kind="stable").reset_index(drop=True)
    df["dup_rank"] = df.groupby("timestamp").cumcount()
    return df


def _exact_then_fallback_merge(renko_df: pd.DataFrame, sub: pd.DataFrame, value_col: str) -> tuple:
    """sub must have columns timestamp, <value_col>, already NaN-dropped on
    the value. Returns (merged_series, n_exact, n_fallback, n_missing)."""
    left = _add_dup_rank(renko_df[["timestamp"]].copy())
    right = _add_dup_rank(sub[["timestamp", value_col]].copy())

    exact = left.merge(right, on=["timestamp", "dup_rank"], how="left")
    n_exact = exact[value_col].notna().sum()

    # Fallback for rows with no exact (timestamp, dup_rank) hit: backward
    # merge_asof onto the LAST row of the dump's same-or-earlier timestamp
    # cluster (the old behavior, used only where it's actually needed).
    fallback_sub = sub.sort_values("timestamp", kind="stable").drop_duplicates(
        subset=["timestamp"], keep="last")
    need_fallback = exact[value_col].isna()
    fb_left = left.loc[need_fallback, ["timestamp"]].sort_values("timestamp", kind="stable")
    fb_merged = pd.merge_asof(fb_left, fallback_sub.sort_values("timestamp", kind="stable"),
                               on="timestamp", direction="backward")

    result = exact[value_col].copy()
    result.loc[need_fallback] = fb_merged[value_col].values
    n_fallback = need_fallback.sum() - result[need_fallback].isna().sum()
    n_missing = result.isna().sum()

    return result.reset_index(drop=True), int(n_exact), int(n_fallback), int(n_missing)


def align_rc_period_exact(renko_df: pd.DataFrame, raw_dump_path: Path, period: int,
                           tz: str = "UTC", verbose: bool = True, out_col: str = "rc_value") -> pd.DataFrame:
    """Like rc_period_sweep.align_rc_period(), but reads the RAW dump file
    itself (not the pre-deduplicated load_multiperiod_dump() output) and
    does the exact per-cluster positional merge described above."""
    df = pd.read_csv(raw_dump_path, sep=";")
    df["timestamp"] = pd.to_datetime(df["timestamp"], format="%Y.%m.%d %H:%M", errors="coerce")
    df = df.dropna(subset=["timestamp"])
    df["timestamp"] = df["timestamp"].dt.tz_localize(tz)

    blue_col, maroon_col = f"blue_p{period}", f"maroon_p{period}"
    blue = df[blue_col].where(df[blue_col] != RC_EMPTY_SENTINEL, np.nan)
    maroon = df[maroon_col].where(df[maroon_col] != RC_EMPTY_SENTINEL, np.nan)
    rc_value = np.where(blue.fillna(0) != 0, blue, np.where(maroon.fillna(0) != 0, maroon, np.nan))

    sub = pd.DataFrame({"timestamp": df["timestamp"], out_col: rc_value}).dropna(subset=[out_col])

    values, n_exact, n_fallback, n_missing = _exact_then_fallback_merge(renko_df, sub, out_col)
    out = renko_df.copy()
    out[out_col] = values.values
    if verbose:
        total = len(out)
        print(f"  RC(period={period}) alignment: {n_exact}/{total} exact per-brick matches, "
              f"{n_fallback} fell back to nearest-prior, {n_missing} still missing.")
    return out


def align_cci_exact(renko_df: pd.DataFrame, raw_dump_path: Path,
                     tz: str = "UTC", verbose: bool = True) -> pd.DataFrame:
    """Aligns the real MT4 iCCI() ground-truth dump (CCI_HistoryDump.mq4)
    onto renko_df the same exact-per-cluster way as RC/Jerk above. Cross-
    checked once against cci_generator.compute_cci()'s from-scratch Python
    formula on the fully-aligned 59,009-brick dataset: mean/median/max
    abs diff of 2.5e-7/2.5e-7/5.0e-7 -- the formula was always correct,
    every earlier "CCI mismatch" found via the Journal-log cross-check was
    this alignment bug, not a formula bug. Using the real dump here anyway
    (rather than compute_cci()) since it's now available and removes any
    future doubt."""
    df = pd.read_csv(raw_dump_path, sep=";")
    df["timestamp"] = pd.to_datetime(df["timestamp"], format="%Y.%m.%d %H:%M", errors="coerce")
    df = df.dropna(subset=["timestamp"])
    df["timestamp"] = df["timestamp"].dt.tz_localize(tz)

    sub = df[["timestamp", "cci"]].dropna(subset=["cci"]).rename(columns={"cci": "cci_value"})

    values, n_exact, n_fallback, n_missing = _exact_then_fallback_merge(renko_df, sub, "cci_value")
    out = renko_df.copy()
    out["cci_value"] = values.values
    if verbose:
        total = len(out)
        print(f"  CCI (real iCCI() ground truth) alignment: {n_exact}/{total} exact per-brick matches, "
              f"{n_fallback} fell back to nearest-prior, {n_missing} still missing.")
    return out


def align_jerk_period_exact(renko_df: pd.DataFrame, raw_dump_path: Path, col: str,
                             tz: str = "UTC", verbose: bool = True) -> pd.DataFrame:
    """Like rc_period_sweep.load_period_col() + a merge, but with the same
    exact per-cluster positional matching as align_rc_period_exact()."""
    df = pd.read_csv(raw_dump_path, sep=";")
    df["timestamp"] = pd.to_datetime(df["timestamp"], format="%Y.%m.%d %H:%M", errors="coerce")
    df = df.dropna(subset=["timestamp"])
    df["timestamp"] = df["timestamp"].dt.tz_localize(tz)

    sub = df[["timestamp", col]].dropna(subset=[col]).copy()
    sub["jerk_value"] = sub[col].clip(-JERK_CLAMP_MAX, JERK_CLAMP_MAX)

    values, n_exact, n_fallback, n_missing = _exact_then_fallback_merge(renko_df, sub, "jerk_value")
    out = renko_df.copy()
    out["jerk_value"] = values.values
    if verbose:
        total = len(out)
        print(f"  Jerk({col}) alignment: {n_exact}/{total} exact per-brick matches, "
              f"{n_fallback} fell back to nearest-prior, {n_missing} still missing.")
    return out
