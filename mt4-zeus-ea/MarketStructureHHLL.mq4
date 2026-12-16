// +------------------------------------------------------------------+
// |   MarketStructureHHLL                                             |
// |   Marks swing points on the chart as text labels -- HH (higher    |
// |   high), LH (lower high), HL (higher low), LL (lower low) --      |
// |   instead of drawn trend lines.                                   |
// |                                                                  |
// |   A bar is a swing HIGH if its High is the highest of the         |
// |   SwingLookback bars on BOTH sides of it; a swing LOW the same     |
// |   way for Low. Standard fractal-style detection, works the same    |
// |   on a regular chart or Renko bricks. Each swing high is compared  |
// |   to the PREVIOUS swing high (HH if higher, LH if lower); each      |
// |   swing low to the PREVIOUS swing low (HL if higher, LL if lower). |
// |   A swing can only be confirmed once SwingLookback bars have       |
// |   printed AFTER it, so labels necessarily lag by that many bars --  |
// |   unavoidable for this kind of detection, not a bug.               |
// +------------------------------------------------------------------+
#property copyright "MarketStructureHHLL"
#property strict
#property indicator_chart_window
#property indicator_buffers 0

input int    SwingLookback   = 5;     // bars required on EACH side to confirm a swing high/low
input int    OffsetPoints    = 150;   // label distance from the swing price, in points
input int    FontSize        = 8;
input color  BullishColor    = clrLime;   // HH and HL
input color  BearishColor    = clrRed;    // LH and LL
input int    LookbackBars    = 3000;  // how far back to scan/draw on each recalculation

#define OBJ_PREFIX "MSHL_"

int OnInit()
{
   return(INIT_SUCCEEDED);
}

void OnDeinit(const int reason)
{
   ObjectsDeleteAll(0, OBJ_PREFIX);
}

bool IsSwingHigh(int i, int bars)
{
   if(i - SwingLookback < 0 || i + SwingLookback >= bars) return false;
   for(int k = 1; k <= SwingLookback; k++)
   {
      if(High[i - k] >= High[i]) return false; // newer side
      if(High[i + k] >= High[i]) return false; // older side
   }
   return true;
}

bool IsSwingLow(int i, int bars)
{
   if(i - SwingLookback < 0 || i + SwingLookback >= bars) return false;
   for(int k = 1; k <= SwingLookback; k++)
   {
      if(Low[i - k] <= Low[i]) return false;
      if(Low[i + k] <= Low[i]) return false;
   }
   return true;
}

void DrawLabel(int i, string text, color clr, bool isHigh)
{
   string name = OBJ_PREFIX + TimeToStr(Time[i], TIME_DATE|TIME_SECONDS) + "_" + text;
   if(ObjectFind(0, name) >= 0) return;

   double price = isHigh ? (High[i] + OffsetPoints * Point) : (Low[i] - OffsetPoints * Point);
   ObjectCreate(0, name, OBJ_TEXT, 0, Time[i], price);
   ObjectSetString(0, name, OBJPROP_TEXT, text);
   ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
   ObjectSetInteger(0, name, OBJPROP_FONTSIZE, FontSize);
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
   static datetime lastBarTime = 0;
   if(Time[0] == lastBarTime) return(rates_total);
   lastBarTime = Time[0];

   int bars = Bars;
   int startBar = MathMin(LookbackBars, bars - SwingLookback - 1);
   if(startBar < SwingLookback) return(rates_total);

   double lastSwingHigh = 0;
   bool   haveLastHigh  = false;
   double lastSwingLow  = 0;
   bool   haveLastLow   = false;

   // Chronological order: oldest confirmable swing first, newest last.
   for(int i = startBar; i >= SwingLookback; i--)
   {
      if(IsSwingHigh(i, bars))
      {
         if(haveLastHigh)
            DrawLabel(i, (High[i] > lastSwingHigh) ? "HH" : "LH", (High[i] > lastSwingHigh) ? BullishColor : BearishColor, true);
         lastSwingHigh = High[i];
         haveLastHigh  = true;
      }
      if(IsSwingLow(i, bars))
      {
         if(haveLastLow)
            DrawLabel(i, (Low[i] > lastSwingLow) ? "HL" : "LL", (Low[i] > lastSwingLow) ? BullishColor : BearishColor, false);
         lastSwingLow = Low[i];
         haveLastLow  = true;
      }
   }

   return(rates_total);
}
