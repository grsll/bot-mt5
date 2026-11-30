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
      if(InpMaxSlPips > 0.0)
         ceilP = MathMax(floorP, MathMin(ceilP, InpMaxSlPips));
      return NormalizeDouble(MathMax(floorP, MathMin(ceilP, rawSlPips)), 1);
   }

   bool SlWithinCap(const double rawSlPips) const
   {
      return (InpMaxSlPips <= 0.0 || rawSlPips <= InpMaxSlPips * 1.60);
   }

   int EvaluateActiveMode(CMarketDataEngine &md, const QS6FeatureVector &fv, const ENUM_QS6_REGIME reg,
                          const ENUM_QS6_PACE_MODE paceMode, QS6SignalCandidate &outCands[]) const
   {
      ArrayResize(outCands, 0);
      if(fv.m15AtrPips < 8.0) return 0;
      double kaufErH1 = fv.vals[5];
      if(InpMinKaufmanErH1 > 0.0 && kaufErH1 < InpMinKaufmanErH1) return 0;

      double atrP = (InpSignalTimeframe == PERIOD_M5) ? (0.55 * fv.m15AtrPips) : fv.m15AtrPips;
      double atrX = (InpSignalTimeframe == PERIOD_M5) ? (0.55 * fv.m15AtrPrice) : fv.m15AtrPrice;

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
      double h1Dist   = fv.vals[0];
      double h1Slope  = fv.vals[1];
      double adxH1    = fv.vals[3] * 50.0;
      double diDiffH1 = fv.vals[4] * 50.0;
      double effAdxMin = (paceMode == QS6_PACE_NORMAL) ? MathMax(InpRegimeAdxMin, 16.0) : InpRegimeAdxMin;
      bool   needDi    = (InpRequireH1DiAlign || paceMode == QS6_PACE_NORMAL);
      bool   allowBuy  = ((!InpActiveRequireTrend) || (fv.ema20M15 >= fv.ema50M15 && h1Slope >= -0.05)) && (!needDi || diDiffH1 >= -1.0);
      bool   allowSell = ((!InpActiveRequireTrend) || (fv.ema20M15 <= fv.ema50M15 && h1Slope <= 0.05)) && (!needDi || diDiffH1 <= 1.0);
      double actRR     = MathMax(1.0, InpActiveTpRR);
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
      if(InpActiveEnablePbA)
      {
         if(allowBuy && ((c0 > hi6 && r[1].close <= hi6) || c0 > fv.bbUpper) && c0 > o0 && bodyR >= 0.35)
         {
            double rawSlP = (c0 - lo6) / pip;
            if(SlWithinCap(rawSlP))
            {
               double slP = ClampSlPips(rawSlP, atrP, fv.rollingMedSpread);
               QS6SignalCandidate sc;
               sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
               sc.signalId = StringFormat("%I64d_ACT_A_BUY", (long)fv.barCloseUtc);
               sc.playbook = "PB_A_SESSION_BREAKOUT"; sc.playbookCode = 0;
               sc.regime = reg; sc.sessionId = fv.sessionId;
               sc.orderType = ORDER_TYPE_BUY; sc.direction = "BUY";
               sc.slPips = slP; sc.tpPips = NormalizeDouble(slP * actRR, 1);
               sc.plannedRR = actRR; sc.priority = 4; sc.reason = "ACTIVE_ORB_UP";
               sc.reasonDetail = StringFormat("Breakout Bullish 6-bar / Bollinger Upper searah tren (Body %.0f%%, ADX H1 %.1f, RSI %.1f)", bodyR * 100.0, adxH1, fv.rsi14M15);
               ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
            }
         }
         else if(allowSell && ((c0 < lo6 && r[1].close >= lo6) || c0 < fv.bbLower) && c0 < o0 && bodyR >= 0.35)
         {
            double rawSlP = (hi6 - c0) / pip;
            if(SlWithinCap(rawSlP))
            {
               double slP = ClampSlPips(rawSlP, atrP, fv.rollingMedSpread);
               QS6SignalCandidate sc;
               sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
               sc.signalId = StringFormat("%I64d_ACT_A_SELL", (long)fv.barCloseUtc);
               sc.playbook = "PB_A_SESSION_BREAKOUT"; sc.playbookCode = 0;
               sc.regime = reg; sc.sessionId = fv.sessionId;
               sc.orderType = ORDER_TYPE_SELL; sc.direction = "SELL";
               sc.slPips = slP; sc.tpPips = NormalizeDouble(slP * actRR, 1);
               sc.plannedRR = actRR; sc.priority = 4; sc.reason = "ACTIVE_ORB_DN";
               sc.reasonDetail = StringFormat("Breakdown Bearish 6-bar / Bollinger Lower searah tren (Body %.0f%%, ADX H1 %.1f, RSI %.1f)", bodyR * 100.0, adxH1, fv.rsi14M15);
               ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
            }
         }
      }

      // Active Playbook B: HTF-Aligned Trend Pullback (PB_B1 M15 EMA20 + PB_B2 M5 EMA20/50)
      if(InpActiveEnablePbB)
      {
         double m5AtrP = (InpSignalTimeframe == PERIOD_M5 && fv.m5AtrPips >= 5.0) ? fv.m5AtrPips : atrP;
         double m5AtrX = m5AtrP * pip;
         bool pbB1Fired = false;
         bool pbB2Fired = false;

         if(allowBuy && adxH1 >= effAdxMin && h1Dist >= InpRegimeH1DistMin && h1Slope >= 0.0 && fv.ema20M15 > fv.ema50M15 &&
            l0 <= fv.ema20M15 + 0.35 * fv.m15AtrPrice && c0 > fv.ema20M15 && c0 > o0 &&
            bodyR >= 0.30 && upW0 <= 0.40 && fv.rsi14M15 >= 38.0 && fv.rsi14M15 <= 68.0)
         {
            double rawSlP = MathMax((c0 - MathMin(lo6, fv.ema50M15)) / pip, 1.05 * m5AtrP);
            if(SlWithinCap(rawSlP))
            {
               double slP = ClampSlPips(rawSlP, m5AtrP, fv.rollingMedSpread);
               QS6SignalCandidate sc;
               sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
               sc.signalId = StringFormat("%I64d_ACT_B_BUY", (long)fv.barCloseUtc);
               sc.playbook = "PB_B_TREND_PULLBACK"; sc.playbookCode = 1;
               sc.regime = reg; sc.sessionId = fv.sessionId;
               sc.orderType = ORDER_TYPE_BUY; sc.direction = "BUY";
               sc.slPips = slP; sc.tpPips = NormalizeDouble(slP * actRR, 1);
               sc.plannedRR = actRR; sc.priority = 3; sc.reason = "ACTIVE_PB_UP";
               sc.reasonDetail = StringFormat("Pullback EMA20 M15 searah tren Bullish H1 (ADX %.1f, Slope %+.2f, Body %.0f%%, RSI %.1f)", adxH1, h1Slope, bodyR * 100.0, fv.rsi14M15);
               ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
               pbB1Fired = true;
            }
         }
         else if(allowSell && adxH1 >= effAdxMin && h1Dist <= -InpRegimeH1DistMin && h1Slope <= 0.0 && fv.ema20M15 < fv.ema50M15 &&
                 h0 >= fv.ema20M15 - 0.35 * fv.m15AtrPrice && c0 < fv.ema20M15 && c0 < o0 &&
                 bodyR >= 0.30 && loW0 <= 0.40 && fv.rsi14M15 >= 32.0 && fv.rsi14M15 <= 62.0)
         {
            double rawSlP = MathMax((MathMax(hi6, fv.ema50M15) - c0) / pip, 1.05 * m5AtrP);
            if(SlWithinCap(rawSlP))
            {
               double slP = ClampSlPips(rawSlP, m5AtrP, fv.rollingMedSpread);
               QS6SignalCandidate sc;
               sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
               sc.signalId = StringFormat("%I64d_ACT_B_SELL", (long)fv.barCloseUtc);
               sc.playbook = "PB_B_TREND_PULLBACK"; sc.playbookCode = 1;
               sc.regime = reg; sc.sessionId = fv.sessionId;
               sc.orderType = ORDER_TYPE_SELL; sc.direction = "SELL";
               sc.slPips = slP; sc.tpPips = NormalizeDouble(slP * actRR, 1);
               sc.plannedRR = actRR; sc.priority = 3; sc.reason = "ACTIVE_PB_DN";
               sc.reasonDetail = StringFormat("Pullback EMA20 M15 searah tren Bearish H1 (ADX %.1f, Slope %+.2f, Body %.0f%%, RSI %.1f)", adxH1, h1Slope, bodyR * 100.0, fv.rsi14M15);
               ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
               pbB1Fired = true;
            }
         }

         if(!pbB1Fired && InpSignalTimeframe == PERIOD_M5)
         {
            if(allowBuy && adxH1 >= effAdxMin && fv.ema20M5 > fv.ema50M5 && fv.ema20M15 > fv.ema50M15 &&
               l0 <= fv.ema20M5 + 0.25 * m5AtrX && c0 > fv.ema20M5 && c0 > o0 &&
               bodyR >= 0.35 && upW0 <= 0.35 && fv.rsi14M15 >= 42.0 && fv.rsi14M15 <= 68.0)
            {
               double rawSlP = MathMax((c0 - MathMin(lo6, fv.ema50M5)) / pip + 0.20 * m5AtrP, 1.15 * m5AtrP);
               if(SlWithinCap(rawSlP))
               {
                  double slP = ClampSlPips(rawSlP, m5AtrP, fv.rollingMedSpread);
                  QS6SignalCandidate sc;
                  sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
                  sc.signalId = StringFormat("%I64d_ACT_B_BUY", (long)fv.barCloseUtc);
                  sc.playbook = "PB_B_TREND_PULLBACK"; sc.playbookCode = 1;
                  sc.regime = reg; sc.sessionId = fv.sessionId;
                  sc.orderType = ORDER_TYPE_BUY; sc.direction = "BUY";
                  sc.slPips = slP; sc.tpPips = NormalizeDouble(slP * actRR, 1);
                  sc.plannedRR = actRR; sc.priority = 2; sc.reason = "ACTIVE_M5PB_UP";
                  sc.reasonDetail = StringFormat("Pullback cepat EMA20 M5 selaras EMA M15 Bullish (ADX %.1f, Body %.0f%%, RSI %.1f)", adxH1, bodyR * 100.0, fv.rsi14M15);
                  ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
                  pbB2Fired = true;
               }
            }
            else if(allowSell && adxH1 >= effAdxMin && fv.ema20M5 < fv.ema50M5 && fv.ema20M15 < fv.ema50M15 &&
                    h0 >= fv.ema20M5 - 0.25 * m5AtrX && c0 < fv.ema20M5 && c0 < o0 &&
                    bodyR >= 0.35 && loW0 <= 0.35 && fv.rsi14M15 >= 32.0 && fv.rsi14M15 <= 58.0)
            {
               double rawSlP = MathMax((MathMax(hi6, fv.ema50M5) - c0) / pip + 0.20 * m5AtrP, 1.15 * m5AtrP);
               if(SlWithinCap(rawSlP))
               {
                  double slP = ClampSlPips(rawSlP, m5AtrP, fv.rollingMedSpread);
                  QS6SignalCandidate sc;
                  sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
                  sc.signalId = StringFormat("%I64d_ACT_B_SELL", (long)fv.barCloseUtc);
                  sc.playbook = "PB_B_TREND_PULLBACK"; sc.playbookCode = 1;
                  sc.regime = reg; sc.sessionId = fv.sessionId;
                  sc.orderType = ORDER_TYPE_SELL; sc.direction = "SELL";
                  sc.slPips = slP; sc.tpPips = NormalizeDouble(slP * actRR, 1);
                  sc.plannedRR = actRR; sc.priority = 2; sc.reason = "ACTIVE_M5PB_DN";
                  sc.reasonDetail = StringFormat("Pullback cepat EMA20 M5 selaras EMA M15 Bearish (ADX %.1f, Body %.0f%%, RSI %.1f)", adxH1, bodyR * 100.0, fv.rsi14M15);
                  ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
                  pbB2Fired = true;
               }
            }
         }

         // PB_B3: TURBO-Only M5 Micro-Pullback Flag Continuation (0 -> +150 USC Offense)
         if(!pbB1Fired && !pbB2Fired && InpEnableTurboImpulsePb && paceMode == QS6_PACE_TURBO && InpSignalTimeframe == PERIOD_M5)
         {
            bool bullStack = (allowBuy && adxH1 >= MathMax(effAdxMin, 15.0) && h1Dist >= InpRegimeH1DistMin &&
                              h1Slope > 0.0 && diDiffH1 > 0.0 && fv.ema20M5 > fv.ema50M5 && fv.ema20M15 > fv.ema50M15);
            bool bearStack = (allowSell && adxH1 >= MathMax(effAdxMin, 15.0) && h1Dist <= -InpRegimeH1DistMin &&
                              h1Slope < 0.0 && diDiffH1 < 0.0 && fv.ema20M5 < fv.ema50M5 && fv.ema20M15 < fv.ema50M15);

            if(bullStack && (r[1].close <= r[1].open || r[1].low <= fv.ema20M5 + 0.65 * m5AtrX) &&
               c0 > r[1].high && c0 > o0 && c0 <= fv.ema20M5 + 1.35 * m5AtrX &&
               bodyR >= 0.45 && upW0 <= 0.30 && fv.rsi14M15 >= 46.0 && fv.rsi14M15 <= 68.0)
            {
               double microLo = MathMin(l0, MathMin(r[1].low, r[2].low));
               double rawSlP  = MathMax((c0 - microLo) / pip + 0.20 * m5AtrP, 1.10 * m5AtrP);
               if(SlWithinCap(rawSlP))
               {
                  double slP = ClampSlPips(rawSlP, m5AtrP, fv.rollingMedSpread);
                  QS6SignalCandidate sc;
                  sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
                  sc.signalId = StringFormat("%I64d_ACT_B_BUY", (long)fv.barCloseUtc);
                  sc.playbook = "PB_B_TREND_PULLBACK"; sc.playbookCode = 1;
                  sc.regime = reg; sc.sessionId = fv.sessionId;
                  sc.orderType = ORDER_TYPE_BUY; sc.direction = "BUY";
                  sc.slPips = slP; sc.tpPips = NormalizeDouble(slP * actRR, 1);
                  sc.plannedRR = actRR; sc.priority = 2; sc.reason = "TURBO_CONT_UP";
                  sc.reasonDetail = StringFormat("Turbo Flag Continuation M5 Bullish (ADX %.1f, Body %.0f%%, RSI %.1f)", adxH1, bodyR * 100.0, fv.rsi14M15);
                  ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
               }
            }
            else if(bearStack && (r[1].close >= r[1].open || r[1].high >= fv.ema20M5 - 0.65 * m5AtrX) &&
                    c0 < r[1].low && c0 < o0 && c0 >= fv.ema20M5 - 1.35 * m5AtrX &&
                    bodyR >= 0.45 && loW0 <= 0.30 && fv.rsi14M15 >= 32.0 && fv.rsi14M15 <= 54.0)
            {
               double microHi = MathMax(h0, MathMax(r[1].high, r[2].high));
               double rawSlP  = MathMax((microHi - c0) / pip + 0.20 * m5AtrP, 1.10 * m5AtrP);
               if(SlWithinCap(rawSlP))
               {
                  double slP = ClampSlPips(rawSlP, m5AtrP, fv.rollingMedSpread);
                  QS6SignalCandidate sc;
                  sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
                  sc.signalId = StringFormat("%I64d_ACT_B_SELL", (long)fv.barCloseUtc);
                  sc.playbook = "PB_B_TREND_PULLBACK"; sc.playbookCode = 1;
                  sc.regime = reg; sc.sessionId = fv.sessionId;
                  sc.orderType = ORDER_TYPE_SELL; sc.direction = "SELL";
                  sc.slPips = slP; sc.tpPips = NormalizeDouble(slP * actRR, 1);
                  sc.plannedRR = actRR; sc.priority = 2; sc.reason = "TURBO_CONT_DN";
                  sc.reasonDetail = StringFormat("Turbo Flag Continuation M5 Bearish (ADX %.1f, Body %.0f%%, RSI %.1f)", adxH1, bodyR * 100.0, fv.rsi14M15);
                  ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
               }
            }
         }
      }

      // Active Playbook C: M15 3-Hour Institutional Swing Liquidity Sweep + Rejection Wick
      if(InpActiveEnablePbC && reg != REGIME_TREND_HIGH_VOL)
      {
         double m5AtrP = (InpSignalTimeframe == PERIOD_M5 && fv.m5AtrPips >= 5.0) ? fv.m5AtrPips : atrP;
         double m5AtrX = m5AtrP * pip;
         if(h1Dist > -0.60 && l0 < fv.swingLow12 - 0.05 * m5AtrX && c0 > fv.swingLow12 &&
            (c0 > o0 || loW0 >= 0.45) && loW0 >= 0.35 && upW0 <= 0.30)
         {
            double rawSlP = MathMax((c0 - l0) / pip + 0.25 * m5AtrP, 1.20 * m5AtrP);
            if(SlWithinCap(rawSlP))
            {
               double slP = ClampSlPips(rawSlP, m5AtrP, fv.rollingMedSpread);
               QS6SignalCandidate sc;
               sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
               sc.signalId = StringFormat("%I64d_ACT_C_BUY", (long)fv.barCloseUtc);
               sc.playbook = "PB_C_LIQ_SWEEP_REVERSION"; sc.playbookCode = 2;
               sc.regime = reg; sc.sessionId = fv.sessionId;
               sc.orderType = ORDER_TYPE_BUY; sc.direction = "BUY";
               sc.slPips = slP; sc.tpPips = NormalizeDouble(slP * actRR, 1);
               sc.plannedRR = actRR; sc.priority = 2; sc.reason = "LIQ_SWEEP_BUY";
               sc.reasonDetail = StringFormat("Liquidity Sweep Swing Low 3H + Rejection Wick %.0f%% (RSI %.1f)", loW0 * 100.0, fv.rsi14M15);
               ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
            }
         }
         else if(h1Dist < 0.60 && h0 > fv.swingHigh12 + 0.05 * m5AtrX && c0 < fv.swingHigh12 &&
                 (c0 < o0 || upW0 >= 0.45) && upW0 >= 0.35 && loW0 <= 0.30)
         {
            double rawSlP = MathMax((h0 - c0) / pip + 0.25 * m5AtrP, 1.20 * m5AtrP);
            if(SlWithinCap(rawSlP))
            {
               double slP = ClampSlPips(rawSlP, m5AtrP, fv.rollingMedSpread);
               QS6SignalCandidate sc;
               sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
               sc.signalId = StringFormat("%I64d_ACT_C_SELL", (long)fv.barCloseUtc);
               sc.playbook = "PB_C_LIQ_SWEEP_REVERSION"; sc.playbookCode = 2;
               sc.regime = reg; sc.sessionId = fv.sessionId;
               sc.orderType = ORDER_TYPE_SELL; sc.direction = "SELL";
               sc.slPips = slP; sc.tpPips = NormalizeDouble(slP * actRR, 1);
               sc.plannedRR = actRR; sc.priority = 2; sc.reason = "LIQ_SWEEP_SELL";
               sc.reasonDetail = StringFormat("Liquidity Sweep Swing High 3H + Rejection Wick %.0f%% (RSI %.1f)", upW0 * 100.0, fv.rsi14M15);
               ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
            }
         }
      }

      // Active Playbook D: Momentum Impulse (Distinct playbook label, ONNX code 0)
      if(InpActiveEnablePbD && rng0 >= 0.25 * atrX && bodyR >= 0.50)
      {
         if(allowBuy && c0 > r[1].high && c0 > o0)
         {
            double rawSlP = 0.85 * atrP;
            if(SlWithinCap(rawSlP))
            {
               double slP = ClampSlPips(rawSlP, atrP, fv.rollingMedSpread);
               QS6SignalCandidate sc;
               sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
               sc.signalId = StringFormat("%I64d_ACT_D_BUY", (long)fv.barCloseUtc);
               sc.playbook = "PB_D_MOMENTUM_IMPULSE"; sc.playbookCode = 0;
               sc.regime = reg; sc.sessionId = fv.sessionId;
               sc.orderType = ORDER_TYPE_BUY; sc.direction = "BUY";
               sc.slPips = slP; sc.tpPips = NormalizeDouble(slP * actRR, 1);
               sc.plannedRR = actRR; sc.priority = 3; sc.reason = "MOMENTUM_IMPULSE_UP";
               sc.reasonDetail = StringFormat("Momentum Impulse Bullish tembus high sebelumnya (Body %.0f%%, ADX %.1f)", bodyR * 100.0, adxH1);
               ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
            }
         }
         else if(allowSell && c0 < r[1].low && c0 < o0)
         {
            double rawSlP = 0.85 * atrP;
            if(SlWithinCap(rawSlP))
            {
               double slP = ClampSlPips(rawSlP, atrP, fv.rollingMedSpread);
               QS6SignalCandidate sc;
               sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
               sc.signalId = StringFormat("%I64d_ACT_D_SELL", (long)fv.barCloseUtc);
               sc.playbook = "PB_D_MOMENTUM_IMPULSE"; sc.playbookCode = 0;
               sc.regime = reg; sc.sessionId = fv.sessionId;
               sc.orderType = ORDER_TYPE_SELL; sc.direction = "SELL";
               sc.slPips = slP; sc.tpPips = NormalizeDouble(slP * actRR, 1);
               sc.plannedRR = actRR; sc.priority = 3; sc.reason = "MOMENTUM_IMPULSE_DN";
               sc.reasonDetail = StringFormat("Momentum Impulse Bearish tembus low sebelumnya (Body %.0f%%, ADX %.1f)", bodyR * 100.0, adxH1);
               ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
            }
         }
      }

      // Active Playbook E: Range / Asia BB + Extreme RSI Mean Reversion (ONNX code 2)
      if(InpActiveEnablePbE && (reg == REGIME_RANGE_LOW_VOL || (fv.sessionId == SESS_ASIA && reg != REGIME_TREND_HIGH_VOL)) && MathAbs(h1Dist) <= 0.65)
      {
         double rrE = MathMax(1.2, actRR - 0.2);
         if(l0 <= fv.bbLower && c0 > fv.bbLower && fv.rsi14M15 <= 34.0 && c0 > o0 && bodyR >= 0.30 && upW0 <= 0.35)
         {
            double rawSlP = 1.10 * atrP;
            if(SlWithinCap(rawSlP))
            {
               double slP = ClampSlPips(rawSlP, atrP, fv.rollingMedSpread);
               QS6SignalCandidate sc;
               sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
               sc.signalId = StringFormat("%I64d_ACT_E_BUY", (long)fv.barCloseUtc);
               sc.playbook = "PB_E_MEAN_REVERSION"; sc.playbookCode = 2;
               sc.regime = reg; sc.sessionId = fv.sessionId;
               sc.orderType = ORDER_TYPE_BUY; sc.direction = "BUY";
               sc.slPips = slP; sc.tpPips = NormalizeDouble(slP * rrE, 1);
               sc.plannedRR = rrE; sc.priority = 2; sc.reason = "MEAN_REV_BUY";
               sc.reasonDetail = StringFormat("Mean Reversion Oversold di Bollinger Lower (RSI %.1f <= 34, Body %.0f%%)", fv.rsi14M15, bodyR * 100.0);
               ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
            }
         }
         else if(h0 >= fv.bbUpper && c0 < fv.bbUpper && fv.rsi14M15 >= 66.0 && c0 < o0 && bodyR >= 0.30 && loW0 <= 0.35)
         {
            double rawSlP = 1.10 * atrP;
            if(SlWithinCap(rawSlP))
            {
               double slP = ClampSlPips(rawSlP, atrP, fv.rollingMedSpread);
               QS6SignalCandidate sc;
               sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
               sc.signalId = StringFormat("%I64d_ACT_E_SELL", (long)fv.barCloseUtc);
               sc.playbook = "PB_E_MEAN_REVERSION"; sc.playbookCode = 2;
               sc.regime = reg; sc.sessionId = fv.sessionId;
               sc.orderType = ORDER_TYPE_SELL; sc.direction = "SELL";
               sc.slPips = slP; sc.tpPips = NormalizeDouble(slP * rrE, 1);
               sc.plannedRR = rrE; sc.priority = 2; sc.reason = "MEAN_REV_SELL";
               sc.reasonDetail = StringFormat("Mean Reversion Overbought di Bollinger Upper (RSI %.1f >= 66, Body %.0f%%)", fv.rsi14M15, bodyR * 100.0);
               ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
            }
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

   int EvaluateCandidates(CMarketDataEngine &md, const QS6FeatureVector &fv, const ENUM_QS6_REGIME reg,
                          QS6SignalCandidate &outCands[], const ENUM_QS6_PACE_MODE paceMode = QS6_PACE_TURBO)
   {
      ArrayResize(outCands, 0);
      if(!fv.valid || reg == REGIME_CHAOTIC_EVENT || paceMode == QS6_PACE_TARGET_LOCKED)
         return 0;

      if((!InpAllowAsiaSession && fv.sessionId == SESS_ASIA) ||
         fv.sessionId == SESS_ROLLOVER_DEAD ||
         fv.sessionId == SESS_FRIDAY_CUTOFF ||
         fv.sessionId == SESS_WEEKEND)
         return 0;

      if(InpEnableActiveMode)
         return EvaluateActiveMode(md, fv, reg, paceMode, outCands);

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
                  sc.reasonDetail = StringFormat("Breakout Range Asia ke atas searah H1 Bullish (Body %.0f%%, Slope %+.2f)", bodyR * 100.0, h1Slope);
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
                  sc.reasonDetail = StringFormat("Breakdown Range Asia ke bawah searah H1 Bearish (Body %.0f%%, Slope %+.2f)", bodyR * 100.0, h1Slope);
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
               sc.reasonDetail = StringFormat("Bollinger Squeeze Expansion Bullish searah tren H1 (Body %.0f%%, Slope %+.2f)", bodyR * 100.0, h1Slope);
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
               sc.reasonDetail = StringFormat("Bollinger Squeeze Expansion Bearish searah tren H1 (Body %.0f%%, Slope %+.2f)", bodyR * 100.0, h1Slope);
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
               sc.reasonDetail = StringFormat("Structured Trend Pullback EMA20 M15 Bullish (H1Dist %+.2f, Slope %+.2f, RSI %.1f)", h1Dist, h1Slope, fv.rsi14M15);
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
               sc.reasonDetail = StringFormat("Structured Trend Pullback EMA20 M15 Bearish (H1Dist %+.2f, Slope %+.2f, RSI %.1f)", h1Dist, h1Slope, fv.rsi14M15);
               ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
            }
         }
      }
      return cnt;
   }

   void DiagnoseNoSignal(CMarketDataEngine &md, const QS6FeatureVector &fv, const ENUM_QS6_REGIME reg,
                         const ENUM_QS6_PACE_MODE paceMode, string &stateOut, string &codeOut,
                         string &headlineOut, string &detailOut,
                         string &sessGateOut, string &regGateOut, string &setupGateOut) const
   {
      if(!fv.valid)
      {
         stateOut     = "WAIT_DATA";
         codeOut      = "WAIT_BAR_DATA";
         headlineOut  = "Menunggu sinkronisasi data candle & indikator multi-timeframe";
         detailOut    = "Buffer candle M5/M15/H1 sedang disiapkan oleh terminal MT5.";
         sessGateOut  = "WAIT: Menunggu data waktu sesi";
         regGateOut   = "WAIT: Menunggu kalkulasi ATR & Spread";
         setupGateOut = "WAIT: Menunggu penutupan candle sinyal";
         return;
      }

      // 1. Session check
      if(fv.sessionId == SESS_WEEKEND)
      {
         stateOut     = "WAIT_SESSION";
         codeOut      = "SESSION_WEEKEND";
         headlineOut  = "Pasar Akhir Pekan Tutup - Menunggu Pembukaan Senin";
         detailOut    = "Perdagangan XAUUSD tutup pada akhir pekan. EA akan otomatis memindai setup saat sesi pasar aktif kembali.";
         sessGateOut  = "WAIT: Pasar tutup (Weekend)";
         regGateOut   = "STANDBY: Menunggu pasar buka";
         setupGateOut = "STANDBY: Tidak memindai setup di akhir pekan";
         return;
      }
      if(fv.sessionId == SESS_FRIDAY_CUTOFF)
      {
         stateOut     = "WAIT_SESSION";
         codeOut      = "SESSION_FRIDAY_CUTOFF";
         headlineOut  = "Friday Cutoff Aktif - Menahan Entry Baru Jelang Tutup Pekan";
         detailOut    = "Entry baru dihentikan pada jam penutupan Jumat malam untuk menghindari gap akhir pekan dan pelebaran spread.";
         sessGateOut  = "WAIT: Friday Cutoff (>= 18:30 UTC)";
         regGateOut   = "STANDBY: Proteksi akhir pekan";
         setupGateOut = "STANDBY: Menunggu sesi pekan depan";
         return;
      }
      if(fv.sessionId == SESS_ROLLOVER_DEAD || fv.isRollover)
      {
         stateOut     = "WAIT_SESSION";
         codeOut      = "SESSION_ROLLOVER";
         headlineOut  = "Jam Rollover Harian - Menahan Entry Saat Likuiditas Tipis";
         detailOut    = StringFormat("Zona pergantian hari server (Spread saat ini %.1f pips). EA menunggu spread & likuiditas kembali normal.", fv.spreadPips);
         sessGateOut  = "WAIT: Rollover Dead Zone (04:00-07:00 WIB)";
         regGateOut   = StringFormat("WAIT: Spread %.1fp di zona rollover", fv.spreadPips);
         setupGateOut = "STANDBY: Menunggu keluar zona rollover";
         return;
      }
      if(!InpAllowAsiaSession && fv.sessionId == SESS_ASIA)
      {
         stateOut     = "WAIT_SESSION";
         codeOut      = "SESSION_ASIA_OFF";
         headlineOut  = "Belum Entry: Filter Sesi Asia Aktif - Menunggu Sesi London (14:00 WIB)";
         detailOut    = StringFormat("Sesi Asia (07:00-14:00 WIB) dinonaktifkan agar tidak terjebak sideways/false breakout. Pasar saat ini: Spread %.1fp, ADX H1 %.1f, RSI %.1f. Eksekusi aktif mulai London Open pukul 14:00 WIB.", fv.spreadPips, fv.vals[3] * 50.0, fv.rsi14M15);
         sessGateOut  = "WAIT: Sesi Asia dinonaktifkan (aktif mulai 14:00 WIB)";
         regGateOut   = StringFormat("PASS: Spread %.1fp | ATR M15 %.1fp", fv.spreadPips, fv.m15AtrPips);
         setupGateOut = "STANDBY: Menunggu jendela London / New York";
         return;
      }

      sessGateOut = "PASS: Sesi perdagangan aktif";

      // 2. Regime / Spread / News check
      double spLimit  = MathMax(InpMaxSpreadPips, fv.rollingMedSpread * InpMaxSpreadMedianMult);
      double atrRatio = fv.vals[19];
      if(reg == REGIME_CHAOTIC_EVENT)
      {
         stateOut = "WAIT_REGIME";
         if(fv.isNewsShield)
         {
            codeOut     = "NEWS_SHIELD_ACTIVE";
            headlineOut = "Belum Entry: News Shield Aktif (Berita High-Impact USD)";
            detailOut   = StringFormat("EA menahan entry %d menit sebelum s/d %d menit sesudah rilis berita berdampak tinggi USD demi menghindari lonjakan slippage.", InpNewsBeforeMin, InpNewsAfterMin);
            regGateOut  = "BLOCK: News Shield High-Impact USD aktif";
         }
         else if(fv.spreadPips > spLimit)
         {
            codeOut     = "SPREAD_TOO_WIDE";
            headlineOut = StringFormat("Belum Entry: Spread Melebar (%.1f pips > batas %.1f pips)", fv.spreadPips, spLimit);
            detailOut   = StringFormat("Spread live %.2f pips melampaui batas aman %.2f pips (median sesi %.2f pips). Menunggu spread merapat.", fv.spreadPips, spLimit, fv.rollingMedSpread);
            regGateOut  = StringFormat("BLOCK: Spread %.1fp > %.1fp", fv.spreadPips, spLimit);
         }
         else if(atrRatio > InpChaoticAtrMax)
         {
            codeOut     = "VOLATILITY_CHAOTIC_HIGH";
            headlineOut = StringFormat("Belum Entry: Volatilitas Ekstrem / Chaotic (ATR Ratio %.2fx)", atrRatio);
            detailOut   = StringFormat("Rasio ATR M15 %.2fx melebihi batas aman %.2fx (pergerakan terlalu liar). Menunggu volatilitas stabil.", atrRatio, InpChaoticAtrMax);
            regGateOut  = StringFormat("BLOCK: ATR Ratio %.2fx > %.2fx", atrRatio, InpChaoticAtrMax);
         }
         else
         {
            codeOut     = "VOLATILITY_DEAD_LOW";
            headlineOut = StringFormat("Belum Entry: Volatilitas Terlalu Sepi (ATR Ratio %.2fx)", atrRatio);
            detailOut   = StringFormat("Rasio ATR M15 %.2fx di bawah minimum %.2fx. Menunggu dorongan volume pasar.", atrRatio, InpChaoticAtrMin);
            regGateOut  = StringFormat("BLOCK: ATR Ratio %.2fx < %.2fx", atrRatio, InpChaoticAtrMin);
         }
         setupGateOut = "STANDBY: Menunggu Regime pasar kondusif";
         return;
      }

      regGateOut = StringFormat("PASS: Spread %.1fp <= %.1fp | Vol %.2fx | News Aman", fv.spreadPips, spLimit, atrRatio);

      // 3. Detailed Strategy Setup check (Active Mode Primary Engine)
      stateOut = "WAIT_SETUP";
      double adxH1    = fv.vals[3] * 50.0;
      double diDiffH1 = fv.vals[4] * 50.0;
      double h1Dist   = fv.vals[0];
      double h1Slope  = fv.vals[1];
      double effAdxMin = (paceMode == QS6_PACE_NORMAL) ? MathMax(InpRegimeAdxMin, 16.0) : InpRegimeAdxMin;
      bool   needDi    = (InpRequireH1DiAlign || paceMode == QS6_PACE_NORMAL);
      double pip       = md.PipSize();

      if(fv.m15AtrPips < 8.0)
      {
         codeOut      = "ATR_TOO_SMALL";
         headlineOut  = StringFormat("Belum Entry: Range ATR M15 Terlalu Sempit (%.1f pips < 8.0 pips)", fv.m15AtrPips);
         detailOut    = "Ruang gerak harga terlalu kecil untuk menempatkan SL/TP struktural yang sehat.";
         setupGateOut = StringFormat("WAIT: ATR M15 %.1fp < 8.0p", fv.m15AtrPips);
         return;
      }

      if(adxH1 < effAdxMin)
      {
         codeOut      = "WAIT_ADX_TREND";
         headlineOut  = StringFormat("Belum Entry: Kekuatan Tren H1 Masih Lemah (ADX %.1f < %.1f)", adxH1, effAdxMin);
         detailOut    = StringFormat("Playbook Trend Pullback mewajibkan ADX H1 minimal %.1f (saat ini %.1f) agar tidak entry di pasar sideways.", effAdxMin, adxH1);
         setupGateOut = StringFormat("WAIT: ADX H1 %.1f < %.1f (tren lemah)", adxH1, effAdxMin);
         return;
      }

      bool m15Bull = (fv.ema20M15 > fv.ema50M15);
      bool m15Bear = (fv.ema20M15 < fv.ema50M15);
      bool allowBuy  = ((!InpActiveRequireTrend) || (fv.ema20M15 >= fv.ema50M15 && h1Slope >= -0.05)) && (!needDi || diDiffH1 >= -1.0);
      bool allowSell = ((!InpActiveRequireTrend) || (fv.ema20M15 <= fv.ema50M15 && h1Slope <= 0.05)) && (!needDi || diDiffH1 <= 1.0);

      bool bullTrendReady = (allowBuy && ((h1Dist >= InpRegimeH1DistMin && h1Slope >= 0.0 && m15Bull) ||
                             (InpSignalTimeframe == PERIOD_M5 && fv.ema20M5 > fv.ema50M5 && m15Bull)));
      bool bearTrendReady = (allowSell && ((h1Dist <= -InpRegimeH1DistMin && h1Slope <= 0.0 && m15Bear) ||
                             (InpSignalTimeframe == PERIOD_M5 && fv.ema20M5 < fv.ema50M5 && m15Bear)));

      if(!bullTrendReady && !bearTrendReady)
      {
         codeOut      = "TREND_ALIGNMENT_CONFLICT";
         headlineOut  = "Belum Entry: Arah Tren H1, M15, dan M5 Belum Selaras (Filter Anti-Lawan Arah)";
         detailOut    = StringFormat(" Struktur saat ini berlawanan arah: H1 Dist %+.2f ATR, H1 Slope %+.2f, EMA20/50 M15 %s, EMA20/50 M5 %s (ADX %.1f). Menunggu keselarasan tren multi-timeframe.",
                                     h1Dist, h1Slope, (m15Bull ? "BULL" : "BEAR"), (fv.ema20M5 >= fv.ema50M5 ? "BULL" : "BEAR"), adxH1);
         setupGateOut = StringFormat("WAIT: Konflik arah H1 (%+.2f / Slope %+.2f) vs EMA M15/M5", h1Dist, h1Slope);
         return;
      }

      MqlRates r[];
      ArraySetAsSeries(r, true);
      if(CopyRates(md.SymbolName(), InpSignalTimeframe, 1, 3, r) < 2)
      {
         codeOut      = "WAIT_CANDLE_RATES";
         headlineOut  = "Menunggu penutupan candle sinyal berikutnya";
         detailOut    = "Data OHLC timeframe sinyal sedang diperbarui.";
         setupGateOut = "WAIT: Sinkronisasi candle M5";
         return;
      }

      double c0 = r[0].close, o0 = r[0].open, h0 = r[0].high, l0 = r[0].low;
      double rng0  = MathMax(1e-6, h0 - l0);
      double bodyR = MathAbs(c0 - o0) / rng0;
      double upW0  = (h0 - MathMax(o0, c0)) / rng0;
      double loW0  = (MathMin(o0, c0) - l0) / rng0;
      double m5AtrX = ((InpSignalTimeframe == PERIOD_M5 && fv.m5AtrPips >= 5.0) ? fv.m5AtrPips : (0.55 * fv.m15AtrPips)) * pip;

      if(bullTrendReady)
      {
         bool inZoneM15 = (h1Dist >= InpRegimeH1DistMin && h1Slope >= 0.0 && l0 <= fv.ema20M15 + 0.35 * fv.m15AtrPrice);
         bool inZoneM5  = (InpSignalTimeframe == PERIOD_M5 && fv.ema20M5 > fv.ema50M5 && l0 <= fv.ema20M5 + 0.25 * m5AtrX);
         if(!inZoneM15 && !inZoneM5)
         {
            double refEma = (fv.ema20M5 > fv.ema50M5) ? fv.ema20M5 : fv.ema20M15;
            double distP  = MathMax(0.0, (l0 - refEma) / pip);
            codeOut      = "WAIT_PULLBACK_BUY_ZONE";
            headlineOut  = StringFormat("Belum Entry: Tren BULLISH Valid - Menunggu Harga Pullback Turun ke Zona EMA20 (%.1f pips lagi)", distP);
            detailOut    = StringFormat("Tren Bullish selaras (ADX H1 %.1f, Slope %+.2f), tetapi harga penutupan %.2f masih berada di atas zona beli EMA20 (M5 %.2f / M15 %.2f). EA tidak mengejar pucuk.",
                                        adxH1, h1Slope, c0, fv.ema20M5, fv.ema20M15);
            setupGateOut = StringFormat("WAIT: Tren BULL siap, tunggu koreksi ke EMA20 (jarak %.1fp)", distP);
            return;
         }
         if(fv.rsi14M15 < 38.0 || fv.rsi14M15 > 68.0)
         {
            codeOut      = "WAIT_RSI_BUY_RANGE";
            headlineOut  = StringFormat("Belum Entry: Harga di Zona Beli EMA20, Namun RSI M15 (%.1f) di Luar Batas Ideal (38-68)", fv.rsi14M15);
            detailOut    = StringFormat("Harga sudah menyentuh zona EMA20 Bullish, tetapi RSI M15 %.1f menunjukkan kondisi %s sehingga entry BUY ditahan.",
                                        fv.rsi14M15, (fv.rsi14M15 > 68.0 ? "overbought (rawan pucuk)" : "pelemahan ekstrem"));
            setupGateOut = StringFormat("WAIT: RSI M15 %.1f di luar rentang BUY 38-68", fv.rsi14M15);
            return;
         }
         codeOut      = "WAIT_BULL_CANDLE_CONFIRM";
         headlineOut  = "Belum Entry: Harga di Zona Beli EMA20 - Menunggu Candle M5 Tutup Bullish Tegas (Rejection)";
         detailOut    = StringFormat("Harga sudah di area pullback EMA20 (%.2f), tetapi candle M5 terakhir belum memenuhi syarat pantulan (Close %.2f vs Open %.2f, Body %.0f%% min 30%%, Upper Wick %.0f%% maks 40%%).",
                                     fv.ema20M5, c0, o0, bodyR * 100.0, upW0 * 100.0);
         setupGateOut = StringFormat("WAIT: Zona EMA20 tercapai, tunggu candle bullish tegas (Body %.0f%%)", bodyR * 100.0);
         return;
      }

      // Bearish trend ready branch
      bool inZoneM15S = (h1Dist <= -InpRegimeH1DistMin && h1Slope <= 0.0 && h0 >= fv.ema20M15 - 0.35 * fv.m15AtrPrice);
      bool inZoneM5S  = (InpSignalTimeframe == PERIOD_M5 && fv.ema20M5 < fv.ema50M5 && h0 >= fv.ema20M5 - 0.25 * m5AtrX);
      if(!inZoneM15S && !inZoneM5S)
      {
         double refEmaS = (fv.ema20M5 < fv.ema50M5) ? fv.ema20M5 : fv.ema20M15;
         double distPS  = MathMax(0.0, (refEmaS - h0) / pip);
         codeOut      = "WAIT_PULLBACK_SELL_ZONE";
         headlineOut  = StringFormat("Belum Entry: Tren BEARISH Valid - Menunggu Harga Pullback Naik ke Zona EMA20 (%.1f pips lagi)", distPS);
         detailOut    = StringFormat("Tren Bearish selaras (ADX H1 %.1f, Slope %+.2f), tetapi harga %.2f masih berada di bawah zona jual EMA20 (M5 %.2f / M15 %.2f). EA tidak sell di dasar lembah.",
                                     adxH1, h1Slope, c0, fv.ema20M5, fv.ema20M15);
         setupGateOut = StringFormat("WAIT: Tren BEAR siap, tunggu pullback ke EMA20 (jarak %.1fp)", distPS);
         return;
      }
      if(fv.rsi14M15 < 32.0 || fv.rsi14M15 > 62.0)
      {
         codeOut      = "WAIT_RSI_SELL_RANGE";
         headlineOut  = StringFormat("Belum Entry: Harga di Zona Jual EMA20, Namun RSI M15 (%.1f) di Luar Batas Ideal (32-62)", fv.rsi14M15);
         detailOut    = StringFormat("Harga sudah menyentuh zona EMA20 Bearish, tetapi RSI M15 %.1f menunjukkan kondisi %s sehingga entry SELL ditahan.",
                                     fv.rsi14M15, (fv.rsi14M15 < 32.0 ? "oversold (rawan pantul)" : "tekanan beli tinggi"));
         setupGateOut = StringFormat("WAIT: RSI M15 %.1f di luar rentang SELL 32-62", fv.rsi14M15);
         return;
      }
      codeOut      = "WAIT_BEAR_CANDLE_CONFIRM";
      headlineOut  = "Belum Entry: Harga di Zona Jual EMA20 - Menunggu Candle M5 Tutup Bearish Tegas (Rejection)";
      detailOut    = StringFormat("Harga sudah di area pullback EMA20 (%.2f), tetapi candle M5 terakhir belum memenuhi syarat penolakan turun (Close %.2f vs Open %.2f, Body %.0f%% min 30%%, Lower Wick %.0f%% maks 40%%).",
                                  fv.ema20M5, c0, o0, bodyR * 100.0, loW0 * 100.0);
      setupGateOut = StringFormat("WAIT: Zona EMA20 tercapai, tunggu candle bearish tegas (Body %.0f%%)", bodyR * 100.0);
   }
};

#endif
