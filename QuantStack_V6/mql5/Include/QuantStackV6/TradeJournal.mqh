//+------------------------------------------------------------------+
//|                                                 TradeJournal.mqh |
//|   [10] Append-Only Entry Snapshots & Closed Trade Audit Ledger   |
//+------------------------------------------------------------------+
#ifndef __QS6_TRADE_JOURNAL_MQH__
#define __QS6_TRADE_JOURNAL_MQH__

#include "Types.mqh"

class CTradeJournal
{
public:
   void LogSignalAndDecision(const QS6SignalCandidate &sig, const QS6MLResponse &ml,
                             const string riskVerdict, const double lot, const double riskMoney) const
   {
      bool exists = FileIsExist("qs6_signal_audit.csv");
      int fh = FileOpen("qs6_signal_audit.csv", FILE_READ | FILE_WRITE | FILE_CSV | FILE_ANSI, ';');
      if(fh == INVALID_HANDLE) return;
      if(!exists || FileSize(fh) == 0)
         FileWrite(fh, "decision_utc", "signal_id", "playbook", "regime", "direction", "sl_pips", "tp_pips",
                   "ml_ok", "ml_model", "ml_prob", "ml_verdict", "risk_verdict", "lot", "risk_money");
      else
         FileSeek(fh, 0, SEEK_END);

      FileWrite(fh, (long)sig.decisionUtc, sig.signalId, sig.playbook, (int)sig.regime, sig.direction,
                DoubleToString(sig.slPips, 1), DoubleToString(sig.tpPips, 1),
                ml.ok ? 1 : 0, ml.modelId, DoubleToString(ml.calibratedProb, 5), ml.verdict,
                riskVerdict, DoubleToString(lot, 2), DoubleToString(riskMoney, 4));
      FileClose(fh);
   }

   void LogClosedDeal(const ulong posId, const datetime utcNow, const string sym,
                      const double lot, const double netPl, const double initRisk, const string comment) const
   {
      bool exists = FileIsExist("qs6_trade_journal.csv");
      int fh = FileOpen("qs6_trade_journal.csv", FILE_READ | FILE_WRITE | FILE_CSV | FILE_ANSI, ';');
      if(fh == INVALID_HANDLE) return;
      if(!exists || FileSize(fh) == 0)
         FileWrite(fh, "close_utc", "position_id", "symbol", "lot", "net_pl", "init_risk", "r_multiple", "comment");
      else
         FileSeek(fh, 0, SEEK_END);

      double rMult = (initRisk > 1e-6) ? (netPl / initRisk) : 0.0;
      FileWrite(fh, (long)utcNow, (long)posId, sym, DoubleToString(lot, 2), DoubleToString(netPl, 4),
                DoubleToString(initRisk, 4), DoubleToString(rMult, 4), comment);
      FileClose(fh);
   }
};

#endif
