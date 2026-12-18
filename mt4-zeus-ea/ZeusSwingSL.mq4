// +------------------------------------------------------------------+
// ZeusSwingSL.mq4 -- STRATEGY-TESTER-ONLY TEST BUILD.
// Full copy of the live ZeusAI.mq4 (same entry engine: CCI latched
// trigger + brick + RC(RC_SecondaryPeriod) agreement + Jerk gate, same
// CCI arm/trigger + T4 RC+CCI(live)+brick exits, same Re-Entry Mode)
// with ONE change: the FIXED StopLossPoints/TP1-3 ladder is replaced by
// a STRUCTURAL stop -- traditional swing-trading risk placement instead
// of a fixed point distance.
//
// For a buy: SL sits just beyond (SLBufferPoints) the last confirmed
// HIGHER LOW (the most recent swing low that closed above the swing
// low before it -- same fractal detection and HL/LH classification
// MarketStructureHHLL.mq4/HHLL_SwingEA.mq4 already use). For a sell:
// SL sits just beyond the last confirmed LOWER HIGH. The resulting
// distance (entry to that stop) is R; TP1/TP2/TP3 are then 1R/2R/3R,
// preserving the same ratio shape the live EA already uses, just
// DYNAMIC per trade instead of fixed -- T4 stays an uncapped runner.
//
// NEVER skips an entry for lack of structure -- this EA takes EXACTLY
// the same trades as the live ZeusAI.mq4 (same entry gate, untouched),
// only the SL/TP SIZE differs per trade. If no confirmed HL/LH anchor
// is usable (the common case -- confirmation lags live price by
// SwingLookback bricks, so by the time the entry gate fires, price has
// often already moved past the last CONFIRMED pivot), it falls back to
// the lowest Low/highest High over StructureFallbackBars recent
// bricks, then to a fixed 2-brick distance as a last resort.
// MinSLDistancePoints is likewise a floor (widens a too-tight stop),
// never a reason to skip. See ComputeStructuralSLTP()'s own comment.
//
// The AI path (UseZeusAI, off by default) is UNCHANGED and untouched --
// its SL/TP table is self-contained and never read StopLossPoints/
// TP1-4 in the first place, so this experiment doesn't affect it either
// way. StopLossPoints/TP1-4 inputs are kept in the file (used only by
// the AI path and an unrelated restart-recovery fallback) but the
// NON-AI entry path (both the normal entry check and Re-Entry Mode) no
// longer reads them -- it uses the structural computation instead.
//
// Distinct MagicNumber (112299) so this never collides with the live
// ZeusAI.mq4 or any other test build in this project.
// +------------------------------------------------------------------+

// +------------------------------------------------------------------+
// TRADE LOGGER
// Writes all open and closed trade data to a JSON file
// The MT4 Trade Tracker desktop app reads this file in real time
// +------------------------------------------------------------------+
void LogTrades()
{
   // Strategy Tester only -- the desktop tracker app this feeds is a
   // LIVE-trading companion, nothing reads this file during a backtest.
   // Without this, every closed brick rescanned the EA's ENTIRE closed-
   // order history (OrdersHistoryTotal(), unbounded, growing all
   // backtest long) and rewrote the whole JSON file from scratch --
   // tens of thousands of times over a long backtest, an O(n^2) cost
   // that compounds the more trades/history there are, and the more
   // backtests run in one session without the terminal restarting.
   if(IsTesting()) return;
   if(!EnableTradeLog) return;

   int fh = FileOpen(LogFileName, FILE_WRITE|FILE_TXT|FILE_COMMON);
   if(fh == INVALID_HANDLE) return;

   string json = "{\n";
   json += "  \"timestamp\": \"" +
           TimeToStr(TimeCurrent(), TIME_DATE|TIME_SECONDS) + "\",\n";
   json += "  \"account_balance\": " +
           DoubleToStr(AccountBalance(), 2) + ",\n";
   json += "  \"account_equity\": "  +
           DoubleToStr(AccountEquity(),  2) + ",\n";

   // --- OPEN TRADES ---
   json += "  \"open_trades\": [\n";
   bool firstOpen = true;
   for(int i = 0; i < OrdersTotal(); i++)
   {
      if(!OrderSelect(i, SELECT_BY_POS, MODE_TRADES)) continue;
      if(OrderMagicNumber() != MagicNumber || OrderSymbol() != Symbol()) continue;

      if(!firstOpen) json += ",\n";
      firstOpen = false;

      // Get virtual SL and TP from arrays
      double vsl = 0, vtp = 0;
      for(int v = 0; v < vCount; v++)
      {
         if(vTicket[v] == OrderTicket())
         { vsl = vSL[v]; vtp = vTP[v]; break; }
      }

      double curPrice = (OrderType() == OP_BUY) ? Bid : Ask;
      json += "    {\n";
      json += "      \"ticket\": "        + IntegerToString(OrderTicket())                       + ",\n";
      json += "      \"type\": \""       + (OrderType()==OP_BUY ? "BUY" : "SELL")              + "\",\n";
      json += "      \"lots\": "          + DoubleToStr(OrderLots(), 2)                          + ",\n";
      json += "      \"entry\": "         + DoubleToStr(OrderOpenPrice(), 3)                     + ",\n";
      json += "      \"open_time\": \""  + TimeToStr(OrderOpenTime(), TIME_DATE|TIME_SECONDS)   + "\",\n";
      json += "      \"virtual_sl\": "    + DoubleToStr(vsl, 3)                                  + ",\n";
      json += "      \"virtual_tp\": "    + DoubleToStr(vtp, 3)                                  + ",\n";
      json += "      \"current_price\": " + DoubleToStr(curPrice, 3)                             + ",\n";
      json += "      \"profit\": "        + DoubleToStr(OrderProfit(), 2)                        + ",\n";
      json += "      \"swap\": "          + DoubleToStr(OrderSwap(), 2)                          + "\n";
      json += "    }";
   }
   json += "\n  ],\n";

   // --- CLOSED TRADES ---
   // Force MT4 to load full account history into memory
   // Without this, OrdersHistoryTotal() may only return recent orders
   RefreshRates();

   json += "  \"closed_trades\": [\n";
   bool firstClosed = true;
   int histTotal = OrdersHistoryTotal();
   for(int i = histTotal - 1; i >= 0; i--)
   {
      if(!OrderSelect(i, SELECT_BY_POS, MODE_HISTORY)) continue;
      if(OrderMagicNumber() != MagicNumber || OrderSymbol() != Symbol()) continue;

      if(!firstClosed) json += ",\n";
      firstClosed = false;

      json += "    {\n";
      json += "      \"ticket\": "        + IntegerToString(OrderTicket())                         + ",\n";
      json += "      \"type\": \""       + (OrderType()==OP_BUY ? "BUY" : "SELL")                + "\",\n";
      json += "      \"lots\": "          + DoubleToStr(OrderLots(), 2)                            + ",\n";
      json += "      \"entry\": "         + DoubleToStr(OrderOpenPrice(), 3)                       + ",\n";
      json += "      \"exit\": "          + DoubleToStr(OrderClosePrice(), 3)                      + ",\n";
      json += "      \"open_time\": \""  + TimeToStr(OrderOpenTime(),  TIME_DATE|TIME_SECONDS)    + "\",\n";
      json += "      \"close_time\": \"" + TimeToStr(OrderCloseTime(), TIME_DATE|TIME_SECONDS)    + "\",\n";
      json += "      \"profit\": "        + DoubleToStr(OrderProfit(), 2)                          + ",\n";
      json += "      \"swap\": "          + DoubleToStr(OrderSwap(), 2)                            + ",\n";
      json += "      \"comment\": \""    + OrderComment()                                         + "\"\n";
      json += "    }";
   }
   json += "\n  ]\n";
   json += "}\n";

   FileWriteString(fh, json);
   FileClose(fh);
}
// +------------------------------------------------------------------+
// |   Zeus EA                                                         |
// |   VIRTUAL SL/TP + PERSISTENT STATE (survives MT4 restart)        |
// |                                                                  |
// |   Three-way agreement rule: RC(96) (RC_SecondaryPeriod), CCI       |
// |   (native iCCI(): CCI_BuyThreshold/CCI_SellThreshold triggers), and the |
// |   just-closed brick must ALL agree on the same direction before   |
// |   entry is permitted (UseRC96Filter drops RC96 out of the vote    |
// |   when off). Jerk is back in too, as an additional entry GATE     |
// |   (normal/momentum sign: Jerk>0=buy, Jerk<0=sell, UseJerkFilter)   |
// |   -- not a direction source, same role RC96 plays. No RC(8), no   |
// |   RC(6) anywhere in this file.                                    |
// |                                                                  |
// |   All SL, BE, and TP checks fire at candle close only.          |
// |   Shared exit (all legs): the virtual SL, the virtual TP, or a   |
// |   CCI ARM/TRIGGER sequence against the open direction. Reaching  |
// |   the OPPOSITE side of zero only ARMS the exit (stays open); CCI |
// |   then crossing back to the position's OWN side, confirmed by a  |
// |   REVERSAL brick (printing AGAINST the open direction), is what  |
// |   actually closes it. A position rides out RC96/brick drift      |
// |   while merely armed; only CCI's own round trip plus the final   |
// |   reversal-brick confirmation matters.                           |
// |                                                                  |
// |   T4 ONLY gets one more exit on top of the shared ones above:    |
// |   RC(96) AND CCI BOTH currently against T4's own direction,      |
// |   confirmed by a reversal brick -- a direct current-state check, |
// |   no arming needed. T1-T3 never use this, only their own TP plus |
// |   the shared exits above.                                        |
// |                                                                  |
// |   SAME-DIRECTION RE-ENTRY BLOCK: once a batch closes via the CCI |
// |   arm/trigger exit SPECIFICALLY, that direction is BLOCKED from  |
// |   opening again until the OPPOSITE direction's full entry        |
// |   condition fires at least once -- that exit's own closing       |
// |   condition can otherwise be identical to a fresh entry signal   |
// |   in the same direction, causing an immediate close-then-reopen  |
// |   loop on the same bar. SL and TP closes are NOT affected -- they|
// |   always allow an immediate same-direction re-entry.             |
// |                                                                  |
// |   Money management:                                              |
// |   3% total risk per signal split across 4 trades:               |
// |   T1=20%  T2=25%  T3=25%  T4=30%                               |
// |   Larger size on T4 (the runner) for maximum trend capture.      |
// |                                                                  |
// |   Break-even moves SL to entry candle close price.              |
// |   No buffer needed - all checks are at candle close.            |
// |                                                                  |
// |   Gap handling: if price gaps over SL the trade closes on        |
// |   that same candle close - no separate gap logic needed.         |
// |                                                                  |
// |   ReadyToTrade: no longer waits for anything on a fresh attach   |
// |   (the restart RC/flip wait was removed). It still gets set      |
// |   false after a MANUAL close, where re-entry waits for CCI's      |
// |   zero-line to flip once (the same role Jerk's flip used to       |
// |   play).                                                          |
// +------------------------------------------------------------------+
#property strict
#include "zeus_ai_weights.mqh"

// +------------------------------------------------------------------+
// ZEUS AI: trained DQN that picks WHICH stop-loss/take-profit profile
// to use per trade (9 choices) or skips the signal entirely, instead of
// the fixed StopLossPoints/TP1-4 below. TotalRiskPercent stays the one
// untouchable constraint -- GetLotSize always recomputes lot size so the
// dollar risk per leg is exactly TotalRiskPercent * weight%, whichever
// stop distance is chosen. The forward pass (zeus_ai_weights.mqh) is a
// direct, numerically-verified port of the trained PyTorch weights -- see
// export_dqn_to_mql4.py in the backtest repo for the verification.
// +------------------------------------------------------------------+
input bool   UseZeusAI            = false;  // OFF until retrained on jerk_value -- current zeus_ai_weights.mqh was trained on rmc_value, now removed. Off = fixed StopLossPoints/TP1-4.
input double AI_QuotaTargetPct    = 10.0;   // Trailing-window equity growth target %, matches training
input int    AI_QuotaWindowDays   = 30;     // Trailing window length in days, matches training

double   AI_RefBalance     = 0;
string   AI_RefBalanceFile = "";  // built in OnInit(), once MagicNumber (declared below) is in scope
datetime aiEquityTime[];
double   aiEquityValue[];
int      aiEquityCount = 0;
#define  AI_MAX_EQUITY_HISTORY 5000
string   AI_EquityFile = "";      // built in OnInit(), same reason

