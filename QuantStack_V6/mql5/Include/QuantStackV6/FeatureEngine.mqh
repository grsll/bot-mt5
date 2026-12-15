//+------------------------------------------------------------------+
//|                                                FeatureEngine.mqh |
//|   [2] Causal 28-Feature Extractor Matching Python Canonical Spec |
//+------------------------------------------------------------------+
#ifndef __QS6_FEATURE_ENGINE_MQH__
#define __QS6_FEATURE_ENGINE_MQH__

#include "Config.mqh"
#include "Types.mqh"
#include "MarketDataEngine.mqh"

class CFeatureEngine
{
private:
   string m_symbol;
   int m_hD1Atr;
   int m_hM1Atr,  m_hM1Ema9,  m_hM1Ema21,  m_hM1Ema50, m_hM1Rsi, m_hM1BB;
   int m_hM5Atr,  m_hM5Ema9,  m_hM5Ema20,  m_hM5Ema50, m_hM5Rsi;
   int m_hM15Atr, m_hM15Ema20, m_hM15Ema50, m_hM15Rsi, m_hM15BB;
   int m_hH1Atr,  m_hH1Ema50,  m_hH1Ema200, m_hH1Adx;
   int m_hH4Atr,  m_hH4Ema50,  m_hH4Ema200;

   double Clip(const double x, const double lo, const double hi) const
   {
      return MathMax(lo, MathMin(hi, x));
   }

   double MedianArray(double &arr[], const int n) const
   {
      if(n <= 0) return 1.0;
      double tmp[];
      ArrayResize(tmp, n);
      for(int i = 0; i < n; i++) tmp[i] = arr[i];
      ArraySort(tmp);
      return tmp[n / 2];
   }

   double ComputeKaufmanER(const double &closes[], const int startIdx, const int period) const
   {
      // closes[] is series (index 0 = bar[1] closed, index period = bar[1+period])
      if(ArraySize(closes) <= startIdx + period) return 0.0;
      double netDisp = MathAbs(closes[startIdx] - closes[startIdx + period]);
      double sumAbs  = 0.0;
      for(int k = 0; k < period; k++)
         sumAbs += MathAbs(closes[startIdx + k] - closes[startIdx + k + 1]);
      return (sumAbs > 1e-9) ? Clip(netDisp / sumAbs, 0.0, 1.0) : 0.0;
   }

public:
   bool Init(const string sym)
   {
      m_symbol    = sym;
      m_hD1Atr    = iATR(sym, PERIOD_D1, 14);
      m_hM1Atr    = iATR(sym, PERIOD_M1, 14);
      m_hM1Ema9   = iMA(sym, PERIOD_M1, 9, 0, MODE_EMA, PRICE_CLOSE);
      m_hM1Ema21  = iMA(sym, PERIOD_M1, 21, 0, MODE_EMA, PRICE_CLOSE);
      m_hM1Ema50  = iMA(sym, PERIOD_M1, 50, 0, MODE_EMA, PRICE_CLOSE);
      m_hM1Rsi    = iRSI(sym, PERIOD_M1, 14, PRICE_CLOSE);
      m_hM1BB     = iBands(sym, PERIOD_M1, 20, 0, 2.0, PRICE_CLOSE);

      m_hM5Atr    = iATR(sym, PERIOD_M5, 14);
      m_hM5Ema9   = iMA(sym, PERIOD_M5, 9, 0, MODE_EMA, PRICE_CLOSE);
      m_hM5Ema20  = iMA(sym, PERIOD_M5, 20, 0, MODE_EMA, PRICE_CLOSE);
      m_hM5Ema50  = iMA(sym, PERIOD_M5, 50, 0, MODE_EMA, PRICE_CLOSE);
      m_hM5Rsi    = iRSI(sym, PERIOD_M5, 14, PRICE_CLOSE);

      m_hM15Atr   = iATR(sym, PERIOD_M15, 14);
      m_hM15Ema20 = iMA(sym, PERIOD_M15, 20, 0, MODE_EMA, PRICE_CLOSE);
      m_hM15Ema50 = iMA(sym, PERIOD_M15, 50, 0, MODE_EMA, PRICE_CLOSE);
      m_hM15Rsi   = iRSI(sym, PERIOD_M15, 14, PRICE_CLOSE);
      m_hM15BB    = iBands(sym, PERIOD_M15, 20, 0, 2.0, PRICE_CLOSE);

      m_hH1Atr    = iATR(sym, PERIOD_H1, 14);
      m_hH1Ema50  = iMA(sym, PERIOD_H1, 50, 0, MODE_EMA, PRICE_CLOSE);
      m_hH1Ema200 = iMA(sym, PERIOD_H1, 200, 0, MODE_EMA, PRICE_CLOSE);
      m_hH1Adx    = iADX(sym, PERIOD_H1, 14);

      m_hH4Atr    = iATR(sym, PERIOD_H4, 14);
      m_hH4Ema50  = iMA(sym, PERIOD_H4, 50, 0, MODE_EMA, PRICE_CLOSE);
      m_hH4Ema200 = iMA(sym, PERIOD_H4, 200, 0, MODE_EMA, PRICE_CLOSE);

      return (m_hD1Atr != INVALID_HANDLE &&
              m_hM1Atr != INVALID_HANDLE && m_hM1Ema9 != INVALID_HANDLE && m_hM1Ema21 != INVALID_HANDLE &&
              m_hM1Ema50 != INVALID_HANDLE && m_hM1Rsi != INVALID_HANDLE && m_hM1BB != INVALID_HANDLE &&
              m_hM5Atr != INVALID_HANDLE && m_hM5Ema9 != INVALID_HANDLE && m_hM5Ema20 != INVALID_HANDLE &&
              m_hM5Ema50 != INVALID_HANDLE && m_hM5Rsi != INVALID_HANDLE &&
              m_hM15Atr != INVALID_HANDLE && m_hM15Ema20 != INVALID_HANDLE &&
              m_hM15Ema50 != INVALID_HANDLE && m_hM15Rsi != INVALID_HANDLE &&
              m_hM15BB != INVALID_HANDLE && m_hH1Atr != INVALID_HANDLE &&
              m_hH1Ema50 != INVALID_HANDLE && m_hH1Ema200 != INVALID_HANDLE &&
              m_hH1Adx != INVALID_HANDLE && m_hH4Atr != INVALID_HANDLE &&
              m_hH4Ema50 != INVALID_HANDLE && m_hH4Ema200 != INVALID_HANDLE);
   }

