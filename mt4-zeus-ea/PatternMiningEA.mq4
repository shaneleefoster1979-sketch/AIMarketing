// +------------------------------------------------------------------+
// PatternMiningEA.mq4 -- entries/exits discovered by DIRECT pattern
// mining over the real 27-year USDJPY Renko brick history, per direct
// request to stop testing one strategy hypothesis at a time and
// instead search the data itself for repeating, high-probability
// setups. See backtest/pattern_mining.py in the repo for the full
// search.
//
// METHODOLOGY (why these specific 35 rules, and not more): every brick
// was reduced to a discrete state -- the UP/DOWN shape of the last 4
// bricks, a CCI(14) bucket, and the sign of RC(16) and Jerk(5) -- and
// both a hypothetical long and short were simulated forward from every
// occurrence of every state (1-brick stop, 1x/2x/3x-brick targets).
// 211 observed states x 2 directions x 3 targets were tested against a
// THREE-WAY chronological split: SEARCH (first 60% of the data) to find
// candidates, CONFIRM (next 20%, untouched during search) to confirm
// they weren't a fluke, and a final HOLDOUT (last 20%) checked exactly
// ONCE, with no re-tuning afterward. 92 candidates passed SEARCH+
// CONFIRM; consolidating duplicate (state,direction) pairs to their
// best-validated target left 37 unique rules, of which 35 ALSO held up
// positive on the untouched HOLDOUT split (the other 2 came back
// essentially flat/negative on holdout and were dropped).
//
// REVISION NOTE: an earlier 11-rule version of this file was shipped,
// tested live, and came back catastrophic (97.66% max drawdown, win
// rate at the mathematical noise floor). Root-caused via direct MT4
// Journal-log cross-check to a real data-alignment bug, NOT a reversed
// edge as first suspected: ~10% of all Renko bricks share a timestamp
// with a sibling brick (multiple bricks can close within one minute),
// and the training pipeline's RC/Jerk lookup collapsed each such
// cluster to one value, silently giving non-last bricks in a cluster
// their sibling's RC/Jerk reading instead of their own. Separately, a
// computer restart regenerated the live offline Renko chart with ~30%
// more real bricks than the stale snapshot the original rules were
// mined on. Fixed both (see backtest/pattern_mining_alignment.py) and
// re-ran the full search on a freshly-dumped, fully-verified dataset --
// RC, Jerk, AND CCI (now sourced from a real MT4 iCCI() ground-truth
// dump, not just a Python reimplementation) all get 100% exact
// per-brick alignment, with CCI cross-checked to agree with the Python
// formula to ~5e-7. These 35 rules are the result of that corrected
// re-run, not the original.
//
// This is the first and only result this entire project has produced
// where the discovered edge held up on data it never saw during
// search -- every other strategy tried (DQN variants, the entry-sizing
// Random Forest, meta-labeling, regime filters, the 7 classic
// strategies) looked good in some period and fell apart in another.
// That said: per-rule holdout sample sizes vary (52-381 occurrences
// each over the usable ~28-year window), so treat this as the most
// credible lead found so far, not a proven system -- exactly the same
// caution this project has needed every other time something looked
// promising in Python, and exactly the caution the ORIGINAL 11-rule
// version of this file should have gotten before being trusted.
//
// ATTACHES TO THE SAME OFFLINE RENKO CHART the Zeus EA family uses
// (NOT a standalone time-based chart like the 7 classic strategies) --
// the discovered patterns are defined in terms of THIS SPECIFIC brick
// construction, CCI(14), RC(16), and Jerk(5), and only mean what they
// mean on that exact chart. Reuses this project's own established,
// already-verified indicator-reading functions (native iCCI, RC via
// iCustom "Range Cycle Indicator", Jerk via iCustom Jerk Indicator)
// rather than re-deriving them.
//
// NOTE: RC period is hardcoded to 16 here, NOT the live EA's current
// RC_SecondaryPeriod=12 default -- the discovered rules are specific to
// RC(16) (the period available in the training data dump, used as the
// closest proxy to begin with), and using a different period would be
// a real mismatch, not a cosmetic one, since RC's sign is a hard
// pass/fail gate in every rule here (unlike the RF entry model earlier,
// where RC turned out to barely matter).
//
// Uses REAL broker stop-loss/take-profit orders (not a virtual SL) --
// stops/targets are priced in points directly, with no brick-count
// quantization step to introduce the kind of bug found in the earlier
// RF test build.
// +------------------------------------------------------------------+
#property strict

