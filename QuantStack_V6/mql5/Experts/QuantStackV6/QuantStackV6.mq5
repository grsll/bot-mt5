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
QS6DecisionDiag     g_lastDiag;
datetime            g_lastBarDecisionUtc = 0;

void RefreshLiveDecisionDiag(const datetime utcNow, const ENUM_QS6_SESSION sess, const bool preserveRecentEvent = true)
{
   if(MQLInfoInteger(MQL_TESTER)) return;

   QS6DailyPaceState pace = g_rm.GetDailyPaceState();
   string gearStr = g_rm.PaceModeShortName();
   double gearLot = g_rm.GetActiveFixedLotPerLayer();
   double effThr  = g_rm.GetEffectiveMlThreshold(InpTesterDecisionThr);
   int    effGapSec = g_rm.GetEffectiveMinGapMinutes() * 60;
   int    slCoolSec = g_rm.GetConsecSlCooldownSec(utcNow);
   int    gapRemSec = (effGapSec > 0 && g_lastEntryUtc > 0 && (utcNow - g_lastEntryUtc) < effGapSec)
                      ? (int)(effGapSec - (utcNow - g_lastEntryUtc)) : 0;

   g_lastDiag.updatedUtc  = utcNow;
   g_lastDiag.cooldownSec = MathMax(slCoolSec, gapRemSec);

   // Default gate summaries
   g_lastDiag.dailyGate = StringFormat("PASS: Gigi %s (Today %+.2f | Lot 2x%.2f)", gearStr, pace.totalPLToday, gearLot);
   g_lastDiag.mlGate    = StringFormat("STANDBY: Ambang ML >= %.0f%% (Gigi %s)", effThr * 100.0, gearStr);
   g_lastDiag.riskGate  = (g_openMetaCount > 0)
      ? StringFormat("ACTIVE: %d layer terbuka (Maks %d grup searah)", g_openMetaCount, g_rm.GetEffectiveMaxSameDir())
      : StringFormat("PASS: Eksposur 0 posisi | Siap 2x%.2f lot", gearLot);

   // Top-priority daily locks & cooldowns
   if(InpEnableDailyPacing && pace.targetReachedToday)
   {
      g_lastDiag.state       = "DAILY_LOCKED";
      g_lastDiag.gateCode    = "DAILY_TARGET_500_LOCKED";
      g_lastDiag.headline    = StringFormat("Target Harian +%.0f Tercapai - Entry Baru Dikunci Sampai Pergantian Hari", InpDailyTargetMax);
      g_lastDiag.detail      = StringFormat("Total P/L hari ini (%+.2f) telah mencapai target maksimum +%.0f. EA mengunci keuntungan dan berhenti membuka posisi baru hingga hari server berikutnya.", pace.totalPLToday, InpDailyTargetMax);
      g_lastDiag.dailyGate   = StringFormat("LOCKED: Target harian +%.0f tercapai (%+.2f)", InpDailyTargetMax, pace.totalPLToday);
      g_lastDiag.sessionGate = "STANDBY: Menunggu hari perdagangan baru";
      g_lastDiag.regimeGate  = "STANDBY: Target harian terkunci";
      g_lastDiag.setupGate   = "STANDBY: Tidak memindai entry baru";
      return;
   }
   if(InpEnableDailyPacing && pace.floorHitToday)
   {
      g_lastDiag.state       = "DAILY_LOCKED";
      g_lastDiag.gateCode    = "DAILY_PROFIT_FLOOR_LOCKED";
      g_lastDiag.headline    = StringFormat("Profit Ratchet Terkunci (+%.0f) - Mengamankan Profit Harian", pace.activeFloorPL);
      g_lastDiag.detail      = StringFormat("Setelah menyentuh puncak harian %+.2f, proteksi Profit Ratchet mengunci lantai minimum +%.0f (Realized %+.2f) agar profit hari ini tidak kembali ke pasar.", pace.peakPLToday, pace.activeFloorPL, pace.realizedPLToday);
      g_lastDiag.dailyGate   = StringFormat("LOCKED: Lantai profit +%.0f aktif", pace.activeFloorPL);
      g_lastDiag.sessionGate = "STANDBY: Menunggu hari perdagangan baru";
      g_lastDiag.regimeGate  = "STANDBY: Profit harian diamankan";
      g_lastDiag.setupGate   = "STANDBY: Tidak memindai entry baru";
      return;
   }
   if(pace.lossLimitReachedToday || g_rm.IsGlobalHalted())
   {
      g_lastDiag.state       = "DAILY_LOCKED";
      g_lastDiag.gateCode    = "DAILY_LOSS_LIMIT_HALT";
      g_lastDiag.headline    = "Proteksi Batas Drawdown Harian Aktif - Entry Baru Dihentikan";
      g_lastDiag.detail      = "Circuit breaker ekuitas menahan pembukaan posisi baru untuk melindungi modal akun.";
      g_lastDiag.dailyGate   = "BLOCK: Batas rugi harian tercapai";
      g_lastDiag.sessionGate = "STANDBY: Circuit breaker aktif";
      g_lastDiag.regimeGate  = "STANDBY: Proteksi modal";
      g_lastDiag.setupGate   = "STANDBY: Entry dihentikan";
      return;
   }
   if(slCoolSec > 0)
   {
      g_lastDiag.state       = "WAIT_COOLDOWN";
      g_lastDiag.gateCode    = "CONSEC_SL_COOLDOWN";
      g_lastDiag.headline    = StringFormat("Belum Entry: Jeda Proteksi SL Beruntun (%dm %ds tersisa)", slCoolSec / 60, slCoolSec % 60);
      g_lastDiag.detail      = StringFormat("Tercatat %dx SL beruntun. EA beristirahat sementara agar tidak memaksakan entry di kondisi pasar yang sedang choppy.", g_rm.GetConsecSLCount());
      g_lastDiag.dailyGate   = StringFormat("WAIT: Cooldown SL %dm %ds", slCoolSec / 60, slCoolSec % 60);
      return;
   }
   if(gapRemSec > 0)
   {
      string sSt = "", sCd = "", sHl = "", sDt = "", sSg = "", sRg = "", sPg = "";
      QS6FeatureVector fvTmp = g_lastFv;
      fvTmp.sessionId = sess;
      g_se.DiagnoseNoSignal(g_md, fvTmp, g_lastReg, g_rm.CurrentPaceMode(), sSt, sCd, sHl, sDt, sSg, sRg, sPg);
      g_lastDiag.sessionGate = sSg;
      g_lastDiag.regimeGate  = sRg;
      g_lastDiag.setupGate   = "STANDBY: Menunggu jeda antar-entry selesai";
      g_lastDiag.state       = "WAIT_COOLDOWN";
      g_lastDiag.gateCode    = "INTER_ENTRY_COOLDOWN";
      g_lastDiag.headline    = StringFormat("Jeda Antar-Entry Aktif (%dm %ds tersisa di Mode %s)", gapRemSec / 60, gapRemSec % 60, gearStr);
      g_lastDiag.detail      = StringFormat("Baru saja mengeksekusi posisi. Mode %s mewajibkan jeda minimal %d menit antar-entry agar tidak menumpuk risiko pada impuls harga yang sama.", gearStr, g_rm.GetEffectiveMinGapMinutes());
      g_lastDiag.dailyGate   = StringFormat("WAIT: Cooldown entry %dm %ds", gapRemSec / 60, gapRemSec % 60);
      return;
   }

   // Keep recent bar-close event (ENTERED / BLOCKED_ML / BLOCKED_RISK) visible during the current 5-min bar
   int barSec = PeriodSeconds(InpSignalTimeframe);
   if(barSec <= 0) barSec = 300;
   if(preserveRecentEvent && g_lastBarDecisionUtc > 0 && (utcNow - g_lastBarDecisionUtc) < barSec &&
      (g_lastDiag.state == "ACTIVE_ENTRY" || g_lastDiag.state == "BLOCKED_ML" || g_lastDiag.state == "BLOCKED_RISK"))
   {
      return;
   }

   QS6FeatureVector fvSnap = g_lastFv;
   fvSnap.sessionId = sess;
   ENUM_QS6_REGIME regSnap = fvSnap.valid ? g_rd.Classify(fvSnap) : g_lastReg;
   g_lastReg = regSnap;

   string stOut = "", cdOut = "", hlOut = "", dtOut = "", sgOut = "", rgOut = "", pgOut = "";
   g_se.DiagnoseNoSignal(g_md, fvSnap, regSnap, g_rm.CurrentPaceMode(), stOut, cdOut, hlOut, dtOut, sgOut, rgOut, pgOut);
   g_lastDiag.state       = stOut;
   g_lastDiag.gateCode    = cdOut;
   g_lastDiag.headline    = hlOut;
   g_lastDiag.detail      = dtOut;
   g_lastDiag.sessionGate = sgOut;
   g_lastDiag.regimeGate  = rgOut;
   g_lastDiag.setupGate   = pgOut;
}

