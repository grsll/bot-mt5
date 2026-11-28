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
private:
   datetime m_lastHeartbeatUtc;
   datetime m_lastTelemetryUtc;
   datetime m_lastMarketUtc;
   datetime m_lastOhlcvUtc;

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

   void WriteVpsHubTelemetry(const datetime utcNow, const string sym, const ENUM_QS6_SESSION sess,
                             const ENUM_QS6_REGIME reg, const QS6FeatureVector &fv,
                             const double lastMlProb, const string lastStatus) const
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
      bool   isCent = (StringFind(ccy, "USC") >= 0);

      datetime srvNow = TimeCurrent();
      long offsetSec  = (long)srvNow - (long)utcNow;
      string srvStr   = TimeToString(srvNow, TIME_DATE | TIME_MINUTES | TIME_SECONDS);

      double maxDailyLossMoney = bal * (InpHardDailyLossPct / 100.0);
      double spreadP = fv.valid ? fv.spreadPips : ((SymbolInfoDouble(sym, SYMBOL_ASK) - SymbolInfoDouble(sym, SYMBOL_BID)) / 0.10);
      double atrP    = fv.valid ? fv.m15AtrPips : 0.0;
      double atrR    = fv.valid ? fv.vals[19] : 1.0;
      double rsiVal  = fv.valid ? (50.0 + fv.vals[12] * 50.0) : 50.0;
      double adxVal  = fv.valid ? (fv.vals[3] * 50.0) : 0.0;
      double h1Slope = fv.valid ? fv.vals[1] : 0.0;
      double h1Dist  = fv.valid ? fv.vals[0] : 0.0;
      string htfStr  = (h1Dist >= 0.45) ? "BULL" : ((h1Dist <= -0.45) ? "BEAR" : "NEUTRAL");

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
         double pips = (pt == POSITION_TYPE_BUY) ? ((cp - op) / 0.10) : ((op - cp) / 0.10);
         bool slProt = (pt == POSITION_TYPE_BUY) ? (sl >= op) : (sl > 0 && sl <= op);
         if(openCnt > 0) posJson += ",";
         posJson += StringFormat(
            "{\"ticket\":%I64u,\"symbol\":\"%s\",\"direction\":\"%s\",\"volume\":%.2f,"
            "\"openPrice\":%.2f,\"currentPrice\":%.2f,\"sl\":%.2f,\"tp\":%.2f,"
            "\"pips\":%.1f,\"profit\":%.2f,\"slProtected\":%s,\"comment\":\"%s\"}",
            tkt, psym, (pt == POSITION_TYPE_BUY ? "BUY" : "SELL"), vol,
            op, cp, sl, tp, pips, pl, (slProt ? "true" : "false"), PositionGetString(POSITION_COMMENT)
         );
         openCnt++;
      }

      string regName  = RegimeName(reg);
      string sessName = SessionName(sess);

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
         "    \"tradeAllowed\": %s,\n"
         "    \"algoAllowed\": %s\n"
         "  },\n"
         "  \"bot\": {\n"
         "    \"sessionMsg\": \"%s [%s]\",\n"
         "    \"globalGuardMsg\": \"%s\",\n"
         "    \"paceMode\": \"V6_REGIME\",\n"
         "    \"paceBanner\": \"QUANT-STACK V6.0 (%s | Risk %.2f%%)\",\n"
         "    \"modeSantai\": false,\n"
         "    \"profitTargetReached\": false,\n"
         "    \"lossLimitReached\": false,\n"
         "    \"circuitBreakerEnabled\": true,\n"
         "    \"circuitBreakerUntil\": 0,\n"
         "    \"consecGlobalSLToday\": 0,\n"
         "    \"entriesToday\": 0,\n"
         "    \"realizedPLToday\": 0.00,\n"
         "    \"floatingPLToday\": %.2f,\n"
         "    \"totalPLToday\": %.2f,\n"
         "    \"peakPLToday\": %.2f,\n"
         "    \"dailyMinTarget\": 0.00,\n"
         "    \"dailyMidTarget\": 0.00,\n"
         "    \"dailyMaxTarget\": 0.00,\n"
         "    \"dailyMaxLoss\": %.2f,\n"
         "    \"entryLayers\": 1,\n"
         "    \"lotPerLayer\": 0.00,\n"
         "    \"xauTurboMode\": false,\n"
         "    \"xauTurboTF\": \"M15\",\n"
         "    \"xauTurboRefreshSec\": 10,\n"
         "    \"tpL1Pips\": 0.0,\n"
         "    \"tpL2Pips\": 0.0,\n"
         "    \"slMode\": \"STRUCTURAL_ATR_V6\",\n"
         "    \"slPips\": 0.0,\n"
         "    \"dynamicPairSLTP\": true,\n"
         "    \"slPlusOnTP1\": true\n"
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
         "  \"openPositions\": [%s],\n"
         "  \"pairs\": [\n"
         "    {\"symbol\":\"%s\",\"baseCcy\":\"XAU\",\"quoteCcy\":\"USD\",\"scanTF\":\"M15\","
         "\"mtfSummary\":\"H1:%s (%s)\",\"htfTrend\":\"%s\",\"ltfStructure\":\"%s\","
         "\"buyScore\":0,\"sellScore\":0,\"requiredScore\":0,\"buyMethod\":\"PB_A..PB_E\","
         "\"sellMethod\":\"PB_A..PB_E\",\"buyCandidates\":\"PB_A,PB_B,PB_C,PB_D,PB_E\",\"sellCandidates\":\"PB_A,PB_B,PB_C,PB_D,PB_E\","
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
         (TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) ? "true" : "false"),
         (MQLInfoInteger(MQL_TRADE_ALLOWED) ? "true" : "false"),
         sessName, regName, lastStatus, regName, InpBaseRiskPct,
         fpl, fpl, MathMax(0.0, fpl), maxDailyLossMoney,
         posJson,
         sym, htfStr, regName, htfStr, regName,
         spreadP, atrP, atrR, (fv.valid ? fv.vals[10] : 0.0),
         (fv.valid ? fv.vals[15] : 0.0), rsiVal, adxVal, regName,
         sessName, (fv.isNewsShield ? "ON" : "OFF"),
         (fv.isNewsShield ? "true" : "false"), (fv.isNewsShield ? "true" : "false"),
         h1Slope, lastStatus, openCnt, fpl, lastMlProb, lastMlProb, regName
      );

      int tf = FileOpen("MP_SFN_LiveTelemetry.json", FILE_WRITE | FILE_TXT | FILE_ANSI);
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

      double spreadP = fv.valid ? fv.spreadPips : ((ask > 0.0 && bid > 0.0) ? ((ask - bid) / 0.10) : 0.0);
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

      int fh = FileOpen("qs6_market_state.json", FILE_WRITE | FILE_TXT | FILE_ANSI);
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

      string fname = "qs6_ohlcv_" + tfLabel + ".json";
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
               const double lastMlProb, const string lastStatus, const bool forceWrite = false)
   {
      if(!MQLInfoInteger(MQL_TESTER))
      {
         if(forceWrite || (utcNow - m_lastHeartbeatUtc) >= 25)
         {
            m_lastHeartbeatUtc = utcNow;
            int fh = FileOpen("qs6_heartbeat.json", FILE_WRITE | FILE_TXT | FILE_ANSI);
            if(fh != INVALID_HANDLE)
            {
               string js = StringFormat(
                  "{\"version\":\"%s\",\"utc\":%I64d,\"symbol\":\"%s\",\"balance\":%.2f,\"equity\":%.2f,"
                  "\"session\":%d,\"regime\":%d,\"open_positions\":%d,\"last_status\":\"%s\"}\n",
                  QS6_VERSION, (long)utcNow, sym, AccountInfoDouble(ACCOUNT_BALANCE),
                  AccountInfoDouble(ACCOUNT_EQUITY), (int)sess, (int)reg, openPosCount, lastStatus
               );
               FileWriteString(fh, js);
               FileClose(fh);
            }
         }

         if(forceWrite || (utcNow - m_lastTelemetryUtc) >= 10)
         {
            m_lastTelemetryUtc = utcNow;
            WriteVpsHubTelemetry(utcNow, sym, sess, reg, fv, lastMlProb, lastStatus);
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
         Comment(StringFormat("QUANT-STACK V6.0 (%s) | Bal=%.2f Eq=%.2f | %s / %s | Open=%d | %s",
                              sym, AccountInfoDouble(ACCOUNT_BALANCE), AccountInfoDouble(ACCOUNT_EQUITY),
                              SessionName(sess), RegimeName(reg), openPosCount, lastStatus));
      }
   }
};

#endif