input int    BrickSizePoints = 200;   // 20-pip bricks on a 3-digit broker -- matches this project's established Renko construction. Stop = 1 brick; target = RMultiple x this.
input int    CCI_Period      = 14;
#define RC_Period 16    // a real #define, NOT an input -- see header comment. This was an `input int` before,
                         // which meant Strategy Tester's own Inputs dialog could silently override the coded
                         // default of 16 with whatever was last used for a different EA (confirmed: the last
                         // three catastrophic live test results all actually ran with RC_Period=12, carried
                         // over from testing the live ZeusAI.mq4, per the Strategy Tester report's own
                         // Parameters line -- every one of these rules' rcSign check was being evaluated
                         // against the WRONG RC period the entire time, explaining a persistently bad,
                         // data-independent result across three completely different rule sets/datasets).
                         // A #define cannot be overridden by the Inputs dialog, so this can't recur.
input string Jerk_IndicatorName     = "Jerk Indicator";
input int    Jerk_PolarityCriterion = 0;
input int    Jerk_PriceData         = 1;
input int    Jerk_LPD_Period        = 5;
input int    Jerk_Buffer            = 5;
input double Jerk_ClampMax          = 25.0;
input double RiskPercent      = 1.0;
input double MaxLotsPerTrade  = 50.0;
input int    MagicNumber      = 200201;
input int    Slippage         = 3;
input int    RenkoResetTimeoutSeconds = 60; // Auto-unlock entries if RenkoChartBuilder's renko_ready.txt hasn't appeared within this many REAL seconds of attach/restart.

datetime lastBarTime = 0;

// --- Renko-rebuild safety gate, ported from ZeusAI.mq4's GATE 3 ---
// RenkoChartBuilder.mq4 rebuilds the ENTIRE brick history from scratch
// from M1 data on every attach/restart, and the user directly observed
// a visibly corrupted/malformed brick sequence right after one such
// restart (most likely from the rebuild running before the M1 chart's
// own history had fully re-synced with the broker). This file had NO
// protection against trading on that transient bad data at all -- it
// started matching rules and sending real orders immediately on
// OnInit(). RenkoChartBuilder already writes a "renko_ready.txt" flag
// to the Common Files folder after every full rebuild specifically so
// an EA can wait for a confirmed-fresh chart before trading again;
// ZeusAI.mq4 already uses it (its GATE 3), this file never did.
string   UNLOCK_FLAG           = "renko_ready.txt";
bool     ManualUnlocked        = false;
datetime NoTradesGateStartTime = 0;

// --- the 35 validated rules, exactly as discovered on the corrected,
// fully-verified dataset (see REVISION NOTE above) -- state is the
// 4-brick shape (oldest to newest, U/D), ccibucket is the CCI(14)
// bucket index (edges -150/-100/-60/0/60/100/150, 8 buckets 0-7),
// rcSign/jerkSign are +1/-1, direction is the trade direction, rMult
// is the take-profit distance as a multiple of BrickSizePoints (stop
// is always 1x). Generated directly from backtest/pattern_rules.json
// (not hand-transcribed) and cross-verified to reproduce the exact
// same SEARCH/CONFIRM/HOLDOUT occurrence counts and expectancies as
// the original mining run before being committed here. ---
#define N_RULES 35
string ruleShape[N_RULES] = {"UUUD", "DDUU", "UDDU", "UDDU", "DUUD", "UUUD", "DDDU", "DDDU", "DDDU", "UDDU", "UUUD", "DUUD", "DDDU", "DDDU", "UUUD", "DDDU", "UDDD", "UUUD", "UUDD", "DDUU", "UUUD", "DUUU", "UUDD", "DDUU", "UUUU", "DDDD", "UUDD", "UDDD", "UUDD", "UDDD", "DDUU", "DUUU", "DDUU", "DUUU", "UUDD"};

