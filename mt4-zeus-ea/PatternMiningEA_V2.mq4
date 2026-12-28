// +------------------------------------------------------------------+
// PatternMiningEA_V2.mq4 -- second data-mining pass over the real
// 27-year USDJPY Renko brick history, per direct request to try
// genuinely different indicators than the original PatternMiningEA
// .mq4's CCI(14)/RC(16)/Jerk(5), to see whether a different
// combination finds a more efficient edge. See
// backtest/pattern_mining_v2.py in the repo for the full search.
//
// INDICATORS (all native MT4 functions, no custom iCustom indicators
// this time -- unlike RC/Jerk, which needed external .mq4 files):
// Bollinger Band position (20, 2.0), ATR (14), Stochastic %K (5,3,3).
// 4-brick shape kept from the original search (proven useful, not an
// indicator choice). All four formulas (CCI, Bollinger, Stochastic,
// ATR) were cross-checked line-by-line against the real MetaQuotes
// native .mq4 source before this was built -- not inferred from a
// live MT4 dump this time, since all four are native/built-in
// indicators computed directly on the brick series with no separate
// custom-indicator dump/merge step (the specific duplicate-timestamp
// alignment bug that caused the original PatternMiningEA's
// catastrophic first result was specific to RC/Jerk's external-dump
// merge, which doesn't exist in this file's indicator set at all).
//
// METHODOLOGY: identical to the original search -- every brick
// reduced to a discrete state (4-brick shape + Bollinger-position
// bucket + ATR volatility-zone + Stochastic %K bucket), both
// directions simulated forward from every occurrence (1-brick stop,
// 1x/2x/3x-brick targets), tested against the same THREE-WAY
// chronological SEARCH(60%)/CONFIRM(20%)/HOLDOUT(20%) split. 48
// candidates passed SEARCH+CONFIRM; consolidating duplicate
// (state,direction) pairs to their best-validated target left 19
// unique rules, of which 16 ALSO held up positive on the untouched
// HOLDOUT split.
//
// RESULT vs the original 35-rule PatternMiningEA.mq4: fewer total
// rules (16 vs 35, so fewer trading opportunities month to month),
// but the strongest ~14 of these 16 show comparable per-rule
// expectancy and SEARCH/CONFIRM/HOLDOUT consistency to the original.
// This is a genuinely separate, independently-discovered edge using
// different underlying indicators -- not a replacement for the
// original, and not yet live-tested at all (unlike the original,
// which went through several rounds of real Strategy Tester testing
// and live-data-fidelity debugging before being trusted).
//
// ATTACHES TO THE SAME OFFLINE RENKO CHART the Zeus/PatternMiningEA
// family uses -- the discovered patterns are defined in terms of THIS
// SPECIFIC brick construction and only mean what they mean on that
// exact chart.
//
// Uses REAL broker stop-loss/take-profit orders (not a virtual SL) --
// stops/targets are priced in points directly, same convention as
// PatternMiningEA.mq4.
// +------------------------------------------------------------------+
#property strict

input int    BrickSizePoints = 200;   // 20-pip bricks on a 3-digit broker -- matches this project's established Renko construction. Stop = 1 brick; target = RMultiple x this.
input int    BB_Period       = 20;
input double BB_Deviation    = 2.0;
input int    ATR_Period      = 14;
input int    Stoch_KPeriod   = 5;
input int    Stoch_DPeriod   = 3;
input int    Stoch_Slowing   = 3;
input double RiskPercent     = 1.0;
input double MaxLotsPerTrade = 50.0;
input int    MagicNumber     = 200301;
input int    Slippage        = 3;

datetime lastBarTime = 0;

// ATR volatility-zone tercile edges, computed ONCE over the full
// 27-year training dataset (atr_generator.py's atr_zone_edges()) --
// a real #define-style constant, not recomputed live, so the live EA
// uses the EXACT same zone boundaries the rules were validated
// against rather than whatever a live rolling quantile might drift to.
#define ATR_EDGE_0 0.3507142857142834
#define ATR_EDGE_1 0.3721428571428567

// --- the 16 validated rules, exactly as discovered (see header
// comment above) -- state is the 4-brick shape (oldest to newest,
// U/D), bbBucket is the Bollinger-position bucket (edges -1.5/-1.0/
// 0.0/1.0/1.5, 6 buckets 0-5), atrZone is the volatility tercile (0-2,
// via the fixed edges above), stochBucket is the Stochastic %K bucket
// (edges 20/50/80, 4 buckets 0-3), direction is the trade direction,
// rMult is the take-profit distance as a multiple of BrickSizePoints
// (stop is always 1x). Generated directly from backtest/
// pattern_rules_v2_bb_atr_stoch.json (not hand-transcribed) and
// cross-verified to reproduce the exact same SEARCH/CONFIRM/HOLDOUT
// occurrence counts and expectancies as the original mining run
// before being committed here (0 mismatches over all 16 rules). ---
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

   // Same margin-aware cap as PatternMiningEA.mq4 -- MODE_MARGINREQUIRED
   // returns 0 on this broker, computed manually from contract size /
   // leverage instead (verified exactly against a real Journal log there).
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

// --- indicator readers: all native MT4 functions, no iCustom calls ---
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
   // oldest to newest: shift4, shift3, shift2, shift1 -- matches
   // pattern_mining_v2.py's build_states() ordering exactly.
   string s = "";
   for(int shift = 4; shift >= 1; shift--)
      s += (Close[shift] > Open[shift]) ? "U" : "D";
   return s;
}

int OnInit()
{
   lastBarTime = 0;
   Print("=== PatternMiningEA_V2 init | ", N_RULES, " data-mined rules loaded | BrickSizePoints=", BrickSizePoints,
         " BB_Period=", BB_Period, " ATR_Period=", ATR_Period, " Stoch=(", Stoch_KPeriod, ",", Stoch_DPeriod, ",", Stoch_Slowing,
         ") RiskPercent=", RiskPercent, "% ===");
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
         Print("PatternMiningEA_V2: OrderSend FAILED err=", GetLastError(), " rule=", i, " shape=", shape);
      else
         Print("PatternMiningEA_V2: rule #", i, " MATCHED -- shape=", shape, " bbBucket=", bbBucket,
               " atrZone=", atrZone, " stochBucket=", stochBucket, " -> ", (direction == 1 ? "BUY" : "SELL"),
               " lots=", DoubleToStr(lots, 2), " stop=", stop, " target=", target);
      return; // only one rule can fire per bar (shape+bucket+zone+bucket are mutually exclusive anyway)
   }
}
// +------------------------------------------------------------------+