input double TotalRiskPercent      = 3.0;   // Total risk % per signal
input int    StopLossPoints        = 300;   // SL in points (300 = 30 pips = 1.5 bricks on a 3-digit broker) -- scaled to 0.75x the user's own 40-pip default per optimize_defaults.py's stability sweep: paired with CCI +-60/RC(8)/soft-relatch-off above, this scale was the strongest candidate on held-out lockbox data of EVERYTHING tried this session, including a from-scratch DQN retrain (quota_environment_v4.py) -- better ending equity AND lower drawdown than both the 1.0x-scale defaults and the learned AI policy.
input int    TP1                   = 300;   // T1 TP in points (1.5 bricks, same 1x-of-SL ratio)
input int    TP2                   = 600;   // T2 TP in points (3 bricks, same 2x-of-SL ratio)
input int    TP3                   = 900;   // T3 TP in points (4.5 bricks, same 3x-of-SL ratio)
input int    TP4                   = 0;     // T4 TP (0 = no TP, runner) -- unchanged, still uncapped. NOTE: StopLossPoints/TP1-3 above are now UNUSED by the non-AI entry path in this file -- see header comment. Still read by the AI path's own table and an unrelated restart-recovery fallback.
input int    SwingLookback         = 5;     // TEST BUILD: bars required on EACH side to confirm a swing high/low (same fractal detection as MarketStructureHHLL.mq4/HHLL_SwingEA.mq4). Confirmation lags by this many bricks, same as those files.
input int    SLBufferPoints        = 50;    // TEST BUILD: SL sits this many points BEYOND the swing pivot (5 pips default) -- "just higher/lower than," not exactly at it.
input int    MinSLDistancePoints   = 100;   // TEST BUILD: a FLOOR, not a skip -- if the resulting structural SL distance (entry to pivot+buffer) is below this, it's widened to this minimum. The entry always still happens.
input int    StructureFallbackBars = 50;    // TEST BUILD: when no latched HL/LH is usable (the common case -- see ComputeStructuralSLTP()'s comment), the lowest Low/highest High over this many recent bricks is used instead, so an entry is NEVER skipped for lack of structure.
input int    BrickSizePoints       = 200;   // 20-pip bricks on a 3-digit broker = 200 points. TP triggers on BRICK COUNT (tpPoints/BrickSizePoints FAVORABLE bricks closed since entry -- only bricks printing in the trade's own direction count, a pullback brick against the position does not), not price. SL (pre-breakeven) triggers the same way on ADVERSE bricks, but WEIGHTED: see SLBricksFromPoints() -- the first adverse brick is always a Renko reversal brick (2x the normal brick distance), so fewer adverse bricks are needed than the naive tpPoints/BrickSizePoints count.
input bool   Trade1Enabled         = true;
input bool   Trade2Enabled         = true;
input bool   Trade3Enabled         = true;
input bool   Trade4Enabled         = true;
input int    CCI_Period            = 14;    // standard CCI period. CCI is now the SOLE direction source for both entry and exit, triggered by CCI_BuyThreshold/CCI_SellThreshold below (a neutral zone in between gives no direction). Uses MT4's native built-in iCCI() -- same formula as MetaQuotes' stock CCI.mq4 (typical price, 0.015 constant), no custom indicator needed.
input double CCI_BuyThreshold       = -60;  // CCI at or below this level triggers the buy side (CCI_Dir()'s latch, and CCI_LiveDir()'s instantaneous check for T4's exit). Lowered from -100 to -60 per optimize_defaults.py's stability sweep (see RC_SecondaryPeriod below) -- validated on held-out lockbox data: same equity, less than half the drawdown of the old -100/100 default.
input double CCI_SellThreshold      = 60;   // CCI at or above this level triggers the sell side. Lowered from 100 to 60, same sweep.
input bool   UseRC96Filter         = true;  // Gate (not a direction source): require RC(RC_SecondaryPeriod) to AGREE with the CCI+brick entry direction before entry is permitted -- the OVERALL TREND filter. Entry-only -- NOT part of the exit.
input int    RC_SecondaryPeriod    = 8;     // the only RC period left in this file -- used solely as the UseRC96Filter overall-trend confirmation. Changed from 14 to 8 per optimize_defaults.py's stability sweep over the real 27-year dataset: CCI threshold +-60 paired with RC(8) and soft-relatch OFF was the most robust combination on held-out lockbox data (same-or-better equity, roughly half the drawdown of the prior +-100/RC(14)/soft-relatch-on defaults). A 0.75x SL/TP scale (30/30/60/90 points) scored even higher on lockbox profit at a still-lower-than-baseline drawdown, if more aggressive growth is wanted -- see chat.
input bool   UseCCISoftRelatch     = false; // If true: the moment brick direction AND RC(RC_SecondaryPeriod) already agree on a NEW direction, and CCI's raw (unlatched) sign also agrees, CCI_Dir()'s latch is relatched to that direction immediately -- even though CCI hasn't round-tripped through the opposite CCI_BuyThreshold/CCI_SellThreshold extreme yet. Fixes missed entries where price/brick/RC had already moved on but CCI's latch was still stuck on a stale earlier spike. Defaulted OFF per the same stability sweep -- combined with the lowered +-60 threshold above, soft-relatch consistently produced WORSE (not better) drawdown on held-out data, likely from overtrading once CCI already relatches easily on its own at a tighter threshold. False restores the old behavior (latch only ever changes on a full extreme touch).
input bool   UseJerkFilter         = true;  // Gate (not a direction source): require Jerk to AGREE with the CCI+brick entry direction (Jerk>0=buy, Jerk<0=sell -- normal/momentum sign) before entry is permitted. Entry-only -- NOT part of the exit.
input string Jerk_IndicatorName    = "Jerk Indicator"; // exact name iCustom() loads by -- include a subfolder prefix (e.g. "Market\\Jerk Indicator") if it's not directly in MQL4/Indicators
input int    Jerk_PolarityCriterion = 0;    // confirmed via Jerk_Probe.mq4: matches "Signal Polarity Criterion" = Jerk_Acceleration
input int    Jerk_PriceData         = 1;    // confirmed via Jerk_Probe.mq4: matches "Select Price Data" = Bar_Close
input int    Jerk_LPD_Period        = 5;    // must match the real Jerk Indicator's LPD Period input
input int    Jerk_Buffer            = 5;    // confirmed buffer index -- the only colored (DeepSkyBlue) line
input double Jerk_ClampMax          = 25.0; // raw value is clamped to +-this before use, matching the indicator's own fixed scale
input bool   AllowNewEntries       = true;  // Uncheck to pause entries after manual close
input bool   ReEntryMode           = true;  // If true (default): after SL closes a batch for ANY reason, reopen the SAME direction, unconditionally (no CCI/RC96/Jerk/brick check), the moment a closed brick's price comes back to that batch's original entry price. False disables this entirely.
input bool   BypassRenkoResetGate   = false; // TESTER ONLY: skip the Renko-reset unlock handshake (leave false for live)
input int    RenkoResetTimeoutSeconds = 60; // Auto-unlock entries if Renko Reset script hasn't run within this many seconds
input double MaxLotsPerTrade       = 50.0;  // Broker max lot size per trade
input bool   KeepTradesOverWeekend = true;
input int    MarketCloseHour       = 21;
input int    MarketCloseMinute     = 55;
input int    MagicNumber           = 112299; // distinct from the live ZeusAI.mq4's 112233 -- this is the structural-swing-SL TEST build
input int    Slippage              = 3;
// Risk weight per trade leg - must sum to 100
// T4 is the runner (no TP) so gets the largest allocation
input int    T1_Weight             = 20;   // T1 risk weight % (hits TP1 then closes)
input int    T2_Weight             = 25;   // T2 risk weight % (hits TP2 then closes)
input int    T3_Weight             = 25;   // T3 risk weight % (hits TP3 then closes)
input int    T4_Weight             = 30;   // T4 risk weight % (runner - no TP)
// Trade Logger
input bool   EnableTradeLog        = true;  // Write trade log for desktop tracker
input string LogFileName           = "MT4_TradeLog.json"; // Log file name

datetime lastBarTime    = 0;
bool BreakEvenTriggered = false;
bool T1_WasOpen         = false;

// CCI exit "arm/trigger" state: a position does NOT close the first time
// CCI reaches the opposite side of its own open direction -- that only
// ARMS it. It closes on the SECOND crossing, back to the position's own
// side, brick-confirmed. Persisted like BreakEvenTriggered/T1_WasOpen so
// a restart mid-arm doesn't lose the state. Reset to false whenever flat.
bool CCIArmedForExit    = false;

// Same-direction re-entry block: once a batch closes via the CCI
// arm/trigger exit specifically (NOT via SL or TP -- those allow an
// immediate same-direction re-entry, per request), that direction is
// BLOCKED from opening a fresh batch again until the OPPOSITE
// direction's full entry condition fires at least once (a genuine
// opposing signal, not just a round-trip in the same trend) --
// prevents the close-then-immediately-reopen-same-direction chop the
// arm/trigger exit and the entry condition can otherwise produce
// together (both become true on the same bar). 0 = nothing blocked.
// Set only inside the CCI ARM/TRIGGER + BRICK EXIT block. Persisted so
// it survives a restart.
int  BlockedDir         = 0;

// TEST BUILD: swing-structure state, same tracking HHLL_SwingEA.mq4
// uses. lastSwingHigh/lastSwingLow track the most recent CONFIRMED
// swing point of each type, regardless of classification -- used only
// to classify the NEXT one. lastHLPrice/lastLHPrice track the most
// recent swing low classified as a HIGHER LOW / swing high classified
// as a LOWER HIGH specifically -- these are what ComputeStructuralSLTP()
// anchors the stop to. Not persisted (Strategy-Tester-only, same
// precedent as HHLL_SwingEA.mq4) -- OnInit() bootstraps all four by
// scanning back through recent history once.
double lastSwingHigh = 0; bool haveLastHigh = false;
double lastSwingLow  = 0; bool haveLastLow  = false;
double lastHLPrice   = 0; bool haveHL       = false;
double lastLHPrice   = 0; bool haveLH       = false;

// Re-Entry Mode (ReEntryMode input): once an SL closes a batch, for ANY
// reason (pre-breakeven brick-count, post-breakeven live-tick, or the
// chart-not-settled price fallback), the direction and original entry
// price of that batch are remembered here. The moment a closed brick's
// price reaches back to ReEntryPrice, a fresh batch reopens in
// ReEntryDirection -- unconditionally, skipping the normal CCI/RC96/
// Jerk/brick entry checks entirely, since the whole point is "the same
// setup, retried," not a fresh independent signal. 0 = nothing pending.
// Cleared (along with BlockedDir) the instant ANY new batch opens in
// OpenAll(), so a stale pending re-entry from before some unrelated
// trade opened can never fire later. Persisted so it survives a restart.
int    ReEntryDirection = 0;
double ReEntryPrice     = 0;

// Latched CCI trigger direction -- see CCI_Dir()'s declaration comment.
// 0 = no CCI_BuyThreshold/CCI_SellThreshold crossover has ever happened
// yet. Persisted so it
// survives a restart, same as every other piece of EA-wide state.
int CCILatchedDir = 0;

// knownTickets array tracks open trades for manual close detection

// ReadyToTrade: true immediately on a fresh attach with no open trades --
// the old restart RC/flip wait was removed entirely. Still gated by
// the Renko-reset handshake (GATE 3, via ManualUnlocked, independent of
// this flag now) and by StartupLockout's timer when trades were already
// open on restart. Goes false again only after a manual close, and is
// re-armed by CCI's zero-line flipping -- see WaitingForNewCycle.
bool ReadyToTrade         = false;

// Entry and exit are gated by the just-closed brick direction (matching the
// trade) and CCI. No multi-brick confirmation state is needed.

// Startup lockout - prevents acting on corrupted Renko after restart
bool     StartupLockout    = false;
datetime StartupTime       = 0;   // wall-clock, for the human-readable log line only
int      StartupTickCount  = 0;   // GetTickCount() snapshot - what elapsed is actually measured against
bool     ManualUnlocked    = false;
string   UNLOCK_FLAG       = "renko_ready.txt";
int      LOCKOUT_MINUTES   = 2;

// Chart-settle guard for the brick-count SL/TP triggers specifically.
// Set unconditionally at every OnInit() (unlike StartupTickCount, which
// only gets set when trades were already open). iBarShift()-based brick
// counting needs the WHOLE bar history back to each trade's entry time to
// be intact -- unlike the old price-only checks, it can be fooled by an
// offline Renko chart that hasn't finished rebuilding yet right after a
// restart, which this project has hit before in other contexts. During
// this window, CheckVirtualSL()/CheckVirtualTP() fall back to the
// informational price levels (vSL/vTP) instead of trusting brick counts.
int      ChartSettleTickCount = 0;
int      CHART_SETTLE_SECONDS = 120; // same duration as LOCKOUT_MINUTES, for consistency

// Renko-reset manual-unlock gate (no open trades on attach): tracks when the
// gate started waiting so it can auto-release after RenkoResetTimeoutSeconds
// if the Renko Reset script isn't run in time -- see Gate 3 in OnTick().
datetime NoTradesGateStartTime = 0;

// Manual close detection
// Tracks open tickets - if one disappears without EA closing it = manual close.
// Re-entry after a manual close now waits for CCI's zero-line to flip once
// (the same role Jerk's flip used to play, before Jerk was removed).
bool     WaitingForNewCycle    = false;
int      CCICycleWaitDirection = 0;
bool     CycleSawOpposite      = false;
int      knownTickets[];
int      knownTicketCount      = 0;

// +------------------------------------------------------------------+
// VIRTUAL SL/TP STORAGE
// +------------------------------------------------------------------+
#define MAX_TRADES 10
int    vTicket[MAX_TRADES];
double vSL[MAX_TRADES];        // informational pre-breakeven; the REAL post-breakeven stop price (vSLBricks no longer applies once BreakEvenTriggered)
int    vSLBricks[MAX_TRADES];  // the ACTUAL pre-breakeven stop trigger: weighted adverse bricks closed since entry, not price
double vTP[MAX_TRADES];        // informational only now -- see vTPBricks
int    vTPBricks[MAX_TRADES];  // the ACTUAL take-profit trigger: bricks closed since entry, not price
double vBEPrice[MAX_TRADES];
int    vCount = 0;

// +------------------------------------------------------------------+
// GlobalVariable name helpers
// +------------------------------------------------------------------+
string GV_SL(int ticket)  { return "EA_VSL_"  + IntegerToString(MagicNumber) + "_" + IntegerToString(ticket); }
string GV_TP(int ticket)  { return "EA_VTP_"  + IntegerToString(MagicNumber) + "_" + IntegerToString(ticket); }
string GV_BE(int ticket)  { return "EA_VBE_"  + IntegerToString(MagicNumber) + "_" + IntegerToString(ticket); }
string GV_BEF()           { return "EA_BEF_"  + IntegerToString(MagicNumber); }
string GV_T1()            { return "EA_T1_"   + IntegerToString(MagicNumber); }
string GV_ARM()           { return "EA_ARM_"  + IntegerToString(MagicNumber); }
string GV_BLOCK()         { return "EA_BLOCK_" + IntegerToString(MagicNumber); }
string GV_CCILATCH()      { return "EA_CCILATCH_" + IntegerToString(MagicNumber); }
string GV_REDIR()         { return "EA_REDIR_" + IntegerToString(MagicNumber); }
string GV_REPRICE()       { return "EA_REPRICE_" + IntegerToString(MagicNumber); }

// +------------------------------------------------------------------+
// STATE FILE PERSISTENCE
// GlobalVariables are wiped by the Renko-reset procedure run after
// restarts, which destroys virtual SL/TP and orphans open trades.
// We mirror all virtual state to a file (FILE_COMMON) so it survives
// both MT4 restarts AND the reset script. The file is the source of
// truth on restore; GlobalVariables and comment-based recalculation
// remain only as last-resort fallbacks.
// +------------------------------------------------------------------+
string StateFileName()
{
   return "Zeus_state_" + IntegerToString(MagicNumber) + ".csv";
}

// Write every tracked ticket's virtual state to the state file.
void SaveStateToFile()
{
   int h = FileOpen(StateFileName(), FILE_WRITE|FILE_CSV|FILE_COMMON, ',');
   if(h == INVALID_HANDLE)
   {
      Print("EA: WARNING - could not write state file err=", GetLastError());
      return;
   }
   // header
   FileWrite(h, "ticket", "vsl", "vtp", "vbe");
   for(int i = 0; i < vCount; i++)
      FileWrite(h, vTicket[i],
                   DoubleToStr(vSL[i], Digits),
                   DoubleToStr(vTP[i], Digits),
                   DoubleToStr(vBEPrice[i], Digits));
   FileClose(h);
}

// Look up a ticket's saved TP/SL/BE from the state file.
// Returns true and fills out-params if found.
bool LoadTicketFromFile(int ticket, double &outSL, double &outTP, double &outBE)
{
   int h = FileOpen(StateFileName(), FILE_READ|FILE_CSV|FILE_COMMON, ',');
   if(h == INVALID_HANDLE) return false;
   bool found = false;
   // skip header (4 fields)
   for(int skip = 0; skip < 4 && !FileIsEnding(h); skip++) FileReadString(h);
   while(!FileIsEnding(h))
   {
      int    tk = (int)StringToInteger(FileReadString(h));
      if(FileIsEnding(h)) break;
      double sl = StringToDouble(FileReadString(h));
      double tp = StringToDouble(FileReadString(h));
      double be = StringToDouble(FileReadString(h));
      if(tk == ticket)
      {
         outSL = sl; outTP = tp; outBE = be;
         found = true;
         break;
      }
   }
   FileClose(h);
   return found;
}

