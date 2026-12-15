//+------------------------------------------------------------------+
//|                                                 QuantStackV6.mq5 |
//|   QUANT-STACK V6.2 DUAL SYSTEM: TG Copier + Pure EA (XAUUSD)     |
//|   Priority: Group 1 > Pure EA (XAUUSD) > Group 2 | BE+ Lock      |
//+------------------------------------------------------------------+
#property copyright "QUANT-STACK V6.2 DUAL SYSTEM"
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
#include <QuantStackV6/SignalCommandBridge.mqh>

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
CSignalCommandBridge g_ext;
datetime             g_lastExtPollSrv = 0;
datetime             g_lastPureEaEntryUtc = 0;

QS6PositionMeta     g_openMeta[];
int                 g_openMetaCount = 0;
QS6FeatureVector    g_lastFv;
ENUM_QS6_REGIME     g_lastReg       = REGIME_CHAOTIC_EVENT;
double              g_lastQualScore = 0.0;
string              g_lastStatus    = "INIT";
datetime            g_lastEntryUtc  = 0;
string              g_lastCloseOutcome = "";
datetime            g_lastCloseUtc     = 0;
string              g_lastCloseDir     = "";
QS6DecisionDiag     g_lastDiag;
datetime            g_lastBarDecisionUtc = 0;
QS6RuntimeConfig    g_rtCfg;
string              g_lastPureEaDiagNote = "";
string              g_lastAlertCode = "";
long                g_lastAlertDay  = -1;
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

string BuildActiveStrategiesCsv(const QS6RuntimeConfig &cfg)
{
   string s = "";
   if(cfg.enableTgCopier) s += "TG_SIGNAL_COPIER";
   if(cfg.enablePureEa && IsXauSymbol(g_md.SymbolName()))
   {
      if(cfg.enablePbA) { if(StringLen(s) > 0) s += ","; s += "PB_A_SESSION_BREAKOUT"; }
      if(cfg.enablePbB) { if(StringLen(s) > 0) s += ","; s += "PB_B_TREND_PULLBACK"; }
      if(cfg.enablePbF) { if(StringLen(s) > 0) s += ","; s += "PB_F_FIBO_RETRACE"; }
      if(cfg.enablePbG) { if(StringLen(s) > 0) s += ","; s += "PB_G_SNR_BOUNCE"; }
      if(cfg.enableS02) { if(StringLen(s) > 0) s += ","; s += "S02_EMA_RIBBON_PB"; }
      if(cfg.enableS12) { if(StringLen(s) > 0) s += ","; s += "S12_STRONG_PB_HH"; }
      if(cfg.enableS16) { if(StringLen(s) > 0) s += ","; s += "S16_STRONG_ENGULF"; }
      if(cfg.enableS18) { if(StringLen(s) > 0) s += ","; s += "S18_M5_SWING_PB"; }
      if(cfg.enableS24) { if(StringLen(s) > 0) s += ","; s += "S24_M5_FAST_SCALP"; }
      if(cfg.enableS25) { if(StringLen(s) > 0) s += ","; s += "S25_M1_TREND_SWING"; }
   }
   return (StringLen(s) > 0) ? s : "NONE";
}

// Uniform Cross-System Symbol Lock:
// 1. Opposite direction is strictly BLOCKED while ANY open position or pending limit/stop exists on sym.
// 2. Same direction is ALLOWED ONLY if ALL open positions on sym are already BE+ protected (broker SL at/past entry).
// 3. Optional blockAnyPending=true prevents Pure EA from racing unfilled TG pending orders of ANY direction.
bool CheckSymbolBeDirectionLock(const string sym, const ENUM_ORDER_TYPE reqType, string &reasonOut, const bool blockAnyPending = false)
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
      if(blockAnyPending)
      {
         reasonOut = "LOCK_PENDING_ORDER_ACTIVE";
         return false;
      }
   }
   return true;
}

void EmitDailyRiskAlertOnce(const datetime utcNow, const string code, const string msg, const double dailyPL)
{
   long curDay = ((long)utcNow + 25200) / 86400; // WIB (UTC+7)
   if(g_lastAlertCode == code && g_lastAlertDay == curDay) return;
   g_lastAlertCode = code;
   g_lastAlertDay  = curDay;
   g_ev.LogRiskAlert(utcNow, g_md.SymbolName(), code, msg, dailyPL,
                     AccountInfoDouble(ACCOUNT_BALANCE), AccountInfoDouble(ACCOUNT_EQUITY));
}

void RefreshLiveDecisionDiag(const datetime utcNow, const ENUM_QS6_SESSION sess, const bool preserveRecentEvent = true)
{
   if(MQLInfoInteger(MQL_TESTER)) return;

   QS6DailyPaceState pace = g_rm.GetDailyPaceState();
   double gearLot = g_rm.GetActiveFixedLotPerLayer();
   int    slCoolSec = g_rm.GetConsecSlCooldownSec(utcNow);

   g_lastDiag.updatedUtc  = utcNow;
   g_lastDiag.cooldownSec = slCoolSec;

   string tgTxt = g_rtCfg.enableTgCopier ? "ON" : "OFF";
   string eaTxt = (!IsXauSymbol(g_md.SymbolName())) ? "XAU-ONLY" : (g_rtCfg.enablePureEa ? "ON" : "OFF");
   double eaLot = (g_rtCfg.lotPureEa > 0.0) ? g_rtCfg.lotPureEa : gearLot;
   g_lastDiag.dailyGate   = StringFormat("PASS: Dual System (Today %+.2f | TG 2x%.2f | EA %dL x %.2f)", pace.totalPLToday, gearLot, MathMax(1, InpPureEaEntryLayers), eaLot);
   g_lastDiag.sessionGate = StringFormat("TG Copier: %s | Pure EA (XAU): %s", tgTxt, eaTxt);
   g_lastDiag.regimeGate  = g_md.IsUsdNewsShieldActive(utcNow) ? "BLOCK: News Shield USD aktif" : "PASS: News & Spread normal";
   g_lastDiag.setupGate   = (StringLen(g_lastPureEaDiagNote) > 0)
      ? g_lastPureEaDiagNote
      : StringFormat("STANDBY: Prioritas G1 > Pure EA > G2 (BE+ Lock) | Playbook: %s", BuildActiveStrategiesCsv(g_rtCfg));
   g_lastDiag.riskGate    = (g_openMetaCount > 0)
      ? StringFormat("ACTIVE: %d posisi terbuka (Lock BE+ & Searah aktif)", g_openMetaCount)
      : StringFormat("PASS: 0 posisi | TG %.2f | PureEA %.2f", gearLot, eaLot);

   if(InpEnableDailyPacing && pace.targetReachedToday && !InpSwitchHighWrAtDailyMax)
   {
      g_lastDiag.state       = "DAILY_LOCKED";
      g_lastDiag.gateCode    = "DAILY_TARGET_500_LOCKED";
      g_lastDiag.headline    = StringFormat("Target Harian +%.0f Tercapai - Entry Baru Dikunci Sampai Pergantian Hari", InpDailyTargetMax);
      g_lastDiag.detail      = StringFormat("Total P/L hari ini (%+.2f) telah mencapai target maksimum +%.0f.", pace.totalPLToday, InpDailyTargetMax);
      g_lastDiag.dailyGate   = StringFormat("LOCKED: Target harian +%.0f tercapai (%+.2f)", InpDailyTargetMax, pace.totalPLToday);
      EmitDailyRiskAlertOnce(utcNow, "DAILY_TARGET_REACHED", g_lastDiag.headline, pace.totalPLToday);
      return;
   }
   if(InpEnableDailyPacing && pace.floorHitToday)
   {
      g_lastDiag.state       = "DAILY_LOCKED";
      g_lastDiag.gateCode    = "DAILY_PROFIT_FLOOR_LOCKED";
      g_lastDiag.headline    = StringFormat("Profit Ratchet Terkunci (+%.0f) - Mengamankan Profit Harian", pace.activeFloorPL);
      g_lastDiag.detail      = StringFormat("Puncak harian %+.2f, lantai minimum +%.0f terkunci.", pace.peakPLToday, pace.activeFloorPL);
      g_lastDiag.dailyGate   = StringFormat("LOCKED: Lantai profit +%.0f aktif", pace.activeFloorPL);
      EmitDailyRiskAlertOnce(utcNow, "PROFIT_RATCHET_LOCKED", g_lastDiag.headline, pace.totalPLToday);
      return;
   }
   if(pace.lossLimitReachedToday || g_rm.IsGlobalHalted())
   {
      g_lastDiag.state       = "DAILY_LOCKED";
      g_lastDiag.gateCode    = "DAILY_LOSS_LIMIT_HALT";
      g_lastDiag.headline    = "Proteksi Batas Drawdown Harian Aktif - Entry Baru Dihentikan";
      g_lastDiag.detail      = "Circuit breaker ekuitas menahan pembukaan posisi baru.";
      g_lastDiag.dailyGate   = "BLOCK: Batas rugi harian tercapai";
      EmitDailyRiskAlertOnce(utcNow, "DAILY_LOSS_LIMIT", g_lastDiag.headline, pace.totalPLToday);
      return;
   }
   if(slCoolSec > 0)
   {
      g_lastDiag.state       = "WAIT_COOLDOWN";
      g_lastDiag.gateCode    = "CONSEC_SL_COOLDOWN";
      g_lastDiag.headline    = StringFormat("Jeda Proteksi SL Beruntun (%dm %ds tersisa)", slCoolSec / 60, slCoolSec % 60);
      g_lastDiag.detail      = StringFormat("Tercatat %dx SL beruntun.", g_rm.GetConsecSLCount());
      g_lastDiag.dailyGate   = StringFormat("WAIT: Cooldown SL %dm %ds", slCoolSec / 60, slCoolSec % 60);
      return;
   }

   int barSec = PeriodSeconds(InpSignalTimeframe);
   if(barSec <= 0) barSec = 300;
   if(preserveRecentEvent && g_lastBarDecisionUtc > 0 && (utcNow - g_lastBarDecisionUtc) < barSec &&
      (g_lastDiag.state == "ACTIVE_ENTRY" || g_lastDiag.state == "BLOCKED_RISK"))
   {
      return;
   }

   g_lastDiag.state    = (g_openMetaCount > 0) ? "ACTIVE_ENTRY" : (g_rtCfg.pauseEa ? "PAUSED" : "SCANNING");
   g_lastDiag.gateCode = (g_openMetaCount > 0) ? "DUAL_POS_ACTIVE" : (g_rtCfg.pauseEa ? "MASTER_PAUSED" : "DUAL_SYSTEM_READY");
   g_lastDiag.headline = (g_openMetaCount > 0)
      ? StringFormat("Posisi Aktif (%d layer) | TG:%s | PureEA:%s", g_openMetaCount, tgTxt, eaTxt)
      : (g_rtCfg.pauseEa
         ? "Bot Dijeda (PAUSED) - Entry Baru Dihentikan"
         : StringFormat("Dual System Siap | TG Copier:%s (%.2f) | Pure EA XAU:%s (%.2f)", tgTxt, gearLot, eaTxt, eaLot));
   g_lastDiag.detail   = "Urutan Prioritas: Grup 1 > Pure EA (XAUUSD Rule-Only) > Grup 2. Entry baru hanya diizinkan saat kosong atau posisi aktif sudah BE+ & searah.";
}

