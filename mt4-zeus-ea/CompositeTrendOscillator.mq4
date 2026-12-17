// +------------------------------------------------------------------+
// |   CompositeTrendOscillator (CTO)                                   |
// |   MQL4 port of "Composite Trend Oscillator [ChartPrime]" (Pine).   |
// |                                                                  |
// |   REPAINTING: no repaint in the sense that matters. No              |
// |   request.security(), and every component (the 6 selectable         |
// |   filter types, the cross-sectional ranking score, post-smoothing,  |
// |   signal line) only ever reads the current bar and bars before it. |
// |   The ranking score compares the cluster's different-period          |
// |   moving averages against EACH OTHER at the SAME bar -- not across   |
// |   time -- so it introduces no lookahead either. A closed bar's      |
// |   value never changes later; only the currently-forming bar moves   |
// |   as price updates within it, same as any real-time indicator.       |
// |   This port only ever acts on shift >= 1, same convention           |
// |   ZeusAI.mq4 uses throughout.                                       |
// |                                                                  |
// |   ONE DELIBERATE DEVIATION from the original: its cluster array     |
// |   has 34 slots but index 5 is never populated (left permanently     |
// |   na) -- almost certainly an authoring oversight, not a deliberate   |
// |   design choice, since every other slot follows an unbroken          |
// |   i*spacing pattern. This port builds a clean 33-entry cluster       |
// |   (source + 32 periods from 1x to 32x Spacing) instead of            |
// |   replicating that gap.                                             |
// |                                                                  |
// |   THREE COSMETIC FEATURES FROM THE ORIGINAL ARE NOT PORTED (none    |
// |   affect the signal itself): the smooth gradient color transitions  |
// |   (simplified to a plain bullish/bearish 2-color split), the         |
// |   filled background regions (plain level lines instead), and main-   |
// |   chart candle recoloring (omitted).                                |
// |                                                                  |
// |   Works the same on Renko bricks as a time chart -- nothing here    |
// |   depends on volume or regular time spacing.                        |
// +------------------------------------------------------------------+
#property copyright "Composite Trend Oscillator"
#property strict
#property indicator_separate_window
#property indicator_buffers 3
#property indicator_color1 clrGold        // net score, bullish segment
#property indicator_color2 clrPurple      // net score, bearish segment
#property indicator_color3 clrDodgerBlue  // signal line
#property indicator_width1 3
#property indicator_width2 3
#property indicator_width3 1

enum ENUM_FILTER_TYPE { FILTER_PHI, FILTER_EMA, FILTER_DEMA, FILTER_TEMA, FILTER_WMA, FILTER_SMA };
enum ENUM_CTO_MODE    { MODE_TREND_STRENGTH, MODE_VOLATILITY };

input ENUM_APPLIED_PRICE SourcePrice      = PRICE_CLOSE;
input ENUM_CTO_MODE      ClusterMode      = MODE_TREND_STRENGTH;
input ENUM_FILTER_TYPE   ClusterFilter    = FILTER_PHI;
input double             PhiPhase         = 3.7;
input int                Spacing         = 3;      // separation between cluster periods
input int                UpperTrim       = 0;      // trims the shortest-period cluster entries
input int                LowerTrim       = 0;      // trims the longest-period cluster entries

input ENUM_FILTER_TYPE   PostSmoothFilter = FILTER_PHI;
input int                PostSmoothLength = 1;

input ENUM_FILTER_TYPE   SignalFilterType = FILTER_PHI;
input int                SignalLength     = 20;

input double             UpperLevel       = 75.0;
input double             LowerLevel       = -75.0;
input color              BullishColor     = clrGold;
input color              BearishColor     = clrPurple;

input int                LookbackBars     = 1000;  // kept modest -- this indicator's per-bar cost (33-entry cluster x filter) is much higher than a simple MA

#define MAX_CLUSTER 33   // slot 0 = raw source, slots 1..32 = periods 1x..32x Spacing

struct FilterState
{
   double stage1[];
   double stage2[];
   double stage3[];
   double phiCoefs[];
   double phiW;
   int    phiLen;
   bool   phiReady;
};

FilterState gCluster[MAX_CLUSTER];
FilterState gPost;
FilterState gSignal;

double NetScoreRawBuf[];   // pre-post-smooth ranked score, persisted (post filter needs its own history)
double NetScoreFinalBuf[]; // post-smoothed net score, persisted (needed for the sma2 step's "previous bar" lookup)
double Sma2Buf[];          // 2-point average of the final net score, persisted (signal filter needs its own history)

double NetScoreBullBuf[], NetScoreBearBuf[], SignalBuf[];