// +------------------------------------------------------------------+
void VirtualStore(int ticket, double sl, int slBricks, double tp, int tpBricks, double bePrice)
{
   for(int i = 0; i < vCount; i++)
   {
      if(vTicket[i] == ticket)
      {
         vSL[i]       = sl;
         vSLBricks[i] = slBricks;
         vTP[i]       = tp;
         vTPBricks[i] = tpBricks;
         vBEPrice[i]  = bePrice;
         GlobalVariableSet(GV_SL(ticket), sl);
         GlobalVariableSet(GV_TP(ticket), tp);
         GlobalVariableSet(GV_BE(ticket), bePrice);
         SaveStateToFile();
         return;
      }
   }
   if(vCount < MAX_TRADES)
   {
      vTicket[vCount]   = ticket;
      vSL[vCount]       = sl;
      vSLBricks[vCount] = slBricks;
      vTP[vCount]       = tp;
      vTPBricks[vCount] = tpBricks;
      vBEPrice[vCount]  = bePrice;
      vCount++;
      GlobalVariableSet(GV_SL(ticket), sl);
      GlobalVariableSet(GV_TP(ticket), tp);
      GlobalVariableSet(GV_BE(ticket), bePrice);
      SaveStateToFile();
   }
}

// +------------------------------------------------------------------+
void RemoveKnownTicket(int ticket)
{
   // Remove ticket from known set so manual close detector
   // does not flag EA-closed tickets as manual closes
   for(int i = 0; i < knownTicketCount; i++)
   {
      if(knownTickets[i] == ticket)
      {
         for(int j = i; j < knownTicketCount - 1; j++)
            knownTickets[j] = knownTickets[j+1];
         knownTicketCount--;
         ArrayResize(knownTickets, knownTicketCount);
         return;
      }
   }
}

void VirtualRemove(int ticket)
{
   GlobalVariableDel(GV_SL(ticket));
   GlobalVariableDel(GV_TP(ticket));
   GlobalVariableDel(GV_BE(ticket));
   for(int i = 0; i < vCount; i++)
   {
      if(vTicket[i] == ticket)
      {
         for(int j = i; j < vCount - 1; j++)
         {
            vTicket[j]   = vTicket[j+1];
            vSL[j]       = vSL[j+1];
            vSLBricks[j] = vSLBricks[j+1];
            vTP[j]       = vTP[j+1];
            vTPBricks[j] = vTPBricks[j+1];
            vBEPrice[j]  = vBEPrice[j+1];
         }
         vCount--;
         SaveStateToFile();
         return;
      }
   }
}

// +------------------------------------------------------------------+
double VirtualGetSL(int ticket)
{
   for(int i = 0; i < vCount; i++)
      if(vTicket[i] == ticket) return vSL[i];
   return 0;
}

// The pre-breakeven stop trigger: weighted adverse bricks closed since
// entry (0 = unknown/none). See CheckVirtualSL() and
// SLBricksFromPoints() for the weighting rationale.
int VirtualGetSLBricks(int ticket)
{
   for(int i = 0; i < vCount; i++)
      if(vTicket[i] == ticket) return vSLBricks[i];
   return 0;
}

double VirtualGetTP(int ticket)
{
   for(int i = 0; i < vCount; i++)
      if(vTicket[i] == ticket) return vTP[i];
   return 0;
}

// The actual TP trigger: how many bricks must close since entry (0 = no
// target, a runner leg). See CheckVirtualTP().
int VirtualGetTPBricks(int ticket)
{
   for(int i = 0; i < vCount; i++)
      if(vTicket[i] == ticket) return vTPBricks[i];
   return 0;
}

double VirtualGetBEPrice(int ticket)
{
   for(int i = 0; i < vCount; i++)
      if(vTicket[i] == ticket) return vBEPrice[i];
   return 0;
}

void VirtualUpdateSL(int ticket, double newSL)
{
   for(int i = 0; i < vCount; i++)
   {
      if(vTicket[i] == ticket)
      {
         vSL[i] = newSL;
         GlobalVariableSet(GV_SL(ticket), newSL);
         return;
      }
   }
}

// +------------------------------------------------------------------+
// RestoreStateFromGlobalVariables
// +------------------------------------------------------------------+
void RestoreStateFromGlobalVariables()
{
   vCount = 0;
   bool tradesFound = false;

   for(int i = 0; i < OrdersTotal(); i++)
   {
      if(!OrderSelect(i, SELECT_BY_POS, MODE_TRADES)) continue;
      if(OrderMagicNumber() != MagicNumber || OrderSymbol() != Symbol()) continue;

      int ticket = OrderTicket();
      tradesFound = true;

      double savedSL = 0, savedTP = 0, savedBE = 0;

      // Source 1 (most reliable): state file. Survives MT4 restart AND
      // the Renko-reset script that wipes GlobalVariables.
      bool fromFile = LoadTicketFromFile(ticket, savedSL, savedTP, savedBE);
      if(fromFile)
         Print("EA: ticket ", ticket, " state restored from file.");

      // Source 2: GlobalVariables (if file missing/incomplete)
      if(savedSL == 0 && GlobalVariableCheck(GV_SL(ticket)))
         savedSL = GlobalVariableGet(GV_SL(ticket));
      if(savedTP == 0 && GlobalVariableCheck(GV_TP(ticket)))
         savedTP = GlobalVariableGet(GV_TP(ticket));
      if(savedBE == 0 && GlobalVariableCheck(GV_BE(ticket)))
         savedBE = GlobalVariableGet(GV_BE(ticket));

      // Fallback: recalculate SL from open price if still unknown. TEST
      // BUILD: there's no fixed StopLossPoints here anymore (SL is
      // computed per-trade from swing structure at entry time, not
      // recoverable from a bare ticket after both the state file AND
      // GlobalVariables are gone) -- falls back to the same fixed
      // 2-brick last-resort distance ComputeStructuralSLTP() itself
      // uses when no structure is available. Practically unreachable in
      // Strategy Tester (no real restarts mid-run); only relevant for
      // actual live use after a double state-loss.
      if(savedSL == 0)
      {
         int fallbackSLPts = BrickSizePoints * 2;
         if(OrderType() == OP_BUY)
            savedSL = NormalizeDouble(OrderOpenPrice() - fallbackSLPts * Point, Digits);
         else
            savedSL = NormalizeDouble(OrderOpenPrice() + fallbackSLPts * Point, Digits);
         Print("EA: VSL for ticket ", ticket, " recalculated from open price (fallback distance, original structural SL not recoverable).");
      }

      // Fallback: recalculate TP from leg label if still unknown.
      // NOTE: this is a LAST resort - it uses OrderOpenPrice (broker fill)
      // which differs slightly from the original candleClose reference,
      // and depends on the broker preserving the T1/T2/T3/T4 comment.
      // The state file above is the reliable path; this only fires if
      // both the file and GlobalVariables are gone.
      if(savedTP == 0)
      {
         string lbl   = OrderComment();
         int    tpPts = 0;
         if(lbl == "T1")      tpPts = TP1;
         else if(lbl == "T2") tpPts = TP2;
         else if(lbl == "T3") tpPts = TP3;
         else if(lbl == "T4") tpPts = TP4; // TP4=0 means runner, no TP
         if(tpPts > 0)
         {
            if(OrderType() == OP_BUY)
               savedTP = NormalizeDouble(OrderOpenPrice() + tpPts * Point, Digits);
            else
               savedTP = NormalizeDouble(OrderOpenPrice() - tpPts * Point, Digits);
            Print("EA: VTP for ticket ", ticket, " [", lbl,
                  "] recalculated from open price = ",
                  DoubleToStr(savedTP, Digits));
         }
         else if(lbl != "T4")
         {
            // Comment was lost/mangled and this is not the runner.
            // Leaving TP at 0 would mean the leg NEVER takes profit.
            // Warn loudly so it is visible in the Experts tab.
            Print("EA: *** WARNING ticket ", ticket,
                  " has no recoverable TP (comment='", lbl,
                  "'). Leg will not auto-TP. Manage manually. ***");
         }
      }

      // Fallback: BE from open price if unknown
      if(savedBE == 0) savedBE = OrderOpenPrice();

      // TPBricks/SLBricks are never persisted (no price dependency to go
      // stale) -- always derived fresh from the leg's own label + the
      // current fixed TP1-4/StopLossPoints inputs. This is exact whenever
      // AI was off at entry (the normal case); if AI chose a non-standard
      // profile for this specific leg and MT4 then restarted before it
      // closed, this falls back to the fixed-input value, same spirit as
      // the other last-resort fallbacks above.
      string lbl2 = OrderComment();
      int    savedTPBricks = 0;
      int    tpPtsForLabel = 0;
      if(lbl2 == "T1")      tpPtsForLabel = TP1;
      else if(lbl2 == "T2") tpPtsForLabel = TP2;
      else if(lbl2 == "T3") tpPtsForLabel = TP3;
      else if(lbl2 == "T4") tpPtsForLabel = TP4;
      if(tpPtsForLabel > 0) savedTPBricks = tpPtsForLabel / BrickSizePoints;

      int savedSLBricks = SLBricksFromPoints(StopLossPoints);

      if(vCount < MAX_TRADES)
      {
         vTicket[vCount]   = ticket;
         vSL[vCount]       = savedSL;
         vSLBricks[vCount] = savedSLBricks;
         vTP[vCount]       = savedTP;
         vTPBricks[vCount] = savedTPBricks;
         vBEPrice[vCount]  = savedBE;
         vCount++;
      }

      if(OrderComment() == "T1") T1_WasOpen = true;

      Print("EA: Restored ticket=", ticket,
            " VSL=", savedSL, " SLBricks=", savedSLBricks,
            " TPBricks=", (savedTPBricks > 0 ? IntegerToString(savedTPBricks) : "none (runner)"),
            " BEPrice=", savedBE);
   }

   if(GlobalVariableCheck(GV_BEF()))
      BreakEvenTriggered = (GlobalVariableGet(GV_BEF()) > 0);
   if(GlobalVariableCheck(GV_T1()))
      T1_WasOpen = (GlobalVariableGet(GV_T1()) > 0);
   if(GlobalVariableCheck(GV_ARM()))
      CCIArmedForExit = (GlobalVariableGet(GV_ARM()) > 0);
   if(GlobalVariableCheck(GV_BLOCK()))
      BlockedDir = (int)GlobalVariableGet(GV_BLOCK());
   if(GlobalVariableCheck(GV_CCILATCH()))
      CCILatchedDir = (int)GlobalVariableGet(GV_CCILATCH());
   if(GlobalVariableCheck(GV_REDIR()))
      ReEntryDirection = (int)GlobalVariableGet(GV_REDIR());
   if(GlobalVariableCheck(GV_REPRICE()))
      ReEntryPrice = GlobalVariableGet(GV_REPRICE());

   if(tradesFound)
      Print("EA: Restart detected with open trades - state restored.");
   else
      Print("EA: No open trades found on restart.");
}

// +------------------------------------------------------------------+
int OnInit()
{
   Print("=== ZEUS SwingSL TEST BUILD 2026-12-18 | Entry=RC96+CCI(latched trigger, Buy<=", CCI_BuyThreshold, " Sell>=", CCI_SellThreshold, ", SoftRelatch=", UseCCISoftRelatch, ")+brick agreement+Jerk gate+same-dir block, Exit=structural SL(SwingLookback=", SwingLookback, " buffer=", SLBufferPoints, "pts min=", MinSLDistancePoints, "pts)+1R/2R/3R TP/CCI arm-trigger+brick/T4 RC96+CCI(live)+brick reversal, ReEntryMode=", ReEntryMode, " | AI temporarily OFF ===");
   lastBarTime          = 0;
   ReadyToTrade         = false;
   ChartSettleTickCount = GetTickCount(); // unconditional -- covers every attach/restart, not just the "trades were open" case
   RestoreStateFromGlobalVariables();

   // TEST BUILD: bootstrap the HL/LH swing anchors by scanning back
   // through recent history once, same chronological (oldest-to-newest)
   // logic HHLL_SwingEA.mq4 uses, so this EA's classification lines up
   // with what MarketStructureHHLL.mq4 would show on the chart.
   {
      int bbBars = Bars;
      int bbStart = MathMin(2000, bbBars - SwingLookback - 1);
      for(int bbS = bbStart; bbS >= SwingLookback; bbS--)
      {
         if(IsSwingHigh(bbS, SwingLookback))
         {
            if(haveLastHigh && High[bbS] <= lastSwingHigh) { lastLHPrice = High[bbS]; haveLH = true; }
            lastSwingHigh = High[bbS];
            haveLastHigh = true;
         }
         if(IsSwingLow(bbS, SwingLookback))
         {
            if(haveLastLow && Low[bbS] > lastSwingLow) { lastHLPrice = Low[bbS]; haveHL = true; }
            lastSwingLow = Low[bbS];
            haveLastLow = true;
         }
      }
      Print("EA: Swing structure bootstrapped -- haveHL=", haveHL, " lastHLPrice=", DoubleToStr(lastHLPrice, Digits),
            " haveLH=", haveLH, " lastLHPrice=", DoubleToStr(lastLHPrice, Digits));
   }
   AI_RefBalanceFile = "ZeusAI_refbalance_" + IntegerToString(MagicNumber) + ".txt";
   AI_EquityFile     = "ZeusAI_equity_"     + IntegerToString(MagicNumber) + ".csv";
   AI_LoadOrInitRefBalance();
   AI_LoadEquityHistory();

   // Wait for indicator buffers to initialize (up to 20 retries)
   // Prevents EMPTY_VALUE reads immediately after attach/recompile.
   // RC and Jerk are read via iCustom() from SEPARATE compiled programs,
   // so both get a warmup retry (unlike the old RMC port, which was
   // Zeus's own self-contained calc with no iCustom warmup risk). CCI
   // needs no such warmup -- iCCI() is a native MT4 built-in, not an
   // external EX4.
   double rc = 0;
   for(int attempt = 0; attempt < 20; attempt++)
   {
      rc = GetRC_Value_ForPeriod(RC_SecondaryPeriod);
      if(rc != 0 && rc != EMPTY_VALUE) break;
      Sleep(100);
   }
   double jerkWarmup = 0;
   for(int jAttempt = 0; jAttempt < 20; jAttempt++)
   {
      jerkWarmup = GetJerk_Value(1);
      if(jerkWarmup != EMPTY_VALUE) break;
      Sleep(100);
   }

   // If restoring existing open trades after restart:
   // Engage lockout - wait 2 minutes before resuming management
   // This gives time to fix Renko chart via reset script
   if(CountTrades() > 0)
   {
      StartupLockout   = true;
      StartupTime      = TimeCurrent();
      StartupTickCount = GetTickCount();
      ReadyToTrade     = false;
      Print("EA: Restart detected with open trades.",
            " New-entry lockout active for ", LOCKOUT_MINUTES,
            " real minutes (existing trades' SL/TP still checked every tick"
            " throughout). Fix Renko chart now if needed.");
      Print("EA: New-entry lockout should clear at approximately: ",
            TimeToStr(StartupTime + LOCKOUT_MINUTES*60,
                      TIME_DATE|TIME_SECONDS),
            " (measured off real elapsed time, not broker quote time -",
            " so it will not stall over a weekend market close)");

      // Populate known tickets from restored open trades
      knownTicketCount = 0;
      ArrayResize(knownTickets, 0);
      for(int rt = 0; rt < OrdersTotal(); rt++)
      {
         if(!OrderSelect(rt, SELECT_BY_POS, MODE_TRADES)) continue;
         if(OrderMagicNumber() != MagicNumber || OrderSymbol() != Symbol()) continue;
         ArrayResize(knownTickets, knownTicketCount + 1);
         knownTickets[knownTicketCount++] = OrderTicket();
      }
      return(INIT_SUCCEEDED);
   }

   // No open trades - require manual unlock via Renko Reset script
   // Delete any stale unlock flag first
   if(FileIsExist(UNLOCK_FLAG, FILE_COMMON))
      FileDelete(UNLOCK_FLAG, FILE_COMMON);

   ManualUnlocked = false;
   // ReadyToTrade is no longer gated on an RC/Jerk flip at startup -- set
   // true immediately. The Renko-reset handshake (GATE 3) still applies
   // independently, via ManualUnlocked, so this doesn't skip that check.
   ReadyToTrade   = true;
   NoTradesGateStartTime = TimeCurrent();
   Print("EA: No open trades on restart.",
         " Waiting for Renko Reset script to run before allowing entries.");
   Print("EA: Run Renko_Reset script then entries will unlock automatically.");
   Print("EA: If the script isn't run within ", RenkoResetTimeoutSeconds,
         "s, entries will auto-unlock anyway.");
   Print("EA: ReadyToTrade immediately - restart RC/Jerk-flip wait removed.");

   return(INIT_SUCCEEDED);
}

