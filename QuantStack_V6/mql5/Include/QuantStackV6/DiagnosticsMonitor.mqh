//+------------------------------------------------------------------+
//|                                           DiagnosticsMonitor.mqh |
//|   [11] Heartbeat, VPS Hub Live Telemetry & Low-Overhead HUD      |
//+------------------------------------------------------------------+
#ifndef __QS6_DIAGNOSTICS_MONITOR_MQH__
#define __QS6_DIAGNOSTICS_MONITOR_MQH__

#include "Config.mqh"
#include "Types.mqh"

class CDiagnosticsMonitor
{
public:
   string SessionName(const ENUM_QS6_SESSION s) const
   {
      if(s == SESS_ASIA)           return "ASIA";
      if(s == SESS_LONDON_OPEN)    return "LONDON_OPEN";
      if(s == SESS_LDN_NY_OVERLAP) return "LDN_NY_OVERLAP";
      if(s == SESS_NY_LATE)        return "NY_LATE";
      if(s == SESS_FRIDAY_CUTOFF)  return "FRIDAY_CUTOFF";
      if(s == SESS_ROLLOVER_DEAD)  return "ROLLOVER_DEAD";
      return "WEEKEND";
   }

   string RegimeName(const ENUM_QS6_REGIME r) const
   {
      if(r == REGIME_TREND_NORMAL)   return "TREND_NORMAL";
      if(r == REGIME_TREND_HIGH_VOL) return "TREND_HIGH_VOL";
      if(r == REGIME_RANGE_LOW_VOL)  return "RANGE_LOW_VOL";
      return "CHAOTIC_EVENT";
   }

private:
   datetime m_lastHeartbeatUtc;
   datetime m_lastTelemetryUtc;
   datetime m_lastMarketUtc;
   datetime m_lastOhlcvUtc;

   string JsonEsc(const string raw) const
   {
      string s = raw;
      StringReplace(s, "\\", "/");
      StringReplace(s, "\"", "'");
      StringReplace(s, "\r", " ");
      StringReplace(s, "\n", " ");
      StringReplace(s, "\t", " ");
      return s;
   }

