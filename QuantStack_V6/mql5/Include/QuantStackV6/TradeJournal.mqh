//+------------------------------------------------------------------+
//|                                                 TradeJournal.mqh |
//|   [10] Append-Only Entry Snapshots & Closed Trade Audit Ledger   |
//+------------------------------------------------------------------+
#ifndef __QS6_TRADE_JOURNAL_MQH__
#define __QS6_TRADE_JOURNAL_MQH__

#include "Types.mqh"

class CTradeJournal
{
private:
   string CleanCsvField(const string raw) const
   {
      string s = raw;
      StringReplace(s, ";", ",");
      StringReplace(s, "\r", " ");
      StringReplace(s, "\n", " ");
      StringReplace(s, "\"", "'");
      return s;
   }

public:
   void LogSignalAndDecision(const QS6SignalCandidate &sig,
                             const string riskVerdict, const double lot, const double riskMoney,
                             const string gearMode = "",
                             const ulong ticket = 0, const string overrideDetail = "") const
   {
      bool exists = FileIsExist(Qs6File("signal_audit.csv"));
      int fh = FileOpen(Qs6File("signal_audit.csv"), FILE_READ | FILE_WRITE | FILE_CSV | FILE_ANSI, ';');
      if(fh == INVALID_HANDLE) return;
      if(!exists || FileSize(fh) == 0)
         FileWrite(fh, "decision_utc", "signal_id", "playbook", "regime", "direction", "sl_pips", "tp_pips",
                   "risk_verdict", "lot", "risk_money",
                   "trigger_code", "gear_mode", "ticket", "reason_detail");
      else
         FileSeek(fh, 0, SEEK_END);

      string detail = (StringLen(overrideDetail) > 0) ? overrideDetail : sig.reasonDetail;
      FileWrite(fh, (long)sig.decisionUtc, CleanCsvField(sig.signalId), CleanCsvField(sig.playbook),
                (int)sig.regime, CleanCsvField(sig.direction),
                DoubleToString(sig.slPips, 1), DoubleToString(sig.tpPips, 1),
                CleanCsvField(riskVerdict),
                DoubleToString(lot, 2), DoubleToString(riskMoney, 4),
                CleanCsvField(sig.reason), CleanCsvField(gearMode),
                (long)ticket, CleanCsvField(detail));
      FileClose(fh);
   }

   bool IsPositionLogged(const ulong posId) const
   {
      if(posId == 0 || !FileIsExist(Qs6File("trade_journal.csv"))) return false;
      int fh = FileOpen(Qs6File("trade_journal.csv"), FILE_READ | FILE_CSV | FILE_ANSI, ';');
      if(fh == INVALID_HANDLE) return false;
      bool found = false;
      bool header = true;
      while(!FileIsEnding(fh))
      {
         string c0 = FileReadString(fh);
         if(header) { header = false; while(!FileIsLineEnding(fh) && !FileIsEnding(fh)) FileReadString(fh); continue; }
         if(c0 == "") { while(!FileIsLineEnding(fh) && !FileIsEnding(fh)) FileReadString(fh); continue; }
         string c1 = (!FileIsLineEnding(fh) && !FileIsEnding(fh)) ? FileReadString(fh) : "0";
         while(!FileIsLineEnding(fh) && !FileIsEnding(fh)) FileReadString(fh);
         if((ulong)StringToInteger(c1) == posId)
         {
            found = true;
            break;
         }
      }
      FileClose(fh);
      return found;
   }

   void LogClosedDeal(const ulong posId, const datetime utcNow, const string sym,
                      const double lot, const double netPl, const double initRisk, const string comment,
                      const string playbook = "", const string direction = "",
                      const double entryPx = 0.0, const double closePx = 0.0,
                      const int durationSec = 0, const string exitReason = "",
                      const double slipPips = 0.0) const
   {
      bool exists = FileIsExist(Qs6File("trade_journal.csv"));
      int fh = FileOpen(Qs6File("trade_journal.csv"), FILE_READ | FILE_WRITE | FILE_CSV | FILE_ANSI, ';');
      if(fh == INVALID_HANDLE) return;
      if(!exists || FileSize(fh) == 0)
         FileWrite(fh, "close_utc", "position_id", "symbol", "lot", "net_pl", "init_risk", "r_multiple", "comment",
                   "playbook", "direction", "entry_px", "close_px", "duration_sec", "exit_reason", "slippage_pips");
      else
         FileSeek(fh, 0, SEEK_END);

      double rMult = (initRisk > 1e-6) ? (netPl / initRisk) : 0.0;
      FileWrite(fh, (long)utcNow, (long)posId, sym, DoubleToString(lot, 2), DoubleToString(netPl, 4),
                DoubleToString(initRisk, 4), DoubleToString(rMult, 4), CleanCsvField(comment),
                CleanCsvField(playbook), CleanCsvField(direction),
                DoubleToString(entryPx, 2), DoubleToString(closePx, 2),
                durationSec, CleanCsvField(exitReason), DoubleToString(slipPips, 2));
      FileClose(fh);
   }
};

#endif
