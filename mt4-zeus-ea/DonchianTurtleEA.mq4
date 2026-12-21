// +------------------------------------------------------------------+
// DonchianTurtleEA.mq4 -- Donchian Channel breakout ("Turtle Trading")
// system, per direct request to build well-documented, REAL-money-
// proven strategies (not another custom variant of the Zeus project)
// after an extended run of custom ML/filter experiments on that
// strategy kept failing to hold up. Of everything researched, this is
// the strongest-evidence candidate: Richard Dennis and William
// Eckhardt's Turtle Traders genuinely traded real accounts with this
// system in the 1980s with real, documented results (not just a
// backtest claim), and trend-following breakout systems in this same
// family have decades of real audited track records at CTA firms
// (Dunn Capital since 1974, Man AHL 30+ years).
//
// STANDALONE from the Zeus EA family -- no Renko chart, no custom
// indicators (Jerk/Range Cycle). Attach to a REGULAR time-based
// candlestick chart (Daily recommended, matching the original Turtle
// system's own timeframe; H4 is a reasonable faster alternative).
//
// Rules (System 1 by default -- EntryPeriod=20/ExitPeriod=10; set
// EntryPeriod=55/ExitPeriod=20 for the original "System 2"):
//   Entry: breakout of the EntryPeriod-bar Donchian channel (the
//   highest high / lowest low of the EntryPeriod bars BEFORE the
//   just-closed bar -- the breakout bar itself is excluded from the
//   channel calculation, or every bar would trivially "break" its own
//   contribution to the average).
//   Exit: breakout of the OPPOSITE side of the shorter ExitPeriod-bar
//   channel, OR the ATR stop, whichever comes first.
//   Position sizing: ATR-based "N" units, same spirit as the original
//   system -- RiskPercent of equity risked per unit, stop distance =
//   StopATRMultiple x ATR(ATR_Period).
//   Pyramiding: adds another unit every PyramidATRMultiple x ATR of
//   favorable movement from the LAST unit's entry, up to MaxUnits.
//   Each unit keeps its OWN stop set at its own entry (a simplification
//   of the original system, which raised the whole position's stops
//   together as units were added -- disclosed here, not hidden).
//
// Uses REAL broker stop-loss orders (OrderModify/OrderSend with SL),
// not a virtual SL -- no Renko brick-count quirks apply on a normal
// time-based chart.
//
// UPDATE 2026-12-21 -- Last Trade Filter (UseLastTradeFilter): a real
// 2010-2026 Strategy Tester run showed almost the ENTIRE 17-year net
// profit came from a single year (2022's USDJPY rally), while several
// other years were meaningfully net-negative (2017, 2018, 2024, 2025),
// with streaks up to 40 consecutive losing trades -- the classic
// whipsaw signature of a breakout entry firing repeatedly in a
// non-trending market. The original Turtle rules had a documented
// mechanism for exactly this: skip the next breakout entry in a
// direction if the IMMEDIATELY PRECEDING trade in that same direction
// was a winner (a winning breakout has likely already captured the
// real move, so the next one in that direction is more likely a false
// signal) -- forcing reliance on a slower confirmation instead. This
// was left out of the first version for simplicity; it's a documented
// part of the system, not an invented addition.
// +------------------------------------------------------------------+
#property strict

input int    EntryPeriod        = 20;    // Donchian channel period for ENTRY breakout (20=System 1, 55=System 2)
input int    ExitPeriod         = 10;    // Donchian channel period for EXIT breakout (10=System 1, 20=System 2)
input int    ATR_Period         = 20;    // ATR period, matches the original system's "N" (volatility unit)
input double RiskPercent        = 1.0;   // % of account equity risked per UNIT (original Turtle default)
input double StopATRMultiple    = 2.0;   // stop distance = this many ATR units from entry
input double PyramidATRMultiple = 0.5;   // add another unit every this many ATR units of favorable move
input int    MaxUnits           = 4;     // cap on pyramided units per direction (original Turtle cap)
input bool   AllowLongs         = true;
input bool   AllowShorts        = true;
input bool   UseLastTradeFilter = true;  // skip the next breakout in a direction if the last closed trade in that SAME direction was a winner -- see UPDATE comment above
input double MaxLotsPerUnit     = 50.0;
input int    MagicNumber        = 200101;
input int    Slippage           = 3;

datetime lastBarTime = 0;
#define MAX_UNITS_TRACK 10
int    unitTicket[MAX_UNITS_TRACK];
double unitEntryPrice[MAX_UNITS_TRACK];
int    unitCount = 0;
bool   skipNextEntryLong  = false; // Last Trade Filter state -- set true right after a winning long batch closes
bool   skipNextEntryShort = false; // same, for shorts
int    unitDirection = 0; // 0=flat, 1=long, -1=short

bool IsNewBar()
{
   if(Time[0] != lastBarTime) { lastBarTime = Time[0]; return true; }
   return false;
}