void PushDiagnostics(const datetime utcNow, const ENUM_QS6_SESSION sess, const bool forceWrite = false, const bool preserveRecentEvent = true)
{
   g_rm.RefreshDailyPaceState(utcNow);
   RefreshLiveDecisionDiag(utcNow, sess, preserveRecentEvent);
   g_dm.Update(utcNow, g_md.SymbolName(), sess, g_lastReg, g_lastFv, g_openMetaCount,
               g_lastMlProb, g_lastStatus, g_rm.GetDailyPaceState(),
               g_rm.PaceModeShortName(), g_rm.PaceModeBanner(),
               g_rm.GetActiveFixedLotPerLayer(), g_openMeta, g_openMetaCount, g_lastDiag, forceWrite);
}

int OnInit()
{
   ZeroMemory(g_lastFv);
   g_lastDiag.state = "INIT";
   g_lastBarDecisionUtc = 0;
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
   g_lastStatus = "READY_V6_" + g_rm.PaceModeShortName();
   PushDiagnostics(utcNow, g_md.ClassifySessionUtc(utcNow), true, false);
   PrintFormat("[QS6_INIT] QUANT-STACK V6.0 ready | sym=%s | magic=%I64u | pacing=%s (0->%.0f Turbo | %.0f->%.0f Boost | %.0f->%.0f Normal)",
               sym, InpMagicNumber, (InpEnableDailyPacing ? "ON" : "OFF"),
               InpDailyTargetBoost, InpDailyTargetBoost, InpDailyTargetNormal, InpDailyTargetNormal, InpDailyTargetMax);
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
   long   groupId  = 0;
   int    layerIdx = 0;
   for(int i = 0; i < g_openMetaCount; i++)
   {
      if(g_openMeta[i].ticket == posId)
      {
         initRisk = g_openMeta[i].riskMoney;
         groupId  = g_openMeta[i].groupId;
         layerIdx = g_openMeta[i].layerIndex;
         break;
      }
   }
   ENUM_DEAL_REASON dealReason = (ENUM_DEAL_REASON)HistoryDealGetInteger(dealTicket, DEAL_REASON);
   datetime utcNow = g_md.NowUtc();
   g_rm.OnClosedTrade(netPl, initRisk, utcNow, groupId);
   g_tj.LogClosedDeal(posId, utcNow, g_md.SymbolName(), lot, netPl, initRisk, cmt);
   if(InpAutoBeL2OnL1Tp && layerIdx == 1 && groupId > 0 && netPl > 0.0 &&
      (dealReason == DEAL_REASON_TP || netPl >= 0.5 * initRisk))
   {
      g_pm.ProtectGroupToBreakeven(groupId, g_openMeta, g_openMetaCount);
   }
   g_pm.RemoveByTicket(posId, g_openMeta, g_openMetaCount);
}