int OnInit()
{
   SetIndexBuffer(0, NetScoreBullBuf); SetIndexStyle(0, DRAW_LINE, STYLE_SOLID, 3);
   SetIndexBuffer(1, NetScoreBearBuf); SetIndexStyle(1, DRAW_LINE, STYLE_SOLID, 3);
   SetIndexBuffer(2, SignalBuf);       SetIndexStyle(2, DRAW_LINE, STYLE_SOLID, 1);

   IndicatorShortName("CTO");
   SetLevelValue(0, UpperLevel);
   SetLevelValue(1, 0.0);
   SetLevelValue(2, LowerLevel);
   SetLevelStyle(STYLE_DOT, 1, clrGray);

   for(int k = 0; k < MAX_CLUSTER; k++)
      gCluster[k].phiReady = false;
   gPost.phiReady = false;
   gSignal.phiReady = false;

   return(INIT_SUCCEEDED);
}

void OnDeinit(const int reason) {}

double GetSrcPrice(int i)
{
   return iMA(NULL, 0, 1, 0, MODE_SMA, SourcePrice, i);
}

void ComputePhiCoefs(int length, double phase, double &coefs[], double &W)
{
   ArrayResize(coefs, length);
   W = 0;
   double length_2 = length * 0.52353;
   double SQRT_PIx2 = MathSqrt(2.0 * M_PI);
   double MULTIPLIER = -0.5 / 0.93;
   for(int idx = 0; idx < length; idx++)
   {
      double alpha = (idx + phase - length_2) * MULTIPLIER;
      double beta = 1.0 / (0.2316419 * MathAbs(alpha) + 1.0);
      double phi = (MathExp(MathPow(alpha, 2) * -0.5) * -0.398942280) * beta *
                   (0.319381530 + beta *
                   (-0.356563782 + beta *
                   (1.781477937 + beta *
                   (-1.821255978 + beta * 1.330274429)))) + 1.011;
      if(alpha < 0.0) phi = 1.0 - phi;
      double weight = phi / SQRT_PIx2;
      coefs[idx] = weight;
      W += weight;
   }
}

// PhiSmoother operating on an arbitrary series: arr[i] is "now," arr[i+1]
// is one bar older (MT4 array convention: higher index = older).
double ApplyPhiSmoother(double &arr[], int i, int bars, FilterState &st, int length, double phase)
{
   if(!st.phiReady || st.phiLen != length)
   {
      ComputePhiCoefs(length, phase, st.phiCoefs, st.phiW);
      st.phiLen = length;
      st.phiReady = true;
   }
   double E = 0;
   for(int k = 0; k < length; k++)
   {
      int j = i + k;
      if(j >= bars) j = bars - 1;
      int j1 = j + 1; if(j1 >= bars) j1 = j;
      double sma2 = (arr[j] + arr[j1]) / 2.0;
      E += st.phiCoefs[k] * sma2;
   }
   return E / st.phiW;
}

double ApplyEMACore(double &arr[], int i, int bars, double &stage[], int length)
{
   double alpha = 2.0 / (length + 1.0);
   double prev = (i + 1 < bars) ? stage[i + 1] : arr[i];
   stage[i] = alpha * arr[i] + (1.0 - alpha) * prev;
   return stage[i];
}

double ApplyEMA(double &arr[], int i, int bars, FilterState &st, int length)
{
   return ApplyEMACore(arr, i, bars, st.stage1, length);
}

double ApplyDEMA(double &arr[], int i, int bars, FilterState &st, int length)
{
   double ema1 = ApplyEMACore(arr, i, bars, st.stage1, length);
   double ema2 = ApplyEMACore(st.stage1, i, bars, st.stage2, length);
   return 2.0 * ema1 - ema2;
}

double ApplyTEMA(double &arr[], int i, int bars, FilterState &st, int length)
{
   double ema1 = ApplyEMACore(arr, i, bars, st.stage1, length);
   double ema2 = ApplyEMACore(st.stage1, i, bars, st.stage2, length);
   double ema3 = ApplyEMACore(st.stage2, i, bars, st.stage3, length);
   return (ema1 - ema2) * 3.0 + ema3;
}

double ApplyWMA(double &arr[], int i, int bars, int length)
{
   double weightSum = length * 0.5 * (length + 1.0);
   double sum = 0;
   for(int k = 0; k < length; k++)
   {
      int j = i + k; if(j >= bars) j = bars - 1;
      sum += arr[j] * (length - k);
   }
   return sum / weightSum;
}

double ApplySMA(double &arr[], int i, int bars, int length)
{
   int actualLen = MathMin(length, bars - i);
   if(actualLen < 1) actualLen = 1;
   double sum = 0;
   for(int k = 0; k < actualLen; k++) sum += arr[i + k];
   return sum / actualLen;
}

