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
