// +------------------------------------------------------------------+
// PatternMiningEA_V2_MetaLabel.mq4 -- regime-filter / meta-labeling
// layer on top of PatternMiningEA_V2.mq4's 16 Bollinger/ATR/Stochastic
// rules. Built per direct request ("make sure it can adapt to regime
// changes as well like the first one") -- same fix as
// PatternMiningEA_MetaLabel.mq4 applied to the first mining result: a
// live classifier gate that decides whether to take a given rule
// firing, rather than a frozen table with no adaptation mechanism.
//
// PRIMARY model: COMPLETELY UNCHANGED from PatternMiningEA_V2.mq4 --
// same 16 hardcoded (shape, BB-bucket, ATR-zone, Stoch-bucket) ->
// (direction, R-multiple) rules, same entries, same fixed-ladder
// SL/TP, same risk-% position sizing. This file only adds a binary
// take/skip gate on top.
//
// SECONDARY (meta) model: a RandomForestClassifier (200 trees) trained
// on the REALIZED R-outcome of every historical occurrence where one
// of the 16 rules fired, within the window real H4 data is available
// for (2023-05-11 to 2026-07-22 -- see backtest/pattern_mining_v2_
// meta_label.py). Features deliberately avoid re-deriving what the
// primary rule already hard-gates on -- instead: which rule fired,
// the continuous Bollinger/ATR/Stochastic values the primary rule
// only sees as a bucket/zone, the ORIGINAL model's own RC(16) (reused
// here purely as independent cross-regime context -- turned out to be
// the single most important feature, importance 0.38), real H4 trend
// distance, and real elapsed time across the current 4-brick window.
//
// THRESHOLD: 0.45 -- chosen on DEV data only (same discipline as the
// first meta-label layer's threshold sweep), then confirmed on the
// untouched lockbox split: win rate 46.8%->66.4%, ending equity ~2.2x
// higher, AND max drawdown cut from 13.6% to 5.4% -- all three
// improving together, a cleaner result than the first meta-label
// layer's.
//
// Needs 3 data files from backtest/export_pattern_mining_v2_meta_
// label_to_mql4.py in MT4's Files\Common\Files folder before running:
// pm_v2_meta_label_meta.csv, pm_v2_meta_label_roots.csv,
// pm_v2_meta_label_nodes.csv
// +------------------------------------------------------------------+
#property strict

input int    BrickSizePoints = 200;   // 20-pip bricks on a 3-digit broker -- matches this project's established Renko construction. Stop = 1 brick; target = RMultiple x this.
input int    BB_Period       = 20;
input double BB_Deviation    = 2.0;
input int    ATR_Period      = 14;
input int    Stoch_KPeriod   = 5;
input int    Stoch_DPeriod   = 3;
input int    Stoch_Slowing   = 3;
#define RC_Period 16    // real #define, not an input -- see PatternMiningEA.mq4's header comment for why
                         // (Strategy Tester's Inputs dialog can silently override an input with whatever was
                         // last used for a different EA; a #define can't be touched that way).
input double RiskPercent     = 1.0;
input double MaxLotsPerTrade = 50.0;
input int    MagicNumber     = 200302;
input int    Slippage        = 3;

// +------------------------------------------------------------------+
// Meta-label gate inputs
// +------------------------------------------------------------------+
input bool   UseMetaLabel          = true;   // the entire point of this file -- false reproduces plain PatternMiningEA_V2.mq4 exactly.
input double MetaProbThreshold     = 0.45;   // minimum P(win) required to take a signal -- see header comment for why 0.45.
input int    H4_MA_Period          = 50;     // SMA period on real H4 closes -- matches the project's established default.
input string Meta_MetaFile         = "pm_v2_meta_label_meta.csv";   // FILE_COMMON: n_trees,n_total_nodes,n_features
input string Meta_RootsFile        = "pm_v2_meta_label_roots.csv";  // FILE_COMMON: one root node index per tree
input string Meta_NodesFile        = "pm_v2_meta_label_nodes.csv";  // FILE_COMMON: feature_idx,threshold,left,right,leaf_value per node

int    Meta_NTrees    = 0;
int    Meta_NNodes    = 0;
int    Meta_NFeatures = 0;
int    Meta_Roots[];
int    Meta_Feature[];
double Meta_Threshold[];
int    Meta_Left[];
int    Meta_Right[];
double Meta_LeafValue[];
bool   Meta_ModelLoaded = false;

