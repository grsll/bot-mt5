//+------------------------------------------------------------------+
//|                                                  QualityGate.mqh |
//|   [6] Pure EA Deterministic Confluence & Anti-Chasing Engine     |
//|       Replaces ML Sidecar with Fast Structural Quality Scoring   |
//+------------------------------------------------------------------+
#ifndef __QS6_QUALITY_GATE_MQH__
#define __QS6_QUALITY_GATE_MQH__

#include "Config.mqh"
#include "Types.mqh"
#include "MarketDataEngine.mqh"

struct QS6PlaybookGuard
{
   string   playbook;
   int      consecLosses;
   datetime cooldownUntilUtc;
};

struct QS6AdaptivePbAdj
{
   string playbook;
   double adj;
};

struct QS6AdaptiveProfile
{
   bool             enabled;
   long             updatedUtc;
   double           sessThr[4];   // 0=ASIA, 1=LONDON, 2=OVERLAP, 3=NY
   double           hourThr[24];  // WIB hour 00..23
   QS6AdaptivePbAdj pbAdjs[];
   int              pbCount;
   QS6AdaptivePbAdj pbRegAdjs[];  // key = "<PLAYBOOK>_<TREND|RANGE>"
   int              pbRegCount;
   string           mlAdvDir;     // "BUY" / "SELL" from validated ML Center advisory
   double           mlAdvBonus;   // 0..4 pts gentle nudge
   datetime         mlAdvExpUtc;
   datetime         lastLoadUtc;
};

class CQualityGate
{
private:
   QS6PlaybookGuard   m_pbGuards[];
   int                m_pbGuardCount;
   QS6AdaptiveProfile m_adaptive;

   void ResetAdaptiveProfile()
   {
      m_adaptive.enabled     = false;
      m_adaptive.updatedUtc  = 0;
      m_adaptive.pbCount     = 0;
      m_adaptive.pbRegCount  = 0;
      m_adaptive.mlAdvDir    = "";
      m_adaptive.mlAdvBonus  = 0.0;
      m_adaptive.mlAdvExpUtc = 0;
      m_adaptive.lastLoadUtc = 0;
      ArrayResize(m_adaptive.pbAdjs, 0);
      ArrayResize(m_adaptive.pbRegAdjs, 0);
      ArrayInitialize(m_adaptive.sessThr, 0.0);
      ArrayInitialize(m_adaptive.hourThr, 0.0);
   }

   double GetAdaptivePlaybookAdj(const string pb) const
   {
      if(!m_adaptive.enabled) return 0.0;
      for(int i = 0; i < m_adaptive.pbCount; i++)
      {
         if(m_adaptive.pbAdjs[i].playbook == pb)
            return MathMax(-8.0, MathMin(6.0, m_adaptive.pbAdjs[i].adj));
      }
      return 0.0;
   }

   double GetAdaptivePlaybookRegimeAdj(const string pb, const ENUM_QS6_REGIME reg) const
   {
      if(!m_adaptive.enabled || m_adaptive.pbRegCount <= 0) return 0.0;
      string regGrp = (reg == REGIME_TREND_NORMAL || reg == REGIME_TREND_HIGH_VOL) ? "TREND"
                    : (reg == REGIME_RANGE_LOW_VOL ? "RANGE" : "");
      if(StringLen(regGrp) == 0) return 0.0;
      string fullKey = pb + "_" + regGrp;
      for(int i = 0; i < m_adaptive.pbRegCount; i++)
      {
         if(m_adaptive.pbRegAdjs[i].playbook == fullKey)
            return MathMax(-4.0, MathMin(4.0, m_adaptive.pbRegAdjs[i].adj));
      }
      return 0.0;
   }

   double GetAdaptiveSessionThr(const ENUM_QS6_SESSION sess) const
   {
      if(!m_adaptive.enabled) return 0.0;
      if(sess == SESS_ASIA)           return m_adaptive.sessThr[0];
      if(sess == SESS_LONDON_OPEN)    return m_adaptive.sessThr[1];
      if(sess == SESS_LDN_NY_OVERLAP) return m_adaptive.sessThr[2];
      if(sess == SESS_NY_LATE)        return m_adaptive.sessThr[3];
      return 0.0;
   }

