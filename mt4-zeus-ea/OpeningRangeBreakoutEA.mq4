// +------------------------------------------------------------------+
// OpeningRangeBreakoutEA.mq4 -- session opening-range breakout, built
// per direct request alongside the stronger-evidence strategies in
// this batch. DISCLOSED UP FRONT: WEAK-TO-NEGATIVE evidence. Research
// for this request found this pattern is consistently low-win-rate
// and highly sensitive to filters/sessions in every source checked --
// one vendor's own gold (XAUUSD) backtest won only 35% of trades with
// a 49.9% drawdown; a US-index study found the whole result hinged on
// one single outlier day (remove it and the "classic" version loses
// money); and an independent (non-vendor) review of an unoptimized
// ORB system reported -63.46% ROI with a 64.29% max drawdown over
// 2009-2019. No peer-reviewed forex-specific study was found at all.
// Built because it was explicitly requested, not because the evidence
// supports it -- go in expecting this is the weakest candidate in the
// batch.
//
// STANDALONE from the Zeus EA family -- no Renko chart, no custom
// indicators. Attach to a FINE time-based chart (M5 or M15
// recommended -- OpeningRangeMinutes must be at least one chart bar
// long, and finer bars measure the range and the breakout more
// precisely).
//
// Rules:
//   Opening range: the high/low of the first OpeningRangeMinutes of
//   each session, starting at SessionStartHour:SessionStartMinute
//   (broker server time).
//   Entry: ONE trade per day, the first breakout of that range after
//   it closes -- long on a break above the range high, short on a
//   break below the range low.
//   Stop: the OPPOSITE side of the opening range (the classic ORB
//   stop placement).
//   Target: TargetRMultiple x the range's own width, as a real
//   broker take-profit order.
//   Session close: if CloseAtSessionEnd, any still-open position is
//   force-closed at SessionEndHour:00 -- this is an intraday system by
//   design, not a multi-day hold.
//
// UPDATE 2026-12-21: a real 2010-2026 Strategy Tester run showed the
// entire net profit was concentrated in medium-width opening ranges,
// while the NARROWEST quartile of ranges were a clear net loser
// (-$16,085 total) -- and, because position size is sized against the
// stop distance (the opposite side of the range), narrow ranges ALSO
// got the LARGEST bets of any bucket. The lowest-quality setups were
// getting the biggest size. MinRangeATRMultiple adds a floor: skip the
// day entirely if the realized opening range is narrower than that
// multiple of the current ATR, removing that loss-making, oversized-bet
// bucket at the source rather than just capping position size after
// the fact.
// +------------------------------------------------------------------+
#property strict

input int    SessionStartHour   = 8;    // broker server time -- start of the opening range (e.g. London open)
input int    SessionStartMinute = 0;
input int    OpeningRangeMinutes = 30;  // length of the opening range; must be >= one chart bar
input int    SessionEndHour     = 21;   // force-close any open position at this hour if CloseAtSessionEnd
input bool   CloseAtSessionEnd  = true;
input double TargetRMultiple    = 2.0;  // take-profit = this many multiples of the opening range's width
input double RiskPercent        = 1.0;
input double MaxLotsPerTrade    = 50.0;
input int    ATR_Period         = 20;   // on THIS chart's own timeframe (e.g. M15), for the range-width filter below
input double MinRangeATRMultiple = 0.5; // skip the day if the opening range is narrower than this many ATR units -- see UPDATE comment above
input int    MagicNumber        = 200107;
input int    Slippage           = 3;

datetime lastBarTime  = 0;
int      lastDayMark  = -1;
bool     rangeDefined = false;
bool     tradedToday  = false;
double   rangeHigh    = 0;
double   rangeLow     = 0;

bool IsNewBar()
{
   if(Time[0] != lastBarTime) { lastBarTime = Time[0]; return true; }
   return false;
}

int DayMark(datetime t)
{
   MqlDateTime dt;
   TimeToStruct(t, dt);
   return dt.year * 10000 + dt.mon * 100 + dt.day;
}

int CurrentDirection()
{
   for(int i = 0; i < OrdersTotal(); i++)
      if(OrderSelect(i, SELECT_BY_POS, MODE_TRADES))
         if(OrderMagicNumber() == MagicNumber && OrderSymbol() == Symbol())
            return (OrderType() == OP_BUY) ? 1 : -1;
   return 0;
}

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
         double cp = (OrderType() == OP_BUY) ? Bid : Ask;
         if(OrderClose(OrderTicket(), OrderLots(), cp, Slippage)) { closedOne = true; break; }
      }
   }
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
   lots = MathFloor(lots / lotStep) * lotStep;
   lots = MathMax(lots, minLot);
   lots = MathMin(lots, MaxLotsPerTrade);
   return NormalizeDouble(lots, 2);
}

datetime TodaySessionTime(int hour, int minute)
{
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   dt.hour = hour;
   dt.min  = minute;
   dt.sec  = 0;
   return StructToTime(dt);
}