datetime lastBarTime = 0;

// ATR volatility-zone tercile edges, computed ONCE over the full
// 27-year training dataset -- a real #define-style constant, not
// recomputed live, matching PatternMiningEA_V2.mq4 exactly.
#define ATR_EDGE_0 0.3507142857142834
#define ATR_EDGE_1 0.3721428571428567

// --- the 16 validated rules, IDENTICAL to PatternMiningEA_V2.mq4 --
// this file never changes which rules exist or what they mean, only
// whether a given firing is acted on. ---
#define N_RULES 16
string ruleShape[N_RULES] = {"UDDU", "DDDU", "UDDU", "UUUD", "DUUD", "DDDU", "DDDU", "UUUD", "DDDU", "UUUD", "DDDU", "DDDU", "DUUD", "UUUD", "UUDD", "DDDD"};

int    ruleBBBucket[N_RULES] = {3, 2, 3, 3, 2, 3, 2, 2, 2, 3, 2, 3, 2, 3, 2, 2};

int    ruleATRZone[N_RULES] = {2, 2, 1, 2, 2, 2, 2, 2, 1, 1, 0, 1, 1, 0, 0, 2};

int    ruleStochBucket[N_RULES] = {2, 0, 2, 3, 1, 1, 1, 2, 0, 3, 0, 1, 1, 3, 2, 0};

int    ruleDirection[N_RULES] = {1, 1, 1, -1, -1, 1, 1, -1, 1, -1, 1, 1, -1, -1, 1, 1};

double ruleRMult[N_RULES] = {3.0, 3.0, 3.0, 3.0, 3.0, 3.0, 3.0, 3.0, 3.0, 3.0, 3.0, 2.0, 3.0, 2.0, 3.0, 3.0};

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

   // Same margin-aware cap as PatternMiningEA.mq4/PatternMiningEA_V2.mq4.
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

// --- indicator readers: native MT4 functions for the primary gate,
// plus RC (custom, reused from PatternMiningEA.mq4's own established
// reader) and real H4 for the meta-label layer only ---
double GetBBPosition(int shift)
{
   double mid   = iBands(NULL, 0, BB_Period, BB_Deviation, 0, PRICE_CLOSE, MODE_MAIN, shift);
   double upper = iBands(NULL, 0, BB_Period, BB_Deviation, 0, PRICE_CLOSE, MODE_UPPER, shift);
   double halfWidth = upper - mid;
   if(halfWidth == 0.0) return 0.0;
   return (Close[shift] - mid) / halfWidth;
}

double GetATRValue(int shift) { return iATR(NULL, 0, ATR_Period, shift); }

double GetStochK(int shift)
{
   return iStochastic(NULL, 0, Stoch_KPeriod, Stoch_DPeriod, Stoch_Slowing, MODE_SMA, 0, MODE_MAIN, shift);
}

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

// Real H4 timeframe read -- same function as every other meta-label
// build in this project. Returns 0.0 ("right at the MA, no lean
// either way") if H4 history isn't available yet.
double H4_Dist()
{
   double h4Close = iClose(Symbol(), PERIOD_H4, 1);
   double h4MA    = iMA(Symbol(), PERIOD_H4, H4_MA_Period, 0, MODE_SMA, PRICE_CLOSE, 1);
   if(h4Close == 0 || h4MA == 0) return 0.0;
   return (h4Close - h4MA) / h4MA;
}

// Bucket functions -- MUST match pattern_mining_v2.py's bb_bucket()/
// atr_zone()/stoch_bucket() exactly.
int BBBucket(double bbPos)
{
   double edges[5] = {-1.5, -1.0, 0.0, 1.0, 1.5};
   for(int i = 0; i < 5; i++)
      if(bbPos <= edges[i]) return i;
   return 5;
}

int ATRZone(double atrVal)
{
   if(atrVal <= ATR_EDGE_0) return 0;
   if(atrVal <= ATR_EDGE_1) return 1;
   return 2;
}

int StochBucket(double stochK)
{
   double edges[3] = {20.0, 50.0, 80.0};
   for(int i = 0; i < 3; i++)
      if(stochK <= edges[i]) return i;
   return 3;
}

string BrickShape()
{
   string s = "";
   for(int shift = 4; shift >= 1; shift--)
      s += (Close[shift] > Open[shift]) ? "U" : "D";
   return s;
}

