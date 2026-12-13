// +------------------------------------------------------------------+
// |   Zeus AI -- STRATEGY TESTER SIMULATION BUILD                    |
// |   Current live strategy: RC(6)+RC(96)+Jerk(inverted) triple-      |
// |   agreement entry, RC(6)+Jerk exit, 4-brick SL/TP, 4-trade split. |
// |                                                                  |
// |   NOT FOR LIVE TRADING. This is a separate, simplified copy of   |
// |   ZeusAI.mq4 built specifically to run in MT4 Strategy Tester    |
// |   with one change to make the simulation more realistic:         |
// |                                                                  |
// |   SL and TP are now checked on EVERY TICK against live Bid/Ask,  |
// |   and close the instant price actually touches the level --     |
// |   not just once per closed brick. The live EA only re-checks     |
// |   SL/TP at candle (brick) close, and even then its real trigger  |
// |   (once the chart has "settled") is a WEIGHTED BRICK COUNT, not  |
// |   a price level at all -- see CheckVirtualSL()/CheckVirtualTP()  |
// |   in ZeusAI.mq4. Neither of those is what "close on price touch" |
// |   means, so this build uses a single, explicit fixed-price       |
// |   SL/TP model instead (the same model the Python backtests in    |
// |   this project have used all along), checked every tick.         |
// |                                                                  |
// |   Entries and the discretionary RC(6)+Jerk reversal exit are     |
// |   UNCHANGED -- still evaluated once per closed brick, because    |
// |   RC/Jerk/brick direction are only meaningful once a brick has   |
// |   actually finished forming. Only the SL/TP touch is now         |
// |   tick-level.                                                    |
// |                                                                  |
// |   Also stripped out, since none of it applies to a single        |
// |   continuous Tester run: GlobalVariable/file state persistence   |
// |   (restart recovery), the startup lockout, the Renko-reset       |
// |   manual-unlock handshake, manual-close detection and the        |
// |   Jerk-flip re-entry wait, the weekend-close gate, the trade      |
// |   logger, and the (currently OFF) Zeus AI DQN sizing model.      |
// |   If you need any of that back for a live-forward test, use      |
// |   the real ZeusAI.mq4 instead.                                   |
// +------------------------------------------------------------------+
#property strict

// --- Entry / exit signal inputs (match the live EA's current settings) ---
input int    RC_Period             = 6;     // Primary RC period -- entry dual-agreement with Jerk, AND the exit flip.
input bool   UseJerkFilter         = true;  // Require Jerk to AGREE with RC(RC_Period) (Jerk<0=buy, Jerk>0=sell -- inverted/mean-reversion sign).
input string Jerk_IndicatorName    = "Jerk Indicator";
input int    Jerk_PolarityCriterion = 0;
input int    Jerk_PriceData         = 1;
input int    Jerk_LPD_Period        = 5;
input int    Jerk_Buffer            = 5;
input double Jerk_ClampMax          = 25.0;
input bool   UseRC96Filter         = true;  // Entry-only gate: RC(RC_SecondaryPeriod) must also agree with the RC(RC_Period)+Jerk direction.
input int    RC_SecondaryPeriod    = 96;
input bool   AllowNewEntries       = true;

// --- SL / TP (now literal price-touch triggers, checked every tick) ---
input double TotalRiskPercent      = 3.0;
input int    StopLossPoints        = 800;   // 80 pips = 4 bricks
input int    TP1                   = 800;   // 4 bricks
input int    TP2                   = 1600;  // 8 bricks
input int    TP3                   = 2400;  // 12 bricks
input int    TP4                   = 0;     // 0 = no TP, runner
input bool   Trade1Enabled         = true;
input bool   Trade2Enabled         = true;
input bool   Trade3Enabled         = true;
input bool   Trade4Enabled         = true;
input int    T1_Weight             = 20;
input int    T2_Weight             = 25;
input int    T3_Weight             = 25;
input int    T4_Weight             = 30;
input double MaxLotsPerTrade       = 50.0;
input int    MagicNumber           = 112233;
input int    Slippage              = 3;

