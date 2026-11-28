//+------------------------------------------------------------------+
//|                                          QS6_ExportHistory.mq5   |
//|         QUANT-STACK V6.0: Chunked 3Y M1 & Calendar Exporter      |
//+------------------------------------------------------------------+
#property copyright "QUANT-STACK V6.0"
#property version   "1.10"
#property script_show_inputs

input string   InpSymbol = "XAUUSD.vx";
input datetime InpFrom   = D'2023.11.01 00:00:00';

void OnStart()
{
   string sym = InpSymbol;
   if(!SymbolSelect(sym, true))
   {
      PrintFormat("[QS6_EXPORT] ERROR: SymbolSelect failed for %s err=%d", sym, GetLastError());
      TerminalClose(1);
      return;
   }

   for(int w = 0; w < 30; w++)
   {
      if(TerminalInfoInteger(TERMINAL_CONNECTED) && SeriesInfoInteger(sym, PERIOD_M1, SERIES_SYNCHRONIZED))
         break;
      Sleep(500);
   }

   datetime toTime = TimeCurrent();
   if(toTime <= 0)
      toTime = TimeLocal();

   // Force history download/sync from server in reverse 14-day chunks
   datetime firstDate = (datetime)SeriesInfoInteger(sym, PERIOD_M1, SERIES_FIRSTDATE);
   datetime srvFirst  = (datetime)SeriesInfoInteger(sym, PERIOD_M1, SERIES_SERVER_FIRSTDATE);
   PrintFormat("[QS6_EXPORT] Initial firstDate=%s serverFirst=%s maxBars=%d",
               TimeToString(firstDate), TimeToString(srvFirst),
               (int)TerminalInfoInteger(TERMINAL_MAXBARS));

   int digits = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
   int fh = FileOpen("qs6_xauusd_m1_raw.csv", FILE_WRITE | FILE_CSV | FILE_ANSI, ';');
   if(fh == INVALID_HANDLE)
   {
      PrintFormat("[QS6_EXPORT] ERROR: Cannot open qs6_xauusd_m1_raw.csv err=%d", GetLastError());
      TerminalClose(3);
      return;
   }
   FileWrite(fh, "server_time_epoch", "server_time_str", "open", "high", "low", "close", "tick_volume", "spread_points", "real_volume");

   long totalCopied = 0;
   datetime firstExported = 0;
   datetime lastExported  = 0;

   // Export chronologically in 30-day chunks so we never hit single-call/MaxBars buffer caps
   datetime chunkStart = InpFrom;
   datetime endLimit   = toTime + 3600;
   datetime lastSeenEpoch = 0;

   while(chunkStart < endLimit)
   {
      datetime chunkEnd = chunkStart + 30 * 86400;
      if(chunkEnd > endLimit)
         chunkEnd = endLimit;

      MqlRates rates[];
      ArraySetAsSeries(rates, false);
      int copied = -1;
      for(int attempt = 0; attempt < 8; attempt++)
      {
         ResetLastError();
         copied = CopyRates(sym, PERIOD_M1, chunkStart, chunkEnd, rates);
         if(copied > 0)
            break;
         Sleep(500);
      }

      if(copied > 0)
      {
         for(int i = 0; i < copied; i++)
         {
            if(rates[i].time <= lastSeenEpoch)
               continue;
            lastSeenEpoch = rates[i].time;
            if(firstExported == 0)
               firstExported = rates[i].time;
            lastExported = rates[i].time;
            FileWrite(fh,
                      (long)rates[i].time,
                      TimeToString(rates[i].time, TIME_DATE | TIME_MINUTES | TIME_SECONDS),
                      DoubleToString(rates[i].open, digits),
                      DoubleToString(rates[i].high, digits),
                      DoubleToString(rates[i].low, digits),
                      DoubleToString(rates[i].close, digits),
                      (long)rates[i].tick_volume,
                      (int)rates[i].spread,
                      (long)rates[i].real_volume);
            totalCopied++;
         }
      }
      chunkStart = chunkEnd;
   }
   FileClose(fh);

   long srvUtcOffset = (long)TimeTradeServer() - (long)TimeGMT();
   int mf = FileOpen("qs6_symbol_meta.json", FILE_WRITE | FILE_TXT | FILE_ANSI);
   if(mf != INVALID_HANDLE)
   {
      string json = StringFormat(
         "{\n"
         "  \"symbol\": \"%s\",\n"
         "  \"digits\": %d,\n"
         "  \"point\": %.8f,\n"
         "  \"tick_size\": %.8f,\n"
         "  \"contract_size\": %.2f,\n"
         "  \"stops_level\": %d,\n"
         "  \"swap_long\": %.4f,\n"
         "  \"swap_short\": %.4f,\n"
         "  \"server_utc_offset_sec\": %I64d,\n"
         "  \"terminal_maxbars\": %d,\n"
         "  \"series_first_date\": \"%s\",\n"
         "  \"series_server_first_date\": \"%s\",\n"
         "  \"first_bar_server\": \"%s\",\n"
         "  \"last_bar_server\": \"%s\",\n"
         "  \"first_bar_epoch\": %I64d,\n"
         "  \"last_bar_epoch\": %I64d,\n"
         "  \"total_bars\": %I64d\n"
         "}\n",
         sym,
         digits,
         SymbolInfoDouble(sym, SYMBOL_POINT),
         SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_SIZE),
         SymbolInfoDouble(sym, SYMBOL_TRADE_CONTRACT_SIZE),
         (int)SymbolInfoInteger(sym, SYMBOL_TRADE_STOPS_LEVEL),
         SymbolInfoDouble(sym, SYMBOL_SWAP_LONG),
         SymbolInfoDouble(sym, SYMBOL_SWAP_SHORT),
         srvUtcOffset,
         (int)TerminalInfoInteger(TERMINAL_MAXBARS),
         TimeToString(firstDate, TIME_DATE | TIME_MINUTES | TIME_SECONDS),
         TimeToString(srvFirst, TIME_DATE | TIME_MINUTES | TIME_SECONDS),
         TimeToString(firstExported, TIME_DATE | TIME_MINUTES | TIME_SECONDS),
         TimeToString(lastExported, TIME_DATE | TIME_MINUTES | TIME_SECONDS),
         (long)firstExported,
         (long)lastExported,
         totalCopied
      );
      FileWriteString(mf, json);
      FileClose(mf);
   }

   MqlCalendarValue values[];
   int calCount = 0;
   ResetLastError();
   if(CalendarValueHistory(values, InpFrom, toTime + 86400, "US"))
      calCount = ArraySize(values);
   int cf = FileOpen("qs6_usd_calendar_raw.csv", FILE_WRITE | FILE_CSV | FILE_ANSI, ';');
   if(cf != INVALID_HANDLE)
   {
      FileWrite(cf, "event_id", "time_server_epoch", "time_server_str", "currency", "importance", "impact", "event_name", "actual", "forecast", "previous");
      for(int k = 0; k < calCount; k++)
      {
         MqlCalendarEvent ev;
         MqlCalendarCountry ctry;
         if(!CalendarEventById(values[k].event_id, ev))
            continue;
         if(ev.importance < CALENDAR_IMPORTANCE_MODERATE)
            continue;
         string ccy = "USD";
         if(CalendarCountryById(ev.country_id, ctry))
            ccy = ctry.currency;
         FileWrite(cf,
                   (long)values[k].event_id,
                   (long)values[k].time,
                   TimeToString(values[k].time, TIME_DATE | TIME_MINUTES | TIME_SECONDS),
                   ccy,
                   (int)ev.importance,
                   (int)values[k].impact_type,
                   ev.name,
                   (long)values[k].actual_value,
                   (long)values[k].forecast_value,
                   (long)values[k].prev_value);
      }
      FileClose(cf);
   }

   PrintFormat("[QS6_EXPORT] DONE bars=%I64d calendar=%d", totalCopied, calCount);
   TerminalClose(0);
}
//+------------------------------------------------------------------+
