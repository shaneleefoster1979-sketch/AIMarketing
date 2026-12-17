// +------------------------------------------------------------------+
// |   RangeCycle EA                                                   |
// |   Standalone Strategy Tester EA -- tests ONE signal in isolation: |
// |   RC(RC_Period) (Range Cycle Indicator) flipping direction vs. the |
// |   prior closed bar, with RC_Period defaulting to 14 (not 96).     |
// |   This is NOT a build of the live Zeus AI EA -- it has no CCI, no |
// |   Jerk, no persistence across restarts, no Renko-reset handshake, |
// |   no manual-close detection. It exists purely to see how RC(14)  |
// |   performs completely on its own, under the SAME 4-leg SL/TP     |
// |   structure ZeusAI.mq4 currently uses (the user's own manually-   |
// |   optimized defaults: SL=400, TP1/TP2/TP3=400/800/1200, T4=      |
// |   uncapped runner).                                               |
// |                                                                  |
// |   ENTRY: RC(RC_Period) flips sign vs. the previous closed bar     |
// |   (shift 1 vs shift 2). All 4 legs open together, in the new RC   |
// |   direction, only when flat (no other legs open).                |
// |                                                                  |
// |   Money management: TotalRiskPercent split across 4 legs --       |
// |   T1=20% T2=25% T3=25% T4=30% -- same weights as the live EA.     |
// |                                                                  |
// |   EXIT (every leg):                                              |
// |     - Stop-loss: StopLossPoints, checked at CANDLE CLOSE only.    |
// |     - Take-profit: TP1/TP2/TP3 on T1/T2/T3 (candle close only).  |
// |       T4 has no TP (TP4=0) -- it's the uncapped runner.           |
// |     - Break-even: once T1 is gone (TP or SL), every remaining      |
// |       leg's stop moves to its OWN entry price.                    |
// |     - Shared reversal exit: when RC(RC_Period) flips to the        |
// |       OPPOSITE of the open position's direction, every remaining |
// |       open leg closes at that bar's close, and (if                |
// |       AllowNewEntries) new legs open immediately in the new       |
// |       direction (stop-and-reverse) -- same bar.                   |
// |                                                                  |
// |   All SL/TP/reversal checks fire once per new bar, at that bar's  |
// |   close -- never on a live, still-forming bar. Orders are sent    |
// |   with SL=0/TP=0 (no broker-side stop/limit) and closed manually  |
// |   via OrderClose() when the virtual level is breached, exactly    |
// |   like the live Zeus AI EA, for an apples-to-apples comparison.   |
// |                                                                  |
// |   Distinct MagicNumber (960114) so this never collides with the  |
// |   live ZeusAI.mq4 or any other test build in this project.       |
// +------------------------------------------------------------------+
#property strict

input double TotalRiskPercent   = 3.0;    // Total risk % per signal, split across 4 legs
input int    StopLossPoints     = 400;    // SL in points (400 = 40 pips = 2 bricks on a 3-digit broker) -- matches ZeusAI.mq4's current optimized default
input int    TP1                = 400;    // T1 TP in points (40 pips) -- matches ZeusAI.mq4's current optimized default
input int    TP2                = 800;    // T2 TP in points (80 pips) -- matches ZeusAI.mq4's current optimized default
input int    TP3                = 1200;   // T3 TP in points (120 pips) -- matches ZeusAI.mq4's current optimized default
input int    TP4                = 0;      // T4 TP (0 = no TP, runner)
input bool   Trade1Enabled      = true;
input bool   Trade2Enabled      = true;
input bool   Trade3Enabled      = true;
input bool   Trade4Enabled      = true;
input int    T1_Weight          = 20;     // T1 risk weight % (must sum to 100 with T2-T4)
input int    T2_Weight          = 25;
input int    T3_Weight          = 25;
input int    T4_Weight          = 30;
input string RC_IndicatorName   = "Range Cycle Indicator"; // exact name iCustom() loads by
input int    RC_Period          = 14;     // RC period -- the SOLE signal this whole EA tests -- matches ZeusAI.mq4's current RC_SecondaryPeriod default
input bool   AllowNewEntries    = true;   // Uncheck to pause entries (exits still run)
input double MaxLotsPerTrade    = 50.0;   // Broker/user max lot size per trade
input int    Slippage           = 3;
input int    MagicNumber        = 960114; // distinct from every other EA in this project