// --- Virtual (in-memory only -- no restart to survive in Tester) SL/TP/BE state ---
#define MAX_TRADES 10
int    vTicket[MAX_TRADES];
double vSL[MAX_TRADES];
double vTP[MAX_TRADES];
double vBEPrice[MAX_TRADES];
int    vCount = 0;

datetime lastBarTime      = 0;
bool     BreakEvenTriggered = false;
bool     T1_WasOpen         = false;

int OnInit()
{
   // Short warmup retry so a Tester "every tick" run doesn't miss the
   // very first bars if the RC/Jerk indicators need a moment to compute.
   for(int w = 0; w < 50; w++)
   {
      double rcWarm = iCustom(NULL, 0, "Range Cycle Indicator", 0, 0, RC_Period, 1, 1);
      if(rcWarm != EMPTY_VALUE) break;
      Sleep(50);
   }
   Print("=== ZEUS AI STRATEGY TESTER BUILD | RC(6)+RC(96)+Jerk(inverted), tick-level SL/TP ===");
   return(INIT_SUCCEEDED);
}

void OnDeinit(const int reason) {}

bool IsNewBar()
{
   if(Time[0] != lastBarTime)
   {
      lastBarTime = Time[0];
      return true;
   }
   return false;
}

// +------------------------------------------------------------------+
// RC / Jerk readers -- identical logic to ZeusAI.mq4
// +------------------------------------------------------------------+
double GetRC_Value()
{
   double blue   = iCustom(NULL, 0, "Range Cycle Indicator", 0, 0, RC_Period, 1, 1);
   double maroon = iCustom(NULL, 0, "Range Cycle Indicator", 0, 0, RC_Period, 2, 1);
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

double GetRC_Value_ForPeriod(int period)
{
   double blue   = iCustom(NULL, 0, "Range Cycle Indicator", 0, 0, period, 1, 1);
   double maroon = iCustom(NULL, 0, "Range Cycle Indicator", 0, 0, period, 2, 1);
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

bool RC96_AgreesWithDirection(int dir)
{
   if(dir == 0) return false;
   double rc96 = GetRC_Value_ForPeriod(RC_SecondaryPeriod);
   int rc96Dir = (rc96 > 0) ? 1 : (rc96 < 0) ? -1 : 0;
   return (rc96Dir == dir);
}

int ClosedBrickDir()
{
   double o = Open[1];
   double c = Close[1];
   if(c > o) return  1;
   if(c < o) return -1;
   return 0;
}

double GetJerk_Value(int shift)
{
   double raw = iCustom(NULL, 0, Jerk_IndicatorName,
                         Jerk_PolarityCriterion, Jerk_PriceData, Jerk_LPD_Period,
                         Jerk_Buffer, shift);
   if(raw == EMPTY_VALUE) return EMPTY_VALUE;
   return MathMax(-Jerk_ClampMax, MathMin(Jerk_ClampMax, raw));
}

int Jerk_Dir(double jerk)
{
   if(jerk == EMPTY_VALUE) return 0;
   if(jerk <  0) return  1; // Jerk below zero -> buy side (inverted/mean-reversion read)
   if(jerk >  0) return -1; // Jerk above zero -> sell side
   return 0;
}

// +------------------------------------------------------------------+
// Position sizing -- same formula as ZeusAI.mq4's GetLotSize()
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
// Virtual SL/TP/BE storage -- plain in-memory arrays, ticket-indexed
// +------------------------------------------------------------------+
int VFind(int ticket)
{
   for(int i = 0; i < vCount; i++)
      if(vTicket[i] == ticket) return i;
   return -1;
}

void VirtualStore(int ticket, double sl, double tp, double bePrice)
{
   int idx = VFind(ticket);
   if(idx < 0)
   {
      if(vCount >= MAX_TRADES) return;
      idx = vCount++;
   }
   vTicket[idx]  = ticket;
   vSL[idx]      = sl;
   vTP[idx]      = tp;
   vBEPrice[idx] = bePrice;
}

double VirtualGetSL(int ticket)      { int i = VFind(ticket); return (i < 0) ? 0 : vSL[i]; }
double VirtualGetTP(int ticket)      { int i = VFind(ticket); return (i < 0) ? 0 : vTP[i]; }
double VirtualGetBEPrice(int ticket) { int i = VFind(ticket); return (i < 0) ? 0 : vBEPrice[i]; }

void VirtualUpdateSL(int ticket, double newSL)
{
   int i = VFind(ticket);
   if(i >= 0) vSL[i] = newSL;
}

void VirtualRemove(int ticket)
{
   int i = VFind(ticket);
   if(i < 0) return;
   for(int k = i; k < vCount - 1; k++)
   {
      vTicket[k] = vTicket[k + 1];
      vSL[k]     = vSL[k + 1];
      vTP[k]     = vTP[k + 1];
      vBEPrice[k] = vBEPrice[k + 1];
   }
   vCount--;
}

// +------------------------------------------------------------------+
// Trade opening -- identical shape to ZeusAI.mq4's OpenTrade/OpenAll,
// minus the brick-count fields (vsl/vtp here ARE the real triggers).
// +------------------------------------------------------------------+
void OpenTrade(int type, double entry, double candleClose,
               int tpPoints, string label, int weightPct, int slPoints)
{
   double sl = (type == OP_BUY)
               ? NormalizeDouble(candleClose - slPoints * Point, Digits)
               : NormalizeDouble(candleClose + slPoints * Point, Digits);

   double tp = 0;
   if(tpPoints > 0)
   {
      tp = (type == OP_BUY)
           ? NormalizeDouble(candleClose + tpPoints * Point, Digits)
           : NormalizeDouble(candleClose - tpPoints * Point, Digits);
   }

   double lots   = GetLotSize(weightPct, slPoints);
   int    ticket = OrderSend(Symbol(), type, lots, entry, Slippage, 0, 0, label, MagicNumber, 0);
   if(ticket < 0)
   {
      Print("OrderSend FAILED [", label, "] err=", GetLastError());
      return;
   }
   VirtualStore(ticket, sl, tp, candleClose);
   Print("EA: Opened [", label, "] ticket=", ticket, " Lots=", DoubleToStr(lots, 2),
         " SL=", DoubleToStr(sl, Digits), " TP=", (tp > 0 ? DoubleToStr(tp, Digits) : "none (runner)"));
}

void OpenAll(int type, int slPoints, int &tpPoints[])
{
   double entry       = NormalizeDouble((type == OP_BUY) ? Ask : Bid, Digits);
   double candleClose = NormalizeDouble(Close[1], Digits);

   if(Trade1Enabled) OpenTrade(type, entry, candleClose, tpPoints[0], "T1", T1_Weight, slPoints);
   if(Trade2Enabled) OpenTrade(type, entry, candleClose, tpPoints[1], "T2", T2_Weight, slPoints);
   if(Trade3Enabled) OpenTrade(type, entry, candleClose, tpPoints[2], "T3", T3_Weight, slPoints);
   if(Trade4Enabled) OpenTrade(type, entry, candleClose, tpPoints[3], "T4", T4_Weight, slPoints);

   T1_WasOpen         = true;
   BreakEvenTriggered = false;
   Print("EA: Opened ", (type == OP_BUY) ? "BUY" : "SELL", " x4 | Entry=", entry, " | CandleClose=", candleClose);
}

int CountTrades()
{
   int n = 0;
   for(int i = 0; i < OrdersTotal(); i++)
      if(OrderSelect(i, SELECT_BY_POS, MODE_TRADES))
         if(OrderMagicNumber() == MagicNumber && OrderSymbol() == Symbol())
            n++;
   return n;
}

bool ExistsT1()
{
   for(int i = 0; i < OrdersTotal(); i++)
      if(OrderSelect(i, SELECT_BY_POS, MODE_TRADES))
         if(OrderMagicNumber() == MagicNumber && OrderSymbol() == Symbol())
            if(OrderComment() == "T1") return true;
   return false;
}

// +------------------------------------------------------------------+
// CheckVirtualSLTP -- THE CHANGE REQUESTED. Runs on EVERY TICK (called
// unconditionally from OnTick(), not gated behind IsNewBar()), and
// closes the instant live Bid/Ask actually touches/crosses the fixed
// SL or TP price level -- a real intrabar touch, not a once-per-brick
// check against Close[1].
// +------------------------------------------------------------------+
void CheckVirtualSLTP()
{
   int qTickets[MAX_TRADES];
   int qCount = 0;

   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      if(!OrderSelect(i, SELECT_BY_POS, MODE_TRADES)) continue;
      if(OrderMagicNumber() != MagicNumber || OrderSymbol() != Symbol()) continue;

      int    ticket = OrderTicket();
      double sl     = VirtualGetSL(ticket);
      double tp     = VirtualGetTP(ticket);
      bool   hit    = false;

      if(OrderType() == OP_BUY)
      {
         if(sl != 0 && Bid <= sl) hit = true;
         if(tp != 0 && Bid >= tp) hit = true;
      }
      else // OP_SELL
      {
         if(sl != 0 && Ask >= sl) hit = true;
         if(tp != 0 && Ask <= tp) hit = true;
      }

      if(hit && qCount < MAX_TRADES)
         qTickets[qCount++] = ticket;
   }

   // FIFO-safe close order (ascending ticket), same pattern as ZeusAI.mq4
   for(int a = 1; a < qCount; a++)
   {
      int keyT = qTickets[a];
      int b = a - 1;
      while(b >= 0 && qTickets[b] > keyT) { qTickets[b + 1] = qTickets[b]; b--; }
      qTickets[b + 1] = keyT;
   }

   for(int q = 0; q < qCount; q++)
   {
      int t = qTickets[q];
      if(!OrderSelect(t, SELECT_BY_TICKET, MODE_TRADES)) continue;
      bool   wasBuy = (OrderType() == OP_BUY);
      double cp     = wasBuy ? Bid : Ask;
      if(OrderClose(t, OrderLots(), cp, Slippage))
      {
         Print("EA: SL/TP touch closed ticket=", t, " price=", DoubleToStr(cp, Digits));
         VirtualRemove(t);
      }
      else
      {
         Print("EA: SL/TP close FAILED ticket=", t, " err=", GetLastError());
         break;
      }
   }

   if(CountTrades() == 0)
   {
      BreakEvenTriggered = false;
      T1_WasOpen         = false;
   }
}

void MoveAllToBE()
{
   for(int i = 0; i < OrdersTotal(); i++)
   {
      if(!OrderSelect(i, SELECT_BY_POS, MODE_TRADES)) continue;
      if(OrderMagicNumber() != MagicNumber || OrderSymbol() != Symbol()) continue;

      int    ticket  = OrderTicket();
      double bePrice = VirtualGetBEPrice(ticket);
      double curSL   = VirtualGetSL(ticket);

      if(OrderType() == OP_BUY  && curSL < bePrice)  VirtualUpdateSL(ticket, bePrice);
      if(OrderType() == OP_SELL && (curSL > bePrice || curSL == 0)) VirtualUpdateSL(ticket, bePrice);
   }
}

void CheckBreakEven()
{
   if(BreakEvenTriggered || !T1_WasOpen) return;
   if(!ExistsT1())
   {
      MoveAllToBE();
      BreakEvenTriggered = true;
      T1_WasOpen         = false;
   }
}

// +------------------------------------------------------------------+
void OnTick()
{
   if(!IsTradeAllowed()) return;

   // SL/TP touch check -- EVERY tick, unconditionally. This is the
   // requested change: no waiting for the brick to close.
   CheckVirtualSLTP();

   bool newBar = IsNewBar();
   if(!newBar) return;

   // --- Everything below here is still brick-close-gated, same as the
   // live EA -- entries and the RC+Jerk reversal exit need a confirmed,
   // finished brick's direction, not a still-forming one. ---

   CheckBreakEven();

   if(CountTrades() == 0)
   {
      BreakEvenTriggered = false;
      T1_WasOpen         = false;
   }

   // --- RC EXIT: RC(RC_Period) AND Jerk BOTH flip against the open
   // direction, brick-confirmed. RC(96) is NOT part of the exit. ---
   if(CountTrades() > 0)
   {
      double rcExit     = GetRC_Value();
      double jerkExit   = GetJerk_Value(1);
      int    jerkExitDir = Jerk_Dir(jerkExit);
      int    brickDir    = ClosedBrickDir();

      int qTickets[MAX_TRADES];
      int qCount = 0;
      for(int i = OrdersTotal() - 1; i >= 0; i--)
      {
         if(!OrderSelect(i, SELECT_BY_POS, MODE_TRADES)) continue;
         if(OrderMagicNumber() != MagicNumber || OrderSymbol() != Symbol()) continue;

         bool flip = (OrderType()==OP_BUY  && rcExit < 0 && jerkExitDir == -1) ||
                     (OrderType()==OP_SELL && rcExit > 0 && jerkExitDir ==  1);
         if(!flip) continue;
         if(OrderType()==OP_BUY  && brickDir != -1) continue;
         if(OrderType()==OP_SELL && brickDir !=  1) continue;

         if(qCount < MAX_TRADES) qTickets[qCount++] = OrderTicket();
      }

      for(int a = 1; a < qCount; a++)
      {
         int keyT = qTickets[a];
         int b = a - 1;
         while(b >= 0 && qTickets[b] > keyT) { qTickets[b + 1] = qTickets[b]; b--; }
         qTickets[b + 1] = keyT;
      }

      for(int q = 0; q < qCount; q++)
      {
         int t = qTickets[q];
         if(!OrderSelect(t, SELECT_BY_TICKET, MODE_TRADES)) continue;
         bool   wasBuy = (OrderType() == OP_BUY);
         double cp     = wasBuy ? Bid : Ask;
         if(OrderClose(t, OrderLots(), cp, Slippage))
         {
            Print("EA: RC exit closed ticket=", t, " rc=", DoubleToStr(rcExit, 3));
            VirtualRemove(t);
         }
         else
         {
            Print("EA: RC exit FAILED ticket=", t, " err=", GetLastError());
            break;
         }
      }
      if(CountTrades() == 0)
      {
         BreakEvenTriggered = false;
         T1_WasOpen         = false;
      }
   }

   // --- ENTRY CHECK: RC(RC_Period) AND Jerk must BOTH agree (inverted/
   // mean-reversion sign), then RC(RC_SecondaryPeriod) must also agree,
   // brick-confirmed. ---
   if(AllowNewEntries && CountTrades() == 0)
   {
      double rcEntry   = GetRC_Value();
      int    rcDir     = (rcEntry > 0) ? 1 : (rcEntry < 0) ? -1 : 0;
      double jerkEntry = GetJerk_Value(1);
      int    jerkDir   = UseJerkFilter ? Jerk_Dir(jerkEntry) : rcDir;
      int    brickDir  = ClosedBrickDir();

      int entryDir = 0;
      if(rcDir < 0 && jerkDir < 0) entryDir = -1;
      else if(rcDir > 0 && jerkDir > 0) entryDir = 1;

      bool rc96OK = UseRC96Filter ? RC96_AgreesWithDirection(entryDir) : true;
      bool dirOK   = (entryDir != 0);
      bool brickOK = (brickDir == entryDir);

      if(dirOK && brickOK && rc96OK)
      {
         int tpArrFixed[4];
         tpArrFixed[0] = TP1; tpArrFixed[1] = TP2; tpArrFixed[2] = TP3; tpArrFixed[3] = TP4;
         if(entryDir > 0) OpenAll(OP_BUY,  StopLossPoints, tpArrFixed);
         else              OpenAll(OP_SELL, StopLossPoints, tpArrFixed);
      }
   }
}
// +------------------------------------------------------------------+
