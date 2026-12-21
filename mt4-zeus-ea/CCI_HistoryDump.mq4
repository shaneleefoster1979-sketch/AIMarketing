//+------------------------------------------------------------------+
//| CCI_HistoryDump.mq4                                               |
//|                                                                  |
//| One-time SCRIPT (not an indicator/EA -- drag onto the chart, it  |
//| runs once and finishes). Same shape as Jerk_HistoryDump.mq4 and  |
//| RC_HistoryDump_MultiPeriod.mq4, but for CCI -- dumps the NATIVE  |
//| iCCI() value per bar to a CSV, so CCI can finally be checked      |
//| against real MT4 ground truth instead of only a Python           |
//| reimplementation of the formula.                                 |
//|                                                                  |
//| Why this is needed: PatternMiningEA.mq4 reads CCI live via        |
//| GetCCI_Value() -> iCCI(NULL, 0, CCI_Period, PRICE_TYPICAL,        |
//| shift) -- MT4's own built-in indicator. pattern_mining.py instead |
//| recomputes CCI from scratch in Python (cci_generator.py) against  |
//| the separately-dumped Renko OHLC history. Both SHOULD agree       |
//| (CCI is a deterministic, non-repainting, purely backward-looking  |
//| formula), and a direct Journal-log cross-check found several real |
//| disagreements -- this dump settles whether that's a genuine       |
//| iCCI()-vs-compute_cci() discrepancy or a data-alignment artifact  |
//| in the earlier manual cross-check, by giving Python an actual     |
//| live-computed value to compare against row-for-row.               |
//|                                                                  |
//| MUST be run on the SAME chart (symbol+timeframe) the live EA and |
//| PatternMiningEA use -- the offline Renko chart -- and ideally in  |
//| the SAME session as the current RC/Jerk/OHLC dumps so all four    |
//| files cover the same bar range.                                   |
//|                                                                  |
//| Output: timestamp;cci  (same semicolon-delimited, oldest->newest  |
//| shape every other dump in this project already uses).             |
//+------------------------------------------------------------------+
#property strict
#property show_inputs

input int    CCI_Period      = 14;   // matches PatternMiningEA.mq4's CCI_Period default
input string OutputFileName  = "cci_history.csv"; // written to the Common Files folder -- the completion alert prints the exact full path

void OnStart()
{
   int total = Bars;
   if(total < 2)
   {
      Alert("CCI history dump: this chart has almost no bars loaded. Run on the full Renko history chart.");
      return;
   }

   int h = FileOpen(OutputFileName, FILE_WRITE | FILE_CSV | FILE_COMMON, ';');
   if(h == INVALID_HANDLE)
   {
      Alert("CCI history dump: could not open output file, err=", GetLastError());
      return;
   }
   FileWrite(h, "timestamp", "cci");

   int written = 0;
   int skipped = 0;

   // Oldest -> newest, so the CSV reads chronologically like the other dumps.
   for(int i = total - 1; i >= 0; i--)
   {
      double val = iCCI(NULL, 0, CCI_Period, PRICE_TYPICAL, i);
      if(val == EMPTY_VALUE)
      {
         skipped++;
         continue;
      }
      FileWrite(h, TimeToStr(Time[i], TIME_DATE | TIME_MINUTES), DoubleToStr(val, 6));
      written++;

      if(written % 1000 == 0)
         Comment("CCI history dump running... ", written, " written, ", skipped,
                 " skipped, ", (total - i), "/", total, " bars scanned.");
   }

   FileClose(h);
   Comment("");

   // MQL4 scripts can't write outside the terminal's own Files/ or the
   // shared Common\Files\ sandbox -- there's no direct-to-Desktop option
   // without raw WinAPI/DLL calls. TerminalInfoString() gives the real,
   // full OS path instead, so there's nothing to hunt for: copy it,
   // Windows+R, paste, Enter, Explorer opens straight to the file.
   string fullPath = TerminalInfoString(TERMINAL_COMMONDATA_PATH) + "\\Files\\" + OutputFileName;
   string msg = StringFormat("CCI history dump complete: %d rows written, %d bars skipped (no CCI value yet).\n\nFull file path (copy this):\n%s",
                              written, skipped, fullPath);
   Alert(msg);
   Print("EA: ", msg);
}
//+------------------------------------------------------------------+
