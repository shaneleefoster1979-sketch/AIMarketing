#!/usr/bin/env python3
"""
rc_repaint_diff.py

Companion to RC_RepaintSnapshot.mq4. Takes two or more snapshot CSVs
(each captured at a different real-world moment, via repeated runs of
that script) and reports, for EACH period dumped (A=8, B=96 by default),
exactly which bars' RC reading changed between snapshots -- i.e. actual,
measured repainting, not an assumption.

IMPORTANT: multiple distinct bricks can share the same bar_timestamp
(same minute) during fast moves -- confirmed directly in this data (up
to 521 duplicate timestamps in a single 2000-row snapshot). An earlier
version of this script collapsed duplicates to a single "last" row per
timestamp, which could silently compare TWO DIFFERENT BRICKS that merely
happen to share a timestamp label across different snapshots, producing
false "changed" readings that look like repainting but aren't.

Fixed here by matching on (bar_timestamp, rank-within-that-minute)
instead of timestamp alone. RC_RepaintSnapshot.mq4 dumps oldest-to-
newest every run (`for i = n downto 1`), so row order within a group of
same-minute rows is genuine, stable chronological brick order -- rank 0
in one snapshot really is the same brick as rank 0 in another, for any
historical (already-settled) minute. A real repaint still shows up as a
changed reading at the SAME (timestamp, rank) key; it just no longer
gets confused with "a different brick happened to be dumped last."

Also reports, separately, any historical minute whose brick COUNT
differs between snapshots -- that would be its own, different anomaly
(bricks appearing/disappearing from settled history), not covered by
the per-brick comparison below.

With three or more snapshots (taken at different times), this also
detects the specific "crossed over, then crossed back" pattern: direction
X in snapshot 1, a DIFFERENT direction in some middle snapshot, then back
to X in a later snapshot.

Usage: list the snapshot files in SNAPSHOT_FILES below, in the order
they were taken (oldest first), and run.
"""
from __future__ import annotations

import re
from pathlib import Path

import numpy as np
import pandas as pd

RAW_DIR = Path(__file__).parent / "data" / "raw"

# Add each new snapshot file here, OLDEST FIRST, as you take them.
#
# IMPORTANT: every snapshot in this list must come from the SAME chart.
# Mixing snapshots taken on the old (third-party) Renko chart with ones
# taken on the new RenkoChartBuilder chart silently compares two different
# brick series that happen to share some calendar timestamps -- confirmed
# directly: doing that produced dozens of false "changed" readings for
# BOTH RC periods that vanished entirely once the snapshots were split
# back into their real, honest groups (old chart: 3/1951 for RC8, 0/1951
# for RC96; new chart: 2/1997 for RC8, 0/1997 for RC96). A sudden jump in
# "distinct minutes present" or in the earliest timestamp in the dump
# (printed at startup below) is the tell that a snapshot came from a
# different chart than the ones before it.
#
# This list is the OLD chart's snapshot series. Once fully moved onto the
# new chart, start a SEPARATE list for its own snapshots -- don't append
# to this one.
SNAPSHOT_FILES: list[str] = [
    "rc_repaint_snapshot_20261127_235959.csv",
    "rc_repaint_snapshot_20261130_052506.csv",
    "rc_repaint_snapshot_20261202_043745.csv",
    "rc_repaint_snapshot_20261203_061754.csv",
    "rc_repaint_snapshot_20261207_213602.csv",
    "rc_repaint_snapshot_20261208_195037.csv",
    "rc_repaint_snapshot_20261209_003438.csv",
]

RC_EMPTY_SENTINEL = 2147483647.0


def load_snapshot(path: Path) -> tuple[str, int, int, pd.DataFrame]:
    with open(path, "r") as f:
        taken_at_line = f.readline().strip()
        header_line = f.readline().strip()

    taken_at = taken_at_line.split(";", 1)[1] if ";" in taken_at_line else taken_at_line
    cols = header_line.split(";")
    period_a = int(re.search(r"blue_p(\d+)", cols[1]).group(1))
    period_b = int(re.search(r"blue_p(\d+)", cols[3]).group(1))

    df = pd.read_csv(path, sep=";", skiprows=2, header=None, names=cols)
    df["bar_timestamp"] = pd.to_datetime(df["bar_timestamp"], format="%Y.%m.%d %H:%M", errors="coerce")
    df = df.dropna(subset=["bar_timestamp"])

    # Row order in the file is already oldest-to-newest (RC_RepaintSnapshot.mq4
    # dumps shift n downto 1), so rank-within-minute via cumcount is genuine
    # chronological brick order, stable across snapshots for settled history.
    df["rank_in_minute"] = df.groupby("bar_timestamp").cumcount()
    df["group_size"] = df.groupby("bar_timestamp")["bar_timestamp"].transform("size")

    for col in cols[1:]:
        df[col] = df[col].where(df[col] != RC_EMPTY_SENTINEL, np.nan)

    df = df.set_index(["bar_timestamp", "rank_in_minute"])
    return taken_at, period_a, period_b, df


