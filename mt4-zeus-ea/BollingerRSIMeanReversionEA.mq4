// +------------------------------------------------------------------+
// BollingerRSIMeanReversionEA.mq4 -- Bollinger Band + RSI mean
// reversion, built per direct request alongside the stronger-evidence
// strategies in this batch. DISCLOSED UP FRONT: WEAK evidence. The
// clearest forex-specific data point found in research for this
// request was an MQL5 article backtesting Jan 2023-Jan 2026 reporting
// that Bollinger+RSI signals are high-probability but occur too
// rarely to support systematic trading. A separate, larger "20
// million Bollinger tests" community study argued the bands DO carry
// real predictive information as a mean-reversion tool specifically
// (as opposed to a momentum/breakout tool), but that wasn't forex-
// specific or independently verified. Built because it was explicitly
// requested, not because the evidence is strong.
//
// STANDALONE from the Zeus EA family -- no Renko chart, no custom
// indicators (native iBands/iRSI/iATR only). Attach to any standard
// time-based chart; H1/H4 are typical for this style.
//
// Rules:
//   Entry: close beyond the BAND extreme (<= lower band for a long,
//   >= upper band for a short) AND RSI confirms the same extreme
//   (<= RSIOversold / >= RSIOverbought) -- requiring BOTH, not either,
//   per the "high-probability but rare" finding above; this is a
//   low-frequency, selective system by design.
//   Exit: price reaches the middle band (the band's own moving
//   average) -- the classic mean-reversion target -- OR an ATR-based
//   stop if the move keeps going against the position instead of
//   reverting (protection against the a stretched market becoming a
//   genuine breakout rather than a reversion).
//
// Uses REAL broker stop-loss orders; the middle-band take-profit
// target is checked once per bar (not a broker-side TP order, since
// the middle band itself moves every bar).
// +------------------------------------------------------------------+
#property strict

input int    BB_Period        = 20;
input double BB_Deviation     = 2.0;
input int    RSI_Period       = 14;
input double RSI_Oversold     = 30.0;
input double RSI_Overbought   = 70.0;
input int    ATR_Period       = 20;
input double RiskPercent      = 1.0;
input double StopATRMultiple  = 2.0;
input double MaxLotsPerTrade  = 50.0;
input int    MagicNumber      = 200105;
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
                           NormalizeDouble(stop, Digits), 0, "BBRSIMeanRev", MagicNumber, 0);
   if(ticket < 0)
      Print("BollingerRSIMeanReversionEA: OrderSend FAILED err=", GetLastError());
   else
      Print("BollingerRSIMeanReversionEA: opened ", (direction == 1 ? "BUY" : "SELL"),
            " lots=", DoubleToStr(lots, 2), " price=", price, " stop=", stop);
}

int OnInit()
{
   lastBarTime = 0;
   Print("=== BollingerRSIMeanReversionEA init (WEAK EVIDENCE -- see header comment) | BB=",
         BB_Period, "/", BB_Deviation, " RSI=", RSI_Period, " (", RSI_Oversold, "/", RSI_Overbought,
         ") RiskPercent=", RiskPercent, "% StopATR=", StopATRMultiple, "x ===");
   return(INIT_SUCCEEDED);
}

void OnTick()
{
   if(!IsTradeAllowed()) return;
   if(!IsNewBar()) return;

   double upper  = iBands(NULL, 0, BB_Period, BB_Deviation, 0, PRICE_CLOSE, MODE_UPPER, 1);
   double lower  = iBands(NULL, 0, BB_Period, BB_Deviation, 0, PRICE_CLOSE, MODE_LOWER, 1);
   double middle = iBands(NULL, 0, BB_Period, BB_Deviation, 0, PRICE_CLOSE, MODE_MAIN, 1);
   double rsi    = iRSI(NULL, 0, RSI_Period, PRICE_CLOSE, 1);
   double close1 = Close[1];

   int currentDir = CurrentDirection();

   // --- EXIT: price has reverted to the middle band ---
   if(currentDir == 1 && close1 >= middle)
   {
      Print("BollingerRSIMeanReversionEA: EXIT long -- reverted to middle band ", middle);
      CloseAll();
      currentDir = 0;
   }
   else if(currentDir == -1 && close1 <= middle)
   {
      Print("BollingerRSIMeanReversionEA: EXIT short -- reverted to middle band ", middle);
      CloseAll();
      currentDir = 0;
   }

   // --- ENTRY: only when flat, requires BOTH band extreme AND RSI extreme ---
   if(currentDir == 0)
   {
      double atr = iATR(NULL, 0, ATR_Period, 1);
      if(atr <= 0) return;

      if(close1 <= lower && rsi <= RSI_Oversold)
      {
         Print("BollingerRSIMeanReversionEA: ENTRY long -- close=", close1, " lowerBand=", lower, " RSI=", rsi);
         OpenPosition(1, atr);
      }
      else if(close1 >= upper && rsi >= RSI_Overbought)
      {
         Print("BollingerRSIMeanReversionEA: ENTRY short -- close=", close1, " upperBand=", upper, " RSI=", rsi);
         OpenPosition(-1, atr);
      }
   }
}
// +------------------------------------------------------------------+