double GetATR()
{
   return iATR(NULL, 0, ATR_Period, 1);
}

// Donchian extreme over `period` bars BEFORE the just-closed bar
// (shift 2..period+1) -- excludes the just-closed bar itself so the
// breakout check against it is genuine.
double DonchianHigh(int period) { return iHighest(NULL, 0, MODE_HIGH, period, 2) > 0 ? High[iHighest(NULL,0,MODE_HIGH,period,2)] : 0; }
double DonchianLow(int period)  { return iLowest(NULL, 0, MODE_LOW, period, 2)  > 0 ? Low[iLowest(NULL,0,MODE_LOW,period,2)]   : 0; }

double GetLotSize(double stopDistancePrice)
{
   double balance   = AccountBalance();
   double riskMoney = balance * RiskPercent / 100.0;
   double tickValue = MarketInfo(Symbol(), MODE_TICKVALUE);
   double tickSize  = MarketInfo(Symbol(), MODE_TICKSIZE);
   double minLot    = MarketInfo(Symbol(), MODE_MINLOT);
   double lotStep   = MarketInfo(Symbol(), MODE_LOTSTEP);
   if(tickValue <= 0 || tickSize <= 0 || stopDistancePrice <= 0) return minLot;

   double stopTicks     = stopDistancePrice / tickSize;
   double moneyPerLot   = stopTicks * tickValue;
   if(moneyPerLot <= 0) return minLot;

   double lots = riskMoney / moneyPerLot;
   lots = MathFloor(lots / lotStep) * lotStep;
   lots = MathMax(lots, minLot);
   lots = MathMin(lots, MaxLotsPerUnit);
   return NormalizeDouble(lots, 2);
}

int CountOpenOrders()
{
   int n = 0;
   for(int i = 0; i < OrdersTotal(); i++)
      if(OrderSelect(i, SELECT_BY_POS, MODE_TRADES))
         if(OrderMagicNumber() == MagicNumber && OrderSymbol() == Symbol())
            n++;
   return n;
}

void RefreshUnitTracking()
{
   unitCount = 0;
   unitDirection = 0;
   for(int i = 0; i < OrdersTotal(); i++)
   {
      if(!OrderSelect(i, SELECT_BY_POS, MODE_TRADES)) continue;
      if(OrderMagicNumber() != MagicNumber || OrderSymbol() != Symbol()) continue;
      if(unitCount < MAX_UNITS_TRACK)
      {
         unitTicket[unitCount]     = OrderTicket();
         unitEntryPrice[unitCount] = OrderOpenPrice();
         unitCount++;
      }
      unitDirection = (OrderType() == OP_BUY) ? 1 : -1;
   }
}

void CloseAllUnits()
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
   RefreshUnitTracking();
}

// Last Trade Filter bookkeeping (UseLastTradeFilter). Units can close
// two different ways -- the Donchian exit calling CloseAllUnits()
// above, OR a unit's OWN broker-side stop hitting independently while
// other units in the same batch stay open -- so this can't just hook
// CloseAllUnits() alone; it has to notice ANY previously-open ticket
// disappearing, accumulate that batch's realized result as units close
// one by one, and only finalize (updating skipNextEntryLong/Short) once
// the WHOLE batch (every unit) has gone flat. Called once per tick,
// right after RefreshUnitTracking().
int    prevTickets[MAX_UNITS_TRACK];
int    prevTicketCount     = 0;
double batchRunningResult  = 0;
int    batchDirection      = 0;

void TrackLastTradeFilter()
{
   for(int p = 0; p < prevTicketCount; p++)
   {
      int  t = prevTickets[p];
      bool stillOpen = false;
      for(int c = 0; c < unitCount; c++)
         if(unitTicket[c] == t) { stillOpen = true; break; }
      if(!stillOpen && OrderSelect(t, SELECT_BY_TICKET, MODE_HISTORY))
         batchRunningResult += OrderProfit() + OrderSwap() + OrderCommission();
   }

   if(unitCount > 0) batchDirection = unitDirection;

   if(prevTicketCount > 0 && unitCount == 0 && batchDirection != 0)
   {
      bool wasWin = (batchRunningResult > 0);
      if(batchDirection == 1) skipNextEntryLong  = wasWin;
      else                    skipNextEntryShort = wasWin;
      Print("DonchianTurtleEA: batch fully closed, direction=", batchDirection,
            " netResult=", DoubleToStr(batchRunningResult, 2), " -- Last Trade Filter will ",
            (wasWin ? "SKIP" : "ALLOW"), " the next ", (batchDirection == 1 ? "long" : "short"), " breakout.");
      batchRunningResult = 0;
      batchDirection     = 0;
   }

   prevTicketCount = unitCount;
   for(int c = 0; c < unitCount; c++) prevTickets[c] = unitTicket[c];
}