void PushDiagnostics(const datetime utcNow, const ENUM_QS6_SESSION sess, const bool forceWrite = false, const bool preserveRecentEvent = true)
{
   g_rm.RefreshDailyPaceState(utcNow);
   RefreshLiveDecisionDiag(utcNow, sess, preserveRecentEvent);
   g_dm.Update(utcNow, g_md.SymbolName(), sess, g_lastReg, g_lastFv, g_openMetaCount,
               g_lastQualScore, g_lastStatus, g_rm.GetDailyPaceState(),
               g_rm.PaceModeShortName(), g_rm.PaceModeBanner(),
               g_rm.GetActiveFixedLotPerLayer(), g_openMeta, g_openMetaCount, g_lastDiag, g_rtCfg, forceWrite);
}

void ApplyRuntimeConfigOverrides()
{
   g_md.SetWeekendOnly(g_rtCfg.weekendOnly);
   g_rm.SetLotOverrides(g_rtCfg.lotTurbo, g_rtCfg.lotBoost, g_rtCfg.lotNormal);
}

int OnInit()
{
   ZeroMemory(g_lastFv);
   ArrayInitialize(g_closedDealRing, 0);
   g_closedDealRingPos = 0;
   g_lastDiag.state = "INIT";
   g_lastBarDecisionUtc = 0;
   InitDefaultRuntimeConfig(g_rtCfg);
   LoadRuntimeConfigFromFile(g_rtCfg);
   string sym = (StringLen(InpSymbolOverride) > 0) ? InpSymbolOverride : _Symbol;
   if(!g_md.Init(sym)) return INIT_FAILED;
   if(!g_fe.Init(sym)) return INIT_FAILED;
   datetime utcNow = g_md.NowUtc();
   g_se.Init();
   g_qg.Init();
   g_rm.Init(sym, utcNow);
   g_pm.Init(sym);
   g_ex.Init(sym);
   g_dm.Init();
   g_ext.Init();
   ApplyRuntimeConfigOverrides();
   g_pm.LoadState(g_openMeta, g_openMetaCount);
   RecoverMissedClosedDeals(utcNow);

   // Seed initial closed-bar features immediately on startup for live telemetry
   datetime bOpen = g_md.ServerToUtc(iTime(sym, InpSignalTimeframe, 1));
   int bSec = PeriodSeconds(InpSignalTimeframe);
   if(bSec <= 0) bSec = 900;
   if(bOpen > 0 && g_fe.ComputeOnClosedBar(g_md, bOpen, bOpen + bSec, g_lastFv))
      g_lastReg = g_rd.Classify(g_lastFv);

   EventSetTimer(3);
   g_lastStatus = "READY_DUAL_SYSTEM";
   PushDiagnostics(utcNow, g_md.ClassifySessionUtc(utcNow), true, false);
   g_ev.LogStartup(utcNow, sym, g_rm.PaceModeShortName(),
                   AccountInfoDouble(ACCOUNT_BALANCE), AccountInfoDouble(ACCOUNT_EQUITY),
                   BuildActiveStrategiesCsv(g_rtCfg));
   PrintFormat("[QS6_INIT] QUANT-STACK V6.2 DUAL SYSTEM ready | sym=%s | xau=%s | magic=%I64u | tg=%d | pureEa=%d",
               sym, (IsXauSymbol(sym) ? "YES" : "NO"), InpMagicNumber,
               (g_rtCfg.enableTgCopier ? 1 : 0), (g_rtCfg.enablePureEa ? 1 : 0));
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   EventKillTimer();
   g_fe.Release();
   Comment("");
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
      ENUM_DEAL_ENTRY de = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(d, DEAL_ENTRY);
      if(de == DEAL_ENTRY_IN && (ulong)HistoryDealGetInteger(d, DEAL_MAGIC) == magic)
         return true;
   }
   return false;
}

