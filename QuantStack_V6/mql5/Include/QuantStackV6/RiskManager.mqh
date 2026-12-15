//+------------------------------------------------------------------+
//|                                                  RiskManager.mqh |
//|  [7] Final MQL5 Authority: 3-Stage Daily Pacing + Equity Guards  |
//+------------------------------------------------------------------+
#ifndef __QS6_RISK_MANAGER_MQH__
#define __QS6_RISK_MANAGER_MQH__

#include "Config.mqh"
#include "Types.mqh"

class CRiskManager
{
private:
   string             m_symbol;
   long               m_curSrvDay;
   int                m_curWeekKey;
   double             m_dayStartEquity;
   bool               m_hasSavedDayEq;
   double             m_weekStartEquity;
   double             m_hwmEquity;
   int                m_consecSL;
   int                m_consecSLToday;
   long               m_lastSlGroupId;
   datetime           m_cooldownUntilUtc;
   bool               m_streakThrottled;
   bool               m_globalHalted;

   double             m_realizedPLToday;
   double             m_peakRealizedToday;
   double             m_peakTotalPLToday;
   int                m_entriesToday;
   bool               m_floorHitToday;
   bool               m_targetReachedToday;
   bool               m_lossLimitReachedToday;
   double             m_ovLotTurbo;
   double             m_ovLotBoost;
   double             m_ovLotNormal;
   QS6DailyPaceState  m_paceState;

   int WeekKeyUtc(const datetime t) const
   {
      MqlDateTime dt;
      TimeToStruct(t, dt);
      return dt.year * 100 + (dt.day_of_year / 7);
   }

   long CurrentWibDay(const datetime utcNow = 0) const
   {
      datetime refUtc = (utcNow > 0) ? utcNow : (MQLInfoInteger(MQL_TESTER) ? TimeCurrent() : TimeGMT());
      return (refUtc > 0) ? (((long)refUtc + 25200) / 86400) : 0; // WIB = UTC+7 (25200s)
   }

   double ComputeMagicFloatingPL() const
   {
      if(MQLInfoInteger(MQL_TESTER))
         return AccountInfoDouble(ACCOUNT_PROFIT);

      double fpl = 0.0;
      int total = PositionsTotal();
      for(int i = 0; i < total; i++)
      {
         ulong tkt = PositionGetTicket(i);
         if(tkt == 0 || !PositionSelectByTicket(tkt)) continue;
         if((ulong)PositionGetInteger(POSITION_MAGIC) != InpMagicNumber) continue;
         if(PositionGetString(POSITION_SYMBOL) != m_symbol) continue;
         fpl += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
      }
      return fpl;
   }

   void ResetDailyCounters(const double eq)
   {
      m_dayStartEquity        = eq;
      m_realizedPLToday       = 0.0;
      m_peakRealizedToday     = 0.0;
      m_peakTotalPLToday      = 0.0;
      m_entriesToday          = 0;
      m_consecSLToday         = 0;
      m_floorHitToday         = false;
      m_targetReachedToday    = false;
      m_lossLimitReachedToday = false;
   }

   bool CheckPosOwnedByMagic(const ulong posId, const ulong magic) const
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

   void SaveRiskState() const
   {
      if(MQLInfoInteger(MQL_TESTER)) return;
      int fh = FileOpen(Qs6File("risk_state.txt"), FILE_WRITE | FILE_TXT | FILE_ANSI);
      if(fh == INVALID_HANDLE) return;
      FileWriteString(fh, StringFormat("cur_srv_day=%I64d\n", m_curSrvDay));
      FileWriteString(fh, StringFormat("cur_week_key=%d\n", m_curWeekKey));
      FileWriteString(fh, StringFormat("day_start_eq=%.4f\n", m_dayStartEquity));
      FileWriteString(fh, StringFormat("week_start_eq=%.4f\n", m_weekStartEquity));
      FileWriteString(fh, StringFormat("hwm_eq=%.4f\n", m_hwmEquity));
      FileWriteString(fh, StringFormat("consec_sl=%d\n", m_consecSL));
      FileWriteString(fh, StringFormat("consec_sl_today=%d\n", m_consecSLToday));
      FileWriteString(fh, StringFormat("last_sl_group_id=%I64d\n", m_lastSlGroupId));
      FileWriteString(fh, StringFormat("cooldown_until_utc=%I64d\n", (long)m_cooldownUntilUtc));
      FileWriteString(fh, StringFormat("streak_throttled=%d\n", m_streakThrottled ? 1 : 0));
      FileWriteString(fh, StringFormat("global_halted=%d\n", m_globalHalted ? 1 : 0));
      FileWriteString(fh, StringFormat("floor_hit_today=%d\n", m_floorHitToday ? 1 : 0));
      FileWriteString(fh, StringFormat("target_reached_today=%d\n", m_targetReachedToday ? 1 : 0));
      FileWriteString(fh, StringFormat("loss_limit_reached_today=%d\n", m_lossLimitReachedToday ? 1 : 0));
      FileWriteString(fh, StringFormat("peak_realized_today=%.4f\n", m_peakRealizedToday));
      FileWriteString(fh, StringFormat("peak_total_today=%.4f\n", m_peakTotalPLToday));
      FileClose(fh);
   }

