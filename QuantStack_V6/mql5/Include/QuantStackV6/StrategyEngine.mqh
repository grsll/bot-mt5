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
   long   m_lastPbABuyDay;
   long   m_lastPbASellDay;
   double m_ovMinSlPips;
   double m_ovMaxSlPips;
   double m_ovTp2R;

   double EffMinSlPips() const { return (m_ovMinSlPips > 0.0) ? m_ovMinSlPips : InpMinSlPips; }
   double EffMaxSlPips() const { return (m_ovMaxSlPips > 0.0) ? m_ovMaxSlPips : InpMaxSlPips; }
   double EffTp2R()      const { return (m_ovTp2R >= 0.30)    ? m_ovTp2R      : InpActiveTpRR; }

   double ClampSlPips(const double rawSlPips, const double atrPips, const double medSpreadPips) const
   {
      double minSl = EffMinSlPips();
      double maxSl = EffMaxSlPips();
      double atrMultFloor = InpEnableActiveMode ? 0.65 : 1.15;
      double atrMultCeil  = InpEnableActiveMode ? 1.80 : 2.20;
      double floorP = MathMax(minSl, MathMax(medSpreadPips * 6.0, atrMultFloor * atrPips));
      double ceilP  = MathMax(floorP, atrMultCeil * atrPips);
      if(maxSl > 0.0)
         ceilP = MathMax(floorP, MathMin(ceilP, maxSl));
      return NormalizeDouble(MathMax(floorP, MathMin(ceilP, rawSlPips)), 1);
   }

   double ClampScalpSlPips(const double rawSlPips, const double localAtrPips, const double medSpreadPips) const
   {
      double minSl = EffMinSlPips();
      double maxSl = EffMaxSlPips();
      double floorP = MathMax(minSl, MathMax(medSpreadPips * 5.0, 0.85 * localAtrPips));
      double ceilP  = MathMax(floorP, 2.20 * MathMax(localAtrPips, minSl));
      if(maxSl > 0.0)
         ceilP = MathMax(floorP, MathMin(ceilP, maxSl));
      return NormalizeDouble(MathMax(floorP, MathMin(ceilP, rawSlPips)), 1);
   }

   bool SlWithinCap(const double rawSlPips) const
   {
      double maxSl = EffMaxSlPips();
      return (maxSl <= 0.0 || rawSlPips <= maxSl * 1.60);
   }

   void AddCandidate(QS6SignalCandidate &outCands[], int &cnt, const QS6FeatureVector &fv,
                     const ENUM_QS6_REGIME reg, const string sigTag, const string pbName,
                     const int pbCode, const ENUM_ORDER_TYPE otype, const double slP,
                     const double rr, const int prio, const string reason, const string detail) const
   {
      QS6SignalCandidate sc;
      sc.valid = true;
      sc.decisionUtc = fv.barCloseUtc;
      sc.signalId = StringFormat("%I64d_%s", (long)fv.barCloseUtc, sigTag);
      sc.playbook = pbName;
      sc.playbookCode = pbCode;
      sc.regime = reg;
      sc.sessionId = fv.sessionId;
      sc.orderType = otype;
      sc.direction = (otype == ORDER_TYPE_BUY) ? "BUY" : "SELL";
      sc.slPips = slP;
      sc.tpPips = NormalizeDouble(slP * rr, 1);
      sc.plannedRR = rr;
      sc.priority = prio;
      sc.reason = reason;
      sc.reasonDetail = detail;
      ArrayResize(outCands, cnt + 1);
      outCands[cnt++] = sc;
   }

   int EvaluateActiveMode(CMarketDataEngine &md, const QS6FeatureVector &fv, const ENUM_QS6_REGIME reg,
                          const ENUM_QS6_PACE_MODE paceMode, const QS6RuntimeConfig &rtCfg,
                          QS6SignalCandidate &outCands[], const bool fastScanM1 = false) const
   {
      ArrayResize(outCands, 0);
      if(fv.m15AtrPips < 8.0) return 0;
      double kaufErH1 = fv.vals[5];
      if(!InpErFilterTrendOnly && InpMinKaufmanErH1 > 0.0 && kaufErH1 < InpMinKaufmanErH1) return 0;
      bool trendErOk = (InpMinKaufmanErH1 <= 0.0 || kaufErH1 >= InpMinKaufmanErH1);
      bool mrErOk    = (!InpErFilterTrendOnly || kaufErH1 <= 0.22);

      double atrP = (InpSignalTimeframe == PERIOD_M1) ? MathMax(3.5, fv.m1AtrPips)
                  : (InpSignalTimeframe == PERIOD_M5) ? MathMax(5.0, fv.m5AtrPips)
                  : fv.m15AtrPips;
      double atrX = atrP * md.PipSize();

      MqlRates r[];
      ArraySetAsSeries(r, true);
      int barShift = fastScanM1 ? 0 : 1;
      if(CopyRates(md.SymbolName(), InpSignalTimeframe, barShift, 28, r) < 25)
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
      bool   btcHighWrStrict = IsBtcHighWrStrict(rtCfg);
      bool   isStrictGear= (paceMode == QS6_PACE_NORMAL || (paceMode == QS6_PACE_TARGET_LOCKED && InpSwitchHighWrAtDailyMax) || btcHighWrStrict);
      double effAdxMin   = isStrictGear ? MathMax(InpRegimeAdxMin, 16.0) : InpRegimeAdxMin;
      bool   isTurbo     = (paceMode == QS6_PACE_TURBO && rtCfg.turboTrendRelax && !btcHighWrStrict);
      double slopeTol    = isTurbo ? InpPureEaSlopeTol : 0.05;
      bool   needDi      = (InpRequireH1DiAlign || isStrictGear);
      bool   m15Bull     = (fv.ema20M15 > fv.ema50M15);
      bool   m15Bear     = (fv.ema20M15 < fv.ema50M15);
      bool   m5Bull      = (fv.ema20M5 > fv.ema50M5);
      bool   m5Bear      = (fv.ema20M5 < fv.ema50M5);
      bool   h1BullTurbo = (adxH1 >= 15.0 && h1Dist >= 0.35 && h1Slope >= -slopeTol);
      bool   h1BearTurbo = (adxH1 >= 15.0 && h1Dist <= -0.35 && h1Slope <=  slopeTol);
      bool   trendOkBuy  = (fv.ema20M15 >= fv.ema50M15 && h1Slope >= -slopeTol) ||
                           (isTurbo && InpSignalTimeframe == PERIOD_M5 && m5Bull && h1BullTurbo);
      bool   trendOkSell = (fv.ema20M15 <= fv.ema50M15 && h1Slope <=  slopeTol) ||
                           (isTurbo && InpSignalTimeframe == PERIOD_M5 && m5Bear && h1BearTurbo);
      bool   allowBuy    = ((!InpActiveRequireTrend) || trendOkBuy)  && (!needDi || diDiffH1 >= -1.0);
      bool   allowSell   = ((!InpActiveRequireTrend) || trendOkSell) && (!needDi || diDiffH1 <=  1.0);
      double actRR       = MathMax(0.30, EffTp2R());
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
      if(rtCfg.enablePbA && trendErOk)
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
      if(rtCfg.enablePbB && trendErOk)
      {
         double m5AtrP = (InpSignalTimeframe == PERIOD_M5 && fv.m5AtrPips >= 5.0) ? fv.m5AtrPips : atrP;
         double m5AtrX = m5AtrP * pip;
         bool pbB1Fired = false;
         bool pbB2Fired = false;

         if(allowBuy && adxH1 >= effAdxMin && h1Dist >= InpRegimeH1DistMin && h1Slope >= 0.0 && m15Bull &&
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
         else if(allowSell && adxH1 >= effAdxMin && h1Dist <= -InpRegimeH1DistMin && h1Slope <= 0.0 && m15Bear &&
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
            bool m5AlignBuy  = m5Bull && (m15Bull || (isTurbo && h1BullTurbo));
            bool m5AlignSell = m5Bear && (m15Bear || (isTurbo && h1BearTurbo));

            if(allowBuy && adxH1 >= effAdxMin && m5AlignBuy &&
               l0 <= fv.ema20M5 + 0.25 * m5AtrX && c0 > fv.ema20M5 && c0 > o0 &&
               bodyR >= 0.35 && upW0 <= 0.35 && fv.rsi14M15 >= 42.0 && fv.rsi14M15 <= 68.0)
            {
               double rawSlP = MathMax((c0 - MathMin(lo6, fv.ema50M5)) / pip + 0.20 * m5AtrP, 1.15 * m5AtrP);
               if(SlWithinCap(rawSlP))
               {
                  double slP = ClampSlPips(rawSlP, m5AtrP, fv.rollingMedSpread);
                  string alignRefB = m15Bull ? "EMA M15 Bullish" : "Tren H1 Bullish (Mode TURBO)";
                  QS6SignalCandidate sc;
                  sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
                  sc.signalId = StringFormat("%I64d_ACT_B_BUY", (long)fv.barCloseUtc);
                  sc.playbook = "PB_B_TREND_PULLBACK"; sc.playbookCode = 1;
                  sc.regime = reg; sc.sessionId = fv.sessionId;
                  sc.orderType = ORDER_TYPE_BUY; sc.direction = "BUY";
                  sc.slPips = slP; sc.tpPips = NormalizeDouble(slP * actRR, 1);
                  sc.plannedRR = actRR; sc.priority = 2; sc.reason = "ACTIVE_M5PB_UP";
                  sc.reasonDetail = StringFormat("Pullback cepat EMA20 M5 selaras %s (ADX %.1f, Slope %+.2f, Body %.0f%%, RSI %.1f)", alignRefB, adxH1, h1Slope, bodyR * 100.0, fv.rsi14M15);
                  ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
                  pbB2Fired = true;
               }
            }
            else if(allowSell && adxH1 >= effAdxMin && m5AlignSell &&
                    h0 >= fv.ema20M5 - 0.25 * m5AtrX && c0 < fv.ema20M5 && c0 < o0 &&
                    bodyR >= 0.35 && loW0 <= 0.35 && fv.rsi14M15 >= 32.0 && fv.rsi14M15 <= 58.0)
            {
               double rawSlP = MathMax((MathMax(hi6, fv.ema50M5) - c0) / pip + 0.20 * m5AtrP, 1.15 * m5AtrP);
               if(SlWithinCap(rawSlP))
               {
                  double slP = ClampSlPips(rawSlP, m5AtrP, fv.rollingMedSpread);
                  string alignRefS = m15Bear ? "EMA M15 Bearish" : "Tren H1 Bearish (Mode TURBO)";
                  QS6SignalCandidate sc;
                  sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
                  sc.signalId = StringFormat("%I64d_ACT_B_SELL", (long)fv.barCloseUtc);
                  sc.playbook = "PB_B_TREND_PULLBACK"; sc.playbookCode = 1;
                  sc.regime = reg; sc.sessionId = fv.sessionId;
                  sc.orderType = ORDER_TYPE_SELL; sc.direction = "SELL";
                  sc.slPips = slP; sc.tpPips = NormalizeDouble(slP * actRR, 1);
                  sc.plannedRR = actRR; sc.priority = 2; sc.reason = "ACTIVE_M5PB_DN";
                  sc.reasonDetail = StringFormat("Pullback cepat EMA20 M5 selaras %s (ADX %.1f, Slope %+.2f, Body %.0f%%, RSI %.1f)", alignRefS, adxH1, h1Slope, bodyR * 100.0, fv.rsi14M15);
                  ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
                  pbB2Fired = true;
               }
            }
         }

         // PB_B3: TURBO-Only M5 Micro-Pullback Flag Continuation (0 -> +150 USC Offense)
         if(!pbB1Fired && !pbB2Fired && InpEnableTurboImpulsePb && paceMode == QS6_PACE_TURBO && InpSignalTimeframe == PERIOD_M5)
         {
            bool bullStack = (allowBuy && adxH1 >= MathMax(effAdxMin, 15.0) && h1Dist >= InpRegimeH1DistMin &&
                              h1Slope >= -slopeTol && m5Bull && m15Bull);
            bool bearStack = (allowSell && adxH1 >= MathMax(effAdxMin, 15.0) && h1Dist <= -InpRegimeH1DistMin &&
                              h1Slope <= slopeTol && m5Bear && m15Bear);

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
      if(rtCfg.enablePbC && reg != REGIME_TREND_HIGH_VOL)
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
      if(rtCfg.enablePbD && rng0 >= 0.25 * atrX && bodyR >= 0.50)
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
      if(rtCfg.enablePbE && (reg == REGIME_RANGE_LOW_VOL || (fv.sessionId == SESS_ASIA && reg != REGIME_TREND_HIGH_VOL)) && MathAbs(h1Dist) <= 0.65)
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

      MqlRates m15r[];
      int m15Copied = 0;
      if(rtCfg.enablePbF || rtCfg.enablePbG)
      {
         ArraySetAsSeries(m15r, true);
         m15Copied = CopyRates(md.SymbolName(), PERIOD_M15, 1, 36, m15r);
      }

      // Active Playbook F: Trend-Aligned M15 Impulse Fibonacci Golden Retracement (38.2%-61.8%) + Ext 127.2% TP
      if(rtCfg.enablePbF && m15Copied >= 34)
      {
         double swHi = m15r[1].high, swLo = m15r[1].low;
         int hiIdx = 1, loIdx = 1;
         for(int i = 2; i <= 32; i++)
         {
            if(m15r[i].high > swHi) { swHi = m15r[i].high; hiIdx = i; }
            if(m15r[i].low  < swLo) { swLo = m15r[i].low;  loIdx = i; }
         }
         double swSpan = swHi - swLo;
         if(swSpan >= 2.2 * fv.m15AtrPrice)
         {
            double m5AtrP = (InpSignalTimeframe == PERIOD_M5 && fv.m5AtrPips >= 5.0) ? fv.m5AtrPips : atrP;
            double m5AtrX = m5AtrP * pip;
            bool btcFiboBuyOk  = (!btcHighWrStrict) || (m5Bull && c0 > fv.ema50M5 && c0 > fv.ema20M5);
            bool btcFiboSellOk = (!btcHighWrStrict) || (m5Bear && c0 < fv.ema50M5 && c0 < fv.ema20M5);
            if(loIdx > hiIdx && allowBuy && btcFiboBuyOk && adxH1 >= MathMax(effAdxMin, 15.0) && h1Dist >= 0.25 && h1Slope >= 0.0 && m15Bull && c0 > fv.ema50M15)
            {
               double fib382  = swHi - 0.382 * swSpan;
               double fib618  = swHi - 0.618 * swSpan;
               double ext1272 = swLo + 1.272 * swSpan;
               if(l0 <= fib382 + 0.15 * m5AtrX && l0 >= fib618 - 0.25 * m5AtrX && c0 >= fib618 &&
                  c0 > o0 && bodyR >= 0.38 && upW0 <= 0.35 && fv.rsi14M15 >= 40.0 && fv.rsi14M15 <= 65.0)
               {
                  double slRef  = MathMin(l0, r[1].low) - 0.25 * m5AtrX;
                  double rawSlP = MathMax((c0 - slRef) / pip, 1.15 * m5AtrP);
                  if(SlWithinCap(rawSlP))
                  {
                     double slP  = ClampSlPips(rawSlP, m5AtrP, fv.rollingMedSpread);
                     double extP = (ext1272 - c0) / pip;
                     double tpP  = NormalizeDouble(MathMax(slP * 1.40, MathMin(slP * 1.80, extP)), 1);
                     double rrF  = NormalizeDouble(tpP / MathMax(1.0, slP), 2);
                     QS6SignalCandidate sc;
                     sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
                     sc.signalId = StringFormat("%I64d_ACT_F_BUY", (long)fv.barCloseUtc);
                     sc.playbook = "PB_F_FIBO_RETRACE"; sc.playbookCode = 1;
                     sc.regime = reg; sc.sessionId = fv.sessionId;
                     sc.orderType = ORDER_TYPE_BUY; sc.direction = "BUY";
                     sc.slPips = slP; sc.tpPips = tpP;
                     sc.plannedRR = rrF; sc.priority = 1; sc.reason = "FIBO_GOLD_BUY";
                     sc.reasonDetail = StringFormat("Fibonacci Golden Retracement 38.2-61.8%% Bullish -> Target Ext 127.2%% (ADX %.1f, Body %.0f%%, RSI %.1f)", adxH1, bodyR * 100.0, fv.rsi14M15);
                     ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
                  }
               }
            }
            else if(hiIdx > loIdx && allowSell && btcFiboSellOk && adxH1 >= MathMax(effAdxMin, 15.0) && h1Dist <= -0.25 && h1Slope <= 0.0 && m15Bear && c0 < fv.ema50M15)
            {
               double fib382  = swLo + 0.382 * swSpan;
               double fib618  = swLo + 0.618 * swSpan;
               double ext1272 = swHi - 1.272 * swSpan;
               if(h0 >= fib382 - 0.15 * m5AtrX && h0 <= fib618 + 0.25 * m5AtrX && c0 <= fib618 &&
                  c0 < o0 && bodyR >= 0.38 && loW0 <= 0.35 && fv.rsi14M15 >= 35.0 && fv.rsi14M15 <= 60.0)
               {
                  double slRef  = MathMax(h0, r[1].high) + 0.25 * m5AtrX;
                  double rawSlP = MathMax((slRef - c0) / pip, 1.15 * m5AtrP);
                  if(SlWithinCap(rawSlP))
                  {
                     double slP  = ClampSlPips(rawSlP, m5AtrP, fv.rollingMedSpread);
                     double extP = (c0 - ext1272) / pip;
                     double tpP  = NormalizeDouble(MathMax(slP * 1.40, MathMin(slP * 1.80, extP)), 1);
                     double rrF  = NormalizeDouble(tpP / MathMax(1.0, slP), 2);
                     QS6SignalCandidate sc;
                     sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
                     sc.signalId = StringFormat("%I64d_ACT_F_SELL", (long)fv.barCloseUtc);
                     sc.playbook = "PB_F_FIBO_RETRACE"; sc.playbookCode = 1;
                     sc.regime = reg; sc.sessionId = fv.sessionId;
                     sc.orderType = ORDER_TYPE_SELL; sc.direction = "SELL";
                     sc.slPips = slP; sc.tpPips = tpP;
                     sc.plannedRR = rrF; sc.priority = 1; sc.reason = "FIBO_GOLD_SELL";
                     sc.reasonDetail = StringFormat("Fibonacci Golden Retracement 38.2-61.8%% Bearish -> Target Ext 127.2%% (ADX %.1f, Body %.0f%%, RSI %.1f)", adxH1, bodyR * 100.0, fv.rsi14M15);
                     ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
                  }
               }
            }
         }
      }

      // Active Playbook G: Trend-Aligned Structural M15 S&R Role-Reversal / Retest Bounce
      if(rtCfg.enablePbG && m15Copied >= 34)
      {
         double prevRes = m15r[6].high, prevSup = m15r[6].low;
         for(int i = 7; i <= 32; i++)
         {
            if(m15r[i].high > prevRes) prevRes = m15r[i].high;
            if(m15r[i].low  < prevSup) prevSup = m15r[i].low;
         }
         if((prevRes - prevSup) >= 1.5 * fv.m15AtrPrice)
         {
            double m5AtrP = (InpSignalTimeframe == PERIOD_M5 && fv.m5AtrPips >= 5.0) ? fv.m5AtrPips : atrP;
            double m5AtrX = m5AtrP * pip;
            bool snrBuyZone = (l0 <= prevRes + 0.30 * m5AtrX && l0 >= prevRes - 0.35 * m5AtrX && c0 > prevRes) ||
                              (l0 <= prevSup + 0.30 * m5AtrX && l0 >= prevSup - 0.35 * m5AtrX && c0 > prevSup);
            bool snrSellZone = (h0 >= prevSup - 0.30 * m5AtrX && h0 <= prevSup + 0.35 * m5AtrX && c0 < prevSup) ||
                               (h0 >= prevRes - 0.30 * m5AtrX && h0 <= prevRes + 0.35 * m5AtrX && c0 < prevRes);

            if(allowBuy && adxH1 >= MathMax(effAdxMin, 15.0) && h1Dist >= 0.25 && h1Slope >= 0.0 && m15Bull &&
               snrBuyZone && c0 > o0 && bodyR >= 0.38 && upW0 <= 0.35 && fv.rsi14M15 >= 40.0 && fv.rsi14M15 <= 65.0)
            {
               double rawSlP = MathMax((c0 - l0) / pip + 0.25 * m5AtrP, 1.15 * m5AtrP);
               if(SlWithinCap(rawSlP))
               {
                  double slP = ClampSlPips(rawSlP, m5AtrP, fv.rollingMedSpread);
                  QS6SignalCandidate sc;
                  sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
                  sc.signalId = StringFormat("%I64d_ACT_G_BUY", (long)fv.barCloseUtc);
                  sc.playbook = "PB_G_SNR_BOUNCE"; sc.playbookCode = 1;
                  sc.regime = reg; sc.sessionId = fv.sessionId;
                  sc.orderType = ORDER_TYPE_BUY; sc.direction = "BUY";
                  sc.slPips = slP; sc.tpPips = NormalizeDouble(slP * actRR, 1);
                  sc.plannedRR = actRR; sc.priority = 1; sc.reason = "SNR_SUP_BUY";
                  sc.reasonDetail = StringFormat("Retest S&R Struktural M15 Searah Tren Bullish (Res %.2f / Sup %.2f, Body %.0f%%, RSI %.1f)", prevRes, prevSup, bodyR * 100.0, fv.rsi14M15);
                  ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
               }
            }
            else if(allowSell && adxH1 >= MathMax(effAdxMin, 15.0) && h1Dist <= -0.25 && h1Slope <= 0.0 && m15Bear &&
                    snrSellZone && c0 < o0 && bodyR >= 0.38 && loW0 <= 0.35 && fv.rsi14M15 >= 35.0 && fv.rsi14M15 <= 60.0)
            {
               double rawSlP = MathMax((h0 - c0) / pip + 0.25 * m5AtrP, 1.15 * m5AtrP);
               if(SlWithinCap(rawSlP))
               {
                  double slP = ClampSlPips(rawSlP, m5AtrP, fv.rollingMedSpread);
                  QS6SignalCandidate sc;
                  sc.valid = true; sc.decisionUtc = fv.barCloseUtc;
                  sc.signalId = StringFormat("%I64d_ACT_G_SELL", (long)fv.barCloseUtc);
                  sc.playbook = "PB_G_SNR_BOUNCE"; sc.playbookCode = 1;
                  sc.regime = reg; sc.sessionId = fv.sessionId;
                  sc.orderType = ORDER_TYPE_SELL; sc.direction = "SELL";
                  sc.slPips = slP; sc.tpPips = NormalizeDouble(slP * actRR, 1);
                  sc.plannedRR = actRR; sc.priority = 1; sc.reason = "SNR_RES_SELL";
                  sc.reasonDetail = StringFormat("Retest S&R Struktural M15 Searah Tren Bearish (Sup %.2f / Res %.2f, Body %.0f%%, RSI %.1f)", prevSup, prevRes, bodyR * 100.0, fv.rsi14M15);
                  ArrayResize(outCands, cnt + 1); outCands[cnt++] = sc;
               }
            }
         }
      }

      // Strategy Lab S01..S25 (Bitmask InpStrategyLabMask + Live rtCfg toggles)
      if(InpStrategyLabMask != 0 || rtCfg.enableS02 || rtCfg.enableS12 || rtCfg.enableS14 || rtCfg.enableS15 || rtCfg.enableS16 || rtCfg.enableS18 || rtCfg.enableS24 || rtCfg.enableS25)
      {
         double labAtrP = (InpSignalTimeframe == PERIOD_M5 && fv.m5AtrPips >= 5.0) ? fv.m5AtrPips : atrP;
         double labAtrX = labAtrP * pip;

         // S01 (Bit 0 = 1): London / Overlap Asia-Range Breakout
         if((InpStrategyLabMask & 1) != 0 && fv.asiaValid &&
            (fv.sessionId == SESS_LONDON_OPEN || fv.sessionId == SESS_LDN_NY_OVERLAP) && adxH1 >= 14.0)
         {
            if(allowBuy && c0 > fv.asiaHigh && r[1].close <= fv.asiaHigh && c0 > o0 && bodyR >= 0.45)
            {
               double rawSlP = MathMax((c0 - lo6) / pip, 1.15 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S01_BUY", "S01_LONDON_ORB", 0, ORDER_TYPE_BUY,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 3, "S01_LDN_ORB_BUY", "London Asia-High Breakout");
            }
            else if(allowSell && c0 < fv.asiaLow && r[1].close >= fv.asiaLow && c0 < o0 && bodyR >= 0.45)
            {
               double rawSlP = MathMax((hi6 - c0) / pip, 1.15 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S01_SELL", "S01_LONDON_ORB", 0, ORDER_TYPE_SELL,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 3, "S01_LDN_ORB_SELL", "London Asia-Low Breakout");
            }
         }

         // S02 (Bit 1 = 2): EMA20/EMA50 Ribbon Sweet-Spot Pullback
         if(rtCfg.enableS02 && trendErOk && adxH1 >= MathMax(effAdxMin, 14.0))
         {
            if(allowBuy && m5Bull && m15Bull && h1Dist >= 0.20 && l0 <= fv.ema20M5 &&
               c0 > fv.ema20M5 && c0 > fv.ema50M5 && c0 > o0 && bodyR >= 0.40 && fv.rsi14M15 >= 42.0 && fv.rsi14M15 <= 64.0)
            {
               double rawSlP = MathMax((c0 - MathMin(lo6, fv.ema50M5)) / pip + 0.15 * labAtrP, 1.10 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S02_BUY", "S02_EMA_RIBBON_PB", 1, ORDER_TYPE_BUY,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 3, "S02_RIBBON_BUY", "EMA20/50 Ribbon Pullback Buy");
            }
            else if(allowSell && m5Bear && m15Bear && h1Dist <= -0.20 && h0 >= fv.ema20M5 &&
                    c0 < fv.ema20M5 && c0 < fv.ema50M5 && c0 < o0 && bodyR >= 0.40 && fv.rsi14M15 >= 36.0 && fv.rsi14M15 <= 58.0)
            {
               double rawSlP = MathMax((MathMax(hi6, fv.ema50M5) - c0) / pip + 0.15 * labAtrP, 1.10 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S02_SELL", "S02_EMA_RIBBON_PB", 1, ORDER_TYPE_SELL,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 3, "S02_RIBBON_SELL", "EMA20/50 Ribbon Pullback Sell");
            }
         }

         // S03 (Bit 2 = 4): Inside Bar / Narrow-Range Compression Breakout
         if((InpStrategyLabMask & 4) != 0 && adxH1 >= 14.0)
         {
            bool isComp = (r[1].high < r[2].high && r[1].low > r[2].low) || ((r[1].high - r[1].low) < 0.65 * labAtrX);
            if(isComp)
            {
               if(allowBuy && m15Bull && c0 > r[1].high && c0 > o0 && bodyR >= 0.45)
               {
                  double rawSlP = MathMax((c0 - r[1].low) / pip + 0.25 * labAtrP, 1.10 * labAtrP);
                  if(SlWithinCap(rawSlP))
                     AddCandidate(outCands, cnt, fv, reg, "S03_BUY", "S03_INSIDE_BAR_BO", 0, ORDER_TYPE_BUY,
                                  ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 2, "S03_IB_BUY", "Inside/NR Compression Breakout Buy");
               }
               else if(allowSell && m15Bear && c0 < r[1].low && c0 < o0 && bodyR >= 0.45)
               {
                  double rawSlP = MathMax((r[1].high - c0) / pip + 0.25 * labAtrP, 1.10 * labAtrP);
                  if(SlWithinCap(rawSlP))
                     AddCandidate(outCands, cnt, fv, reg, "S03_SELL", "S03_INSIDE_BAR_BO", 0, ORDER_TYPE_SELL,
                                  ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 2, "S03_IB_SELL", "Inside/NR Compression Breakout Sell");
               }
            }
         }

         // S04 (Bit 3 = 8): Trend-Aligned Engulfing at Pullback
         if((InpStrategyLabMask & 8) != 0 && adxH1 >= 14.0)
         {
            if(allowBuy && m15Bull && r[1].close < r[1].open && r[1].low <= fv.ema20M5 + 0.50 * labAtrX &&
               c0 > r[1].open && o0 <= r[1].close + 0.05 * labAtrX && c0 > o0 && bodyR >= 0.50 && fv.rsi14M15 <= 66.0)
            {
               double rawSlP = MathMax((c0 - MathMin(l0, r[1].low)) / pip + 0.20 * labAtrP, 1.10 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S04_BUY", "S04_ENGULF_PB", 1, ORDER_TYPE_BUY,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 2, "S04_ENG_BUY", "Bullish Engulfing Pullback");
            }
            else if(allowSell && m15Bear && r[1].close > r[1].open && r[1].high >= fv.ema20M5 - 0.50 * labAtrX &&
                    c0 < r[1].open && o0 >= r[1].close - 0.05 * labAtrX && c0 < o0 && bodyR >= 0.50 && fv.rsi14M15 >= 34.0)
            {
               double rawSlP = MathMax((MathMax(h0, r[1].high) - c0) / pip + 0.20 * labAtrP, 1.10 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S04_SELL", "S04_ENGULF_PB", 1, ORDER_TYPE_SELL,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 2, "S04_ENG_SELL", "Bearish Engulfing Pullback");
            }
         }

         // S05 (Bit 4 = 16): Pin Bar / Rejection Wick in Trend
         if((InpStrategyLabMask & 16) != 0 && adxH1 >= 14.0)
         {
            if(allowBuy && m15Bull && loW0 >= 0.52 && upW0 <= 0.18 && l0 <= fv.ema20M5 + 0.35 * labAtrX &&
               c0 > fv.ema50M5 && fv.rsi14M15 >= 38.0 && fv.rsi14M15 <= 64.0)
            {
               double rawSlP = MathMax((c0 - l0) / pip + 0.20 * labAtrP, 1.10 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S05_BUY", "S05_PINBAR_REJ", 1, ORDER_TYPE_BUY,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 2, "S05_PIN_BUY", "Bullish Pin Bar Rejection");
            }
            else if(allowSell && m15Bear && upW0 >= 0.52 && loW0 <= 0.18 && h0 >= fv.ema20M5 - 0.35 * labAtrX &&
                    c0 < fv.ema50M5 && fv.rsi14M15 >= 36.0 && fv.rsi14M15 <= 62.0)
            {
               double rawSlP = MathMax((h0 - c0) / pip + 0.20 * labAtrP, 1.10 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S05_SELL", "S05_PINBAR_REJ", 1, ORDER_TYPE_SELL,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 2, "S05_PIN_SELL", "Bearish Pin Bar Rejection");
            }
         }

         // S06 (Bit 5 = 32): Bollinger Squeeze -> Expansion Breakout
         if((InpStrategyLabMask & 32) != 0 && fv.bbWidthRankPrev <= 0.32)
         {
            if(allowBuy && h1Dist >= 0.15 && c0 > fv.bbUpper && r[1].close <= fv.bbUpper && c0 > o0 && bodyR >= 0.50)
            {
               double rawSlP = MathMax((c0 - lo6) / pip, 1.10 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S06_BUY", "S06_BB_SQUEEZE", 0, ORDER_TYPE_BUY,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 3, "S06_BBSQ_BUY", "Bollinger Squeeze Bullish Expansion");
            }
            else if(allowSell && h1Dist <= -0.15 && c0 < fv.bbLower && r[1].close >= fv.bbLower && c0 < o0 && bodyR >= 0.50)
            {
               double rawSlP = MathMax((hi6 - c0) / pip, 1.10 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S06_SELL", "S06_BB_SQUEEZE", 0, ORDER_TYPE_SELL,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 3, "S06_BBSQ_SELL", "Bollinger Squeeze Bearish Expansion");
            }
         }

         // S07 (Bit 6 = 64): 20-Bar Donchian Channel Breakout
         if((InpStrategyLabMask & 64) != 0 && adxH1 >= 15.0)
         {
            double hi20 = r[1].high, lo20 = r[1].low;
            for(int i = 2; i <= 20; i++) { if(r[i].high > hi20) hi20 = r[i].high; if(r[i].low < lo20) lo20 = r[i].low; }
            if(allowBuy && h1Dist >= 0.20 && c0 > hi20 && r[1].close <= hi20 && c0 > o0 && bodyR >= 0.45 && fv.rsi14M15 <= 70.0)
            {
               double rawSlP = MathMax((c0 - lo6) / pip, 1.15 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S07_BUY", "S07_DONCHIAN_20", 0, ORDER_TYPE_BUY,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 2, "S07_DON_BUY", "20-Bar Donchian High Breakout");
            }
            else if(allowSell && h1Dist <= -0.20 && c0 < lo20 && r[1].close >= lo20 && c0 < o0 && bodyR >= 0.45 && fv.rsi14M15 >= 30.0)
            {
               double rawSlP = MathMax((hi6 - c0) / pip, 1.15 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S07_SELL", "S07_DONCHIAN_20", 0, ORDER_TYPE_SELL,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 2, "S07_DON_SELL", "20-Bar Donchian Low Breakout");
            }
         }

         // S08 (Bit 7 = 128): 24-Bar Intraday VWAP Deviation Mean Reversion
         if((InpStrategyLabMask & 128) != 0 && mrErOk && reg != REGIME_TREND_HIGH_VOL && MathAbs(h1Dist) <= 0.75)
         {
            double pvSum = 0.0, vSum = 0.0;
            for(int i = 0; i < 24; i++)
            {
               double tp = (r[i].high + r[i].low + r[i].close) / 3.0;
               double vol = MathMax(1.0, (double)r[i].tick_volume);
               pvSum += tp * vol;
               vSum  += vol;
            }
            double vwap = (vSum > 0.0) ? (pvSum / vSum) : c0;
            double vwapAtrMult = InpErFilterTrendOnly ? 1.00 : 1.35;
            double vwapRsiLo   = InpErFilterTrendOnly ? 43.0 : 40.0;
            double vwapRsiHi   = InpErFilterTrendOnly ? 57.0 : 60.0;
            double vwapWickMin = InpErFilterTrendOnly ? 0.20 : 0.25;
            if(c0 < vwap - vwapAtrMult * labAtrX && c0 > o0 && bodyR >= 0.35 && loW0 >= vwapWickMin && fv.rsi14M15 <= vwapRsiLo)
            {
               double rawSlP = MathMax((c0 - l0) / pip + 0.25 * labAtrP, 1.15 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S08_BUY", "S08_VWAP_MR", 2, ORDER_TYPE_BUY,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), MathMax(1.2, actRR - 0.15), 2, "S08_VWAP_BUY", "VWAP Oversold Mean Reversion");
            }
            else if(c0 > vwap + vwapAtrMult * labAtrX && c0 < o0 && bodyR >= 0.35 && upW0 >= vwapWickMin && fv.rsi14M15 >= vwapRsiHi)
            {
               double rawSlP = MathMax((h0 - c0) / pip + 0.25 * labAtrP, 1.15 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S08_SELL", "S08_VWAP_MR", 2, ORDER_TYPE_SELL,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), MathMax(1.2, actRR - 0.15), 2, "S08_VWAP_SELL", "VWAP Overbought Mean Reversion");
            }
         }

         // S09 (Bit 8 = 256): 12-Bar M5 Liquidity Sweep + Close Reclaim
         if((InpStrategyLabMask & 256) != 0 && mrErOk && reg != REGIME_TREND_HIGH_VOL)
         {
            if(h1Dist >= -0.35 && l0 < lo12 - 0.05 * labAtrX && c0 > lo12 && c0 > o0 && loW0 >= 0.35 && bodyR >= 0.30)
            {
               double rawSlP = MathMax((c0 - l0) / pip + 0.25 * labAtrP, 1.15 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S09_BUY", "S09_LIQ_SWEEP_PRO", 2, ORDER_TYPE_BUY,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 2, "S09_SWP_BUY", "M5 12-Bar Liquidity Sweep Reclaim Buy");
            }
            else if(h1Dist <= 0.35 && h0 > hi12 + 0.05 * labAtrX && c0 < hi12 && c0 < o0 && upW0 >= 0.35 && bodyR >= 0.30)
            {
               double rawSlP = MathMax((h0 - c0) / pip + 0.25 * labAtrP, 1.15 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S09_SELL", "S09_LIQ_SWEEP_PRO", 2, ORDER_TYPE_SELL,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 2, "S09_SWP_SELL", "M5 12-Bar Liquidity Sweep Reclaim Sell");
            }
         }

         // S10 (Bit 9 = 512): RSI Sweet-Spot Momentum Thrust
         if((InpStrategyLabMask & 512) != 0 && adxH1 >= 16.0)
         {
            if(allowBuy && m5Bull && m15Bull && h1Dist >= 0.25 && fv.rsi14M15 >= 52.0 && fv.rsi14M15 <= 66.0 &&
               c0 > r[1].high && c0 > o0 && bodyR >= 0.55 && rng0 >= 0.75 * labAtrX)
            {
               double rawSlP = MathMax((c0 - r[1].low) / pip + 0.15 * labAtrP, 1.10 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S10_BUY", "S10_RSI_THRUST", 0, ORDER_TYPE_BUY,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 3, "S10_THR_BUY", "RSI Momentum Thrust Buy");
            }
            else if(allowSell && m5Bear && m15Bear && h1Dist <= -0.25 && fv.rsi14M15 >= 34.0 && fv.rsi14M15 <= 48.0 &&
                    c0 < r[1].low && c0 < o0 && bodyR >= 0.55 && rng0 >= 0.75 * labAtrX)
            {
               double rawSlP = MathMax((r[1].high - c0) / pip + 0.15 * labAtrP, 1.10 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S10_SELL", "S10_RSI_THRUST", 0, ORDER_TYPE_SELL,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 3, "S10_THR_SELL", "RSI Momentum Thrust Sell");
            }
         }

         // S11 (Bit 10 = 1024): M5 Micro Double Bottom / Double Top Neckline Break
         if((InpStrategyLabMask & 1024) != 0 && mrErOk)
         {
            double lA = r[1].low, lB = r[7].low, pk = r[1].high;
            int idxA = 1, idxB = 7;
            for(int i = 2; i <= 6; i++) if(r[i].low < lA) { lA = r[i].low; idxA = i; }
            for(int i = 8; i <= 14; i++) if(r[i].low < lB) { lB = r[i].low; idxB = i; }
            for(int i = idxA; i <= idxB; i++) if(r[i].high > pk) pk = r[i].high;

            double hA = r[1].high, hB = r[7].high, tr = r[1].low;
            int hIdxA = 1, hIdxB = 7;
            for(int i = 2; i <= 6; i++) if(r[i].high > hA) { hA = r[i].high; hIdxA = i; }
            for(int i = 8; i <= 14; i++) if(r[i].high > hB) { hB = r[i].high; hIdxB = i; }
            for(int i = hIdxA; i <= hIdxB; i++) if(r[i].low < tr) tr = r[i].low;

            if(h1Dist >= -0.10 && MathAbs(lA - lB) <= 0.40 * labAtrX && (pk - MathMin(lA, lB)) >= 0.90 * labAtrX &&
               c0 > pk && r[1].close <= pk && c0 > o0 && bodyR >= 0.35)
            {
               double rawSlP = MathMax((c0 - MathMin(lA, lB)) / pip, 1.15 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S11_BUY", "S11_DOUBLE_BT", 1, ORDER_TYPE_BUY,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 2, "S11_DB_BUY", "Double Bottom Neckline Break");
            }
            else if(h1Dist <= 0.10 && MathAbs(hA - hB) <= 0.40 * labAtrX && (MathMax(hA, hB) - tr) >= 0.90 * labAtrX &&
                    c0 < tr && r[1].close >= tr && c0 < o0 && bodyR >= 0.35)
            {
               double rawSlP = MathMax((MathMax(hA, hB) - c0) / pip, 1.15 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S11_SELL", "S11_DOUBLE_BT", 1, ORDER_TYPE_SELL,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 2, "S11_DT_SELL", "Double Top Neckline Break");
            }
         }

         // S12 (Bit 11 = 2048): Strong-Trend EMA20 Touch + Higher-High / Lower-Low Trigger
         if(rtCfg.enableS12 && trendErOk && adxH1 >= MathMax(effAdxMin, InpLabTrendAdxMin))
         {
            if(allowBuy && m5Bull && m15Bull && h1Dist >= 0.30 && r[1].low <= fv.ema20M5 + 0.15 * labAtrX &&
               r[1].close > fv.ema50M5 && c0 > r[1].high && c0 > fv.ema20M5 && c0 > o0 && bodyR >= 0.40 && fv.rsi14M15 <= 66.0)
            {
               double rawSlP = MathMax((c0 - MathMin(r[1].low, fv.ema50M5)) / pip + 0.15 * labAtrP, 1.10 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S12_BUY", "S12_STRONG_PB_HH", 1, ORDER_TYPE_BUY,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 4, "S12_SPB_BUY", "Strong Trend EMA20 Touch + HH");
            }
            else if(allowSell && m5Bear && m15Bear && h1Dist <= -0.30 && r[1].high >= fv.ema20M5 - 0.15 * labAtrX &&
                    r[1].close < fv.ema50M5 && c0 < r[1].low && c0 < fv.ema20M5 && c0 < o0 && bodyR >= 0.40 && fv.rsi14M15 >= 34.0)
            {
               double rawSlP = MathMax((MathMax(r[1].high, fv.ema50M5) - c0) / pip + 0.15 * labAtrP, 1.10 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S12_SELL", "S12_STRONG_PB_HH", 1, ORDER_TYPE_SELL,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 4, "S12_SPB_SELL", "Strong Trend EMA20 Touch + LL");
            }
         }

         // S13 (Bit 12 = 4096): 3-Bar Morning/Evening Star Trend Continuation
         if((InpStrategyLabMask & 4096) != 0 && adxH1 >= 14.0)
         {
            double bodyR1 = MathAbs(r[1].close - r[1].open) / MathMax(1e-6, r[1].high - r[1].low);
            if(allowBuy && m15Bull && r[2].close < r[2].open && bodyR1 <= 0.38 &&
               c0 > o0 && bodyR >= 0.45 && c0 > 0.5 * (r[2].open + r[2].close) && l0 <= fv.ema20M5 + 0.80 * labAtrX)
            {
               double rawSlP = MathMax((c0 - MathMin(l0, r[1].low)) / pip + 0.20 * labAtrP, 1.10 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S13_BUY", "S13_3BAR_STAR", 1, ORDER_TYPE_BUY,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 2, "S13_3B_BUY", "3-Bar Morning Star Continuation");
            }
            else if(allowSell && m15Bear && r[2].close > r[2].open && bodyR1 <= 0.38 &&
                    c0 < o0 && bodyR >= 0.45 && c0 < 0.5 * (r[2].open + r[2].close) && h0 >= fv.ema20M5 - 0.80 * labAtrX)
            {
               double rawSlP = MathMax((MathMax(h0, r[1].high) - c0) / pip + 0.20 * labAtrP, 1.10 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S13_SELL", "S13_3BAR_STAR", 1, ORDER_TYPE_SELL,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 2, "S13_3B_SELL", "3-Bar Evening Star Continuation");
            }
         }

         // S14 (Bit 13 = 8192): Strong-Trend M15 EMA20 Pullback + M5 Higher-High Trigger
         if(rtCfg.enableS14 && adxH1 >= 17.0)
         {
            if(allowBuy && m15Bull && h1Dist >= 0.25 && h1Slope >= 0.0 &&
               l0 <= fv.ema20M15 + 0.30 * fv.m15AtrPrice && c0 > fv.ema20M15 &&
               c0 > r[1].high && c0 > o0 && bodyR >= 0.40 && fv.rsi14M15 >= 42.0 && fv.rsi14M15 <= 66.0)
            {
               double rawSlP = MathMax((c0 - MathMin(lo6, fv.ema50M15)) / pip, 1.10 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S14_BUY", "S14_M15_EMA_HH", 1, ORDER_TYPE_BUY,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 3, "S14_M15HH_BUY", "Strong Trend M15 EMA20 PB + HH");
            }
            else if(allowSell && m15Bear && h1Dist <= -0.25 && h1Slope <= 0.0 &&
                    h0 >= fv.ema20M15 - 0.30 * fv.m15AtrPrice && c0 < fv.ema20M15 &&
                    c0 < r[1].low && c0 < o0 && bodyR >= 0.40 && fv.rsi14M15 >= 34.0 && fv.rsi14M15 <= 58.0)
            {
               double rawSlP = MathMax((MathMax(hi6, fv.ema50M15) - c0) / pip, 1.10 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S14_SELL", "S14_M15_EMA_HH", 1, ORDER_TYPE_SELL,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 3, "S14_M15HH_SELL", "Strong Trend M15 EMA20 PB + LL");
            }
         }

         // S15 (Bit 14 = 16384): Strong-Trend 3-Bar Morning/Evening Star
         if(rtCfg.enableS15 && adxH1 >= 17.5)
         {
            double bodyR1 = MathAbs(r[1].close - r[1].open) / MathMax(1e-6, r[1].high - r[1].low);
            if(allowBuy && m5Bull && m15Bull && h1Dist >= 0.25 && r[2].close < r[2].open && bodyR1 <= 0.38 &&
               c0 > o0 && bodyR >= 0.45 && c0 > 0.5 * (r[2].open + r[2].close) && l0 <= fv.ema20M5 + 0.60 * labAtrX)
            {
               double rawSlP = MathMax((c0 - MathMin(l0, r[1].low)) / pip + 0.20 * labAtrP, 1.10 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S15_BUY", "S15_STRONG_3BAR", 1, ORDER_TYPE_BUY,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 3, "S15_S3B_BUY", "Strong-Trend 3-Bar Morning Star");
            }
            else if(allowSell && m5Bear && m15Bear && h1Dist <= -0.25 && r[2].close > r[2].open && bodyR1 <= 0.38 &&
                    c0 < o0 && bodyR >= 0.45 && c0 < 0.5 * (r[2].open + r[2].close) && h0 >= fv.ema20M5 - 0.60 * labAtrX)
            {
               double rawSlP = MathMax((MathMax(h0, r[1].high) - c0) / pip + 0.20 * labAtrP, 1.10 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S15_SELL", "S15_STRONG_3BAR", 1, ORDER_TYPE_SELL,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 3, "S15_S3B_SELL", "Strong-Trend 3-Bar Evening Star");
            }
         }

         // S16 (Bit 15 = 32768): Strong-Trend Engulfing Pullback
         if(rtCfg.enableS16 && trendErOk && adxH1 >= MathMax(effAdxMin, InpLabTrendAdxMin - 1.5))
         {
            if(allowBuy && m5Bull && m15Bull && h1Dist >= 0.25 && r[1].close < r[1].open &&
               r[1].low <= fv.ema20M5 + 0.30 * labAtrX && c0 > r[1].open && o0 <= r[1].close + 0.05 * labAtrX &&
               c0 > fv.ema20M5 && c0 > o0 && bodyR >= 0.45 && upW0 <= 0.32 && fv.rsi14M15 <= 65.0)
            {
               double rawSlP = MathMax((c0 - MathMin(l0, r[1].low)) / pip + 0.20 * labAtrP, 1.10 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S16_BUY", "S16_STRONG_ENGULF", 1, ORDER_TYPE_BUY,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 3, "S16_SENG_BUY", "Strong-Trend Bullish Engulfing PB");
            }
            else if(allowSell && m5Bear && m15Bear && h1Dist <= -0.25 && r[1].close > r[1].open &&
                    r[1].high >= fv.ema20M5 - 0.30 * labAtrX && c0 < r[1].open && o0 >= r[1].close - 0.05 * labAtrX &&
                    c0 < fv.ema20M5 && c0 < o0 && bodyR >= 0.45 && loW0 <= 0.32 && fv.rsi14M15 >= 35.0)
            {
               double rawSlP = MathMax((MathMax(h0, r[1].high) - c0) / pip + 0.20 * labAtrP, 1.10 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S16_SELL", "S16_STRONG_ENGULF", 1, ORDER_TYPE_SELL,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 3, "S16_SENG_SELL", "Strong-Trend Bearish Engulfing PB");
            }
         }

         // S17 (Bit 16 = 65536): Strong-Trend M5 Structure Break & Retest
         if((InpStrategyLabMask & 65536) != 0 && adxH1 >= 17.0)
         {
            double prevHi = r[4].high, prevLo = r[4].low;
            for(int i = 5; i <= 14; i++) { if(r[i].high > prevHi) prevHi = r[i].high; if(r[i].low < prevLo) prevLo = r[i].low; }
            if(allowBuy && m5Bull && m15Bull && h1Dist >= 0.25 &&
               l0 <= prevHi + 0.25 * labAtrX && l0 >= prevHi - 0.35 * labAtrX && c0 > prevHi &&
               c0 > r[1].high && c0 > o0 && bodyR >= 0.40)
            {
               double rawSlP = MathMax((c0 - l0) / pip + 0.25 * labAtrP, 1.10 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S17_BUY", "S17_SNR_RETEST", 1, ORDER_TYPE_BUY,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 3, "S17_BRK_BUY", "Strong-Trend M5 Break & Retest Buy");
            }
            else if(allowSell && m5Bear && m15Bear && h1Dist <= -0.25 &&
                    h0 >= prevLo - 0.25 * labAtrX && h0 <= prevLo + 0.35 * labAtrX && c0 < prevLo &&
                    c0 < r[1].low && c0 < o0 && bodyR >= 0.40)
            {
               double rawSlP = MathMax((h0 - c0) / pip + 0.25 * labAtrP, 1.10 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S17_SELL", "S17_SNR_RETEST", 1, ORDER_TYPE_SELL,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 3, "S17_BRK_SELL", "Strong-Trend M5 Break & Retest Sell");
            }
         }

         // S18 (Bit 17 = 131072): 2-Bar M5 EMA20 Swing Pullback + HH/LL Trigger
         if(rtCfg.enableS18 && trendErOk && adxH1 >= effAdxMin)
         {
            double lo2 = MathMin(r[1].low, r[2].low);
            double hi2 = MathMax(r[1].high, r[2].high);
            if(allowBuy && m5Bull && m15Bull && h1Dist >= 0.20 &&
               lo2 <= fv.ema20M5 + 0.25 * labAtrX && MathMin(l0, lo2) >= fv.ema50M5 - 0.20 * labAtrX &&
               c0 > r[1].high && c0 > fv.ema20M5 && c0 > o0 && bodyR >= 0.40 && upW0 <= 0.32 &&
               fv.rsi14M15 >= 44.0 && fv.rsi14M15 <= 66.0)
            {
               double rawSlP = MathMax((c0 - MathMin(l0, lo2)) / pip + 0.20 * labAtrP, 1.10 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S18_BUY", "S18_M5_SWING_PB", 1, ORDER_TYPE_BUY,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 3, "S18_M5SW_BUY", "2-Bar M5 EMA20 Swing PB + HH");
            }
            else if(allowSell && m5Bear && m15Bear && h1Dist <= -0.20 &&
                    hi2 >= fv.ema20M5 - 0.25 * labAtrX && MathMax(h0, hi2) <= fv.ema50M5 + 0.20 * labAtrX &&
                    c0 < r[1].low && c0 < fv.ema20M5 && c0 < o0 && bodyR >= 0.40 && loW0 <= 0.32 &&
                    fv.rsi14M15 >= 34.0 && fv.rsi14M15 <= 56.0)
            {
               double rawSlP = MathMax((MathMax(h0, hi2) - c0) / pip + 0.20 * labAtrP, 1.10 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S18_SELL", "S18_M5_SWING_PB", 1, ORDER_TYPE_SELL,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 3, "S18_M5SW_SELL", "2-Bar M5 EMA20 Swing PB + LL");
            }
         }

         // S19 (Bit 18 = 262144): M15 EMA20 Value Pullback + M5 HH/LL Trigger (Higher-WR PB_B1)
         if((InpStrategyLabMask & 262144) != 0 && adxH1 >= effAdxMin)
         {
            if(allowBuy && m5Bull && m15Bull && h1Dist >= 0.20 &&
               MathMin(l0, r[1].low) <= fv.ema20M15 + 0.30 * fv.m15AtrPrice &&
               c0 > fv.ema20M15 && c0 > r[1].high && c0 > o0 && bodyR >= 0.38 && upW0 <= 0.34 &&
               fv.rsi14M15 >= 42.0 && fv.rsi14M15 <= 66.0)
            {
               double rawSlP = MathMax((c0 - MathMin(lo6, fv.ema50M15)) / pip + 0.15 * labAtrP, 1.10 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S19_BUY", "S19_M15_EMA_TRIG", 1, ORDER_TYPE_BUY,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 3, "S19_M15TR_BUY", "M15 EMA20 PB + M5 HH Trigger");
            }
            else if(allowSell && m5Bear && m15Bear && h1Dist <= -0.20 &&
                    MathMax(h0, r[1].high) >= fv.ema20M15 - 0.30 * fv.m15AtrPrice &&
                    c0 < fv.ema20M15 && c0 < r[1].low && c0 < o0 && bodyR >= 0.38 && loW0 <= 0.34 &&
                    fv.rsi14M15 >= 34.0 && fv.rsi14M15 <= 58.0)
            {
               double rawSlP = MathMax((MathMax(hi6, fv.ema50M15) - c0) / pip + 0.15 * labAtrP, 1.10 * labAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S19_SELL", "S19_M15_EMA_TRIG", 1, ORDER_TYPE_SELL,
                               ClampSlPips(rawSlP, labAtrP, fv.rollingMedSpread), actRR, 3, "S19_M15TR_SELL", "M15 EMA20 PB + M5 LL Trigger");
            }
         }

         // ============================================================
         // HIGH-FREQUENCY SCALPING PLAYBOOKS (S20..S24, Bits 19..23)
         // Zero H1 ADX/ER bottleneck; compact structural SL/TP turnover
         // ============================================================
         double m1AtrP = MathMax(3.5, fv.m1AtrPips);
         double m1AtrX = m1AtrP * pip;
         double m5ScAtrP = MathMax(5.0, fv.m5AtrPips);
         double m5ScAtrX = m5ScAtrP * pip;
         double scalpRefAtrP = (InpSignalTimeframe == PERIOD_M1) ? MathMax(8.0, 1.8 * m1AtrP) : m5ScAtrP;

         // S20 (Bit 19 = 524288): M15+M5+M1 Ribbon Aligned Micro-Pullback
         if((InpStrategyLabMask & 524288) != 0)
         {
            bool s20BuyCtx  = m5Bull && m15Bull && c0 > fv.ema50M5 && (fv.ema9M1 > fv.ema21M1) && (fv.ema21M1 > fv.ema50M1);
            bool s20SellCtx = m5Bear && m15Bear && c0 < fv.ema50M5 && (fv.ema9M1 < fv.ema21M1) && (fv.ema21M1 < fv.ema50M1);
            double lo5 = MathMin(l0, MathMin(r[1].low, MathMin(r[2].low, MathMin(r[3].low, r[4].low))));
            double hi5 = MathMax(h0, MathMax(r[1].high, MathMax(r[2].high, MathMax(r[3].high, r[4].high))));

            if(s20BuyCtx &&
               MathMin(l0, r[1].low) <= fv.ema9M1 + 0.20 * m1AtrX && l0 >= fv.ema50M1 - 0.35 * m1AtrX &&
               c0 > fv.ema9M1 && c0 > r[1].high && c0 > o0 &&
               bodyR >= 0.42 && upW0 <= 0.28 && fv.rsi14M1 >= 44.0 && fv.rsi14M1 <= 70.0)
            {
               double rawSlP = MathMax((c0 - lo5) / pip + 0.35 * m1AtrP, scalpRefAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S20_BUY", "S20_M1_EMA_MICRO_PB", 3, ORDER_TYPE_BUY,
                               ClampScalpSlPips(rawSlP, scalpRefAtrP, fv.rollingMedSpread), actRR, 4, "S20_M1PB_BUY", "M1 EMA9/21 Micro-Pullback Buy");
            }
            else if(s20SellCtx &&
                    MathMax(h0, r[1].high) >= fv.ema9M1 - 0.20 * m1AtrX && h0 <= fv.ema50M1 + 0.35 * m1AtrX &&
                    c0 < fv.ema9M1 && c0 < r[1].low && c0 < o0 &&
                    bodyR >= 0.42 && loW0 <= 0.28 && fv.rsi14M1 >= 30.0 && fv.rsi14M1 <= 56.0)
            {
               double rawSlP = MathMax((hi5 - c0) / pip + 0.35 * m1AtrP, scalpRefAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S20_SELL", "S20_M1_EMA_MICRO_PB", 3, ORDER_TYPE_SELL,
                               ClampScalpSlPips(rawSlP, scalpRefAtrP, fv.rollingMedSpread), actRR, 4, "S20_M1PB_SELL", "M1 EMA9/21 Micro-Pullback Sell");
            }
         }

         // S21 (Bit 20 = 1048576): M1 6-Bar Micro-Structure Breakout aligned with M5+M15+H1 Bias
         if((InpStrategyLabMask & 1048576) != 0)
         {
            bool boxCompact = ((hi6 - lo6) <= MathMax(2.6 * m1AtrX, 8.0 * pip));
            if(m5Bull && m15Bull && h1Dist >= 0.05 && boxCompact && c0 > hi6 && r[1].close <= hi6 && c0 > o0 &&
               bodyR >= 0.45 && upW0 <= 0.30 && fv.rsi14M1 >= 48.0 && fv.rsi14M1 <= 72.0)
            {
               double rawSlP = MathMax((c0 - lo6) / pip + 0.25 * m1AtrP, scalpRefAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S21_BUY", "S21_M1_MICRO_BREAKOUT", 3, ORDER_TYPE_BUY,
                               ClampScalpSlPips(rawSlP, scalpRefAtrP, fv.rollingMedSpread), actRR, 3, "S21_M1BRK_BUY", "M1 6-Bar Micro-Breakout Buy");
            }
            else if(m5Bear && m15Bear && h1Dist <= -0.05 && boxCompact && c0 < lo6 && r[1].close >= lo6 && c0 < o0 &&
                    bodyR >= 0.45 && loW0 <= 0.30 && fv.rsi14M1 >= 28.0 && fv.rsi14M1 <= 52.0)
            {
               double rawSlP = MathMax((hi6 - c0) / pip + 0.25 * m1AtrP, scalpRefAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S21_SELL", "S21_M1_MICRO_BREAKOUT", 3, ORDER_TYPE_SELL,
                               ClampScalpSlPips(rawSlP, scalpRefAtrP, fv.rollingMedSpread), actRR, 3, "S21_M1BRK_SELL", "M1 6-Bar Micro-Breakout Sell");
            }
         }

         // S22 (Bit 21 = 2097152): M1 BB + RSI Range Mean-Reversion Scalp
         if((InpStrategyLabMask & 2097152) != 0)
         {
            bool m5Balanced = (MathAbs(fv.ema20M5 - fv.ema50M5) <= 1.00 * m5ScAtrX);
            if(m5Balanced && MathMin(l0, r[1].low) <= fv.bbLoM1 && fv.rsi14M1 <= 42.0 &&
               c0 > fv.bbLoM1 && c0 > o0 && bodyR >= 0.32 && upW0 <= 0.35 && h1Dist > -1.50)
            {
               double rawSlP = MathMax((c0 - MathMin(l0, r[1].low)) / pip + 0.35 * m1AtrP, scalpRefAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S22_BUY", "S22_M1_BB_REVERT", 4, ORDER_TYPE_BUY,
                               ClampScalpSlPips(rawSlP, scalpRefAtrP, fv.rollingMedSpread), actRR, 3, "S22_M1BB_BUY", "M1 BB Lower + RSI42 Mean-Reversion Buy");
            }
            else if(m5Balanced && MathMax(h0, r[1].high) >= fv.bbUpM1 && fv.rsi14M1 >= 58.0 &&
                    c0 < fv.bbUpM1 && c0 < o0 && bodyR >= 0.32 && loW0 <= 0.35 && h1Dist < 1.50)
            {
               double rawSlP = MathMax((MathMax(h0, r[1].high) - c0) / pip + 0.35 * m1AtrP, scalpRefAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S22_SELL", "S22_M1_BB_REVERT", 4, ORDER_TYPE_SELL,
                               ClampScalpSlPips(rawSlP, scalpRefAtrP, fv.rollingMedSpread), actRR, 3, "S22_M1BB_SELL", "M1 BB Upper + RSI58 Mean-Reversion Sell");
            }
         }

         // S23 (Bit 22 = 4194304): M1 10-Bar Stop-Hunt Liquidity Sweep & Reclaim
         if((InpStrategyLabMask & 4194304) != 0)
         {
            double hi10 = r[1].high, lo10 = r[1].low;
            for(int i = 2; i <= 10; i++)
            {
               if(r[i].high > hi10) hi10 = r[i].high;
               if(r[i].low  < lo10) lo10 = r[i].low;
            }
            if(h1Dist > -1.80 && l0 < lo10 - 0.10 * m1AtrX && c0 > lo10 && c0 > o0 &&
               loW0 >= 0.35 && upW0 <= 0.30 && fv.rsi14M1 <= 62.0)
            {
               double rawSlP = MathMax((c0 - l0) / pip + 0.30 * m1AtrP, scalpRefAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S23_BUY", "S23_M1_LIQ_SWEEP", 4, ORDER_TYPE_BUY,
                               ClampScalpSlPips(rawSlP, scalpRefAtrP, fv.rollingMedSpread), actRR, 4, "S23_M1SWP_BUY", "M1 10-Bar Liquidity Sweep Reclaim Buy");
            }
            else if(h1Dist < 1.80 && h0 > hi10 + 0.10 * m1AtrX && c0 < hi10 && c0 < o0 &&
                    upW0 >= 0.35 && loW0 <= 0.30 && fv.rsi14M1 >= 38.0)
            {
               double rawSlP = MathMax((h0 - c0) / pip + 0.30 * m1AtrP, scalpRefAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S23_SELL", "S23_M1_LIQ_SWEEP", 4, ORDER_TYPE_SELL,
                               ClampScalpSlPips(rawSlP, scalpRefAtrP, fv.rollingMedSpread), actRR, 4, "S23_M1SWP_SELL", "M1 10-Bar Liquidity Sweep Reclaim Sell");
            }
         }

         // S24 (Bit 23 = 8388608): High-Frequency M5/M15 Pullback Scalper (Zero H1 ADX/ER lag)
         if(rtCfg.enableS24)
         {
            MqlRates rm5[];
            ArraySetAsSeries(rm5, true);
            if(CopyRates(md.SymbolName(), PERIOD_M5, 1, 8, rm5) >= 5)
            {
               double m5Lo3 = MathMin(rm5[0].low, MathMin(rm5[1].low, rm5[2].low));
               double m5Hi3 = MathMax(rm5[0].high, MathMax(rm5[1].high, rm5[2].high));
               bool m5PbBuyZone  = (rm5[0].low  <= fv.ema20M5 + 0.30 * m5ScAtrX || rm5[1].low  <= fv.ema20M5 + 0.30 * m5ScAtrX) &&
                                   (MathMin(rm5[0].low, rm5[1].low) >= fv.ema50M5 - 0.35 * m5ScAtrX);
               bool m5PbSellZone = (rm5[0].high >= fv.ema20M5 - 0.30 * m5ScAtrX || rm5[1].high >= fv.ema20M5 - 0.30 * m5ScAtrX) &&
                                   (MathMax(rm5[0].high, rm5[1].high) <= fv.ema50M5 + 0.35 * m5ScAtrX);

               bool trigBuy24  = (InpSignalTimeframe == PERIOD_M5)
                                 ? (c0 > o0 && c0 > fv.ema9M5 && (c0 > r[1].high || c0 > r[1].open) && bodyR >= 0.35 && upW0 <= 0.35)
                                 : (c0 > o0 && c0 > fv.ema9M1 && c0 > fv.ema9M5 && c0 > r[1].high && bodyR >= 0.38 && upW0 <= 0.35);
               bool trigSell24 = (InpSignalTimeframe == PERIOD_M5)
                                 ? (c0 < o0 && c0 < fv.ema9M5 && (c0 < r[1].low || c0 < r[1].open) && bodyR >= 0.35 && loW0 <= 0.35)
                                 : (c0 < o0 && c0 < fv.ema9M1 && c0 < fv.ema9M5 && c0 < r[1].low && bodyR >= 0.38 && loW0 <= 0.35);

               if(m5Bull && m15Bull && h1Slope >= -0.05 && m5PbBuyZone && trigBuy24 && c0 > fv.ema50M5 && fv.rsi14M15 >= 40.0 && fv.rsi14M15 <= 68.0)
               {
                  double rawSlP = MathMax((c0 - m5Lo3) / pip + 0.20 * m5ScAtrP, m5ScAtrP);
                  if(SlWithinCap(rawSlP))
                     AddCandidate(outCands, cnt, fv, reg, "S24_BUY", "S24_M5_FAST_SCALP", 3, ORDER_TYPE_BUY,
                                  ClampScalpSlPips(rawSlP, m5ScAtrP, fv.rollingMedSpread), actRR, 3, "S24_M5FS_BUY", "Fast M5 EMA9/20 PB Scalper Buy");
               }
               else if(m5Bear && m15Bear && h1Slope <= 0.05 && m5PbSellZone && trigSell24 && c0 < fv.ema50M5 && fv.rsi14M15 >= 32.0 && fv.rsi14M15 <= 60.0)
               {
                  double rawSlP = MathMax((m5Hi3 - c0) / pip + 0.20 * m5ScAtrP, m5ScAtrP);
                  if(SlWithinCap(rawSlP))
                     AddCandidate(outCands, cnt, fv, reg, "S24_SELL", "S24_M5_FAST_SCALP", 3, ORDER_TYPE_SELL,
                                  ClampScalpSlPips(rawSlP, m5ScAtrP, fv.rollingMedSpread), actRR, 3, "S24_M5FS_SELL", "Fast M5 EMA9/20 PB Scalper Sell");
               }
            }
         }

         // S25 (Bit 24 = 16777216): M1 Swing Pullback + HH/LL/Engulfing (S16+S18 DNA unlocked across sessions)
         if(rtCfg.enableS25)
         {
            double lo2 = MathMin(r[1].low, r[2].low);
            double hi2 = MathMax(r[1].high, r[2].high);
            bool trigB25 = (c0 > r[1].high || (r[1].close < r[1].open && c0 > r[1].open)) && c0 > o0 && bodyR >= 0.40 && upW0 <= 0.30;
            bool trigS25 = (c0 < r[1].low  || (r[1].close > r[1].open && c0 < r[1].open)) && c0 < o0 && bodyR >= 0.40 && loW0 <= 0.30;
            bool pbB25   = (lo2 <= fv.ema20M5 + 0.30 * m5ScAtrX || lo2 <= fv.ema21M1 + 0.25 * m1AtrX) &&
                           MathMin(l0, lo2) >= fv.ema50M5 - 0.25 * m5ScAtrX;
            bool pbS25   = (hi2 >= fv.ema20M5 - 0.30 * m5ScAtrX || hi2 >= fv.ema21M1 - 0.25 * m1AtrX) &&
                           MathMax(h0, hi2) <= fv.ema50M5 + 0.25 * m5ScAtrX;

            if(m5Bull && m15Bull && h1Dist >= 0.05 && h1Slope >= -0.03 && pbB25 && trigB25 &&
               c0 > fv.ema20M5 && c0 > fv.ema9M1 && fv.rsi14M15 >= 40.0 && fv.rsi14M15 <= 66.0)
            {
               double rawSlP = MathMax((c0 - MathMin(l0, lo2)) / pip + 0.25 * m1AtrP, scalpRefAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S25_BUY", "S25_M1_TREND_SWING", 3, ORDER_TYPE_BUY,
                               ClampScalpSlPips(rawSlP, scalpRefAtrP, fv.rollingMedSpread), actRR, 4, "S25_SWG_BUY", "M1/M5 EMA20 Swing Pullback Buy");
            }
            else if(m5Bear && m15Bear && h1Dist <= -0.05 && h1Slope <= 0.03 && pbS25 && trigS25 &&
                    c0 < fv.ema20M5 && c0 < fv.ema9M1 && fv.rsi14M15 >= 34.0 && fv.rsi14M15 <= 60.0)
            {
               double rawSlP = MathMax((MathMax(h0, hi2) - c0) / pip + 0.25 * m1AtrP, scalpRefAtrP);
               if(SlWithinCap(rawSlP))
                  AddCandidate(outCands, cnt, fv, reg, "S25_SELL", "S25_M1_TREND_SWING", 3, ORDER_TYPE_SELL,
                               ClampScalpSlPips(rawSlP, scalpRefAtrP, fv.rollingMedSpread), actRR, 4, "S25_SWG_SELL", "M1/M5 EMA20 Swing Pullback Sell");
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
      m_ovMinSlPips    = 0.0;
      m_ovMaxSlPips    = 0.0;
      m_ovTp2R         = 0.0;
   }

   void SetSlTpOverrides(const double minSlPips, const double maxSlPips, const double tp2R)
   {
      m_ovMinSlPips = (minSlPips > 0.0) ? minSlPips : 0.0;
      m_ovMaxSlPips = (maxSlPips > 0.0) ? maxSlPips : 0.0;
      m_ovTp2R      = (tp2R >= 0.30)    ? tp2R      : 0.0;
   }

   int EvaluateCandidates(CMarketDataEngine &md, const QS6FeatureVector &fv, const ENUM_QS6_REGIME reg,
                          QS6SignalCandidate &outCands[], const ENUM_QS6_PACE_MODE paceMode,
                          const QS6RuntimeConfig &rtCfg, const bool fastScanM1 = false)
   {
      ArrayResize(outCands, 0);
      if(!IsXauSymbol(md.SymbolName()))
         return 0;

      if(!fv.valid || reg == REGIME_CHAOTIC_EVENT || (paceMode == QS6_PACE_TARGET_LOCKED && !InpSwitchHighWrAtDailyMax))
         return 0;

      if(InpPureEaBlockHighVol && reg == REGIME_TREND_HIGH_VOL)
         return 0;

      if((!InpAllowAsiaSession && fv.sessionId == SESS_ASIA) ||
         (InpPureEaBlockNyLate && fv.sessionId == SESS_NY_LATE) ||
         fv.sessionId == SESS_ROLLOVER_DEAD ||
         fv.sessionId == SESS_FRIDAY_CUTOFF ||
         fv.sessionId == SESS_WEEKEND)
         return 0;

      if(InpPureEaStartUtcHour > 0 || InpPureEaEndUtcHour < 24 || InpPureEaBlockUtcHourMask != 0)
      {
         MqlDateTime dtUtc;
         TimeToStruct(fv.barCloseUtc, dtUtc);
         int h = dtUtc.hour;
         if(InpPureEaStartUtcHour > 0 || InpPureEaEndUtcHour < 24)
         {
            bool inWin = (InpPureEaStartUtcHour <= InpPureEaEndUtcHour)
                         ? (h >= InpPureEaStartUtcHour && h < InpPureEaEndUtcHour)
                         : (h >= InpPureEaStartUtcHour || h < InpPureEaEndUtcHour);
            if(!inWin)
               return 0;
         }
         if(InpPureEaBlockUtcHourMask != 0 && (InpPureEaBlockUtcHourMask & (1 << h)) != 0)
            return 0;
      }

      if(InpEnableActiveMode)
         return EvaluateActiveMode(md, fv, reg, paceMode, rtCfg, outCands, fastScanM1);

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
                         const ENUM_QS6_PACE_MODE paceMode, const QS6RuntimeConfig &rtCfg,
                         string &stateOut, string &codeOut,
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
         if(md.IsWeekendOnly())
         {
            codeOut      = "WEEKEND_ONLY_STANDBY";
            headlineOut  = "Mode Weekend Only Aktif - Standby Hari Kerja (Aktif Sabtu & Minggu WIB)";
            detailOut    = StringFormat("Pair %s dikonfigurasi aktif khusus akhir pekan (Sabtu 00:00 WIB - Minggu 23:59 WIB). EA otomatis mulai memindai setup saat akhir pekan tiba.", md.SymbolName());
            sessGateOut  = "STANDBY: Khusus Weekend (Sabtu & Minggu)";
            regGateOut   = "STANDBY: Menunggu akhir pekan";
            setupGateOut = "STANDBY: Entry baru dikunci di hari kerja";
         }
         else
         {
            codeOut      = "SESSION_WEEKEND";
            headlineOut  = "Pasar Akhir Pekan Tutup - Menunggu Pembukaan Senin";
            detailOut    = StringFormat("Perdagangan %s tutup pada akhir pekan. EA akan otomatis memindai setup saat sesi pasar aktif kembali.", md.SymbolName());
            sessGateOut  = "WAIT: Pasar tutup (Weekend)";
            regGateOut   = "STANDBY: Menunggu pasar buka";
            setupGateOut = "STANDBY: Tidak memindai setup di akhir pekan";
         }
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
      if(InpPureEaBlockNyLate && fv.sessionId == SESS_NY_LATE)
      {
         stateOut     = "WAIT_SESSION";
         codeOut      = "PURE_EA_NY_LATE_BLOCKED";
         headlineOut  = "Pure EA Standby: Sesi NY Late Diblokir (Filter Phase-5)";
         detailOut    = "Evaluasi Phase-5 menunjukkan sesi NY_LATE cenderung impas (WR 35.7%, PF 1.00). Pure EA menahan entry baru sampai sesi Asia/London berikutnya.";
         sessGateOut  = "BLOCK: Sesi NY_LATE diblokir Pure EA";
         regGateOut   = StringFormat("PASS: Spread %.1fp | ATR M15 %.1fp", fv.spreadPips, fv.m15AtrPips);
         setupGateOut = "STANDBY: Menunggu sesi London / Asia";
         return;
      }
      if(InpPureEaStartUtcHour > 0 || InpPureEaEndUtcHour < 24 || InpPureEaBlockUtcHourMask != 0)
      {
         MqlDateTime dtUtc;
         TimeToStruct(fv.barCloseUtc, dtUtc);
         int h = dtUtc.hour;
         if(InpPureEaStartUtcHour > 0 || InpPureEaEndUtcHour < 24)
         {
            bool inWin = (InpPureEaStartUtcHour <= InpPureEaEndUtcHour)
                         ? (h >= InpPureEaStartUtcHour && h < InpPureEaEndUtcHour)
                         : (h >= InpPureEaStartUtcHour || h < InpPureEaEndUtcHour);
            if(!inWin)
            {
               stateOut     = "WAIT_SESSION";
               codeOut      = "PURE_EA_UTC_HOUR_BLOCKED";
               headlineOut  = StringFormat("Pure EA Standby: Jam %02d UTC di Luar Jendela Aktif (%02d-%02d UTC)", h, InpPureEaStartUtcHour, InpPureEaEndUtcHour);
               detailOut    = StringFormat("Pure EA hanya memindai entry baru pada jam %02d:00 - %02d:00 UTC sesuai hasil optimasi 6 bulan.", InpPureEaStartUtcHour, InpPureEaEndUtcHour);
               sessGateOut  = StringFormat("BLOCK: Jam %02d UTC di luar %02d-%02d UTC", h, InpPureEaStartUtcHour, InpPureEaEndUtcHour);
               regGateOut   = StringFormat("PASS: Spread %.1fp | ATR M15 %.1fp", fv.spreadPips, fv.m15AtrPips);
               setupGateOut = "STANDBY: Menunggu jendela jam aktif UTC";
               return;
            }
         }
         if(InpPureEaBlockUtcHourMask != 0 && (InpPureEaBlockUtcHourMask & (1 << h)) != 0)
         {
            stateOut     = "WAIT_SESSION";
            codeOut      = "PURE_EA_UTC_HOUR_MASK_BLOCKED";
            headlineOut  = StringFormat("Pure EA Standby: Jam %02d UTC Diblokir (Filter Jam Chop/Rollover)", h);
            detailOut    = StringFormat("Jam %02d:00 UTC termasuk jam berkinerja rendah (pre-London chop / London Fix / rollover) sesuai hasil validasi Every-Tick 6 bulan.", h);
            sessGateOut  = StringFormat("BLOCK: Jam %02d UTC diblokir filter HF M1", h);
            regGateOut   = StringFormat("PASS: Spread %.1fp | ATR M15 %.1fp", fv.spreadPips, fv.m15AtrPips);
            setupGateOut = "STANDBY: Menunggu jam aktif berikutnya";
            return;
         }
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
            string evName = "";
            datetime evUtc = 0, resUtc = 0;
            int remMin = 0;
            codeOut = "NEWS_SHIELD_ACTIVE";
            if(md.GetActiveUsdNewsInfo(md.NowUtc(), evName, evUtc, resUtc, remMin))
            {
               string evWib  = md.FormatWibHHMM(evUtc);
               string resWib = md.FormatWibHHMM(resUtc);
               headlineOut = StringFormat("Belum Entry: News Shield — %s (Rilis %s)", evName, evWib);
               detailOut   = StringFormat("Kena berita High-Impact USD: %s (rilis %s). Aturan proteksi -%d menit s/d +%d menit. Bot baru bisa jalan lagi pukul %s (±%d menit lagi).",
                                          evName, evWib, InpNewsBeforeMin, InpNewsAfterMin, resWib, remMin);
               regGateOut  = StringFormat("BLOCK: %s | Jalan lagi %s (±%dm)", evName, resWib, remMin);
            }
            else
            {
               headlineOut = "Belum Entry: News Shield Selesai — Menunggu Candle M5 Berikutnya";
               detailOut   = StringFormat("Jendela News Shield (-%d menit s/d +%d menit) baru saja berakhir. Bot akan kembali memindai entry otomatis saat candle M5 berikutnya close.",
                                          InpNewsBeforeMin, InpNewsAfterMin);
               regGateOut  = "BLOCK: Menunggu candle M5 pasca-news";
            }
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

      if(InpPureEaBlockHighVol && reg == REGIME_TREND_HIGH_VOL)
      {
         stateOut     = "WAIT_REGIME";
         codeOut      = "PURE_EA_HIGH_VOL_BLOCKED";
         headlineOut  = "Pure EA Standby: Rezim TREND_HIGH_VOL Diblokir (Filter Phase-5)";
         detailOut    = "Evaluasi Phase-5 menunjukkan rezim TREND_HIGH_VOL menyumbang drawdown (WR 25%, PF 0.50). Pure EA menunggu volatilitas kembali ke TREND_NORMAL atau RANGE_LOW_VOL.";
         regGateOut   = "BLOCK: Rezim TREND_HIGH_VOL diblokir Pure EA";
         setupGateOut = "STANDBY: Menunggu rezim kondusif";
         return;
      }

      // 3. Detailed Strategy Setup check (Active Mode Primary Engine)
      stateOut = "WAIT_SETUP";
      if(!HasAnyPureEaPlaybookEnabled(rtCfg))
      {
         codeOut      = "ALL_STRATEGIES_OFF";
         headlineOut  = "Semua Strategi Dimatikan - Aktifkan Minimal 1 Strategi di Dashboard";
         detailOut    = "Seluruh playbook Pure EA saat ini berstatus OFF dari kontrol VPS Hub. Nyalakan minimal 1 playbook agar EA kembali memindai sinyal.";
         setupGateOut = "OFF: Semua strategi dimatikan di dashboard";
         return;
      }
      double adxH1    = fv.vals[3] * 50.0;
      double diDiffH1 = fv.vals[4] * 50.0;
      double h1Dist   = fv.vals[0];
      double h1Slope  = fv.vals[1];
      bool   btcHighWrStrict = IsBtcHighWrStrict(rtCfg);
      bool   isStrictGear= (paceMode == QS6_PACE_NORMAL || (paceMode == QS6_PACE_TARGET_LOCKED && InpSwitchHighWrAtDailyMax) || btcHighWrStrict);
      double effAdxMin   = isStrictGear ? MathMax(InpRegimeAdxMin, 16.0) : InpRegimeAdxMin;
      bool   isTurbo     = (paceMode == QS6_PACE_TURBO && rtCfg.turboTrendRelax && !btcHighWrStrict);
      double slopeTol    = isTurbo ? InpPureEaSlopeTol : 0.05;
      bool   needDi      = (InpRequireH1DiAlign || isStrictGear);
      double pip         = md.PipSize();

      if(fv.m15AtrPips < 8.0)
      {
         codeOut      = "ATR_TOO_SMALL";
         headlineOut  = StringFormat("Belum Entry: Range ATR M15 Terlalu Sempit (%.1f pips < 8.0 pips)", fv.m15AtrPips);
         detailOut    = "Ruang gerak harga terlalu kecil untuk menempatkan SL/TP struktural yang sehat.";
         setupGateOut = StringFormat("WAIT: ATR M15 %.1fp < 8.0p", fv.m15AtrPips);
         return;
      }

      if(adxH1 < effAdxMin && !rtCfg.enableS24 && !rtCfg.enableS25)
      {
         codeOut      = "WAIT_ADX_TREND";
         headlineOut  = StringFormat("Belum Entry: Kekuatan Tren H1 Masih Lemah (ADX %.1f < %.1f)", adxH1, effAdxMin);
         detailOut    = StringFormat("Playbook Trend Pullback mewajibkan ADX H1 minimal %.1f (saat ini %.1f) agar tidak entry di pasar sideways.", effAdxMin, adxH1);
         setupGateOut = StringFormat("WAIT: ADX H1 %.1f < %.1f (tren lemah)", adxH1, effAdxMin);
         return;
      }

      bool m15Bull     = (fv.ema20M15 > fv.ema50M15);
      bool m15Bear     = (fv.ema20M15 < fv.ema50M15);
      bool m5Bull      = (fv.ema20M5 > fv.ema50M5);
      bool m5Bear      = (fv.ema20M5 < fv.ema50M5);
      bool h1BullTurbo = (adxH1 >= 15.0 && h1Dist >= 0.35 && h1Slope >= -slopeTol);
      bool h1BearTurbo = (adxH1 >= 15.0 && h1Dist <= -0.35 && h1Slope <=  slopeTol);

      bool trendOkBuy  = (fv.ema20M15 >= fv.ema50M15 && h1Slope >= -slopeTol) ||
                         (isTurbo && InpSignalTimeframe == PERIOD_M5 && m5Bull && h1BullTurbo);
      bool trendOkSell = (fv.ema20M15 <= fv.ema50M15 && h1Slope <=  slopeTol) ||
                         (isTurbo && InpSignalTimeframe == PERIOD_M5 && m5Bear && h1BearTurbo);
      bool allowBuy    = ((!InpActiveRequireTrend) || trendOkBuy)  && (!needDi || diDiffH1 >= -1.0);
      bool allowSell   = ((!InpActiveRequireTrend) || trendOkSell) && (!needDi || diDiffH1 <=  1.0);

      bool pbB1BullAlign = (allowBuy  && h1Dist >= InpRegimeH1DistMin  && h1Slope >= 0.0 && m15Bull);
      bool pbB2BullAlign = (allowBuy  && InpSignalTimeframe == PERIOD_M5 && m5Bull && (m15Bull || (isTurbo && h1BullTurbo)));
      bool pbB1BearAlign = (allowSell && h1Dist <= -InpRegimeH1DistMin && h1Slope <= 0.0 && m15Bear);
      bool pbB2BearAlign = (allowSell && InpSignalTimeframe == PERIOD_M5 && m5Bear && (m15Bear || (isTurbo && h1BearTurbo)));

      bool bullTrendReady = (pbB1BullAlign || pbB2BullAlign);
      bool bearTrendReady = (pbB1BearAlign || pbB2BearAlign);

      if(!bullTrendReady && !bearTrendReady)
      {
         codeOut      = "TREND_ALIGNMENT_CONFLICT";
         headlineOut  = "Belum Entry: Arah Tren H1, M15, dan M5 Belum Selaras (Filter Anti-Lawan Arah)";
         detailOut    = StringFormat("Struktur saat ini berlawanan arah: H1 Dist %+.2f ATR, H1 Slope %+.2f (batas %+.2f), EMA20/50 M15 %s, EMA20/50 M5 %s (ADX %.1f). Menunggu keselarasan minimal 2 timeframe.",
                                     h1Dist, h1Slope, slopeTol, (m15Bull ? "BULL" : "BEAR"), (fv.ema20M5 >= fv.ema50M5 ? "BULL" : "BEAR"), adxH1);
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
         bool inZoneM15 = (pbB1BullAlign && l0 <= fv.ema20M15 + 0.35 * fv.m15AtrPrice);
         bool inZoneM5  = (pbB2BullAlign && l0 <= fv.ema20M5 + 0.25 * m5AtrX);
         if(!inZoneM15 && !inZoneM5)
         {
            double refEma = pbB2BullAlign ? fv.ema20M5 : fv.ema20M15;
            double distP  = MathMax(0.0, (l0 - refEma) / pip);
            codeOut      = "WAIT_PULLBACK_BUY_ZONE";
            headlineOut  = StringFormat("Belum Entry: Tren BULLISH Valid - Menunggu Harga Pullback Turun ke Zona EMA20 (%.1f pips lagi)", distP);
            detailOut    = StringFormat("Tren Bullish selaras (ADX H1 %.1f, Slope %+.2f), tetapi harga penutupan %.2f masih berada di atas zona beli EMA20 (M5 %.2f / M15 %.2f). EA tidak mengejar pucuk.",
                                        adxH1, h1Slope, c0, fv.ema20M5, fv.ema20M15);
            setupGateOut = StringFormat("WAIT: Tren BULL siap, tunggu koreksi ke EMA20 (jarak %.1fp)", distP);
            return;
         }
         double buyRsiMin = inZoneM15 ? 38.0 : 42.0;
         if(fv.rsi14M15 < buyRsiMin || fv.rsi14M15 > 68.0)
         {
            codeOut      = "WAIT_RSI_BUY_RANGE";
            headlineOut  = StringFormat("Belum Entry: Harga di Zona Beli EMA20, Namun RSI M15 (%.1f) di Luar Batas Ideal (%.0f-68)", fv.rsi14M15, buyRsiMin);
            detailOut    = StringFormat("Harga sudah menyentuh zona EMA20 Bullish, tetapi RSI M15 %.1f menunjukkan kondisi %s sehingga entry BUY ditahan.",
                                        fv.rsi14M15, (fv.rsi14M15 > 68.0 ? "overbought (rawan pucuk)" : "pelemahan ekstrem"));
            setupGateOut = StringFormat("WAIT: RSI M15 %.1f di luar rentang BUY %.0f-68", fv.rsi14M15, buyRsiMin);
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
      bool inZoneM15S = (pbB1BearAlign && h0 >= fv.ema20M15 - 0.35 * fv.m15AtrPrice);
      bool inZoneM5S  = (pbB2BearAlign && h0 >= fv.ema20M5 - 0.25 * m5AtrX);
      if(!inZoneM15S && !inZoneM5S)
      {
         double refEmaS = pbB2BearAlign ? fv.ema20M5 : fv.ema20M15;
         double distPS  = MathMax(0.0, (refEmaS - h0) / pip);
         codeOut      = "WAIT_PULLBACK_SELL_ZONE";
         headlineOut  = StringFormat("Belum Entry: Tren BEARISH Valid - Menunggu Harga Pullback Naik ke Zona EMA20 (%.1f pips lagi)", distPS);
         detailOut    = StringFormat("Tren Bearish selaras (ADX H1 %.1f, Slope %+.2f), tetapi harga %.2f masih berada di bawah zona jual EMA20 (M5 %.2f / M15 %.2f). EA tidak sell di dasar lembah.",
                                     adxH1, h1Slope, c0, fv.ema20M5, fv.ema20M15);
         setupGateOut = StringFormat("WAIT: Tren BEAR siap, tunggu pullback ke EMA20 (jarak %.1fp)", distPS);
         return;
      }
      double sellRsiMax = inZoneM15S ? 62.0 : 58.0;
      if(fv.rsi14M15 < 32.0 || fv.rsi14M15 > sellRsiMax)
      {
         codeOut      = "WAIT_RSI_SELL_RANGE";
         headlineOut  = StringFormat("Belum Entry: Harga di Zona Jual EMA20, Namun RSI M15 (%.1f) di Luar Batas Ideal (32-%.0f)", fv.rsi14M15, sellRsiMax);
         detailOut    = StringFormat("Harga sudah menyentuh zona EMA20 Bearish, tetapi RSI M15 %.1f menunjukkan kondisi %s sehingga entry SELL ditahan.",
                                     fv.rsi14M15, (fv.rsi14M15 < 32.0 ? "oversold (rawan pantul)" : "tekanan beli tinggi"));
         setupGateOut = StringFormat("WAIT: RSI M15 %.1f di luar rentang SELL 32-%.0f", fv.rsi14M15, sellRsiMax);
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