void OnTradeTransaction(const MqlTradeTransaction &trans, const MqlTradeRequest &request, const MqlTradeResult &result)
{
   if(trans.type != TRADE_TRANSACTION_DEAL_ADD) return;
   ulong dealTicket = trans.deal;
   if(dealTicket == 0 || !HistoryDealSelect(dealTicket)) return;
   if(HistoryDealGetString(dealTicket, DEAL_SYMBOL) != g_md.SymbolName()) return;

   ENUM_DEAL_ENTRY dealEntry = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(dealTicket, DEAL_ENTRY);
   ulong  dealMagic = (ulong)HistoryDealGetInteger(dealTicket, DEAL_MAGIC);
   ulong  posId     = (ulong)HistoryDealGetInteger(dealTicket, DEAL_POSITION_ID);

   // Handle filled pending Telegram LIMIT order (DEAL_ENTRY_IN with comment "QS6_TGL1_<groupId>" / "QS6_TGL2_<groupId>")
   if(dealEntry == DEAL_ENTRY_IN)
   {
      if(dealMagic != InpMagicNumber || posId == 0) return;
      string inCmt = HistoryDealGetString(dealTicket, DEAL_COMMENT);
      if(StringFind(inCmt, "QS6_TGL") != 0) return;
      for(int i = 0; i < g_openMetaCount; i++)
         if(g_openMeta[i].ticket == posId) return; // already registered

      int lyrIdx = (int)StringToInteger(StringSubstr(inCmt, 7, 1));
      if(lyrIdx < 1 || lyrIdx > 4) lyrIdx = 2;
      long grpId = 0;
      int usPos = StringFind(inCmt, "_", 7);
      if(usPos > 0) grpId = (long)StringToInteger(StringSubstr(inCmt, usPos + 1));
      datetime utcNowIn = g_md.NowUtc();
      if(grpId <= 0) grpId = (long)utcNowIn;

      double fillPx = HistoryDealGetDouble(dealTicket, DEAL_PRICE);
      double vol    = HistoryDealGetDouble(dealTicket, DEAL_VOLUME);
      ENUM_DEAL_TYPE dType = (ENUM_DEAL_TYPE)HistoryDealGetInteger(dealTicket, DEAL_TYPE);
      string dirStr = (dType == DEAL_TYPE_BUY) ? "BUY" : "SELL";
      double posSl = 0.0, posTp = 0.0;
      if(PositionSelectByTicket(posId))
      {
         fillPx = PositionGetDouble(POSITION_PRICE_OPEN);
         posSl  = PositionGetDouble(POSITION_SL);
         posTp  = PositionGetDouble(POSITION_TP);
      }
      double pip = g_md.PipSize();
      double slDist = (posSl > 0.0) ? MathAbs(fillPx - posSl) : (50.0 * pip);
      double slPips = NormalizeDouble(slDist / pip, 1);
      double tpPips = (posTp > 0.0) ? NormalizeDouble(MathAbs(posTp - fillPx) / pip, 1) : ((lyrIdx == 1) ? 60.0 : ((lyrIdx == 2) ? 80.0 : 100.0));
      double riskMoney = NormalizeDouble(slDist * vol * Qs6SymbolContractMult(g_md.SymbolName()), 2);
      string gearStr = g_rm.PaceModeShortName();
      string fullRsn = StringFormat("Pending Limit Terpicu (TG_SIGNAL_COPIER) | Mode %s | Layer %d (SL %.1fp, TP %.1fp)",
                                    gearStr, lyrIdx, slPips, tpPips);

      int totalLyrs = MathMax(lyrIdx, MathMax(1, InpEntryLayers));
      g_pm.RegisterNew(posId, utcNowIn, fillPx, slDist, riskMoney, "TG_SIGNAL_COPIER", g_openMeta, g_openMetaCount,
                       grpId, lyrIdx, gearStr, "TG_LIMIT_" + dirStr, fullRsn, 0.0);
      g_rm.OnExecutedEntry(1, utcNowIn);
      g_ev.LogEntry(utcNowIn, posId, grpId, lyrIdx, totalLyrs, g_md.SymbolName(),
                    dirStr, vol, fillPx, posSl, posTp, slPips, tpPips, "TG_SIGNAL_COPIER",
                    1.0, 0.50, gearStr, fullRsn, AccountInfoDouble(ACCOUNT_BALANCE), AccountInfoDouble(ACCOUNT_EQUITY));
      PrintFormat("[QS6_LIMIT_FILL] Pending limit filled #%I64u L%d %s @ %.2f SL=%.2f TP=%.2f",
                  posId, lyrIdx, dirStr, fillPx, posSl, posTp);
      return;
   }

   if(dealEntry != DEAL_ENTRY_OUT) return;
   if(IsCloseDealProcessed(dealTicket)) return;
   double netPl     = HistoryDealGetDouble(dealTicket, DEAL_PROFIT) +
                      HistoryDealGetDouble(dealTicket, DEAL_SWAP) +
                      HistoryDealGetDouble(dealTicket, DEAL_COMMISSION);
   double lot       = HistoryDealGetDouble(dealTicket, DEAL_VOLUME);
   double closePx   = HistoryDealGetDouble(dealTicket, DEAL_PRICE);
   string cmt       = HistoryDealGetString(dealTicket, DEAL_COMMENT);
   ENUM_DEAL_TYPE dealType = (ENUM_DEAL_TYPE)HistoryDealGetInteger(dealTicket, DEAL_TYPE);
   ENUM_DEAL_REASON dealReason = (ENUM_DEAL_REASON)HistoryDealGetInteger(dealTicket, DEAL_REASON);
   // OUT deal type is opposite of original position direction
   string origDir   = (dealType == DEAL_TYPE_SELL) ? "BUY" : "SELL";

   double   initRisk  = 60.0;
   long     groupId   = 0;
   int      layerIdx  = 1;
   double   openPx    = 0.0;
   datetime entryUtc  = 0;
   string   playbook  = "UNKNOWN";
   bool     wasBe     = false;
   bool     inMeta    = false;
   double   slipPips  = 0.0;

   for(int i = 0; i < g_openMetaCount; i++)
   {
      if(g_openMeta[i].ticket == posId)
      {
         initRisk = g_openMeta[i].riskMoney;
         groupId  = g_openMeta[i].groupId;
         layerIdx = g_openMeta[i].layerIndex;
         openPx   = g_openMeta[i].entryPrice;
         entryUtc = g_openMeta[i].entryUtc;
         playbook = g_openMeta[i].playbook;
         wasBe    = g_openMeta[i].beMoved;
         slipPips = g_openMeta[i].entrySlipPips;
         inMeta   = true;
         break;
      }
   }

   // Accept EA deals AND manual closes (dealMagic==0) belonging to positions opened by this EA
   bool owned = (dealMagic == InpMagicNumber) || inMeta ||
                (dealMagic == 0 && IsPositionOwnedByMagic(posId, InpMagicNumber));
   if(!owned) return;
   if(posId > 0 && g_tj.IsPositionLogged(posId))
   {
      MarkCloseDealProcessed(dealTicket);
      return;
   }
   MarkCloseDealProcessed(dealTicket);

   datetime utcNow = g_md.NowUtc();
   int durationSec = (entryUtc > 0 && utcNow >= entryUtc) ? (int)(utcNow - entryUtc) : 0;
   double rMult    = (initRisk > 1e-6) ? (netPl / initRisk) : 0.0;

   // Classify exact close outcome for Telegram notifications
   string outcome = "CLOSED";
   string cmtLow = cmt; StringToLower(cmtLow);
   if(dealReason == DEAL_REASON_TP || StringFind(cmtLow, "[tp") >= 0)
      outcome = "TP_HIT";
   else if(dealReason == DEAL_REASON_SL || StringFind(cmtLow, "[sl") >= 0)
      outcome = (netPl >= 0.0 || wasBe) ? "SL_PLUS_BE" : "SL_HIT";
   else if(dealReason == DEAL_REASON_EXPERT)
      outcome = (netPl >= 0.0) ? "EA_HARVEST_PROFIT" : "TIME_STOP";
   else
      outcome = "MANUAL_CLOSE";

   int prevConsec = g_rm.GetConsecSLCount();
   g_lastCloseOutcome = outcome;
   g_lastCloseUtc     = utcNow;
   g_lastCloseDir     = origDir;
   g_rm.OnClosedTrade(netPl, initRisk, utcNow, groupId, (playbook == "TG_SIGNAL_COPIER"));
   if(playbook != "TG_SIGNAL_COPIER" && playbook != "UNKNOWN" && playbook != "RECOVERED")
      g_qg.OnPlaybookClosed(playbook, rMult, utcNow);
   g_tj.LogClosedDeal(posId, utcNow, g_md.SymbolName(), lot, netPl, initRisk, cmt,
                      playbook, origDir, openPx, closePx, durationSec, outcome, slipPips);

   QS6DailyPaceState paceAfter = g_rm.GetDailyPaceState();
   g_ev.LogClose(utcNow, posId, groupId, layerIdx, g_md.SymbolName(), origDir, lot,
                 openPx, closePx, netPl, initRisk, rMult, outcome, playbook, durationSec,
                 AccountInfoDouble(ACCOUNT_BALANCE), AccountInfoDouble(ACCOUNT_EQUITY),
                 paceAfter.realizedPLToday, cmt);

   // Notify if consecutive SL cooldown just triggered
   if(g_rm.GetConsecSLCount() >= InpConsecSlPauseCount && prevConsec < InpConsecSlPauseCount)
   {
      g_ev.LogRiskAlert(utcNow, g_md.SymbolName(), "CONSEC_SL_COOLDOWN",
                        StringFormat("Proteksi %dx SL beruntun aktif: EA istirahat %d menit.", g_rm.GetConsecSLCount(), InpConsecSlPauseMinutes),
                        paceAfter.totalPLToday, AccountInfoDouble(ACCOUNT_BALANCE), AccountInfoDouble(ACCOUNT_EQUITY));
   }

   if(groupId > 0)
      g_pm.MarkGroupClosed(groupId);

   bool allowAutoBe = (playbook == "TG_SIGNAL_COPIER") ? InpAutoBeL2OnL1Tp : InpPureEaAutoBeL2OnL1Tp;
   if(allowAutoBe && groupId > 0 && netPl > 0.0 &&
      (dealReason == DEAL_REASON_TP || outcome == "TP_HIT" || netPl >= 0.5 * initRisk))
   {
      g_pm.ProtectGroupToBreakeven(groupId, g_openMeta, g_openMetaCount, layerIdx);
   }

   // Auto-cancel remaining pending zone limit orders when Layer 1 hits TP1 or SL
   if(playbook == "TG_SIGNAL_COPIER" && layerIdx == 1 && groupId > 0 &&
      (outcome == "TP_HIT" || outcome == "SL_HIT" || outcome == "SL_PLUS_BE"))
   {
      int cancelledPend = g_pm.CancelPendingOrdersByGroup(groupId, "L1_" + outcome);
      if(cancelledPend > 0)
      {
         g_ev.LogRiskAlert(utcNow, g_md.SymbolName(), "TG_LIMIT_AUTO_CANCEL",
                           StringFormat("Layer 1 %s (%s) -> %d pending limit tersisa di zona otomatis dibatalkan.",
                                        origDir, outcome, cancelledPend),
                           paceAfter.totalPLToday, AccountInfoDouble(ACCOUNT_BALANCE), AccountInfoDouble(ACCOUNT_EQUITY));
      }
   }

   g_pm.RemoveByTicket(posId, g_openMeta, g_openMetaCount);
}

void ComputeThreeZonePrices(const ENUM_ORDER_TYPE otype, const double zoneLow, const double zoneHigh,
                            const int digits, double &p1Out, double &pMidOut, double &p2Out)
{
   double width  = MathMax(0.0, zoneHigh - zoneLow);
   double offset = (width >= 0.05) ? NormalizeDouble(MathMin(0.30, width * 0.10), digits) : 0.0;
   pMidOut = NormalizeDouble(0.5 * (zoneLow + zoneHigh), digits);
   if(otype == ORDER_TYPE_BUY)
   {
      p1Out = NormalizeDouble(zoneHigh - offset, digits);
      p2Out = NormalizeDouble(zoneLow  + offset, digits);
   }
   else
   {
      p1Out = NormalizeDouble(zoneLow  + offset, digits);
      p2Out = NormalizeDouble(zoneHigh - offset, digits);
   }
}

bool IsGroup2Source(const string src)
{
   return (StringFind(src, "[G2]") == 0);
}

bool IsConditionalBreakSlText(const string rawTxt)
{
   string low = rawTxt;
   StringToLower(low);
   return (StringFind(low, "break m1") >= 0 ||
           StringFind(low, "break m5") >= 0 ||
           StringFind(low, "break body") >= 0 ||
           StringFind(low, "m1 cl") >= 0);
}

void ResolveGroupSlTp(const ENUM_ORDER_TYPE otype, const double refPx, const QS6ExternalSignal &ext,
                        const int layerIdx, const int digits, const double pip, const double tickSz,
                        double &slPxOut, double &tpPxOut, double &slPipsOut, double &tpPipsOut)
{
   bool hasValidGroupSl = (ext.slPrice > 0.0) &&
                          ((otype == ORDER_TYPE_BUY && ext.slPrice < refPx - 5.0 * pip) ||
                           (otype == ORDER_TYPE_SELL && ext.slPrice > refPx + 5.0 * pip));
   double nominalSlDist = 50.0 * pip;
   if(hasValidGroupSl)
   {
      nominalSlDist = MathAbs(refPx - ext.slPrice);
      double slBase = ext.slPrice;
      if(IsConditionalBreakSlText(ext.rawText))
         slBase += (otype == ORDER_TYPE_BUY) ? (-30.0 * pip) : (30.0 * pip);
      slPxOut   = NormalizeDouble(MathRound(slBase / tickSz) * tickSz, digits);
      slPipsOut = NormalizeDouble(MathAbs(refPx - slPxOut) / pip, 1);
   }
   else
   {
      slPipsOut = 50.0;
      slPxOut   = (otype == ORDER_TYPE_BUY) ? (refPx - slPipsOut * pip) : (refPx + slPipsOut * pip);
      slPxOut   = NormalizeDouble(MathRound(slPxOut / tickSz) * tickSz, digits);
   }

   // Group 1 custom TP profile: L1 Market = 60p | L2 Zone Awal = 1:1 SL | L3 Tengah Zona = 80p | L4 Zone Akhir = 100p
   // Group 2 ("[G2] ...") keeps its explicit price-based TP1 / mid(TP1,TP2) / TP2
   if(!IsGroup2Source(ext.source))
   {
      if(layerIdx <= 1)
         tpPipsOut = 60.0;
      else if(layerIdx == 2)
         tpPipsOut = NormalizeDouble(MathMax(15.0, nominalSlDist / pip), 1);
      else if(layerIdx == 3)
         tpPipsOut = 80.0;
      else
         tpPipsOut = 100.0;
      tpPxOut = (otype == ORDER_TYPE_BUY) ? (refPx + tpPipsOut * pip) : (refPx - tpPipsOut * pip);
      tpPxOut = NormalizeDouble(MathRound(tpPxOut / tickSz) * tickSz, digits);
      return;
   }

   double candTp1 = ext.tp1Price;
   double candTp2 = ext.tp2Price;
   double candTpMid = (candTp1 > 0.0 && candTp2 > 0.0) ? (0.5 * (candTp1 + candTp2)) : ((candTp1 > 0.0) ? candTp1 : candTp2);
   double prefTp  = (layerIdx <= 2) ? ((candTp1 > 0.0) ? candTp1 : candTp2)
                                    : ((layerIdx == 3) ? candTpMid : ((candTp2 > 0.0) ? candTp2 : candTp1));
   double altTp   = (layerIdx <= 2) ? candTp2 : candTp1;
   double chosenTpPx = 0.0;
   if(prefTp > 0.0 && ((otype == ORDER_TYPE_BUY && prefTp >= refPx + 10.0 * pip) ||
                       (otype == ORDER_TYPE_SELL && prefTp <= refPx - 10.0 * pip)))
      chosenTpPx = prefTp;
   else if(altTp > 0.0 && ((otype == ORDER_TYPE_BUY && altTp >= refPx + 10.0 * pip) ||
                           (otype == ORDER_TYPE_SELL && altTp <= refPx - 10.0 * pip)))
      chosenTpPx = altTp;

   if(chosenTpPx > 0.0)
   {
      tpPxOut   = NormalizeDouble(MathRound(chosenTpPx / tickSz) * tickSz, digits);
      tpPipsOut = NormalizeDouble(MathAbs(tpPxOut - refPx) / pip, 1);
   }
   else
   {
      double rawPips = (layerIdx <= 2)
                       ? ((ext.tp1Pips >= 15.0) ? ext.tp1Pips : ((ext.tp2Pips >= 15.0) ? ext.tp2Pips : 60.0))
                       : ((ext.tp2Pips >= 15.0) ? ext.tp2Pips : ((ext.tp1Pips >= 15.0) ? ext.tp1Pips : 100.0));
      tpPipsOut = NormalizeDouble(MathMax(15.0, rawPips), 1);
      tpPxOut   = (otype == ORDER_TYPE_BUY) ? (refPx + tpPipsOut * pip) : (refPx - tpPipsOut * pip);
      tpPxOut   = NormalizeDouble(MathRound(tpPxOut / tickSz) * tickSz, digits);
   }
}