double ApplyFilter(ENUM_FILTER_TYPE type, double &arr[], int i, int bars, int length, double phase, FilterState &st)
{
   if(length <= 1) return arr[i];
   switch(type)
   {
      case FILTER_PHI:  return ApplyPhiSmoother(arr, i, bars, st, length, phase);
      case FILTER_EMA:  return ApplyEMA(arr, i, bars, st, length);
      case FILTER_DEMA: return ApplyDEMA(arr, i, bars, st, length);
      case FILTER_TEMA: return ApplyTEMA(arr, i, bars, st, length);
      case FILTER_WMA:  return ApplyWMA(arr, i, bars, length);
      default:          return ApplySMA(arr, i, bars, length); // FILTER_SMA
   }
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
   int maxLen = MAX_CLUSTER * MathMax(Spacing, 1);
   int needed = MathMax(maxLen, MathMax(SignalLength, PostSmoothLength)) + 5;

   ArrayResize(NetScoreRawBuf, bars);
   ArrayResize(NetScoreFinalBuf, bars);
   ArrayResize(Sma2Buf, bars);
   for(int k = 0; k < MAX_CLUSTER; k++)
   {
      ArrayResize(gCluster[k].stage1, bars);
      ArrayResize(gCluster[k].stage2, bars);
      ArrayResize(gCluster[k].stage3, bars);
   }
   ArrayResize(gPost.stage1, bars);   ArrayResize(gPost.stage2, bars);   ArrayResize(gPost.stage3, bars);
   ArrayResize(gSignal.stage1, bars); ArrayResize(gSignal.stage2, bars); ArrayResize(gSignal.stage3, bars);

   int limit;
   if(prev_calculated <= 0)
      limit = MathMin(LookbackBars, bars - needed - 1);
   else
      limit = bars - prev_calculated;
   if(limit > bars - needed - 1) limit = bars - needed - 1;
   if(limit < 0) return(rates_total);

   static double priceSeries[];
   ArrayResize(priceSeries, bars);
   for(int p = limit; p >= 0; p--)
      priceSeries[p] = GetSrcPrice(p);
   // Trailing older history the cluster's longest filter needs to look
   // back over -- only fill this once, on the first full calculation;
   // on every later incremental call it's already sitting in this static
   // array from before, so refilling it every tick would be pure waste.
   if(prev_calculated <= 0)
      for(int p = MathMin(limit + maxLen + 2, bars - 1); p > limit; p--)
         priceSeries[p] = GetSrcPrice(p);

   bool volMode = (ClusterMode == MODE_VOLATILITY);

   for(int i = limit; i >= 0; i--)
   {
      double vals[MAX_CLUSTER];
      vals[0] = priceSeries[i];
      for(int k = 1; k < MAX_CLUSTER; k++)
      {
         int length = k * Spacing;
         vals[k] = ApplyFilter(ClusterFilter, priceSeries, i, bars, length, PhiPhase, gCluster[k]);
      }

      // Positional trim, same as the original's array.shift()/array.pop():
      // drop UpperTrim entries off the short-period end, LowerTrim off the
      // long-period end.
      int startIdx = MathMin(UpperTrim, MAX_CLUSTER - 1);
      int count = MathMax(2, MAX_CLUSTER - UpperTrim - LowerTrim);
      if(startIdx + count > MAX_CLUSTER) count = MAX_CLUSTER - startIdx;
      if(count < 2) { startIdx = 0; count = MAX_CLUSTER; }

      int n = count;
      double ribbonMax = vals[startIdx], ribbonMin = vals[startIdx];
      for(int a = 0; a < n; a++)
      {
         double v = vals[startIdx + a];
         if(v > ribbonMax) ribbonMax = v;
         if(v < ribbonMin) ribbonMin = v;
      }
      double ribbonRank = volMode ? ((ribbonMax + ribbonMin) != 0 ? (ribbonMax - ribbonMin) / ((ribbonMax + ribbonMin) / 2.0) : 0) : 1.0;

      double scoreSum = 0;
      for(int a = 0; a < n; a++)
      {
         double current = vals[startIdx + a];
         int sc = 0;
         for(int b = 0; b < n; b++)
         {
            if(a == b) continue;
            double check = vals[startIdx + b];
            int polarity = (a < b) ? 1 : -1;
            if(current > check) sc += polarity; else sc -= polarity;
         }
         scoreSum += sc;
      }
      double avgScore = scoreSum / n;
      double value = n - 1;
      double netScoreRank = ((avgScore + value) / (value * 2.0) - 0.5) * 200.0;

      NetScoreRawBuf[i] = netScoreRank * ribbonRank;

      double netScore = ApplyFilter(PostSmoothFilter, NetScoreRawBuf, i, bars, PostSmoothLength, 3.7, gPost);
      NetScoreFinalBuf[i] = netScore;

      NetScoreBullBuf[i] = (netScore > 0) ? netScore : EMPTY_VALUE;
      NetScoreBearBuf[i] = (netScore <= 0) ? netScore : EMPTY_VALUE;

      double prevFinal = (i + 1 < bars) ? NetScoreFinalBuf[i + 1] : netScore;
      Sma2Buf[i] = (netScore + prevFinal) / 2.0;

      SignalBuf[i] = ApplyFilter(SignalFilterType, Sma2Buf, i, bars, SignalLength, 3.7, gSignal);
   }

   return(rates_total);
}
