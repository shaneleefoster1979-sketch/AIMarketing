// +------------------------------------------------------------------+
// MACrossoverEA.mq4 -- classic moving-average crossover ("Golden
// Cross"/"Death Cross"), built per direct request alongside the
// stronger-evidence strategies in this batch. DISCLOSED UP FRONT: this
// one has WEAK evidence behind it. Research for this request found the
// one rigorous walk-forward study available (QuantInsti, 7 major pairs,
// 2003-2025) showed plain MA crossovers did not clear even a modest
// Sharpe-ratio tradeability bar on any pair tested. This is built
// because it was explicitly requested, not because the evidence
// supports it the way it does for the Donchian/momentum systems built
// alongside it -- treat any good backtest here with real skepticism
// and expect it may simply not hold up out of sample.
//
// STANDALONE from the Zeus EA family -- no Renko chart, no custom
// indicators. Attach to any standard time-based chart (H4/D1
// recommended, matching the fast/slow MA periods' usual timeframe).
//
// Rules:
//   FastMA (default EMA 50) crosses above SlowMA (default EMA 200) ->
//   go long ("Golden Cross"). Crosses below -> go short ("Death
//   Cross"). A cross against an existing opposite position closes it
//   and reverses. ATR-based stop for risk control.
//
// Uses REAL broker stop-loss orders.
// +------------------------------------------------------------------+
#property strict

input int    FastMAPeriod    = 50;
input int    SlowMAPeriod    = 200;
input int    MAMethod        = MODE_EMA;  // MODE_SMA=0, MODE_EMA=1, MODE_SMMA=2, MODE_LWMA=3
input int    ATR_Period      = 20;
input double RiskPercent     = 1.0;
input double StopATRMultiple = 2.5;
input double MaxLotsPerTrade = 50.0;
input int    MagicNumber     = 200104;
input int    Slippage        = 3;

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
                           NormalizeDouble(stop, Digits), 0, "MACrossover", MagicNumber, 0);
   if(ticket < 0)
      Print("MACrossoverEA: OrderSend FAILED err=", GetLastError());
   else
      Print("MACrossoverEA: opened ", (direction == 1 ? "BUY" : "SELL"),
            " lots=", DoubleToStr(lots, 2), " price=", price, " stop=", stop);
}

int OnInit()
{
   lastBarTime = 0;
   Print("=== MACrossoverEA init (WEAK EVIDENCE -- see header comment) | FastMA=", FastMAPeriod,
         " SlowMA=", SlowMAPeriod, " Method=", MAMethod, " RiskPercent=", RiskPercent,
         "% StopATR=", StopATRMultiple, "x ===");
   return(INIT_SUCCEEDED);
}

void OnTick()
{
   if(!IsTradeAllowed()) return;
   if(!IsNewBar()) return;

   double fastNow  = iMA(NULL, 0, FastMAPeriod, 0, MAMethod, PRICE_CLOSE, 1);
   double slowNow  = iMA(NULL, 0, SlowMAPeriod, 0, MAMethod, PRICE_CLOSE, 1);
   double fastPrev = iMA(NULL, 0, FastMAPeriod, 0, MAMethod, PRICE_CLOSE, 2);
   double slowPrev = iMA(NULL, 0, SlowMAPeriod, 0, MAMethod, PRICE_CLOSE, 2);
   if(fastNow <= 0 || slowNow <= 0 || fastPrev <= 0 || slowPrev <= 0) return;

   int cross = 0;
   if(fastPrev <= slowPrev && fastNow > slowNow) cross = 1;   // Golden Cross
   if(fastPrev >= slowPrev && fastNow < slowNow) cross = -1;  // Death Cross

   if(cross == 0) return;

   int currentDir = CurrentDirection();
   Print("MACrossoverEA: cross detected -- cross=", cross, " currentDir=", currentDir,
         " fast=", DoubleToStr(fastNow, Digits), " slow=", DoubleToStr(slowNow, Digits));

   if(cross == currentDir) return;
   if(currentDir != 0) CloseAll();

   double atr = iATR(NULL, 0, ATR_Period, 1);
   if(atr > 0) OpenPosition(cross, atr);
}
// +------------------------------------------------------------------+
