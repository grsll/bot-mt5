//+------------------------------------------------------------------+
//|                                                        Types.mqh |
//|                 QUANT-STACK V6.0: Canonical Structs & Enums      |
//+------------------------------------------------------------------+
#ifndef __QS6_TYPES_MQH__
#define __QS6_TYPES_MQH__

enum ENUM_QS6_SESSION
{
   SESS_ROLLOVER_DEAD  = 0,
   SESS_ASIA           = 1,
   SESS_LONDON_OPEN    = 2,
   SESS_LDN_NY_OVERLAP = 3,
   SESS_NY_LATE        = 4,
   SESS_FRIDAY_CUTOFF  = 5,
   SESS_WEEKEND        = 6
};

enum ENUM_QS6_REGIME
{
   REGIME_CHAOTIC_EVENT  = 0,
   REGIME_TREND_NORMAL   = 1,
   REGIME_TREND_HIGH_VOL = 2,
   REGIME_RANGE_LOW_VOL  = 3
};

struct QS6FeatureVector
{
   bool     valid;
   datetime barOpenUtc;
   datetime barCloseUtc;
   double   closePrice;
   double   m15AtrPrice;
   double   m15AtrPips;
   double   spreadPips;
   double   rollingMedSpread;
   double   ema20M15;
   double   ema50M15;
   double   rsi14M15;
   double   bbUpper;
   double   bbLower;
   double   bbWidthRankPrev;
   double   swingLow12;
   double   swingHigh12;
   double   asiaHigh;
   double   asiaLow;
   bool     asiaValid;
   double   dailyAtrEst;
   bool     h1SlopeConsistent;
   bool     isNewsShield;
   bool     isRollover;
   ENUM_QS6_SESSION sessionId;
   // 28 canonical stationary ML features (order MUST match Python CANONICAL_FEATURE_COLUMNS)
   double   vals[28];
};

struct QS6SignalCandidate
{
   bool             valid;
   datetime         decisionUtc;
   string           signalId;
   string           playbook;
   int              playbookCode;
   ENUM_QS6_REGIME  regime;
   ENUM_QS6_SESSION sessionId;
   ENUM_ORDER_TYPE  orderType;
   string           direction;
   double           slPips;
   double           tpPips;
   double           plannedRR;
   int              priority;
   string           reason;
};

struct QS6MLResponse
{
   bool     ok;
   string   modelId;
   double   rawScore;
   double   calibratedProb;
   double   decisionThreshold;
   string   verdict;
   double   suggestedEdgeMult;
   datetime expiresUtc;
   string   errorReason;
};

struct QS6PositionMeta
{
   ulong    ticket;
   datetime entryUtc;
   double   entryPrice;
   double   initSlDist;
   double   riskMoney;
   string   playbook;
   bool     beMoved;
   int      barsLimit;
};

#endif