// +------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   // Save all virtual state to GlobalVariables before EA shuts down
   // This ensures RestoreStateFromGlobalVariables() can recover everything
   GlobalVariableSet(GV_BEF(), BreakEvenTriggered ? 1.0 : 0.0);
   GlobalVariableSet(GV_T1(),  T1_WasOpen         ? 1.0 : 0.0);
   GlobalVariableSet(GV_ARM(), CCIArmedForExit     ? 1.0 : 0.0);
   GlobalVariableSet(GV_BLOCK(), (double)BlockedDir);
   GlobalVariableSet(GV_CCILATCH(), (double)CCILatchedDir);
   GlobalVariableSet(GV_REDIR(), (double)ReEntryDirection);
   GlobalVariableSet(GV_REPRICE(), ReEntryPrice);

   // Re-save all ticket SL/TP/BE values as a safety net
   // VirtualStore already saves these on open and update,
   // but re-saving here guarantees they survive MT4 restart
   for(int i = 0; i < vCount; i++)
   {
      GlobalVariableSet(GV_SL(vTicket[i]), vSL[i]);
      GlobalVariableSet(GV_TP(vTicket[i]), vTP[i]);
      GlobalVariableSet(GV_BE(vTicket[i]), vBEPrice[i]);
   }
   SaveStateToFile();
   Print("EA: OnDeinit - saved state for ", vCount, " tickets.");
}

// +------------------------------------------------------------------+
bool IsNewBar()
{
   if(Time[0] != lastBarTime)
   {
      lastBarTime = Time[0];
      return true;
   }
   return false;
}

// +------------------------------------------------------------------+
// RC indicator reader -- RC(6) and its helpers (GetRC_Value(),
// GetRC_BlueLine(), GetRC_MaroonLine(), GetRC_CrossoverSignal()) have
// been REMOVED entirely. RC_SecondaryPeriod (RC(96)) below is now the
// ONLY RC reading anywhere in this file, used purely as the
// UseRC96Filter overall-trend gate -- never a direction source.
// Buffer 1 = Blue line (bullish cycle), Buffer 2 = Maroon line (bearish).
// +------------------------------------------------------------------+
// Reads an arbitrary RC period (always RC_SecondaryPeriod here). Direction
// is encoded by WHICH coloured line is active on the just-closed bar
// (shift 1), NOT by the raw value's sign or magnitude -- blue active =
// bullish (positive), maroon active = bearish (negative). Always shift 1
// (last fully closed brick) -- shift 0 on this chart is a live,
// still-forming brick, confirmed directly to keep moving until the next
// brick opens, so it is never read for a decision.
double GetRC_Value_ForPeriod(int period)
{
   double blue   = iCustom(NULL, 0, "Range Cycle Indicator", 0, 0, period, 1, 1);
   double maroon = iCustom(NULL, 0, "Range Cycle Indicator", 0, 0, period, 2, 1);
   bool   blueOn   = (blue   != EMPTY_VALUE && blue   != 0.0);
   bool   maroonOn = (maroon != EMPTY_VALUE && maroon != 0.0);

   if(blueOn && !maroonOn) return  MathAbs(blue);
   if(maroonOn && !blueOn) return -MathAbs(maroon);
   if(blueOn && maroonOn)
   {
      if(MathAbs(blue) >= MathAbs(maroon)) return  MathAbs(blue);
      return -MathAbs(maroon);
   }
   return 0;
}

// RC96_Dir(): the signed direction of RC(RC_SecondaryPeriod) -- blue
// (positive) = buy side, maroon (negative) = sell side. An equal voter
// alongside CCI and brick direction in the three-way ENTRY agreement
// check only -- RC96 is not part of the exit.
int RC96_Dir()
{
   double rc96 = GetRC_Value_ForPeriod(RC_SecondaryPeriod);
   return (rc96 > 0) ? 1 : (rc96 < 0) ? -1 : 0;
}

// GetCCI_Value(): native MT4 built-in CCI, typical price ((H+L+C)/3), same
// formula as MetaQuotes' stock CCI.mq4 -- no custom indicator file needed.
double GetCCI_Value(int shift)
{
   return iCCI(NULL, 0, CCI_Period, PRICE_TYPICAL, shift);
}

// CCI_Dir(): the ONE place that turns a raw GetCCI_Value() reading into a
// +1/-1/0 direction, everywhere in this file. CCI_BuyThreshold/
// CCI_SellThreshold are TRIGGER LEVELS, not a "must currently be past
// this" requirement: the moment CCI reaches <= CCI_BuyThreshold it
// LATCHES the buy side; the moment it reaches >= CCI_SellThreshold it
// LATCHES the sell side. That latched direction then holds -- including
// while CCI sits in the neutral zone in between, where it would
// otherwise give no reading at all -- until the OPPOSITE trigger level
// is reached. CCILatchedDir carries this state (0 = no crossover has
// ever happened yet), persisted so it survives a restart. Used as the
// third voter alongside RC96_Dir() and brick direction for ENTRY, and
// alone (with brick) to detect the arm/trigger sequence for the EXIT --
// RC96 is not part of the exit. Everything downstream of this function
// (entry's three-way agreement, the exit's arm/trigger logic) is
// unchanged; only this threshold/latching is.
int CCI_Dir(double cci)
{
   if(cci == EMPTY_VALUE) return CCILatchedDir;
   if(cci <= CCI_BuyThreshold && CCILatchedDir != 1)
   {
      CCILatchedDir = 1;
      GlobalVariableSet(GV_CCILATCH(), 1.0);
   }
   else if(cci >= CCI_SellThreshold && CCILatchedDir != -1)
   {
      CCILatchedDir = -1;
      GlobalVariableSet(GV_CCILATCH(), -1.0);
   }
   return CCILatchedDir;
}

// CCI_LiveDir(): a non-latching companion to CCI_Dir(), used ONLY by the
// T4 RC96+CCI reversal exit below. Requires CCI to be beyond
// CCI_BuyThreshold/CCI_SellThreshold RIGHT NOW, not just "most recently
// crossed" -- CCI_Dir()'s latched state is sticky through the whole
// neutral zone, so reusing it here meant T4's exit was almost always
// getting a "CCI agrees" reading regardless of where CCI actually is at
// the moment, leaving RC96 + the reversal brick to decide T4's exit on
// their own in practice. This keeps T4's exit demanding genuine current
// CCI extremity alongside the other two.
int CCI_LiveDir(double cci)
{
   if(cci == EMPTY_VALUE) return 0;
   if(cci <= CCI_BuyThreshold) return  1;
   if(cci >= CCI_SellThreshold) return -1;
   return 0;
}

// CCI_TrySoftRelatch() (UseCCISoftRelatch): CCI_Dir()'s latch normally
// only changes when CCI fully round-trips to the OPPOSITE extreme
// (CCI_BuyThreshold/CCI_SellThreshold) -- by design, see CCI_Dir()'s own
// comment. That is a strong filter: if brick direction and RC(
// RC_SecondaryPeriod) have ALREADY flipped to confirm a new trend, but
// CCI itself hasn't touched the new side's extreme since its last spike
// to the OLD side, the latch stays stuck on the old (now stale)
// direction and blocks the new, genuinely-confirmed entry -- missed
// trades where price had already moved on.
//
// This relatches CCI's direction the moment brick and RC already AGREE
// with each other on a direction, AND CCI's own raw, unlatched sign
// (just above/below zero -- not a full extreme touch) agrees too. That
// is a much softer bar than CCI_Dir()'s own extreme-touch requirement,
// used only to UNSTICK a stale latch once two independent confirmations
// already point the same way -- it still requires genuine CCI agreement
// in sign, not just brick+RC alone overriding CCI entirely. A no-op
// once the latch already matches (nothing to relatch), and a no-op
// whenever brick and RC disagree with each other (no new trend is
// actually confirmed yet). Called once per closed brick, before the
// entry check and the CCI arm/trigger exit both read CCI_Dir(), so
// either can benefit from the fresher state the same bar it changes.
void CCI_TrySoftRelatch(double cci, int brickDir, int rcDir)
{
   if(!UseCCISoftRelatch) return;
   if(cci == EMPTY_VALUE) return;
   if(brickDir == 0 || rcDir == 0 || brickDir != rcDir) return;
   int cciSign = (cci > 0) ? 1 : (cci < 0) ? -1 : 0;
   if(cciSign == 0 || cciSign != brickDir) return;
   if(CCILatchedDir == brickDir) return;

   int priorLatch = CCILatchedDir;
   CCILatchedDir = brickDir;
   GlobalVariableSet(GV_CCILATCH(), (double)CCILatchedDir);
   Print("EA: CCI soft-relatch -- brick+RC(", RC_SecondaryPeriod, ") already agree on dir=", brickDir,
         ", CCI's raw sign agrees too (cci=", DoubleToStr(cci,2), ") -- relatching from ", priorLatch,
         " to ", CCILatchedDir, " without a full extreme touch");
}

// GetJerk_Value(): reads the Jerk Indicator's confirmed signal buffer via
// iCustom() -- Jerk is a SEPARATE compiled (EX4-only, no source) program.
// Read at shift 1 (last fully closed brick), never shift 0 (live/still-
// forming on this chart). Clamped to +-Jerk_ClampMax as a safety bound
// against any extreme/garbage read.
double GetJerk_Value(int shift)
{
   double raw = iCustom(NULL, 0, Jerk_IndicatorName,
                         Jerk_PolarityCriterion, Jerk_PriceData, Jerk_LPD_Period,
                         Jerk_Buffer, shift);
   if(raw == EMPTY_VALUE) return EMPTY_VALUE;
   return MathMax(-Jerk_ClampMax, MathMin(Jerk_ClampMax, raw));
}

// Jerk_Dir(): normal/momentum sign per request -- Jerk > 0 = buy side,
// Jerk < 0 = sell side.
int Jerk_Dir(double jerk)
{
   if(jerk == EMPTY_VALUE) return 0;
   if(jerk >  0) return  1;
   if(jerk <  0) return -1;
   return 0;
}

// Jerk_AgreesWithDirection(): a GATE, not a direction source -- same
// contract as RC96's role. dir is the direction CCI+brick (+RC96)
// already decided on; this only vetoes it if Jerk disagrees (or is
// itself neutral/undefined). Entry-only -- the exit never calls this.
bool Jerk_AgreesWithDirection(int dir)
{
   if(dir == 0) return false;
   return (Jerk_Dir(GetJerk_Value(1)) == dir);
}

// Direction of the just-closed brick (shift 1). Shift 0 on this chart is a
// live brick that is still open/forming -- confirmed directly (its close
// keeps moving until the next brick opens) -- so it can flip color or drift
// while nothing has actually been decided yet. Shift 1 is the last brick
// that has genuinely finished and will never change again.
// Returns +1 for a bull brick (Close>Open), -1 for bear (Close<Open), 0 flat.
// On Renko this is the brick colour: the confirmation the trade direction
// actually printed one more brick our way after the RC crossover.
int ClosedBrickDir()
{
   double o = Open[1];
   double c = Close[1];
   if(c > o) return  1;
   if(c < o) return -1;
   return 0;
}

// +------------------------------------------------------------------+
// TEST BUILD: swing-structure stop. Fractal detection identical to
// MarketStructureHHLL.mq4/HHLL_SwingEA.mq4 -- a swing high/low needs
// SwingLookback bars strictly lower/higher on BOTH sides to confirm.
// +------------------------------------------------------------------+
bool IsSwingHigh(int shift, int lookback)
{
   int bars = Bars;
   if(shift - lookback < 0 || shift + lookback >= bars) return false;
   for(int k = 1; k <= lookback; k++)
   {
      if(High[shift - k] >= High[shift]) return false;
      if(High[shift + k] >= High[shift]) return false;
   }
   return true;
}

bool IsSwingLow(int shift, int lookback)
{
   int bars = Bars;
   if(shift - lookback < 0 || shift + lookback >= bars) return false;
   for(int k = 1; k <= lookback; k++)
   {
      if(Low[shift - k] <= Low[shift]) return false;
      if(Low[shift + k] <= Low[shift]) return false;
   }
   return true;
}

// Checks for a newly-confirmed swing high/low once per bar (the bar at
// shift=SwingLookback just became confirmable now that SwingLookback
// newer bricks exist, same as HHLL_SwingEA.mq4) and updates the HL/LH
// anchors. lastHLPrice is set ONLY when a new swing low is HIGHER than
// the previous confirmed swing low (a genuine Higher Low); lastLHPrice
// is set ONLY when a new swing high is LOWER than or equal to the
// previous confirmed swing high (a genuine Lower High). lastSwingHigh/
// lastSwingLow always advance to the newest confirmed point regardless,
// since that's what the NEXT point is classified against.
void UpdateSwingStructure()
{
   int s = SwingLookback;

   if(IsSwingHigh(s, SwingLookback))
   {
      if(haveLastHigh && High[s] <= lastSwingHigh)
      {
         lastLHPrice = High[s];
         haveLH = true;
      }
      lastSwingHigh = High[s];
      haveLastHigh = true;
   }
   if(IsSwingLow(s, SwingLookback))
   {
      if(haveLastLow && Low[s] > lastSwingLow)
      {
         lastHLPrice = Low[s];
         haveHL = true;
      }
      lastSwingLow = Low[s];
      haveLastLow = true;
   }
}