datetime lastBarTime      = 0;
bool     BreakEvenTriggered = false;
bool     T1_WasOpen         = false;

// Virtual SL/TP tracking (real orders are sent with SL=0/TP=0; these
// levels are checked manually at candle close, matching the live EA).
// Strategy-Tester-only: no need to persist this across restarts, since
// the tester runs one continuous pass.
int    vTicket[];
double vSL[];
double vTP[];
int    vDir[];
int    vCount = 0;

// +------------------------------------------------------------------+
int OnInit()
{
   ArrayResize(vTicket, 0);
   ArrayResize(vSL, 0);
   ArrayResize(vTP, 0);
   ArrayResize(vDir, 0);
   vCount = 0;
   Print("=== RangeCycle EA initialized | RC(", RC_Period, ") flip entry (SOLE signal) | SL=", StopLossPoints,
         "pts TP1-3=", TP1, "/", TP2, "/", TP3, " T4=runner | Weights ", T1_Weight, "/",
         T2_Weight, "/", T3_Weight, "/", T4_Weight, " ===");
   return(INIT_SUCCEEDED);
}

// +------------------------------------------------------------------+
void OnDeinit(const int reason) {}

// +------------------------------------------------------------------+
// RC(RC_Period) reader -- identical convention to the live Zeus AI EA:
// buffer 1 = Blue line (bullish), buffer 2 = Maroon line (bearish),
// direction decided by WHICH line is active on the requested shift, not
// raw sign.
// +------------------------------------------------------------------+
double GetRCValue(int period, int shift)
{
   double blue   = iCustom(NULL, 0, RC_IndicatorName, 0, 0, period, 1, shift);
   double maroon = iCustom(NULL, 0, RC_IndicatorName, 0, 0, period, 2, shift);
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

int GetRCDir(int shift)
{
   double v = GetRCValue(RC_Period, shift);
   return (v > 0) ? 1 : (v < 0 ? -1 : 0);
}

// +------------------------------------------------------------------+
// Virtual level bookkeeping
// +------------------------------------------------------------------+
void VirtualAdd(int ticket, double sl, double tp, int dir)
{
   ArrayResize(vTicket, vCount + 1);
   ArrayResize(vSL,     vCount + 1);
   ArrayResize(vTP,     vCount + 1);
   ArrayResize(vDir,    vCount + 1);
   vTicket[vCount] = ticket;
   vSL[vCount]     = sl;
   vTP[vCount]     = tp;
   vDir[vCount]    = dir;
   vCount++;
}

int VirtualFind(int ticket)
{
   for(int i = 0; i < vCount; i++)
      if(vTicket[i] == ticket) return i;
   return -1;
}

void VirtualRemove(int ticket)
{
   int idx = VirtualFind(ticket);
   if(idx < 0) return;
   for(int i = idx; i < vCount - 1; i++)
   {
      vTicket[i] = vTicket[i + 1];
      vSL[i]     = vSL[i + 1];
      vTP[i]     = vTP[i + 1];
      vDir[i]    = vDir[i + 1];
   }
   vCount--;
   ArrayResize(vTicket, vCount);
   ArrayResize(vSL,     vCount);
   ArrayResize(vTP,     vCount);
   ArrayResize(vDir,    vCount);
}

void VirtualSetSL(int ticket, double newSL)
{
   int idx = VirtualFind(ticket);
   if(idx >= 0) vSL[idx] = newSL;
}

// +------------------------------------------------------------------+
double GetLotSize(int weightPct, int slPoints)
{
   double minLot  = MarketInfo(Symbol(), MODE_MINLOT);
   double maxLot  = MarketInfo(Symbol(), MODE_MAXLOT);
   double lotStep = MarketInfo(Symbol(), MODE_LOTSTEP);
   if(minLot  <= 0) minLot  = 0.01;
   if(maxLot  <= 0) maxLot  = 100.0;
   if(lotStep <= 0) lotStep = 0.01;

   double hardMax = MathMin(maxLot, MaxLotsPerTrade);

   double totalRiskMoney = AccountBalance() * TotalRiskPercent / 100.0;
   double tradeMoney     = totalRiskMoney * weightPct / 100.0;

   double tickValue = MarketInfo(Symbol(), MODE_TICKVALUE);
   double tickSize  = MarketInfo(Symbol(), MODE_TICKSIZE);
   if(tickValue <= 0 || tickSize <= 0) return(minLot);

   double slTicks     = (slPoints * Point) / tickSize;
   double moneyPerLot = slTicks * tickValue;
   if(moneyPerLot <= 0) return(minLot);

   double lots = tradeMoney / moneyPerLot;
   lots = MathFloor(lots / lotStep) * lotStep;
   lots = MathMax(lots, minLot);
   lots = MathMin(lots, hardMax);
   lots = NormalizeDouble(lots, 2);
   return(lots);
}

// +------------------------------------------------------------------+
// FIFO-safe: collect this EA's open tickets, sorted ascending (oldest
// first), matching the live EA's convention for broker FIFO safety.
// +------------------------------------------------------------------+
int CollectOpenTickets(int &tickets[])
{
   int count = 0;
   ArrayResize(tickets, 0);
   for(int i = 0; i < OrdersTotal(); i++)
   {
      if(!OrderSelect(i, SELECT_BY_POS, MODE_TRADES)) continue;
      if(OrderMagicNumber() != MagicNumber || OrderSymbol() != Symbol()) continue;
      ArrayResize(tickets, count + 1);
      tickets[count++] = OrderTicket();
   }
   // simple ascending insertion sort -- at most 4 tickets, no need for anything fancier
   for(int a = 1; a < count; a++)
   {
      int key = tickets[a];
      int b = a - 1;
      while(b >= 0 && tickets[b] > key)
      {
         tickets[b + 1] = tickets[b];
         b--;
      }
      tickets[b + 1] = key;
   }
   return count;
}

bool CloseTicket(int ticket)
{
   if(!OrderSelect(ticket, SELECT_BY_TICKET)) return false;
   double price = (OrderType() == OP_BUY) ? Bid : Ask;
   bool ok = OrderClose(ticket, OrderLots(), price, Slippage, clrNONE);
   if(ok)
   {
      Print("RangeCycle EA: Closed [", OrderComment(), "] ticket=", ticket, " profit=", DoubleToStr(OrderProfit(), 2));
      VirtualRemove(ticket);
   }
   else
      Print("RangeCycle EA: OrderClose FAILED ticket=", ticket, " err=", GetLastError());
   return ok;
}

// +------------------------------------------------------------------+
void OpenTrade(int type, double candleClose, int tpPoints, string label, int weightPct)
{
   double entry = NormalizeDouble((type == OP_BUY) ? Ask : Bid, Digits);
   double sl = (type == OP_BUY)
               ? NormalizeDouble(candleClose - StopLossPoints * Point, Digits)
               : NormalizeDouble(candleClose + StopLossPoints * Point, Digits);
   double tp = 0;
   if(tpPoints > 0)
      tp = (type == OP_BUY)
           ? NormalizeDouble(candleClose + tpPoints * Point, Digits)
           : NormalizeDouble(candleClose - tpPoints * Point, Digits);

   double lots = GetLotSize(weightPct, StopLossPoints);
   int ticket = OrderSend(Symbol(), type, lots, entry, Slippage, 0, 0, label, MagicNumber, 0);
   if(ticket < 0)
   {
      Print("RangeCycle EA: OrderSend FAILED [", label, "] err=", GetLastError());
      return;
   }
   VirtualAdd(ticket, sl, tp, (type == OP_BUY) ? 1 : -1);
   Print("RangeCycle EA: Opened [", label, "] ticket=", ticket, " ", (type == OP_BUY ? "BUY" : "SELL"),
         " Lots=", DoubleToStr(lots, 2), " Weight=", weightPct, "% SL=", sl, " TP=", (tp > 0 ? DoubleToStr(tp, Digits) : "none"));
}

void OpenAll(int dir, double candleClose)
{
   int type = (dir == 1) ? OP_BUY : OP_SELL;
   if(Trade1Enabled) OpenTrade(type, candleClose, TP1, "T1", T1_Weight);
   if(Trade2Enabled) OpenTrade(type, candleClose, TP2, "T2", T2_Weight);
   if(Trade3Enabled) OpenTrade(type, candleClose, TP3, "T3", T3_Weight);
   if(Trade4Enabled) OpenTrade(type, candleClose, TP4, "T4", T4_Weight);

   T1_WasOpen         = true;
   BreakEvenTriggered = false;

   Print("RangeCycle EA: Opened ", (dir == 1 ? "BUY" : "SELL"), " x4 on RC(", RC_Period,
         ") flip | CandleClose=", candleClose, " | TotalRisk=", TotalRiskPercent, "%");
}

// +------------------------------------------------------------------+
void OnTick()
{
   if(Time[0] == lastBarTime) return;   // process once per new bar only
   lastBarTime = Time[0];

   double closePx = Close[1];
   int curDir  = GetRCDir(1);   // last fully closed bar
   int prevDir = GetRCDir(2);   // the one before that
   bool flipped = (curDir != 0 && prevDir != 0 && curDir != prevDir);

   int tickets[];
   int n = CollectOpenTickets(tickets);

   // 1. Virtual SL -- candle close only.
   for(int i = 0; i < n; i++)
   {
      int idx = VirtualFind(tickets[i]);
      if(idx < 0) continue;
      int dir = vDir[idx];
      double sl = vSL[idx];
      bool hit = (dir == 1 && closePx <= sl) || (dir == -1 && closePx >= sl);
      if(hit) CloseTicket(tickets[i]);
   }

   // 2. Break-even once T1 is gone.
   n = CollectOpenTickets(tickets);
   if(T1_WasOpen && !BreakEvenTriggered)
   {
      bool t1Exists = false;
      for(int i = 0; i < n; i++)
      {
         if(!OrderSelect(tickets[i], SELECT_BY_TICKET)) continue;
         if(OrderComment() == "T1") { t1Exists = true; break; }
      }
      if(!t1Exists)
      {
         for(int i = 0; i < n; i++)
         {
            if(!OrderSelect(tickets[i], SELECT_BY_TICKET)) continue;
            VirtualSetSL(tickets[i], OrderOpenPrice());
         }
         BreakEvenTriggered = true;
         T1_WasOpen = false;
      }
   }

   // 3. Virtual TP -- candle close only (T4 has none).
   n = CollectOpenTickets(tickets);
   for(int i = 0; i < n; i++)
   {
      int idx = VirtualFind(tickets[i]);
      if(idx < 0) continue;
      double tp = vTP[idx];
      if(tp <= 0) continue;
      int dir = vDir[idx];
      bool hit = (dir == 1 && closePx >= tp) || (dir == -1 && closePx <= tp);
      if(hit) CloseTicket(tickets[i]);
   }

   // 4. Shared reversal exit: RC(RC_Period) flipped against the open position.
   if(flipped)
   {
      n = CollectOpenTickets(tickets);
      for(int i = 0; i < n; i++)
      {
         int idx = VirtualFind(tickets[i]);
         if(idx < 0) continue;
         if(vDir[idx] != curDir) CloseTicket(tickets[i]);
      }
   }

   // Reset state once fully flat.
   n = CollectOpenTickets(tickets);
   if(n == 0)
   {
      BreakEvenTriggered = false;
      T1_WasOpen = false;
   }

   // 5. Entry: a flip just happened and we're flat.
   if(flipped && n == 0 && AllowNewEntries)
      OpenAll(curDir, closePx);
}
