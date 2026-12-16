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
// |   Built specifically for Renko bricks, where tick volume per      |
// |   brick is actually MORE meaningful than on a time chart: since    |
// |   every brick covers the exact same fixed price distance, tick     |
// |   volume becomes a clean "how much effort/activity did it take     |
// |   to move this same distance" measure -- no need to normalize      |
// |   for different candle sizes the way you would on a time chart.    |
// |                                                                  |
// |   THREE COMPONENTS, combined into two signal types:               |
// |                                                                  |
// |   1. PRESSURE: this brick's tick volume vs. the recent average     |
// |      (VolumeLookback bricks). A brick with volume well above       |
// |      average took unusual effort to form -- either a genuine       |
// |      surge of activity in its own direction, or a fight at that    |
// |      level that eventually resolved.                               |
// |                                                                  |
// |   2. CUMULATIVE DELTA (approximated): each brick's tick volume,     |
// |      signed by its own direction (+volume for a bullish brick,     |
// |      -volume for bearish), summed over DeltaLookback bricks --      |
// |      a rough proxy for whether recent net flow favors buyers or    |
// |      sellers. This is the weakest approximation here: it assumes   |
// |      a brick's own direction tells you which side was aggressive,  |
// |      which isn't always true, but it's the best signal available   |
// |      without real bid/ask-tagged ticks.                            |
// |                                                                  |
// |   3. ABSORPTION: a brick with unusually HIGH volume (effort)        |
// |      immediately followed by a brick that REVERSES instead of      |
// |      continuing -- all that activity failed to keep pushing price   |
// |      the same way, a classic exhaustion signature.                 |
// |                                                                  |
// |   SIGNALS:                                                        |
// |   - MOMENTUM SNIPER (continuation): pressure surge in a brick's    |
// |     own direction, confirmed by cumulative delta agreeing with     |
// |     that same direction. Drawn as an arrow in the brick's own      |
// |     direction color.                                               |
// |   - REVERSAL SNIPER (absorption/exhaustion): an absorption-level    |
// |     volume brick whose very next brick reverses. Drawn one brick   |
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

double AvgVolume(int i, int bars)
{
   if(i + VolumeLookback >= bars) return 0;
   double sum = 0;
   for(int k = i + 1; k <= i + VolumeLookback; k++)
      sum += (double)Volume[k];
   return sum / VolumeLookback;
}

double CumulativeDelta(int i, int bars)
{
   if(i + DeltaLookback >= bars) return 0;
   double sum = 0;
   for(int k = i; k < i + DeltaLookback; k++)
   {
      int dir = (Close[k] > Open[k]) ? 1 : -1;
      sum += dir * (double)Volume[k];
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

void UpdateDashboard(double pressureNow, double deltaNow, int dirNow)
{
   if(!ShowDashboard) return;
   string name = OBJ_PREFIX + "Dash";
   string txt = "OrderFlowSniper (approx, tick-volume based)\n" +
                "Last brick pressure: " + DoubleToStr(pressureNow, 2) + "x avg\n" +
                "Cumulative delta ("+ IntegerToString(DeltaLookback) +" bricks): " + DoubleToStr(deltaNow, 0) +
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
   int scanTo = MathMin(LookbackBars, bars - DeltaLookback - 2);
   if(scanTo < 1) return(rates_total);

   for(int i = scanTo; i >= 1; i--)
   {
      int dir = (Close[i] > Open[i]) ? 1 : -1;
      double avgVol = AvgVolume(i, bars);
      if(avgVol <= 0) continue;
      double pressure = (double)Volume[i] / avgVol;
      double delta = CumulativeDelta(i, bars);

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

   double lastAvgVol = AvgVolume(1, bars);
   double lastPressure = (lastAvgVol > 0) ? (double)Volume[1] / lastAvgVol : 0;
   double lastDelta = CumulativeDelta(1, bars);
   int    lastDir = (Close[1] > Open[1]) ? 1 : -1;
   UpdateDashboard(lastPressure, lastDelta, lastDir);

   return(rates_total);
}
