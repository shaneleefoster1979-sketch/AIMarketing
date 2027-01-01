//+------------------------------------------------------------------+
//| RenkoChartBuilder.mq4                                            |
//|                                                                  |
//| Builds a REAL offline Renko chart (a genuine MT4 symbol/period   |
//| MT4 opens via File > Open Offline, with real bars ZeusAI.mq4 and |
//| the RC/CCI/Jerk indicators can run on exactly as today) directly |
//| from THIS chart's own M1 bar history -- replacing whatever       |
//| third-party tool currently builds the live Renko chart and is    |
//| producing duplicate (100%-identical) consecutive bricks.         |
//|                                                                  |
//| Attach this to an M1 chart for the symbol you want Renko built   |
//| from. On attach it rebuilds the ENTIRE brick history from        |
//| scratch from the M1 bars already loaded on that chart, writes    |
//| it out as a brand-new offline chart, then keeps appending new    |
//| bricks live as new M1 bars close.                                |
//|                                                                  |
//| WHY THIS CAN'T PRODUCE DUPLICATE BRICKS                          |
//| Every brick's Open equals the PRIOR brick's Close exactly, and   |
//| its Close is always prior-close +/- exactly one BrickSizePoints. |
//| Two consecutive bricks can therefore never have identical O/C --|
//| it's mathematically impossible under this construction, unlike  |
//| whatever bug is causing it in the current tool.                 |
//|                                                                  |
//| WICKS / REVERSAL BEHAVIOUR                                       |
//| Matches the REAL offline chart's known behaviour in this project |
//| (see Renko_OHLC_HistoryDump.mq4 / wick_reversal_generator.py):   |
//| a brick's body (Open/Close) always steps by exactly one brick    |
//| size, but its High/Low additionally record the furthest price    |
//| excursion seen while that brick was still forming (tracked tick- |
//| by-tick within each M1 bar via Open->Low->High->Close or         |
//| Open->High->Low->Close, depending on whether the M1 bar was      |
//| bullish or bearish) -- this is exactly what produces a genuine   |
//| reversal wick below/above the previous opposite-direction        |
//| brick's close, the same pattern RenkoWickReversal.mq4 detects.   |
//| Continuing the current direction needs price to move 1x          |
//| BrickSizePoints past the last close; REVERSING direction needs   |
//| 2x (the classic Renko "reversal brick" rule, confirmed against   |
//| the real live chart) -- the brick body itself is still only 1x   |
//| in size either way, so a reversal naturally prints TWO bricks    |
//| back to back (the reversal brick, then an immediate continuation |
//| brick in the new direction), matching how real Renko reversals   |
//| look.                                                             |
//|                                                                  |
//| RENKO-RESET HANDSHAKE                                              |
//| ZeusAI.mq4 refuses new entries after a restart until a             |
//| "renko_ready.txt" flag shows up in the Common Files folder -- the  |
//| hook the old manual "Renko Reset script" used to signal a freshly  |
//| rebuilt, trustworthy chart. This writes that flag itself after     |
//| every full rebuild (SignalRenkoReady input), so no separate manual |
//| step is needed once ZeusAI is pointed at this chart.               |
//|                                                                    |
//| LIVE REFRESH                                                      |
//| File > Open Offline loads a static snapshot of the history file   |
//| at open time -- MT4 does not watch it for changes afterward. So   |
//| every time a new brick is written, this also force-reloads any    |
//| already-open chart window on the target symbol/period (via        |
//| ChartSetSymbolPeriod), so the Renko chart stays live without any  |
//| manual "Renko Reset"-style refresh step.                          |
//|                                                                  |
//| IMPORTANT -- TEST BEFORE POINTING AT THE LIVE SETUP               |
//| The binary .hst file format and FileOpenHistory()'s target       |
//| folder are standard, documented MT4 mechanics, but this has not  |
//| been run against a live terminal. Attach it to a throwaway       |
//| symbol/chart first, confirm File > Open Offline shows a clean,   |
//| correct Renko chart with no duplicate bricks, before relying on  |
//| it for the real-money setup.                                     |
//+------------------------------------------------------------------+
#property copyright "Zeus AI project"
#property strict
#property indicator_chart_window
#property indicator_buffers 1
#property indicator_plots   1
#property indicator_label1  "RenkoChartBuilder"