void OpenUnit(int direction, double atr)
{
   double price = (direction == 1) ? Ask : Bid;
   double stop  = (direction == 1) ? price - StopATRMultiple * atr : price + StopATRMultiple * atr;
   double lots  = GetLotSize(StopATRMultiple * atr);
   int type = (direction == 1) ? OP_BUY : OP_SELL;
   int ticket = OrderSend(Symbol(), type, lots, price, Slippage,
                           NormalizeDouble(stop, Digits), 0, "DonchianTurtle", MagicNumber, 0);
   if(ticket < 0)
      Print("DonchianTurtleEA: OrderSend FAILED err=", GetLastError());
   else
      Print("DonchianTurtleEA: opened unit #", unitCount + 1, " ", (direction == 1 ? "BUY" : "SELL"),
            " lots=", DoubleToStr(lots, 2), " price=", price, " stop=", stop, " ATR=", DoubleToStr(atr, Digits));
   RefreshUnitTracking();
}

int OnInit()
{
   lastBarTime = 0;
   RefreshUnitTracking();
   skipNextEntryLong  = false;
   skipNextEntryShort = false;
   batchRunningResult = 0;
   batchDirection     = 0;
   prevTicketCount    = unitCount;
   for(int c = 0; c < unitCount; c++) prevTickets[c] = unitTicket[c];
   Print("=== DonchianTurtleEA init | EntryPeriod=", EntryPeriod, " ExitPeriod=", ExitPeriod,
         " ATR_Period=", ATR_Period, " RiskPercent=", RiskPercent, "% StopATR=", StopATRMultiple,
         "x PyramidATR=", PyramidATRMultiple, "x MaxUnits=", MaxUnits,
         " UseLastTradeFilter=", UseLastTradeFilter, " ===");
   return(INIT_SUCCEEDED);
}

void OnTick()
{
   if(!IsTradeAllowed()) return;
   if(!IsNewBar()) return;

   RefreshUnitTracking();
   double atr = GetATR();
   if(atr <= 0) return;

   // --- EXIT CHECK: opposite breakout of the shorter ExitPeriod channel ---
   if(unitCount > 0)
   {
      if(unitDirection == 1)
      {
         double exitLow = DonchianLow(ExitPeriod);
         if(exitLow > 0 && Low[1] < exitLow)
         {
            Print("DonchianTurtleEA: EXIT long -- broke ", ExitPeriod, "-bar low ", exitLow);
            CloseAllUnits();
         }
      }
      else if(unitDirection == -1)
      {
         double exitHigh = DonchianHigh(ExitPeriod);
         if(exitHigh > 0 && High[1] > exitHigh)
         {
            Print("DonchianTurtleEA: EXIT short -- broke ", ExitPeriod, "-bar high ", exitHigh);
            CloseAllUnits();
         }
      }
   }

   // Last Trade Filter bookkeeping -- run right after this bar's exit
   // decision (so a batch that just closed above is already reflected)
   // and before this bar's entry decision reads the skip flags.
   if(UseLastTradeFilter) TrackLastTradeFilter();

   // --- PYRAMID CHECK: add a unit if price has moved PyramidATRMultiple x ATR
   // further in the position's favor since the LAST unit's entry ---
   if(unitCount > 0 && unitCount < MaxUnits)
   {
      double lastEntry = unitEntryPrice[unitCount - 1];
      if(unitDirection == 1 && Bid >= lastEntry + PyramidATRMultiple * atr)
         OpenUnit(1, atr);
      else if(unitDirection == -1 && Ask <= lastEntry - PyramidATRMultiple * atr)
         OpenUnit(-1, atr);
   }

   // --- ENTRY CHECK: only when flat ---
   if(unitCount == 0)
   {
      double entryHigh = DonchianHigh(EntryPeriod);
      double entryLow  = DonchianLow(EntryPeriod);

      if(AllowLongs && entryHigh > 0 && High[1] > entryHigh)
      {
         if(UseLastTradeFilter && skipNextEntryLong)
         {
            Print("DonchianTurtleEA: Last Trade Filter SKIPPING long breakout at ", entryHigh,
                  " (previous long batch was a winner).");
            skipNextEntryLong = false; // the skip is used up either way
         }
         else
         {
            Print("DonchianTurtleEA: ENTRY long -- broke ", EntryPeriod, "-bar high ", entryHigh);
            OpenUnit(1, atr);
         }
      }
      else if(AllowShorts && entryLow > 0 && Low[1] < entryLow)
      {
         if(UseLastTradeFilter && skipNextEntryShort)
         {
            Print("DonchianTurtleEA: Last Trade Filter SKIPPING short breakout at ", entryLow,
                  " (previous short batch was a winner).");
            skipNextEntryShort = false;
         }
         else
         {
            Print("DonchianTurtleEA: ENTRY short -- broke ", EntryPeriod, "-bar low ", entryLow);
            OpenUnit(-1, atr);
         }
      }
   }
}
// +------------------------------------------------------------------+
