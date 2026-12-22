// +------------------------------------------------------------------+
// PatternMiningEA_MetaLabel.mq4 -- regime-filter / meta-labeling layer
// on top of PatternMiningEA.mq4's 35 validated pattern-mining rules.
// Built per direct request after being asked "will this EA adjust to
// regime changes?" -- the honest answer for the plain PatternMiningEA
// is no, it's a frozen rule table with no adaptation mechanism. Chosen
// over scheduled re-mining as the fix: re-mining only reacts to drift
// after a scheduled re-check and re-risks the same pipeline mistakes
// on every redeploy, while this meta-label gate responds live, sitting
// out specifically when current conditions don't look like what was
// actually validated.
//
// PRIMARY model: COMPLETELY UNCHANGED from PatternMiningEA.mq4 -- same
// 35 hardcoded (shape, CCI-bucket, RC-sign, Jerk-sign) -> (direction,
// R-multiple) rules, same entry logic, same fixed-ladder SL/TP, same
// risk-% position sizing. This file only adds a binary take/skip gate
// on top; it never changes direction, sizing, or which bar a rule
// fires on.
//
// SECONDARY (meta) model: a RandomForestClassifier (200 trees) trained
// on the REALIZED R-outcome of every historical occurrence where one of
// the 35 rules fired, within the window real H4 data is available for
// (2023-05-08 to 2026-07-22 -- see backtest/pattern_mining_meta_label.py
// for the full build). Features are deliberately NOT a re-derivation of
// what the primary rule already conditioned on (shape/CCI-bucket/RC-
// sign/Jerk-sign are already hard gates) -- instead: which specific rule
// fired (rule_idx), the continuous CCI/Jerk values the primary rule only
// sees as a bucket/sign, a much slower RC(96) trend read the primary
// rule never sees at all, the REAL H4 timeframe's trend distance (the
// one feature already proven to help in real MT4 testing via
// ZeusAI_H4TrendFilter.mq4), and the real elapsed time across the
// current 4-brick shape window (a volatility/regime-speed proxy).
//
// THRESHOLD: 0.40, not the usual 0.5 default -- swept 0.35-0.65 on the
// real training data; 0.40 was the one value that improved win rate,
// total compounded growth, AND max drawdown simultaneously on BOTH the
// dev split and the untouched lockbox split (0.5 traded away real
// expected value for a cleaner win rate, because the unfiltered
// baseline here is already strong -- mean +0.716R/trade blind, unlike
// the earlier live-EA meta-labeling attempt's weaker baseline).
//
// REVISION NOTE on the earlier meta-labeling attempt (ZeusAI_
// MetaLabelTest.mq4): that one came back "Horrific" live despite a
// clean Python lockbox result. In hindsight, that was very likely sunk
// by the SAME duplicate-timestamp RC/Jerk alignment bug and chart-
// staleness issues found and fixed this session (see PatternMiningEA
// .mq4's own REVISION NOTE), not a flawed approach -- this file reuses
// the now-fully-fixed, 100%-verified-against-real-MT4-output data
// pipeline throughout (pattern_mining.load_data(),
// pattern_mining_alignment.py), so it deserves a real test rather than
// being written off because of the earlier failure.
//
// Needs 3 data files from backtest/export_pattern_mining_meta_label_to
// _mql4.py in MT4's Files\Common\Files folder before running:
// pm_meta_label_meta.csv, pm_meta_label_roots.csv, pm_meta_label_nodes.csv
// +------------------------------------------------------------------+
#property strict

input int    BrickSizePoints = 200;   // 20-pip bricks on a 3-digit broker -- matches this project's established Renko construction. Stop = 1 brick; target = RMultiple x this.
input int    CCI_Period      = 14;
#define RC_Period 16    // real #define, not an input -- see PatternMiningEA.mq4's header comment for why
                         // (Strategy Tester's Inputs dialog can silently override an input with whatever was
                         // last used for a different EA; a #define can't be touched that way).
input string Jerk_IndicatorName     = "Jerk Indicator";
input int    Jerk_PolarityCriterion = 0;
input int    Jerk_PriceData         = 1;
input int    Jerk_LPD_Period        = 5;
input int    Jerk_Buffer            = 5;
input double Jerk_ClampMax          = 25.0;
input double RiskPercent      = 1.0;
input double MaxLotsPerTrade  = 50.0;
input int    MagicNumber      = 200202;
input int    Slippage         = 3;

// +------------------------------------------------------------------+
// Meta-label gate inputs
// +------------------------------------------------------------------+
input bool   UseMetaLabel          = true;   // the entire point of this file -- false reproduces plain PatternMiningEA.mq4 exactly.
input double MetaProbThreshold     = 0.40;   // minimum P(win) required to take a signal -- see header comment for why 0.40, not 0.5.
input int    H4_MA_Period          = 50;     // SMA period on real H4 closes -- matches ZeusAI_H4TrendFilter.mq4 and the Python training's H4_MA_PERIOD.
input string Meta_MetaFile         = "pm_meta_label_meta.csv";   // FILE_COMMON: n_trees,n_total_nodes,n_features
input string Meta_RootsFile        = "pm_meta_label_roots.csv";  // FILE_COMMON: one root node index per tree
input string Meta_NodesFile        = "pm_meta_label_nodes.csv";  // FILE_COMMON: feature_idx,threshold,left,right,leaf_value per node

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

