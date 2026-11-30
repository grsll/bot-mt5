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
   QS6DailyPaceState  m_paceState;

   int WeekKeyUtc(const datetime t) const
   {
      MqlDateTime dt;
      TimeToStruct(t, dt);
      return dt.year * 100 + (dt.day_of_year / 7);
   }

   long CurrentServerDay() const
   {
      datetime srv = TimeCurrent();
      return (srv > 0) ? ((long)srv / 86400) : 0;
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

   void SeedTodayFromHistory()
   {
      if(MQLInfoInteger(MQL_TESTER)) return;
      datetime srvNow = TimeCurrent();
      if(srvNow <= 0) return;
      datetime dayStart = (datetime)(((long)srvNow / 86400) * 86400);
      if(!HistorySelect(dayStart, srvNow + 60)) return;

      double cum = 0.0, pk = 0.0;
      int entries = 0, csl = 0;
      int deals = HistoryDealsTotal();
      for(int i = 0; i < deals; i++)
      {
         ulong dtkt = HistoryDealGetTicket(i);
         if(dtkt == 0) continue;
         if((ulong)HistoryDealGetInteger(dtkt, DEAL_MAGIC) != InpMagicNumber) continue;
         if(HistoryDealGetString(dtkt, DEAL_SYMBOL) != m_symbol) continue;
         ENUM_DEAL_ENTRY de = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(dtkt, DEAL_ENTRY);
         if(de == DEAL_ENTRY_IN)
         {
            entries++;
         }
         else if(de == DEAL_ENTRY_OUT || de == DEAL_ENTRY_INOUT)
         {
            double pl = HistoryDealGetDouble(dtkt, DEAL_PROFIT) +
                        HistoryDealGetDouble(dtkt, DEAL_SWAP) +
                        HistoryDealGetDouble(dtkt, DEAL_COMMISSION);
            cum += pl;
            if(cum > pk) pk = cum;
            if(pl < -1.0) csl++;
            else if(pl > 0.5) csl = 0;
         }
      }
      m_realizedPLToday   = cum;
      m_peakRealizedToday = pk;
      m_peakTotalPLToday  = MathMax(pk, cum + ComputeMagicFloatingPL());
      m_entriesToday      = entries;
      m_consecSLToday     = csl;
      double balNow = AccountInfoDouble(ACCOUNT_BALANCE);
      if(balNow > 0.0 && MathAbs(cum) > 0.01)
         m_dayStartEquity = MathMax(1.0, balNow - cum);
   }

public:
   void Init(const string sym, const datetime utcNow)
   {
      m_symbol           = sym;
      double eq          = AccountInfoDouble(ACCOUNT_EQUITY);
      m_curSrvDay        = CurrentServerDay();
      m_curWeekKey       = WeekKeyUtc(utcNow);
      m_weekStartEquity  = eq;
      m_hwmEquity        = eq;
      m_consecSL         = 0;
      m_lastSlGroupId    = -1;
      m_cooldownUntilUtc = 0;
      m_streakThrottled  = false;
      m_globalHalted     = false;
      ZeroMemory(m_paceState);
      ResetDailyCounters(eq);
      SeedTodayFromHistory();
      RefreshDailyPaceState(utcNow);
   }

   void SyncPeriods(const datetime utcNow)
   {
      double eq = AccountInfoDouble(ACCOUNT_EQUITY);
      long d = CurrentServerDay();
      int  w = WeekKeyUtc(utcNow);
      if(d != m_curSrvDay)
      {
         m_curSrvDay = d;
         ResetDailyCounters(eq);
      }
      if(w != m_curWeekKey)
      {
         m_curWeekKey = w;
         m_weekStartEquity = eq;
      }
      if(eq > m_hwmEquity)
         m_hwmEquity = eq;
   }

   void RefreshDailyPaceState(const datetime utcNow)
   {
      SyncPeriods(utcNow);
      double eq  = AccountInfoDouble(ACCOUNT_EQUITY);
      double fpl = ComputeMagicFloatingPL();
      double tot = m_realizedPLToday + fpl;

      if(m_realizedPLToday > m_peakRealizedToday)
         m_peakRealizedToday = m_realizedPLToday;
      if(tot > m_peakTotalPLToday)
         m_peakTotalPLToday = tot;

      double dayDd = (m_dayStartEquity > 0.0) ? ((m_dayStartEquity - eq) / m_dayStartEquity) * 100.0 : 0.0;
      if(dayDd >= InpHardDailyLossPct)
         m_lossLimitReachedToday = true;

      bool floorArmed = false;
      double floorPL  = -1e9;
      if(InpEnableDailyPacing)
      {
         if(InpDailyTargetMax > 0.0 &&
            (m_realizedPLToday >= InpDailyTargetMax || (InpCloseAllAtDailyMax && tot >= InpDailyTargetMax)))
         {
            m_targetReachedToday = true;
         }

         if(InpEnableNormalRatchet && m_peakRealizedToday >= InpDailyTargetNormal)
         {
            floorArmed = true;
            floorPL    = MathMax(floorPL, InpRatchetFloorAtNormal);
         }
         else if(InpEnableBoostRatchet && m_peakRealizedToday >= InpDailyTargetBoost)
         {
            floorArmed = true;
            floorPL    = MathMax(floorPL, InpRatchetFloorAtBoost);
         }

         if(floorArmed && tot <= floorPL)
            m_floorHitToday = true;
      }

      ENUM_QS6_PACE_MODE pm = QS6_PACE_TURBO;
      if(InpEnableDailyPacing)
      {
         if(m_targetReachedToday || (InpDailyTargetMax > 0.0 && m_realizedPLToday >= InpDailyTargetMax))
            pm = QS6_PACE_TARGET_LOCKED;
         else if(m_realizedPLToday >= InpDailyTargetNormal)
            pm = QS6_PACE_NORMAL;
         else if(m_realizedPLToday >= InpDailyTargetBoost)
            pm = QS6_PACE_BOOST;
         else
            pm = QS6_PACE_TURBO;
      }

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
      if(!InpEnableDailyPacing) return false;
      double fpl = ComputeMagicFloatingPL();
      double tot = m_realizedPLToday + fpl;

      if(InpCloseAllAtDailyMax && InpDailyTargetMax > 0.0 && tot >= InpDailyTargetMax)
      {
         m_targetReachedToday = true;
         harvestReasonOut = "DAILY_MAX_TARGET_HARVEST";
         return true;
      }
      if(m_paceState.floorArmed && tot <= m_paceState.activeFloorPL)
      {
         m_floorHitToday = true;
         harvestReasonOut = "DAILY_PROFIT_RATCHET_LOCK";
         return true;
      }
      return false;
   }

   double GetActiveFixedLotPerLayer() const
   {
      if(!InpEnableDailyPacing) return InpFixedLotPerLayer;
      if(m_paceState.paceMode == QS6_PACE_NORMAL && InpNormalLotPerLayer > 0.0)
         return InpNormalLotPerLayer;
      if(m_paceState.paceMode == QS6_PACE_BOOST && InpBoostLotPerLayer > 0.0)
         return InpBoostLotPerLayer;
      if(m_paceState.paceMode == QS6_PACE_TURBO && InpTurboLotPerLayer > 0.0)
         return InpTurboLotPerLayer;
      return InpFixedLotPerLayer;
   }

   double GetEffectiveMlThreshold(const double baseThr) const
   {
      if(!InpEnableDailyPacing) return baseThr;
      if(m_paceState.paceMode == QS6_PACE_NORMAL)
         return MathMin(0.65, baseThr + InpNormalMlThrAdd);
      if(m_paceState.paceMode == QS6_PACE_BOOST)
         return MathMin(0.65, baseThr + InpBoostMlThrAdd);
      return baseThr;
   }

   int GetEffectiveMinGapMinutes() const
   {
      if(!InpEnableDailyPacing) return InpMinSignalGapMinutes;
      if(m_paceState.paceMode == QS6_PACE_NORMAL)
         return MathMax(InpMinSignalGapMinutes, InpNormalGapMinutes);
      if(m_paceState.paceMode == QS6_PACE_BOOST)
         return MathMax(InpMinSignalGapMinutes, (InpMinSignalGapMinutes + InpNormalGapMinutes) / 2);
      return InpMinSignalGapMinutes;
   }

   int GetEffectiveMaxSameDir() const
   {
      if(!InpEnableDailyPacing) return InpMaxSameDirPositions;
      if(m_paceState.paceMode == QS6_PACE_NORMAL)
         return 1;
      return InpMaxSameDirPositions;
   }

   string PaceModeShortName() const
   {
      if(m_paceState.paceMode == QS6_PACE_TARGET_LOCKED) return "TARGET_LOCKED";
      if(m_paceState.paceMode == QS6_PACE_NORMAL)        return "NORMAL";
      if(m_paceState.paceMode == QS6_PACE_BOOST)         return "BOOST";
      return "TURBO";
   }

   string PaceModeBanner() const
   {
      if(!InpEnableDailyPacing)
         return StringFormat("QUANT-STACK V6.0 (2L x %.2f Fixed)", InpFixedLotPerLayer);
      if(m_paceState.paceMode == QS6_PACE_TARGET_LOCKED)
         return StringFormat("TARGET HARIAN TERCAPAI (+%.0f)", InpDailyTargetMax);
      if(m_paceState.floorHitToday)
         return StringFormat("PROFIT LOCK AKTIF (+%.0f)", m_realizedPLToday);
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

   void OnClosedTrade(const double netPl, const double initRiskMoney, const datetime utcNow, const long groupId = 0)
   {
      SyncPeriods(utcNow);
      m_realizedPLToday += netPl;
      if(m_realizedPLToday > m_peakRealizedToday)
         m_peakRealizedToday = m_realizedPLToday;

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
      RefreshDailyPaceState(utcNow);
   }

   bool ApproveAndSize(const datetime utcNow, const QS6SignalCandidate &sig, const double atrRatioM15,
                       const double edgeMult, const QS6PositionMeta &openPos[], const int openCount,
                       double &lotL1Out, double &lotL2Out, double &riskL1Out, double &riskL2Out,
                       int &layersOut, string &reasonOut)
   {
      lotL1Out = 0.0;
      lotL2Out = 0.0;
      riskL1Out = 0.0;
      riskL2Out = 0.0;
      layersOut = 1;
      RefreshDailyPaceState(utcNow);
      double equity = AccountInfoDouble(ACCOUNT_EQUITY);

      if(m_globalHalted || equity <= 0.0) { reasonOut = "GLOBAL_HWM_HALT"; return false; }
      if(InpEnableDailyPacing && m_targetReachedToday) { reasonOut = "DAILY_MAX_TARGET_REACHED"; return false; }
      if(InpEnableDailyPacing && m_floorHitToday)      { reasonOut = "DAILY_PROFIT_FLOOR_LOCKED"; return false; }
      if(utcNow < m_cooldownUntilUtc)                  { reasonOut = "CONSEC_SL_COOLDOWN"; return false; }

      double hwmDd  = (m_hwmEquity > 0.0) ? ((m_hwmEquity - equity) / m_hwmEquity) * 100.0 : 0.0;
      if(hwmDd >= InpHwmTier3HaltPct)     { m_globalHalted = true; reasonOut = "GLOBAL_HWM_HALT"; return false; }

      double weekDd = (m_weekStartEquity > 0.0) ? ((m_weekStartEquity - equity) / m_weekStartEquity) * 100.0 : 0.0;
      if(weekDd >= InpMaxWeeklyDdPct)     { reasonOut = "WEEKLY_DD_LIMIT"; return false; }

      double dayDd  = (m_dayStartEquity > 0.0) ? ((m_dayStartEquity - equity) / m_dayStartEquity) * 100.0 : 0.0;
      if(dayDd >= InpHardDailyLossPct)    { m_lossLimitReachedToday = true; reasonOut = "DAILY_HARD_LOSS_LIMIT"; return false; }

      int effMaxSameDir = GetEffectiveMaxSameDir();

      // Group-aware same-direction check + open heat calculation
      long sameGroupIds[];
      bool sameGroupAllBE[];
      ArrayResize(sameGroupIds, 0);
      ArrayResize(sameGroupAllBE, 0);
      double curOpenHeat = 0.0;
      for(int i = 0; i < openCount; i++)
      {
         if(!openPos[i].beMoved) curOpenHeat += openPos[i].riskMoney;
         if(PositionSelectByTicket(openPos[i].ticket))
         {
            ENUM_POSITION_TYPE pt = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
            bool same = ((sig.orderType == ORDER_TYPE_BUY && pt == POSITION_TYPE_BUY) ||
                         (sig.orderType == ORDER_TYPE_SELL && pt == POSITION_TYPE_SELL));
            if(same)
            {
               if(effMaxSameDir <= 1 && !openPos[i].beMoved && openPos[i].playbook == sig.playbook)
               {
                  reasonOut = "SAME_PLAYBOOK_OPEN";
                  return false;
               }
               long gid = (openPos[i].groupId > 0) ? openPos[i].groupId : (long)openPos[i].ticket;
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
                  sameGroupIds[gCnt] = gid;
                  sameGroupAllBE[gCnt] = openPos[i].beMoved;
               }
               else
               {
                  sameGroupAllBE[gIdx] = (sameGroupAllBE[gIdx] && openPos[i].beMoved);
               }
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

      double maxHeatMoney = equity * (InpMaxOpenHeatPct / 100.0);
      if(curOpenHeat >= maxHeatMoney) { reasonOut = "MAX_OPEN_HEAT"; return false; }

      double mDd = 1.0;
      if(hwmDd >= InpHwmTier2DdPct)      mDd = MathMin(mDd, 0.25);
      else if(hwmDd >= InpHwmTier1DdPct) mDd = MathMin(mDd, 0.50);
      if(dayDd >= InpSoftDailyLossPct)   mDd = MathMin(mDd, 0.50);
      if(m_streakThrottled)              mDd = MathMin(mDd, 0.50);

      double mVol = (atrRatioM15 <= 1.30) ? 1.0 : MathMax(0.50, 1.30 / atrRatioM15);
      double riskPctEff = MathMin(InpHardRiskCapPct, InpBaseRiskPct * mVol * edgeMult * mDd);
      double budgetMoney = MathMin(equity * (riskPctEff / 100.0), maxHeatMoney - curOpenHeat);

      MqlTick tk;
      if(!SymbolInfoTick(m_symbol, tk) || tk.ask <= 0 || tk.bid <= 0)
      { reasonOut = "NO_TICK"; return false; }

      double refP   = (sig.orderType == ORDER_TYPE_BUY) ? tk.ask : tk.bid;
      double slDist = sig.slPips * 0.10;
      double estSl  = (sig.orderType == ORDER_TYPE_BUY) ? (refP - slDist) : (refP + slDist);
      double loss1  = 0.0;
      if(!OrderCalcProfit(sig.orderType, m_symbol, 1.0, refP, estSl, loss1) || MathAbs(loss1) <= 1e-6)
      { reasonOut = "CALC_PROFIT_FAILED"; return false; }

      double absLoss1 = MathAbs(loss1);
      double minVol   = SymbolInfoDouble(m_symbol, SYMBOL_VOLUME_MIN);
      double maxVol   = SymbolInfoDouble(m_symbol, SYMBOL_VOLUME_MAX);
      double stepVol  = SymbolInfoDouble(m_symbol, SYMBOL_VOLUME_STEP);
      if(minVol <= 0.0) minVol = 0.01;
      if(stepVol <= 0.0) stepVol = 0.01;

      int layers = MathMax(1, MathMin(2, InpEntryLayers));

      if(InpUseFixedLot)
      {
         double gearBaseLot = GetActiveFixedLotPerLayer();
         // Respect soft daily drawdown throttle on fixed lots too if severe intraday DD occurs
         if(dayDd >= InpSoftDailyLossPct)
            gearBaseLot = MathMax(minVol, gearBaseLot * 0.65);

         double steps1 = MathRound(gearBaseLot / stepVol);
         lotL1Out = NormalizeDouble(MathMax(minVol, MathMin(maxVol, steps1 * stepVol)), 2);

         double rawL2 = (InpFixedLotLayer2 > 0.0 && !InpEnableDailyPacing) ? InpFixedLotLayer2 : lotL1Out;
         double steps2 = MathRound(rawL2 / stepVol);
         lotL2Out = (layers == 2) ? NormalizeDouble(MathMax(minVol, MathMin(maxVol, steps2 * stepVol)), 2) : 0.0;

         double totalLot = (layers == 2) ? (lotL1Out + lotL2Out) : lotL1Out;
         double reqMargin = 0.0;
         if(!OrderCalcMargin(sig.orderType, m_symbol, totalLot, refP, reqMargin) ||
            AccountInfoDouble(ACCOUNT_MARGIN_FREE) <= reqMargin * 1.10)
         {
            reasonOut = "INSUFFICIENT_MARGIN";
            return false;
         }

         riskL1Out = lotL1Out * absLoss1;
         riskL2Out = (layers == 2) ? (lotL2Out * absLoss1) : 0.0;
         layersOut = layers;
         reasonOut = "APPROVED";
         return true;
      }

      double layerBudget = budgetMoney / (double)layers;
      double rawLayerLot = layerBudget / absLoss1;
      if(layers > 1 && rawLayerLot < minVol)
      {
         layers = 1;
         layerBudget = budgetMoney;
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
      lotL2Out  = (layers == 2) ? lotPerLayer : 0.0;
      riskL1Out = lotL1Out * absLoss1;
      riskL2Out = (layers == 2) ? (lotL2Out * absLoss1) : 0.0;
      layersOut = layers;
      reasonOut = "APPROVED";
      return true;
   }
};

#endif