// Computes the structural SL distance and 1R/2R/3R TP ladder for a
// prospective entry in `dir` at `entryPrice`. NEVER skips the entry --
// per request, this EA must take EXACTLY the same trades as the live
// ZeusAI.mq4 (same CCI+brick+RC+Jerk gate, untouched), only the SL/TP
// SIZE varies per trade based on structure. Three-level fallback so a
// usable anchor always exists:
//   1. The latched HL (buy) / LH (sell) anchor, if it exists AND is
//      still on the correct side of entryPrice (genuinely usable).
//   2. Otherwise, the lowest Low (buy) / highest High (sell) over the
//      last StructureFallbackBars bricks -- a looser "most recent
//      pullback extreme" that doesn't need full fractal confirmation.
//      This is what actually exists most of the time the entry gate
//      fires, since the rigorously-confirmed HL/LH necessarily lags
//      live price action by SwingLookback bricks -- by the time
//      CCI+brick+RC+Jerk all agree, price has often already moved past
//      the last CONFIRMED pivot.
//   3. Otherwise (only possible very early in a short history, with
//      fewer than StructureFallbackBars bricks available at all), a
//      fixed 2-brick distance as a last-resort floor.
// MinSLDistancePoints is likewise a FLOOR, not a skip condition -- a
// too-tight structural distance just gets widened to this minimum.
void ComputeStructuralSLTP(int dir, double entryPrice, int &slPoints, int &tp0, int &tp1, int &tp2, int &tp3)
{
   double slPrice = 0;
   bool   found   = false;

   if(dir == 1 && haveHL)
   {
      double cand = lastHLPrice - SLBufferPoints * Point;
      if(cand < entryPrice) { slPrice = cand; found = true; }
   }
   else if(dir == -1 && haveLH)
   {
      double cand = lastLHPrice + SLBufferPoints * Point;
      if(cand > entryPrice) { slPrice = cand; found = true; }
   }

   if(!found)
   {
      int lookBars = MathMin(StructureFallbackBars, Bars - 2);
      if(lookBars < 1) lookBars = 1;
      if(dir == 1)
      {
         double lowest = Low[1];
         for(int b = 2; b <= lookBars; b++) if(Low[b] < lowest) lowest = Low[b];
         double cand = lowest - SLBufferPoints * Point;
         if(cand < entryPrice) { slPrice = cand; found = true; }
      }
      else
      {
         double highest = High[1];
         for(int b = 2; b <= lookBars; b++) if(High[b] > highest) highest = High[b];
         double cand = highest + SLBufferPoints * Point;
         if(cand > entryPrice) { slPrice = cand; found = true; }
      }
   }

   if(!found)
   {
      int fixedDist = BrickSizePoints * 2; // last-resort floor, should be rare
      slPrice = (dir == 1) ? (entryPrice - fixedDist * Point) : (entryPrice + fixedDist * Point);
   }

   double rPriceDist = (dir == 1) ? (entryPrice - slPrice) : (slPrice - entryPrice);
   int rPoints = (int)MathRound(rPriceDist / Point);
   if(rPoints < MinSLDistancePoints) rPoints = MinSLDistancePoints; // floor, never a skip

   slPoints = rPoints;
   tp0 = rPoints;       // 1R
   tp1 = rPoints * 2;   // 2R
   tp2 = rPoints * 3;   // 3R
   tp3 = 0;             // T4 runner, unchanged
}

// +------------------------------------------------------------------+
// ZEUS AI -- forward pass, feature build, action decode, equity history
// +------------------------------------------------------------------+

// Exact port of the trained network's forward pass: Linear(5,64) -> ReLU
// -> Linear(64,64) -> ReLU -> Linear(64,10). Weight arrays come from
// zeus_ai_weights.mqh (auto-generated, verified bit-for-bit against the
// PyTorch model by export_dqn_to_mql4.py before ever being committed).
void ZAI_Forward(double &x[], double &qOut[])
{
   double h1[ZAI_H1];
   ArrayInitialize(h1, 0.0);
   for(int o = 0; o < ZAI_H1; o++)
   {
      double s = ZAI_B1[o];
      for(int i = 0; i < ZAI_IN; i++) s += ZAI_W1[o*ZAI_IN+i] * x[i];
      h1[o] = MathMax(0.0, s);
   }
   double h2[ZAI_H2];
   ArrayInitialize(h2, 0.0);
   for(int o = 0; o < ZAI_H2; o++)
   {
      double s = ZAI_B2[o];
      for(int i = 0; i < ZAI_H1; i++) s += ZAI_W2[o*ZAI_H1+i] * h1[i];
      h2[o] = MathMax(0.0, s);
   }
   for(int o = 0; o < ZAI_OUT; o++)
   {
      double s = ZAI_B3[o];
      for(int i = 0; i < ZAI_H2; i++) s += ZAI_W3[o*ZAI_H2+i] * h2[i];
      qOut[o] = s;
   }
}

// Reference account balance the log-equity feature is measured against --
// set ONCE, the first time Zeus AI ever runs on this account, then
// persisted forever (matches training's fixed starting_balance reference).
void AI_LoadOrInitRefBalance()
{
   if(FileIsExist(AI_RefBalanceFile, FILE_COMMON))
   {
      int handle = FileOpen(AI_RefBalanceFile, FILE_READ|FILE_CSV|FILE_COMMON);
      if(handle != INVALID_HANDLE)
      {
         string s = FileReadString(handle);
         FileClose(handle);
         double val = StrToDouble(s);
         if(val > 0) { AI_RefBalance = val; return; }
      }
   }
   AI_RefBalance = AccountBalance();
   int wh = FileOpen(AI_RefBalanceFile, FILE_WRITE|FILE_CSV|FILE_COMMON);
   if(wh != INVALID_HANDLE)
   {
      FileWrite(wh, DoubleToStr(AI_RefBalance, 2));
      FileClose(wh);
   }
   Print("EA: Zeus AI reference balance set to ", DoubleToStr(AI_RefBalance, 2));
}

// Loads the persisted (timestamp, equity) log from FILE_COMMON so the
// trailing-window return survives a restart -- same "must survive the
// weekly reboot" requirement as everything else in this EA's state.
void AI_LoadEquityHistory()
{
   aiEquityCount = 0;
   ArrayResize(aiEquityTime, 0);
   ArrayResize(aiEquityValue, 0);
   if(!FileIsExist(AI_EquityFile, FILE_COMMON)) return;

   int handle = FileOpen(AI_EquityFile, FILE_READ|FILE_CSV|FILE_COMMON);
   if(handle == INVALID_HANDLE) return;

   while(!FileIsEnding(handle))
   {
      string tStr = FileReadString(handle);
      if(tStr == "") break;
      string eStr = FileReadString(handle);
      datetime t = StrToTime(tStr);
      double   e = StrToDouble(eStr);
      if(t > 0 && e > 0)
      {
         ArrayResize(aiEquityTime,  aiEquityCount + 1);
         ArrayResize(aiEquityValue, aiEquityCount + 1);
         aiEquityTime[aiEquityCount]  = t;
         aiEquityValue[aiEquityCount] = e;
         aiEquityCount++;
      }
   }
   FileClose(handle);

   if(aiEquityCount > AI_MAX_EQUITY_HISTORY)
   {
      int trimCount = aiEquityCount - AI_MAX_EQUITY_HISTORY;
      for(int i = 0; i < AI_MAX_EQUITY_HISTORY; i++)
      {
         aiEquityTime[i]  = aiEquityTime[i + trimCount];
         aiEquityValue[i] = aiEquityValue[i + trimCount];
      }
      ArrayResize(aiEquityTime,  AI_MAX_EQUITY_HISTORY);
      ArrayResize(aiEquityValue, AI_MAX_EQUITY_HISTORY);
      aiEquityCount = AI_MAX_EQUITY_HISTORY;
   }
   Print("EA: Zeus AI loaded ", aiEquityCount, " equity history snapshots.");
}

// Appends one (time, equity) snapshot -- called once per closed brick,
// same cadence the training data used. Normally appends to the file
// (cheap); when the in-memory array trims down to AI_MAX_EQUITY_HISTORY,
// the file is REWRITTEN from scratch to match -- otherwise the on-disk
// file would keep growing forever even though the in-memory array stays
// capped, exactly what let it reach 30MB+ across a long optimization run
// and stall OnInit()'s AI_LoadEquityHistory() on the next attach.
void AI_SaveEquitySnapshot(datetime t, double eq)
{
   ArrayResize(aiEquityTime,  aiEquityCount + 1);
   ArrayResize(aiEquityValue, aiEquityCount + 1);
   aiEquityTime[aiEquityCount]  = t;
   aiEquityValue[aiEquityCount] = eq;
   aiEquityCount++;

   bool trimmed = false;
   if(aiEquityCount > AI_MAX_EQUITY_HISTORY)
   {
      int trimCount = aiEquityCount - AI_MAX_EQUITY_HISTORY;
      for(int i = 0; i < AI_MAX_EQUITY_HISTORY; i++)
      {
         aiEquityTime[i]  = aiEquityTime[i + trimCount];
         aiEquityValue[i] = aiEquityValue[i + trimCount];
      }
      ArrayResize(aiEquityTime,  AI_MAX_EQUITY_HISTORY);
      ArrayResize(aiEquityValue, AI_MAX_EQUITY_HISTORY);
      aiEquityCount = AI_MAX_EQUITY_HISTORY;
      trimmed = true;
   }

   if(trimmed)
   {
      int wh = FileOpen(AI_EquityFile, FILE_WRITE|FILE_CSV|FILE_COMMON);
      if(wh != INVALID_HANDLE)
      {
         for(int i = 0; i < aiEquityCount; i++)
            FileWrite(wh, TimeToStr(aiEquityTime[i], TIME_DATE|TIME_SECONDS), DoubleToStr(aiEquityValue[i], 2));
         FileClose(wh);
      }
      return;
   }

   int handle = FileOpen(AI_EquityFile, FILE_READ|FILE_WRITE|FILE_CSV|FILE_COMMON);
   if(handle != INVALID_HANDLE)
   {
      FileSeek(handle, 0, SEEK_END);
      FileWrite(handle, TimeToStr(t, TIME_DATE|TIME_SECONDS), DoubleToStr(eq, 2));
      FileClose(handle);
   }
}

// Trailing AI_QuotaWindowDays-day return: current equity vs. the most
// recent snapshot at or before (now - window). Falls back to the oldest
// snapshot available if history doesn't reach back that far yet -- same
// convention as the Python training environment.
double AI_TrailingReturn(datetime now, double currentEquity)
{
   datetime cutoff = now - AI_QuotaWindowDays * 86400;
   double pastEquity = AI_RefBalance;
   bool found = false;
   for(int i = aiEquityCount - 1; i >= 0; i--)
   {
      if(aiEquityTime[i] <= cutoff)
      {
         pastEquity = aiEquityValue[i];
         found = true;
         break;
      }
   }
   if(!found && aiEquityCount > 0)
      pastEquity = aiEquityValue[0];
   if(pastEquity <= 0) return 0.0;
   return (currentEquity / pastEquity) - 1.0;
}

// Mirrors decode_action() in quota_environment.py exactly: action 0 =
// skip; actions 1-9 = (stop-distance x take-profit-profile) combination.
// SL choices: 400/600/800 points = 40/60/80 pips. TP profiles (points):
// tight=[400,800,1200,0] standard=[600,1200,1800,0] wide=[800,1600,2400,0].
bool AI_DecodeAction(int action, int &slPoints, int &tp0, int &tp1, int &tp2, int &tp3)
{
   if(action == 0) return false;

   int idx   = action - 1;
   int slIdx = idx / 3;
   int tpIdx = idx % 3;

   int slChoices[3] = {400, 600, 800};
   slPoints = slChoices[slIdx];

   if(tpIdx == 0)      { tp0 = 400; tp1 = 800;  tp2 = 1200; tp3 = 0; } // tight
   else if(tpIdx == 1) { tp0 = 600; tp1 = 1200; tp2 = 1800; tp3 = 0; } // standard
   else                { tp0 = 800; tp1 = 1600; tp2 = 2400; tp3 = 0; } // wide

   return true;
}

// *** NOT CURRENTLY LIVE *** UseZeusAI is OFF (see input above) until the
// model is retrained on jerk_value in place of rmc_value -- zeus_ai_weights.mqh
// still holds the OLD RMC-trained weights, which have never seen a
// -25..+25-scale input in this feature slot. Do not set UseZeusAI=true
// again until a newly retrained zeus_ai_weights.mqh has been dropped in.
//
// Builds the same 5 features training used (rc_value, jerk_value,
// trailing-pace-vs-target, log-equity-ratio, in-position flag -- always
// 0 here since this is only ever called when CountTrades()==0, exactly
// as in training) and returns the greedy (argmax) action.
int AI_Decide()
{
   // rc feature now reads RC(RC_SecondaryPeriod) -- the fast RC(6) this
   // was originally trained against has been removed from the live
   // strategy entirely. jerk feature is back to a real reading now that
   // Jerk is back in the live strategy. Both slots are inert either way
   // until a full retrain (UseZeusAI stays OFF).
   double rc      = GetRC_Value_ForPeriod(RC_SecondaryPeriod);
   double jerkRaw = GetJerk_Value(1);
   double jerk    = (jerkRaw == EMPTY_VALUE) ? 0.0 : jerkRaw;

   double equity      = AccountEquity();
   double trailingRet  = AI_TrailingReturn(TimeCurrent(), equity);
   double pace         = trailingRet - (AI_QuotaTargetPct / 100.0);
   double logEq        = MathLog(MathMax(equity, 1.0) / MathMax(AI_RefBalance, 1.0));
   double inPos         = (CountTrades() > 0) ? 1.0 : 0.0;

   double x[5];
   x[0] = rc;
   x[1] = jerk;
   x[2] = pace;
   x[3] = logEq;
   x[4] = inPos;

   double q[10];
   ZAI_Forward(x, q);

   int    bestAction = 0;
   double bestQ      = q[0];
   for(int a = 1; a < ZAI_OUT; a++)
   {
      if(q[a] > bestQ) { bestQ = q[a]; bestAction = a; }
   }

   Print("EA: Zeus AI decide -- rc=", DoubleToStr(rc,4), " jerk=", DoubleToStr(jerk,4),
         " pace=", DoubleToStr(pace,4), " logEq=", DoubleToStr(logEq,4),
         " -> action=", bestAction);
   return bestAction;
}

// +------------------------------------------------------------------+
// GetLotSize
// +------------------------------------------------------------------+
double GetLotSize(int weightPct, int slPoints)
{
   double minLot  = MarketInfo(Symbol(), MODE_MINLOT);
   double maxLot  = MarketInfo(Symbol(), MODE_MAXLOT);
   double lotStep = MarketInfo(Symbol(), MODE_LOTSTEP);
   if(minLot  <= 0) minLot  = 0.01;
   if(maxLot  <= 0) maxLot  = 100.0;
   if(lotStep <= 0) lotStep = 0.01;

   // Hard cap at broker maximum and user-defined maximum
   double hardMax = MathMin(maxLot, MaxLotsPerTrade);

   double totalRiskMoney = AccountBalance() * TotalRiskPercent / 100.0;
   double tradeMoney     = totalRiskMoney * weightPct / 100.0;

   double tickValue = MarketInfo(Symbol(), MODE_TICKVALUE);
   double tickSize  = MarketInfo(Symbol(), MODE_TICKSIZE);
   if(tickValue <= 0 || tickSize <= 0) return(minLot);

   // slPoints is whichever stop distance was used for THIS trade (fixed
   // StopLossPoints, or the AI's chosen distance) -- dollar risk per leg
   // is always TotalRiskPercent * weight%, no matter which one that is.
   double slTicks     = (slPoints * Point) / tickSize;
   double moneyPerLot = slTicks * tickValue;
   if(moneyPerLot <= 0) return(minLot);

   double lots = tradeMoney / moneyPerLot;
   lots = MathFloor(lots / lotStep) * lotStep;
   lots = MathMax(lots, minLot);
   lots = MathMin(lots, hardMax);
   lots = NormalizeDouble(lots, 2);

   // Log only when lot is capped at maximum
   if(lots >= hardMax)
      Print("EA: LotSize [CAPPED AT MAX] weight=", weightPct,
            "% lots=", DoubleToStr(lots,2));

   return(lots);
}