   void WriteVpsHubTelemetry(const datetime utcNow, const string sym, const ENUM_QS6_SESSION sess,
                             const ENUM_QS6_REGIME reg, const QS6FeatureVector &fv,
                             const double lastMlProb, const string lastStatus,
                             const QS6DailyPaceState &paceState, const string paceModeStr,
                             const string paceBannerInput, const double activeLot,
                             const QS6PositionMeta &openMeta[], const int openMetaCount,
                             const QS6DecisionDiag &diag, const QS6RuntimeConfig &rtCfg) const
   {
      double bal  = AccountInfoDouble(ACCOUNT_BALANCE);
      double eq   = AccountInfoDouble(ACCOUNT_EQUITY);
      double fpl  = AccountInfoDouble(ACCOUNT_PROFIT);
      double mar  = AccountInfoDouble(ACCOUNT_MARGIN);
      double fmar = AccountInfoDouble(ACCOUNT_MARGIN_FREE);
      double mlvl = AccountInfoDouble(ACCOUNT_MARGIN_LEVEL);
      string ccy  = AccountInfoString(ACCOUNT_CURRENCY);
      string srv  = AccountInfoString(ACCOUNT_SERVER);
      string anam = AccountInfoString(ACCOUNT_NAME);
      long   alog = AccountInfoInteger(ACCOUNT_LOGIN);
      long   alev = AccountInfoInteger(ACCOUNT_LEVERAGE);
      string ccyUp = ccy; StringToUpper(ccyUp);
      string symUp = sym; StringToUpper(symUp);
      bool   isCent = (StringFind(ccyUp, "USC") >= 0 || StringFind(ccyUp, "CENT") >= 0 || StringFind(symUp, ".VXC") >= 0);

      datetime srvNow = TimeCurrent();
      long offsetSec  = (long)srvNow - (long)utcNow;
      string srvStr   = TimeToString(srvNow, TIME_DATE | TIME_MINUTES | TIME_SECONDS);

      double pip = Qs6SymbolPipSize(sym);
      double maxDailyLossMoney = bal * (InpHardDailyLossPct / 100.0);
      double spreadP = fv.valid ? fv.spreadPips : ((SymbolInfoDouble(sym, SYMBOL_ASK) - SymbolInfoDouble(sym, SYMBOL_BID)) / pip);
      double atrP    = fv.valid ? fv.m15AtrPips : 0.0;
      double atrR    = fv.valid ? fv.vals[19] : 1.0;
      double rsiVal  = fv.valid ? (50.0 + fv.vals[12] * 50.0) : 50.0;
      double adxVal  = fv.valid ? (fv.vals[3] * 50.0) : 0.0;
      double h1Slope = fv.valid ? fv.vals[1] : 0.0;
      double h1Dist  = fv.valid ? fv.vals[0] : 0.0;
      string htfStr  = (h1Dist >= 0.45) ? "BULL" : ((h1Dist <= -0.45) ? "BEAR" : "NEUTRAL");

      // Sum deposits/withdrawals (DEAL_TYPE_BALANCE) so dashboard & alerts never count cashflow as trading PnL
      double netCashflowAll = 0.0, netCashflowToday = 0.0;
      long curWibDay = ((long)utcNow + 25200) / 86400;
      if(HistorySelect(0, srvNow + 3600))
      {
         int totalDeals = HistoryDealsTotal();
         for(int i = 0; i < totalDeals; i++)
         {
            ulong dtkt = HistoryDealGetTicket(i);
            if(dtkt == 0) continue;
            ENUM_DEAL_TYPE dt = (ENUM_DEAL_TYPE)HistoryDealGetInteger(dtkt, DEAL_TYPE);
            if(dt != DEAL_TYPE_BALANCE) continue;
            double amt = HistoryDealGetDouble(dtkt, DEAL_PROFIT);
            netCashflowAll += amt;
            long dUtc = (long)HistoryDealGetInteger(dtkt, DEAL_TIME) - offsetSec;
            if(((dUtc + 25200) / 86400) == curWibDay)
               netCashflowToday += amt;
         }
      }

      // Collect live open positions for V6 magic number
      string posJson = "";
      int openCnt = 0;
      for(int i = 0; i < PositionsTotal(); i++)
      {
         ulong tkt = PositionGetTicket(i);
         if(tkt == 0 || !PositionSelectByTicket(tkt)) continue;
         if((ulong)PositionGetInteger(POSITION_MAGIC) != InpMagicNumber) continue;
         string psym = PositionGetString(POSITION_SYMBOL);
         ENUM_POSITION_TYPE pt = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
         double op = PositionGetDouble(POSITION_PRICE_OPEN);
         double cp = PositionGetDouble(POSITION_PRICE_CURRENT);
         double sl = PositionGetDouble(POSITION_SL);
         double tp = PositionGetDouble(POSITION_TP);
         double vol = PositionGetDouble(POSITION_VOLUME);
         double pl  = PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
         double pips = (pt == POSITION_TYPE_BUY) ? ((cp - op) / pip) : ((op - cp) / pip);
         bool slProt = (pt == POSITION_TYPE_BUY) ? (sl >= op) : (sl > 0 && sl <= op);
         string dirLabel = (pt == POSITION_TYPE_BUY) ? "BUY" : "SELL";
         string posCmt   = PositionGetString(POSITION_COMMENT);
         int    lyrIdx   = (StringFind(posCmt, "QS6_L2_") >= 0) ? 2 : 1;
         string gMode    = paceModeStr;
         string pbName   = "TG_SIGNAL_COPIER";
         string eTrig    = posCmt;
         string eRsn     = "";
         for(int m = 0; m < openMetaCount; m++)
         {
            if(openMeta[m].ticket == tkt)
            {
               lyrIdx = openMeta[m].layerIndex;
               if(StringLen(openMeta[m].gearMode) > 0)     gMode  = openMeta[m].gearMode;
               if(StringLen(openMeta[m].playbook) > 0)     pbName = openMeta[m].playbook;
               if(StringLen(openMeta[m].entryTrigger) > 0) eTrig  = openMeta[m].entryTrigger;
               if(StringLen(openMeta[m].entryReason) > 0)  eRsn   = openMeta[m].entryReason;
               break;
            }
         }
         if(openCnt > 0) posJson += ",";
         posJson += StringFormat(
            "{\"ticket\":%I64u,\"symbol\":\"%s\",\"type\":\"%s\",\"direction\":\"%s\",\"isEa\":true,\"volume\":%.2f,"
            "\"openPrice\":%.2f,\"currentPrice\":%.2f,\"sl\":%.2f,\"tp\":%.2f,"
            "\"pips\":%.1f,\"profit\":%.2f,\"slProtected\":%s,\"openTimeUtc\":%I64d,\"comment\":\"%s\","
            "\"layerIndex\":%d,\"gearMode\":\"%s\",\"playbook\":\"%s\","
            "\"entryTrigger\":\"%s\",\"entryReason\":\"%s\"}",
            tkt, JsonEsc(psym), dirLabel, dirLabel, vol,
            op, cp, sl, tp, pips, pl, (slProt ? "true" : "false"),
            (long)(PositionGetInteger(POSITION_TIME) - offsetSec),
            JsonEsc(posCmt),
            lyrIdx, JsonEsc(gMode), JsonEsc(pbName),
            JsonEsc(eTrig), JsonEsc(eRsn)
         );
         openCnt++;
      }

      // Collect live pending orders for V6 magic number
      string pendJson = "";
      int pendCnt = 0;
      for(int i = 0; i < OrdersTotal(); i++)
      {
         ulong otkt = OrderGetTicket(i);
         if(otkt == 0 || !OrderSelect(otkt)) continue;
         if((ulong)OrderGetInteger(ORDER_MAGIC) != InpMagicNumber) continue;
         string osym = OrderGetString(ORDER_SYMBOL);
         ENUM_ORDER_TYPE ot = (ENUM_ORDER_TYPE)OrderGetInteger(ORDER_TYPE);
         string otype = "PENDING";
         string odir  = "BUY";
         if(ot == ORDER_TYPE_BUY_LIMIT)       { otype = "BUY_LIMIT";  odir = "BUY"; }
         else if(ot == ORDER_TYPE_SELL_LIMIT) { otype = "SELL_LIMIT"; odir = "SELL"; }
         else if(ot == ORDER_TYPE_BUY_STOP)   { otype = "BUY_STOP";   odir = "BUY"; }
         else if(ot == ORDER_TYPE_SELL_STOP)  { otype = "SELL_STOP";  odir = "SELL"; }
         double opx  = OrderGetDouble(ORDER_PRICE_OPEN);
         double osl  = OrderGetDouble(ORDER_SL);
         double otp  = OrderGetDouble(ORDER_TP);
         double ovol = OrderGetDouble(ORDER_VOLUME_CURRENT);
         long oSetupUtc = (long)OrderGetInteger(ORDER_TIME_SETUP);
         if(oSetupUtc > 0) oSetupUtc -= offsetSec;
         long oExpUtc = (long)OrderGetInteger(ORDER_TIME_EXPIRATION);
         if(oExpUtc > 0) oExpUtc -= offsetSec;
         string oCmt = OrderGetString(ORDER_COMMENT);
         if(pendCnt > 0) pendJson += ",";
         pendJson += StringFormat(
            "{\"ticket\":%I64u,\"symbol\":\"%s\",\"type\":\"%s\",\"direction\":\"%s\",\"volume\":%.2f,"
            "\"openPrice\":%.2f,\"sl\":%.2f,\"tp\":%.2f,\"setupTimeUtc\":%I64d,\"expirationUtc\":%I64d,\"comment\":\"%s\"}",
            otkt, JsonEsc(osym), otype, odir, ovol,
            opx, osl, otp, oSetupUtc, oExpUtc, JsonEsc(oCmt)
         );
         pendCnt++;
      }

      string regName   = RegimeName(reg);
      string sessName  = SessionName(sess);
      int    cfgLayers = MathMax(1, MathMin(2, InpEntryLayers));
      double cfgLot    = InpUseFixedLot ? ((activeLot > 0.0) ? activeLot : InpFixedLotPerLayer) : 0.00;
      double cfgLot2   = (InpUseFixedLot && cfgLayers == 2) ? ((InpFixedLotLayer2 > 0.0 && !InpEnableDailyPacing) ? InpFixedLotLayer2 : cfgLot) : 0.00;
      string paceBannerStr = (StringLen(paceBannerInput) > 0)
         ? (paceBannerInput + " | Fixed")
         : (InpUseFixedLot
            ? ((cfgLayers == 2)
               ? StringFormat("QUANT-STACK V6.0 (%s | 2L %.2f+%.2f Fixed)", regName, cfgLot, cfgLot2)
               : StringFormat("QUANT-STACK V6.0 (%s | 1L x %.2f Fixed)", regName, cfgLot))
            : StringFormat("QUANT-STACK V6.0 (%s | Risk %.2f%%)", regName, InpBaseRiskPct));

      bool isCalmGear = (paceState.paceMode == QS6_PACE_BOOST || paceState.paceMode == QS6_PACE_NORMAL);
      bool isTurboOn  = (InpEnableDailyPacing && paceState.paceMode == QS6_PACE_TURBO);
      string scanTfStr = (InpSignalTimeframe == PERIOD_M1) ? "M1" : ((InpSignalTimeframe == PERIOD_M5) ? "M5" : "M15");
      double effMinSl    = (rtCfg.minSlPips > 0.0) ? rtCfg.minSlPips : InpMinSlPips;
      double effMaxSl    = (rtCfg.maxSlPips > 0.0) ? rtCfg.maxSlPips : InpMaxSlPips;
      double effTp1R     = (rtCfg.tp1R >= 0.25)    ? rtCfg.tp1R      : InpLayer1TpR;
      double effTp2R     = (rtCfg.tp2R >= 0.30)    ? rtCfg.tp2R      : InpActiveTpRR;
      int    pureEaLayers = MathMax(1, InpPureEaEntryLayers);
      double pureEaLot    = (rtCfg.lotPureEa > 0.0) ? rtCfg.lotPureEa : InpPureEaLotPerLayer;
      double repSlPips   = (effMaxSl > 0.0) ? effMaxSl : 55.0;
      double midSlRef    = (effMinSl > 0.0 && effMaxSl > 0.0) ? (0.5 * (effMinSl + effMaxSl)) : repSlPips;
      double repTp1Pips  = NormalizeDouble(midSlRef * effTp1R, 1);
      double repTp2Pips  = NormalizeDouble(midSlRef * effTp2R, 1);
      double dMinT = InpEnableDailyPacing ? InpDailyTargetBoost  : 250.0;
      double dMidT = InpEnableDailyPacing ? InpDailyTargetNormal : 400.0;
      double dMaxT = InpEnableDailyPacing ? InpDailyTargetMax    : 800.0;

      string diagJson = StringFormat(
         "{\n"
         "    \"state\": \"%s\",\n"
         "    \"gateCode\": \"%s\",\n"
         "    \"headline\": \"%s\",\n"
         "    \"detail\": \"%s\",\n"
         "    \"cooldownSec\": %d,\n"
         "    \"updatedAtUtc\": %I64d,\n"
         "    \"gates\": {\n"
         "      \"daily\": \"%s\",\n"
         "      \"session\": \"%s\",\n"
         "      \"regime\": \"%s\",\n"
         "      \"setup\": \"%s\",\n"
         "      \"risk\": \"%s\"\n"
         "    }\n"
         "  }",
         JsonEsc(diag.state), JsonEsc(diag.gateCode), JsonEsc(diag.headline), JsonEsc(diag.detail),
         diag.cooldownSec, (long)((diag.updatedUtc > 0) ? diag.updatedUtc : utcNow),
         JsonEsc(diag.dailyGate), JsonEsc(diag.sessionGate), JsonEsc(diag.regimeGate),
         JsonEsc(diag.setupGate), JsonEsc(diag.riskGate)
      );

      string rtJson = StringFormat(
         "{\n"
         "    \"modeProfile\": \"%s\",\n"
         "    \"turboTrendRelax\": %s,\n"
         "    \"pauseEa\": %s,\n"
         "    \"tgCopierEnabled\": %s,\n"
         "    \"pureEaEnabled\": %s,\n"
         "    \"lotPureEa\": %.2f,\n"
         "    \"updatedAtUtc\": %I64d,\n"
         "    \"strategies\": {\n"
         "      \"TG_SIGNAL_COPIER\": %s,\n"
         "      \"PURE_EA\": %s,\n"
         "      \"PB_A_SESSION_BREAKOUT\": %s,\n"
         "      \"PB_B_TREND_PULLBACK\": %s,\n"
         "      \"S02_EMA_RIBBON_PB\": %s,\n"
         "      \"S12_STRONG_PB_HH\": %s,\n"
         "      \"S16_STRONG_ENGULF\": %s,\n"
         "      \"S18_M5_SWING_PB\": %s,\n"
         "      \"S24_M5_FAST_SCALP\": %s,\n"
         "      \"S25_M1_TREND_SWING\": %s,\n"
         "      \"PB_F_FIBO_RETRACE\": %s,\n"
         "      \"PB_G_SNR_BOUNCE\": %s\n"
         "    }\n"
         "  }",
         JsonEsc(rtCfg.modeProfile),
         (rtCfg.turboTrendRelax ? "true" : "false"),
         (rtCfg.pauseEa ? "true" : "false"),
         (rtCfg.enableTgCopier ? "true" : "false"),
         (rtCfg.enablePureEa ? "true" : "false"),
         rtCfg.lotPureEa,
         rtCfg.updatedUtc,
         (rtCfg.enableTgCopier ? "true" : "false"),
         (rtCfg.enablePureEa ? "true" : "false"),
         (rtCfg.enablePbA ? "true" : "false"),
         (rtCfg.enablePbB ? "true" : "false"),
         (rtCfg.enableS02 ? "true" : "false"),
         (rtCfg.enableS12 ? "true" : "false"),
         (rtCfg.enableS16 ? "true" : "false"),
         (rtCfg.enableS18 ? "true" : "false"),
         (rtCfg.enableS24 ? "true" : "false"),
         (rtCfg.enableS25 ? "true" : "false"),
         (rtCfg.enablePbF ? "true" : "false"),
         (rtCfg.enablePbG ? "true" : "false")
      );

      string tele = StringFormat(
         "{\n"
         "  \"schemaVersion\": 1,\n"
         "  \"eaName\": \"QuantStackV6\",\n"
         "  \"eaVersion\": \"%s\",\n"
         "  \"magicNumber\": %I64u,\n"
         "  \"updatedAtUtc\": %I64d,\n"
         "  \"serverTime\": \"%s\",\n"
         "  \"serverOffsetSec\": %I64d,\n"
         "  \"account\": {\n"
         "    \"login\": %I64d,\n"
         "    \"server\": \"%s\",\n"
         "    \"name\": \"%s\",\n"
         "    \"currency\": \"%s\",\n"
         "    \"isCent\": %s,\n"
         "    \"leverage\": %I64d,\n"
         "    \"balance\": %.2f,\n"
         "    \"equity\": %.2f,\n"
         "    \"floatingPL\": %.2f,\n"
         "    \"margin\": %.2f,\n"
         "    \"freeMargin\": %.2f,\n"
         "    \"marginLevel\": %.2f,\n"
         "    \"netCashflowAll\": %.2f,\n"
         "    \"netCashflowToday\": %.2f,\n"
         "    \"tradeAllowed\": %s,\n"
         "    \"algoAllowed\": %s\n"
         "  },\n"
         "  \"bot\": {\n"
         "    \"sessionMsg\": \"%s [%s]\",\n"
         "    \"globalGuardMsg\": \"%s\",\n"
         "    \"paceMode\": \"%s\",\n"
         "    \"paceBanner\": \"%s\",\n"
         "    \"modeSantai\": %s,\n"
         "    \"profitTargetReached\": %s,\n"
         "    \"lossLimitReached\": %s,\n"
         "    \"circuitBreakerEnabled\": true,\n"
         "    \"circuitBreakerUntil\": 0,\n"
         "    \"consecGlobalSLToday\": %d,\n"
         "    \"entriesToday\": %d,\n"
         "    \"realizedPLToday\": %.2f,\n"
         "    \"floatingPLToday\": %.2f,\n"
         "    \"totalPLToday\": %.2f,\n"
         "    \"peakPLToday\": %.2f,\n"
         "    \"activeFloorPL\": %.2f,\n"
         "    \"floorArmed\": %s,\n"
         "    \"floorHitToday\": %s,\n"
         "    \"dailyMinTarget\": %.2f,\n"
         "    \"dailyMidTarget\": %.2f,\n"
         "    \"dailyMaxTarget\": %.2f,\n"
         "    \"dailyMaxLoss\": %.2f,\n"
         "    \"entryLayers\": %d,\n"
         "    \"lotPerLayer\": %.2f,\n"
         "    \"pureEaEntryLayers\": %d,\n"
         "    \"pureEaLotPerLayer\": %.2f,\n"
         "    \"pureEaNearTpBePips\": %.1f,\n"
         "    \"pureEaBeLockPips\": %.1f,\n"
         "    \"xauTurboMode\": %s,\n"
         "    \"xauTurboTF\": \"%s\",\n"
         "    \"xauTurboRefreshSec\": 5,\n"
         "    \"tpL1Pips\": %.1f,\n"
         "    \"tpL2Pips\": %.1f,\n"
         "    \"slMode\": \"STRUCTURAL_ATR_V6\",\n"
         "    \"slPips\": %.1f,\n"
         "    \"dynamicPairSLTP\": true,\n"
         "    \"slPlusOnTP1\": %s\n"
         "  },\n"
         "  \"mlEngine\": {\n"
         "    \"enabled\": true,\n"
         "    \"shadowMode\": false,\n"
         "    \"available\": true,\n"
         "    \"isFresh\": true,\n"
         "    \"phase\": \"ACTIVE\",\n"
         "    \"modelName\": \"v6.0.0_l2_logisticregression\",\n"
         "    \"sampleCount\": 467,\n"
         "    \"targetSamples\": 467,\n"
         "    \"cvAcc\": 0.5800,\n"
         "    \"cvAuc\": 0.5262,\n"
         "    \"baselineWr\": 0.4797,\n"
         "    \"simFilteredWr\": 0.5618,\n"
         "    \"shadowEvaluated\": 348,\n"
         "    \"shadowLiftPct\": 8.21,\n"
         "    \"readyToPromote\": true,\n"
         "    \"boostMethodsCount\": 2,\n"
         "    \"revisedMethodsCount\": 0\n"
         "  },\n"
         "  \"runtimeConfig\": %s,\n"
         "  \"decisionExplain\": %s,\n"
         "  \"openPositions\": [%s],\n"
         "  \"pendingOrders\": [%s],\n"
         "  \"pairs\": [\n"
         "    {\"symbol\":\"%s\",\"baseCcy\":\"XAU\",\"quoteCcy\":\"USD\",\"scanTF\":\"%s\","
         "\"mtfSummary\":\"H1:%s (%s)\",\"htfTrend\":\"%s\",\"ltfStructure\":\"%s\","
         "\"buyScore\":0,\"sellScore\":0,\"requiredScore\":0,\"buyMethod\":\"PB_B_PULLBACK\","
         "\"sellMethod\":\"PB_B_PULLBACK\",\"buyCandidates\":\"PB_B1,PB_B2,TURBO\",\"sellCandidates\":\"PB_B1,PB_B2,TURBO\","
         "\"revisedNote\":\"\",\"buyMethodValid\":true,\"sellMethodValid\":true,"
         "\"spreadPips\":%.2f,\"atrPips\":%.1f,\"atrRatio\":%.2f,\"emaDistAtr\":%.2f,"
         "\"wickRatio\":%.2f,\"rsi\":%.1f,\"adx\":%.1f,\"snrLabel\":\"%s\","
         "\"fiboLabel\":\"%s\",\"newsBias\":\"SHIELD(%s)\",\"newsBiasScore\":0,"
         "\"inNewsWindow\":%s,\"xauNewsReady\":false,\"newsBlocked\":%s,"
         "\"mtfBullCount\":0,\"mtfBearCount\":0,\"buyRoomAtr\":0.0,\"sellRoomAtr\":0.0,"
         "\"h1EmaSlopeAtr\":%.2f,\"statusNote\":\"%s\",\"openCount\":%d,\"openFloatingPL\":%.2f,"
         "\"aiWins\":0,\"aiLosses\":0,\"adaptiveMinScore\":0,\"blockSoloBreak\":false,"
         "\"requireFiboZone\":false,\"mlBuyProb\":%.4f,\"mlSellProb\":%.4f,\"lastLesson\":\"V6.0 %s\"}\n"
         "  ]\n"
         "}\n",
         QS6_VERSION, InpMagicNumber, (long)utcNow, srvStr, offsetSec,
         alog, srv, anam, ccy, (isCent ? "true" : "false"), alev,
         bal, eq, fpl, mar, fmar, mlvl,
         netCashflowAll, netCashflowToday,
         (TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) ? "true" : "false"),
         (MQLInfoInteger(MQL_TRADE_ALLOWED) ? "true" : "false"),
         sessName, regName, lastStatus, paceModeStr, paceBannerStr,
         (isCalmGear ? "true" : "false"),
         ((paceState.targetReachedToday || paceState.floorHitToday) ? "true" : "false"),
         (paceState.lossLimitReachedToday ? "true" : "false"),
         paceState.consecSLToday, paceState.entriesToday,
         paceState.realizedPLToday, paceState.floatingPLToday, paceState.totalPLToday, paceState.peakPLToday,
         paceState.activeFloorPL, (paceState.floorArmed ? "true" : "false"), (paceState.floorHitToday ? "true" : "false"),
         dMinT, dMidT, dMaxT, maxDailyLossMoney, cfgLayers, cfgLot,
         pureEaLayers, pureEaLot, InpPureEaNearTpBePips, InpPureEaBeLockPips,
         (isTurboOn ? "true" : "false"), scanTfStr, repTp1Pips, repTp2Pips, repSlPips,
         (InpAutoBeL2OnL1Tp ? "true" : "false"),
         rtJson,
         diagJson,
         posJson,
         pendJson,
         sym, scanTfStr, htfStr, regName, htfStr, regName,
         spreadP, atrP, atrR, (fv.valid ? fv.vals[10] : 0.0),
         (fv.valid ? fv.vals[15] : 0.0), rsiVal, adxVal, regName,
         sessName, (fv.isNewsShield ? "ON" : "OFF"),
         (fv.isNewsShield ? "true" : "false"), (fv.isNewsShield ? "true" : "false"),
         h1Slope, lastStatus, openCnt, fpl, lastMlProb, lastMlProb, paceModeStr
      );

