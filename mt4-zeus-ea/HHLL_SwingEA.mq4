// +------------------------------------------------------------------+
// |   HHLL Swing EA                                                   |
// |   Standalone Strategy Tester EA testing ONE signal in isolation:  |
// |   swing-structure confirmation via the same fractal detection      |
// |   MarketStructureHHLL.mq4 draws on the chart. No RC96, no Jerk --   |
// |   just the swing signal plus one CCI gate (see ENTRY below).       |
// |                                                                  |
// |   ENTRY: the moment a swing low is confirmed as an HL (higher low |
// |   than the previous confirmed swing low) -> BUY, but ONLY if CCI   |
// |   is currently < CCI_MidLevel (UseCCIFilter). The moment a swing   |
// |   high is confirmed as an LH (lower high than the previous          |
// |   confirmed swing high) -> SELL, but only if CCI is currently >     |
// |   CCI_MidLevel. CCI is a GATE here, not a direction source -- the   |
// |   swing signal alone decides direction; CCI can only veto an open,  |
// |   never override it. Only when flat. Confirmation necessarily      |
// |   lags by SwingLookback bars, same as the indicator -- not a bug,   |
// |   inherent to this kind of swing detection. Keep SwingLookback      |
// |   matched to whatever you have MarketStructureHHLL set to if you   |
// |   want the EA's entries to line up with what you see drawn on the  |
// |   chart.                                                            |
// |                                                                  |
// |   EXIT: the live EA's default SL/TP setup, unchanged -- 80-pip SL, |
// |   80/160/240-pip TP ladder on T1-T3 (T4 uncapped runner),          |
// |   breakeven after T1, same 20/25/25/30 weights. Plus a shared      |
// |   stop-and-reverse exit: if a fresh opposite-direction swing       |
// |   signal (LH while long, HL while short) confirms while a batch    |
// |   is open, close everything and open the new direction            |
// |   immediately -- same convention RC_Flip_EA.mq4 uses.              |
// |                                                                  |
// |   Strategy-Tester-only: no restart-persistence (same precedent as  |
// |   RC_Flip_EA.mq4) -- OnInit() bootstraps the last confirmed swing   |
// |   high/low by scanning back through recent history once.          |
// +------------------------------------------------------------------+
#property strict

input double TotalRiskPercent   = 3.0;
input int    StopLossPoints     = 800;    // 80 pips -- same default as the live EA
input int    TP1                = 800;    // 80 pips
input int    TP2                = 1600;   // 160 pips
input int    TP3                = 2400;   // 240 pips
input int    TP4                = 0;      // runner, no TP
input bool   Trade1Enabled      = true;
input bool   Trade2Enabled      = true;
input bool   Trade3Enabled      = true;
input bool   Trade4Enabled      = true;
input int    T1_Weight          = 20;
input int    T2_Weight          = 25;
input int    T3_Weight          = 25;
input int    T4_Weight          = 30;
input int    SwingLookback      = 5;      // bars required on EACH side to confirm a swing -- match MarketStructureHHLL.mq4's own setting if you want the EA's entries to line up with the chart labels
input bool   UseCCIFilter       = true;   // Gate on top of the swing signal (not a direction source): an HL only opens a buy if CCI < CCI_MidLevel; an LH only opens a sell if CCI > CCI_MidLevel. Does NOT gate the reversal close -- a swing flip still closes the opposing side even if CCI disagrees, it just won't open the new side until CCI agrees too.
input int    CCI_Period         = 14;
input double CCI_MidLevel       = 50.0;
input bool   AllowNewEntries    = true;
input double MaxLotsPerTrade    = 50.0;
input int    Slippage           = 3;
input int    MagicNumber        = 960834; // distinct from every other EA in this project

datetime lastBarTime      = 0;
bool     BreakEvenTriggered = false;
bool     T1_WasOpen         = false;

double   lastSwingHigh = 0;
bool     haveLastHigh  = false;
double   lastSwingLow  = 0;
bool     haveLastLow   = false;

int    vTicket[];
double vSL[];
double vTP[];
int    vDir[];
int    vCount = 0;

// +------------------------------------------------------------------+
// Native MT4 built-in CCI -- no custom indicator file needed.
double GetCCI_Value(int shift)
{
   return iCCI(NULL, 0, CCI_Period, PRICE_TYPICAL, shift);
}

bool IsSwingHigh(int shift, int lookback)
{
   int bars = Bars;
   if(shift - lookback < 0 || shift + lookback >= bars) return false;
   for(int k = 1; k <= lookback; k++)
   {
      if(High[shift - k] >= High[shift]) return false;
      if(High[shift + k] >= High[shift]) return false;
   }
   return true;
}

bool IsSwingLow(int shift, int lookback)
{
   int bars = Bars;
   if(shift - lookback < 0 || shift + lookback >= bars) return false;
   for(int k = 1; k <= lookback; k++)
   {
      if(Low[shift - k] <= Low[shift]) return false;
      if(Low[shift + k] <= Low[shift]) return false;
   }
   return true;
}

