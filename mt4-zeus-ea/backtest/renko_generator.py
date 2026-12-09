#!/usr/bin/env python3
"""
renko_generator.py

Builds 20-pip Renko bricks from a clean M1 `timestamp, close` series using
the sequential close-price method. Continuing the current direction needs
the latest close to have moved 1x brick_size past the last brick's close;
REVERSING direction needs 2x brick_size (the classic Renko "reversal
brick" rule -- confirmed against the real live chart's actual behavior,
which only flips direction after a 400-point move on 200-point bricks).
The brick body itself is always exactly 1x brick_size, so a genuine
reversal emits two bricks back to back (the reversal brick, then an
immediate continuation brick in the new direction) -- a bar that jumps
far enough emits as many bricks as the move covers, all stamped with that
bar's timestamp. Every brick is wickless by construction: high = max(open,
close), low = min(open, close) -- this generator still only sees each M1
bar's CLOSE, not its own High/Low, so (unlike the real offline chart) it
cannot reconstruct genuine reversal wicks; it only fixes the 1x-vs-2x
reversal THRESHOLD, which is what was actually making the synthetic
dataset's bricks reverse far more easily than the real chart's ever do.

USDJPY pip = 0.01 (2nd decimal). 20 pips = 0.20 price units.
"""

from __future__ import annotations

import pandas as pd

RENKO_COLUMNS = ["timestamp", "open", "high", "low", "close"]

PIP_SIZE_USDJPY = 0.01
BRICK_SIZE_PIPS = 20.0
DECIMALS = 3


def generate_renko_bricks(df: pd.DataFrame, brick_size: float, decimals: int = DECIMALS) -> pd.DataFrame:
    if df.empty:
        return pd.DataFrame(columns=RENKO_COLUMNS)

    bricks = []
    last_close = round(float(df.iloc[0]["close"]), decimals)
    direction = 0  # 0 = none yet, 1 = last brick was up, -1 = last brick was down

    for row in df.itertuples(index=False):
        price = float(row.close)

        while True:
            diff = price - last_close
            up_required = brick_size * (2.0 if direction == -1 else 1.0)
            down_required = brick_size * (2.0 if direction == 1 else 1.0)

            if diff >= up_required:
                new_direction = 1
            elif -diff >= down_required:
                new_direction = -1
            else:
                break

            brick_open = last_close
            brick_close = round(last_close + new_direction * brick_size, decimals)
            bricks.append({
                "timestamp": row.timestamp,
                "open": brick_open,
                "high": max(brick_open, brick_close),
                "low": min(brick_open, brick_close),
                "close": brick_close,
            })
            last_close = brick_close
            direction = new_direction

    return pd.DataFrame(bricks, columns=RENKO_COLUMNS)
