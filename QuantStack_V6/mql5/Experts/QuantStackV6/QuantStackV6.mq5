//+------------------------------------------------------------------+
//|                                                 QuantStackV6.mq5 |
//|       QUANT-STACK V6.0: Modular Orchestrator (11 Components)     |
//+------------------------------------------------------------------+
#property copyright "QUANT-STACK V6.0"
#property version   "6.00"
#property strict
#property tester_file "QuantStackV6\\model.onnx"

#include <QuantStackV6/Config.mqh>
#include <QuantStackV6/Types.mqh>
#include <QuantStackV6/MarketDataEngine.mqh>
#include <QuantStackV6/FeatureEngine.mqh>
#include <QuantStackV6/RegimeDetector.mqh>
#include <QuantStackV6/StrategyEngine.mqh>
#include <QuantStackV6/SignalAggregator.mqh>
#include <QuantStackV6/MLInferenceClient.mqh>
#include <QuantStackV6/RiskManager.mqh>
#include <QuantStackV6/PositionManager.mqh>
#include <QuantStackV6/ExecutionEngine.mqh>
#include <QuantStackV6/TradeJournal.mqh>
#include <QuantStackV6/DiagnosticsMonitor.mqh>

CMarketDataEngine   g_md;
CFeatureEngine      g_fe;
CRegimeDetector     g_rd;
CStrategyEngine     g_se;
CSignalAggregator   g_sa;
CMLInferenceClient  g_ml;
CRiskManager        g_rm;
CPositionManager    g_pm;
CExecutionEngine    g_ex;
CTradeJournal       g_tj;
CDiagnosticsMonitor g_dm;

QS6PositionMeta     g_openMeta[];
int                 g_openMetaCount = 0;
QS6FeatureVector    g_lastFv;
ENUM_QS6_REGIME     g_lastReg       = REGIME_CHAOTIC_EVENT;
double              g_lastMlProb    = 0.50;
string              g_lastStatus    = "INIT";
datetime            g_lastEntryUtc  = 0;

int OnInit()
{
   ZeroMemory(g_lastFv);
   string sym = (StringLen(InpSymbolOverride) > 0) ? InpSymbolOverride : _Symbol;
   if(!g_md.Init(sym)) return INIT_FAILED;
   if(!g_fe.Init(sym)) return INIT_FAILED;
   g_se.Init();
   g_ml.Init();
   datetime utcNow = g_md.NowUtc();
   g_rm.Init(sym, utcNow);
   g_pm.Init(sym);
   g_ex.Init(sym);
   g_dm.Init();
   g_pm.LoadState(g_openMeta, g_openMetaCount);

   // Seed initial closed-bar features immediately on startup for live telemetry
   datetime bOpen = g_md.ServerToUtc(iTime(sym, InpSignalTimeframe, 1));
   int bSec = PeriodSeconds(InpSignalTimeframe);
   if(bSec <= 0) bSec = 900;
   if(bOpen > 0 && g_fe.ComputeOnClosedBar(g_md, bOpen, bOpen + bSec, g_lastFv))
      g_lastReg = g_rd.Classify(g_lastFv);

   EventSetTimer(10);
   g_lastStatus = "READY_V6";
   g_dm.Update(utcNow, sym, g_md.ClassifySessionUtc(utcNow), g_lastReg, g_lastFv, g_openMetaCount, g_lastMlProb, g_lastStatus, true);
   PrintFormat("[QS6_INIT] QUANT-STACK V6.0 ready | sym=%s | magic=%I64u | failSafe=BLOCK_ALL", sym, InpMagicNumber);
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   EventKillTimer();
   g_fe.Release();
   g_ml.Release();
   Comment("");
}

void OnTradeTransaction(const MqlTradeTransaction &trans, const MqlTradeRequest &request, const MqlTradeResult &result)
{
   if(trans.type != TRADE_TRANSACTION_DEAL_ADD) return;
   ulong dealTicket = trans.deal;
   if(dealTicket == 0 || !HistoryDealSelect(dealTicket)) return;
   if((ulong)HistoryDealGetInteger(dealTicket, DEAL_MAGIC) != InpMagicNumber) return;
   if((ENUM_DEAL_ENTRY)HistoryDealGetInteger(dealTicket, DEAL_ENTRY) != DEAL_ENTRY_OUT) return;

   ulong  posId  = (ulong)HistoryDealGetInteger(dealTicket, DEAL_POSITION_ID);
   double netPl  = HistoryDealGetDouble(dealTicket, DEAL_PROFIT) +
                   HistoryDealGetDouble(dealTicket, DEAL_SWAP) +
                   HistoryDealGetDouble(dealTicket, DEAL_COMMISSION);
   double lot    = HistoryDealGetDouble(dealTicket, DEAL_VOLUME);
   string cmt    = HistoryDealGetString(dealTicket, DEAL_COMMENT);

   double initRisk = 60.0;
   for(int i = 0; i < g_openMetaCount; i++)
   {
      if(g_openMeta[i].ticket == posId) { initRisk = g_openMeta[i].riskMoney; break; }
   }
   datetime utcNow = g_md.NowUtc();
   g_rm.OnClosedTrade(netPl, initRisk, utcNow);
   g_tj.LogClosedDeal(posId, utcNow, g_md.SymbolName(), lot, netPl, initRisk, cmt);
   g_pm.PruneClosed(g_openMeta, g_openMetaCount);
}