// +------------------------------------------------------------------+
// OpenTrade
// +------------------------------------------------------------------+
// How many ADVERSE bricks (closing against the trade) are needed to cover
// slPoints of real distance, accounting for Renko's reversal-brick
// doubling: the first adverse brick after a run in the trade's favor is
// ALWAYS a reversal relative to the brick before it, and a reversal brick
// covers 2x the normal brick distance (its Open is offset one brick from
// the prior extreme, its Close one more brick beyond that) -- confirmed
// directly against this chart's own live data. So the first counted
// adverse brick is worth 2 bricks of distance, every one after it worth 1.
// Example: slPoints=600, BrickSizePoints=200 -> 3 bricks of distance ->
// 1 (reversal, worth 2) + 1 (continuation, worth 1) = 2 bricks needed,
// not 3.
int SLBricksFromPoints(int slPoints)
{
   if(slPoints <= 0) return 0;
   int totalBricksOfDistance = slPoints / BrickSizePoints;
   return 1 + MathMax(0, totalBricksOfDistance - 2);
}

void OpenTrade(int type, double entry, double candleClose,
               int tpPoints, string label, int weightPct, int slPoints)
{
   // vsl (price) is kept only as an informational reference until
   // breakeven triggers, at which point it becomes the REAL stop (a fixed
   // price is exactly what breakeven means -- protect at entry price).
   // Before that, slBricks is the real trigger, same brick-count approach
   // as TP. See CheckVirtualSL().
   double vsl = (type == OP_BUY)
                ? NormalizeDouble(candleClose - slPoints * Point, Digits)
                : NormalizeDouble(candleClose + slPoints * Point, Digits);
   int slBricks = SLBricksFromPoints(slPoints);

   // vtp (price) is kept only as an informational reference for logging --
   // it is NOT what triggers the close anymore. tpBricks is the real
   // trigger: how many bricks must close since this leg's own entry,
   // checked in CheckVirtualTP() via OrderOpenTime(), independent of
   // whatever price those bricks happen to land at.
   double vtp = 0;
   int    tpBricks = 0;
   if(tpPoints > 0)
   {
      vtp = (type == OP_BUY)
            ? NormalizeDouble(candleClose + tpPoints * Point, Digits)
            : NormalizeDouble(candleClose - tpPoints * Point, Digits);
      tpBricks = tpPoints / BrickSizePoints;
   }

   double lots   = GetLotSize(weightPct, slPoints);
   int    ticket = OrderSend(Symbol(), type, lots, entry, Slippage,
                              0, 0, label, MagicNumber, 0);
   if(ticket < 0)
   {
      Print("OrderSend FAILED [", label, "] err=", GetLastError());
      return;
   }

   VirtualStore(ticket, vsl, slBricks, vtp, tpBricks, candleClose);

   // No custom chart markers -- MT4's own native trade-history flags (drawn
   // automatically for every real order this EA opens/closes) are what's
   // wanted here, not a custom overlay competing with them.

   Print("EA: Opened [", label, "] ticket=", ticket,
         " Lots=", DoubleToStr(lots, 2),
         " Weight=", weightPct, "%",
         " CandleClose=", candleClose,
         " SLPoints=", slPoints,
         " SLBricks=", slBricks,
         " (ref price=", vsl, ")",
         " TPBricks=", (tpBricks > 0 ? IntegerToString(tpBricks) : "none (runner)"),
         " (ref price=", (vtp > 0 ? DoubleToStr(vtp, Digits) : "none"), ")");
}

// +------------------------------------------------------------------+
void OpenAll(int type, int slPoints, int &tpPoints[])
{
   // Entry price: live Ask for buys, live Bid for sells
   // This is the actual fill price the broker uses
   double entry = NormalizeDouble((type == OP_BUY) ? Ask : Bid, Digits);

   // CandleClose: the CLOSING PRICE of the signal brick (Close[1] at candle close)
   // ALL SL, TP and BE levels are calculated from this price - not the fill price
   // This is the price the trade signal actually appeared on -- Close[0] is a
   // live, still-forming brick on this chart, not a finished one.
   double candleClose = NormalizeDouble(Close[1], Digits);

   if(Trade1Enabled) OpenTrade(type, entry, candleClose, tpPoints[0], "T1", T1_Weight, slPoints);
   if(Trade2Enabled) OpenTrade(type, entry, candleClose, tpPoints[1], "T2", T2_Weight, slPoints);
   if(Trade3Enabled) OpenTrade(type, entry, candleClose, tpPoints[2], "T3", T3_Weight, slPoints);
   if(Trade4Enabled) OpenTrade(type, entry, candleClose, tpPoints[3], "T4", T4_Weight, slPoints);

   T1_WasOpen         = true;
   BreakEvenTriggered = false;
   CCIArmedForExit     = false;
   // Any direction successfully opening here already passed the
   // BlockedDir veto in the entry check (it was either 0, or this is
   // the opposing direction) -- that satisfies "until an opposing
   // signal happens," so clear the block entirely rather than leaving
   // it to linger until the NEXT CCI arm/trigger exit updates it. Without
   // this, a direction blocked once stays blocked indefinitely through
   // any number of unrelated SL/TP closes on the other side.
   BlockedDir = 0;
   // Any new batch opening -- whether from the normal entry check or
   // Re-Entry Mode itself firing -- clears any pending re-entry. Without
   // this, a stale pending re-entry from before some unrelated trade
   // opened could fire later and open an unexpected position.
   ReEntryDirection = 0;
   ReEntryPrice     = 0;
   GlobalVariableSet(GV_T1(),  1.0);
   GlobalVariableSet(GV_BEF(), 0.0);
   GlobalVariableSet(GV_ARM(), 0.0);
   GlobalVariableSet(GV_BLOCK(), 0.0);
   GlobalVariableSet(GV_REDIR(), 0.0);
   GlobalVariableSet(GV_REPRICE(), 0.0);

   Print("EA: Opened ", (type == OP_BUY) ? "BUY" : "SELL",
         " x4 | Entry=", entry, " | CandleClose=", candleClose,
         " | TotalRisk=", TotalRiskPercent, "% | SLPoints=", slPoints);

   // Update known tickets so manual close detector tracks these new trades
   knownTicketCount = 0;
   ArrayResize(knownTickets, 0);
   for(int nt = 0; nt < OrdersTotal(); nt++)
   {
      if(!OrderSelect(nt, SELECT_BY_POS, MODE_TRADES)) continue;
      if(OrderMagicNumber() != MagicNumber || OrderSymbol() != Symbol()) continue;
      ArrayResize(knownTickets, knownTicketCount + 1);
      knownTickets[knownTicketCount++] = OrderTicket();
   }
}

// +------------------------------------------------------------------+
int CountTrades()
{
   int n = 0;
   for(int i = 0; i < OrdersTotal(); i++)
      if(OrderSelect(i, SELECT_BY_POS, MODE_TRADES))
         if(OrderMagicNumber() == MagicNumber && OrderSymbol() == Symbol())
            n++;
   return n;
}

bool ExistsT1()
{
   for(int i = 0; i < OrdersTotal(); i++)
      if(OrderSelect(i, SELECT_BY_POS, MODE_TRADES))
         if(OrderMagicNumber() == MagicNumber && OrderSymbol() == Symbol())
            if(OrderComment() == "T1") return true;
   return false;
}

// +------------------------------------------------------------------+
// CheckVirtualSL - candle close only
// +------------------------------------------------------------------+
void CheckVirtualSL()
{
   // Pre-breakeven: the stop is triggered by WEIGHTED ADVERSE BRICK COUNT
   // since entry (see SLBricksFromPoints()), not price -- same brick-count
   // approach as TP, for the same reason: a zigzagging market needs a
   // different number of bricks than a straight-line move to cover the
   // same net distance, and price-crossing a fixed level doesn't capture
   // that the way a brick count does.
   //
   // Post-breakeven: BreakEvenTriggered is global and MoveAllToBE() moves
   // EVERY open leg's vSL to the exact entry price at once, so once that's
   // happened the stop genuinely IS a fixed price (that's what breakeven
   // means) and brick-counting no longer applies. Checked against LIVE
   // Bid/Ask every tick here (not candle close) -- once TP1 has been hit,
   // an intrabar touch of breakeven should close immediately rather than
   // only being caught if the brick happens to close back through it.
   double candleClose = Close[1];
   int    qTickets[10];
   int    qCount = 0;

   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      if(!OrderSelect(i, SELECT_BY_POS, MODE_TRADES)) continue;
      if(OrderMagicNumber() != MagicNumber || OrderSymbol() != Symbol()) continue;

      int ticket = OrderTicket();
      bool hit = false;

      if(BreakEvenTriggered)
      {
         // Post-breakeven (TP1 already hit): live price, every tick --
         // see note above CheckVirtualSL().
         double vsl = VirtualGetSL(ticket);
         if(vsl == 0) continue;
         double livePrice = (OrderType() == OP_BUY) ? Bid : Ask;
         if(OrderType() == OP_BUY  && livePrice <= vsl) hit = true;
         if(OrderType() == OP_SELL && livePrice >= vsl) hit = true;
      }
      else if(!ChartHasSettled())
      {
         // Pre-breakeven but chart not yet settled: brick-counting depends
         // on the WHOLE bar history back to entry being intact, which this
         // project has seen NOT be true immediately after a restart -- fall
         // back to the original, chart-integrity-independent price check
         // using the informational vSL level (candle close only) until
         // enough real time has passed to trust iBarShift()-based brick
         // counts again.
         double vsl = VirtualGetSL(ticket);
         if(vsl == 0) continue;
         if(OrderType() == OP_BUY  && candleClose <= vsl) hit = true;
         if(OrderType() == OP_SELL && candleClose >= vsl) hit = true;
      }
      else
      {
         int slBricks = VirtualGetSLBricks(ticket);
         if(slBricks == 0) continue;
         int adverseType = (OrderType() == OP_BUY) ? OP_SELL : OP_BUY;
         int adverseBricks = CountFavorableBricksSinceEntry(adverseType, OrderOpenTime());
         hit = (adverseBricks >= slBricks);
      }

      if(hit && qCount < 10)
      {
         qTickets[qCount] = ticket;
         qCount++;
      }
   }

   // FIFO-safe: sort ascending by ticket number (oldest first) before
   // closing. All 4 Zeus legs share the same symbol+direction, so when a
   // shared stop hits, several can qualify on the same bar -- Forex.com
   // (NFA/FIFO-regulated) rejects closing a newer position while an older
   // one on the same symbol is still open (err 150, ERR_TRADE_PROHIBITED_
   // BY_FIFO). Closing oldest-ticket-first, and stopping this pass the
   // moment one fails, is what avoids that -- a failed close here just
   // gets retried from the top on the very next tick.
   for(int a = 1; a < qCount; a++)
   {
      int keyT = qTickets[a];
      int b = a - 1;
      while(b >= 0 && qTickets[b] > keyT)
      {
         qTickets[b + 1] = qTickets[b];
         b--;
      }
      qTickets[b + 1] = keyT;
   }

   for(int q = 0; q < qCount; q++)
   {
      int ticket = qTickets[q];
      if(!OrderSelect(ticket, SELECT_BY_TICKET, MODE_TRADES)) continue;
      double cp           = (OrderType() == OP_BUY) ? Bid : Ask;
      int    stoppedType  = OrderType();
      double stoppedEntry = OrderOpenPrice();
      if(OrderClose(ticket, OrderLots(), cp, Slippage))
      {
         // Re-Entry Mode: remember this batch's direction and entry price,
         // no matter which of the three SL branches above triggered the
         // close -- the entry-check block in OnTick() opens a fresh,
         // unconditional batch in that same direction once a closed
         // brick's price comes back to this level. See ReEntryDirection's
         // declaration comment.
         if(ReEntryMode)
         {
            ReEntryDirection = (stoppedType == OP_BUY) ? 1 : -1;
            ReEntryPrice     = stoppedEntry;
            GlobalVariableSet(GV_REDIR(), (double)ReEntryDirection);
            GlobalVariableSet(GV_REPRICE(), ReEntryPrice);
         }

         if(BreakEvenTriggered)
         {
            Print("EA: VSL hit (breakeven price, live tick) - closed ticket=", ticket,
                  " LivePrice=", cp, " VSL=", VirtualGetSL(ticket));
         }
         else if(!ChartHasSettled())
         {
            Print("EA: VSL hit (price fallback - chart not yet settled) - closed ticket=", ticket,
                  " CandleClose=", candleClose, " VSL=", VirtualGetSL(ticket));
         }
         else
         {
            int adverseType = (OrderType() == OP_BUY) ? OP_SELL : OP_BUY;
            Print("EA: VSL hit (weighted adverse brick count) - closed ticket=", ticket,
                  " adverseBricksSinceEntry=", CountFavorableBricksSinceEntry(adverseType, OrderOpenTime()),
                  " target=", VirtualGetSLBricks(ticket), " closePrice=", cp);
         }
         VirtualRemove(ticket);
         RemoveKnownTicket(ticket);
      }
      else
      {
         Print("EA: VSL close FAILED ticket=", ticket, " err=", GetLastError(),
               " -- stopping this pass (FIFO: retries from oldest next tick)");
         break;
      }
   }
}

// +------------------------------------------------------------------+
// CheckVirtualTP - candle close only

// True once enough real time has passed since this EA instance's own
// OnInit() that the offline Renko chart's bar history can be trusted for
// brick-count purposes. Measured off GetTickCount() (real elapsed time),
// not broker quote time, same reasoning as the existing startup lockout.
bool ChartHasSettled()
{
   return (int)(GetTickCount() - ChartSettleTickCount) >= CHART_SETTLE_SECONDS * 1000;
}

// Counts bricks closed since openTime that printed IN the trade's OWN
// favorable direction only -- a bull brick for a buy, a bear brick for a
// sell. A pullback/reversal brick against the position does not count,
// even though it still "closed." Walks from the brick right after entry
// (entryShift-1) down to the most recently closed brick (shift 1); shift
// 0 is never included, it's always the live/still-forming brick here.
int CountFavorableBricksSinceEntry(int orderType, datetime openTime)
{
   int entryShift = iBarShift(NULL, 0, openTime, false);
   int count = 0;
   for(int s = entryShift - 1; s >= 1; s--)
   {
      bool brickUp = (Close[s] > Open[s]);
      if(orderType == OP_BUY  && brickUp)  count++;
      if(orderType == OP_SELL && !brickUp) count++;
   }
   return count;
}