   int FindOrAddPlaybook(const string pb)
   {
      for(int i = 0; i < m_pbGuardCount; i++)
      {
         if(m_pbGuards[i].playbook == pb)
            return i;
      }
      ArrayResize(m_pbGuards, m_pbGuardCount + 1);
      m_pbGuards[m_pbGuardCount].playbook         = pb;
      m_pbGuards[m_pbGuardCount].consecLosses     = 0;
      m_pbGuards[m_pbGuardCount].cooldownUntilUtc = 0;
      m_pbGuardCount++;
      return m_pbGuardCount - 1;
   }

   void SaveGuards() const
   {
      if(MQLInfoInteger(MQL_TESTER)) return;
      int fh = FileOpen(Qs6File("pb_guards.txt"), FILE_WRITE | FILE_TXT | FILE_ANSI);
      if(fh == INVALID_HANDLE) return;
      for(int i = 0; i < m_pbGuardCount; i++)
      {
         FileWriteString(fh, StringFormat("%s;%d;%I64d\n",
                                          m_pbGuards[i].playbook,
                                          m_pbGuards[i].consecLosses,
                                          (long)m_pbGuards[i].cooldownUntilUtc));
      }
      FileClose(fh);
   }

   void LoadGuards()
   {
      if(MQLInfoInteger(MQL_TESTER) || !FileIsExist(Qs6File("pb_guards.txt"))) return;
      int fh = FileOpen(Qs6File("pb_guards.txt"), FILE_READ | FILE_TXT | FILE_ANSI);
      if(fh == INVALID_HANDLE) return;
      while(!FileIsEnding(fh))
      {
         string line = FileReadString(fh);
         StringTrimLeft(line);
         StringTrimRight(line);
         if(StringLen(line) == 0) continue;
         string parts[];
         if(StringSplit(line, ';', parts) < 3) continue;
         int idx = FindOrAddPlaybook(parts[0]);
         m_pbGuards[idx].consecLosses     = (int)StringToInteger(parts[1]);
         m_pbGuards[idx].cooldownUntilUtc = (datetime)StringToInteger(parts[2]);
      }
      FileClose(fh);
   }

public:
   void Init()
   {
      m_pbGuardCount = 0;
      ArrayResize(m_pbGuards, 0);
      LoadGuards();
      ResetAdaptiveProfile();
      LoadAdaptiveProfile(true);
   }