// +------------------------------------------------------------------+
int OnInit()
{
   ArrayResize(vTicket, 0);
   ArrayResize(vSL, 0);
   ArrayResize(vTP, 0);
   ArrayResize(vDir, 0);
   vCount = 0;

   // Bootstrap the last confirmed swing high/low by scanning back through
   // recent history, same chronological (oldest-to-newest) logic
   // MarketStructureHHLL.mq4 uses, so this EA's classification lines up
   // with what the indicator shows on the chart.
   int bars = Bars;
   int bootstrapStart = MathMin(2000, bars - SwingLookback - 1);
   for(int s = bootstrapStart; s >= SwingLookback; s--)
   {
      if(IsSwingHigh(s, SwingLookback)) { lastSwingHigh = High[s]; haveLastHigh = true; }
      if(IsSwingLow(s, SwingLookback))  { lastSwingLow  = Low[s];  haveLastLow  = true; }
   }

   Print("=== HHLL Swing EA initialized | SwingLookback=", SwingLookback,
         " | UseCCIFilter=", UseCCIFilter, " CCI_MidLevel=", CCI_MidLevel,
         " | SL=", StopLossPoints, "pts TP1-3=", TP1, "/", TP2, "/", TP3, " T4=runner ===");
   return(INIT_SUCCEEDED);
}

void OnDeinit(const int reason) {}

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
      Print("HHLL Swing EA: Closed [", OrderComment(), "] ticket=", ticket, " profit=", DoubleToStr(OrderProfit(), 2));
      VirtualRemove(ticket);
   }
   else
      Print("HHLL Swing EA: OrderClose FAILED ticket=", ticket, " err=", GetLastError());
   return ok;
}

void CloseAllOpen()
{
   int tickets[];
   int n = CollectOpenTickets(tickets);
   for(int i = 0; i < n; i++)
      if(!CloseTicket(tickets[i])) break; // FIFO-safe: stop pass on failure, retried next tick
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
      Print("HHLL Swing EA: OrderSend FAILED [", label, "] err=", GetLastError());
      return;
   }
   VirtualAdd(ticket, sl, tp, (type == OP_BUY) ? 1 : -1);
   Print("HHLL Swing EA: Opened [", label, "] ticket=", ticket, " ", (type == OP_BUY ? "BUY" : "SELL"),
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

   Print("HHLL Swing EA: Opened ", (dir == 1 ? "BUY" : "SELL"), " x4 on swing signal | CandleClose=", candleClose);
}

// +------------------------------------------------------------------+
void OnTick()
{
   double closePx = Close[1];

   // 1. Virtual SL -- candle close only.
   int tickets[];
   int n = CollectOpenTickets(tickets);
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

   // Reset state once fully flat.
   n = CollectOpenTickets(tickets);
   if(n == 0)
   {
      BreakEvenTriggered = false;
      T1_WasOpen = false;
   }

   // 4. Swing detection -- once per new bar only.
   if(Time[0] == lastBarTime) return;
   lastBarTime = Time[0];

   int s = SwingLookback; // the bar that just became confirmable now that SwingLookback newer bricks exist
   bool newHL = false, newLH = false;

   if(IsSwingHigh(s, SwingLookback))
   {
      if(haveLastHigh && High[s] <= lastSwingHigh) newLH = true;
      lastSwingHigh = High[s];
      haveLastHigh = true;
   }
   if(IsSwingLow(s, SwingLookback))
   {
      if(haveLastLow && Low[s] > lastSwingLow) newHL = true;
      lastSwingLow = Low[s];
      haveLastLow = true;
   }

   if(!AllowNewEntries) return;

   double cciNow = GetCCI_Value(1);
   bool cciAllowsBuy  = !UseCCIFilter || cciNow < CCI_MidLevel;
   bool cciAllowsSell = !UseCCIFilter || cciNow > CCI_MidLevel;

   // Shared reversal exit + entry, LH (sell signal) first, then HL (buy signal).
   // CCI gates the OPEN only -- a swing flip still closes the opposing
   // side even if CCI disagrees; it just won't open the new side until
   // CCI agrees too (the account can sit flat waiting for that).
   if(newLH)
   {
      n = CollectOpenTickets(tickets);
      if(n > 0)
      {
         if(!OrderSelect(tickets[0], SELECT_BY_TICKET)) return;
         if(OrderType() == OP_BUY) CloseAllOpen(); // reverse out of a long
      }
      n = CollectOpenTickets(tickets);
      if(n == 0 && cciAllowsSell) OpenAll(-1, closePx);
   }

   if(newHL)
   {
      n = CollectOpenTickets(tickets);
      if(n > 0)
      {
         if(!OrderSelect(tickets[0], SELECT_BY_TICKET)) return;
         if(OrderType() == OP_SELL) CloseAllOpen(); // reverse out of a short
      }
      n = CollectOpenTickets(tickets);
      if(n == 0 && cciAllowsBuy) OpenAll(1, closePx);
   }
}