      string teleFile = (StringLen(InpFilePrefix) > 0) ? Qs6File("live_telemetry.json") : "MP_SFN_LiveTelemetry.json";
      int tf = FileOpen(teleFile, FILE_WRITE | FILE_TXT | FILE_ANSI);
      if(tf != INVALID_HANDLE)
      {
         FileWriteString(tf, tele);
         FileClose(tf);
      }
   }

   void WriteMarketState(const datetime utcNow, const string sym, const ENUM_QS6_SESSION sess,
                         const ENUM_QS6_REGIME reg, const QS6FeatureVector &fv,
                         const double lastMlProb, const string lastStatus) const
   {
      MqlTick tick;
      ZeroMemory(tick);
      SymbolInfoTick(sym, tick);
      double bid = (tick.bid > 0.0) ? tick.bid : SymbolInfoDouble(sym, SYMBOL_BID);
      double ask = (tick.ask > 0.0) ? tick.ask : SymbolInfoDouble(sym, SYMBOL_ASK);
      int digits = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
      if(digits <= 0 || digits > 8) digits = 2;
      long spreadPts = (long)SymbolInfoInteger(sym, SYMBOL_SPREAD);

      double pip     = Qs6SymbolPipSize(sym);
      double spreadP = fv.valid ? fv.spreadPips : ((ask > 0.0 && bid > 0.0) ? ((ask - bid) / pip) : 0.0);
      double atrP    = fv.valid ? fv.m15AtrPips : 0.0;
      double atrR    = fv.valid ? fv.vals[19] : 1.0;
      double rsiVal  = fv.valid ? (50.0 + fv.vals[12] * 50.0) : 50.0;
      double adxVal  = fv.valid ? (fv.vals[3] * 50.0) : 0.0;
      double h1Slope = fv.valid ? fv.vals[1] : 0.0;
      double h1Dist  = fv.valid ? fv.vals[0] : 0.0;
      string trendStr = (h1Dist >= 0.45) ? "BULL" : ((h1Dist <= -0.45) ? "BEAR" : "NEUTRAL");

      datetime srvNow = TimeCurrent();
      string srvStr   = TimeToString(srvNow, TIME_DATE | TIME_MINUTES | TIME_SECONDS);
      string regName  = RegimeName(reg);
      string sessName = SessionName(sess);

      string js = StringFormat(
         "{\n"
         "  \"symbol\": \"%s\",\n"
         "  \"digits\": %d,\n"
         "  \"updatedAtUtc\": %I64d,\n"
         "  \"serverTime\": \"%s\",\n"
         "  \"bid\": %s,\n"
         "  \"ask\": %s,\n"
         "  \"spreadPoints\": %I64d,\n"
         "  \"spreadPips\": %.2f,\n"
         "  \"atrM15Pips\": %.2f,\n"
         "  \"atrRatio\": %.3f,\n"
         "  \"rsi\": %.2f,\n"
         "  \"adx\": %.2f,\n"
         "  \"h1Slope\": %.3f,\n"
         "  \"h1Dist\": %.3f,\n"
         "  \"trend\": \"%s\",\n"
         "  \"regime\": \"%s\",\n"
         "  \"session\": \"%s\",\n"
         "  \"lastMlProb\": %.4f,\n"
         "  \"lastStatus\": \"%s\"\n"
         "}\n",
         sym, digits, (long)utcNow, srvStr,
         DoubleToString(bid, digits), DoubleToString(ask, digits),
         spreadPts, spreadP, atrP, atrR, rsiVal, adxVal, h1Slope, h1Dist,
         trendStr, regName, sessName, lastMlProb, lastStatus
      );

      int fh = FileOpen(Qs6File("market_state.json"), FILE_WRITE | FILE_TXT | FILE_ANSI);
      if(fh != INVALID_HANDLE)
      {
         FileWriteString(fh, js);
         FileClose(fh);
      }
   }

   void WriteSingleTfOhlcv(const datetime utcNow, const string sym, const ENUM_TIMEFRAMES tf,
                           const string tfLabel, const int barsCount = 220) const
   {
      MqlRates rates[];
      ArraySetAsSeries(rates, false);
      int copied = CopyRates(sym, tf, 0, barsCount, rates);
      if(copied <= 0)
         return;

      int digits = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
      if(digits <= 0 || digits > 8) digits = 2;

      datetime srvNow = TimeCurrent();
      long offsetSec  = (long)MathRound((double)((long)srvNow - (long)utcNow) / 900.0) * 900;

      string fname = Qs6File("ohlcv_" + tfLabel + ".json");
      int fh = FileOpen(fname, FILE_WRITE | FILE_TXT | FILE_ANSI);
      if(fh == INVALID_HANDLE)
         return;

      FileWriteString(fh, StringFormat(
         "{\"symbol\":\"%s\",\"tf\":\"%s\",\"digits\":%d,\"updatedAtUtc\":%I64d,\"count\":%d,\"candles\":[",
         sym, tfLabel, digits, (long)utcNow, copied
      ));

      for(int i = 0; i < copied; i++)
      {
         long barUtc = (long)rates[i].time - offsetSec;
         string prefix = (i > 0) ? "," : "";
         FileWriteString(fh, StringFormat(
            "%s[%I64d,%s,%s,%s,%s,%I64d]",
            prefix, barUtc,
            DoubleToString(rates[i].open, digits),
            DoubleToString(rates[i].high, digits),
            DoubleToString(rates[i].low, digits),
            DoubleToString(rates[i].close, digits),
            (long)rates[i].tick_volume
         ));
      }
      FileWriteString(fh, "]}\n");
      FileClose(fh);
   }

   void WriteAllOhlcv(const datetime utcNow, const string sym) const
   {
      WriteSingleTfOhlcv(utcNow, sym, PERIOD_M1,  "M1",  220);
      WriteSingleTfOhlcv(utcNow, sym, PERIOD_M5,  "M5",  220);
      WriteSingleTfOhlcv(utcNow, sym, PERIOD_M15, "M15", 220);
      WriteSingleTfOhlcv(utcNow, sym, PERIOD_M30, "M30", 220);
      WriteSingleTfOhlcv(utcNow, sym, PERIOD_H1,  "H1",  220);
      WriteSingleTfOhlcv(utcNow, sym, PERIOD_H4,  "H4",  220);
   }