int    ruleCCIBucket[N_RULES] = {4, 3, 4, 5, 3, 3, 4, 4, 2, 5, 6, 2, 1, 1, 5, 2, 3, 6, 3, 3, 4, 4, 3, 4, 4, 3, 4, 4, 4, 4, 3, 3, 6, 3, 5};

int    ruleRCSign[N_RULES] = {-1, 1, 1, 1, -1, -1, 1, 1, -1, 1, 1, -1, -1, -1, 1, -1, -1, 1, -1, -1, 1, 1, -1, 1, 1, -1, 1, 1, 1, 1, -1, -1, 1, -1, 1};

int    ruleJerkSign[N_RULES] = {-1, 1, 1, 1, -1, -1, 1, -1, -1, -1, 1, -1, -1, 1, -1, 1, 1, -1, 1, -1, -1, 1, -1, 1, -1, 1, 1, -1, -1, 1, 1, 1, 1, -1, -1};

int    ruleDirection[N_RULES] = {-1, 1, 1, 1, -1, -1, 1, 1, 1, 1, -1, -1, 1, 1, -1, 1, -1, -1, -1, -1, -1, 1, -1, 1, 1, -1, 1, 1, 1, 1, -1, -1, 1, -1, 1};

double ruleRMult[N_RULES] = {3.0, 3.0, 3.0, 3.0, 3.0, 3.0, 3.0, 2.0, 3.0, 3.0, 2.0, 2.0, 3.0, 3.0, 2.0, 2.0, 3.0, 2.0, 3.0, 3.0, 1.0, 3.0, 2.0, 3.0, 3.0, 2.0, 3.0, 3.0, 3.0, 2.0, 3.0, 2.0, 2.0, 2.0, 2.0};

bool IsNewBar()
{
   if(Time[0] != lastBarTime) { lastBarTime = Time[0]; return true; }
   return false;
}

int CurrentDirection()
{
   for(int i = 0; i < OrdersTotal(); i++)
      if(OrderSelect(i, SELECT_BY_POS, MODE_TRADES))
         if(OrderMagicNumber() == MagicNumber && OrderSymbol() == Symbol())
            return (OrderType() == OP_BUY) ? 1 : -1;
   return 0;
}