// +------------------------------------------------------------------+
void CheckVirtualTP()
{
   // Same chart-settle guard as CheckVirtualSL(): brick-count TP needs the
   // whole bar history back to entry intact, which can't be trusted
   // immediately after a restart. Fall back to the informational price
   // target (vTP) until ChartHasSettled().
   double candleClose = Close[1];
   int qTickets[10];
   int qCount = 0;

   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      if(!OrderSelect(i, SELECT_BY_POS, MODE_TRADES)) continue;
      if(OrderMagicNumber() != MagicNumber || OrderSymbol() != Symbol()) continue;

      int ticket = OrderTicket();
      bool hit = false;

      if(!ChartHasSettled())
      {
         double vtp = VirtualGetTP(ticket);
         if(vtp == 0) continue;
         if(OrderType() == OP_BUY  && candleClose >= vtp) hit = true;
         if(OrderType() == OP_SELL && candleClose <= vtp) hit = true;
      }
      else
      {
         int tpBricks = VirtualGetTPBricks(ticket);
         if(tpBricks == 0) continue; // runner leg, no TP
         int favorableBricks = CountFavorableBricksSinceEntry(OrderType(), OrderOpenTime());
         hit = (favorableBricks >= tpBricks);
      }

      if(hit && qCount < 10)
      {
         qTickets[qCount] = ticket;
         qCount++;
      }
   }

   // FIFO-safe close order -- same reasoning as CheckVirtualSL().
   for(int a = 1; a < qCount; a++)
   {
      int keyT = qTickets[a];
      int b = a - 1;
      while(b >= 0 && qTickets[b] > keyT)
      {
         qTickets[b + 1] = qTickets[b];
         b--;
      }
      qTickets[b + 1] = keyT;
   }

   for(int q = 0; q < qCount; q++)
   {
      int ticket = qTickets[q];
      if(!OrderSelect(ticket, SELECT_BY_TICKET, MODE_TRADES)) continue;
      double cp = (OrderType() == OP_BUY) ? Bid : Ask;
      if(OrderClose(ticket, OrderLots(), cp, Slippage))
      {
         if(!ChartHasSettled())
         {
            Print("EA: VTP hit (price fallback - chart not yet settled) - closed ticket=", ticket,
                  " CandleClose=", candleClose, " VTP=", VirtualGetTP(ticket));
         }
         else
         {
            Print("EA: VTP hit (favorable brick count) - closed ticket=", ticket,
                  " favorableBricksSinceEntry=", CountFavorableBricksSinceEntry(OrderType(), OrderOpenTime()),
                  " target=", VirtualGetTPBricks(ticket), " closePrice=", cp);
         }
         VirtualRemove(ticket);
         RemoveKnownTicket(ticket);
      }
      else
      {
         Print("EA: VTP close FAILED ticket=", ticket, " err=", GetLastError(),
               " -- stopping this pass (FIFO: retries from oldest next tick)");
         break;
      }
   }
}

// +------------------------------------------------------------------+
// MoveAllToBE
// Moves virtual SL to the entry candle close price.
// +------------------------------------------------------------------+
void MoveAllToBE()
{
   for(int i = 0; i < OrdersTotal(); i++)
   {
      if(!OrderSelect(i, SELECT_BY_POS, MODE_TRADES)) continue;
      if(OrderMagicNumber() != MagicNumber || OrderSymbol() != Symbol()) continue;

      int    ticket  = OrderTicket();
      double bePrice = VirtualGetBEPrice(ticket);
      double curSL   = VirtualGetSL(ticket);

      if(OrderType() == OP_BUY  && curSL < bePrice)
      {
         VirtualUpdateSL(ticket, bePrice);
         Print("EA: BE - ticket=", ticket, " VSL moved to ", bePrice);
      }
      if(OrderType() == OP_SELL && (curSL > bePrice || curSL == 0))
      {
         VirtualUpdateSL(ticket, bePrice);
         Print("EA: BE - ticket=", ticket, " VSL moved to ", bePrice);
      }
   }
}

// +------------------------------------------------------------------+
// CheckBreakEven - fires when T1 closes at TP
// +------------------------------------------------------------------+
void CheckBreakEven()
{
   if(BreakEvenTriggered || !T1_WasOpen) return;
   if(!ExistsT1())
   {
      MoveAllToBE();
      BreakEvenTriggered = true;
      T1_WasOpen         = false;
      GlobalVariableSet(GV_BEF(), 1.0);
      GlobalVariableSet(GV_T1(),  0.0);
   }
}

// +------------------------------------------------------------------+
void CloseAll()
{
   bool closedOne = true;
   while(closedOne)
   {
      closedOne = false;
      for(int i = OrdersTotal() - 1; i >= 0; i--)
      {
         if(!OrderSelect(i, SELECT_BY_POS, MODE_TRADES)) continue;
         if(OrderMagicNumber() != MagicNumber || OrderSymbol() != Symbol()) continue;
         int    t      = OrderTicket();
         bool   wasBuy = (OrderType() == OP_BUY);
         double cp = wasBuy ? Bid : Ask;
         if(OrderClose(t, OrderLots(), cp, Slippage))
         {
            VirtualRemove(t);
            RemoveKnownTicket(t);
            closedOne = true;
            break;
         }
      }
   }
   // Clear known tickets so manual close detector ignores these closes
   knownTicketCount = 0;
   ArrayResize(knownTickets, 0);
}

// +------------------------------------------------------------------+
bool IsNearWeekendClose()
{
   if(KeepTradesOverWeekend) return false;
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   if(dt.day_of_week != 5) return false;
   if(dt.hour > MarketCloseHour) return true;
   if(dt.hour == MarketCloseHour && dt.min >= MarketCloseMinute) return true;
   return false;
}

