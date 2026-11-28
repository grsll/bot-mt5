//+------------------------------------------------------------------+
//|                                               StrategyEngine.mqh |
//|   [4] Regime-Gated Playbook A (ORB/Squeeze) & B (Trend Pullback) |
//+------------------------------------------------------------------+
#ifndef __QS6_STRATEGY_ENGINE_MQH__
#define __QS6_STRATEGY_ENGINE_MQH__

#include "Config.mqh"
#include "Types.mqh"
#include "MarketDataEngine.mqh"

class CStrategyEngine
{
private:
   long m_lastPbABuyDay;
   long m_lastPbASellDay;

   double ClampSlPips(const double rawSlPips, const double atrPips, const double medSpreadPips) const
   {
      double atrMultFloor = InpEnableActiveMode ? 0.65 : 1.15;
      double atrMultCeil  = InpEnableActiveMode ? 1.80 : 2.20;
      double floorP = MathMax(InpMinSlPips, MathMax(medSpreadPips * 6.0, atrMultFloor * atrPips));
      double ceilP  = MathMax(floorP, atrMultCeil * atrPips);
      return NormalizeDouble(MathMax(floorP, MathMin(ceilP, rawSlPips)), 1);
   }

   int EvaluateActiveMode(CMarketDataEngine &md, const QS6FeatureVector &fv, const ENUM_QS6_REGIME reg, QS6SignalCandidate &outCands[]) const
   {
      ArrayResize(outCands, 0);
      double atrP = fv.m15AtrPips;
      double atrX = fv.m15AtrPrice;
      if(atrP < 8.0) return 0;

      MqlRates r[];
      ArraySetAsSeries(r, true);
      if(CopyRates(md.SymbolName(), InpSignalTimeframe, 1, 14, r) < 13)
         return 0;

      double c0 = r[0].close, o0 = r[0].open, h0 = r[0].high, l0 = r[0].low;
      double rng0  = MathMax(1e-6, h0 - l0);
      double bodyR = MathAbs(c0 - o0) / rng0;
      double upW0  = (h0 - MathMax(o0, c0)) / rng0;
      double loW0  = (MathMin(o0, c0) - l0) / rng0;
      double pip   = md.PipSize();
      double h1Dist  = fv.vals[0];
      double h1Slope = fv.vals[1];
      double adxH1   = fv.vals[3] * 50.0;
      int cnt = 0;

      double hi6 = r[1].high, lo6 = r[1].low;
      for(int i = 2; i <= 6; i++)
      {
         if(r[i].high > hi6) hi6 = r[i].high;
         if(r[i].low  < lo6) lo6 = r[i].low;
      }

      double hi12 = hi6, lo12 = lo6;
      for(int i = 7; i <= 12; i++)
      {
         if(r[i].high > hi12) hi12 = r[i].high;
         if(r[i].low  < lo12) lo12 = r[i].low;
      }

      // Active Playbook A: 6-bar Breakout or Bollinger Band Expansion (Top priority)
      if(((c0 > hi6 && r[1].close <= hi6) || c0 > fv.bbUpper) && c0 > o0 && bodyR >= 0.35)
      {
         double slP = ClampSlPips((c0 - lo6) / pip, atrP, fv.rollingMedSpread);
         QS6SignalCandidate sc;
         sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
         sc.signalId = StringFormat("%I64d_ACT_A_BUY", (long)fv.barCloseUtc);
         sc.playbook = "PB_A_SESSION_BREAKOUT"; sc.playbookCode = 0;
         sc.regime = reg; sc.sessionId = fv.sessionId;
         sc.orderType = ORDER_TYPE_BUY; sc.direction = "BUY";
         sc.slPips = slP; sc.tpPips = NormalizeDouble(slP * 1.6, 1);
         sc.plannedRR = 1.6; sc.priority = 4; sc.reason = "ACTIVE_ORB_UP";
         ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
      }
      else if(((c0 < lo6 && r[1].close >= lo6) || c0 < fv.bbLower) && c0 < o0 && bodyR >= 0.35)
      {
         double slP = ClampSlPips((hi6 - c0) / pip, atrP, fv.rollingMedSpread);
         QS6SignalCandidate sc;
         sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
         sc.signalId = StringFormat("%I64d_ACT_A_SELL", (long)fv.barCloseUtc);
         sc.playbook = "PB_A_SESSION_BREAKOUT"; sc.playbookCode = 0;
         sc.regime = reg; sc.sessionId = fv.sessionId;
         sc.orderType = ORDER_TYPE_SELL; sc.direction = "SELL";
         sc.slPips = slP; sc.tpPips = NormalizeDouble(slP * 1.6, 1);
         sc.plannedRR = 1.6; sc.priority = 4; sc.reason = "ACTIVE_ORB_DN";
         ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
      }

      // Active Playbook B: HTF-Aligned Trend Pullback Rejection around M15 EMA20 (Lower priority)
      if(adxH1 >= 18.0 && h1Dist >= 0.20 && h1Slope >= 0.0 && fv.ema20M15 > fv.ema50M15 &&
         l0 <= fv.ema20M15 + 0.30 * atrX && c0 > fv.ema20M15 && c0 > o0 &&
         bodyR >= 0.35 && upW0 <= 0.35 && fv.rsi14M15 >= 40.0 && fv.rsi14M15 <= 66.0)
      {
         double slP = ClampSlPips(MathMax((c0 - MathMin(lo6, fv.ema50M15)) / pip, 1.05 * atrP), atrP, fv.rollingMedSpread);
         QS6SignalCandidate sc;
         sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
         sc.signalId = StringFormat("%I64d_ACT_B_BUY", (long)fv.barCloseUtc);
         sc.playbook = "PB_B_TREND_PULLBACK"; sc.playbookCode = 1;
         sc.regime = reg; sc.sessionId = fv.sessionId;
         sc.orderType = ORDER_TYPE_BUY; sc.direction = "BUY";
         sc.slPips = slP; sc.tpPips = NormalizeDouble(slP * 1.6, 1);
         sc.plannedRR = 1.6; sc.priority = 1; sc.reason = "ACTIVE_PB_UP";
         ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
      }
      else if(adxH1 >= 18.0 && h1Dist <= -0.20 && h1Slope <= 0.0 && fv.ema20M15 < fv.ema50M15 &&
              h0 >= fv.ema20M15 - 0.30 * atrX && c0 < fv.ema20M15 && c0 < o0 &&
              bodyR >= 0.35 && loW0 <= 0.35 && fv.rsi14M15 >= 34.0 && fv.rsi14M15 <= 60.0)
      {
         double slP = ClampSlPips(MathMax((MathMax(hi6, fv.ema50M15) - c0) / pip, 1.05 * atrP), atrP, fv.rollingMedSpread);
         QS6SignalCandidate sc;
         sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
         sc.signalId = StringFormat("%I64d_ACT_B_SELL", (long)fv.barCloseUtc);
         sc.playbook = "PB_B_TREND_PULLBACK"; sc.playbookCode = 1;
         sc.regime = reg; sc.sessionId = fv.sessionId;
         sc.orderType = ORDER_TYPE_SELL; sc.direction = "SELL";
         sc.slPips = slP; sc.tpPips = NormalizeDouble(slP * 1.6, 1);
         sc.plannedRR = 1.6; sc.priority = 1; sc.reason = "ACTIVE_PB_DN";
         ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
      }

      // Active Playbook C: True Liquidity Sweep + Rejection Wick (Blocked during High-Vol Trend)
      if(reg != REGIME_TREND_HIGH_VOL)
      {
         if(h1Dist > -0.60 && l0 < lo12 - 0.05 * atrX && c0 > lo12 &&
            (c0 > o0 || loW0 >= 0.45) && loW0 >= 0.35 && upW0 <= 0.30)
         {
            double slP = ClampSlPips(MathMax((c0 - l0) / pip + 0.25 * atrP, 1.10 * atrP), atrP, fv.rollingMedSpread);
            QS6SignalCandidate sc;
            sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
            sc.signalId = StringFormat("%I64d_ACT_C_BUY", (long)fv.barCloseUtc);
            sc.playbook = "PB_C_LIQ_SWEEP_REVERSION"; sc.playbookCode = 2;
            sc.regime = reg; sc.sessionId = fv.sessionId;
            sc.orderType = ORDER_TYPE_BUY; sc.direction = "BUY";
            sc.slPips = slP; sc.tpPips = NormalizeDouble(slP * 1.5, 1);
            sc.plannedRR = 1.5; sc.priority = 2; sc.reason = "LIQ_SWEEP_BUY";
            ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
         }
         else if(h1Dist < 0.60 && h0 > hi12 + 0.05 * atrX && c0 < hi12 &&
                 (c0 < o0 || upW0 >= 0.45) && upW0 >= 0.35 && loW0 <= 0.30)
         {
            double slP = ClampSlPips(MathMax((h0 - c0) / pip + 0.25 * atrP, 1.10 * atrP), atrP, fv.rollingMedSpread);
            QS6SignalCandidate sc;
            sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
            sc.signalId = StringFormat("%I64d_ACT_C_SELL", (long)fv.barCloseUtc);
            sc.playbook = "PB_C_LIQ_SWEEP_REVERSION"; sc.playbookCode = 2;
            sc.regime = reg; sc.sessionId = fv.sessionId;
            sc.orderType = ORDER_TYPE_SELL; sc.direction = "SELL";
            sc.slPips = slP; sc.tpPips = NormalizeDouble(slP * 1.5, 1);
            sc.plannedRR = 1.5; sc.priority = 2; sc.reason = "LIQ_SWEEP_SELL";
            ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
         }
      }

      // Active Playbook D: Momentum Impulse (Distinct playbook label, ONNX code 0)
      if(rng0 >= 0.25 * atrX && bodyR >= 0.50)
      {
         if(c0 > r[1].high && c0 > o0)
         {
            double slP = ClampSlPips(0.80 * atrP, atrP, fv.rollingMedSpread);
            QS6SignalCandidate sc;
            sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
            sc.signalId = StringFormat("%I64d_ACT_D_BUY", (long)fv.barCloseUtc);
            sc.playbook = "PB_D_MOMENTUM_IMPULSE"; sc.playbookCode = 0;
            sc.regime = reg; sc.sessionId = fv.sessionId;
            sc.orderType = ORDER_TYPE_BUY; sc.direction = "BUY";
            sc.slPips = slP; sc.tpPips = NormalizeDouble(slP * 1.5, 1);
            sc.plannedRR = 1.5; sc.priority = 3; sc.reason = "MOMENTUM_IMPULSE_UP";
            ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
         }
         else if(c0 < r[1].low && c0 < o0)
         {
            double slP = ClampSlPips(0.80 * atrP, atrP, fv.rollingMedSpread);
            QS6SignalCandidate sc;
            sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
            sc.signalId = StringFormat("%I64d_ACT_D_SELL", (long)fv.barCloseUtc);
            sc.playbook = "PB_D_MOMENTUM_IMPULSE"; sc.playbookCode = 0;
            sc.regime = reg; sc.sessionId = fv.sessionId;
            sc.orderType = ORDER_TYPE_SELL; sc.direction = "SELL";
            sc.slPips = slP; sc.tpPips = NormalizeDouble(slP * 1.5, 1);
            sc.plannedRR = 1.5; sc.priority = 3; sc.reason = "MOMENTUM_IMPULSE_DN";
            ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
         }
      }

      // Active Playbook E: Range / Asia BB + Extreme RSI Mean Reversion (ONNX code 2)
      if((reg == REGIME_RANGE_LOW_VOL || (fv.sessionId == SESS_ASIA && reg != REGIME_TREND_HIGH_VOL)) && MathAbs(h1Dist) <= 0.65)
      {
         if(l0 <= fv.bbLower && c0 > fv.bbLower && fv.rsi14M15 <= 34.0 && c0 > o0 && bodyR >= 0.30 && upW0 <= 0.35)
         {
            double slP = ClampSlPips(1.10 * atrP, atrP, fv.rollingMedSpread);
            QS6SignalCandidate sc;
            sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
            sc.signalId = StringFormat("%I64d_ACT_E_BUY", (long)fv.barCloseUtc);
            sc.playbook = "PB_E_MEAN_REVERSION"; sc.playbookCode = 2;
            sc.regime = reg; sc.sessionId = fv.sessionId;
            sc.orderType = ORDER_TYPE_BUY; sc.direction = "BUY";
            sc.slPips = slP; sc.tpPips = NormalizeDouble(slP * 1.4, 1);
            sc.plannedRR = 1.4; sc.priority = 2; sc.reason = "MEAN_REV_BUY";
            ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
         }
         else if(h0 >= fv.bbUpper && c0 < fv.bbUpper && fv.rsi14M15 >= 66.0 && c0 < o0 && bodyR >= 0.30 && loW0 <= 0.35)
         {
            double slP = ClampSlPips(1.10 * atrP, atrP, fv.rollingMedSpread);
            QS6SignalCandidate sc;
            sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
            sc.signalId = StringFormat("%I64d_ACT_E_SELL", (long)fv.barCloseUtc);
            sc.playbook = "PB_E_MEAN_REVERSION"; sc.playbookCode = 2;
            sc.regime = reg; sc.sessionId = fv.sessionId;
            sc.orderType = ORDER_TYPE_SELL; sc.direction = "SELL";
            sc.slPips = slP; sc.tpPips = NormalizeDouble(slP * 1.4, 1);
            sc.plannedRR = 1.4; sc.priority = 2; sc.reason = "MEAN_REV_SELL";
            ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
         }
      }

      return cnt;
   }

public:
   void Init()
   {
      m_lastPbABuyDay  = -1;
      m_lastPbASellDay = -1;
   }

