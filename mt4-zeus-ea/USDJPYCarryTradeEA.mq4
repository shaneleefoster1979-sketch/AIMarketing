// +------------------------------------------------------------------+
// USDJPYCarryTradeEA.mq4 -- USD/JPY interest-rate carry trade, per
// direct request. This is a REAL, academically-documented risk
// premium (be long the higher-yielding currency, collect the rate
// differential) -- not a vendor backtest claim -- but it is
// structurally different from every other strategy built for this
// request: it's a slow directional HOLD, not a signal-driven system,
// and research for this request found it has a well-documented tail
// risk: an IMF working paper attributes over 40% of peak cumulative
// yen appreciation moves to carry-trade reversal, and the August 2024
// unwind (BOJ hike + weak US jobs data) wiped out years of
// accumulated carry profit in about two weeks.
//
// DATA GAP, DISCLOSED: this project has no live feed of actual BOJ/Fed
// policy rates. Instead of a stale, manually-entered rate figure, this
// EA reads the BROKER'S OWN real, live swap rates (MarketInfo
// MODE_SWAPLONG/MODE_SWAPSHORT) -- the actual carry this specific
// account would be paid or charged, right now, which is MORE directly
// relevant than an external policy-rate number would be, and needs no
// external data feed at all.
//
// STANDALONE from the Zeus EA family -- no Renko chart, no custom
// indicators. Attach to a Daily (D1) chart (carry is a slow-moving
// signal; a fast chart just adds noise).
//
// Rules:
//   Carry direction: whichever side's broker-reported swap is more
//   favorable (SwapLong vs SwapShort). This can flip over time as the
//   broker's own rates change -- re-checked every bar.
//   Trend filter (the risk mitigant found in research): only HOLD a
//   carry position when it AGREES with the direction of a long-term
//   moving average (TrendMAPeriod, default 200) -- carry trades get
//   run over by their own unwind risk specifically when they fight an
//   emerging trend reversal, so this refuses to hold carry against one.
//   If carry direction and trend direction disagree, the EA goes FLAT,
//   not reversed -- it never trades purely on trend without carry
//   support, since that would just be a worse trend-following system.
//   Exit / protection: ATR-based stop, with a trailing stop once in
//   meaningful profit (TrailActivateATR x ATR) specifically BECAUSE of
//   the documented violent-unwind risk -- this is not a "let it ride"
//   system.
//
// Uses REAL broker stop-loss orders (OrderModify for the trailing stop).
// +------------------------------------------------------------------+
#property strict

input int    TrendMAPeriod      = 200;  // long-term trend filter (SMA) -- carry is only HELD when it agrees with this
input int    ATR_Period         = 20;
input double RiskPercent        = 1.0;
input double StopATRMultiple    = 3.0;
input double TrailActivateATR   = 2.0;  // once profit reaches this many ATR units, start trailing
input double TrailDistanceATR   = 1.5;  // trail the stop this many ATR units behind price once activated
input double MaxLotsPerTrade    = 50.0;
input int    MagicNumber        = 200103;
input int    Slippage           = 3;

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

int CarryDirection()
{
   double swapLong  = MarketInfo(Symbol(), MODE_SWAPLONG);
   double swapShort = MarketInfo(Symbol(), MODE_SWAPSHORT);
   if(swapLong > swapShort) return 1;
   if(swapShort > swapLong) return -1;
   return 0;
}

int TrendDirection()
{
   double ma = iMA(NULL, 0, TrendMAPeriod, 0, MODE_SMA, PRICE_CLOSE, 1);
   if(ma <= 0) return 0;
   if(Close[1] > ma) return 1;
   if(Close[1] < ma) return -1;
   return 0;
}

void OpenPosition(int direction, double atr)
{
   double price = (direction == 1) ? Ask : Bid;
   double stop  = (direction == 1) ? price - StopATRMultiple * atr : price + StopATRMultiple * atr;
   double lots  = GetLotSize(StopATRMultiple * atr);
   int type = (direction == 1) ? OP_BUY : OP_SELL;
   int ticket = OrderSend(Symbol(), type, lots, price, Slippage,
                           NormalizeDouble(stop, Digits), 0, "USDJPYCarry", MagicNumber, 0);
   if(ticket < 0)
      Print("USDJPYCarryTradeEA: OrderSend FAILED err=", GetLastError());
   else
      Print("USDJPYCarryTradeEA: opened ", (direction == 1 ? "BUY" : "SELL"),
            " lots=", DoubleToStr(lots, 2), " price=", price, " stop=", stop);
}

void ManageTrailingStop(double atr)
{
   for(int i = 0; i < OrdersTotal(); i++)
   {
      if(!OrderSelect(i, SELECT_BY_POS, MODE_TRADES)) continue;
      if(OrderMagicNumber() != MagicNumber || OrderSymbol() != Symbol()) continue;

      double entry = OrderOpenPrice();
      double curSL = OrderStopLoss();
      if(OrderType() == OP_BUY)
      {
         double profit = Bid - entry;
         if(profit >= TrailActivateATR * atr)
         {
            double newSL = Bid - TrailDistanceATR * atr;
            if(newSL > curSL)
               OrderModify(OrderTicket(), entry, NormalizeDouble(newSL, Digits), OrderTakeProfit(), 0);
         }
      }
      else if(OrderType() == OP_SELL)
      {
         double profit = entry - Ask;
         if(profit >= TrailActivateATR * atr)
         {
            double newSL = Ask + TrailDistanceATR * atr;
            if(newSL < curSL || curSL == 0)
               OrderModify(OrderTicket(), entry, NormalizeDouble(newSL, Digits), OrderTakeProfit(), 0);
         }
      }
   }
}

int OnInit()
{
   lastBarTime = 0;
   Print("=== USDJPYCarryTradeEA init | TrendMAPeriod=", TrendMAPeriod, " RiskPercent=", RiskPercent,
         "% StopATR=", StopATRMultiple, "x TrailActivate=", TrailActivateATR, "x TrailDistance=", TrailDistanceATR, "x ===");
   return(INIT_SUCCEEDED);
}

void OnTick()
{
   if(!IsTradeAllowed()) return;

   double atr = iATR(NULL, 0, ATR_Period, 1);
   if(atr > 0) ManageTrailingStop(atr); // every tick, not just new bar -- protects gains promptly

   if(!IsNewBar()) return;
   if(atr <= 0) return;

   int carryDir = CarryDirection();
   int trendDir = TrendDirection();
   int targetDir = (carryDir != 0 && carryDir == trendDir) ? carryDir : 0;
   int currentDir = CurrentDirection();

   Print("USDJPYCarryTradeEA: bar check -- carryDir=", carryDir, " trendDir=", trendDir,
         " targetDir=", targetDir, " currentDir=", currentDir,
         " swapLong=", DoubleToStr(MarketInfo(Symbol(), MODE_SWAPLONG), 2),
         " swapShort=", DoubleToStr(MarketInfo(Symbol(), MODE_SWAPSHORT), 2));

   if(targetDir == currentDir) return;

   if(currentDir != 0) CloseAll();
   if(targetDir != 0) OpenPosition(targetDir, atr);
}
// +------------------------------------------------------------------+
