//+------------------------------------------------------------------+
//|                                                  EventLogger.mqh |
//|   [12] Structured Real-Time JSONL Event Stream for Telegram Bot  |
//+------------------------------------------------------------------+
#ifndef __QS6_EVENT_LOGGER_MQH__
#define __QS6_EVENT_LOGGER_MQH__

#include "Config.mqh"
#include "Types.mqh"

class CEventLogger
{
private:
   string Esc(const string raw) const
   {
      string s = raw;
      StringReplace(s, "\\", "/");
      StringReplace(s, "\"", "'");
      StringReplace(s, "\r", " ");
      StringReplace(s, "\n", " ");
      StringReplace(s, "\t", " ");
      return s;
   }

   void AppendLine(const string jsonLine) const
   {
      if(MQLInfoInteger(MQL_TESTER)) return;
      int fh = FileOpen(Qs6File("events.jsonl"), FILE_READ | FILE_WRITE | FILE_TXT | FILE_ANSI);
      if(fh == INVALID_HANDLE) return;
      FileSeek(fh, 0, SEEK_END);
      FileWriteString(fh, jsonLine + "\n");
      FileClose(fh);
   }

public:
   void LogStartup(const datetime utcNow, const string sym, const string gearMode,
                   const double balance, const double equity, const string activeStrats) const
   {
      string js = StringFormat(
         "{\"type\":\"STARTUP\",\"utc\":%I64d,\"symbol\":\"%s\",\"version\":\"%s\",\"gear\":\"%s\","
         "\"balance\":%.2f,\"equity\":%.2f,\"strategies\":\"%s\"}",
         (long)utcNow, Esc(sym), QS6_VERSION, Esc(gearMode), balance, equity, Esc(activeStrats)
      );
      AppendLine(js);
   }

   void LogEntry(const datetime utcNow, const ulong ticket, const long groupId, const int layer,
                 const int totalLayers, const string sym, const string direction, const double lot,
                 const double entryPrice, const double sl, const double tp, const double slPips,
                 const double tpPips, const string playbook, const double qualityScore,
                 const double qualityThr, const string gearMode, const string reason,
                 const double balance, const double equity) const
   {
      string js = StringFormat(
         "{\"type\":\"ENTRY\",\"utc\":%I64d,\"ticket\":%I64u,\"groupId\":%I64d,\"layer\":%d,\"totalLayers\":%d,"
         "\"symbol\":\"%s\",\"direction\":\"%s\",\"lot\":%.2f,\"entryPrice\":%.2f,\"sl\":%.2f,\"tp\":%.2f,"
         "\"slPips\":%.1f,\"tpPips\":%.1f,\"playbook\":\"%s\",\"quality\":%.4f,\"qualityThr\":%.4f,"
         "\"gear\":\"%s\",\"reason\":\"%s\",\"balance\":%.2f,\"equity\":%.2f}",
         (long)utcNow, ticket, groupId, layer, totalLayers,
         Esc(sym), Esc(direction), lot, entryPrice, sl, tp,
         slPips, tpPips, Esc(playbook), qualityScore, qualityThr,
         Esc(gearMode), Esc(reason), balance, equity
      );
      AppendLine(js);
   }

   void LogSlProtected(const datetime utcNow, const ulong ticket, const long groupId, const int layer,
                       const string sym, const string direction, const double entryPrice,
                       const double newSl, const double lockR, const string triggerKind) const
   {
      string js = StringFormat(
         "{\"type\":\"SL_PLUS\",\"utc\":%I64d,\"ticket\":%I64u,\"groupId\":%I64d,\"layer\":%d,"
         "\"symbol\":\"%s\",\"direction\":\"%s\",\"entryPrice\":%.2f,\"newSl\":%.2f,\"lockR\":%.2f,\"trigger\":\"%s\"}",
         (long)utcNow, ticket, groupId, layer, Esc(sym), Esc(direction), entryPrice, newSl, lockR, Esc(triggerKind)
      );
      AppendLine(js);
   }

   void LogClose(const datetime utcNow, const ulong posId, const long groupId, const int layer,
                 const string sym, const string direction, const double lot, const double openPrice,
                 const double closePrice, const double netPl, const double initRisk, const double rMult,
                 const string outcome, const string playbook, const int durationSec,
                 const double balance, const double equity, const double dailyRealized,
                 const string comment) const
   {
      string js = StringFormat(
         "{\"type\":\"CLOSE\",\"utc\":%I64d,\"ticket\":%I64u,\"groupId\":%I64d,\"layer\":%d,"
         "\"symbol\":\"%s\",\"direction\":\"%s\",\"lot\":%.2f,\"openPrice\":%.2f,\"closePrice\":%.2f,"
         "\"netPl\":%.2f,\"initRisk\":%.2f,\"rMult\":%.2f,\"outcome\":\"%s\",\"playbook\":\"%s\","
         "\"durationSec\":%d,\"balance\":%.2f,\"equity\":%.2f,\"dailyRealized\":%.2f,\"comment\":\"%s\"}",
         (long)utcNow, posId, groupId, layer,
         Esc(sym), Esc(direction), lot, openPrice, closePrice,
         netPl, initRisk, rMult, Esc(outcome), Esc(playbook),
         durationSec, balance, equity, dailyRealized, Esc(comment)
      );
      AppendLine(js);
   }

   void LogRiskAlert(const datetime utcNow, const string sym, const string alertCode,
                     const string message, const double dailyPL, const double balance, const double equity) const
   {
      string js = StringFormat(
         "{\"type\":\"RISK_ALERT\",\"utc\":%I64d,\"symbol\":\"%s\",\"code\":\"%s\","
         "\"message\":\"%s\",\"dailyPL\":%.2f,\"balance\":%.2f,\"equity\":%.2f}",
         (long)utcNow, Esc(sym), Esc(alertCode), Esc(message), dailyPL, balance, equity
      );
      AppendLine(js);
   }

   void WriteLatestFeatures(const datetime utcNow, const string sym, const ENUM_QS6_REGIME reg,
                            const string eaStatus, const QS6DecisionDiag &diag, const QS6FeatureVector &fv) const
   {
      if(MQLInfoInteger(MQL_TESTER) || !fv.valid) return;
      string fArr = "[";
      for(int i = 0; i < QS6_FEATURE_COUNT; i++)
      {
         if(i > 0) fArr += ",";
         fArr += DoubleToString(fv.vals[i], 4);
      }
      fArr += "]";

      string js = StringFormat(
         "{\"utc\":%I64d,\"symbol\":\"%s\",\"closePrice\":%.2f,\"spreadPips\":%.2f,"
         "\"regime\":%d,\"session\":%d,\"eaStatus\":\"%s\",\"eaGateCode\":\"%s\","
         "\"eaHeadline\":\"%s\",\"features\":%s}\n",
         (long)utcNow, Esc(sym), fv.closePrice, fv.spreadPips,
         (int)reg, (int)fv.sessionId, Esc(eaStatus), Esc(diag.gateCode),
         Esc(diag.headline), fArr
      );

      int fh = FileOpen(Qs6File("latest_features.json"), FILE_WRITE | FILE_TXT | FILE_ANSI);
      if(fh == INVALID_HANDLE) return;
      FileWriteString(fh, js);
      FileClose(fh);
   }
};

#endif