   void LoadAdaptiveProfile(const bool force = false)
   {
      if(MQLInfoInteger(MQL_TESTER)) return;
      datetime nowGmt = TimeGMT();
      if(nowGmt <= 0) nowGmt = TimeCurrent();
      if(!force && m_adaptive.lastLoadUtc > 0 && (nowGmt - m_adaptive.lastLoadUtc) < 30)
         return;
      m_adaptive.lastLoadUtc = nowGmt;

      string adapFile = Qs6File("adaptive_profile.txt");
      if(!FileIsExist(adapFile))
         return;
      int fh = FileOpen(adapFile, FILE_READ | FILE_TXT | FILE_ANSI);
      if(fh == INVALID_HANDLE) return;

      bool nextEnabled = false;
      long nextUpdated = 0;
      double nextSess[4];
      double nextHour[24];
      ArrayInitialize(nextSess, 0.0);
      ArrayInitialize(nextHour, 0.0);
      QS6AdaptivePbAdj nextPbs[];
      int nextPbCnt = 0;
      QS6AdaptivePbAdj nextPbRegs[];
      int nextPbRegCnt = 0;
      string   nextAdvDir = "";
      double   nextAdvBonus = 0.0;
      datetime nextAdvExp = 0;

      while(!FileIsEnding(fh))
      {
         string line = FileReadString(fh);
         StringTrimLeft(line);
         StringTrimRight(line);
         if(StringLen(line) == 0 || StringGetCharacter(line, 0) == '#') continue;
         int eq = StringFind(line, "=");
         if(eq <= 0) continue;
         string k = StringSubstr(line, 0, eq);
         string v = StringSubstr(line, eq + 1);
         StringTrimLeft(k); StringTrimRight(k);
         StringTrimLeft(v); StringTrimRight(v);

         if(k == "enabled")                nextEnabled = (StringToInteger(v) != 0);
         else if(k == "updated_utc")       nextUpdated = (long)StringToInteger(v);
         else if(k == "sess_thr_ASIA")     nextSess[0] = MathMax(-5.0, MathMin(10.0, StringToDouble(v)));
         else if(k == "sess_thr_LONDON")   nextSess[1] = MathMax(-5.0, MathMin(10.0, StringToDouble(v)));
         else if(k == "sess_thr_OVERLAP")  nextSess[2] = MathMax(-5.0, MathMin(10.0, StringToDouble(v)));
         else if(k == "sess_thr_NY")       nextSess[3] = MathMax(-5.0, MathMin(10.0, StringToDouble(v)));
         else if(StringFind(k, "hour_thr_") == 0)
         {
            int hh = (int)StringToInteger(StringSubstr(k, 9));
            if(hh >= 0 && hh < 24)
               nextHour[hh] = MathMax(-5.0, MathMin(12.0, StringToDouble(v)));
         }
         else if(k == "ml_adv_dir")        { StringToUpper(v); nextAdvDir = v; }
         else if(k == "ml_adv_bonus")      nextAdvBonus = MathMax(0.0, MathMin(4.0, StringToDouble(v)));
         else if(k == "ml_adv_exp")        nextAdvExp = (datetime)StringToInteger(v);
         else if(StringFind(k, "pb_reg_adj_") == 0)
         {
            string pbRegKey = StringSubstr(k, 11);
            if(StringLen(pbRegKey) > 0)
            {
               ArrayResize(nextPbRegs, nextPbRegCnt + 1);
               nextPbRegs[nextPbRegCnt].playbook = pbRegKey;
               nextPbRegs[nextPbRegCnt].adj      = MathMax(-4.0, MathMin(4.0, StringToDouble(v)));
               nextPbRegCnt++;
            }
         }
         else if(StringFind(k, "pb_adj_") == 0)
         {
            string pb = StringSubstr(k, 7);
            if(StringLen(pb) > 0)
            {
               ArrayResize(nextPbs, nextPbCnt + 1);
               nextPbs[nextPbCnt].playbook = pb;
               nextPbs[nextPbCnt].adj      = MathMax(-8.0, MathMin(6.0, StringToDouble(v)));
               nextPbCnt++;
            }
         }
      }
      FileClose(fh);

      m_adaptive.enabled    = nextEnabled;
      m_adaptive.updatedUtc = nextUpdated;
      for(int i = 0; i < 4; i++)  m_adaptive.sessThr[i] = nextSess[i];
      for(int h = 0; h < 24; h++) m_adaptive.hourThr[h] = nextHour[h];
      m_adaptive.pbCount = nextPbCnt;
      ArrayResize(m_adaptive.pbAdjs, nextPbCnt);
      for(int p = 0; p < nextPbCnt; p++) m_adaptive.pbAdjs[p] = nextPbs[p];
      m_adaptive.pbRegCount = nextPbRegCnt;
      ArrayResize(m_adaptive.pbRegAdjs, nextPbRegCnt);
      for(int r = 0; r < nextPbRegCnt; r++) m_adaptive.pbRegAdjs[r] = nextPbRegs[r];
      m_adaptive.mlAdvDir    = nextAdvDir;
      m_adaptive.mlAdvBonus  = nextAdvBonus;
      m_adaptive.mlAdvExpUtc = nextAdvExp;
   }

   double GetAdaptiveThresholdDeltaPct(const ENUM_QS6_SESSION sess, const datetime utcNow) const
   {
      if(!m_adaptive.enabled) return 0.0;
      long wibSec = ((long)utcNow + 25200) % 86400;
      if(wibSec < 0) wibSec += 86400;
      int wibHour = (int)(wibSec / 3600);
      if(wibHour < 0 || wibHour >= 24) wibHour = 0;
      return MathMax(-5.0, MathMin(15.0, GetAdaptiveSessionThr(sess) + m_adaptive.hourThr[wibHour]));
   }

   bool IsAdaptiveEnabled() const { return m_adaptive.enabled; }

