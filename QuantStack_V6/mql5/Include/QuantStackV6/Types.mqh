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

enum ENUM_QS6_PACE_MODE
{
   QS6_PACE_TURBO         = 0, // Stage 1: 0 -> +150 USC (Aggressive M5 Offense)
   QS6_PACE_BOOST         = 1, // Stage 2: +150 -> +300 USC (Medium-Fast Growth + Profit Protect)
   QS6_PACE_NORMAL        = 2, // Stage 3: +300 -> +500 USC (Selective A+ Cruise + Profit Lock)
   QS6_PACE_TARGET_LOCKED = 3  // Stage 4: >= +500 USC (Daily Max Target Reached)
};

struct QS6DailyPaceState
{
   ENUM_QS6_PACE_MODE paceMode;
   double             realizedPLToday;
   double             floatingPLToday;
   double             totalPLToday;
   double             peakPLToday;
   double             peakRealizedToday;
   double             activeFloorPL;
   bool               floorArmed;
   bool               floorHitToday;
   bool               targetReachedToday;
   bool               lossLimitReachedToday;
   int                entriesToday;
   int                consecSLToday;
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
   double   ema20M5;
   double   ema50M5;
   double   m5AtrPrice;
   double   m5AtrPips;
   double   ema9M5;
   double   rsi14M5;
   double   m1AtrPrice;
   double   m1AtrPips;
   double   ema9M1;
   double   ema21M1;
   double   ema50M1;
   double   rsi14M1;
   double   bbMidM1;
   double   bbUpM1;
   double   bbLoM1;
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
   string           reasonDetail;
};

struct QS6DecisionDiag
{
   string   state;
   string   gateCode;
   string   headline;
   string   detail;
   string   dailyGate;
   string   sessionGate;
   string   regimeGate;
   string   setupGate;
   string   riskGate;
   int      cooldownSec;
   datetime updatedUtc;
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
   long     groupId;
   int      layerIndex;
   string   gearMode;
   string   entryTrigger;
   string   entryReason;
   double   entrySlipPips;
};

string Qs6File(const string name)
{
   string p = InpFilePrefix;
   StringTrimLeft(p);
   StringTrimRight(p);
   return "qs6_" + p + name;
}

double Qs6SymbolPipSize(const string sym)
{
   if(InpPipSizeOverride > 0.0)
      return InpPipSizeOverride;
   string u = sym;
   StringToUpper(u);
   if(StringFind(u, "BTC") >= 0 || StringFind(u, "ETH") >= 0)
      return 1.00; // Crypto standard pip = $1.00
   return 0.10;    // XAUUSD standard pip = $0.10
}

double Qs6SymbolContractMult(const string sym)
{
   double bid = SymbolInfoDouble(sym, SYMBOL_BID);
   double p1  = 0.0;
   if(bid > 1.0 && OrderCalcProfit(ORDER_TYPE_BUY, sym, 1.0, bid, bid + 1.0, p1) && MathAbs(p1) > 1e-6)
      return MathAbs(p1);
   double tv = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_VALUE);
   double ts = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_SIZE);
   if(tv > 0.0 && ts > 0.0)
      return tv / ts;
   double cs = SymbolInfoDouble(sym, SYMBOL_TRADE_CONTRACT_SIZE);
   if(cs > 0.0)
      return cs;
   string u = sym;
   StringToUpper(u);
   if(StringFind(u, "BTC") >= 0 || StringFind(u, "ETH") >= 0)
      return 1.0;  // 1 lot = 1 coin ($1 move = 1 USC on Cent)
   return 100.0;   // XAUUSD standard 1 lot = 100 oz
}

struct QS6MLResponse
{
   bool     ok;
   string   modelId;
   double   decisionThreshold;
   double   suggestedEdgeMult;
   datetime expiresUtc;
   string   errorReason;
   double   rawScore;
   double   calibratedProb;
   string   verdict;
};