   void Release()
   {
      IndicatorRelease(m_hD1Atr);
      IndicatorRelease(m_hM1Atr);  IndicatorRelease(m_hM1Ema9);  IndicatorRelease(m_hM1Ema21);
      IndicatorRelease(m_hM1Ema50);IndicatorRelease(m_hM1Rsi);   IndicatorRelease(m_hM1BB);
      IndicatorRelease(m_hM5Atr);  IndicatorRelease(m_hM5Ema9);  IndicatorRelease(m_hM5Ema20);
      IndicatorRelease(m_hM5Ema50);IndicatorRelease(m_hM5Rsi);
      IndicatorRelease(m_hM15Atr); IndicatorRelease(m_hM15Ema20);
      IndicatorRelease(m_hM15Ema50);IndicatorRelease(m_hM15Rsi);
      IndicatorRelease(m_hM15BB);   IndicatorRelease(m_hH1Atr);
      IndicatorRelease(m_hH1Ema50); IndicatorRelease(m_hH1Ema200);
      IndicatorRelease(m_hH1Adx);   IndicatorRelease(m_hH4Atr);
      IndicatorRelease(m_hH4Ema50); IndicatorRelease(m_hH4Ema200);
   }

   bool ComputeOnClosedBar(CMarketDataEngine &md, const datetime barOpenUtc, const datetime barCloseUtc, QS6FeatureVector &out,
                           const bool fastScanM1 = false)
   {
      ZeroMemory(out);
      out.valid       = false;
      out.barOpenUtc  = barOpenUtc;
      out.barCloseUtc = barCloseUtc;

      MqlRates m15[];
      ArraySetAsSeries(m15, true);
      if(CopyRates(m_symbol, PERIOD_M15, 1, 120, m15) < 105)
         return false;

      double m15Atr[], m15Ema20[], m15Ema50[], m15Rsi[], bbMid[], bbUp[], bbLo[];
      ArraySetAsSeries(m15Atr, true);   ArraySetAsSeries(m15Ema20, true);
      ArraySetAsSeries(m15Ema50, true); ArraySetAsSeries(m15Rsi, true);
      ArraySetAsSeries(bbMid, true);    ArraySetAsSeries(bbUp, true);
      ArraySetAsSeries(bbLo, true);

      if(CopyBuffer(m_hM15Atr, 0, 1, 55, m15Atr) < 50) return false;
      if(CopyBuffer(m_hM15Ema20, 0, 1, 3, m15Ema20) < 2) return false;
      if(CopyBuffer(m_hM15Ema50, 0, 1, 3, m15Ema50) < 2) return false;
      if(CopyBuffer(m_hM15Rsi, 0, 1, 3, m15Rsi) < 2) return false;
      if(CopyBuffer(m_hM15BB, 0, 1, 102, bbMid) < 101) return false;
      if(CopyBuffer(m_hM15BB, 1, 1, 102, bbUp) < 101) return false;
      if(CopyBuffer(m_hM15BB, 2, 1, 102, bbLo) < 101) return false;

      // H1 & H4 closed bars only (shift=1 guarantees closed HTF bar!)
      double h1Atr[], h1Ema50[], h1Ema200[], h1Adx[], h1Pdi[], h1Mdi[], h1Close[];
      ArraySetAsSeries(h1Atr, true); ArraySetAsSeries(h1Ema50, true);
      ArraySetAsSeries(h1Ema200, true); ArraySetAsSeries(h1Adx, true);
      ArraySetAsSeries(h1Pdi, true); ArraySetAsSeries(h1Mdi, true);
      ArraySetAsSeries(h1Close, true);

      if(CopyBuffer(m_hH1Atr, 0, 1, 105, h1Atr) < 100) return false;
      if(CopyBuffer(m_hH1Ema50, 0, 1, 6, h1Ema50) < 5) return false;
      if(CopyBuffer(m_hH1Ema200, 0, 1, 3, h1Ema200) < 2) return false;
      if(CopyBuffer(m_hH1Adx, 0, 1, 3, h1Adx) < 2) return false;
      if(CopyBuffer(m_hH1Adx, 1, 1, 3, h1Pdi) < 2) return false;
      if(CopyBuffer(m_hH1Adx, 2, 1, 3, h1Mdi) < 2) return false;
      if(CopyClose(m_symbol, PERIOD_H1, 1, 25, h1Close) < 22) return false;

      double h4Atr[], h4Ema50[], h4Ema200[];
      ArraySetAsSeries(h4Atr, true); ArraySetAsSeries(h4Ema50, true); ArraySetAsSeries(h4Ema200, true);
      if(CopyBuffer(m_hH4Atr, 0, 1, 3, h4Atr) < 2) return false;
      if(CopyBuffer(m_hH4Ema50, 0, 1, 3, h4Ema50) < 2) return false;
      if(CopyBuffer(m_hH4Ema200, 0, 1, 3, h4Ema200) < 2) return false;

      double pip = md.PipSize();
      double atr15 = MathMax(0.10, m15Atr[0]);
      double atrH1 = MathMax(0.10, h1Atr[0]);
      double atrH4 = MathMax(0.10, h4Atr[0]);
      double c0    = m15[0].close;
      if(fastScanM1 || InpSignalTimeframe == PERIOD_M1)
      {
         double m1c = iClose(m_symbol, PERIOD_M1, 1);
         if(m1c > 0.0) c0 = m1c;
      }
      else if(InpSignalTimeframe == PERIOD_M5)
      {
         double m5c = iClose(m_symbol, PERIOD_M5, 1);
         if(m5c > 0.0) c0 = m5c;
      }

      out.closePrice       = c0;
      out.m15AtrPrice      = atr15;
      out.m15AtrPips       = atr15 / pip;
      out.spreadPips       = md.CurrentSpreadPips();
      out.rollingMedSpread = md.RollingMedianSpreadPips();
      out.ema20M15         = m15Ema20[0];
      out.ema50M15         = m15Ema50[0];
      double m5AtrBuf[], m5Ema9Buf[], m5Ema20Buf[], m5Ema50Buf[], m5RsiBuf[];
      ArraySetAsSeries(m5AtrBuf, true); ArraySetAsSeries(m5Ema9Buf, true);
      ArraySetAsSeries(m5Ema20Buf, true); ArraySetAsSeries(m5Ema50Buf, true); ArraySetAsSeries(m5RsiBuf, true);
      int m5Shift = fastScanM1 ? 0 : 1;
      double m5AtrPx = (CopyBuffer(m_hM5Atr, 0, m5Shift, 2, m5AtrBuf) >= 1 && m5AtrBuf[0] > 0.05) ? m5AtrBuf[0] : (0.55 * atr15);
      out.m5AtrPrice       = m5AtrPx;
      out.m5AtrPips        = m5AtrPx / pip;
      out.ema9M5           = (CopyBuffer(m_hM5Ema9, 0, m5Shift, 2, m5Ema9Buf) >= 1 && m5Ema9Buf[0] > 0.0) ? m5Ema9Buf[0] : m15Ema20[0];
      out.ema20M5          = (CopyBuffer(m_hM5Ema20, 0, m5Shift, 2, m5Ema20Buf) >= 1 && m5Ema20Buf[0] > 0.0) ? m5Ema20Buf[0] : m15Ema20[0];
      out.ema50M5          = (CopyBuffer(m_hM5Ema50, 0, m5Shift, 2, m5Ema50Buf) >= 1 && m5Ema50Buf[0] > 0.0) ? m5Ema50Buf[0] : m15Ema50[0];
      out.rsi14M5          = (CopyBuffer(m_hM5Rsi, 0, m5Shift, 2, m5RsiBuf) >= 1) ? m5RsiBuf[0] : m15Rsi[0];

      double m1AtrBuf[], m1Ema9Buf[], m1Ema21Buf[], m1Ema50Buf[], m1RsiBuf[], m1BbMid[], m1BbUp[], m1BbLo[];
      ArraySetAsSeries(m1AtrBuf, true); ArraySetAsSeries(m1Ema9Buf, true); ArraySetAsSeries(m1Ema21Buf, true);
      ArraySetAsSeries(m1Ema50Buf, true); ArraySetAsSeries(m1RsiBuf, true);
      ArraySetAsSeries(m1BbMid, true); ArraySetAsSeries(m1BbUp, true); ArraySetAsSeries(m1BbLo, true);
      double m1AtrPx = (CopyBuffer(m_hM1Atr, 0, 1, 2, m1AtrBuf) >= 1 && m1AtrBuf[0] > 0.02) ? m1AtrBuf[0] : (0.30 * m5AtrPx);
      out.m1AtrPrice       = m1AtrPx;
      out.m1AtrPips        = m1AtrPx / pip;
      out.ema9M1           = (CopyBuffer(m_hM1Ema9, 0, 1, 2, m1Ema9Buf) >= 1 && m1Ema9Buf[0] > 0.0) ? m1Ema9Buf[0] : c0;
      out.ema21M1          = (CopyBuffer(m_hM1Ema21, 0, 1, 2, m1Ema21Buf) >= 1 && m1Ema21Buf[0] > 0.0) ? m1Ema21Buf[0] : out.ema9M1;
      out.ema50M1          = (CopyBuffer(m_hM1Ema50, 0, 1, 2, m1Ema50Buf) >= 1 && m1Ema50Buf[0] > 0.0) ? m1Ema50Buf[0] : out.ema21M1;
      out.rsi14M1          = (CopyBuffer(m_hM1Rsi, 0, 1, 2, m1RsiBuf) >= 1) ? m1RsiBuf[0] : out.rsi14M5;
      out.bbMidM1          = (CopyBuffer(m_hM1BB, 0, 1, 2, m1BbMid) >= 1 && m1BbMid[0] > 0.0) ? m1BbMid[0] : out.ema21M1;
      out.bbUpM1           = (CopyBuffer(m_hM1BB, 1, 1, 2, m1BbUp) >= 1 && m1BbUp[0] > 0.0) ? m1BbUp[0] : (out.bbMidM1 + 2.0 * m1AtrPx);
      out.bbLoM1           = (CopyBuffer(m_hM1BB, 2, 1, 2, m1BbLo) >= 1 && m1BbLo[0] > 0.0) ? m1BbLo[0] : (out.bbMidM1 - 2.0 * m1AtrPx);

      out.rsi14M15         = m15Rsi[0];
      out.bbUpper          = bbUp[0];
      out.bbLower          = bbLo[0];
      out.sessionId        = md.ClassifySessionUtc(barOpenUtc);
      out.isRollover       = (out.sessionId == SESS_ROLLOVER_DEAD);
      out.isNewsShield     = md.IsUsdNewsShieldActive(barCloseUtc);

      // Swing High/Low over last 12 closed M15 bars
      double swL = m15[0].low, swH = m15[0].high;
      for(int i = 1; i < 12; i++)
      {
         if(m15[i].low < swL) swL = m15[i].low;
         if(m15[i].high > swH) swH = m15[i].high;
      }
      out.swingLow12  = swL;
      out.swingHigh12 = swH;

      // Asian Session High/Low & PDH/PDL from recent closed M15 bars
      long curDay = (long)barOpenUtc / 86400;
      double asiaH = -1e12, asiaL = 1e12;
      int asiaBars = 0;
      double pdh = c0, pdl = c0;
      bool foundPrevDay = false;
      double prevDayH = -1e12, prevDayL = 1e12;

      for(int i = 0; i < 115; i++)
      {
         datetime bUtc = md.ServerToUtc(m15[i].time);
         long bDay = (long)bUtc / 86400;
         if(bDay == curDay)
         {
            MqlDateTime dt;
            TimeToStruct(bUtc, dt);
            int umin = dt.hour * 60 + dt.min;
            if(md.ClassifySessionUtc(bUtc) == SESS_ASIA && umin < 6 * 60 + 45)
            {
               if(m15[i].high > asiaH) asiaH = m15[i].high;
               if(m15[i].low  < asiaL) asiaL = m15[i].low;
               asiaBars++;
            }
         }
         else if(bDay == curDay - 1)
         {
            if(m15[i].high > prevDayH) prevDayH = m15[i].high;
            if(m15[i].low  < prevDayL) prevDayL = m15[i].low;
            foundPrevDay = true;
         }
      }
      out.asiaValid = (asiaBars >= 8 && asiaH > asiaL);
      out.asiaHigh  = out.asiaValid ? asiaH : c0;
      out.asiaLow   = out.asiaValid ? asiaL : c0;
      if(foundPrevDay && prevDayH > prevDayL) { pdh = prevDayH; pdl = prevDayL; }

      // Daily ATR estimate from D1 (cached handle)
      double d1Atr[];
      ArraySetAsSeries(d1Atr, true);
      out.dailyAtrEst = 25.0;
      if(m_hD1Atr != INVALID_HANDLE && CopyBuffer(m_hD1Atr, 0, 1, 2, d1Atr) >= 1 && d1Atr[0] > 1.0)
         out.dailyAtrEst = d1Atr[0];

      // BB Width Percentile Rank (100-bar window ending at prev bar[2] for Squeeze trigger)
      double bbWPrev = (bbMid[1] > 0.0) ? ((bbUp[1] - bbLo[1]) / bbMid[1]) : 0.0;
      int leCnt = 0;
      for(int k = 1; k <= 100; k++)
      {
         double w = (bbMid[k] > 0.0) ? ((bbUp[k] - bbLo[k]) / bbMid[k]) : 0.0;
         if(w <= bbWPrev) leCnt++;
      }
      out.bbWidthRankPrev = (double)leCnt / 100.0;

      // H1 3-bar consistent slope
      double s1 = h1Ema50[0] - h1Ema50[1];
      double s2 = h1Ema50[1] - h1Ema50[2];
      double s3 = h1Ema50[2] - h1Ema50[3];
      out.h1SlopeConsistent = ((s1 > 0 && s2 > 0 && s3 > 0) || (s1 < 0 && s2 < 0 && s3 < 0));

      double m15MedAtr = MedianArray(m15Atr, 50);
      double h1MedAtr  = MedianArray(h1Atr, 100);

      double rng0 = MathMax(1e-6, m15[0].high - m15[0].low);
      double body0 = MathAbs(m15[0].close - m15[0].open);
      double upW0  = m15[0].high - MathMax(m15[0].open, m15[0].close);
      double loW0  = MathMin(m15[0].open, m15[0].close) - m15[0].low;

      MqlDateTime dtClose;
      TimeToStruct(barCloseUtc, dtClose);
      double hourFrac = (double)dtClose.hour + (double)dtClose.min / 60.0;
      double angle = 2.0 * M_PI * hourFrac / 24.0;

      // Populate 28 canonical features in EXACT Python CANONICAL_FEATURE_COLUMNS order
      out.vals[0]  = Clip((h1Ema50[0] - h1Ema200[0]) / atrH1, -8.0, 8.0);          // ema50_200_dist_h1_atr
      out.vals[1]  = Clip((h1Ema50[0] - h1Ema50[3]) / atrH1, -5.0, 5.0);           // h1_ema50_slope_atr
      out.vals[2]  = Clip((h4Ema50[0] - h4Ema200[0]) / atrH4, -8.0, 8.0);          // h4_ema50_200_dist_atr
      out.vals[3]  = Clip(h1Adx[0] / 50.0, 0.0, 2.0);                              // adx14_h1_norm
      out.vals[4]  = Clip((h1Pdi[0] - h1Mdi[0]) / 50.0, -2.0, 2.0);                // di_diff_h1_norm
      out.vals[5]  = ComputeKaufmanER(h1Close, 0, 20);                             // kaufman_er_h1
      out.vals[6]  = Clip((out.asiaHigh - c0) / atr15, -10.0, 10.0);               // dist_to_asia_high_atr
      out.vals[7]  = Clip((c0 - out.asiaLow) / atr15, -10.0, 10.0);                // dist_to_asia_low_atr
      out.vals[8]  = Clip((pdh - c0) / atr15, -15.0, 15.0);                        // dist_to_pdh_atr
      out.vals[9]  = Clip((c0 - pdl) / atr15, -15.0, 15.0);                        // dist_to_pdl_atr
      out.vals[10] = Clip((c0 - m15Ema20[0]) / atr15, -6.0, 6.0);                  // ema20_dist_m15_atr
      out.vals[11] = Clip((c0 - m15Ema50[0]) / atr15, -8.0, 8.0);                  // ema50_dist_m15_atr
      out.vals[12] = Clip((m15Rsi[0] - 50.0) / 50.0, -1.0, 1.0);                   // rsi14_m15_norm
      out.vals[13] = out.vals[12];                                                 // rsi14_dir_aligned (flipped if SELL)
      out.vals[14] = Clip(body0 / rng0, 0.0, 1.0);                                 // body_to_range_ratio
      out.vals[15] = Clip(upW0 / rng0, 0.0, 1.0);                                  // upper_wick_ratio
      out.vals[16] = Clip(loW0 / rng0, 0.0, 1.0);                                  // lower_wick_ratio
      out.vals[17] = Clip(rng0 / atr15, 0.0, 8.0);                                 // bar_range_to_atr
      out.vals[18] = 0.0;                                                          // zscore_vwap_m15 (proxy 0 on PB_A/B)
      out.vals[19] = Clip(atr15 / MathMax(0.10, m15MedAtr), 0.1, 6.0);             // atr_ratio_m15_50
      out.vals[20] = Clip(atrH1 / MathMax(0.10, h1MedAtr), 0.2, 5.0);              // atr_ratio_h1_100
      out.vals[21] = out.bbWidthRankPrev;                                          // bb_width_pct_rank_100
      out.vals[22] = Clip(out.spreadPips / MathMax(5.0, out.m15AtrPips), 0.0, 2.0);// spread_to_atr_ratio
      out.vals[23] = Clip(out.spreadPips / MathMax(0.5, out.rollingMedSpread), 0.0, 8.0); // spread_to_session_median
      out.vals[24] = MathSin(angle);                                               // utc_hour_sin
      out.vals[25] = MathCos(angle);                                               // utc_hour_cos
      out.vals[26] = (double)out.sessionId / 6.0;                                  // session_id_norm
      out.vals[27] = (dtClose.day_of_week == 5) ? 1.0 : 0.0;                       // is_friday

      out.valid = true;
      return true;
   }
};

#endif