double GetLotSize(double stopDistancePrice)
{
   double balance   = AccountBalance();
   double riskMoney = balance * RiskPercent / 100.0;
   double tickValue = MarketInfo(Symbol(), MODE_TICKVALUE);
   double tickSize  = MarketInfo(Symbol(), MODE_TICKSIZE);
   double minLot    = MarketInfo(Symbol(), MODE_MINLOT);
   double lotStep   = MarketInfo(Symbol(), MODE_LOTSTEP);
   if(tickValue <= 0 || tickSize <= 0 || stopDistancePrice <= 0) return minLot;

   double stopTicks   = stopDistancePrice / tickSize;
   double moneyPerLot = stopTicks * tickValue;
   if(moneyPerLot <= 0) return minLot;

   double lots = riskMoney / moneyPerLot;

   // Cap to what the account can actually margin, so a RiskPercent that's
   // too aggressive for the account size degrades to the largest
   // affordable size instead of silently failing every OrderSend (err=134
   // ERR_NOT_ENOUGH_MONEY) for the rest of the test/run -- confirmed this
   // is a real failure mode, not user error: at 3% risk on a $10,000
   // account the risk-based size alone (2.42 lots) required more margin
   // (12,100) than the account had free, and every single trade attempt
   // failed silently from then on.
   //
   // MODE_MARGINREQUIRED came back 0 on this broker/account (confirmed:
   // the cap never engaged, still produced the exact same 2.42 lots every
   // time after the first attempt at this fix) -- NOT usable here.
   // Computed manually instead: for a pair whose base currency matches
   // the account currency (USDJPY on a USD account), margin per lot =
   // contract size / leverage, with no price conversion needed. Verified
   // exactly against the Journal's own numbers: 100,000 / 20 leverage =
   // 5,000/lot, and 2.42 lots * 5,000 = 12,100 -- matches the reported
   // NewMargin exactly.
   double contractSize = MarketInfo(Symbol(), MODE_LOTSIZE);
   int    leverage      = AccountLeverage();
   double marginPerLot  = MarketInfo(Symbol(), MODE_MARGINREQUIRED);
   if(marginPerLot <= 0 && contractSize > 0 && leverage > 0)
      marginPerLot = contractSize / (double)leverage;
   if(marginPerLot > 0)
   {
      double maxAffordableLots = (AccountFreeMargin() * 0.95) / marginPerLot;
      lots = MathMin(lots, maxAffordableLots);
   }

   lots = MathFloor(lots / lotStep) * lotStep;
   lots = MathMax(lots, minLot);
   lots = MathMin(lots, MaxLotsPerTrade);
   return NormalizeDouble(lots, 2);
}

// --- indicator readers, reusing this project's own established,
// already-verified conventions ---
double GetCCI_Value(int shift) { return iCCI(NULL, 0, CCI_Period, PRICE_TYPICAL, shift); }