   void LoadRiskState(const double curEq)
   {
      if(MQLInfoInteger(MQL_TESTER) || !FileIsExist(Qs6File("risk_state.txt"))) return;
      int fh = FileOpen(Qs6File("risk_state.txt"), FILE_READ | FILE_TXT | FILE_ANSI);
      if(fh == INVALID_HANDLE) return;

      long savedDay = 0;
      int  savedWeek = 0;
      double savedDayEq = 0.0, savedWeekEq = 0.0, savedHwm = 0.0;
      double savedPeakReal = 0.0, savedPeakTot = 0.0;
      int savedConsec = 0, savedConsecToday = 0;
      long savedLastSlGrp = -1;
      datetime savedCooldown = 0;
      bool savedThrottle = false, savedHalted = false;
      bool savedFloor = false, savedTarget = false, savedLossLim = false;

      while(!FileIsEnding(fh))
      {
         string line = FileReadString(fh);
         StringTrimLeft(line);
         StringTrimRight(line);
         if(StringLen(line) == 0) continue;
         int eqPos = StringFind(line, "=");
         if(eqPos <= 0) continue;
         string k = StringSubstr(line, 0, eqPos);
         string v = StringSubstr(line, eqPos + 1);
         if(k == "cur_srv_day")                  savedDay = (long)StringToInteger(v);
         else if(k == "cur_week_key")            savedWeek = (int)StringToInteger(v);
         else if(k == "day_start_eq")            savedDayEq = StringToDouble(v);
         else if(k == "week_start_eq")           savedWeekEq = StringToDouble(v);
         else if(k == "hwm_eq")                  savedHwm = StringToDouble(v);
         else if(k == "consec_sl")               savedConsec = (int)StringToInteger(v);
         else if(k == "consec_sl_today")         savedConsecToday = (int)StringToInteger(v);
         else if(k == "last_sl_group_id")        savedLastSlGrp = (long)StringToInteger(v);
         else if(k == "cooldown_until_utc")      savedCooldown = (datetime)StringToInteger(v);
         else if(k == "streak_throttled")        savedThrottle = (StringToInteger(v) != 0);
         else if(k == "global_halted")           savedHalted = (StringToInteger(v) != 0);
         else if(k == "floor_hit_today")         savedFloor = (StringToInteger(v) != 0);
         else if(k == "target_reached_today")    savedTarget = (StringToInteger(v) != 0);
         else if(k == "loss_limit_reached_today") savedLossLim = (StringToInteger(v) != 0);
         else if(k == "peak_realized_today")     savedPeakReal = StringToDouble(v);
         else if(k == "peak_total_today")        savedPeakTot = StringToDouble(v);
      }
      FileClose(fh);

      if(savedHwm > m_hwmEquity) m_hwmEquity = savedHwm;
      if(savedWeek == m_curWeekKey && savedWeekEq > 0.0) m_weekStartEquity = savedWeekEq;
      m_consecSL         = savedConsec;
      m_lastSlGroupId    = savedLastSlGrp;
      m_cooldownUntilUtc = savedCooldown;
      m_streakThrottled  = savedThrottle;
      m_globalHalted     = savedHalted;

      if(savedDay == m_curSrvDay)
      {
         if(savedDayEq > 0.0)
         {
            m_dayStartEquity = savedDayEq;
            m_hasSavedDayEq  = true;
         }
         m_consecSLToday         = savedConsecToday;
         m_floorHitToday         = false;
         m_targetReachedToday    = false;
         m_lossLimitReachedToday = false;
         if(savedPeakReal > m_peakRealizedToday) m_peakRealizedToday = savedPeakReal;
         if(savedPeakTot > m_peakTotalPLToday)   m_peakTotalPLToday  = savedPeakTot;
      }
      if(curEq > m_hwmEquity) m_hwmEquity = curEq;
   }

