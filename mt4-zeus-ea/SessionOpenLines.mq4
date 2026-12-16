// +------------------------------------------------------------------+
// |   Session Open Lines                                              |
// |   Draws a horizontal line at the opening price of each major FX  |
// |   trading session, every day: Sydney, Tokyo, London, New York --  |
// |   together these cover the full 24-hour global market.            |
// |                                                                  |
// |   Session times are configured in UTC and converted to your       |
// |   broker's server time via BrokerGMTOffsetHours -- check your     |
// |   broker for its current GMT offset (it typically shifts by 1     |
// |   hour around US/EU daylight saving changes, NOT in sync with     |
// |   each other, so recheck it a few times a year).                  |
// |                                                                  |
// |   Works on BOTH regular time-based charts and irregularly-spaced |
// |   charts (e.g. Renko bricks): instead of requiring an exact       |
// |   hour:minute bar match -- which bricks will often skip right     |
// |   past -- it detects the first bar whose time has reached or      |
// |   passed a session's target time on a given calendar day (the    |
// |   CROSSING between two consecutive bars), so it finds the right   |
// |   bar regardless of how the chart's bars are spaced.               |
// +------------------------------------------------------------------+
#property copyright "Session Open Lines"
#property strict
#property indicator_chart_window
#property indicator_buffers 0

input bool  ShowSydney          = true;
input bool  ShowTokyo           = true;
input bool  ShowLondon          = true;
input bool  ShowNewYork         = true;

input int   Sydney_OpenHourUTC  = 22;   // Sydney session open, UTC
input int   Sydney_OpenMinUTC   = 0;
input int   Tokyo_OpenHourUTC   = 0;    // Tokyo session open, UTC
input int   Tokyo_OpenMinUTC    = 0;
input int   London_OpenHourUTC  = 8;    // London session open, UTC (07:00 during BST -- adjust if you track DST manually)
input int   London_OpenMinUTC   = 0;
input int   NewYork_OpenHourUTC = 13;   // New York session open, UTC (12:00 during EDT -- adjust if you track DST manually)
input int   NewYork_OpenMinUTC  = 0;

input int   BrokerGMTOffsetHours = 2;   // Your broker server clock's CURRENT offset from UTC/GMT -- the one setting to update when it shifts

input int   LookbackDays        = 30;   // How many days back to draw session lines for
input int   LineLengthHours     = 24;   // How many hours forward each line extends
input int   LineWidth           = 1;
input int   LineStyleInput      = STYLE_DOT;

input color Sydney_Color  = clrDodgerBlue;
input color Tokyo_Color   = clrOrange;
input color London_Color  = clrLime;
input color NewYork_Color = clrRed;

#define OBJ_PREFIX "SessOpen_"

int OnInit()
{
   return(INIT_SUCCEEDED);
}

void OnDeinit(const int reason)
{
   ObjectsDeleteAll(0, OBJ_PREFIX);
}

// Converts a UTC hour:minute into broker server time using
// BrokerGMTOffsetHours. Minutes pass through unchanged -- covers the
// overwhelming majority of real brokers, which use whole-hour offsets.
void ToServerTime(int utcHour, int utcMin, int &svHour, int &svMin)
{
   svMin  = utcMin;
   svHour = ((utcHour + BrokerGMTOffsetHours) % 24 + 24) % 24;
}

// Draws one session's open line for every calendar day in the lookback
// window that doesn't already have one.
void DrawSessionLines(string label, int utcHour, int utcMin, color clr)
{
   int svHour, svMin;
   ToServerTime(utcHour, utcMin, svHour, svMin);

   datetime cutoff  = TimeCurrent() - LookbackDays * 86400;
   int      startBar = iBarShift(NULL, 0, cutoff, false);
   if(startBar >= Bars - 1) startBar = Bars - 2;
   if(startBar < 0) return;

   string lastDayDrawn = "";
   for(int i = startBar; i >= 0; i--)
   {
      string dayKey = TimeToStr(Time[i], TIME_DATE);
      if(dayKey == lastDayDrawn) continue; // already have this day's line

      datetime targetTime = StringToTime(dayKey + " " +
                             IntegerToString(svHour, 2, '0') + ":" +
                             IntegerToString(svMin, 2, '0'));

      // Time[i+1] is chronologically AFTER Time[i] in MT4's array order
      // (index 0 = most recent bar) -- this is the crossing check.
      if(Time[i] >= targetTime && Time[i + 1] < targetTime)
      {
         string name = OBJ_PREFIX + label + "_" + dayKey;
         if(ObjectFind(0, name) < 0)
         {
            datetime t1    = Time[i];
            datetime t2    = t1 + LineLengthHours * 3600;
            double   price = Open[i];
            ObjectCreate(0, name, OBJ_TREND, 0, t1, price, t2, price);
            ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
            ObjectSetInteger(0, name, OBJPROP_WIDTH, LineWidth);
            ObjectSetInteger(0, name, OBJPROP_STYLE, LineStyleInput);
            ObjectSetInteger(0, name, OBJPROP_RAY_RIGHT, false);
            ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
            ObjectSetString(0, name, OBJPROP_TOOLTIP, label + " open " + TimeToStr(t1, TIME_DATE|TIME_MINUTES));
         }
         lastDayDrawn = dayKey;
      }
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
   // Only re-scan on a new bar, not every tick -- these lines don't need
   // sub-bar precision and rescanning the whole lookback window on every
   // tick would be wasteful.
   static datetime lastBarTime = 0;
   if(Time[0] == lastBarTime) return(rates_total);
   lastBarTime = Time[0];

   if(ShowSydney)  DrawSessionLines("Sydney",  Sydney_OpenHourUTC,  Sydney_OpenMinUTC,  Sydney_Color);
   if(ShowTokyo)   DrawSessionLines("Tokyo",   Tokyo_OpenHourUTC,   Tokyo_OpenMinUTC,   Tokyo_Color);
   if(ShowLondon)  DrawSessionLines("London",  London_OpenHourUTC,  London_OpenMinUTC,  London_Color);
   if(ShowNewYork) DrawSessionLines("NewYork", NewYork_OpenHourUTC, NewYork_OpenMinUTC, NewYork_Color);

   return(rates_total);
}