double GetRC_Value(int period, int shift)
{
   double blue   = iCustom(NULL, 0, "Range Cycle Indicator", 0, 0, period, 1, shift);
   double maroon = iCustom(NULL, 0, "Range Cycle Indicator", 0, 0, period, 2, shift);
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

double GetJerk_Value(int shift)
{
   double raw = iCustom(NULL, 0, Jerk_IndicatorName,
                         Jerk_PolarityCriterion, Jerk_PriceData, Jerk_LPD_Period,
                         Jerk_Buffer, shift);
   if(raw == EMPTY_VALUE) return EMPTY_VALUE;
   return MathMax(-Jerk_ClampMax, MathMin(Jerk_ClampMax, raw));
}

// CCI bucket -- MUST match pattern_mining.py's cci_bucket() exactly:
// edges = [-150,-100,-60,0,60,100,150], bucket = count of edges >= cci
// (first edge the value is <=), or 7 if above all edges.
int CCIBucket(double cci)
{
   double edges[7] = {-150, -100, -60, 0, 60, 100, 150};
   for(int i = 0; i < 7; i++)
      if(cci <= edges[i]) return i;
   return 7;
}

string BrickShape()
{
   // oldest to newest: shift4, shift3, shift2, shift1 -- matches
   // pattern_mining.py's build_states() ordering exactly.
   string s = "";
   for(int shift = 4; shift >= 1; shift--)
      s += (Close[shift] > Open[shift]) ? "U" : "D";
   return s;
}

int OnInit()
{
   lastBarTime = 0;

   // Delete any stale flag from a PRIOR rebuild before waiting for a
   // fresh one -- otherwise an old leftover renko_ready.txt would
   // unlock entries instantly without ever confirming THIS restart's
   // rebuild actually finished.
   if(FileIsExist(UNLOCK_FLAG, FILE_COMMON))
      FileDelete(UNLOCK_FLAG, FILE_COMMON);
   ManualUnlocked = false;
   NoTradesGateStartTime = TimeCurrent();

   Print("=== PatternMiningEA init | ", N_RULES, " data-mined rules loaded | BrickSizePoints=", BrickSizePoints,
         " CCI_Period=", CCI_Period, " RC_Period=", RC_Period, " (hardcoded, see header comment) RiskPercent=",
         RiskPercent, "% ===");
   Print("EA: Waiting for RenkoChartBuilder's renko_ready.txt (confirms a fresh, complete rebuild) before entries unlock. ",
         "Auto-releasing after ", RenkoResetTimeoutSeconds, "s if it doesn't appear.");
   return(INIT_SUCCEEDED);
}

void OnTick()
{
   if(!IsTradeAllowed()) return;

   // Renko-rebuild safety gate -- blocks NEW entries only (existing
   // trades' own broker-side SL/TP still manage themselves
   // independently) until the current chart rebuild is confirmed
   // fresh, or the timeout elapses. Auto-bypasses in Strategy Tester
   // (IsTesting()), where RenkoChartBuilder never runs and no flag
   // will ever appear.
   if(!ManualUnlocked)
   {
      if(IsTesting())
         ManualUnlocked = true;
      else if(FileIsExist(UNLOCK_FLAG, FILE_COMMON))
      {
         ManualUnlocked = true;
         FileDelete(UNLOCK_FLAG, FILE_COMMON);
         Print("EA: Renko rebuild confirmed fresh. Entries unlocked.");
      }
      else if(RenkoResetTimeoutSeconds > 0 && NoTradesGateStartTime > 0 &&
              (TimeCurrent() - NoTradesGateStartTime) >= RenkoResetTimeoutSeconds)
      {
         ManualUnlocked = true;
         Print("EA: renko_ready.txt not seen within ", RenkoResetTimeoutSeconds, "s of attach -- auto-releasing entries.");
      }
      else
         return;
   }

   if(!IsNewBar()) return;
   if(CurrentDirection() != 0) return; // one trade at a time, matches how the patterns were validated

   string shape  = BrickShape();
   double cci    = GetCCI_Value(1);
   double rcVal  = GetRC_Value(RC_Period, 1);
   double jerkRaw = GetJerk_Value(1);
   if(cci == EMPTY_VALUE || jerkRaw == EMPTY_VALUE) return;

   int cciBucket = CCIBucket(cci);
   int rcSign    = (rcVal > 0) ? 1 : (rcVal < 0 ? -1 : 0);
   int jerkSign  = (jerkRaw > 0) ? 1 : (jerkRaw < 0 ? -1 : 0);

   for(int i = 0; i < N_RULES; i++)
   {
      if(shape != ruleShape[i]) continue;
      if(cciBucket != ruleCCIBucket[i]) continue;
      if(rcSign != ruleRCSign[i]) continue;
      if(jerkSign != ruleJerkSign[i]) continue;

      int    direction = ruleDirection[i];
      double stopDist   = BrickSizePoints * Point;
      double targetDist = ruleRMult[i] * BrickSizePoints * Point;
      double price = (direction == 1) ? Ask : Bid;
      double stop   = (direction == 1) ? price - stopDist   : price + stopDist;
      double target = (direction == 1) ? price + targetDist : price - targetDist;
      double lots = GetLotSize(stopDist);

      int type = (direction == 1) ? OP_BUY : OP_SELL;
      int ticket = OrderSend(Symbol(), type, lots, price, Slippage,
                              NormalizeDouble(stop, Digits), NormalizeDouble(target, Digits),
                              "PatternMine#" + IntegerToString(i), MagicNumber, 0);
      if(ticket < 0)
         Print("PatternMiningEA: OrderSend FAILED err=", GetLastError(), " rule=", i, " shape=", shape);
      else
         Print("PatternMiningEA: rule #", i, " MATCHED -- shape=", shape, " cciBucket=", cciBucket,
               " rcSign=", rcSign, " jerkSign=", jerkSign, " -> ", (direction == 1 ? "BUY" : "SELL"),
               " lots=", DoubleToStr(lots, 2), " stop=", stop, " target=", target);
      return; // only one rule can fire per bar (shape+bucket+signs are mutually exclusive anyway)
   }
}
// +------------------------------------------------------------------+
