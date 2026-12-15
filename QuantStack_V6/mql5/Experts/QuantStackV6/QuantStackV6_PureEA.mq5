//+------------------------------------------------------------------+
//|                                          QuantStackV6_PureEA.mq5 |
//|   QUANT-STACK V6.2 PURE EA (XAUUSD Only | Rule-Only | Zero Grid) |
//|   Standalone MT5 EA for Strategy Tester & Isolated Chart Mode    |
//+------------------------------------------------------------------+
#property copyright "QUANT-STACK V6.2 PURE EA (XAUUSD)"
#property version   "6.20"
#property strict

#include <QuantStackV6/Config.mqh>
#include <QuantStackV6/Types.mqh>
#include <QuantStackV6/MarketDataEngine.mqh>
#include <QuantStackV6/FeatureEngine.mqh>
#include <QuantStackV6/RegimeDetector.mqh>
#include <QuantStackV6/StrategyEngine.mqh>
#include <QuantStackV6/SignalAggregator.mqh>
#include <QuantStackV6/QualityGate.mqh>
#include <QuantStackV6/RiskManager.mqh>
#include <QuantStackV6/PositionManager.mqh>
#include <QuantStackV6/ExecutionEngine.mqh>
#include <QuantStackV6/TradeJournal.mqh>
#include <QuantStackV6/DiagnosticsMonitor.mqh>
#include <QuantStackV6/EventLogger.mqh>

CMarketDataEngine    g_md;
CFeatureEngine       g_fe;
CRegimeDetector      g_rd;
CStrategyEngine      g_se;
CSignalAggregator    g_sa;
CQualityGate         g_qg;
CRiskManager         g_rm;
CPositionManager     g_pm;
CExecutionEngine     g_ex;
CTradeJournal        g_tj;
CDiagnosticsMonitor  g_dm;
CEventLogger         g_ev;

QS6PositionMeta     g_openMeta[];
int                 g_openMetaCount = 0;
QS6FeatureVector    g_lastFv;
ENUM_QS6_REGIME     g_lastReg       = REGIME_CHAOTIC_EVENT;
double              g_lastQualScore = 0.0;
string              g_lastStatus    = "INIT";
datetime            g_lastEntryUtc  = 0;
QS6DecisionDiag     g_lastDiag;
QS6RuntimeConfig    g_rtCfg;
ulong               g_closedDealRing[128];
int                 g_closedDealRingPos = 0;

bool IsCloseDealProcessed(const ulong dealTicket)
{
   if(dealTicket == 0) return false;
   for(int i = 0; i < 128; i++)
      if(g_closedDealRing[i] == dealTicket) return true;
   return false;
}

void MarkCloseDealProcessed(const ulong dealTicket)
{
   if(dealTicket == 0) return;
   g_closedDealRing[g_closedDealRingPos] = dealTicket;
   g_closedDealRingPos = (g_closedDealRingPos + 1) % 128;
}

bool CheckSymbolBeDirectionLock(const string sym, const ENUM_ORDER_TYPE reqType, string &reasonOut)
{
   reasonOut = "OK";
   int total = PositionsTotal();
   for(int i = 0; i < total; i++)
   {
      ulong tkt = PositionGetTicket(i);
      if(tkt == 0 || !PositionSelectByTicket(tkt)) continue;
      if(PositionGetString(POSITION_SYMBOL) != sym) continue;

      ENUM_POSITION_TYPE pt = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
      bool sameDir = ((reqType == ORDER_TYPE_BUY && pt == POSITION_TYPE_BUY) ||
                      (reqType == ORDER_TYPE_SELL && pt == POSITION_TYPE_SELL));
      if(!sameDir)
      {
         reasonOut = "LOCK_OPPOSITE_DIR_OPEN";
         return false;
      }

      double op = PositionGetDouble(POSITION_PRICE_OPEN);
      double sl = PositionGetDouble(POSITION_SL);
      bool slProt = (pt == POSITION_TYPE_BUY) ? (sl >= op) : (sl > 0.0 && sl <= op);
      if(!slProt)
      {
         reasonOut = "LOCK_UNPROTECTED_ACTIVE";
         return false;
      }
   }
   int otTotal = OrdersTotal();
   for(int i = 0; i < otTotal; i++)
   {
      ulong otkt = OrderGetTicket(i);
      if(otkt == 0 || !OrderSelect(otkt)) continue;
      if(OrderGetString(ORDER_SYMBOL) != sym) continue;

      ENUM_ORDER_TYPE ot = (ENUM_ORDER_TYPE)OrderGetInteger(ORDER_TYPE);
      if(ot != ORDER_TYPE_BUY_LIMIT && ot != ORDER_TYPE_BUY_STOP &&
         ot != ORDER_TYPE_SELL_LIMIT && ot != ORDER_TYPE_SELL_STOP)
         continue;

      bool ordIsBuy = (ot == ORDER_TYPE_BUY_LIMIT || ot == ORDER_TYPE_BUY_STOP);
      bool sameDir  = (reqType == ORDER_TYPE_BUY) ? ordIsBuy : !ordIsBuy;
      if(!sameDir)
      {
         reasonOut = "LOCK_OPPOSITE_PENDING_ORDER";
         return false;
      }
   }
   return true;
}