def combined_direction(blue, maroon) -> int:
    blue_on = pd.notna(blue) and blue != 0.0
    maroon_on = pd.notna(maroon) and maroon != 0.0
    if blue_on and not maroon_on:
        return 1
    if maroon_on and not blue_on:
        return -1
    if blue_on and maroon_on:
        return 1 if abs(blue) >= abs(maroon) else -1
    return 0


def main():
    if len(SNAPSHOT_FILES) < 2:
        print("Add at least 2 snapshot filenames to SNAPSHOT_FILES (oldest first) and re-run.")
        return

    snapshots = []
    for fname in SNAPSHOT_FILES:
        path = RAW_DIR / fname
        if not path.exists():
            print(f"Missing {path} -- copy the uploaded snapshot there first.")
            return
        snapshots.append(load_snapshot(path))

    period_a = snapshots[0][1]
    period_b = snapshots[0][2]
    print(f"Loaded {len(snapshots)} snapshots, periods {period_a} and {period_b}:")
    for taken_at, _, _, df in snapshots:
        n_minutes = df.index.get_level_values("bar_timestamp").nunique()
        n_rows = len(df)
        print(f"  taken_at={taken_at}  bricks={n_rows}  distinct minutes={n_minutes} "
              f"(max {df['group_size'].max()} bricks sharing one minute)")
    print()

    # Group-size mismatch check: for a timestamp present in 2+ snapshots, the
    # number of bricks sharing that minute should be identical if it's settled
    # history. A mismatch means the (timestamp, rank) comparison below can't
    # trust that rank N means "the same brick" for that minute across those
    # snapshots -- flagged separately, excluded from the per-brick diff.
    group_sizes = {}
    for _, _, _, df in snapshots:
        sizes = df.reset_index()[["bar_timestamp", "group_size"]].drop_duplicates()
        for ts, gs in zip(sizes["bar_timestamp"], sizes["group_size"]):
            group_sizes.setdefault(ts, set()).add(gs)
    mismatched_minutes = {ts for ts, sizes in group_sizes.items() if len(sizes) > 1}
    print(f"Minutes where brick COUNT differs between snapshots: {len(mismatched_minutes)} "
          f"(excluded from the per-brick comparison below, reported separately)\n")

    for period, blue_col_fmt, maroon_col_fmt in [
        (period_a, f"blue_p{period_a}", f"maroon_p{period_a}"),
        (period_b, f"blue_p{period_b}", f"maroon_p{period_b}"),
    ]:
        print(f"=== Period {period} ===")
        dir_series = []
        for taken_at, _, _, df in snapshots:
            s = df.apply(lambda row: combined_direction(row[blue_col_fmt], row[maroon_col_fmt]), axis=1)
            dir_series.append(s)

        common_index = dir_series[0].index
        for s in dir_series[1:]:
            common_index = common_index.intersection(s.index)
        # Drop any (timestamp, rank) key belonging to a minute with a brick-count mismatch.
        common_index = [k for k in common_index if k[0] not in mismatched_minutes]
        common_index = sorted(common_index)

        aligned = pd.DataFrame({i: s.reindex(common_index) for i, s in enumerate(dir_series)})

        changed_count = 0
        crossback_count = 0
        for key, row in aligned.iterrows():
            ts, rank = key
            vals = row.to_numpy()
            if len(set(vals)) > 1:
                changed_count += 1
                if changed_count <= 20:
                    print(f"  CHANGED  {ts} (brick #{rank} of that minute)  readings over time: {list(vals)}")
            if len(vals) >= 3 and vals[0] == vals[-1] and any(v != vals[0] for v in vals[1:-1]):
                crossback_count += 1
                if crossback_count <= 20:
                    print(f"  CROSS-BACK  {ts} (brick #{rank} of that minute)  readings over time: {list(vals)}")

        print(f"  {changed_count}/{len(common_index)} bricks changed between at least two snapshots")
        print(f"  {crossback_count} bricks show a crossed-over-then-crossed-back pattern")
        print()


if __name__ == "__main__":
    main()