void PlaceZoneEdgeLimits(const datetime utcNow, const QS6ExternalSignal &ext, const long entryGroupId,
                         const double lyrLot, const int startLayerIdx,
                         int &placedCntOut, string &summaryOut, string &lastErrOut)
{
   placedCntOut = 0;
   summaryOut   = "";
   lastErrOut   = "";

   string sym = g_md.SymbolName();
   double pip = g_md.PipSize();
   int digits = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
   double pt  = SymbolInfoDouble(sym, SYMBOL_POINT);
   double tickSz = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_SIZE);
   if(tickSz <= 0.0) tickSz = pt;
   double stopDist = (double)SymbolInfoInteger(sym, SYMBOL_TRADE_STOPS_LEVEL) * pt + 2.0 * pt;

   MqlTick tkL;
   if(!SymbolInfoTick(sym, tkL) || tkL.ask <= 0.0 || tkL.bid <= 0.0)
   {
      lastErrOut = "NO_TICK";
      return;
   }

   double px1 = 0.0, pxMid = 0.0, px2 = 0.0;
   ComputeThreeZonePrices(ext.orderType, ext.zoneLow, ext.zoneHigh, digits, px1, pxMid, px2);

   double slotPrices[3];
   int slotCount = 0;
   slotPrices[slotCount++] = px1;
   if(MathAbs(pxMid - px1) >= 2.0 * pt && MathAbs(px2 - pxMid) >= 2.0 * pt)
      slotPrices[slotCount++] = pxMid;
   if(MathAbs(px2 - px1) >= 2.0 * pt)
      slotPrices[slotCount++] = px2;

   for(int s = 0; s < slotCount; s++)
   {
      int    lyr   = startLayerIdx + s;
      double lyrPx = slotPrices[s];
      bool canPlacePending = (ext.orderType == ORDER_TYPE_BUY)
                             ? (tkL.ask > lyrPx + stopDist)
                             : (tkL.bid < lyrPx - stopDist);
      if(!canPlacePending) continue;

      double slPx = 0.0, tpPx = 0.0, slPips = 0.0, tpPips = 0.0;
      ResolveGroupSlTp(ext.orderType, lyrPx, ext, lyr, digits, pip, tickSz, slPx, tpPx, slPips, tpPips);

      ulong ordTkt = 0;
      double slD = 0.0;
      string execErr = "";
      if(g_ex.PlaceLimitOrderLayer(ext.orderType, lyrLot, lyrPx, slPx, tpPips,
                                   entryGroupId, lyr, 0, ordTkt, slD, execErr, tpPx, true))
      {
         placedCntOut++;
         if(StringLen(summaryOut) > 0) summaryOut += " | ";
         summaryOut += StringFormat("L%d LIMIT #%I64u @%.2f (%.2f lot, SL %.2f, TP %.2f)",
                                    lyr, ordTkt, lyrPx, lyrLot, slPx, tpPx);
      }
      else lastErrOut = execErr;
   }
}

