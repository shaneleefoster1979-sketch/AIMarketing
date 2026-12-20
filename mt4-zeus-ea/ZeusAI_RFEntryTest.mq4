// +------------------------------------------------------------------+
// ZeusAI_RFEntryTest.mq4 -- STRATEGY-TESTER-ONLY TEST BUILD.
// Full copy of the live ZeusAI.mq4 (today's defaults: CCI +-60, RC(12),
// soft-relatch off, 0.75x SL/TP, original price-return-only Re-Entry
// Mode) with an entry-only Random Forest / fitted-Q model wired in,
// per direct request to try Random Forest instead of another DQN
// retrain after five straight DQN variants (v2-v6) lost to this EA's
// own fixed-parameter baseline on held-out data.
//
// SCOPE IS DELIBERATELY NARROWER than the DQN test builds: this model
// decides ONLY the entry-sizing action (skip, or a SL/TP scale factor
// 0.5x-1.5x applied to StopLossPoints/TP1-3 below) -- it is never
// asked about exits. The normal entry GATE (CCI+brick+RC agreement,
// Jerk filter) is completely UNCHANGED; the model only sizes a signal
// that gate already approved. Every mechanical exit below (virtual
// SL/TP, CCI arm/trigger+brick, T4 RC+CCI+brick reversal, breakeven)
// is exactly the live EA's own, untouched -- there is no AI exit
// decision anywhere in this file. This scope was chosen specifically
// because every DQN variant's reward-hacking problem traced back to
// its EXIT decision (near-constant early-exit under both v3's original
// per-step discounting and v5's drawdown-penalty retrain) -- removing
// exit from scope removes that whole failure mode.
//
// Trained via a direct forward COUNTERFACTUAL simulation of every
// candidate scale at every historical entry point (not slow online
// rollouts -- see rf_entry_environment.py/train_rf_entry_agent.py in
// the backtest repo), which is possible precisely because the exit
// side is purely mechanical/deterministic given a trade's SL/TP
// distance. Reported lockbox result (held-out, never touched by
// training): ~$3.9M ending vs. baseline's ~$1.9-2.0M, win rate 59.6%
// vs. 53.1%, max drawdown 15.9% vs. 14.8% -- the first AI variant this
// whole project to beat the fixed baseline by a meaningful margin on
// genuinely held-out data.
//
// 10% MAX DRAWDOWN (MaxDrawdownPercent input, per request): enforced
// ENTRY-TIME ONLY -- forces the smallest 0.5x scale on a NEW trade once
// drawdown-from-peak-equity has reached the cap, regardless of what the
// model would otherwise pick. A version that also force-closed an
// ALREADY-OPEN trade the instant floating drawdown crossed the cap was
// tried and measured WORSE on held-out data (for the fixed baseline
// too, with no AI involved at all) -- closing on floating loss just
// locks in whatever loss exists at that exact moment, often a worse
// outcome than letting the mechanical SL/TP resolve it, and can
// retrigger repeatedly through a choppy stretch. Dropped entirely, not
// just left disabled, per direct instruction after seeing that result.
// Never a skip, either version -- skipping forever once drawdown is hit
// has no way to ever recover (no trades, no equity movement, so the
// drawdown-from-peak never changes either), which an earlier attempt
// at this also hit and was corrected the same way.
//
// MODEL FORMAT: a Random Forest (50 trees, unconstrained depth -- depth
// is what drives prediction quality here, not tree count; cutting tree
// count alone from 400 to 50 barely moved held-out accuracy) is NOT
// baked into MQL4 array literals the way the DQN's weights were --
// ~84,000 total tree nodes is impractical for a single inline array
// initializer. Instead, three plain files (rf_entry_meta.csv/
// rf_entry_roots.csv/rf_entry_nodes.csv, written by export_rf_entry_
// to_mql4.py) are loaded once at OnInit() from MT4's FILE_COMMON
// folder -- the same place this EA already keeps its state/equity
// files. Verified bit-for-bit against sklearn's own predict() (max
// abs diff and argmax-decision match) by that export script before
// ever being committed, the same rigor the DQN export used.
//
// Distinct MagicNumber (112311) so this can never collide with or
// affect the live ZeusAI.mq4 or any other test build in this project.
//
// UPDATE 2026-12-20: real Strategy Tester results came back far worse
// than the Python backtest (40%+ drawdowns vs. the reported 15.9%).
// Root cause found and fixed: SL/TP here used to trigger on a COUNTED-
// BRICK approximation (SLBricksFromPoints()/tpBricks, via integer
// division against BrickSizePoints), which this EA has only ever used
// at ONE fixed SL distance (300pts) its entire history -- the first
// thing to ever vary that distance (this RF model) exposed that EVERY
// scale from 0.5x-1.5x collapses to the SAME slBricks=1 through that
// formula, while GetLotSize() still sizes the position off the much
// smaller NOMINAL distance -- a real stop-out loss far bigger,
// relative to intended risk, than the nominal distance implied. A
// second, compounding bug: T1's TP at 0.5x scale (150pts = 0.75
// bricks) integer-divided to tpBricks=0, which this EA's code
// interprets as "no target, it's a runner" (the same sentinel an
// intentionally-uncapped leg uses) -- so T1 never took profit, and
// breakeven (which only fires once T1 closes) never engaged either.
// Both bugs hit hardest exactly where the RF model leaned most (0.5x/
// 0.75x were its two most-picked non-default scales). CheckVirtualSL()/
// CheckVirtualTP() now check PRICE LEVEL ONLY, removing the brick-count
// path entirely -- matching exactly what the Python training/backtest
// already assumed, so there is no longer a live-vs-Python mismatch to
// cause this.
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

   json += "  \"open_trades\": [\n";
   bool firstOpen = true;
   for(int i = 0; i < OrdersTotal(); i++)
   {
      if(!OrderSelect(i, SELECT_BY_POS, MODE_TRADES)) continue;
      if(OrderMagicNumber() != MagicNumber || OrderSymbol() != Symbol()) continue;

      if(!firstOpen) json += ",\n";
      firstOpen = false;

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

#property strict

// +------------------------------------------------------------------+
// ZEUS AI (RF entry-sizing TEST BUILD): see this file's header comment.
// +------------------------------------------------------------------+
input bool   UseRFEntrySizing     = true;   // TEST BUILD: ON by default -- the entire point of this file. false = behaves exactly like UseZeusAI=false on the live EA (fixed StopLossPoints/TP1-4 every signal).
input double AI_QuotaTargetPct    = 10.0;   // Trailing-window equity growth target %, matches training (pace feature)
input int    AI_QuotaWindowDays   = 30;     // Trailing window length in days, matches training
input double MaxDrawdownPercent   = 10.0;   // Entry-time-only cap, per request: once equity drawdown from this run's all-time peak reaches this %, the SMALLEST scale (0.5x) is forced on any NEW trade regardless of the model's own pick -- never a skip (a full skip can never recover, since no trades means equity never moves). Does NOT touch an already-open trade -- a mid-trade force-close version was tried and measured WORSE (see header comment) and was dropped entirely.
input string RF_MetaFile          = "rf_entry_meta.csv";   // FILE_COMMON: n_trees,n_total_nodes,n_actions,n_features
input string RF_RootsFile         = "rf_entry_roots.csv";  // FILE_COMMON: one root node index per tree
input string RF_NodesFile         = "rf_entry_nodes.csv";  // FILE_COMMON: feature_idx,threshold,left,right,leaf_value per node

double   AI_RefBalance     = 0;
string   AI_RefBalanceFile = "";  // built in OnInit(), once MagicNumber (declared below) is in scope
datetime aiEquityTime[];
double   aiEquityValue[];
int      aiEquityCount = 0;
#define  AI_MAX_EQUITY_HISTORY 5000
string   AI_EquityFile = "";      // built in OnInit(), same reason

// TEST BUILD: tracks this run's all-time-high equity so RF_Decide()'s
// entry-time MaxDrawdownPercent floor can compare against it. Updated
// every tick in OnTick() (unconditionally, matching the virtual SL/TP
// checks' own cadence), not just once per closed brick, so it captures
// the TRUE peak including intrabar floating equity, not just
// candle-close snapshots.
double AI_PeakEquity = 0;

// --- Random Forest model storage (loaded once in OnInit() from the
// three RF_*File files above) ---
int    RF_NTrees    = 0;
int    RF_NNodes    = 0;
int    RF_NActions  = 0;
int    RF_NFeatures = 0;
int    RF_Roots[];
int    RF_Feature[];
double RF_Threshold[];
int    RF_Left[];
int    RF_Right[];
double RF_LeafValue[];
bool   RF_ModelLoaded = false;

input double TotalRiskPercent      = 3.0;   // Total risk % per signal
input int    StopLossPoints        = 300;   // SL in points (300 = 30 pips = 1.5 bricks on a 3-digit broker) -- 0.75x the user's own 40-pip default per optimize_defaults.py's stability sweep. The RF model, when UseRFEntrySizing is on, applies its own scale factor (0.5x-1.5x) to THIS value per signal rather than always using it as-is.
input int    TP1                   = 300;   // T1 TP in points (1.5 bricks, same 1x-of-SL ratio)
input int    TP2                   = 600;   // T2 TP in points (3 bricks, same 2x-of-SL ratio)
input int    TP3                   = 900;   // T3 TP in points (4.5 bricks, same 3x-of-SL ratio)
input int    TP4                   = 0;     // T4 TP (0 = no TP, runner) -- unchanged, still uncapped regardless of scale
input int    BrickSizePoints       = 200;   // 20-pip bricks on a 3-digit broker = 200 points. TP triggers on BRICK COUNT (tpPoints/BrickSizePoints FAVORABLE bricks closed since entry -- only bricks printing in the trade's own direction count, a pullback brick against the position does not), not price. SL (pre-breakeven) triggers the same way on ADVERSE bricks, but WEIGHTED: see SLBricksFromPoints() -- the first adverse brick is always a Renko reversal brick (2x the normal brick distance), so fewer adverse bricks are needed than the naive tpPoints/BrickSizePoints count.
input bool   Trade1Enabled         = true;
input bool   Trade2Enabled         = true;
input bool   Trade3Enabled         = true;
input bool   Trade4Enabled         = true;
input int    CCI_Period            = 14;    // standard CCI period. CCI is now the SOLE direction source for both entry and exit, triggered by CCI_BuyThreshold/CCI_SellThreshold below (a neutral zone in between gives no direction). Uses MT4's native built-in iCCI() -- same formula as MetaQuotes' stock CCI.mq4 (typical price, 0.015 constant), no custom indicator needed.
input double CCI_BuyThreshold       = -60;  // CCI at or below this level triggers the buy side (CCI_Dir()'s latch, and CCI_LiveDir()'s instantaneous check for T4's exit).
input double CCI_SellThreshold      = 60;   // CCI at or above this level triggers the sell side.
input bool   UseRC96Filter         = true;  // Gate (not a direction source): require RC(RC_SecondaryPeriod) to AGREE with the CCI+brick entry direction before entry is permitted -- the OVERALL TREND filter. Entry-only -- NOT part of the exit.
input int    RC_SecondaryPeriod    = 12;    // the only RC period left in this file -- used solely as the UseRC96Filter overall-trend confirmation and as the RF model's rc_now feature. Changed from 8 to 12 per direct instruction after real Strategy Tester testing found RC(12) better in practice (the live EA's own default was updated the same way). The RF model was trained reading RC(8), not RC(12) -- feeding it RC(12) instead is a train/serve mismatch, but rc_now is this model's LEAST important of its 6 features by a wide margin (~0.3% importance vs. 20-30% for the top features), so the practical effect on the model's own decisions should be minor. The entry GATE (UseRC96Filter), which decides whether a trade happens at all, is the part this change actually matters for.
input bool   UseCCISoftRelatch     = false; // Defaulted OFF per optimize_defaults.py's stability sweep -- see the live EA's own comment on this input for the full rationale.
input bool   UseJerkFilter         = true;  // Gate (not a direction source): require Jerk to AGREE with the CCI+brick entry direction (Jerk>0=buy, Jerk<0=sell -- normal/momentum sign) before entry is permitted. Entry-only -- NOT part of the exit.
input string Jerk_IndicatorName    = "Jerk Indicator"; // exact name iCustom() loads by -- include a subfolder prefix (e.g. "Market\\Jerk Indicator") if it's not directly in MQL4/Indicators
input int    Jerk_PolarityCriterion = 0;    // confirmed via Jerk_Probe.mq4: matches "Signal Polarity Criterion" = Jerk_Acceleration
input int    Jerk_PriceData         = 1;    // confirmed via Jerk_Probe.mq4: matches "Select Price Data" = Bar_Close
input int    Jerk_LPD_Period        = 5;    // must match the real Jerk Indicator's LPD Period input
input int    Jerk_Buffer            = 5;    // confirmed buffer index -- the only colored (DeepSkyBlue) line
input double Jerk_ClampMax          = 25.0; // raw value is clamped to +-this before use, matching the indicator's own fixed scale
input bool   AllowNewEntries       = true;  // Uncheck to pause entries after manual close
input bool   ReEntryMode           = true;  // If true (default): after SL closes a batch for ANY reason, reopen the SAME direction, unconditionally (no CCI/RC96/Jerk/brick check), the moment a closed brick's price comes back to that batch's original entry price. Always uses fixed StopLossPoints/TP1-4 (never the RF path), same as the live EA's own convention. False disables this entirely.
input bool   BypassRenkoResetGate   = false; // TESTER ONLY: skip the Renko-reset unlock handshake (leave false for live)
input int    RenkoResetTimeoutSeconds = 60; // Auto-unlock entries if Renko Reset script hasn't run within this many seconds
input double MaxLotsPerTrade       = 50.0;  // Broker max lot size per trade
input bool   KeepTradesOverWeekend = true;
input int    MarketCloseHour       = 21;
input int    MarketCloseMinute     = 55;
input int    MagicNumber           = 112311; // distinct from the live ZeusAI.mq4's 112233 and every other test build in this project -- this is the RF entry-sizing TEST build
input int    Slippage              = 3;
// Risk weight per trade leg - must sum to 100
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
bool CCIArmedForExit    = false;
int  BlockedDir         = 0;
int    ReEntryDirection = 0;
double ReEntryPrice     = 0;
int CCILatchedDir = 0;

bool ReadyToTrade         = false;

bool     StartupLockout    = false;
datetime StartupTime       = 0;
int      StartupTickCount  = 0;
bool     ManualUnlocked    = false;
string   UNLOCK_FLAG       = "renko_ready.txt";
int      LOCKOUT_MINUTES   = 2;

int      ChartSettleTickCount = 0;
int      CHART_SETTLE_SECONDS = 120;

datetime NoTradesGateStartTime = 0;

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
double vSL[MAX_TRADES];
int    vSLBricks[MAX_TRADES];
double vTP[MAX_TRADES];
int    vTPBricks[MAX_TRADES];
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
// +------------------------------------------------------------------+
string StateFileName()
{
   return "Zeus_state_" + IntegerToString(MagicNumber) + ".csv";
}

void SaveStateToFile()
{
   int h = FileOpen(StateFileName(), FILE_WRITE|FILE_CSV|FILE_COMMON, ',');
   if(h == INVALID_HANDLE)
   {
      Print("EA: WARNING - could not write state file err=", GetLastError());
      return;
   }
   FileWrite(h, "ticket", "vsl", "vtp", "vbe");
   for(int i = 0; i < vCount; i++)
      FileWrite(h, vTicket[i],
                   DoubleToStr(vSL[i], Digits),
                   DoubleToStr(vTP[i], Digits),
                   DoubleToStr(vBEPrice[i], Digits));
   FileClose(h);
}

bool LoadTicketFromFile(int ticket, double &outSL, double &outTP, double &outBE)
{
   int h = FileOpen(StateFileName(), FILE_READ|FILE_CSV|FILE_COMMON, ',');
   if(h == INVALID_HANDLE) return false;
   bool found = false;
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

      bool fromFile = LoadTicketFromFile(ticket, savedSL, savedTP, savedBE);
      if(fromFile)
         Print("EA: ticket ", ticket, " state restored from file.");

      if(savedSL == 0 && GlobalVariableCheck(GV_SL(ticket)))
         savedSL = GlobalVariableGet(GV_SL(ticket));
      if(savedTP == 0 && GlobalVariableCheck(GV_TP(ticket)))
         savedTP = GlobalVariableGet(GV_TP(ticket));
      if(savedBE == 0 && GlobalVariableCheck(GV_BE(ticket)))
         savedBE = GlobalVariableGet(GV_BE(ticket));

      if(savedSL == 0)
      {
         if(OrderType() == OP_BUY)
            savedSL = NormalizeDouble(OrderOpenPrice() - StopLossPoints * Point, Digits);
         else
            savedSL = NormalizeDouble(OrderOpenPrice() + StopLossPoints * Point, Digits);
         Print("EA: VSL for ticket ", ticket, " recalculated from open price.");
      }

      if(savedTP == 0)
      {
         string lbl   = OrderComment();
         int    tpPts = 0;
         if(lbl == "T1")      tpPts = TP1;
         else if(lbl == "T2") tpPts = TP2;
         else if(lbl == "T3") tpPts = TP3;
         else if(lbl == "T4") tpPts = TP4;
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
            Print("EA: *** WARNING ticket ", ticket,
                  " has no recoverable TP (comment='", lbl,
                  "'). Leg will not auto-TP. Manage manually. ***");
         }
      }

      if(savedBE == 0) savedBE = OrderOpenPrice();

      // NOTE: this recalculated fallback uses the FIXED StopLossPoints/
      // TP1-4 inputs, not whatever scale the RF model actually chose
      // for this leg at entry -- same disclosed last-resort limitation
      // the DQN test build has, and practically unreachable in a
      // Strategy-Tester-only run with no real restarts.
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
// RANDOM FOREST MODEL LOADING + TRAVERSAL
// +------------------------------------------------------------------+
bool RF_LoadModel()
{
   int mh = FileOpen(RF_MetaFile, FILE_READ|FILE_CSV|FILE_COMMON, ',');
   if(mh == INVALID_HANDLE)
   {
      Print("EA: *** RF model meta file '", RF_MetaFile, "' not found in Files\\Common\\Files -- ",
            "run export_rf_entry_to_mql4.py and copy rf_entry_meta.csv/rf_entry_roots.csv/rf_entry_nodes.csv there. ",
            "UseRFEntrySizing will behave as if OFF. ***");
      return false;
   }
   RF_NTrees    = (int)StringToInteger(FileReadString(mh));
   RF_NNodes    = (int)StringToInteger(FileReadString(mh));
   RF_NActions  = (int)StringToInteger(FileReadString(mh));
   RF_NFeatures = (int)StringToInteger(FileReadString(mh));
   FileClose(mh);

   if(RF_NTrees <= 0 || RF_NNodes <= 0)
   {
      Print("EA: *** RF model meta file malformed (n_trees=", RF_NTrees, " n_nodes=", RF_NNodes, "). ***");
      return false;
   }

   ArrayResize(RF_Roots, RF_NTrees);
   int rh = FileOpen(RF_RootsFile, FILE_READ|FILE_CSV|FILE_COMMON, ',');
   if(rh == INVALID_HANDLE)
   {
      Print("EA: *** RF roots file '", RF_RootsFile, "' not found. ***");
      return false;
   }
   for(int t = 0; t < RF_NTrees; t++)
   {
      if(FileIsEnding(rh)) { Print("EA: *** RF roots file ended early at tree ", t, ". ***"); FileClose(rh); return false; }
      RF_Roots[t] = (int)StringToInteger(FileReadString(rh));
   }
   FileClose(rh);

   ArrayResize(RF_Feature,   RF_NNodes);
   ArrayResize(RF_Threshold, RF_NNodes);
   ArrayResize(RF_Left,      RF_NNodes);
   ArrayResize(RF_Right,     RF_NNodes);
   ArrayResize(RF_LeafValue, RF_NNodes);

   int nh = FileOpen(RF_NodesFile, FILE_READ|FILE_CSV|FILE_COMMON, ',');
   if(nh == INVALID_HANDLE)
   {
      Print("EA: *** RF nodes file '", RF_NodesFile, "' not found. ***");
      return false;
   }
   for(int n = 0; n < RF_NNodes; n++)
   {
      if(FileIsEnding(nh)) { Print("EA: *** RF nodes file ended early at node ", n, " of ", RF_NNodes, ". ***"); FileClose(nh); return false; }
      RF_Feature[n]   = (int)StringToInteger(FileReadString(nh));
      RF_Threshold[n] = StringToDouble(FileReadString(nh));
      RF_Left[n]      = (int)StringToInteger(FileReadString(nh));
      RF_Right[n]     = (int)StringToInteger(FileReadString(nh));
      RF_LeafValue[n] = StringToDouble(FileReadString(nh));
   }
   FileClose(nh);

   Print("EA: RF model loaded -- ", RF_NTrees, " trees, ", RF_NNodes, " total nodes, ",
         RF_NActions, " actions, ", RF_NFeatures, " features.");
   return true;
}

// Walks ONE tree from its root to a leaf: at each node, go left if
// x[feature] <= threshold, else right; a node is a leaf when
// RF_Feature[node] == -1 (sklearn's own convention, carried through
// export_rf_entry_to_mql4.py unchanged).
double RF_WalkTree(int root, double &x[])
{
   int node = root;
   while(RF_Feature[node] != -1)
   {
      if(x[RF_Feature[node]] <= RF_Threshold[node])
         node = RF_Left[node];
      else
         node = RF_Right[node];
   }
   return RF_LeafValue[node];
}

// Forest prediction = mean across all trees -- sklearn
// RandomForestRegressor.predict()'s own definition, exactly.
double RF_Predict(double &x[])
{
   double total = 0.0;
   for(int t = 0; t < RF_NTrees; t++)
      total += RF_WalkTree(RF_Roots[t], x);
   return total / RF_NTrees;
}

// Builds one row per action (one-hot action columns + the shared
// feature columns, exactly matching rf_entry_environment.build_dataset's
// row layout) and returns the argmax action -- mirrors
// train_rf_entry_agent.py's rf_choose_action() exactly.
int RF_ChooseAction(double &features[])
{
   int    bestAction = 0;
   double bestReward  = -1.0e18;
   for(int a = 0; a < RF_NActions; a++)
   {
      double row[];
      ArrayResize(row, RF_NActions + RF_NFeatures);
      ArrayInitialize(row, 0.0);
      row[a] = 1.0;
      for(int f = 0; f < RF_NFeatures; f++)
         row[RF_NActions + f] = features[f];

      double reward = RF_Predict(row);
      if(reward > bestReward) { bestReward = reward; bestAction = a; }
   }
   return bestAction;
}

// +------------------------------------------------------------------+
int OnInit()
{
   Print("=== ZEUS AI RF-ENTRY TEST BUILD 2026-12-20 | Primary Entry=RC96+CCI(latched trigger, Buy<=", CCI_BuyThreshold, " Sell>=", CCI_SellThreshold, ", SoftRelatch=", UseCCISoftRelatch, ")+brick agreement+Jerk gate+same-dir block, Mechanical Exit=SL/TP/CCI arm-trigger+brick/T4 RC96+CCI(live)+brick reversal (100% unchanged from live EA -- no AI exit anywhere in this file), ReEntryMode=", ReEntryMode, " | UseRFEntrySizing=", UseRFEntrySizing, " (entry sizing only: skip or 0.5x-1.5x scale, MaxDrawdownPercent=", MaxDrawdownPercent, "% entry-time-only floor, forces smallest scale not skip) ===");
   lastBarTime          = 0;
   ReadyToTrade         = false;
   ChartSettleTickCount = GetTickCount();
   RestoreStateFromGlobalVariables();
   AI_RefBalanceFile = "ZeusAI_refbalance_" + IntegerToString(MagicNumber) + ".txt";
   AI_EquityFile     = "ZeusAI_equity_"     + IntegerToString(MagicNumber) + ".csv";
   AI_LoadOrInitRefBalance();
   AI_LoadEquityHistory();

   RF_ModelLoaded = RF_LoadModel();
   if(UseRFEntrySizing && !RF_ModelLoaded)
      Print("EA: *** UseRFEntrySizing is ON but the RF model failed to load -- entries will fall back to fixed StopLossPoints/TP1-4 until this is fixed. ***");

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

   if(FileIsExist(UNLOCK_FLAG, FILE_COMMON))
      FileDelete(UNLOCK_FLAG, FILE_COMMON);

   ManualUnlocked = false;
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
   GlobalVariableSet(GV_BEF(), BreakEvenTriggered ? 1.0 : 0.0);
   GlobalVariableSet(GV_T1(),  T1_WasOpen         ? 1.0 : 0.0);
   GlobalVariableSet(GV_ARM(), CCIArmedForExit     ? 1.0 : 0.0);
   GlobalVariableSet(GV_BLOCK(), (double)BlockedDir);
   GlobalVariableSet(GV_CCILATCH(), (double)CCILatchedDir);
   GlobalVariableSet(GV_REDIR(), (double)ReEntryDirection);
   GlobalVariableSet(GV_REPRICE(), ReEntryPrice);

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

int RC96_Dir()
{
   double rc96 = GetRC_Value_ForPeriod(RC_SecondaryPeriod);
   return (rc96 > 0) ? 1 : (rc96 < 0) ? -1 : 0;
}

double GetCCI_Value(int shift)
{
   return iCCI(NULL, 0, CCI_Period, PRICE_TYPICAL, shift);
}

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

int CCI_LiveDir(double cci)
{
   if(cci == EMPTY_VALUE) return 0;
   if(cci <= CCI_BuyThreshold) return  1;
   if(cci >= CCI_SellThreshold) return -1;
   return 0;
}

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

double GetJerk_Value(int shift)
{
   double raw = iCustom(NULL, 0, Jerk_IndicatorName,
                         Jerk_PolarityCriterion, Jerk_PriceData, Jerk_LPD_Period,
                         Jerk_Buffer, shift);
   if(raw == EMPTY_VALUE) return EMPTY_VALUE;
   return MathMax(-Jerk_ClampMax, MathMin(Jerk_ClampMax, raw));
}

int Jerk_Dir(double jerk)
{
   if(jerk == EMPTY_VALUE) return 0;
   if(jerk >  0) return  1;
   if(jerk <  0) return -1;
   return 0;
}

bool Jerk_AgreesWithDirection(int dir)
{
   if(dir == 0) return false;
   return (Jerk_Dir(GetJerk_Value(1)) == dir);
}

int ClosedBrickDir()
{
   double o = Open[1];
   double c = Close[1];
   if(c > o) return  1;
   if(c < o) return -1;
   return 0;
}

// +------------------------------------------------------------------+
// ZEUS AI (RF) -- feature build, entry-sizing decision, action decode,
// equity history. No exit decision anywhere -- see header comment.
// +------------------------------------------------------------------+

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

// TEST BUILD: current equity drawdown, as a %, from AI_PeakEquity
// (this run's all-time-high equity, updated every tick in OnTick()) --
// feeds MaxDrawdownPercent's entry-time-only floor in RF_Decide().
double AI_CurrentDrawdownPct()
{
   if(AI_PeakEquity <= 0) return 0.0;
   double dd = (AI_PeakEquity - AccountEquity()) / AI_PeakEquity * 100.0;
   return MathMax(dd, 0.0);
}

// Mirrors decode_entry_action() in rf_entry_environment.py exactly:
// action 0 = skip; actions 1-5 = take at a SCALE FACTOR (0.5x-1.5x)
// applied to THIS FILE'S OWN StopLossPoints/TP1/TP2/TP3 inputs,
// preserving their 1x/2x/3x-of-SL ratio. T4 (tp3 here) stays the
// uncapped runner regardless of scale.
bool RF_DecodeAction(int action, int &slPoints, int &tp0, int &tp1, int &tp2, int &tp3)
{
   if(action == 0) return false;

   double scaleChoices[5] = {0.5, 0.75, 1.0, 1.25, 1.5};
   double scale = scaleChoices[action - 1];

   slPoints = (int)MathRound(StopLossPoints * scale);
   tp0      = (int)MathRound(TP1 * scale);
   tp1      = (int)MathRound(TP2 * scale);
   tp2      = (int)MathRound(TP3 * scale);
   tp3      = 0;

   return true;
}

// Builds the same 6 features training used (cci_value, rc_now,
// jerk_now, pace, log_eq, dd_gap -- see rf_entry_environment.
// extract_features()), applies the entry-time-only MaxDrawdownPercent
// floor (forces the smallest 0.5x scale, action=1, never a skip --
// see this file's header comment on why), and returns the RF's chosen
// action otherwise.
int RF_Decide()
{
   double cciVal  = GetCCI_Value(1);
   double rcNow   = GetRC_Value_ForPeriod(RC_SecondaryPeriod);
   double jerkRaw = GetJerk_Value(1);
   double jerkNow = (jerkRaw == EMPTY_VALUE) ? 0.0 : jerkRaw;

   double equity      = AccountEquity();
   double trailingRet  = AI_TrailingReturn(TimeCurrent(), equity);
   double pace         = trailingRet - (AI_QuotaTargetPct / 100.0);
   double logEq        = MathLog(MathMax(equity, 1.0) / MathMax(AI_RefBalance, 1.0));
   double ddPct        = AI_CurrentDrawdownPct();
   double ddGap        = ddPct / MaxDrawdownPercent;

   double x[6];
   x[0] = cciVal;
   x[1] = rcNow;
   x[2] = jerkNow;
   x[3] = pace;
   x[4] = logEq;
   x[5] = ddGap;

   int action = RF_ChooseAction(x);

   if(ddPct >= MaxDrawdownPercent && action != 1)
   {
      Print("EA: RF entry-decide -- MaxDrawdownPercent floor reached (dd=",
            DoubleToStr(ddPct, 2), "% >= ", DoubleToStr(MaxDrawdownPercent, 2),
            "%) -- forcing smallest scale (0.5x) instead of RF's own pick=", action);
      action = 1;
   }

   Print("EA: RF entry-decide -- cci=", DoubleToStr(cciVal,2), " rc=", DoubleToStr(rcNow,4),
         " jerk=", DoubleToStr(jerkNow,4), " pace=", DoubleToStr(pace,4),
         " logEq=", DoubleToStr(logEq,4), " ddPct=", DoubleToStr(ddPct,2),
         " -> action=", action);
   return action;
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

   double hardMax = MathMin(maxLot, MaxLotsPerTrade);

   double totalRiskMoney = AccountBalance() * TotalRiskPercent / 100.0;
   double tradeMoney     = totalRiskMoney * weightPct / 100.0;

   double tickValue = MarketInfo(Symbol(), MODE_TICKVALUE);
   double tickSize  = MarketInfo(Symbol(), MODE_TICKSIZE);
   if(tickValue <= 0 || tickSize <= 0) return(minLot);

   double slTicks     = (slPoints * Point) / tickSize;
   double moneyPerLot = slTicks * tickValue;
   if(moneyPerLot <= 0) return(minLot);

   double lots = tradeMoney / moneyPerLot;
   lots = MathFloor(lots / lotStep) * lotStep;
   lots = MathMax(lots, minLot);
   lots = MathMin(lots, hardMax);
   lots = NormalizeDouble(lots, 2);

   if(lots >= hardMax)
      Print("EA: LotSize [CAPPED AT MAX] weight=", weightPct,
            "% lots=", DoubleToStr(lots,2));

   return(lots);
}

// +------------------------------------------------------------------+
// OpenTrade
// +------------------------------------------------------------------+
int SLBricksFromPoints(int slPoints)
{
   if(slPoints <= 0) return 0;
   int totalBricksOfDistance = slPoints / BrickSizePoints;
   return 1 + MathMax(0, totalBricksOfDistance - 2);
}

void OpenTrade(int type, double entry, double candleClose,
               int tpPoints, string label, int weightPct, int slPoints)
{
   double vsl = (type == OP_BUY)
                ? NormalizeDouble(candleClose - slPoints * Point, Digits)
                : NormalizeDouble(candleClose + slPoints * Point, Digits);
   int slBricks = SLBricksFromPoints(slPoints);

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
   double entry = NormalizeDouble((type == OP_BUY) ? Ask : Bid, Digits);
   double candleClose = NormalizeDouble(Close[1], Digits);

   if(Trade1Enabled) OpenTrade(type, entry, candleClose, tpPoints[0], "T1", T1_Weight, slPoints);
   if(Trade2Enabled) OpenTrade(type, entry, candleClose, tpPoints[1], "T2", T2_Weight, slPoints);
   if(Trade3Enabled) OpenTrade(type, entry, candleClose, tpPoints[2], "T3", T3_Weight, slPoints);
   if(Trade4Enabled) OpenTrade(type, entry, candleClose, tpPoints[3], "T4", T4_Weight, slPoints);

   T1_WasOpen         = true;
   BreakEvenTriggered = false;
   CCIArmedForExit     = false;
   BlockedDir = 0;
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
   double candleClose = Close[1];
   int    qTickets[10];
   int    qCount = 0;

   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      if(!OrderSelect(i, SELECT_BY_POS, MODE_TRADES)) continue;
      if(OrderMagicNumber() != MagicNumber || OrderSymbol() != Symbol()) continue;

      int ticket = OrderTicket();
      bool hit = false;

      // PRICE-LEVEL ONLY in this test build -- see header comment on
      // the brick-count quantization bug this replaces. The live EA's
      // brick-count SL trigger (SLBricksFromPoints()) was only ever
      // exercised at ONE fixed SL distance (300pts) for this whole
      // project's history, where it happens to round to exactly 1
      // brick; varying the distance (what the RF model does) exposed
      // that EVERY scale from 0.5x-1.5x collapses to the same
      // slBricks=1 via that formula's integer division, while
      // GetLotSize() still sizes the position off the much smaller
      // NOMINAL distance -- a real loss on stop-out far bigger,
      // relative to the intended risk, than the nominal distance
      // implies. Checking price level directly (matching exactly what
      // the Python training/backtest already assumed) removes this
      // mismatch at the root instead of patching the rounding.
      if(BreakEvenTriggered)
      {
         double vsl = VirtualGetSL(ticket);
         if(vsl == 0) continue;
         double livePrice = (OrderType() == OP_BUY) ? Bid : Ask;
         if(OrderType() == OP_BUY  && livePrice <= vsl) hit = true;
         if(OrderType() == OP_SELL && livePrice >= vsl) hit = true;
      }
      else
      {
         double vsl = VirtualGetSL(ticket);
         if(vsl == 0) continue;
         if(OrderType() == OP_BUY  && candleClose <= vsl) hit = true;
         if(OrderType() == OP_SELL && candleClose >= vsl) hit = true;
      }

      if(hit && qCount < 10)
      {
         qTickets[qCount] = ticket;
         qCount++;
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
      int ticket = qTickets[q];
      if(!OrderSelect(ticket, SELECT_BY_TICKET, MODE_TRADES)) continue;
      double cp           = (OrderType() == OP_BUY) ? Bid : Ask;
      int    stoppedType  = OrderType();
      double stoppedEntry = OrderOpenPrice();
      if(OrderClose(ticket, OrderLots(), cp, Slippage))
      {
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
         else
         {
            Print("EA: VSL hit (price level, candle close) - closed ticket=", ticket,
                  " CandleClose=", candleClose, " VSL=", VirtualGetSL(ticket));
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

bool ChartHasSettled()
{
   return (int)(GetTickCount() - ChartSettleTickCount) >= CHART_SETTLE_SECONDS * 1000;
}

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
   double candleClose = Close[1];
   int qTickets[10];
   int qCount = 0;

   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      if(!OrderSelect(i, SELECT_BY_POS, MODE_TRADES)) continue;
      if(OrderMagicNumber() != MagicNumber || OrderSymbol() != Symbol()) continue;

      int ticket = OrderTicket();
      bool hit = false;

      // PRICE-LEVEL ONLY -- see CheckVirtualSL()'s comment. The
      // brick-count path this replaces had a SECOND, compounding bug
      // at small RF scales: T1's TP at 0.5x (150pts = 0.75 bricks)
      // integer-divided to tpBricks=0, which this EA's code treats as
      // "no target, it's a runner" (the SAME sentinel used for an
      // intentionally-uncapped leg) -- so T1 never took profit, and
      // since CheckBreakEven() only fires once T1 closes, breakeven
      // protection never engaged for that batch either. vtp==0 below
      // is an unambiguous true "no target" check (a real price can
      // never equal exactly 0), so this bug cannot recur.
      double vtp = VirtualGetTP(ticket);
      if(vtp == 0) continue;
      if(OrderType() == OP_BUY  && candleClose >= vtp) hit = true;
      if(OrderType() == OP_SELL && candleClose <= vtp) hit = true;

      if(hit && qCount < 10)
      {
         qTickets[qCount] = ticket;
         qCount++;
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
      int ticket = qTickets[q];
      if(!OrderSelect(ticket, SELECT_BY_TICKET, MODE_TRADES)) continue;
      double cp = (OrderType() == OP_BUY) ? Bid : Ask;
      if(OrderClose(ticket, OrderLots(), cp, Slippage))
      {
         Print("EA: VTP hit (price level, candle close) - closed ticket=", ticket,
               " CandleClose=", candleClose, " VTP=", VirtualGetTP(ticket));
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
   if(!IsTradeAllowed()) return;

   if(IsNearWeekendClose()) { CloseAll(); return; }

   CheckVirtualSL();
   CheckVirtualTP();

   // TEST BUILD: track this run's all-time-high equity every tick --
   // feeds MaxDrawdownPercent's entry-time-only floor in RF_Decide().
   AI_PeakEquity = MathMax(AI_PeakEquity, AccountEquity());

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
         return;
      }
   }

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
      if(WaitingForNewCycle && CountTrades() == 0) return;
   }

   bool newBar = IsNewBar();
   if(!newBar) return;

   CCI_TrySoftRelatch(GetCCI_Value(1), ClosedBrickDir(), RC96_Dir());

   AI_SaveEquitySnapshot(Time[1], AccountEquity());

   CheckBreakEven();

   if(CountTrades() == 0)
   {
      BreakEvenTriggered = false;
      T1_WasOpen         = false;
      CCIArmedForExit     = false;
      GlobalVariableSet(GV_BEF(), 0.0);
      GlobalVariableSet(GV_T1(),  0.0);
      GlobalVariableSet(GV_ARM(), 0.0);
   }

   // --- CCI ARM/TRIGGER + BRICK EXIT (100% unchanged mechanical exit) ---
   if(CountTrades() > 0)
   {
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

   // --- T4 RC96+CCI REVERSAL EXIT (100% unchanged mechanical exit) ---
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
         break;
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

   // --- RE-ENTRY MODE (ReEntryMode input) -- always fixed StopLossPoints/TP1-4, never the RF path ---
   if(ReEntryMode && ReEntryDirection != 0 &&
      ReadyToTrade && !WaitingForNewCycle &&
      CountTrades() == 0 && AllowNewEntries)
   {
      double reClose = Close[1];
      bool   reHit = (ReEntryDirection == 1 && reClose >= ReEntryPrice) ||
                     (ReEntryDirection == -1 && reClose <= ReEntryPrice);
      if(reHit)
      {
         Print("EA: Re-Entry Mode triggered -- price closed back at entry (",
               DoubleToStr(ReEntryPrice, Digits), ") -- reopening ",
               (ReEntryDirection == 1 ? "BUY" : "SELL"));
         int tpArrRe[4];
         tpArrRe[0] = TP1; tpArrRe[1] = TP2; tpArrRe[2] = TP3; tpArrRe[3] = TP4;
         if(ReEntryDirection == 1) OpenAll(OP_BUY,  StopLossPoints, tpArrRe);
         else                      OpenAll(OP_SELL, StopLossPoints, tpArrRe);
      }
   }

   // --- ENTRY CHECK (RC96 + CCI + brick three-way agreement, Jerk gate,
   // same-direction re-entry block -- UNCHANGED gate. RF only sizes a
   // signal this gate already approved.) ---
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
         if(UseRFEntrySizing && RF_ModelLoaded)
         {
            int action = RF_Decide();
            int slPts, tp0, tp1, tp2, tp3;
            if(RF_DecodeAction(action, slPts, tp0, tp1, tp2, tp3))
            {
               int tpArr[4];
               tpArr[0] = tp0; tpArr[1] = tp1; tpArr[2] = tp2; tpArr[3] = tp3;
               if(entryDir > 0) OpenAll(OP_BUY,  slPts, tpArr);
               else              OpenAll(OP_SELL, slPts, tpArr);
            }
            else
               Print("EA: RF chose to SKIP this signal (action=0).");
         }
         else
         {
            int tpArrFixed[4];
            tpArrFixed[0] = TP1; tpArrFixed[1] = TP2; tpArrFixed[2] = TP3; tpArrFixed[3] = TP4;
            if(entryDir > 0) OpenAll(OP_BUY,  StopLossPoints, tpArrFixed);
            else              OpenAll(OP_SELL, StopLossPoints, tpArrFixed);
         }
      }
   }

   LogTrades();
}
// +------------------------------------------------------------------+
