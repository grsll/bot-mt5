//+------------------------------------------------------------------+
//|                                                  RiskManager.mqh |
//|  [7] Final MQL5 Authority: Cent Sizing, Heat, Daily/Weekly/HWM   |
//+------------------------------------------------------------------+
#ifndef __QS6_RISK_MANAGER_MQH__
#define __QS6_RISK_MANAGER_MQH__

#include "Config.mqh"
#include "Types.mqh"

class CRiskManager
{
private:
   string   m_symbol;
   long     m_curDay;
   int      m_curWeekKey;
   double   m_dayStartEquity;
   double   m_weekStartEquity;
   double   m_hwmEquity;
   int      m_consecSL;
   datetime m_cooldownUntilUtc;
   bool     m_streakThrottled;
   bool     m_globalHalted;

   int WeekKeyUtc(const datetime t) const
   {
      MqlDateTime dt;
      TimeToStruct(t, dt);
      return dt.year * 100 + (dt.day_of_year / 7);
   }

public:
   void Init(const string sym, const datetime utcNow)
   {
      m_symbol = sym;
      double eq = AccountInfoDouble(ACCOUNT_EQUITY);
      m_curDay = (long)utcNow / 86400;
      m_curWeekKey = WeekKeyUtc(utcNow);
      m_dayStartEquity = eq;
      m_weekStartEquity = eq;
      m_hwmEquity = eq;
      m_consecSL = 0;
      m_cooldownUntilUtc = 0;
      m_streakThrottled = false;
      m_globalHalted = false;
   }

   void SyncPeriods(const datetime utcNow)
   {
      double eq = AccountInfoDouble(ACCOUNT_EQUITY);
      long d = (long)utcNow / 86400;
      int  w = WeekKeyUtc(utcNow);
      if(d != m_curDay)     { m_curDay = d;     m_dayStartEquity  = eq; }
      if(w != m_curWeekKey) { m_curWeekKey = w; m_weekStartEquity = eq; }
      if(eq > m_hwmEquity)  m_hwmEquity = eq;
   }

   void OnClosedTrade(const double netPl, const double initRiskMoney, const datetime utcNow)
   {
      double r = (initRiskMoney > 1e-6) ? (netPl / initRiskMoney) : ((netPl >= 0) ? 1.0 : -1.0);
      if(r < -0.25)
      {
         m_consecSL++;
         if(m_consecSL >= InpConsecSlPauseCount)
            m_cooldownUntilUtc = utcNow + InpConsecSlPauseMinutes * 60;
         if(m_consecSL >= InpConsecSlThrottleCount)
            m_streakThrottled = true;
      }
      else if(r >= 1.0)
      {
         m_consecSL = 0;
         m_streakThrottled = false;
      }
      else if(netPl > 0.0)
         m_consecSL = 0;
   }

   bool ApproveAndSize(const datetime utcNow, const QS6SignalCandidate &sig, const double atrRatioM15,
                       const double edgeMult, const QS6PositionMeta &openPos[], const int openCount,
                       double &lotOut, double &riskMoneyOut, string &reasonOut)
   {
      lotOut = 0.0;
      riskMoneyOut = 0.0;
      SyncPeriods(utcNow);
      double equity = AccountInfoDouble(ACCOUNT_EQUITY);

      if(m_globalHalted || equity <= 0.0) { reasonOut = "GLOBAL_HWM_HALT"; return false; }
      if(utcNow < m_cooldownUntilUtc)     { reasonOut = "CONSEC_SL_COOLDOWN"; return false; }

      double hwmDd  = (m_hwmEquity > 0.0) ? ((m_hwmEquity - equity) / m_hwmEquity) * 100.0 : 0.0;
      if(hwmDd >= InpHwmTier3HaltPct)     { m_globalHalted = true; reasonOut = "GLOBAL_HWM_HALT"; return false; }

      double weekDd = (m_weekStartEquity > 0.0) ? ((m_weekStartEquity - equity) / m_weekStartEquity) * 100.0 : 0.0;
      if(weekDd >= InpMaxWeeklyDdPct)     { reasonOut = "WEEKLY_DD_LIMIT"; return false; }

      double dayDd  = (m_dayStartEquity > 0.0) ? ((m_dayStartEquity - equity) / m_dayStartEquity) * 100.0 : 0.0;
      if(dayDd >= InpHardDailyLossPct)    { reasonOut = "DAILY_HARD_LOSS_LIMIT"; return false; }

      // Same-direction check + open heat calculation
      int sameDir = 0;
      bool firstIsBE = false;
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
               if(!openPos[i].beMoved && openPos[i].playbook == sig.playbook)
               {
                  reasonOut = "SAME_PLAYBOOK_OPEN";
                  return false;
               }
               sameDir++;
               firstIsBE = openPos[i].beMoved;
            }
         }
      }
      if(sameDir >= InpMaxSameDirPositions)
      {
         if(!(InpAllowSecondIfFirstBE && sameDir == 1 && firstIsBE))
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

      double rawLot = budgetMoney / absLoss1;
      double minLotRisk = absLoss1 * minVol;
      if(rawLot < minVol)
      {
         if(minLotRisk > InpMinLotRejectRatio * budgetMoney)
         {
            reasonOut = "REJECT_MIN_LOT_OVER_RISK";
            return false;
         }
         lotOut = minVol;
      }
      else
      {
         double steps = MathFloor((rawLot + 1e-9) / stepVol);
         lotOut = NormalizeDouble(MathMax(minVol, MathMin(maxVol, steps * stepVol)), 2);
      }

      riskMoneyOut = lotOut * absLoss1;
      reasonOut = "APPROVED";
      return true;
   }
};

#endif
