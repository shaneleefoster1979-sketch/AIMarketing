//+------------------------------------------------------------------+
//| DSC_VWAP_HistoryDump.mq4                                         |
//|                                                                  |
//| One-time SCRIPT (not an indicator/EA -- drag onto the chart, it  |
//| runs once and finishes). Same pattern as every other history     |
//| dump in this project (RC_HistoryDump_MultiPeriod.mq4, Jerk_       |
//| HistoryDump.mq4, CCI_HistoryDump.mq4) -- walks the ENTIRE bar     |
//| history currently loaded on this chart and dumps iCustom()-read   |
//| values to a CSV.                                                  |
//|                                                                  |
//| "Dsc Vwap Channel Mt4" is a compiled-only (.ex4) custom           |
//| indicator -- no source available, so its exact buffer semantics  |
//| aren't documented anywhere in this project. Rather than guess     |
//| which of its 9 plotted buffers means what, this dumps ALL 9       |
//| raw values per bar; which buffer is the VWAP centerline vs which  |
//| are the Scalper/Trend/Volatilidade channel bands gets figured out |
//| empirically from the real dumped data afterward (e.g. the        |
//| centerline should track price most closely and move smoothly;    |
//| band pairs should be roughly symmetric around it, with the        |
//| Scalper (0.15) pair narrowest and Volatilidade (1.5) pair widest).|
//|                                                                  |
//| MUST be run on the SAME chart (symbol+timeframe) the live EA and |
//| the real indicator use -- the offline Renko chart, not the       |
//| underlying M1 chart. iCustom(NULL, 0, ...) means "this chart."    |
//|                                                                  |
//| Parameters below default to the CURRENT live settings shown in   |
//| the indicator's own Inputs dialog (Canal Scalper=0.15, Canal      |
//| Tendencia=0.5, Volatilidade Mercado=1.5) -- change these to match |
//| if they're ever retuned, since the dump must use the EXACT same  |
//| parameters the live EA will read with.                           |
//+------------------------------------------------------------------+
#property strict
#property show_inputs

input string VWAP_IndicatorName = "Dsc Vwap Channel Mt4"; // include a subfolder prefix here if the .ex4 is not directly in MQL4/Indicators
input double CanalScalper       = 0.15;
input double CanalTendencia     = 0.5;
input double VolatilidadeMercado = 1.5;
input string OutputFileName     = "dsc_vwap_history.csv"; // written to the Common Files folder -- the completion alert prints the exact full path

#define N_BUFFERS 9

void OnStart()
{
   int total = Bars;
   if(total < 2)
   {
      Alert("DSC VWAP history dump: this chart has almost no bars loaded. Run on the full Renko history chart.");
      return;
   }

   int h = FileOpen(OutputFileName, FILE_WRITE | FILE_CSV | FILE_COMMON, ';');
   if(h == INVALID_HANDLE)
   {
      Alert("DSC VWAP history dump: could not open output file, err=", GetLastError());
      return;
   }

   string header = "timestamp";
   for(int b = 0; b < N_BUFFERS; b++)
      header += ";buf" + IntegerToString(b);
   FileWrite(h, header);

   int written = 0;
   int skippedAll = 0; // rows where EVERY buffer came back EMPTY_VALUE

   // Oldest -> newest, so the CSV reads chronologically like every other dump.
   for(int i = total - 1; i >= 0; i--)
   {
      double vals[N_BUFFERS];
      bool anyValid = false;
      for(int b = 0; b < N_BUFFERS; b++)
      {
         vals[b] = iCustom(NULL, 0, VWAP_IndicatorName, CanalScalper, CanalTendencia, VolatilidadeMercado, b, i);
         if(vals[b] != EMPTY_VALUE) anyValid = true;
      }
      if(!anyValid)
      {
         skippedAll++;
         continue;
      }

      string line = TimeToStr(Time[i], TIME_DATE | TIME_MINUTES);
      for(int b = 0; b < N_BUFFERS; b++)
         line += ";" + (vals[b] == EMPTY_VALUE ? "" : DoubleToStr(vals[b], 6));
      FileWrite(h, line);
      written++;

      if(written % 1000 == 0)
         Comment("DSC VWAP history dump running... ", written, " written, ", skippedAll,
                 " skipped, ", (total - i), "/", total, " bars scanned.");
   }

   FileClose(h);
   Comment("");

   string fullPath = TerminalInfoString(TERMINAL_COMMONDATA_PATH) + "\\Files\\" + OutputFileName;
   string msg = StringFormat("DSC VWAP history dump complete: %d rows written (%d buffers each), %d bars fully skipped.\n\nFull file path (copy this):\n%s",
                              written, N_BUFFERS, skippedAll, fullPath);
   Alert(msg);
   Print("EA: ", msg);
}
//+------------------------------------------------------------------+