input int    BrickSizePoints     = 200;   // 20 pips on a 3-digit USDJPY broker -- keep in sync with ZeusAI.mq4's BrickSizePoints
input string TargetSymbolName    = "";    // blank = reuse THIS chart's own symbol (e.g. USDJPY) -- see note below on why
input int    TargetPeriodMinutes = 200;   // the offline chart's "period" tag -- MUST be a non-standard value (not 1,2,3,4,5,6,10,12,15,20,30,60,120,180,240,360,480,720,1440,10080,43200) or it will collide with and overwrite a REAL timeframe's history for this symbol
input int    MaxM1HistoryBars    = 0;     // 0 = use every M1 bar this chart has loaded
input string MinHistoryDate      = "2000.01.01"; // M1 bars before this date are SKIPPED entirely during a rebuild. This
                                                   // project has already found a garbage "seed-fill" region at the very
                                                   // start of this symbol's real history (nonsensical prices, e.g. ~357
                                                   // yen dated 1971, when USDJPY has never traded anywhere near that) --
                                                   // confirmed to crash/stall a from-scratch rebuild: a single bad M1 bar
                                                   // jumping ~237 points from that region forces over a thousand bricks
                                                   // to be emitted from ONE bar alone, and with millions of M1 bars now
                                                   // loaded, that pathological burst can balloon the brick array and the
                                                   // time needed to write it out far past what a 1-second timer cycle can
                                                   // reliably finish, repeatedly choking at the same point. 2000.01.01 is
                                                   // safely after the known-good real history starts (~1999.03.08).
input int    LiveRefreshSeconds  = 60;    // how often the still-forming brick's live price is pushed to the chart.
                                           // WriteHistoryFile() rewrites the ENTIRE confirmed brick history every call
                                           // (version header + every record, 5 separate small disk writes each) just
                                           // to refresh the trailing live-bar preview -- at ~46,000+ real bricks that
                                           // is a LOT of tiny I/O calls, plausibly enough to take longer than the old
                                           // 1-second default, which would make the NEXT tick truncate and restart the
                                           // write before it ever finished -- exactly the "grows, resets to 0, stuck at
                                           // the same point" symptom a live user reported. Trading decisions only ever
                                           // depend on CONFIRMED bricks (written immediately the moment one forms, via
                                           // CatchUpFromBookmark()), never on this live preview, so trading correctness
                                           // does not depend on this value -- only how often the still-forming brick's
                                           // look on the chart visually updates.
input bool   SignalRenkoReady    = true;  // write ZeusAI.mq4's "renko_ready.txt" unlock flag after every full rebuild -- replaces the old manual "Renko Reset script" step
input bool   VerboseLog          = true;

// ZeusAI.mq4 refuses new entries after a restart until this flag file shows
// up in the Common Files folder -- it's the hook the old manual "Renko
// Reset script" used to tell the EA "the chart just got rebuilt, trust it
// now". Writing it ourselves after a full rebuild removes that manual step
// entirely for this chart.
string RENKO_READY_FLAG = "renko_ready.txt";

// Bump this string whenever the brick-construction logic changes, and
// check it in the chart comment/Experts log after any update -- replacing
// the .mq4 source does NOT recompile the running .ex4; this is the only
// sure way to confirm MT4 is actually running the version you think it is.
#define BUILD_TAG "v4-writeguard-datefloor"

// MT4's "File > Open Offline" dialog only lists symbols it already knows
// about from its own symbol database -- a brand-new, made-up symbol name
// (e.g. "USDJPYRK") has no such entry, so even a perfectly-formed .hst file
// for it never shows up there (this isn't a binary-format bug, MT4 simply
// never supported true custom symbols the way MT5 does). The standard way
// around this: reuse the REAL symbol name and give it a non-standard
// PERIOD instead -- MT4 lists an existing symbol under any period at all,
// standard or not. That's why TargetSymbolName defaults to blank (-> reuse
// Symbol()) rather than inventing a new name.
int STANDARD_PERIODS[] = {1,2,3,4,5,6,10,12,15,20,30,60,120,180,240,360,480,720,1440,10080,43200};