   void SeedTodayFromJournalCsv(const long targetWibDay)
   {
      if(!FileIsExist(Qs6File("trade_journal.csv"))) return;
      int fh = FileOpen(Qs6File("trade_journal.csv"), FILE_READ | FILE_CSV | FILE_ANSI, ';');
      if(fh == INVALID_HANDLE) return;

      ulong  seenPos[];
      int    seenCnt = 0;
      double cum = 0.0, pk = 0.0;
      int    entries = 0, csl = 0;
      bool   header = true;

      while(!FileIsEnding(fh))
      {
         string c0 = FileReadString(fh);
         if(header)
         {
            header = false;
            while(!FileIsLineEnding(fh) && !FileIsEnding(fh)) FileReadString(fh);
            continue;
         }
         if(c0 == "")
         {
            while(!FileIsLineEnding(fh) && !FileIsEnding(fh)) FileReadString(fh);
            continue;
         }
         string c1 = (!FileIsLineEnding(fh) && !FileIsEnding(fh)) ? FileReadString(fh) : "0";
         string c2 = (!FileIsLineEnding(fh) && !FileIsEnding(fh)) ? FileReadString(fh) : "";
         string c3 = (!FileIsLineEnding(fh) && !FileIsEnding(fh)) ? FileReadString(fh) : "0";
         string c4 = (!FileIsLineEnding(fh) && !FileIsEnding(fh)) ? FileReadString(fh) : "0";
         while(!FileIsLineEnding(fh) && !FileIsEnding(fh)) FileReadString(fh);

         long   closeUtc = (long)StringToInteger(c0);
         ulong  posId    = (ulong)StringToInteger(c1);
         double netPl    = StringToDouble(c4);
         if(closeUtc <= 0 || posId == 0) continue;
         if(c2 != "" && c2 != m_symbol) continue;
         if(CurrentWibDay((datetime)closeUtc) != targetWibDay) continue;

         bool dup = false;
         for(int i = 0; i < seenCnt; i++)
            if(seenPos[i] == posId) { dup = true; break; }
         if(dup) continue;

         ArrayResize(seenPos, seenCnt + 1);
         seenPos[seenCnt++] = posId;
         entries++;
         cum += netPl;
         if(cum > pk) pk = cum;
         if(netPl < -1.0) csl++;
         else if(netPl > 0.5) csl = 0;
      }
      FileClose(fh);

      if(entries > 0)
      {
         m_realizedPLToday = cum;
         if(pk > m_peakRealizedToday) m_peakRealizedToday = pk;
         double totNow = cum + ComputeMagicFloatingPL();
         if(totNow > m_peakTotalPLToday) m_peakTotalPLToday = totNow;
         if(entries > m_entriesToday) m_entriesToday = entries;
         if(csl > m_consecSLToday) m_consecSLToday = csl;
         double balNow = AccountInfoDouble(ACCOUNT_BALANCE);
         if(!m_hasSavedDayEq && balNow > 0.0 && MathAbs(cum) > 0.01)
            m_dayStartEquity = MathMax(1.0, balNow - cum);
      }
   }

   void SeedTodayFromHistory()
   {
      if(MQLInfoInteger(MQL_TESTER)) return;
      datetime srvNow = TimeCurrent();
      datetime gmtNow = TimeGMT();
      if(srvNow <= 0 || gmtNow <= 0)
      {
         SeedTodayFromJournalCsv(m_curSrvDay);
         return;
      }
      // Convert 00:00 WIB (UTC+7) to Broker Server Time for HistorySelect
      long srvMinusGmt = (long)srvNow - (long)gmtNow;
      long wibMidnightUtc = (((long)gmtNow + 25200) / 86400) * 86400 - 25200;
      datetime dayStart = (datetime)(wibMidnightUtc + srvMinusGmt);
      if(!HistorySelect(dayStart, srvNow + 60))
      {
         SeedTodayFromJournalCsv(m_curSrvDay);
         return;
      }

      ulong  inPosIds[];
      int    inCnt = 0;
      ulong  outPosIds[];
      ulong  outMagics[];
      double outPls[];
      int    outCnt = 0;
      int    entries = 0;

      int deals = HistoryDealsTotal();
      for(int i = 0; i < deals; i++)
      {
         ulong dtkt = HistoryDealGetTicket(i);
         if(dtkt == 0) continue;
         if(HistoryDealGetString(dtkt, DEAL_SYMBOL) != m_symbol) continue;
         ulong dMagic = (ulong)HistoryDealGetInteger(dtkt, DEAL_MAGIC);
         ulong posId  = (ulong)HistoryDealGetInteger(dtkt, DEAL_POSITION_ID);
         ENUM_DEAL_ENTRY de = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(dtkt, DEAL_ENTRY);

         if(de == DEAL_ENTRY_IN)
         {
            if(dMagic == InpMagicNumber)
            {
               entries++;
               ArrayResize(inPosIds, inCnt + 1);
               inPosIds[inCnt++] = posId;
            }
         }
         else if(de == DEAL_ENTRY_OUT || de == DEAL_ENTRY_INOUT)
         {
            if(dMagic == InpMagicNumber || dMagic == 0)
            {
               double pl = HistoryDealGetDouble(dtkt, DEAL_PROFIT) +
                           HistoryDealGetDouble(dtkt, DEAL_SWAP) +
                           HistoryDealGetDouble(dtkt, DEAL_COMMISSION);
               ArrayResize(outPosIds, outCnt + 1);
               ArrayResize(outMagics, outCnt + 1);
               ArrayResize(outPls, outCnt + 1);
               outPosIds[outCnt] = posId;
               outMagics[outCnt] = dMagic;
               outPls[outCnt]    = pl;
               outCnt++;
            }
         }
      }

      if(outCnt == 0)
      {
         SeedTodayFromJournalCsv(m_curSrvDay);
         return;
      }

      double cum = 0.0, pk = 0.0;
      int csl = 0;
      for(int i = 0; i < outCnt; i++)
      {
         bool owned = (outMagics[i] == InpMagicNumber);
         if(!owned && outPosIds[i] > 0)
         {
            for(int j = 0; j < inCnt; j++)
            {
               if(inPosIds[j] == outPosIds[i]) { owned = true; break; }
            }
            if(!owned)
               owned = CheckPosOwnedByMagic(outPosIds[i], InpMagicNumber);
         }
         if(!owned) continue;

         double pl = outPls[i];
         cum += pl;
         if(cum > pk) pk = cum;
         if(pl < -1.0) csl++;
         else if(pl > 0.5) csl = 0;
      }

      m_realizedPLToday   = cum;
      if(pk > m_peakRealizedToday) m_peakRealizedToday = pk;
      double totNow = cum + ComputeMagicFloatingPL();
      if(totNow > m_peakTotalPLToday) m_peakTotalPLToday = totNow;
      m_entriesToday      = entries;
      if(csl > m_consecSLToday) m_consecSLToday = csl;
      double balNow = AccountInfoDouble(ACCOUNT_BALANCE);
      if(!m_hasSavedDayEq && balNow > 0.0 && MathAbs(cum) > 0.01)
         m_dayStartEquity = MathMax(1.0, balNow - cum);
   }

public:
   void Init(const string sym, const datetime utcNow)
   {
      m_symbol           = sym;
      double eq          = AccountInfoDouble(ACCOUNT_EQUITY);
      m_curSrvDay        = CurrentWibDay(utcNow);
      m_curWeekKey       = WeekKeyUtc(utcNow);
      m_weekStartEquity  = eq;
      m_hwmEquity        = eq;
      m_consecSL         = 0;
      m_lastSlGroupId    = -1;
      m_cooldownUntilUtc = 0;
      m_streakThrottled  = false;
      m_globalHalted     = false;
      m_hasSavedDayEq    = false;
      ZeroMemory(m_paceState);
      ResetDailyCounters(eq);
      LoadRiskState(eq);
      SeedTodayFromHistory();
      RefreshDailyPaceState(utcNow);
      SaveRiskState();
   }