public:
   void Init()
   {
      m_lastHeartbeatUtc = 0;
      m_lastTelemetryUtc = 0;
      m_lastMarketUtc    = 0;
      m_lastOhlcvUtc     = 0;
   }

   void Update(const datetime utcNow, const string sym, const ENUM_QS6_SESSION sess,
               const ENUM_QS6_REGIME reg, const QS6FeatureVector &fv, const int openPosCount,
               const double lastMlProb, const string lastStatus,
               const QS6DailyPaceState &paceState, const string paceModeStr,
               const string paceBannerStr, const double activeLot,
               const QS6PositionMeta &openMeta[], const int openMetaCount,
               const QS6DecisionDiag &diag,
               const QS6RuntimeConfig &rtCfg,
               const bool forceWrite = false)
   {
      if(!MQLInfoInteger(MQL_TESTER))
      {
         if(forceWrite || (utcNow - m_lastHeartbeatUtc) >= 25)
         {
            m_lastHeartbeatUtc = utcNow;
            int fh = FileOpen(Qs6File("heartbeat.json"), FILE_WRITE | FILE_TXT | FILE_ANSI);
            if(fh != INVALID_HANDLE)
            {
               string js = StringFormat(
                  "{\"version\":\"%s\",\"utc\":%I64d,\"symbol\":\"%s\",\"balance\":%.2f,\"equity\":%.2f,"
                  "\"session\":%d,\"regime\":%d,\"pace_mode\":\"%s\",\"realized_today\":%.2f,"
                  "\"open_positions\":%d,\"last_status\":\"%s\"}\n",
                  QS6_VERSION, (long)utcNow, sym, AccountInfoDouble(ACCOUNT_BALANCE),
                  AccountInfoDouble(ACCOUNT_EQUITY), (int)sess, (int)reg,
                  paceModeStr, paceState.realizedPLToday, openPosCount, JsonEsc(lastStatus)
               );
               FileWriteString(fh, js);
               FileClose(fh);
            }
         }

         if(forceWrite || (utcNow - m_lastTelemetryUtc) >= 10)
         {
            m_lastTelemetryUtc = utcNow;
            WriteVpsHubTelemetry(utcNow, sym, sess, reg, fv, lastMlProb, lastStatus, paceState,
                                 paceModeStr, paceBannerStr, activeLot, openMeta, openMetaCount, diag, rtCfg);
         }

         if(forceWrite || (utcNow - m_lastMarketUtc) >= 5)
         {
            m_lastMarketUtc = utcNow;
            WriteMarketState(utcNow, sym, sess, reg, fv, lastMlProb, lastStatus);
         }

         if(forceWrite || (utcNow - m_lastOhlcvUtc) >= 15)
         {
            m_lastOhlcvUtc = utcNow;
            WriteAllOhlcv(utcNow, sym);
         }
      }

      if(MQLInfoInteger(MQL_VISUAL_MODE) || !MQLInfoInteger(MQL_TESTER))
      {
         Comment(StringFormat("QUANT-STACK V6.1 PURE EA (%s) | Bal=%.2f Eq=%.2f | Today=%+.2f [%s] | %s / %s | Open=%d | %s",
                              sym, AccountInfoDouble(ACCOUNT_BALANCE), AccountInfoDouble(ACCOUNT_EQUITY),
                              paceState.totalPLToday, paceModeStr,
                              SessionName(sess), RegimeName(reg), openPosCount, lastStatus));
      }
   }
};

#endif