double DummyBuffer[];

// brick series kept fully in memory and rewritten to the offline history
// file in full every time a new brick confirms -- Renko bricks on a 20-pip
// chart form only a handful of times a day, so a full rewrite is cheap and
// avoids any partial/incremental-append corruption risk.
datetime BrickTime[];
double   BrickOpen[];
double   BrickHigh[];
double   BrickLow[];
double   BrickClose[];

double   g_brickSize        = 0;
double   g_lastClose        = 0;
double   g_runHigh          = 0;
double   g_runLow           = 0;
int      g_direction         = 0;   // direction of the last CONFIRMED brick: 0=none yet, +1=up, -1=down -- continuing that direction needs 1x brick size, reversing needs 2x
bool     g_haveBaseline      = false;
int      g_emittedThisBar    = 0;   // bricks already stamped for the M1 bar currently being processed

datetime g_lastProcessedTime = 0;   // open time of the newest M1 bar already folded into the bricks
string   g_targetSymbol      = "";
datetime g_minHistoryDate    = 0;   // parsed from MinHistoryDate at OnInit() -- see that input's comment
string   g_histFileName      = "";
double   g_livePrice         = 0;   // latest tick price, updated every tick -- drives the still-forming brick shown live
bool     g_writeInProgress   = false; // defensive guard: never let a second WriteHistoryFile() call (e.g. from
                                       // OnTimer() while CatchUpFromBookmark() triggered one too) truncate a file a
                                       // still-running write is partway through writing

int OnInit()
{
   SetIndexBuffer(0, DummyBuffer);
   PlotIndexSetInteger(0, PLOT_DRAW_TYPE, DRAW_NONE);

   if(Bars < 3)
   {
      Alert("RenkoChartBuilder: almost no M1 bars loaded on this chart. Scroll back to force MT4 to download more history, then reattach.");
      return(INIT_FAILED);
   }

   for(int s = 0; s < ArraySize(STANDARD_PERIODS); s++)
   {
      if(TargetPeriodMinutes == STANDARD_PERIODS[s])
      {
         Alert("RenkoChartBuilder: TargetPeriodMinutes=", TargetPeriodMinutes,
               " is a REAL MT4 timeframe. Refusing to run -- this would overwrite genuine chart history. Pick a non-standard value instead.");
         return(INIT_FAILED);
      }
   }

   g_brickSize     = BrickSizePoints * Point;
   g_minHistoryDate = StrToTime(MinHistoryDate);
   if(g_minHistoryDate <= 0)
   {
      Alert("RenkoChartBuilder: MinHistoryDate '", MinHistoryDate, "' did not parse -- refusing to run with an unbounded rebuild floor.");
      return(INIT_FAILED);
   }
   g_targetSymbol  = (TargetSymbolName == "") ? Symbol() : TargetSymbolName;
   g_histFileName  = g_targetSymbol + IntegerToString(TargetPeriodMinutes) + ".hst";

   Print("RenkoChartBuilder [", BUILD_TAG, "]: building ", g_targetSymbol, " (brick=", BrickSizePoints,
         " pts / ", DoubleToStr(g_brickSize, Digits), ", reverses at ", 2 * BrickSizePoints,
         " pts) from ", Symbol(), " M1 history (", Bars, " bars loaded) into ", g_histFileName);

   RebuildFromScratch();
   g_livePrice = g_lastClose;
   WriteHistoryFile();

   EventSetTimer(MathMax(LiveRefreshSeconds, 1));

   Comment("RenkoChartBuilder [", BUILD_TAG, "] running.\n",
           "Source: ", Symbol(), " M1\n",
           "Target offline symbol: ", g_targetSymbol, "\n",
           "Brick=", BrickSizePoints, " pts, reverses at ", 2 * BrickSizePoints, " pts\n",
           "Bricks built: ", ArraySize(BrickClose), "\n",
           "Open it via File > Open Offline > ", g_targetSymbol, ", ", TargetPeriodMinutes, " min.");

   return(INIT_SUCCEEDED);
}