struct QS6RuntimeConfig
{
   bool   enableTgCopier;
   bool   enablePureEa;
   bool   enablePbA;
   bool   enablePbB;
   bool   enablePbC;
   bool   enablePbD;
   bool   enablePbE;
   bool   enablePbF;
   bool   enablePbG;
   bool   enableS02;
   bool   enableS12;
   bool   enableS14;
   bool   enableS15;
   bool   enableS16;
   bool   enableS18;
   bool   enableS24;
   bool   enableS25;
   bool   turboTrendRelax;
   bool   pauseEa;
   bool   weekendOnly;
   double lotTurbo;
   double lotBoost;
   double lotNormal;
   double lotPureEa;
   double minSlPips;
   double maxSlPips;
   double tp1R;
   double tp2R;
   string modeProfile;
   long   updatedUtc;
};

bool IsXauSymbol(const string sym)
{
   string u = sym;
   StringToUpper(u);
   return (StringFind(u, "XAU") >= 0 || StringFind(u, "GOLD") >= 0);
}

bool IsBtcInstance()
{
   string p = InpFilePrefix;
   StringTrimLeft(p);
   StringTrimRight(p);
   StringToLower(p);
   return (StringFind(p, "btc") >= 0);
}

bool IsBtcHighWrStrict(const QS6RuntimeConfig &rtCfg)
{
   return (IsBtcInstance() && rtCfg.modeProfile == "HIGH_WR");
}

bool HasAnyPureEaPlaybookEnabled(const QS6RuntimeConfig &cfg)
{
   return (cfg.enablePbA || cfg.enablePbB || cfg.enablePbC || cfg.enablePbD ||
           cfg.enablePbE || cfg.enablePbF || cfg.enablePbG ||
           cfg.enableS02 || cfg.enableS12 || cfg.enableS14 || cfg.enableS15 ||
           cfg.enableS16 || cfg.enableS18 || cfg.enableS24 || cfg.enableS25 ||
           (InpStrategyLabMask != 0));
}

void InitDefaultRuntimeConfig(QS6RuntimeConfig &cfg)
{
   cfg.enableTgCopier  = true;
   cfg.enablePureEa    = InpEnablePureEa;
   cfg.enablePbA       = InpActiveEnablePbA;
   cfg.enablePbB       = InpActiveEnablePbB;
   cfg.enablePbC       = InpActiveEnablePbC;
   cfg.enablePbD       = InpActiveEnablePbD;
   cfg.enablePbE       = InpActiveEnablePbE;
   cfg.enablePbF       = InpActiveEnablePbF;
   cfg.enablePbG       = InpActiveEnablePbG;
   cfg.enableS02       = ((InpStrategyLabMask & 2) != 0);
   cfg.enableS12       = ((InpStrategyLabMask & 2048) != 0);
   cfg.enableS14       = ((InpStrategyLabMask & 8192) != 0);
   cfg.enableS15       = ((InpStrategyLabMask & 16384) != 0);
   cfg.enableS16       = ((InpStrategyLabMask & 32768) != 0);
   cfg.enableS18       = ((InpStrategyLabMask & 131072) != 0);
   cfg.enableS24       = ((InpStrategyLabMask & 8388608) != 0);
   cfg.enableS25       = ((InpStrategyLabMask & 16777216) != 0);
   cfg.turboTrendRelax = true;
   cfg.pauseEa         = false;
   cfg.weekendOnly     = InpWeekendOnly;
   cfg.lotTurbo        = InpTurboLotPerLayer;
   cfg.lotBoost        = InpBoostLotPerLayer;
   cfg.lotNormal       = InpNormalLotPerLayer;
   cfg.lotPureEa       = (InpPureEaLotPerLayer > 0.0) ? InpPureEaLotPerLayer : InpFixedLotPerLayer;
   cfg.minSlPips       = InpMinSlPips;
   cfg.maxSlPips       = InpMaxSlPips;
   cfg.tp1R            = InpLayer1TpR;
   cfg.tp2R            = InpActiveTpRR;
   cfg.modeProfile     = "DUAL";
   cfg.updatedUtc      = 0;
}