bool IsPositionOwnedByMagic(const ulong posId, const ulong magic)
{
   if(posId == 0) return false;
   if(!HistorySelectByPosition(posId)) return false;
   int cnt = HistoryDealsTotal();
   for(int i = 0; i < cnt; i++)
   {
      ulong d = HistoryDealGetTicket(i);
      if(d == 0) continue;
      if((ENUM_DEAL_ENTRY)HistoryDealGetInteger(d, DEAL_ENTRY) == DEAL_ENTRY_IN &&
         (ulong)HistoryDealGetInteger(d, DEAL_MAGIC) == magic)
         return true;
   }
   return false;
}

int OnInit()
{
   ZeroMemory(g_lastFv);
   ArrayInitialize(g_closedDealRing, 0);
   g_closedDealRingPos = 0;
   g_lastDiag.state = "INIT";

   InitDefaultRuntimeConfig(g_rtCfg);
   LoadRuntimeConfigFromFile(g_rtCfg);

   string sym = (StringLen(InpSymbolOverride) > 0) ? InpSymbolOverride : _Symbol;
   if(!IsXauSymbol(sym))
   {
      PrintFormat("[QS6_PURE_ERR] Pure EA dikhususkan hanya untuk XAUUSD/GOLD (symbol=%s ditolak).", sym);
      return INIT_PARAMETERS_INCORRECT;
   }

   if(!g_md.Init(sym)) return INIT_FAILED;
   if(!g_fe.Init(sym)) return INIT_FAILED;
   datetime utcNow = g_md.NowUtc();
   g_se.Init();
   g_qg.Init();
   g_rm.Init(sym, utcNow);
   g_pm.Init(sym);
   g_ex.Init(sym);
   g_dm.Init();

   g_md.SetWeekendOnly(g_rtCfg.weekendOnly);
   g_rm.SetLotOverrides(g_rtCfg.lotTurbo, g_rtCfg.lotBoost, g_rtCfg.lotNormal);
   g_pm.LoadState(g_openMeta, g_openMetaCount);

   EventSetTimer(5);
   g_lastStatus = "READY_PURE_EA_XAU";
   PrintFormat("[QS6_PURE_INIT] QUANT-STACK V6.2 PURE EA (XAUUSD Only, Rule-Only) ready | sym=%s | magic=%I64u",
               sym, InpMagicNumber);
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   EventKillTimer();
   g_fe.Release();
   Comment("");
}