void OnDeinit(const int reason)
{
   EventKillTimer();
   Comment("");
}

// Pushes the currently-forming brick's live price to the chart every
// LiveRefreshSeconds -- see the note on WriteHistoryFile()/RefreshOfflineChart()
// for why this is needed instead of only writing on confirmed bricks.
//
// ALSO independently re-checks the incremental bookmark here, not just
// in OnCalculate(). Found via direct evidence (a user's chart silently
// frozen 3+ weeks while the real M1 feed was current): g_lastProcessedTime
// = Time[1] is set UNCONDITIONALLY after RebuildFromScratch()'s main
// loop, regardless of whether that loop -- which walks potentially
// hundreds of thousands of M1 bars, one ArrayResize() per brick, no
// batching -- actually finished. If it's ever interrupted or just very
// slow, the bookmark still falsely claims "caught up to now", and
// OnCalculate()'s own catch-up check (Time[1]==g_lastProcessedTime)
// would then short-circuit forever with no error ever printed. This
// timer tick is a second, independent path to notice and self-heal
// that exact situation, since it fires on a fixed schedule rather than
// depending on OnCalculate() being invoked at all.
void OnTimer()
{
   if(!g_haveBaseline)
      return;
   g_livePrice = Bid;

   if(Time[1] != g_lastProcessedTime)
   {
      if(VerboseLog)
         Print("RenkoChartBuilder: timer detected the bookmark has fallen behind real M1 data ",
               "(bookmark=", TimeToStr(g_lastProcessedTime, TIME_DATE|TIME_MINUTES),
               ", latest closed M1 bar=", TimeToStr(Time[1], TIME_DATE|TIME_MINUTES),
               ") -- catching up now.");
      CatchUpFromBookmark();
   }

   WriteHistoryFile();
}

// Shared by OnCalculate() (the normal, event-driven path) and OnTimer()'s
// independent staleness self-check (see its own comment for why that
// backstop exists). Collects every newly closed M1 bar since
// g_lastProcessedTime and folds it into the brick series; falls back to
// a full RebuildFromScratch() if the bookmark itself can't be found in
// the currently-loaded history window at all. Writes the history file
// itself whenever it actually advances anything, so callers don't need
// to duplicate that.
void CatchUpFromBookmark()
{
   if(Time[1] == g_lastProcessedTime)
      return;

   int countBefore = ArraySize(BrickClose);

   // Collect every newly closed bar since the last one we processed, oldest
   // first (covers normal single-bar ticks and any gap after a restart).
   int newest = 1;
   int oldest = newest;
   bool foundBookmark = false;
   while(oldest < Bars - 1)
   {
      if(Time[oldest] == g_lastProcessedTime)
      {
         foundBookmark = true;
         break;
      }
      oldest++;
   }

   if(!foundBookmark)
   {
      // Our last-processed bar has fallen out of the loaded history window
      // (indicator was off longer than the chart's history depth) -- an
      // incremental catch-up from here would feed stale bars against an
      // already-advanced brick state. Safer to rebuild clean from scratch.
      if(VerboseLog)
         Print("RenkoChartBuilder: lost incremental bookmark, doing a full rebuild.");
      RebuildFromScratch();
      WriteHistoryFile();
      return;
   }

   oldest--; // step past the already-processed bookmark bar itself

   for(int i = oldest; i >= newest; i--)
      ProcessM1Bar(Time[i], Open[i], High[i], Low[i], Close[i]);

   g_lastProcessedTime = Time[1];

   if(ArraySize(BrickClose) > countBefore)
   {
      WriteHistoryFile();
      if(VerboseLog)
         Print("RenkoChartBuilder: ", ArraySize(BrickClose) - countBefore,
               " new brick(s), total=", ArraySize(BrickClose));
   }
}

