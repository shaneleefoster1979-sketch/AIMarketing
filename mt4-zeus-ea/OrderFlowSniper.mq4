// +------------------------------------------------------------------+
// |   OrderFlowSniper                                                 |
// |   Composite order-flow-style signal for Renko brick charts.       |
// |                                                                  |
// |   HONEST LIMITATION (read before trusting this): forex in MT4    |
// |   has no real order-flow data -- no DOM, no footprint, no real    |
// |   aggressor-side (bid-hit vs offer-lift) volume, unlike a real     |
// |   exchange-connected platform (e.g. ATAS on CME futures via        |
// |   Rithmic). The ONLY volume data MT4 gives you for forex is TICK   |
// |   VOLUME -- how many price changes occurred while a brick formed.  |
// |   Everything below is built from that one proxy. It is a          |
// |   reasonable, honestly-approximated signal, not real order flow.  |
// |                                                                  |
// |   Built specifically for Renko bricks, where "effort per brick"    |
// |   is actually MORE meaningful than on a time chart: since every    |
// |   brick covers the exact same fixed price distance, whatever it    |
// |   took to form it (ticks, or time) is directly comparable brick    |
// |   to brick -- no need to normalize for different candle sizes.     |
// |                                                                  |
// |   TWO DATA MODES, auto-detected per chart (HasRealVolume()):       |
// |   - LIVE chart (real tick volume present): effort = this brick's   |
// |     tick volume vs. the recent average. Higher = more activity.    |
// |   - OFFLINE/historical chart (built from the real Renko dump --    |
// |     Renko_OHLC_HistoryDump.mq4 never recorded tick volume, so      |
// |     Volume[] is always 0 here, not a bug): effort = how FAST this  |
// |     brick formed vs. the recent average time-per-brick. A brick    |
// |     that completed quickly represents a fast, decisive move; one   |
// |     that took a long time represents a struggle to cover that      |
// |     same fixed distance -- the same "effort" concept, measured in  |
// |     time instead of ticks.                                        |
// |                                                                  |
// |   THREE COMPONENTS, combined into two signal types:               |
// |                                                                  |
// |   1. PRESSURE: this brick's effort vs. the recent average          |
// |      (VolumeLookback bricks). A brick with effort well above       |
// |      average took unusual work to form -- either a genuine         |
// |      surge in its own direction, or a fight at that level that     |
// |      eventually resolved.                                          |
// |                                                                  |
// |   2. CUMULATIVE DELTA/SPEED (approximated): each brick's effort,    |
// |      signed by its own direction (+ for a bullish brick, - for     |
// |      bearish), summed over DeltaLookback bricks -- a rough proxy   |
// |      for whether recent net flow favors buyers or sellers. This    |
// |      is the weakest approximation here either way: it assumes a   |
// |      brick's own direction tells you which side was aggressive,    |
// |      which isn't always true, but it's the best signal available   |
// |      without real bid/ask-tagged ticks.                            |
// |                                                                  |
// |   3. ABSORPTION: a brick with unusually HIGH effort immediately    |
// |      followed by a brick that REVERSES instead of continuing --    |
// |      all that work failed to keep pushing price the same way, a    |
// |      classic exhaustion signature.                                 |
// |                                                                  |
// |   SIGNALS:                                                        |
// |   - MOMENTUM SNIPER (continuation): pressure surge in a brick's    |
// |     own direction, confirmed by cumulative delta/speed agreeing    |
// |     with that same direction. Drawn as an arrow in the brick's     |
// |     own direction color.                                           |
// |   - REVERSAL SNIPER (absorption/exhaustion): an absorption-level    |
// |     effort brick whose very next brick reverses. Drawn one brick   |
// |     late (confirmed only once the reversal brick has closed),      |
// |     same confirmation convention used throughout this project's    |
// |     EA exits.                                                      |
// +------------------------------------------------------------------+
#property copyright "OrderFlowSniper"
#property strict
#property indicator_chart_window
#property indicator_buffers 0

input int    VolumeLookback       = 50;    // bricks, baseline average volume window
input double PressureThreshold    = 1.5;   // brick volume must be >= this x the average to count as a momentum surge
input int    DeltaLookback        = 20;    // bricks, cumulative delta window
input double AbsorptionThreshold  = 2.2;   // brick volume multiple that counts as absorption-level effort

input bool   ShowPsychLevels      = true;
input double PsychLevelStep       = 0.50;  // round-number spacing (e.g. 0.50 = every 50 pips on a 3-digit JPY pair)
input color  PsychLevelColor      = clrGray;

input bool   ShowDashboard        = true;
input color  MomentumBuyColor     = clrLime;
input color  MomentumSellColor    = clrRed;
input color  ReversalColor        = clrOrange;
input int    ArrowSize            = 2;
input int    LookbackBars         = 3000;  // how many bricks back to scan/draw signals for