   void SyncPeriods(const datetime utcNow)
   {
      double eq = AccountInfoDouble(ACCOUNT_EQUITY);
      long d = CurrentWibDay(utcNow);
      int  w = WeekKeyUtc(utcNow);
      bool changed = false;
      if(d != m_curSrvDay)
      {
         m_curSrvDay = d;
         ResetDailyCounters(eq);
         changed = true;
      }
      if(w != m_curWeekKey)
      {
         m_curWeekKey = w;
         m_weekStartEquity = eq;
         changed = true;
      }
      if(eq > m_hwmEquity)
      {
         if(eq > m_hwmEquity + 1.0) changed = true;
         m_hwmEquity = eq;
      }
      if(changed) SaveRiskState();
   }

   void RefreshDailyPaceState(const datetime utcNow)
   {
      SyncPeriods(utcNow);
      double eq  = AccountInfoDouble(ACCOUNT_EQUITY);
      if(FileIsExist("qs6_reset_daily_loss.flag"))
      {
         FileDelete("qs6_reset_daily_loss.flag");
         ResetDailyCounters(eq);
         SaveRiskState();
      }
      double fpl = ComputeMagicFloatingPL();
      double tot = m_realizedPLToday + fpl;

      if(m_realizedPLToday > m_peakRealizedToday)
         m_peakRealizedToday = m_realizedPLToday;
      if(tot > m_peakTotalPLToday)
         m_peakTotalPLToday = tot;

      m_lossLimitReachedToday = false;
      m_targetReachedToday    = false;
      m_floorHitToday         = false;

      bool floorArmed = false;
      double floorPL  = -1e9;

      ENUM_QS6_PACE_MODE pm = QS6_PACE_TURBO;

      m_paceState.paceMode              = pm;
      m_paceState.realizedPLToday       = m_realizedPLToday;
      m_paceState.floatingPLToday       = fpl;
      m_paceState.totalPLToday          = tot;
      m_paceState.peakPLToday           = m_peakTotalPLToday;
      m_paceState.peakRealizedToday     = m_peakRealizedToday;
      m_paceState.activeFloorPL         = floorArmed ? floorPL : 0.0;
      m_paceState.floorArmed            = floorArmed;
      m_paceState.floorHitToday         = m_floorHitToday;
      m_paceState.targetReachedToday    = m_targetReachedToday;
      m_paceState.lossLimitReachedToday = m_lossLimitReachedToday;
      m_paceState.entriesToday          = m_entriesToday;
      m_paceState.consecSLToday         = m_consecSLToday;
   }

   QS6DailyPaceState GetDailyPaceState() const { return m_paceState; }
   ENUM_QS6_PACE_MODE CurrentPaceMode()  const { return m_paceState.paceMode; }
   bool IsGlobalHalted() const { return m_globalHalted; }
   int  GetConsecSLCount() const { return m_consecSL; }
   int  GetConsecSlCooldownSec(const datetime utcNow) const
   {
      return (m_cooldownUntilUtc > utcNow) ? (int)(m_cooldownUntilUtc - utcNow) : 0;
   }

   bool ShouldHarvestOpenPositions(string &harvestReasonOut)
   {
      harvestReasonOut = "";
      return false;
   }

   void SetLotOverrides(const double turboLot, const double boostLot, const double normalLot)
   {
      m_ovLotTurbo  = (turboLot  > 0.0) ? turboLot  : InpTurboLotPerLayer;
      m_ovLotBoost  = (boostLot  > 0.0) ? boostLot  : InpBoostLotPerLayer;
      m_ovLotNormal = (normalLot > 0.0) ? normalLot : InpNormalLotPerLayer;
   }

