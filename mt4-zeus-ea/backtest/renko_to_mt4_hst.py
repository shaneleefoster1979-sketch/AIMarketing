#!/usr/bin/env python3
"""
renko_to_mt4_hst.py

Converts a Renko OHLC history CSV (timestamp;open;high;low;close, same
format as Renko_OHLC_HistoryDump.mq4's export and real_renko_loader.py's
input) into a classic MT4 ".hst" history file (binary format version
400), so MT4's Strategy Tester can run against GENUINE Renko bricks as
its bars -- not a regular M1/M5/etc timeframe. Each bar the tester sees
is then exactly one brick, matching what RC_Period/Jerk_LPD_Period and
every brick-direction check in ZeusAI.mq4 / ZeusAI_StrategyTester.mq4
actually assume.

Why this is needed: Strategy Tester only ever reads bars from an .hst
file for whatever symbol+period you pick in its Symbol dropdown. There
is no way to point it at a live "offline chart" directly -- the offline
Renko chart's bar series has to be written out as a normal MT4 history
file for a SYMBOL (a custom one you create yourself in MT4's Symbols
dialog), which is exactly what this script produces.

Format 400 header (148 bytes) + fixed 44-byte records. This is the
oldest, simplest, and most universally-supported MT4 .hst format --
every MT4 build back to the earliest ones reads it, so it's the safest
choice here over the newer 60-byte-record "unified" format.

Record field order is OPEN, LOW, HIGH, CLOSE (not open/high/low/close)
-- a well-known quirk of this exact format; getting this wrong silently
produces a file MT4 will still "load" but with garbled bars.

Renko bricks can legitimately share the same source minute timestamp
(a fast move can print several bricks off one M1 close) -- but MT4
requires STRICTLY INCREASING bar times in one history file, or it
silently drops/truncates whatever doesn't fit. Any such tie here is
resolved by bumping that brick's timestamp forward to one minute past
the previous brick's assigned time (never changing OHLC values, only
the nominal minute each one is filed under) -- safe for this strategy
specifically because nothing in ZeusAI_StrategyTester.mq4's trading
logic reads real wall-clock time, only bar-to-bar OHLC and shift-based
indicator reads.
"""
from __future__ import annotations

import argparse
import struct
import sys
from pathlib import Path

import pandas as pd

sys.path.insert(0, str(Path(__file__).parent))
from real_renko_loader import load_real_renko

HEADER_FORMAT = "<i64s12siiii52s"
HEADER_SIZE = struct.calcsize(HEADER_FORMAT)
RECORD_FORMAT = "<i5d"
RECORD_SIZE = struct.calcsize(RECORD_FORMAT)
assert HEADER_SIZE == 148, HEADER_SIZE
assert RECORD_SIZE == 44, RECORD_SIZE

FORMAT_VERSION = 400


def dedupe_timestamps(timestamps: list[pd.Timestamp]) -> list[pd.Timestamp]:
    """MT4 .hst requires strictly increasing bar times. Any tie (two
    bricks sharing the same source minute) gets bumped forward by one
    minute past the previous assigned time -- OHLC values are untouched,
    only the nominal minute each brick is filed under changes."""
    out = []
    prev = None
    one_min = pd.Timedelta(minutes=1)
    for ts in timestamps:
        if prev is not None and ts <= prev:
            ts = prev + one_min
        out.append(ts)
        prev = ts
    return out


def write_hst(df: pd.DataFrame, out_path: Path, symbol: str, digits: int, period_minutes: int) -> None:
    symbol_bytes = symbol.encode("ascii")[:11]
    copyright_bytes = b"renko_to_mt4_hst.py"

    header = struct.pack(
        HEADER_FORMAT,
        FORMAT_VERSION,
        copyright_bytes,
        symbol_bytes,
        period_minutes,
        digits,
        0,  # timesign
        0,  # lastsync
        b"",
    )

    timestamps = dedupe_timestamps(list(df["timestamp"]))

    with open(out_path, "wb") as f:
        f.write(header)
        for ts, row in zip(timestamps, df.itertuples(index=False)):
            ctm = int(ts.timestamp())
            record = struct.pack(
                RECORD_FORMAT,
                ctm,
                float(row.open),
                float(row.low),
                float(row.high),
                float(row.close),
                0.0,  # volume -- not meaningful for Renko bricks, left at 0
            )
            f.write(record)

    return len(timestamps)


def verify_hst(out_path: Path) -> None:
    with open(out_path, "rb") as f:
        header_bytes = f.read(HEADER_SIZE)
        version, copyright_, symbol, period, digits, timesign, lastsync, _unused = struct.unpack(HEADER_FORMAT, header_bytes)
        assert version == FORMAT_VERSION, f"bad version {version}"

        file_size = out_path.stat().st_size
        body_size = file_size - HEADER_SIZE
        assert body_size % RECORD_SIZE == 0, f"body size {body_size} not a multiple of record size {RECORD_SIZE}"
        n_records = body_size // RECORD_SIZE

        prev_ctm = None
        first_ctm = last_ctm = None
        for i in range(n_records):
            rec_bytes = f.read(RECORD_SIZE)
            ctm, open_, low, high, close, volume = struct.unpack(RECORD_FORMAT, rec_bytes)
            if first_ctm is None:
                first_ctm = ctm
            last_ctm = ctm
            if prev_ctm is not None:
                assert ctm > prev_ctm, f"non-increasing timestamp at record {i}: {ctm} <= {prev_ctm}"
            prev_ctm = ctm

    print(f"Verified OK: {n_records} records, symbol={symbol.rstrip(chr(0).encode()).decode()}, "
          f"period={period}, digits={digits}")
    print(f"  first bar: {pd.Timestamp(first_ctm, unit='s', tz='UTC')}")
    print(f"  last  bar: {pd.Timestamp(last_ctm, unit='s', tz='UTC')}")


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--input", default=None, help="Renko OHLC CSV path (default: data/raw/renko_ohlc_history.csv)")
    ap.add_argument("--output", default=None, help="Output .hst path (default: <SYMBOL><PERIOD>.hst next to this script)")
    ap.add_argument("--symbol", default="RENKO20", help="Custom symbol name to embed in the .hst (max 11 chars, must match the symbol you create in MT4's Symbols dialog)")
    ap.add_argument("--digits", type=int, default=3, help="Price digits (3 for a 3-digit-broker USDJPY quote, matching this project's convention)")
    ap.add_argument("--period", type=int, default=1, help="Nominal period in minutes stored in the header (1 = M1); arbitrary for brick data, doesn't need to match real elapsed time")
    args = ap.parse_args()

    raw_dir = Path(__file__).parent / "data" / "raw"
    input_path = Path(args.input) if args.input else raw_dir / "renko_ohlc_history.csv"
    output_path = Path(args.output) if args.output else Path(__file__).parent / f"{args.symbol}{args.period}.hst"

    print(f"Reading Renko history from {input_path} ...")
    df = load_real_renko(input_path)
    print(f"  {len(df)} bricks (seed-fill rows already dropped)")

    print(f"Writing MT4 .hst (format {FORMAT_VERSION}) to {output_path} ...")
    n = write_hst(df, output_path, args.symbol, args.digits, args.period)
    print(f"  wrote {n} records ({output_path.stat().st_size} bytes)")

    verify_hst(output_path)
    print(f"\nDone. Symbol name embedded in the file: {args.symbol}")