void OnTimer()
{
   datetime utcNow = g_md.NowUtc();
   PushDiagnostics(utcNow, g_md.ClassifySessionUtc(utcNow), false);
}

void OnTick()
{
   // 0. Live Intrabar Protection: Daily Max Basket Harvest, Profit Ratchet & 5s Fast SL+ / Trailing
   if(g_openMetaCount > 0)
   {
      string harvestReason = "";
      if(g_rm.ShouldHarvestOpenPositions(harvestReason))
      {
         g_pm.CloseAllPositions(harvestReason, g_openMeta, g_openMetaCount);
         datetime uNow = g_md.NowUtc();
         g_lastStatus = harvestReason;
         PushDiagnostics(uNow, g_md.ClassifySessionUtc(uNow), true);
         return;
      }
      double liveAtr = g_lastFv.valid
                       ? ((InpSignalTimeframe == PERIOD_M5) ? (0.60 * g_lastFv.m15AtrPrice) : g_lastFv.m15AtrPrice)
                       : 2.50;
      g_pm.ManageIntrabarFastProtection(liveAtr, g_openMeta, g_openMetaCount);
   }

   datetime barOpenUtc = 0, barCloseUtc = 0;
   if(!g_md.CheckNewClosedSignalBar(InpSignalTimeframe, barOpenUtc, barCloseUtc))
      return;

   g_rm.RefreshDailyPaceState(barCloseUtc);
   QS6DailyPaceState pace = g_rm.GetDailyPaceState();
   if(InpEnableDailyPacing && (pace.targetReachedToday || pace.floorHitToday))
   {
      g_lastStatus = pace.targetReachedToday ? "DAILY_TARGET_500_LOCKED" : "DAILY_PROFIT_FLOOR_LOCKED";
      PushDiagnostics(g_md.NowUtc(), g_md.ClassifySessionUtc(barCloseUtc), true);
      return;
   }

   QS6FeatureVector fv;
   if(!g_fe.ComputeOnClosedBar(g_md, barOpenUtc, barCloseUtc, fv))
   {
      g_lastStatus = "WAIT_DATA";
      return;
   }
   g_lastFv = fv;

   // 1. Always manage open positions first on every closed bar (using signal TF close & scaled ATR)
   double sigClose = iClose(g_md.SymbolName(), InpSignalTimeframe, 1);
   if(sigClose <= 0.0) sigClose = fv.closePrice;
   double sigAtr = (InpSignalTimeframe == PERIOD_M5) ? (0.60 * fv.m15AtrPrice) : fv.m15AtrPrice;
   g_pm.ManageOnClosedM15Bar(barCloseUtc, sigClose, sigAtr, g_openMeta, g_openMetaCount);

   // Gear-aware inter-entry cooldown
   int effGapMin = g_rm.GetEffectiveMinGapMinutes();
   if(effGapMin > 0 && g_lastEntryUtc > 0 && (barCloseUtc - g_lastEntryUtc) < effGapMin * 60)
   {
      g_lastStatus = StringFormat("COOLDOWN_%s", g_rm.PaceModeShortName());
      PushDiagnostics(g_md.NowUtc(), fv.sessionId, false);
      return;
   }

   // 2. Regime & Gear-Aware Strategy Evaluation
   ENUM_QS6_REGIME reg = g_rd.Classify(fv);
   g_lastReg = reg;
   QS6SignalCandidate cands[];
   int candCnt = g_se.EvaluateCandidates(g_md, fv, reg, cands, g_rm.CurrentPaceMode());
   QS6SignalCandidate sig;
   if(!g_sa.Resolve(cands, candCnt, sig))
   {
      g_lastStatus = StringFormat("SCAN_%s_S%d_R%d", g_rm.PaceModeShortName(), (int)fv.sessionId, (int)reg);
      PushDiagnostics(g_md.NowUtc(), fv.sessionId, true, false);
      return;
   }

   string gearStr = g_rm.PaceModeShortName();

   // 3. ML Gate (Mandatory FAILSAFE_BLOCK_ALL + Gear Selectivity Boost)
   QS6MLResponse mlResp;
   if(!g_ml.QueryPrediction(g_md.SymbolName(), fv, sig, barCloseUtc, mlResp))
   {
      g_lastStatus = "ML_FAILSAFE_BLOCK:" + mlResp.errorReason;
      g_lastBarDecisionUtc   = g_md.NowUtc();
      g_lastDiag.state       = "BLOCKED_ML";
      g_lastDiag.gateCode    = "ML_FAILSAFE_BLOCK";
      g_lastDiag.headline    = StringFormat("Belum Entry: Setup %s %s Muncul, Ditahan ML Fail-Safe (%s)", sig.playbook, sig.direction, mlResp.errorReason);
      g_lastDiag.detail      = StringFormat("Sinyal teknikal valid (%s), tetapi koneksi ke ML Sidecar gagal/timeout (%s). Kebijakan FAILSAFE_BLOCK_ALL menahan entry demi keamanan modal.", sig.reasonDetail, mlResp.errorReason);
      g_lastDiag.sessionGate = "PASS: Sesi aktif";
      g_lastDiag.regimeGate  = "PASS: Regime & Spread valid";
      g_lastDiag.setupGate   = "PASS: " + sig.reason + " (" + sig.direction + ")";
      g_lastDiag.mlGate      = "BLOCK: Fail-Safe (" + mlResp.errorReason + ")";
      g_tj.LogSignalAndDecision(sig, mlResp, "BLOCKED_ML_FAILSAFE", 0.0, 0.0, gearStr, 0.0, 0);
      PushDiagnostics(g_md.NowUtc(), fv.sessionId, true, true);
      PrintFormat("[QS6_BLOCK] %s | %s", sig.signalId, mlResp.errorReason);
      return;
   }
   g_lastMlProb = mlResp.calibratedProb;
   double effMlThr = g_rm.GetEffectiveMlThreshold(mlResp.decisionThreshold);
   if(mlResp.verdict != "ALLOW" || mlResp.calibratedProb < effMlThr)
   {
      g_lastStatus = StringFormat("ML_VETO_%s(%.3f<%.2f)", gearStr, mlResp.calibratedProb, effMlThr);
      g_lastBarDecisionUtc   = g_md.NowUtc();
      g_lastDiag.state       = "BLOCKED_ML";
      g_lastDiag.gateCode    = "ML_PROB_BELOW_THRESHOLD";
      g_lastDiag.headline    = StringFormat("Belum Entry: Sinyal %s %s Ditolak ML Gate (Prob %.1f%% < %.1f%%)", sig.direction, sig.reason, mlResp.calibratedProb * 100.0, effMlThr * 100.0);
      g_lastDiag.detail      = StringFormat("Setup teknikal terdeteksi (%s), namun model ML memprediksi peluang menang %.1f%% yang masih di bawah ambang minimum %.1f%% untuk gigi %s.", sig.reasonDetail, mlResp.calibratedProb * 100.0, effMlThr * 100.0, gearStr);
      g_lastDiag.sessionGate = "PASS: Sesi aktif";
      g_lastDiag.regimeGate  = "PASS: Regime & Spread valid";
      g_lastDiag.setupGate   = "PASS: " + sig.reason + " (" + sig.direction + ")";
      g_lastDiag.mlGate      = StringFormat("VETO: Prob %.1f%% < %.1f%%", mlResp.calibratedProb * 100.0, effMlThr * 100.0);
      g_tj.LogSignalAndDecision(sig, mlResp, "ML_VETO", 0.0, 0.0, gearStr, effMlThr, 0);
      PushDiagnostics(g_md.NowUtc(), fv.sessionId, true, true);
      return;
   }

   // 4. Risk Manager (Final MQL5 Authority + Gear Lot Sizing)
   double lotL1 = 0.0, lotL2 = 0.0, riskL1 = 0.0, riskL2 = 0.0;
   int    layers = 1;
   string riskReason = "";
   if(!g_rm.ApproveAndSize(barCloseUtc, sig, fv.vals[19], mlResp.suggestedEdgeMult,
                           g_openMeta, g_openMetaCount, lotL1, lotL2, riskL1, riskL2, layers, riskReason))
   {
      g_lastStatus = "RISK_BLOCK:" + riskReason;
      g_lastBarDecisionUtc   = g_md.NowUtc();
      g_lastDiag.state       = "BLOCKED_RISK";
      g_lastDiag.gateCode    = "RISK_" + riskReason;
      g_lastDiag.headline    = StringFormat("Belum Entry: Setup & ML Lolos (%.1f%%), Ditahan Risk Guard (%s)", mlResp.calibratedProb * 100.0, riskReason);
      g_lastDiag.detail      = StringFormat("Sinyal %s %s (%s) lolos ML Gate %.1f%% >= %.1f%%, namun Risk Manager menahan pembukaan posisi baru karena aturan %s.", sig.direction, sig.reason, sig.reasonDetail, mlResp.calibratedProb * 100.0, effMlThr * 100.0, riskReason);
      g_lastDiag.sessionGate = "PASS: Sesi aktif";
      g_lastDiag.regimeGate  = "PASS: Regime & Spread valid";
      g_lastDiag.setupGate   = "PASS: " + sig.reason + " (" + sig.direction + ")";
      g_lastDiag.mlGate      = StringFormat("PASS: Prob %.1f%% >= %.1f%%", mlResp.calibratedProb * 100.0, effMlThr * 100.0);
      g_lastDiag.riskGate    = "BLOCK: " + riskReason;
      g_tj.LogSignalAndDecision(sig, mlResp, riskReason, 0.0, 0.0, gearStr, effMlThr, 0);
      PushDiagnostics(g_md.NowUtc(), fv.sessionId, true, true);
      return;
   }

   // 5. Execution Engine (1 or 2 Layers with Split TP1/TP2)
   long   entryGroupId  = (long)barCloseUtc;
   ulong  firstTicket   = 0;
   int    executedCount = 0;
   string lastErr       = "";
   for(int lyr = 1; lyr <= layers; lyr++)
   {
      ulong  ticket = 0;
      double fillPx = 0.0, slDist = 0.0;
      string execErr = "";
      double lyrLot  = (lyr == 1) ? lotL1 : lotL2;
      double lyrRisk = (lyr == 1) ? riskL1 : riskL2;
      double lyrTpPips = (layers == 2 && lyr == 1) ? NormalizeDouble(sig.slPips * InpLayer1TpR, 1) : sig.tpPips;
      string lyrRole = (layers == 2)
         ? ((lyr == 1) ? StringFormat("Layer 1 TP1 Cepat (%.1fR = %.1fp)", InpLayer1TpR, lyrTpPips)
                       : StringFormat("Layer 2 Runner TP2 (%.2fR = %.1fp, Auto SL+ +%.2fR saat TP1)", InpActiveTpRR, lyrTpPips, InpLayer2LockFracOnTp1))
         : StringFormat("Single Layer TP (%.1fp)", lyrTpPips);
      string fullEntryReason = StringFormat("%s | ML %.1f%% >= %.1f%% | Mode %s | %s",
                                            sig.reasonDetail, mlResp.calibratedProb * 100.0, effMlThr * 100.0, gearStr, lyrRole);
      if(g_ex.ExecuteOrderLayer(sig, lyrLot, lyrTpPips, lyr, layers, firstTicket, ticket, fillPx, slDist, execErr))
      {
         if(lyr == 1) firstTicket = ticket;
         executedCount++;
         g_lastEntryUtc = barCloseUtc;
         g_pm.RegisterNew(ticket, barCloseUtc, fillPx, slDist, lyrRisk, sig.playbook, g_openMeta, g_openMetaCount,
                          entryGroupId, lyr, gearStr, mlResp.calibratedProb, effMlThr, sig.reason, fullEntryReason);
         QS6SignalCandidate sigLayer = sig;
         sigLayer.tpPips = lyrTpPips;
         g_tj.LogSignalAndDecision(sigLayer, mlResp, "EXECUTED", lyrLot, lyrRisk, gearStr, effMlThr, ticket, fullEntryReason);
      }
      else
      {
         lastErr = execErr;
         g_tj.LogSignalAndDecision(sig, mlResp, "EXEC_ERR:" + execErr, lyrLot, lyrRisk, gearStr, effMlThr, 0, fullEntryReason);
      }
   }
   if(executedCount > 0)
   {
      g_rm.OnExecutedEntry(executedCount, barCloseUtc);
      g_lastStatus = (layers == 2 && executedCount == 2)
         ? StringFormat("ENTERED_%s_%s(%.2f+%.2f)", gearStr, sig.direction, lotL1, lotL2)
         : StringFormat("ENTERED_%s_%s(1Lx%.2f)", gearStr, sig.direction, lotL1);
      g_lastBarDecisionUtc   = g_md.NowUtc();
      g_lastDiag.state       = "ACTIVE_ENTRY";
      g_lastDiag.gateCode    = "ENTERED_" + sig.direction + "_" + sig.reason;
      g_lastDiag.headline    = StringFormat("ENTRY DIEKSEKUSI: %s %s (%d Layer | Total %.2f Lot | Mode %s)",
                                            sig.direction, sig.reason, executedCount, (executedCount == 2 ? lotL1 + lotL2 : lotL1), gearStr);
      g_lastDiag.detail      = StringFormat("Alasan Entry: %s. Lolos ML Gate %.1f%% (ambang %.1f%%) & Risk Sizing Mode %s (SL %.1fp, TP1 %.1fp / TP2 %.1fp).",
                                            sig.reasonDetail, mlResp.calibratedProb * 100.0, effMlThr * 100.0, gearStr,
                                            sig.slPips, NormalizeDouble(sig.slPips * InpLayer1TpR, 1), sig.tpPips);
      g_lastDiag.sessionGate = "PASS: Sesi aktif";
      g_lastDiag.regimeGate  = "PASS: Regime & Spread valid";
      g_lastDiag.setupGate   = "PASS: " + sig.reason + " (" + sig.direction + ")";
      g_lastDiag.mlGate      = StringFormat("PASS: Prob %.1f%% >= %.1f%%", mlResp.calibratedProb * 100.0, effMlThr * 100.0);
      g_lastDiag.riskGate    = StringFormat("EXECUTED: %dL (%.2f lot)", executedCount, (executedCount == 2 ? lotL1 + lotL2 : lotL1));
   }
   else
      g_lastStatus = "EXEC_ERR:" + lastErr;
   PushDiagnostics(g_md.NowUtc(), fv.sessionId, true, true);
}
//+------------------------------------------------------------------+
