// +------------------------------------------------------------------+
// PatternMiningEA_V3.mq4 -- third data-mining pass over the real
// 27-year USDJPY Renko brick history, per direct request to try DSC
// Vwap Channel + EMA this time. See backtest/pattern_mining_v3.py in
// the repo for the full search.
//
// INDICATORS: "Dsc Vwap Channel Mt4" (compiled-only .ex4, no source
// available -- a real MT4 dump was used instead of a Python
// reimplementation, same as RC/Jerk needed earlier) + EMA(20, native,
// formula verified standard). Buffer layout for the VWAP indicator was
// determined EMPIRICALLY from a real 27-year dump, not documented
// anywhere: buffer 1 sits almost exactly on price (the centerline),
// buffers 6/8 form the narrowest, most time-stable band pair (used as
// the channel scale), buffer 7 is essentially unused.
//
// METHODOLOGY: identical to the first two searches -- every brick
// reduced to a discrete state (4-brick shape + VWAP-position bucket +
// EMA-distance bucket), both directions simulated forward from every
// occurrence, tested against the same THREE-WAY chronological
// SEARCH(60%)/CONFIRM(20%)/HOLDOUT(20%) split. 18 candidates passed
// SEARCH+CONFIRM, consolidating to 6 unique rules, ALL 6 held up
// positive on HOLDOUT (100% survival -- the cleanest ratio of the
// three searches tried so far, vs 35/37 and 16/19 for the first two).
//
// TRADEOFF vs the first two PatternMiningEA versions: only 6 rules
// means far fewer trading opportunities month to month. Not yet
// live-tested at all -- the second search (Bollinger/ATR/Stochastic)
// looked just as clean in Python and still underperformed live, so
// treat this as an unverified lead, not a proven result, until it's
// been through the same real Strategy Tester + Journal-log cross-
// check the original 35-rule EA went through.
//
// ATTACHES TO THE SAME OFFLINE RENKO CHART the rest of this EA family
// uses. Uses REAL broker stop-loss/take-profit orders, same
// convention as PatternMiningEA.mq4/PatternMiningEA_V2.mq4.
// +------------------------------------------------------------------+
#property strict

input int    BrickSizePoints     = 200;   // 20-pip bricks on a 3-digit broker -- matches this project's established Renko construction. Stop = 1 brick; target = RMultiple x this.
input string VWAP_IndicatorName  = "Dsc Vwap Channel Mt4"; // include a subfolder prefix here if the .ex4 is not directly in MQL4/Indicators
input double CanalScalper        = 0.15;  // must match the value used when DSC_VWAP_HistoryDump.mq4 was run for training
input double CanalTendencia      = 0.5;
input double VolatilidadeMercado = 1.5;
input int    EMA_Period          = 20;
input double RiskPercent         = 1.0;
input double MaxLotsPerTrade     = 50.0;
input int    MagicNumber         = 200401;
input int    Slippage            = 3;

datetime lastBarTime = 0;

// --- the 6 validated rules, exactly as discovered (see header
// comment above) -- state is the 4-brick shape (oldest to newest,
// U/D), vwapBucket is the VWAP-position bucket (edges -1.5/-1.0/0.0/
// 1.0/1.5, 6 buckets 0-5), emaBucket is the EMA-distance bucket
// (edges -0.004/-0.0015/0.0/0.0015/0.004, 6 buckets 0-5), direction
// is the trade direction, rMult is the take-profit distance as a
// multiple of BrickSizePoints (stop is always 1x). Generated directly
// from backtest/pattern_rules_v3_vwap_ema.json (not hand-transcribed)
// and cross-verified to reproduce the exact same SEARCH/CONFIRM/
// HOLDOUT occurrence counts and expectancies as the original mining
// run before being committed here (0 mismatches over all 6 rules). ---
#define N_RULES 6
string ruleShape[N_RULES] = {"UDDU", "UDDU", "UDDU", "DUUD", "DUUD", "DUUD"};

int    ruleVwapBucket[N_RULES] = {3, 3, 3, 2, 2, 2};

int    ruleEmaBucket[N_RULES] = {2, 3, 4, 2, 1, 3};

int    ruleDirection[N_RULES] = {1, 1, 1, -1, -1, -1};