int OnCalculate(const int rates_total, const int prev_calculated, const datetime &time[],
                const double &open[], const double &high[], const double &low[],
                const double &close[], const long &tick_volume[], const long &volume[],
                const int &spread[])
{
   g_livePrice = Bid;

   // Deliberately ignores the OnCalculate() array parameters and uses the
   // classic MQL4 series arrays instead (Time[]/Open[]/.../Close[]), same
   // convention ZeusAI.mq4 already uses -- shift 1 is the last FULLY
   // CLOSED M1 bar, shift 0 is still forming and is never processed.
   CatchUpFromBookmark();

   return(rates_total);
}

//+------------------------------------------------------------------+
//| Rebuilds the entire brick series from scratch from every M1 bar  |
//| currently loaded on this chart (oldest to newest, shift 0        |
//| excluded as still-forming) -- this is what makes every reattach/ |
//| recompile a clean, deterministic "Renko reset".                  |
//+------------------------------------------------------------------+
void RebuildFromScratch()
{
   ArrayResize(BrickTime, 0);
   ArrayResize(BrickOpen, 0);
   ArrayResize(BrickHigh, 0);
   ArrayResize(BrickLow, 0);
   ArrayResize(BrickClose, 0);
   g_haveBaseline = false;
   g_direction = 0;

   int startShift = Bars - 1;
   if(MaxM1HistoryBars > 0 && MaxM1HistoryBars < startShift)
      startShift = MaxM1HistoryBars;

   int skippedAsGarbage = 0;
   for(int i = startShift; i >= 1; i--)
   {
      if(Time[i] < g_minHistoryDate) { skippedAsGarbage++; continue; }
      ProcessM1Bar(Time[i], Open[i], High[i], Low[i], Close[i]);
   }
   if(VerboseLog && skippedAsGarbage > 0)
      Print("RenkoChartBuilder: skipped ", skippedAsGarbage, " M1 bars before ", MinHistoryDate,
            " (known garbage seed-fill region, not real price history).");

   g_lastProcessedTime = Time[1];

   if(SignalRenkoReady)
   {
      int rf = FileOpen(RENKO_READY_FLAG, FILE_WRITE | FILE_TXT | FILE_COMMON);
      if(rf != INVALID_HANDLE)
      {
         FileWriteString(rf, "ready " + TimeToStr(TimeCurrent(), TIME_DATE | TIME_SECONDS));
         FileClose(rf);
         if(VerboseLog)
            Print("RenkoChartBuilder: wrote ", RENKO_READY_FLAG, " -- ZeusAI can unlock entries on this rebuild.");
      }
      else if(VerboseLog)
         Print("RenkoChartBuilder: failed to write ", RENKO_READY_FLAG, ", err=", GetLastError());
   }
}