#define OBJ_PREFIX "OFS_"

int OnInit()
{
   return(INIT_SUCCEEDED);
}

void OnDeinit(const int reason)
{
   ObjectsDeleteAll(0, OBJ_PREFIX);
}

// Real tick volume is only meaningful on a LIVE chart. The offline
// historical Renko chart's Volume[] is always 0 (the source dump never
// recorded it) -- sampling a recent window once per new bar is enough
// to tell which situation we're in without re-scanning everything.
bool HasRealVolume(int bars)
{
   int sample = MathMin(VolumeLookback, bars - 1);
   for(int k = 1; k <= sample; k++)
      if(Volume[k] > 0) return true;
   return false;
}

// This brick's own "effort": tick volume (live chart) or the recent
// average brick-formation time divided by THIS brick's own formation
// time (offline chart) -- a brick that formed faster than average
// scores HIGHER here, same "more pressure = bigger number" convention
// either way.
double BrickEffort(int i, int bars, bool realVolume)
{
   if(realVolume) return (double)Volume[i];
   if(i + 1 >= bars) return 0;
   int duration = (int)(Time[i] - Time[i + 1]);
   if(duration <= 0) duration = 1;
   return 1.0 / duration;
}

double AvgEffort(int i, int bars, bool realVolume)
{
   if(i + VolumeLookback >= bars) return 0;
   double sum = 0;
   for(int k = i + 1; k <= i + VolumeLookback; k++)
      sum += BrickEffort(k, bars, realVolume);
   return sum / VolumeLookback;
}

double CumulativeDelta(int i, int bars, bool realVolume)
{
   if(i + DeltaLookback >= bars) return 0;
   double sum = 0;
   for(int k = i; k < i + DeltaLookback; k++)
   {
      int dir = (Close[k] > Open[k]) ? 1 : -1;
      sum += dir * BrickEffort(k, bars, realVolume);
   }
   return sum;
}

void DrawMomentumArrow(int i, int dir)
{
   string name = OBJ_PREFIX + "Mom_" + TimeToStr(Time[i], TIME_DATE|TIME_SECONDS);
   if(ObjectFind(0, name) >= 0) return;
   int    code  = (dir == 1) ? 233 : 234;   // wingdings up/down arrow
   double price = (dir == 1) ? Low[i] - 10 * Point : High[i] + 10 * Point;
   color  clr   = (dir == 1) ? MomentumBuyColor : MomentumSellColor;
   ObjectCreate(0, name, OBJ_ARROW, 0, Time[i], price);
   ObjectSetInteger(0, name, OBJPROP_ARROWCODE, code);
   ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
   ObjectSetInteger(0, name, OBJPROP_WIDTH, ArrowSize);
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
   ObjectSetString(0, name, OBJPROP_TOOLTIP, "Momentum Sniper " + (dir == 1 ? "BUY" : "SELL"));
}

void DrawReversalMarker(int i, int newDir)
{
   string name = OBJ_PREFIX + "Rev_" + TimeToStr(Time[i], TIME_DATE|TIME_SECONDS);
   if(ObjectFind(0, name) >= 0) return;
   double price = (newDir == 1) ? Low[i] - 20 * Point : High[i] + 20 * Point;
   ObjectCreate(0, name, OBJ_ARROW, 0, Time[i], price);
   ObjectSetInteger(0, name, OBJPROP_ARROWCODE, 108); // diamond
   ObjectSetInteger(0, name, OBJPROP_COLOR, ReversalColor);
   ObjectSetInteger(0, name, OBJPROP_WIDTH, ArrowSize);
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
   ObjectSetString(0, name, OBJPROP_TOOLTIP, "Reversal Sniper (absorption) -> " + (newDir == 1 ? "BUY" : "SELL"));
}