// +------------------------------------------------------------------+
void OnTick()
{
   // ================================================================
   // GATE 1: Respect AutoTrading button - absolute first check
   // ================================================================
   if(!IsTradeAllowed()) return;

   // Weekend close
   if(IsNearWeekendClose()) { CloseAll(); return; }

   // ================================================================
   // VIRTUAL SL/TP: checked every tick, ALWAYS, before any lockout gate.
   // Deliberately placed here (not after GATE 2) so a restart -- including
   // one that happens to land while the market is closed, when the startup
   // lockout below can take much longer than its nominal 2 minutes to
   // clear -- can never suspend an already-open trade's SL/TP protection.
   // vSL/vTP were already restored (from file, GlobalVariables, or the
   // OrderOpenPrice fallback) by RestoreStateFromGlobalVariables() in
   // OnInit() before OnTick() ever runs. TP and pre-breakeven SL only ever
   // compare against Close[1] (the last FULLY CLOSED brick); POST-breakeven
   // SL (after TP1 has hit) now checks live Bid/Ask every tick instead, so
   // there is no "chart might still be rebuilding" risk for the brick-based
   // checks the way there is for new entries and the discretionary RC-flip
   // exit below.
   // ================================================================
   CheckVirtualSL();
   CheckVirtualTP();

   // ================================================================
   // GATE 2: Startup lockout (2 real minutes after restart with open
   // trades) - blocks NEW ENTRIES and the discretionary RC-flip exit
   // only, since those trust freshly-(re)computed RC/Jerk indicator
   // direction, which can't yet be trusted if the Renko chart is still
   // being rebuilt. Existing trades' virtual SL/TP were already checked
   // above, unconditionally, before this gate runs.
   //
   // Elapsed time is measured with GetTickCount() (real wall-clock
   // milliseconds since terminal start), NOT TimeCurrent(). TimeCurrent()
   // is the broker's last-known-quote time, which freezes while the
   // market is closed (e.g. a Sunday reboot before the session reopens)
   // and can jump forward by an hour or more the instant a new quote
   // arrives -- that stale-clock behavior was letting this "2 minute"
   // lockout silently stretch for 90+ minutes, during which the old code
   // also blocked SL/TP checks on already-open trades (fixed above).
   // ================================================================
   if(StartupLockout)
   {
      int elapsedMs = (int)(GetTickCount() - StartupTickCount);
      int elapsed   = elapsedMs / 1000;
      if(elapsed >= LOCKOUT_MINUTES * 60)
      {
         StartupLockout = false;
         ReadyToTrade   = true;
         Print("EA: Startup lockout expired. Resuming full management (new entries + RC-flip exits).");
      }
      else
      {
         static int lastLockLogTick = 0;
         if((int)(GetTickCount() - lastLockLogTick) >= 30000)
         {
            Print("EA: New-entry lockout. ", (LOCKOUT_MINUTES*60 - elapsed),
                  "s remaining. Existing trades' SL/TP still being checked. Fix Renko chart now.");
            lastLockLogTick = GetTickCount();
         }
         return; // Block new entries + RC-flip exits only during lockout
      }
   }

   // ================================================================
   // GATE 3: Manual unlock required after restart with no open trades
   // Blocks entries until Renko Reset script runs, OR auto-releases
   // after RenkoResetTimeoutSeconds if the script isn't run in time.
   // Checked on ManualUnlocked alone now -- ReadyToTrade is always true
   // immediately after a no-trades restart, so it no longer doubles as
   // this gate's condition (it used to, incidentally, via the old
   // RC/Jerk-flip wait keeping ReadyToTrade false for a while).
   // ================================================================
   if(!ManualUnlocked && CountTrades() == 0)
   {
      if(BypassRenkoResetGate)
      {
         ManualUnlocked = true;
         Print("EA: Renko-reset gate BYPASSED (tester flag on).");
      }
      else if(FileIsExist(UNLOCK_FLAG, FILE_COMMON))
      {
         ManualUnlocked = true;
         FileDelete(UNLOCK_FLAG, FILE_COMMON);
         Print("EA: Renko Reset detected. Entries unlocked.");
      }
      else if(RenkoResetTimeoutSeconds > 0 && NoTradesGateStartTime > 0 &&
              (TimeCurrent() - NoTradesGateStartTime) >= RenkoResetTimeoutSeconds)
      {
         ManualUnlocked = true;
         Print("EA: Renko Reset script not run within ", RenkoResetTimeoutSeconds,
               "s of attach - auto-releasing entries.");
      }
      else return;
   }

   // ================================================================
   // MANUAL CLOSE DETECTION: runs every tick
   // Compares live tickets against known tickets.
   // Any missing ticket not removed by EA = manual close detected.
   // Save ticket BEFORE OrderSelect context is lost.
   // ================================================================
   if(!WaitingForNewCycle && ReadyToTrade && knownTicketCount > 0)
   {
      for(int ki = 0; ki < knownTicketCount; ki++)
      {
         bool stillOpen = false;
         for(int oi = 0; oi < OrdersTotal(); oi++)
         {
            if(!OrderSelect(oi, SELECT_BY_POS, MODE_TRADES)) continue;
            if(OrderMagicNumber() != MagicNumber || OrderSymbol() != Symbol()) continue;
            if(OrderTicket() == knownTickets[ki]) { stillOpen = true; break; }
         }
         if(!stillOpen)
         {
            // This ticket disappeared without EA removing it = manual close.
            // CCI's zero-line flip gates re-entry now (the same role Jerk's
            // flip used to play before Jerk was removed).
            double cciAtClose = GetCCI_Value(1);
            WaitingForNewCycle    = true;
            CCICycleWaitDirection = CCI_Dir(cciAtClose);
            ReadyToTrade       = false;
            knownTicketCount   = 0;
            ArrayResize(knownTickets, 0);
            Print("EA: Manual close detected (ticket ", knownTickets[ki],
                  " missing). CCI dir=", CCICycleWaitDirection,
                  ". Waiting for CCI to flip before re-entry.");
            break;
         }
      }
   }

   // ================================================================
   // NEW CYCLE WAIT: blocks entries until CCI's zero-line flips once.
   // ================================================================
   if(WaitingForNewCycle)
   {
      double cciCycle       = GetCCI_Value(1);
      int    cciDirNow       = CCI_Dir(cciCycle);
      bool   cciCycleFlipped = (cciDirNow != 0) && (cciDirNow != CCICycleWaitDirection);

      if(cciCycleFlipped)
      {
         WaitingForNewCycle = false;
         ReadyToTrade       = true;
         Print("EA: CCI flipped to ", cciDirNow, ". Manual close cycle reset complete. Re-entry allowed.");
      }
      // Always return while waiting - no SL/TP/entry while waiting for cycle
      // Exception: existing open trades still get managed at candle close below
      if(WaitingForNewCycle && CountTrades() == 0) return;
   }

   // ================================================================
   // CANDLE CLOSE LOGIC
   // Entries and break-even management still fire at candle close only
   // ================================================================
   bool newBar = IsNewBar();
   if(!newBar) return;

   // --- CCI soft-relatch (UseCCISoftRelatch) -- see CCI_TrySoftRelatch()'s
   // declaration comment. Runs first, before anything below reads
   // CCI_Dir(), so a relatch this bar is already reflected everywhere
   // else that reads it (entry check, CCI arm/trigger exit) this same bar.
   CCI_TrySoftRelatch(GetCCI_Value(1), ClosedBrickDir(), RC96_Dir());

   // --- TEST BUILD: update the HL/LH swing anchors -- before the entry
   // check below reads them via ComputeStructuralSLTP().
   UpdateSwingStructure();

   // --- Zeus AI: one equity snapshot per closed brick, same cadence training used ---
   // Only needed when UseZeusAI is actually on (AI_Decide()'s trailing-
   // return "pace" feature is the only consumer of this history) -- it
   // was running unconditionally before, including every Strategy
   // Tester run regardless of UseZeusAI, needlessly growing/rewriting
   // this file. Past AI_MAX_EQUITY_HISTORY snapshots, EVERY call also
   // does a full array shift + full file rewrite (see
   // AI_SaveEquitySnapshot()'s own comment) -- a real, compounding cost
   // across a long backtest or many repeated runs that was never
   // actually buying anything while AI was off.
   if(UseZeusAI) AI_SaveEquitySnapshot(Time[1], AccountEquity());

   // --- Break-even ---
   CheckBreakEven();

   // --- Clean up flags when flat ---
   // NOTE: BlockedDir is deliberately NOT touched here -- this block runs
   // on every new bar whenever flat, regardless of WHY (SL, TP-runner,
   // or the CCI arm/trigger exit). Per request, same-direction re-entry
   // should only be blocked after the CCI arm/trigger exit specifically
   // (the only one with a close-then-reopen-same-direction risk) -- SL
   // and TP closes should allow an immediate same-direction re-entry.
   // BlockedDir is set ONLY inside the CCI ARM/TRIGGER + BRICK EXIT
   // block's own flat-check below, where openDir is already known.
   if(CountTrades() == 0)
   {
      BreakEvenTriggered = false;
      T1_WasOpen         = false;
      CCIArmedForExit     = false;
      GlobalVariableSet(GV_BEF(), 0.0);
      GlobalVariableSet(GV_T1(),  0.0);
      GlobalVariableSet(GV_ARM(), 0.0);
   }

   // --- CCI ARM/TRIGGER + BRICK EXIT ---
   // A position does NOT close the first time CCI reaches the OPPOSITE
   // side of its own open direction -- that only ARMS it. It closes on
   // the SECOND crossing: CCI returning to the position's OWN side,
   // confirmed by a REVERSAL brick (brick printing AGAINST the open
   // direction -- same reversal-brick convention every other exit in
   // this project uses; a brick printing WITH the open direction never
   // confirms a close). Example (buy): entry requires CCI<=CCI_BuyThreshold;
   // while open, CCI crossing to >=CCI_SellThreshold only arms the exit
   // (stays open); CCI then crossing back to <=CCI_BuyThreshold, confirmed
   // by a BEARISH brick, is what
   // actually closes it -- a bullish brick on that same crossing does
   // NOT close it. RC(96) and brick drift in between (while merely
   // armed) are ignored -- only CCI's own round trip plus the final
   // reversal-brick confirmation matters. RC(96) is entry-only, never
   // part of the exit.
   if(CountTrades() > 0)
   {
      // All open legs share one direction (opened together) -- read it
      // from the first matching order found.
      int openDir = 0;
      for(int oi = 0; oi < OrdersTotal(); oi++)
      {
         if(!OrderSelect(oi, SELECT_BY_POS, MODE_TRADES)) continue;
         if(OrderMagicNumber() != MagicNumber || OrderSymbol() != Symbol()) continue;
         openDir = (OrderType() == OP_BUY) ? 1 : -1;
         break;
      }

      int cciDirNow = CCI_Dir(GetCCI_Value(1));
      int brickDir  = ClosedBrickDir();
      bool closeNow = false;

      if(openDir != 0 && cciDirNow != 0)
      {
         if(!CCIArmedForExit)
         {
            if(cciDirNow == -openDir)
            {
               CCIArmedForExit = true;
               GlobalVariableSet(GV_ARM(), 1.0);
               Print("EA: CCI armed for exit -- crossed to the opposite side (cciDir=", cciDirNow, ")");
            }
         }
         else if(cciDirNow == openDir && brickDir == -openDir)
         {
            closeNow = true;
         }
      }

      // Collect every ticket to close -- FIFO-safe (oldest ticket first).
      // All open legs share the same openDir and close together on the
      // same closeNow condition, so closing out of ticket order gets
      // rejected by FIFO-regulated brokers (err 150) exactly like the VSL/
      // TP checks did. Ticket age always matches target-tightness order
      // here (T1 opened first/tightest, T4 last/widest), so ticket-ascending
      // is always the correct close order for this strategy.
      int qTickets[10];
      int qCount = 0;
      if(closeNow)
      {
         for(int i = OrdersTotal() - 1; i >= 0; i--)
         {
            if(!OrderSelect(i, SELECT_BY_POS, MODE_TRADES)) continue;
            if(OrderMagicNumber() != MagicNumber || OrderSymbol() != Symbol()) continue;
            if(qCount < 10) qTickets[qCount++] = OrderTicket();
         }
      }

      for(int a = 1; a < qCount; a++)
      {
         int keyT = qTickets[a];
         int b = a - 1;
         while(b >= 0 && qTickets[b] > keyT)
         {
            qTickets[b + 1] = qTickets[b];
            b--;
         }
         qTickets[b + 1] = keyT;
      }

      for(int q = 0; q < qCount; q++)
      {
         int t = qTickets[q];
         if(!OrderSelect(t, SELECT_BY_TICKET, MODE_TRADES)) continue;
         bool   wasBuy = (OrderType() == OP_BUY);
         double cp     = wasBuy ? Bid : Ask;
         if(OrderClose(t, OrderLots(), cp, Slippage))
         {
            Print("EA: CCI arm/trigger exit closed ticket=", t,
                  " openDir=", openDir, " cciDirNow=", cciDirNow, " brickDir=", brickDir);
            CCIArmedForExit  = false;
            GlobalVariableSet(GV_ARM(), 0.0);
            VirtualRemove(t);
            RemoveKnownTicket(t);
         }
         else
         {
            Print("EA: CCI arm/trigger exit FAILED ticket=", t, " err=", GetLastError(),
                  " -- stopping this pass (FIFO: retries from oldest next tick)");
            break;
         }
      }
      if(CountTrades() == 0)
      {
         knownTicketCount = 0;
         ArrayResize(knownTickets, 0);
         BreakEvenTriggered = false;
         T1_WasOpen         = false;
         CCIArmedForExit     = false;
         // BlockedDir is set HERE ONLY -- per request, SL and TP closes
         // (handled elsewhere) should allow an immediate same-direction
         // re-entry; only the CCI arm/trigger exit (this block) risks a
         // same-bar close-then-reopen loop, so only it blocks.
         if(closeNow && openDir != 0)
         {
            BlockedDir = openDir;
            GlobalVariableSet(GV_BLOCK(), (double)BlockedDir);
         }
         GlobalVariableSet(GV_BEF(), 0.0);
         GlobalVariableSet(GV_T1(),  0.0);
         GlobalVariableSet(GV_ARM(), 0.0);
      }
   }

   // --- T4 RC96+CCI REVERSAL EXIT ---
   // The T4 runner leg specifically (no TP) gets ONE MORE exit beyond
   // the shared virtual SL and the CCI arm/trigger exit above: close T4
   // ALONE the instant RC(96) AND CCI are BOTH currently against T4's
   // open direction, confirmed by a reversal brick -- a direct
   // current-state check, not an arm/trigger sequence. Uses CCI_LiveDir()
   // (genuine current CCI extremity) here, NOT CCI_Dir()'s latched state
   // -- the latch is sticky through the whole neutral zone, which was
   // making the CCI leg of this check satisfied almost all the time
   // regardless of where CCI actually was, leaving T4's exit effectively
   // decided by RC96 + the reversal brick alone. Example (buy T4): closes
   // when CCI is currently >=CCI_SellThreshold (sell side) AND RC(96) is
   // maroon (bearish), confirmed by a bearish brick. Mirrored for a sell
   // T4 (CCI currently <=CCI_BuyThreshold, RC(96) blue, confirmed by a
   // bullish brick).
   // T1-T3 are never touched here -- they already have their own TP and
   // share the virtual SL / CCI arm/trigger exit above.
   if(CountTrades() > 0)
   {
      for(int ti = OrdersTotal() - 1; ti >= 0; ti--)
      {
         if(!OrderSelect(ti, SELECT_BY_POS, MODE_TRADES)) continue;
         if(OrderMagicNumber() != MagicNumber || OrderSymbol() != Symbol()) continue;
         if(OrderComment() != "T4") continue;

         int t4Dir     = (OrderType() == OP_BUY) ? 1 : -1;
         int rc96Dir4  = RC96_Dir();
         int cciDir4   = CCI_LiveDir(GetCCI_Value(1));
         int brickDir4 = ClosedBrickDir();

         bool t4Flip = (rc96Dir4 == -t4Dir) && (cciDir4 == -t4Dir) && (brickDir4 == -t4Dir);
         if(!t4Flip) break;

         int    ticket4 = OrderTicket();
         double cp4     = (t4Dir == 1) ? Bid : Ask;
         if(OrderClose(ticket4, OrderLots(), cp4, Slippage))
         {
            Print("EA: T4 RC96+CCI reversal exit closed ticket=", ticket4,
                  " t4Dir=", t4Dir, " rc96Dir=", rc96Dir4,
                  " cciDir=", cciDir4, " brickDir=", brickDir4);
            VirtualRemove(ticket4);
            RemoveKnownTicket(ticket4);
            if(CountTrades() == 0)
            {
               knownTicketCount    = 0;
               ArrayResize(knownTickets, 0);
               BreakEvenTriggered  = false;
               T1_WasOpen          = false;
               CCIArmedForExit     = false;
               BlockedDir = t4Dir;
               GlobalVariableSet(GV_BEF(), 0.0);
               GlobalVariableSet(GV_T1(),  0.0);
               GlobalVariableSet(GV_ARM(), 0.0);
               GlobalVariableSet(GV_BLOCK(), (double)BlockedDir);
            }
         }
         else
         {
            Print("EA: T4 RC96+CCI reversal exit FAILED ticket=", ticket4, " err=", GetLastError());
         }
         break; // only one T4 ticket should ever exist
      }
   }

   // --- ENTRY-STATE DIAGNOSTIC (fires every closed brick, before any gate) ---
   {
      int    dBr    = ClosedBrickDir();
      double dCCI   = GetCCI_Value(1);
      int    dCCID  = CCI_Dir(dCCI);
      int    dRc96D = UseRC96Filter ? RC96_Dir() : 0;
      int    dEntryDir = 0;
      if(dCCID != 0 && dCCID == dBr && (!UseRC96Filter || dCCID == dRc96D)) dEntryDir = dCCID;
      bool   dJerkOK  = UseJerkFilter ? Jerk_AgreesWithDirection(dEntryDir) : true;
      bool   dBlocked = (dEntryDir != 0 && dEntryDir == BlockedDir);
      Print("ZEUS-ENTRY-STATE bar=", TimeToStr(Time[1], TIME_DATE|TIME_MINUTES),
            " brickDir=", dBr,
            " cci=", DoubleToStr(dCCI,2), " cciDir=", dCCID,
            " rc96Dir=", dRc96D, " entryDir=", dEntryDir,
            " jerkOK=", dJerkOK,
            " blockedDir=", BlockedDir, " blocked=", dBlocked,
            " cciArmedForExit=", CCIArmedForExit,
            " ready=", ReadyToTrade, " waitCycle=", WaitingForNewCycle,
            " trades=", CountTrades(), " allowNew=", AllowNewEntries);
   }

   // --- RE-ENTRY MODE (ReEntryMode input) ---
   // An SL closed a batch (any of the three SL branches, any reason) and
   // ReEntryDirection/ReEntryPrice are still pending. The moment a closed
   // brick's price comes back to that batch's original entry price,
   // reopen the SAME direction -- UNCONDITIONALLY, skipping CCI/RC96/
   // Jerk/brick entirely, since this is a mechanical retry of the same
   // setup, not a fresh signal. TEST BUILD: now uses the SAME structural
   // SL/TP computation as a fresh entry (re-evaluated at the moment of
   // re-entry, against whatever HL/LH anchor is current then -- a stale
   // anchor from before the original SL hit would defeat the whole
   // point) instead of the fixed StopLossPoints/TP1-4 ladder. Skipped
   // (same as a fresh entry) if no valid structural stop exists right
   // now. Subject to the same core safety gates as a normal entry
   // (ready, not mid-cycle-wait, flat, entries allowed) -- just not the
   // direction-confirmation ones.
   if(ReEntryMode && ReEntryDirection != 0 &&
      ReadyToTrade && !WaitingForNewCycle &&
      CountTrades() == 0 && AllowNewEntries)
   {
      double reClose = Close[1];
      bool   reHit = (ReEntryDirection == 1 && reClose >= ReEntryPrice) ||
                     (ReEntryDirection == -1 && reClose <= ReEntryPrice);
      if(reHit)
      {
         int reSL, reTp0, reTp1, reTp2, reTp3;
         ComputeStructuralSLTP(ReEntryDirection, reClose, reSL, reTp0, reTp1, reTp2, reTp3);
         Print("EA: Re-Entry Mode triggered -- price closed back at entry (",
               DoubleToStr(ReEntryPrice, Digits), ") -- reopening ",
               (ReEntryDirection == 1 ? "BUY" : "SELL"), " structural SL=", reSL, "pts");
         int tpArrRe[4];
         tpArrRe[0] = reTp0; tpArrRe[1] = reTp1; tpArrRe[2] = reTp2; tpArrRe[3] = reTp3;
         if(ReEntryDirection == 1) OpenAll(OP_BUY,  reSL, tpArrRe);
         else                      OpenAll(OP_SELL, reSL, tpArrRe);
      }
   }

   // --- ENTRY CHECK (RC96 + CCI + brick three-way agreement, Jerk gate,
   // same-direction re-entry block) ---
   // RC(RC_SecondaryPeriod), CCI (CCI<=CCI_BuyThreshold=buy, CCI>=CCI_SellThreshold=sell), and the just-
   // closed brick must ALL agree on the same direction -- RC(6) has
   // been removed entirely, it is not part of this at all. UseRC96Filter
   // =false drops RC96 out of the vote entirely (CCI+brick only). Jerk
   // is then an additional GATE (not a direction source, see
   // Jerk_AgreesWithDirection()): Jerk>0=buy, Jerk<0=sell must agree
   // with the already-decided direction before entry is permitted. Both
   // RC96 and Jerk are entry-only -- the exit (CCI arm/trigger + brick)
   // never calls either. Finally, BlockedDir vetoes entryDir if it
   // matches the direction of whichever batch most recently closed via
   // the CCI arm/trigger exit specifically (SL and TP closes never set
   // BlockedDir, so they always allow an immediate same-direction
   // re-entry) -- that direction stays blocked until the OPPOSITE
   // direction's entry condition fires at least once.
   if(ReadyToTrade && !WaitingForNewCycle &&
      CountTrades() == 0 && AllowNewEntries)
   {
      double cciEntry  = GetCCI_Value(1);
      int    cciDir    = CCI_Dir(cciEntry);
      int    brickDir  = ClosedBrickDir();
      int    rc96Dir   = UseRC96Filter ? RC96_Dir() : 0;

      int entryDir = 0;
      if(cciDir != 0 && cciDir == brickDir && (!UseRC96Filter || cciDir == rc96Dir))
         entryDir = cciDir;

      bool jerkOK  = UseJerkFilter ? Jerk_AgreesWithDirection(entryDir) : true;
      bool blocked = (entryDir != 0 && entryDir == BlockedDir);

      Print("ZEUS-FILTER[CCI] bar=", TimeToStr(Time[1], TIME_DATE|TIME_MINUTES),
            " cciDir=", cciDir, " brickDir=", brickDir, " rc96Dir=", rc96Dir,
            " entryDir=", entryDir, " jerkOK=", jerkOK,
            " blockedDir=", BlockedDir, " blocked=", blocked,
            " cci=", DoubleToStr(cciEntry,2));

      if(entryDir != 0 && jerkOK && !blocked)
      {
         if(UseZeusAI)
         {
            int action = AI_Decide();
            int slPts, tp0, tp1, tp2, tp3;
            if(AI_DecodeAction(action, slPts, tp0, tp1, tp2, tp3))
            {
               int tpArr[4];
               tpArr[0] = tp0; tpArr[1] = tp1; tpArr[2] = tp2; tpArr[3] = tp3;
               if(entryDir > 0) OpenAll(OP_BUY,  slPts, tpArr);
               else              OpenAll(OP_SELL, slPts, tpArr);
            }
            else
               Print("EA: Zeus AI chose to SKIP this signal (action=0).");
         }
         else
         {
            // TEST BUILD: structural SL (HL for a buy, LH for a sell,
            // cascading to a looser recent-extreme fallback and finally
            // a fixed floor -- see ComputeStructuralSLTP()'s declaration
            // comment) instead of the fixed StopLossPoints/TP1-4. NEVER
            // skips -- this EA takes exactly the same trades the live
            // ZeusAI.mq4 would, only the SL/TP size varies.
            int slPtsStruct, tp0s, tp1s, tp2s, tp3s;
            ComputeStructuralSLTP(entryDir, Close[1], slPtsStruct, tp0s, tp1s, tp2s, tp3s);
            int tpArrFixed[4];
            tpArrFixed[0] = tp0s; tpArrFixed[1] = tp1s; tpArrFixed[2] = tp2s; tpArrFixed[3] = tp3s;
            Print("EA: structural entry -- dir=", entryDir, " SL=", slPtsStruct, "pts (1R) TP1=", tp0s, " TP2=", tp1s, " TP3=", tp2s);
            if(entryDir > 0) OpenAll(OP_BUY,  slPtsStruct, tpArrFixed);
            else              OpenAll(OP_SELL, slPtsStruct, tpArrFixed);
         }
      }
   }

   // NOTE: the old immediate "OPPOSITE SIGNAL / CloseAll" block was removed.
   // Closing on a reversal is handled by the CCI ARM/TRIGGER + BRICK EXIT
   // block above. A second immediate closer here would bypass that check.

   // Log trades for desktop tracker
   LogTrades();
}
// +------------------------------------------------------------------+