//+------------------------------------------------------------------+
//| Feeds one closed M1 bar's OHLC into the brick state machine.     |
//| Walks the bar's own O->L->H->C (bullish) or O->H->L->C (bearish) |
//| path as four successive "ticks" -- the closest approximation of |
//| the real intrabar path available from M1 bars alone -- so a      |
//| single bar that crosses several brick thresholds emits several   |
//| bricks, and the true wick (the furthest excursion while a brick   |
//| was still forming, which is what lets a reversal brick's Low/High |
//| actually pierce past the previous opposite brick's Close) is      |
//| tracked rather than collapsed to just the brick's own body.       |
//+------------------------------------------------------------------+
void ProcessM1Bar(datetime barTime, double o, double h, double l, double c)
{
   if(!g_haveBaseline)
   {
      g_lastClose = o;
      g_runHigh   = o;
      g_runLow    = o;
      g_haveBaseline = true;
   }

   g_emittedThisBar = 0;

   double path[4];
   if(c >= o) { path[0] = o; path[1] = l; path[2] = h; path[3] = c; }
   else       { path[0] = o; path[1] = h; path[2] = l; path[3] = c; }

   for(int p = 0; p < 4; p++)
   {
      double price = path[p];
      g_runHigh = MathMax(g_runHigh, price);
      g_runLow  = MathMin(g_runLow,  price);

      bool firstEmission = true;
      while(true)
      {
         double diff = price - g_lastClose;

         // Continuing the current direction needs 1x brick size; reversing
         // it needs 2x (the classic Renko "reversal brick" rule) -- with
         // no confirmed brick yet, either direction just needs 1x.
         double upRequired   = (g_direction == -1) ? 2.0 * g_brickSize : g_brickSize;
         double downRequired = (g_direction == 1)  ? 2.0 * g_brickSize : g_brickSize;

         if(diff >= upRequired)
         {
            double newClose  = g_lastClose + g_brickSize;
            double brickHigh = firstEmission ? MathMax(g_runHigh, newClose)   : newClose;
            double brickLow  = firstEmission ? MathMin(g_runLow,  g_lastClose) : g_lastClose;
            AppendBrick(barTime, g_lastClose, brickHigh, brickLow, newClose);
            g_lastClose = newClose;
            g_direction = 1;
            g_runHigh   = newClose;
            g_runLow    = newClose;
            firstEmission = false;
         }
         else if(-diff >= downRequired)
         {
            double newClose  = g_lastClose - g_brickSize;
            double brickHigh = firstEmission ? MathMax(g_runHigh, g_lastClose) : g_lastClose;
            double brickLow  = firstEmission ? MathMin(g_runLow,  newClose)    : newClose;
            AppendBrick(barTime, g_lastClose, brickHigh, brickLow, newClose);
            g_lastClose = newClose;
            g_direction = -1;
            g_runHigh   = newClose;
            g_runLow    = newClose;
            firstEmission = false;
         }
         else
            break;
      }
   }
}

//+------------------------------------------------------------------+
//| Appends one confirmed brick. Bricks born from the same M1 bar    |
//| (a jump spanning several brick widths at once) get their         |
//| timestamp staggered by a second each so every bar in the offline  |
//| history file has a strictly increasing, unique time -- required   |
//| by the .hst format, and harmless since Renko time is nominal      |
//| anyway.                                                            |
//+------------------------------------------------------------------+
void AppendBrick(datetime barTime, double o, double h, double l, double c)
{
   datetime stamp = barTime + g_emittedThisBar;
   g_emittedThisBar++;

   int n = ArraySize(BrickClose);
   if(n > 0 && stamp <= BrickTime[n - 1])
      stamp = BrickTime[n - 1] + 1;

   // reserve_size=2000 pre-allocates extra capacity so most appends don't
   // force a real reallocation -- ArraySize() still reports n+1 exactly,
   // this only changes how often the underlying buffer actually grows.
   // Matters here specifically because a full RebuildFromScratch() walks
   // potentially hundreds of thousands of M1 bars in one go, and growing
   // a ~46,000-element array one element at a time made that rebuild slow
   // enough to plausibly not finish before something else interrupted it.
   ArrayResize(BrickTime,  n + 1, 2000);
   ArrayResize(BrickOpen,  n + 1, 2000);
   ArrayResize(BrickHigh,  n + 1, 2000);
   ArrayResize(BrickLow,   n + 1, 2000);
   ArrayResize(BrickClose, n + 1, 2000);

   BrickTime[n]  = stamp;
   BrickOpen[n]  = o;
   BrickHigh[n]  = h;
   BrickLow[n]   = l;
   BrickClose[n] = c;
}

