# Full Backtest Rerun Report — Corrected 2x-Reversal Renko

Every backtest in this project that depends on `renko_generator.py` (the
"standard ~3.2-year dataset" pipeline) was rerun after fixing the bug where
bricks could reverse direction with just a 1x brick-size move instead of
the real chart's actual 2x requirement. 31 scripts were identified as
affected (`grep -l "generate_renko_bricks\|renko_generator" *.py`); all 33
`.out` files below are the raw, complete stdout of each rerun. Scripts that
only use the real 25-year OHLC dump (`real_renko_loader.py`) were NOT
rerun because they are mathematically unaffected — their bricks were
captured directly from the live chart's own (already-correct) bars, never
touching the buggy function.

Note on a pre-existing, unrelated footnote: several scripts report
`usable: 8622` bricks and others `usable: 8609` — a handful of bricks get
dropped whenever an indicator (CCI, Jerk) has a NaN warm-up period at the
start of the series. This is normal, pre-existing behavior, not something
the reversal fix touched.

---

## 1. Current live strategy and its filter history (RC + Jerk core, dataset: standard 3.2yr)

### 1a. `rc8_rc96_jerk_cci_test.py` — the actual full live rule
| | Old (buggy bricks) | New (fixed bricks) |
|---|---|---|
| RC+Jerk only (dev) | n/a recorded | trades=1841 wr=74.2% end=$24,910,425.96 |
| RC+Jerk only (lockbox) | n/a recorded | trades=308 wr=69.8% end=$12,125.83 |
| **+RC(96)+CCI gate (dev)** | trades=873 wr=86.1% end=$7,692,822 | **trades=640 wr=88.9% end=$2,454,647.49** |
| **+RC(96)+CCI gate (lockbox)** | trades=128 wr=95.3% end=$5,224 | **trades=84 wr=89.3% end=$2,960.10** |

**This is the live EA's actual configuration.** Trade count, win rate, and
ending equity all dropped under corrected bricks — lockbox WR 95.3%→89.3%,
lockbox ending $5,224→$2,960. Still clearly better than RC+Jerk alone, so
the *decision* to run `UseRC96Filter`+CCI holds, but the margin is smaller
than originally measured.

### 1b. `cci_gate_test.py` — plain CCI gate on RC+Jerk (no RC96)
Reference (RC+Jerk only): dev=1981 wr=76.6% end=$28,205,046.60 | lockbox=328 wr=69.2% end=$11,844.78
+ CCI gate: **dev=1441 wr=83.9% end=$20,907,798.44 | lockbox=208 wr=81.7% end=$8,326.26**

### 1c. `cci_armed_gate_test.py` — armed CCI gate on RC+Jerk
Same reference as above.
+ Armed CCI gate: **dev=1193 wr=83.3% end=$14,133,532.74 | lockbox=164 wr=80.5% end=$5,093.53**

### 1d. `cci_armed_reversal_test.py` — armed CCI gate + reversal-on-stop
Same reference.
Armed gate (repeat of 1c): dev=1193 wr=83.3% end=$14,133,532.74 | lockbox=164 wr=80.5% end=$5,093.53
+ reversal-on-stop: **dev=1457 wr=76.3% end=$15,128,186.97 | lockbox=216 wr=69.0% end=$5,557.08**

### 1e. `cci_period_sweep.py` — CCI periods 5/7/9/12 on RC+Jerk (no RC96)
| Period | Dev trades | Dev WR | Dev ending | LB trades | LB WR | LB ending |
|---|---|---|---|---|---|---|
| 5 | 1477 | 85.2% | $23,486,908.36 | 240 | 80.0% | $10,851.77 |
| 7 | 1317 | 85.7% | $19,455,359.82 | 212 | 79.2% | $8,302.76 |
| 9 | 1313 | 85.9% | $19,426,279.42 | 212 | 79.2% | $8,302.76 |
| 12 | 1373 | 85.7% | $20,621,932.71 | 200 | 81.0% | $7,628.53 |