   void OnPlaybookClosed(const string playbook, const double rMult, const datetime utcNow)
   {
      if(StringLen(playbook) == 0) return;
      int idx = FindOrAddPlaybook(playbook);
      if(rMult < -0.25)
      {
         m_pbGuards[idx].consecLosses++;
         if(InpPlaybookSlPauseCount > 0 && m_pbGuards[idx].consecLosses >= InpPlaybookSlPauseCount)
         {
            m_pbGuards[idx].cooldownUntilUtc = utcNow + InpPlaybookSlPauseMin * 60;
            PrintFormat("[QS6_PB_GUARD] %s paused %dm after %d consec losses",
                        playbook, InpPlaybookSlPauseMin, m_pbGuards[idx].consecLosses);
         }
      }
      else if(rMult > 0.10)
      {
         m_pbGuards[idx].consecLosses     = 0;
         m_pbGuards[idx].cooldownUntilUtc = 0;
      }
      SaveGuards();
   }

   int GetPlaybookCooldownSec(const string playbook, const datetime utcNow) const
   {
      for(int i = 0; i < m_pbGuardCount; i++)
      {
         if(m_pbGuards[i].playbook == playbook)
         {
            if(m_pbGuards[i].cooldownUntilUtc > utcNow)
               return (int)(m_pbGuards[i].cooldownUntilUtc - utcNow);
            return 0;
         }
      }
      return 0;
   }

   double GetMinThreshold(const ENUM_QS6_PACE_MODE paceMode) const
   {
      if(!InpEnableDailyPacing) return InpQualityMinScoreTurbo / 100.0;
      if(paceMode == QS6_PACE_NORMAL || (paceMode == QS6_PACE_TARGET_LOCKED && InpSwitchHighWrAtDailyMax))
         return InpQualityMinScoreNormal / 100.0;
      if(paceMode == QS6_PACE_BOOST)  return InpQualityMinScoreBoost  / 100.0;
      return InpQualityMinScoreTurbo / 100.0;
   }

   double GetM1FastThreshold(const ENUM_QS6_PACE_MODE paceMode) const
   {
      if(paceMode == QS6_PACE_NORMAL || (paceMode == QS6_PACE_TARGET_LOCKED && InpSwitchHighWrAtDailyMax))
         return InpQualityMinM1FastNorm / 100.0;
      return InpQualityMinM1Fast / 100.0;
   }