void OnTradeTransaction(const MqlTradeTransaction &trans, const MqlTradeRequest &request, const MqlTradeResult &result)
{
   if(trans.type != TRADE_TRANSACTION_DEAL_ADD) return;
   ulong dealTicket = trans.deal;
   if(dealTicket == 0 || !HistoryDealSelect(dealTicket)) return;
   if(HistoryDealGetString(dealTicket, DEAL_SYMBOL) != g_md.SymbolName()) return;
   if((ENUM_DEAL_ENTRY)HistoryDealGetInteger(dealTicket, DEAL_ENTRY) != DEAL_ENTRY_OUT) return;
   if(IsCloseDealProcessed(dealTicket)) return;

   ulong  dealMagic = (ulong)HistoryDealGetInteger(dealTicket, DEAL_MAGIC);
   ulong  posId     = (ulong)HistoryDealGetInteger(dealTicket, DEAL_POSITION_ID);
   double netPl     = HistoryDealGetDouble(dealTicket, DEAL_PROFIT) +
                      HistoryDealGetDouble(dealTicket, DEAL_SWAP) +
                      HistoryDealGetDouble(dealTicket, DEAL_COMMISSION);
   double lot       = HistoryDealGetDouble(dealTicket, DEAL_VOLUME);
   double closePx   = HistoryDealGetDouble(dealTicket, DEAL_PRICE);
   string cmt       = HistoryDealGetString(dealTicket, DEAL_COMMENT);
   ENUM_DEAL_TYPE dealType     = (ENUM_DEAL_TYPE)HistoryDealGetInteger(dealTicket, DEAL_TYPE);
   ENUM_DEAL_REASON dealReason = (ENUM_DEAL_REASON)HistoryDealGetInteger(dealTicket, DEAL_REASON);
   string origDir   = (dealType == DEAL_TYPE_SELL) ? "BUY" : "SELL";

   double initRisk = 50.0, openPx = 0.0, slipPips = 0.0;
   long groupId = 0; int layerIdx = 1; datetime entryUtc = 0;
   string playbook = "PURE_EA"; bool wasBe = false; bool inMeta = false;
   for(int i = 0; i < g_openMetaCount; i++)
   {
      if(g_openMeta[i].ticket == posId)
      {
         initRisk = g_openMeta[i].riskMoney; groupId = g_openMeta[i].groupId;
         layerIdx = g_openMeta[i].layerIndex; openPx = g_openMeta[i].entryPrice;
         entryUtc = g_openMeta[i].entryUtc; playbook = g_openMeta[i].playbook;
         wasBe = g_openMeta[i].beMoved; slipPips = g_openMeta[i].entrySlipPips;
         inMeta = true; break;
      }
   }

   bool owned = (dealMagic == InpMagicNumber) || inMeta ||
                (dealMagic == 0 && IsPositionOwnedByMagic(posId, InpMagicNumber));
   if(!owned) return;
   if(posId > 0 && g_tj.IsPositionLogged(posId)) { MarkCloseDealProcessed(dealTicket); return; }
   MarkCloseDealProcessed(dealTicket);

   datetime utcNow = g_md.NowUtc();
   int durationSec = (entryUtc > 0 && utcNow >= entryUtc) ? (int)(utcNow - entryUtc) : 0;
   double rMult    = (initRisk > 1e-6) ? (netPl / initRisk) : 0.0;

   string outcome = "CLOSED";
   string cmtLow = cmt; StringToLower(cmtLow);
   if(dealReason == DEAL_REASON_TP || StringFind(cmtLow, "[tp") >= 0) outcome = "TP_HIT";
   else if(dealReason == DEAL_REASON_SL || StringFind(cmtLow, "[sl") >= 0) outcome = (netPl >= 0.0 || wasBe) ? "SL_PLUS_BE" : "SL_HIT";
   else if(dealReason == DEAL_REASON_EXPERT) outcome = (netPl >= 0.0) ? "EA_HARVEST_PROFIT" : "TIME_STOP";
   else outcome = "MANUAL_CLOSE";

   g_rm.OnClosedTrade(netPl, initRisk, utcNow, groupId, false);
   g_qg.OnPlaybookClosed(playbook, rMult, utcNow);
   g_tj.LogClosedDeal(posId, utcNow, g_md.SymbolName(), lot, netPl, initRisk, cmt,
                      playbook, origDir, openPx, closePx, durationSec, outcome, slipPips);

   QS6DailyPaceState paceAfter = g_rm.GetDailyPaceState();
   g_ev.LogClose(utcNow, posId, groupId, layerIdx, g_md.SymbolName(), origDir, lot,
                 openPx, closePx, netPl, initRisk, rMult, outcome, playbook, durationSec,
                 AccountInfoDouble(ACCOUNT_BALANCE), AccountInfoDouble(ACCOUNT_EQUITY),
                 paceAfter.realizedPLToday, cmt);

   if(groupId > 0) g_pm.MarkGroupClosed(groupId);
   if(InpPureEaAutoBeL2OnL1Tp && groupId > 0 && netPl > 0.0 &&
      (dealReason == DEAL_REASON_TP || outcome == "TP_HIT" || netPl >= 0.5 * initRisk))
      g_pm.ProtectGroupToBreakeven(groupId, g_openMeta, g_openMetaCount);

   g_pm.RemoveByTicket(posId, g_openMeta, g_openMetaCount);
}