bool Meta_LoadModel()
{
   int mh = FileOpen(Meta_MetaFile, FILE_READ|FILE_CSV|FILE_COMMON, ',');
   if(mh == INVALID_HANDLE)
   {
      Print("EA: *** meta-label meta file '", Meta_MetaFile, "' not found in Files\\Common\\Files -- ",
            "run export_pattern_mining_v2_meta_label_to_mql4.py and copy pm_v2_meta_label_meta.csv/",
            "pm_v2_meta_label_roots.csv/pm_v2_meta_label_nodes.csv there. ***");
      return false;
   }
   Meta_NTrees    = (int)StringToInteger(FileReadString(mh));
   Meta_NNodes    = (int)StringToInteger(FileReadString(mh));
   Meta_NFeatures = (int)StringToInteger(FileReadString(mh));
   FileClose(mh);

   if(Meta_NTrees <= 0 || Meta_NNodes <= 0)
   {
      Print("EA: *** meta-label meta file malformed (n_trees=", Meta_NTrees, " n_nodes=", Meta_NNodes, "). ***");
      return false;
   }

   ArrayResize(Meta_Roots, Meta_NTrees);
   int rh = FileOpen(Meta_RootsFile, FILE_READ|FILE_CSV|FILE_COMMON, ',');
   if(rh == INVALID_HANDLE)
   {
      Print("EA: *** meta-label roots file '", Meta_RootsFile, "' not found. ***");
      return false;
   }
   for(int t = 0; t < Meta_NTrees; t++)
   {
      if(FileIsEnding(rh)) { Print("EA: *** meta-label roots file ended early at tree ", t, ". ***"); FileClose(rh); return false; }
      Meta_Roots[t] = (int)StringToInteger(FileReadString(rh));
   }
   FileClose(rh);

   ArrayResize(Meta_Feature,   Meta_NNodes);
   ArrayResize(Meta_Threshold, Meta_NNodes);
   ArrayResize(Meta_Left,      Meta_NNodes);
   ArrayResize(Meta_Right,     Meta_NNodes);
   ArrayResize(Meta_LeafValue, Meta_NNodes);

   int nh = FileOpen(Meta_NodesFile, FILE_READ|FILE_CSV|FILE_COMMON, ',');
   if(nh == INVALID_HANDLE)
   {
      Print("EA: *** meta-label nodes file '", Meta_NodesFile, "' not found. ***");
      return false;
   }
   for(int n = 0; n < Meta_NNodes; n++)
   {
      if(FileIsEnding(nh)) { Print("EA: *** meta-label nodes file ended early at node ", n, " of ", Meta_NNodes, ". ***"); FileClose(nh); return false; }
      Meta_Feature[n]   = (int)StringToInteger(FileReadString(nh));
      Meta_Threshold[n] = StringToDouble(FileReadString(nh));
      Meta_Left[n]      = (int)StringToInteger(FileReadString(nh));
      Meta_Right[n]     = (int)StringToInteger(FileReadString(nh));
      Meta_LeafValue[n] = StringToDouble(FileReadString(nh));
   }
   FileClose(nh);

   Print("EA: meta-label model loaded -- ", Meta_NTrees, " trees, ", Meta_NNodes, " total nodes, ",
         Meta_NFeatures, " features.");
   return true;
}

double Meta_WalkTree(int root, double &x[])
{
   int node = root;
   while(Meta_Feature[node] != -1)
   {
      if(x[Meta_Feature[node]] <= Meta_Threshold[node])
         node = Meta_Left[node];
      else
         node = Meta_Right[node];
   }
   return Meta_LeafValue[node];
}

double Meta_PredictProba(double &x[])
{
   double total = 0.0;
   for(int t = 0; t < Meta_NTrees; t++)
      total += Meta_WalkTree(Meta_Roots[t], x);
   return total / Meta_NTrees;
}

