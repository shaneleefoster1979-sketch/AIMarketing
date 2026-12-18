# Zeus AI / Strategy Tester Results Log

Tracks every Strategy Tester result the user reports, in order. The
**EA filename** is always recorded exactly, since different test builds
in this project are distinct files with different logic (not just
different input values on the same file) -- conflating them would make
this log meaningless.

Columns:
- **EA File**: exact filename run in Strategy Tester.
- **Period**: date range tested.
- **Key settings**: whatever distinguishes this run from the file's own
  defaults, or "defaults" if run as-is.
- **Net Profit / PF / Max DD / Trades / Win%**: straight from the
  Strategy Tester report.
- **Caveats**: anything that could make the number unreliable (data
  integrity issues, mismatched/stale settings, etc.) -- flagged, not
  silently dropped.

---

## Run #1 -- 2026-12-18

- **EA File**: `ZeusAI.mq4`
- **Period**: 2020-01-01 -- present
- **Starting balance**: $10,000
- **Key settings**: `UseZeusAI=true` (⚠️ see caveats), SL=300/TP1=300/
  TP2=600/TP3=900 (0.75x scale), `CCI_BuyThreshold=-60`/
  `CCI_SellThreshold=60`, `RC_SecondaryPeriod=8`,
  `UseCCISoftRelatch=false`, Re-Entry Mode = original/price-return-only
  version (CCI-gated version was tried and reverted per user request)
- **Net Profit**: $166,877.11
- **Profit Factor**: 1.15
- **Max Drawdown**: 47.72% (-$85,152.18)
- **Total Trades**: 2,340 (43.33% win rate; 1,014 wins / 1,326 losses)
- **Expected Payoff**: 71.32
- **Caveats**:
  - ⚠️ `UseZeusAI=true` here runs on `zeus_ai_weights.mqh`'s ORIGINAL
    weights (trained on `rmc_value`, a feature removed from this EA
    long ago). None of this session's retrains (v2/v3/v4) were ever
    exported -- all lost to the fixed-settings baseline on held-out
    data, so nothing newer was ever written to that file. This result
    is NOT a validated AI run and isn't directly comparable to
    "AI off" baselines tested elsewhere.
  - ⚠️ Strategy Tester reported **"Mismatched charts errors: 4071"** and
    **"Modelling quality: n/a"** (red bar) -- the known symptom of the
    custom offline Renko `.hst` import conflicting with real downloaded
    history filed under the same `USDJPY` symbol name. Not yet
    resolved (options: rename to `RENKO20`, or purge real USDJPY
    history and stay offline). Numbers from this run should be treated
    as provisional until that's fixed.

---

## Run #2 -- 2026-12-18 (user-reported "best results so far")

- **EA File**: `ZeusAI.mq4` -- confirmed byte-for-byte identical (diff,
  ignoring line endings) to the user's separately-uploaded
  `3f210da2-ZeusAI.mq4`, i.e. the exact same file as Run #1, same repo
  state. Every difference below is a Strategy Tester INPUT OVERRIDE on
  top of that file, not a code change.
- **Period**: same chart/data as Run #1 (identical Bars in test=15,371,
  Ticks modelled=1,420,749) -- only the inputs changed between runs.
- **Starting balance**: $10,000
- **Key settings (overrides vs. the file's own coded defaults)**:
  - `UseZeusAI=true` (⚠️ see caveats, same as Run #1)
  - `AI_QuotaTargetPct=100.0` -- NOT the file's default of 10.0 (a 10x
    override; only matters while UseZeusAI=true, feeds AI_Decide()'s
    "pace" feature)
  - `RC_SecondaryPeriod=12` -- NOT the file's current default of 8
    (Start/Step/Stop=14/1/26 suggests the user is manually walking
    this value ahead of an eventual optimization pass over that range)
  - `UseCCISoftRelatch=true` -- NOT the file's current default of
    `false` (the stability sweep had found `false` paired better with
    the +-60 CCI threshold on held-out data; this run re-enabled it)
  - SL=300/TP1=300/TP2=600/TP3=900 -- matches the file's default (0.75x
    scale)
  - `CCI_BuyThreshold=-60`/`CCI_SellThreshold=60` -- matches default
  - `UseJerkFilter=true` -- matches default
  - Re-Entry Mode -- original/price-return-only version (unchanged
    from Run #1)
- **Net Profit**: $217,654.62 (vs. Run #1's $166,877.11 -- better)
- **Profit Factor**: 1.15 (same as Run #1)
- **Max Drawdown**: 46.25% (-$112,472.58) (vs. Run #1's 47.72% --
  slightly better)
- **Total Trades**: 2,192 (39.60% win rate; 868 wins / 1,324 losses --
  lower win rate than Run #1's 43.33%, offset by a larger average win:
  $1,868.79 vs. Run #1's $1,294.65)
- **Expected Payoff**: 99.29 (vs. Run #1's 71.32)
- **Caveats**: same two as Run #1 -- `UseZeusAI=true` is still running
  on the original, un-retrained `zeus_ai_weights.mqh` weights (not a
  validated AI result), and the SAME "Mismatched charts errors: 4071" /
  "Modelling quality: n/a" data-integrity symptom is present (same
  underlying chart as Run #1, so expected to carry over identically).