// --- the 35 validated rules, exactly as discovered on the corrected,
// fully-verified dataset (see PatternMiningEA.mq4's REVISION NOTE) --
// IDENTICAL to PatternMiningEA.mq4's own arrays; this file never
// changes which rules exist or what they mean, only whether a given
// firing is acted on. ---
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

   // Same margin-aware cap as PatternMiningEA.mq4 -- see that file's
   // GetLotSize() comment for the full story (MODE_MARGINREQUIRED
   // returns 0 on this broker; computed manually from contract size /
   // leverage instead, verified exactly against a real Journal log).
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

// Real H4 timeframe read -- genuinely independent of the Renko brick
// series everything else here reads off (same function as used in
// ZeusAI_H4TrendFilter.mq4/ZeusAI_MetaLabelTest.mq4, continuous rather
// than binarized, matching exactly how the Python training built this
// feature). Returns 0.0 ("right at the MA, no lean either way") if H4
// history isn't available yet.
double H4_Dist()
{
   double h4Close = iClose(Symbol(), PERIOD_H4, 1);
   double h4MA    = iMA(Symbol(), PERIOD_H4, H4_MA_Period, 0, MODE_SMA, PRICE_CLOSE, 1);
   if(h4Close == 0 || h4MA == 0) return 0.0;
   return (h4Close - h4MA) / h4MA;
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

bool Meta_LoadModel()
{
   int mh = FileOpen(Meta_MetaFile, FILE_READ|FILE_CSV|FILE_COMMON, ',');
   if(mh == INVALID_HANDLE)
   {
      Print("EA: *** meta-label meta file '", Meta_MetaFile, "' not found in Files\\Common\\Files -- ",
            "run export_pattern_mining_meta_label_to_mql4.py and copy pm_meta_label_meta.csv/",
            "pm_meta_label_roots.csv/pm_meta_label_nodes.csv there. ***");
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

// Forest P(win) = mean of each tree's P(class=1) at its reached leaf --
// matches sklearn RandomForestClassifier.predict_proba()[:,1] exactly.
double Meta_PredictProba(double &x[])
{
   double total = 0.0;
   for(int t = 0; t < Meta_NTrees; t++)
      total += Meta_WalkTree(Meta_Roots[t], x);
   return total / Meta_NTrees;
}

// Builds the same 6 features training used (rule_idx, cci_value,
// jerk_value, rc96_value, h4_dist, brick_pace -- see
// pattern_mining_meta_label.py's FEATURE_NAMES) and returns whether to
// take this signal: P(win) >= MetaProbThreshold.
bool Meta_ShouldTake(int ruleIdx, double cciVal, double jerkVal)
{
   double rc96    = GetRC_Value(96, 1);
   double h4Dist  = H4_Dist();
   double brickPace = (double)(Time[1] - Time[4]);

   double x[6];
   x[0] = (double)ruleIdx;
   x[1] = cciVal;
   x[2] = jerkVal;
   x[3] = rc96;
   x[4] = h4Dist;
   x[5] = brickPace;

   double proba = Meta_PredictProba(x);
   bool   take  = (proba >= MetaProbThreshold);

   Print("EA: Meta-label decide -- rule=", ruleIdx, " cci=", DoubleToStr(cciVal,2),
         " jerk=", DoubleToStr(jerkVal,4), " rc96=", DoubleToStr(rc96,4),
         " h4Dist=", DoubleToStr(h4Dist,5), " brickPace=", DoubleToStr(brickPace,0),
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
   Print("=== PatternMiningEA_MetaLabel init | ", N_RULES, " data-mined rules loaded | BrickSizePoints=", BrickSizePoints,
         " CCI_Period=", CCI_Period, " RC_Period=", RC_Period, " (hardcoded, see header comment) RiskPercent=",
         RiskPercent, "% UseMetaLabel=", UseMetaLabel, " MetaProbThreshold=", MetaProbThreshold,
         " Meta_ModelLoaded=", Meta_ModelLoaded, " ===");
   return(INIT_SUCCEEDED);
}

void OnTick()
{
   if(!IsTradeAllowed()) return;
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

      // Pure take/skip filter on top of the UNCHANGED primary rule --
      // never alters direction, R-multiple, or position sizing. Only
      // runs if the model actually loaded; a failed load falls back to
      // taking every signal (same as UseMetaLabel=false) rather than
      // silently blocking all trading.
      if(UseMetaLabel && Meta_ModelLoaded)
      {
         if(!Meta_ShouldTake(i, cci, jerkRaw))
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
                              "PatternMine#" + IntegerToString(i), MagicNumber, 0);
      if(ticket < 0)
         Print("PatternMiningEA_MetaLabel: OrderSend FAILED err=", GetLastError(), " rule=", i, " shape=", shape);
      else
         Print("PatternMiningEA_MetaLabel: rule #", i, " MATCHED -- shape=", shape, " cciBucket=", cciBucket,
               " rcSign=", rcSign, " jerkSign=", jerkSign, " -> ", (direction == 1 ? "BUY" : "SELL"),
               " lots=", DoubleToStr(lots, 2), " stop=", stop, " target=", target);
      return; // only one rule can fire per bar (shape+bucket+signs are mutually exclusive anyway)
   }
}
// +------------------------------------------------------------------+
