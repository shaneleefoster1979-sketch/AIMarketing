// +------------------------------------------------------------------+
// IchimokuCloudEA.mq4 -- Ichimoku Kinko Hyo cloud strategy, built per
// direct request alongside the stronger-evidence strategies in this
// batch. DISCLOSED UP FRONT: research for this request found NO
// independent evidence this works in forex specifically -- every
// source was a broker/vendor/education page, one explicitly said its
// own backtest was "coming shortly" with no results published, and
// one broker piece suggested futures/stocks give more adequate
// signals than forex. Built because it was explicitly requested, not
// because the evidence supports it.
//
// STANDALONE from the Zeus EA family -- no Renko chart, no custom
// indicators (native iIchimoku only). Attach to a standard time-based
// chart; H4 is the timeframe used in the one concrete forex example
// found in research.
//
// Rules (the common rule set found across sources):
//   Entry long: price closes above the Kumo (cloud) AND Tenkan-sen is
//   above Kijun-sen (confirms the trend, not just the breakout).
//   Entry short: price closes below the Kumo AND Tenkan-sen is below
//   Kijun-sen.
//   Exit: price closes back across the Kijun-sen (the base line) --
//   matching the one concrete forex example found in research (a
//   GBPJPY H4 study exiting longs on a close below the base line).
//   ATR-based protective stop for risk control, since the Kijun-cross
//   exit alone can lag a fast reversal.
//
// Uses REAL broker stop-loss orders; the Kijun-cross exit is checked
// once per bar (not a broker-side TP, since the Kijun line itself
// moves every bar).
// +------------------------------------------------------------------+
#property strict

input int    TenkanPeriod     = 9;
input int    KijunPeriod      = 26;
input int    SenkouBPeriod    = 52;
input int    ATR_Period       = 20;
input double RiskPercent      = 1.0;
input double StopATRMultiple  = 2.5;
input double MaxLotsPerTrade  = 50.0;
input int    MagicNumber      = 200106;
input int    Slippage         = 3;

datetime lastBarTime = 0;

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

void OpenPosition(int direction, double atr)
{
   double price = (direction == 1) ? Ask : Bid;
   double stop  = (direction == 1) ? price - StopATRMultiple * atr : price + StopATRMultiple * atr;
   double lots  = GetLotSize(StopATRMultiple * atr);
   int type = (direction == 1) ? OP_BUY : OP_SELL;
   int ticket = OrderSend(Symbol(), type, lots, price, Slippage,
                           NormalizeDouble(stop, Digits), 0, "IchimokuCloud", MagicNumber, 0);
   if(ticket < 0)
      Print("IchimokuCloudEA: OrderSend FAILED err=", GetLastError());
   else
      Print("IchimokuCloudEA: opened ", (direction == 1 ? "BUY" : "SELL"),
            " lots=", DoubleToStr(lots, 2), " price=", price, " stop=", stop);
}

int OnInit()
{
   lastBarTime = 0;
   Print("=== IchimokuCloudEA init (NO INDEPENDENT FOREX EVIDENCE FOUND -- see header comment) | Tenkan=",
         TenkanPeriod, " Kijun=", KijunPeriod, " SenkouB=", SenkouBPeriod,
         " RiskPercent=", RiskPercent, "% StopATR=", StopATRMultiple, "x ===");
   return(INIT_SUCCEEDED);
}

void OnTick()
{
   if(!IsTradeAllowed()) return;
   if(!IsNewBar()) return;

   double tenkan  = iIchimoku(NULL, 0, TenkanPeriod, KijunPeriod, SenkouBPeriod, MODE_TENKANSEN, 1);
   double kijun   = iIchimoku(NULL, 0, TenkanPeriod, KijunPeriod, SenkouBPeriod, MODE_KIJUNSEN, 1);
   double senkouA = iIchimoku(NULL, 0, TenkanPeriod, KijunPeriod, SenkouBPeriod, MODE_SENKOUSPANA, 1);
   double senkouB = iIchimoku(NULL, 0, TenkanPeriod, KijunPeriod, SenkouBPeriod, MODE_SENKOUSPANB, 1);
   if(tenkan <= 0 || kijun <= 0 || senkouA <= 0 || senkouB <= 0) return;

   double cloudTop    = MathMax(senkouA, senkouB);
   double cloudBottom = MathMin(senkouA, senkouB);
   double close1      = Close[1];

   int currentDir = CurrentDirection();

   // --- EXIT: price closes back across the Kijun-sen ---
   if(currentDir == 1 && close1 < kijun)
   {
      Print("IchimokuCloudEA: EXIT long -- closed below Kijun-sen ", kijun);
      CloseAll();
      currentDir = 0;
   }
   else if(currentDir == -1 && close1 > kijun)
   {
      Print("IchimokuCloudEA: EXIT short -- closed above Kijun-sen ", kijun);
      CloseAll();
      currentDir = 0;
   }

   // --- ENTRY: only when flat ---
   if(currentDir == 0)
   {
      double atr = iATR(NULL, 0, ATR_Period, 1);
      if(atr <= 0) return;

      if(close1 > cloudTop && tenkan > kijun)
      {
         Print("IchimokuCloudEA: ENTRY long -- above cloud, Tenkan>Kijun");
         OpenPosition(1, atr);
      }
      else if(close1 < cloudBottom && tenkan < kijun)
      {
         Print("IchimokuCloudEA: ENTRY short -- below cloud, Tenkan<Kijun");
         OpenPosition(-1, atr);
      }
   }
}
// +------------------------------------------------------------------+