void ProcessExternalTelegramSignal()
{
   if(MQLInfoInteger(MQL_TESTER)) return;
   // External Telegram Copier bridge is reserved for the primary XAUUSD chart (empty InpFilePrefix)
   if(StringLen(InpFilePrefix) > 0)
      return;

   datetime srvNow = TimeCurrent();
   if(srvNow > 0 && g_lastExtPollSrv > 0 && (srvNow - g_lastExtPollSrv) < 1)
      return;
   g_lastExtPollSrv = srvNow;

   QS6ExternalSignal ext;
   if(!g_ext.PollCommand(ext) || !ext.valid)
      return;

   datetime utcNow = g_md.NowUtc();
   string sym = g_md.SymbolName();
   double pip = g_md.PipSize();
   g_rm.RefreshDailyPaceState(utcNow);
   QS6DailyPaceState pace = g_rm.GetDailyPaceState();

   if(ext.utc > 0 && (utcNow - ext.utc) > 180)
   {
      g_ev.LogRiskAlert(utcNow, sym, "TG_SIG_EXPIRED",
                        StringFormat("Sinyal %s %s dari %s ditolak (kadaluarsa > 3 menit).", ext.direction, sym, ext.source),
                        pace.totalPLToday, AccountInfoDouble(ACCOUNT_BALANCE), AccountInfoDouble(ACCOUNT_EQUITY));
      return;
   }

   // Handle SET_BE command:
   //   - From TG Group 1/2: immediately TP (close) Market Entry L1 if profitable, set BE/SL+ on remaining layers, & cancel remaining zone limits
   //   - From /panel: lock BE/SL+ on all profitable positions without closing Market L1
   if(ext.action == "SET_BE")
   {
      bool isGroupBe = (ext.source != "TG_PANEL");
      string scopePb = isGroupBe ? "TG_SIGNAL_COPIER" : "";
      string scopeLbl = (scopePb == "") ? "semua posisi" : "posisi TG Copier";
      int tpClosed = 0;
      string tpSum = "";
      if(isGroupBe)
         tpClosed = g_pm.CloseMarketEntryForGroupBE(g_openMeta, g_openMetaCount, tpSum, scopePb);

      string beSum = "";
      int moved = g_pm.ProtectAllProfitableToBE(12.0, g_openMeta, g_openMetaCount, beSum, scopePb, true);
      int cancPend = 0;
      if(isGroupBe && (tpClosed > 0 || moved > 0))
         cancPend = g_pm.CancelAllPendingOrders("TG_CMD_SET_BE");

      string alertMsg = "";
      if(tpClosed > 0 || moved > 0)
      {
         alertMsg = StringFormat("Perintah SET BE dari %s:", ext.source);
         if(tpClosed > 0)
            alertMsg += StringFormat(" TP Layer (%d pos: %s);", tpClosed, tpSum);
         if(moved > 0)
            alertMsg += StringFormat(" BE/SL+ dikunci (%d pos: %s);", moved, beSum);
         if(cancPend > 0)
            alertMsg += StringFormat(" %d limit tersisa dibatalkan.", cancPend);
      }
      else
      {
         alertMsg = StringFormat("Perintah SET_BE dari %s diterima (%s), namun posisi belum dalam kondisi profit untuk BE/TP.",
                                 ext.source, scopeLbl);
      }
      g_ev.LogRiskAlert(utcNow, sym, "TG_CMD_SET_BE", alertMsg,
                        pace.totalPLToday, AccountInfoDouble(ACCOUNT_BALANCE), AccountInfoDouble(ACCOUNT_EQUITY));
      PushDiagnostics(utcNow, g_md.ClassifySessionUtc(utcNow), true, true);
      return;
   }

   // Handle HOLD command: widen safety SL (+30p buffer, preserving BE/SL+ locks) and wait for CUT LOSS
   if(ext.action == "HOLD")
   {
      string holdSum = "";
      int held = g_pm.HoldExternalCopierPositions(30.0, g_openMeta, g_openMetaCount, holdSum);
      string holdMsg = (held > 0)
         ? StringFormat("Perintah HOLD dari %s: %d posisi/order ditahan (%s), menunggu perintah CUT LOSS.", ext.source, held, holdSum)
         : StringFormat("Perintah HOLD dari %s diterima (posisi sudah aman/SL pengaman aktif, menunggu perintah CUT LOSS).", ext.source);
      g_ev.LogRiskAlert(utcNow, sym, "TG_CMD_HOLD", holdMsg,
                        pace.totalPLToday, AccountInfoDouble(ACCOUNT_BALANCE), AccountInfoDouble(ACCOUNT_EQUITY));
      PushDiagnostics(utcNow, g_md.ClassifySessionUtc(utcNow), true, true);
      return;
   }

   // Handle CANCEL_LIMIT command: cancel all active pending orders when group invalidates/cancels limit
   if(ext.action == "CANCEL_LIMIT")
   {
      int cancPend = g_pm.CancelAllPendingOrders("TG_CMD_CANCEL_LIMIT");
      g_ev.LogRiskAlert(utcNow, sym, "TG_CMD_CANCEL_LIMIT",
                        StringFormat("Perintah BATAL LIMIT dari %s: %d pending order dibatalkan.", ext.source, cancPend),
                        pace.totalPLToday, AccountInfoDouble(ACCOUNT_BALANCE), AccountInfoDouble(ACCOUNT_EQUITY));
      PushDiagnostics(utcNow, g_md.ClassifySessionUtc(utcNow), true, true);
      return;
   }

   // Handle CLOSE_ALL command: /panel applies to all positions; external channel applies ONLY to TG_SIGNAL_COPIER
   if(ext.action == "CLOSE_ALL")
   {
      string scopePb = (ext.source == "TG_PANEL") ? "" : "TG_SIGNAL_COPIER";
      string scopeLbl = (scopePb == "") ? "semua posisi" : "posisi TG Copier";
      int closed = g_pm.CloseAllPositions("TG_CMD_CLOSE_ALL", g_openMeta, g_openMetaCount, scopePb);
      g_ev.LogRiskAlert(utcNow, sym, "TG_CMD_CLOSE_ALL",
                        StringFormat("Perintah CLOSE ALL dari %s (%s) selesai: %d posisi ditutup.", ext.source, scopeLbl, closed),
                        pace.totalPLToday, AccountInfoDouble(ACCOUNT_BALANCE), AccountInfoDouble(ACCOUNT_EQUITY));
      PushDiagnostics(utcNow, g_md.ClassifySessionUtc(utcNow), true, true);
      return;
   }

   // Handle MODIFY action: update active SL/TP to follow Group 1 / Group 2 and place 2 zone-edge limits if zone provided
   if(ext.action == "MODIFY")
   {
      double effSlPrice = ext.slPrice;
      if(effSlPrice > 0.0 && IsConditionalBreakSlText(ext.rawText))
      {
         double pipM = g_md.PipSize();
         effSlPrice += (ext.orderType == ORDER_TYPE_BUY) ? (-30.0 * pipM) : (30.0 * pipM);
      }
      string modSum = "";
      bool isG1 = !IsGroup2Source(ext.source);
      int modCnt = g_pm.ModifyExternalGroupSlTp(ext.direction, ext.orderType, effSlPrice,
                                                ext.tp1Pips, ext.tp2Pips, g_openMeta, g_openMetaCount, modSum,
                                                ext.zoneLow, ext.zoneHigh, ext.tp2Price, true, ext.tp1Price,
                                                isG1, ext.slPrice);
      int limCnt = 0;
      string limSum = "", limErr = "";
      if(ext.zoneLow > 0.0 && ext.zoneHigh > 0.0 && ext.slPrice > 0.0)
      {
         long actGrpId = 0;
         double actL1Px = 0.0;
         g_pm.FindLatestExternalGroup(ext.direction, ext.orderType, g_openMeta, g_openMetaCount, actGrpId, actL1Px);
         if(actGrpId > 0)
            g_pm.CancelPendingOrdersByGroup(actGrpId, "TG_FOLLOWUP_REPLACE");
         double limLot = g_rm.GetActiveFixedLotPerLayer();
         PlaceZoneEdgeLimits(utcNow, ext, (actGrpId > 0 ? actGrpId : (long)utcNow), limLot, 2, limCnt, limSum, limErr);
      }
      g_ev.LogRiskAlert(utcNow, sym, "TG_CMD_MODIFY",
                        StringFormat("Update SL/TP %s dari %s: %d posisi diperbarui (%s)%s",
                                     ext.direction, ext.source, modCnt,
                                     (StringLen(modSum) > 0 ? modSum : "no-change"),
                                     (limCnt > 0 ? (" | +3 Limit Zona: " + limSum) : "")),
                        pace.totalPLToday, AccountInfoDouble(ACCOUNT_BALANCE), AccountInfoDouble(ACCOUNT_EQUITY));
      PushDiagnostics(utcNow, g_md.ClassifySessionUtc(utcNow), true, true);
      return;
   }

   // TG Copier Enable/Pause check for new entries (management commands SET_BE/MODIFY/HOLD/CLOSE_ALL already handled above)
   if(g_rtCfg.pauseEa || !g_rtCfg.enableTgCopier)
   {
      g_ev.LogRiskAlert(utcNow, sym, "TG_COPIER_PAUSED",
                        StringFormat("Sinyal %s %s dari %s ditahan: TG Copier sedang OFF/Paused.", ext.direction, ext.action, ext.source),
                        pace.totalPLToday, AccountInfoDouble(ACCOUNT_BALANCE), AccountInfoDouble(ACCOUNT_EQUITY));
      PushDiagnostics(utcNow, g_md.ClassifySessionUtc(utcNow), true, true);
      return;
   }

   // Global News Shield for ALL Telegram Copier new entries (LIMIT and OPEN)
   string tgNewsEv = ""; datetime tgNewsEvUtc = 0, tgNewsResUtc = 0; int tgNewsRemMin = 0;
   if(g_md.GetActiveUsdNewsInfo(utcNow, tgNewsEv, tgNewsEvUtc, tgNewsResUtc, tgNewsRemMin))
   {
      g_ev.LogRiskAlert(utcNow, sym, "TG_SIG_NEWS_BLOCKED",
                        StringFormat("Sinyal %s %s dari %s DITOLAK: News %s (rilis %s, proteksi -%dm/+%dm). Jalan lagi %s (~%dm lagi).",
                                     ext.direction, ext.action, ext.source, tgNewsEv, g_md.FormatWibHHMM(tgNewsEvUtc),
                                     InpNewsBeforeMin, InpNewsAfterMin, g_md.FormatWibHHMM(tgNewsResUtc), tgNewsRemMin),
                        pace.totalPLToday, AccountInfoDouble(ACCOUNT_BALANCE), AccountInfoDouble(ACCOUNT_EQUITY));
      PushDiagnostics(utcNow, g_md.ClassifySessionUtc(utcNow), true, true);
      return;
   }

   // Uniform Cross-System BE+ & Same-Direction Lock (protects both TG Copier and Pure EA positions):
   // Reject entry if ANY open position on sym is opposite-direction OR not yet BE+ protected.
   string lockReason = "";
   if(!CheckSymbolBeDirectionLock(sym, ext.orderType, lockReason))
   {
      string lockDetail = (lockReason == "LOCK_OPPOSITE_DIR_OPEN")
                          ? "arah berlawanan dengan posisi aktif (anti beda arah)"
                          : ((lockReason == "LOCK_OPPOSITE_PENDING_ORDER")
                             ? "arah berlawanan dengan pending limit TG aktif"
                             : "masih ada posisi aktif yang belum BE+ (tunggu SL+ dulu)");
      g_ev.LogRiskAlert(utcNow, sym, "TG_SIG_" + lockReason,
                        StringFormat("Sinyal %s %s dari %s DITOLAK: %s.",
                                     ext.direction, ext.action, ext.source, lockDetail),
                        pace.totalPLToday, AccountInfoDouble(ACCOUNT_BALANCE), AccountInfoDouble(ACCOUNT_EQUITY));
      PushDiagnostics(utcNow, g_md.ClassifySessionUtc(utcNow), true, true);
      return;
   }

   int digits = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
   double pt  = SymbolInfoDouble(sym, SYMBOL_POINT);
   double tickSz = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_SIZE);
   if(tickSz <= 0.0) tickSz = pt;

   // Handle Pending BUY LIMIT / SELL LIMIT (2 limits at zone edges, group SL & TP, manual lot)
   if(ext.action == "LIMIT")
   {
      MqlTick tkL;
      if(!SymbolInfoTick(sym, tkL) || tkL.ask <= 0.0 || tkL.bid <= 0.0) return;

      if(ext.zoneLow <= 0.0 || ext.zoneHigh <= 0.0)
      {
         g_ev.LogRiskAlert(utcNow, sym, "TG_LIMIT_INVALID",
                           StringFormat("Sinyal %s LIMIT dari %s ditolak: zona entry tidak lengkap.", ext.direction, ext.source),
                           pace.totalPLToday, AccountInfoDouble(ACCOUNT_BALANCE), AccountInfoDouble(ACCOUNT_EQUITY));
         return;
      }

      double l1Px = 0.0, lMidPx = 0.0, l2Px = 0.0;
      ComputeThreeZonePrices(ext.orderType, ext.zoneLow, ext.zoneHigh, digits, l1Px, lMidPx, l2Px);
      double limSlPx = 0.0, limTpPx = 0.0, limSlPips = 0.0, limTpPips = 0.0;
      ResolveGroupSlTp(ext.orderType, l1Px, ext, 1, digits, pip, tickSz, limSlPx, limTpPx, limSlPips, limTpPips);

      QS6SignalCandidate sigL;
      ZeroMemory(sigL);
      sigL.valid        = true;
      sigL.decisionUtc  = utcNow;
      sigL.signalId     = ext.id;
      sigL.playbook     = "TG_SIGNAL_COPIER";
      sigL.playbookCode = 99;
      sigL.regime       = g_lastReg;
      sigL.sessionId    = g_md.ClassifySessionUtc(utcNow);
      sigL.orderType    = ext.orderType;
      sigL.direction    = ext.direction;
      sigL.slPips       = limSlPips;
      sigL.tpPips       = limTpPips;
      sigL.plannedRR    = (limSlPips > 0.0) ? NormalizeDouble(limTpPips / limSlPips, 2) : 1.5;
      sigL.priority     = 10;
      sigL.reason       = "TG_LIMIT_" + ext.direction;
      sigL.reasonDetail = StringFormat("Pending %s LIMIT [%s] Zona %.2f-%.2f | SL %.2f TP %.2f",
                                       ext.direction, ext.source, ext.zoneLow, ext.zoneHigh, limSlPx, limTpPx);

      double lotL1 = 0.0, lotL2 = 0.0, riskL1 = 0.0, riskL2 = 0.0;
      int layers = 3;
      string riskReason = "";
      if(!g_rm.ApproveAndSize(utcNow, sigL, 1.0, 1.0, g_openMeta, g_openMetaCount,
                              lotL1, lotL2, riskL1, riskL2, layers, riskReason, 3))
      {
         g_ev.LogRiskAlert(utcNow, sym, "TG_LIMIT_RISK_" + riskReason,
                           StringFormat("Pending %s LIMIT dari %s ditahan Risk Manager (%s).", ext.direction, ext.source, riskReason),
                           pace.totalPLToday, AccountInfoDouble(ACCOUNT_BALANCE), AccountInfoDouble(ACCOUNT_EQUITY));
         return;
      }

      long entryGroupId = (long)utcNow;
      int placedCnt = 0;
      string summary = "";
      string lastErr = "";
      PlaceZoneEdgeLimits(utcNow, ext, entryGroupId, lotL1, 1, placedCnt, summary, lastErr);

      if(placedCnt > 0)
      {
         g_ev.LogRiskAlert(utcNow, sym, "TG_LIMIT_PLACED",
                           StringFormat("Pending %s LIMIT (3 Zona: Awal, Tengah, Akhir) dari %s aktif (GTC): %s",
                                        ext.direction, ext.source, summary),
                           pace.totalPLToday, AccountInfoDouble(ACCOUNT_BALANCE), AccountInfoDouble(ACCOUNT_EQUITY));
         PushDiagnostics(utcNow, g_md.ClassifySessionUtc(utcNow), true, true);
      }
      else
      {
         g_ev.LogRiskAlert(utcNow, sym, "TG_LIMIT_ERR",
                           StringFormat("Gagal pasang %s LIMIT dari %s: %s", ext.direction, ext.source, lastErr),
                           pace.totalPLToday, AccountInfoDouble(ACCOUNT_BALANCE), AccountInfoDouble(ACCOUNT_EQUITY));
      }
      return;
   }

   MqlTick tk;
   if(!SymbolInfoTick(sym, tk) || tk.ask <= 0.0 || tk.bid <= 0.0) return;

   double entryPx = (ext.orderType == ORDER_TYPE_BUY) ? tk.ask : tk.bid;
   double spreadPips = (tk.ask - tk.bid) / pip;

   // Emergency Guard 1: Extreme Spread Filter
   if(spreadPips > InpMaxSpreadPips)
   {
      g_ev.LogRiskAlert(utcNow, sym, "TG_SIG_SPREAD_HIGH",
                        StringFormat("Sinyal %s dari %s ditolak: spread terlalu lebar (%.1fp > %.1fp).",
                                     ext.direction, ext.source, spreadPips, InpMaxSpreadPips),
                        pace.totalPLToday, AccountInfoDouble(ACCOUNT_BALANCE), AccountInfoDouble(ACCOUNT_EQUITY));
      return;
   }

   // Emergency Guard 2: Anti-Slippage Entry Zone Drift (when zone is specified)
   if(ext.zoneLow > 0.0 && ext.zoneHigh > 0.0)
   {
      double driftPips = 0.0;
      if(entryPx < ext.zoneLow)       driftPips = (ext.zoneLow - entryPx) / pip;
      else if(entryPx > ext.zoneHigh) driftPips = (entryPx - ext.zoneHigh) / pip;
      if(driftPips > 50.0)
      {
         g_ev.LogRiskAlert(utcNow, sym, "TG_SIG_ZONE_DRIFT",
                           StringFormat("Sinyal %s dari %s ditolak: harga %.2f sudah lari %.1fp dari zona %.2f-%.2f (maks 50p).",
                                        ext.direction, ext.source, entryPx, driftPips, ext.zoneLow, ext.zoneHigh),
                           pace.totalPLToday, AccountInfoDouble(ACCOUNT_BALANCE), AccountInfoDouble(ACCOUNT_EQUITY));
         return;
      }
   }

   bool hasZone   = (ext.zoneLow > 0.0 && ext.zoneHigh > 0.0);
   bool isInstant = (ext.sigMode == "INSTANT" || !hasZone);

   double l1SlPx = 0.0, l1TpPx = 0.0, slPips = 0.0, tp1Pips = 0.0;
   ResolveGroupSlTp(ext.orderType, entryPx, ext, 1, digits, pip, tickSz, l1SlPx, l1TpPx, slPips, tp1Pips);

   QS6SignalCandidate sig;
   ZeroMemory(sig);
   sig.valid        = true;
   sig.decisionUtc  = utcNow;
   sig.signalId     = ext.id;
   sig.playbook     = "TG_SIGNAL_COPIER";
   sig.playbookCode = 99;
   sig.regime       = g_lastReg;
   sig.sessionId    = g_md.ClassifySessionUtc(utcNow);
   sig.orderType    = ext.orderType;
   sig.direction    = ext.direction;
   sig.slPips       = slPips;
   sig.tpPips       = tp1Pips;
   sig.plannedRR    = (slPips > 0.0) ? NormalizeDouble(tp1Pips / slPips, 2) : 1.5;
   sig.priority     = 10;
   sig.reason       = "TG_COPIER_" + ext.direction;
   sig.reasonDetail = StringFormat("Sinyal Telegram [%s] Entry %.2f (Zona %.2f-%.2f) | SL %.2f TP %.2f",
                                   ext.source, entryPx, ext.zoneLow, ext.zoneHigh, l1SlPx, l1TpPx);

   int reqLayers = isInstant ? 1 : 4; // 1 Market (L1) + 3 Zone Limits (L2 Awal, L3 Tengah, L4 Akhir)
   double lotL1 = 0.0, lotL2 = 0.0, riskL1 = 0.0, riskL2 = 0.0;
   int layers = reqLayers;
   string riskReason = "";
   if(!g_rm.ApproveAndSize(utcNow, sig, 1.0, 1.0, g_openMeta, g_openMetaCount,
                           lotL1, lotL2, riskL1, riskL2, layers, riskReason, reqLayers))
   {
      g_ev.LogRiskAlert(utcNow, sym, "TG_SIG_RISK_" + riskReason,
                        StringFormat("Sinyal %s dari %s ditahan Risk Manager (%s).", ext.direction, ext.source, riskReason),
                        pace.totalPLToday, AccountInfoDouble(ACCOUNT_BALANCE), AccountInfoDouble(ACCOUNT_EQUITY));
      return;
   }

   string gearStr = g_rm.PaceModeShortName();
   long entryGroupId = (long)utcNow;
   ulong firstTicket = 0;
   int executedCount = 0;
   string lastErr = "";

   // Execute exactly 1 Market layer (L1) with reduced lot (40% of zone lot) to cut top/bottom-of-zone SL drag
   {
      double minVolM  = SymbolInfoDouble(sym, SYMBOL_VOLUME_MIN);
      double stepVolM = SymbolInfoDouble(sym, SYMBOL_VOLUME_STEP);
      if(minVolM <= 0.0) minVolM = 0.01;
      if(stepVolM <= 0.0) stepVolM = 0.01;
      double mktLot = (!isInstant && hasZone && lotL1 > minVolM)
                      ? NormalizeDouble(MathMax(minVolM, MathFloor((lotL1 * 0.40) / stepVolM) * stepVolM), 2)
                      : lotL1;
      double mktRisk = (lotL1 > 0.0) ? NormalizeDouble(riskL1 * (mktLot / lotL1), 2) : riskL1;

      ulong ticket = 0;
      double fillPx = 0.0, slDist = 0.0;
      string execErr = "";
      string fullReason = StringFormat("%s | L1 Market (1M%s)", sig.reasonDetail, (isInstant ? "" : "+3L Zona"));

      if(g_ex.ExecuteOrderLayer(sig, mktLot, tp1Pips, 1, reqLayers, 0, ticket, fillPx, slDist, execErr, l1SlPx, l1TpPx, true))
      {
         firstTicket = ticket;
         executedCount = 1;
         g_lastEntryUtc = utcNow;
         g_pm.RegisterNew(ticket, utcNow, fillPx, slDist, mktRisk, sig.playbook, g_openMeta, g_openMetaCount,
                          entryGroupId, 1, gearStr, sig.reason, fullReason, g_ex.LastSlippagePips());
         QS6SignalCandidate sigLayer = sig;
         sigLayer.tpPips = tp1Pips;
         g_tj.LogSignalAndDecision(sigLayer, "EXECUTED", mktLot, mktRisk, gearStr, ticket, fullReason);

         double posSl = 0.0, posTp = 0.0;
         if(PositionSelectByTicket(ticket))
         {
            posSl = PositionGetDouble(POSITION_SL);
            posTp = PositionGetDouble(POSITION_TP);
         }
         g_ev.LogEntry(utcNow, ticket, entryGroupId, 1, reqLayers, sym,
                       sig.direction, mktLot, fillPx, posSl, posTp, sig.slPips, tp1Pips,
                       sig.playbook, 1.0, 0.50, gearStr, fullReason,
                       AccountInfoDouble(ACCOUNT_BALANCE), AccountInfoDouble(ACCOUNT_EQUITY));
      }
      else
      {
         lastErr = execErr;
         g_tj.LogSignalAndDecision(sig, "EXEC_ERR:" + execErr, mktLot, mktRisk, gearStr, 0, fullReason);
      }
   }

   int zonePlacedCnt = 0;
   string zoneSummary = "";
   if(!isInstant && hasZone && executedCount > 0)
   {
      double limLot = (lotL2 > 0.0) ? lotL2 : lotL1;
      string limErr = "";
      PlaceZoneEdgeLimits(utcNow, ext, entryGroupId, limLot, 2, zonePlacedCnt, zoneSummary, limErr);
   }

   if(executedCount > 0)
   {
      g_rm.OnExecutedEntry(executedCount, utcNow);
      g_lastStatus = StringFormat("TG_ENTERED_%s_%s(%dM+%dL)", gearStr, sig.direction, executedCount, zonePlacedCnt);
      g_lastBarDecisionUtc = utcNow;
      g_lastDiag.state     = "ACTIVE_ENTRY";
      g_lastDiag.gateCode  = "TG_COPIER_" + sig.direction;
      g_lastDiag.headline  = StringFormat("ENTRY SINYAL TELEGRAM: %s %s (%d Market + %d Limit)",
                                          sig.direction, ext.source, executedCount, zonePlacedCnt);
      g_lastDiag.detail    = sig.reasonDetail + (StringLen(zoneSummary) > 0 ? (" | " + zoneSummary) : "");
      if(zonePlacedCnt > 0)
      {
         g_ev.LogRiskAlert(utcNow, sym, "TG_LIMIT_PLACED",
                           StringFormat("Pending %s Zone Limit (3 Zona: Awal, Tengah, Akhir) dari %s aktif (GTC): %s",
                                        ext.direction, ext.source, zoneSummary),
                           pace.totalPLToday, AccountInfoDouble(ACCOUNT_BALANCE), AccountInfoDouble(ACCOUNT_EQUITY));
      }
      PushDiagnostics(utcNow, g_md.ClassifySessionUtc(utcNow), true, true);
   }
   else
   {
      g_ev.LogRiskAlert(utcNow, sym, "TG_SIG_EXEC_ERR",
                        StringFormat("Gagal eksekusi sinyal %s dari %s: %s", ext.direction, ext.source, lastErr),
                        pace.totalPLToday, AccountInfoDouble(ACCOUNT_BALANCE), AccountInfoDouble(ACCOUNT_EQUITY));
   }
}