void OnTimer()
{
   if(MQLInfoInteger(MQL_TESTER)) return;
   LoadRuntimeConfigFromFile(g_rtCfg);
   g_md.SetWeekendOnly(g_rtCfg.weekendOnly);
   g_rm.SetLotOverrides(g_rtCfg.lotTurbo, g_rtCfg.lotBoost, g_rtCfg.lotNormal);
   datetime utcNow = g_md.NowUtc();
   g_rm.RefreshDailyPaceState(utcNow);
   g_dm.Update(utcNow, g_md.SymbolName(), g_md.ClassifySessionUtc(utcNow), g_lastReg, g_lastFv,
               g_openMetaCount, g_lastQualScore, g_lastStatus, g_rm.GetDailyPaceState(),
               "PURE_EA", "QUANT-STACK V6.2 PURE EA (XAUUSD)", g_rtCfg.lotPureEa,
               g_openMeta, g_openMetaCount, g_lastDiag, g_rtCfg, false);
}

void OnTick()
{
   if(g_openMetaCount > 0 || PositionsTotal() > 0)
   {
      double liveAtr = g_lastFv.valid
                       ? ((InpSignalTimeframe == PERIOD_M1) ? MathMax(0.80, g_lastFv.m5AtrPrice)
                          : ((InpSignalTimeframe == PERIOD_M5) ? MathMax(0.80, g_lastFv.m5AtrPrice)
                             : g_lastFv.m15AtrPrice))
                       : 2.50;
      g_pm.ManageIntrabarFastProtection(liveAtr, g_openMeta, g_openMetaCount);
   }

   datetime m5OpenUtc = 0, m5CloseUtc = 0;
   if(!g_md.CheckNewClosedSignalBar(InpSignalTimeframe, m5OpenUtc, m5CloseUtc))
      return;

   LoadRuntimeConfigFromFile(g_rtCfg);
   g_md.SetWeekendOnly(g_rtCfg.weekendOnly);
   g_rm.SetLotOverrides(g_rtCfg.lotTurbo, g_rtCfg.lotBoost, g_rtCfg.lotNormal);
   g_rm.RefreshDailyPaceState(m5CloseUtc);

   QS6FeatureVector fv;
   if(!g_fe.ComputeOnClosedBar(g_md, m5OpenUtc, m5CloseUtc, fv, false))
      return;
   g_lastFv = fv;
   g_lastReg = g_rd.Classify(fv);

   double sigClose = iClose(g_md.SymbolName(), InpSignalTimeframe, 1);
   if(sigClose <= 0.0) sigClose = fv.closePrice;
   double sigAtr = (InpSignalTimeframe == PERIOD_M1) ? MathMax(0.35, fv.m1AtrPrice)
                 : ((InpSignalTimeframe == PERIOD_M5) ? MathMax(0.60, fv.m5AtrPrice) : fv.m15AtrPrice);
   g_pm.ManageOnClosedM15Bar(m5CloseUtc, sigClose, sigAtr, g_openMeta, g_openMetaCount);

   string sym = g_md.SymbolName();
   if(!IsXauSymbol(sym)) return;
   if(g_rtCfg.pauseEa || !g_rtCfg.enablePureEa || !HasAnyPureEaPlaybookEnabled(g_rtCfg)) return;
   if(g_md.IsUsdNewsShieldActive(m5CloseUtc)) return;
   double eaSpBase = (!MQLInfoInteger(MQL_TESTER) && InpPureEaMaxSpreadPips > 0.0) ? InpPureEaMaxSpreadPips : InpMaxSpreadPips;
   double spLimit  = MathMax(eaSpBase, fv.rollingMedSpread * InpMaxSpreadMedianMult);
   if(fv.spreadPips > spLimit) return;
   if(g_lastEntryUtc > 0 && (m5CloseUtc - g_lastEntryUtc) < InpMinSignalGapMinutes * 60) return;

   QS6DailyPaceState pace = g_rm.GetDailyPaceState();
   if(pace.lossLimitReachedToday || g_rm.IsGlobalHalted()) return;

   g_se.SetSlTpOverrides(g_rtCfg.minSlPips, g_rtCfg.maxSlPips, g_rtCfg.tp2R);
   QS6SignalCandidate cands[];
   int candCnt = g_se.EvaluateCandidates(g_md, fv, g_lastReg, cands, pace.paceMode, g_rtCfg, false);
   if(candCnt <= 0) return;

   QS6SignalCandidate sig;
   int agreeCnt = 0;
   if(!g_sa.Resolve(cands, candCnt, sig, agreeCnt) || !sig.valid) return;

   string lockReason = "";
   if(!CheckSymbolBeDirectionLock(sym, sig.orderType, lockReason)) return;

   QS6MLResponse qResp;
   if(!g_qg.Evaluate(g_md, fv, sig, agreeCnt, pace.paceMode, m5CloseUtc, qResp, false) || qResp.verdict != "ALLOW")
      return;
   g_lastQualScore = qResp.calibratedProb;

   double lotL1 = 0.0, lotL2 = 0.0, riskL1 = 0.0, riskL2 = 0.0;
   int layers = 1;
   string riskReason = "";
   double eaLotOverride = (g_rtCfg.lotPureEa > 0.0) ? g_rtCfg.lotPureEa : 0.0;
   int reqEaLayers = MQLInfoInteger(MQL_TESTER) ? MathMax(1, InpEntryLayers) : MathMax(1, InpPureEaEntryLayers);
   if(!g_rm.ApproveAndSize(m5CloseUtc, sig, fv.vals[19], qResp.suggestedEdgeMult, g_openMeta, g_openMetaCount,
                           lotL1, lotL2, riskL1, riskL2, layers, riskReason, reqEaLayers, eaLotOverride))
      return;

   long entryGroupId = (long)m5CloseUtc;
   ulong firstTicket = 0;
   int executedCount = 0;
   double effTp1R = (g_rtCfg.tp1R >= 0.25) ? g_rtCfg.tp1R : InpLayer1TpR;

   for(int lyr = 1; lyr <= layers; lyr++)
   {
      ulong ticket = 0; double fillPx = 0.0, slDist = 0.0; string execErr = "";
      double lyrLot  = (lyr == 1) ? lotL1 : lotL2;
      double lyrRisk = (lyr == 1) ? riskL1 : riskL2;
      double lyrTpPips = (layers == 2 && lyr == 1) ? NormalizeDouble(sig.slPips * effTp1R, 1) : sig.tpPips;
      string fullReason = StringFormat("[PURE EA XAU] %s | %s", sig.reasonDetail, qResp.errorReason);
      bool useExactTp = (lyrTpPips > 0.0 && lyrTpPips < sig.slPips);
      if(g_ex.ExecuteOrderLayer(sig, lyrLot, lyrTpPips, lyr, layers, firstTicket, ticket, fillPx, slDist, execErr, 0.0, 0.0, useExactTp))
      {
         if(lyr == 1) firstTicket = ticket;
         executedCount++;
         g_lastEntryUtc = m5CloseUtc;
         g_pm.RegisterNew(ticket, m5CloseUtc, fillPx, slDist, lyrRisk, sig.playbook, g_openMeta, g_openMetaCount,
                          entryGroupId, lyr, "PURE_EA", sig.reason, fullReason, g_ex.LastSlippagePips());
         QS6SignalCandidate sigLayer = sig; sigLayer.tpPips = lyrTpPips;
         g_tj.LogSignalAndDecision(sigLayer, "EXECUTED", lyrLot, lyrRisk, "PURE_EA", ticket, fullReason);
      }
   }
   if(executedCount > 0)
   {
      g_rm.OnExecutedEntry(executedCount, m5CloseUtc);
      g_lastStatus = StringFormat("PURE_EA_%s(%dL)", sig.direction, executedCount);
   }
}
//+------------------------------------------------------------------+