bool LoadRuntimeConfigFromFile(QS6RuntimeConfig &cfg)
{
   if(MQLInfoInteger(MQL_TESTER))
      return false;
   int fh = FileOpen(Qs6File("runtime_config.txt"), FILE_READ | FILE_TXT | FILE_ANSI);
   if(fh == INVALID_HANDLE)
      return false;

   while(!FileIsEnding(fh))
   {
      string line = FileReadString(fh);
      StringTrimLeft(line);
      StringTrimRight(line);
      if(StringLen(line) == 0 || StringGetCharacter(line, 0) == '#')
         continue;
      int eqPos = StringFind(line, "=");
      if(eqPos <= 0)
         continue;
      string k = StringSubstr(line, 0, eqPos);
      string v = StringSubstr(line, eqPos + 1);
      StringTrimLeft(k); StringTrimRight(k);
      StringTrimLeft(v); StringTrimRight(v);

      if(k == "tg_copier")         cfg.enableTgCopier = (StringToInteger(v) != 0);
      else if(k == "pure_ea")      cfg.enablePureEa   = (StringToInteger(v) != 0);
      else if(k == "pb_a")         cfg.enablePbA      = (StringToInteger(v) != 0);
      else if(k == "pb_b")         cfg.enablePbB      = (StringToInteger(v) != 0);
      else if(k == "pb_c")         cfg.enablePbC      = (StringToInteger(v) != 0);
      else if(k == "pb_d")         cfg.enablePbD      = (StringToInteger(v) != 0);
      else if(k == "pb_e")         cfg.enablePbE      = (StringToInteger(v) != 0);
      else if(k == "pb_f")         cfg.enablePbF      = (StringToInteger(v) != 0);
      else if(k == "pb_g")         cfg.enablePbG      = (StringToInteger(v) != 0);
      else if(k == "s02")          cfg.enableS02      = (StringToInteger(v) != 0);
      else if(k == "s12")          cfg.enableS12      = (StringToInteger(v) != 0);
      else if(k == "s14")          cfg.enableS14      = (StringToInteger(v) != 0);
      else if(k == "s15")          cfg.enableS15      = (StringToInteger(v) != 0);
      else if(k == "s16")          cfg.enableS16      = (StringToInteger(v) != 0);
      else if(k == "s18")          cfg.enableS18      = (StringToInteger(v) != 0);
      else if(k == "s24")          cfg.enableS24      = (StringToInteger(v) != 0);
      else if(k == "s25")          cfg.enableS25      = (StringToInteger(v) != 0);
      else if(k == "pause_ea")     cfg.pauseEa        = (StringToInteger(v) != 0);
      else if(k == "weekend_only") cfg.weekendOnly    = (StringToInteger(v) != 0);
      else if(k == "lot_turbo")    { double d = StringToDouble(v); if(d > 0.0) cfg.lotTurbo  = d; }
      else if(k == "lot_boost")    { double d = StringToDouble(v); if(d > 0.0) cfg.lotBoost  = d; }
      else if(k == "lot_normal")   { double d = StringToDouble(v); if(d > 0.0) cfg.lotNormal = d; }
      else if(k == "lot_pure_ea")  { double d = StringToDouble(v); if(d > 0.0) cfg.lotPureEa = d; }
      else if(k == "min_sl_pips")  { double d = StringToDouble(v); if(d > 0.0) cfg.minSlPips = d; }
      else if(k == "max_sl_pips")  { double d = StringToDouble(v); if(d > 0.0) cfg.maxSlPips = d; }
      else if(k == "tp1_r")        { double d = StringToDouble(v); if(d >= 0.25) cfg.tp1R    = d; }
      else if(k == "tp2_r")        { double d = StringToDouble(v); if(d >= 0.30) cfg.tp2R    = d; }
      else if(k == "mode_profile")
      {
         if(v == "HIGH_WR")      cfg.modeProfile = "HIGH_WR";
         else if(v == "COPIER")  cfg.modeProfile = "COPIER";
         else if(v == "3GEAR_TURBO") cfg.modeProfile = "3GEAR_TURBO";
         else                    cfg.modeProfile = "DUAL";
         cfg.turboTrendRelax = (cfg.modeProfile != "HIGH_WR");
      }
      else if(k == "updated_utc")  cfg.updatedUtc     = (long)StringToInteger(v);
   }
   FileClose(fh);
   return true;
}