void RecoverMissedClosedDeals(const datetime utcNow)
{
   if(MQLInfoInteger(MQL_TESTER)) return;
   datetime srvNow = TimeCurrent();
   if(srvNow <= 0) return;
   if(!HistorySelect(srvNow - 86400, srvNow + 300)) return;

   string sym = g_md.SymbolName();
   ulong  cPosIds[];
   ulong  cMagics[];
   double cNetPls[];
   double cLots[];
   double cClosePxs[];
   string cCmts[];
   string cDirs[];
   int    cCnt = 0;

   int total = HistoryDealsTotal();
   for(int i = 0; i < total; i++)
   {
      ulong dealTicket = HistoryDealGetTicket(i);
      if(dealTicket == 0) continue;
      if((ENUM_DEAL_ENTRY)HistoryDealGetInteger(dealTicket, DEAL_ENTRY) != DEAL_ENTRY_OUT) continue;
      if(HistoryDealGetString(dealTicket, DEAL_SYMBOL) != sym) continue;

      ulong dMagic = (ulong)HistoryDealGetInteger(dealTicket, DEAL_MAGIC);
      if(dMagic != InpMagicNumber && dMagic != 0) continue;

      ulong posId = (ulong)HistoryDealGetInteger(dealTicket, DEAL_POSITION_ID);
      if(posId == 0) continue;

      double netPl   = HistoryDealGetDouble(dealTicket, DEAL_PROFIT) +
                       HistoryDealGetDouble(dealTicket, DEAL_SWAP) +
                       HistoryDealGetDouble(dealTicket, DEAL_COMMISSION);
      double lot     = HistoryDealGetDouble(dealTicket, DEAL_VOLUME);
      double closePx = HistoryDealGetDouble(dealTicket, DEAL_PRICE);
      string cmt     = HistoryDealGetString(dealTicket, DEAL_COMMENT);
      ENUM_DEAL_TYPE dealType = (ENUM_DEAL_TYPE)HistoryDealGetInteger(dealTicket, DEAL_TYPE);
      string origDir = (dealType == DEAL_TYPE_SELL) ? "BUY" : "SELL";

      ArrayResize(cPosIds, cCnt + 1);
      ArrayResize(cMagics, cCnt + 1);
      ArrayResize(cNetPls, cCnt + 1);
      ArrayResize(cLots, cCnt + 1);
      ArrayResize(cClosePxs, cCnt + 1);
      ArrayResize(cCmts, cCnt + 1);
      ArrayResize(cDirs, cCnt + 1);

      cPosIds[cCnt]   = posId;
      cMagics[cCnt]   = dMagic;
      cNetPls[cCnt]   = netPl;
      cLots[cCnt]     = lot;
      cClosePxs[cCnt] = closePx;
      cCmts[cCnt]     = cmt;
      cDirs[cCnt]     = origDir;
      cCnt++;
   }

   for(int i = 0; i < cCnt; i++)
   {
      ulong posId = cPosIds[i];
      if(g_tj.IsPositionLogged(posId)) continue;
      bool owned = (cMagics[i] == InpMagicNumber) || IsPositionOwnedByMagic(posId, InpMagicNumber);
      if(!owned) continue;

      double initRisk = MathMax(10.0, cLots[i] * 600.0);
      double rMult    = cNetPls[i] / initRisk;

      g_tj.LogClosedDeal(posId, utcNow, sym, cLots[i], cNetPls[i], initRisk, cCmts[i],
                         "RECOVERED", cDirs[i], 0.0, cClosePxs[i], 0, "MANUAL_CLOSE", 0.0);
      QS6DailyPaceState paceAfter = g_rm.GetDailyPaceState();
      g_ev.LogClose(utcNow, posId, (long)posId, 1, sym, cDirs[i], cLots[i],
                    0.0, cClosePxs[i], cNetPls[i], initRisk, rMult, "MANUAL_CLOSE", "RECOVERED", 0,
                    AccountInfoDouble(ACCOUNT_BALANCE), AccountInfoDouble(ACCOUNT_EQUITY),
                    paceAfter.realizedPLToday, cCmts[i]);
      PrintFormat("[QS6_RECOVER] Recovered missed closed deal #%I64u P/L=%.2f", posId, cNetPls[i]);
   }
}

