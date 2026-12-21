// +------------------------------------------------------------------+
// TimeSeriesMomentumEA.mq4 -- Time-Series Momentum, per Moskowitz,
// Ooi & Pedersen (2012, Journal of Financial Economics) and extended
// by Hurst/Ooi/Pedersen back to 1880. Peer-reviewed, and AQR Capital
// Management trades a real version of this with real client money --
// one of the stronger-evidence candidates from the research done for
// this request. The original paper's signal is simple: the SIGN of
// the trailing ~12-month return predicts the NEXT period's return,
// across equities, bonds, commodities AND currencies, with volatility-
// scaled position sizing. This EA implements that directly on USDJPY.
//
// STANDALONE from the Zeus EA family -- no Renko chart, no custom
// indicators. Attach to a Daily (D1) chart, matching the academic
// paper's own monthly-return framing most closely (LookbackBars=252
// trading days ~ 12 months).
//
// Rules:
//   Signal: trailing LookbackBars-bar return, R = (Close[1] -
//   Close[1+LookbackBars]) / Close[1+LookbackBars]. Target direction
//   = sign(R): long if positive, short if negative, flat if exactly
//   zero (never happens in practice with real price data).
//   Rebalance: re-evaluated every RebalanceBars bars (default 21,
//   ~1 month) -- if the target direction differs from the current
//   position, the position is closed and reopened in the new
//   direction; if it's the same, nothing changes (this is a
//   buy-and-hold-style system between rebalances, not a scalper).
//   Sizing: volatility-scaled, same spirit as the paper's ex-ante
//   volatility targeting -- RiskPercent of equity risked against a
//   StopATRMultiple x ATR(ATR_Period) stop, so a position in a
//   currently-more-volatile period gets automatically sized smaller.
//   The stop itself is a wide safety net (this is a position-holding
//   system by design, not a tight scalp), not the system's real exit
//   mechanism -- the real exit is the next rebalance's direction flip.
//
// Uses REAL broker stop-loss orders.
// +------------------------------------------------------------------+
#property strict

input int    LookbackBars    = 252;  // trailing-return lookback, ~12 months on a Daily chart (the paper's own horizon)
input int    RebalanceBars   = 21;   // re-evaluate direction every this many bars, ~1 month
input int    ATR_Period      = 20;   // volatility measure for position sizing
input double RiskPercent     = 1.0;  // % of equity risked against the safety-net stop
input double StopATRMultiple = 4.0;  // wide safety-net stop -- NOT the system's real exit (the rebalance flip is)
input double MaxLotsPerTrade = 50.0;
input int    MagicNumber     = 200102;
input int    Slippage        = 3;

datetime lastBarTime = 0;
int      barsSinceRebalance = 1000000; // force an evaluation on the very first tick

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
                           NormalizeDouble(stop, Digits), 0, "TSMomentum", MagicNumber, 0);
   if(ticket < 0)
      Print("TimeSeriesMomentumEA: OrderSend FAILED err=", GetLastError());
   else
      Print("TimeSeriesMomentumEA: opened ", (direction == 1 ? "BUY" : "SELL"),
            " lots=", DoubleToStr(lots, 2), " price=", price, " stop=", stop);
}

int OnInit()
{
   lastBarTime = 0;
   barsSinceRebalance = RebalanceBars; // evaluate immediately on attach
   Print("=== TimeSeriesMomentumEA init | LookbackBars=", LookbackBars, " RebalanceBars=", RebalanceBars,
         " RiskPercent=", RiskPercent, "% StopATR=", StopATRMultiple, "x ===");
   return(INIT_SUCCEEDED);
}

void OnTick()
{
   if(!IsTradeAllowed()) return;
   if(!IsNewBar()) return;

   barsSinceRebalance++;
   if(barsSinceRebalance < RebalanceBars) return;
   barsSinceRebalance = 0;

   if(Bars < LookbackBars + 2) return; // not enough history yet

   double pastClose = Close[1 + LookbackBars];
   if(pastClose <= 0) return;
   double trailingReturn = (Close[1] - pastClose) / pastClose;
   int targetDir = (trailingReturn > 0) ? 1 : (trailingReturn < 0 ? -1 : 0);

   int currentDir = CurrentDirection();

   Print("TimeSeriesMomentumEA: rebalance -- trailingReturn=", DoubleToStr(trailingReturn * 100, 2),
         "% targetDir=", targetDir, " currentDir=", currentDir);

   if(targetDir == currentDir) return;

   if(currentDir != 0) CloseAll();

   if(targetDir != 0)
   {
      double atr = iATR(NULL, 0, ATR_Period, 1);
      if(atr > 0) OpenPosition(targetDir, atr);
   }
}
// +------------------------------------------------------------------+