bool SaveRuntimeConfigToFile(const QS6RuntimeConfig &cfg)
{
   if(MQLInfoInteger(MQL_TESTER))
      return false;
   int fh = FileOpen(Qs6File("runtime_config.txt"), FILE_WRITE | FILE_TXT | FILE_ANSI);
   if(fh == INVALID_HANDLE)
      return false;
   FileWriteString(fh, "# QuantStackV6 Live Runtime Control (Dual System: TG Copier + Pure EA XAUUSD)\n");
   FileWriteString(fh, "mode_profile=" + (StringLen(cfg.modeProfile) > 0 ? cfg.modeProfile : "DUAL") + "\n");
   FileWriteString(fh, StringFormat("updated_utc=%I64d\n", cfg.updatedUtc));
   FileWriteString(fh, StringFormat("pause_ea=%d\n", cfg.pauseEa ? 1 : 0));
   FileWriteString(fh, StringFormat("weekend_only=%d\n", cfg.weekendOnly ? 1 : 0));
   FileWriteString(fh, StringFormat("tg_copier=%d\n", cfg.enableTgCopier ? 1 : 0));
   FileWriteString(fh, StringFormat("pure_ea=%d\n", cfg.enablePureEa ? 1 : 0));
   FileWriteString(fh, StringFormat("pb_a=%d\n", cfg.enablePbA ? 1 : 0));
   FileWriteString(fh, StringFormat("pb_b=%d\n", cfg.enablePbB ? 1 : 0));
   FileWriteString(fh, StringFormat("pb_c=%d\n", cfg.enablePbC ? 1 : 0));
   FileWriteString(fh, StringFormat("pb_d=%d\n", cfg.enablePbD ? 1 : 0));
   FileWriteString(fh, StringFormat("pb_e=%d\n", cfg.enablePbE ? 1 : 0));
   FileWriteString(fh, StringFormat("pb_f=%d\n", cfg.enablePbF ? 1 : 0));
   FileWriteString(fh, StringFormat("pb_g=%d\n", cfg.enablePbG ? 1 : 0));
   FileWriteString(fh, StringFormat("s02=%d\n", cfg.enableS02 ? 1 : 0));
   FileWriteString(fh, StringFormat("s12=%d\n", cfg.enableS12 ? 1 : 0));
   FileWriteString(fh, StringFormat("s14=%d\n", cfg.enableS14 ? 1 : 0));
   FileWriteString(fh, StringFormat("s15=%d\n", cfg.enableS15 ? 1 : 0));
   FileWriteString(fh, StringFormat("s16=%d\n", cfg.enableS16 ? 1 : 0));
   FileWriteString(fh, StringFormat("s18=%d\n", cfg.enableS18 ? 1 : 0));
   FileWriteString(fh, StringFormat("s24=%d\n", cfg.enableS24 ? 1 : 0));
   FileWriteString(fh, StringFormat("s25=%d\n", cfg.enableS25 ? 1 : 0));
   FileWriteString(fh, StringFormat("lot_turbo=%.2f\n", cfg.lotTurbo));
   FileWriteString(fh, StringFormat("lot_boost=%.2f\n", cfg.lotBoost));
   FileWriteString(fh, StringFormat("lot_normal=%.2f\n", cfg.lotNormal));
   FileWriteString(fh, StringFormat("lot_pure_ea=%.2f\n", cfg.lotPureEa));
   FileWriteString(fh, StringFormat("min_sl_pips=%.1f\n", cfg.minSlPips));
   FileWriteString(fh, StringFormat("max_sl_pips=%.1f\n", cfg.maxSlPips));
   FileWriteString(fh, StringFormat("tp1_r=%.2f\n", cfg.tp1R));
   FileWriteString(fh, StringFormat("tp2_r=%.2f\n", cfg.tp2R));
   FileClose(fh);
   return true;
}

#endif
