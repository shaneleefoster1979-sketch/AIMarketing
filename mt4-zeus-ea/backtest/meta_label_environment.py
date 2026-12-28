#!/usr/bin/env python3
"""
meta_label_environment.py

Two-stage meta-labeling, per direct request after the standalone
entry-only Random Forest (rf_entry_environment.py) and two regime
filters (RC-persistence, real H4 trend) were tried: RC-persistence
flopped outright (52 trades over 7 years, still net-negative even
during the best historical window); the real H4 filter genuinely
worked in live Strategy Tester testing (profit factor 1.00->1.20, max
drawdown 78.2%->36.8%) but the user found it doesn't hold up well
enough over a longer 17-year test.

Meta-labeling framework (López de Prado): a PRIMARY model/rule decides
direction -- here, the EA's own UNCHANGED CCI(14)+brick+RC(16, proxy
for the live default of 12 -- see below)+Jerk(5) agreement gate, same
as every other experiment in this project. A SECONDARY ("meta") model
decides whether to ACT on that signal at all, trained as a BINARY
CLASSIFIER on the REALIZED outcome of every historical primary signal
(triple-barrier style: did this signal, taken at the live EA's own
fixed SL/TP ladder and mechanical exits, end up net profitable or
not?). This is a refinement of, not a replacement for, the earlier RF
entry model -- that one already did something structurally similar
(predict reward per candidate scale) -- the real differences here are
(1) classification on a realized win/loss label instead of regression
on a continuous reward, and (2) a new feature proven to matter in real
MT4 testing: the real H4 timeframe's trend (H4_TrendDir in
ZeusAI_H4TrendFilter.mq4), built here from genuine M1->H4 resampled
price data, not a Renko-based proxy.

DISCLOSED LIMITATION: real M1 data (needed to build genuine H4
candles) only exists for 2023-04-26 through 2026-07-20 (data/raw/
USDJPY_M1.csv) -- about 3.25 years, not the full 27-year Renko
history, and it EXCLUDES the Aug-Nov 2022 rally entirely (the single
best historical window found this whole project). Training and
evaluation here are necessarily restricted to this shorter, modern-
regime-only window. This is a real, honest constraint, not something
to paper over with a worse Renko-only proxy for H4 trend -- the whole
point of adding H4 as a feature is that it's a genuinely independent
data source, which a same-series proxy would not be.

RC period: RC(12) (today's live default) is not in the real-coin
multi-period dump (periods available: 96/86/76/66/56/46/36/26/16/8,
or 96/.../16/6 in the p6 file) -- RC(16), the closest available period
above 12, is used as a proxy feature here, same convention as earlier
retrains proxying missing exact periods.
"""

from __future__ import annotations

import sys
from pathlib import Path

import numpy as np
import pandas as pd

sys.path.insert(0, str(Path(__file__).parent))
from real_renko_loader import load_real_renko
from cci_generator import compute_cci
from rc_period_sweep import load_multiperiod_dump, align_rc_period, load_period_col
from rf_entry_environment import simulate_single_trade
from quota_environment_v6 import (
    QuotaEnvV6, CCI_BUY_THRESHOLD, CCI_SELL_THRESHOLD, BASE_SL_PIPS, BASE_TP_PIPS,
)
from rf_entry_environment import BASELINE_ENTRY_ACTION
from quota_environment_v6 import EXIT_HOLD_ACTION

RAW_DIR = Path(__file__).parent / "data" / "raw"
RENKO_FILE = RAW_DIR / "renko_ohlc_history.csv"
RC_MULTI_PERIOD_FILE = RAW_DIR / "rc_history_multiperiod.csv"
JERK_MULTI_PERIOD_FILE = RAW_DIR / "jerk_history_multiperiod.csv"
M1_FILE = RAW_DIR / "USDJPY_M1.csv"

RC_PROXY_PERIOD = 16   # closest available period above the live EA's RC(12) default
CCI_PERIOD = 14
H4_MA_PERIOD = 50      # matches ZeusAI_H4TrendFilter.mq4's H4_MA_Period default

FEATURE_NAMES = ["cci_value", "rc_now", "jerk_now", "h4_dist"]


