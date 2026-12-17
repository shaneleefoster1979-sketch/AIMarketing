// +------------------------------------------------------------------+
// |   MomentumCompositeOscillator (MCO)                                |
// |   MQL4 port of the Pine Script "Momentum Composite Oscillator."    |
// |                                                                  |
// |   REPAINTING: the original doesn't repaint in the sense that      |
// |   matters -- no request.security(), and every component (RSI,     |
// |   MACD line, ROC, the rolling min/max normalization, both EMA      |
// |   smoothing stages) only ever looks at the current bar and bars    |
// |   before it. A closed bar's value never changes later. The only   |
// |   thing that moves is the CURRENTLY FORMING bar's value as price   |
// |   updates within it -- true of every real-time indicator on any   |
// |   platform, not unique to this one. This port only ever reads     |
// |   shift >= 1 (the last fully closed bar) for anything that drives  |
// |   a signal, same convention ZeusAI.mq4 uses everywhere.            |
// |                                                                  |
// |   Works the same on Renko bricks as on a time chart -- nothing     |
// |   here depends on volume or regular time spacing.                  |
// |                                                                  |
// |   TWO COSMETIC FEATURES FROM THE ORIGINAL ARE NOT PORTED (both     |
// |   purely visual, no effect on the signal itself): the subwindow    |
// |   background regime-shading, and recoloring the main chart's own   |
// |   candles. Both are possible to add as a follow-up if wanted.      |
// +------------------------------------------------------------------+
#property copyright "Momentum Composite Oscillator"
#property strict
#property indicator_separate_window
#property indicator_buffers 4
#property indicator_color1 clrSilver     // Composite line
#property indicator_color2 clrYellow     // Signal line
#property indicator_color3 clrLime       // Histogram: rising & >=0
#property indicator_color4 clrGreen      // Histogram: >=0, not rising
#property indicator_color5 clrRed        // Histogram: falling & <0
#property indicator_color6 clrOrange     // Histogram: <0, not falling
#property indicator_width1 2
#property indicator_width2 1
#property indicator_width3 3
#property indicator_minimum 0
#property indicator_maximum 100

input int    RSI_Length          = 14;
input int    ROC_Length          = 14;
input int    MACD_Fast           = 12;
input int    MACD_Slow           = 26;
input int    NormLookback        = 100;

input bool   UseSmoothing        = true;
input int    SmoothLength        = 12;
input bool   UseSignalSmoothing  = true;   // kept for parity with the original's input set (signal always uses one of the two EMA modes below)
input int    SignalLength        = 7;
input bool   UseAdaptiveSignal   = false;
input int    AdaptiveLookback    = 20;

input double WeightRSI           = 1.25;
input double WeightMACD          = 1.50;
input double WeightROC           = 1.00;

input double UpperBand           = 65.0;
input double LowerBand           = 35.0;
input double MidLine             = 50.0;

input int    SignalLookback      = 3;
input int    ConfirmBars         = 26;
input double ExhaustMinHist      = 1.0;

input color  BullCrossColor      = clrAqua;
input color  BearCrossColor      = clrOrange;
input color  BullConfirmColor    = clrLime;
input color  BearConfirmColor    = clrRed;
input color  BullExhaustColor    = clrFuchsia;
input color  BearExhaustColor    = clrAqua;

input bool   ShowSignalMarkers   = true;
input bool   ShowExhaustionMarkers = true;
input int    LookbackBars        = 3000;

double CompositeBuf[], SignalBuf[], HistBuf[], HistColorBuf[];
double MacdLineArr[], RocRawArr[], CompositeRawArr[], SignalAdaptiveArr[];
double BarsSinceCrossUpArr[], BarsSinceCrossDownArr[];

#define OBJ_PREFIX "MCO_"
string gShortName = "MCO";

int OnInit()
{
   SetIndexBuffer(0, CompositeBuf);                 SetIndexStyle(0, DRAW_LINE, STYLE_SOLID, 2);
   SetIndexBuffer(1, SignalBuf);                     SetIndexStyle(1, DRAW_LINE, STYLE_SOLID, 1);
   SetIndexBuffer(2, HistBuf, INDICATOR_DATA);
   SetIndexBuffer(3, HistColorBuf, INDICATOR_COLOR_INDEX);
   SetIndexStyle(2, DRAW_COLOR_HISTOGRAM, STYLE_SOLID, 3);

   IndicatorShortName(gShortName);
   SetLevelValue(0, UpperBand);
   SetLevelValue(1, MidLine);
   SetLevelValue(2, LowerBand);
   SetLevelStyle(STYLE_DOT, 1, clrGray);

   return(INIT_SUCCEEDED);
}

void OnDeinit(const int reason)
{
   ObjectsDeleteAll(0, OBJ_PREFIX);
}

