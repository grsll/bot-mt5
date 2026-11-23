//+------------------------------------------------------------------+
//|                                   MultiPair_SmartFiboNews_EA.mq5 |
//|   Multi-Pair & Multi-Method EA: SnR + Fibonacci + Forex News     |
//|   v4.26: 10-Pair Expansion + Inter-Market ML Context + Q-CORE-4  |
//+------------------------------------------------------------------+
#property copyright "Multi-Pair Smart SnR, Fibo & News EA"
#property version   "4.26"
#property description "10-Pair Master Quant EA: Strategy Gate + Risk Sizing + Inter-Market USD/Vol Context + Isolated Exp Modules (LIQ_SWEEP_MSS/FVG_MTF/TREND_PULLBACK)"
#property description "Dynamic ATR/Struct SL/TP | Portfolio Open-Risk Cap | Proportional SL+ | USD Corr Guard | QUANT-CORE-4 ML Bridge | VPS Hub Telemetry."

#include <Trade\Trade.mqh>

//+------------------------------------------------------------------+
//| Enumerations                                                     |
//+------------------------------------------------------------------+
enum ENUM_SCAN_MODE
{
   SCAN_MULTI_PAIR    = 0, // Multi-Pair Scanner (1 Chart monitors & trades all pairs)
   SCAN_CURRENT_CHART = 1  // Current Chart Symbol Only
};

enum ENUM_PIP_MODE
{
   PIP_AUTO_DETECT  = 0, // Auto Detect per Asset (XAU=0.10, Forex=10*pt/pt, XAG=0.01, Index=1.0)
   PIP_CUSTOM_PRICE = 1  // Custom Pip Price Size
};

//+------------------------------------------------------------------+
//| Constants                                                        |
//+------------------------------------------------------------------+
const int    MAX_SCAN_PAIRS      = 12;
const string FIBO_OBJ_NAME       = "MP_SFN_AUTO_FIBO";
const string SNR_SUP_NAME        = "MP_SFN_SNR_SUPPORT";
const string SNR_RES_NAME        = "MP_SFN_SNR_RESIST";
const string LEARN_MEM_FILE      = "MP_SFN_AdaptiveMemory_v4.csv";
const string LEARN_POS_FILE      = "MP_SFN_LearnedPositions_v4.txt";
const string TRADE_JOURNAL_FILE  = "MP_SFN_TradeJournal_v4.csv";
const string LIVE_TELEMETRY_FILE = "MP_SFN_LiveTelemetry.json";
const string CLOSED_HISTORY_FILE = "MP_SFN_ClosedHistory.csv";
const string REMOTE_CONTROL_FILE = "MP_SFN_Control.json";
const string ML_ADVICE_FILE      = "MP_SFN_MLAdvice.csv";
const string ML_SHADOW_LOG_FILE  = "MP_SFN_MLShadowLog.csv";

//+------------------------------------------------------------------+
//| Input Parameters                                                 |
//+------------------------------------------------------------------+
input group "=== 1. Multi-Pair Scanner & Broker Configuration ==="
input ENUM_SCAN_MODE     InpScanMode               = SCAN_MULTI_PAIR;                                                 // Scanning Mode
input string             InpPairList               = "XAUUSD,BTCUSD,EURUSD,GBPUSD,USDJPY,GBPJPY,AUDUSD,USDCAD,NZDUSD,ETHUSD"; // Pairs to Trade Simultaneously (10 Pairs, Auto-Skip Unavailable)
input bool               InpAutoDetectSuffix       = true;                                                            // Auto-detect broker suffix (e.g. .vxc, m)
input ulong              InpMagicNumber            = 20261120;                                                        // EA Magic Number
input int                InpSlippagePoints         = 30;                                                              // Max Slippage (broker points)
input ENUM_PIP_MODE      InpPipMode                = PIP_AUTO_DETECT;                                                 // Pip Calculation Mode
input double             InpCustomPipPrice         = 0.10;                                                            // Custom 1 Pip Price (if Custom mode)

input group "=== 2. Layering, Risk-Based Sizing & Free-Roll Pyramiding ==="
input int                InpEntryLayers            = 2;                                                               // Base Layers per Signal Entry (2 Layar)
input bool               InpUseRiskBasedLot        = true;                                                            // Use Risk-Based Position Sizing (false = Fixed InpLotPerLayer)
input double             InpRiskPercentPerTrade    = 0.50;                                                            // Target Risk % Equity per Setup (Total All Layers, e.g. 0.50%)
input double             InpMaxRiskPercentPerTrade = 1.50;                                                            // Hard Max Risk % Equity per Setup (Auto-1L / Block Extreme Pair)
input double             InpMaxTotalOpenRiskPct    = 3.00;                                                            // Max Total Concurrent At-Risk Exposure % Equity (SL+ = 0 Risk)
input double             InpMaxLotPerLayerCap      = 0.50;                                                            // Hard Max Lot Cap per Layer (Safety Ceiling)
input double             InpLotPerLayer            = 0.03;                                                            // Fallback Fixed Lot Size per Layer (When InpUseRiskBasedLot=false)
input bool               InpAllowAllPairsAtOnce    = true;                                                            // Allow Simultaneous Entry on All Pairs
input bool               InpEnableTieredEntry      = true;                                                            // Tiered Entry: Tier B (1 Layer), Tier A (2L), Tier S (1.35x Risk/Lot)
input int                InpTierBScoreOffset       = 6;                                                               // Tier B Window Below Required Score (e.g. 69..74 -> 1 Layer)
input int                InpTierSMinScore          = 85;                                                              // Tier S Min Score (A+ Multi-Method + 3+ TF Alignment)
input double             InpTierSLotMultiplier     = 1.35;                                                            // Tier S Risk/Lot Multiplier (1.35x Target Risk)
input bool               InpEnableFreeRollReEntry  = true;                                                            // Allow Free-Roll Re-Entry When Existing Layers Are SL+ Protected
input int                InpMaxCyclesPerSymbol     = 2;                                                               // Max Active Cycles per Symbol (Only When Cycle 1 Is Risk-Free)
input bool               InpEnableUsdCorrGuard     = true;                                                            // Limit Simultaneous At-Risk Pairs in Same USD Direction
input int                InpMaxSameUsdDirPairs     = 4;                                                               // Max At-Risk Pairs Sharing Same USD Direction

input group "=== 3. Daily Profit Target & Max Loss Limits (Amount + % Equity) ==="
input bool               InpEnableDailyLimits      = true;                                                            // Enable Daily Profit & Loss Limits
input double             InpDailyMinProfitTarget   = 300.0;                                                           // Daily Minimum Profit Target (300 Cent = $3 USD)
input double             InpDailyMidProfitTarget   = 800.0;                                                           // Daily Mid Profit Target (800 Cent = $8 USD -> Mode Santai Ketat)
input double             InpDailyProfitTarget      = 1500.0;                                                          // Daily Max Profit Target (1500 Cent = $15 USD)
input double             InpMaxDailyLossAmount     = 600.0;                                                           // Max Daily Loss Cap Amount (600 Cent = $6 USD)
input double             InpMaxDailyLossPct        = 3.00;                                                            // Max Daily Loss % of Day-Start Balance (0 = Disabled; Takes Min w/ Amount)
input bool               InpAutoCloseOnDailyLimit  = true;                                                            // Auto-Close All Positions When Target/Loss Hit

input group "=== 4. Dynamic Per-Pair SL/TP, Early Risk Cut & Stepped/ATR Trailing ==="
input bool               InpUseDynamicPairSLTP     = true;                                             // Dynamic ATR SL/TP per Pair (Forex/JPY/BTC Ideal 2-Layer)
input bool               InpUseDynamicXauSLTP      = false;                                            // Adaptive ATR SL/TP for XAUUSD (FALSE = Fixed 60/60/100 Pips)
input double             InpStopLossPips           = 60.0;                                             // Base Stop Loss Ref XAUUSD (60 Pips)
input double             InpTakeProfitPipsL1       = 60.0;                                             // Base Take Profit Layer 1 Ref XAUUSD (60 Pips)
input double             InpTakeProfitPipsL2       = 100.0;                                            // Base Take Profit Layer 2 Ref XAUUSD (100 Pips)
input bool               InpEnableRunnerTP2        = false;                                            // Extend Layer 2 TP2 to 2.2x SL on Strong Trends (ADX >= 25)
input double             InpRunnerTP2Ratio         = 2.20;                                             // Runner Mode TP2 Ratio (x SL)
input bool               InpEnableEarlyRiskCut     = true;                                             // Cut Risk 65% When Floating Reaches 65% of TP1
input double             InpEarlyRiskCutPct        = 0.65;                                             // Floating % of TP1 to Activate Early Risk Cut
input double             InpEarlyRiskRemainPct     = 0.35;                                             // Remaining SL % After Early Risk Cut (0.35 = -21p on 60p SL)
input bool               InpEnableAutoSLPlus       = true;                                             // Enable Auto Move to SL+ on TP1 Hit
input bool               InpSLPlusOnTP1Hit         = true;                                             // Trigger SL+ Automatically When Layer 1 Hits TP1
input double             InpSLPlusTriggerPips      = 60.0;                                             // Fallback Min Profit to Activate SL+ Ref XAUUSD (60 Pips = TP1)
input double             InpSLPlusDistancePips     = 2.0;                                              // Initial SL+ Min Floor from Entry (2.0 Pips = 20 Points)
input double             InpSLPlusMinLockPctTP1    = 0.20;                                             // v4.24 Proportional SL+ Floor on TP1 Hit (0.20 = Lock >=20% of TP1; 0=Flat)
input bool               InpEnableStepTrailingL2   = true;                                             // Stepped Profit Lock + ATR Trailing for Layer 2 After TP1
input double             InpTrailAtrMultiplier     = 1.10;                                             // ATR Multiplier for Post-TP1 Runner Trailing
input bool               InpEnableSmartReversalExit= true;                                             // Smart Cut-Loss on Strong Opposing Signal Before Full SL
input int                InpReversalMinScore       = 82;                                               // Min Opposing Confluence Score for Smart Reversal Exit
input double             InpReversalMinLossRatio   = 0.35;                                             // Min Floating Loss Ratio (x SL) Before Reversal Cut-Loss

input group "=== 5. Multi-Timeframe & 9-Method Strategy Engine (Fast M5 Volatiles) ==="
input ENUM_TIMEFRAMES    InpTrendTF                = PERIOD_H1;                                        // Higher Timeframe Trend Filter (H1)
input ENUM_TIMEFRAMES    InpEntryTF                = PERIOD_M15;                                       // Default Entry Timeframe (Forex Majors: M15)
input bool               InpEnableXauFastMTF       = true;                                             // XAUUSD High-Freq 4-TF Analysis (H4 + H1 + M15 + M5)
input bool               InpEnableFastMtfBtcGbpJpy = true;                                             // Also Run Fast 4-TF M5 Scan on BTCUSD & GBPJPY
input ENUM_TIMEFRAMES    InpXauMacroTF             = PERIOD_H4;                                        // Macro Bias Timeframe (H4)
input ENUM_TIMEFRAMES    InpXauFastTF              = PERIOD_M5;                                        // Fast Scan & Entry Timeframe (M5 = 3x Lebih Sering)
input int                InpXauFastRefreshSec      = 15;                                               // XAUUSD/Weekday Live Intrabar Analysis Refresh (Detik)
input bool               InpEnableBtcWeekendTurbo  = true;                                             // Weekend (Sabtu-Minggu) BTCUSD Turbo Analysis (M1 + 3s Refresh)
input ENUM_TIMEFRAMES    InpBtcWeekendScanTF       = PERIOD_M1;                                        // BTCUSD Weekend Fast Trigger Timeframe (M1 = 5x Lebih Sering)
input int                InpBtcWeekendRefreshSec   = 3;                                                // BTCUSD Weekend Live Intrabar Analysis Refresh (3 Detik)
input int                InpMinConfluenceScore     = 75;                                               // Min Probability Score to Entry (60-100)
input bool               InpEnableMethodTrendFibo  = true;                                             // Method 1: Trend + EMA Pullback + Fibonacci
input bool               InpEnableMethodSnRBounce  = true;                                             // Method 2: Support & Resistance (SnR) Bounce
input bool               InpEnableMethodSnRBreak   = true;                                             // Method 3: SnR Breakout / SBR-RBS Retest
input bool               InpEnableMethodLiqSweep   = true;                                             // Method 5: SMC Liquidity Sweep / Stop-Hunt Reversal
input bool               InpEnableMethodEmaMom     = true;                                             // Method 6: Fast MTF EMA 9/21 Momentum Continuation
input bool               InpEnableMethodBBReversal = true;                                             // Method 7: Bollinger Band + RSI Rejection at Key Zone
input bool               InpEnableMethodEngulfPA   = true;                                             // Method 8: Price Action Engulfing at EMA/SnR/Fibo
input bool               InpEnableMethodSessionORB = true;                                             // Method 9: Asian Range Sweep & London/NY Opening Breakout

input group "=== 5b. Strategy Entry Gate (v4.23 Data-Driven Whitelist / Blocklist) ==="
input bool               InpEnableStrategyGate     = true;                                             // Enable Final Strategy-Label Entry Gate (Preserves MTF_MULTI Confluence)
input bool               InpAllowStrat_MTF_MULTI   = true;                                             // Allow MTF_MULTI (Core - Stage 0: +177.77 USC, PF 6.92)
input bool               InpAllowStrat_SNR_BOUNCE  = true;                                             // Allow SNR_BOUNCE (Core - Stage 0: +99.43 USC, 100% WR)
input bool               InpAllowStrat_TREND_FIBO  = true;                                             // Allow TREND+FIBO (Core - Stage 0: +69.06 USC, PF 2.73)
input bool               InpAllowStrat_TREND_FIBO_SNR = true;                                          // Allow TREND+FIBO+SNR (Core - Stage 0 Non-XAG: +29.61 USC, PF 1.29)
input bool               InpAllowStrat_SNR_BREAK   = true;                                             // Allow SNR_BREAK (Monitor/Revise Stage 2 - 78.6% WR)
input bool               InpAllowStrat_EMA_MOMENTUM= true;                                             // Allow EMA_MOMENTUM (Monitor - Stage 0: +19.14 USC)
input bool               InpAllowStrat_SESSION_ORB = true;                                             // Allow SESSION_ORB / ORB+CONFL
input bool               InpAllowStrat_BB_REVERSAL = true;                                             // Allow BB_REVERSAL
input bool               InpAllowStrat_ENGULF_PA   = true;                                             // Allow ENGULF_PA (Enabled)
input bool               InpAllowStrat_SWEEP_CONFL = true;                                             // Allow SWEEP+CONFL (Enabled)
input bool               InpAllowStrat_FIBO_SNR_SAFE = true;                                           // Allow FIBO+SNR+SAFE (Enabled)
input bool               InpAllowStrat_LIQ_SWEEP   = true;                                             // Allow LIQ_SWEEP (Enabled)

input group "=== 5c. Experimental Strategies (v4.25 - Isolated Modules) ==="
input bool               InpEnableExp_LIQ_SWEEP_MSS   = true;                                          // Exp 1: Liquidity Sweep + Market Structure Shift + Displacement + Retest
input bool               InpEnableExp_FVG_MTF         = true;                                          // Exp 2: HTF Trend + Displacement + Fair Value Gap (FVG) Retracement
input bool               InpEnableExp_TREND_PULLBACK  = true;                                          // Exp 3: H1 EMA 50/200 Trend + EMA 21/50 Pullback + Structure Candle
input double             InpExpMinRR                  = 1.50;                                          // Min Risk/Reward Ratio for Experimental Modules (TP1>=1.5R, TP2>=2.2R)
input bool               InpExpUseStructSL            = true;                                          // Anchor Experimental SL to Structure Invalidation ([0.65x..1.05x dynSL])

input group "=== 6. Support & Resistance (SnR) Tool & SNR_BREAK_RETEST ==="
input bool               InpDrawSnROnChart         = true;                                             // Draw Support & Resistance Lines on Chart
input int                InpSnRLookbackBars        = 120;                                              // SnR Pivot Lookback Bars (Entry TF)
input int                InpSnRPivotStrength       = 3;                                                // SnR Fractal Pivot Confirmation Bars
input double             InpSnRZoneAtrWidth        = 0.45;                                             // SnR Touch/Bounce Zone Width (x ATR)
input bool               InpSnRBreakRequireRetest  = true;                                             // v4.24 Require Breakout Close + Retest + Rejection (SNR_BREAK_RETEST)
input int                InpSnRBreakRetestMaxBars  = 10;                                               // Max Bars After Breakout Close for Valid SBR/RBS Retest (3..20)
input double             InpSnRBreakMinRR          = 1.50;                                             // Min Risk/Reward Ratio for SNR_BREAK_RETEST (Headroom + TP1 >= 1.5x SL)
input bool               InpSnRBreakUseStructSL    = true;                                             // Anchor SNR_BREAK_RETEST SL to Broken SnR / Retest Wick Structure

input group "=== 7. Auto-Fibonacci Retracement Tool ==="
input bool               InpUseFiboConfluence      = true;                                             // Enable Fibonacci Scoring
input bool               InpDrawFiboOnChart        = true;                                             // Draw Auto-Fibonacci Levels on Active Chart
input int                InpFiboLookbackBars       = 80;                                               // Swing Detection Lookback Bars (Entry TF)
input int                InpFiboSwingStrength      = 3;                                                // Fractal Pivot Confirmation Bars (Left/Right)
input double             InpFiboMinLegAtr          = 2.0;                                              // Minimum Impulse Swing Leg Size (x ATR)
input double             InpFiboGoldenMin          = 0.382;                                            // Golden Zone Retracement Min (38.2%)
input double             InpFiboGoldenMax          = 0.650;                                            // Golden Zone Retracement Max (65.0% incl. 61.8%)

input group "=== 8. Fundamental Forex News (MT5 Economic Calendar) ==="
input bool               InpEnableNewsFilter       = true;                                             // Block Entries Near High-Impact News Releases
input bool               InpBlockMediumNews        = false;                                            // Also Block Near Medium-Impact News
input int                InpNewsMinutesBefore      = 30;                                               // Minutes Before News to Pause Entry
input int                InpNewsMinutesAfter       = 30;                                               // Minutes After News to Pause Entry
input bool               InpEnableFundBias         = true;                                             // Read Released News Actual vs Forecast Bias
input bool               InpBlockAgainstHighFund   = false;                                            // Hard Block If High-Impact Bias Opposes
input int                InpNewsBiasHours          = 4;                                                // Fundamental Bias Lookback Window (Hours)
input bool               InpEnableXauNewsEntry     = true;                                             // Allow High-Safety News Entry on XAUUSD Only (1 Layer)
input int                InpXauNewsMinScore        = 82;                                               // Min Tech+Fund Confluence Score for XAUUSD News Entry
input int                InpXauNewsMinFundBias     = 1;                                                // Min Released Fundamental Bias Alignment (|Bias| >= 1)
input int                InpXauNewsPostReleaseSec  = 60;                                               // Wait Seconds After News Release Before Entry (Anti-Spike)
input double             InpXauNewsMaxSpreadPips   = 4.5;                                              // Strict Max Spread (Pips) During XAUUSD News Entry

input group "=== 9. Technical Indicators & Filters ==="
input int                InpH1FastEMA              = 50;                                               // HTF Fast EMA Period
input int                InpH1SlowEMA              = 200;                                              // HTF Slow EMA Period
input int                InpEntryFastEMA           = 21;                                               // Entry Fast EMA Period
input int                InpEntrySlowEMA           = 50;                                               // Entry Slow EMA Period
input int                InpFastMomentumEMA        = 9;                                                // Fast Momentum EMA Period (Method 6)
input int                InpBBPeriod               = 20;                                               // Bollinger Bands Period (Method 7)
input double             InpBBDeviation            = 2.0;                                              // Bollinger Bands Deviation (Method 7)
input int                InpRSIPeriod              = 14;                                               // RSI Period
input int                InpADXPeriod              = 14;                                               // ADX Period
input double             InpMinADX                 = 18.0;                                             // Minimum ADX Trend Strength
input int                InpATRPeriod              = 14;                                               // ATR Period
input int                InpMACDFast               = 12;                                               // MACD Fast EMA
input int                InpMACDSlow               = 26;                                               // MACD Slow EMA
input int                InpMACDSignal             = 9;                                                // MACD Signal SMA
input double             InpMaxSpreadForexMajor    = 3.2;                                              // Max Spread Forex Major (EURUSD/GBPUSD/USDJPY/AUDUSD)
input double             InpMaxSpreadPips          = 5.5;                                              // Max Spread Gold / JPY Cross (XAUUSD/GBPJPY)
input bool               InpUseRelativeATR         = true;                                             // Self-Adapting ATR Filter (Works on All Pairs)
input double             InpMinAtrRatio            = 0.55;                                             // Min Volatility vs 50-Bar Avg ATR
input double             InpMaxAtrRatio            = 2.40;                                             // Max Volatility vs 50-Bar Avg ATR
input bool               InpUseSessionFilter       = false;                                            // Restrict Trading Hours (false = 24H Active)
input int                InpSessionStartHour       = 7;                                                // Session Start Hour (Server Time 0-23)
input int                InpSessionEndHour         = 21;                                               // Session End Hour (Server Time 0-23)
input bool               InpAvoidRolloverWindow    = true;                                             // Pause Non-Crypto Entries During Rollover (23:50-00:25 Server)
input bool               InpEnableSessionBonus     = true;                                             // +5 Score Bonus During Prime London-NY Session (09:00-19:00)
input bool               InpAvoidFridayLate        = true;                                             // Stop Non-Crypto Entries Late Friday (BTC Runs 24/7)
input int                InpFridayStopHour         = 20;                                               // Friday Cutoff Hour (Server Time)
input int                InpCooldownBars           = 1;                                                // Cooldown Bars After SL Loss (0 After TP Win)
input int                InpSameDirSLCooldownMin   = 15;                                               // Same-Direction Cooldown (Minutes) After SL Loss
input int                InpMaxConsecGlobalLoss    = 3;                                                // Circuit Breaker: Pause After N Consecutive SL Signals (2 on Weekend)
input int                InpCircuitBreakerMinutes  = 120;                                              // Circuit Breaker Pause Duration (Minutes)

input group "=== 10. AI Self-Learning & Display Configuration ==="
input bool               InpEnableSelfLearning     = true;                                                            // Enable Adaptive Self-Learning from TP/SL History
input int                InpLearnLookbackDays      = 14;                                                              // Historical Days to Analyze & Learn On Startup
input bool               InpShowDashboard          = true;                                                            // Show Multi-Pair Dashboard on Chart
input bool               InpVerboseLogs            = true;                                                            // Print Detailed Logs in Experts Tab

input group "=== 11. Hybrid AI Layer 2: Local ML Sidecar (Shadow/Active) ==="
input bool               InpEnableMLBridge         = true;                                                            // Enable Layer 2 Local ML Sidecar Bridge (MP_SFN_MLAdvice.csv)
input bool               InpMLShadowMode           = false;                                                           // Shadow Mode (false = Active Veto Mode, true = Shadow Audit Only)
input double             InpMLMinWinProb           = 0.52;                                                            // Min ML Win Probability to Allow Entry (Active Mode Only)
input int                InpMLAdviceMaxAgeSec      = 60;                                                              // Max ML Advice File Age (Sec) Before Fail-Safe Fallback to Layer 1

//+------------------------------------------------------------------+
//| Structures                                                       |
//+------------------------------------------------------------------+
struct SnRInfo
{
   bool   valid;
   double supportLevel;
   double resistanceLevel;
   int    supportTouches;
   int    resistanceTouches;
   bool   buyBounce;
   bool   sellBounce;
   bool   buyBreakout;
   bool   sellBreakout;
   bool   buyBreakRetest;
   bool   sellBreakRetest;
   double breakStructLevel;
   double breakInvalidPrice;
   double nextOpposingSnR;
   string label;
};

struct FiboInfo
{
   bool     valid;
   bool     isBullImpulse;
   double   swingHigh;
   double   swingLow;
   datetime swingHighTime;
   datetime swingLowTime;
   double   fib382;
   double   fib500;
   double   fib618;
   double   retraceRatio;
   bool     inGoldenZone;
   bool     inValidZone;
   string   label;
};

struct NewsStatus
{
   bool   blocked;
   bool   inNewsWindow;
   bool   xauNewsMode;
   bool   postReleaseReady;
   string blockReason;
   string upcomingText;
   int    biasScore;
   int    highImpactBias;
   string biasLabel;
   string latestHeadline;
};

struct SignalEvaluation
{
   int        buyScore;
   int        sellScore;
   int        buyMethodCount;
   int        sellMethodCount;
   bool       buyMethodValid;
   bool       sellMethodValid;
   string     buyMethodName;
   string     sellMethodName;
   bool       volatilityOK;
   string     htfTrend;
   string     ltfStructure;
   string     mtfSummary;
   int        mtfBullCount;
   int        mtfBearCount;
   string     scanTfLabel;
   double     atrPips;
   double     m15AtrPips;
   double     atrRatio;
   double     rsiVal;
   double     adxVal;
   double     spreadPips;
   double     emaDistAtr;
   double     wickRatio;
   double     expInvalidPriceBuy;
   double     expInvalidPriceSell;
   SnRInfo    snr;
   FiboInfo   fibo;
   NewsStatus news;
   string     statusNote;
};

struct PairLearningMemory
{
   int      wins;
   int      losses;
   int      consecWins;
   int      consecLosses;
   int      adaptiveMinScore;
   int      penBreak;
   int      penBounce;
   int      penTrendFibo;
   int      multiBonus;
   double   maxEmaDistAtr;
   double   maxBuyRSI;
   double   minSellRSI;
   double   maxOpposingWick;
   bool     requireFiboZone;
   bool     blockSoloBreak;
   datetime lastDecayDay;
   string   lastLesson;
};

struct PairContext
{
   string             symbol;
   string             baseCcy;
   string             quoteCcy;
   double             pipSize;
   ENUM_TIMEFRAMES    entryTF;
   int                hH4Fast;
   int                hH4Slow;
   int                hH4ATR;
   int                hH1Fast;
   int                hH1Slow;
   int                hH1ATR;
   int                hM15Fast;
   int                hM15Slow;
   int                hM15ATR;
   int                hEntryFast;
   int                hEntrySlow;
   int                hFastMomEMA;
   int                hBB;
   int                hRSI;
   int                hADX;
   int                hATR;
   int                hMACD;
   datetime           lastBarTime;
   datetime           lastFastRefresh;
   datetime           lastCloseTime;
   datetime           lastLossCloseTime;
   int                lastLossDir;
   datetime           lastSlBucket;
   int                lastSlBucketDir;
   datetime           asianCacheDay;
   bool               asianCacheValid;
   double             asianCacheHigh;
   double             asianCacheLow;
   bool               startupSynced;
   double             mlBuyProb;
   double             mlSellProb;
   string             mlBuyVerdict;
   string             mlSellVerdict;
   SignalEvaluation   eval;
   PairLearningMemory learn;
};

struct MLGlobalState
{
   bool     available;
   bool     isFresh;
   datetime updatedUtc;
   string   phase;
   int      sampleCount;
   int      targetSamples;
   double   cvAcc;
   double   cvAuc;
   double   baselineWr;
   double   simFilteredWr;
   int      shadowEvaluated;
   double   shadowAcc;
   double   shadowLiftPct;
   double   shadowNetPlLift;
   bool     readyToPromote;
   string   modelName;
   double   effectiveMinWinProb;
   int      regimeConsecSL;
};

struct PositionRiskMeta
{
   ulong  posId;
   double initSlPips;
   double initTp1Pips;
};

struct CachedCalendarItem
{
   datetime                       eventTime;
   string                         currency;
   string                         eventName;
   ENUM_CALENDAR_EVENT_IMPORTANCE importance;
   ENUM_CALENDAR_EVENT_IMPACT     impactType;
   bool                           hasActual;
};

struct DailyStats
{
   int      entriesToday;
   double   realizedPLToday;
   double   floatingPLNow;
   double   totalPLToday;
   double   peakPLToday;
   bool     minTargetReached;
   bool     profitTargetReached;
   bool     lossLimitReached;
   int      consecGlobalSLToday;
   datetime circuitBreakerUntil;
};

//+------------------------------------------------------------------+
//| Global Variables                                                 |
//+------------------------------------------------------------------+
CTrade             g_trade;
PairContext        g_pairs[];
int                g_pairCount      = 0;

CachedCalendarItem g_calCache[];
int                g_calCacheCount  = 0;
datetime           g_lastCalRefresh = 0;
bool               g_calAvailable   = true;

ulong              g_learnedPosIds[];
int                g_learnedPosCount = 0;

ulong              g_revClosedPosIds[];
int                g_revClosedPosCount = 0;

PositionRiskMeta   g_posMeta[];
int                g_posMetaCount = 0;

datetime           g_lastModifyErr         = 0;
bool               g_circuitBreakerEnabled = true;
bool               g_mlShadowMode          = false;
datetime           g_lastControlPoll       = 0;
datetime           g_lastUiUpdate       = 0;
datetime           g_statsDayStart      = 0;
bool               g_statsDirty         = true;
datetime           g_lastTelemetryWrite = 0;
datetime           g_lastHistoryExport  = 0;
int                g_lastExportedDeals  = -1;
bool               g_telemetryDirty     = true;
bool               g_historyDirty       = true;
DailyStats         g_dailyStats;
MLGlobalState      g_mlState;
datetime           g_lastMlReadUtc           = 0;
double             g_interMarketUsdStrength  = 0.0;
double             g_interMarketCrossAtrRatio = 1.0;

//+------------------------------------------------------------------+
//| Asset Classification & Universal Multi-Pair Pip Utilities        |
//+------------------------------------------------------------------+
bool IsGoldSymbol(const string sym)
{
   string u = sym;
   StringToUpper(u);
   return (StringFind(u, "XAU") >= 0 || StringFind(u, "GOLD") >= 0);
}

bool IsSilverSymbol(const string sym)
{
   string u = sym;
   StringToUpper(u);
   return (StringFind(u, "XAG") >= 0 || StringFind(u, "SILVER") >= 0);
}

bool IsCryptoOrIndexSymbol(const string sym)
{
   string u = sym;
   StringToUpper(u);
   return (StringFind(u, "BTC") >= 0 || StringFind(u, "ETH") >= 0 ||
           StringFind(u, "US30") >= 0 || StringFind(u, "US100") >= 0 ||
           StringFind(u, "NAS100") >= 0 || StringFind(u, "USTEC") >= 0 ||
           StringFind(u, "SPX") >= 0 || StringFind(u, "US500") >= 0 ||
           StringFind(u, "GER40") >= 0 || StringFind(u, "DE40") >= 0 ||
           StringFind(u, "DAX") >= 0 || StringFind(u, "UK100") >= 0 ||
           StringFind(u, "JP225") >= 0);
}

bool IsBitcoinSymbol(const string sym)
{
   string u = sym;
   StringToUpper(u);
   return (StringFind(u, "BTC") >= 0 || StringFind(u, "BITCOIN") >= 0);
}

bool IsEthereumSymbol(const string sym)
{
   string u = sym;
   StringToUpper(u);
   return (StringFind(u, "ETH") >= 0 || StringFind(u, "ETHEREUM") >= 0);
}

bool IsCrypto247Symbol(const string sym)
{
   return (IsBitcoinSymbol(sym) || IsEthereumSymbol(sym));
}

bool IsWeekendNow()
{
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   return (dt.day_of_week == 0 || dt.day_of_week == 6);
}

bool IsBtcWeekendTurboActive(const string sym)
{
   return (InpEnableBtcWeekendTurbo && IsCrypto247Symbol(sym) && IsWeekendNow());
}

bool IsFastMtfSymbol(const string sym)
{
   if(IsBtcWeekendTurboActive(sym))
      return true;
   if(InpEnableXauFastMTF && IsGoldSymbol(sym))
      return true;
   if(InpEnableFastMtfBtcGbpJpy)
   {
      if(IsCrypto247Symbol(sym))
         return true;
      string u = sym;
      StringToUpper(u);
      if(StringFind(u, "GBPJPY") == 0)
         return true;
   }
   return false;
}

ENUM_TIMEFRAMES GetEffectiveEntryTF(const string sym)
{
   if(IsBtcWeekendTurboActive(sym))
      return InpBtcWeekendScanTF;
   if(IsFastMtfSymbol(sym))
      return InpXauFastTF;
   return InpEntryTF;
}

string TimeframeShortName(const ENUM_TIMEFRAMES tf)
{
   switch(tf)
   {
      case PERIOD_M1:  return "M1";
      case PERIOD_M5:  return "M5";
      case PERIOD_M15: return "M15";
      case PERIOD_M30: return "M30";
      case PERIOD_H1:  return "H1";
      case PERIOD_H4:  return "H4";
      case PERIOD_D1:  return "D1";
      default:         return "TF";
   }
}

double GetPipPriceSize(const string sym)
{
   if(InpPipMode == PIP_CUSTOM_PRICE)
      return (InpCustomPipPrice > 0.0) ? InpCustomPipPrice : 0.10;

   if(IsGoldSymbol(sym))
      return 0.10;
   if(IsSilverSymbol(sym))
      return 0.01;
   if(IsBitcoinSymbol(sym))
      return 10.0;
   if(IsEthereumSymbol(sym))
      return 1.0;

   int    digits = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
   double point  = SymbolInfoDouble(sym, SYMBOL_POINT);
   if(point <= 0.0)
      point = 0.0001;

   if(IsCryptoOrIndexSymbol(sym))
   {
      if(digits <= 1) return point;
      if(digits == 2) return 1.0;
      return point * 10.0;
   }

   if(digits == 3 || digits == 5)
      return point * 10.0;
   return point;
}

bool IsForexMajorSymbol(const string sym)
{
   string u = sym;
   StringToUpper(u);
   return (StringFind(u, "EURUSD") == 0 || StringFind(u, "GBPUSD") == 0 ||
           StringFind(u, "USDJPY") == 0 || StringFind(u, "AUDUSD") == 0 ||
           StringFind(u, "USDCAD") == 0 || StringFind(u, "USDCHF") == 0 ||
           StringFind(u, "NZDUSD") == 0);
}

double GetMaxAllowedSpreadPips(const string sym, const double atrPips)
{
   if(IsBitcoinSymbol(sym) || IsSilverSymbol(sym) || IsCryptoOrIndexSymbol(sym))
      return MathMax(InpMaxSpreadPips, (atrPips > 0.0) ? (atrPips * 0.28) : (InpMaxSpreadPips * 2.0));
   if(IsForexMajorSymbol(sym))
      return InpMaxSpreadForexMajor;
   return InpMaxSpreadPips;
}

double PipsToPrice(const string sym, const double pips)
{
   return pips * GetPipPriceSize(sym);
}

double PriceToPips(const string sym, const double priceDiff)
{
   double pipSize = GetPipPriceSize(sym);
   if(pipSize <= 0.0)
      return 0.0;
   return priceDiff / pipSize;
}

double NormalizePrice(const string sym, const double price)
{
   int    digits   = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
   double tickSize = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_SIZE);
   if(tickSize > 0.0)
      return NormalizeDouble(MathRound(price / tickSize) * tickSize, digits);
   return NormalizeDouble(price, digits);
}

double GetPairAvgAtrPips(const string sym)
{
   int hM15 = INVALID_HANDLE;
   int hLtf = INVALID_HANDLE;
   for(int i = 0; i < g_pairCount; i++)
   {
      if(g_pairs[i].symbol == sym)
      {
         hM15 = g_pairs[i].hM15ATR;
         hLtf = g_pairs[i].hATR;
         break;
      }
   }

   double atrBuf[];
   ArraySetAsSeries(atrBuf, true);
   int copied = (hM15 != INVALID_HANDLE) ? CopyBuffer(hM15, 0, 1, 50, atrBuf) : 0;
   if(copied <= 0 && hLtf != INVALID_HANDLE)
      copied = CopyBuffer(hLtf, 0, 1, 50, atrBuf);
   if(copied <= 0)
      return 0.0;

   double sum = 0.0;
   int    cnt = 0;
   for(int i = 0; i < copied; i++)
   {
      if(atrBuf[i] > 0.0)
      {
         sum += atrBuf[i];
         cnt++;
      }
   }
   if(cnt <= 0)
      return 0.0;

   return PriceToPips(sym, sum / cnt);
}

double GetPairLiveAtrPips(const string sym)
{
   for(int i = 0; i < g_pairCount; i++)
   {
      if(g_pairs[i].symbol == sym)
      {
         if(g_pairs[i].eval.m15AtrPips > 0.0)
            return g_pairs[i].eval.m15AtrPips;
         break;
      }
   }
   return GetPairAvgAtrPips(sym);
}

void GetPairBaseIdealSLTP(const string sym, double &baseSL, double &baseTP1, double &baseTP2)
{
   if(IsGoldSymbol(sym))
   {
      baseSL  = InpStopLossPips;
      baseTP1 = InpTakeProfitPipsL1;
      baseTP2 = InpTakeProfitPipsL2;
      return;
   }

   string u = sym;
   StringToUpper(u);

   if(IsEthereumSymbol(sym))
   {
      // ETHUSD (1 pip = $1.00): Ideal M5/M15 intraday 2-layer = SL 30p ($30), TP1 30p ($30), TP2 50p ($50)
      baseSL  = 30.0;
      baseTP1 = 30.0;
      baseTP2 = 50.0;
   }
   else if(IsBitcoinSymbol(sym) || IsCryptoOrIndexSymbol(sym))
   {
      // BTCUSD (1 pip = $10.00): Ideal M5/M15 intraday 2-layer = SL 42p ($420), TP1 42p ($420), TP2 70p ($700)
      baseSL  = 42.0;
      baseTP1 = 42.0;
      baseTP2 = 70.0;
   }
   else if(StringFind(u, "GBPJPY") == 0)
   {
      // GBPJPY ("The Beast" high-vol Yen cross): Ideal M5/M15 intraday 2-layer = SL 35p, TP1 35p, TP2 60p
      baseSL  = 35.0;
      baseTP1 = 35.0;
      baseTP2 = 60.0;
   }
   else if(StringFind(u, "USDJPY") == 0)
   {
      // USDJPY (Yen major): Ideal M15/H1 intraday 2-layer = SL 25p, TP1 25p, TP2 42p
      baseSL  = 25.0;
      baseTP1 = 25.0;
      baseTP2 = 42.0;
   }
   else if(StringFind(u, "JPY") >= 0)
   {
      // Other JPY crosses: SL 30p, TP1 30p, TP2 50p
      baseSL  = 30.0;
      baseTP1 = 30.0;
      baseTP2 = 50.0;
   }
   else if(StringFind(u, "GBPUSD") == 0 || StringFind(u, "GBP") == 0)
   {
      // GBPUSD ("Cable" higher-beta major): Ideal M15/H1 intraday 2-layer = SL 25p, TP1 25p, TP2 42p
      baseSL  = 25.0;
      baseTP1 = 25.0;
      baseTP2 = 42.0;
   }
   else if(StringFind(u, "AUDUSD") == 0 || StringFind(u, "NZDUSD") == 0)
   {
      // AUDUSD / NZDUSD (Lower-vol commodity majors): Ideal M15/H1 intraday 2-layer = SL 18p, TP1 18p, TP2 30p
      baseSL  = 18.0;
      baseTP1 = 18.0;
      baseTP2 = 30.0;
   }
   else if(StringFind(u, "USDCAD") == 0)
   {
      // USDCAD (Oil-linked North American major): Ideal M15/H1 intraday 2-layer = SL 20p, TP1 20p, TP2 35p
      baseSL  = 20.0;
      baseTP1 = 20.0;
      baseTP2 = 35.0;
   }
   else
   {
      // EURUSD & other standard Forex majors: Ideal M15/H1 intraday 2-layer = SL 20p, TP1 20p, TP2 35p
      baseSL  = 20.0;
      baseTP1 = 20.0;
      baseTP2 = 35.0;
   }
}

void GetPairDynamicSLTP(const string sym, double &slPipsOut, double &tp1PipsOut, double &tp2PipsOut)
{
   double baseSL = InpStopLossPips, baseTP1 = InpTakeProfitPipsL1, baseTP2 = InpTakeProfitPipsL2;
   GetPairBaseIdealSLTP(sym, baseSL, baseTP1, baseTP2);

   slPipsOut  = baseSL;
   tp1PipsOut = baseTP1;
   tp2PipsOut = baseTP2;

   bool isGold = IsGoldSymbol(sym);
   if(isGold && !InpUseDynamicXauSLTP)
      return;
   if(!isGold && !InpUseDynamicPairSLTP)
      return;

   string u = sym;
   StringToUpper(u);
   double avgAtrPips  = GetPairAvgAtrPips(sym);
   double liveAtrPips = GetPairLiveAtrPips(sym);
   double effAtrPips  = (liveAtrPips > 0.0 && avgAtrPips > 0.0) ? (liveAtrPips * 0.60 + avgAtrPips * 0.40)
                                                                : ((avgAtrPips > 0.0) ? avgAtrPips : liveAtrPips);

   double dynSL = baseSL;
   if(isGold)
   {
      // Optional Adaptive XAUUSD SL if InpUseDynamicXauSLTP is explicitly enabled (50p..75p)
      dynSL = (effAtrPips > 0.0) ? MathMax(50.0, MathMin(75.0, effAtrPips * 0.65)) : baseSL;
   }
   else if(IsEthereumSymbol(sym))
   {
      // ETHUSD (1 pip = $1): Intraday M5/M15 window 22..45 pips ($22..$45)
      dynSL = (effAtrPips > 0.0) ? MathMax(22.0, MathMin(45.0, effAtrPips * 1.35)) : baseSL;
   }
   else if(IsBitcoinSymbol(sym) || IsCryptoOrIndexSymbol(sym))
   {
      // BTCUSD (1 pip = $10): Tight intraday M5/M15 window 36..50 pips ($360..$500), TP1 36..50p, TP2 60..83p
      dynSL = (effAtrPips > 0.0) ? MathMax(36.0, MathMin(50.0, effAtrPips * 1.35)) : baseSL;
   }
   else if(StringFind(u, "GBPJPY") == 0)
   {
      // GBPJPY ("The Beast"): Intraday M5/M15 window SL 30..42p, TP1 30..42p, TP2 50..70p
      dynSL = (effAtrPips > 0.0) ? MathMax(30.0, MathMin(42.0, effAtrPips * 2.40)) : baseSL;
   }
   else if(StringFind(u, "USDJPY") == 0)
   {
      // USDJPY: Intraday M15/H1 window SL 22..30p, TP1 22..30p, TP2 37..50p
      dynSL = (effAtrPips > 0.0) ? MathMax(22.0, MathMin(30.0, effAtrPips * 2.30)) : baseSL;
   }
   else if(StringFind(u, "JPY") >= 0)
   {
      // Other JPY crosses: Intraday window SL 25..36p
      dynSL = (effAtrPips > 0.0) ? MathMax(25.0, MathMin(36.0, effAtrPips * 2.30)) : baseSL;
   }
   else if(StringFind(u, "GBPUSD") == 0 || StringFind(u, "GBP") == 0)
   {
      // GBPUSD ("Cable"): Intraday M15/H1 window SL 22..30p, TP1 22..30p, TP2 37..50p
      dynSL = (effAtrPips > 0.0) ? MathMax(22.0, MathMin(30.0, effAtrPips * 2.80)) : baseSL;
   }
   else if(StringFind(u, "AUDUSD") == 0 || StringFind(u, "NZDUSD") == 0)
   {
      // AUDUSD / NZDUSD: Intraday M15/H1 window SL 16..22p, TP1 16..22p, TP2 27..37p
      dynSL = (effAtrPips > 0.0) ? MathMax(16.0, MathMin(22.0, effAtrPips * 2.60)) : baseSL;
   }
   else if(StringFind(u, "USDCAD") == 0)
   {
      // USDCAD: Intraday M15/H1 window SL 18..24p, TP1 18..24p, TP2 30..40p
      dynSL = (effAtrPips > 0.0) ? MathMax(18.0, MathMin(24.0, effAtrPips * 2.70)) : baseSL;
   }
   else
   {
      // EURUSD & other standard Forex majors: Intraday M15/H1 window SL 18..24p, TP1 18..24p, TP2 30..40p
      dynSL = (effAtrPips > 0.0) ? MathMax(18.0, MathMin(24.0, effAtrPips * 2.80)) : baseSL;
   }

   // Ensure SL has safe breathing room above normal trading spread (capped by max allowed spread so weekend/rollover spikes don't inflate SL)
   MqlTick tk;
   if(SymbolInfoTick(sym, tk) && tk.ask > tk.bid)
   {
      double rawSpreadP = PriceToPips(sym, tk.ask - tk.bid);
      double maxAllowed = GetMaxAllowedSpreadPips(sym, effAtrPips);
      double effSpreadP = MathMin(rawSpreadP, maxAllowed);
      if(effSpreadP > 0.0)
         dynSL = MathMax(dynSL, MathCeil(effSpreadP * 3.0));
   }

   double tp1Ratio = (baseSL > 0.0) ? (baseTP1 / baseSL) : 1.0;
   double tp2Ratio = (baseSL > 0.0) ? (baseTP2 / baseSL) : (100.0 / 60.0);

   slPipsOut  = MathMax(12.0, MathRound(dynSL));
   tp1PipsOut = MathMax(12.0, MathRound(slPipsOut * tp1Ratio));
   tp2PipsOut = MathMax(tp1PipsOut + 6.0, MathRound(slPipsOut * tp2Ratio));
}

datetime GetDayStart(const datetime refTime)
{
   MqlDateTime dt;
   TimeToStruct(refTime, dt);
   dt.hour = 0;
   dt.min  = 0;
   dt.sec  = 0;
   return StructToTime(dt);
}

//+------------------------------------------------------------------+
//| Server Time -> UTC / WIB (UTC+7) Display Conversion Helpers      |
//| (All trading rules & comparisons strictly use Broker Server Time)|
//+------------------------------------------------------------------+
long GetServerUtcOffsetSec()
{
   datetime srvNow = TimeTradeServer();
   if(srvNow <= 0)
      srvNow = TimeCurrent();
   long rawOffset = (long)srvNow - (long)TimeGMT();
   // Round to nearest 15 minutes (900s) to absorb minor tick/clock jitter
   long rounded = (long)MathRound((double)rawOffset / 900.0) * 900;
   if(rounded < -12 * 3600 || rounded > 14 * 3600)
      return 0;
   return rounded;
}

datetime ServerTimeToUtc(const datetime srvTime)
{
   if(srvTime <= 0)
      return 0;
   return (datetime)((long)srvTime - GetServerUtcOffsetSec());
}

datetime ServerTimeToWIB(const datetime srvTime)
{
   if(srvTime <= 0)
      return 0;
   return (datetime)((long)ServerTimeToUtc(srvTime) + 7 * 3600);
}

int ServerHourToWIB(const int srvHour)
{
   int shiftHours = (int)MathRound((double)(7 * 3600 - GetServerUtcOffsetSec()) / 3600.0);
   int h = (srvHour + shiftHours) % 24;
   if(h < 0)
      h += 24;
   return h;
}

string FormatServerWindowToWIB(const int startH, const int startM, const int endH, const int endM)
{
   int shiftMin = (int)MathRound((double)(7 * 3600 - GetServerUtcOffsetSec()) / 60.0);
   int sTotal   = ((startH * 60 + startM + shiftMin) % 1440 + 1440) % 1440;
   int eTotal   = ((endH * 60 + endM + shiftMin) % 1440 + 1440) % 1440;
   return StringFormat("%02d:%02d-%02d:%02d WIB", sTotal / 60, sTotal % 60, eTotal / 60, eTotal % 60);
}

string FormatWeekdayHourWIB(const int srvWeekday, const int srvHour)
{
   static const string days[] = {"Minggu", "Senin", "Selasa", "Rabu", "Kamis", "Jumat", "Sabtu"};
   int shiftHours = (int)MathRound((double)(7 * 3600 - GetServerUtcOffsetSec()) / 3600.0);
   int totalH     = srvHour + shiftHours;
   int dayIdx     = ((srvWeekday % 7) + 7) % 7;
   while(totalH >= 24) { totalH -= 24; dayIdx = (dayIdx + 1) % 7; }
   while(totalH < 0)   { totalH += 24; dayIdx = (dayIdx + 6) % 7; }
   return StringFormat("%s >= %02d:00 WIB", days[dayIdx], totalH);
}

//+------------------------------------------------------------------+
//| Extract Broker Suffix & Currencies for Fundamental Mapping       |
//+------------------------------------------------------------------+
string DetectBrokerSuffix(const string chartSym)
{
   int len = StringLen(chartSym);
   if(len <= 6)
      return "";

   for(int i = 3; i < len; i++)
   {
      ushort ch = StringGetCharacter(chartSym, i);
      if(ch == '.' || ch == '_' || ch == '-' || ch == '#')
         return StringSubstr(chartSym, i);
   }

   if(len > 6 && len <= 10)
      return StringSubstr(chartSym, 6);

   return "";
}

void ExtractPairCurrencies(const string sym, string &baseCcy, string &quoteCcy)
{
   baseCcy  = SymbolInfoString(sym, SYMBOL_CURRENCY_BASE);
   quoteCcy = SymbolInfoString(sym, SYMBOL_CURRENCY_PROFIT);
   StringToUpper(baseCcy);
   StringToUpper(quoteCcy);

   if(quoteCcy == "USC" || quoteCcy == "USX" || quoteCcy == "CENT")
      quoteCcy = "USD";
   if(IsGoldSymbol(sym) || baseCcy == "GOLD")
      baseCcy = "XAU";
   if(IsSilverSymbol(sym) || baseCcy == "SILVER")
      baseCcy = "XAG";
   if(IsBitcoinSymbol(sym) || baseCcy == "BITCOIN")
      baseCcy = "BTC";
   if(IsEthereumSymbol(sym) || baseCcy == "ETHEREUM")
      baseCcy = "ETH";

   string clean = sym;
   StringToUpper(clean);
   if(StringLen(baseCcy) < 3 && StringLen(clean) >= 6)
      baseCcy = StringSubstr(clean, 0, 3);
   if(StringLen(quoteCcy) < 3 && StringLen(clean) >= 6)
      quoteCcy = StringSubstr(clean, 3, 3);
}

bool IsBrokerSymbolTradable(const string sym)
{
   if(!SymbolSelect(sym, true) || !SymbolInfoInteger(sym, SYMBOL_SELECT))
      return false;
   return (SymbolInfoInteger(sym, SYMBOL_TRADE_MODE) == SYMBOL_TRADE_MODE_FULL);
}

string ResolveBrokerSymbol(const string rawInput, const string detectedSuffix)
{
   string token = rawInput;
   StringTrimLeft(token);
   StringTrimRight(token);
   if(token == "")
      return "";

   string targetUpper = token;
   StringToUpper(targetUpper);
   string targetWithSuf = targetUpper + detectedSuffix;
   StringToUpper(targetWithSuf);

   // 1. Prioritize token + auto-detected broker suffix (e.g. EURUSD.vxc) that is tradable
   if(InpAutoDetectSuffix && detectedSuffix != "")
   {
      string withSuffix = token + detectedSuffix;
      if(IsBrokerSymbolTradable(withSuffix))
         return withSuffix;

      int totalSuf = SymbolsTotal(false);
      for(int i = 0; i < totalSuf; i++)
      {
         string cand = SymbolName(i, false);
         string candUpper = cand;
         StringToUpper(candUpper);
         if(candUpper == targetWithSuf && IsBrokerSymbolTradable(cand))
            return cand;
      }
   }

   // 2. Try exact name if tradable
   if(IsBrokerSymbolTradable(token))
      return token;

   // 3. Case-insensitive exact match
   int total = SymbolsTotal(false);
   for(int i = 0; i < total; i++)
   {
      string cand = SymbolName(i, false);
      string candUpper = cand;
      StringToUpper(candUpper);
      if(candUpper == targetUpper && IsBrokerSymbolTradable(cand))
         return cand;
   }

   // 4. Fallback tradable prefix match
   for(int i = 0; i < total; i++)
   {
      string cand = SymbolName(i, false);
      string candUpper = cand;
      StringToUpper(candUpper);
      if(StringFind(candUpper, targetUpper) == 0 &&
         StringLen(candUpper) <= StringLen(targetUpper) + 6 &&
         IsBrokerSymbolTradable(cand))
      {
         return cand;
      }
   }

   return "";
}

bool IsSymbolAlreadyRegistered(const string sym)
{
   for(int i = 0; i < g_pairCount; i++)
   {
      if(g_pairs[i].symbol == sym)
         return true;
   }
   return false;
}

//+------------------------------------------------------------------+
//| Configure Broker-Compatible Filling Mode per Symbol              |
//+------------------------------------------------------------------+
void ConfigureFillingMode(const string sym)
{
   int fillingFlags = (int)SymbolInfoInteger(sym, SYMBOL_FILLING_MODE);
   if((fillingFlags & SYMBOL_FILLING_FOK) == SYMBOL_FILLING_FOK)
      g_trade.SetTypeFilling(ORDER_FILLING_FOK);
   else if((fillingFlags & SYMBOL_FILLING_IOC) == SYMBOL_FILLING_IOC)
      g_trade.SetTypeFilling(ORDER_FILLING_IOC);
   else
      g_trade.SetTypeFilling(ORDER_FILLING_RETURN);
}

//+------------------------------------------------------------------+
//| Struct Reset & Pair Context Helpers                              |
//+------------------------------------------------------------------+
void ResetSnR(SnRInfo &s)
{
   s.valid             = false;
   s.supportLevel      = 0.0;
   s.resistanceLevel   = 0.0;
   s.supportTouches    = 0;
   s.resistanceTouches = 0;
   s.buyBounce         = false;
   s.sellBounce        = false;
   s.buyBreakout       = false;
   s.sellBreakout      = false;
   s.buyBreakRetest    = false;
   s.sellBreakRetest   = false;
   s.breakStructLevel  = 0.0;
   s.breakInvalidPrice = 0.0;
   s.nextOpposingSnR   = 0.0;
   s.label             = "N/A";
}

void ResetFibo(FiboInfo &f)
{
   f.valid         = false;
   f.isBullImpulse = true;
   f.swingHigh     = 0.0;
   f.swingLow      = 0.0;
   f.swingHighTime = 0;
   f.swingLowTime  = 0;
   f.fib382        = 0.0;
   f.fib500        = 0.0;
   f.fib618        = 0.0;
   f.retraceRatio  = 0.0;
   f.inGoldenZone  = false;
   f.inValidZone   = false;
   f.label         = "N/A";
}

void ResetNews(NewsStatus &n)
{
   n.blocked          = false;
   n.inNewsWindow     = false;
   n.xauNewsMode      = false;
   n.postReleaseReady = false;
   n.blockReason      = "";
   n.upcomingText     = "Aman (No High News)";
   n.biasScore        = 0;
   n.highImpactBias   = 0;
   n.biasLabel        = "NEUTRAL";
   n.latestHeadline   = "";
}

void ResetPairLearning(PairLearningMemory &lrn)
{
   lrn.wins                = 0;
   lrn.losses              = 0;
   lrn.consecWins          = 0;
   lrn.consecLosses        = 0;
   lrn.adaptiveMinScore    = InpMinConfluenceScore;
   lrn.penBreak            = 0;
   lrn.penBounce           = 0;
   lrn.penTrendFibo        = 0;
   lrn.multiBonus          = 0;
   lrn.maxEmaDistAtr       = 1.25;
   lrn.maxBuyRSI           = 65.0;
   lrn.minSellRSI          = 35.0;
   lrn.maxOpposingWick     = 0.90;
   lrn.requireFiboZone     = false;
   lrn.blockSoloBreak      = false;
   lrn.lastDecayDay        = 0;
   lrn.lastLesson          = "Siap Belajar Mandiri";
}

bool AddPairContext(const string sym)
{
   if(sym == "" || g_pairCount >= MAX_SCAN_PAIRS || IsSymbolAlreadyRegistered(sym))
      return false;

   if(!SymbolSelect(sym, true))
      return false;

   int idx = g_pairCount;
   ArrayResize(g_pairs, idx + 1);

   g_pairs[idx].symbol          = sym;
   ExtractPairCurrencies(sym, g_pairs[idx].baseCcy, g_pairs[idx].quoteCcy);
   g_pairs[idx].pipSize         = GetPipPriceSize(sym);
   g_pairs[idx].entryTF         = GetEffectiveEntryTF(sym);
   g_pairs[idx].lastBarTime       = 0;
   g_pairs[idx].lastFastRefresh   = 0;
   g_pairs[idx].lastCloseTime     = 0;
   g_pairs[idx].lastLossCloseTime = 0;
   g_pairs[idx].lastLossDir       = 0;
   g_pairs[idx].lastSlBucket      = 0;
   g_pairs[idx].lastSlBucketDir   = 0;
   g_pairs[idx].asianCacheDay     = 0;
   g_pairs[idx].asianCacheValid   = false;
   g_pairs[idx].asianCacheHigh    = 0.0;
   g_pairs[idx].asianCacheLow     = 0.0;
   g_pairs[idx].startupSynced     = false;

   ENUM_TIMEFRAMES effTF = g_pairs[idx].entryTF;

   g_pairs[idx].hH4Fast     = iMA(sym, InpXauMacroTF, InpH1FastEMA, 0, MODE_EMA, PRICE_CLOSE);
   g_pairs[idx].hH4Slow     = iMA(sym, InpXauMacroTF, InpH1SlowEMA, 0, MODE_EMA, PRICE_CLOSE);
   g_pairs[idx].hH4ATR      = iATR(sym, InpXauMacroTF, InpATRPeriod);
   g_pairs[idx].hH1Fast     = iMA(sym, InpTrendTF, InpH1FastEMA, 0, MODE_EMA, PRICE_CLOSE);
   g_pairs[idx].hH1Slow     = iMA(sym, InpTrendTF, InpH1SlowEMA, 0, MODE_EMA, PRICE_CLOSE);
   g_pairs[idx].hH1ATR      = iATR(sym, InpTrendTF, InpATRPeriod);
   g_pairs[idx].hM15Fast    = iMA(sym, InpEntryTF, InpEntryFastEMA, 0, MODE_EMA, PRICE_CLOSE);
   g_pairs[idx].hM15Slow    = iMA(sym, InpEntryTF, InpEntrySlowEMA, 0, MODE_EMA, PRICE_CLOSE);
   g_pairs[idx].hM15ATR     = iATR(sym, InpEntryTF, InpATRPeriod);
   g_pairs[idx].hEntryFast  = iMA(sym, effTF, InpEntryFastEMA, 0, MODE_EMA, PRICE_CLOSE);
   g_pairs[idx].hEntrySlow  = iMA(sym, effTF, InpEntrySlowEMA, 0, MODE_EMA, PRICE_CLOSE);
   g_pairs[idx].hFastMomEMA = iMA(sym, effTF, InpFastMomentumEMA, 0, MODE_EMA, PRICE_CLOSE);
   g_pairs[idx].hBB         = iBands(sym, effTF, InpBBPeriod, 0, InpBBDeviation, PRICE_CLOSE);
   g_pairs[idx].hRSI        = iRSI(sym, effTF, InpRSIPeriod, PRICE_CLOSE);
   g_pairs[idx].hADX        = iADX(sym, effTF, InpADXPeriod);
   g_pairs[idx].hATR        = iATR(sym, effTF, InpATRPeriod);
   g_pairs[idx].hMACD       = iMACD(sym, effTF, InpMACDFast, InpMACDSlow, InpMACDSignal, PRICE_CLOSE);

   if(g_pairs[idx].hH4Fast == INVALID_HANDLE || g_pairs[idx].hH4Slow == INVALID_HANDLE ||
      g_pairs[idx].hH4ATR == INVALID_HANDLE ||
      g_pairs[idx].hH1Fast == INVALID_HANDLE || g_pairs[idx].hH1Slow == INVALID_HANDLE ||
      g_pairs[idx].hH1ATR == INVALID_HANDLE ||
      g_pairs[idx].hM15Fast == INVALID_HANDLE || g_pairs[idx].hM15Slow == INVALID_HANDLE ||
      g_pairs[idx].hM15ATR == INVALID_HANDLE ||
      g_pairs[idx].hEntryFast == INVALID_HANDLE || g_pairs[idx].hEntrySlow == INVALID_HANDLE ||
      g_pairs[idx].hFastMomEMA == INVALID_HANDLE || g_pairs[idx].hBB == INVALID_HANDLE ||
      g_pairs[idx].hRSI == INVALID_HANDLE || g_pairs[idx].hADX == INVALID_HANDLE ||
      g_pairs[idx].hATR == INVALID_HANDLE || g_pairs[idx].hMACD == INVALID_HANDLE)
   {
      PrintFormat("[INIT WARN] Gagal membuat indikator untuk %s - pair dilewati.", sym);
      if(g_pairs[idx].hH4Fast     != INVALID_HANDLE) IndicatorRelease(g_pairs[idx].hH4Fast);
      if(g_pairs[idx].hH4Slow     != INVALID_HANDLE) IndicatorRelease(g_pairs[idx].hH4Slow);
      if(g_pairs[idx].hH4ATR      != INVALID_HANDLE) IndicatorRelease(g_pairs[idx].hH4ATR);
      if(g_pairs[idx].hH1Fast     != INVALID_HANDLE) IndicatorRelease(g_pairs[idx].hH1Fast);
      if(g_pairs[idx].hH1Slow     != INVALID_HANDLE) IndicatorRelease(g_pairs[idx].hH1Slow);
      if(g_pairs[idx].hH1ATR      != INVALID_HANDLE) IndicatorRelease(g_pairs[idx].hH1ATR);
      if(g_pairs[idx].hM15Fast    != INVALID_HANDLE) IndicatorRelease(g_pairs[idx].hM15Fast);
      if(g_pairs[idx].hM15Slow    != INVALID_HANDLE) IndicatorRelease(g_pairs[idx].hM15Slow);
      if(g_pairs[idx].hM15ATR     != INVALID_HANDLE) IndicatorRelease(g_pairs[idx].hM15ATR);
      if(g_pairs[idx].hEntryFast  != INVALID_HANDLE) IndicatorRelease(g_pairs[idx].hEntryFast);
      if(g_pairs[idx].hEntrySlow  != INVALID_HANDLE) IndicatorRelease(g_pairs[idx].hEntrySlow);
      if(g_pairs[idx].hFastMomEMA != INVALID_HANDLE) IndicatorRelease(g_pairs[idx].hFastMomEMA);
      if(g_pairs[idx].hBB         != INVALID_HANDLE) IndicatorRelease(g_pairs[idx].hBB);
      if(g_pairs[idx].hRSI        != INVALID_HANDLE) IndicatorRelease(g_pairs[idx].hRSI);
      if(g_pairs[idx].hADX        != INVALID_HANDLE) IndicatorRelease(g_pairs[idx].hADX);
      if(g_pairs[idx].hATR        != INVALID_HANDLE) IndicatorRelease(g_pairs[idx].hATR);
      if(g_pairs[idx].hMACD       != INVALID_HANDLE) IndicatorRelease(g_pairs[idx].hMACD);
      ArrayResize(g_pairs, idx);
      return false;
   }

   g_pairs[idx].eval.buyScore        = 0;
   g_pairs[idx].eval.sellScore       = 0;
   g_pairs[idx].eval.buyMethodCount  = 0;
   g_pairs[idx].eval.sellMethodCount = 0;
   g_pairs[idx].eval.buyMethodValid  = false;
   g_pairs[idx].eval.sellMethodValid = false;
   g_pairs[idx].eval.buyMethodName   = "-";
   g_pairs[idx].eval.sellMethodName  = "-";
   g_pairs[idx].eval.volatilityOK    = true;
   g_pairs[idx].eval.htfTrend        = "WAIT";
   g_pairs[idx].eval.ltfStructure    = "WAIT";
   g_pairs[idx].eval.mtfSummary      = "WAIT";
   g_pairs[idx].eval.mtfBullCount    = 0;
   g_pairs[idx].eval.mtfBearCount    = 0;
   g_pairs[idx].eval.scanTfLabel     = TimeframeShortName(effTF);
   g_pairs[idx].eval.atrPips         = 0.0;
   g_pairs[idx].eval.m15AtrPips      = 0.0;
   g_pairs[idx].eval.atrRatio        = 1.0;
   g_pairs[idx].eval.rsiVal          = 0.0;
   g_pairs[idx].eval.adxVal          = 0.0;
   g_pairs[idx].eval.spreadPips      = 0.0;
   g_pairs[idx].eval.emaDistAtr      = 0.0;
   g_pairs[idx].eval.wickRatio       = 0.0;
   g_pairs[idx].eval.statusNote      = "Sinkronisasi...";
   g_pairs[idx].mlBuyProb            = -1.0;
   g_pairs[idx].mlSellProb           = -1.0;
   g_pairs[idx].mlBuyVerdict         = "N/A";
   g_pairs[idx].mlSellVerdict        = "N/A";
   ResetSnR(g_pairs[idx].eval.snr);
   ResetFibo(g_pairs[idx].eval.fibo);
   ResetNews(g_pairs[idx].eval.news);
   ResetPairLearning(g_pairs[idx].learn);

   g_pairCount++;
   return true;
}

bool SyncPairEffectiveTF(PairContext &ctx)
{
   ENUM_TIMEFRAMES targetTF = GetEffectiveEntryTF(ctx.symbol);
   if(ctx.entryTF == targetTF)
      return true;

   int newEntryFast  = iMA(ctx.symbol, targetTF, InpEntryFastEMA, 0, MODE_EMA, PRICE_CLOSE);
   int newEntrySlow  = iMA(ctx.symbol, targetTF, InpEntrySlowEMA, 0, MODE_EMA, PRICE_CLOSE);
   int newFastMomEMA = iMA(ctx.symbol, targetTF, InpFastMomentumEMA, 0, MODE_EMA, PRICE_CLOSE);
   int newBB         = iBands(ctx.symbol, targetTF, InpBBPeriod, 0, InpBBDeviation, PRICE_CLOSE);
   int newRSI        = iRSI(ctx.symbol, targetTF, InpRSIPeriod, PRICE_CLOSE);
   int newADX        = iADX(ctx.symbol, targetTF, InpADXPeriod);
   int newATR        = iATR(ctx.symbol, targetTF, InpATRPeriod);
   int newMACD       = iMACD(ctx.symbol, targetTF, InpMACDFast, InpMACDSlow, InpMACDSignal, PRICE_CLOSE);

   if(newEntryFast == INVALID_HANDLE || newEntrySlow == INVALID_HANDLE ||
      newFastMomEMA == INVALID_HANDLE || newBB == INVALID_HANDLE ||
      newRSI == INVALID_HANDLE || newADX == INVALID_HANDLE ||
      newATR == INVALID_HANDLE || newMACD == INVALID_HANDLE)
   {
      if(newEntryFast  != INVALID_HANDLE) IndicatorRelease(newEntryFast);
      if(newEntrySlow  != INVALID_HANDLE) IndicatorRelease(newEntrySlow);
      if(newFastMomEMA != INVALID_HANDLE) IndicatorRelease(newFastMomEMA);
      if(newBB         != INVALID_HANDLE) IndicatorRelease(newBB);
      if(newRSI        != INVALID_HANDLE) IndicatorRelease(newRSI);
      if(newADX        != INVALID_HANDLE) IndicatorRelease(newADX);
      if(newATR        != INVALID_HANDLE) IndicatorRelease(newATR);
      if(newMACD       != INVALID_HANDLE) IndicatorRelease(newMACD);
      return false;
   }

   if(ctx.hEntryFast  != INVALID_HANDLE) IndicatorRelease(ctx.hEntryFast);
   if(ctx.hEntrySlow  != INVALID_HANDLE) IndicatorRelease(ctx.hEntrySlow);
   if(ctx.hFastMomEMA != INVALID_HANDLE) IndicatorRelease(ctx.hFastMomEMA);
   if(ctx.hBB         != INVALID_HANDLE) IndicatorRelease(ctx.hBB);
   if(ctx.hRSI        != INVALID_HANDLE) IndicatorRelease(ctx.hRSI);
   if(ctx.hADX        != INVALID_HANDLE) IndicatorRelease(ctx.hADX);
   if(ctx.hATR        != INVALID_HANDLE) IndicatorRelease(ctx.hATR);
   if(ctx.hMACD       != INVALID_HANDLE) IndicatorRelease(ctx.hMACD);

   ctx.hEntryFast       = newEntryFast;
   ctx.hEntrySlow       = newEntrySlow;
   ctx.hFastMomEMA      = newFastMomEMA;
   ctx.hBB              = newBB;
   ctx.hRSI             = newRSI;
   ctx.hADX             = newADX;
   ctx.hATR             = newATR;
   ctx.hMACD            = newMACD;
   ctx.entryTF          = targetTF;
   ctx.lastBarTime      = 0;
   ctx.lastFastRefresh  = 0;
   ctx.eval.scanTfLabel = TimeframeShortName(targetTF);

   PrintFormat("[TF SWITCH] %s: Timeframe analisa otomatis beralih ke %s (%s)",
               ctx.symbol, TimeframeShortName(targetTF),
               (IsBtcWeekendTurboActive(ctx.symbol) ? "Weekend BTC Turbo Mode" : "Weekday Mode"));
   return true;
}

void ReleaseAllPairs()
{
   for(int i = 0; i < g_pairCount; i++)
   {
      if(g_pairs[i].hH4Fast     != INVALID_HANDLE) IndicatorRelease(g_pairs[i].hH4Fast);
      if(g_pairs[i].hH4Slow     != INVALID_HANDLE) IndicatorRelease(g_pairs[i].hH4Slow);
      if(g_pairs[i].hH4ATR      != INVALID_HANDLE) IndicatorRelease(g_pairs[i].hH4ATR);
      if(g_pairs[i].hH1Fast     != INVALID_HANDLE) IndicatorRelease(g_pairs[i].hH1Fast);
      if(g_pairs[i].hH1Slow     != INVALID_HANDLE) IndicatorRelease(g_pairs[i].hH1Slow);
      if(g_pairs[i].hH1ATR      != INVALID_HANDLE) IndicatorRelease(g_pairs[i].hH1ATR);
      if(g_pairs[i].hM15Fast    != INVALID_HANDLE) IndicatorRelease(g_pairs[i].hM15Fast);
      if(g_pairs[i].hM15Slow    != INVALID_HANDLE) IndicatorRelease(g_pairs[i].hM15Slow);
      if(g_pairs[i].hM15ATR     != INVALID_HANDLE) IndicatorRelease(g_pairs[i].hM15ATR);
      if(g_pairs[i].hEntryFast  != INVALID_HANDLE) IndicatorRelease(g_pairs[i].hEntryFast);
      if(g_pairs[i].hEntrySlow  != INVALID_HANDLE) IndicatorRelease(g_pairs[i].hEntrySlow);
      if(g_pairs[i].hFastMomEMA != INVALID_HANDLE) IndicatorRelease(g_pairs[i].hFastMomEMA);
      if(g_pairs[i].hBB         != INVALID_HANDLE) IndicatorRelease(g_pairs[i].hBB);
      if(g_pairs[i].hRSI        != INVALID_HANDLE) IndicatorRelease(g_pairs[i].hRSI);
      if(g_pairs[i].hADX        != INVALID_HANDLE) IndicatorRelease(g_pairs[i].hADX);
      if(g_pairs[i].hATR        != INVALID_HANDLE) IndicatorRelease(g_pairs[i].hATR);
      if(g_pairs[i].hMACD       != INVALID_HANDLE) IndicatorRelease(g_pairs[i].hMACD);
   }
   ArrayResize(g_pairs, 0);
   g_pairCount = 0;
}

//+------------------------------------------------------------------+
//| Expert Initialization Function                                   |
//+------------------------------------------------------------------+
int OnInit()
{
   if(InpEntryLayers <= 0 || InpEntryLayers > 10 || InpLotPerLayer <= 0.0 || InpSlippagePoints < 0)
   {
      Print("[INIT ERROR] Parameter Layer, LotPerLayer, atau Slippage tidak valid.");
      return INIT_PARAMETERS_INCORRECT;
   }
   if(InpStopLossPips <= 0.0 || InpTakeProfitPipsL1 <= 0.0 || InpTakeProfitPipsL2 <= 0.0)
   {
      Print("[INIT ERROR] Stop Loss dan Take Profit L1/L2 harus > 0 pips.");
      return INIT_PARAMETERS_INCORRECT;
   }
   if(InpEnableAutoSLPlus && (InpSLPlusTriggerPips <= 0.0 || InpSLPlusDistancePips <= 0.0))
   {
      Print("[INIT ERROR] Parameter Auto SL+ (-20 pts) harus > 0.");
      return INIT_PARAMETERS_INCORRECT;
   }
   if(InpEnableDailyLimits && (InpDailyProfitTarget <= 0.0 || InpMaxDailyLossAmount <= 0.0))
   {
      Print("[INIT ERROR] Target Profit Harian dan Batas Loss Harian harus > 0.");
      return INIT_PARAMETERS_INCORRECT;
   }
   if(InpMinConfluenceScore < 50 || InpMinConfluenceScore > 100)
   {
      Print("[INIT ERROR] InpMinConfluenceScore harus antara 50 dan 100.");
      return INIT_PARAMETERS_INCORRECT;
   }
   if(InpFiboLookbackBars < 25 || InpFiboSwingStrength < 1 || InpSnRLookbackBars < 30 || InpSnRPivotStrength < 1)
   {
      Print("[INIT ERROR] Parameter Lookback Fibonacci / SnR tidak valid.");
      return INIT_PARAMETERS_INCORRECT;
   }
   if(InpH1FastEMA <= 0 || InpH1FastEMA >= InpH1SlowEMA ||
      InpEntryFastEMA <= 0 || InpEntryFastEMA >= InpEntrySlowEMA ||
      InpFastMomentumEMA <= 0 || InpFastMomentumEMA >= InpEntryFastEMA ||
      InpBBPeriod < 10 || InpBBDeviation <= 0.0)
   {
      Print("[INIT ERROR] Periode EMA / Bollinger Bands tidak valid.");
      return INIT_PARAMETERS_INCORRECT;
   }
   if(InpTierBScoreOffset < 0 || InpTierBScoreOffset > 15 ||
      InpTierSMinScore < 70 || InpTierSMinScore > 100 ||
      InpTierSLotMultiplier < 1.0 || InpTierSLotMultiplier > 2.0 ||
      InpMaxCyclesPerSymbol < 1 || InpMaxCyclesPerSymbol > 4 ||
      InpEarlyRiskCutPct <= 0.1 || InpEarlyRiskCutPct >= 1.0 ||
      InpEarlyRiskRemainPct <= 0.05 || InpEarlyRiskRemainPct >= 0.95 ||
      InpTrailAtrMultiplier <= 0.2 || InpRunnerTP2Ratio < 1.2 ||
      InpReversalMinScore < 70 || InpReversalMinScore > 100 ||
      InpReversalMinLossRatio <= 0.1 || InpReversalMinLossRatio >= 0.95)
   {
      Print("[INIT ERROR] Parameter Tier/FreeRoll/Trailing/EarlyCut/Reversal v4.18 tidak valid.");
      return INIT_PARAMETERS_INCORRECT;
   }
   if(InpEnableDailyLimits && InpDailyMidProfitTarget > 0.0 &&
      (InpDailyMidProfitTarget < InpDailyMinProfitTarget || InpDailyMidProfitTarget > InpDailyProfitTarget))
   {
      Print("[INIT ERROR] InpDailyMidProfitTarget harus di antara InpDailyMinProfitTarget dan InpDailyProfitTarget.");
      return INIT_PARAMETERS_INCORRECT;
   }
   if(InpMLMinWinProb < 0.40 || InpMLMinWinProb > 0.90 || InpSameDirSLCooldownMin < 0)
   {
      Print("[INIT ERROR] InpMLMinWinProb harus 0.40..0.90 dan InpSameDirSLCooldownMin >= 0.");
      return INIT_PARAMETERS_INCORRECT;
   }
   if(InpRiskPercentPerTrade < 0.05 || InpRiskPercentPerTrade > 5.0 ||
      InpMaxRiskPercentPerTrade < InpRiskPercentPerTrade || InpMaxRiskPercentPerTrade > 10.0 ||
      InpMaxTotalOpenRiskPct < 0.0 || InpMaxTotalOpenRiskPct > 25.0 ||
      InpMaxLotPerLayerCap < 0.01 || InpMaxDailyLossPct < 0.0 || InpMaxDailyLossPct > 50.0 ||
      InpSLPlusMinLockPctTP1 < 0.0 || InpSLPlusMinLockPctTP1 > 0.65 ||
      InpSnRBreakRetestMaxBars < 2 || InpSnRBreakRetestMaxBars > 30 ||
      InpSnRBreakMinRR < 1.0 || InpSnRBreakMinRR > 4.0 ||
      InpExpMinRR < 1.0 || InpExpMinRR > 4.0)
   {
      Print("[INIT ERROR] Parameter Risk-Based Sizing / SNR_BREAK_RETEST / Exp Modules v4.25 tidak valid.");
      return INIT_PARAMETERS_INCORRECT;
   }

   g_trade.SetExpertMagicNumber(InpMagicNumber);
   g_trade.SetDeviationInPoints((ulong)InpSlippagePoints);
   g_trade.SetAsyncMode(false);

   ReleaseAllPairs();
   AddPairContext(_Symbol);

   if(InpScanMode == SCAN_MULTI_PAIR && InpPairList != "")
   {
      string suffix = InpAutoDetectSuffix ? DetectBrokerSuffix(_Symbol) : "";
      string tokens[];
      int count = StringSplit(InpPairList, ',', tokens);
      for(int i = 0; i < count && g_pairCount < MAX_SCAN_PAIRS; i++)
      {
         string resolved = ResolveBrokerSymbol(tokens[i], suffix);
         if(resolved != "" && !IsSymbolAlreadyRegistered(resolved))
            AddPairContext(resolved);
         else if(resolved == "" && InpVerboseLogs)
            PrintFormat("[INIT INFO] Pair '%s' tidak ditemukan di Market Watch broker - dilewati.", tokens[i]);
      }
   }

   if(g_pairCount == 0)
   {
      Print("[INIT ERROR] Tidak ada pair valid yang berhasil diinisialisasi.");
      return INIT_FAILED;
   }

   g_lastModifyErr      = 0;
   g_lastUiUpdate       = 0;
   g_statsDayStart      = 0;
   g_statsDirty         = true;
   g_lastTelemetryWrite = 0;
   g_lastHistoryExport  = 0;
   g_lastExportedDeals  = -1;
   g_telemetryDirty     = true;
   g_historyDirty       = true;
   ArrayResize(g_revClosedPosIds, 0);
   g_revClosedPosCount  = 0;
   ArrayResize(g_posMeta, 0);
   g_posMetaCount       = 0;
   g_lastCalRefresh     = 0;
   g_calCacheCount      = 0;
   g_calAvailable       = (!MQLInfoInteger(MQL_TESTER));

   g_dailyStats.entriesToday        = 0;
   g_dailyStats.realizedPLToday     = 0.0;
   g_dailyStats.floatingPLNow       = 0.0;
   g_dailyStats.totalPLToday        = 0.0;
   g_dailyStats.peakPLToday         = 0.0;
   g_dailyStats.minTargetReached    = false;
   g_dailyStats.profitTargetReached = false;
   g_dailyStats.lossLimitReached    = false;
   g_dailyStats.consecGlobalSLToday = 0;
   g_dailyStats.circuitBreakerUntil = 0;
   g_circuitBreakerEnabled          = (InpMaxConsecGlobalLoss > 0);
   g_mlShadowMode                   = InpMLShadowMode;
   g_lastControlPoll                = 0;

   SyncRemoteControlFile(true);
   LoadLearnedPositions();
   LoadAdaptiveLearningMemory();
   ProcessClosedTradeLearning();
   ExportClosedHistoryCSV(true);
   ResetMLGlobalState();
   LoadMLAdviceIfNeeded(true);

   EventSetTimer(1);

   string acctCcyInit = AccountInfoString(ACCOUNT_CURRENCY);
   double initCapBase = GetRiskCapitalBase();
   double initEffLoss = GetEffectiveDailyMaxLossAmount();
   string loadedList  = "";
   string slTpMapList = "";
   for(int i = 0; i < g_pairCount; i++)
   {
      string s = g_pairs[i].symbol;
      loadedList += (i > 0 ? ", " : "") + s;

      double dSL = 0.0, dTP1 = 0.0, dTP2 = 0.0;
      GetPairDynamicSLTP(s, dSL, dTP1, dTP2);

      MqlTick initTick;
      string  pairMap = StringFormat("%.0fp/%.0fp/%.0fp", dSL, dTP1, dTP2);
      if(SymbolInfoTick(s, initTick) && initTick.bid > 0.0)
      {
         double slD = PipsToPrice(s, dSL);
         if(InpUseRiskBasedLot)
         {
            int    estL   = InpEntryLayers;
            double estLot = 0.0, estRisk = 0.0;
            string estBlk = "";
            if(ComputeRiskBasedSizing(s, ORDER_TYPE_SELL, initTick.bid, NormalizePrice(s, initTick.bid + slD), slD,
                                      1.0, estL, estLot, estRisk, estBlk))
            {
               double estPct = (initCapBase > 0.0) ? (estRisk / initCapBase * 100.0) : 0.0;
               pairMap = StringFormat("%.0fp/%.0fp/%.0fp(%dLx%.2f=-%.1f/%.2f%%)",
                                      dSL, dTP1, dTP2, estL, estLot, estRisk, estPct);
            }
            else
               pairMap = StringFormat("%.0fp/%.0fp/%.0fp(BLOCK:%s)", dSL, dTP1, dTP2, estBlk);
         }
         else
         {
            double normLot = NormalizeLayerLot(s, InpLotPerLayer);
            double slPrf   = 0.0;
            if(normLot > 0.0 && OrderCalcProfit(ORDER_TYPE_SELL, s, normLot, initTick.bid, NormalizePrice(s, initTick.bid + slD), slPrf))
               pairMap = StringFormat("%.0fp/%.0fp/%.0fp(SL:%.1f)", dSL, dTP1, dTP2, slPrf);
         }
      }
      slTpMapList += (i > 0 ? " | " : "") + s + ":" + pairMap;
   }

   string fastM5Tag = (InpEnableXauFastMTF && InpEnableFastMtfBtcGbpJpy) ? "XAU+BTC+ETH+GBPJPY"
                      : (InpEnableXauFastMTF ? "XAU" : (InpEnableFastMtfBtcGbpJpy ? "BTC+ETH+GBPJPY" : "OFF"));
   string sizingTag = InpUseRiskBasedLot
                      ? StringFormat("RISK(%.2f%%/Max%.2f%%/Open%.1f%%)", InpRiskPercentPerTrade, InpMaxRiskPercentPerTrade, InpMaxTotalOpenRiskPct)
                      : StringFormat("FIXED(%.2f)", InpLotPerLayer);
   string expTag = "";
   if(InpEnableExp_LIQ_SWEEP_MSS)  expTag += (expTag != "" ? "+" : "") + "LIQ_MSS";
   if(InpEnableExp_FVG_MTF)        expTag += (expTag != "" ? "+" : "") + "FVG_MTF";
   if(InpEnableExp_TREND_PULLBACK) expTag += (expTag != "" ? "+" : "") + "TREND_PB";
   if(expTag == "") expTag = "OFF";
   PrintFormat("[INIT OK] Multi-Pair Master Quant EA v4.26 aktif | Pairs(%d): %s | FastM5=%s | Sizing=%s | StratGate=%s | BreakRetest=%s(MinRR=%.2f) | Exp=%s | PropSL+=%.0f%% | Daily=+%.0f/+%.0f/+%.0f/-%.1f(%.1f%%)",
               g_pairCount, loadedList, fastM5Tag, sizingTag,
               (InpEnableStrategyGate ? "ON" : "OFF"),
               (InpSnRBreakRequireRetest ? "ON" : "OFF"), InpSnRBreakMinRR,
               expTag, InpSLPlusMinLockPctTP1 * 100.0,
               InpDailyMinProfitTarget, InpDailyMidProfitTarget, InpDailyProfitTarget,
               initEffLoss, InpMaxDailyLossPct);
   PrintFormat("[INIT SL/TP-MAP] Dynamic SL/TP1/TP2 (%s | Cap=%.2f %s) -> %s",
               sizingTag, initCapBase, acctCcyInit, slTpMapList);

   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
//| Expert Deinitialization Function                                 |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   EventKillTimer();
   ReleaseAllPairs();
   ObjectDelete(0, FIBO_OBJ_NAME);
   ObjectDelete(0, SNR_SUP_NAME);
   ObjectDelete(0, SNR_RES_NAME);
   Comment("");
}

//+------------------------------------------------------------------+
//| Trade Transaction Event (Fast Daily Stats Invalidation)          |
//+------------------------------------------------------------------+
void OnTradeTransaction(const MqlTradeTransaction &trans,
                        const MqlTradeRequest     &request,
                        const MqlTradeResult      &result)
{
   if(trans.type == TRADE_TRANSACTION_DEAL_ADD)
   {
      g_statsDirty     = true;
      g_telemetryDirty = true;
      g_historyDirty   = true;
   }
   else if(trans.type == TRADE_TRANSACTION_POSITION || trans.type == TRADE_TRANSACTION_ORDER_UPDATE)
   {
      g_telemetryDirty = true;
   }
}

//+------------------------------------------------------------------+
//| Check Global & Per-Symbol Trading Permissions                    |
//+------------------------------------------------------------------+
bool IsTerminalTradingAllowed()
{
   if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED))
      return false;
   if(!MQLInfoInteger(MQL_TRADE_ALLOWED))
      return false;
   if(!AccountInfoInteger(ACCOUNT_TRADE_ALLOWED))
      return false;
   if(!AccountInfoInteger(ACCOUNT_TRADE_EXPERT))
      return false;
   return true;
}

bool IsSymbolTradingAllowed(const string sym)
{
   long tradeMode = SymbolInfoInteger(sym, SYMBOL_TRADE_MODE);
   return (tradeMode == SYMBOL_TRADE_MODE_FULL);
}

//+------------------------------------------------------------------+
//| Check Active Trading Session, BTC 24/7, Rollover & Prime Bonus   |
//+------------------------------------------------------------------+
bool IsRolloverDeadZoneNow()
{
   if(!InpAvoidRolloverWindow)
      return false;
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   return ((dt.hour == 23 && dt.min >= 50) || (dt.hour == 0 && dt.min < 25));
}

bool IsPrimeTradingSessionNow()
{
   if(!InpEnableSessionBonus)
      return false;
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   if(dt.day_of_week == 0 || dt.day_of_week == 6)
      return false;
   // Server time UTC+2: 09:00-19:00 covers London Open + London-NY Overlap (highest liquidity)
   return (dt.hour >= 9 && dt.hour < 19);
}

bool IsSymbolWithinTradingSession(const string sym, string &reasonOut)
{
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   bool isCrypto247 = IsCrypto247Symbol(sym);

   if(!isCrypto247)
   {
      if(dt.day_of_week == 0 || dt.day_of_week == 6)
      {
         reasonOut = "Market tutup (Weekend)";
         return false;
      }

      if(InpAvoidFridayLate && dt.day_of_week == 5 && dt.hour >= InpFridayStopHour)
      {
         reasonOut = StringFormat("%s (Anti gap)", FormatWeekdayHourWIB(5, InpFridayStopHour));
         return false;
      }

      if(IsRolloverDeadZoneNow())
      {
         reasonOut = "Rollover " + FormatServerWindowToWIB(23, 50, 0, 25);
         return false;
      }
   }

   if(!InpUseSessionFilter || isCrypto247)
   {
      reasonOut = isCrypto247 ? "24/7 CRYPTO" : (IsPrimeTradingSessionNow() ? "PRIME LDN/NY" : "24H AKTIF");
      return true;
   }

   bool inSession = false;
   if(InpSessionStartHour <= InpSessionEndHour)
      inSession = (dt.hour >= InpSessionStartHour && dt.hour < InpSessionEndHour);
   else
      inSession = (dt.hour >= InpSessionStartHour || dt.hour < InpSessionEndHour);

   if(!inSession)
   {
      reasonOut = StringFormat("Di luar sesi (%02d:00-%02d:00 WIB)", ServerHourToWIB(InpSessionStartHour), ServerHourToWIB(InpSessionEndHour));
      return false;
   }

   reasonOut = "OPEN";
   return true;
}

bool IsWithinTradingSession(string &reasonOut)
{
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);

   bool hasCrypto = false;
   for(int i = 0; i < g_pairCount; i++)
   {
      if(IsCrypto247Symbol(g_pairs[i].symbol))
      {
         hasCrypto = true;
         break;
      }
   }

   if(dt.day_of_week == 0 || dt.day_of_week == 6)
   {
      reasonOut = hasCrypto
                  ? (InpEnableBtcWeekendTurbo
                     ? StringFormat("WEEKEND (BTC TURBO %s / %ds AKTIF)", TimeframeShortName(InpBtcWeekendScanTF), MathMax(1, InpBtcWeekendRefreshSec))
                     : "WEEKEND (BTC 24/7 AKTIF)")
                  : "Market tutup (Weekend)";
      return hasCrypto;
   }

   if(InpAvoidFridayLate && dt.day_of_week == 5 && dt.hour >= InpFridayStopHour)
   {
      string fridayCutoffWib = FormatWeekdayHourWIB(5, InpFridayStopHour);
      reasonOut = hasCrypto ? StringFormat("%s (BTC 24/7)", fridayCutoffWib)
                            : StringFormat("%s (Anti gap weekend)", fridayCutoffWib);
      return hasCrypto;
   }

   if(IsRolloverDeadZoneNow())
   {
      reasonOut = hasCrypto ? "ROLLOVER (BTC 24/7)" : ("Rollover (" + FormatServerWindowToWIB(23, 50, 0, 25) + ")");
      return hasCrypto;
   }

   if(!InpUseSessionFilter)
   {
      reasonOut = IsPrimeTradingSessionNow() ? "24H AKTIF [PRIME LDN/NY]" : "24H AKTIF";
      return true;
   }

   bool inSession = false;
   if(InpSessionStartHour <= InpSessionEndHour)
      inSession = (dt.hour >= InpSessionStartHour && dt.hour < InpSessionEndHour);
   else
      inSession = (dt.hour >= InpSessionStartHour || dt.hour < InpSessionEndHour);

   if(!inSession)
   {
      reasonOut = hasCrypto ? "Off-Session (BTC 24/7)"
                            : StringFormat("Di luar sesi (%02d:00-%02d:00 WIB)", ServerHourToWIB(InpSessionStartHour), ServerHourToWIB(InpSessionEndHour));
      return hasCrypto;
   }

   reasonOut = IsPrimeTradingSessionNow() ? "OPEN [PRIME]" : "OPEN";
   return true;
}

//+------------------------------------------------------------------+
//| Position Counting & Daily Target Close Helpers                   |
//+------------------------------------------------------------------+
int CountTotalMyOpenPositions()
{
   int count = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if((ulong)PositionGetInteger(POSITION_MAGIC) == InpMagicNumber)
         count++;
   }
   return count;
}

int CountMyOpenPositionsForSymbol(const string sym)
{
   int count = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if((ulong)PositionGetInteger(POSITION_MAGIC) == InpMagicNumber &&
         PositionGetString(POSITION_SYMBOL) == sym)
      {
         count++;
      }
   }
   return count;
}

double GetMyFloatingPL()
{
   double floating = 0.0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if((ulong)PositionGetInteger(POSITION_MAGIC) == InpMagicNumber)
      {
         floating += PositionGetDouble(POSITION_PROFIT) +
                     PositionGetDouble(POSITION_SWAP);
      }
   }
   return floating;
}

void CloseAllMyOpenPositions(const string reason)
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if((ulong)PositionGetInteger(POSITION_MAGIC) != InpMagicNumber)
         continue;

      string sym = PositionGetString(POSITION_SYMBOL);
      ConfigureFillingMode(sym);
      if(g_trade.PositionClose(ticket))
         PrintFormat("[DAILY TARGET CLOSE] Ticket #%I64u (%s) ditutup otomatis | Alasan: %s", ticket, sym, reason);
   }
   g_statsDirty = true;
}

bool IsPositionSLProtected(const ENUM_POSITION_TYPE posType, const double openPrice, const double slPrice, const double tickSize)
{
   if(slPrice <= 0.0 || openPrice <= 0.0)
      return false;
   if(posType == POSITION_TYPE_BUY)
      return (slPrice > openPrice + tickSize * 0.5);
   return (slPrice < openPrice - tickSize * 0.5);
}

int CountTotalAtRiskPositions()
{
   int count = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if((ulong)PositionGetInteger(POSITION_MAGIC) != InpMagicNumber) continue;
      string sym = PositionGetString(POSITION_SYMBOL);
      double ts  = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_SIZE);
      if(ts <= 0.0) ts = SymbolInfoDouble(sym, SYMBOL_POINT);
      ENUM_POSITION_TYPE pType = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
      if(!IsPositionSLProtected(pType, PositionGetDouble(POSITION_PRICE_OPEN), PositionGetDouble(POSITION_SL), ts))
         count++;
   }
   return count;
}

//+------------------------------------------------------------------+
//| v4.23 Strategy Entry Gate (Final Method-Label Whitelist/Block)   |
//+------------------------------------------------------------------+
bool IsStrategyAllowedForEntry(const string methodName)
{
   if(!InpEnableStrategyGate)
      return true;
   if(methodName == "MTF_MULTI")      return InpAllowStrat_MTF_MULTI;
   if(methodName == "SNR_BOUNCE")     return InpAllowStrat_SNR_BOUNCE;
   if(methodName == "TREND+FIBO")     return InpAllowStrat_TREND_FIBO;
   if(methodName == "TREND+FIBO+SNR") return InpAllowStrat_TREND_FIBO_SNR;
   if(methodName == "SNR_BREAK" || methodName == "SNR_BREAK_RETEST")
      return InpAllowStrat_SNR_BREAK;
   if(methodName == "EMA_MOMENTUM")   return InpAllowStrat_EMA_MOMENTUM;
   if(methodName == "SESSION_ORB" || methodName == "ORB+CONFL")
      return InpAllowStrat_SESSION_ORB;
   if(methodName == "BB_REVERSAL")    return InpAllowStrat_BB_REVERSAL;
   if(methodName == "ENGULF_PA")      return InpAllowStrat_ENGULF_PA;
   if(methodName == "SWEEP+CONFL")    return InpAllowStrat_SWEEP_CONFL;
   if(methodName == "FIBO+SNR+SAFE")  return InpAllowStrat_FIBO_SNR_SAFE;
   if(methodName == "LIQ_SWEEP")      return InpAllowStrat_LIQ_SWEEP;
   if(methodName == "LIQ_SWEEP_MSS")  return InpEnableExp_LIQ_SWEEP_MSS;
   if(methodName == "FVG_MTF")        return InpEnableExp_FVG_MTF;
   if(methodName == "TREND_PULLBACK") return InpEnableExp_TREND_PULLBACK;
   return true;
}

bool IsExperimentalStrategyName(const string methodName)
{
   return (methodName == "LIQ_SWEEP_MSS" ||
           methodName == "FVG_MTF" ||
           methodName == "TREND_PULLBACK");
}

//+------------------------------------------------------------------+
//| v4.23 Risk-Based Capital, Daily % Cap & Portfolio Open-Risk Calc |
//+------------------------------------------------------------------+
double GetRiskCapitalBase()
{
   double bal = AccountInfoDouble(ACCOUNT_BALANCE);
   double eq  = AccountInfoDouble(ACCOUNT_EQUITY);
   if(bal > 0.0 && eq > 0.0)
      return MathMin(bal, eq);
   return MathMax(bal, eq);
}

double GetEffectiveDailyMaxLossAmount()
{
   double limit = InpMaxDailyLossAmount;
   if(InpMaxDailyLossPct > 0.0)
   {
      double balNow      = AccountInfoDouble(ACCOUNT_BALANCE);
      double dayStartBal = balNow - g_dailyStats.realizedPLToday;
      if(dayStartBal <= 0.0)
         dayStartBal = balNow;
      if(dayStartBal > 0.0)
      {
         double pctLimit = dayStartBal * (InpMaxDailyLossPct / 100.0);
         if(limit <= 0.0 || pctLimit < limit)
            limit = pctLimit;
      }
   }
   return limit;
}

double EstimateLossForOneLot(const string sym, const ENUM_ORDER_TYPE orderType,
                             const double entryPrice, const double slPrice, const double slDist)
{
   double loss1 = 0.0;
   if(entryPrice > 0.0 && slPrice > 0.0)
   {
      if(OrderCalcProfit(orderType, sym, 1.0, entryPrice, slPrice, loss1) && loss1 < 0.0)
         return MathAbs(loss1);

      double minVol = SymbolInfoDouble(sym, SYMBOL_VOLUME_MIN);
      if(minVol > 0.0 && minVol != 1.0)
      {
         double lossMin = 0.0;
         if(OrderCalcProfit(orderType, sym, minVol, entryPrice, slPrice, lossMin) && lossMin < 0.0)
            return MathAbs(lossMin) / minVol;
      }
   }

   double tickSize = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_SIZE);
   double tickVal  = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_VALUE_LOSS);
   if(tickVal <= 0.0)
      tickVal = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_VALUE);
   if(tickVal <= 0.0)
      tickVal = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_VALUE_PROFIT);
   if(tickSize > 0.0 && tickVal > 0.0 && slDist > 0.0)
      return (slDist / tickSize) * tickVal;

   double contractSize = SymbolInfoDouble(sym, SYMBOL_TRADE_CONTRACT_SIZE);
   if(contractSize > 0.0 && slDist > 0.0)
   {
      string profitCcy = SymbolInfoString(sym, SYMBOL_CURRENCY_PROFIT);
      string acctCcy   = AccountInfoString(ACCOUNT_CURRENCY);
      StringToUpper(profitCcy);
      StringToUpper(acctCcy);
      if(profitCcy == acctCcy)
         return slDist * contractSize;
   }

   return 0.0;
}

double ComputeTotalOpenRiskMoney()
{
   double totalRisk = 0.0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if((ulong)PositionGetInteger(POSITION_MAGIC) != InpMagicNumber) continue;

      string sym = PositionGetString(POSITION_SYMBOL);
      double ts  = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_SIZE);
      if(ts <= 0.0) ts = SymbolInfoDouble(sym, SYMBOL_POINT);

      ENUM_POSITION_TYPE pType = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
      double openP = PositionGetDouble(POSITION_PRICE_OPEN);
      double slP   = PositionGetDouble(POSITION_SL);
      double vol   = PositionGetDouble(POSITION_VOLUME);
      if(vol <= 0.0 || openP <= 0.0)
         continue;

      if(IsPositionSLProtected(pType, openP, slP, ts))
         continue;

      ENUM_ORDER_TYPE oType = (pType == POSITION_TYPE_BUY) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
      if(slP > 0.0)
      {
         double posLoss = 0.0;
         if(OrderCalcProfit(oType, sym, vol, openP, slP, posLoss) && posLoss < 0.0)
            totalRisk += MathAbs(posLoss);
         else
         {
            double slDist = MathAbs(openP - slP);
            totalRisk += EstimateLossForOneLot(sym, oType, openP, slP, slDist) * vol;
         }
      }
      else
      {
         double dSL = 0.0, dTP1 = 0.0, dTP2 = 0.0;
         GetPairDynamicSLTP(sym, dSL, dTP1, dTP2);
         double estDist = PipsToPrice(sym, dSL);
         double estSlP  = (oType == ORDER_TYPE_BUY) ? NormalizePrice(sym, openP - estDist)
                                                    : NormalizePrice(sym, openP + estDist);
         totalRisk += EstimateLossForOneLot(sym, oType, openP, estSlP, estDist) * vol;
      }
   }
   return totalRisk;
}

bool ComputeRiskBasedSizing(const string sym, const ENUM_ORDER_TYPE orderType,
                            const double entryPrice, const double slPrice, const double slDist,
                            const double lotMult, int &layersInOut,
                            double &lotOut, double &plannedRiskMoneyOut, string &blockReasonOut)
{
   lotOut              = 0.0;
   plannedRiskMoneyOut = 0.0;
   blockReasonOut      = "";

   double baseCapital = GetRiskCapitalBase();
   if(baseCapital <= 0.0)
   {
      blockReasonOut = "Invalid Equity";
      return false;
   }

   double lossPer1Lot = EstimateLossForOneLot(sym, orderType, entryPrice, slPrice, slDist);
   if(lossPer1Lot <= 0.0)
   {
      blockReasonOut = "CalcSLRisk Err";
      return false;
   }

   double minVol  = SymbolInfoDouble(sym, SYMBOL_VOLUME_MIN);
   double maxVol  = SymbolInfoDouble(sym, SYMBOL_VOLUME_MAX);
   double stepVol = SymbolInfoDouble(sym, SYMBOL_VOLUME_STEP);
   if(minVol <= 0.0)  minVol  = 0.01;
   if(maxVol <= 0.0)  maxVol  = 100.0;
   if(stepVol <= 0.0) stepVol = 0.01;

   double lossPerMinVol = lossPer1Lot * minVol;
   double clampedMult   = MathMax(0.50, MathMin(2.00, lotMult));

   double targetRiskMoney = baseCapital * (InpRiskPercentPerTrade / 100.0) * clampedMult;
   double maxRiskMoney    = baseCapital * (InpMaxRiskPercentPerTrade / 100.0);

   double effDailyMaxLoss = GetEffectiveDailyMaxLossAmount();
   if(InpEnableDailyLimits && effDailyMaxLoss > 0.0)
   {
      double dailySetupCap = effDailyMaxLoss * 0.45;
      if(dailySetupCap < maxRiskMoney)
         maxRiskMoney = dailySetupCap;
   }
   if(targetRiskMoney > maxRiskMoney)
      targetRiskMoney = maxRiskMoney;

   // Portfolio Total Open At-Risk Exposure Cap
   double curOpenRisk   = ComputeTotalOpenRiskMoney();
   double maxOpenRisk   = (InpMaxTotalOpenRiskPct > 0.0)
                          ? (baseCapital * (InpMaxTotalOpenRiskPct / 100.0))
                          : 1e12;
   double remOpenBudget = maxOpenRisk - curOpenRisk;

   if(remOpenBudget < lossPerMinVol)
   {
      blockReasonOut = StringFormat("OpenRisk %.1f/%.1f%%",
                                    (curOpenRisk / baseCapital) * 100.0, InpMaxTotalOpenRiskPct);
      return false;
   }

   double hardCap      = MathMin(maxRiskMoney, remOpenBudget);
   double targetBudget = MathMin(targetRiskMoney, hardCap);

   // Hard safety guard: never enter if even 1 layer x minVol exceeds hardCap (blocks XAGUSD-like risk explosions)
   if(lossPerMinVol > hardCap + 1e-6)
   {
      blockReasonOut = StringFormat("MinLot Risk %.2f%%>%.2f%%",
                                    (lossPerMinVol / baseCapital) * 100.0,
                                    (hardCap / baseCapital) * 100.0);
      return false;
   }

   // Auto-downscale layer count if minVol across multiple layers breaches hardCap or exceeds 1.6x targetBudget
   while(layersInOut > 1 &&
         (lossPerMinVol * (double)layersInOut > hardCap + 1e-6 ||
          lossPerMinVol * (double)layersInOut > targetBudget * 1.60))
   {
      layersInOut--;
   }

   double maxLotCap = MathMin(maxVol, InpMaxLotPerLayerCap);
   double rawLot    = (targetBudget / (double)layersInOut) / lossPer1Lot;
   double lot       = NormalizeLayerLot(sym, MathMin(rawLot, maxLotCap));

   // Verify final lot strictly respects hardCap (step down if minVol/rounding nudged above cap)
   while(lot > minVol + 1e-9 && (lot * lossPer1Lot * (double)layersInOut) > hardCap + 1e-6)
      lot = NormalizeLayerLot(sym, lot - stepVol);

   while(layersInOut > 1 && (lot * lossPer1Lot * (double)layersInOut) > hardCap + 1e-6)
      layersInOut--;

   if((lot * lossPer1Lot * (double)layersInOut) > hardCap + 1e-6)
   {
      blockReasonOut = StringFormat("RiskCap %.2f%%>%.2f%%",
                                    ((lot * lossPer1Lot * (double)layersInOut) / baseCapital) * 100.0,
                                    (hardCap / baseCapital) * 100.0);
      return false;
   }

   lotOut              = lot;
   plannedRiskMoneyOut = lot * lossPer1Lot * (double)layersInOut;
   return true;
}

void RecordPositionRiskMeta(const ulong posId, const double slPips, const double tp1Pips)
{
   if(posId == 0 || slPips <= 0.0 || tp1Pips <= 0.0)
      return;
   for(int i = 0; i < g_posMetaCount; i++)
   {
      if(g_posMeta[i].posId == posId)
      {
         g_posMeta[i].initSlPips  = slPips;
         g_posMeta[i].initTp1Pips = tp1Pips;
         return;
      }
   }
   if(g_posMetaCount >= 64)
   {
      for(int i = 1; i < g_posMetaCount; i++)
         g_posMeta[i - 1] = g_posMeta[i];
      g_posMeta[g_posMetaCount - 1].posId       = posId;
      g_posMeta[g_posMetaCount - 1].initSlPips  = slPips;
      g_posMeta[g_posMetaCount - 1].initTp1Pips = tp1Pips;
      return;
   }
   ArrayResize(g_posMeta, g_posMetaCount + 1);
   g_posMeta[g_posMetaCount].posId       = posId;
   g_posMeta[g_posMetaCount].initSlPips  = slPips;
   g_posMeta[g_posMetaCount].initTp1Pips = tp1Pips;
   g_posMetaCount++;
}

bool GetPositionRiskMeta(const ulong posId, double &slPipsOut, double &tp1PipsOut)
{
   for(int i = 0; i < g_posMetaCount; i++)
   {
      if(g_posMeta[i].posId == posId)
      {
         slPipsOut  = g_posMeta[i].initSlPips;
         tp1PipsOut = g_posMeta[i].initTp1Pips;
         return true;
      }
   }
   return false;
}

void MarkPositionReversalClosed(const ulong posId)
{
   if(posId == 0)
      return;
   for(int i = 0; i < g_revClosedPosCount; i++)
   {
      if(g_revClosedPosIds[i] == posId)
         return;
   }
   if(g_revClosedPosCount >= 128)
   {
      for(int i = 1; i < g_revClosedPosCount; i++)
         g_revClosedPosIds[i - 1] = g_revClosedPosIds[i];
      g_revClosedPosIds[g_revClosedPosCount - 1] = posId;
      return;
   }
   ArrayResize(g_revClosedPosIds, g_revClosedPosCount + 1);
   g_revClosedPosIds[g_revClosedPosCount++] = posId;
}

bool IsPositionReversalClosed(const ulong posId)
{
   for(int i = 0; i < g_revClosedPosCount; i++)
   {
      if(g_revClosedPosIds[i] == posId)
         return true;
   }
   return false;
}

bool CanEnterSymbolWithFreeRoll(const string sym, const ENUM_ORDER_TYPE desiredOrderType, const double atrPrice)
{
   int openCnt = 0;
   datetime cycleTimes[];
   int      activeCycles = 0;
   double minDistReq = MathMax(atrPrice * 1.0, PipsToPrice(sym, 15.0));
   MqlTick tk;
   if(!SymbolInfoTick(sym, tk) || tk.ask <= 0.0 || tk.bid <= 0.0)
      return false;
   double curPrice = (desiredOrderType == ORDER_TYPE_BUY) ? tk.ask : tk.bid;
   ENUM_POSITION_TYPE desiredPosType = (desiredOrderType == ORDER_TYPE_BUY) ? POSITION_TYPE_BUY : POSITION_TYPE_SELL;

   double ts = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_SIZE);
   if(ts <= 0.0) ts = SymbolInfoDouble(sym, SYMBOL_POINT);

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if((ulong)PositionGetInteger(POSITION_MAGIC) != InpMagicNumber) continue;
      if(PositionGetString(POSITION_SYMBOL) != sym) continue;

      openCnt++;
      if(!InpEnableFreeRollReEntry)
         return false;

      ENUM_POSITION_TYPE pType = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
      if(pType != desiredPosType)
         return false;

      double openP = PositionGetDouble(POSITION_PRICE_OPEN);
      double slP   = PositionGetDouble(POSITION_SL);
      if(!IsPositionSLProtected(pType, openP, slP, ts))
         return false;

      if(MathAbs(curPrice - openP) < minDistReq)
         return false;

      // Group existing open positions opened within 60s into distinct active cycles
      datetime pOpenT = (datetime)PositionGetInteger(POSITION_TIME);
      bool matchedCycle = false;
      for(int c = 0; c < activeCycles; c++)
      {
         if(MathAbs((long)(pOpenT - cycleTimes[c])) <= 60)
         {
            matchedCycle = true;
            break;
         }
      }
      if(!matchedCycle)
      {
         ArrayResize(cycleTimes, activeCycles + 1);
         cycleTimes[activeCycles++] = pOpenT;
      }
   }

   if(openCnt == 0)
      return true;

   return (activeCycles < MathMax(1, InpMaxCyclesPerSymbol));
}

int GetPairUsdDirection(const string baseCcy, const string quoteCcy, const ENUM_ORDER_TYPE orderType)
{
   if(quoteCcy == "USD")
      return (orderType == ORDER_TYPE_BUY) ? -1 : 1;
   if(baseCcy == "USD")
      return (orderType == ORDER_TYPE_BUY) ? 1 : -1;
   return 0;
}

void UpdateInterMarketContext()
{
   bool   isWknd  = IsWeekendNow();
   double usdSum  = 0.0;
   int    usdCnt  = 0;
   double atrSum  = 0.0;
   int    atrCnt  = 0;

   for(int i = 0; i < g_pairCount; i++)
   {
      string sym      = g_pairs[i].symbol;
      bool   isCrypto = IsCrypto247Symbol(sym);
      if(isWknd && !isCrypto)
         continue;

      if(g_pairs[i].eval.atrRatio > 0.05 && g_pairs[i].eval.atrRatio < 8.0)
      {
         atrSum += g_pairs[i].eval.atrRatio;
         atrCnt++;
      }

      if(isCrypto)
         continue;

      int usdSign = GetPairUsdDirection(g_pairs[i].baseCcy, g_pairs[i].quoteCcy, ORDER_TYPE_BUY);
      if(usdSign == 0)
         continue;

      double pairBias = 0.0;
      if(g_pairs[i].eval.htfTrend == "BULL")       pairBias += 0.60;
      else if(g_pairs[i].eval.htfTrend == "BEAR")  pairBias -= 0.60;
      if(g_pairs[i].eval.ltfStructure == "BULL")      pairBias += 0.40;
      else if(g_pairs[i].eval.ltfStructure == "BEAR") pairBias -= 0.40;

      usdSum += pairBias * (double)usdSign;
      usdCnt++;
   }

   double rawUsd = (usdCnt > 0) ? (usdSum / (double)usdCnt) : 0.0;
   double rawAtr = (atrCnt > 0) ? (atrSum / (double)atrCnt) : 1.0;

   g_interMarketUsdStrength   = MathMax(-1.0, MathMin(1.0, rawUsd));
   g_interMarketCrossAtrRatio = MathMax(0.25, MathMin(4.0, rawAtr));
}

int CountAtRiskPairsInUsdDirection(const int targetUsdDir, const string excludeSym)
{
   if(targetUsdDir == 0)
      return 0;

   string seenSyms[];
   int    seenCnt = 0;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if((ulong)PositionGetInteger(POSITION_MAGIC) != InpMagicNumber) continue;

      string sym = PositionGetString(POSITION_SYMBOL);
      if(sym == excludeSym) continue;

      double ts = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_SIZE);
      if(ts <= 0.0) ts = SymbolInfoDouble(sym, SYMBOL_POINT);
      ENUM_POSITION_TYPE pType = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
      if(IsPositionSLProtected(pType, PositionGetDouble(POSITION_PRICE_OPEN), PositionGetDouble(POSITION_SL), ts))
         continue;

      string bCcy = "", qCcy = "";
      ExtractPairCurrencies(sym, bCcy, qCcy);
      ENUM_ORDER_TYPE oType = (pType == POSITION_TYPE_BUY) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
      if(GetPairUsdDirection(bCcy, qCcy, oType) != targetUsdDir)
         continue;

      bool exists = false;
      for(int s = 0; s < seenCnt; s++)
      {
         if(seenSyms[s] == sym) { exists = true; break; }
      }
      if(!exists)
      {
         ArrayResize(seenSyms, seenCnt + 1);
         seenSyms[seenCnt++] = sym;
      }
   }
   return seenCnt;
}

bool TrySmartReversalExit(const PairContext &ctx, const double dynSL)
{
   if(!InpEnableSmartReversalExit || dynSL <= 0.0)
      return false;

   string sym = ctx.symbol;
   MqlTick tk;
   if(!SymbolInfoTick(sym, tk) || tk.ask <= 0.0 || tk.bid <= 0.0)
      return false;

   double ts = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_SIZE);
   if(ts <= 0.0) ts = SymbolInfoDouble(sym, SYMBOL_POINT);

   int tfSec = PeriodSeconds(ctx.entryTF);
   if(tfSec <= 0) tfSec = 300;
   datetime now = TimeCurrent();

   bool strongOppSell = (ctx.eval.sellMethodValid && ctx.eval.sellScore >= InpReversalMinScore &&
                         ctx.eval.sellScore > ctx.eval.buyScore &&
                         (ctx.eval.sellMethodCount >= 2 ||
                          ctx.eval.sellMethodName == "LIQ_SWEEP" ||
                          ctx.eval.sellMethodName == "MTF_MULTI" ||
                          ctx.eval.sellMethodName == "SESSION_ORB" ||
                          ctx.eval.sellMethodName == "ORB+CONFL"));
   bool strongOppBuy  = (ctx.eval.buyMethodValid && ctx.eval.buyScore >= InpReversalMinScore &&
                         ctx.eval.buyScore > ctx.eval.sellScore &&
                         (ctx.eval.buyMethodCount >= 2 ||
                          ctx.eval.buyMethodName == "LIQ_SWEEP" ||
                          ctx.eval.buyMethodName == "MTF_MULTI" ||
                          ctx.eval.buyMethodName == "SESSION_ORB" ||
                          ctx.eval.buyMethodName == "ORB+CONFL"));

   if(!strongOppSell && !strongOppBuy)
      return false;

   bool closedAny = false;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if((ulong)PositionGetInteger(POSITION_MAGIC) != InpMagicNumber) continue;
      if(PositionGetString(POSITION_SYMBOL) != sym) continue;

      ENUM_POSITION_TYPE pType = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
      if(pType == POSITION_TYPE_BUY  && !strongOppSell) continue;
      if(pType == POSITION_TYPE_SELL && !strongOppBuy)  continue;

      double openP = PositionGetDouble(POSITION_PRICE_OPEN);
      double slP   = PositionGetDouble(POSITION_SL);
      ulong  posId = (ulong)PositionGetInteger(POSITION_IDENTIFIER);
      if(IsPositionSLProtected(pType, openP, slP, ts))
         continue;

      datetime openT = (datetime)PositionGetInteger(POSITION_TIME);
      if((now - openT) < (tfSec * 2))
         continue;

      // Use the position's ACTUAL initial SL distance (immune to session ATR drift)
      double metaSL = 0.0, metaTP1 = 0.0;
      double actualSlPips = GetPositionRiskMeta(posId, metaSL, metaTP1)
                            ? metaSL
                            : ((slP > 0.0) ? MathMax(12.0, PriceToPips(sym, MathAbs(openP - slP))) : dynSL);
      double minLossPips  = actualSlPips * InpReversalMinLossRatio;

      double floatPips = (pType == POSITION_TYPE_BUY) ? PriceToPips(sym, tk.bid - openP)
                                                      : PriceToPips(sym, openP - tk.ask);
      if(floatPips > -minLossPips)
         continue;

      ConfigureFillingMode(sym);
      if(g_trade.PositionClose(ticket))
      {
         MarkPositionReversalClosed(posId);
         closedAny = true;
         g_statsDirty = true;
         PrintFormat("[SMART REVERSAL EXIT] %s Ticket #%I64u (%s) dipotong awal @ %.1fp (vs SL -%.0fp) | Sinyal Balik %s S%d",
                     sym, ticket, (pType == POSITION_TYPE_BUY ? "BUY" : "SELL"), floatPips, actualSlPips,
                     (pType == POSITION_TYPE_BUY ? ctx.eval.sellMethodName : ctx.eval.buyMethodName),
                     (pType == POSITION_TYPE_BUY ? ctx.eval.sellScore : ctx.eval.buyScore));
      }
   }
   return closedAny;
}

//+------------------------------------------------------------------+
//| AI Adaptive Self-Learning Engine v4.10                           |
//| - Dedup by PositionID (never drops delayed-close trades)         |
//| - Only learns closed deals with DEAL_REASON_SL / DEAL_REASON_TP  |
//| - Time-Decay + Bounded Penalties (prevents learning-to-death)    |
//| - Full CSV Trade Journal + Preserves inactive pairs in CSV       |
//+------------------------------------------------------------------+
bool IsPositionAlreadyLearned(const ulong posId)
{
   for(int i = 0; i < g_learnedPosCount; i++)
   {
      if(g_learnedPosIds[i] == posId)
         return true;
   }
   return false;
}

void MarkPositionLearned(const ulong posId)
{
   if(posId == 0 || IsPositionAlreadyLearned(posId))
      return;

   if(g_learnedPosCount >= 500)
   {
      for(int i = 1; i < g_learnedPosCount; i++)
         g_learnedPosIds[i - 1] = g_learnedPosIds[i];
      g_learnedPosIds[g_learnedPosCount - 1] = posId;
   }
   else
   {
      ArrayResize(g_learnedPosIds, g_learnedPosCount + 1);
      g_learnedPosIds[g_learnedPosCount] = posId;
      g_learnedPosCount++;
   }
}

void LoadLearnedPositions()
{
   ArrayResize(g_learnedPosIds, 0);
   g_learnedPosCount = 0;

   if(!InpEnableSelfLearning || MQLInfoInteger(MQL_OPTIMIZATION) || !FileIsExist(LEARN_POS_FILE))
      return;

   int h = FileOpen(LEARN_POS_FILE, FILE_READ | FILE_TXT | FILE_ANSI);
   if(h == INVALID_HANDLE)
      return;

   while(!FileIsEnding(h))
   {
      string s = FileReadString(h);
      StringTrimLeft(s);
      StringTrimRight(s);
      if(s == "")
         continue;
      ulong pid = (ulong)StringToInteger(s);
      if(pid > 0)
         MarkPositionLearned(pid);
   }
   FileClose(h);
}

void SaveLearnedPositions()
{
   if(!InpEnableSelfLearning || MQLInfoInteger(MQL_OPTIMIZATION))
      return;

   int h = FileOpen(LEARN_POS_FILE, FILE_WRITE | FILE_TXT | FILE_ANSI);
   if(h == INVALID_HANDLE)
      return;

   for(int i = 0; i < g_learnedPosCount; i++)
      FileWriteString(h, StringFormat("%I64u\n", g_learnedPosIds[i]));
   FileClose(h);
}

void AppendTradeJournalRow(const datetime closeTime, const string sym, const string dirStr,
                           const string methodUsed, const int entryScore, const double openPrice,
                           const double closePrice, const double netPL, const string reasonStr,
                           const double emaDistAtr, const double rsiVal, const double adxVal,
                           const double atrRatio, const double wickRatio, const int entryHour,
                           const double spreadPips, const int newsBiasScore = 0,
                           const int inNewsWindow = 0, const double usdStrength = 0.0,
                           const double crossAtrRatio = 1.0)
{
   if(MQLInfoInteger(MQL_OPTIMIZATION))
      return;

   bool needHeader = !FileIsExist(TRADE_JOURNAL_FILE);
   int h = FileOpen(TRADE_JOURNAL_FILE, FILE_READ | FILE_WRITE | FILE_TXT | FILE_ANSI);
   if(h == INVALID_HANDLE)
      return;

   FileSeek(h, 0, SEEK_END);
   if(needHeader || FileSize(h) == 0)
   {
      FileWriteString(h, "CloseTime;Symbol;Direction;Method;EntryScore;OpenPrice;ClosePrice;NetPL;ExitReason;EmaDistATR;RSI;ADX;AtrRatio;WickRatio;EntryHour;SpreadPips;NewsBias;InNewsWindow;UsdStrength;CrossAtrRatio\n");
   }

   int digits = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
   string row = StringFormat("%s;%s;%s;%s;%d;%s;%s;%.2f;%s;%.2f;%.1f;%.1f;%.2f;%.2f;%d;%.2f;%d;%d;%.3f;%.3f\n",
                             TimeToString(closeTime, TIME_DATE | TIME_MINUTES),
                             sym, dirStr, methodUsed, entryScore,
                             DoubleToString(openPrice, digits),
                             DoubleToString(closePrice, digits),
                             netPL, reasonStr, emaDistAtr, rsiVal, adxVal,
                             atrRatio, wickRatio, entryHour, spreadPips,
                             newsBiasScore, inNewsWindow, usdStrength, crossAtrRatio);
   FileWriteString(h, row);
   FileClose(h);
}

//+------------------------------------------------------------------+
//| Hybrid AI Layer 2: Local Machine Learning Sidecar Bridge         |
//+------------------------------------------------------------------+
void ResetMLGlobalState()
{
   g_mlState.available       = false;
   g_mlState.isFresh         = false;
   g_mlState.updatedUtc      = 0;
   g_mlState.phase           = "OFFLINE";
   g_mlState.sampleCount     = 0;
   g_mlState.targetSamples   = 150;
   g_mlState.cvAcc           = 0.0;
   g_mlState.cvAuc           = 0.5;
   g_mlState.baselineWr      = 0.0;
   g_mlState.simFilteredWr   = 0.0;
   g_mlState.shadowEvaluated = 0;
   g_mlState.shadowAcc       = 0.0;
   g_mlState.shadowLiftPct   = 0.0;
   g_mlState.shadowNetPlLift = 0.0;
   g_mlState.readyToPromote      = false;
   g_mlState.modelName           = "NONE";
   g_mlState.effectiveMinWinProb = InpMLMinWinProb;
   g_mlState.regimeConsecSL      = 0;
}

void LoadMLAdviceIfNeeded(const bool forceRead)
{
   if(!InpEnableMLBridge || MQLInfoInteger(MQL_OPTIMIZATION) || MQLInfoInteger(MQL_TESTER))
      return;

   datetime nowUtc = TimeGMT();
   if(!forceRead && (nowUtc - g_lastMlReadUtc) < 1)
      return;
   g_lastMlReadUtc = nowUtc;

   if(!FileIsExist(ML_ADVICE_FILE))
   {
      g_mlState.available = false;
      g_mlState.isFresh   = false;
      g_mlState.phase     = "OFFLINE";
      return;
   }

   int h = FileOpen(ML_ADVICE_FILE, FILE_READ | FILE_TXT | FILE_ANSI | FILE_SHARE_READ);
   if(h == INVALID_HANDLE)
      return;

   bool metaFound = false;
   while(!FileIsEnding(h))
   {
      string line = FileReadString(h);
      StringTrimLeft(line);
      StringTrimRight(line);
      if(line == "")
         continue;

      string parts[];
      int cnt = StringSplit(line, ';', parts);
      if(cnt < 5)
         continue;

      if(parts[0] == "#META" && cnt >= 15)
      {
         g_mlState.updatedUtc      = (datetime)StringToInteger(parts[1]);
         g_mlState.phase           = parts[2];
         g_mlState.sampleCount     = (int)StringToInteger(parts[3]);
         g_mlState.targetSamples   = (int)StringToInteger(parts[4]);
         g_mlState.cvAcc           = StringToDouble(parts[5]);
         g_mlState.cvAuc           = StringToDouble(parts[6]);
         g_mlState.baselineWr      = StringToDouble(parts[7]);
         g_mlState.simFilteredWr   = StringToDouble(parts[8]);
         g_mlState.shadowEvaluated = (int)StringToInteger(parts[9]);
         g_mlState.shadowAcc       = StringToDouble(parts[10]);
         g_mlState.shadowLiftPct   = StringToDouble(parts[11]);
         g_mlState.shadowNetPlLift = StringToDouble(parts[12]);
         g_mlState.readyToPromote  = (StringToInteger(parts[13]) != 0);
         g_mlState.modelName       = parts[14];
         if(cnt >= 16)
         {
            double dynT = StringToDouble(parts[15]);
            g_mlState.effectiveMinWinProb = (dynT >= 0.45 && dynT <= 0.78) ? dynT : InpMLMinWinProb;
         }
         else
         {
            g_mlState.effectiveMinWinProb = InpMLMinWinProb;
         }
         g_mlState.regimeConsecSL  = (cnt >= 17) ? (int)MathMax(0, StringToInteger(parts[16])) : 0;
         metaFound = true;
      }
      else if(parts[0] != "#META")
      {
         string sym = parts[0];
         for(int i = 0; i < g_pairCount; i++)
         {
            if(g_pairs[i].symbol == sym)
            {
               g_pairs[i].mlBuyProb     = StringToDouble(parts[1]);
               g_pairs[i].mlSellProb    = StringToDouble(parts[2]);
               g_pairs[i].mlBuyVerdict  = parts[3];
               g_pairs[i].mlSellVerdict = parts[4];
               break;
            }
         }
      }
   }
   FileClose(h);

   g_mlState.available = metaFound;
   g_mlState.isFresh   = (metaFound && g_mlState.updatedUtc > 0 &&
                          ((long)nowUtc - (long)g_mlState.updatedUtc) <= MathMax(15, InpMLAdviceMaxAgeSec));
}

bool GetPairMLPrediction(const string sym, const ENUM_ORDER_TYPE dir, double &probOut, string &verdictOut)
{
   probOut    = -1.0;
   verdictOut = "N/A";
   if(!InpEnableMLBridge || !g_mlState.available || !g_mlState.isFresh)
      return false;

   for(int i = 0; i < g_pairCount; i++)
   {
      if(g_pairs[i].symbol == sym)
      {
         probOut    = (dir == ORDER_TYPE_BUY) ? g_pairs[i].mlBuyProb : g_pairs[i].mlSellProb;
         verdictOut = (dir == ORDER_TYPE_BUY) ? g_pairs[i].mlBuyVerdict : g_pairs[i].mlSellVerdict;
         return (probOut >= 0.0 && probOut <= 1.0);
      }
   }
   return false;
}

void AppendMLShadowLogRow(const ulong posId, const datetime openTime, const PairContext &ctx,
                          const ENUM_ORDER_TYPE dir, const string methodUsed, const int entryScore,
                          const double mlProb, const string mlVerdict)
{
   if(!InpEnableMLBridge || MQLInfoInteger(MQL_OPTIMIZATION) || MQLInfoInteger(MQL_TESTER))
      return;

   bool needHeader = !FileIsExist(ML_SHADOW_LOG_FILE);
   int h = FileOpen(ML_SHADOW_LOG_FILE, FILE_READ | FILE_WRITE | FILE_TXT | FILE_ANSI | FILE_SHARE_READ);
   if(h == INVALID_HANDLE)
      return;

   FileSeek(h, 0, SEEK_END);
   if(needHeader || FileSize(h) == 0)
   {
      FileWriteString(h, "PosId;OpenTime;Symbol;Direction;Method;Score;EmaDistATR;RSI;ADX;AtrRatio;WickRatio;SpreadPips;MLProb;MLVerdict;MLPhase;MLSamples;Mode\n");
   }

   string dirStr  = (dir == ORDER_TYPE_BUY) ? "BUY" : "SELL";
   string modeTag = g_mlShadowMode ? "SHADOW" : "ACTIVE";
   string row = StringFormat("%I64u;%s;%s;%s;%s;%d;%.2f;%.1f;%.1f;%.2f;%.2f;%.2f;%.4f;%s;%s;%d;%s\n",
                             posId,
                             TimeToString(openTime, TIME_DATE | TIME_SECONDS),
                             ctx.symbol, dirStr, methodUsed, entryScore,
                             ctx.eval.emaDistAtr, ctx.eval.rsiVal, ctx.eval.adxVal,
                             ctx.eval.atrRatio, ctx.eval.wickRatio, ctx.eval.spreadPips,
                             mlProb, mlVerdict, g_mlState.phase, g_mlState.sampleCount, modeTag);
   FileWriteString(h, row);
   FileClose(h);
}

void SaveAdaptiveLearningMemory()
{
   if(!InpEnableSelfLearning || MQLInfoInteger(MQL_OPTIMIZATION))
      return;

   // Preserve memory rows for pairs not currently in InpPairList (Fix B8)
   string preservedLines[];
   int    preservedCount = 0;

   if(FileIsExist(LEARN_MEM_FILE))
   {
      int hr = FileOpen(LEARN_MEM_FILE, FILE_READ | FILE_TXT | FILE_ANSI);
      if(hr != INVALID_HANDLE)
      {
         while(!FileIsEnding(hr))
         {
            string ln = FileReadString(hr);
            StringTrimLeft(ln);
            StringTrimRight(ln);
            if(ln == "")
               continue;

            int sep = StringFind(ln, ";");
            if(sep <= 0)
               continue;
            string sym = StringSubstr(ln, 0, sep);

            bool isActive = false;
            for(int p = 0; p < g_pairCount; p++)
            {
               if(g_pairs[p].symbol == sym)
               {
                  isActive = true;
                  break;
               }
            }
            if(!isActive)
            {
               ArrayResize(preservedLines, preservedCount + 1);
               preservedLines[preservedCount] = ln;
               preservedCount++;
            }
         }
         FileClose(hr);
      }
   }

   int h = FileOpen(LEARN_MEM_FILE, FILE_WRITE | FILE_TXT | FILE_ANSI);
   if(h == INVALID_HANDLE)
      return;

   for(int i = 0; i < g_pairCount; i++)
   {
      PairLearningMemory lrn = g_pairs[i].learn;
      string cleanLesson = lrn.lastLesson;
      StringReplace(cleanLesson, ";", ",");
      StringReplace(cleanLesson, "\n", " ");
      StringReplace(cleanLesson, "\r", " ");

      string line = StringFormat("%s;%d;%d;%d;%d;%d;%d;%d;%d;%d;%.2f;%.1f;%.1f;%.2f;%d;%d;%I64d;%s",
                                 g_pairs[i].symbol,
                                 lrn.wins,
                                 lrn.losses,
                                 lrn.consecWins,
                                 lrn.consecLosses,
                                 lrn.adaptiveMinScore,
                                 lrn.penBreak,
                                 lrn.penBounce,
                                 lrn.penTrendFibo,
                                 lrn.multiBonus,
                                 lrn.maxEmaDistAtr,
                                 lrn.maxBuyRSI,
                                 lrn.minSellRSI,
                                 lrn.maxOpposingWick,
                                 (lrn.requireFiboZone ? 1 : 0),
                                 (lrn.blockSoloBreak  ? 1 : 0),
                                 (long)lrn.lastDecayDay,
                                 cleanLesson);
      FileWriteString(h, line + "\n");
   }

   for(int k = 0; k < preservedCount; k++)
      FileWriteString(h, preservedLines[k] + "\n");

   FileClose(h);
}

void LoadAdaptiveLearningMemory()
{
   if(!InpEnableSelfLearning || MQLInfoInteger(MQL_OPTIMIZATION))
      return;

   if(!FileIsExist(LEARN_MEM_FILE))
      return;

   int h = FileOpen(LEARN_MEM_FILE, FILE_READ | FILE_TXT | FILE_ANSI);
   if(h == INVALID_HANDLE)
      return;

   bool anyUnblocked = false;
   while(!FileIsEnding(h))
   {
      string line = FileReadString(h);
      StringTrimLeft(line);
      StringTrimRight(line);
      if(line == "")
         continue;

      string cols[];
      int n = StringSplit(line, ';', cols);
      if(n < 18)
         continue;

      string sym = cols[0];
      for(int p = 0; p < g_pairCount; p++)
      {
         if(g_pairs[p].symbol == sym)
         {
            g_pairs[p].learn.wins             = (int)StringToInteger(cols[1]);
            g_pairs[p].learn.losses           = (int)StringToInteger(cols[2]);
            g_pairs[p].learn.consecWins       = (int)StringToInteger(cols[3]);
            g_pairs[p].learn.consecLosses     = (int)StringToInteger(cols[4]);
            g_pairs[p].learn.adaptiveMinScore = MathMax(InpMinConfluenceScore, MathMin(84, (int)StringToInteger(cols[5])));
            g_pairs[p].learn.penBreak         = MathMax(-12, MathMin(0, (int)StringToInteger(cols[6])));
            g_pairs[p].learn.penBounce        = MathMax(-12, MathMin(0, (int)StringToInteger(cols[7])));
            g_pairs[p].learn.penTrendFibo     = MathMax(-12, MathMin(0, (int)StringToInteger(cols[8])));
            g_pairs[p].learn.multiBonus       = MathMax(0,   MathMin(8, (int)StringToInteger(cols[9])));
            g_pairs[p].learn.maxEmaDistAtr    = MathMax(0.75, MathMin(1.30, StringToDouble(cols[10])));
            g_pairs[p].learn.maxBuyRSI        = MathMax(56.0, MathMin(65.0, StringToDouble(cols[11])));
            g_pairs[p].learn.minSellRSI       = MathMax(35.0, MathMin(44.0, StringToDouble(cols[12])));
            g_pairs[p].learn.maxOpposingWick  = MathMax(0.55, MathMin(0.95, StringToDouble(cols[13])));
            g_pairs[p].learn.requireFiboZone  = (StringToInteger(cols[14]) != 0);
            g_pairs[p].learn.blockSoloBreak   = (StringToInteger(cols[15]) != 0);
            g_pairs[p].learn.lastDecayDay     = (datetime)StringToInteger(cols[16]);
            g_pairs[p].learn.lastLesson       = cols[17];
            // v4.18 Fair Unblock: high-WR pairs with < 2 consecutive losses should not stay hard-locked
            if(g_pairs[p].learn.consecLosses < 2 && g_pairs[p].learn.wins >= MathMax(2, g_pairs[p].learn.losses * 2))
            {
               if(g_pairs[p].learn.requireFiboZone || g_pairs[p].learn.blockSoloBreak ||
                  g_pairs[p].learn.adaptiveMinScore > InpMinConfluenceScore + 2)
               {
                  g_pairs[p].learn.requireFiboZone = false;
                  g_pairs[p].learn.blockSoloBreak  = false;
                  if(g_pairs[p].learn.adaptiveMinScore > InpMinConfluenceScore + 2)
                     g_pairs[p].learn.adaptiveMinScore = InpMinConfluenceScore + 2;
                  anyUnblocked = true;
               }
            }
            break;
         }
      }
   }
   FileClose(h);
   if(anyUnblocked)
      SaveAdaptiveLearningMemory();
}

void ApplyDailyLearningDecay(const datetime todayStart)
{
   if(!InpEnableSelfLearning)
      return;

   bool changed = false;
   for(int p = 0; p < g_pairCount; p++)
   {
      if(g_pairs[p].learn.lastDecayDay == 0)
      {
         g_pairs[p].learn.lastDecayDay = todayStart;
         continue;
      }

      int daysPassed = (int)((todayStart - g_pairs[p].learn.lastDecayDay) / 86400);
      if(daysPassed <= 0)
         continue;

      // Time-decay prevents learning-to-death: gradually relax penalties & bounds each new day
      for(int d = 0; d < MathMin(daysPassed, 7); d++)
      {
         if(g_pairs[p].learn.penBreak < 0)     g_pairs[p].learn.penBreak     = MathMin(0, g_pairs[p].learn.penBreak + 2);
         if(g_pairs[p].learn.penBounce < 0)    g_pairs[p].learn.penBounce    = MathMin(0, g_pairs[p].learn.penBounce + 2);
         if(g_pairs[p].learn.penTrendFibo < 0) g_pairs[p].learn.penTrendFibo = MathMin(0, g_pairs[p].learn.penTrendFibo + 2);

         if(g_pairs[p].learn.adaptiveMinScore > InpMinConfluenceScore)
            g_pairs[p].learn.adaptiveMinScore--;
         if(g_pairs[p].learn.maxEmaDistAtr < 1.25)
            g_pairs[p].learn.maxEmaDistAtr = MathMin(1.25, g_pairs[p].learn.maxEmaDistAtr + 0.05);
         if(g_pairs[p].learn.minSellRSI > 35.0)
            g_pairs[p].learn.minSellRSI = MathMax(35.0, g_pairs[p].learn.minSellRSI - 1.0);
         if(g_pairs[p].learn.maxBuyRSI < 65.0)
            g_pairs[p].learn.maxBuyRSI = MathMin(65.0, g_pairs[p].learn.maxBuyRSI + 1.0);
         if(g_pairs[p].learn.maxOpposingWick < 0.90)
            g_pairs[p].learn.maxOpposingWick = MathMin(0.90, g_pairs[p].learn.maxOpposingWick + 0.05);
      }

      if(daysPassed >= 2 && g_pairs[p].learn.consecLosses == 0)
      {
         g_pairs[p].learn.blockSoloBreak  = false;
         g_pairs[p].learn.requireFiboZone = false;
      }

      g_pairs[p].learn.lastDecayDay = todayStart;
      changed = true;
   }

   if(changed)
      SaveAdaptiveLearningMemory();
}

void ParseEntryCommentMethodScore(const string comment, string &methodOut, int &scoreOut)
{
   methodOut = "UNKNOWN";
   scoreOut  = InpMinConfluenceScore;

   if(comment == "")
      return;

   // Fix A2: Always search for the LAST occurrence of "_S" so methods like FIBO+SNR_SAFE never misparse
   int firstSep = StringFind(comment, "_");
   int scoreSep = -1;
   int searchPos = (firstSep >= 0 ? firstSep + 1 : 0);
   while(true)
   {
      int found = StringFind(comment, "_S", searchPos);
      if(found < 0)
         break;
      scoreSep  = found;
      searchPos = found + 2;
   }

   if(firstSep >= 0 && scoreSep > firstSep)
   {
      methodOut = StringSubstr(comment, firstSep + 1, scoreSep - firstSep - 1);
      scoreOut  = (int)StringToInteger(StringSubstr(comment, scoreSep + 2));
   }
   else
   {
      methodOut = comment;
   }
   if(scoreOut <= 0 || scoreOut > 100)
      scoreOut = InpMinConfluenceScore;
}

void EvaluateFundamentalAtTime(const string baseCcy, const string quoteCcy, const datetime refTime,
                               int &biasScoreOut, int &inNewsWindowOut);

void AutopsyAndLearnSignalOutcome(PairContext &ctx, const datetime openTime, const datetime closeTime,
                                  const double openPrice, const double closePrice,
                                  const long openDealType, const string openComment,
                                  const double totalNetProfit, const ENUM_DEAL_REASON exitReason)
{
   if(!InpEnableSelfLearning)
      return;

   string methodUsed = "";
   int    entryScore = InpMinConfluenceScore;
   ParseEntryCommentMethodScore(openComment, methodUsed, entryScore);

   int barShift = iBarShift(ctx.symbol, ctx.entryTF, openTime, false);
   if(barShift < 0)
      barShift = 1;

   double ema21Buf[], atrBuf[], rsiBuf[], adxBuf[];
   MqlRates entryRates[];
   ArraySetAsSeries(ema21Buf, true);
   ArraySetAsSeries(atrBuf, true);
   ArraySetAsSeries(rsiBuf, true);
   ArraySetAsSeries(adxBuf, true);
   ArraySetAsSeries(entryRates, true);

   double emaDistAtr = 0.0;
   double rsiAtEntry = 50.0;
   double adxAtEntry = 20.0;
   double atrRatio   = 1.0;
   double wickRatio  = 0.0;

   if(CopyBuffer(ctx.hEntryFast, 0, barShift, 2, ema21Buf) >= 2 &&
      CopyBuffer(ctx.hATR, 0, barShift, 22, atrBuf) >= 2 &&
      CopyBuffer(ctx.hRSI, 0, barShift, 2, rsiBuf) >= 2 &&
      CopyBuffer(ctx.hADX, 0, barShift, 2, adxBuf) >= 2 &&
      CopyRates(ctx.symbol, ctx.entryTF, barShift, 3, entryRates) >= 2)
   {
      double atrEntry = (atrBuf[1] > 0.0) ? atrBuf[1] : atrBuf[0];
      double emaEntry = ema21Buf[1];
      rsiAtEntry      = rsiBuf[1];
      adxAtEntry      = adxBuf[1];
      if(atrEntry > 0.0)
         emaDistAtr = MathAbs(openPrice - emaEntry) / atrEntry;

      int atrCnt = MathMin(ArraySize(atrBuf) - 1, 20);
      if(atrCnt > 1 && atrEntry > 0.0)
      {
         double s = 0.0;
         for(int k = 1; k <= atrCnt; k++) s += atrBuf[k];
         if(s > 0.0) atrRatio = atrEntry / (s / atrCnt);
      }

      double bodyE  = MathAbs(entryRates[1].close - entryRates[1].open);
      double uWickE = entryRates[1].high - MathMax(entryRates[1].open, entryRates[1].close);
      double lWickE = MathMin(entryRates[1].open, entryRates[1].close) - entryRates[1].low;
      if(bodyE > 0.0)
         wickRatio = (openDealType == DEAL_TYPE_BUY) ? (uWickE / bodyE) : (lWickE / bodyE);
   }

   MqlDateTime dtOpen;
   TimeToStruct(openTime, dtOpen);
   string dirStr    = (openDealType == DEAL_TYPE_BUY) ? "BUY" : "SELL";
   string reasonStr = (exitReason == DEAL_REASON_TP) ? "TP" : ((exitReason == DEAL_REASON_SL) ? (totalNetProfit >= 0.0 ? "SL+" : "SL") : "OTHER");

   int entryNewsBias  = ctx.eval.news.biasScore;
   int entryInNewsWin = (ctx.eval.news.inNewsWindow ? 1 : 0);
   if(g_calCacheCount > 0)
      EvaluateFundamentalAtTime(ctx.baseCcy, ctx.quoteCcy, openTime, entryNewsBias, entryInNewsWin);
   if(StringFind(openComment, "NEWS") >= 0)
      entryInNewsWin = 1;

   // Write full CSV trade journal entry for offline/ongoing analysis (Fix D + Fundamental + Inter-Market ML Features)
   AppendTradeJournalRow(closeTime, ctx.symbol, dirStr, methodUsed, entryScore,
                         openPrice, closePrice, totalNetProfit, reasonStr,
                         emaDistAtr, rsiAtEntry, adxAtEntry, atrRatio, wickRatio,
                         dtOpen.hour, ctx.eval.spreadPips, entryNewsBias, entryInNewsWin,
                         g_interMarketUsdStrength, g_interMarketCrossAtrRatio);

   if(totalNetProfit < 0.0 && exitReason == DEAL_REASON_SL)
   {
      // --- LOSS AUTOPSY: Gradual & Bounded Per-Pair Learning (Fixes B1, B2, B3, B7) ---
      ctx.learn.losses++;
      ctx.learn.consecLosses++;
      ctx.learn.consecWins = 0;

      // Note: lastLossCloseTime, lastLossDir, consecGlobalSLToday & circuitBreakerUntil are hydrated
      // authoritatively in UpdateDailyPLAndCheckLimits() from grouped MT5 deals.

      string causes = "";

      // 1. Bounded Method Penalty (-5 per SL, capped at -10 so no pair dies forever)
      bool isSoloBreak = (StringFind(methodUsed, "SNR_BREAK") >= 0 && StringFind(methodUsed, "TREND+FIBO") < 0);
      if(isSoloBreak)
      {
         ctx.learn.penBreak = MathMax(-10, ctx.learn.penBreak - 5);
         causes += StringFormat("BrkPen(%d) ", ctx.learn.penBreak);
         // Only block solo breakout after >= 2 CONSECUTIVE losses (not cumulative lifetime losses!)
         if(ctx.learn.consecLosses >= 2)
         {
            ctx.learn.blockSoloBreak = true;
            causes += "NoSoloBrk ";
         }
      }
      else if(StringFind(methodUsed, "SNR_BOUNCE") >= 0 || StringFind(methodUsed, "BB_REVERSAL") >= 0)
      {
         ctx.learn.penBounce = MathMax(-10, ctx.learn.penBounce - 5);
         causes += StringFormat("BncPen(%d) ", ctx.learn.penBounce);
      }
      else if(StringFind(methodUsed, "TREND+FIBO") >= 0 || StringFind(methodUsed, "EMA_MOMENTUM") >= 0 ||
              StringFind(methodUsed, "ENGULF_PA") >= 0 || StringFind(methodUsed, "SESSION_ORB") >= 0)
      {
         ctx.learn.penTrendFibo = MathMax(-10, ctx.learn.penTrendFibo - 4);
         causes += StringFormat("TFPen(%d) ", ctx.learn.penTrendFibo);
      }

      // 2. Require Fibonacci Zone ONLY after >= 3 CONSECUTIVE SL events (prevents choking high-WR pairs!)
      if(ctx.learn.consecLosses >= 3 && !ctx.learn.requireFiboZone)
      {
         ctx.learn.requireFiboZone = true;
         causes += "WajibFibo ";
      }

      // 3. Gradual EMA21 overextension tightening (bounded >= 0.75 ATR)
      if(emaDistAtr > 0.90)
      {
         ctx.learn.maxEmaDistAtr = MathMax(0.75, ctx.learn.maxEmaDistAtr - 0.12);
         causes += StringFormat("EMA<=%.2fx ", ctx.learn.maxEmaDistAtr);
      }

      // 4. Gradual RSI bound tightening (bounded 35..44 / 56..65)
      if(openDealType == DEAL_TYPE_SELL && rsiAtEntry < 44.0)
      {
         ctx.learn.minSellRSI = MathMin(44.0, ctx.learn.minSellRSI + 2.0);
         causes += StringFormat("SellRSI>=%.0f ", ctx.learn.minSellRSI);
      }
      else if(openDealType == DEAL_TYPE_BUY && rsiAtEntry > 56.0)
      {
         ctx.learn.maxBuyRSI = MathMax(56.0, ctx.learn.maxBuyRSI - 2.0);
         causes += StringFormat("BuyRSI<=%.0f ", ctx.learn.maxBuyRSI);
      }

      // 5. Actually learn from opposing wickRatio (Fix B7)
      if(wickRatio > 0.70)
      {
         ctx.learn.maxOpposingWick = MathMax(0.55, ctx.learn.maxOpposingWick - 0.10);
         causes += StringFormat("Wick<=%.2f ", ctx.learn.maxOpposingWick);
      }

      // 6. Gradual & Capped Minimum Score (+3 per SL, capped at 84 so signals remain achievable!)
      int prevMinScore = ctx.learn.adaptiveMinScore;
      ctx.learn.adaptiveMinScore = MathMin(84, prevMinScore + 3);
      causes += StringFormat("MinS(%d->%d)", prevMinScore, ctx.learn.adaptiveMinScore);

      ctx.learn.lastLesson = StringFormat("SL[%s S%d]: %s", methodUsed, entryScore, causes);

      PrintFormat("[AI-LEARN AUTOPSY] %s SL (%.2f) | Method=%s S%d | EMA=%.2fx RSI=%.1f ADX=%.1f Wick=%.2f -> %s",
                  ctx.symbol, totalNetProfit, methodUsed, entryScore, emaDistAtr, rsiAtEntry, adxAtEntry, wickRatio, causes);
   }
   else if(totalNetProfit > 0.0 && (exitReason == DEAL_REASON_TP || exitReason == DEAL_REASON_SL))
   {
      // --- WIN REINFORCEMENT: Only from genuinely closed TP or SL+ profitable deals ---
      ctx.learn.wins++;
      ctx.learn.consecWins++;
      ctx.learn.consecLosses = 0;

      // Note: lastLossDir reset & consecGlobalSLToday reset are hydrated chronologically in UpdateDailyPLAndCheckLimits().

      if(StringFind(methodUsed, "TREND+FIBO+SNR") >= 0 || StringFind(methodUsed, "FIBO+SNR") >= 0 ||
         StringFind(methodUsed, "MTF_MULTI") >= 0 || StringFind(methodUsed, "SWEEP+CONFL") >= 0 ||
         StringFind(methodUsed, "ORB+CONFL") >= 0)
         ctx.learn.multiBonus = MathMin(8, ctx.learn.multiBonus + 2);

      // Recovery after 2 consecutive wins on this pair: gently relax penalties & score
      if(ctx.learn.consecWins >= 2)
      {
         if(ctx.learn.adaptiveMinScore > InpMinConfluenceScore)
            ctx.learn.adaptiveMinScore--;
         if(ctx.learn.penBreak < 0)     ctx.learn.penBreak     = MathMin(0, ctx.learn.penBreak + 3);
         if(ctx.learn.penBounce < 0)    ctx.learn.penBounce    = MathMin(0, ctx.learn.penBounce + 3);
         if(ctx.learn.penTrendFibo < 0) ctx.learn.penTrendFibo = MathMin(0, ctx.learn.penTrendFibo + 3);
      }
      if(ctx.learn.consecWins >= 3)
      {
         ctx.learn.blockSoloBreak  = false;
         ctx.learn.requireFiboZone = false;
      }

      ctx.learn.lastLesson = StringFormat("WIN %s(+%.1f)[%s S%d] W/L:%d/%d MinS:%d",
                                          reasonStr, totalNetProfit, methodUsed, entryScore,
                                          ctx.learn.wins, ctx.learn.losses, ctx.learn.adaptiveMinScore);

      PrintFormat("[AI-LEARN WIN] %s %s (+%.2f) | Method=%s S%d | W/L=%d/%d | MultiBonus=+%d | MinS=%d",
                  ctx.symbol, reasonStr, totalNetProfit, methodUsed, entryScore,
                  ctx.learn.wins, ctx.learn.losses, ctx.learn.multiBonus, ctx.learn.adaptiveMinScore);
   }
}

void ProcessClosedTradeLearning()
{
   if(!InpEnableSelfLearning)
      return;

   datetime now          = TimeCurrent();
   int      lookbackDays = MathMax(1, InpLearnLookbackDays);
   datetime startWindow  = now - (lookbackDays * 86400);

   if(!HistorySelect(startWindow, now + 86400))
      return;

   int totalDeals = HistoryDealsTotal();
   if(totalDeals <= 0)
      return;

   // Collect IN and OUT deals in memory in 1 pass
   ulong            inPosIds[];
   datetime         inTimes[];
   double           inPrices[];
   long             inTypes[];
   string           inComments[];
   int              inCount = 0;

   ulong            outPosIds[];
   string           outSyms[];
   datetime         outTimes[];
   double           outPrices[];
   double           outProfits[];
   ENUM_DEAL_REASON outReasons[];
   int              outCount = 0;

   for(int i = 0; i < totalDeals; i++)
   {
      ulong dealTicket = HistoryDealGetTicket(i);
      if(dealTicket == 0)
         continue;

      ulong           dealMagic = (ulong)HistoryDealGetInteger(dealTicket, DEAL_MAGIC);
      ENUM_DEAL_ENTRY entryType = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(dealTicket, DEAL_ENTRY);
      ulong           posId     = (ulong)HistoryDealGetInteger(dealTicket, DEAL_POSITION_ID);
      if(posId == 0)
         continue;

      if(entryType == DEAL_ENTRY_IN)
      {
         if(dealMagic != InpMagicNumber)
            continue;

         ArrayResize(inPosIds,   inCount + 1);
         ArrayResize(inTimes,    inCount + 1);
         ArrayResize(inPrices,   inCount + 1);
         ArrayResize(inTypes,    inCount + 1);
         ArrayResize(inComments, inCount + 1);

         inPosIds[inCount]  = posId;
         inTimes[inCount]   = (datetime)HistoryDealGetInteger(dealTicket, DEAL_TIME);
         inPrices[inCount]  = HistoryDealGetDouble(dealTicket, DEAL_PRICE);
         inTypes[inCount]   = HistoryDealGetInteger(dealTicket, DEAL_TYPE);
         string cmt         = HistoryDealGetString(dealTicket, DEAL_COMMENT);
         if(cmt == "")
         {
            ulong ordId = (ulong)HistoryDealGetInteger(dealTicket, DEAL_ORDER);
            if(ordId > 0)
               cmt = HistoryOrderGetString(ordId, ORDER_COMMENT);
         }
         inComments[inCount] = cmt;
         inCount++;
      }
      else if(entryType == DEAL_ENTRY_OUT || entryType == DEAL_ENTRY_INOUT || entryType == DEAL_ENTRY_OUT_BY)
      {
         // Broker-triggered SL/TP OUT deals may carry DEAL_MAGIC == 0; inherit EA ownership via matching IN posId
         if(dealMagic != InpMagicNumber)
         {
            bool matchedIn = false;
            if(dealMagic == 0)
            {
               for(int m = inCount - 1; m >= 0; m--)
               {
                  if(inPosIds[m] == posId)
                  {
                     matchedIn = true;
                     break;
                  }
               }
            }
            if(!matchedIn)
               continue;
         }

         // Learn from broker TP/SL exits AND Smart Reversal Cut-Loss exits (still ignores daily target / manual closes)
         ENUM_DEAL_REASON reason = (ENUM_DEAL_REASON)HistoryDealGetInteger(dealTicket, DEAL_REASON);
         bool isRevExit = (reason == DEAL_REASON_EXPERT && IsPositionReversalClosed(posId));
         if(reason != DEAL_REASON_SL && reason != DEAL_REASON_TP && !isRevExit)
            continue;

         ArrayResize(outPosIds,  outCount + 1);
         ArrayResize(outSyms,    outCount + 1);
         ArrayResize(outTimes,   outCount + 1);
         ArrayResize(outPrices,  outCount + 1);
         ArrayResize(outProfits, outCount + 1);
         ArrayResize(outReasons, outCount + 1);

         outPosIds[outCount]  = posId;
         outSyms[outCount]    = HistoryDealGetString(dealTicket, DEAL_SYMBOL);
         outTimes[outCount]   = (datetime)HistoryDealGetInteger(dealTicket, DEAL_TIME);
         outPrices[outCount]  = HistoryDealGetDouble(dealTicket, DEAL_PRICE);
         outProfits[outCount] = HistoryDealGetDouble(dealTicket, DEAL_PROFIT) +
                                HistoryDealGetDouble(dealTicket, DEAL_SWAP) +
                                HistoryDealGetDouble(dealTicket, DEAL_COMMISSION) +
                                HistoryDealGetDouble(dealTicket, DEAL_FEE);
         outReasons[outCount] = isRevExit ? DEAL_REASON_SL : reason;
         outCount++;
      }
   }

   bool anyNewLearned = false;

   // Fix B4: Deduplicate by exact PositionID so delayed-close trades are NEVER dropped
   for(int k = 0; k < outCount; k++)
   {
      if(IsPositionAlreadyLearned(outPosIds[k]))
         continue;

      int pairIdx = -1;
      for(int p = 0; p < g_pairCount; p++)
      {
         if(g_pairs[p].symbol == outSyms[k])
         {
            pairIdx = p;
            break;
         }
      }
      if(pairIdx < 0)
         continue;

      int inIdx = -1;
      for(int m = 0; m < inCount; m++)
      {
         if(inPosIds[m] == outPosIds[k])
         {
            inIdx = m;
            break;
         }
      }
      if(inIdx < 0)
         continue;

      // v4.18 Fix: Use pair-specific entryTF (M5 for XAU/BTC/GBPJPY, M15 for majors)
      int tfSec = PeriodSeconds(g_pairs[pairIdx].entryTF);
      if(tfSec <= 0) tfSec = 300;

      // Group closed layers from the exact same signal bar + symbol (e.g. L1 + L2)
      datetime entryBarBucket = inTimes[inIdx] - (inTimes[inIdx] % tfSec);

      // Wait until no layer from this exact signal bar is still open (except if L1 hit TP 30p while L2 runs to 60p:
      // learn each layer's positionId independently as a clean closed outcome!)
      MarkPositionLearned(outPosIds[k]);

      // If another layer from the exact same signal bar closed within 60 seconds with the SAME reason (e.g. both hit SL together),
      // aggregate them into 1 signal event so 2 layers hitting SL at once only count as 1 loss event!
      double   aggProfit   = outProfits[k];
      datetime latestClose = outTimes[k];
      for(int k2 = k + 1; k2 < outCount; k2++)
      {
         if(IsPositionAlreadyLearned(outPosIds[k2]) || outSyms[k2] != outSyms[k])
            continue;
         if(outReasons[k2] != outReasons[k] || MathAbs((long)(outTimes[k2] - outTimes[k])) > 60)
            continue;

         for(int m2 = 0; m2 < inCount; m2++)
         {
            if(inPosIds[m2] == outPosIds[k2])
            {
               datetime b2 = inTimes[m2] - (inTimes[m2] % tfSec);
               if(b2 == entryBarBucket)
               {
                  aggProfit += outProfits[k2];
                  if(outTimes[k2] > latestClose) latestClose = outTimes[k2];
                  MarkPositionLearned(outPosIds[k2]);
               }
               break;
            }
         }
      }

      // Cross-tick L1/L2 SL deduplication: if L1 hit SL on the previous tick and L2 from the exact same
      // entry bar bucket + direction arrives 1-2s later, mark it learned without double-penalizing!
      int curDirSign = (inTypes[inIdx] == DEAL_TYPE_BUY) ? 1 : -1;
      if(aggProfit < 0.0 && outReasons[k] == DEAL_REASON_SL)
      {
         if(g_pairs[pairIdx].lastSlBucket == entryBarBucket && g_pairs[pairIdx].lastSlBucketDir == curDirSign)
         {
            anyNewLearned = true;
            continue;
         }
         g_pairs[pairIdx].lastSlBucket    = entryBarBucket;
         g_pairs[pairIdx].lastSlBucketDir = curDirSign;
      }

      AutopsyAndLearnSignalOutcome(g_pairs[pairIdx], inTimes[inIdx], latestClose,
                                   inPrices[inIdx], outPrices[k], inTypes[inIdx],
                                   inComments[inIdx], aggProfit, outReasons[k]);
      anyNewLearned = true;
   }

   // Gentle Per-Pair Chart Self-Calibration ONLY for brand-new pairs with 0 closed history (no cross-pair hard-blocks!)
   for(int p = 0; p < g_pairCount; p++)
   {
      if(g_pairs[p].learn.wins == 0 && g_pairs[p].learn.losses == 0 &&
         StringFind(g_pairs[p].learn.lastLesson, "Siap Belajar") == 0)
      {
         MqlRates calibRates[];
         ArraySetAsSeries(calibRates, true);
         int copied = CopyRates(g_pairs[p].symbol, g_pairs[p].entryTF, 1, 60, calibRates);
         int wickTrapCount = 0;
         if(copied >= 30)
         {
            for(int b = 0; b < copied; b++)
            {
               double rng  = calibRates[b].high - calibRates[b].low;
               double body = MathAbs(calibRates[b].close - calibRates[b].open);
               if(rng > 0.0 && body < rng * 0.35)
                  wickTrapCount++;
            }
         }
         if(wickTrapCount >= 22)
            g_pairs[p].learn.maxOpposingWick = 0.75;

         g_pairs[p].learn.lastLesson = StringFormat("CALIB[WickTrap:%d/60|EMA<=%.2fx|MinS:%d]",
                                                    wickTrapCount,
                                                    g_pairs[p].learn.maxEmaDistAtr,
                                                    g_pairs[p].learn.adaptiveMinScore);
         anyNewLearned = true;
      }
   }

   if(anyNewLearned)
   {
      SaveLearnedPositions();
      SaveAdaptiveLearningMemory();
   }
}

//+------------------------------------------------------------------+
//| Refresh Daily Realized + Floating P/L & Check Limits (Fix A3)    |
//+------------------------------------------------------------------+
void UpdateDailyPLAndCheckLimits()
{
   datetime now      = TimeCurrent();
   datetime dayStart = GetDayStart(now);

   if(dayStart != g_statsDayStart)
   {
      g_statsDirty                     = true;
      g_dailyStats.peakPLToday         = 0.0;
      g_dailyStats.minTargetReached    = false;
      g_dailyStats.consecGlobalSLToday = 0;
      g_dailyStats.circuitBreakerUntil = 0;
      ApplyDailyLearningDecay(dayStart);
   }

   if(g_statsDirty)
   {
      g_dailyStats.entriesToday    = 0;
      g_dailyStats.realizedPLToday = 0.0;

      for(int p = 0; p < g_pairCount; p++)
      {
         g_pairs[p].lastCloseTime     = 0;
         g_pairs[p].lastLossCloseTime = 0;
         g_pairs[p].lastLossDir       = 0;
      }

      // Track open times/dirs by posId & group today's closed deals into single setup events
      ulong    hInPosIds[];
      datetime hInTimes[];
      int      hInDirs[];
      int      hInCnt = 0;

      string   grpSym[];
      int      grpDir[];
      datetime grpOpen[];
      datetime grpClose[];
      double   grpPL[];
      bool     grpHasLossReason[];
      int      grpCnt = 0;

      datetime lookbackStart = now - 14 * 86400;
      if(HistorySelect(lookbackStart, now + 86400))
      {
         int totalDeals = HistoryDealsTotal();
         for(int i = 0; i < totalDeals; i++)
         {
            ulong dealTicket = HistoryDealGetTicket(i);
            if(dealTicket == 0)
               continue;

            ulong           dealMagic = (ulong)HistoryDealGetInteger(dealTicket, DEAL_MAGIC);
            string          dealSym   = HistoryDealGetString(dealTicket, DEAL_SYMBOL);
            ENUM_DEAL_ENTRY entryType = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(dealTicket, DEAL_ENTRY);
            ENUM_DEAL_TYPE  dealType  = (ENUM_DEAL_TYPE)HistoryDealGetInteger(dealTicket, DEAL_TYPE);
            datetime        dealTime  = (datetime)HistoryDealGetInteger(dealTicket, DEAL_TIME);
            ulong           posId     = (ulong)HistoryDealGetInteger(dealTicket, DEAL_POSITION_ID);

            if(entryType == DEAL_ENTRY_IN)
            {
               if(dealMagic != InpMagicNumber)
                  continue;

               if(dealType == DEAL_TYPE_BUY || dealType == DEAL_TYPE_SELL)
               {
                  ArrayResize(hInPosIds, hInCnt + 1);
                  ArrayResize(hInTimes,  hInCnt + 1);
                  ArrayResize(hInDirs,   hInCnt + 1);
                  hInPosIds[hInCnt] = posId;
                  hInTimes[hInCnt]  = dealTime;
                  hInDirs[hInCnt]   = (dealType == DEAL_TYPE_BUY) ? 1 : -1;
                  hInCnt++;
               }
               if(dealTime >= dayStart)
                  g_dailyStats.entriesToday++;
            }
            else if(entryType == DEAL_ENTRY_OUT || entryType == DEAL_ENTRY_INOUT || entryType == DEAL_ENTRY_OUT_BY)
            {
               // Recover original entry time & direction (fallback: invert OUT deal type)
               datetime openT   = dealTime;
               int      origDir = (dealType == DEAL_TYPE_SELL) ? 1 : ((dealType == DEAL_TYPE_BUY) ? -1 : 0);
               bool     foundIn = false;
               for(int m = hInCnt - 1; m >= 0; m--)
               {
                  if(hInPosIds[m] == posId)
                  {
                     openT   = hInTimes[m];
                     origDir = hInDirs[m];
                     foundIn = true;
                     break;
                  }
               }

               // Broker-triggered SL/TP OUT deals may have DEAL_MAGIC == 0; inherit ownership from matched IN deal
               if(dealMagic != InpMagicNumber && !(dealMagic == 0 && foundIn))
                  continue;

               double netProfit = HistoryDealGetDouble(dealTicket, DEAL_PROFIT) +
                                  HistoryDealGetDouble(dealTicket, DEAL_SWAP) +
                                  HistoryDealGetDouble(dealTicket, DEAL_COMMISSION) +
                                  HistoryDealGetDouble(dealTicket, DEAL_FEE);
               ENUM_DEAL_REASON reason = (ENUM_DEAL_REASON)HistoryDealGetInteger(dealTicket, DEAL_REASON);
               bool isLossReason = (reason == DEAL_REASON_SL || reason == DEAL_REASON_SO ||
                                    (reason == DEAL_REASON_EXPERT && netProfit < 0.0));

               for(int p = 0; p < g_pairCount; p++)
               {
                  if(g_pairs[p].symbol == dealSym)
                  {
                     if(dealTime > g_pairs[p].lastCloseTime)
                        g_pairs[p].lastCloseTime = dealTime;
                     if(netProfit < 0.0 && dealTime >= g_pairs[p].lastLossCloseTime)
                     {
                        g_pairs[p].lastLossCloseTime = dealTime;
                        g_pairs[p].lastLossDir       = origDir;
                     }
                     else if(netProfit > 0.0 && dealTime > g_pairs[p].lastLossCloseTime)
                     {
                        g_pairs[p].lastLossDir = 0;
                     }
                  }
               }

               if(dealTime >= dayStart)
               {
                  g_dailyStats.realizedPLToday += netProfit;

                  // Group multi-layer sibling deals (same symbol, dir, openTime within 20s) into 1 setup
                  int matchIdx = -1;
                  for(int g = grpCnt - 1; g >= 0; g--)
                  {
                     if(grpSym[g] == dealSym && grpDir[g] == origDir &&
                        MathAbs((long)(openT - grpOpen[g])) <= 20)
                     {
                        matchIdx = g;
                        break;
                     }
                  }
                  if(matchIdx >= 0)
                  {
                     grpPL[matchIdx] += netProfit;
                     if(dealTime > grpClose[matchIdx])
                        grpClose[matchIdx] = dealTime;
                     if(isLossReason)
                        grpHasLossReason[matchIdx] = true;
                  }
                  else
                  {
                     ArrayResize(grpSym,           grpCnt + 1);
                     ArrayResize(grpDir,           grpCnt + 1);
                     ArrayResize(grpOpen,          grpCnt + 1);
                     ArrayResize(grpClose,         grpCnt + 1);
                     ArrayResize(grpPL,            grpCnt + 1);
                     ArrayResize(grpHasLossReason, grpCnt + 1);
                     grpSym[grpCnt]           = dealSym;
                     grpDir[grpCnt]           = origDir;
                     grpOpen[grpCnt]          = openT;
                     grpClose[grpCnt]         = dealTime;
                     grpPL[grpCnt]            = netProfit;
                     grpHasLossReason[grpCnt] = isLossReason;
                     grpCnt++;
                  }
               }
            }
         }
      }

      // Sort today's grouped setups chronologically by close time and hydrate consecGlobalSLToday & Circuit Breaker
      for(int a = 0; a < grpCnt - 1; a++)
      {
         for(int b = a + 1; b < grpCnt; b++)
         {
            if(grpClose[b] < grpClose[a])
            {
               string   ts = grpSym[a];           grpSym[a]           = grpSym[b];           grpSym[b]           = ts;
               int      td = grpDir[a];           grpDir[a]           = grpDir[b];           grpDir[b]           = td;
               datetime to = grpOpen[a];          grpOpen[a]          = grpOpen[b];          grpOpen[b]          = to;
               datetime tc = grpClose[a];         grpClose[a]         = grpClose[b];         grpClose[b]         = tc;
               double   tp = grpPL[a];            grpPL[a]            = grpPL[b];            grpPL[b]            = tp;
               bool     tl = grpHasLossReason[a]; grpHasLossReason[a] = grpHasLossReason[b]; grpHasLossReason[b] = tl;
            }
         }
      }

      int      prevConsecSL = g_dailyStats.consecGlobalSLToday;
      int      consecSL     = 0;
      datetime lastSLClose  = 0;
      for(int g = 0; g < grpCnt; g++)
      {
         if(grpPL[g] > 0.0)
         {
            consecSL = 0;
         }
         else if(grpPL[g] < 0.0 && grpHasLossReason[g])
         {
            consecSL++;
            lastSLClose = grpClose[g];
         }
      }
      g_dailyStats.consecGlobalSLToday = consecSL;

      int effMaxConsecSL = IsWeekendNow() ? MathMin(InpMaxConsecGlobalLoss, 2) : InpMaxConsecGlobalLoss;
      if(g_circuitBreakerEnabled && effMaxConsecSL > 0 && consecSL >= effMaxConsecSL && lastSLClose > 0)
      {
         datetime cbUntil = lastSLClose + InpCircuitBreakerMinutes * 60;
         if(cbUntil > g_dailyStats.circuitBreakerUntil)
         {
            g_dailyStats.circuitBreakerUntil = cbUntil;
            if(cbUntil > now && consecSL != prevConsecSL)
               PrintFormat("[CIRCUIT BREAKER] %d SL beruntun hari ini (limit %d) -> Jeda entry %d menit s/d %s WIB (Server %s)",
                           consecSL, effMaxConsecSL, InpCircuitBreakerMinutes,
                           TimeToString(ServerTimeToWIB(cbUntil), TIME_MINUTES),
                           TimeToString(cbUntil, TIME_MINUTES));
         }
      }

      ProcessClosedTradeLearning();

      g_statsDayStart = dayStart;
      g_statsDirty    = false;
   }

   g_dailyStats.floatingPLNow = GetMyFloatingPL();
   g_dailyStats.totalPLToday  = g_dailyStats.realizedPLToday + g_dailyStats.floatingPLNow;
   if(g_dailyStats.totalPLToday > g_dailyStats.peakPLToday)
      g_dailyStats.peakPLToday = g_dailyStats.totalPLToday;

   if(InpDailyMinProfitTarget > 0.0 &&
      (g_dailyStats.realizedPLToday >= InpDailyMinProfitTarget ||
       g_dailyStats.totalPLToday    >= InpDailyMinProfitTarget ||
       g_dailyStats.peakPLToday     >= InpDailyMinProfitTarget))
   {
      g_dailyStats.minTargetReached = true;
   }

   g_dailyStats.profitTargetReached = false;
   g_dailyStats.lossLimitReached    = false;

   if(InpEnableDailyLimits)
   {
      double effDailyMaxLoss = GetEffectiveDailyMaxLossAmount();
      if(g_dailyStats.realizedPLToday >= InpDailyProfitTarget ||
         g_dailyStats.totalPLToday    >= InpDailyProfitTarget)
      {
         g_dailyStats.profitTargetReached = true;
         if(InpAutoCloseOnDailyLimit && CountTotalMyOpenPositions() > 0)
         {
            CloseAllMyOpenPositions(StringFormat("Target Max Profit Harian Tercapai (+%.2f >= +%.2f)",
                                                 g_dailyStats.totalPLToday, InpDailyProfitTarget));
         }
      }
      else if(effDailyMaxLoss > 0.0 &&
              (g_dailyStats.realizedPLToday <= -effDailyMaxLoss ||
               g_dailyStats.totalPLToday    <= -effDailyMaxLoss))
      {
         g_dailyStats.lossLimitReached = true;
         if(InpAutoCloseOnDailyLimit && CountTotalMyOpenPositions() > 0)
         {
            CloseAllMyOpenPositions(StringFormat("Batas Max Loss Harian Tercapai (%.2f <= -%.2f)",
                                                 g_dailyStats.totalPLToday, effDailyMaxLoss));
         }
      }
      else if(InpDailyMinProfitTarget > 0.0 && g_dailyStats.minTargetReached && CountTotalMyOpenPositions() > 0)
      {
         // v4.18 Proportional Trailing Profit Floor: min 120 USC or 25% of peakPL (protects profit without premature XAU close)
         double floorBuf = MathMax(120.0, g_dailyStats.peakPLToday * 0.25);
         if(g_dailyStats.peakPLToday >= (InpDailyMinProfitTarget + floorBuf) &&
            g_dailyStats.totalPLToday <= MathMax(InpDailyMinProfitTarget, g_dailyStats.peakPLToday - floorBuf))
         {
            if(InpAutoCloseOnDailyLimit)
            {
               CloseAllMyOpenPositions(StringFormat("Amankan Profit Mode Santai (+%.2f dari Peak +%.2f, Buf -%.0f) - Lanjut",
                                                    g_dailyStats.totalPLToday, g_dailyStats.peakPLToday, floorBuf));
               g_dailyStats.peakPLToday = g_dailyStats.totalPLToday;
            }
         }
      }
   }
}

//+------------------------------------------------------------------+
//| Fundamental News Engine: Refresh Native MT5 Economic Calendar    |
//+------------------------------------------------------------------+
void RefreshEconomicCalendarIfNeeded()
{
   if(!InpEnableNewsFilter && !InpEnableFundBias)
      return;

   if(MQLInfoInteger(MQL_TESTER))
   {
      g_calAvailable  = false;
      g_calCacheCount = 0;
      return;
   }

   datetime now = TimeCurrent();
   if(g_lastCalRefresh > 0 && (now - g_lastCalRefresh) < 15)
      return;

   g_lastCalRefresh = now;
   g_calCacheCount  = 0;
   ArrayResize(g_calCache, 0);

   int lookbackSec = MathMax(InpNewsBiasHours * 3600, InpNewsMinutesAfter * 60) + 1800;
   int lookfwdSec  = InpNewsMinutesBefore * 60 + 7200;

   MqlCalendarValue values[];
   if(CalendarValueHistory(values, now - lookbackSec, now + lookfwdSec) <= 0)
      return;

   int total = ArraySize(values);
   if(total <= 0)
      return;

   g_calAvailable = true;
   ArrayResize(g_calCache, total);

   for(int i = 0; i < total; i++)
   {
      MqlCalendarEvent ev;
      if(!CalendarEventById(values[i].event_id, ev))
         continue;

      if(ev.importance < CALENDAR_IMPORTANCE_MODERATE)
         continue;

      MqlCalendarCountry country;
      if(!CalendarCountryById(ev.country_id, country))
         continue;

      string ccy = country.currency;
      StringToUpper(ccy);
      if(ccy == "")
         continue;

      g_calCache[g_calCacheCount].eventTime  = values[i].time;
      g_calCache[g_calCacheCount].currency   = ccy;
      g_calCache[g_calCacheCount].eventName  = ev.name;
      g_calCache[g_calCacheCount].importance = ev.importance;
      g_calCache[g_calCacheCount].impactType = values[i].impact_type;
      g_calCache[g_calCacheCount].hasActual  = (values[i].actual_value != LONG_MIN);
      g_calCacheCount++;
   }

   ArrayResize(g_calCache, g_calCacheCount);
}

void EvaluatePairFundamentalNews(const string baseCcy, const string quoteCcy, NewsStatus &status)
{
   ResetNews(status);

   if(!InpEnableNewsFilter && !InpEnableFundBias)
   {
      status.upcomingText = "News Filter OFF";
      return;
   }

   if(MQLInfoInteger(MQL_TESTER))
   {
      status.upcomingText = "Tester Mode (Calendar N/A)";
      status.biasLabel    = "NEUTRAL";
      return;
   }

   datetime now        = TimeCurrent();
   int      beforeSec  = InpNewsMinutesBefore * 60;
   int      afterSec   = InpNewsMinutesAfter * 60;
   int      biasWinSec = InpNewsBiasHours * 3600;

   int      nearestFutureSec          = 999999;
   datetime latestRelease             = 0;
   bool     hasReleasedReadyInWindow  = false;
   bool     hasPendingOrSpikeInWindow = false;
   string   windowEventTitle          = "";

   for(int i = 0; i < g_calCacheCount; i++)
   {
      bool isBase  = (g_calCache[i].currency == baseCcy);
      bool isQuote = (g_calCache[i].currency == quoteCcy);
      if(!isBase && !isQuote)
         continue;

      bool isHigh  = (g_calCache[i].importance == CALENDAR_IMPORTANCE_HIGH);
      bool isMed   = (g_calCache[i].importance == CALENDAR_IMPORTANCE_MODERATE);
      int  diffSec = (int)(g_calCache[i].eventTime - now);

      if(InpEnableNewsFilter && (isHigh || (InpBlockMediumNews && isMed)))
      {
         if(diffSec >= -afterSec && diffSec <= beforeSec)
         {
            status.inNewsWindow = true;
            status.blocked      = true;
            int mins = (int)MathAbs(diffSec / 60);
            string timing = (diffSec >= 0) ? StringFormat("dalam %dm", mins) : StringFormat("%dm lalu", mins);
            windowEventTitle = StringFormat("%s %s: %s (%s)",
                                            g_calCache[i].currency,
                                            (isHigh ? "HIGH" : "MED"),
                                            StringSubstr(g_calCache[i].eventName, 0, 22),
                                            timing);
            status.blockReason = "NEWS [" + windowEventTitle + "]";

            int postWaitSec = MathMax(15, InpXauNewsPostReleaseSec);
            if(diffSec <= -postWaitSec && g_calCache[i].hasActual)
               hasReleasedReadyInWindow = true;
            else
               hasPendingOrSpikeInWindow = true;
         }
      }

      if(isHigh && diffSec > 0 && diffSec < nearestFutureSec)
      {
         nearestFutureSec    = diffSec;
         status.upcomingText = StringFormat("%s %s (%dm)",
                                            g_calCache[i].currency,
                                            StringSubstr(g_calCache[i].eventName, 0, 20),
                                            diffSec / 60);
      }

      if(InpEnableFundBias && diffSec <= 0 && (-diffSec) <= biasWinSec && g_calCache[i].hasActual)
      {
         int ccyDir = 0;
         if(g_calCache[i].impactType == CALENDAR_IMPACT_POSITIVE)
            ccyDir = 1;
         else if(g_calCache[i].impactType == CALENDAR_IMPACT_NEGATIVE)
            ccyDir = -1;

         if(ccyDir != 0)
         {
            int weight = isHigh ? 2 : 1;
            int pairDelta = isBase ? (ccyDir * weight) : (-ccyDir * weight);
            status.biasScore += pairDelta;
            if(isHigh)
               status.highImpactBias += (isBase ? ccyDir : -ccyDir);

            if(g_calCache[i].eventTime >= latestRelease)
            {
               latestRelease = g_calCache[i].eventTime;
               status.latestHeadline = StringFormat("%s %s (%s)",
                                                    g_calCache[i].currency,
                                                    StringSubstr(g_calCache[i].eventName, 0, 18),
                                                    (ccyDir > 0 ? "POS" : "NEG"));
            }
         }
      }
   }

   if(status.biasScore >= 2)       status.biasLabel = StringFormat("STRONG BULL (%+d)", status.biasScore);
   else if(status.biasScore == 1)  status.biasLabel = "BULL (+1)";
   else if(status.biasScore <= -2) status.biasLabel = StringFormat("STRONG BEAR (%+d)", status.biasScore);
   else if(status.biasScore == -1) status.biasLabel = "BEAR (-1)";
   else                            status.biasLabel = "NEUTRAL (0)";

   // XAUUSD-Only High-Safety News Entry Mode (1 Layer, Tech + Released Fundamental Alignment)
   if(status.inNewsWindow && baseCcy == "XAU" && InpEnableXauNewsEntry)
   {
      status.xauNewsMode = true;
      int minBias = MathMax(1, InpXauNewsMinFundBias);
      if(hasReleasedReadyInWindow && !hasPendingOrSpikeInWindow && MathAbs(status.biasScore) >= minBias)
      {
         status.blocked          = false;
         status.postReleaseReady = true;
         status.blockReason      = "";
         status.upcomingText     = StringFormat("XAU NEWS 1L [%s]", status.biasLabel);
      }
      else if(hasPendingOrSpikeInWindow)
      {
         status.blocked     = true;
         status.blockReason = "XAU NEWS WAIT RELEASE/SPIKE [" + windowEventTitle + "]";
      }
      else
      {
         status.blocked     = true;
         status.blockReason = "XAU NEWS: Bias Fundamental Netral (Skip)";
      }
   }
}

void EvaluateFundamentalAtTime(const string baseCcy, const string quoteCcy, const datetime refTime,
                               int &biasScoreOut, int &inNewsWindowOut)
{
   biasScoreOut    = 0;
   inNewsWindowOut = 0;
   if((!InpEnableNewsFilter && !InpEnableFundBias) || MQLInfoInteger(MQL_TESTER) || g_calCacheCount <= 0)
      return;

   int beforeSec  = InpNewsMinutesBefore * 60;
   int afterSec   = InpNewsMinutesAfter * 60;
   int biasWinSec = InpNewsBiasHours * 3600;

   for(int i = 0; i < g_calCacheCount; i++)
   {
      bool isBase  = (g_calCache[i].currency == baseCcy);
      bool isQuote = (g_calCache[i].currency == quoteCcy);
      if(!isBase && !isQuote)
         continue;

      bool isHigh  = (g_calCache[i].importance == CALENDAR_IMPORTANCE_HIGH);
      bool isMed   = (g_calCache[i].importance == CALENDAR_IMPORTANCE_MODERATE);
      int  diffSec = (int)(g_calCache[i].eventTime - refTime);

      if(InpEnableNewsFilter && (isHigh || (InpBlockMediumNews && isMed)))
      {
         if(diffSec >= -afterSec && diffSec <= beforeSec)
            inNewsWindowOut = 1;
      }

      if(InpEnableFundBias && diffSec <= 0 && (-diffSec) <= biasWinSec && g_calCache[i].hasActual)
      {
         int ccyDir = 0;
         if(g_calCache[i].impactType == CALENDAR_IMPACT_POSITIVE)
            ccyDir = 1;
         else if(g_calCache[i].impactType == CALENDAR_IMPACT_NEGATIVE)
            ccyDir = -1;

         if(ccyDir != 0)
         {
            int weight    = isHigh ? 2 : 1;
            int pairDelta = isBase ? (ccyDir * weight) : (-ccyDir * weight);
            biasScoreOut += pairDelta;
         }
      }
   }
}

//+------------------------------------------------------------------+
//| Support & Resistance (SnR) Multi-Pivot Zone Engine               |
//+------------------------------------------------------------------+
void ComputeSupportResistance(const string sym, const double atr1,
                              const MqlRates &rates[], const int count, SnRInfo &snr)
{
   ResetSnR(snr);

   int pStr = InpSnRPivotStrength;
   if(count < pStr * 2 + 10 || atr1 <= 0.0)
      return;

   double zoneWidth = InpSnRZoneAtrWidth * atr1;
   double close1    = rates[1].close;
   double open1     = rates[1].open;
   double high1     = rates[1].high;
   double low1      = rates[1].low;
   double close2    = rates[2].close;
   double high2     = rates[2].high;
   double low2      = rates[2].low;

   // Collect confirmed fractal pivot highs and pivot lows (from bar[3]..bar[count-1-pStr])
   double pivHighs[];
   double pivLows[];
   int    nHighs = 0;
   int    nLows  = 0;

   int maxIdx = count - 1 - pStr;
   for(int i = 3; i <= maxIdx; i++)
   {
      bool isH = true;
      bool isL = true;
      for(int k = 1; k <= pStr; k++)
      {
         if(rates[i].high < rates[i - k].high || rates[i].high < rates[i + k].high)
            isH = false;
         if(rates[i].low > rates[i - k].low || rates[i].low > rates[i + k].low)
            isL = false;
         if(!isH && !isL)
            break;
      }
      if(isH)
      {
         ArrayResize(pivHighs, nHighs + 1);
         pivHighs[nHighs++] = rates[i].high;
      }
      if(isL)
      {
         ArrayResize(pivLows, nLows + 1);
         pivLows[nLows++] = rates[i].low;
      }
   }

   // Find nearest clustered Support (<= close1 + zoneWidth*0.5) and Resistance (>= close1 - zoneWidth*0.5)
   double bestSup     = 0.0;
   double bestRes     = 0.0;
   int    bestSupTch  = 0;
   int    bestResTch  = 0;
   double minSupDist  = 1e18;
   double minResDist  = 1e18;

   for(int i = 0; i < nLows; i++)
   {
      double lvl = pivLows[i];
      if(lvl <= close1 + zoneWidth * 0.4)
      {
         int touches = 0;
         for(int j = 0; j < nLows; j++)
            if(MathAbs(pivLows[j] - lvl) <= zoneWidth) touches++;
         for(int j = 0; j < nHighs; j++)
            if(MathAbs(pivHighs[j] - lvl) <= zoneWidth) touches++; // SBR/RBS flip zone

         double dist = MathAbs(close1 - lvl);
         if(dist < minSupDist)
         {
            minSupDist = dist;
            bestSup    = lvl;
            bestSupTch = touches;
         }
      }
   }

   for(int i = 0; i < nHighs; i++)
   {
      double lvl = pivHighs[i];
      if(lvl >= close1 - zoneWidth * 0.4)
      {
         int touches = 0;
         for(int j = 0; j < nHighs; j++)
            if(MathAbs(pivHighs[j] - lvl) <= zoneWidth) touches++;
         for(int j = 0; j < nLows; j++)
            if(MathAbs(pivLows[j] - lvl) <= zoneWidth) touches++;

         double dist = MathAbs(lvl - close1);
         if(dist < minResDist)
         {
            minResDist = dist;
            bestRes    = lvl;
            bestResTch = touches;
         }
      }
   }

   if(bestSup <= 0.0 && bestRes <= 0.0)
      return;

   snr.valid             = true;
   snr.supportLevel      = (bestSup > 0.0) ? NormalizePrice(sym, bestSup) : 0.0;
   snr.resistanceLevel   = (bestRes > 0.0) ? NormalizePrice(sym, bestRes) : 0.0;
   snr.supportTouches    = bestSupTch;
   snr.resistanceTouches = bestResTch;

   // 1. SnR Bounce Detection:
   //    BUY Bounce: Low[1] or Low[2] tested Support zone, and bar[1] closed bullish above Support
   if(snr.supportLevel > 0.0)
   {
      bool touchedSup = (MathAbs(low1 - snr.supportLevel) <= zoneWidth ||
                         MathAbs(low2 - snr.supportLevel) <= zoneWidth);
      if(touchedSup && close1 > open1 && close1 >= snr.supportLevel)
         snr.buyBounce = true;
   }

   //    SELL Bounce: High[1] or High[2] tested Resistance zone, and bar[1] closed bearish below Resistance
   if(snr.resistanceLevel > 0.0)
   {
      bool touchedRes = (MathAbs(high1 - snr.resistanceLevel) <= zoneWidth ||
                         MathAbs(high2 - snr.resistanceLevel) <= zoneWidth);
      if(touchedRes && close1 < open1 && close1 <= snr.resistanceLevel)
         snr.sellBounce = true;
   }

   // 2. SnR Breakout + Retest + Rejection Detection (v4.24 SNR_BREAK_RETEST):
   //    Requires: (a) confirmed prior breakout candle close within InpSnRBreakRetestMaxBars,
   //              (b) pullback retest into broken SnR zone without invalidation,
   //              (c) rejection wick or strong directional close on bar[1],
   //              (d) records structure invalidation & nearest opposing SnR wall for Min R:R check.
   double range1     = high1 - low1;
   double body1      = MathAbs(close1 - open1);
   double lowerWick1 = MathMin(open1, close1) - low1;
   double upperWick1 = high1 - MathMax(open1, close1);
   int    maxRetestB = MathMin(count - 2, MathMax(3, InpSnRBreakRetestMaxBars + 1));

   //    BUY Breakout / RBS Retest
   for(int i = 0; i < nHighs; i++)
   {
      double rLvl = pivHighs[i];
      bool bullReject = (range1 > 0.0 && close1 > open1 &&
                         (lowerWick1 >= MathMax(body1 * 0.35, range1 * 0.22) ||
                          (body1 >= range1 * 0.45 && upperWick1 <= body1 * 0.35)));
      bool retestTouch = (close2 > rLvl &&
                          low1 <= rLvl + zoneWidth * 0.65 &&
                          low1 >= rLvl - zoneWidth * 0.60 &&
                          close1 > rLvl + 0.04 * atr1 &&
                          (close1 - rLvl) <= 1.15 * atr1);

      bool priorBreakOK = false;
      if(retestTouch && bullReject)
      {
         for(int b = 2; b <= maxRetestB; b++)
         {
            if(rates[b].close < rLvl - zoneWidth * 0.80)
               break; // Collapsed deep back below broken resistance before this retest
            if(rates[b].close > rLvl + 0.08 * atr1 && rates[b + 1].close <= rLvl)
            {
               priorBreakOK = true;
               break;
            }
         }
      }

      bool rbsConfirmed = (retestTouch && bullReject && priorBreakOK);
      bool legacyBreak  = (!InpSnRBreakRequireRetest &&
                           ((close2 <= rLvl && close1 > rLvl + 0.08 * atr1 && (close1 - rLvl) <= 0.90 * atr1 && close1 > open1) ||
                            (close2 > rLvl && low1 <= rLvl + zoneWidth * 0.6 && low1 >= rLvl - zoneWidth * 0.5 && close1 > rLvl && close1 > open1)));

      if(rbsConfirmed || legacyBreak)
      {
         snr.buyBreakout       = true;
         snr.buyBreakRetest    = rbsConfirmed;
         snr.breakStructLevel  = NormalizePrice(sym, rLvl);
         snr.breakInvalidPrice = NormalizePrice(sym, MathMin(low1, rLvl));

         double nextResAbove = 1e18;
         for(int j = 0; j < nHighs; j++)
         {
            if(pivHighs[j] > close1 + 0.25 * atr1 && pivHighs[j] < nextResAbove)
               nextResAbove = pivHighs[j];
         }
         snr.nextOpposingSnR = (nextResAbove < 1e17) ? NormalizePrice(sym, nextResAbove) : 0.0;
         break;
      }
   }

   //    SELL Breakout / SBR Retest
   for(int i = 0; i < nLows; i++)
   {
      double sLvl = pivLows[i];
      bool bearReject = (range1 > 0.0 && close1 < open1 &&
                         (upperWick1 >= MathMax(body1 * 0.35, range1 * 0.22) ||
                          (body1 >= range1 * 0.45 && lowerWick1 <= body1 * 0.35)));
      bool retestTouch = (close2 < sLvl &&
                          high1 >= sLvl - zoneWidth * 0.65 &&
                          high1 <= sLvl + zoneWidth * 0.60 &&
                          close1 < sLvl - 0.04 * atr1 &&
                          (sLvl - close1) <= 1.15 * atr1);

      bool priorBreakOK = false;
      if(retestTouch && bearReject)
      {
         for(int b = 2; b <= maxRetestB; b++)
         {
            if(rates[b].close > sLvl + zoneWidth * 0.80)
               break; // Collapsed deep back above broken support before this retest
            if(rates[b].close < sLvl - 0.08 * atr1 && rates[b + 1].close >= sLvl)
            {
               priorBreakOK = true;
               break;
            }
         }
      }

      bool sbrConfirmed = (retestTouch && bearReject && priorBreakOK);
      bool legacyBreak  = (!InpSnRBreakRequireRetest &&
                           ((close2 >= sLvl && close1 < sLvl - 0.08 * atr1 && (sLvl - close1) <= 0.90 * atr1 && close1 < open1) ||
                            (close2 < sLvl && high1 >= sLvl - zoneWidth * 0.6 && high1 <= sLvl + zoneWidth * 0.5 && close1 < sLvl && close1 < open1)));

      if(sbrConfirmed || legacyBreak)
      {
         snr.sellBreakout      = true;
         snr.sellBreakRetest   = sbrConfirmed;
         if(!snr.buyBreakout)
         {
            snr.breakStructLevel  = NormalizePrice(sym, sLvl);
            snr.breakInvalidPrice = NormalizePrice(sym, MathMax(high1, sLvl));

            double nextSupBelow = 0.0;
            for(int j = 0; j < nLows; j++)
            {
               if(pivLows[j] < close1 - 0.25 * atr1 && pivLows[j] > nextSupBelow)
                  nextSupBelow = pivLows[j];
            }
            snr.nextOpposingSnR = (nextSupBelow > 0.0) ? NormalizePrice(sym, nextSupBelow) : 0.0;
         }
         break;
      }
   }

   if(snr.buyBounce)           snr.label = "SUP BOUNCE (BUY)";
   else if(snr.sellBounce)     snr.label = "RES BOUNCE (SELL)";
   else if(snr.buyBreakRetest) snr.label = "RBS RETEST (BUY)";
   else if(snr.sellBreakRetest)snr.label = "SBR RETEST (SELL)";
   else if(snr.buyBreakout)    snr.label = "RES BREAK/RBS (BUY)";
   else if(snr.sellBreakout)   snr.label = "SUP BREAK/SBR (SELL)";
   else                        snr.label = StringFormat("S(%d) / R(%d)", snr.supportTouches, snr.resistanceTouches);
}

void DrawActiveChartSnR(const SnRInfo &snr)
{
   if(!InpDrawSnROnChart || MQLInfoInteger(MQL_OPTIMIZATION))
      return;

   if(snr.valid && snr.supportLevel > 0.0)
   {
      if(ObjectFind(0, SNR_SUP_NAME) < 0)
         ObjectCreate(0, SNR_SUP_NAME, OBJ_HLINE, 0, 0, snr.supportLevel);
      ObjectSetDouble(0, SNR_SUP_NAME, OBJPROP_PRICE, snr.supportLevel);
      ObjectSetInteger(0, SNR_SUP_NAME, OBJPROP_COLOR, clrLimeGreen);
      ObjectSetInteger(0, SNR_SUP_NAME, OBJPROP_STYLE, STYLE_DASH);
      ObjectSetInteger(0, SNR_SUP_NAME, OBJPROP_WIDTH, 1);
      ObjectSetInteger(0, SNR_SUP_NAME, OBJPROP_BACK, true);
   }
   else
   {
      ObjectDelete(0, SNR_SUP_NAME);
   }

   if(snr.valid && snr.resistanceLevel > 0.0)
   {
      if(ObjectFind(0, SNR_RES_NAME) < 0)
         ObjectCreate(0, SNR_RES_NAME, OBJ_HLINE, 0, 0, snr.resistanceLevel);
      ObjectSetDouble(0, SNR_RES_NAME, OBJPROP_PRICE, snr.resistanceLevel);
      ObjectSetInteger(0, SNR_RES_NAME, OBJPROP_COLOR, clrCrimson);
      ObjectSetInteger(0, SNR_RES_NAME, OBJPROP_STYLE, STYLE_DASH);
      ObjectSetInteger(0, SNR_RES_NAME, OBJPROP_WIDTH, 1);
      ObjectSetInteger(0, SNR_RES_NAME, OBJPROP_BACK, true);
   }
   else
   {
      ObjectDelete(0, SNR_RES_NAME);
   }
}

//+------------------------------------------------------------------+
//| Auto-Fibonacci Swing Pivot & Golden Retracement Engine           |
//+------------------------------------------------------------------+
void ComputeAutoFibonacci(const string sym, const double atr1, const MqlRates &rates[],
                          const int count, FiboInfo &fibo)
{
   ResetFibo(fibo);

   int strength = InpFiboSwingStrength;
   if(count < strength * 2 + 5 || atr1 <= 0.0)
      return;

   int    pivHighIdx[];
   int    pivLowIdx[];
   double pivHighVal[];
   double pivLowVal[];
   int    nH = 0, nL = 0;

   int maxIdx = count - 1 - strength;
   for(int i = 1 + strength; i <= maxIdx; i++)
   {
      bool isPivotHigh = true;
      bool isPivotLow  = true;

      for(int k = 1; k <= strength; k++)
      {
         if(rates[i].high <= rates[i - k].high || rates[i].high < rates[i + k].high)
            isPivotHigh = false;
         if(rates[i].low >= rates[i - k].low || rates[i].low > rates[i + k].low)
            isPivotLow = false;
         if(!isPivotHigh && !isPivotLow)
            break;
      }

      if(isPivotHigh)
      {
         ArrayResize(pivHighIdx, nH + 1);
         ArrayResize(pivHighVal, nH + 1);
         pivHighIdx[nH] = i;
         pivHighVal[nH] = rates[i].high;
         nH++;
      }
      if(isPivotLow)
      {
         ArrayResize(pivLowIdx, nL + 1);
         ArrayResize(pivLowVal, nL + 1);
         pivLowIdx[nL] = i;
         pivLowVal[nL] = rates[i].low;
         nL++;
      }
   }

   // Pick the MOST RECENT valid impulse leg (high/low pair with leg >= InpFiboMinLegAtr * ATR) instead of global 80-bar min/max
   int    swHighIdx = -1;
   int    swLowIdx  = -1;
   double swHighVal = -1.0;
   double swLowVal  = 1e18;
   double minLeg    = InpFiboMinLegAtr * atr1;

   for(int a = 0; a < nH && swHighIdx < 0; a++)
   {
      for(int b = 0; b < nL; b++)
      {
         if(pivHighIdx[a] != pivLowIdx[b] && (pivHighVal[a] - pivLowVal[b]) >= minLeg)
         {
            swHighIdx = pivHighIdx[a];
            swHighVal = pivHighVal[a];
            swLowIdx  = pivLowIdx[b];
            swLowVal  = pivLowVal[b];
            break;
         }
      }
   }

   // Fallback to widest pivot range if no recent pair met minLeg
   if(swHighIdx < 0 || swLowIdx < 0)
   {
      for(int a = 0; a < nH; a++)
         if(pivHighVal[a] > swHighVal) { swHighVal = pivHighVal[a]; swHighIdx = pivHighIdx[a]; }
      for(int b = 0; b < nL; b++)
         if(pivLowVal[b] < swLowVal)   { swLowVal  = pivLowVal[b];  swLowIdx  = pivLowIdx[b];  }
   }

   if(swHighIdx < 0 || swLowIdx < 0)
   {
      for(int i = 1; i < count; i++)
      {
         if(rates[i].high > swHighVal) { swHighVal = rates[i].high; swHighIdx = i; }
         if(rates[i].low  < swLowVal)  { swLowVal  = rates[i].low;  swLowIdx  = i; }
      }
   }

   if(swHighIdx < 0 || swLowIdx < 0 || swHighIdx == swLowIdx)
      return;

   double legSize = swHighVal - swLowVal;
   if(legSize < InpFiboMinLegAtr * atr1)
   {
      fibo.label = "Range Kecil";
      return;
   }

   fibo.valid         = true;
   fibo.swingHigh     = swHighVal;
   fibo.swingLow      = swLowVal;
   fibo.swingHighTime = rates[swHighIdx].time;
   fibo.swingLowTime  = rates[swLowIdx].time;
   fibo.isBullImpulse = (swLowIdx > swHighIdx);

   if(fibo.isBullImpulse)
   {
      fibo.fib382 = NormalizePrice(sym, swHighVal - 0.382 * legSize);
      fibo.fib500 = NormalizePrice(sym, swHighVal - 0.500 * legSize);
      fibo.fib618 = NormalizePrice(sym, swHighVal - 0.618 * legSize);

      double deepLow    = MathMin(rates[1].low, rates[2].low);
      fibo.retraceRatio = (swHighVal - deepLow) / legSize;

      bool closeHeldAboveDeep = (rates[1].close >= swHighVal - 0.786 * legSize);
      fibo.inGoldenZone = (fibo.retraceRatio >= InpFiboGoldenMin && fibo.retraceRatio <= InpFiboGoldenMax && closeHeldAboveDeep);
      fibo.inValidZone  = (fibo.retraceRatio >= 0.236 && fibo.retraceRatio <= 0.786 && closeHeldAboveDeep);
   }
   else
   {
      fibo.fib382 = NormalizePrice(sym, swLowVal + 0.382 * legSize);
      fibo.fib500 = NormalizePrice(sym, swLowVal + 0.500 * legSize);
      fibo.fib618 = NormalizePrice(sym, swLowVal + 0.618 * legSize);

      double deepHigh   = MathMax(rates[1].high, rates[2].high);
      fibo.retraceRatio = (deepHigh - swLowVal) / legSize;

      bool closeHeldBelowDeep = (rates[1].close <= swLowVal + 0.786 * legSize);
      fibo.inGoldenZone = (fibo.retraceRatio >= InpFiboGoldenMin && fibo.retraceRatio <= InpFiboGoldenMax && closeHeldBelowDeep);
      fibo.inValidZone  = (fibo.retraceRatio >= 0.236 && fibo.retraceRatio <= 0.786 && closeHeldBelowDeep);
   }

   double pct = fibo.retraceRatio * 100.0;
   string dir = fibo.isBullImpulse ? "UP" : "DN";
   if(fibo.inGoldenZone)
      fibo.label = StringFormat("%s %.1f%% [GOLDEN]", dir, pct);
   else if(fibo.inValidZone)
      fibo.label = StringFormat("%s %.1f%% [ZONE]", dir, pct);
   else
      fibo.label = StringFormat("%s %.1f%%", dir, pct);
}

void DrawActiveChartFibonacci(const FiboInfo &fibo)
{
   if(!InpDrawFiboOnChart || MQLInfoInteger(MQL_OPTIMIZATION))
      return;

   if(!fibo.valid)
   {
      ObjectDelete(0, FIBO_OBJ_NAME);
      return;
   }

   datetime t1 = fibo.isBullImpulse ? fibo.swingLowTime  : fibo.swingHighTime;
   double   p1 = fibo.isBullImpulse ? fibo.swingLow      : fibo.swingHigh;
   datetime t2 = fibo.isBullImpulse ? fibo.swingHighTime : fibo.swingLowTime;
   double   p2 = fibo.isBullImpulse ? fibo.swingHigh     : fibo.swingLow;

   if(ObjectFind(0, FIBO_OBJ_NAME) < 0)
   {
      if(!ObjectCreate(0, FIBO_OBJ_NAME, OBJ_FIBO, 0, t1, p1, t2, p2))
         return;
   }
   else
   {
      ObjectMove(0, FIBO_OBJ_NAME, 0, t1, p1);
      ObjectMove(0, FIBO_OBJ_NAME, 1, t2, p2);
   }

   ObjectSetInteger(0, FIBO_OBJ_NAME, OBJPROP_COLOR, fibo.isBullImpulse ? clrDodgerBlue : clrTomato);
   ObjectSetInteger(0, FIBO_OBJ_NAME, OBJPROP_STYLE, STYLE_DOT);
   ObjectSetInteger(0, FIBO_OBJ_NAME, OBJPROP_WIDTH, 1);
   ObjectSetInteger(0, FIBO_OBJ_NAME, OBJPROP_RAY_RIGHT, true);
   ObjectSetInteger(0, FIBO_OBJ_NAME, OBJPROP_SELECTABLE, false);
   ObjectSetInteger(0, FIBO_OBJ_NAME, OBJPROP_BACK, true);

   double levels[7] = {0.0, 0.236, 0.382, 0.500, 0.618, 0.786, 1.0};
   string names[7]  = {
      "0.0% (%$)",
      "23.6% (%$)",
      "38.2% [Golden] (%$)",
      "50.0% [Golden] (%$)",
      "61.8% [Golden] (%$)",
      "78.6% (%$)",
      "100.0% (%$)"
   };
   color colors[7]  = {clrSilver, clrGray, clrGold, clrOrange, clrGold, clrGray, clrSilver};

   ObjectSetInteger(0, FIBO_OBJ_NAME, OBJPROP_LEVELS, 7);
   for(int i = 0; i < 7; i++)
   {
      ObjectSetDouble(0, FIBO_OBJ_NAME, OBJPROP_LEVELVALUE, i, levels[i]);
      ObjectSetString(0, FIBO_OBJ_NAME, OBJPROP_LEVELTEXT, i, names[i]);
      ObjectSetInteger(0, FIBO_OBJ_NAME, OBJPROP_LEVELCOLOR, i, colors[i]);
      ObjectSetInteger(0, FIBO_OBJ_NAME, OBJPROP_LEVELSTYLE, i, (i >= 2 && i <= 4) ? STYLE_SOLID : STYLE_DOT);
      ObjectSetInteger(0, FIBO_OBJ_NAME, OBJPROP_LEVELWIDTH, i, (i == 4) ? 2 : 1);
   }
}

//+------------------------------------------------------------------+
//| Check Indicator Readiness for a Pair                             |
//+------------------------------------------------------------------+
bool ArePairIndicatorsReady(const PairContext &ctx)
{
   ENUM_TIMEFRAMES effTF = ctx.entryTF;
   int needHtf = InpH1SlowEMA + 10;
   int needM15 = InpEntrySlowEMA + 20;
   int needLtf = MathMax(InpEntrySlowEMA + 20, MathMax(InpFiboLookbackBars, InpSnRLookbackBars) + 15);

   if(Bars(ctx.symbol, InpXauMacroTF) < needHtf)
   {
      MqlRates reqH4[];
      CopyRates(ctx.symbol, InpXauMacroTF, 0, needHtf + 20, reqH4);
      // H4 history is optional fallback if broker has limited history; do not hard-block forever unless H1/LTF missing
   }
   if(Bars(ctx.symbol, InpTrendTF) < needHtf)
   {
      MqlRates reqHtf[];
      CopyRates(ctx.symbol, InpTrendTF, 0, needHtf + 20, reqHtf);
      return false;
   }
   if(Bars(ctx.symbol, InpEntryTF) < needM15)
   {
      MqlRates reqM15[];
      CopyRates(ctx.symbol, InpEntryTF, 0, needM15 + 20, reqM15);
      return false;
   }
   if(Bars(ctx.symbol, effTF) < needLtf)
   {
      MqlRates reqLtf[];
      CopyRates(ctx.symbol, effTF, 0, needLtf + 20, reqLtf);
      return false;
   }

   if(BarsCalculated(ctx.hH1Fast) < 10 || BarsCalculated(ctx.hH1Slow) < 10 ||
      BarsCalculated(ctx.hH1ATR) < 10 ||
      BarsCalculated(ctx.hM15Fast) < 10 || BarsCalculated(ctx.hM15Slow) < 10 ||
      BarsCalculated(ctx.hM15ATR) < 55 ||
      BarsCalculated(ctx.hEntryFast) < 10 || BarsCalculated(ctx.hEntrySlow) < 10 ||
      BarsCalculated(ctx.hFastMomEMA) < 10 || BarsCalculated(ctx.hBB) < 10 ||
      BarsCalculated(ctx.hRSI) < 10 || BarsCalculated(ctx.hADX) < 10 ||
      BarsCalculated(ctx.hATR) < 55 || BarsCalculated(ctx.hMACD) < 10)
      return false;

   return true;
}

//+------------------------------------------------------------------+
//| Compute Asian Session Range (00:00 - 07:00 Server Time)          |
//+------------------------------------------------------------------+
bool ComputeAsianSessionRange(PairContext &ctx, const double atrM15, double &asianHigh, double &asianLow)
{
   asianHigh = 0.0;
   asianLow  = 0.0;
   if(!InpEnableMethodSessionORB)
      return false;

   datetime now = TimeCurrent();
   MqlDateTime dt;
   TimeToStruct(now, dt);
   // Only evaluate Asian Range Sweep/Breakout during London & NY sessions (07:00 - 19:00 server), allow Crypto 24/7 on Weekend
   if(dt.hour < 7 || dt.hour >= 19 || (!IsCrypto247Symbol(ctx.symbol) && (dt.day_of_week == 0 || dt.day_of_week == 6)))
      return false;

   datetime dayStart = GetDayStart(now);
   if(ctx.asianCacheDay == dayStart)
   {
      if(!ctx.asianCacheValid)
         return false;
      double cachedRng = ctx.asianCacheHigh - ctx.asianCacheLow;
      if(atrM15 > 0.0 && (cachedRng < 0.8 * atrM15 || cachedRng > 10.0 * atrM15))
         return false;
      asianHigh = ctx.asianCacheHigh;
      asianLow  = ctx.asianCacheLow;
      return true;
   }

   datetime asianEnd = dayStart + (7 * 3600) - 1;
   MqlRates asianRates[];
   int cnt = CopyRates(ctx.symbol, PERIOD_M15, dayStart, asianEnd, asianRates);
   ctx.asianCacheDay   = dayStart;
   ctx.asianCacheValid = false;
   if(cnt < 8)
      return false;

   double hi = asianRates[0].high;
   double lo = asianRates[0].low;
   for(int i = 1; i < cnt; i++)
   {
      if(asianRates[i].high > hi) hi = asianRates[i].high;
      if(asianRates[i].low  < lo) lo = asianRates[i].low;
   }

   double rng = hi - lo;
   if(rng <= 0.0)
      return false;

   ctx.asianCacheHigh  = hi;
   ctx.asianCacheLow   = lo;
   ctx.asianCacheValid = true;

   if(atrM15 > 0.0 && (rng < 0.8 * atrM15 || rng > 10.0 * atrM15))
      return false;

   asianHigh = hi;
   asianLow  = lo;
   return true;
}

//+------------------------------------------------------------------+
//| Effective Required Score (Graduated Mode Santai + Self-Learning) |
//+------------------------------------------------------------------+
int GetPairRequiredScore(const PairContext &ctx)
{
   int baseReq = InpMinConfluenceScore;
   if(g_dailyStats.minTargetReached)
   {
      bool midReached = (InpDailyMidProfitTarget > 0.0 &&
                         (g_dailyStats.totalPLToday >= InpDailyMidProfitTarget ||
                          g_dailyStats.peakPLToday  >= InpDailyMidProfitTarget));
      baseReq = midReached ? MathMax(InpMinConfluenceScore, 80)
                           : MathMax(InpMinConfluenceScore, InpMinConfluenceScore + 2);
   }
   return InpEnableSelfLearning ? MathMax(ctx.learn.adaptiveMinScore, baseReq) : baseReq;
}

//+------------------------------------------------------------------+
//| v4.25 Experimental Module 1: Liquidity Sweep + MSS + Retest      |
//+------------------------------------------------------------------+
bool DetectLiqSweepMSS(const MqlRates &rates[], const int count, const int b1,
                       const double atr1, const bool wantBuy, double &invalidPriceOut)
{
   invalidPriceOut = 0.0;
   if(atr1 <= 0.0 || count < b1 + 25)
      return false;

   double o1 = rates[b1].open, h1 = rates[b1].high, l1 = rates[b1].low, c1 = rates[b1].close;
   double r1 = h1 - l1;
   double bd1 = MathAbs(c1 - o1);
   if(r1 <= 0.0 || r1 > 2.60 * atr1)
      return false;

   double lowerW1 = MathMin(o1, c1) - l1;
   double upperW1 = h1 - MathMax(o1, c1);

   int maxSweepK = MathMin(count - 14, b1 + 10);
   for(int k = b1 + 2; k <= maxSweepK; k++)
   {
      if(wantBuy)
      {
         double priorLow = rates[k + 1].low;
         for(int j = k + 2; j <= k + 12; j++)
            if(rates[j].low < priorLow) priorLow = rates[j].low;

         if(rates[k].low >= priorLow - 0.05 * atr1)
            continue; // No liquidity sweep below prior swing low

         double sweepLow = rates[k].low;
         double mssHigh  = rates[k].high;
         for(int j = k + 1; j <= k + 4; j++)
            if(rates[j].high > mssHigh) mssHigh = rates[j].high;

         // Look for bullish displacement candle closing cleanly above internal swing high (MSS)
         int dispIdx = -1;
         for(int d = k - 1; d >= b1 + 1; d--)
         {
            if(rates[d].low < sweepLow)
               break; // Sweep invalidated
            double dRange = rates[d].high - rates[d].low;
            double dBody  = rates[d].close - rates[d].open;
            if(rates[d].close > mssHigh + 0.08 * atr1 &&
               dRange > 0.0 && dBody >= 0.65 * atr1 && dBody >= dRange * 0.55)
            {
               dispIdx = d;
               break;
            }
         }
         if(dispIdx < 0)
            continue;

         // Retest / pullback into MSS zone on b1 + bullish confirmation without breaking sweepLow
         bool retestOK = (l1 <= mssHigh + 0.50 * atr1 && l1 > sweepLow &&
                          c1 > o1 && c1 > mssHigh - 0.10 * atr1 &&
                          (lowerW1 >= MathMax(bd1 * 0.30, r1 * 0.20) || bd1 >= r1 * 0.45));
         if(retestOK)
         {
            invalidPriceOut = sweepLow;
            return true;
         }
      }
      else
      {
         double priorHigh = rates[k + 1].high;
         for(int j = k + 2; j <= k + 12; j++)
            if(rates[j].high > priorHigh) priorHigh = rates[j].high;

         if(rates[k].high <= priorHigh + 0.05 * atr1)
            continue; // No liquidity sweep above prior swing high

         double sweepHigh = rates[k].high;
         double mssLow    = rates[k].low;
         for(int j = k + 1; j <= k + 4; j++)
            if(rates[j].low < mssLow) mssLow = rates[j].low;

         // Look for bearish displacement candle closing cleanly below internal swing low (MSS)
         int dispIdx = -1;
         for(int d = k - 1; d >= b1 + 1; d--)
         {
            if(rates[d].high > sweepHigh)
               break; // Sweep invalidated
            double dRange = rates[d].high - rates[d].low;
            double dBody  = rates[d].open - rates[d].close;
            if(rates[d].close < mssLow - 0.08 * atr1 &&
               dRange > 0.0 && dBody >= 0.65 * atr1 && dBody >= dRange * 0.55)
            {
               dispIdx = d;
               break;
            }
         }
         if(dispIdx < 0)
            continue;

         bool retestOK = (h1 >= mssLow - 0.50 * atr1 && h1 < sweepHigh &&
                          c1 < o1 && c1 < mssLow + 0.10 * atr1 &&
                          (upperW1 >= MathMax(bd1 * 0.30, r1 * 0.20) || bd1 >= r1 * 0.45));
         if(retestOK)
         {
            invalidPriceOut = sweepHigh;
            return true;
         }
      }
   }
   return false;
}

//+------------------------------------------------------------------+
//| v4.25 Experimental Module 2: HTF Trend + Displacement + FVG      |
//+------------------------------------------------------------------+
bool DetectFvgMtfRetest(const MqlRates &rates[], const int count, const int b1,
                        const double atr1, const bool wantBuy, double &invalidPriceOut)
{
   invalidPriceOut = 0.0;
   if(atr1 <= 0.0 || count < b1 + 15)
      return false;

   double o1 = rates[b1].open, h1 = rates[b1].high, l1 = rates[b1].low, c1 = rates[b1].close;
   if((h1 - l1) <= 0.0 || (h1 - l1) > 2.50 * atr1)
      return false;

   int maxD = MathMin(count - 3, b1 + 11);
   for(int d = b1 + 2; d <= maxD; d++)
   {
      if(wantBuy)
      {
         double fvgLow  = rates[d + 1].high;
         double fvgHigh = rates[d - 1].low;
         double gapSize = fvgHigh - fvgLow;
         double dBody   = rates[d].close - rates[d].open;
         if(gapSize < 0.25 * atr1 || dBody < 0.70 * atr1)
            continue;

         // Ensure FVG was never broken by a close below fvgLow before b1
         bool intact = true;
         for(int m = d - 2; m >= b1 + 1; m--)
         {
            if(rates[m].close < fvgLow) { intact = false; break; }
         }
         if(!intact)
            continue;

         // Retracement into FVG + bullish rejection close on b1
         if(l1 <= fvgHigh && l1 >= fvgLow - 0.20 * atr1 &&
            c1 > o1 && c1 >= fvgLow + gapSize * 0.40)
         {
            invalidPriceOut = MathMin(fvgLow, l1);
            return true;
         }
      }
      else
      {
         double fvgHigh = rates[d + 1].low;
         double fvgLow  = rates[d - 1].high;
         double gapSize = fvgHigh - fvgLow;
         double dBody   = rates[d].open - rates[d].close;
         if(gapSize < 0.25 * atr1 || dBody < 0.70 * atr1)
            continue;

         bool intact = true;
         for(int m = d - 2; m >= b1 + 1; m--)
         {
            if(rates[m].close > fvgHigh) { intact = false; break; }
         }
         if(!intact)
            continue;

         if(h1 >= fvgLow && h1 <= fvgHigh + 0.20 * atr1 &&
            c1 < o1 && c1 <= fvgHigh - gapSize * 0.40)
         {
            invalidPriceOut = MathMax(fvgHigh, h1);
            return true;
         }
      }
   }
   return false;
}

//+------------------------------------------------------------------+
//| v4.25 Experimental Module 3: EMA 50/200 Trend + Pullback Struct  |
//+------------------------------------------------------------------+
bool DetectTrendPullback(const MqlRates &rates[], const int b1, const double atr1,
                         const double emaFast1, const double emaSlow1, const double emaSlow2,
                         const bool htfTrendAligned, const bool wantBuy, double &invalidPriceOut)
{
   invalidPriceOut = 0.0;
   if(!htfTrendAligned || atr1 <= 0.0)
      return false;

   int    b2 = b1 + 1;
   double o1 = rates[b1].open, h1 = rates[b1].high, l1 = rates[b1].low, c1 = rates[b1].close;
   double r1 = h1 - l1;
   if(r1 <= 0.0 || r1 > 2.30 * atr1)
      return false;

   if(wantBuy)
   {
      if(!(emaFast1 > emaSlow1 && emaSlow1 >= emaSlow2))
         return false;
      bool pullbackZone = (l1 <= emaFast1 + 0.20 * atr1 && l1 >= emaSlow1 - 0.45 * atr1);
      bool structConfirm = (c1 > o1 && c1 > emaFast1 && c1 > rates[b2].high && (c1 - emaFast1) <= 0.90 * atr1);
      if(pullbackZone && structConfirm)
      {
         invalidPriceOut = MathMin(l1, rates[b2].low);
         return true;
      }
   }
   else
   {
      if(!(emaFast1 < emaSlow1 && emaSlow1 <= emaSlow2))
         return false;
      bool pullbackZone = (h1 >= emaFast1 - 0.20 * atr1 && h1 <= emaSlow1 + 0.45 * atr1);
      bool structConfirm = (c1 < o1 && c1 < emaFast1 && c1 < rates[b2].low && (emaFast1 - c1) <= 0.90 * atr1);
      if(pullbackZone && structConfirm)
      {
         invalidPriceOut = MathMax(h1, rates[b2].high);
         return true;
      }
   }
   return false;
}

//+------------------------------------------------------------------+
//| Multi-Timeframe (H4+H1+M15+M5/M1) & 9-Method Confluence Engine   |
//+------------------------------------------------------------------+
bool EvaluatePairConfluence(PairContext &ctx, const bool useLiveIntrabar = false)
{
   ENUM_TIMEFRAMES effTF = ctx.entryTF;
   bool isFastMtf = (IsFastMtfSymbol(ctx.symbol) && effTF != InpEntryTF);

   SignalEvaluation eval;
   eval.buyScore            = 0;
   eval.sellScore           = 0;
   eval.buyMethodCount      = 0;
   eval.sellMethodCount     = 0;
   eval.buyMethodValid      = false;
   eval.expInvalidPriceBuy  = 0.0;
   eval.expInvalidPriceSell = 0.0;
   eval.sellMethodValid = false;
   eval.buyMethodName   = "-";
   eval.sellMethodName  = "-";
   eval.volatilityOK    = true;
   eval.htfTrend        = "NEUTRAL";
   eval.ltfStructure    = "NEUTRAL";
   eval.mtfSummary      = "WAIT";
   eval.mtfBullCount    = 0;
   eval.mtfBearCount    = 0;
   eval.scanTfLabel     = TimeframeShortName(effTF);
   eval.atrPips         = 0.0;
   eval.m15AtrPips      = 0.0;
   eval.atrRatio        = 1.0;
   eval.rsiVal          = 0.0;
   eval.adxVal          = 0.0;
   eval.spreadPips      = 0.0;
   eval.statusNote      = "Menganalisis...";
   ResetSnR(eval.snr);
   ResetFibo(eval.fibo);
   ResetNews(eval.news);

   MqlTick tick;
   if(SymbolInfoTick(ctx.symbol, tick) && tick.ask > 0.0 && tick.bid > 0.0 && tick.ask >= tick.bid)
      eval.spreadPips = PriceToPips(ctx.symbol, tick.ask - tick.bid);

   EvaluatePairFundamentalNews(ctx.baseCcy, ctx.quoteCcy, eval.news);

   if(!ArePairIndicatorsReady(ctx))
   {
      eval.statusNote = "Menunggu data historis...";
      ctx.eval = eval;
      return false;
   }

   int barsNeeded = MathMax(InpFiboLookbackBars, InpSnRLookbackBars) + 10;

   MqlRates h4Rates[];
   MqlRates htfRates[];
   MqlRates m15Rates[];
   MqlRates ltfRates[];
   double   h4Fast[], h4Slow[], h4Atr[];
   double   h1Fast[], h1Slow[], h1Atr[];
   double   m15Fast[], m15Slow[], m15Atr[];
   double   ltfFast[], ltfSlow[], ema9[];
   double   bbUpper[], bbMiddle[], bbLower[];
   double   rsi[], adx[], plusDI[], minusDI[], atr[];
   double   macdMain[], macdSig[];

   ArraySetAsSeries(h4Rates, true);
   ArraySetAsSeries(htfRates, true);
   ArraySetAsSeries(m15Rates, true);
   ArraySetAsSeries(ltfRates, true);
   ArraySetAsSeries(h4Fast, true);
   ArraySetAsSeries(h4Slow, true);
   ArraySetAsSeries(h4Atr, true);
   ArraySetAsSeries(h1Fast, true);
   ArraySetAsSeries(h1Slow, true);
   ArraySetAsSeries(h1Atr, true);
   ArraySetAsSeries(m15Fast, true);
   ArraySetAsSeries(m15Slow, true);
   ArraySetAsSeries(m15Atr, true);
   ArraySetAsSeries(ltfFast, true);
   ArraySetAsSeries(ltfSlow, true);
   ArraySetAsSeries(ema9, true);
   ArraySetAsSeries(bbUpper, true);
   ArraySetAsSeries(bbMiddle, true);
   ArraySetAsSeries(bbLower, true);
   ArraySetAsSeries(rsi, true);
   ArraySetAsSeries(adx, true);
   ArraySetAsSeries(plusDI, true);
   ArraySetAsSeries(minusDI, true);
   ArraySetAsSeries(atr, true);
   ArraySetAsSeries(macdMain, true);
   ArraySetAsSeries(macdSig, true);

   if(CopyRates(ctx.symbol, InpTrendTF, 0, 5, htfRates) < 5)              return false;
   if(CopyRates(ctx.symbol, InpEntryTF, 0, 5, m15Rates) < 5)              return false;
   if(CopyRates(ctx.symbol, effTF, 0, barsNeeded, ltfRates) < barsNeeded) return false;
   if(CopyBuffer(ctx.hH1Fast, 0, 0, 5, h1Fast) < 5)                       return false;
   if(CopyBuffer(ctx.hH1Slow, 0, 0, 5, h1Slow) < 5)                       return false;
   if(CopyBuffer(ctx.hH1ATR, 0, 0, 3, h1Atr) < 3)                         return false;
   if(CopyBuffer(ctx.hM15Fast, 0, 0, 5, m15Fast) < 5)                     return false;
   if(CopyBuffer(ctx.hM15Slow, 0, 0, 5, m15Slow) < 5)                     return false;
   if(CopyBuffer(ctx.hM15ATR, 0, 0, 3, m15Atr) < 3)                       return false;
   if(CopyBuffer(ctx.hEntryFast, 0, 0, 5, ltfFast) < 5)                   return false;
   if(CopyBuffer(ctx.hEntrySlow, 0, 0, 5, ltfSlow) < 5)                   return false;
   if(CopyBuffer(ctx.hFastMomEMA, 0, 0, 5, ema9) < 5)                     return false;
   if(CopyBuffer(ctx.hBB, 0, 0, 4, bbMiddle) < 4)                         return false;
   if(CopyBuffer(ctx.hBB, 1, 0, 4, bbUpper) < 4)                          return false;
   if(CopyBuffer(ctx.hBB, 2, 0, 4, bbLower) < 4)                          return false;
   if(CopyBuffer(ctx.hRSI, 0, 0, 4, rsi) < 4)                             return false;
   if(CopyBuffer(ctx.hADX, 0, 0, 4, adx) < 4)                             return false;
   if(CopyBuffer(ctx.hADX, 1, 0, 4, plusDI) < 4)                          return false;
   if(CopyBuffer(ctx.hADX, 2, 0, 4, minusDI) < 4)                         return false;
   if(CopyBuffer(ctx.hATR, 0, 0, 52, atr) < 52)                           return false;
   if(CopyBuffer(ctx.hMACD, 0, 0, 4, macdMain) < 4)                       return false;
   if(CopyBuffer(ctx.hMACD, 1, 0, 4, macdSig) < 4)                        return false;

   bool hasH4 = (CopyRates(ctx.symbol, InpXauMacroTF, 0, 5, h4Rates) >= 5 &&
                 CopyBuffer(ctx.hH4Fast, 0, 0, 5, h4Fast) >= 5 &&
                 CopyBuffer(ctx.hH4Slow, 0, 0, 5, h4Slow) >= 5);
   bool hasH4Atr = (hasH4 && CopyBuffer(ctx.hH4ATR, 0, 0, 3, h4Atr) >= 3 && h4Atr[1] > 0.0);

   double atr1   = atr[1];
   if(atr1 <= 0.0)
      return false;
   double m15Atr1 = (m15Atr[1] > 0.0) ? m15Atr[1] : atr1;
   double h1Atr1  = (h1Atr[1]  > 0.0) ? h1Atr[1]  : (m15Atr1 * 2.0);
   double h4Atr1  = hasH4Atr          ? h4Atr[1]  : (h1Atr1  * 2.0);

   double atrSum = 0.0;
   for(int i = 1; i <= 50; i++)
      atrSum += atr[i];
   double avgAtr50 = atrSum / 50.0;

   bool useBar0 = (useLiveIntrabar && (ltfRates[0].high - ltfRates[0].low) >= 0.35 * atr1);
   int  b1      = useBar0 ? 0 : 1;
   int  b2      = b1 + 1;

   eval.atrPips    = PriceToPips(ctx.symbol, atr1);
   eval.m15AtrPips = PriceToPips(ctx.symbol, m15Atr1);
   eval.atrRatio   = (avgAtr50 > 0.0) ? (atr1 / avgAtr50) : 1.0;
   eval.rsiVal     = (useLiveIntrabar && rsi[0] > 0.0) ? rsi[0] : rsi[1];
   eval.adxVal     = (useLiveIntrabar && adx[0] > 0.0) ? adx[0] : adx[1];

   if(InpUseRelativeATR)
   {
      double minAtrRat = IsBtcWeekendTurboActive(ctx.symbol) ? MathMin(InpMinAtrRatio, 0.42) : InpMinAtrRatio;
      eval.volatilityOK = (eval.atrRatio >= minAtrRat && eval.atrRatio <= InpMaxAtrRatio);
   }

   // Compute Auto-Fibonacci & Support/Resistance (SnR) on Effective Entry TF
   ComputeAutoFibonacci(ctx.symbol, atr1, ltfRates, InpFiboLookbackBars + 5, eval.fibo);
   ComputeSupportResistance(ctx.symbol, atr1, ltfRates, InpSnRLookbackBars + 5, eval.snr);

   double o1 = ltfRates[b1].open;
   double h1 = ltfRates[b1].high;
   double l1 = ltfRates[b1].low;
   double c1 = ltfRates[b1].close;
   double o2 = ltfRates[b2].open;
   double h2 = ltfRates[b2].high;
   double l2 = ltfRates[b2].low;
   double c2 = ltfRates[b2].close;

   double range1     = h1 - l1;
   double body1      = MathAbs(c1 - o1);
   double body2      = MathAbs(c2 - o2);
   double lowerWick1 = MathMin(o1, c1) - l1;
   double upperWick1 = h1 - MathMax(o1, c1);

   eval.emaDistAtr   = (atr1 > 0.0) ? (MathAbs(c1 - ltfFast[b1]) / atr1) : 0.0;
   double oppWick1   = (c1 >= o1) ? upperWick1 : lowerWick1;
   eval.wickRatio    = (body1 > 1e-9) ? MathMin(4.0, oppWick1 / body1) : ((range1 > 1e-9) ? (oppWick1 / range1) : 0.0);

   double hist1 = macdMain[b1] - macdSig[b1];
   double hist2 = macdMain[b2] - macdSig[b2];

   //=================================================================
   // Evaluate 4-Timeframe Multi-Timeframe (MTF) Context
   // H4 (Macro, native H4 ATR) + H1 (Trend, native H1 ATR) + M15 + M5
   //=================================================================
   bool h4Bull = (hasH4 && h4Fast[1] > h4Slow[1] && h4Rates[1].close >= h4Fast[1] - 0.35 * h4Atr1);
   bool h4Bear = (hasH4 && h4Fast[1] < h4Slow[1] && h4Rates[1].close <= h4Fast[1] + 0.35 * h4Atr1);

   bool htfBull = (h1Fast[1] > h1Slow[1] && htfRates[1].close >= h1Fast[1] - 0.30 * h1Atr1);
   bool htfBear = (h1Fast[1] < h1Slow[1] && htfRates[1].close <= h1Fast[1] + 0.30 * h1Atr1);
   if(htfBull)      eval.htfTrend = "BULL";
   else if(htfBear) eval.htfTrend = "BEAR";

   bool m15Bull = (m15Fast[1] > m15Slow[1]);
   bool m15Bear = (m15Fast[1] < m15Slow[1]);

   bool ltfBull = (ltfFast[b1] > ltfSlow[b1]);
   bool ltfBear = (ltfFast[b1] < ltfSlow[b1]);
   if(ltfBull)      eval.ltfStructure = "BULL";
   else if(ltfBear) eval.ltfStructure = "BEAR";

   int bullCnt = (h4Bull ? 1 : 0) + (htfBull ? 1 : 0) + (m15Bull ? 1 : 0) + (isFastMtf ? (ltfBull ? 1 : 0) : 0);
   int bearCnt = (h4Bear ? 1 : 0) + (htfBear ? 1 : 0) + (m15Bear ? 1 : 0) + (isFastMtf ? (ltfBear ? 1 : 0) : 0);
   int totalTFs = isFastMtf ? 4 : 3;
   eval.mtfBullCount = bullCnt;
   eval.mtfBearCount = bearCnt;

   string sH4  = h4Bull  ? "B" : (h4Bear  ? "S" : "N");
   string sH1  = htfBull ? "B" : (htfBear ? "S" : "N");
   string sM15 = m15Bull ? "B" : (m15Bear ? "S" : "N");
   string sLtf = ltfBull ? "B" : (ltfBear ? "S" : "N");
   if(isFastMtf)
      eval.mtfSummary = StringFormat("H4:%s H1:%s M15:%s %s:%s (%d/%d)",
                                     sH4, sH1, sM15, eval.scanTfLabel, sLtf, MathMax(bullCnt, bearCnt), totalTFs);
   else
      eval.mtfSummary = StringFormat("H4:%s H1:%s M15:%s (%d/%d)",
                                     sH4, sH1, sM15, MathMax(bullCnt, bearCnt), totalTFs);

   bool buyPullback =
      (l1 <= ltfFast[b1] + 0.45 * atr1 || l2 <= ltfFast[b2] + 0.45 * atr1) &&
      (c1 > o1 && c1 > ltfFast[b1]) &&
      ((c1 - ltfFast[b1]) <= 1.35 * atr1);

   bool sellPullback =
      (h1 >= ltfFast[b1] - 0.45 * atr1 || h2 >= ltfFast[b2] - 0.45 * atr1) &&
      (c1 < o1 && c1 < ltfFast[b1]) &&
      ((ltfFast[b1] - c1) <= 1.35 * atr1);

   //=================================================================
   // Evaluate the 9 Safe Trading Methods & Pin-Bar Aware Safety Guards
   // 1: Trend+Fibo | 2: SnR Bounce | 3: SnR Break | 4: Fibo+SnR Safe
   // 5: SMC LiqSweep | 6: EMA9/21 Mom | 7: BB Reversal | 8: Engulf PA
   // 9: Asian Range Sweep / London-NY Session Breakout (SESSION_ORB)
   //=================================================================
   bool blockedByResWall   = (eval.snr.valid && eval.snr.resistanceLevel > c1 && (eval.snr.resistanceLevel - c1) < 0.35 * atr1);
   bool blockedBySupFloor  = (eval.snr.valid && eval.snr.supportLevel > 0.0 && c1 > eval.snr.supportLevel && (c1 - eval.snr.supportLevel) < 0.35 * atr1);

   double maxEmaRatio      = InpEnableSelfLearning ? ctx.learn.maxEmaDistAtr   : 1.25;
   double maxBuyRsiLimit   = InpEnableSelfLearning ? ctx.learn.maxBuyRSI       : 65.0;
   double minSellRsiLimit  = InpEnableSelfLearning ? ctx.learn.minSellRSI      : 35.0;
   double maxWickRatio     = InpEnableSelfLearning ? ctx.learn.maxOpposingWick : 0.90;

   // Pin-Bar / Rejection candles at key zones are valid even when body < 28% of range
   bool candleSafe         = (range1 > 0.0 && range1 <= 2.30 * atr1 && body1 >= range1 * 0.25);
   bool pinBullSafe        = (range1 > 0.0 && range1 <= 2.60 * atr1 && lowerWick1 >= range1 * 0.50 && upperWick1 <= range1 * 0.25 && c1 >= l1 + range1 * 0.55);
   bool pinBearSafe        = (range1 > 0.0 && range1 <= 2.60 * atr1 && upperWick1 >= range1 * 0.50 && lowerWick1 <= range1 * 0.25 && c1 <= h1 - range1 * 0.55);
   bool candleSafeBuy      = (candleSafe || pinBullSafe);
   bool candleSafeSell     = (candleSafe || pinBearSafe);

   bool notOverextBuy      = ((c1 - ltfFast[b1]) <= maxEmaRatio * atr1) && (upperWick1 <= MathMax(body1 * maxWickRatio, range1 * 0.25));
   bool notOverextSell     = ((ltfFast[b1] - c1) <= maxEmaRatio * atr1) && (lowerWick1 <= MathMax(body1 * maxWickRatio, range1 * 0.25));
   bool rsiSafeBuy         = (rsi[b1] <= maxBuyRsiLimit && rsi[b1] >= 35.0);
   bool rsiSafeSell        = (rsi[b1] >= minSellRsiLimit && rsi[b1] <= 65.0);

   bool fiboZoneBuyOK      = (!InpEnableSelfLearning || !ctx.learn.requireFiboZone ||
                              (eval.fibo.valid && eval.fibo.isBullImpulse && (eval.fibo.inGoldenZone || eval.fibo.inValidZone)));
   bool fiboZoneSellOK     = (!InpEnableSelfLearning || !ctx.learn.requireFiboZone ||
                              (eval.fibo.valid && !eval.fibo.isBullImpulse && (eval.fibo.inGoldenZone || eval.fibo.inValidZone)));

   bool fiboGoldenBuy      = (eval.fibo.valid && eval.fibo.isBullImpulse  && eval.fibo.inGoldenZone);
   bool fiboGoldenSell     = (eval.fibo.valid && !eval.fibo.isBullImpulse && eval.fibo.inGoldenZone);

   // Method 1: Trend + EMA Pullback + Fibonacci
   bool m1Buy  = InpEnableMethodTrendFibo && (htfBull || (isFastMtf && h4Bull && m15Bull)) && ltfBull && buyPullback  && !blockedByResWall  && candleSafeBuy  && notOverextBuy  && rsiSafeBuy  && fiboZoneBuyOK;
   bool m1Sell = InpEnableMethodTrendFibo && (htfBear || (isFastMtf && h4Bear && m15Bear)) && ltfBear && sellPullback && !blockedBySupFloor && candleSafeSell && notOverextSell && rsiSafeSell && fiboZoneSellOK;

   // Method 2: Support & Resistance (SnR) Bounce
   bool m2Buy  = InpEnableMethodSnRBounce && eval.snr.buyBounce  && !htfBear && (htfBull || m15Bull || ltfBull || fiboGoldenBuy)  && !blockedByResWall  && candleSafeBuy  && notOverextBuy  && rsiSafeBuy  && fiboZoneBuyOK;
   bool m2Sell = InpEnableMethodSnRBounce && eval.snr.sellBounce && !htfBull && (htfBear || m15Bear || ltfBear || fiboGoldenSell) && !blockedBySupFloor && candleSafeSell && notOverextSell && rsiSafeSell && fiboZoneSellOK;

   // Method 3: v4.24 SnR Breakout + Retest + Rejection (SNR_BREAK_RETEST) + Min R:R Headroom Check
   bool snrHeadroomBuyOK  = true;
   bool snrHeadroomSellOK = true;
   if(InpSnRBreakMinRR > 1.0 && eval.snr.nextOpposingSnR > 0.0)
   {
      double dSLm3 = 0.0, dTP1m3 = 0.0, dTP2m3 = 0.0;
      GetPairDynamicSLTP(ctx.symbol, dSLm3, dTP1m3, dTP2m3);
      double dynSlDistM3 = PipsToPrice(ctx.symbol, dSLm3);
      if(eval.snr.buyBreakout)
      {
         double estSlDist = dynSlDistM3;
         if(InpSnRBreakUseStructSL && eval.snr.breakInvalidPrice > 0.0 && c1 > eval.snr.breakInvalidPrice)
            estSlDist = MathMax(dynSlDistM3 * 0.65, MathMin(dynSlDistM3, (c1 - eval.snr.breakInvalidPrice) + 0.35 * atr1));
         double headroom = eval.snr.nextOpposingSnR - c1;
         if(headroom < estSlDist * InpSnRBreakMinRR)
            snrHeadroomBuyOK = false;
      }
      if(eval.snr.sellBreakout)
      {
         double estSlDist = dynSlDistM3;
         if(InpSnRBreakUseStructSL && eval.snr.breakInvalidPrice > 0.0 && eval.snr.breakInvalidPrice > c1)
            estSlDist = MathMax(dynSlDistM3 * 0.65, MathMin(dynSlDistM3, (eval.snr.breakInvalidPrice - c1) + 0.35 * atr1));
         double headroom = c1 - eval.snr.nextOpposingSnR;
         if(headroom < estSlDist * InpSnRBreakMinRR)
            snrHeadroomSellOK = false;
      }
   }
   bool m3Buy  = InpEnableMethodSnRBreak && eval.snr.buyBreakout  && snrHeadroomBuyOK  && htfBull && ltfBull && (hist1 > hist2) && candleSafeBuy  && notOverextBuy  && (plusDI[b1] > minusDI[b1]) && (rsi[b1] <= MathMin(62.0, maxBuyRsiLimit) && rsi[b1] >= 45.0) && fiboZoneBuyOK;
   bool m3Sell = InpEnableMethodSnRBreak && eval.snr.sellBreakout && snrHeadroomSellOK && htfBear && ltfBear && (hist1 < hist2) && candleSafeSell && notOverextSell && (minusDI[b1] > plusDI[b1]) && (rsi[b1] >= MathMax(38.0, minSellRsiLimit) && rsi[b1] <= 55.0) && fiboZoneSellOK;

   // Method 4: Fibonacci Golden/Valid Zone + Trend/SnR Safe Rejection
   bool fiboBullReject = (eval.fibo.valid && eval.fibo.isBullImpulse && (eval.fibo.inGoldenZone || eval.fibo.inValidZone) &&
                          ((htfBull || m15Bull) && !htfBear && (ltfBull || eval.snr.buyBounce)) && (c1 > o1 || pinBullSafe) && (hist1 >= hist2 || lowerWick1 >= body1 * 0.5));
   bool fiboBearReject = (eval.fibo.valid && !eval.fibo.isBullImpulse && (eval.fibo.inGoldenZone || eval.fibo.inValidZone) &&
                          ((htfBear || m15Bear) && !htfBull && (ltfBear || eval.snr.sellBounce)) && (c1 < o1 || pinBearSafe) && (hist1 <= hist2 || upperWick1 >= body1 * 0.5));
   bool m4Buy  = InpUseFiboConfluence && fiboBullReject && !blockedByResWall  && candleSafeBuy  && notOverextBuy  && rsiSafeBuy;
   bool m4Sell = InpUseFiboConfluence && fiboBearReject && !blockedBySupFloor && candleSafeSell && notOverextSell && rsiSafeSell;

   // Method 5: SMC Liquidity Sweep / Stop-Hunt Reversal (Signature XAUUSD Setup)
   double recentSwingLow  = ltfRates[b2].low;
   double recentSwingHigh = ltfRates[b2].high;
   int    sweepLookback   = MathMin(18, barsNeeded - 3);
   for(int b = b2 + 1; b <= sweepLookback; b++)
   {
      if(ltfRates[b].low  < recentSwingLow)  recentSwingLow  = ltfRates[b].low;
      if(ltfRates[b].high > recentSwingHigh) recentSwingHigh = ltfRates[b].high;
   }
   bool sweepBullCandle = (l1 < recentSwingLow - 0.05 * atr1) && (c1 > recentSwingLow) &&
                          (c1 > o1 || lowerWick1 >= MathMax(body1 * 1.1, range1 * 0.45)) &&
                          (range1 <= 2.60 * atr1);
   bool sweepBearCandle = (h1 > recentSwingHigh + 0.05 * atr1) && (c1 < recentSwingHigh) &&
                          (c1 < o1 || upperWick1 >= MathMax(body1 * 1.1, range1 * 0.45)) &&
                          (range1 <= 2.60 * atr1);
   bool m5Buy  = InpEnableMethodLiqSweep && sweepBullCandle && !(h4Bear && htfBear) && (htfBull || m15Bull || eval.snr.buyBounce || fiboGoldenBuy) && !blockedByResWall  && (rsi[b1] <= maxBuyRsiLimit && rsi[b1] >= 28.0);
   bool m5Sell = InpEnableMethodLiqSweep && sweepBearCandle && !(h4Bull && htfBull) && (htfBear || m15Bear || eval.snr.sellBounce || fiboGoldenSell) && !blockedBySupFloor && (rsi[b1] >= minSellRsiLimit && rsi[b1] <= 72.0);

   // Method 6: Fast MTF EMA 9/21 Momentum Continuation (Catches Fast Waves on M5/M15)
   bool ema9DipBuy  = (ema9[b1] > ltfFast[b1]) && (l1 <= ema9[b1] + 0.25 * atr1 || l2 <= ema9[b2] + 0.25 * atr1) &&
                      (c1 > o1 && c1 > ema9[b1]) && ((c1 - ema9[b1]) <= 0.90 * atr1);
   bool ema9DipSell = (ema9[b1] < ltfFast[b1]) && (h1 >= ema9[b1] - 0.25 * atr1 || h2 >= ema9[b2] - 0.25 * atr1) &&
                      (c1 < o1 && c1 < ema9[b1]) && ((ema9[b1] - c1) <= 0.90 * atr1);
   bool m6Buy  = InpEnableMethodEmaMom && htfBull && m15Bull && ltfBull && ema9DipBuy  && (adx[b1] >= InpMinADX && plusDI[b1] > minusDI[b1]) && (hist1 > hist2) && !blockedByResWall  && candleSafeBuy  && notOverextBuy  && rsiSafeBuy;
   bool m6Sell = InpEnableMethodEmaMom && htfBear && m15Bear && ltfBear && ema9DipSell && (adx[b1] >= InpMinADX && minusDI[b1] > plusDI[b1]) && (hist1 < hist2) && !blockedBySupFloor && candleSafeSell && notOverextSell && rsiSafeSell;

   // Method 7: Bollinger Band Outer Piercing + RSI Rejection at Key Level
   bool bbBuyReject  = (l1 <= bbLower[b1] || l2 <= bbLower[b2]) && (c1 > bbLower[b1] && (c1 > o1 || pinBullSafe)) &&
                       (rsi[b1] > rsi[b2] && rsi[b1] <= 48.0);
   bool bbSellReject = (h1 >= bbUpper[b1] || h2 >= bbUpper[b2]) && (c1 < bbUpper[b1] && (c1 < o1 || pinBearSafe)) &&
                       (rsi[b1] < rsi[b2] && rsi[b1] >= 52.0);
   bool m7Buy  = InpEnableMethodBBReversal && bbBuyReject  && !(h4Bear && htfBear) && (eval.snr.buyBounce  || fiboGoldenBuy  || htfBull || m15Bull) && !blockedByResWall  && candleSafeBuy;
   bool m7Sell = InpEnableMethodBBReversal && bbSellReject && !(h4Bull && htfBull) && (eval.snr.sellBounce || fiboGoldenSell || htfBear || m15Bear) && !blockedBySupFloor && candleSafeSell;

   // Method 8: Price Action Engulfing at Key Level (EMA21 / SnR / Fibo)
   bool nearKeyBuy  = (l1 <= ltfFast[b1] + 0.50 * atr1 || eval.snr.buyBounce  || fiboGoldenBuy  || (eval.fibo.valid && eval.fibo.isBullImpulse  && eval.fibo.inValidZone));
   bool nearKeySell = (h1 >= ltfFast[b1] - 0.50 * atr1 || eval.snr.sellBounce || fiboGoldenSell || (eval.fibo.valid && !eval.fibo.isBullImpulse && eval.fibo.inValidZone));
   bool bullEngulf  = (c2 < o2) && (c1 > o1) && (c1 > o2) && (o1 <= c2 + 0.12 * atr1) && (body1 >= body2 * 1.05) && (body1 >= 0.30 * atr1);
   bool bearEngulf  = (c2 > o2) && (c1 < o1) && (c1 < o2) && (o1 >= c2 - 0.12 * atr1) && (body1 >= body2 * 1.05) && (body1 >= 0.30 * atr1);
   bool m8Buy  = InpEnableMethodEngulfPA && bullEngulf && nearKeyBuy  && (htfBull || m15Bull) && !htfBear && !blockedByResWall  && candleSafe && notOverextBuy  && rsiSafeBuy;
   bool m8Sell = InpEnableMethodEngulfPA && bearEngulf && nearKeySell && (htfBear || m15Bear) && !htfBull && !blockedBySupFloor && candleSafe && notOverextSell && rsiSafeSell;

   // Method 9: Asian Session Range Sweep (Judas Swing) / London-NY Opening Breakout
   double asianHigh = 0.0, asianLow = 0.0;
   bool hasAsianRange = ComputeAsianSessionRange(ctx, m15Atr1, asianHigh, asianLow);
   bool orbBuySweep  = hasAsianRange && (l1 < asianLow - 0.04 * atr1) && (c1 > asianLow) && (c1 > o1 || pinBullSafe) && (range1 <= 2.60 * atr1) && candleSafeBuy  && notOverextBuy  && !(h4Bear && htfBear);
   bool orbSellSweep = hasAsianRange && (h1 > asianHigh + 0.04 * atr1) && (c1 < asianHigh) && (c1 < o1 || pinBearSafe) && (range1 <= 2.60 * atr1) && candleSafeSell && notOverextSell && !(h4Bull && htfBull);
   bool orbBuyBreak  = hasAsianRange && (c2 <= asianHigh) && (c1 > asianHigh + 0.05 * atr1) && ((c1 - asianHigh) <= 1.0 * atr1) && htfBull && (adx[b1] >= InpMinADX && plusDI[b1] > minusDI[b1]) && candleSafeBuy;
   bool orbSellBreak = hasAsianRange && (c2 >= asianLow)  && (c1 < asianLow  - 0.05 * atr1) && ((asianLow - c1)  <= 1.0 * atr1) && htfBear && (adx[b1] >= InpMinADX && minusDI[b1] > plusDI[b1]) && candleSafeSell;
   bool m9Buy  = InpEnableMethodSessionORB && (orbBuySweep  || orbBuyBreak)  && !blockedByResWall  && (rsi[b1] <= maxBuyRsiLimit && rsi[b1] >= 28.0);
   bool m9Sell = InpEnableMethodSessionORB && (orbSellSweep || orbSellBreak) && !blockedBySupFloor && (rsi[b1] >= minSellRsiLimit && rsi[b1] <= 72.0);

   // AI Learned Rule: If solo SNR_BREAK repeatedly caused SL on THIS pair, require additional method confirmation
   if(InpEnableSelfLearning && ctx.learn.blockSoloBreak)
   {
      if(m3Buy  && !m1Buy  && !m4Buy  && !m5Buy  && !m6Buy  && !m8Buy  && !m9Buy)  m3Buy  = false;
      if(m3Sell && !m1Sell && !m4Sell && !m5Sell && !m6Sell && !m8Sell && !m9Sell) m3Sell = false;
   }

   int buyMethodCnt  = (m1Buy ? 1 : 0) + (m2Buy ? 1 : 0) + (m3Buy ? 1 : 0) + (m4Buy ? 1 : 0) +
                       (m5Buy ? 1 : 0) + (m6Buy ? 1 : 0) + (m7Buy ? 1 : 0) + (m8Buy ? 1 : 0) + (m9Buy ? 1 : 0);
   int sellMethodCnt = (m1Sell ? 1 : 0) + (m2Sell ? 1 : 0) + (m3Sell ? 1 : 0) + (m4Sell ? 1 : 0) +
                       (m5Sell ? 1 : 0) + (m6Sell ? 1 : 0) + (m7Sell ? 1 : 0) + (m8Sell ? 1 : 0) + (m9Sell ? 1 : 0);
   eval.buyMethodCount  = buyMethodCnt;
   eval.sellMethodCount = sellMethodCnt;

   // Base Method Score (45 pts when any valid method triggers)
   if(buyMethodCnt > 0)
   {
      eval.buyMethodValid = true;
      eval.buyScore      += 45;
      if(buyMethodCnt >= 3)                         eval.buyMethodName = "MTF_MULTI";
      else if(m9Buy && buyMethodCnt >= 2)           eval.buyMethodName = "ORB+CONFL";
      else if(m5Buy && buyMethodCnt >= 2)           eval.buyMethodName = "SWEEP+CONFL";
      else if((m1Buy || m4Buy) && (m2Buy || m3Buy)) eval.buyMethodName = "TREND+FIBO+SNR";
      else if(m9Buy)                                eval.buyMethodName = "SESSION_ORB";
      else if(m1Buy)                                eval.buyMethodName = "TREND+FIBO";
      else if(m4Buy)                                eval.buyMethodName = "FIBO+SNR+SAFE";
      else if(m5Buy)                                eval.buyMethodName = "LIQ_SWEEP";
      else if(m6Buy)                                eval.buyMethodName = "EMA_MOMENTUM";
      else if(m8Buy)                                eval.buyMethodName = "ENGULF_PA";
      else if(m7Buy)                                eval.buyMethodName = "BB_REVERSAL";
      else if(m2Buy)                                eval.buyMethodName = "SNR_BOUNCE";
      else                                          eval.buyMethodName = (InpSnRBreakRequireRetest && eval.snr.buyBreakRetest) ? "SNR_BREAK_RETEST" : "SNR_BREAK";
   }
   else
   {
      if(h4Bull)  eval.buyScore += 5;
      if(htfBull) eval.buyScore += 12;
      if(m15Bull) eval.buyScore += 8;
      if(ltfBull) eval.buyScore += 5;
   }

   // v4.25 Isolated Experimental Modules (BUY): Evaluated ONLY when explicitly enabled (Default OFF)
   if((InpEnableExp_LIQ_SWEEP_MSS || InpEnableExp_FVG_MTF || InpEnableExp_TREND_PULLBACK) &&
      (buyMethodCnt == 0 || !IsStrategyAllowedForEntry(eval.buyMethodName)))
   {
      double expInvBuy = 0.0;
      string expNameBuy = "";
      if(InpEnableExp_LIQ_SWEEP_MSS && !(h4Bear && htfBear) && !blockedByResWall && rsiSafeBuy &&
         DetectLiqSweepMSS(ltfRates, barsNeeded, b1, atr1, true, expInvBuy))
         expNameBuy = "LIQ_SWEEP_MSS";
      else if(InpEnableExp_FVG_MTF && htfBull && !h4Bear && (m15Bull || ltfBull) && !blockedByResWall && rsiSafeBuy &&
              DetectFvgMtfRetest(ltfRates, barsNeeded, b1, atr1, true, expInvBuy))
         expNameBuy = "FVG_MTF";
      else if(InpEnableExp_TREND_PULLBACK && !blockedByResWall && notOverextBuy && rsiSafeBuy &&
              DetectTrendPullback(ltfRates, b1, atr1, ltfFast[b1], ltfSlow[b1], ltfSlow[b2], (h1Fast[1] > h1Slow[1]), true, expInvBuy))
         expNameBuy = "TREND_PULLBACK";

      if(expNameBuy != "")
      {
         eval.buyMethodValid     = true;
         eval.buyMethodName      = expNameBuy;
         eval.expInvalidPriceBuy = NormalizePrice(ctx.symbol, expInvBuy);
         eval.buyScore           = 45;
         if(eval.buyMethodCount == 0)
            eval.buyMethodCount = 1;
      }
   }

   if(sellMethodCnt > 0)
   {
      eval.sellMethodValid = true;
      eval.sellScore      += 45;
      if(sellMethodCnt >= 3)                           eval.sellMethodName = "MTF_MULTI";
      else if(m9Sell && sellMethodCnt >= 2)            eval.sellMethodName = "ORB+CONFL";
      else if(m5Sell && sellMethodCnt >= 2)            eval.sellMethodName = "SWEEP+CONFL";
      else if((m1Sell || m4Sell) && (m2Sell || m3Sell)) eval.sellMethodName = "TREND+FIBO+SNR";
      else if(m9Sell)                                  eval.sellMethodName = "SESSION_ORB";
      else if(m1Sell)                                  eval.sellMethodName = "TREND+FIBO";
      else if(m4Sell)                                  eval.sellMethodName = "FIBO+SNR+SAFE";
      else if(m5Sell)                                  eval.sellMethodName = "LIQ_SWEEP";
      else if(m6Sell)                                  eval.sellMethodName = "EMA_MOMENTUM";
      else if(m8Sell)                                  eval.sellMethodName = "ENGULF_PA";
      else if(m7Sell)                                  eval.sellMethodName = "BB_REVERSAL";
      else if(m2Sell)                                  eval.sellMethodName = "SNR_BOUNCE";
      else                                             eval.sellMethodName = (InpSnRBreakRequireRetest && eval.snr.sellBreakRetest) ? "SNR_BREAK_RETEST" : "SNR_BREAK";
   }
   else
   {
      if(h4Bear)  eval.sellScore += 5;
      if(htfBear) eval.sellScore += 12;
      if(m15Bear) eval.sellScore += 8;
      if(ltfBear) eval.sellScore += 5;
   }

   // v4.25 Isolated Experimental Modules (SELL): Evaluated ONLY when explicitly enabled (Default OFF)
   if((InpEnableExp_LIQ_SWEEP_MSS || InpEnableExp_FVG_MTF || InpEnableExp_TREND_PULLBACK) &&
      (sellMethodCnt == 0 || !IsStrategyAllowedForEntry(eval.sellMethodName)))
   {
      double expInvSell = 0.0;
      string expNameSell = "";
      if(InpEnableExp_LIQ_SWEEP_MSS && !(h4Bull && htfBull) && !blockedBySupFloor && rsiSafeSell &&
         DetectLiqSweepMSS(ltfRates, barsNeeded, b1, atr1, false, expInvSell))
         expNameSell = "LIQ_SWEEP_MSS";
      else if(InpEnableExp_FVG_MTF && htfBear && !h4Bull && (m15Bear || ltfBear) && !blockedBySupFloor && rsiSafeSell &&
              DetectFvgMtfRetest(ltfRates, barsNeeded, b1, atr1, false, expInvSell))
         expNameSell = "FVG_MTF";
      else if(InpEnableExp_TREND_PULLBACK && !blockedBySupFloor && notOverextSell && rsiSafeSell &&
              DetectTrendPullback(ltfRates, b1, atr1, ltfFast[b1], ltfSlow[b1], ltfSlow[b2], (h1Fast[1] < h1Slow[1]), false, expInvSell))
         expNameSell = "TREND_PULLBACK";

      if(expNameSell != "")
      {
         eval.sellMethodValid     = true;
         eval.sellMethodName      = expNameSell;
         eval.expInvalidPriceSell = NormalizePrice(ctx.symbol, expInvSell);
         eval.sellScore           = 45;
         if(eval.sellMethodCount == 0)
            eval.sellMethodCount = 1;
      }
   }

   //=================================================================
   // Independent Multi-Pillar Confluence Boosters (Up to +55 pts)
   //=================================================================
   // 1. Multi-Timeframe (H4 + H1 + M15 + M5) Alignment (+8 / +12 / +15 pts)
   if(isFastMtf)
   {
      if(bullCnt >= 4)                  eval.buyScore  += 15;
      else if(bullCnt == 3 && htfBull)  eval.buyScore  += 12;
      else if(htfBull && ltfBull)       eval.buyScore  += 8;

      if(bearCnt >= 4)                  eval.sellScore += 15;
      else if(bearCnt == 3 && htfBear)  eval.sellScore += 12;
      else if(htfBear && ltfBear)       eval.sellScore += 8;
   }
   else
   {
      if(bullCnt >= 3)                  eval.buyScore  += 12;
      else if(htfBull && ltfBull)       eval.buyScore  += 10;

      if(bearCnt >= 3)                  eval.sellScore += 12;
      else if(htfBear && ltfBear)       eval.sellScore += 10;
   }

   // 2. Multi-Method Synergy (2+ Methods or SnR Agreement: +10 / +12 pts)
   if(buyMethodCnt >= 3)
      eval.buyScore += 12;
   else if(buyMethodCnt >= 2 || ((m1Buy || m4Buy || m5Buy) && eval.snr.supportTouches >= 2))
      eval.buyScore += 10;

   if(sellMethodCnt >= 3)
      eval.sellScore += 12;
   else if(sellMethodCnt >= 2 || ((m1Sell || m4Sell || m5Sell) && eval.snr.resistanceTouches >= 2))
      eval.sellScore += 10;

   // 3. Directional Auto-Fibonacci Golden/Valid Zone (+15 / +10 pts)
   if(InpUseFiboConfluence && eval.fibo.valid)
   {
      if(eval.fibo.isBullImpulse)
      {
         if(eval.fibo.inGoldenZone)     eval.buyScore += 15;
         else if(eval.fibo.inValidZone) eval.buyScore += 10;
      }
      else
      {
         if(eval.fibo.inGoldenZone)     eval.sellScore += 15;
         else if(eval.fibo.inValidZone) eval.sellScore += 10;
      }
   }

   // 4. ADX Trend / Directional Momentum Strength (+10 pts)
   if(adx[b1] >= InpMinADX && plusDI[b1] > minusDI[b1])
      eval.buyScore += 10;
   if(adx[b1] >= InpMinADX && minusDI[b1] > plusDI[b1])
      eval.sellScore += 10;

   // 5. MACD Histogram Acceleration (+5 pts)
   if(hist1 > hist2 && hist1 > 0.0) eval.buyScore  += 5;
   if(hist1 < hist2 && hist1 < 0.0) eval.sellScore += 5;

   // 6. Fundamental Forex News Bias (+10 / +5 / -10 pts)
   if(InpEnableFundBias && g_calAvailable)
   {
      if(eval.news.biasScore > 0)
      {
         eval.buyScore  += 10;
         eval.sellScore -= (eval.news.biasScore >= 2 ? 10 : 5);
      }
      else if(eval.news.biasScore < 0)
      {
         eval.sellScore += 10;
         eval.buyScore  -= (eval.news.biasScore <= -2 ? 10 : 5);
      }
      else
      {
         eval.buyScore  += 5;
         eval.sellScore += 5;
      }

      if(InpBlockAgainstHighFund)
      {
         if(eval.news.highImpactBias < 0) eval.buyMethodValid  = false;
         if(eval.news.highImpactBias > 0) eval.sellMethodValid = false;
      }
   }
   else
   {
      eval.buyScore  += 5;
      eval.sellScore += 5;
   }

   // 6b. Prime Session Liquidity Bonus (+5 pts during London/NY overlap OR Weekend 24/7 BTC Turbo Mode)
   if(IsPrimeTradingSessionNow() || IsBtcWeekendTurboActive(ctx.symbol))
   {
      if(eval.buyMethodValid)  eval.buyScore  += 5;
      if(eval.sellMethodValid) eval.sellScore += 5;
   }

   // 7. AI Self-Learning Method Penalties & Multi-Confluence Bonus
   if(InpEnableSelfLearning)
   {
      if(eval.buyMethodValid)
      {
         if(eval.buyMethodName == "TREND+FIBO+SNR" || eval.buyMethodName == "FIBO+SNR+SAFE" ||
            eval.buyMethodName == "MTF_MULTI" || eval.buyMethodName == "SWEEP+CONFL" ||
            eval.buyMethodName == "ORB+CONFL")
            eval.buyScore += ctx.learn.multiBonus;
         else if(eval.buyMethodName == "SNR_BREAK" || eval.buyMethodName == "SNR_BREAK_RETEST")
            eval.buyScore += ctx.learn.penBreak;
         else if(eval.buyMethodName == "SNR_BOUNCE" || eval.buyMethodName == "BB_REVERSAL")
            eval.buyScore += ctx.learn.penBounce;
         else if(eval.buyMethodName == "TREND+FIBO" || eval.buyMethodName == "EMA_MOMENTUM" ||
                 eval.buyMethodName == "ENGULF_PA" || eval.buyMethodName == "SESSION_ORB")
            eval.buyScore += ctx.learn.penTrendFibo;
      }
      if(eval.sellMethodValid)
      {
         if(eval.sellMethodName == "TREND+FIBO+SNR" || eval.sellMethodName == "FIBO+SNR+SAFE" ||
            eval.sellMethodName == "MTF_MULTI" || eval.sellMethodName == "SWEEP+CONFL" ||
            eval.sellMethodName == "ORB+CONFL")
            eval.sellScore += ctx.learn.multiBonus;
         else if(eval.sellMethodName == "SNR_BREAK" || eval.sellMethodName == "SNR_BREAK_RETEST")
            eval.sellScore += ctx.learn.penBreak;
         else if(eval.sellMethodName == "SNR_BOUNCE" || eval.sellMethodName == "BB_REVERSAL")
            eval.sellScore += ctx.learn.penBounce;
         else if(eval.sellMethodName == "TREND+FIBO" || eval.sellMethodName == "EMA_MOMENTUM" ||
                 eval.sellMethodName == "ENGULF_PA" || eval.sellMethodName == "SESSION_ORB")
            eval.sellScore += ctx.learn.penTrendFibo;
      }
   }

   eval.buyScore  = MathMax(0, MathMin(100, eval.buyScore));
   eval.sellScore = MathMax(0, MathMin(100, eval.sellScore));

   int pairReqScore = GetPairRequiredScore(ctx);

   if(eval.news.blocked)
      eval.statusNote = eval.news.blockReason;
   else if(!eval.volatilityOK)
      eval.statusNote = StringFormat("ATR %.2fx", eval.atrRatio);
   else if(eval.buyMethodValid && eval.buyScore >= pairReqScore)
      eval.statusNote = StringFormat("BUY [%s] (%d>=%d)", eval.buyMethodName, eval.buyScore, pairReqScore);
   else if(eval.sellMethodValid && eval.sellScore >= pairReqScore)
      eval.statusNote = StringFormat("SELL [%s] (%d>=%d)", eval.sellMethodName, eval.sellScore, pairReqScore);
   else
      eval.statusNote = StringFormat("WAIT[%s] (B:%d S:%d / Min:%d)", eval.scanTfLabel, eval.buyScore, eval.sellScore, pairReqScore);

   ctx.eval = eval;

   if(ctx.symbol == _Symbol)
   {
      DrawActiveChartFibonacci(eval.fibo);
      DrawActiveChartSnR(eval.snr);
   }

   return true;
}

//+------------------------------------------------------------------+
//| Normalize Lot Size per Layer (Default 0.05 Lot, No 0.05 Cap)     |
//+------------------------------------------------------------------+
double NormalizeLayerLot(const string sym, const double requestedLot)
{
   double minVol  = SymbolInfoDouble(sym, SYMBOL_VOLUME_MIN);
   double maxVol  = SymbolInfoDouble(sym, SYMBOL_VOLUME_MAX);
   double stepVol = SymbolInfoDouble(sym, SYMBOL_VOLUME_STEP);

   if(minVol <= 0.0)  minVol  = 0.01;
   if(maxVol <= 0.0)  maxVol  = 100.0;
   if(stepVol <= 0.0) stepVol = 0.01;

   double clamped = MathMax(minVol, MathMin(maxVol, requestedLot));
   double stepped = MathFloor((clamped + 1e-9) / stepVol) * stepVol;
   stepped        = MathMax(minVol, MathMin(maxVol, stepped));

   int volDigits = 2;
   if(stepVol >= 1.0)       volDigits = 0;
   else if(stepVol >= 0.1)  volDigits = 1;
   else if(stepVol >= 0.01) volDigits = 2;
   else                     volDigits = 3;

   return NormalizeDouble(stepped, volDigits);
}

bool HasSufficientMargin(const string sym, const ENUM_ORDER_TYPE orderType,
                         const double lot, const double price)
{
   double reqMargin = 0.0;
   if(!OrderCalcMargin(orderType, sym, lot, price, reqMargin))
      return false;

   double freeMargin = AccountInfoDouble(ACCOUNT_MARGIN_FREE);
   return (freeMargin > reqMargin * 1.05);
}

//+------------------------------------------------------------------+
//| Execute Multi-Layer Order (Risk-Based Sizing + Tiered Runner TP) |
//+------------------------------------------------------------------+
void ExecuteLayeredOrder(PairContext &ctx, const ENUM_ORDER_TYPE orderType,
                         const int score, const string methodName,
                         const int reqLayers, const double lotMult,
                         const bool useRunnerTP2, const string tierTag,
                         const double mlProb = -1.0, const string mlVerdict = "N/A")
{
   string sym = ctx.symbol;
   if(!IsSymbolTradingAllowed(sym))
      return;

   int layersToOpen = MathMax(1, MathMin(InpEntryLayers, reqLayers));

   MqlTick capTick;
   if(!SymbolInfoTick(sym, capTick) || capTick.ask <= 0.0 || capTick.bid <= 0.0)
      return;
   double estRefP = (orderType == ORDER_TYPE_BUY) ? capTick.ask : capTick.bid;

   double slPips = 0.0, tp1Pips = 0.0, tp2Pips = 0.0;
   GetPairDynamicSLTP(sym, slPips, tp1Pips, tp2Pips);

   // v4.24 SNR_BREAK_RETEST: Anchor SL to broken SnR/retest structure & enforce minimum Risk/Reward (>= 1:1.5)
   if(methodName == "SNR_BREAK_RETEST")
   {
      if(InpSnRBreakUseStructSL && ctx.eval.snr.breakInvalidPrice > 0.0)
      {
         double atrBufPrice  = PipsToPrice(sym, MathMax(1.0, ctx.eval.atrPips)) * 0.35;
         double rawStructDist = (orderType == ORDER_TYPE_BUY)
                                ? ((estRefP - ctx.eval.snr.breakInvalidPrice) + atrBufPrice)
                                : ((ctx.eval.snr.breakInvalidPrice - estRefP) + atrBufPrice);
         if(rawStructDist > 0.0)
         {
            double spreadFloorPips = MathCeil(PriceToPips(sym, capTick.ask - capTick.bid) * 3.0);
            double minStructSL     = MathMax(12.0, MathMax(spreadFloorPips, MathRound(slPips * 0.65)));
            double structSlPips    = MathRound(PriceToPips(sym, rawStructDist));
            slPips                 = MathMax(minStructSL, MathMin(slPips, structSlPips));
         }
      }
      if(InpSnRBreakMinRR > 1.0)
      {
         tp1Pips = MathMax(tp1Pips, MathRound(slPips * InpSnRBreakMinRR));
         tp2Pips = MathMax(tp2Pips, MathRound(slPips * MathMax(2.20, InpSnRBreakMinRR * 1.45)));
      }
   }
   else if(IsExperimentalStrategyName(methodName))
   {
      // v4.25 Experimental Modules: Anchor SL to structure invalidation & enforce Min R:R (>= 1:1.5)
      double expInvP = (orderType == ORDER_TYPE_BUY) ? ctx.eval.expInvalidPriceBuy : ctx.eval.expInvalidPriceSell;
      if(InpExpUseStructSL && expInvP > 0.0)
      {
         double atrBufPrice   = PipsToPrice(sym, MathMax(1.0, ctx.eval.atrPips)) * 0.30;
         double rawStructDist = (orderType == ORDER_TYPE_BUY)
                                ? ((estRefP - expInvP) + atrBufPrice)
                                : ((expInvP - estRefP) + atrBufPrice);
         if(rawStructDist > 0.0)
         {
            double spreadFloorPips = MathCeil(PriceToPips(sym, capTick.ask - capTick.bid) * 3.0);
            double minStructSL     = MathMax(12.0, MathMax(spreadFloorPips, MathRound(slPips * 0.65)));
            double maxStructSL     = MathRound(slPips * 1.05);
            double structSlPips    = MathRound(PriceToPips(sym, rawStructDist));
            slPips                 = MathMax(minStructSL, MathMin(maxStructSL, structSlPips));
         }
      }
      if(InpExpMinRR > 1.0)
      {
         tp1Pips = MathMax(tp1Pips, MathRound(slPips * InpExpMinRR));
         tp2Pips = MathMax(tp2Pips, MathRound(slPips * MathMax(2.20, InpExpMinRR * 1.45)));
      }
   }

   bool allowRunnerOnSym = (!IsGoldSymbol(sym) || InpUseDynamicXauSLTP);
   if(allowRunnerOnSym && useRunnerTP2 && InpEnableRunnerTP2 && layersToOpen >= 2 && InpRunnerTP2Ratio > 1.0)
      tp2Pips = MathMax(tp2Pips, MathRound(slPips * InpRunnerTP2Ratio));

   double symPoint    = SymbolInfoDouble(sym, SYMBOL_POINT);
   int    symDigits   = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
   double slDist      = PipsToPrice(sym, slPips);
   double tpDistL1    = PipsToPrice(sym, tp1Pips);
   double tpDistL2    = PipsToPrice(sym, tp2Pips);
   double minStopDist = (double)SymbolInfoInteger(sym, SYMBOL_TRADE_STOPS_LEVEL) * symPoint + (2.0 * symPoint);

   if(slDist <= minStopDist || tpDistL1 <= minStopDist || tpDistL2 <= minStopDist)
   {
      PrintFormat("[ORDER BLOCKED] %s: SL(%.0fp)/TP(%.0fp/%.0fp) terlalu dekat dengan StopLevel broker.",
                  sym, slPips, tp1Pips, tp2Pips);
      return;
   }

   double clampedMult      = MathMax(0.50, MathMin(2.00, lotMult));
   double lot              = 0.0;
   double plannedRiskMoney = 0.0;
   double baseCapital      = GetRiskCapitalBase();
   double estSlP           = (orderType == ORDER_TYPE_BUY) ? NormalizePrice(sym, estRefP - slDist)
                                                           : NormalizePrice(sym, estRefP + slDist);

   if(InpUseRiskBasedLot)
   {
      string riskBlockReason = "";
      int    origLayers      = layersToOpen;
      if(!ComputeRiskBasedSizing(sym, orderType, estRefP, estSlP, slDist, clampedMult,
                                 layersToOpen, lot, plannedRiskMoney, riskBlockReason))
      {
         ctx.eval.statusNote = riskBlockReason;
         PrintFormat("[RISK-LOT BLOCKED] %s %s [%s S%d]: %s (Cap=%.2f)",
                     sym, (orderType == ORDER_TYPE_BUY ? "BUY" : "SELL"),
                     methodName, score, riskBlockReason, baseCapital);
         return;
      }
      if(layersToOpen < origLayers && InpVerboseLogs)
      {
         double riskPctDown = (baseCapital > 0.0) ? (plannedRiskMoney / baseCapital * 100.0) : 0.0;
         PrintFormat("[RISK-LOT SCALE] %s: Layers %d->%d @ %.2f Lot (Risk=%.1f / %.2f%%)",
                     sym, origLayers, layersToOpen, lot, plannedRiskMoney, riskPctDown);
      }
   }
   else
   {
      lot = NormalizeLayerLot(sym, InpLotPerLayer * clampedMult);
      if(lot <= 0.0)
         return;

      double lossPer1Lot = EstimateLossForOneLot(sym, orderType, estRefP, estSlP, slDist);
      double effDailyMax = GetEffectiveDailyMaxLossAmount();
      // Safety Money-Risk Cap for Tier S: 1 signal must never risk > 45% of Effective Daily Max Loss
      if(clampedMult > 1.0 && InpEnableDailyLimits && effDailyMax > 0.0 && lossPer1Lot > 0.0)
      {
         if(lossPer1Lot * lot * layersToOpen > (effDailyMax * 0.45))
         {
            lot = NormalizeLayerLot(sym, InpLotPerLayer);
            if(InpVerboseLogs)
               PrintFormat("[TIER-S RISK CAP] %s: Total SL %.1f melebihi 45%% DailyMaxLoss -> lot disesuaikan ke %.2f",
                           sym, lossPer1Lot * lot * layersToOpen, lot);
         }
      }
      plannedRiskMoney = lossPer1Lot * lot * (double)layersToOpen;

      // Enforce Portfolio Total Open Risk Cap even in Fixed-Lot mode if configured
      if(InpMaxTotalOpenRiskPct > 0.0 && baseCapital > 0.0 && plannedRiskMoney > 0.0)
      {
         double curOpenRisk = ComputeTotalOpenRiskMoney();
         double maxOpenRisk = baseCapital * (InpMaxTotalOpenRiskPct / 100.0);
         if(curOpenRisk + plannedRiskMoney > maxOpenRisk + 1e-6)
         {
            ctx.eval.statusNote = StringFormat("OpenRisk %.1f/%.1f%%",
                                               (curOpenRisk / baseCapital) * 100.0, InpMaxTotalOpenRiskPct);
            PrintFormat("[OPEN-RISK BLOCKED] %s %s [%s S%d]: Open=%.1f + New=%.1f > Max=%.1f (%.1f%%)",
                        sym, (orderType == ORDER_TYPE_BUY ? "BUY" : "SELL"), methodName, score,
                        curOpenRisk, plannedRiskMoney, maxOpenRisk, InpMaxTotalOpenRiskPct);
            return;
         }
      }
   }

   if(lot <= 0.0)
      return;

   double plannedRiskPct = (baseCapital > 0.0) ? (plannedRiskMoney / baseCapital * 100.0) : 0.0;

   ConfigureFillingMode(sym);

   for(int layer = 1; layer <= layersToOpen; layer++)
   {
      MqlTick tick;
      if(!SymbolInfoTick(sym, tick))
         break;
      if(tick.ask <= 0.0 || tick.bid <= 0.0 || tick.ask < tick.bid)
         break;

      double layerTpPips = (layer == 1) ? tp1Pips  : tp2Pips;
      double layerTpDist = (layer == 1) ? tpDistL1 : tpDistL2;

      double entryPrice = (orderType == ORDER_TYPE_BUY) ? tick.ask : tick.bid;
      double slPrice    = (orderType == ORDER_TYPE_BUY) ? NormalizePrice(sym, entryPrice - slDist)
                                                        : NormalizePrice(sym, entryPrice + slDist);
      double tpPrice    = (orderType == ORDER_TYPE_BUY) ? NormalizePrice(sym, entryPrice + layerTpDist)
                                                        : NormalizePrice(sym, entryPrice - layerTpDist);

      bool stopsValid = (orderType == ORDER_TYPE_BUY)
                        ? (slPrice > 0.0 && slPrice <= (tick.bid - minStopDist) && tpPrice >= (tick.ask + minStopDist))
                        : (tpPrice > 0.0 && slPrice >= (tick.ask + minStopDist) && tpPrice <= (tick.bid - minStopDist));
      if(!stopsValid)
      {
         double curSpreadPips = PriceToPips(sym, tick.ask - tick.bid);
         PrintFormat("[ORDER BLOCKED] %s Layer %d/%d: Spread (%.1fp) + StopLevel melebihi jarak SL (%.0fp).",
                     sym, layer, layersToOpen, curSpreadPips, slPips);
         break;
      }

      if(!HasSufficientMargin(sym, orderType, lot, entryPrice))
      {
         PrintFormat("[ORDER BLOCKED] %s Layer %d/%d: Free margin tidak cukup untuk lot %.2f.",
                     sym, layer, layersToOpen, lot);
         break;
      }

      string comment = StringFormat("L%d_%s_S%d", layer, methodName, score);
      bool ok = false;
      if(orderType == ORDER_TYPE_BUY)
         ok = g_trade.Buy(lot, sym, entryPrice, slPrice, tpPrice, comment);
      else
         ok = g_trade.Sell(lot, sym, entryPrice, slPrice, tpPrice, comment);

      if(ok)
      {
         ulong resOrder = g_trade.ResultOrder();
         if(resOrder > 0)
         {
            RecordPositionRiskMeta(resOrder, slPips, tp1Pips);
            AppendMLShadowLogRow(resOrder, TimeCurrent(), ctx, orderType, methodName, score, mlProb, mlVerdict);
         }
         g_statsDirty = true;
         PrintFormat("[ENTRY %s %s %s L%d/%d] Order #%I64u | Lot=%.2f | Risk=-%.1f(%.2f%%) | Method=%s | Price=%s | SL=%s (-%.0fp) | TP=%s (+%.0fp) | Score=%d",
                     tierTag, sym, (orderType == ORDER_TYPE_BUY ? "BUY" : "SELL"),
                     layer, layersToOpen, g_trade.ResultOrder(), lot,
                     plannedRiskMoney, plannedRiskPct, methodName,
                     DoubleToString(entryPrice, symDigits),
                     DoubleToString(slPrice, symDigits), slPips,
                     DoubleToString(tpPrice, symDigits), layerTpPips, score);
      }
      else
      {
         PrintFormat("[ORDER ERROR] %s %s L%d/%d gagal | Retcode=%u (%s)",
                     sym, (orderType == ORDER_TYPE_BUY ? "BUY" : "SELL"),
                     layer, layersToOpen, g_trade.ResultRetcode(), g_trade.ResultRetcodeDescription());
         break;
      }
   }
}

//+------------------------------------------------------------------+
//| Helpers: Detect When Layer 1 (TP1) Has Hit Take Profit           |
//+------------------------------------------------------------------+
bool HasOpenLayer1ForSymbol(const string sym, const ENUM_POSITION_TYPE posType)
{
   for(int j = PositionsTotal() - 1; j >= 0; j--)
   {
      ulong tk = PositionGetTicket(j);
      if(tk == 0) continue;
      if((ulong)PositionGetInteger(POSITION_MAGIC) != InpMagicNumber) continue;
      if(PositionGetString(POSITION_SYMBOL) != sym) continue;
      if((ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE) != posType) continue;
      if(StringFind(PositionGetString(POSITION_COMMENT), "L1_") == 0)
         return true;
   }
   return false;
}

bool HasLayer1ClosedInProfitTP(const string sym, const ENUM_POSITION_TYPE posType, const datetime refOpenTime)
{
   datetime now = TimeCurrent();
   datetime fromT = (refOpenTime > 120) ? (refOpenTime - 120) : 0;
   if(!HistorySelect(fromT, now + 60))
      return false;

   int total = HistoryDealsTotal();
   // First collect PositionIDs of L1_ IN deals opened around the same entry signal (+/- 60s)
   ulong l1PosIds[];
   int   l1Cnt = 0;
   long  expectedInType = (posType == POSITION_TYPE_BUY) ? DEAL_TYPE_BUY : DEAL_TYPE_SELL;

   for(int i = 0; i < total; i++)
   {
      ulong dt = HistoryDealGetTicket(i);
      if(dt == 0) continue;
      if((ulong)HistoryDealGetInteger(dt, DEAL_MAGIC) != InpMagicNumber) continue;
      if(HistoryDealGetString(dt, DEAL_SYMBOL) != sym) continue;
      if((ENUM_DEAL_ENTRY)HistoryDealGetInteger(dt, DEAL_ENTRY) != DEAL_ENTRY_IN) continue;
      if(HistoryDealGetInteger(dt, DEAL_TYPE) != expectedInType) continue;

      datetime inTime = (datetime)HistoryDealGetInteger(dt, DEAL_TIME);
      if(MathAbs((long)(inTime - refOpenTime)) > 60) continue;

      string cmt = HistoryDealGetString(dt, DEAL_COMMENT);
      if(cmt == "")
      {
         ulong ordId = (ulong)HistoryDealGetInteger(dt, DEAL_ORDER);
         if(ordId > 0) cmt = HistoryOrderGetString(ordId, ORDER_COMMENT);
      }
      if(StringFind(cmt, "L1_") == 0)
      {
         ulong pid = (ulong)HistoryDealGetInteger(dt, DEAL_POSITION_ID);
         if(pid > 0)
         {
            ArrayResize(l1PosIds, l1Cnt + 1);
            l1PosIds[l1Cnt++] = pid;
         }
      }
   }

   if(l1Cnt == 0)
      return false;

   // Check if any matching L1_ position closed by TP in profit
   for(int i = 0; i < total; i++)
   {
      ulong dt = HistoryDealGetTicket(i);
      if(dt == 0) continue;
      ulong outMagic = (ulong)HistoryDealGetInteger(dt, DEAL_MAGIC);
      if(outMagic != InpMagicNumber && outMagic != 0) continue;
      ENUM_DEAL_ENTRY entryType = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(dt, DEAL_ENTRY);
      if(entryType != DEAL_ENTRY_OUT && entryType != DEAL_ENTRY_INOUT && entryType != DEAL_ENTRY_OUT_BY) continue;

      ulong pid = (ulong)HistoryDealGetInteger(dt, DEAL_POSITION_ID);
      bool matched = false;
      for(int m = 0; m < l1Cnt; m++)
      {
         if(l1PosIds[m] == pid) { matched = true; break; }
      }
      if(!matched) continue;

      ENUM_DEAL_REASON rsn = (ENUM_DEAL_REASON)HistoryDealGetInteger(dt, DEAL_REASON);
      double netPL = HistoryDealGetDouble(dt, DEAL_PROFIT) + HistoryDealGetDouble(dt, DEAL_SWAP) +
                     HistoryDealGetDouble(dt, DEAL_COMMISSION) + HistoryDealGetDouble(dt, DEAL_FEE);
      if(rsn == DEAL_REASON_TP && netPL > 0.0)
         return true;
   }
   return false;
}

//+------------------------------------------------------------------+
//| Manage All Open Positions: 3-Layer Split TP & Auto SL+ on TP1    |
//+------------------------------------------------------------------+
void ManageOpenPositions()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if((ulong)PositionGetInteger(POSITION_MAGIC) != InpMagicNumber)
         continue;

      string posSym = PositionGetString(POSITION_SYMBOL);
      if(InpScanMode == SCAN_CURRENT_CHART && posSym != _Symbol)
         continue;

      MqlTick tick;
      if(!SymbolInfoTick(posSym, tick))
         continue;
      if(tick.ask <= 0.0 || tick.bid <= 0.0 || tick.ask < tick.bid)
         continue;

      int    symDigits   = (int)SymbolInfoInteger(posSym, SYMBOL_DIGITS);
      double symPoint    = SymbolInfoDouble(posSym, SYMBOL_POINT);
      double tickSize    = SymbolInfoDouble(posSym, SYMBOL_TRADE_TICK_SIZE);
      if(tickSize <= 0.0) tickSize = symPoint;

      double minStopDist = (double)SymbolInfoInteger(posSym, SYMBOL_TRADE_STOPS_LEVEL) * symPoint + (2.0 * symPoint);
      double freezeDist  = (double)SymbolInfoInteger(posSym, SYMBOL_TRADE_FREEZE_LEVEL) * symPoint;

      ENUM_POSITION_TYPE posType = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
      double openPrice           = PositionGetDouble(POSITION_PRICE_OPEN);
      double currentSL           = PositionGetDouble(POSITION_SL);
      double currentTP           = PositionGetDouble(POSITION_TP);
      datetime posOpenTime       = (datetime)PositionGetInteger(POSITION_TIME);
      string posComment          = PositionGetString(POSITION_COMMENT);

      double dynSL = 0.0, dynTP1 = 0.0, dynTP2 = 0.0;
      GetPairDynamicSLTP(posSym, dynSL, dynTP1, dynTP2);

      //--- 1. Safety Fallback: Guarantee Dynamic SL & Split TP (L1 TP1 / L2 TP2) are attached
      if(currentSL == 0.0 || currentTP == 0.0)
      {
         double fallbackTpPips = (StringFind(posComment, "L1_") == 0) ? dynTP1 : dynTP2;
         double initSL = currentSL;
         double initTP = currentTP;
         if(posType == POSITION_TYPE_BUY)
         {
            if(initSL == 0.0) initSL = NormalizePrice(posSym, openPrice - PipsToPrice(posSym, dynSL));
            if(initTP == 0.0) initTP = NormalizePrice(posSym, openPrice + PipsToPrice(posSym, fallbackTpPips));
            if(initSL > 0.0 && initSL <= tick.bid - minStopDist && initTP >= tick.ask + minStopDist)
               g_trade.PositionModify(ticket, initSL, initTP);
         }
         else if(posType == POSITION_TYPE_SELL)
         {
            if(initSL == 0.0) initSL = NormalizePrice(posSym, openPrice + PipsToPrice(posSym, dynSL));
            if(initTP == 0.0) initTP = NormalizePrice(posSym, openPrice - PipsToPrice(posSym, fallbackTpPips));
            if(initTP > 0.0 && initSL >= tick.ask + minStopDist && initTP <= tick.bid - minStopDist)
               g_trade.PositionModify(ticket, initSL, initTP);
         }
         continue;
      }

      if(!InpEnableAutoSLPlus && !InpEnableEarlyRiskCut)
         continue;

      if(freezeDist > 0.0)
      {
         double refPrice = (posType == POSITION_TYPE_BUY) ? tick.bid : tick.ask;
         if(MathAbs(currentTP - refPrice) <= freezeDist || MathAbs(currentSL - refPrice) <= freezeDist)
            continue;
      }

      if(g_lastModifyErr > 0 && (TimeCurrent() - g_lastModifyErr) < 3)
         continue;

      //--- 2. Master 3-Stage Position Defense & Trailing (Strictly Monotonic — Never Moves SL Backward!)
      //       Stage 1: Early Risk Defense (at 65% of TP1 -> shrink SL risk to 35% of dynSL)
      //       Stage 2: Auto SL+ (+2.0p Floor) on TP1 Hit for Layer 2
      //       Stage 3: Stepped Profit Lock + ATR Trailing Stop for Layer 2 Runner
      bool   isLayer1    = (StringFind(posComment, "L1_") == 0);
      ulong  posId       = (ulong)PositionGetInteger(POSITION_IDENTIFIER);
      double profitPrice = (posType == POSITION_TYPE_BUY) ? (tick.bid - openPrice)
                                                          : (openPrice - tick.ask);
      double profitPips  = PriceToPips(posSym, profitPrice);

      bool   alreadyInProfitSL = IsPositionSLProtected(posType, openPrice, currentSL, tickSize);

      // v4.18 Fix: Use frozen initial SL/TP1 reference for each position so session ATR shifts & Stage 1 never cascade
      double refSlPips  = dynSL;
      double refTp1Pips = (dynTP1 > 0.0) ? dynTP1 : InpSLPlusTriggerPips;
      double metaSL = 0.0, metaTP1 = 0.0;
      if(GetPositionRiskMeta(posId, metaSL, metaTP1))
      {
         refSlPips  = metaSL;
         refTp1Pips = metaTP1;
      }
      else
      {
         if(!alreadyInProfitSL && currentSL > 0.0)
            refSlPips = MathMax(dynSL, MathMax(12.0, PriceToPips(posSym, MathAbs(openPrice - currentSL))));
         if(isLayer1 && currentTP > 0.0)
            refTp1Pips = MathMax(12.0, PriceToPips(posSym, MathAbs(currentTP - openPrice)));
         else if(!isLayer1 && currentTP > 0.0 && InpTakeProfitPipsL1 > 0.0 && InpTakeProfitPipsL2 > 0.0)
         {
            double tp2ToTp1 = InpTakeProfitPipsL2 / InpTakeProfitPipsL1;
            double estTp1   = PriceToPips(posSym, MathAbs(currentTP - openPrice)) / MathMax(1.0, tp2ToTp1);
            if(estTp1 >= 12.0)
               refTp1Pips = estTp1;
         }
         // Freeze derived baseline into g_posMeta immediately so Stage 1 Early Risk-Cut never cascades on next tick
         RecordPositionRiskMeta(posId, refSlPips, refTp1Pips);
      }

      double effSLPlusTrigger = refTp1Pips;
      double minTrailStep     = MathMax(tickSize * 2.0, PipsToPrice(posSym, 3.0));
      double pairAtrPips      = GetPairLiveAtrPips(posSym);
      if(pairAtrPips <= 0.0)
         pairAtrPips = refSlPips * 0.50;

      double targetSL          = currentSL;
      string modTag            = "AUTO SL+";

      if(posType == POSITION_TYPE_BUY)
      {
         // Stage 1: Early Risk Defense (reduce risk by 65% when profit reaches 65% of initial TP1)
         if(InpEnableEarlyRiskCut && !alreadyInProfitSL && profitPips >= (effSLPlusTrigger * InpEarlyRiskCutPct))
         {
            double remLossPips = MathMax(5.0, refSlPips * InpEarlyRiskRemainPct);
            double earlySL     = NormalizePrice(posSym, openPrice - PipsToPrice(posSym, remLossPips));
            if(earlySL > targetSL + minTrailStep && earlySL <= tick.bid - minStopDist)
            {
               targetSL = earlySL;
               modTag   = "EARLY RISK-CUT";
            }
         }

         // Stage 2 & 3: Auto SL+ on TP1 Hit + Stepped / ATR Trailing Stop
         if(InpEnableAutoSLPlus)
         {
            bool tp1Hit = false;
            if(InpSLPlusOnTP1Hit && !isLayer1 && !alreadyInProfitSL && !HasOpenLayer1ForSymbol(posSym, posType))
               tp1Hit = HasLayer1ClosedInProfitTP(posSym, posType, posOpenTime);

            bool slPlusReady = alreadyInProfitSL ||
                               (InpSLPlusOnTP1Hit ? (!isLayer1 && (tp1Hit || profitPips >= effSLPlusTrigger))
                                                  : (profitPips >= effSLPlusTrigger));
            if(slPlusReady)
            {
               double propFloorPips   = (InpSLPlusMinLockPctTP1 > 0.0) ? MathRound(effSLPlusTrigger * InpSLPlusMinLockPctTP1) : 0.0;
               double baseSlPlusFloor = MathMax(InpSLPlusDistancePips, propFloorPips);
               double desiredLockPips = baseSlPlusFloor;
               if(InpEnableStepTrailingL2 && !isLayer1)
               {
                  if(profitPips >= effSLPlusTrigger * 1.25)
                     desiredLockPips = MathMax(desiredLockPips, effSLPlusTrigger * 0.55);
                  if(profitPips >= effSLPlusTrigger * 1.50)
                     desiredLockPips = MathMax(desiredLockPips, effSLPlusTrigger * 0.85);
                  if(profitPips >= effSLPlusTrigger * 1.80)
                     desiredLockPips = MathMax(desiredLockPips, effSLPlusTrigger * 1.15);

                  if(profitPips >= effSLPlusTrigger * 1.15)
                  {
                     double trailGap = MathMax(refSlPips * 0.45, MathMin(refSlPips * 0.90, pairAtrPips * InpTrailAtrMultiplier));
                     double atrLock  = profitPips - trailGap;
                     if(atrLock > desiredLockPips)
                        desiredLockPips = atrLock;
                  }
               }

               double candSL  = NormalizePrice(posSym, openPrice + PipsToPrice(posSym, desiredLockPips));
               double reqGain = alreadyInProfitSL ? minTrailStep : (tickSize * 0.5);
               if(candSL > targetSL + reqGain && candSL <= tick.bid - minStopDist)
               {
                  targetSL = candSL;
                  modTag   = (desiredLockPips > baseSlPlusFloor + 1.0) ? "STEP/ATR TRAIL" : "AUTO SL+";
               }
            }
         }
      }
      else if(posType == POSITION_TYPE_SELL)
      {
         // Stage 1: Early Risk Defense
         if(InpEnableEarlyRiskCut && !alreadyInProfitSL && profitPips >= (effSLPlusTrigger * InpEarlyRiskCutPct))
         {
            double remLossPips = MathMax(5.0, refSlPips * InpEarlyRiskRemainPct);
            double earlySL     = NormalizePrice(posSym, openPrice + PipsToPrice(posSym, remLossPips));
            if(earlySL > 0.0 && earlySL < targetSL - minTrailStep && earlySL >= tick.ask + minStopDist)
            {
               targetSL = earlySL;
               modTag   = "EARLY RISK-CUT";
            }
         }

         // Stage 2 & 3: Auto SL+ on TP1 Hit + Stepped / ATR Trailing Stop
         if(InpEnableAutoSLPlus)
         {
            bool tp1Hit = false;
            if(InpSLPlusOnTP1Hit && !isLayer1 && !alreadyInProfitSL && !HasOpenLayer1ForSymbol(posSym, posType))
               tp1Hit = HasLayer1ClosedInProfitTP(posSym, posType, posOpenTime);

            bool slPlusReady = alreadyInProfitSL ||
                               (InpSLPlusOnTP1Hit ? (!isLayer1 && (tp1Hit || profitPips >= effSLPlusTrigger))
                                                  : (profitPips >= effSLPlusTrigger));
            if(slPlusReady)
            {
               double propFloorPips   = (InpSLPlusMinLockPctTP1 > 0.0) ? MathRound(effSLPlusTrigger * InpSLPlusMinLockPctTP1) : 0.0;
               double baseSlPlusFloor = MathMax(InpSLPlusDistancePips, propFloorPips);
               double desiredLockPips = baseSlPlusFloor;
               if(InpEnableStepTrailingL2 && !isLayer1)
               {
                  if(profitPips >= effSLPlusTrigger * 1.25)
                     desiredLockPips = MathMax(desiredLockPips, effSLPlusTrigger * 0.55);
                  if(profitPips >= effSLPlusTrigger * 1.50)
                     desiredLockPips = MathMax(desiredLockPips, effSLPlusTrigger * 0.85);
                  if(profitPips >= effSLPlusTrigger * 1.80)
                     desiredLockPips = MathMax(desiredLockPips, effSLPlusTrigger * 1.15);

                  if(profitPips >= effSLPlusTrigger * 1.15)
                  {
                     double trailGap = MathMax(refSlPips * 0.45, MathMin(refSlPips * 0.90, pairAtrPips * InpTrailAtrMultiplier));
                     double atrLock  = profitPips - trailGap;
                     if(atrLock > desiredLockPips)
                        desiredLockPips = atrLock;
                  }
               }

               double candSL  = NormalizePrice(posSym, openPrice - PipsToPrice(posSym, desiredLockPips));
               double reqGain = alreadyInProfitSL ? minTrailStep : (tickSize * 0.5);
               if(candSL > 0.0 && candSL < targetSL - reqGain && candSL >= tick.ask + minStopDist)
               {
                  targetSL = candSL;
                  modTag   = (desiredLockPips > baseSlPlusFloor + 1.0) ? "STEP/ATR TRAIL" : "AUTO SL+";
               }
            }
         }
      }

      bool needModify = (posType == POSITION_TYPE_BUY)
                        ? (targetSL > currentSL + tickSize * 0.5)
                        : (targetSL > 0.0 && targetSL < currentSL - tickSize * 0.5);

      if(needModify)
      {
         if(g_trade.PositionModify(ticket, targetSL, currentTP))
         {
            g_lastModifyErr = 0;
            if(InpVerboseLogs)
            {
               double lockedPips = (posType == POSITION_TYPE_BUY) ? PriceToPips(posSym, targetSL - openPrice)
                                                                 : PriceToPips(posSym, openPrice - targetSL);
               PrintFormat("[%s] %s Ticket #%I64u | Entry=%s | Float=%+.1fp | Lock=%+.1fp | SL %s -> %s",
                           modTag, posSym, ticket,
                           DoubleToString(openPrice, symDigits),
                           profitPips, lockedPips,
                           DoubleToString(currentSL, symDigits), DoubleToString(targetSL, symDigits));
            }
         }
         else
         {
            g_lastModifyErr = TimeCurrent();
         }
      }
   }
}

//+------------------------------------------------------------------+
//| VPS Hub Read-Only Telemetry & Closed Trade History Bridge (v4.12)|
//+------------------------------------------------------------------+
string JsonEscapeStr(const string src)
{
   string out = src;
   StringReplace(out, "\\", "\\\\");
   StringReplace(out, "\"", "\\\"");
   StringReplace(out, "\r", " ");
   StringReplace(out, "\n", " ");
   StringReplace(out, "\t", " ");
   return out;
}

string CsvCleanField(const string src)
{
   string out = src;
   StringReplace(out, ";", ",");
   StringReplace(out, "\r", " ");
   StringReplace(out, "\n", " ");
   return out;
}

bool DetectCentAccount(const string acctCcy, const string acctServer, const string acctName)
{
   string c = acctCcy;
   string s = acctServer;
   string n = acctName;
   StringToUpper(c);
   StringToUpper(s);
   StringToUpper(n);
   if(StringFind(c, "USC") >= 0 || StringFind(c, "CENT") >= 0 || StringFind(c, "EUC") >= 0)
      return true;
   if(StringFind(s, "CENT") >= 0 || StringFind(n, "CENT") >= 0)
      return true;
   // Broker suffix .vxc on Valetax Cent accounts uses cent units
   string symU = _Symbol;
   StringToUpper(symU);
   if(StringFind(symU, ".VXC") >= 0 || StringFind(symU, "CENT") >= 0)
      return true;
   return false;
}

void ExportClosedHistoryCSV(const bool forceWrite)
{
   if(MQLInfoInteger(MQL_OPTIMIZATION) || MQLInfoInteger(MQL_TESTER))
      return;

   datetime nowUtc = TimeGMT();
   if(!forceWrite && !g_historyDirty && (nowUtc - g_lastHistoryExport) < 30)
      return;

   datetime nowSrv = TimeCurrent();
   if(!HistorySelect(0, nowSrv + 86400))
      return;

   int totalDeals = HistoryDealsTotal();
   if(!forceWrite && !g_historyDirty && totalDeals == g_lastExportedDeals && (nowUtc - g_lastHistoryExport) < 120)
      return;

   g_lastHistoryExport = nowUtc;
   g_lastExportedDeals = totalDeals;
   g_historyDirty      = false;

   ulong    inPosIds[];
   datetime inTimes[];
   double   inPrices[];
   long     inTypes[];
   string   inComments[];
   ulong    inMagics[];
   int      inCount = 0;

   for(int i = 0; i < totalDeals; i++)
   {
      ulong dealTicket = HistoryDealGetTicket(i);
      if(dealTicket == 0) continue;
      long dType = HistoryDealGetInteger(dealTicket, DEAL_TYPE);
      if(dType != DEAL_TYPE_BUY && dType != DEAL_TYPE_SELL) continue;
      ENUM_DEAL_ENTRY entryType = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(dealTicket, DEAL_ENTRY);
      if(entryType != DEAL_ENTRY_IN) continue;
      ulong posId = (ulong)HistoryDealGetInteger(dealTicket, DEAL_POSITION_ID);
      if(posId == 0) continue;

      ArrayResize(inPosIds,   inCount + 1, 128);
      ArrayResize(inTimes,    inCount + 1, 128);
      ArrayResize(inPrices,   inCount + 1, 128);
      ArrayResize(inTypes,    inCount + 1, 128);
      ArrayResize(inComments, inCount + 1, 128);
      ArrayResize(inMagics,   inCount + 1, 128);

      inPosIds[inCount] = posId;
      inTimes[inCount]  = (datetime)HistoryDealGetInteger(dealTicket, DEAL_TIME);
      inPrices[inCount] = HistoryDealGetDouble(dealTicket, DEAL_PRICE);
      inTypes[inCount]  = dType;
      inMagics[inCount] = (ulong)HistoryDealGetInteger(dealTicket, DEAL_MAGIC);
      string cmt        = HistoryDealGetString(dealTicket, DEAL_COMMENT);
      if(cmt == "")
      {
         ulong ordId = (ulong)HistoryDealGetInteger(dealTicket, DEAL_ORDER);
         if(ordId > 0)
            cmt = HistoryOrderGetString(ordId, ORDER_COMMENT);
      }
      inComments[inCount] = cmt;
      inCount++;
   }

   string tmpFile = CLOSED_HISTORY_FILE + ".tmp";
   int h = FileOpen(tmpFile, FILE_WRITE | FILE_TXT | FILE_ANSI);
   if(h == INVALID_HANDLE)
      return;

   FileWriteString(h, "PositionID;DealTicket;OpenTime;CloseTime;Symbol;Direction;Volume;OpenPrice;ClosePrice;Pips;Profit;Swap;Commission;Fee;NetPL;ExitReason;Magic;IsEA;Method;EntryScore;Comment\n");

   for(int i = 0; i < totalDeals; i++)
   {
      ulong dealTicket = HistoryDealGetTicket(i);
      if(dealTicket == 0) continue;
      long dType = HistoryDealGetInteger(dealTicket, DEAL_TYPE);
      if(dType != DEAL_TYPE_BUY && dType != DEAL_TYPE_SELL) continue;
      ENUM_DEAL_ENTRY entryType = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(dealTicket, DEAL_ENTRY);
      if(entryType != DEAL_ENTRY_OUT && entryType != DEAL_ENTRY_INOUT && entryType != DEAL_ENTRY_OUT_BY)
         continue;

      ulong    posId      = (ulong)HistoryDealGetInteger(dealTicket, DEAL_POSITION_ID);
      string   sym        = HistoryDealGetString(dealTicket, DEAL_SYMBOL);
      datetime closeTime  = (datetime)HistoryDealGetInteger(dealTicket, DEAL_TIME);
      double   closePrice = HistoryDealGetDouble(dealTicket, DEAL_PRICE);
      double   vol        = HistoryDealGetDouble(dealTicket, DEAL_VOLUME);
      double   profit     = HistoryDealGetDouble(dealTicket, DEAL_PROFIT);
      double   swap       = HistoryDealGetDouble(dealTicket, DEAL_SWAP);
      double   comm       = HistoryDealGetDouble(dealTicket, DEAL_COMMISSION);
      double   fee        = HistoryDealGetDouble(dealTicket, DEAL_FEE);
      double   netPL      = profit + swap + comm + fee;
      ulong    magic      = (ulong)HistoryDealGetInteger(dealTicket, DEAL_MAGIC);
      ENUM_DEAL_REASON rsn = (ENUM_DEAL_REASON)HistoryDealGetInteger(dealTicket, DEAL_REASON);

      int inIdx = -1;
      for(int m = 0; m < inCount; m++)
      {
         if(inPosIds[m] == posId)
         {
            inIdx = m;
            break;
         }
      }

      datetime openTime   = (inIdx >= 0) ? inTimes[inIdx]  : closeTime;
      double   openPrice  = (inIdx >= 0) ? inPrices[inIdx] : closePrice;
      long     openType   = (inIdx >= 0) ? inTypes[inIdx]  : (dType == DEAL_TYPE_SELL ? DEAL_TYPE_BUY : DEAL_TYPE_SELL);
      string   openCmt    = (inIdx >= 0) ? inComments[inIdx] : HistoryDealGetString(dealTicket, DEAL_COMMENT);
      if(magic == 0 && inIdx >= 0)
         magic = inMagics[inIdx];

      string dirStr = (openType == DEAL_TYPE_BUY) ? "BUY" : "SELL";
      int    digits = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
      if(digits <= 0 || digits > 8) digits = 2;

      double priceDiff = (openType == DEAL_TYPE_BUY) ? (closePrice - openPrice) : (openPrice - closePrice);
      double pips      = (inIdx >= 0 && openPrice > 0.0) ? PriceToPips(sym, priceDiff) : 0.0;

      string reasonStr = "OTHER";
      if(rsn == DEAL_REASON_TP)
         reasonStr = "TP";
      else if(rsn == DEAL_REASON_SL)
         reasonStr = (netPL >= 0.0) ? "SL+" : "SL";
      else if(rsn == DEAL_REASON_EXPERT)
         reasonStr = "EA_CLOSE";
      else if(rsn == DEAL_REASON_CLIENT || rsn == DEAL_REASON_MOBILE || rsn == DEAL_REASON_WEB)
         reasonStr = "MANUAL";
      else if(rsn == DEAL_REASON_SO)
         reasonStr = "STOP_OUT";

      bool   isEa   = (magic == InpMagicNumber);
      string method = "";
      int    score  = 0;
      if(isEa)
         ParseEntryCommentMethodScore(openCmt, method, score);
      else
         method = "MANUAL";

      string line = StringFormat("%I64u;%I64u;%s;%s;%s;%s;%.2f;%s;%s;%.1f;%.2f;%.2f;%.2f;%.2f;%.2f;%s;%I64u;%d;%s;%d;%s\n",
                                 posId, dealTicket,
                                 TimeToString(openTime, TIME_DATE | TIME_SECONDS),
                                 TimeToString(closeTime, TIME_DATE | TIME_SECONDS),
                                 CsvCleanField(sym), dirStr, vol,
                                 DoubleToString(openPrice, digits),
                                 DoubleToString(closePrice, digits),
                                 pips, profit, swap, comm, fee, netPL,
                                 reasonStr, magic, (isEa ? 1 : 0),
                                 CsvCleanField(method), score,
                                 CsvCleanField(openCmt));
      FileWriteString(h, line);
   }

   FileClose(h);
   FileMove(tmpFile, 0, CLOSED_HISTORY_FILE, FILE_REWRITE);
}

//+------------------------------------------------------------------+
//| Remote Control File Bridge (VPS Hub -> MT5 EA Live Toggle)       |
//+------------------------------------------------------------------+
void SyncRemoteControlFile(bool forceNow = false)
{
   if(MQLInfoInteger(MQL_OPTIMIZATION) || MQLInfoInteger(MQL_TESTER))
      return;

   datetime nowUtc = TimeGMT();
   if(!forceNow && (nowUtc - g_lastControlPoll) < 2)
      return;
   g_lastControlPoll = nowUtc;

   if(!FileIsExist(REMOTE_CONTROL_FILE))
      return;

   int h = FileOpen(REMOTE_CONTROL_FILE, FILE_READ | FILE_TXT | FILE_ANSI | FILE_SHARE_READ);
   if(h == INVALID_HANDLE)
      return;

   string content = "";
   while(!FileIsEnding(h))
      content += FileReadString(h) + "\n";
   FileClose(h);

   int keyPos = StringFind(content, "\"circuitBreakerEnabled\"");
   if(keyPos >= 0)
   {
      string tail = StringSubstr(content, keyPos + 23, 32);
      StringToLower(tail);
      bool hasFalse = (StringFind(tail, "false") >= 0);
      bool hasTrue  = (StringFind(tail, "true") >= 0);
      if(hasFalse || hasTrue)
      {
         bool desired = hasTrue && !hasFalse;
         if(desired != g_circuitBreakerEnabled)
         {
            g_circuitBreakerEnabled = desired;
            if(!g_circuitBreakerEnabled)
            {
               g_dailyStats.circuitBreakerUntil = 0;
               g_dailyStats.consecGlobalSLToday = 0;
               Print("[CONTROL] Circuit Breaker DIMATIKAN dari VPS Hub -> Jeda direset, bot siap entry kembali.");
            }
            else
            {
               Print("[CONTROL] Circuit Breaker DIAKTIFKAN kembali dari VPS Hub.");
            }
            g_telemetryDirty = true;
         }
         else if(!g_circuitBreakerEnabled && g_dailyStats.circuitBreakerUntil > 0)
         {
            g_dailyStats.circuitBreakerUntil = 0;
            g_dailyStats.consecGlobalSLToday = 0;
            g_telemetryDirty = true;
         }
      }
   }

   int mlPos = StringFind(content, "\"mlShadowMode\"");
   if(mlPos >= 0)
   {
      string mlTail = StringSubstr(content, mlPos + 14, 32);
      StringToLower(mlTail);
      bool mlFalse = (StringFind(mlTail, "false") >= 0);
      bool mlTrue  = (StringFind(mlTail, "true") >= 0);
      if(mlFalse || mlTrue)
      {
         bool desiredShadow = mlTrue && !mlFalse;
         if(desiredShadow != g_mlShadowMode)
         {
            g_mlShadowMode = desiredShadow;
            PrintFormat("[CONTROL] Layer-2 ML Filter diubah dari VPS Hub -> %s (%s)",
                        (g_mlShadowMode ? "SHADOW MODE (Audit Saja)" : "ACTIVE MODE (Veto Sinyal Berisiko)"),
                        g_mlState.modelName);
            g_telemetryDirty = true;
         }
      }
   }
}

void ExportLiveTelemetry(const string sessionMsg, const string globalGuardMsg, const bool forceWrite)
{
   if(MQLInfoInteger(MQL_OPTIMIZATION) || MQLInfoInteger(MQL_TESTER))
      return;

   datetime nowUtc = TimeGMT();
   if(!forceWrite && !g_telemetryDirty && (nowUtc - g_lastTelemetryWrite) < 3)
      return;

   g_lastTelemetryWrite = nowUtc;
   g_telemetryDirty     = false;

   string   acctCcy    = AccountInfoString(ACCOUNT_CURRENCY);
   string   acctServer = AccountInfoString(ACCOUNT_SERVER);
   string   acctName   = AccountInfoString(ACCOUNT_NAME);
   long     acctLogin  = AccountInfoInteger(ACCOUNT_LOGIN);
   long     acctLev    = AccountInfoInteger(ACCOUNT_LEVERAGE);
   double   balance    = AccountInfoDouble(ACCOUNT_BALANCE);
   double   equity     = AccountInfoDouble(ACCOUNT_EQUITY);
   double   floating   = AccountInfoDouble(ACCOUNT_PROFIT);
   double   margin     = AccountInfoDouble(ACCOUNT_MARGIN);
   double   freeMargin = AccountInfoDouble(ACCOUNT_MARGIN_FREE);
   double   marginLvl  = AccountInfoDouble(ACCOUNT_MARGIN_LEVEL);
   bool     isCent     = DetectCentAccount(acctCcy, acctServer, acctName);
   datetime nowSrv     = TimeCurrent();
   long     srvOffset  = (long)nowSrv - (long)nowUtc;

   string tmpFile = LIVE_TELEMETRY_FILE + ".tmp";
   int h = FileOpen(tmpFile, FILE_WRITE | FILE_TXT | FILE_ANSI);
   if(h == INVALID_HANDLE)
      return;

   FileWriteString(h, "{\n");
   FileWriteString(h, StringFormat("  \"schemaVersion\": 1,\n  \"eaName\": \"MultiPair_SmartFiboNews_EA\",\n  \"eaVersion\": \"4.26\",\n  \"magicNumber\": %I64u,\n  \"updatedAtUtc\": %I64d,\n  \"serverTime\": \"%s\",\n  \"serverOffsetSec\": %I64d,\n",
                                   InpMagicNumber, (long)nowUtc,
                                   TimeToString(nowSrv, TIME_DATE | TIME_SECONDS), srvOffset));
   FileWriteString(h, StringFormat("  \"interMarket\": {\n    \"usdStrength\": %.4f,\n    \"crossAtrRatio\": %.4f\n  },\n",
                                   g_interMarketUsdStrength, g_interMarketCrossAtrRatio));

   FileWriteString(h, StringFormat("  \"account\": {\n    \"login\": %I64d,\n    \"server\": \"%s\",\n    \"name\": \"%s\",\n    \"currency\": \"%s\",\n    \"isCent\": %s,\n    \"leverage\": %I64d,\n    \"balance\": %.2f,\n    \"equity\": %.2f,\n    \"floatingPL\": %.2f,\n    \"margin\": %.2f,\n    \"freeMargin\": %.2f,\n    \"marginLevel\": %.2f,\n    \"tradeAllowed\": %s,\n    \"algoAllowed\": %s\n  },\n",
                                   acctLogin, JsonEscapeStr(acctServer), JsonEscapeStr(acctName),
                                   JsonEscapeStr(acctCcy), (isCent ? "true" : "false"), acctLev,
                                   balance, equity, floating, margin, freeMargin, marginLvl,
                                   (AccountInfoInteger(ACCOUNT_TRADE_ALLOWED) ? "true" : "false"),
                                   (IsTerminalTradingAllowed() ? "true" : "false")));

   int    effMaxConsecSLJson = IsWeekendNow() ? MathMin(InpMaxConsecGlobalLoss, 2) : InpMaxConsecGlobalLoss;
   double effDailyMaxLossJson = GetEffectiveDailyMaxLossAmount();
   double baseCapJson         = GetRiskCapitalBase();
   double openRiskMoneyJson   = ComputeTotalOpenRiskMoney();
   double openRiskPctJson     = (baseCapJson > 0.0) ? (openRiskMoneyJson / baseCapJson * 100.0) : 0.0;
   FileWriteString(h, StringFormat("  \"bot\": {\n    \"sessionMsg\": \"%s\",\n    \"globalGuardMsg\": \"%s\",\n    \"modeSantai\": %s,\n    \"profitTargetReached\": %s,\n    \"lossLimitReached\": %s,\n    \"circuitBreakerEnabled\": %s,\n    \"circuitBreakerUntil\": %I64d,\n    \"consecGlobalSLToday\": %d,\n    \"maxConsecGlobalSL\": %d,\n    \"entriesToday\": %d,\n    \"realizedPLToday\": %.2f,\n    \"floatingPLToday\": %.2f,\n    \"totalPLToday\": %.2f,\n    \"peakPLToday\": %.2f,\n    \"dailyMinTarget\": %.2f,\n    \"dailyMaxTarget\": %.2f,\n    \"dailyMaxLoss\": %.2f,\n    \"entryLayers\": %d,\n    \"lotPerLayer\": %.2f,\n    \"riskBasedLot\": %s,\n    \"riskPctPerTrade\": %.2f,\n    \"maxRiskPctPerTrade\": %.2f,\n    \"maxTotalOpenRiskPct\": %.2f,\n    \"openRiskPct\": %.2f,\n    \"strategyGateEnabled\": %s,\n    \"tpL1Pips\": %.1f,\n    \"tpL2Pips\": %.1f,\n    \"slMode\": \"%s\",\n    \"slPips\": %.1f,\n    \"dynamicPairSLTP\": %s,\n    \"slPlusOnTP1\": %s\n  },\n",
                                   JsonEscapeStr(sessionMsg), JsonEscapeStr(globalGuardMsg),
                                   (g_dailyStats.minTargetReached ? "true" : "false"),
                                   (g_dailyStats.profitTargetReached ? "true" : "false"),
                                   (g_dailyStats.lossLimitReached ? "true" : "false"),
                                   (g_circuitBreakerEnabled ? "true" : "false"),
                                   (long)ServerTimeToUtc(g_dailyStats.circuitBreakerUntil),
                                   g_dailyStats.consecGlobalSLToday,
                                   effMaxConsecSLJson,
                                   g_dailyStats.entriesToday,
                                   g_dailyStats.realizedPLToday,
                                   g_dailyStats.floatingPLNow,
                                   g_dailyStats.totalPLToday,
                                   g_dailyStats.peakPLToday,
                                   InpDailyMinProfitTarget, InpDailyProfitTarget, effDailyMaxLossJson,
                                   InpEntryLayers, InpLotPerLayer,
                                   (InpUseRiskBasedLot ? "true" : "false"),
                                   InpRiskPercentPerTrade, InpMaxRiskPercentPerTrade,
                                   InpMaxTotalOpenRiskPct, openRiskPctJson,
                                   (InpEnableStrategyGate ? "true" : "false"),
                                   InpTakeProfitPipsL1, InpTakeProfitPipsL2,
                                   (InpUseDynamicPairSLTP ? "DYNAMIC_PIPS" : "FIXED_PIPS"),
                                   InpStopLossPips,
                                   (InpUseDynamicPairSLTP ? "true" : "false"),
                                   (InpSLPlusOnTP1Hit ? "true" : "false")));

   double telemetryMlMinProb = (g_mlState.available && g_mlState.isFresh && g_mlState.effectiveMinWinProb >= 0.45 && g_mlState.effectiveMinWinProb <= 0.78)
                               ? g_mlState.effectiveMinWinProb
                               : InpMLMinWinProb;
   FileWriteString(h, StringFormat("  \"mlEngine\": {\n    \"enabled\": %s,\n    \"shadowMode\": %s,\n    \"available\": %s,\n    \"isFresh\": %s,\n    \"phase\": \"%s\",\n    \"modelName\": \"%s\",\n    \"sampleCount\": %d,\n    \"targetSamples\": %d,\n    \"cvAcc\": %.4f,\n    \"cvAuc\": %.4f,\n    \"baselineWr\": %.4f,\n    \"simFilteredWr\": %.4f,\n    \"shadowEvaluated\": %d,\n    \"shadowAcc\": %.4f,\n    \"shadowLiftPct\": %.2f,\n    \"shadowNetPlLift\": %.2f,\n    \"readyToPromote\": %s,\n    \"minWinProb\": %.4f,\n    \"baseMinWinProb\": %.4f,\n    \"regimeConsecSL\": %d\n  },\n",
                                   (InpEnableMLBridge ? "true" : "false"),
                                   (g_mlShadowMode ? "true" : "false"),
                                   (g_mlState.available ? "true" : "false"),
                                   (g_mlState.isFresh ? "true" : "false"),
                                   JsonEscapeStr(g_mlState.phase),
                                   JsonEscapeStr(g_mlState.modelName),
                                   g_mlState.sampleCount,
                                   g_mlState.targetSamples,
                                   g_mlState.cvAcc,
                                   g_mlState.cvAuc,
                                   g_mlState.baselineWr,
                                   g_mlState.simFilteredWr,
                                   g_mlState.shadowEvaluated,
                                   g_mlState.shadowAcc,
                                   g_mlState.shadowLiftPct,
                                   g_mlState.shadowNetPlLift,
                                   (g_mlState.readyToPromote ? "true" : "false"),
                                   telemetryMlMinProb,
                                   InpMLMinWinProb,
                                   g_mlState.regimeConsecSL));

   // Open Positions (all positions on account, tagged with isEa)
   FileWriteString(h, "  \"openPositions\": [\n");
   int posTotal = PositionsTotal();
   int writtenPos = 0;
   for(int i = 0; i < posTotal; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;

      string posSym = PositionGetString(POSITION_SYMBOL);
      MqlTick t;
      bool hasTick = SymbolInfoTick(posSym, t);
      ENUM_POSITION_TYPE pType = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
      ulong    magic     = (ulong)PositionGetInteger(POSITION_MAGIC);
      bool     isEa      = (magic == InpMagicNumber);
      double   openP     = PositionGetDouble(POSITION_PRICE_OPEN);
      double   curP      = hasTick ? ((pType == POSITION_TYPE_BUY) ? t.bid : t.ask) : PositionGetDouble(POSITION_PRICE_CURRENT);
      double   slP       = PositionGetDouble(POSITION_SL);
      double   tpP       = PositionGetDouble(POSITION_TP);
      double   vol       = PositionGetDouble(POSITION_VOLUME);
      double   profit    = PositionGetDouble(POSITION_PROFIT);
      double   swap      = PositionGetDouble(POSITION_SWAP);
      double   netPL     = profit + swap;
      datetime openTime  = (datetime)PositionGetInteger(POSITION_TIME);
      string   cmt       = PositionGetString(POSITION_COMMENT);

      int digits = (int)SymbolInfoInteger(posSym, SYMBOL_DIGITS);
      if(digits <= 0 || digits > 8) digits = 2;

      double floatP = (pType == POSITION_TYPE_BUY) ? PriceToPips(posSym, curP - openP)
                                                   : PriceToPips(posSym, openP - curP);
      double lockP  = 0.0;
      if(slP > 0.0)
         lockP = (pType == POSITION_TYPE_BUY) ? PriceToPips(posSym, slP - openP)
                                              : PriceToPips(posSym, openP - slP);
      bool slProt = (slP > 0.0 && lockP > 0.0);

      string method = "";
      int    score  = 0;
      if(isEa)
         ParseEntryCommentMethodScore(cmt, method, score);
      else
         method = "MANUAL";

      if(writtenPos > 0) FileWriteString(h, ",\n");
      FileWriteString(h, StringFormat("    {\"ticket\": %I64u, \"symbol\": \"%s\", \"type\": \"%s\", \"volume\": %.2f, \"openPrice\": %s, \"currentPrice\": %s, \"sl\": %s, \"tp\": %s, \"pips\": %.1f, \"slLockPips\": %.1f, \"slProtected\": %s, \"profit\": %.2f, \"swap\": %.2f, \"netProfit\": %.2f, \"openTime\": \"%s\", \"openTimeUtc\": %I64d, \"magic\": %I64u, \"isEa\": %s, \"method\": \"%s\", \"score\": %d, \"comment\": \"%s\"}",
                                      ticket, JsonEscapeStr(posSym),
                                      (pType == POSITION_TYPE_BUY ? "BUY" : "SELL"),
                                      vol,
                                      DoubleToString(openP, digits),
                                      DoubleToString(curP, digits),
                                      DoubleToString(slP, digits),
                                      DoubleToString(tpP, digits),
                                      floatP, lockP, (slProt ? "true" : "false"),
                                      profit, swap, netPL,
                                      TimeToString(openTime, TIME_DATE | TIME_SECONDS),
                                      (long)openTime - srvOffset,
                                      magic, (isEa ? "true" : "false"),
                                      JsonEscapeStr(method), score, JsonEscapeStr(cmt)));
      writtenPos++;
   }
   FileWriteString(h, "\n  ],\n");

   // Monitored Pairs Scanner Matrix
   FileWriteString(h, "  \"pairs\": [\n");
   for(int p = 0; p < g_pairCount; p++)
   {
      SignalEvaluation   ev  = g_pairs[p].eval;
      PairLearningMemory lrn = g_pairs[p].learn;
      int reqS = GetPairRequiredScore(g_pairs[p]);

      int    openCnt = 0;
      double openPL  = 0.0;
      for(int j = 0; j < posTotal; j++)
      {
         ulong tk = PositionGetTicket(j);
         if(tk == 0) continue;
         if((ulong)PositionGetInteger(POSITION_MAGIC) != InpMagicNumber) continue;
         if(PositionGetString(POSITION_SYMBOL) == g_pairs[p].symbol)
         {
            openCnt++;
            openPL += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
         }
      }

      if(p > 0) FileWriteString(h, ",\n");
      FileWriteString(h, StringFormat("    {\"symbol\": \"%s\", \"baseCcy\": \"%s\", \"quoteCcy\": \"%s\", \"scanTF\": \"%s\", \"mtfSummary\": \"%s\", \"htfTrend\": \"%s\", \"ltfStructure\": \"%s\", \"buyScore\": %d, \"sellScore\": %d, \"requiredScore\": %d, \"buyMethod\": \"%s\", \"sellMethod\": \"%s\", \"buyMethodValid\": %s, \"sellMethodValid\": %s, \"spreadPips\": %.2f, \"atrPips\": %.1f, \"atrRatio\": %.2f, \"emaDistAtr\": %.2f, \"wickRatio\": %.2f, \"rsi\": %.1f, \"adx\": %.1f, ",
                                      JsonEscapeStr(g_pairs[p].symbol),
                                      JsonEscapeStr(g_pairs[p].baseCcy),
                                      JsonEscapeStr(g_pairs[p].quoteCcy),
                                      JsonEscapeStr(ev.scanTfLabel),
                                      JsonEscapeStr(ev.mtfSummary),
                                      JsonEscapeStr(ev.htfTrend),
                                      JsonEscapeStr(ev.ltfStructure),
                                      ev.buyScore, ev.sellScore, reqS,
                                      JsonEscapeStr(ev.buyMethodName),
                                      JsonEscapeStr(ev.sellMethodName),
                                      (ev.buyMethodValid ? "true" : "false"),
                                      (ev.sellMethodValid ? "true" : "false"),
                                      ev.spreadPips, ev.atrPips, ev.atrRatio,
                                      ev.emaDistAtr, ev.wickRatio,
                                      ev.rsiVal, ev.adxVal));
      FileWriteString(h, StringFormat("\"snrLabel\": \"%s\", \"fiboLabel\": \"%s\", \"newsBias\": \"%s\", \"newsBiasScore\": %d, \"inNewsWindow\": %s, \"xauNewsReady\": %s, \"newsBlocked\": %s, \"statusNote\": \"%s\", \"openCount\": %d, \"openFloatingPL\": %.2f, \"aiWins\": %d, \"aiLosses\": %d, \"adaptiveMinScore\": %d, \"blockSoloBreak\": %s, \"requireFiboZone\": %s, \"mlBuyProb\": %.4f, \"mlSellProb\": %.4f, \"lastLesson\": \"%s\"}",
                                      JsonEscapeStr(ev.snr.label),
                                      JsonEscapeStr(ev.fibo.label),
                                      JsonEscapeStr(ev.news.biasLabel),
                                      ev.news.biasScore,
                                      (ev.news.inNewsWindow ? "true" : "false"),
                                      (ev.news.postReleaseReady ? "true" : "false"),
                                      (ev.news.blocked ? "true" : "false"),
                                      JsonEscapeStr(ev.statusNote),
                                      openCnt, openPL,
                                      lrn.wins, lrn.losses, lrn.adaptiveMinScore,
                                      (lrn.blockSoloBreak ? "true" : "false"),
                                      (lrn.requireFiboZone ? "true" : "false"),
                                      g_pairs[p].mlBuyProb, g_pairs[p].mlSellProb,
                                      JsonEscapeStr(lrn.lastLesson)));
   }
   FileWriteString(h, "\n  ]\n}\n");
   FileClose(h);
   FileMove(tmpFile, 0, LIVE_TELEMETRY_FILE, FILE_REWRITE);
}

//+------------------------------------------------------------------+
//| Render Multi-Pair + SnR + Fibonacci + Daily P/L Dashboard        |
//+------------------------------------------------------------------+
void UpdateDashboard(const string sessionMsg, const string globalGuardMsg, const bool forceRefresh)
{
   if(!InpShowDashboard || MQLInfoInteger(MQL_OPTIMIZATION))
      return;

   datetime now = TimeCurrent();
   if(!forceRefresh && g_lastUiUpdate == now)
      return;
   g_lastUiUpdate = now;

   string acctCcy = AccountInfoString(ACCOUNT_CURRENCY);
   int    openTot = CountTotalMyOpenPositions();

   bool   midTargetHit = (InpDailyMidProfitTarget > 0.0 &&
                          (g_dailyStats.totalPLToday >= InpDailyMidProfitTarget ||
                           g_dailyStats.peakPLToday  >= InpDailyMidProfitTarget));
   string minTargetTag = g_dailyStats.minTargetReached
                         ? StringFormat("TERCAPAI [%s -> Max +%.0f]", (midTargetHit ? "SANTAI S2" : "SANTAI S1"), InpDailyProfitTarget)
                         : StringFormat("BELUM (+%.2f / +%.0f)", g_dailyStats.totalPLToday, InpDailyMinProfitTarget);

   int totalLearnedWins   = 0;
   int totalLearnedLosses = 0;
   for(int p = 0; p < g_pairCount; p++)
   {
      totalLearnedWins   += g_pairs[p].learn.wins;
      totalLearnedLosses += g_pairs[p].learn.losses;
   }

   double dashEffLoss = GetEffectiveDailyMaxLossAmount();
   double dashCapBase = GetRiskCapitalBase();
   double dashOpenRsk = (dashCapBase > 0.0) ? (ComputeTotalOpenRiskMoney() / dashCapBase * 100.0) : 0.0;

   string txt = "";
   txt += "====================================================================\n";
   txt += "  MULTI-PAIR MASTER QUANT ENGINE (CORE v2 + EXP MODULES) v4.26\n";
   txt += "====================================================================\n";
   string dashFastM5 = (InpEnableXauFastMTF && InpEnableFastMtfBtcGbpJpy) ? "XAU+BTC+ETH+GBPJPY"
                       : (InpEnableXauFastMTF ? "XAU" : (InpEnableFastMtfBtcGbpJpy ? "BTC+ETH+GBPJPY" : "OFF"));
   string dashSizeStr = InpUseRiskBasedLot
                        ? StringFormat("RISK %.2f%% (Open %.1f/%.1f%%)", InpRiskPercentPerTrade, dashOpenRsk, InpMaxTotalOpenRiskPct)
                        : StringFormat("FIXED %.2f", InpLotPerLayer);
   txt += StringFormat("Mode & Entry : %d Pair | Fast M5: %s | Sizing: %s | StratGate=%s | Tiered=%s\n",
                       g_pairCount, dashFastM5, dashSizeStr, (InpEnableStrategyGate ? "ON" : "OFF"), (InpEnableTieredEntry ? "ON" : "OFF"));
   txt += StringFormat("SL/TP & Trail: Dynamic ATR (XAU=%s) | EarlyCut=%s | Step/ATR Trail=%s | USDGuard=%d | Sesi: %s\n",
                       (InpUseDynamicXauSLTP ? "ON" : "OFF"),
                       (InpEnableEarlyRiskCut ? "ON" : "OFF"),
                       (InpEnableStepTrailingL2 ? "ON" : "OFF"),
                       (InpEnableUsdCorrGuard ? InpMaxSameUsdDirPairs : 0), sessionMsg);
   txt += StringFormat("Target Harian: Total %+.2f %s (Closed %+.2f | Float %+.2f) | Min +%.0f (%s) | Max +%.0f / Loss -%.1f\n",
                       g_dailyStats.totalPLToday, acctCcy,
                       g_dailyStats.realizedPLToday, g_dailyStats.floatingPLNow,
                       InpDailyMinProfitTarget, minTargetTag,
                       InpDailyProfitTarget, dashEffLoss);
   txt += StringFormat("AI Learning  : Mandiri per-Pair (%d Win / %d Loss Closed) | Decay Harian + Jurnal CSV Aktif\n",
                       totalLearnedWins, totalLearnedLosses);
   if(InpEnableMLBridge)
   {
      string mlModeStr = g_mlShadowMode ? "SHADOW" : "ACTIVE";
      if(g_mlState.available && g_mlState.isFresh)
      {
         string shAccStr = (g_mlState.shadowEvaluated > 0)
                           ? StringFormat("%.1f%% (%+.1f%% WR, %d graded)", g_mlState.shadowAcc * 100.0, g_mlState.shadowLiftPct, g_mlState.shadowEvaluated)
                           : "Menunggu close";
         txt += StringFormat("AI Layer2 ML : [%s] %s (%d/%d) | Model=%s | AUC=%.2f | Shadow=%s%s\n",
                             mlModeStr, g_mlState.phase, g_mlState.sampleCount, g_mlState.targetSamples,
                             g_mlState.modelName, g_mlState.cvAuc, shAccStr,
                             (g_mlState.readyToPromote ? " [SIAP AKTIF!]" : ""));
      }
      else
      {
         txt += StringFormat("AI Layer2 ML : [%s] Menunggu ML Sidecar (Fail-Safe ke Layer 1 Aktif)\n", mlModeStr);
      }
   }

   if(globalGuardMsg != "")
      txt += StringFormat("STATUS GUARD : %s\n", globalGuardMsg);

   if(g_pairCount > 0)
   {
      SignalEvaluation ev0 = g_pairs[0].eval;
      txt += "--------------------------------------------------------------------\n";
      txt += StringFormat("Chart Aktif  : %s (%s/%s) [%s] | MTF: %s | Spread: %.2fp | ATR: %.1fp (%.2fx)\n",
                          g_pairs[0].symbol, g_pairs[0].baseCcy, g_pairs[0].quoteCcy,
                          ev0.scanTfLabel, ev0.mtfSummary,
                          ev0.spreadPips, ev0.atrPips, ev0.atrRatio);
      txt += StringFormat("Indikator    : RSI: %.1f | ADX: %.1f | SnR=%s (S:%s R:%s) | Fibo=%s\n",
                          ev0.rsiVal, ev0.adxVal, ev0.snr.label,
                          (ev0.snr.supportLevel > 0.0 ? DoubleToString(ev0.snr.supportLevel, _Digits) : "-"),
                          (ev0.snr.resistanceLevel > 0.0 ? DoubleToString(ev0.snr.resistanceLevel, _Digits) : "-"),
                          ev0.fibo.label);
      txt += StringFormat("News/Fund    : Bias=%s | Next=%s\n",
                          ev0.news.biasLabel,
                          (ev0.news.blocked ? ev0.news.blockReason : ev0.news.upcomingText));
   }

   txt += "--------------------------------------------------------------------\n";
   txt += "PAIR         | TREND | SnR              | FIBO            | B/S(MIN)  | AI LEARNED MEMORY / STATUS\n";
   for(int i = 0; i < g_pairCount; i++)
   {
      SignalEvaluation   ev  = g_pairs[i].eval;
      PairLearningMemory lrn = g_pairs[i].learn;
      int reqS = GetPairRequiredScore(g_pairs[i]);
      string snrShort   = StringSubstr(ev.snr.label, 0, 16);
      string fibShort   = StringSubstr(ev.fibo.label, 0, 15);
      string scoreCol   = StringFormat("%2d/%2d(%2d)", ev.buyScore, ev.sellScore, reqS);
      string learnBrief = (lrn.wins > 0 || lrn.losses > 0)
                          ? StringSubstr(lrn.lastLesson, 0, 32)
                          : StringSubstr(ev.statusNote, 0, 32);
      txt += StringFormat("%-12s | %-5s | %-16s | %-15s | %-9s | %s\n",
                          StringSubstr(g_pairs[i].symbol, 0, 12),
                          ev.htfTrend, snrShort, fibShort, scoreCol, learnBrief);
   }

   txt += "--------------------------------------------------------------------\n";
   txt += StringFormat("Posisi Aktif (%d Layer Terbuka):\n", openTot);
   if(openTot == 0)
   {
      txt += "  Tidak ada posisi terbuka (memindai semua pair secara simultan...)\n";
   }
   else
   {
      int shown = 0;
      for(int i = PositionsTotal() - 1; i >= 0 && shown < 8; i--)
      {
         ulong ticket = PositionGetTicket(i);
         if(ticket == 0) continue;
         if((ulong)PositionGetInteger(POSITION_MAGIC) != InpMagicNumber) continue;

         string posSym = PositionGetString(POSITION_SYMBOL);
         MqlTick t;
         if(!SymbolInfoTick(posSym, t)) continue;

         ENUM_POSITION_TYPE pType = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
         double openP = PositionGetDouble(POSITION_PRICE_OPEN);
         double slP   = PositionGetDouble(POSITION_SL);
         double vol   = PositionGetDouble(POSITION_VOLUME);
         double pl    = PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);

         double floatP = (pType == POSITION_TYPE_BUY) ? PriceToPips(posSym, t.bid - openP)
                                                      : PriceToPips(posSym, openP - t.ask);
         double lockP  = (pType == POSITION_TYPE_BUY) ? PriceToPips(posSym, slP - openP)
                                                      : PriceToPips(posSym, openP - slP);
         string slTag  = (lockP > 0.0) ? StringFormat("SL+(+%.1fp)", lockP) : StringFormat("SL(%.1fp)", lockP);

         txt += StringFormat("  #%I64u %s %s %.2f lot | %+.1fp (%+.2f %s) | %s\n",
                             ticket, posSym, (pType == POSITION_TYPE_BUY ? "BUY " : "SELL"),
                             vol, floatP, pl, acctCcy, slTag);
         shown++;
      }
      if(openTot > shown)
         txt += StringFormat("  ... +%d layer lainnya aktif dikelola Auto SL+\n", openTot - shown);
   }
   txt += "====================================================================";

   Comment(txt);
}

//+------------------------------------------------------------------+
//| Main Engine Loop (Invoked by Both OnTick & 1-Second OnTimer)     |
//+------------------------------------------------------------------+
void ProcessTradingEngine()
{
   // 1. Sync Remote Control (VPS Hub Circuit Breaker Toggle) & Update Daily P/L
   SyncRemoteControlFile(false);
   UpdateDailyPLAndCheckLimits();
   ExportClosedHistoryCSV(false); // Immediately flush newly closed SL/TP deals for Layer-2 ML sidecar

   // 2. Manage Open Positions (Fast Auto SL+ -20 Distance across all pairs)
   ManageOpenPositions();

   // 3. Refresh MT5 Economic Calendar (every 60s) & Hybrid Layer-2 ML Advice (every 1s)
   datetime prevCalRefresh = g_lastCalRefresh;
   RefreshEconomicCalendarIfNeeded();
   bool calJustRefreshed = (g_lastCalRefresh != prevCalRefresh);
   LoadMLAdviceIfNeeded(false);

   for(int k = 0; k < g_pairCount; k++)
   {
      MqlTick liveTick;
      if(SymbolInfoTick(g_pairs[k].symbol, liveTick) && liveTick.ask > 0.0 && liveTick.bid > 0.0 && liveTick.ask >= liveTick.bid)
         g_pairs[k].eval.spreadPips = PriceToPips(g_pairs[k].symbol, liveTick.ask - liveTick.bid);
      if(calJustRefreshed)
         EvaluatePairFundamentalNews(g_pairs[k].baseCcy, g_pairs[k].quoteCcy, g_pairs[k].eval.news);
   }

   // 4. Global Guards
   string sessionMsg = "";
   bool   sessionOK  = IsWithinTradingSession(sessionMsg);
   string acctCcy    = AccountInfoString(ACCOUNT_CURRENCY);

   string globalGuardMsg = "";
   bool   globalCanTrade = true;

   if(!IsTerminalTradingAllowed())
   {
      globalGuardMsg = "Algo Trading belum diizinkan (Tekan F7 -> Common -> centang Allow Algo Trading)";
      globalCanTrade = false;
   }
   else if(g_dailyStats.profitTargetReached)
   {
      globalGuardMsg = StringFormat("TARGET PROFIT HARIAN TERCAPAI (%+.2f / +%.0f %s) - Istirahat s/d besok",
                                    g_dailyStats.totalPLToday, InpDailyProfitTarget, acctCcy);
      globalCanTrade = false;
   }
   else if(g_dailyStats.lossLimitReached)
   {
      globalGuardMsg = StringFormat("BATAS MAX LOSS HARIAN TERCAPAI (%.2f / -%.1f %s) - Stop s/d besok",
                                    g_dailyStats.totalPLToday, GetEffectiveDailyMaxLossAmount(), acctCcy);
      globalCanTrade = false;
   }
   else if(g_circuitBreakerEnabled && g_dailyStats.circuitBreakerUntil > TimeCurrent())
   {
      globalGuardMsg = StringFormat("CIRCUIT BREAKER (%d SL beruntun) - Jeda s/d %s WIB",
                                    g_dailyStats.consecGlobalSLToday,
                                    TimeToString(ServerTimeToWIB(g_dailyStats.circuitBreakerUntil), TIME_MINUTES));
      globalCanTrade = false;
   }
   else if(!sessionOK)
   {
      globalGuardMsg = sessionMsg;
      globalCanTrade = false;
   }

   // 5. Scan All Monitored Pairs Simultaneously on Effective TF Closed Candle
   //    (XAUUSD scans on M5 = 3x more frequent + 15s live MTF refresh; Other pairs on M15)
   bool     forceUiRefresh = false;
   datetime nowUtcScan     = TimeGMT();

   for(int i = 0; i < g_pairCount; i++)
   {
      string sym = g_pairs[i].symbol;

      // Skip closed non-crypto pairs on Saturday/Sunday after initial sync so 100% of weekend scan focuses on 24/7 Crypto
      if(IsWeekendNow() && !IsCrypto247Symbol(sym) && g_pairs[i].startupSynced)
      {
         g_pairs[i].eval.statusNote = "Market tutup (Weekend)";
         continue;
      }

      if(!SyncPairEffectiveTF(g_pairs[i]))
         continue;

      ENUM_TIMEFRAMES effTF          = g_pairs[i].entryTF;
      datetime        currentBarTime = iTime(sym, effTF, 0);
      if(currentBarTime == 0)
         continue;

      bool isBtcWkndTurbo = IsBtcWeekendTurboActive(sym);
      int  pairRefreshSec = isBtcWkndTurbo ? MathMax(1, InpBtcWeekendRefreshSec) : InpXauFastRefreshSec;
      bool isNewClosedBar = (currentBarTime != g_pairs[i].lastBarTime);
      bool isXauLivePulse = (!isNewClosedBar && IsFastMtfSymbol(sym) &&
                             pairRefreshSec > 0 && (nowUtcScan - g_pairs[i].lastFastRefresh) >= pairRefreshSec);

      if(!isNewClosedBar && !isXauLivePulse)
         continue;

      if(!EvaluatePairConfluence(g_pairs[i], !isNewClosedBar))
         continue;

      g_pairs[i].lastFastRefresh = nowUtcScan;
      forceUiRefresh             = true;

      // On weekdays, live intrabar pulse only refreshes MTF analysis/dashboard/telemetry.
      // On Weekend BTC Turbo Mode, also allow immediate intrabar entry if a high-conviction impulse (>= reqScore + 3) triggers!
      bool allowBtcWkndIntrabarEntry = false;
      if(!isNewClosedBar)
      {
         if(isBtcWkndTurbo && g_pairs[i].startupSynced &&
            currentBarTime != g_pairs[i].lastCloseTime)
         {
            int wkndReq = GetPairRequiredScore(g_pairs[i]) + 3;
            if((g_pairs[i].eval.buyMethodValid  && g_pairs[i].eval.buyScore  >= wkndReq) ||
               (g_pairs[i].eval.sellMethodValid && g_pairs[i].eval.sellScore >= wkndReq))
            {
               allowBtcWkndIntrabarEntry = true;
            }
         }
         if(!allowBtcWkndIntrabarEntry)
            continue;
      }

      if(isNewClosedBar)
         g_pairs[i].lastBarTime = currentBarTime;

      if(!g_pairs[i].startupSynced)
      {
         g_pairs[i].startupSynced = true;
         if(!isBtcWkndTurbo)
            continue;
      }

      if(!globalCanTrade)
         continue;

      // Per-Symbol Session Check (Allows BTCUSD 24/7 on Weekend & Rollover while protecting Forex/Gold)
      string symSessReason = "";
      if(!IsSymbolWithinTradingSession(sym, symSessReason))
      {
         g_pairs[i].eval.statusNote = symSessReason;
         continue;
      }

      if(g_pairs[i].eval.news.blocked)
         continue;
      if(!g_pairs[i].eval.volatilityOK)
         continue;

      bool isXauNewsWindow = (g_pairs[i].eval.news.inNewsWindow && IsGoldSymbol(sym) && InpEnableXauNewsEntry);
      if(g_pairs[i].eval.news.inNewsWindow && !isXauNewsWindow)
         continue; // Strict guarantee: non-XAUUSD pairs never trade during a news window

      double maxSpread = GetMaxAllowedSpreadPips(sym, g_pairs[i].eval.atrPips);
      if(isXauNewsWindow)
         maxSpread = MathMin(maxSpread, InpXauNewsMaxSpreadPips);
      if(g_pairs[i].eval.spreadPips > maxSpread)
      {
         g_pairs[i].eval.statusNote = StringFormat("%sSpread %.1f>%.1fp", (isXauNewsWindow ? "XAU News " : ""), g_pairs[i].eval.spreadPips, maxSpread);
         continue;
      }

      if(isXauNewsWindow && CountMyOpenPositionsForSymbol(sym) > 0)
      {
         g_pairs[i].eval.statusNote = "XAU News: 1 Layer Aktif (Max 1L)";
         continue;
      }

      double dynSL = 0.0, dynTP1 = 0.0, dynTP2 = 0.0;
      GetPairDynamicSLTP(sym, dynSL, dynTP1, dynTP2);

      // Smart Reversal Cut-Loss: Cut at-risk losing position early if strong opposing signal forms
      if(CountMyOpenPositionsForSymbol(sym) > 0 && TrySmartReversalExit(g_pairs[i], dynSL))
      {
         g_pairs[i].lastLossCloseTime = TimeCurrent();
         UpdateDailyPLAndCheckLimits();
         if(g_dailyStats.lossLimitReached || g_dailyStats.profitTargetReached ||
            (g_circuitBreakerEnabled && g_dailyStats.circuitBreakerUntil > TimeCurrent()))
         {
            globalCanTrade = false;
            break;
         }
         continue; // Enforce SL cooldown and avoid same-bar whipsaw flip
      }

      // SL-Only Cooldown (0 cooldown after TP win; wait after SL loss to prevent revenge trade)
      int effCooldownBars = g_dailyStats.minTargetReached ? MathMax(InpCooldownBars, 2) : InpCooldownBars;
      if(effTF == PERIOD_M1 && effCooldownBars > 0)
         effCooldownBars = MathMax(10, effCooldownBars * 10);
      if(g_pairs[i].lastLossCloseTime > 0 && effCooldownBars > 0)
      {
         int barsSinceLoss = iBarShift(sym, effTF, g_pairs[i].lastLossCloseTime, false);
         if(barsSinceLoss >= 0 && barsSinceLoss < effCooldownBars)
         {
            g_pairs[i].eval.statusNote = StringFormat("SL Cooldown %d/%d", barsSinceLoss, effCooldownBars);
            continue;
         }
      }

      // Determine Candidate Direction & Tiered Entry (Tier B / Tier A / Tier S / XAU News 1L)
      int requiredScore = GetPairRequiredScore(g_pairs[i]);
      if(isXauNewsWindow)
         requiredScore = MathMax(requiredScore, InpXauNewsMinScore);

      int tierBFloor    = (!isXauNewsWindow && InpEnableTieredEntry && !g_dailyStats.minTargetReached && g_pairs[i].learn.consecLosses == 0)
                          ? MathMax(66, requiredScore - InpTierBScoreOffset)
                          : requiredScore;

      bool buyCand  = (g_pairs[i].eval.buyMethodValid  &&
                       (g_pairs[i].eval.buyScore >= requiredScore ||
                        (g_pairs[i].eval.buyScore >= tierBFloor && g_pairs[i].eval.mtfBullCount >= 2)));
      bool sellCand = (g_pairs[i].eval.sellMethodValid &&
                       (g_pairs[i].eval.sellScore >= requiredScore ||
                        (g_pairs[i].eval.sellScore >= tierBFloor && g_pairs[i].eval.mtfBearCount >= 2)));

      // v4.23 Strategy Entry Gate: Block disabled final strategy labels while preserving MTF_MULTI confluence
      string blockedStratName = "";
      if(buyCand && !IsStrategyAllowedForEntry(g_pairs[i].eval.buyMethodName))
      {
         blockedStratName = g_pairs[i].eval.buyMethodName;
         buyCand = false;
      }
      if(sellCand && !IsStrategyAllowedForEntry(g_pairs[i].eval.sellMethodName))
      {
         if(blockedStratName == "")
            blockedStratName = g_pairs[i].eval.sellMethodName;
         sellCand = false;
      }

      if(isXauNewsWindow)
      {
         int minFundBias = MathMax(1, InpXauNewsMinFundBias);
         if(g_pairs[i].eval.news.biasScore < minFundBias)
            buyCand = false;
         if(g_pairs[i].eval.news.biasScore > -minFundBias)
            sellCand = false;
      }

      if(!buyCand && !sellCand)
      {
         if(blockedStratName != "")
         {
            g_pairs[i].eval.statusNote = StringFormat("Strat OFF [%s]", blockedStratName);
            if(InpVerboseLogs)
               PrintFormat("[STRATEGY GATE] %s diblokir: strategi [%s] sedang nonaktif (B:%d S:%d)",
                           sym, blockedStratName, g_pairs[i].eval.buyScore, g_pairs[i].eval.sellScore);
         }
         else if(isXauNewsWindow)
            g_pairs[i].eval.statusNote = StringFormat("XAU News Wait (B:%d S:%d / Min:%d | Bias:%+d)",
                                                      g_pairs[i].eval.buyScore, g_pairs[i].eval.sellScore,
                                                      requiredScore, g_pairs[i].eval.news.biasScore);
         continue;
      }

      ENUM_ORDER_TYPE chosenDir = ORDER_TYPE_BUY;
      int             chosenScore = 0;
      string          chosenMethod = "";
      int             chosenMtfCnt = 0;
      int             chosenMethCnt = 0;

      if(buyCand && (!sellCand || g_pairs[i].eval.buyScore > g_pairs[i].eval.sellScore))
      {
         chosenDir     = ORDER_TYPE_BUY;
         chosenScore   = g_pairs[i].eval.buyScore;
         chosenMethod  = g_pairs[i].eval.buyMethodName;
         chosenMtfCnt  = g_pairs[i].eval.mtfBullCount;
         chosenMethCnt = g_pairs[i].eval.buyMethodCount;
      }
      else if(sellCand && (!buyCand || g_pairs[i].eval.sellScore > g_pairs[i].eval.buyScore))
      {
         chosenDir     = ORDER_TYPE_SELL;
         chosenScore   = g_pairs[i].eval.sellScore;
         chosenMethod  = g_pairs[i].eval.sellMethodName;
         chosenMtfCnt  = g_pairs[i].eval.mtfBearCount;
         chosenMethCnt = g_pairs[i].eval.sellMethodCount;
      }
      else
      {
         continue;
      }

      // Same-Direction SL Cooldown Guard: Block re-entering the same direction that just hit SL
      int chosenDirSign = (chosenDir == ORDER_TYPE_BUY) ? 1 : -1;
      if(InpSameDirSLCooldownMin > 0 && g_pairs[i].lastLossCloseTime > 0 && g_pairs[i].lastLossDir == chosenDirSign)
      {
         long elapsedSec = (long)(TimeCurrent() - g_pairs[i].lastLossCloseTime);
         long needSec    = (long)InpSameDirSLCooldownMin * 60;
         if(elapsedSec >= 0 && elapsedSec < needSec)
         {
            int remMin = (int)((needSec - elapsedSec + 59) / 60);
            g_pairs[i].eval.statusNote = StringFormat("Same-Dir SL Cooldown (%dm)", remMin);
            continue;
         }
      }

      // Fibo Swing Invalidation Guard: Block entries fighting a truly broken Fibo swing
      // (Requires candle close beyond swing extreme OR deep >115% breach so clean LIQ_SWEEP wicks are preserved!)
      double lastBarClose1 = iClose(sym, effTF, 1);
      bool fiboCloseBreach = (g_pairs[i].eval.fibo.valid && lastBarClose1 > 0.0 &&
                              ((chosenDir == ORDER_TYPE_SELL && !g_pairs[i].eval.fibo.isBullImpulse && lastBarClose1 > g_pairs[i].eval.fibo.swingHigh) ||
                               (chosenDir == ORDER_TYPE_BUY  &&  g_pairs[i].eval.fibo.isBullImpulse && lastBarClose1 < g_pairs[i].eval.fibo.swingLow)));
      bool fiboDeepBreach  = (g_pairs[i].eval.fibo.valid && g_pairs[i].eval.fibo.retraceRatio > 1.25 &&
                              ((chosenDir == ORDER_TYPE_SELL && !g_pairs[i].eval.fibo.isBullImpulse) ||
                               (chosenDir == ORDER_TYPE_BUY  &&  g_pairs[i].eval.fibo.isBullImpulse)));
      if(fiboCloseBreach || fiboDeepBreach)
      {
         g_pairs[i].eval.statusNote = StringFormat("Fibo Invalidated (%.0f%%)", g_pairs[i].eval.fibo.retraceRatio * 100.0);
         continue;
      }

      // Anti-Reversal LTF Structure Guard: Prevent stacking 2 layers against an active LTF reversal
      bool isCounterLtf = ((chosenDir == ORDER_TYPE_SELL && g_pairs[i].eval.ltfStructure == "BULL") ||
                           (chosenDir == ORDER_TYPE_BUY  && g_pairs[i].eval.ltfStructure == "BEAR"));
      if(isCounterLtf && (isBtcWkndTurbo || g_pairs[i].learn.consecLosses >= 2))
      {
         g_pairs[i].eval.statusNote = StringFormat("Anti-Reversal Block (LTF:%s)", g_pairs[i].eval.ltfStructure);
         continue;
      }

      // Compute Tier Sizing & Runner Mode BEFORE exact at-risk capacity check
      int    reqLayers  = InpEntryLayers;
      double lotMult    = 1.0;
      string tierTag    = "TIER-A";
      bool   useRunner  = (InpEnableRunnerTP2 && g_pairs[i].eval.adxVal >= 25.0 && chosenMtfCnt >= 3);

      if(isXauNewsWindow)
      {
         // High-Safety XAUUSD News Entry: strictly 1 Layer, >= 3 MTF aligned, clean candle wick <= 0.75
         if(chosenMtfCnt < 3 || g_pairs[i].eval.wickRatio > 0.75)
         {
            g_pairs[i].eval.statusNote = StringFormat("XAU News Safety (MTF:%d/3 Wick:%.2f)", chosenMtfCnt, g_pairs[i].eval.wickRatio);
            continue;
         }
         reqLayers = 1;
         lotMult   = 1.0;
         tierTag   = "NEWS-1L";
         useRunner = false;
      }
      else if(isCounterLtf)
      {
         // Counter-LTF Structure Safety: strictly 1 Layer only (no 2-layer stacking into LTF pullback/reversal)
         reqLayers = 1;
         lotMult   = 1.0;
         tierTag   = "COUNTER-1L";
         useRunner = false;
      }
      else if(InpEnableTieredEntry && chosenScore < requiredScore)
      {
         // Tier B: 1 Layer fast harvest at TP1 (half risk, catches 69..74 setups)
         reqLayers = 1;
         lotMult   = 1.0;
         tierTag   = "TIER-B";
         useRunner = false;
      }
      else if(InpEnableTieredEntry && !g_dailyStats.minTargetReached &&
              g_dailyStats.totalPLToday >= -GetEffectiveDailyMaxLossAmount() * 0.50 &&
              chosenScore >= InpTierSMinScore && chosenMtfCnt >= 3 && chosenMethCnt >= 2)
      {
         // Tier S: High-conviction A+ setup (2 Layers x 1.35x lot + Runner TP2)
         reqLayers = InpEntryLayers;
         lotMult   = InpTierSLotMultiplier;
         tierTag   = "TIER-S";
      }

      // Exact At-Risk Capacity Checks (prevents Tier B + Tier A over-allocation; SL+ runners don't block!)
      int curAtRisk = CountTotalAtRiskPositions();
      if(!InpAllowAllPairsAtOnce && curAtRisk > 0)
         continue;

      if(g_dailyStats.minTargetReached)
      {
         int maxSantaiAtRisk = InpEntryLayers * 2;
         if(curAtRisk + reqLayers > maxSantaiAtRisk)
            continue;
      }

      // Free-Roll Re-Entry Check: Enter if 0 open positions OR all existing positions are SL+ protected & >= 1 M15-ATR away
      double liveAtrPrice = PipsToPrice(sym, GetPairLiveAtrPips(sym));
      if(!CanEnterSymbolWithFreeRoll(sym, chosenDir, liveAtrPrice))
         continue;

      // USD Correlation Exposure Guard (Only counts at-risk non-SL+ pairs in same USD direction)
      if(InpEnableUsdCorrGuard && InpMaxSameUsdDirPairs > 0)
      {
         int usdDir = GetPairUsdDirection(g_pairs[i].baseCcy, g_pairs[i].quoteCcy, chosenDir);
         if(usdDir != 0 && CountAtRiskPairsInUsdDirection(usdDir, sym) >= InpMaxSameUsdDirPairs)
         {
            g_pairs[i].eval.statusNote = StringFormat("USD Guard (%d/%d)", InpMaxSameUsdDirPairs, InpMaxSameUsdDirPairs);
            continue;
         }
      }

      // Hybrid AI Layer 2 (Local ML Sidecar): Shadow Mode Audit or Active Veto (100% Fail-Safe)
      double mlProb    = -1.0;
      string mlVerdict = "N/A";
      bool   hasMlPred = GetPairMLPrediction(sym, chosenDir, mlProb, mlVerdict);
      if(InpEnableMLBridge && hasMlPred && g_mlState.phase != "WARMUP")
      {
         double effMlThresh = (g_mlState.effectiveMinWinProb >= 0.45 && g_mlState.effectiveMinWinProb <= 0.78)
                              ? g_mlState.effectiveMinWinProb
                              : InpMLMinWinProb;
         bool mlAllows = (mlProb >= effMlThresh && mlVerdict != "VETO");
         if(!g_mlShadowMode && !mlAllows)
         {
            g_pairs[i].eval.statusNote = StringFormat("ML Veto (%.0f%%<%.0f%%)", mlProb * 100.0, effMlThresh * 100.0);
            if(InpVerboseLogs)
               PrintFormat("[ML ACTIVE VETO] %s %s [%s S%d] diblokir Layer-2 ML | WinProb=%.1f%% < DynMin=%.1f%% (BrakeSL=%d) | Model=%s (N=%d AUC=%.2f)",
                           sym, (chosenDir == ORDER_TYPE_BUY ? "BUY" : "SELL"), chosenMethod, chosenScore,
                           mlProb * 100.0, effMlThresh * 100.0, g_mlState.regimeConsecSL,
                           g_mlState.modelName, g_mlState.sampleCount, g_mlState.cvAuc);
            continue;
         }
         else if(g_mlShadowMode && InpVerboseLogs)
         {
            PrintFormat("[ML SHADOW] %s %s [%s S%d] | ML_Prob=%.1f%% vs DynMin=%.1f%% (%s) | Phase=%s (%d/%d) | CV-AUC=%.2f | ShadowAcc=%.1f%% (%d graded)",
                        sym, (chosenDir == ORDER_TYPE_BUY ? "BUY" : "SELL"), chosenMethod, chosenScore,
                        mlProb * 100.0, effMlThresh * 100.0, (mlAllows ? "WOULD_ALLOW" : "WOULD_VETO"),
                        g_mlState.phase, g_mlState.sampleCount, g_mlState.targetSamples,
                        g_mlState.cvAuc, g_mlState.shadowAcc * 100.0, g_mlState.shadowEvaluated);
         }
      }

      g_pairs[i].lastCloseTime = currentBarTime;
      ExecuteLayeredOrder(g_pairs[i], chosenDir, chosenScore, chosenMethod, reqLayers, lotMult, useRunner, tierTag, mlProb, mlVerdict);
   }

   // 6. Update Chart Dashboard & Export VPS Hub Telemetry Bridge
   UpdateDashboard(sessionMsg, globalGuardMsg, forceUiRefresh);
   UpdateInterMarketContext();
   ExportLiveTelemetry(sessionMsg, globalGuardMsg, forceUiRefresh);
   ExportClosedHistoryCSV(false);
}

//+------------------------------------------------------------------+
//| Expert Tick & Timer Event Handlers                               |
//+------------------------------------------------------------------+
void OnTick()
{
   ProcessTradingEngine();
}

void OnTimer()
{
   ProcessTradingEngine();
}
//+------------------------------------------------------------------+