//+------------------------------------------------------------------+
//| Writes the full brick series out as a standard MT4 offline-chart |
//| history file (.hst, version 400: 148-byte header + 44-byte       |
//| records of time/open/low/high/close/volume) via FileOpenHistory, |
//| MT4's built-in API for writing into the terminal's own history    |
//| folder. Overwrites the whole file every call -- see the note at   |
//| the top of this file about full-rewrite-on-every-brick.           |
//+------------------------------------------------------------------+
void WriteHistoryFile()
{
   if(g_writeInProgress)
   {
      if(VerboseLog)
         Print("RenkoChartBuilder: skipped a re-entrant WriteHistoryFile() call -- one is already in progress.");
      return;
   }
   g_writeInProgress = true;

   int h = FileOpenHistory(g_histFileName, FILE_BIN | FILE_WRITE);
   if(h == INVALID_HANDLE)
   {
      Print("RenkoChartBuilder: FileOpenHistory(", g_histFileName, ") failed, err=", GetLastError());
      g_writeInProgress = false;
      return;
   }

   FileWriteInteger(h, 400, 4);                        // version
   FileWriteString(h, "RenkoChartBuilder", 64);        // copyright[64]
   FileWriteString(h, g_targetSymbol, 12);             // symbol[12]
   FileWriteInteger(h, TargetPeriodMinutes, 4);        // period
   FileWriteInteger(h, Digits, 4);                     // digits
   FileWriteInteger(h, (int)TimeCurrent(), 4);         // timesign
   FileWriteInteger(h, (int)TimeCurrent(), 4);         // lastsync
   for(int u = 0; u < 13; u++)
      FileWriteInteger(h, 0, 4);                       // unused[13]

   int n = ArraySize(BrickClose);
   for(int i = 0; i < n; i++)
   {
      FileWriteInteger(h, (int)BrickTime[i], 4);
      FileWriteDouble(h, BrickOpen[i]);
      FileWriteDouble(h, BrickLow[i]);
      FileWriteDouble(h, BrickHigh[i]);
      FileWriteDouble(h, BrickClose[i]);
      FileWriteDouble(h, 0.0);                         // volume
   }

   // Trailing LIVE bar for the still-forming brick -- without this, the
   // chart would only ever change once a brick fully confirms (which, per
   // this strategy's own 20-pip bricks, can be hours apart), sitting
   // visibly frozen the rest of the time even though nothing is wrong.
   // Same role as the always-updating last bar on any normal MT4 chart.
   // Its timestamp is pinned one second after the last confirmed brick
   // (or after the last processed M1 bar if none have confirmed yet) and
   // stays THERE while only its O/H/L/C keep changing call to call --
   // exactly how a forming bar's own time behaves on a normal chart too.
   if(g_haveBaseline)
   {
      datetime liveStamp = (n > 0 ? BrickTime[n - 1] : g_lastProcessedTime) + 1;
      double livePrice = (g_livePrice != 0) ? g_livePrice : g_lastClose;
      double liveHigh = MathMax(g_runHigh, MathMax(livePrice, g_lastClose));
      double liveLow  = MathMin(g_runLow,  MathMin(livePrice, g_lastClose));

      FileWriteInteger(h, (int)liveStamp, 4);
      FileWriteDouble(h, g_lastClose);
      FileWriteDouble(h, liveLow);
      FileWriteDouble(h, liveHigh);
      FileWriteDouble(h, livePrice);
      FileWriteDouble(h, 0.0);
   }

   FileClose(h);

   RefreshOfflineChart();
   g_writeInProgress = false;
}

//+------------------------------------------------------------------+
//| File > Open Offline loads a STATIC SNAPSHOT of the history file   |
//| at the moment it's opened -- MT4 does not watch that file for     |
//| changes afterward, so without this, the offline Renko chart would |
//| sit frozen even while this indicator keeps rewriting it correctly |
//| in the background (exactly why the old setup needed a manual      |
//| "Renko Reset" step). This forces any already-open chart window on |
//| our target symbol/period to reload from the file we just wrote,   |
//| so the Renko chart -- and ZeusAI running on it -- stays live       |
//| without any manual refresh.                                       |
//+------------------------------------------------------------------+
void RefreshOfflineChart()
{
   long cid = ChartFirst();
   while(cid >= 0)
   {
      if(ChartSymbol(cid) == g_targetSymbol && ChartPeriod(cid) == TargetPeriodMinutes)
         ChartSetSymbolPeriod(cid, g_targetSymbol, TargetPeriodMinutes);
      cid = ChartNext(cid);
   }
}
//+------------------------------------------------------------------+
