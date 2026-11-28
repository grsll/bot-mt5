//+------------------------------------------------------------------+
//|                                               RegimeDetector.mqh |
//|           [3] Deterministic 4-State Market Regime Detector       |
//+------------------------------------------------------------------+
#ifndef __QS6_REGIME_DETECTOR_MQH__
#define __QS6_REGIME_DETECTOR_MQH__

#include "Config.mqh"
#include "Types.mqh"

class CRegimeDetector
{
public:
   ENUM_QS6_REGIME Classify(const QS6FeatureVector &fv) const
   {
      if(!fv.valid)
         return REGIME_CHAOTIC_EVENT;

      double spLimit  = MathMax(InpMaxSpreadPips, fv.rollingMedSpread * InpMaxSpreadMedianMult);
      double atrRatio = fv.vals[19];
      if(fv.spreadPips > spLimit || atrRatio > InpChaoticAtrMax || atrRatio < InpChaoticAtrMin || fv.isNewsShield || fv.isRollover)
         return REGIME_CHAOTIC_EVENT;

      double adxH1   = fv.vals[3] * 50.0;
      double h1Dist  = MathAbs(fv.vals[0]);
      bool slopeOk   = InpEnableActiveMode ? true : fv.h1SlopeConsistent;
      if(adxH1 >= InpRegimeAdxMin && h1Dist >= InpRegimeH1DistMin && slopeOk)
         return (atrRatio > 1.35) ? REGIME_TREND_HIGH_VOL : REGIME_TREND_NORMAL;

      return REGIME_RANGE_LOW_VOL;
   }
};

#endif