   double GetActiveFixedLotPerLayer() const
   {
      double lTurbo  = (m_ovLotTurbo  > 0.0) ? m_ovLotTurbo  : InpTurboLotPerLayer;
      double lBoost  = (m_ovLotBoost  > 0.0) ? m_ovLotBoost  : InpBoostLotPerLayer;
      double lNormal = (m_ovLotNormal > 0.0) ? m_ovLotNormal : InpNormalLotPerLayer;
      if(!InpEnableDailyPacing)
         return (m_ovLotTurbo > 0.0) ? m_ovLotTurbo : InpFixedLotPerLayer;
      if((m_paceState.paceMode == QS6_PACE_NORMAL || (m_paceState.paceMode == QS6_PACE_TARGET_LOCKED && InpSwitchHighWrAtDailyMax)) && lNormal > 0.0)
         return lNormal;
      if(m_paceState.paceMode == QS6_PACE_BOOST && lBoost > 0.0)
         return lBoost;
      if(m_paceState.paceMode == QS6_PACE_TURBO && lTurbo > 0.0)
         return lTurbo;
      return InpFixedLotPerLayer;
   }

   int GetEffectiveMinGapMinutes() const
   {
      if(!InpEnableDailyPacing) return InpMinSignalGapMinutes;
      if(m_paceState.paceMode == QS6_PACE_NORMAL || (m_paceState.paceMode == QS6_PACE_TARGET_LOCKED && InpSwitchHighWrAtDailyMax))
         return MathMax(InpMinSignalGapMinutes, InpNormalGapMinutes);
      if(m_paceState.paceMode == QS6_PACE_BOOST)
         return MathMax(InpMinSignalGapMinutes, (InpMinSignalGapMinutes + InpNormalGapMinutes) / 2);
      return InpMinSignalGapMinutes;
   }

   int GetEffectiveMaxSameDir() const
   {
      if(!InpEnableDailyPacing) return InpMaxSameDirPositions;
      if(m_paceState.paceMode == QS6_PACE_NORMAL || (m_paceState.paceMode == QS6_PACE_TARGET_LOCKED && InpSwitchHighWrAtDailyMax))
         return 1;
      return InpMaxSameDirPositions;
   }

   string PaceModeShortName() const
   {
      if(!InpEnableDailyPacing) return "COPIER";
      if(m_paceState.paceMode == QS6_PACE_TARGET_LOCKED) return InpSwitchHighWrAtDailyMax ? "HIGH_WR" : "TARGET_LOCKED";
      if(m_paceState.paceMode == QS6_PACE_NORMAL)        return "NORMAL";
      if(m_paceState.paceMode == QS6_PACE_BOOST)         return "BOOST";
      return "TURBO";
   }

   string PaceModeBanner() const
   {
      if(!InpEnableDailyPacing)
         return StringFormat("FULL TG COPIER (2L x %.2f Fixed)", GetActiveFixedLotPerLayer());
      if(m_paceState.floorHitToday)
         return StringFormat("PROFIT LOCK AKTIF (+%.0f)", m_realizedPLToday);
      if(m_paceState.paceMode == QS6_PACE_TARGET_LOCKED)
         return InpSwitchHighWrAtDailyMax
                ? StringFormat("MODE HIGH-WR (+%.0f TERCAPAI | 2x%.2f)", InpDailyTargetMax, GetActiveFixedLotPerLayer())
                : StringFormat("TARGET HARIAN TERCAPAI (+%.0f)", InpDailyTargetMax);
      if(m_paceState.paceMode == QS6_PACE_NORMAL)
         return StringFormat("MODE NORMAL (+%.0f -> +%.0f | 2x%.2f)", InpDailyTargetNormal, InpDailyTargetMax, GetActiveFixedLotPerLayer());
      if(m_paceState.paceMode == QS6_PACE_BOOST)
         return StringFormat("MODE BOOST (+%.0f -> +%.0f | 2x%.2f)", InpDailyTargetBoost, InpDailyTargetNormal, GetActiveFixedLotPerLayer());
      return StringFormat("MODE TURBO (0 -> +%.0f | 2x%.2f)", InpDailyTargetBoost, GetActiveFixedLotPerLayer());
   }

   void OnExecutedEntry(const int layersExecuted, const datetime utcNow)
   {
      SyncPeriods(utcNow);
      m_entriesToday += MathMax(1, layersExecuted);
      RefreshDailyPaceState(utcNow);
   }

   void OnClosedTrade(const double netPl, const double initRiskMoney, const datetime utcNow, const long groupId = 0, const bool isTgSignal = false)
   {
      SyncPeriods(utcNow);
      m_realizedPLToday += netPl;
      if(m_realizedPLToday > m_peakRealizedToday)
         m_peakRealizedToday = m_realizedPLToday;

      if(!isTgSignal)
      {
         double r = (initRiskMoney > 1e-6) ? (netPl / initRiskMoney) : ((netPl >= 0) ? 1.0 : -1.0);
         if(r < -0.25)
         {
            if(groupId <= 0 || groupId != m_lastSlGroupId)
            {
               m_consecSL++;
               m_consecSLToday++;
               m_lastSlGroupId = groupId;
               if(m_consecSL >= InpConsecSlPauseCount)
                  m_cooldownUntilUtc = utcNow + InpConsecSlPauseMinutes * 60;
               if(m_consecSL >= InpConsecSlThrottleCount)
                  m_streakThrottled = true;
            }
         }
         else if(r >= 1.0)
         {
            m_consecSL = 0;
            m_consecSLToday = 0;
            m_lastSlGroupId = -1;
            m_streakThrottled = false;
         }
         else if(netPl > 0.0)
         {
            m_consecSL = 0;
            m_consecSLToday = 0;
            m_lastSlGroupId = -1;
         }
      }
      RefreshDailyPaceState(utcNow);
      SaveRiskState();
   }