void OnTimer()
{
   datetime utcNow = g_md.NowUtc();
   g_dm.Update(utcNow, g_md.SymbolName(), g_md.ClassifySessionUtc(utcNow), g_lastReg, g_lastFv, g_openMetaCount, g_lastMlProb, g_lastStatus, false);
}

void OnTick()
{
   datetime barOpenUtc = 0, barCloseUtc = 0;
   if(!g_md.CheckNewClosedSignalBar(InpSignalTimeframe, barOpenUtc, barCloseUtc))
      return;

   QS6FeatureVector fv;
   if(!g_fe.ComputeOnClosedBar(g_md, barOpenUtc, barCloseUtc, fv))
   {
      g_lastStatus = "WAIT_DATA";
      return;
   }
   g_lastFv = fv;

   // 1. Always manage open positions first on every closed bar
   g_pm.ManageOnClosedM15Bar(barCloseUtc, fv.closePrice, fv.m15AtrPrice, g_openMeta, g_openMetaCount);

   // Optional inter-entry cooldown (active high-frequency mode)
   if(InpMinSignalGapMinutes > 0 && g_lastEntryUtc > 0 && (barCloseUtc - g_lastEntryUtc) < InpMinSignalGapMinutes * 60)
   {
      g_lastStatus = "COOLDOWN_ACTIVE";
      g_dm.Update(g_md.NowUtc(), g_md.SymbolName(), fv.sessionId, g_lastReg, g_lastFv, g_openMetaCount, g_lastMlProb, g_lastStatus, false);
      return;
   }

   // 2. Regime & Strategy Evaluation
   ENUM_QS6_REGIME reg = g_rd.Classify(fv);
   g_lastReg = reg;
   QS6SignalCandidate cands[];
   int candCnt = g_se.EvaluateCandidates(g_md, fv, reg, cands);
   QS6SignalCandidate sig;
   if(!g_sa.Resolve(cands, candCnt, sig))
   {
      g_lastStatus = StringFormat("IDLE_S%d_R%d", (int)fv.sessionId, (int)reg);
      g_dm.Update(g_md.NowUtc(), g_md.SymbolName(), fv.sessionId, reg, g_lastFv, g_openMetaCount, g_lastMlProb, g_lastStatus, true);
      return;
   }

   // 3. ML Gate (Mandatory FAILSAFE_BLOCK_ALL)
   QS6MLResponse mlResp;
   if(!g_ml.QueryPrediction(g_md.SymbolName(), fv, sig, barCloseUtc, mlResp))
   {
      g_lastStatus = "ML_FAILSAFE_BLOCK:" + mlResp.errorReason;
      g_tj.LogSignalAndDecision(sig, mlResp, "BLOCKED_ML_FAILSAFE", 0.0, 0.0);
      g_dm.Update(g_md.NowUtc(), g_md.SymbolName(), fv.sessionId, reg, g_lastFv, g_openMetaCount, g_lastMlProb, g_lastStatus, true);
      PrintFormat("[QS6_BLOCK] %s | %s", sig.signalId, mlResp.errorReason);
      return;
   }
   g_lastMlProb = mlResp.calibratedProb;
   if(mlResp.verdict != "ALLOW")
   {
      g_lastStatus = StringFormat("ML_VETO(%.3f<%.2f)", mlResp.calibratedProb, mlResp.decisionThreshold);
      g_tj.LogSignalAndDecision(sig, mlResp, "ML_VETO", 0.0, 0.0);
      g_dm.Update(g_md.NowUtc(), g_md.SymbolName(), fv.sessionId, reg, g_lastFv, g_openMetaCount, g_lastMlProb, g_lastStatus, true);
      return;
   }

   // 4. Risk Manager (Final MQL5 Authority)
   double lot = 0.0, riskMoney = 0.0;
   string riskReason = "";
   if(!g_rm.ApproveAndSize(barCloseUtc, sig, fv.vals[19], mlResp.suggestedEdgeMult,
                           g_openMeta, g_openMetaCount, lot, riskMoney, riskReason))
   {
      g_lastStatus = "RISK_BLOCK:" + riskReason;
      g_tj.LogSignalAndDecision(sig, mlResp, riskReason, 0.0, 0.0);
      g_dm.Update(g_md.NowUtc(), g_md.SymbolName(), fv.sessionId, reg, g_lastFv, g_openMetaCount, g_lastMlProb, g_lastStatus, true);
      return;
   }

   // 5. Execution Engine
   ulong ticket = 0;
   double fillPx = 0.0, slDist = 0.0;
   string execErr = "";
   if(g_ex.ExecuteOrder(sig, lot, ticket, fillPx, slDist, execErr))
   {
      g_lastEntryUtc = barCloseUtc;
      g_pm.RegisterNew(ticket, barCloseUtc, fillPx, slDist, riskMoney, sig.playbook, g_openMeta, g_openMetaCount);
      g_tj.LogSignalAndDecision(sig, mlResp, "EXECUTED", lot, riskMoney);
      g_lastStatus = StringFormat("ENTERED_%s_L%.2f", sig.direction, lot);
   }
   else
   {
      g_tj.LogSignalAndDecision(sig, mlResp, "EXEC_ERR:" + execErr, lot, riskMoney);
      g_lastStatus = "EXEC_ERR:" + execErr;
   }
   g_dm.Update(g_md.NowUtc(), g_md.SymbolName(), fv.sessionId, reg, g_lastFv, g_openMetaCount, g_lastMlProb, g_lastStatus, true);
}
//+------------------------------------------------------------------+