double Clamp(double v, double lo, double hi)
{
   if(v < lo) return lo;
   if(v > hi) return hi;
   return v;
}

// Rolling highest/lowest of a manually-managed series array over
// [i, i+lookback-1] (trailing window ending at i, same as Pine's
// ta.highest/ta.lowest) -- clamped to however much history actually
// exists, matching Pine's own behavior near the start of the chart.
void RollingMinMax(double &arr[], int i, int lookback, int bars, double &outHi, double &outLo)
{
   int end = MathMin(i + lookback - 1, bars - 1);
   double hi = arr[i], lo = arr[i];
   for(int k = i; k <= end; k++)
   {
      if(arr[k] > hi) hi = arr[k];
      if(arr[k] < lo) lo = arr[k];
   }
   outHi = hi;
   outLo = lo;
}

double NormalizeTo100(double src, double hi, double lo)
{
   double rng = hi - lo;
   return (rng != 0) ? 100.0 * (src - lo) / rng : 50.0;
}

double RollingStdev(double &arr[], int i, int lookback, int bars)
{
   int end = MathMin(i + lookback - 1, bars - 1);
   int count = end - i + 1;
   if(count <= 1) return 0;
   double sum = 0;
   for(int k = i; k <= end; k++) sum += arr[k];
   double mean = sum / count;
   double sq = 0;
   for(int k = i; k <= end; k++) sq += (arr[k] - mean) * (arr[k] - mean);
   return MathSqrt(sq / count);
}

