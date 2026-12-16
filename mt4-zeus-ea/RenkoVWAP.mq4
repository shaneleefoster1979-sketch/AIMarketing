// +------------------------------------------------------------------+
// |   RenkoVWAP                                                       |
// |   VWAP (+ optional standard-deviation bands) that works correctly |
// |   on BOTH a live chart (real tick volume) and the offline          |
// |   historical Renko chart (no volume at all -- same data gap        |
// |   OrderFlowSniper.mq4 works around, confirmed against the real     |
// |   Renko dump: Renko_OHLC_HistoryDump.mq4 never recorded tick       |
// |   volume, so Volume[] is always 0 there, not a bug).               |
// |                                                                  |
// |   Auto-detected per chart (HasRealVolume()):                       |
// |   - LIVE chart: weights each brick by its real tick volume, same   |
// |     as a standard VWAP.                                            |
// |   - OFFLINE/historical chart: weights each brick by how LONG it    |
// |     took to form (Time[i] - Time[i+1]) instead. A brick that took  |
// |     a long time represents more time spent at that price range --  |
// |     the natural Renko analog of "a lot of volume traded here,"     |
// |     since real volume isn't available to weight by at all.         |
// |                                                                  |
// |   Price per brick: typical price (High+Low+Close)/3, same          |
// |   convention this project's CCI reading already uses.              |
// |                                                                  |
// |   Resets (VWAP_ResetMode): Daily (default, resets at each new      |
// |   calendar day), Weekly (resets when the day-of-week wraps          |
// |   around), or None (one continuous running VWAP from the start      |
// |   of the loaded/visible history). Bands are weighted standard       |
// |   deviation around the VWAP line, same running-cumulative method   |
// |   as the VWAP itself.                                              |
// +------------------------------------------------------------------+
#property copyright "RenkoVWAP"
#property strict
#property indicator_chart_window
#property indicator_buffers 8
#property indicator_color1 clrYellow
#property indicator_color2 clrDodgerBlue
#property indicator_color3 clrDodgerBlue
#property indicator_color4 clrGray
#property indicator_color5 clrGray
#property indicator_width1 2

enum ENUM_VWAP_RESET { VWAP_RESET_DAILY, VWAP_RESET_WEEKLY, VWAP_RESET_NONE };

input ENUM_VWAP_RESET VWAP_ResetMode = VWAP_RESET_DAILY;
input bool   ShowBands        = true;
input double Band1Mult        = 1.0;
input double Band2Mult        = 2.0;
input color  VWAPColor        = clrYellow;
input color  Band1Color       = clrDodgerBlue;
input color  Band2Color       = clrGray;
input int    LookbackBars     = 3000;   // how far back to compute/draw on a fresh calculation

double VWAPBuf[], Band1UpBuf[], Band1DnBuf[], Band2UpBuf[], Band2DnBuf[];
double CumPW[], CumW[], CumP2W[];       // calculation-only, not plotted

int OnInit()
{
   SetIndexBuffer(0, VWAPBuf);
   SetIndexStyle(0, DRAW_LINE, STYLE_SOLID, 2, VWAPColor);
   SetIndexLabel(0, "VWAP");

   SetIndexBuffer(1, Band1UpBuf);
   SetIndexStyle(1, ShowBands ? DRAW_LINE : DRAW_NONE, STYLE_DOT, 1, Band1Color);
   SetIndexBuffer(2, Band1DnBuf);
   SetIndexStyle(2, ShowBands ? DRAW_LINE : DRAW_NONE, STYLE_DOT, 1, Band1Color);
   SetIndexBuffer(3, Band2UpBuf);
   SetIndexStyle(3, ShowBands ? DRAW_LINE : DRAW_NONE, STYLE_DOT, 1, Band2Color);
   SetIndexBuffer(4, Band2DnBuf);
   SetIndexStyle(4, ShowBands ? DRAW_LINE : DRAW_NONE, STYLE_DOT, 1, Band2Color);

   SetIndexBuffer(5, CumPW);
   SetIndexBuffer(6, CumW);
   SetIndexBuffer(7, CumP2W);

   IndicatorShortName("RenkoVWAP");
   return(INIT_SUCCEEDED);
}

// Real tick volume is only meaningful on a LIVE chart -- the offline
// historical Renko chart's Volume[] is always 0, same detection used
// in OrderFlowSniper.mq4.
bool HasRealVolume(int bars)
{
   int sample = MathMin(200, bars - 1);
   for(int k = 1; k <= sample; k++)
      if(Volume[k] > 0) return true;
   return false;
}

// This brick's VWAP weight: real tick volume (live chart), or how long
// it took to form (offline chart) -- duration itself, not its inverse,
// since here more time spent at a price should count for MORE weight,
// the opposite framing from OrderFlowSniper's "fast brick = high
// pressure" (that measures momentum; this measures time-at-price).
double BarWeight(int i, int bars, bool realVolume)
{
   if(realVolume) return (double)Volume[i];
   if(i + 1 >= bars) return 1.0;
   double dur = (double)(Time[i] - Time[i + 1]);
   if(dur <= 0) dur = 1;
   return dur;
}

bool IsNewPeriod(int i, int bars)
{
   if(i + 1 >= bars) return true; // oldest bar in range always starts fresh
   if(VWAP_ResetMode == VWAP_RESET_NONE) return false;

   datetime d1 = Time[i], d0 = Time[i + 1];
   if(VWAP_ResetMode == VWAP_RESET_DAILY)
      return TimeDay(d1) != TimeDay(d0) || TimeMonth(d1) != TimeMonth(d0) || TimeYear(d1) != TimeYear(d0);

   // Weekly: a wrap from a later day-of-week back to an earlier one means
   // a new week started.
   return TimeDayOfWeek(d1) < TimeDayOfWeek(d0);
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
   bool realVolume = HasRealVolume(bars);

   int limit;
   if(prev_calculated <= 0)
      limit = MathMin(LookbackBars, bars - 1);
   else
      limit = bars - prev_calculated;
   if(limit > bars - 1) limit = bars - 1;
   if(limit < 0) return(rates_total);

   for(int i = limit; i >= 0; i--)
   {
      double price  = (High[i] + Low[i] + Close[i]) / 3.0;
      double weight = BarWeight(i, bars, realVolume);

      if(IsNewPeriod(i, bars))
      {
         CumPW[i]  = price * weight;
         CumW[i]   = weight;
         CumP2W[i] = price * price * weight;
      }
      else
      {
         CumPW[i]  = CumPW[i + 1]  + price * weight;
         CumW[i]   = CumW[i + 1]   + weight;
         CumP2W[i] = CumP2W[i + 1] + price * price * weight;
      }

      double vwap = (CumW[i] > 0) ? CumPW[i] / CumW[i] : price;
      VWAPBuf[i] = vwap;

      if(ShowBands)
      {
         double variance = (CumW[i] > 0) ? (CumP2W[i] / CumW[i]) - (vwap * vwap) : 0;
         if(variance < 0) variance = 0; // floating-point rounding guard
         double stddev = MathSqrt(variance);
         Band1UpBuf[i] = vwap + Band1Mult * stddev;
         Band1DnBuf[i] = vwap - Band1Mult * stddev;
         Band2UpBuf[i] = vwap + Band2Mult * stddev;
         Band2DnBuf[i] = vwap - Band2Mult * stddev;
      }
   }

   return(rates_total);
}