def build_h4_trend(m1_path: Path, ma_period: int = H4_MA_PERIOD) -> pd.DataFrame:
    """Real H4 candles resampled from real M1 OHLC data -- genuinely
    independent of the Renko brick series, not a proxy. h4_dist is the
    H4 close's distance from its own ma_period-bar SMA, normalized by
    the MA value (a signed, continuous version of the live EA's binary
    H4_TrendDir -- richer signal for a classifier than a hard +1/-1).
    ma_period defaults to H4_MA_PERIOD but is overridable for sweeps."""
    m1 = pd.read_csv(m1_path, header=None,
                      names=["date", "time", "open", "high", "low", "close", "volume"])
    m1["timestamp"] = pd.to_datetime(m1["date"] + " " + m1["time"], format="%Y.%m.%d %H:%M")
    m1 = m1.sort_values("timestamp").set_index("timestamp")

    h4 = m1.resample("4h").agg({"close": "last"}).dropna()
    h4["ma"] = h4["close"].rolling(ma_period).mean()
    h4 = h4.dropna(subset=["ma"])
    h4["h4_dist"] = (h4["close"] - h4["ma"]) / h4["ma"]
    # the H4 bar's CLOSE TIME (start + 4h) is when it actually finishes
    # and becomes readable as "the last closed H4 bar" -- merge_asof
    # below must only ever see bars that have genuinely closed by a
    # given brick's timestamp, matching iClose(...,PERIOD_H4,1)'s own
    # "last fully closed bar" semantics.
    h4 = h4.reset_index().rename(columns={"timestamp": "h4_open_time"})
    h4["timestamp"] = (h4["h4_open_time"] + pd.Timedelta(hours=4)).dt.tz_localize("UTC")
    return h4[["timestamp", "h4_dist"]]


def load_training_data() -> pd.DataFrame:
    renko = load_real_renko(RENKO_FILE)
    renko = compute_cci(renko, period=CCI_PERIOD)

    dump = load_multiperiod_dump(RC_MULTI_PERIOD_FILE)
    renko_sorted = renko.sort_values("timestamp", kind="stable").reset_index(drop=True)
    renko = align_rc_period(renko_sorted, dump, RC_PROXY_PERIOD)

    jerk5 = load_period_col(JERK_MULTI_PERIOD_FILE, "jerk_p5")
    left = renko.sort_values("timestamp", kind="stable").reset_index(drop=True)
    right = jerk5.sort_values("timestamp", kind="stable").reset_index(drop=True)
    renko = pd.merge_asof(left, right, on="timestamp", direction="backward")

    h4 = build_h4_trend(M1_FILE)
    renko = renko.sort_values("timestamp", kind="stable").reset_index(drop=True)
    # tolerance caps how far merge_asof will carry the last known H4
    # bar forward -- without it, every brick after the M1 feed's real
    # end (2026-07-20) silently matches the LAST available H4 value
    # forever, instead of correctly having no H4 data at all. 60 hours
    # comfortably spans a normal weekend close (~48h) without being
    # loose enough to paper over the feed actually having ended.
    renko = pd.merge_asof(renko, h4, on="timestamp", direction="backward",
                           tolerance=pd.Timedelta(hours=60))

    usable = renko.dropna(subset=["rc_value", "jerk_value", "cci_value", "h4_dist"]).sort_values(
        "timestamp", kind="stable").reset_index(drop=True)
    return usable


def collect_primary_signals(df: pd.DataFrame) -> list[dict]:
    """Walks df ONCE under QuotaEnvV6's own baseline policy (always
    scale=1.0x, never early-exit -- i.e. exactly the live EA's
    UNCHANGED primary entry gate and mechanical exits), recording every
    entry decision point -- these are the primary model's own signals;
    meta-labeling only ever decides whether to act on one of THESE,
    never invents a new direction. Reuses QuotaEnvV6 rather than a
    from-scratch walk specifically so position state (don't scan for
    new entries while a trade from an earlier signal is still open) is
    handled identically to every other experiment in this project, not
    reimplemented slightly differently here."""
    env = QuotaEnvV6(df)
    obs = env.reset()
    done = env._done_immediately
    points: list[dict] = []
    while not done:
        if env.pending_mode == "entry":
            row = env.df.iloc[env.i]
            points.append({
                "idx": env.i,
                "entry_dir": env._pending_entry_dir,
                "cci_latch": env.cci_latch,
                "features": np.array([row["cci_value"], obs[0], obs[1], row["h4_dist"]], dtype=np.float64),
            })
            action = BASELINE_ENTRY_ACTION
        else:
            action = EXIT_HOLD_ACTION
        obs, reward, done, info = env.step(action)
    return points


def label_signal(df: pd.DataFrame, point: dict) -> float:
    """Realized outcome of taking this signal at the live EA's own
    fixed scale=1.0x ladder (BASE_SL_PIPS/BASE_TP_PIPS), via the SAME
    verified forward-simulation function the RF entry model used.
    Returns pnl as a fraction of equity -- label = 1 if > 0, else 0 for
    the classifier, but the continuous value is kept too for
    inspection."""
    return simulate_single_trade(df, point["idx"], point["entry_dir"],
                                  BASE_SL_PIPS, BASE_TP_PIPS, point["cci_latch"])


def build_dataset(df: pd.DataFrame, points: list[dict]) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    X = np.array([p["features"] for p in points])
    rewards = np.array([label_signal(df, p) for p in points])
    y = (rewards > 0).astype(int)
    return X, y, rewards