void DrawPsychLevels()
{
   if(!ShowPsychLevels) return;
   // Scoped to the chart's VISIBLE range only -- not the whole loaded
   // history -- otherwise a wide-range symbol like USDJPY stacks dozens
   // of lines across years of price, which just looks like clutter.
   // Old levels are cleared and redrawn every call so scrolling/zooming
   // never accumulates stale lines from a previously-visible range.
   ObjectsDeleteAll(0, OBJ_PREFIX + "Psych_");
   int firstVisible = (int)ChartGetInteger(0, CHART_FIRST_VISIBLE_BAR);
   int visibleCount  = (int)ChartGetInteger(0, CHART_WIDTH_IN_BARS);
   int startBar = MathMin(firstVisible, Bars - 1);
   int endBar   = MathMax(0, firstVisible - visibleCount);

   double hi = -1, lo = -1;
   for(int i = startBar; i >= endBar; i--)
   {
      if(High[i] > hi) hi = High[i];
      if(lo < 0 || Low[i] < lo) lo = Low[i];
   }
   if(hi < 0 || lo < 0) return;
   double level = MathFloor(lo / PsychLevelStep) * PsychLevelStep;
   while(level <= hi)
   {
      string name = OBJ_PREFIX + "Psych_" + DoubleToStr(level, Digits);
      if(ObjectFind(0, name) < 0)
      {
         ObjectCreate(0, name, OBJ_HLINE, 0, 0, level);
         ObjectSetInteger(0, name, OBJPROP_COLOR, PsychLevelColor);
         ObjectSetInteger(0, name, OBJPROP_STYLE, STYLE_DOT);
         ObjectSetInteger(0, name, OBJPROP_WIDTH, 1);
         ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
         ObjectSetInteger(0, name, OBJPROP_BACK, true);
      }
      level += PsychLevelStep;
   }
}

void UpdateDashboard(double pressureNow, double deltaNow, int dirNow, bool realVolume)
{
   if(!ShowDashboard) return;
   string name = OBJ_PREFIX + "Dash";
   string txt = "OrderFlowSniper (approx, " + (realVolume ? "tick-volume" : "brick-duration") + " based)\n" +
                "Last brick pressure: " + DoubleToStr(pressureNow, 2) + "x avg\n" +
                "Cumulative delta ("+ IntegerToString(DeltaLookback) +" bricks): " + DoubleToStr(deltaNow, realVolume ? 0 : 4) +
                (deltaNow > 0 ? " (buy-leaning)" : (deltaNow < 0 ? " (sell-leaning)" : "")) + "\n" +
                "Last brick direction: " + (dirNow == 1 ? "UP" : "DOWN");
   if(ObjectFind(0, name) < 0)
   {
      ObjectCreate(0, name, OBJ_LABEL, 0, 0, 0);
      ObjectSetInteger(0, name, OBJPROP_CORNER, CORNER_LEFT_UPPER);
      ObjectSetInteger(0, name, OBJPROP_XDISTANCE, 10);
      ObjectSetInteger(0, name, OBJPROP_YDISTANCE, 20);
      ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, name, OBJPROP_COLOR, clrWhite);
      ObjectSetInteger(0, name, OBJPROP_FONTSIZE, 9);
   }
   ObjectSetString(0, name, OBJPROP_TEXT, txt);
}

int OnCalculate(const int rates_total,
                 const int prev_calculated,
                 const datetime &time[],
                 const double &open[],
                 const double &high[],
                 const double &low[],
                 const double &close[],
                 const long &tick_volume[],
                 const long &volume[],
                 const int &spread[])
{
   static datetime lastBarTime = 0;
   if(Time[0] == lastBarTime) return(rates_total);
   lastBarTime = Time[0];

   int bars = Bars;
   bool realVolume = HasRealVolume(bars);
   int scanTo = MathMin(LookbackBars, bars - DeltaLookback - 2);
   if(scanTo < 1) return(rates_total);

   for(int i = scanTo; i >= 1; i--)
   {
      int dir = (Close[i] > Open[i]) ? 1 : -1;
      double avgEffort = AvgEffort(i, bars, realVolume);
      if(avgEffort <= 0) continue;
      double pressure = BrickEffort(i, bars, realVolume) / avgEffort;
      double delta = CumulativeDelta(i, bars, realVolume);

      // Momentum Sniper: a pressure surge in this brick's own direction,
      // confirmed by cumulative delta agreeing with that direction.
      if(pressure >= PressureThreshold && delta * dir > 0)
         DrawMomentumArrow(i, dir);

      // Reversal Sniper: THIS brick was absorption-level effort, and the
      // VERY NEXT brick (i-1, chronologically after i) reversed instead
      // of continuing -- confirmed one brick late, same convention as
      // every other reversal check in this project.
      if(pressure >= AbsorptionThreshold && i - 1 >= 0)
      {
         int nextDir = (Close[i - 1] > Open[i - 1]) ? 1 : -1;
         if(nextDir == -dir)
            DrawReversalMarker(i - 1, nextDir);
      }
   }

   DrawPsychLevels();

   double lastAvgEffort = AvgEffort(1, bars, realVolume);
   double lastPressure = (lastAvgEffort > 0) ? BrickEffort(1, bars, realVolume) / lastAvgEffort : 0;
   double lastDelta = CumulativeDelta(1, bars, realVolume);
   int    lastDir = (Close[1] > Open[1]) ? 1 : -1;
   UpdateDashboard(lastPressure, lastDelta, lastDir, realVolume);

   return(rates_total);
}