void OnTimer()
{
   LoadRuntimeConfigFromFile(g_rtCfg);
   ApplyRuntimeConfigOverrides();
   datetime utcNow = g_md.NowUtc();
   g_rm.RefreshDailyPaceState(utcNow);
   // Cancel un-filled pending orders when High-Impact USD News Shield activates
   string tmrNewsEv = ""; datetime tmrNewsEvUtc = 0, tmrNewsResUtc = 0; int tmrNewsRemMin = 0;
   if(OrdersTotal() > 0 && g_md.GetActiveUsdNewsInfo(utcNow, tmrNewsEv, tmrNewsEvUtc, tmrNewsResUtc, tmrNewsRemMin))
   {
      int newsCancelled = g_pm.CancelAllPendingOrders("USD_NEWS_SHIELD");
      if(newsCancelled > 0)
      {
         QS6DailyPaceState psN = g_rm.GetDailyPaceState();
         g_ev.LogRiskAlert(utcNow, g_md.SymbolName(), "NEWS_SHIELD_CANCEL_PENDING",
                           StringFormat("News %s (rilis %s): %d pending limit otomatis dibatalkan. Bot jalan lagi %s (~%dm lagi).",
                                        tmrNewsEv, g_md.FormatWibHHMM(tmrNewsEvUtc), newsCancelled,
                                        g_md.FormatWibHHMM(tmrNewsResUtc), tmrNewsRemMin),
                           psN.totalPLToday, AccountInfoDouble(ACCOUNT_BALANCE), AccountInfoDouble(ACCOUNT_EQUITY));
      }
   }
   ProcessExternalTelegramSignal();
   PushDiagnostics(utcNow, g_md.ClassifySessionUtc(utcNow), false);
}