   bool ApproveAndSize(const datetime utcNow, const QS6SignalCandidate &sig, const double atrRatioM15,
                       const double edgeMult, const QS6PositionMeta &openPos[], const int openCount,
                       double &lotL1Out, double &lotL2Out, double &riskL1Out, double &riskL2Out,
                       int &layersOut, string &reasonOut, const int requestedLayers = 0,
                       const double fixedLotOverride = 0.0)
   {
      lotL1Out = 0.0;
      lotL2Out = 0.0;
      riskL1Out = 0.0;
      riskL2Out = 0.0;
      layersOut = 1;
      RefreshDailyPaceState(utcNow);
      double equity = AccountInfoDouble(ACCOUNT_EQUITY);
      bool isTgSignal = (sig.playbook == "TG_SIGNAL_COPIER");

      if(equity <= 0.0) { reasonOut = "NO_EQUITY"; return false; }

      // Emergency Hard Drawdown Guards apply to BOTH Pure EA and Telegram Copier
      if(m_globalHalted) { reasonOut = "GLOBAL_HWM_HALT"; return false; }

      double hwmDd  = (m_hwmEquity > 0.0) ? ((m_hwmEquity - equity) / m_hwmEquity) * 100.0 : 0.0;
      if(hwmDd >= InpHwmTier3HaltPct)     { m_globalHalted = true; SaveRiskState(); reasonOut = "GLOBAL_HWM_HALT"; return false; }

      double weekDd = (m_weekStartEquity > 0.0) ? ((m_weekStartEquity - equity) / m_weekStartEquity) * 100.0 : 0.0;
      if(weekDd >= InpMaxWeeklyDdPct)     { reasonOut = "WEEKLY_DD_LIMIT"; return false; }

      // Daily loss & daily profit limits disabled: bot runs continuously
      if(!isTgSignal)
      {
         if(utcNow < m_cooldownUntilUtc)                  { reasonOut = "CONSEC_SL_COOLDOWN"; return false; }
      }

      int effMaxSameDir = GetEffectiveMaxSameDir();
      double curOpenHeat = 0.0;

      // Global Anti-Hedging Guard (applies to BOTH Pure EA and Telegram Copier):
      // Simultaneous entries are ONLY allowed in the SAME direction; opposite direction is strictly blocked.
      for(int i = 0; i < openCount; i++)
      {
         if(PositionSelectByTicket(openPos[i].ticket))
         {
            ENUM_POSITION_TYPE ptH = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
            bool sameH = ((sig.orderType == ORDER_TYPE_BUY && ptH == POSITION_TYPE_BUY) ||
                          (sig.orderType == ORDER_TYPE_SELL && ptH == POSITION_TYPE_SELL));
            if(!sameH)
            {
               reasonOut = "OPPOSITE_DIR_OPEN";
               return false;
            }
         }
      }
      {
         int liveTotH = PositionsTotal();
         for(int i = 0; i < liveTotH; i++)
         {
            ulong tktH = PositionGetTicket(i);
            if(tktH == 0 || !PositionSelectByTicket(tktH)) continue;
            if((ulong)PositionGetInteger(POSITION_MAGIC) != InpMagicNumber) continue;
            if(PositionGetString(POSITION_SYMBOL) != m_symbol) continue;
            ENUM_POSITION_TYPE ptH = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
            bool sameH = ((sig.orderType == ORDER_TYPE_BUY && ptH == POSITION_TYPE_BUY) ||
                          (sig.orderType == ORDER_TYPE_SELL && ptH == POSITION_TYPE_SELL));
            if(!sameH)
            {
               reasonOut = "OPPOSITE_DIR_OPEN";
               return false;
            }
         }
      }

      if(!isTgSignal)
      {
         // Group-aware same-direction check + anti-hedging + open heat calculation (Pure EA only)
         long sameGroupIds[];
         bool sameGroupAllBE[];
         bool sameGroupIsTg[];
         ArrayResize(sameGroupIds, 0);
         ArrayResize(sameGroupAllBE, 0);
         ArrayResize(sameGroupIsTg, 0);
         for(int i = 0; i < openCount; i++)
         {
            if(!openPos[i].beMoved) curOpenHeat += openPos[i].riskMoney;
            if(PositionSelectByTicket(openPos[i].ticket))
            {
               ENUM_POSITION_TYPE pt = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
               bool same = ((sig.orderType == ORDER_TYPE_BUY && pt == POSITION_TYPE_BUY) ||
                            (sig.orderType == ORDER_TYPE_SELL && pt == POSITION_TYPE_SELL));
               if(!same)
               {
                  reasonOut = "OPPOSITE_DIR_OPEN";
                  return false;
               }
               if(effMaxSameDir <= 1 && !openPos[i].beMoved && openPos[i].playbook == sig.playbook)
               {
                  reasonOut = "SAME_PLAYBOOK_OPEN";
                  return false;
               }
               long gid = (openPos[i].groupId > 0) ? openPos[i].groupId : (long)openPos[i].ticket;
               bool isTgPos = (openPos[i].playbook == "TG_SIGNAL_COPIER");
               int gCnt = ArraySize(sameGroupIds);
               int gIdx = -1;
               for(int g = 0; g < gCnt; g++)
               {
                  if(sameGroupIds[g] == gid) { gIdx = g; break; }
               }
               if(gIdx < 0)
               {
                  ArrayResize(sameGroupIds, gCnt + 1);
                  ArrayResize(sameGroupAllBE, gCnt + 1);
                  ArrayResize(sameGroupIsTg, gCnt + 1);
                  sameGroupIds[gCnt] = gid;
                  sameGroupAllBE[gCnt] = openPos[i].beMoved;
                  sameGroupIsTg[gCnt] = isTgPos;
               }
               else
               {
                  sameGroupAllBE[gIdx] = (sameGroupAllBE[gIdx] && openPos[i].beMoved);
                  sameGroupIsTg[gIdx]  = (sameGroupIsTg[gIdx] || isTgPos);
               }
            }
         }
         int sameDirGroups = ArraySize(sameGroupIds);
         bool firstGroupAllBE = (sameDirGroups == 1) ? sameGroupAllBE[0] : false;
         if(sameDirGroups >= effMaxSameDir)
         {
            if(!(InpAllowSecondIfFirstBE && sameDirGroups == 1 && firstGroupAllBE))
            {
               reasonOut = "MAX_SAME_DIR_EXPOSURE";
               return false;
            }
         }

         // Live terminal safety check for Pure EA
         if(effMaxSameDir <= 1)
         {
            int liveTot = PositionsTotal();
            for(int i = 0; i < liveTot; i++)
            {
               ulong tkt = PositionGetTicket(i);
               if(tkt == 0 || !PositionSelectByTicket(tkt)) continue;
               if((ulong)PositionGetInteger(POSITION_MAGIC) != InpMagicNumber) continue;
               if(PositionGetString(POSITION_SYMBOL) != m_symbol) continue;
               ENUM_POSITION_TYPE pt = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
               bool same = ((sig.orderType == ORDER_TYPE_BUY && pt == POSITION_TYPE_BUY) ||
                            (sig.orderType == ORDER_TYPE_SELL && pt == POSITION_TYPE_SELL));
               if(!same)
               {
                  reasonOut = "OPPOSITE_DIR_OPEN";
                  return false;
               }
               double openPx = PositionGetDouble(POSITION_PRICE_OPEN);
               double slPx   = PositionGetDouble(POSITION_SL);
               bool isBE     = (pt == POSITION_TYPE_BUY) ? (slPx >= openPx) : (slPx > 0.0 && slPx <= openPx);
               if(!isBE)
               {
                  bool tracked = false;
                  for(int j = 0; j < openCount; j++)
                  {
                     if(openPos[j].ticket == tkt) { tracked = true; break; }
                  }
                  if(!tracked)
                  {
                     reasonOut = "MAX_SAME_DIR_EXPOSURE";
                     return false;
                  }
               }
            }
         }

         double maxHeatMoney = equity * (InpMaxOpenHeatPct / 100.0);
         if(curOpenHeat >= maxHeatMoney) { reasonOut = "MAX_OPEN_HEAT"; return false; }
      }

      double maxHeatMoney = equity * (InpMaxOpenHeatPct / 100.0);

      double mDd = 1.0;
      if(hwmDd >= InpHwmTier2DdPct)      mDd = MathMin(mDd, 0.25);
      else if(hwmDd >= InpHwmTier1DdPct) mDd = MathMin(mDd, 0.50);
      if(m_streakThrottled)              mDd = MathMin(mDd, 0.50);

      double mVol = (atrRatioM15 <= 1.30) ? 1.0 : MathMax(0.50, 1.30 / atrRatioM15);
      double riskPctEff = MathMin(InpHardRiskCapPct, InpBaseRiskPct * mVol * edgeMult * mDd);
      double budgetMoney = MathMin(equity * (riskPctEff / 100.0), maxHeatMoney - curOpenHeat);

      MqlTick tk;
      if(!SymbolInfoTick(m_symbol, tk) || tk.ask <= 0 || tk.bid <= 0)
      { reasonOut = "NO_TICK"; return false; }

      double refP   = (sig.orderType == ORDER_TYPE_BUY) ? tk.ask : tk.bid;
      double slDist = sig.slPips * Qs6SymbolPipSize(m_symbol);
      double estSl  = (sig.orderType == ORDER_TYPE_BUY) ? (refP - slDist) : (refP + slDist);
      double loss1  = 0.0;
      double csMult = Qs6SymbolContractMult(m_symbol);
      if(!OrderCalcProfit(sig.orderType, m_symbol, 1.0, refP, estSl, loss1) || MathAbs(loss1) <= 1e-6)
      {
         double loss01 = 0.0;
         if(OrderCalcProfit(sig.orderType, m_symbol, 0.01, refP, estSl, loss01) && MathAbs(loss01) > 1e-6)
            loss1 = loss01 * 100.0;
         else
            loss1 = -slDist * csMult;
      }
      if(csMult <= 1.0 + 1e-6 && slDist > 0.0 && MathAbs(loss1) > slDist * 20.0)
         loss1 = -slDist * csMult;
      if(MathAbs(loss1) <= 1e-6)
      { reasonOut = "CALC_PROFIT_FAILED"; return false; }

      double absLoss1 = MathAbs(loss1);
      string symUp = m_symbol;
      StringToUpper(symUp);
      bool isCrypto = (StringFind(symUp, "BTC") >= 0 || StringFind(symUp, "ETH") >= 0);
      if(!isCrypto && slDist > 0.0 && absLoss1 < slDist * 10.0)
         absLoss1 = slDist * ((csMult >= 10.0) ? csMult : 100.0);
      double minVol   = SymbolInfoDouble(m_symbol, SYMBOL_VOLUME_MIN);
      double maxVol   = SymbolInfoDouble(m_symbol, SYMBOL_VOLUME_MAX);
      double stepVol  = SymbolInfoDouble(m_symbol, SYMBOL_VOLUME_STEP);
      if(minVol <= 0.0) minVol = 0.01;
      if(stepVol <= 0.0) stepVol = 0.01;

      int layers = (requestedLayers > 0)
                   ? MathMax(1, MathMin(4, requestedLayers))
                   : MathMax(1, MathMin(2, InpEntryLayers));

      if(InpUseFixedLot)
      {
         double gearBaseLot = (fixedLotOverride > 0.0) ? fixedLotOverride : GetActiveFixedLotPerLayer();

         // Realistic safety ceiling (default 5.0% equity per idea): leaves normal 3-Gear untouched,
         // but auto-scales lot down if a copier/EA signal has an unusually wide SL or 3-layer split
         if(InpFixedLotMaxIdeaRiskPct > 0.0 && absLoss1 > 1e-6)
         {
            double maxIdeaRiskMoney = equity * (InpFixedLotMaxIdeaRiskPct / 100.0);
            double maxLotPerLayer   = maxIdeaRiskMoney / ((double)layers * absLoss1);
            if(gearBaseLot > maxLotPerLayer)
            {
               double cappedSteps = MathFloor((maxLotPerLayer + 1e-9) / stepVol);
               gearBaseLot = MathMax(minVol, cappedSteps * stepVol);
            }
         }

         double steps1 = MathRound(gearBaseLot / stepVol);
         lotL1Out = NormalizeDouble(MathMax(minVol, MathMin(maxVol, steps1 * stepVol)), 2);

         double rawL2 = (InpFixedLotLayer2 > 0.0 && !InpEnableDailyPacing) ? InpFixedLotLayer2 : lotL1Out;
         double steps2 = MathRound(rawL2 / stepVol);
         lotL2Out = (layers >= 2) ? NormalizeDouble(MathMax(minVol, MathMin(maxVol, steps2 * stepVol)), 2) : 0.0;

         double totalLot = (layers >= 2) ? (lotL1Out + (double)(layers - 1) * lotL2Out) : lotL1Out;
         double reqMargin = 0.0;
         if(!OrderCalcMargin(sig.orderType, m_symbol, totalLot, refP, reqMargin) ||
            AccountInfoDouble(ACCOUNT_MARGIN_FREE) <= reqMargin * 1.10)
         {
            reasonOut = "INSUFFICIENT_MARGIN";
            return false;
         }

         riskL1Out = lotL1Out * absLoss1;
         riskL2Out = (layers >= 2) ? (lotL2Out * absLoss1) : 0.0;
         layersOut = layers;
         reasonOut = "APPROVED";
         return true;
      }

      double layerBudget = budgetMoney / (double)layers;
      double rawLayerLot = layerBudget / absLoss1;
      while(layers > 1 && rawLayerLot < minVol)
      {
         layers--;
         layerBudget = budgetMoney / (double)layers;
         rawLayerLot = layerBudget / absLoss1;
      }

      double minLotRisk = absLoss1 * minVol;
      double lotPerLayer = 0.0;
      if(rawLayerLot < minVol)
      {
         if(minLotRisk > InpMinLotRejectRatio * budgetMoney)
         {
            reasonOut = "REJECT_MIN_LOT_OVER_RISK";
            return false;
         }
         lotPerLayer = minVol;
      }
      else
      {
         double steps = MathFloor((rawLayerLot + 1e-9) / stepVol);
         lotPerLayer = NormalizeDouble(MathMax(minVol, MathMin(maxVol, steps * stepVol)), 2);
      }

      lotL1Out  = lotPerLayer;
      lotL2Out  = (layers >= 2) ? lotPerLayer : 0.0;
      riskL1Out = lotL1Out * absLoss1;
      riskL2Out = (layers >= 2) ? (lotL2Out * absLoss1) : 0.0;
      layersOut = layers;
      reasonOut = "APPROVED";
      return true;
   }
};

#endif