// Builds the same 7 features training used (rule_idx, bb_position,
// atr_value, stoch_k, rc16_value, h4_dist, brick_pace -- see
// pattern_mining_v2_meta_label.py's FEATURE_NAMES) and returns whether
// to take this signal: P(win) >= MetaProbThreshold.
bool Meta_ShouldTake(int ruleIdx, double bbPos, double atrVal, double stochK)
{
   double rc16    = GetRC_Value(RC_Period, 1);
   double h4Dist  = H4_Dist();
   double brickPace = (double)(Time[1] - Time[4]);

   double x[7];
   x[0] = (double)ruleIdx;
   x[1] = bbPos;
   x[2] = atrVal;
   x[3] = stochK;
   x[4] = rc16;
   x[5] = h4Dist;
   x[6] = brickPace;

   double proba = Meta_PredictProba(x);
   bool   take  = (proba >= MetaProbThreshold);

   Print("EA: Meta-label decide -- rule=", ruleIdx, " bbPos=", DoubleToStr(bbPos,4),
         " atr=", DoubleToStr(atrVal,5), " stochK=", DoubleToStr(stochK,2),
         " rc16=", DoubleToStr(rc16,4), " h4Dist=", DoubleToStr(h4Dist,5), " brickPace=", DoubleToStr(brickPace,0),
         " -> P(win)=", DoubleToStr(proba,4), " threshold=", DoubleToStr(MetaProbThreshold,2),
         " -> ", (take ? "TAKE" : "SKIP"));
   return take;
}

int OnInit()
{
   lastBarTime = 0;
   Meta_ModelLoaded = Meta_LoadModel();
   if(UseMetaLabel && !Meta_ModelLoaded)
      Print("EA: *** UseMetaLabel is ON but the model failed to load -- every signal will be taken unfiltered until this is fixed. ***");
   Print("=== PatternMiningEA_V2_MetaLabel init | ", N_RULES, " data-mined rules loaded | BrickSizePoints=", BrickSizePoints,
         " BB_Period=", BB_Period, " ATR_Period=", ATR_Period, " Stoch=(", Stoch_KPeriod, ",", Stoch_DPeriod, ",", Stoch_Slowing,
         ") RiskPercent=", RiskPercent, "% UseMetaLabel=", UseMetaLabel, " MetaProbThreshold=", MetaProbThreshold,
         " Meta_ModelLoaded=", Meta_ModelLoaded, " ===");
   return(INIT_SUCCEEDED);
}

void OnTick()
{
   if(!IsTradeAllowed()) return;
   if(!IsNewBar()) return;
   if(CurrentDirection() != 0) return; // one trade at a time, matches how the patterns were validated

   string shape   = BrickShape();
   double bbPos   = GetBBPosition(1);
   double atrVal  = GetATRValue(1);
   double stochK  = GetStochK(1);
   if(bbPos == EMPTY_VALUE || atrVal == EMPTY_VALUE || stochK == EMPTY_VALUE) return;
   if(atrVal == 0.0) return; // not enough history yet

   int bbBucket    = BBBucket(bbPos);
   int atrZone     = ATRZone(atrVal);
   int stochBucket = StochBucket(stochK);

   for(int i = 0; i < N_RULES; i++)
   {
      if(shape != ruleShape[i]) continue;
      if(bbBucket != ruleBBBucket[i]) continue;
      if(atrZone != ruleATRZone[i]) continue;
      if(stochBucket != ruleStochBucket[i]) continue;

      // Pure take/skip filter on top of the UNCHANGED primary rule --
      // never alters direction, R-multiple, or position sizing. Only
      // runs if the model actually loaded; a failed load falls back to
      // taking every signal (same as UseMetaLabel=false) rather than
      // silently blocking all trading.
      if(UseMetaLabel && Meta_ModelLoaded)
      {
         if(!Meta_ShouldTake(i, bbPos, atrVal, stochK))
            return; // skip this bar -- rules are mutually exclusive per bar, so no other rule could also match
      }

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
                              "PatternMineV2#" + IntegerToString(i), MagicNumber, 0);
      if(ticket < 0)
         Print("PatternMiningEA_V2_MetaLabel: OrderSend FAILED err=", GetLastError(), " rule=", i, " shape=", shape);
      else
         Print("PatternMiningEA_V2_MetaLabel: rule #", i, " MATCHED -- shape=", shape, " bbBucket=", bbBucket,
               " atrZone=", atrZone, " stochBucket=", stochBucket, " -> ", (direction == 1 ? "BUY" : "SELL"),
               " lots=", DoubleToStr(lots, 2), " stop=", stop, " target=", target);
      return; // only one rule can fire per bar (shape+bucket+zone+bucket are mutually exclusive anyway)
   }
}
// +------------------------------------------------------------------+