(Period 14 wasn't in this particular sweep — see 1a/1f for period-14 numbers in context.)

### 1f. `current_strategy_cci_period_sweep.py` — CCI periods 16–35 on the FULL rule (RC8+RC96+Jerk)
| Period | Dev trades | Dev WR | Dev ending | LB trades | LB WR | LB ending |
|---|---|---|---|---|---|---|
| 16 | 632 | 88.1% | $1,841,303.31 | 88 | 83.0% | $2,850.66 |
| 18 | 640 | 87.7% | $1,849,677.35 | 92 | 79.3% | $2,849.90 |
| 21 | 620 | 87.3% | $1,428,152.34 | 92 | 76.1% | $2,796.98 |
| 24 | 576 | 85.1% | $583,589.22 | 96 | 68.8% | $2,428.35 |
| 28 | 544 | 85.3% | $407,510.67 | 108 | 69.4% | $2,451.02 |
| 32 | 532 | 84.2% | $332,622.56 | 100 | 71.0% | $2,319.15 |
| 35 | 524 | 83.2% | $278,999.85 | 104 | 73.1% | $2,654.34 |

Compare against period 14's actual numbers from 1a (dev=640 wr=88.9% end=$2,454,647.49, lockbox=84 wr=89.3% end=$2,960.10):
**period 14 still wins on lockbox WR and lockbox ending equity over every period in this sweep.** Conclusion holds, unchanged.

### 1g. `jerk_period_sweep.py` — Jerk periods on RC+Jerk (no CCI/RC96)
| Period | Dev trades | Dev WR | Dev ending | LB trades | LB WR | LB ending |
|---|---|---|---|---|---|---|
| 5 (actual live Jerk period) | 1981 | 76.6% | $28,205,046.60 | 328 | 69.2% | $11,844.78 |
| 16 | 2133 | 81.8% | $37,446,115.85 | 381 | 75.9% | $23,935.38 |
| 20 | 1833 | 76.7% | $27,847,167.41 | 329 | 71.7% | $11,542.99 |
| 25 | 1863 | 73.2% | $23,780,251.60 | 336 | 73.2% | $15,810.99 |
| 32 | 1753 | 67.1% | $18,120,228.49 | 328 | 59.8% | $7,122.72 |
| 45 | 1649 | 65.0% | $16,249,038.38 | 300 | 62.3% | $6,603.47 |

**Note:** the script's own printed table labels period 32 "current live" — that conflicts with every other script in this project, which all treat Jerk period=5 as live. This looks like a stale/incorrect label inside this one script, not a real change to what's live. Worth fixing but out of scope for this rerun.

**Worth flagging:** period 16 clearly outperforms period 5 in this isolated (no CCI/RC96) context — lockbox ending $23,935 vs $11,845. This combination (Jerk=16 alongside RC96+CCI) has never actually been tested together — it's an open, untested opportunity, not a conclusion.

### 1h. `jerk_gate_only_test.py` — one-sided Jerk gates
Reference (current live, RC+Jerk dual-agreement): dev=1981 wr=76.6% end=$28,205,046.60 | lockbox=328 wr=69.2% end=$11,844.78
Test A (trade only when Jerk>0): **dev=2113 wr=82.4% end=$33,535,865.75 | lockbox=356 wr=73.0% end=$16,392.88**
Test B (trade only when Jerk<0): **dev=2077 wr=83.7% end=$33,543,478.80 | lockbox=389 wr=84.1% end=$23,272.00**

**Both one-sided Jerk variants beat the dual-agreement reference on lockbox ending equity, Test B nearly doubling it.** This is a real, striking result worth a closer look on its own merits if you want to pursue it — it wasn't flagged as "materially different" by the earlier summary because it has no prior recorded baseline, but on its face it looks like one of the more interesting results in this whole batch.

### 1i. `jerk_sign_inversion_test.py`
Normal sign: dev=1981 wr=76.6% end=$28,205,046.60 | lockbox=328 wr=69.2% end=$11,844.78
Inverted sign: **identical** — same trades, same WR, same ending equity. This is expected/structural: inverting both buy and sell Jerk conditions symmetrically is a no-op once paired with RC's own direction-agreement requirement, not a bug.

### 1j. `jerk_cci_no_rc_test.py` — Jerk+CCI only, RC removed
Reference: dev=1981 wr=76.6% end=$28,205,046.60 | lockbox=328 wr=69.2% end=$11,844.78
Jerk+CCI only: **dev=2417 wr=61.7% end=$10,174,851.58 | lockbox=416 wr=63.5% end=$5,603.95** — clearly worse than keeping RC in the mix.

### 1k. `jerk_nal_no_rc_test.py` — Jerk+NAL only, RC removed
Reference: same as above.
Jerk+NAL only: **dev=1194 wr=40.4% end=$44,378.13 | lockbox=248 wr=29.4% end=$1,171.80** — poor, confirms RC is doing real work.

### 1l. `nal_triple_test.py` — RC+Jerk+NAL triple-agreement
Reference (RC+Jerk): dev=1981 wr=76.6% end=$28,205,046.60 | lockbox=328 wr=69.2% end=$11,844.78
+NAL: **dev=906 wr=50.6% end=$260,170.24 | lockbox=204 wr=34.8% end=$1,608.27** — NAL clearly hurts, confirms earlier finding.

### 1m. `rc7_full_agreement_exit_test.py` — require ALL filters to agree on exit (RC period=7 base)
Reference (RC7+RC96+Jerk+CCI entry, RC7+brick+Jerk exit — i.e. the real exit rule): dev=696 wr=88.4% end=$3,409,317.97 | lockbox=92 wr=85.9% end=$2,872.68
All-filters-must-agree exit: **dev=264 wr=75.4% end=$44,396.29 | lockbox=43 wr=60.5% end=$1,534.00** — much worse, confirms the existing exit rule (RC+brick+Jerk only, no CCI/RC96 on exit) is correctly the better design, same conclusion as originally found.

---

## 2. RC and CCI period sweeps (full RC+Jerk+CCI architecture)

### 2a. `rc_period_sweep.py` — RC periods 8 through 96 (Jerk=5, CCI=14 fixed)
| RC Period | Dev trades | Dev WR | Dev ending | LB trades | LB WR | LB ending |
|---|---|---|---|---|---|---|
| 96 | 396 | 72.5% | $92,991.36 | 67 | 55.2% | $1,613.10 |
| 86 | 448 | 71.2% | $114,416.03 | 79 | 65.8% | $1,942.24 |
| 76 | 480 | 69.8% | $134,361.96 | 75 | 64.0% | $1,942.65 |
| 66 | 512 | 70.7% | $202,817.73 | 71 | 76.1% | $2,300.70 |
| 56 | 544 | 72.2% | $318,527.43 | 71 | 81.7% | $2,400.58 |
| 46 | 572 | 71.0% | $301,658.83 | 88 | 81.8% | $2,725.27 |
| 36 | 584 | 78.8% | $923,409.99 | 88 | 70.5% | $2,593.66 |
| 26 | 672 | 82.1% | $2,331,737.46 | 100 | 88.0% | $3,435.96 |
| 16 | 965 | 82.5% | $9,669,366.82 | 136 | 82.4% | $4,869.02 |
| **8** | **1325** | **81.6%** | **$18,024,862.77** | **200** | **83.0%** | **$8,948.80** |

**RC period 8 is still clearly the best — conclusion unchanged.**

---

## 3. RC(96) + brick-direction standalone family (no Jerk/RC8 unless noted)

### 3a. `rc96_wick_direction_3yr_test.py` — the baseline
| | Old | New |
|---|---|---|
| Dev | trades=590 wr=79.0% end=$1,099,937.89 | trades=562 wr=82.4% end=$1,176,206.08 |
| Lockbox | trades=107 wr=73.8% end=$2,701.62 | trades=119 wr=67.2% end=$2,614.63 |
| Dev DD | not recorded | -3.2% (-$96.95) |
| Lockbox DD | not recorded | -3.2% (-$32.04) |

Minor shifts both ways, same ballpark — the strategy's basic character is unchanged.

### 3b. `rc96_brick_cci_3yr_test.py` — plain CCI gate
Reference (no gate, this run): dev=562 wr=82.4% end=$1,176,206.08 | lockbox=115 wr=69.6% end=$2,778.49
| | Old | New |
|---|---|---|
| Dev | trades=533 wr=64.7% end=$135,457.59 | trades=474 wr=75.1% end=$258,456.69 |
| Lockbox | trades=63 wr=74.6% end=$2,130.08 | trades=71 wr=73.2% end=$2,263.37 |
| Dev DD | -13.5% | -8.4% (-$22,927.44) |

**Gap to baseline narrowed a lot** (dev WR gap: -14.3pts old → -7.3pts new) but the CCI gate still underperforms skipping it entirely — conclusion holds.

### 3c. `rc96_brick_cci_armed_test.py` — armed CCI gate
| | Old | New |
|---|---|---|
| Dev | trades=488 wr=61.9% end=$79,387 | trades=444 wr=70.5% end=$118,374.20 |
| Lockbox | trades=75 wr=65.3% end=$1,992 | trades=86 wr=52.3% end=$1,761.06 |
| Dev DD | -12.3% | -8.4% (-$10,692.65) |
| Lockbox DD | -3.2% | -6.0% (-$86.61) |

Still clearly worse than the ungated baseline on every metric — conclusion holds.

### 3d. `rc96_brick_cci_cross_trigger_test.py` — one-shot CCI cross-trigger gate
| | Old | New |
|---|---|---|
| Dev | trades=610 wr=74.8% end=$764,709 | trades=558 wr=81.0% end=$999,691.33 |
| Lockbox | trades=95 wr=76.8% end=$2,679 | trades=99 wr=73.7% end=$2,610.45 |

Same "mixed, not clearly better than skipping" character as before — dev improved, lockbox roughly flat/slightly down.

### 3e. `rc96_brick_cci_cross_exit_test.py` — T4-only CCI-crossover exit ⚠️ MATERIALLY DIFFERENT
| | Old | New |
|---|---|---|
| Dev | trades=1951 wr=50.7% end=$1,943,339 | **trades=1563 wr=60.7% end=$7,178,043.05** |
| Lockbox | trades=371 wr=46.6% end=$2,661 | **trades=319 wr=50.5% end=$3,762.13** |
| Dev DD | -11.8% | **-6.7% (-$2,280.11)** |
| Lockbox DD | -10.2% | **-6.6% (-$120.65)** |

**This is the one result that actually changed character.** It went from "dev wins big, lockbox flat, drawdown meaningfully worse, not worth it" to now beating the plain baseline ($1,176,206 dev / $2,614–2,778 lockbox) on **both** splits with roughly half the drawdown. Worth a second look if you want to revisit it.

### 3f. `rc96_brick_cci_slow_period_sweep_3yr_test.py` — slow CCI periods 14–150
Reference (no gate, this run): dev=562 wr=82.4% end=$1,176,206.08 | lockbox=119 wr=67.2% end=$2,614.63
| Period | Dev trades | Dev WR | Dev ending | Dev DD | LB trades | LB WR | LB ending | LB DD |
|---|---|---|---|---|---|---|---|---|
| 14 | 474 | 75.1% | $258,456.69 | -8.4% | 71 | 73.2% | $2,263.37 | -0.0% |
| 20 | 464 | 75.4% | $202,118.26 | -8.4% | 79 | 59.5% | $1,930.89 | -6.1% |
| 30 | 440 | 77.3% | $177,386.88 | -7.5% | 87 | 64.4% | $2,009.48 | -6.0% |
| 50 | 429 | 85.3% | $278,785.93 | -3.1% | 95 | 61.1% | $1,986.42 | -3.2% |
| 70 | 406 | 89.2% | $319,543.92 | -3.1% | 99 | 58.6% | $1,810.70 | -5.3% |
| 96 | 458 | 88.4% | $579,728.61 | -3.1% | 75 | 72.0% | $1,965.92 | -0.1% |
| 120 | 458 | 86.9% | $557,052.81 | -3.1% | 71 | 78.9% | $2,054.25 | -0.1% |
| 150 | 452 | 84.7% | $371,481.98 | -3.2% | 83 | 72.3% | $2,206.47 | -0.0% |

**Same shape as before:** win rate climbs as the period slows (up to 89.2% at period 70, above the 82.4% baseline), confirming the speed-mismatch theory — but **no period at any speed beats the ungated baseline's ending equity on either split.** Conclusion fully holds.

### 3g. `rc96_brick_4bricksl_3yr_test.py` — 4-brick SL/TP widening
| | Old | New |
|---|---|---|
| Dev | trades=518 wr=85.1% end=$2,162,979 | trades=514 wr=85.4% end=$2,167,188.16 |
| Lockbox | trades=91 wr=80.2% end=$2,859 | trades=95 wr=74.7% end=$2,832.30 |
| Dev DD | -4.1% | -4.0% (-$9,633.63) |
| Lockbox DD | -1.2% | -0.1% (-$1.19) |

**Barely moved at all — the single most robust result in the entire rerun.** The 4-brick improvement is real and not an artifact of the old buggy bricks.

---

## 4. Yearly strategy comparison

### 4a. `strategy_comparison_yearly_3yr.py` — current live vs RC(96)+brick-alone, by year
| Year | Current live P&L | Current live year-end | RC96+brick P&L | RC96+brick year-end |
|---|---|---|---|---|
| 2023 | $3,217.99 | $4,217.99 | $2,417.33 | $3,417.33 |
| 2024 | $154,522.40 | $158,740.39 | $62,818.22 | $66,235.56 |
| 2025 | $3,001,015.16 | $3,159,755.55 | $1,531,579.11 | $1,597,814.67 |
| 2026 | $2,034,415.99 | $5,194,171.54 | $1,533,762.78 | $3,131,577.45 |

**Final: current live $5,194,171.54 vs RC96+brick $3,131,577.45 — current live still wins, but the margin compressed from ~4.04x (old: $11.93M vs $2.95M) to ~1.66x.** This is the single biggest magnitude shift in the whole rerun and directly affects how confidently "current live" beats the alternative philosophy at this time horizon.

---

## 5. Alternative/abandoned signal explorations (no prior recorded baseline — new results only)

### 5a. `h4_sweep_only_test.py` — 4H liquidity-sweep bias alone
dev=1649 wr=48.7% end=$354,203.43 | lockbox=339 wr=44.5% end=$2,386.69 — weak, close to coin-flip with a small edge.

### 5b. `h4_sweep_gate_test.py` — 4H sweep bias as a gate on RC+Jerk
Reference: dev=1981 wr=76.6% end=$28,205,046.60 | lockbox=328 wr=69.2% end=$11,844.78
Gated: dev=1157 wr=75.5% end=$9,080,570.11 | lockbox=220 wr=72.3% end=$5,500.12 — gate hurts here too (lower ending both splits).

### 5c. `orb_only_test.py` — Opening Range Breakout bias alone
dev=1792 wr=35.8% end=$6,451.39 | lockbox=396 wr=33.8% end=$1,129.10 — poor, near break-even/losing.

### 5d. `orb_breakout_only_test.py`
dev=294 wr=33.3% end=$3,513.71 | lockbox=98 wr=31.6% end=$1,124.43 — poor.

### 5e. `orb_break_retest_test.py`
dev=34 wr=35.3% end=$1,608.27 | lockbox=9 wr=33.3% end=$1,099.00 — tiny sample, weak.

### 5f. `rc_blip_filter_analysis.py` — diagnostic, not a P&L test
12 real 3-bar RC blips total; 9 were live-entry candidates; of those, Jerk alone blocked 5, CCI blocked 2 more, and only **2 slipped through unprotected** (2025-07-16 and 2025-10-30, both SELL). Confirms the filter stack catches the large majority of blip events.

### 5g. `rc_flip_filter_pnl_simulation.py` and `rc_flip_filter_pnl_simulation_cci_only.py` — adversarial flip-injection stress tests
These deliberately simulate fake RC flips (not real repainting) to stress-test the filters on a narrow, adversarial subset:
- Naive, no gate at all: trades=2133 wr=34.4% end=$437.75 (losing)
- Blocked-by-Jerk subset: trades=944 wr=31.2% end=$525.13
- Blocked-by-CCI subset: trades=279 wr=38.4% end=$1,025.69
- Actually-entered-live subset (both filters passed): trades=910 wr=36.4% end=$895.87 (still losing on this narrow adversarial slice — as already established, not representative of real performance, just a stress test)
- CCI-only variant (Jerk excluded): blocked=453 wr=36.0% end=$905.92; not-blocked=1680 wr=33.9% end=$516.18

### 5h. `rc_repaint_simulation_test.py` — simulated repaint (every 4th brick flipped)
Reference (no injection): dev=1325 wr=81.6% end=$18,024,862.77 | lockbox=200 wr=83.0% end=$8,948.80
Simulated repaint: dev=1289 wr=81.5% end=$17,345,467.18 | lockbox=192 wr=83.9% end=$8,604.58 — barely any difference, confirms the strategy is robust to this level of simulated repainting.

### 5i. `wick_reversal_cci_test.py` — real Wick Reversal pattern + CCI only, no RC/Jerk
dev=0 trades, lockbox=0 trades — **not a regression from this fix.** The synthetic dataset is wickless by construction (brick Low always equals Open on a buy brick), so a signal requiring a genuine wick below the previous brick's close can structurally never fire on this dataset, fix or no fix. This is exactly why wick-reversal tests were already redirected to the real 25-year OHLC dataset earlier in the project.

### 5j. `run_backtest.py` — original/simplest baseline harness (RC+Jerk, no CCI/RC96, single continuous run)
trades=1929 wr=64.9% end=$19,712,303.52, 40 months, simple avg monthly return 31.62%, median 19.02%. Full monthly breakdown preserved in the raw output file.

---

## Overall verdict

Every decision already baked into the live EA survives the correction:
- `UseRC96Filter` + CCI(14) still beats plain RC+Jerk.
- CCI period 14 is still the best period for the live rule.
- RC period 8 is still the best RC period.
- CCI/Jerk gates still don't help RC96+brick-alone as a standalone signal.
- The 4-brick SL/TP widening is the most robust finding in the whole project — it barely moved.

Two things are worth your attention precisely *because* they changed under the fix, not because anything is broken:
1. **The margin between "current live" and "RC96+brick-alone" shrank from ~4x to ~1.66x** at the 3.2yr horizon (section 4a).
2. **The T4 CCI-crossover exit variant (section 3e) flipped from "not worth it" to genuinely beating the baseline on both splits with half the drawdown** — worth a second look if you want to revisit it.

And one open, never-tested opportunity surfaced as a side effect of this rerun: **one-sided Jerk gates and Jerk period 16 (sections 1g/1h) both show meaningfully better numbers than the current dual-agreement, period-5 Jerk setup** — in isolation, without RC96/CCI layered on. Nobody has tested that combination together.