void ComputeOpeningRange()
{
   datetime rangeStart = TodaySessionTime(SessionStartHour, SessionStartMinute);
   datetime rangeEnd    = rangeStart + OpeningRangeMinutes * 60;
   if(TimeCurrent() < rangeEnd) return; // window hasn't closed yet today

   int shiftEnd   = iBarShift(NULL, 0, rangeEnd, false);
   int shiftStart = iBarShift(NULL, 0, rangeStart, false);
   if(shiftStart < 0 || shiftEnd < 0 || shiftStart < shiftEnd)
   {
      Print("OpeningRangeBreakoutEA: could not resolve opening-range bars for today -- skipping.");
      rangeDefined = true; // avoid retrying every tick; will retry tomorrow
      tradedToday  = true;
      return;
   }

   int count = shiftStart - shiftEnd + 1;
   int hIdx = iHighest(NULL, 0, MODE_HIGH, count, shiftEnd);
   int lIdx = iLowest(NULL, 0, MODE_LOW, count, shiftEnd);
   rangeHigh = High[hIdx];
   rangeLow  = Low[lIdx];
   rangeDefined = true;
   Print("OpeningRangeBreakoutEA: opening range for today = [", rangeLow, ", ", rangeHigh, "]");
}

void OpenPosition(int direction)
{
   double width = rangeHigh - rangeLow;
   if(width <= 0) return;
   double price  = (direction == 1) ? Ask : Bid;
   double stop   = (direction == 1) ? rangeLow : rangeHigh;
   double target = (direction == 1) ? price + TargetRMultiple * width : price - TargetRMultiple * width;
   double lots   = GetLotSize(MathAbs(price - stop));
   int type = (direction == 1) ? OP_BUY : OP_SELL;
   int ticket = OrderSend(Symbol(), type, lots, price, Slippage,
                          NormalizeDouble(stop, Digits), NormalizeDouble(target, Digits),
                          "OpeningRangeBreakout", MagicNumber, 0);
   if(ticket < 0)
      Print("OpeningRangeBreakoutEA: OrderSend FAILED err=", GetLastError());
   else
      Print("OpeningRangeBreakoutEA: opened ", (direction == 1 ? "BUY" : "SELL"),
            " lots=", DoubleToStr(lots, 2), " price=", price, " stop=", stop, " target=", target);
}

int OnInit()
{
   lastBarTime  = 0;
   lastDayMark  = -1;
   rangeDefined = false;
   tradedToday  = false;
   Print("=== OpeningRangeBreakoutEA init (WEAK/NEGATIVE EVIDENCE -- see header comment) | SessionStart=",
         SessionStartHour, ":", SessionStartMinute, " RangeMinutes=", OpeningRangeMinutes,
         " TargetR=", TargetRMultiple, "x RiskPercent=", RiskPercent, "% MinRangeATR=", MinRangeATRMultiple, "x ===");
   return(INIT_SUCCEEDED);
}

void OnTick()
{
   if(!IsTradeAllowed()) return;

   int today = DayMark(TimeCurrent());
   if(today != lastDayMark)
   {
      lastDayMark  = today;
      rangeDefined = false;
      tradedToday  = false;
      rangeHigh    = 0;
      rangeLow     = 0;
   }

   MqlDateTime now;
   TimeToStruct(TimeCurrent(), now);

   if(CloseAtSessionEnd && CurrentDirection() != 0 && now.hour >= SessionEndHour)
   {
      Print("OpeningRangeBreakoutEA: session end -- force-closing open position.");
      CloseAll();
      return;
   }

   if(!IsNewBar()) return;

   if(!rangeDefined)
      ComputeOpeningRange();

   if(!rangeDefined || tradedToday) return;
   if(rangeHigh <= 0 || rangeLow <= 0 || rangeHigh <= rangeLow) return;
   if(now.hour >= SessionEndHour) return; // don't open a fresh trade right before the close

   // Minimum range-width filter -- see UPDATE comment in the header.
   // Narrow ranges were both the worst-win-rate bucket AND, because
   // position size is sized against the stop distance, the ones
   // getting the LARGEST bets -- skip the day entirely rather than
   // just capping size after the fact.
   double atrNow = iATR(NULL, 0, ATR_Period, 1);
   if(atrNow > 0 && (rangeHigh - rangeLow) < MinRangeATRMultiple * atrNow)
   {
      Print("OpeningRangeBreakoutEA: SKIPPING today -- range width ", DoubleToStr(rangeHigh - rangeLow, Digits),
            " below floor ", DoubleToStr(MinRangeATRMultiple * atrNow, Digits), " (", MinRangeATRMultiple, "x ATR)");
      tradedToday = true; // one decision per day, same as a normal entry/skip
      return;
   }

   if(Bid > rangeHigh)
   {
      Print("OpeningRangeBreakoutEA: ENTRY long -- broke range high ", rangeHigh);
      OpenPosition(1);
      tradedToday = true;
   }
   else if(Ask < rangeLow)
   {
      Print("OpeningRangeBreakoutEA: ENTRY short -- broke range low ", rangeLow);
      OpenPosition(-1);
      tradedToday = true;
   }
}
// +------------------------------------------------------------------+