void OnTick()
{
   ProcessExternalTelegramSignal();
   // 0. Live Intrabar Protection: Daily Max Basket Harvest, Profit Ratchet & 5s Fast SL+ / Trailing
   if(g_openMetaCount > 0 || PositionsTotal() > 0)
   {
      string harvestReason = "";
      if(g_rm.ShouldHarvestOpenPositions(harvestReason))
      {
         int closedCnt = g_pm.CloseAllPositions(harvestReason, g_openMeta, g_openMetaCount);
         datetime uNow = g_md.NowUtc();
         g_rm.RefreshDailyPaceState(uNow);
         g_lastStatus = harvestReason;
         QS6DailyPaceState ps = g_rm.GetDailyPaceState();
         EmitDailyRiskAlertOnce(uNow, harvestReason,
                                StringFormat("%s: menutup %d posisi terbuka (Daily P/L %+.2f).", harvestReason, closedCnt, ps.totalPLToday),
                                ps.totalPLToday);
         PushDiagnostics(uNow, g_md.ClassifySessionUtc(uNow), true);
         return;
      }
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
   ApplyRuntimeConfigOverrides();
   g_rm.RefreshDailyPaceState(m5CloseUtc);

   QS6FeatureVector fv;
   if(!g_fe.ComputeOnClosedBar(g_md, m5OpenUtc, m5CloseUtc, fv, false))
   {
      g_lastStatus = "WAIT_DATA";
      return;
   }
   g_lastFv = fv;
   g_lastReg = g_rd.Classify(fv);
   g_ev.WriteLatestFeatures(m5CloseUtc, g_md.SymbolName(), g_lastReg, g_lastStatus, g_lastDiag, fv);

   double sigClose = iClose(g_md.SymbolName(), InpSignalTimeframe, 1);
   if(sigClose <= 0.0) sigClose = fv.closePrice;
   double sigAtr = (InpSignalTimeframe == PERIOD_M1) ? MathMax(0.35, fv.m1AtrPrice)
                 : ((InpSignalTimeframe == PERIOD_M5) ? MathMax(0.60, fv.m5AtrPrice) : fv.m15AtrPrice);
   g_pm.ManageOnClosedM15Bar(m5CloseUtc, sigClose, sigAtr, g_openMeta, g_openMetaCount);

   EvaluateAndExecutePureEa(m5CloseUtc, fv, g_lastReg);

   PushDiagnostics(g_md.NowUtc(), fv.sessionId, true, false);
}

void EvaluateAndExecutePureEa(const datetime barCloseUtc, const QS6FeatureVector &fv, const ENUM_QS6_REGIME reg)
{
   string sym = g_md.SymbolName();
   if(!IsXauSymbol(sym))
   {
      g_lastPureEaDiagNote = "STANDBY: Pure EA hanya aktif di pair XAUUSD";
      return;
   }
   if(g_rtCfg.pauseEa || !g_rtCfg.enablePureEa || !HasAnyPureEaPlaybookEnabled(g_rtCfg))
   {
      g_lastPureEaDiagNote = g_rtCfg.pauseEa ? "PAUSED: Master bot dijeda" : "OFF: Pure EA atau playbook dinonaktifkan";
      return;
   }
   if(g_ext.HasPendingCommand())
   {
      g_lastPureEaDiagNote = "YIELD: Menunggu eksekusi perintah TG Copier (Prioritas 1)";
      return; // Priority 1: yield immediately to Group 1 Telegram signal
   }

   datetime utcNow = g_md.NowUtc();
   if(g_md.IsUsdNewsShieldActive(utcNow))
   {
      g_lastPureEaDiagNote = "BLOCK: Pure EA ditahan USD News Shield";
      return;
   }
   double eaSpBase = (InpPureEaMaxSpreadPips > 0.0) ? InpPureEaMaxSpreadPips : InpMaxSpreadPips;
   double spLimit  = MathMax(eaSpBase, fv.rollingMedSpread * InpMaxSpreadMedianMult);
   if(fv.spreadPips > spLimit)
   {
      g_lastPureEaDiagNote = StringFormat("BLOCK: Spread Pure EA %.1fp > batas %.1fp", fv.spreadPips, spLimit);
      return;
   }

   if(reg == REGIME_CHAOTIC_EVENT || (InpPureEaBlockHighVol && reg == REGIME_TREND_HIGH_VOL))
   {
      g_lastPureEaDiagNote = "WAIT: Regime " + g_dm.RegimeName(reg) + " ditahan filter Pure EA";
      return;
   }
   if((!InpAllowAsiaSession && fv.sessionId == SESS_ASIA) ||
      (InpPureEaBlockNyLate && fv.sessionId == SESS_NY_LATE) ||
      fv.sessionId == SESS_ROLLOVER_DEAD ||
      fv.sessionId == SESS_FRIDAY_CUTOFF ||
      fv.sessionId == SESS_WEEKEND)
   {
      g_lastPureEaDiagNote = "WAIT: Sesi " + g_dm.SessionName(fv.sessionId) + " ditahan filter Pure EA";
      return;
   }

   if(g_lastPureEaEntryUtc > 0 && (barCloseUtc - g_lastPureEaEntryUtc) < InpMinSignalGapMinutes * 60)
   {
      int remSec = (int)(InpMinSignalGapMinutes * 60 - (barCloseUtc - g_lastPureEaEntryUtc));
      g_lastPureEaDiagNote = StringFormat("WAIT: Cooldown Pure EA (%ds lagi)", MathMax(1, remSec));
      return;
   }

   QS6DailyPaceState pace = g_rm.GetDailyPaceState();
   if(pace.lossLimitReachedToday || g_rm.IsGlobalHalted())
   {
      g_lastPureEaDiagNote = "BLOCK: Daily Loss / Global HWM Halt aktif";
      return;
   }

   g_se.SetSlTpOverrides(g_rtCfg.minSlPips, g_rtCfg.maxSlPips, g_rtCfg.tp2R);
   QS6SignalCandidate cands[];
   int candCnt = g_se.EvaluateCandidates(g_md, fv, reg, cands, pace.paceMode, g_rtCfg, false);
   if(candCnt <= 0)
   {
      MqlDateTime mdtUtc;
      TimeToStruct(barCloseUtc, mdtUtc);
      bool blockedHour = ((InpPureEaBlockUtcHourMask & (1 << mdtUtc.hour)) != 0);
      g_lastPureEaDiagNote = blockedHour
         ? StringFormat("WAIT: Jam UTC %02d diblokir filter HF M1", mdtUtc.hour)
         : StringFormat("SCAN: Belum ada setup Pure EA di bar %s (%s)", EnumToString(InpSignalTimeframe), g_dm.RegimeName(reg));
      return;
   }

   QS6SignalCandidate sig;
   int agreeCnt = 0;
   if(!g_sa.Resolve(cands, candCnt, sig, agreeCnt) || !sig.valid)
   {
      g_lastPureEaDiagNote = "SCAN: Kandidat sinyal konflik / belum tervalidasi";
      return;
   }

   // Uniform Cross-System BE+ & Same-Direction Lock (Group 1 > Pure EA > Group 2)
   string lockReason = "";
   if(!CheckSymbolBeDirectionLock(sym, sig.orderType, lockReason, true))
   {
      g_tj.LogSignalAndDecision(sig, "BLOCKED_" + lockReason, 0.0, 0.0, "PURE_EA", 0, sig.reasonDetail);
      g_lastStatus = "PURE_EA_" + lockReason;
      g_lastPureEaDiagNote = StringFormat("WAIT: Pure EA %s %s ditahan (%s)", sig.direction, sig.playbook, lockReason);
      return;
   }

   QS6MLResponse qResp;
   if(!g_qg.Evaluate(g_md, fv, sig, agreeCnt, pace.paceMode, barCloseUtc, qResp, false) || qResp.verdict != "ALLOW")
   {
      g_tj.LogSignalAndDecision(sig, "VETO:" + qResp.errorReason, 0.0, 0.0, "PURE_EA", 0, sig.reasonDetail);
      g_lastQualScore = qResp.calibratedProb;
      g_lastPureEaDiagNote = StringFormat("VETO: %s %s (%s | Q=%.0f)", sig.direction, sig.playbook, qResp.errorReason, qResp.calibratedProb);
      return;
   }
   g_lastQualScore = qResp.calibratedProb;

   double lotL1 = 0.0, lotL2 = 0.0, riskL1 = 0.0, riskL2 = 0.0;
   int layers = 1;
   string riskReason = "";
   double eaLotOverride = (g_rtCfg.lotPureEa > 0.0) ? g_rtCfg.lotPureEa : 0.0;
   int reqEaLayers = MathMax(1, InpPureEaEntryLayers);
   if(!g_rm.ApproveAndSize(barCloseUtc, sig, fv.vals[19], qResp.suggestedEdgeMult, g_openMeta, g_openMetaCount,
                           lotL1, lotL2, riskL1, riskL2, layers, riskReason, reqEaLayers, eaLotOverride))
   {
      g_tj.LogSignalAndDecision(sig, "RISK_" + riskReason, 0.0, 0.0, "PURE_EA", 0, sig.reasonDetail);
      g_lastPureEaDiagNote = StringFormat("RISK: %s %s (%s)", sig.direction, sig.playbook, riskReason);
      return;
   }

   long entryGroupId = (long)barCloseUtc;
   ulong firstTicket = 0;
   int executedCount = 0;
   string lastErr = "";
   string gearStr = "PURE_EA";
   double effTp1R = (g_rtCfg.tp1R >= 0.25) ? g_rtCfg.tp1R : InpLayer1TpR;

   for(int lyr = 1; lyr <= layers; lyr++)
   {
      ulong ticket = 0;
      double fillPx = 0.0, slDist = 0.0;
      string execErr = "";
      double lyrLot  = (lyr == 1) ? lotL1 : lotL2;
      double lyrRisk = (lyr == 1) ? riskL1 : riskL2;
      double lyrTpPips = (layers == 2 && lyr == 1) ? NormalizeDouble(sig.slPips * effTp1R, 1) : sig.tpPips;
      string lyrRole = (layers == 2)
         ? ((lyr == 1) ? StringFormat("Layer 1 TP1 Cepat (%.2fR = %.1fp)", effTp1R, lyrTpPips)
                       : StringFormat("Layer 2 Runner TP2 (SL+ +%.2fR saat TP1)", InpLayer2LockFracOnTp1))
         : StringFormat("Single Layer TP (%.1fp)", lyrTpPips);
      string fullReason = StringFormat("[PURE EA XAU] %s | %s | %s", sig.reasonDetail, qResp.errorReason, lyrRole);

      bool useExactTp = (lyrTpPips > 0.0 && lyrTpPips < sig.slPips);
      if(g_ex.ExecuteOrderLayer(sig, lyrLot, lyrTpPips, lyr, layers, firstTicket, ticket, fillPx, slDist, execErr, 0.0, 0.0, useExactTp))
      {
         if(lyr == 1) firstTicket = ticket;
         executedCount++;
         g_lastEntryUtc = barCloseUtc;
         g_lastPureEaEntryUtc = barCloseUtc;
         g_pm.RegisterNew(ticket, barCloseUtc, fillPx, slDist, lyrRisk, sig.playbook, g_openMeta, g_openMetaCount,
                          entryGroupId, lyr, gearStr, sig.reason, fullReason, g_ex.LastSlippagePips());
         QS6SignalCandidate sigLayer = sig;
         sigLayer.tpPips = lyrTpPips;
         g_tj.LogSignalAndDecision(sigLayer, "EXECUTED", lyrLot, lyrRisk, gearStr, ticket, fullReason);

         double posSl = 0.0, posTp = 0.0;
         if(PositionSelectByTicket(ticket))
         {
            posSl = PositionGetDouble(POSITION_SL);
            posTp = PositionGetDouble(POSITION_TP);
         }
         g_ev.LogEntry(utcNow, ticket, entryGroupId, lyr, layers, sym,
                       sig.direction, lyrLot, fillPx, posSl, posTp, sig.slPips, lyrTpPips,
                       sig.playbook, qResp.calibratedProb, qResp.decisionThreshold, gearStr, fullReason,
                       AccountInfoDouble(ACCOUNT_BALANCE), AccountInfoDouble(ACCOUNT_EQUITY));
      }
      else
      {
         lastErr = execErr;
         g_tj.LogSignalAndDecision(sig, "EXEC_ERR:" + execErr, lyrLot, lyrRisk, gearStr, 0, fullReason);
      }
   }

   if(executedCount > 0)
   {
      g_rm.OnExecutedEntry(executedCount, barCloseUtc);
      g_lastStatus = StringFormat("PURE_EA_%s(%dL)", sig.direction, executedCount);
      g_lastPureEaDiagNote = StringFormat("EXECUTED: %s %s (%dL x %.2f | Q=%.0f)", sig.direction, sig.playbook, executedCount, lotL1, qResp.calibratedProb);
      g_lastBarDecisionUtc = utcNow;
      g_lastDiag.state     = "ACTIVE_ENTRY";
      g_lastDiag.gateCode  = "PURE_EA_" + sig.direction + "_" + sig.reason;
      g_lastDiag.headline  = StringFormat("ENTRY PURE EA (XAUUSD): %s %s (%d Layer | %.2f Lot)",
                                          sig.direction, sig.playbook, executedCount, (executedCount == 2 ? lotL1 + lotL2 : lotL1));
      g_lastDiag.detail    = sig.reasonDetail + " | " + qResp.errorReason;
      PushDiagnostics(utcNow, fv.sessionId, true, true);
   }
   else
   {
      g_lastStatus = "PURE_EA_EXEC_ERR:" + lastErr;
   }
}
//+------------------------------------------------------------------+