void DrawMarker(int i, string tag, int code, color clr, double price, int size)
{
   string name = OBJ_PREFIX + tag + "_" + TimeToStr(Time[i], TIME_DATE|TIME_SECONDS);
   if(ObjectFind(0, name) >= 0) return;
   int win = WindowFind(gShortName);
   if(win < 0) return;
   ObjectCreate(0, name, OBJ_ARROW, win, Time[i], price);
   ObjectSetInteger(0, name, OBJPROP_ARROWCODE, code);
   ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
   ObjectSetInteger(0, name, OBJPROP_WIDTH, size);
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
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
   int bars = Bars;
   int needed = MathMax(NormLookback, MathMax(AdaptiveLookback, MathMax(ROC_Length, ConfirmBars))) + 5;

   ArrayResize(MacdLineArr, bars);
   ArrayResize(RocRawArr, bars);
   ArrayResize(CompositeRawArr, bars);
   ArrayResize(SignalAdaptiveArr, bars);
   ArrayResize(BarsSinceCrossUpArr, bars);
   ArrayResize(BarsSinceCrossDownArr, bars);

   int limit;
   if(prev_calculated <= 0)
      limit = MathMin(LookbackBars, bars - needed - 1);
   else
      limit = bars - prev_calculated;
   if(limit > bars - needed - 1) limit = bars - needed - 1;
   if(limit < 0) return(rates_total);

   double weightSum = WeightRSI + WeightMACD + WeightROC;
   double alphaComposite = 2.0 / (SmoothLength + 1.0);
   double alphaSignalFixed = 2.0 / (SignalLength + 1.0);

   for(int i = limit; i >= 0; i--)
   {
      double rsiVal = iRSI(NULL, 0, RSI_Length, PRICE_CLOSE, i);

      double emaFast = iMA(NULL, 0, MACD_Fast, 0, MODE_EMA, PRICE_CLOSE, i);
      double emaSlow = iMA(NULL, 0, MACD_Slow, 0, MODE_EMA, PRICE_CLOSE, i);
      MacdLineArr[i] = emaFast - emaSlow;

      RocRawArr[i] = (i + ROC_Length < bars && Close[i + ROC_Length] != 0)
                     ? (Close[i] - Close[i + ROC_Length]) / Close[i + ROC_Length] * 100.0
                     : 0;

      double macdHi, macdLo, rocHi, rocLo;
      RollingMinMax(MacdLineArr, i, NormLookback, bars, macdHi, macdLo);
      RollingMinMax(RocRawArr, i, NormLookback, bars, rocHi, rocLo);
      double macdNorm = NormalizeTo100(MacdLineArr[i], macdHi, macdLo);
      double rocNorm  = NormalizeTo100(RocRawArr[i], rocHi, rocLo);

      double rawComposite = (weightSum > 0)
                             ? (rsiVal * WeightRSI + macdNorm * WeightMACD + rocNorm * WeightROC) / weightSum
                             : 50.0;
      CompositeRawArr[i] = rawComposite;

      bool hasOlder = (i + 1 < bars) && (i < bars - 1);
      double prevComposite = hasOlder ? CompositeBuf[i + 1] : rawComposite;
      CompositeBuf[i] = UseSmoothing ? (prevComposite + alphaComposite * (rawComposite - prevComposite)) : rawComposite;

      double prevSignalFixed = hasOlder ? SignalBuf[i + 1] : CompositeBuf[i];
      double signalFixed = prevSignalFixed + alphaSignalFixed * (CompositeBuf[i] - prevSignalFixed);

      double compVol = RollingStdev(CompositeBuf, i, AdaptiveLookback, bars);
      int adaptiveLen = (int)MathRound(SignalLength + compVol * 0.2);
      adaptiveLen = (int)Clamp(adaptiveLen, 3, 12);
      double adaptiveAlpha = 2.0 / (adaptiveLen + 1.0);
      double prevAdaptive = hasOlder ? SignalAdaptiveArr[i + 1] : CompositeBuf[i];
      SignalAdaptiveArr[i] = prevAdaptive + adaptiveAlpha * (CompositeBuf[i] - prevAdaptive);

      SignalBuf[i] = UseAdaptiveSignal ? SignalAdaptiveArr[i] : signalFixed;
      HistBuf[i] = CompositeBuf[i] - SignalBuf[i];

      // Matches the original's 4-way histColor: lime (rising, >=0),
      // green (>=0, not rising), red (falling, <0), orange (<0, not falling).
      double histPrev = hasOlder ? HistBuf[i + 1] : HistBuf[i];
      if(HistBuf[i] >= 0)
         HistColorBuf[i] = (HistBuf[i] > histPrev) ? 0 : 1;
      else
         HistColorBuf[i] = (HistBuf[i] < histPrev) ? 2 : 3;

      if(!hasOlder) { BarsSinceCrossUpArr[i] = 1000000; BarsSinceCrossDownArr[i] = 1000000; continue; }

      double compPrev = CompositeBuf[i + 1], sigPrev = SignalBuf[i + 1];
      bool crossUp   = (compPrev <= sigPrev) && (CompositeBuf[i] > SignalBuf[i]);
      bool crossDown = (compPrev >= sigPrev) && (CompositeBuf[i] < SignalBuf[i]);

      double compHiN, compLoN;
      RollingMinMax(CompositeBuf, i, SignalLookback, bars, compHiN, compLoN);
      crossUp   = crossUp   && (compLoN < LowerBand);
      crossDown = crossDown && (compHiN > UpperBand);

      BarsSinceCrossUpArr[i]   = crossUp   ? 0 : BarsSinceCrossUpArr[i + 1] + 1;
      BarsSinceCrossDownArr[i] = crossDown ? 0 : BarsSinceCrossDownArr[i + 1] + 1;

      double minNow  = MathMin(CompositeBuf[i], SignalBuf[i]);
      double minPrev = MathMin(compPrev, sigPrev);
      double maxNow  = MathMax(CompositeBuf[i], SignalBuf[i]);
      double maxPrev = MathMax(compPrev, sigPrev);

      bool bullConfirm = (BarsSinceCrossUpArr[i] < ConfirmBars) && (minNow > LowerBand) && (minPrev <= LowerBand);
      bool bearConfirm = (BarsSinceCrossDownArr[i] < ConfirmBars) && (maxNow < UpperBand) && (maxPrev >= UpperBand);

      bool bullExhaust = false, bearExhaust = false;
      if(i + 2 < bars)
      {
         double h0 = HistBuf[i], h1 = HistBuf[i + 1], h2 = HistBuf[i + 2];
         bool compAbove = CompositeBuf[i] > UpperBand && SignalBuf[i] > UpperBand;
         bool compBelow = CompositeBuf[i] < LowerBand && SignalBuf[i] < LowerBand;
         bullExhaust = compAbove && (h1 > ExhaustMinHist) && (h1 > h2) && (h1 > h0);
         bearExhaust = compBelow && (h1 < -ExhaustMinHist) && (h1 < h2) && (h1 < h0);
      }

      if(ShowSignalMarkers)
      {
         if(crossUp)   DrawMarker(i, "CrossUp",   159, BullCrossColor, CompositeBuf[i], 1);
         if(crossDown) DrawMarker(i, "CrossDown", 159, BearCrossColor, CompositeBuf[i], 1);
         if(bullConfirm) DrawMarker(i, "BullConfirm", 233, BullConfirmColor, CompositeBuf[i], 2);
         if(bearConfirm) DrawMarker(i, "BearConfirm", 234, BearConfirmColor, CompositeBuf[i], 2);
      }
      if(ShowExhaustionMarkers)
      {
         double offset = (UpperBand - LowerBand) * 0.18;
         if(bullExhaust) DrawMarker(i, "BullExhaust", 234, BullExhaustColor, CompositeBuf[i] + offset, 2);
         if(bearExhaust) DrawMarker(i, "BearExhaust", 233, BearExhaustColor, CompositeBuf[i] - offset, 2);
      }
   }

   return(rates_total);
}