   int EvaluateCandidates(CMarketDataEngine &md, const QS6FeatureVector &fv, const ENUM_QS6_REGIME reg, QS6SignalCandidate &outCands[])
   {
      ArrayResize(outCands, 0);
      if(!fv.valid || reg == REGIME_CHAOTIC_EVENT)
         return 0;

      if((!InpAllowAsiaSession && fv.sessionId == SESS_ASIA) ||
         fv.sessionId == SESS_ROLLOVER_DEAD ||
         fv.sessionId == SESS_FRIDAY_CUTOFF ||
         fv.sessionId == SESS_WEEKEND)
         return 0;

      if(InpEnableActiveMode)
         return EvaluateActiveMode(md, fv, reg, outCands);

      double atrP = fv.m15AtrPips;
      double atrX = fv.m15AtrPrice;
      if(atrP < 12.0) return 0;

      MqlRates r[];
      ArraySetAsSeries(r, true);
      if(CopyRates(md.SymbolName(), PERIOD_M15, 1, 3, r) < 2)
         return 0;

      double c0 = r[0].close, o0 = r[0].open, h0 = r[0].high, l0 = r[0].low, c1 = r[1].close;
      double pip = md.PipSize();
      double h1Dist  = fv.vals[0];
      double h1Slope = fv.vals[1];
      double h4Dist  = fv.vals[2];
      double bodyR   = fv.vals[14];
      double upW     = fv.vals[15];
      double loW     = fv.vals[16];
      double rngAtr  = fv.vals[17];
      long utcDay    = (long)fv.barCloseUtc / 86400;
      int cnt = 0;

      // ============================================================
      // PLAYBOOK A: Trend-Aligned Session / Squeeze Breakout
      // ============================================================
      if(fv.sessionId == SESS_LONDON_OPEN || fv.sessionId == SESS_LDN_NY_OVERLAP)
      {
         if(fv.asiaValid)
         {
            double asiaRng = fv.asiaHigh - fv.asiaLow;
            if(asiaRng >= 0.25 * fv.dailyAtrEst && asiaRng <= 1.25 * fv.dailyAtrEst)
            {
               double asiaMid = 0.5 * (fv.asiaHigh + fv.asiaLow);
               if(c1 <= fv.asiaHigh && c0 > fv.asiaHigh + 0.10 * atrX && bodyR >= 0.45 &&
                  rngAtr >= 0.85 && rngAtr <= 2.30 && h1Dist >= 0.25 && h1Slope >= 0.05 && m_lastPbABuyDay != utcDay)
               {
                  double slP = ClampSlPips(MathMax((c0 - asiaMid) / pip, 1.35 * atrP), atrP, fv.rollingMedSpread);
                  QS6SignalCandidate sc;
                  sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
                  sc.signalId = StringFormat("%I64d_PB_A_BUY", (long)fv.barCloseUtc);
                  sc.playbook = "PB_A_SESSION_BREAKOUT"; sc.playbookCode = 0;
                  sc.regime = reg; sc.sessionId = fv.sessionId;
                  sc.orderType = ORDER_TYPE_BUY; sc.direction = "BUY";
                  sc.slPips = slP; sc.tpPips = NormalizeDouble(slP * 2.0, 1);
                  sc.plannedRR = 2.0; sc.priority = 2; sc.reason = "ASIA_ORB_UP";
                  ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
                  m_lastPbABuyDay = utcDay;
               }
               else if(c1 >= fv.asiaLow && c0 < fv.asiaLow - 0.10 * atrX && bodyR >= 0.45 &&
                       rngAtr >= 0.85 && rngAtr <= 2.30 && h1Dist <= -0.25 && h1Slope <= -0.05 && m_lastPbASellDay != utcDay)
               {
                  double slP = ClampSlPips(MathMax((asiaMid - c0) / pip, 1.35 * atrP), atrP, fv.rollingMedSpread);
                  QS6SignalCandidate sc;
                  sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
                  sc.signalId = StringFormat("%I64d_PB_A_SELL", (long)fv.barCloseUtc);
                  sc.playbook = "PB_A_SESSION_BREAKOUT"; sc.playbookCode = 0;
                  sc.regime = reg; sc.sessionId = fv.sessionId;
                  sc.orderType = ORDER_TYPE_SELL; sc.direction = "SELL";
                  sc.slPips = slP; sc.tpPips = NormalizeDouble(slP * 2.0, 1);
                  sc.plannedRR = 2.0; sc.priority = 2; sc.reason = "ASIA_ORB_DN";
                  ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
                  m_lastPbASellDay = utcDay;
               }
            }
         }

         // Variant A2: BB Squeeze Expansion
         if(fv.bbWidthRankPrev <= 0.25 && bodyR >= 0.50 && rngAtr >= 1.00 && rngAtr <= 2.20)
         {
            if(c0 > fv.bbUpper && h1Dist > 0.25 && h1Slope > 0.05)
            {
               double slP = ClampSlPips(MathMax((c0 - fv.swingLow12) / pip + 0.2 * atrP, 1.3 * atrP), atrP, fv.rollingMedSpread);
               QS6SignalCandidate sc;
               sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
               sc.signalId = StringFormat("%I64d_PB_A_SQ_BUY", (long)fv.barCloseUtc);
               sc.playbook = "PB_A_SESSION_BREAKOUT"; sc.playbookCode = 0;
               sc.regime = reg; sc.sessionId = fv.sessionId;
               sc.orderType = ORDER_TYPE_BUY; sc.direction = "BUY";
               sc.slPips = slP; sc.tpPips = NormalizeDouble(slP * 2.0, 1);
               sc.plannedRR = 2.0; sc.priority = 2; sc.reason = "BB_SQUEEZE_UP";
               ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
            }
            else if(c0 < fv.bbLower && h1Dist < -0.25 && h1Slope < -0.05)
            {
               double slP = ClampSlPips(MathMax((fv.swingHigh12 - c0) / pip + 0.2 * atrP, 1.3 * atrP), atrP, fv.rollingMedSpread);
               QS6SignalCandidate sc;
               sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
               sc.signalId = StringFormat("%I64d_PB_A_SQ_SELL", (long)fv.barCloseUtc);
               sc.playbook = "PB_A_SESSION_BREAKOUT"; sc.playbookCode = 0;
               sc.regime = reg; sc.sessionId = fv.sessionId;
               sc.orderType = ORDER_TYPE_SELL; sc.direction = "SELL";
               sc.slPips = slP; sc.tpPips = NormalizeDouble(slP * 2.0, 1);
               sc.plannedRR = 2.0; sc.priority = 2; sc.reason = "BB_SQUEEZE_DN";
               ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
            }
         }
      }

      // ============================================================
      // PLAYBOOK B: Structured Trend Pullback (Primary Engine)
      // ============================================================
      if(reg == REGIME_TREND_NORMAL || reg == REGIME_TREND_HIGH_VOL)
      {
         bool bullHtf = (h1Dist >= 0.45 && h1Slope >= 0.10 && h4Dist > -0.20);
         bool bearHtf = (h1Dist <= -0.45 && h1Slope <= -0.10 && h4Dist < 0.20);

         if(bullHtf && fv.ema20M15 > fv.ema50M15)
         {
            bool touched = (l0 <= fv.ema20M15 + 0.25 * atrX && l0 >= fv.ema50M15 - 0.60 * atrX);
            bool reject  = (c0 > o0 && c0 > fv.ema20M15 && bodyR >= 0.35 && upW <= 0.35);
            bool rsiOk   = (fv.rsi14M15 >= 40.0 && fv.rsi14M15 <= 63.0);
            if(touched && reject && rsiOk && rngAtr <= 2.2)
            {
               double slP = ClampSlPips(MathMax((c0 - fv.swingLow12) / pip + 0.25 * atrP, 1.35 * atrP), atrP, fv.rollingMedSpread);
               QS6SignalCandidate sc;
               sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
               sc.signalId = StringFormat("%I64d_PB_B_BUY", (long)fv.barCloseUtc);
               sc.playbook = "PB_B_TREND_PULLBACK"; sc.playbookCode = 1;
               sc.regime = reg; sc.sessionId = fv.sessionId;
               sc.orderType = ORDER_TYPE_BUY; sc.direction = "BUY";
               sc.slPips = slP; sc.tpPips = NormalizeDouble(slP * 1.9, 1);
               sc.plannedRR = 1.9; sc.priority = 3; sc.reason = "TREND_PB_UP";
               ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
            }
         }
         else if(bearHtf && fv.ema20M15 < fv.ema50M15)
         {
            bool touched = (h0 >= fv.ema20M15 - 0.25 * atrX && h0 <= fv.ema50M15 + 0.60 * atrX);
            bool reject  = (c0 < o0 && c0 < fv.ema20M15 && bodyR >= 0.35 && loW <= 0.35);
            bool rsiOk   = (fv.rsi14M15 >= 37.0 && fv.rsi14M15 <= 60.0);
            if(touched && reject && rsiOk && rngAtr <= 2.2)
            {
               double slP = ClampSlPips(MathMax((fv.swingHigh12 - c0) / pip + 0.25 * atrP, 1.35 * atrP), atrP, fv.rollingMedSpread);
               QS6SignalCandidate sc;
               sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
               sc.signalId = StringFormat("%I64d_PB_B_SELL", (long)fv.barCloseUtc);
               sc.playbook = "PB_B_TREND_PULLBACK"; sc.playbookCode = 1;
               sc.regime = reg; sc.sessionId = fv.sessionId;
               sc.orderType = ORDER_TYPE_SELL; sc.direction = "SELL";
               sc.slPips = slP; sc.tpPips = NormalizeDouble(slP * 1.9, 1);
               sc.plannedRR = 1.9; sc.priority = 3; sc.reason = "TREND_PB_DN";
               ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
            }
         }
      }
      return cnt;
   }
};

#endif