double ruleRMult[N_RULES] = {3.0, 3.0, 3.0, 3.0, 2.0, 2.0};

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

// --- indicator readers ---
// VWAP centerline = buffer 1, Scalper band pair = buffers 6 (upper)
// and 8 (lower) -- see header comment for how this layout was
// determined. Buffer index MUST match DSC_VWAP_HistoryDump.mq4's own
// dump order exactly (both just call iCustom with buffer 0-8).
double GetVwapBuffer(int bufferIndex, int shift)
{
   return iCustom(NULL, 0, VWAP_IndicatorName, CanalScalper, CanalTendencia, VolatilidadeMercado, bufferIndex, shift);
}

double GetVwapPosition(int shift)
{
   double mid   = GetVwapBuffer(1, shift);
   double upper = GetVwapBuffer(6, shift);
   if(mid == EMPTY_VALUE || upper == EMPTY_VALUE) return EMPTY_VALUE;
   double halfWidth = upper - mid;
   if(halfWidth == 0.0) return 0.0;
   return (Close[shift] - mid) / halfWidth;
}

double GetEmaDist(int shift)
{
   double emaVal = iMA(NULL, 0, EMA_Period, 0, MODE_EMA, PRICE_CLOSE, shift);
   if(emaVal == EMPTY_VALUE || emaVal == 0.0) return EMPTY_VALUE;
   return (Close[shift] - emaVal) / emaVal;
}

// Bucket functions -- MUST match pattern_mining_v3.py's vwap_bucket()/
// ema_dist_bucket() exactly.
int VwapBucket(double vwapPos)
{
   double edges[5] = {-1.5, -1.0, 0.0, 1.0, 1.5};
   for(int i = 0; i < 5; i++)
      if(vwapPos <= edges[i]) return i;
   return 5;
}

int EmaBucket(double emaDist)
{
   double edges[5] = {-0.004, -0.0015, 0.0, 0.0015, 0.004};
   for(int i = 0; i < 5; i++)
      if(emaDist <= edges[i]) return i;
   return 5;
}

string BrickShape()
{
   string s = "";
   for(int shift = 4; shift >= 1; shift--)
      s += (Close[shift] > Open[shift]) ? "U" : "D";
   return s;
}

int OnInit()
{
   lastBarTime = 0;
   Print("=== PatternMiningEA_V3 init | ", N_RULES, " data-mined rules loaded | BrickSizePoints=", BrickSizePoints,
         " VWAP=(", CanalScalper, ",", CanalTendencia, ",", VolatilidadeMercado, ") EMA_Period=", EMA_Period,
         " RiskPercent=", RiskPercent, "% ===");
   return(INIT_SUCCEEDED);
}

void OnTick()
{
   if(!IsTradeAllowed()) return;
   if(!IsNewBar()) return;
   if(CurrentDirection() != 0) return; // one trade at a time, matches how the patterns were validated

   string shape    = BrickShape();
   double vwapPos  = GetVwapPosition(1);
   double emaDist  = GetEmaDist(1);
   if(vwapPos == EMPTY_VALUE || emaDist == EMPTY_VALUE) return; // not enough history yet

   int vwapBucket = VwapBucket(vwapPos);
   int emaBucket  = EmaBucket(emaDist);

   for(int i = 0; i < N_RULES; i++)
   {
      if(shape != ruleShape[i]) continue;
      if(vwapBucket != ruleVwapBucket[i]) continue;
      if(emaBucket != ruleEmaBucket[i]) continue;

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
                              "PatternMineV3#" + IntegerToString(i), MagicNumber, 0);
      if(ticket < 0)
         Print("PatternMiningEA_V3: OrderSend FAILED err=", GetLastError(), " rule=", i, " shape=", shape);
      else
         Print("PatternMiningEA_V3: rule #", i, " MATCHED -- shape=", shape, " vwapBucket=", vwapBucket,
               " emaBucket=", emaBucket, " -> ", (direction == 1 ? "BUY" : "SELL"),
               " lots=", DoubleToStr(lots, 2), " stop=", stop, " target=", target);
      return; // only one rule can fire per bar (shape+bucket+bucket are mutually exclusive anyway)
   }
}
// +------------------------------------------------------------------+