   bool Evaluate(CMarketDataEngine &md, const QS6FeatureVector &fv, const QS6SignalCandidate &sig,
                 const int agreeingCount, const ENUM_QS6_PACE_MODE paceMode,
                 const datetime utcNow, QS6MLResponse &out,
                 const bool fastScanM1 = false, const double minThresholdOverride = 0.0,
                 const bool enforceOverrideFloor = false)
   {
      ZeroMemory(out);
      out.ok                = true;
      out.modelId           = fastScanM1 ? "PURE_EA_V6.1_M1FAST" : "PURE_EA_V6.1";
      double baseThr        = fastScanM1 ? GetM1FastThreshold(paceMode) : GetMinThreshold(paceMode);
      out.decisionThreshold = (minThresholdOverride > baseThr) ? minThresholdOverride : baseThr;
      out.suggestedEdgeMult = 1.0;
      out.expiresUtc        = utcNow + (fastScanM1 ? 60 : 300);
      out.errorReason       = "";

      // 1. Per-playbook streak cooldown guard
      int pbCool = GetPlaybookCooldownSec(sig.playbook, utcNow);
      if(pbCool > 0)
      {
         out.rawScore       = 0.0;
         out.calibratedProb = 0.0;
         out.verdict        = "VETO";
         out.errorReason    = StringFormat("PLAYBOOK_COOLDOWN_%dm", (pbCool + 59) / 60);
         return true;
      }

      // 2. Spread-to-SL cost efficiency hard guard
      double spreadRatio = (sig.slPips > 1e-6) ? (fv.spreadPips / sig.slPips) : 1.0;
      if(InpMaxSpreadToSlRatio > 0.0 && spreadRatio > InpMaxSpreadToSlRatio)
      {
         out.rawScore       = 0.15;
         out.calibratedProb = 0.15;
         out.verdict        = "VETO";
         out.errorReason    = StringFormat("SPREAD_COST_HIGH(%.1f%%>%.0f%%)", spreadRatio * 100.0, InpMaxSpreadToSlRatio * 100.0);
         return true;
      }

      // 3. Signal bar anti-chasing & exhaustion checks
      MqlRates r[];
      ArraySetAsSeries(r, true);
      int barShift = fastScanM1 ? 0 : 1;
      if(CopyRates(md.SymbolName(), InpSignalTimeframe, barShift, 3, r) < 2)
      {
         out.rawScore       = 0.50;
         out.calibratedProb = 0.50;
         out.verdict        = "VETO";
         out.errorReason    = "NO_BAR_DATA";
         return true;
      }

      bool isBuy = (sig.orderType == ORDER_TYPE_BUY);

      // 3B. M1 Fast-Scan confirmation candle guard: require closed M1 momentum bar aligned with signal
      if(fastScanM1)
      {
         MqlRates m1[];
         ArraySetAsSeries(m1, true);
         if(CopyRates(md.SymbolName(), PERIOD_M1, 1, 2, m1) < 1)
         {
            out.rawScore       = 0.40;
            out.calibratedProb = 0.40;
            out.verdict        = "VETO";
            out.errorReason    = "NO_M1_DATA";
            return true;
         }
         double m1Rng  = MathMax(1e-6, m1[0].high - m1[0].low);
         double m1Body = MathAbs(m1[0].close - m1[0].open) / m1Rng;
         double m1OppW = isBuy
                         ? ((m1[0].high - MathMax(m1[0].open, m1[0].close)) / m1Rng)
                         : ((MathMin(m1[0].open, m1[0].close) - m1[0].low) / m1Rng);
         bool m1DirOk  = isBuy ? (m1[0].close > m1[0].open) : (m1[0].close < m1[0].open);
         if(!m1DirOk || m1Body < 0.30 || m1OppW > 0.40)
         {
            out.rawScore       = 0.35;
            out.calibratedProb = 0.35;
            out.verdict        = "VETO";
            out.errorReason    = StringFormat("M1_UNCONFIRMED(body=%.0f%%,wick=%.0f%%)", m1Body * 100.0, m1OppW * 100.0);
            return true;
         }
      }

      double c0   = r[0].close, o0 = r[0].open, h0 = r[0].high, l0 = r[0].low;
      double rng0 = MathMax(1e-6, h0 - l0);
      double bodyR = MathAbs(c0 - o0) / rng0;
      double upW0  = (h0 - MathMax(o0, c0)) / rng0;
      double loW0  = (MathMin(o0, c0) - l0) / rng0;

      double refAtr = (InpSignalTimeframe == PERIOD_M1 && fv.m1AtrPrice > 0.0)
                      ? MathMax(0.45, fv.m1AtrPrice)
                      : ((InpSignalTimeframe == PERIOD_M5 && fv.m5AtrPrice > 0.0)
                         ? fv.m5AtrPrice
                         : (0.55 * fv.m15AtrPrice));
      if(refAtr <= 1e-6) refAtr = 1.50;

      double refEma = (InpSignalTimeframe == PERIOD_M1 && fv.ema21M1 > 0.0)
                      ? fv.ema21M1
                      : ((InpSignalTimeframe == PERIOD_M5 && fv.ema20M5 > 0.0) ? fv.ema20M5 : fv.ema20M15);
      double emaDistAtr = MathAbs(c0 - refEma) / refAtr;
      double barRngAtr  = rng0 / refAtr;

      // Hard anti-chasing guard: reject entry if bar closed too far from EMA20
      if(InpMaxEmaChaseAtr > 0.0 && emaDistAtr > InpMaxEmaChaseAtr)
      {
         out.rawScore       = 0.25;
         out.calibratedProb = 0.25;
         out.verdict        = "VETO";
         out.errorReason    = StringFormat("ANTI_CHASE_DIST(%.2fATR>%.2f)", emaDistAtr, InpMaxEmaChaseAtr);
         return true;
      }

      // Hard exhaustion/climax bar guard: reject giant spike bars that snap back
      if(InpMaxBarRangeAtr > 0.0 && barRngAtr > InpMaxBarRangeAtr)
      {
         out.rawScore       = 0.28;
         out.calibratedProb = 0.28;
         out.verdict        = "VETO";
         out.errorReason    = StringFormat("CLIMAX_BAR(%.2fATR>%.2f)", barRngAtr, InpMaxBarRangeAtr);
         return true;
      }

      // Hard adverse rejection wick guard
      double oppWick = isBuy ? upW0 : loW0;
      if(oppWick > 0.42)
      {
         out.rawScore       = 0.30;
         out.calibratedProb = 0.30;
         out.verdict        = "VETO";
         out.errorReason    = StringFormat("ADVERSE_WICK(%.0f%%)", oppWick * 100.0);
         return true;
      }

      // 4. Deterministic 0-100 Confluence Quality Scoring
      double score = 0.0;
      double h1Dist   = fv.vals[0];
      double h1Slope  = fv.vals[1];
      double adxH1    = fv.vals[3] * 50.0;
      double diDiffH1 = fv.vals[4] * 50.0;
      double atrRatio = fv.vals[19];

      // (A)+(B) Structural Context Scoring: 45 pts max
      if(sig.playbookCode == 3)
      {
         // Fast M1/M5 Trend Scalper scoring: M5 trend + M15 alignment + M1 EMA9/21 & RSI momentum
         bool m5Aligned  = isBuy ? (fv.ema20M5 > fv.ema50M5) : (fv.ema20M5 < fv.ema50M5);
         bool m15Aligned = isBuy ? (fv.ema20M15 > fv.ema50M15) : (fv.ema20M15 < fv.ema50M15);
         bool m1Aligned  = isBuy ? (fv.ema9M1 > fv.ema21M1) : (fv.ema9M1 < fv.ema21M1);
         bool rsiMom     = isBuy ? (fv.rsi14M1 >= 48.0 && fv.rsi14M1 <= 70.0) : (fv.rsi14M1 >= 30.0 && fv.rsi14M1 <= 52.0);
         if(m5Aligned)  score += 15.0;
         if(m15Aligned) score += 10.0;
         if(m1Aligned)  score += 12.0;
         if(rsiMom)     score += 8.0;
      }
      else if(sig.playbookCode == 4)
      {
         // M1 Range Mean-Reversion & Liquidity Sweep scoring: reversal extremity + non-runaway M5
         double m5GapAtr = MathAbs(fv.ema20M5 - fv.ema50M5) / MathMax(0.20, fv.m5AtrPrice);
         bool bbExtreme  = isBuy ? (l0 <= fv.bbLoM1 + 0.20 * refAtr || fv.rsi14M1 <= 42.0)
                                 : (h0 >= fv.bbUpM1 - 0.20 * refAtr || fv.rsi14M1 >= 58.0);
         bool revWick    = isBuy ? (loW0 >= 0.30) : (upW0 >= 0.30);
         if(bbExtreme)          score += 20.0;
         if(revWick)            score += 10.0;
         if(m5GapAtr <= 1.00)   score += 10.0;
         if(bodyR >= 0.32)      score += 5.0;
      }
      else
      {
         // (A) HTF Trend Alignment: up to 25 pts
         if(isBuy)
         {
            if(h1Dist >= 0.35)      score += 10.0;
            else if(h1Dist >= 0.10) score += 5.0;
            if(h1Slope >= 0.05)     score += 8.0;
            else if(h1Slope >= 0.0) score += 4.0;
            if(fv.ema20M15 > fv.ema50M15) score += 7.0;
         }
         else
         {
            if(h1Dist <= -0.35)      score += 10.0;
            else if(h1Dist <= -0.10) score += 5.0;
            if(h1Slope <= -0.05)     score += 8.0;
            else if(h1Slope <= 0.0)  score += 4.0;
            if(fv.ema20M15 < fv.ema50M15) score += 7.0;
         }

         // (B) Trend Strength & DI Alignment: up to 20 pts
         if(adxH1 >= 18.0 && adxH1 <= 50.0)      score += 12.0;
         else if(adxH1 >= 13.0)                  score += 7.0;
         if((isBuy && diDiffH1 >= 2.0) || (!isBuy && diDiffH1 <= -2.0))
            score += 8.0;
         else if((isBuy && diDiffH1 >= -1.0) || (!isBuy && diDiffH1 <= 1.0))
            score += 4.0;
      }

      // (C) Pullback / Value Proximity to EMA20: up to 20 pts
      if(emaDistAtr <= 0.65)      score += 20.0;
      else if(emaDistAtr <= 1.00) score += 14.0;
      else if(emaDistAtr <= 1.40) score += 8.0;

      // (D) Candle Momentum & Cleanliness: up to 15 pts
      if(bodyR >= 0.50)      score += 10.0;
      else if(bodyR >= 0.35) score += 6.0;
      else if(bodyR >= 0.25) score += 3.0;
      if(oppWick <= 0.22)      score += 5.0;
      else if(oppWick <= 0.32) score += 3.0;

      // (E) Volatility & Spread Cost Efficiency: up to 10 pts
      if(spreadRatio <= 0.08)      score += 5.0;
      else if(spreadRatio <= 0.13) score += 3.0;
      if(atrRatio >= 0.65 && atrRatio <= 1.80)      score += 5.0;
      else if(atrRatio >= 0.45 && atrRatio <= 2.30) score += 2.0;

      // (F) Multi-Playbook Confluence Bonus: up to 10 pts
      if(agreeingCount >= 2)
         score += 10.0;

      // (G) Adaptive EA Learner v2 Adjustments (Playbook + Strategy×Regime + ML Center advisory + Session/WIB-hour gate)
      LoadAdaptiveProfile(false);
      double adapPbAdj    = GetAdaptivePlaybookAdj(sig.playbook);
      double adapPbRegAdj = GetAdaptivePlaybookRegimeAdj(sig.playbook, sig.regime);
      double mlAdvAdj     = (m_adaptive.enabled && m_adaptive.mlAdvBonus > 0.0 &&
                             m_adaptive.mlAdvExpUtc > utcNow && sig.direction == m_adaptive.mlAdvDir)
                            ? m_adaptive.mlAdvBonus : 0.0;
      double totalScoreAdj = MathMax(-8.0, MathMin(8.0, adapPbAdj + adapPbRegAdj + mlAdvAdj));
      double adapThrDeltaPct = GetAdaptiveThresholdDeltaPct(fv.sessionId, utcNow);
      if(m_adaptive.enabled)
      {
         score = MathMax(0.0, MathMin(100.0, score + totalScoreAdj));
         if(MathAbs(adapThrDeltaPct) > 0.01)
         {
            double thrFloor = (enforceOverrideFloor && minThresholdOverride > 0.0)
                              ? MathMax(0.52, minThresholdOverride)
                              : 0.52;
            out.decisionThreshold = MathMax(thrFloor, MathMin(0.88, out.decisionThreshold + adapThrDeltaPct / 100.0));
         }
      }

      double normScore = MathMax(0.0, MathMin(1.0, score / 100.0));
      out.rawScore       = normScore;
      out.calibratedProb = normScore;

      // Edge multiplier for dynamic risk sizing if fixed lot is turned off
      if(normScore >= 0.78)      out.suggestedEdgeMult = 1.15;
      else if(normScore >= 0.65) out.suggestedEdgeMult = 1.00;
      else                       out.suggestedEdgeMult = 0.85;

      string adapTag = (m_adaptive.enabled && (MathAbs(totalScoreAdj) > 0.01 || MathAbs(adapThrDeltaPct) > 0.01))
                       ? StringFormat(",Adap=%+.0f/Thr%+.0f%%", totalScoreAdj, adapThrDeltaPct)
                       : "";

      if(normScore >= out.decisionThreshold)
      {
         out.verdict     = "ALLOW";
         out.errorReason = StringFormat("Q=%.0f%% (EMA=%.2fATR,Body=%.0f%%,Conf=%d%s)",
                                        score, emaDistAtr, bodyR * 100.0, agreeingCount, adapTag);
      }
      else
      {
         out.verdict     = "VETO";
         out.errorReason = StringFormat("QUALITY_LOW(%.0f%%<%.0f%%|EMA=%.2fATR,ADX=%.1f%s)",
                                        score, out.decisionThreshold * 100.0, emaDistAtr, adxH1, adapTag);
      }
      return true;
   }
};

#endif
