//+------------------------------------------------------------------+
//|                                   MultiPair_SmartFiboNews_EA.mq5 |
//|   Multi-Pair & Multi-Method EA: SnR + Fibonacci + Forex News     |
//|   v4.54: Sniper 3 Core Pairs (XAU/AUD/EUR) + $100 Compounding 5%   |
//+------------------------------------------------------------------+
#property copyright "Multi-Pair Smart SnR, Fibo & News EA"
#property version   "4.54"
#property description "7-Pair & 10-Method MT5 EA: 3-Stage Daily Pacing (0-300 Turbo | 300-600 Boost | 600-1500 Normal) + Momentum>=60p + ML Coach"
#property description "Dynamic ATR SL/TP (incl. XAU) | Early Risk Cut | USD Corr Guard | BTC 24/7 | Daily +300/+600/+1500/-600 | VPS Hub Telemetry."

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

enum ENUM_DAILY_PACE_MODE
{
   PACE_TURBO  = 0, // Stage 1 (< +300): M1/3s Turbo + All Tiers Active
   PACE_BOOST  = 1, // Stage 2 (+300 .. <+600): M5 Fast + Healthy/Boost Strategies (MinScore 77)
   PACE_NORMAL = 2  // Stage 3 (+600 .. <+1500): M15 Standard Calm + Max 2 Pairs At-Risk (MinScore 79)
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
const string ENTRY_SNAPSHOT_FILE = "MP_SFN_EntrySnapshots_v4.csv";
const string LIVE_TELEMETRY_FILE = "MP_SFN_LiveTelemetry.json";
const string CLOSED_HISTORY_FILE = "MP_SFN_ClosedHistory.csv";
const string REMOTE_CONTROL_FILE = "MP_SFN_Control.json";
const string ML_ADVICE_FILE      = "MP_SFN_MLAdvice.csv";
const string ML_FEEDBACK_FILE    = "MP_SFN_MLStrategyFeedback.csv";
const string ML_SHADOW_LOG_FILE  = "MP_SFN_MLShadowLog.csv";
#define MAX_METHOD_RULES 20

// Bitmask flags sent by Layer-2 ML Coach to revise failing strategies in Layer-1
#define ML_REV_TIGHT_EMA   1
#define ML_REV_STRONG_ADX  2
#define ML_REV_CLEAN_WICK  4
#define ML_REV_STRICT_RSI  8
#define ML_REV_REQ_MTF3    16
#define ML_REV_NO_SOLO     32

//+------------------------------------------------------------------+
//| Input Parameters                                                 |
//+------------------------------------------------------------------+
input group "=== 1. Multi-Pair Scanner & Broker Configuration ==="
input ENUM_SCAN_MODE     InpScanMode               = SCAN_MULTI_PAIR;                                                 // Scanning Mode
input string             InpPairList               = "XAUUSD.vx,AUDUSD.vx,EURUSD.vx"; // Pairs to Trade Simultaneously (3 Sniper Profit Pairs)
input bool               InpAutoDetectSuffix       = true;                                                            // Auto-detect broker suffix (e.g. .vxc, m)
input ulong              InpMagicNumber            = 20261120;                                                        // EA Magic Number
input int                InpSlippagePoints         = 30;                                                              // Max Slippage (broker points)
input ENUM_PIP_MODE      InpPipMode                = PIP_AUTO_DETECT;                                                 // Pip Calculation Mode
input double             InpCustomPipPrice         = 0.10;                                                            // Custom 1 Pip Price (if Custom mode)

input group "=== 2. Layering, Tiered Sizing & Free-Roll Pyramiding ==="
input int                InpEntryLayers            = 2;                                                               // Base Layers per Signal Entry (2 Layar)
input double             InpLotPerLayer            = 0.01;                                                            // Fallback Fixed Lot Size per Layer (When Risk Sizing OFF)
input bool               InpUseRiskSizing          = true;                                                            // Equity-Based Risk Sizing (Auto Lot from % Equity & SL Distance)
input double             InpRiskPercentPerSignal   = 5.0;                                                             // Max Risk % of Equity per Signal (Compounding Growth Mode)
input bool               InpAllowAllPairsAtOnce    = true;                                                            // Allow Simultaneous Entry on All Pairs
input bool               InpEnableTieredEntry      = false;                                                           // Tiered Entry: Tier B (1 Layer), Tier A (2L), Tier S (1.35x Lot)
input int                InpTierBScoreOffset       = 5;                                                               // Tier B Window Below Required Score (e.g. 65..69 -> 1 Layer)
input int                InpTierSMinScore          = 82;                                                              // Tier S Min Score (A+ Multi-Method + 3+ TF Alignment)
input double             InpTierSLotMultiplier     = 1.35;                                                            // Tier S Lot Multiplier (0.03 -> 0.04 Lot/Layer)
input bool               InpEnableFreeRollReEntry  = true;                                                            // Allow Free-Roll Re-Entry When Existing Layers Are SL+ Protected
input int                InpMaxCyclesPerSymbol     = 2;                                                               // Max Active Cycles per Symbol (Only When Cycle 1 Is Risk-Free)
input bool               InpEnableUsdCorrGuard     = true;                                                            // Limit Simultaneous At-Risk Pairs in Same USD Direction
input int                InpMaxSameUsdDirPairs     = 3;                                                               // Max At-Risk Pairs Sharing Same USD Direction

input group "=== 3. 3-Stage Daily Profit Pacing (Auto % Equity or Fixed Currency) ==="
input bool               InpEnableDailyLimits      = true;                                                            // Enable Daily Profit & Loss Limits
input bool               InpUsePercentDailyLimits  = true;                                                            // Auto-scale Daily Targets/Loss from % of Day-Start Balance (USD & Cent Safe)
input double             InpDailyBoostPct          = 10.0;                                                            // Stage 1->2 Threshold (% Balance: TURBO -> BOOST)
input double             InpDailyNormalPct         = 20.0;                                                            // Stage 2->3 Threshold (% Balance: BOOST -> NORMAL)
input double             InpDailyMaxProfitPct      = 40.0;                                                            // Daily Max Profit Target (% Balance: Stop Trading)
input double             InpMaxDailyLossPct        = 15.0;                                                            // Max Daily Loss Limit (% Balance: Stop Trading)
input double             InpDailyMinProfitTarget   = 300.0;                                                           // Fallback Stage 1->2 Threshold (When Percent Limits OFF)
input double             InpDailyMidProfitTarget   = 600.0;                                                           // Fallback Stage 2->3 Threshold (When Percent Limits OFF)
input double             InpDailyProfitTarget      = 1500.0;                                                          // Fallback Daily Max Profit Target (When Percent Limits OFF)
input double             InpMaxDailyLossAmount     = 100.0;                                                           // Fallback Max Daily Loss Limit (When Percent Limits OFF)
input bool               InpAutoCloseOnDailyLimit  = true;                                                            // Auto-Close All Positions When Target/Loss Hit

input group "=== 4. Dynamic Per-Pair SL/TP, Early Risk Cut & Stepped/ATR Trailing ==="
input bool               InpUseDynamicPairSLTP     = true;                                             // Dynamic ATR SL/TP per Pair (Forex/JPY/BTC Ideal 2-Layer)
input bool               InpUseDynamicXauSLTP      = false;                                            // Adaptive ATR SL/TP for XAUUSD (FALSE = Ideal 75/65/125 Pips)
input double             InpStopLossPips           = 65.0;                                             // Base Stop Loss Ref XAUUSD (65 Pips = RR Sehat vs TP1 70p)
input double             InpTakeProfitPipsL1       = 70.0;                                             // Base Take Profit Layer 1 Ref XAUUSD (70 Pips = >1:1 RR)
input double             InpTakeProfitPipsL2       = 130.0;                                            // Base Take Profit Layer 2 Ref XAUUSD (130 Pips = 1:2 Runner)
input bool               InpEnableRunnerTP2        = false;                                            // Extend Layer 2 TP2 to 2.2x SL on Strong Trends (ADX >= 25)
input double             InpRunnerTP2Ratio         = 2.20;                                             // Runner Mode TP2 Ratio (x SL)
input bool               InpEnableEarlyRiskCut     = false;                                            // Cut Risk 45% When Floating Reaches 75% of TP1 (OFF: Hindari Premature Stop)
input double             InpEarlyRiskCutPct        = 0.75;                                             // Floating % of TP1 to Activate Early Risk Cut (75%)
input double             InpEarlyRiskRemainPct     = 0.55;                                             // Remaining SL % After Early Risk Cut (0.55 = -41p on 75p SL)
input bool               InpEnableAutoSLPlus       = true;                                             // Enable Auto Move to SL+ on TP1 Hit
input bool               InpSLPlusOnTP1Hit         = true;                                             // Trigger SL+ Automatically When Layer 1 Hits TP1
input double             InpSLPlusTriggerPips      = 55.0;                                             // Fallback Min Profit to Activate SL+ Ref XAUUSD (55 Pips)
input double             InpSLPlusDistancePips     = 2.0;                                              // Initial SL+ Floor from Entry (2.0 Pips = 20 Points)
input bool               InpEnableStepTrailingL2   = true;                                             // Stepped Profit Lock + ATR Trailing for Layer 2 After TP1
input double             InpTrailAtrMultiplier     = 1.10;                                             // ATR Multiplier for Post-TP1 Runner Trailing
input bool               InpEnableSmartReversalExit= true;                                             // Smart Cut-Loss on Strong Opposing Signal Before Full SL
input int                InpReversalMinScore       = 82;                                               // Min Opposing Confluence Score for Smart Reversal Exit
input double             InpReversalMinLossRatio   = 0.45;                                             // Min Floating Loss Ratio (x SL) Before Reversal Cut-Loss
input bool               InpEnableTimeStop         = false;                                            // Triple-Barrier Vertical Time-Stop (OFF: Hindari Cut Prematur Forex M15)
input int                InpTimeStopMinutes        = 360;                                              // Time-Stop Duration (360 Min = 6H, Tidak Potong Forex M15 Prematur)

input group "=== 5. Multi-Timeframe & 9-Method Strategy Engine (Fast M5 Volatiles) ==="
input ENUM_TIMEFRAMES    InpTrendTF                = PERIOD_H1;                                        // Higher Timeframe Trend Filter (H1)
input ENUM_TIMEFRAMES    InpEntryTF                = PERIOD_M15;                                       // Default Entry Timeframe (Forex Majors: M15)
input bool               InpEnableXauFastMTF       = true;                                             // XAUUSD High-Freq 4-TF Analysis (H4 + H1 + M15 + M5)
input bool               InpEnableFastMtfBtcGbpJpy = true;                                             // Also Run Fast 4-TF M5 Scan on BTCUSD & GBPJPY
input bool               InpEnableFastMtfAllPairs  = false;                                            // Run Fast 4-TF M5 Scan on ALL 7 Pairs (false = Forex Majors di M15 Stabil)
input ENUM_TIMEFRAMES    InpXauMacroTF             = PERIOD_H4;                                        // Macro Bias Timeframe (H4)
input ENUM_TIMEFRAMES    InpXauFastTF              = PERIOD_M5;                                        // Fast Scan & Entry Timeframe (M5 = 3x Lebih Sering)
input int                InpXauFastRefreshSec      = 8;                                                // Weekday Live Intrabar Analysis Refresh (8 Detik)
input bool               InpEnableXauTurbo         = false;                                            // XAUUSD Turbo Mode (false = Closed M5, Hindari Noise M1 Intrabar)
input ENUM_TIMEFRAMES    InpXauTurboScanTF         = PERIOD_M1;                                        // XAUUSD Turbo Fast Trigger Timeframe (M1 = 5x Lebih Sering)
input int                InpXauTurboRefreshSec     = 3;                                                // XAUUSD Turbo Live Intrabar Analysis Refresh (3 Detik)
input int                InpXauTurboIntrabarOffset = 2;                                                // XAUUSD Turbo Intrabar Impulse Score Offset (+2 di atas MinScore)
input bool               InpEnableBtcWeekendTurbo  = false;                                            // Weekend (Sabtu-Minggu) BTCUSD Turbo Analysis (false = Closed M5)
input ENUM_TIMEFRAMES    InpBtcWeekendScanTF       = PERIOD_M1;                                        // BTCUSD Weekend Fast Trigger Timeframe (M1 = 5x Lebih Sering)
input int                InpBtcWeekendRefreshSec   = 3;                                                // BTCUSD Weekend Live Intrabar Analysis Refresh (3 Detik)
input int                InpMinConfluenceScore     = 80;                                               // Min Probability Score to Entry (60-100, 80 = High-Conviction Selektif)
input bool               InpEnableMethodTrendFibo  = true;                                             // Method 1: Trend + EMA Pullback + Fibonacci (Solo Guarded)
input bool               InpEnableMethodSnRBounce  = true;                                             // Method 2: Support & Resistance (SnR) Bounce (High WR 80%+)
input bool               InpEnableMethodSnRBreak   = false;                                            // Method 3: SnR Breakout (OFF: Histori WR 31% Rawam False Break)
input bool               InpEnableMethodLiqSweep   = false;                                            // Method 5: SMC Liquidity Sweep (OFF: Histori 0W/5L -90 USC)
input bool               InpEnableMethodEmaMom     = false;                                            // Method 6: Fast MTF EMA 9/21 Momentum (OFF: Backtest 0W/3L -$40)
input bool               InpEnableMethodBBReversal = false;                                            // Method 7: Bollinger Band Reversal (OFF: Hindari Bentrok Counter-Trend)
input bool               InpEnableMethodEngulfPA   = false;                                            // Method 8: Engulfing PA (OFF: Histori 0W/4L -98 USC)
input bool               InpEnableMethodSessionORB = true;                                             // Method 9: Asian Range Sweep & London/NY Opening Breakout
input bool               InpEnableMethodMomentum   = false;                                            // Method 10: Big-Candle Momentum >=60p (OFF: Backtest -$157)
input double             InpMomentumMinBodyPips    = 60.0;                                             // Momentum: Min Closed Impulse Body Size (Pips, >=60p)
input int                InpMomentumLeftVoidBars   = 24;                                               // Momentum: Left-Side Clean Traffic Lookback Bars
input double             InpMomentumMaxRetracePct  = 0.50;                                             // Momentum: Max Retrace Ratio Before Invalid (0.50 = 50% Candle)

input group "=== 6. Support & Resistance (SnR) Tool ==="
input bool               InpDrawSnROnChart         = true;                                             // Draw Support & Resistance Lines on Chart
input int                InpSnRLookbackBars        = 120;                                              // SnR Pivot Lookback Bars (Entry TF)
input int                InpSnRPivotStrength       = 3;                                                // SnR Fractal Pivot Confirmation Bars
input double             InpSnRZoneAtrWidth        = 0.45;                                             // SnR Touch/Bounce Zone Width (x ATR)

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
input double             InpMinADX                 = 22.0;                                             // Minimum ADX Trend Strength (22 = Hindari Chop/Sideways)
input int                InpMinMtfAligned          = 3;                                                // Min Aligned MTF Timeframes Required (Data Backtest: >=3)
input double             InpMinH1SlopeAtr          = 0.20;                                             // Min H1 EMA50 Slope Aligned x H1 ATR (Data Backtest: >=0.20)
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
input bool               InpEnableLondonSniper     = true;                                             // London-PreNY Sniper Mode (09-12 Srv / 14-17 WIB: +10 Score, ADX>=25, 1L)
input int                InpMaxConsecGlobalLoss    = 2;                                                // Circuit Breaker: Pause After 2 Consecutive SL Signals
input int                InpCircuitBreakerMinutes  = 90;                                               // Circuit Breaker Pause Duration (90 Minutes -> Skip Chop Wave)

input group "=== 10. AI Self-Learning & Display Configuration ==="
input bool               InpEnableSelfLearning     = true;                                                            // Enable Adaptive Self-Learning from TP/SL History
input int                InpLearnLookbackDays      = 14;                                                              // Historical Days to Analyze & Learn On Startup
input bool               InpShowDashboard          = true;                                                            // Show Multi-Pair Dashboard on Chart
input bool               InpVerboseLogs            = true;                                                            // Print Detailed Logs in Experts Tab

input group "=== 11. Hybrid AI Layer 2: Local ML Sidecar (Shadow/Active) ==="
input bool               InpEnableMLBridge         = true;                                                            // Enable Layer 2 Local ML Sidecar Bridge (MP_SFN_MLAdvice.csv)
input bool               InpEnableMLStrategyCoach  = true;                                                            // Enable Closed-Loop Strategy Revision from Layer 2 -> Layer 1
input bool               InpMLShadowMode           = true;                                                            // Shadow Mode (true = Audit R-Multiple ML Until Promoted, false = Active Veto)
input double             InpMLMinWinProb           = 0.50;                                                            // Min ML Win Probability to Allow Entry (Active Mode Only)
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
   double     buyRoomAtr;
   double     sellRoomAtr;
   double     h1EmaSlopeAtr;
   string     buyCandidatesCsv;
   string     sellCandidatesCsv;
   string     revisedBlockedNote;
   datetime   momentumImpulseId;
   string     momentumNote;
   SnRInfo    snr;
   FiboInfo   fibo;
   NewsStatus news;
   string     statusNote;
};

struct MethodRevisionRule
{
   string method;
   string tier;
   int    scoreAdj;
   int    revFlags;
   double maxEmaAtr;
   double minAdx;
   double maxWick;
   double effWr;
   int    trades;
   int    wins;
   int    losses;
   double netPL;
   string note;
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
   int                consecBuySL;
   int                consecSellSL;
   int                blockedDir;
   string             blockedAtHtfTrend;
   datetime           blockedDirDay;
   datetime           asianCacheDay;
   bool               asianCacheValid;
   double             asianCacheHigh;
   double             asianCacheLow;
   bool               startupSynced;
   double             mlBuyProb;
   double             mlSellProb;
   string             mlBuyVerdict;
   string             mlSellVerdict;
   string             mlEvalBuyMethod;
   string             mlEvalSellMethod;
   int                mlEvalBuyScore;
   int                mlEvalSellScore;
   string             mlBestBuyMethod;
   string             mlBestSellMethod;
   datetime           pendingMlSinceUtc;
   datetime           pendingMlBarTime;
   string             pendingMlKey;
   datetime           lastMlVetoBarTime;
   datetime           lastMomentumImpulseId;
   MethodRevisionRule mlRules[MAX_METHOD_RULES];
   int                mlRuleCount;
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
   int      boostMethodsCount;
   int      revisedMethodsCount;
};

struct PositionRiskMeta
{
   ulong  posId;
   double initSlPips;
   double initTp1Pips;
   double initRiskMoney;
   double emaDistAtr;
   double rsiVal;
   double adxVal;
   double atrRatio;
   double wickRatio;
   double spreadPips;
   int    newsBiasScore;
   int    inNewsWindow;
   int    mtfAlignedCnt;
   double roomToSnrAtr;
   double h1EmaSlopeAtr;
   bool   hasSnapshot;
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
   int                  entriesToday;
   double               realizedPLToday;
   double               floatingPLNow;
   double               totalPLToday;
   double               peakPLToday;
   ENUM_DAILY_PACE_MODE paceMode;
   bool                 minTargetReached;
   bool                 profitTargetReached;
   bool                 lossLimitReached;
   int                  consecGlobalSLToday;
   datetime             circuitBreakerUntil;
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

ulong              g_tsClosedPosIds[];
int                g_tsClosedPosCount  = 0;

PositionRiskMeta   g_posMeta[];
int                g_posMetaCount = 0;

datetime           g_lastModifyErr         = 0;
bool               g_circuitBreakerEnabled = true;
bool               g_mlShadowMode          = false;
datetime           g_lastControlPoll       = 0;
datetime           g_lastUiUpdate       = 0;
datetime           g_statsDayStart         = 0;
double             g_dayStartBalance       = 0.0;
bool               g_statsDirty            = true;
datetime           g_lastTelemetryWrite = 0;
datetime           g_lastHistoryExport  = 0;
int                g_lastExportedDeals  = -1;
bool               g_telemetryDirty     = true;
bool               g_historyDirty       = true;
DailyStats         g_dailyStats;
MLGlobalState      g_mlState;
datetime           g_lastMlReadUtc         = 0;
datetime           g_lastMlFeedbackReadUtc = 0;
string             g_lastFeedbackDigest    = "";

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

string GetPaceModeName(const ENUM_DAILY_PACE_MODE mode)
{
   if(mode == PACE_NORMAL) return "NORMAL";
   if(mode == PACE_BOOST)  return "BOOST";
   return "TURBO";
}

double GetEffectiveBoostTarget()
{
   if(InpUsePercentDailyLimits && g_dayStartBalance > 0.0 && InpDailyBoostPct > 0.0)
      return MathMax(1.0, g_dayStartBalance * (InpDailyBoostPct / 100.0));
   return (InpDailyMinProfitTarget > 0.0) ? InpDailyMinProfitTarget : 300.0;
}

double GetEffectiveNormalTarget()
{
   double boostT = GetEffectiveBoostTarget();
   if(InpUsePercentDailyLimits && g_dayStartBalance > 0.0 && InpDailyNormalPct > 0.0)
      return MathMax(boostT * 1.5, g_dayStartBalance * (InpDailyNormalPct / 100.0));
   return (InpDailyMidProfitTarget > boostT) ? InpDailyMidProfitTarget : (boostT * 2.0);
}

double GetEffectiveMaxProfitTarget()
{
   double normT = GetEffectiveNormalTarget();
   if(InpUsePercentDailyLimits && g_dayStartBalance > 0.0 && InpDailyMaxProfitPct > 0.0)
      return MathMax(normT * 1.2, g_dayStartBalance * (InpDailyMaxProfitPct / 100.0));
   return (InpDailyProfitTarget > 0.0) ? InpDailyProfitTarget : 1500.0;
}

double GetEffectiveMaxLossLimit()
{
   if(InpUsePercentDailyLimits && g_dayStartBalance > 0.0 && InpMaxDailyLossPct > 0.0)
      return MathMax(1.0, g_dayStartBalance * (InpMaxDailyLossPct / 100.0));
   return (InpMaxDailyLossAmount > 0.0) ? InpMaxDailyLossAmount : 100.0;
}

string GetPaceModeBanner(const ENUM_DAILY_PACE_MODE mode)
{
   double tBoost  = GetEffectiveBoostTarget();
   double tNormal = GetEffectiveNormalTarget();
   double tMax    = GetEffectiveMaxProfitTarget();
   if(mode == PACE_NORMAL)
      return StringFormat("MODE NORMAL (+%.1f -> +%.1f)", tNormal, tMax);
   if(mode == PACE_BOOST)
      return StringFormat("MODE BOOST (+%.1f -> +%.1f)", tBoost, tNormal);
   return StringFormat("MODE TURBO (0 -> +%.1f)", tBoost);
}

bool IsWeekendNow()
{
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   return (dt.day_of_week == 0 || dt.day_of_week == 6);
}

bool IsBtcWeekendTurboActive(const string sym)
{
   return (g_dailyStats.paceMode == PACE_TURBO && InpEnableBtcWeekendTurbo && IsBitcoinSymbol(sym) && IsWeekendNow());
}

bool IsXauTurboActive(const string sym)
{
   return (g_dailyStats.paceMode == PACE_TURBO && InpEnableXauTurbo && IsGoldSymbol(sym) && !IsWeekendNow());
}

bool IsAnyTurboActive(const string sym)
{
   return (IsBtcWeekendTurboActive(sym) || IsXauTurboActive(sym));
}

bool IsFastMtfSymbol(const string sym)
{
   if(g_dailyStats.paceMode == PACE_NORMAL)
      return false;
   if(IsAnyTurboActive(sym))
      return true;
   if(InpEnableFastMtfAllPairs)
      return true;
   if(InpEnableXauFastMTF && IsGoldSymbol(sym))
      return true;
   if(InpEnableFastMtfBtcGbpJpy)
   {
      if(IsBitcoinSymbol(sym))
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
   if(IsXauTurboActive(sym))
      return InpXauTurboScanTF;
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

   if(IsBitcoinSymbol(sym) || IsCryptoOrIndexSymbol(sym))
   {
      // BTCUSD (1 pip = $10.00): RR 1:2 (SL 55p, TP1 85p, TP2 135p -> 1x TP = 220p covers 2x SL = 220p)
      baseSL  = 55.0;
      baseTP1 = 85.0;
      baseTP2 = 135.0;
   }
   else if(StringFind(u, "GBPJPY") == 0)
   {
      // GBPJPY ("The Beast"): RR 1:2 (SL 40p, TP1 62p, TP2 98p -> 160p covers 2x SL)
      baseSL  = 40.0;
      baseTP1 = 62.0;
      baseTP2 = 98.0;
   }
   else if(StringFind(u, "USDJPY") == 0)
   {
      // USDJPY (Yen major): RR 1:2 (SL 28p, TP1 44p, TP2 68p -> 112p covers 2x SL)
      baseSL  = 28.0;
      baseTP1 = 44.0;
      baseTP2 = 68.0;
   }
   else if(StringFind(u, "JPY") >= 0)
   {
      // Other JPY crosses: RR 1:2 (SL 34p, TP1 52p, TP2 84p -> 136p covers 2x SL)
      baseSL  = 34.0;
      baseTP1 = 52.0;
      baseTP2 = 84.0;
   }
   else if(StringFind(u, "GBPUSD") == 0 || StringFind(u, "GBP") == 0)
   {
      // GBPUSD ("Cable"): RR 1:2 (SL 28p, TP1 44p, TP2 68p -> 112p covers 2x SL)
      baseSL  = 28.0;
      baseTP1 = 44.0;
      baseTP2 = 68.0;
   }
   else if(StringFind(u, "AUDUSD") == 0 || StringFind(u, "NZDUSD") == 0)
   {
      // AUDUSD / NZDUSD: RR 1:2 (SL 20p, TP1 32p, TP2 48p -> 80p covers 2x SL)
      baseSL  = 20.0;
      baseTP1 = 32.0;
      baseTP2 = 48.0;
   }
   else
   {
      // EURUSD & other standard Forex majors: RR 1:2 (SL 24p, TP1 38p, TP2 58p -> 96p covers 2x SL)
      baseSL  = 24.0;
      baseTP1 = 38.0;
      baseTP2 = 58.0;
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
      // Optional Adaptive XAUUSD SL if InpUseDynamicXauSLTP is explicitly enabled (70p..100p)
      dynSL = (effAtrPips > 0.0) ? MathMax(70.0, MathMin(100.0, effAtrPips * 0.90)) : baseSL;
   }
   else if(IsBitcoinSymbol(sym) || IsCryptoOrIndexSymbol(sym))
   {
      // BTCUSD (1 pip = $10): Wider intraday M5/M15 window SL 55..75p ($550..$750), TP1 44..60p, TP2 84..115p
      dynSL = (effAtrPips > 0.0) ? MathMax(55.0, MathMin(75.0, effAtrPips * 1.90)) : baseSL;
   }
   else if(StringFind(u, "GBPJPY") == 0)
   {
      // GBPJPY ("The Beast"): Wider intraday M5/M15 window SL 42..56p, TP1 35..47p, TP2 66..88p
      dynSL = (effAtrPips > 0.0) ? MathMax(42.0, MathMin(56.0, effAtrPips * 3.20)) : baseSL;
   }
   else if(StringFind(u, "USDJPY") == 0)
   {
      // USDJPY: Wider intraday M15/H1 window SL 30..40p, TP1 25..33p, TP2 46..61p
      dynSL = (effAtrPips > 0.0) ? MathMax(30.0, MathMin(40.0, effAtrPips * 3.10)) : baseSL;
   }
   else if(StringFind(u, "JPY") >= 0)
   {
      // Other JPY crosses: Wider intraday window SL 34..48p
      dynSL = (effAtrPips > 0.0) ? MathMax(34.0, MathMin(48.0, effAtrPips * 3.10)) : baseSL;
   }
   else if(StringFind(u, "GBPUSD") == 0 || StringFind(u, "GBP") == 0)
   {
      // GBPUSD ("Cable"): Wider intraday M15/H1 window SL 30..40p, TP1 25..33p, TP2 46..61p
      dynSL = (effAtrPips > 0.0) ? MathMax(30.0, MathMin(40.0, effAtrPips * 3.60)) : baseSL;
   }
   else if(StringFind(u, "AUDUSD") == 0 || StringFind(u, "NZDUSD") == 0)
   {
      // AUDUSD / NZDUSD: Wider intraday M15/H1 window SL 22..30p, TP1 18..24p, TP2 33..46p
      dynSL = (effAtrPips > 0.0) ? MathMax(22.0, MathMin(30.0, effAtrPips * 3.40)) : baseSL;
   }
   else
   {
      // EURUSD & other standard Forex majors: Wider intraday M15/H1 window SL 25..34p, TP1 21..29p, TP2 39..53p
      dynSL = (effAtrPips > 0.0) ? MathMax(25.0, MathMin(34.0, effAtrPips * 3.60)) : baseSL;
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
   g_pairs[idx].eval.spreadPips         = 0.0;
   g_pairs[idx].eval.emaDistAtr         = 0.0;
   g_pairs[idx].eval.wickRatio          = 0.0;
   g_pairs[idx].eval.buyRoomAtr         = 4.0;
   g_pairs[idx].eval.sellRoomAtr        = 4.0;
   g_pairs[idx].eval.h1EmaSlopeAtr      = 0.0;
   g_pairs[idx].eval.buyCandidatesCsv   = "";
   g_pairs[idx].eval.sellCandidatesCsv  = "";
   g_pairs[idx].eval.revisedBlockedNote = "";
   g_pairs[idx].eval.momentumImpulseId  = 0;
   g_pairs[idx].eval.momentumNote       = "";
   g_pairs[idx].eval.statusNote         = "Sinkronisasi...";
   g_pairs[idx].mlBuyProb               = -1.0;
   g_pairs[idx].mlSellProb              = -1.0;
   g_pairs[idx].mlBuyVerdict            = "N/A";
   g_pairs[idx].mlSellVerdict           = "N/A";
   g_pairs[idx].mlEvalBuyMethod         = "-";
   g_pairs[idx].mlEvalSellMethod        = "-";
   g_pairs[idx].mlEvalBuyScore          = 0;
   g_pairs[idx].mlEvalSellScore         = 0;
   g_pairs[idx].mlBestBuyMethod         = "-";
   g_pairs[idx].mlBestSellMethod        = "-";
   g_pairs[idx].pendingMlSinceUtc       = 0;
   g_pairs[idx].pendingMlBarTime        = 0;
   g_pairs[idx].pendingMlKey            = "";
   g_pairs[idx].lastMlVetoBarTime       = 0;
   g_pairs[idx].lastMomentumImpulseId   = 0;
   g_pairs[idx].mlRuleCount             = 0;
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
               ctx.symbol, TimeframeShortName(targetTF), GetPaceModeBanner(g_dailyStats.paceMode));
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
   if(InpEnableDailyLimits && !InpUsePercentDailyLimits && (InpDailyProfitTarget <= 0.0 || InpMaxDailyLossAmount <= 0.0))
   {
      Print("[INIT ERROR] Target Profit Harian dan Batas Loss Harian harus > 0.");
      return INIT_PARAMETERS_INCORRECT;
   }
   if(InpEnableDailyLimits && InpUsePercentDailyLimits && (InpDailyMaxProfitPct <= 0.0 || InpMaxDailyLossPct <= 0.0))
   {
      Print("[INIT ERROR] Persentase Target Profit & Max Loss Harian harus > 0.");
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
   if(InpEnableMethodMomentum && (InpMomentumMinBodyPips < 10.0 || InpMomentumLeftVoidBars < 5 ||
      InpMomentumMaxRetracePct < 0.20 || InpMomentumMaxRetracePct > 0.70))
   {
      Print("[INIT ERROR] Parameter Method 10 Momentum (MinBodyPips/LeftVoidBars/MaxRetracePct) tidak valid.");
      return INIT_PARAMETERS_INCORRECT;
   }
   if(InpEnableDailyLimits && !InpUsePercentDailyLimits && InpDailyMidProfitTarget > 0.0 &&
      (InpDailyMidProfitTarget < InpDailyMinProfitTarget || InpDailyMidProfitTarget > InpDailyProfitTarget))
   {
      Print("[INIT ERROR] InpDailyMidProfitTarget harus di antara InpDailyMinProfitTarget dan InpDailyProfitTarget.");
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
   g_dayStartBalance    = AccountInfoDouble(ACCOUNT_BALANCE);
   if(g_dayStartBalance <= 0.0)
      g_dayStartBalance = AccountInfoDouble(ACCOUNT_EQUITY);
   g_statsDirty         = true;
   g_lastTelemetryWrite = 0;
   g_lastHistoryExport  = 0;
   g_lastExportedDeals  = -1;
   g_telemetryDirty     = true;
   g_historyDirty       = true;
   ArrayResize(g_revClosedPosIds, 0);
   g_revClosedPosCount  = 0;
   ArrayResize(g_tsClosedPosIds, 0);
   g_tsClosedPosCount   = 0;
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
   g_dailyStats.paceMode            = PACE_TURBO;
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
   LoadPositionEntrySnapshots();
   ProcessClosedTradeLearning();
   ExportClosedHistoryCSV(true);
   ResetMLGlobalState();
   LoadMLAdviceIfNeeded(true);
   LoadMLStrategyFeedbackIfNeeded(true);

   EventSetTimer(1);

   string acctCcyInit = AccountInfoString(ACCOUNT_CURRENCY);
   string loadedList  = "";
   string slTpMapList = "";
   for(int i = 0; i < g_pairCount; i++)
   {
      string s = g_pairs[i].symbol;
      loadedList += (i > 0 ? ", " : "") + s;

      double dSL = 0.0, dTP1 = 0.0, dTP2 = 0.0;
      GetPairDynamicSLTP(s, dSL, dTP1, dTP2);

      MqlTick initTick;
      double  normLot = NormalizeLayerLot(s, InpLotPerLayer);
      string  pairMap = StringFormat("%.0fp/%.0fp/%.0fp", dSL, dTP1, dTP2);
      if(SymbolInfoTick(s, initTick) && initTick.bid > 0.0 && normLot > 0.0)
      {
         double slPrf = 0.0;
         double slD   = PipsToPrice(s, dSL);
         if(OrderCalcProfit(ORDER_TYPE_SELL, s, normLot, initTick.bid, NormalizePrice(s, initTick.bid + slD), slPrf))
            pairMap = StringFormat("%.0fp/%.0fp/%.0fp(SL:%.1f)", dSL, dTP1, dTP2, slPrf);
      }
      slTpMapList += (i > 0 ? " | " : "") + s + ":" + pairMap;
   }

   string fastM5Tag = (InpEnableXauFastMTF && InpEnableFastMtfBtcGbpJpy) ? "XAU+BTC+GBPJPY"
                      : (InpEnableXauFastMTF ? "XAU" : (InpEnableFastMtfBtcGbpJpy ? "BTC+GBPJPY" : "OFF"));
   string xauTurboTag = InpEnableXauTurbo
                        ? StringFormat("ON(%s/%ds)", TimeframeShortName(InpXauTurboScanTF), MathMax(1, InpXauTurboRefreshSec))
                        : "OFF";
   string btcTurboTag = InpEnableBtcWeekendTurbo
                        ? StringFormat("ON(%s/%ds)", TimeframeShortName(InpBtcWeekendScanTF), MathMax(1, InpBtcWeekendRefreshSec))
                        : "OFF";
   PrintFormat("[INIT OK] Multi-Pair Master Quant EA v4.54 aktif | Pairs(%d): %s | Pacing(Turbo<%.1f|Boost<%.1f|Normal<%.1f) | RR=1:2 | Methods=10(+Momentum>=%.0fp) | MLCoach=%s | Tiered=%s | FreeRoll=%s | UsdGuard=%d | TrailL2=%s | EarlyCut=%s | MaxLoss=-%.1f | TelemetryBridge=ON",
               g_pairCount, loadedList, GetEffectiveBoostTarget(), GetEffectiveNormalTarget(), GetEffectiveMaxProfitTarget(), InpMomentumMinBodyPips,
               (InpEnableMLStrategyCoach ? "ON" : "OFF"),
               (InpEnableTieredEntry ? "ON" : "OFF"),
               (InpEnableFreeRollReEntry ? "ON" : "OFF"),
               (InpEnableUsdCorrGuard ? InpMaxSameUsdDirPairs : 0),
               (InpEnableStepTrailingL2 ? "ON" : "OFF"),
               (InpEnableEarlyRiskCut ? "ON" : "OFF"),
               GetEffectiveMaxLossLimit());
   PrintFormat("[INIT SL/TP-MAP] Dynamic SL/TP1/TP2 @ %.2f Lot (%s) -> %s",
               InpLotPerLayer, acctCcyInit, slTpMapList);

   ObjectDelete(0, "EA_BTN_XAU_STOP_TRAIL");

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
   bool isCrypto247 = IsBitcoinSymbol(sym);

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
   bool hasXau    = false;
   for(int i = 0; i < g_pairCount; i++)
   {
      if(IsBitcoinSymbol(g_pairs[i].symbol))
         hasCrypto = true;
      if(IsGoldSymbol(g_pairs[i].symbol))
         hasXau = true;
   }

   if(dt.day_of_week == 0 || dt.day_of_week == 6)
   {
      string wkndGear = (g_dailyStats.paceMode == PACE_TURBO && InpEnableBtcWeekendTurbo)
                        ? StringFormat("BTC TURBO %s/%ds", TimeframeShortName(InpBtcWeekendScanTF), MathMax(1, InpBtcWeekendRefreshSec))
                        : ((g_dailyStats.paceMode == PACE_BOOST) ? "BTC BOOST M5" : "BTC NORMAL M15");
      reasonOut = hasCrypto ? StringFormat("WEEKEND (%s AKTIF)", wkndGear) : "Market tutup (Weekend)";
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

   string gearSuffix = "";
   if(g_dailyStats.paceMode == PACE_TURBO && hasXau && InpEnableXauTurbo)
      gearSuffix = StringFormat("TURBO %s/%ds", TimeframeShortName(InpXauTurboScanTF), MathMax(1, InpXauTurboRefreshSec));
   else if(g_dailyStats.paceMode == PACE_BOOST)
      gearSuffix = "BOOST M5";
   else if(g_dailyStats.paceMode == PACE_NORMAL)
      gearSuffix = "NORMAL M15";

   if(!InpUseSessionFilter)
   {
      if(IsPrimeTradingSessionNow())
         reasonOut = (gearSuffix != "") ? StringFormat("24H AKTIF [PRIME LDN/NY | %s]", gearSuffix) : "24H AKTIF [PRIME LDN/NY]";
      else
         reasonOut = (gearSuffix != "") ? StringFormat("24H AKTIF [%s]", gearSuffix) : "24H AKTIF";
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

void SavePositionEntrySnapshots()
{
   if(MQLInfoInteger(MQL_OPTIMIZATION))
      return;

   int h = FileOpen(ENTRY_SNAPSHOT_FILE, FILE_WRITE | FILE_TXT | FILE_ANSI);
   if(h == INVALID_HANDLE)
      return;

   int startIdx = (g_posMetaCount > 128) ? (g_posMetaCount - 128) : 0;
   for(int i = startIdx; i < g_posMetaCount; i++)
   {
      if(!g_posMeta[i].hasSnapshot || g_posMeta[i].posId == 0)
         continue;
      string ln = StringFormat("%I64u;%.1f;%.1f;%.4f;%.3f;%.2f;%.2f;%.3f;%.3f;%.2f;%d;%d;%d;%.3f;%.3f\n",
                               g_posMeta[i].posId,
                               g_posMeta[i].initSlPips,
                               g_posMeta[i].initTp1Pips,
                               g_posMeta[i].initRiskMoney,
                               g_posMeta[i].emaDistAtr,
                               g_posMeta[i].rsiVal,
                               g_posMeta[i].adxVal,
                               g_posMeta[i].atrRatio,
                               g_posMeta[i].wickRatio,
                               g_posMeta[i].spreadPips,
                               g_posMeta[i].newsBiasScore,
                               g_posMeta[i].inNewsWindow,
                               g_posMeta[i].mtfAlignedCnt,
                               g_posMeta[i].roomToSnrAtr,
                               g_posMeta[i].h1EmaSlopeAtr);
      FileWriteString(h, ln);
   }
   FileClose(h);
}

void LoadPositionEntrySnapshots()
{
   if(MQLInfoInteger(MQL_OPTIMIZATION) || !FileIsExist(ENTRY_SNAPSHOT_FILE))
      return;

   int h = FileOpen(ENTRY_SNAPSHOT_FILE, FILE_READ | FILE_TXT | FILE_ANSI);
   if(h == INVALID_HANDLE)
      return;

   while(!FileIsEnding(h))
   {
      string ln = FileReadString(h);
      StringTrimLeft(ln);
      StringTrimRight(ln);
      if(ln == "")
         continue;

      string cols[];
      int n = StringSplit(ln, ';', cols);
      if(n < 15)
         continue;

      ulong pid = (ulong)StringToInteger(cols[0]);
      if(pid == 0)
         continue;

      PositionRiskMeta m;
      m.posId         = pid;
      m.initSlPips    = StringToDouble(cols[1]);
      m.initTp1Pips   = StringToDouble(cols[2]);
      m.initRiskMoney = StringToDouble(cols[3]);
      m.emaDistAtr    = StringToDouble(cols[4]);
      m.rsiVal        = StringToDouble(cols[5]);
      m.adxVal        = StringToDouble(cols[6]);
      m.atrRatio      = StringToDouble(cols[7]);
      m.wickRatio     = StringToDouble(cols[8]);
      m.spreadPips    = StringToDouble(cols[9]);
      m.newsBiasScore = (int)StringToInteger(cols[10]);
      m.inNewsWindow  = (int)StringToInteger(cols[11]);
      m.mtfAlignedCnt = (int)StringToInteger(cols[12]);
      m.roomToSnrAtr  = StringToDouble(cols[13]);
      m.h1EmaSlopeAtr = StringToDouble(cols[14]);
      m.hasSnapshot   = true;

      if(g_posMetaCount >= 128)
      {
         for(int i = 1; i < g_posMetaCount; i++)
            g_posMeta[i - 1] = g_posMeta[i];
         g_posMeta[g_posMetaCount - 1] = m;
      }
      else
      {
         ArrayResize(g_posMeta, g_posMetaCount + 1);
         g_posMeta[g_posMetaCount++] = m;
      }
   }
   FileClose(h);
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
   PositionRiskMeta m;
   m.posId         = posId;
   m.initSlPips    = slPips;
   m.initTp1Pips   = tp1Pips;
   m.initRiskMoney = 0.0;
   m.emaDistAtr    = 0.0;
   m.rsiVal        = 50.0;
   m.adxVal        = 22.0;
   m.atrRatio      = 1.0;
   m.wickRatio     = 0.0;
   m.spreadPips    = 0.0;
   m.newsBiasScore = 0;
   m.inNewsWindow  = 0;
   m.mtfAlignedCnt = 3;
   m.roomToSnrAtr  = 2.0;
   m.h1EmaSlopeAtr = 0.0;
   m.hasSnapshot   = false;
   if(g_posMetaCount >= 128)
   {
      for(int i = 1; i < g_posMetaCount; i++)
         g_posMeta[i - 1] = g_posMeta[i];
      g_posMeta[g_posMetaCount - 1] = m;
      return;
   }
   ArrayResize(g_posMeta, g_posMetaCount + 1);
   g_posMeta[g_posMetaCount++] = m;
}

void RecordPositionEntrySnapshot(const ulong posId, const double slPips, const double tp1Pips,
                                 const double initRiskMoney, const PairContext &ctx,
                                 const ENUM_ORDER_TYPE orderType)
{
   if(posId == 0)
      return;

   PositionRiskMeta m;
   m.posId         = posId;
   m.initSlPips    = slPips;
   m.initTp1Pips   = tp1Pips;
   m.initRiskMoney = initRiskMoney;
   m.emaDistAtr    = ctx.eval.emaDistAtr;
   m.rsiVal        = ctx.eval.rsiVal;
   m.adxVal        = ctx.eval.adxVal;
   m.atrRatio      = ctx.eval.atrRatio;
   m.wickRatio     = ctx.eval.wickRatio;
   m.spreadPips    = ctx.eval.spreadPips;
   m.newsBiasScore = ctx.eval.news.biasScore;
   m.inNewsWindow  = (ctx.eval.news.inNewsWindow ? 1 : 0);
   m.mtfAlignedCnt = (orderType == ORDER_TYPE_BUY) ? ctx.eval.mtfBullCount : ctx.eval.mtfBearCount;
   m.roomToSnrAtr  = (orderType == ORDER_TYPE_BUY) ? ctx.eval.buyRoomAtr   : ctx.eval.sellRoomAtr;
   m.h1EmaSlopeAtr = ctx.eval.h1EmaSlopeAtr;
   m.hasSnapshot   = true;

   bool updated = false;
   for(int i = 0; i < g_posMetaCount; i++)
   {
      if(g_posMeta[i].posId == posId)
      {
         g_posMeta[i] = m;
         updated = true;
         break;
      }
   }
   if(!updated)
   {
      if(g_posMetaCount >= 128)
      {
         for(int i = 1; i < g_posMetaCount; i++)
            g_posMeta[i - 1] = g_posMeta[i];
         g_posMeta[g_posMetaCount - 1] = m;
      }
      else
      {
         ArrayResize(g_posMeta, g_posMetaCount + 1);
         g_posMeta[g_posMetaCount++] = m;
      }
   }
   SavePositionEntrySnapshots();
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

bool GetPositionEntrySnapshot(const ulong posId, PositionRiskMeta &metaOut)
{
   for(int i = 0; i < g_posMetaCount; i++)
   {
      if(g_posMeta[i].posId == posId && g_posMeta[i].hasSnapshot)
      {
         metaOut = g_posMeta[i];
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

void MarkPositionTimeStopClosed(const ulong posId)
{
   if(posId == 0)
      return;
   for(int i = 0; i < g_tsClosedPosCount; i++)
   {
      if(g_tsClosedPosIds[i] == posId)
         return;
   }
   if(g_tsClosedPosCount >= 128)
   {
      for(int i = 1; i < g_tsClosedPosCount; i++)
         g_tsClosedPosIds[i - 1] = g_tsClosedPosIds[i];
      g_tsClosedPosIds[g_tsClosedPosCount - 1] = posId;
      return;
   }
   ArrayResize(g_tsClosedPosIds, g_tsClosedPosCount + 1);
   g_tsClosedPosIds[g_tsClosedPosCount++] = posId;
}

bool IsPositionTimeStopClosed(const ulong posId)
{
   for(int i = 0; i < g_tsClosedPosCount; i++)
   {
      if(g_tsClosedPosIds[i] == posId)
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

bool TryVerticalTimeStop(const PairContext &ctx, const double dynSL)
{
   if(!InpEnableTimeStop || InpTimeStopMinutes <= 0 || dynSL <= 0.0)
      return false;

   bool closedAny = false;
   datetime nowTime = TimeCurrent();
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket))
         continue;
      if(PositionGetInteger(POSITION_MAGIC) != (long)InpMagicNumber)
         continue;
      if(PositionGetString(POSITION_SYMBOL) != ctx.symbol)
         continue;

      datetime openTime = (datetime)PositionGetInteger(POSITION_TIME);
      if((nowTime - openTime) < (InpTimeStopMinutes * 60))
         continue;

      long   posType = PositionGetInteger(POSITION_TYPE);
      double openPx  = PositionGetDouble(POSITION_PRICE_OPEN);
      double curSL   = PositionGetDouble(POSITION_SL);
      bool   slSafe  = (posType == POSITION_TYPE_BUY) ? (curSL >= openPx) : (curSL > 0.0 && curSL <= openPx);
      if(slSafe)
         continue;

      double curPx   = (posType == POSITION_TYPE_BUY) ? SymbolInfoDouble(ctx.symbol, SYMBOL_BID)
                                                      : SymbolInfoDouble(ctx.symbol, SYMBOL_ASK);
      double pipsNow = (posType == POSITION_TYPE_BUY) ? PriceToPips(ctx.symbol, curPx - openPx)
                                                      : PriceToPips(ctx.symbol, openPx - curPx);

      if(pipsNow >= (-0.40 * dynSL) && pipsNow <= (0.25 * dynSL))
      {
         ulong posId = (ulong)PositionGetInteger(POSITION_IDENTIFIER);
         g_trade.SetExpertMagicNumber(InpMagicNumber);
         if(g_trade.PositionClose(ticket))
         {
            MarkPositionTimeStopClosed(posId);
            closedAny = true;
            g_statsDirty = true;
            PrintFormat("[TIME-STOP] %s #%I64u ditutup (Mandek %dm | P/L %.1fp)",
                        ctx.symbol, ticket, InpTimeStopMinutes, pipsNow);
         }
      }
   }
   return closedAny;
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
                           const int inNewsWindow = 0, const int mtfAligned = 3,
                           const double roomToSnrAtr = 2.0, const double h1SlopeAtr = 0.0,
                           const double initRiskMoney = 0.0, const double rMultiple = 0.0)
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
      FileWriteString(h, "CloseTime;Symbol;Direction;Method;EntryScore;OpenPrice;ClosePrice;NetPL;ExitReason;EmaDistATR;RSI;ADX;AtrRatio;WickRatio;EntryHour;SpreadPips;NewsBias;InNewsWindow;MtfAligned;RoomToSnrAtr;H1SlopeAtr;InitRiskMoney;RMultiple\n");
   }

   int digits = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
   string row = StringFormat("%s;%s;%s;%s;%d;%s;%s;%.2f;%s;%.2f;%.1f;%.1f;%.2f;%.2f;%d;%.2f;%d;%d;%d;%.2f;%.2f;%.2f;%.3f\n",
                             TimeToString(closeTime, TIME_DATE | TIME_MINUTES),
                             sym, dirStr, methodUsed, entryScore,
                             DoubleToString(openPrice, digits),
                             DoubleToString(closePrice, digits),
                             netPL, reasonStr, emaDistAtr, rsiVal, adxVal,
                             atrRatio, wickRatio, entryHour, spreadPips,
                             newsBiasScore, inNewsWindow,
                             mtfAligned, roomToSnrAtr, h1SlopeAtr, initRiskMoney, rMultiple);
   FileWriteString(h, row);
   FileClose(h);
}

//+------------------------------------------------------------------+
//| Hybrid AI Layer 2: Local Machine Learning Sidecar Bridge         |
//+------------------------------------------------------------------+
void ResetMLGlobalState()
{
   g_mlState.available           = false;
   g_mlState.isFresh             = false;
   g_mlState.updatedUtc          = 0;
   g_mlState.phase               = "OFFLINE";
   g_mlState.sampleCount         = 0;
   g_mlState.targetSamples       = 150;
   g_mlState.cvAcc               = 0.0;
   g_mlState.cvAuc               = 0.5;
   g_mlState.baselineWr          = 0.0;
   g_mlState.simFilteredWr       = 0.0;
   g_mlState.shadowEvaluated     = 0;
   g_mlState.shadowAcc           = 0.0;
   g_mlState.shadowLiftPct       = 0.0;
   g_mlState.shadowNetPlLift     = 0.0;
   g_mlState.readyToPromote      = false;
   g_mlState.modelName           = "NONE";
   g_mlState.boostMethodsCount   = 0;
   g_mlState.revisedMethodsCount = 0;
}

void LoadMLAdviceIfNeeded(const bool forceRead)
{
   if(!InpEnableMLBridge || MQLInfoInteger(MQL_OPTIMIZATION) || MQLInfoInteger(MQL_TESTER))
      return;

   datetime nowUtc = TimeGMT();
   if(!forceRead && (nowUtc - g_lastMlReadUtc) < 2)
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
         if(cnt >= 17)
         {
            g_mlState.boostMethodsCount   = (int)StringToInteger(parts[15]);
            g_mlState.revisedMethodsCount = (int)StringToInteger(parts[16]);
         }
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
               if(cnt >= 9)
               {
                  g_pairs[i].mlEvalBuyMethod  = parts[5];
                  g_pairs[i].mlEvalSellMethod = parts[6];
                  g_pairs[i].mlEvalBuyScore   = (int)StringToInteger(parts[7]);
                  g_pairs[i].mlEvalSellScore  = (int)StringToInteger(parts[8]);
               }
               if(cnt >= 11)
               {
                  g_pairs[i].mlBestBuyMethod  = parts[9];
                  g_pairs[i].mlBestSellMethod = parts[10];
               }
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

void UpsertPairMethodRule(PairContext &ctx, const MethodRevisionRule &rule, const bool overwriteExisting)
{
   for(int k = 0; k < ctx.mlRuleCount; k++)
   {
      if(ctx.mlRules[k].method == rule.method)
      {
         if(overwriteExisting)
            ctx.mlRules[k] = rule;
         return;
      }
   }
   if(ctx.mlRuleCount < MAX_METHOD_RULES)
   {
      ctx.mlRules[ctx.mlRuleCount] = rule;
      ctx.mlRuleCount++;
   }
}

void LoadMLStrategyFeedbackIfNeeded(const bool forceRead)
{
   if(!InpEnableMLBridge || !InpEnableMLStrategyCoach || MQLInfoInteger(MQL_OPTIMIZATION) || MQLInfoInteger(MQL_TESTER))
      return;

   datetime nowUtc = TimeGMT();
   if(!forceRead && (nowUtc - g_lastMlFeedbackReadUtc) < 5)
      return;
   g_lastMlFeedbackReadUtc = nowUtc;

   if(!FileIsExist(ML_FEEDBACK_FILE))
      return;

   int h = FileOpen(ML_FEEDBACK_FILE, FILE_READ | FILE_TXT | FILE_ANSI | FILE_SHARE_READ);
   if(h == INVALID_HANDLE)
      return;

   datetime fbUtc = 0;
   for(int p = 0; p < g_pairCount; p++)
      g_pairs[p].mlRuleCount = 0;

   string activeDigest = "";
   int    boostLoaded  = 0;
   int    revLoaded    = 0;

   while(!FileIsEnding(h))
   {
      string line = FileReadString(h);
      StringTrimLeft(line);
      StringTrimRight(line);
      if(line == "")
         continue;

      string cols[];
      int n = StringSplit(line, ';', cols);
      if(n < 6)
         continue;

      if(cols[0] == "#FBMETA")
      {
         fbUtc = (datetime)StringToInteger(cols[1]);
         continue;
      }
      if(n < 14)
         continue;

      string sym = cols[0];
      MethodRevisionRule r;
      r.method    = cols[1];
      r.tier      = cols[2];
      r.scoreAdj  = (int)StringToInteger(cols[3]);
      r.revFlags  = (int)StringToInteger(cols[4]);
      r.maxEmaAtr = StringToDouble(cols[5]);
      r.minAdx    = StringToDouble(cols[6]);
      r.maxWick   = StringToDouble(cols[7]);
      r.effWr     = StringToDouble(cols[8]);
      r.trades    = (int)StringToInteger(cols[9]);
      r.wins      = (int)StringToInteger(cols[10]);
      r.losses    = (int)StringToInteger(cols[11]);
      r.netPL     = StringToDouble(cols[12]);
      r.note      = cols[13];

      if(sym == "*")
      {
         for(int p = 0; p < g_pairCount; p++)
            UpsertPairMethodRule(g_pairs[p], r, false);
      }
      else
      {
         for(int p = 0; p < g_pairCount; p++)
         {
            if(g_pairs[p].symbol == sym)
            {
               UpsertPairMethodRule(g_pairs[p], r, true);
               if(r.tier == "BOOST")
                  boostLoaded++;
               else if(r.tier == "REVISE" || r.tier == "STRICT_REVISE")
               {
                  revLoaded++;
                  if(r.trades >= 2 || r.tier == "STRICT_REVISE")
                     activeDigest += StringFormat("%s:%s[%s:%s] ", sym, r.method, r.tier, r.note);
               }
               break;
            }
         }
      }
   }
   FileClose(h);

   // Freshness check: if feedback file is stale beyond 3x max age, clear rules for safety
   if(fbUtc > 0 && ((long)nowUtc - (long)fbUtc) > MathMax(90, InpMLAdviceMaxAgeSec * 3))
   {
      for(int p = 0; p < g_pairCount; p++)
         g_pairs[p].mlRuleCount = 0;
      return;
   }

   g_mlState.boostMethodsCount   = boostLoaded;
   g_mlState.revisedMethodsCount = revLoaded;

   if(activeDigest != g_lastFeedbackDigest)
   {
      g_lastFeedbackDigest = activeDigest;
      if(InpVerboseLogs && activeDigest != "")
         PrintFormat("[ML-L2 STRATEGY COACH] Layer-2 mengirim revisi strategi gagal ke Layer-1 (Boost=%d | Revised=%d) -> %s",
                     boostLoaded, revLoaded, StringSubstr(activeDigest, 0, 220));
   }
}

bool FindPairMethodRevisionRule(const PairContext &ctx, const string methodName, MethodRevisionRule &ruleOut)
{
   if(!InpEnableMLBridge || !InpEnableMLStrategyCoach || !g_mlState.available || !g_mlState.isFresh)
      return false;
   for(int i = 0; i < ctx.mlRuleCount; i++)
   {
      if(ctx.mlRules[i].method == methodName)
      {
         ruleOut = ctx.mlRules[i];
         return true;
      }
   }
   return false;
}

bool PassesMLMethodRevision(const PairContext &ctx, const string methodName, const bool isBuy,
                            const double emaDistAtr, const double oppWickRatio,
                            const double rsiVal, const double adxVal, const bool diAligned,
                            const int mtfAlignedCnt, const int healthyCompanionCnt,
                            const bool atKeyZone, string &failReasonOut)
{
   MethodRevisionRule rule;
   if(!FindPairMethodRevisionRule(ctx, methodName, rule))
      return true;
   if(rule.tier != "REVISE" && rule.tier != "STRICT_REVISE")
      return true;

   // In BOOST (300-600) & NORMAL (600-1500) gears, strictly use healthy/BOOST strategies only!
   if(g_dailyStats.paceMode != PACE_TURBO)
   {
      failReasonOut = StringFormat("%s:Skip_%s", GetPaceModeName(g_dailyStats.paceMode), methodName);
      return false;
   }

   if((rule.revFlags & ML_REV_NO_SOLO) != 0)
   {
      if(healthyCompanionCnt < 1 || !atKeyZone)
      {
         failReasonOut = StringFormat("RevL2:%s(WajibConfl+Zona)", methodName);
         return false;
      }
   }
   if((rule.revFlags & ML_REV_TIGHT_EMA) != 0 && emaDistAtr > rule.maxEmaAtr)
   {
      failReasonOut = StringFormat("RevL2:%s(EMA%.2f>%.2f)", methodName, emaDistAtr, rule.maxEmaAtr);
      return false;
   }
   if((rule.revFlags & ML_REV_STRONG_ADX) != 0 && (adxVal < rule.minAdx || !diAligned))
   {
      failReasonOut = StringFormat("RevL2:%s(ADX%.0f<%.0f)", methodName, adxVal, rule.minAdx);
      return false;
   }
   if((rule.revFlags & ML_REV_CLEAN_WICK) != 0 && oppWickRatio > rule.maxWick)
   {
      failReasonOut = StringFormat("RevL2:%s(Wick%.2f>%.2f)", methodName, oppWickRatio, rule.maxWick);
      return false;
   }
   if((rule.revFlags & ML_REV_STRICT_RSI) != 0)
   {
      bool rsiOk = isBuy ? (rsiVal >= 38.0 && rsiVal <= 55.0) : (rsiVal >= 45.0 && rsiVal <= 60.0);
      if(!rsiOk)
      {
         failReasonOut = StringFormat("RevL2:%s(RSI%.0f)", methodName, rsiVal);
         return false;
      }
   }
   if((rule.revFlags & ML_REV_REQ_MTF3) != 0)
   {
      bool isFast = (IsFastMtfSymbol(ctx.symbol) && ctx.entryTF != InpEntryTF);
      int  reqMtf = isFast ? 3 : 2;
      if(mtfAlignedCnt < reqMtf)
      {
         failReasonOut = StringFormat("RevL2:%s(MTF%d<%d)", methodName, mtfAlignedCnt, reqMtf);
         return false;
      }
   }
   return true;
}

int GetMethodQualityRank(const PairContext &ctx, const string methodName, const string mlBestMethod)
{
   int baseRank = 50;
   if(methodName == "MTF_MULTI")           baseRank = 64;
   else if(methodName == "MOMENTUM")       baseRank = 61;
   else if(methodName == "TREND+FIBO+SNR") baseRank = 60;
   else if(methodName == "TREND+FIBO")     baseRank = 58;
   else if(methodName == "FIBO+SNR+SAFE")  baseRank = 57;
   else if(methodName == "SNR_BOUNCE")     baseRank = 56;
   else if(methodName == "EMA_MOMENTUM")   baseRank = 55;
   else if(methodName == "ORB+CONFL")      baseRank = 54;
   else if(methodName == "SWEEP+CONFL")    baseRank = 53;
   else if(methodName == "SESSION_ORB")    baseRank = 52;
   else if(methodName == "LIQ_SWEEP")      baseRank = 51;
   else if(methodName == "ENGULF_PA")      baseRank = 50;
   else if(methodName == "BB_REVERSAL")    baseRank = 49;
   else if(methodName == "SNR_BREAK")      baseRank = 48;

   MethodRevisionRule rule;
   if(FindPairMethodRevisionRule(ctx, methodName, rule))
   {
      if(rule.tier == "BOOST")              baseRank += (g_dailyStats.paceMode == PACE_BOOST ? 35 : 25) + (int)MathRound(rule.effWr * 10.0);
      else if(rule.tier == "NORMAL")        baseRank += (int)MathRound(rule.effWr * 6.0);
      else if(rule.tier == "REVISE")        baseRank -= 18;
      else if(rule.tier == "STRICT_REVISE") baseRank -= 30;
   }
   if(mlBestMethod != "" && mlBestMethod != "-" && methodName == mlBestMethod)
      baseRank += 15;
   return baseRank;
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
   string modeTag = InpMLShadowMode ? "SHADOW" : "ACTIVE";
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

void AutopsyAndLearnSignalOutcome(PairContext &ctx, const ulong posId, const datetime openTime, const datetime closeTime,
                                  const double openPrice, const double closePrice,
                                  const long openDealType, const string openComment,
                                  const double totalNetProfit, const ENUM_DEAL_REASON exitReason,
                                  const double aggInitRiskMoney = 0.0, const bool isTimeStop = false)
{
   if(!InpEnableSelfLearning)
      return;

   string methodUsed = "";
   int    entryScore = InpMinConfluenceScore;
   ParseEntryCommentMethodScore(openComment, methodUsed, entryScore);

   double emaDistAtr     = 0.0;
   double rsiAtEntry     = 50.0;
   double adxAtEntry     = 20.0;
   double atrRatio       = 1.0;
   double wickRatio      = 0.0;
   double spreadAtEntry  = ctx.eval.spreadPips;
   int    entryNewsBias  = ctx.eval.news.biasScore;
   int    entryInNewsWin = (ctx.eval.news.inNewsWindow ? 1 : 0);
   int    mtfAlignedCnt  = 3;
   double roomToSnrAtr   = 2.0;
   double h1SlopeAtr     = 0.0;
   double initRiskMoney  = aggInitRiskMoney;

   PositionRiskMeta snap;
   if(GetPositionEntrySnapshot(posId, snap))
   {
      emaDistAtr     = snap.emaDistAtr;
      rsiAtEntry     = snap.rsiVal;
      adxAtEntry     = snap.adxVal;
      atrRatio       = snap.atrRatio;
      wickRatio      = snap.wickRatio;
      spreadAtEntry  = snap.spreadPips;
      entryNewsBias  = snap.newsBiasScore;
      entryInNewsWin = snap.inNewsWindow;
      mtfAlignedCnt  = snap.mtfAlignedCnt;
      roomToSnrAtr   = snap.roomToSnrAtr;
      h1SlopeAtr     = snap.h1EmaSlopeAtr;
      if(initRiskMoney <= 1e-6 && snap.initRiskMoney > 0.0)
         initRiskMoney = snap.initRiskMoney;
   }
   else
   {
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

      if(g_calCacheCount > 0)
         EvaluateFundamentalAtTime(ctx.baseCcy, ctx.quoteCcy, openTime, entryNewsBias, entryInNewsWin);
      if(StringFind(openComment, "NEWS") >= 0)
         entryInNewsWin = 1;
   }

   MqlDateTime dtOpen;
   TimeToStruct(openTime, dtOpen);
   string dirStr    = (openDealType == DEAL_TYPE_BUY) ? "BUY" : "SELL";
   string reasonStr = isTimeStop ? "TIME_STOP" : ((exitReason == DEAL_REASON_TP) ? "TP" : ((exitReason == DEAL_REASON_SL) ? (totalNetProfit >= 0.0 ? "SL+" : "SL") : "OTHER"));
   double rMultiple = (initRiskMoney > 1e-6) ? (totalNetProfit / initRiskMoney) : 0.0;

   // Write full CSV trade journal entry (frozen at entry + R-Multiple)
   AppendTradeJournalRow(closeTime, ctx.symbol, dirStr, methodUsed, entryScore,
                         openPrice, closePrice, totalNetProfit, reasonStr,
                         emaDistAtr, rsiAtEntry, adxAtEntry, atrRatio, wickRatio,
                         dtOpen.hour, spreadAtEntry, entryNewsBias, entryInNewsWin,
                         mtfAlignedCnt, roomToSnrAtr, h1SlopeAtr, initRiskMoney, rMultiple);

   if(isTimeStop)
      return;

   if(totalNetProfit < 0.0 && exitReason == DEAL_REASON_SL)
   {
      // Same-Direction SL Lock: after 2 consecutive SLs in same direction, lock that direction until HTF trend flips
      if(openDealType == DEAL_TYPE_BUY)
      {
         ctx.consecBuySL++;
         ctx.consecSellSL = 0;
         if(ctx.consecBuySL >= 2)
         {
            ctx.blockedDir        = 1;
            ctx.blockedAtHtfTrend = ctx.eval.htfTrend;
            ctx.blockedDirDay     = g_statsDayStart;
            PrintFormat("[DIR-LOCK] %s BUY dikunci setelah %d SL beruntun (tunggu HTF %s berubah)",
                        ctx.symbol, ctx.consecBuySL, ctx.blockedAtHtfTrend);
         }
      }
      else if(openDealType == DEAL_TYPE_SELL)
      {
         ctx.consecSellSL++;
         ctx.consecBuySL = 0;
         if(ctx.consecSellSL >= 2)
         {
            ctx.blockedDir        = -1;
            ctx.blockedAtHtfTrend = ctx.eval.htfTrend;
            ctx.blockedDirDay     = g_statsDayStart;
            PrintFormat("[DIR-LOCK] %s SELL dikunci setelah %d SL beruntun (tunggu HTF %s berubah)",
                        ctx.symbol, ctx.consecSellSL, ctx.blockedAtHtfTrend);
         }
      }

      // --- LOSS AUTOPSY: Gradual & Bounded Per-Pair Learning (Fixes B1, B2, B3, B7) ---
      ctx.learn.losses++;
      ctx.learn.consecLosses++;
      ctx.learn.consecWins = 0;

      // Circuit Breaker tracking for today's consecutive SL signals
      if(closeTime >= GetDayStart(TimeCurrent()))
      {
         g_dailyStats.consecGlobalSLToday++;
         if(g_circuitBreakerEnabled && InpMaxConsecGlobalLoss > 0 && g_dailyStats.consecGlobalSLToday >= InpMaxConsecGlobalLoss)
         {
            g_dailyStats.circuitBreakerUntil = closeTime + InpCircuitBreakerMinutes * 60;
            PrintFormat("[CIRCUIT BREAKER] %d SL beruntun hari ini -> Jeda entry %d menit s/d %s WIB (Server %s)",
                        g_dailyStats.consecGlobalSLToday, InpCircuitBreakerMinutes,
                        TimeToString(ServerTimeToWIB(g_dailyStats.circuitBreakerUntil), TIME_MINUTES),
                        TimeToString(g_dailyStats.circuitBreakerUntil, TIME_MINUTES));
         }
      }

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
      else if(StringFind(methodUsed, "TREND+FIBO") >= 0 || StringFind(methodUsed, "MOMENTUM") >= 0 ||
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

      // 3. Gradual EMA21 overextension tightening (bounded >= 0.75 ATR; skip for pure expansion MOMENTUM)
      if(emaDistAtr > 0.90 && methodUsed != "MOMENTUM")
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
      ctx.consecBuySL  = 0;
      ctx.consecSellSL = 0;
      ctx.blockedDir   = 0;
      ctx.learn.consecWins++;
      ctx.learn.consecLosses = 0;

      if(closeTime >= GetDayStart(TimeCurrent()))
         g_dailyStats.consecGlobalSLToday = 0;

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
   bool             outIsTimeStop[];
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
         if(dealMagic != InpMagicNumber && dealMagic != 0)
            continue;
         // Learn from broker TP/SL exits, Smart Reversal Cut-Loss exits, AND Time-Stop exits
         ENUM_DEAL_REASON reason = (ENUM_DEAL_REASON)HistoryDealGetInteger(dealTicket, DEAL_REASON);
         bool isRevExit = (reason == DEAL_REASON_EXPERT && IsPositionReversalClosed(posId));
         bool isTsExit  = (reason == DEAL_REASON_EXPERT && IsPositionTimeStopClosed(posId));
         if(reason != DEAL_REASON_SL && reason != DEAL_REASON_TP && !isRevExit && !isTsExit)
            continue;

         ArrayResize(outPosIds,     outCount + 1);
         ArrayResize(outSyms,       outCount + 1);
         ArrayResize(outTimes,      outCount + 1);
         ArrayResize(outPrices,     outCount + 1);
         ArrayResize(outProfits,    outCount + 1);
         ArrayResize(outReasons,    outCount + 1);
         ArrayResize(outIsTimeStop, outCount + 1);

         outPosIds[outCount]     = posId;
         outSyms[outCount]       = HistoryDealGetString(dealTicket, DEAL_SYMBOL);
         outTimes[outCount]      = (datetime)HistoryDealGetInteger(dealTicket, DEAL_TIME);
         outPrices[outCount]     = HistoryDealGetDouble(dealTicket, DEAL_PRICE);
         outProfits[outCount]    = HistoryDealGetDouble(dealTicket, DEAL_PROFIT) +
                                   HistoryDealGetDouble(dealTicket, DEAL_SWAP) +
                                   HistoryDealGetDouble(dealTicket, DEAL_COMMISSION) +
                                   HistoryDealGetDouble(dealTicket, DEAL_FEE);
         outReasons[outCount]    = isRevExit ? DEAL_REASON_SL : reason;
         outIsTimeStop[outCount] = isTsExit;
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
      double   aggRiskMoney = 0.0;
      PositionRiskMeta snapK;
      if(GetPositionEntrySnapshot(outPosIds[k], snapK))
         aggRiskMoney += snapK.initRiskMoney;

      for(int k2 = k + 1; k2 < outCount; k2++)
      {
         if(IsPositionAlreadyLearned(outPosIds[k2]) || outSyms[k2] != outSyms[k])
            continue;
         if(outReasons[k2] != outReasons[k] || outIsTimeStop[k2] != outIsTimeStop[k] ||
            MathAbs((long)(outTimes[k2] - outTimes[k])) > 60)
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
                  PositionRiskMeta snapK2;
                  if(GetPositionEntrySnapshot(outPosIds[k2], snapK2))
                     aggRiskMoney += snapK2.initRiskMoney;
                  MarkPositionLearned(outPosIds[k2]);
               }
               break;
            }
         }
      }

      AutopsyAndLearnSignalOutcome(g_pairs[pairIdx], outPosIds[k], inTimes[inIdx], latestClose,
                                   inPrices[inIdx], outPrices[k], inTypes[inIdx],
                                   inComments[inIdx], aggProfit, outReasons[k],
                                   aggRiskMoney, outIsTimeStop[k]);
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
      double curBal = AccountInfoDouble(ACCOUNT_BALANCE);
      if(curBal <= 0.0) curBal = AccountInfoDouble(ACCOUNT_EQUITY);
      if(curBal > 0.0) g_dayStartBalance = curBal;
      g_dailyStats.peakPLToday         = 0.0;
      g_dailyStats.paceMode            = PACE_TURBO;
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
      }

      datetime lookbackStart = now - 14 * 86400;
      if(HistorySelect(lookbackStart, now + 86400))
      {
         int   totalDeals = HistoryDealsTotal();
         ulong hInPosIds[];
         int   hInCnt = 0;

         // Pass 1: Collect PositionIDs opened by this EA (DEAL_ENTRY_IN with InpMagicNumber)
         for(int i = 0; i < totalDeals; i++)
         {
            ulong dealTicket = HistoryDealGetTicket(i);
            if(dealTicket == 0)
               continue;
            if((ulong)HistoryDealGetInteger(dealTicket, DEAL_MAGIC) != InpMagicNumber)
               continue;
            ENUM_DEAL_ENTRY entryType = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(dealTicket, DEAL_ENTRY);
            if(entryType == DEAL_ENTRY_IN)
            {
               ulong pid = (ulong)HistoryDealGetInteger(dealTicket, DEAL_POSITION_ID);
               if(pid > 0)
               {
                  ArrayResize(hInPosIds, hInCnt + 1);
                  hInPosIds[hInCnt++] = pid;
               }
               datetime dealTime = (datetime)HistoryDealGetInteger(dealTicket, DEAL_TIME);
               if(dealTime >= dayStart)
                  g_dailyStats.entriesToday++;
            }
         }

         // Pass 2: Aggregate OUT deals (inherit ownership when broker sets server-side SL/TP DEAL_MAGIC == 0)
         for(int i = 0; i < totalDeals; i++)
         {
            ulong dealTicket = HistoryDealGetTicket(i);
            if(dealTicket == 0)
               continue;

            ENUM_DEAL_ENTRY entryType = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(dealTicket, DEAL_ENTRY);
            if(entryType != DEAL_ENTRY_OUT && entryType != DEAL_ENTRY_INOUT && entryType != DEAL_ENTRY_OUT_BY)
               continue;

            ulong dealMagic = (ulong)HistoryDealGetInteger(dealTicket, DEAL_MAGIC);
            if(dealMagic != InpMagicNumber)
            {
               if(dealMagic != 0)
                  continue;
               ulong pid = (ulong)HistoryDealGetInteger(dealTicket, DEAL_POSITION_ID);
               bool  foundIn = false;
               for(int m = 0; m < hInCnt; m++)
               {
                  if(hInPosIds[m] == pid) { foundIn = true; break; }
               }
               if(!foundIn)
                  continue;
            }

            string   dealSym   = HistoryDealGetString(dealTicket, DEAL_SYMBOL);
            datetime dealTime  = (datetime)HistoryDealGetInteger(dealTicket, DEAL_TIME);
            double   netProfit = HistoryDealGetDouble(dealTicket, DEAL_PROFIT) +
                                 HistoryDealGetDouble(dealTicket, DEAL_SWAP) +
                                 HistoryDealGetDouble(dealTicket, DEAL_COMMISSION) +
                                 HistoryDealGetDouble(dealTicket, DEAL_FEE);

            for(int p = 0; p < g_pairCount; p++)
            {
               if(g_pairs[p].symbol == dealSym)
               {
                  if(dealTime > g_pairs[p].lastCloseTime)
                     g_pairs[p].lastCloseTime = dealTime;
                  if(netProfit < 0.0 && dealTime > g_pairs[p].lastLossCloseTime)
                     g_pairs[p].lastLossCloseTime = dealTime;
               }
            }

            if(dealTime >= dayStart)
               g_dailyStats.realizedPLToday += netProfit;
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

   // Dynamic 3-Stage Daily Profit Pacing (with smooth anti-thrash hysteresis)
   double plNow     = g_dailyStats.totalPLToday;
   double thBoost   = GetEffectiveBoostTarget();
   double thNormal  = GetEffectiveNormalTarget();
   double thMaxProf = GetEffectiveMaxProfitTarget();
   double thMaxLoss = GetEffectiveMaxLossLimit();
   double hystDown1 = MathMax(0.25, thBoost * 0.03);
   double hystDown2 = MathMax(0.50, thNormal * 0.025);

   ENUM_DAILY_PACE_MODE prevPace = g_dailyStats.paceMode;
   ENUM_DAILY_PACE_MODE nextPace = prevPace;

   if(prevPace == PACE_TURBO)
   {
      if(plNow >= thNormal)     nextPace = PACE_NORMAL;
      else if(plNow >= thBoost) nextPace = PACE_BOOST;
   }
   else if(prevPace == PACE_BOOST)
   {
      if(plNow >= thNormal)                 nextPace = PACE_NORMAL;
      else if(plNow <= (thBoost - hystDown1)) nextPace = PACE_TURBO;
   }
   else // PACE_NORMAL
   {
      if(plNow <= (thBoost - hystDown1))       nextPace = PACE_TURBO;
      else if(plNow <= (thNormal - hystDown2)) nextPace = PACE_BOOST;
   }

   if(nextPace != prevPace)
   {
      g_dailyStats.paceMode = nextPace;
      g_telemetryDirty      = true;
      PrintFormat("[PACE GEAR SHIFT] Total P/L Harian %+.2f -> Mode otomatis beralih: %s -> %s",
                  plNow, GetPaceModeBanner(prevPace), GetPaceModeBanner(nextPace));
   }

   g_dailyStats.minTargetReached    = (g_dailyStats.paceMode != PACE_TURBO);
   g_dailyStats.profitTargetReached = false;
   g_dailyStats.lossLimitReached    = false;

   if(InpEnableDailyLimits)
   {
      if(g_dailyStats.realizedPLToday >= thMaxProf ||
         g_dailyStats.totalPLToday    >= thMaxProf)
      {
         g_dailyStats.profitTargetReached = true;
         if(InpAutoCloseOnDailyLimit && CountTotalMyOpenPositions() > 0)
         {
            CloseAllMyOpenPositions(StringFormat("Target Max Profit Harian Tercapai (+%.2f >= +%.2f)",
                                                 g_dailyStats.totalPLToday, thMaxProf));
         }
      }
      else if(g_dailyStats.realizedPLToday <= -thMaxLoss ||
              g_dailyStats.totalPLToday    <= -thMaxLoss)
      {
         g_dailyStats.lossLimitReached = true;
         if(InpAutoCloseOnDailyLimit && CountTotalMyOpenPositions() > 0)
         {
            CloseAllMyOpenPositions(StringFormat("Batas Max Loss Harian Tercapai (%.2f <= -%.2f)",
                                                 g_dailyStats.totalPLToday, thMaxLoss));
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

   // Find highest-quality Support & Resistance based on touch count + proximity (within 8x ATR)
   double bestSup     = 0.0;
   double bestRes     = 0.0;
   int    bestSupTch  = 0;
   int    bestResTch  = 0;
   double bestSupSc   = -1e18;
   double bestResSc   = -1e18;
   double minSupDist  = 1e18;
   double minResDist  = 1e18;
   double maxScanDist = atr1 * 8.0;

   for(int i = 0; i < nLows; i++)
   {
      double lvl = pivLows[i];
      if(lvl <= close1 + zoneWidth * 0.4)
      {
         double dist = MathAbs(close1 - lvl);
         if(dist > maxScanDist)
            continue;
         int touches = 0;
         for(int j = 0; j < nLows; j++)
            if(MathAbs(pivLows[j] - lvl) <= zoneWidth) touches++;
         for(int j = 0; j < nHighs; j++)
            if(MathAbs(pivHighs[j] - lvl) <= zoneWidth) touches++; // SBR/RBS flip zone

         double scoreLvl = (double)touches * 2.5 - (dist / MathMax(atr1, 1e-9)) * 0.6;
         if(scoreLvl > bestSupSc + 1e-6 || (MathAbs(scoreLvl - bestSupSc) <= 1e-6 && dist < minSupDist))
         {
            bestSupSc  = scoreLvl;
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
         double dist = MathAbs(lvl - close1);
         if(dist > maxScanDist)
            continue;
         int touches = 0;
         for(int j = 0; j < nHighs; j++)
            if(MathAbs(pivHighs[j] - lvl) <= zoneWidth) touches++;
         for(int j = 0; j < nLows; j++)
            if(MathAbs(pivLows[j] - lvl) <= zoneWidth) touches++;

         double scoreLvl = (double)touches * 2.5 - (dist / MathMax(atr1, 1e-9)) * 0.6;
         if(scoreLvl > bestResSc + 1e-6 || (MathAbs(scoreLvl - bestResSc) <= 1e-6 && dist < minResDist))
         {
            bestResSc  = scoreLvl;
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

   // 2. SnR Breakout / SBR-RBS Retest Detection:
   //    BUY Breakout: bar[2] was below Resistance, bar[1] broke and closed above Resistance (or RBS retest of broken resistance)
   for(int i = 0; i < nHighs; i++)
   {
      double rLvl = pivHighs[i];
      bool freshBreak = (close2 <= rLvl && close1 > rLvl + 0.08 * atr1 && (close1 - rLvl) <= 0.90 * atr1 && close1 > open1);
      bool rbsRetest  = (close2 > rLvl && low1 <= rLvl + zoneWidth * 0.6 && low1 >= rLvl - zoneWidth * 0.5 && close1 > rLvl && close1 > open1);
      if(freshBreak || rbsRetest)
      {
         snr.buyBreakout = true;
         break;
      }
   }

   //    SELL Breakout: bar[2] was above Support, bar[1] broke and closed below Support (or SBR retest of broken support)
   for(int i = 0; i < nLows; i++)
   {
      double sLvl = pivLows[i];
      bool freshBreak = (close2 >= sLvl && close1 < sLvl - 0.08 * atr1 && (sLvl - close1) <= 0.90 * atr1 && close1 < open1);
      bool sbrRetest  = (close2 < sLvl && high1 >= sLvl - zoneWidth * 0.6 && high1 <= sLvl + zoneWidth * 0.5 && close1 < sLvl && close1 < open1);
      if(freshBreak || sbrRetest)
      {
         snr.sellBreakout = true;
         break;
      }
   }

   if(snr.buyBounce)         snr.label = "SUP BOUNCE (BUY)";
   else if(snr.sellBounce)   snr.label = "RES BOUNCE (SELL)";
   else if(snr.buyBreakout)  snr.label = "RES BREAK/RBS (BUY)";
   else if(snr.sellBreakout) snr.label = "SUP BREAK/SBR (SELL)";
   else                      snr.label = StringFormat("S(%d) / R(%d)", snr.supportTouches, snr.resistanceTouches);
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
            bool legInvalidated = false;
            if(pivLowIdx[b] > pivHighIdx[a])
            {
               // Bull impulse: ensure swing low has not been broken by subsequent bars
               for(int k = 1; k < pivHighIdx[a]; k++)
               {
                  if(rates[k].low < pivLowVal[b])
                  {
                     legInvalidated = true;
                     break;
                  }
               }
            }
            else
            {
               // Bear impulse: ensure swing high has not been broken by subsequent bars
               for(int k = 1; k < pivLowIdx[b]; k++)
               {
                  if(rates[k].high > pivHighVal[a])
                  {
                     legInvalidated = true;
                     break;
                  }
               }
            }
            if(legInvalidated)
               continue;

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
   // Only evaluate Asian Range Sweep/Breakout during London & NY sessions (07:00 - 19:00 server), allow BTC 24/7 on Weekend
   if(dt.hour < 7 || dt.hour >= 19 || (!IsBitcoinSymbol(ctx.symbol) && (dt.day_of_week == 0 || dt.day_of_week == 6)))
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
   if(g_dailyStats.paceMode == PACE_NORMAL)
      baseReq = MathMax(InpMinConfluenceScore, 85);
   else if(g_dailyStats.paceMode == PACE_BOOST)
      baseReq = MathMax(InpMinConfluenceScore, 82);
   return InpEnableSelfLearning ? MathMax(ctx.learn.adaptiveMinScore, baseReq) : baseReq;
}

bool IsMethodHealthyInML(const PairContext &ctx, const string methodName)
{
   MethodRevisionRule rule;
   if(!FindPairMethodRevisionRule(ctx, methodName, rule))
      return true;
   return (rule.tier != "REVISE" && rule.tier != "STRICT_REVISE");
}

void AppendMethodCandidate(string &arr[], int &cnt, const string meth)
{
   for(int i = 0; i < cnt; i++)
   {
      if(arr[i] == meth)
         return;
   }
   ArrayResize(arr, cnt + 1);
   arr[cnt] = meth;
   cnt++;
}

//+------------------------------------------------------------------+
//| Method 10: Big-Candle Momentum >=60p on M5 & M15 (XAUUSD/BTCUSD) |
//| Rules:                                                           |
//|  1. Closed M5 or M15 impulse body >= InpMomentumMinBodyPips(60p) |
//|  2. Left-side traffic is clean / void (breakout or <=2 body bars)|
//|  3. Invalidated immediately if price retraces > 50% of body      |
//|  4. Entry on 10%-45% shallow pullback bounce OR full Marubozu    |
//+------------------------------------------------------------------+
bool CheckSingleTFMomentum(const PairContext &ctx, const ENUM_TIMEFRAMES tf,
                           const double curBid, const double curAsk,
                           bool &buyOut, bool &sellOut,
                           double &bodyPipsOut, bool &fullVoidOut,
                           datetime &impIdOut, string &noteOut)
{
   buyOut      = false;
   sellOut     = false;
   bodyPipsOut = 0.0;
   fullVoidOut = false;
   impIdOut    = 0;
   noteOut     = "";

   int lookback = MathMax(8, InpMomentumLeftVoidBars);
   int needed   = lookback + 5;
   MqlRates r[];
   ArraySetAsSeries(r, true);
   if(CopyRates(ctx.symbol, tf, 0, needed, r) < needed)
      return false;

   string tfLbl         = TimeframeShortName(tf);
   double maxRetFrac    = MathMax(0.20, MathMin(0.70, InpMomentumMaxRetracePct));
   double maxEntryRetFr = MathMax(0.15, maxRetFrac - 0.05); // e.g. 0.45 when maxRetFrac = 0.50

   for(int impShift = 1; impShift <= 2; impShift++)
   {
      datetime impId = r[impShift].time + ((tf == PERIOD_M15) ? 1 : 0);
      if(ctx.lastMomentumImpulseId > 0 && impId == ctx.lastMomentumImpulseId)
         continue;

      double oImp = r[impShift].open;
      double hImp = r[impShift].high;
      double lImp = r[impShift].low;
      double cImp = r[impShift].close;
      double rng  = hImp - lImp;
      if(rng <= 0.0)
         continue;

      double body     = MathAbs(cImp - oImp);
      double bodyPips = PriceToPips(ctx.symbol, body);
      if(bodyPips < InpMomentumMinBodyPips || body < 0.60 * rng)
         continue;

      if(cImp > oImp)
      {
         double uWick = hImp - cImp;
         if(uWick > 0.25 * rng)
            continue;

         // Check Left-Side Clean Traffic / Void over previous `lookback` bars
         double highestLeftHigh    = r[impShift + 1].high;
         double highestLeftBodyTop = MathMax(r[impShift + 1].open, r[impShift + 1].close);
         int    congestionBars     = 0;
         double zoneLo             = cImp - 0.10 * body;
         double zoneHi             = cImp + 0.55 * body;

         for(int s = impShift + 1; s <= impShift + lookback; s++)
         {
            if(r[s].high > highestLeftHigh)
               highestLeftHigh = r[s].high;
            double bTop = MathMax(r[s].open, r[s].close);
            double bBot = MathMin(r[s].open, r[s].close);
            if(bTop > highestLeftBodyTop)
               highestLeftBodyTop = bTop;
            if(bTop >= zoneLo && bBot <= zoneHi)
               congestionBars++;
         }

         bool isCleanBreakHigh = (cImp >= highestLeftHigh);
         bool noCloseWallAbove = !(highestLeftHigh > cImp && (highestLeftHigh - cImp) < 0.25 * body);
         bool leftVoidBuy      = (isCleanBreakHigh || (cImp > highestLeftBodyTop && congestionBars <= 2 && noCloseWallAbove));
         if(!leftVoidBuy)
            continue;

         // Track deepest pullback since impulse candle closed
         double lowestAfter = curBid;
         for(int s = 0; s < impShift; s++)
         {
            if(r[s].low < lowestAfter)
               lowestAfter = r[s].low;
         }
         double retraceDist = MathMax(0.0, cImp - lowestAfter);
         double retracePct  = retraceDist / body;

         // Strict 50% Half-Candle Invalidation Rule
         if(retracePct > maxRetFrac)
            continue;
         if(curAsk > cImp + 0.30 * body)
            continue;

         long secSinceBar0 = (long)TimeCurrent() - (long)r[0].time;
         bool isFullMarubozuBuy = (impShift == 1 && secSinceBar0 >= 0 && secSinceBar0 <= 65 &&
                                   uWick <= 0.08 * rng && body >= 0.82 * rng &&
                                   MathAbs(curBid - cImp) <= 0.15 * body);
         bool isPullbackBounceBuy = (retracePct >= 0.10 && retracePct <= maxEntryRetFr &&
                                     curBid >= lowestAfter + 0.05 * body &&
                                     curBid <= cImp + 0.12 * body);

         if(isFullMarubozuBuy || isPullbackBounceBuy)
         {
            buyOut      = true;
            bodyPipsOut = bodyPips;
            fullVoidOut = isCleanBreakHigh;
            impIdOut    = impId;
            noteOut     = StringFormat("MOM_%s_B[+%.0fp|%s|Ret:%.0f%%]",
                                       tfLbl, bodyPips,
                                       (isFullMarubozuBuy ? "ClosePenuh" : "Retrace"),
                                       retracePct * 100.0);
            return true;
         }
      }
      else if(oImp > cImp)
      {
         double lWick = cImp - lImp;
         if(lWick > 0.25 * rng)
            continue;

         // Check Left-Side Clean Traffic / Void over previous `lookback` bars
         double lowestLeftLow      = r[impShift + 1].low;
         double lowestLeftBodyBot  = MathMin(r[impShift + 1].open, r[impShift + 1].close);
         int    congestionBarsS    = 0;
         double zoneHiS            = cImp + 0.10 * body;
         double zoneLoS            = cImp - 0.55 * body;

         for(int s = impShift + 1; s <= impShift + lookback; s++)
         {
            if(r[s].low < lowestLeftLow)
               lowestLeftLow = r[s].low;
            double bTop = MathMax(r[s].open, r[s].close);
            double bBot = MathMin(r[s].open, r[s].close);
            if(bBot < lowestLeftBodyBot)
               lowestLeftBodyBot = bBot;
            if(bTop >= zoneLoS && bBot <= zoneHiS)
               congestionBarsS++;
         }

         bool isCleanBreakLow  = (cImp <= lowestLeftLow);
         bool noCloseFloorBlw  = !(lowestLeftLow > 0.0 && lowestLeftLow < cImp && (cImp - lowestLeftLow) < 0.25 * body);
         bool leftVoidSell     = (isCleanBreakLow || (cImp < lowestLeftBodyBot && congestionBarsS <= 2 && noCloseFloorBlw));
         if(!leftVoidSell)
            continue;

         // Track highest pullback since bearish impulse candle closed
         double highestAfter = curAsk;
         for(int s = 0; s < impShift; s++)
         {
            if(r[s].high > highestAfter)
               highestAfter = r[s].high;
         }
         double retraceDistS = MathMax(0.0, highestAfter - cImp);
         double retracePctS  = retraceDistS / body;

         // Strict 50% Half-Candle Invalidation Rule
         if(retracePctS > maxRetFrac)
            continue;
         if(curBid < cImp - 0.30 * body)
            continue;

         long secSinceBar0S = (long)TimeCurrent() - (long)r[0].time;
         bool isFullMarubozuSell = (impShift == 1 && secSinceBar0S >= 0 && secSinceBar0S <= 65 &&
                                    lWick <= 0.08 * rng && body >= 0.82 * rng &&
                                    MathAbs(curAsk - cImp) <= 0.15 * body);
         bool isPullbackBounceSell = (retracePctS >= 0.10 && retracePctS <= maxEntryRetFr &&
                                      curAsk <= highestAfter - 0.05 * body &&
                                      curAsk >= cImp - 0.12 * body);

         if(isFullMarubozuSell || isPullbackBounceSell)
         {
            sellOut     = true;
            bodyPipsOut = bodyPips;
            fullVoidOut = isCleanBreakLow;
            impIdOut    = impId;
            noteOut     = StringFormat("MOM_%s_S[-%.0fp|%s|Ret:%.0f%%]",
                                       tfLbl, bodyPips,
                                       (isFullMarubozuSell ? "ClosePenuh" : "Retrace"),
                                       retracePctS * 100.0);
            return true;
         }
      }
   }
   return false;
}

bool EvaluatePairMomentumM5M15(const PairContext &ctx, const double curBid, const double curAsk,
                               bool &momBuyOut, bool &momSellOut,
                               double &momBodyPipsOut, bool &momFullVoidOut,
                               datetime &momImpIdOut, string &momNoteOut)
{
   momBuyOut      = false;
   momSellOut     = false;
   momBodyPipsOut = 0.0;
   momFullVoidOut = false;
   momImpIdOut    = 0;
   momNoteOut     = "";

   if(!InpEnableMethodMomentum)
      return false;
   if(!IsGoldSymbol(ctx.symbol) && !IsBitcoinSymbol(ctx.symbol))
      return false;
   if(curBid <= 0.0 || curAsk <= 0.0)
      return false;

   // Check M15 first (stronger institutional impulse), then M5
   if(CheckSingleTFMomentum(ctx, PERIOD_M15, curBid, curAsk, momBuyOut, momSellOut, momBodyPipsOut, momFullVoidOut, momImpIdOut, momNoteOut))
      return true;
   if(CheckSingleTFMomentum(ctx, PERIOD_M5, curBid, curAsk, momBuyOut, momSellOut, momBodyPipsOut, momFullVoidOut, momImpIdOut, momNoteOut))
      return true;

   return false;
}

//+------------------------------------------------------------------+
//| Multi-Timeframe (H4+H1+M15+M5/M1) & 10-Method Confluence Engine  |
//+------------------------------------------------------------------+
bool EvaluatePairConfluence(PairContext &ctx, const bool useLiveIntrabar = false)
{
   ENUM_TIMEFRAMES effTF = ctx.entryTF;
   bool isFastMtf = (IsFastMtfSymbol(ctx.symbol) && effTF != InpEntryTF);

   SignalEvaluation eval;
   eval.buyScore           = 0;
   eval.sellScore          = 0;
   eval.buyMethodCount     = 0;
   eval.sellMethodCount    = 0;
   eval.buyMethodValid     = false;
   eval.sellMethodValid    = false;
   eval.buyMethodName      = "-";
   eval.sellMethodName     = "-";
   eval.volatilityOK       = true;
   eval.htfTrend           = "NEUTRAL";
   eval.ltfStructure       = "NEUTRAL";
   eval.mtfSummary         = "WAIT";
   eval.mtfBullCount       = 0;
   eval.mtfBearCount       = 0;
   eval.scanTfLabel        = TimeframeShortName(effTF);
   eval.atrPips            = 0.0;
   eval.m15AtrPips         = 0.0;
   eval.atrRatio           = 1.0;
   eval.rsiVal             = 0.0;
   eval.adxVal             = 0.0;
   eval.spreadPips         = 0.0;
   eval.emaDistAtr         = 0.0;
   eval.wickRatio          = 0.0;
   eval.buyRoomAtr         = 4.0;
   eval.sellRoomAtr        = 4.0;
   eval.h1EmaSlopeAtr      = 0.0;
   eval.buyCandidatesCsv   = "";
   eval.sellCandidatesCsv  = "";
   eval.revisedBlockedNote = "";
   eval.momentumImpulseId  = 0;
   eval.momentumNote       = "";
   eval.statusNote         = "Menganalisis...";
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
   if(CopyRates(ctx.symbol, InpEntryTF, 0, barsNeeded, m15Rates) < barsNeeded) return false;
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

   bool useBar0 = (useLiveIntrabar && IsAnyTurboActive(ctx.symbol) && (ltfRates[0].high - ltfRates[0].low) >= 0.35 * atr1);
   int  b1      = useBar0 ? 0 : 1;
   int  b2      = b1 + 1;

   eval.atrPips    = PriceToPips(ctx.symbol, atr1);
   eval.m15AtrPips = PriceToPips(ctx.symbol, m15Atr1);
   eval.atrRatio   = (avgAtr50 > 0.0) ? (atr1 / avgAtr50) : 1.0;
   eval.rsiVal     = (useBar0 && rsi[0] > 0.0) ? rsi[0] : rsi[1];
   eval.adxVal     = (useBar0 && adx[0] > 0.0) ? adx[0] : adx[1];

   if(InpUseRelativeATR)
   {
      double minAtrRat = IsAnyTurboActive(ctx.symbol) ? MathMin(InpMinAtrRatio, 0.42) : InpMinAtrRatio;
      eval.volatilityOK = (eval.atrRatio >= minAtrRat && eval.atrRatio <= InpMaxAtrRatio);
   }

   // Compute Auto-Fibonacci & Support/Resistance (SnR) on M15 structural timeframe when entryTF < M15
   if(PeriodSeconds(effTF) < PeriodSeconds(InpEntryTF))
   {
      ComputeAutoFibonacci(ctx.symbol, m15Atr1, m15Rates, InpFiboLookbackBars + 5, eval.fibo);
      ComputeSupportResistance(ctx.symbol, m15Atr1, m15Rates, InpSnRLookbackBars + 5, eval.snr);
   }
   else
   {
      ComputeAutoFibonacci(ctx.symbol, atr1, ltfRates, InpFiboLookbackBars + 5, eval.fibo);
      ComputeSupportResistance(ctx.symbol, atr1, ltfRates, InpSnRLookbackBars + 5, eval.snr);
   }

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

   double rawH1Slope = (h1Atr1 > 0.0) ? ((h1Fast[1] - h1Fast[4]) / h1Atr1) : 0.0;
   eval.h1EmaSlopeAtr = MathMax(-5.0, MathMin(5.0, rawH1Slope));
   eval.buyRoomAtr    = (eval.snr.valid && eval.snr.resistanceLevel > c1 && m15Atr1 > 0.0)
                        ? MathMin(5.0, (eval.snr.resistanceLevel - c1) / m15Atr1) : 4.0;
   eval.sellRoomAtr   = (eval.snr.valid && eval.snr.supportLevel > 0.0 && c1 > eval.snr.supportLevel && m15Atr1 > 0.0)
                        ? MathMin(5.0, (c1 - eval.snr.supportLevel) / m15Atr1) : 4.0;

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

   // Method 1: Trend + EMA Pullback + Fibonacci (Requires ADX >= 22 to avoid sideways traps)
   bool m1Buy  = InpEnableMethodTrendFibo && (adx[b1] >= 22.0) && (htfBull || (isFastMtf && h4Bull && m15Bull)) && ltfBull && buyPullback  && !blockedByResWall  && candleSafeBuy  && notOverextBuy  && rsiSafeBuy  && fiboZoneBuyOK;
   bool m1Sell = InpEnableMethodTrendFibo && (adx[b1] >= 22.0) && (htfBear || (isFastMtf && h4Bear && m15Bear)) && ltfBear && sellPullback && !blockedBySupFloor && candleSafeSell && notOverextSell && rsiSafeSell && fiboZoneSellOK;

   // Method 2: Support & Resistance (SnR) Bounce
   bool m2Buy  = InpEnableMethodSnRBounce && eval.snr.buyBounce  && !htfBear && (htfBull || m15Bull || ltfBull || fiboGoldenBuy)  && !blockedByResWall  && candleSafeBuy  && notOverextBuy  && rsiSafeBuy  && fiboZoneBuyOK;
   bool m2Sell = InpEnableMethodSnRBounce && eval.snr.sellBounce && !htfBull && (htfBear || m15Bear || ltfBear || fiboGoldenSell) && !blockedBySupFloor && candleSafeSell && notOverextSell && rsiSafeSell && fiboZoneSellOK;

   // Method 3: SnR Breakout / SBR-RBS Retest
   bool m3Buy  = InpEnableMethodSnRBreak  && eval.snr.buyBreakout  && htfBull && ltfBull && (hist1 > hist2) && candleSafe && notOverextBuy  && (plusDI[b1] > minusDI[b1]) && (rsi[b1] <= MathMin(62.0, maxBuyRsiLimit) && rsi[b1] >= 45.0) && fiboZoneBuyOK;
   bool m3Sell = InpEnableMethodSnRBreak  && eval.snr.sellBreakout && htfBear && ltfBear && (hist1 < hist2) && candleSafe && notOverextSell && (minusDI[b1] > plusDI[b1]) && (rsi[b1] >= MathMax(38.0, minSellRsiLimit) && rsi[b1] <= 55.0) && fiboZoneSellOK;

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
   bool m5Buy  = InpEnableMethodLiqSweep && sweepBullCandle && (eval.emaDistAtr <= 1.85) && !(h4Bear && htfBear) && (htfBull || m15Bull || eval.snr.buyBounce || fiboGoldenBuy) && !blockedByResWall  && (rsi[b1] <= maxBuyRsiLimit && rsi[b1] >= 28.0);
   bool m5Sell = InpEnableMethodLiqSweep && sweepBearCandle && (eval.emaDistAtr <= 1.85) && !(h4Bull && htfBull) && (htfBear || m15Bear || eval.snr.sellBounce || fiboGoldenSell) && !blockedBySupFloor && (rsi[b1] >= minSellRsiLimit && rsi[b1] <= 72.0);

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
   bool m7Buy  = InpEnableMethodBBReversal && bbBuyReject  && (eval.emaDistAtr <= 1.85) && !(h4Bear && htfBear) && (eval.snr.buyBounce  || fiboGoldenBuy  || htfBull || m15Bull) && !blockedByResWall  && candleSafeBuy;
   bool m7Sell = InpEnableMethodBBReversal && bbSellReject && (eval.emaDistAtr <= 1.85) && !(h4Bull && htfBull) && (eval.snr.sellBounce || fiboGoldenSell || htfBear || m15Bear) && !blockedBySupFloor && candleSafeSell;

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

   // Method 10: Big-Candle Momentum >=60p on M5 & M15 (XAUUSD & BTCUSD, Left-Side Void + <=50% Retrace Rule)
   bool     m10Buy       = false;
   bool     m10Sell      = false;
   double   momBodyPips  = 0.0;
   bool     momFullVoid  = false;
   datetime momImpId     = 0;
   string   momNote      = "";
   double   refBidMom    = (tick.bid > 0.0) ? tick.bid : c1;
   double   refAskMom    = (tick.ask > 0.0) ? tick.ask : c1;
   if(EvaluatePairMomentumM5M15(ctx, refBidMom, refAskMom, m10Buy, m10Sell, momBodyPips, momFullVoid, momImpId, momNote))
   {
      if(m10Buy  && blockedByResWall)  m10Buy  = false;
      if(m10Sell && blockedBySupFloor) m10Sell = false;
      if(m10Buy || m10Sell)
      {
         eval.momentumImpulseId = momImpId;
         eval.momentumNote      = momNote;
         // Allow higher ATR expansion ratio (up to 4.2x) during genuine >=60p momentum breakouts
         if(InpUseRelativeATR)
         {
            double minAtrM = IsAnyTurboActive(ctx.symbol) ? MathMin(InpMinAtrRatio, 0.42) : InpMinAtrRatio;
            eval.volatilityOK = (eval.atrRatio >= minAtrM && eval.atrRatio <= MathMax(InpMaxAtrRatio, 4.20));
         }
      }
   }

   // AI Learned Rule: If solo SNR_BREAK repeatedly caused SL on THIS pair, require additional method confirmation
   if(InpEnableSelfLearning && ctx.learn.blockSoloBreak)
   {
      if(m3Buy  && !m1Buy  && !m4Buy  && !m5Buy  && !m6Buy  && !m8Buy  && !m9Buy  && !m10Buy)  m3Buy  = false;
      if(m3Sell && !m1Sell && !m4Sell && !m5Sell && !m6Sell && !m8Sell && !m9Sell && !m10Sell) m3Sell = false;
   }

   //=================================================================
   // Closed-Loop Layer-2 -> Layer-1 Strategy Revision Enforcement
   // Failing strategies are dynamically revised (tighter EMA/ADX/Wick/RSI/MTF/Confluence)
   // so Layer-1 stops generating high-loss-probability setups!
   //=================================================================
   double buyWickRat  = (body1 > 1e-9) ? MathMin(4.0, upperWick1 / body1) : ((range1 > 1e-9) ? (upperWick1 / range1) : 0.0);
   double sellWickRat = (body1 > 1e-9) ? MathMin(4.0, lowerWick1 / body1) : ((range1 > 1e-9) ? (lowerWick1 / range1) : 0.0);
   bool   diBullNow   = (plusDI[b1] > minusDI[b1]);
   bool   diBearNow   = (minusDI[b1] > plusDI[b1]);
   bool   atKeyBuyZ   = (eval.snr.buyBounce  || eval.snr.supportTouches >= 2    || (eval.fibo.valid && eval.fibo.isBullImpulse  && (eval.fibo.inGoldenZone || eval.fibo.inValidZone)));
   bool   atKeySellZ  = (eval.snr.sellBounce || eval.snr.resistanceTouches >= 2 || (eval.fibo.valid && !eval.fibo.isBullImpulse && (eval.fibo.inGoldenZone || eval.fibo.inValidZone)));

   int healthyBuyCnt =
      ((m1Buy  && IsMethodHealthyInML(ctx, "TREND+FIBO"))    ? 1 : 0) +
      ((m2Buy  && IsMethodHealthyInML(ctx, "SNR_BOUNCE"))    ? 1 : 0) +
      ((m3Buy  && IsMethodHealthyInML(ctx, "SNR_BREAK"))     ? 1 : 0) +
      ((m4Buy  && IsMethodHealthyInML(ctx, "FIBO+SNR+SAFE")) ? 1 : 0) +
      ((m5Buy  && IsMethodHealthyInML(ctx, "LIQ_SWEEP"))     ? 1 : 0) +
      ((m6Buy  && IsMethodHealthyInML(ctx, "EMA_MOMENTUM"))  ? 1 : 0) +
      ((m7Buy  && IsMethodHealthyInML(ctx, "BB_REVERSAL"))   ? 1 : 0) +
      ((m8Buy  && IsMethodHealthyInML(ctx, "ENGULF_PA"))     ? 1 : 0) +
      ((m9Buy  && IsMethodHealthyInML(ctx, "SESSION_ORB"))   ? 1 : 0) +
      ((m10Buy && IsMethodHealthyInML(ctx, "MOMENTUM"))      ? 1 : 0);

   int healthySellCnt =
      ((m1Sell  && IsMethodHealthyInML(ctx, "TREND+FIBO"))    ? 1 : 0) +
      ((m2Sell  && IsMethodHealthyInML(ctx, "SNR_BOUNCE"))    ? 1 : 0) +
      ((m3Sell  && IsMethodHealthyInML(ctx, "SNR_BREAK"))     ? 1 : 0) +
      ((m4Sell  && IsMethodHealthyInML(ctx, "FIBO+SNR+SAFE")) ? 1 : 0) +
      ((m5Sell  && IsMethodHealthyInML(ctx, "LIQ_SWEEP"))     ? 1 : 0) +
      ((m6Sell  && IsMethodHealthyInML(ctx, "EMA_MOMENTUM"))  ? 1 : 0) +
      ((m7Sell  && IsMethodHealthyInML(ctx, "BB_REVERSAL"))   ? 1 : 0) +
      ((m8Sell  && IsMethodHealthyInML(ctx, "ENGULF_PA"))     ? 1 : 0) +
      ((m9Sell  && IsMethodHealthyInML(ctx, "SESSION_ORB"))   ? 1 : 0) +
      ((m10Sell && IsMethodHealthyInML(ctx, "MOMENTUM"))      ? 1 : 0);

   string revFail = "";
   if(m1Buy  && !PassesMLMethodRevision(ctx, "TREND+FIBO",    true,  eval.emaDistAtr, buyWickRat,  eval.rsiVal, eval.adxVal, diBullNow, bullCnt, healthyBuyCnt,  atKeyBuyZ,  revFail)) { m1Buy  = false; if(eval.revisedBlockedNote == "") eval.revisedBlockedNote = revFail; }
   if(m2Buy  && !PassesMLMethodRevision(ctx, "SNR_BOUNCE",    true,  eval.emaDistAtr, buyWickRat,  eval.rsiVal, eval.adxVal, diBullNow, bullCnt, healthyBuyCnt,  atKeyBuyZ,  revFail)) { m2Buy  = false; if(eval.revisedBlockedNote == "") eval.revisedBlockedNote = revFail; }
   if(m3Buy  && !PassesMLMethodRevision(ctx, "SNR_BREAK",     true,  eval.emaDistAtr, buyWickRat,  eval.rsiVal, eval.adxVal, diBullNow, bullCnt, healthyBuyCnt,  atKeyBuyZ,  revFail)) { m3Buy  = false; if(eval.revisedBlockedNote == "") eval.revisedBlockedNote = revFail; }
   if(m4Buy  && !PassesMLMethodRevision(ctx, "FIBO+SNR+SAFE", true,  eval.emaDistAtr, buyWickRat,  eval.rsiVal, eval.adxVal, diBullNow, bullCnt, healthyBuyCnt,  atKeyBuyZ,  revFail)) { m4Buy  = false; if(eval.revisedBlockedNote == "") eval.revisedBlockedNote = revFail; }
   if(m5Buy  && !PassesMLMethodRevision(ctx, "LIQ_SWEEP",     true,  eval.emaDistAtr, buyWickRat,  eval.rsiVal, eval.adxVal, diBullNow, bullCnt, healthyBuyCnt,  atKeyBuyZ,  revFail)) { m5Buy  = false; if(eval.revisedBlockedNote == "") eval.revisedBlockedNote = revFail; }
   if(m6Buy  && !PassesMLMethodRevision(ctx, "EMA_MOMENTUM",  true,  eval.emaDistAtr, buyWickRat,  eval.rsiVal, eval.adxVal, diBullNow, bullCnt, healthyBuyCnt,  atKeyBuyZ,  revFail)) { m6Buy  = false; if(eval.revisedBlockedNote == "") eval.revisedBlockedNote = revFail; }
   if(m7Buy  && !PassesMLMethodRevision(ctx, "BB_REVERSAL",   true,  eval.emaDistAtr, buyWickRat,  eval.rsiVal, eval.adxVal, diBullNow, bullCnt, healthyBuyCnt,  atKeyBuyZ,  revFail)) { m7Buy  = false; if(eval.revisedBlockedNote == "") eval.revisedBlockedNote = revFail; }
   if(m8Buy  && !PassesMLMethodRevision(ctx, "ENGULF_PA",     true,  eval.emaDistAtr, buyWickRat,  eval.rsiVal, eval.adxVal, diBullNow, bullCnt, healthyBuyCnt,  atKeyBuyZ,  revFail)) { m8Buy  = false; if(eval.revisedBlockedNote == "") eval.revisedBlockedNote = revFail; }
   if(m9Buy  && !PassesMLMethodRevision(ctx, "SESSION_ORB",   true,  eval.emaDistAtr, buyWickRat,  eval.rsiVal, eval.adxVal, diBullNow, bullCnt, healthyBuyCnt,  atKeyBuyZ,  revFail)) { m9Buy  = false; if(eval.revisedBlockedNote == "") eval.revisedBlockedNote = revFail; }
   if(m10Buy && !PassesMLMethodRevision(ctx, "MOMENTUM",      true,  0.50,            buyWickRat,  eval.rsiVal, eval.adxVal, diBullNow, bullCnt, healthyBuyCnt,  true,       revFail)) { m10Buy = false; if(eval.revisedBlockedNote == "") eval.revisedBlockedNote = revFail; }

   if(m1Sell  && !PassesMLMethodRevision(ctx, "TREND+FIBO",    false, eval.emaDistAtr, sellWickRat, eval.rsiVal, eval.adxVal, diBearNow, bearCnt, healthySellCnt, atKeySellZ, revFail)) { m1Sell  = false; if(eval.revisedBlockedNote == "") eval.revisedBlockedNote = revFail; }
   if(m2Sell  && !PassesMLMethodRevision(ctx, "SNR_BOUNCE",    false, eval.emaDistAtr, sellWickRat, eval.rsiVal, eval.adxVal, diBearNow, bearCnt, healthySellCnt, atKeySellZ, revFail)) { m2Sell  = false; if(eval.revisedBlockedNote == "") eval.revisedBlockedNote = revFail; }
   if(m3Sell  && !PassesMLMethodRevision(ctx, "SNR_BREAK",     false, eval.emaDistAtr, sellWickRat, eval.rsiVal, eval.adxVal, diBearNow, bearCnt, healthySellCnt, atKeySellZ, revFail)) { m3Sell  = false; if(eval.revisedBlockedNote == "") eval.revisedBlockedNote = revFail; }
   if(m4Sell  && !PassesMLMethodRevision(ctx, "FIBO+SNR+SAFE", false, eval.emaDistAtr, sellWickRat, eval.rsiVal, eval.adxVal, diBearNow, bearCnt, healthySellCnt, atKeySellZ, revFail)) { m4Sell  = false; if(eval.revisedBlockedNote == "") eval.revisedBlockedNote = revFail; }
   if(m5Sell  && !PassesMLMethodRevision(ctx, "LIQ_SWEEP",     false, eval.emaDistAtr, sellWickRat, eval.rsiVal, eval.adxVal, diBearNow, bearCnt, healthySellCnt, atKeySellZ, revFail)) { m5Sell  = false; if(eval.revisedBlockedNote == "") eval.revisedBlockedNote = revFail; }
   if(m6Sell  && !PassesMLMethodRevision(ctx, "EMA_MOMENTUM",  false, eval.emaDistAtr, sellWickRat, eval.rsiVal, eval.adxVal, diBearNow, bearCnt, healthySellCnt, atKeySellZ, revFail)) { m6Sell  = false; if(eval.revisedBlockedNote == "") eval.revisedBlockedNote = revFail; }
   if(m7Sell  && !PassesMLMethodRevision(ctx, "BB_REVERSAL",   false, eval.emaDistAtr, sellWickRat, eval.rsiVal, eval.adxVal, diBearNow, bearCnt, healthySellCnt, atKeySellZ, revFail)) { m7Sell  = false; if(eval.revisedBlockedNote == "") eval.revisedBlockedNote = revFail; }
   if(m8Sell  && !PassesMLMethodRevision(ctx, "ENGULF_PA",     false, eval.emaDistAtr, sellWickRat, eval.rsiVal, eval.adxVal, diBearNow, bearCnt, healthySellCnt, atKeySellZ, revFail)) { m8Sell  = false; if(eval.revisedBlockedNote == "") eval.revisedBlockedNote = revFail; }
   if(m9Sell  && !PassesMLMethodRevision(ctx, "SESSION_ORB",   false, eval.emaDistAtr, sellWickRat, eval.rsiVal, eval.adxVal, diBearNow, bearCnt, healthySellCnt, atKeySellZ, revFail)) { m9Sell  = false; if(eval.revisedBlockedNote == "") eval.revisedBlockedNote = revFail; }
   if(m10Sell && !PassesMLMethodRevision(ctx, "MOMENTUM",      false, 0.50,            sellWickRat, eval.rsiVal, eval.adxVal, diBearNow, bearCnt, healthySellCnt, true,       revFail)) { m10Sell = false; if(eval.revisedBlockedNote == "") eval.revisedBlockedNote = revFail; }

   int buyMethodCnt  = (m1Buy ? 1 : 0) + (m2Buy ? 1 : 0) + (m3Buy ? 1 : 0) + (m4Buy ? 1 : 0) + (m5Buy ? 1 : 0) +
                       (m6Buy ? 1 : 0) + (m7Buy ? 1 : 0) + (m8Buy ? 1 : 0) + (m9Buy ? 1 : 0) + (m10Buy ? 1 : 0);
   int sellMethodCnt = (m1Sell ? 1 : 0) + (m2Sell ? 1 : 0) + (m3Sell ? 1 : 0) + (m4Sell ? 1 : 0) + (m5Sell ? 1 : 0) +
                       (m6Sell ? 1 : 0) + (m7Sell ? 1 : 0) + (m8Sell ? 1 : 0) + (m9Sell ? 1 : 0) + (m10Sell ? 1 : 0);

   // Build candidate pools & enforce revision on composite setups as well
   string buyCands[];
   int    buyCandCnt = 0;
   if(buyMethodCnt > 0)
   {
      bool compBlocked = false;
      if(buyMethodCnt >= 3)
      {
         if(PassesMLMethodRevision(ctx, "MTF_MULTI", true, eval.emaDistAtr, buyWickRat, eval.rsiVal, eval.adxVal, diBullNow, bullCnt, healthyBuyCnt, atKeyBuyZ, revFail))
            AppendMethodCandidate(buyCands, buyCandCnt, "MTF_MULTI");
      }
      if(m9Buy && buyMethodCnt >= 2)
      {
         if(PassesMLMethodRevision(ctx, "ORB+CONFL", true, eval.emaDistAtr, buyWickRat, eval.rsiVal, eval.adxVal, diBullNow, bullCnt, healthyBuyCnt, atKeyBuyZ, revFail))
            AppendMethodCandidate(buyCands, buyCandCnt, "ORB+CONFL");
         else { m9Buy = false; if(eval.revisedBlockedNote == "") eval.revisedBlockedNote = revFail; }
      }
      // SWEEP+CONFL disabled (0% WR in live audit)
      if((m1Buy || m4Buy) && (m2Buy || m3Buy))
      {
         if(PassesMLMethodRevision(ctx, "TREND+FIBO+SNR", true, eval.emaDistAtr, buyWickRat, eval.rsiVal, eval.adxVal, diBullNow, bullCnt, healthyBuyCnt, atKeyBuyZ, revFail))
            AppendMethodCandidate(buyCands, buyCandCnt, "TREND+FIBO+SNR");
         else
         {
            // Composite TREND+FIBO+SNR failed its Layer-2 revision (e.g. sideways ADX<24): hold setup until revised criteria pass!
            if(buyMethodCnt < 3) compBlocked = true;
            if(eval.revisedBlockedNote == "") eval.revisedBlockedNote = revFail;
         }
      }
      if(!compBlocked || m10Buy)
      {
         if(m10Buy) AppendMethodCandidate(buyCands, buyCandCnt, "MOMENTUM");
         if(!compBlocked)
         {
            if(m1Buy) AppendMethodCandidate(buyCands, buyCandCnt, "TREND+FIBO");
            if(m4Buy) AppendMethodCandidate(buyCands, buyCandCnt, "FIBO+SNR+SAFE");
            if(m2Buy) AppendMethodCandidate(buyCands, buyCandCnt, "SNR_BOUNCE");
            if(m6Buy) AppendMethodCandidate(buyCands, buyCandCnt, "EMA_MOMENTUM");
            if(m9Buy) AppendMethodCandidate(buyCands, buyCandCnt, "SESSION_ORB");
            // LIQ_SWEEP & ENGULF_PA disabled (0% WR in live audit)
            if(m7Buy) AppendMethodCandidate(buyCands, buyCandCnt, "BB_REVERSAL");
            if(m3Buy) AppendMethodCandidate(buyCands, buyCandCnt, "SNR_BREAK");
         }
      }
      if(buyCandCnt == 0)
         buyMethodCnt = 0;
   }

   string sellCands[];
   int    sellCandCnt = 0;
   if(sellMethodCnt > 0)
   {
      bool compBlockedS = false;
      if(sellMethodCnt >= 3)
      {
         if(PassesMLMethodRevision(ctx, "MTF_MULTI", false, eval.emaDistAtr, sellWickRat, eval.rsiVal, eval.adxVal, diBearNow, bearCnt, healthySellCnt, atKeySellZ, revFail))
            AppendMethodCandidate(sellCands, sellCandCnt, "MTF_MULTI");
      }
      if(m9Sell && sellMethodCnt >= 2)
      {
         if(PassesMLMethodRevision(ctx, "ORB+CONFL", false, eval.emaDistAtr, sellWickRat, eval.rsiVal, eval.adxVal, diBearNow, bearCnt, healthySellCnt, atKeySellZ, revFail))
            AppendMethodCandidate(sellCands, sellCandCnt, "ORB+CONFL");
         else { m9Sell = false; if(eval.revisedBlockedNote == "") eval.revisedBlockedNote = revFail; }
      }
      // SWEEP+CONFL disabled (0% WR in live audit)
      if((m1Sell || m4Sell) && (m2Sell || m3Sell))
      {
         if(PassesMLMethodRevision(ctx, "TREND+FIBO+SNR", false, eval.emaDistAtr, sellWickRat, eval.rsiVal, eval.adxVal, diBearNow, bearCnt, healthySellCnt, atKeySellZ, revFail))
            AppendMethodCandidate(sellCands, sellCandCnt, "TREND+FIBO+SNR");
         else
         {
            if(sellMethodCnt < 3) compBlockedS = true;
            if(eval.revisedBlockedNote == "") eval.revisedBlockedNote = revFail;
         }
      }
      if(!compBlockedS || m10Sell)
      {
         if(m10Sell) AppendMethodCandidate(sellCands, sellCandCnt, "MOMENTUM");
         if(!compBlockedS)
         {
            if(m1Sell) AppendMethodCandidate(sellCands, sellCandCnt, "TREND+FIBO");
            if(m4Sell) AppendMethodCandidate(sellCands, sellCandCnt, "FIBO+SNR+SAFE");
            if(m2Sell) AppendMethodCandidate(sellCands, sellCandCnt, "SNR_BOUNCE");
            if(m6Sell) AppendMethodCandidate(sellCands, sellCandCnt, "EMA_MOMENTUM");
            if(m9Sell) AppendMethodCandidate(sellCands, sellCandCnt, "SESSION_ORB");
            // LIQ_SWEEP & ENGULF_PA disabled (0% WR in live audit)
            if(m7Sell) AppendMethodCandidate(sellCands, sellCandCnt, "BB_REVERSAL");
            if(m3Sell) AppendMethodCandidate(sellCands, sellCandCnt, "SNR_BREAK");
         }
      }
      if(sellCandCnt == 0)
         sellMethodCnt = 0;
   }

   eval.buyMethodCount  = buyMethodCnt;
   eval.sellMethodCount = sellMethodCnt;

   // Base Method Score (45 pts) + Layer-2 Best-Strategy Selection
   if(buyMethodCnt > 0 && buyCandCnt > 0)
   {
      eval.buyMethodValid = true;
      eval.buyScore      += 45;
      int    bestRank = -999;
      string bestName = buyCands[0];
      string csvStr   = "";
      for(int c = 0; c < buyCandCnt; c++)
      {
         if(c > 0) csvStr += "|";
         csvStr += buyCands[c];
         int rnk = GetMethodQualityRank(ctx, buyCands[c], ctx.mlBestBuyMethod);
         if(rnk > bestRank)
         {
            bestRank = rnk;
            bestName = buyCands[c];
         }
      }
      eval.buyMethodName    = bestName;
      eval.buyCandidatesCsv = csvStr;
   }
   else
   {
      if(h4Bull)  eval.buyScore += 5;
      if(htfBull) eval.buyScore += 12;
      if(m15Bull) eval.buyScore += 8;
      if(ltfBull) eval.buyScore += 5;
   }

   if(sellMethodCnt > 0 && sellCandCnt > 0)
   {
      eval.sellMethodValid = true;
      eval.sellScore      += 45;
      int    bestRankS = -999;
      string bestNameS = sellCands[0];
      string csvStrS   = "";
      for(int c = 0; c < sellCandCnt; c++)
      {
         if(c > 0) csvStrS += "|";
         csvStrS += sellCands[c];
         int rnkS = GetMethodQualityRank(ctx, sellCands[c], ctx.mlBestSellMethod);
         if(rnkS > bestRankS)
         {
            bestRankS = rnkS;
            bestNameS = sellCands[c];
         }
      }
      eval.sellMethodName    = bestNameS;
      eval.sellCandidatesCsv = csvStrS;
   }
   else
   {
      if(h4Bear)  eval.sellScore += 5;
      if(htfBear) eval.sellScore += 12;
      if(m15Bear) eval.sellScore += 8;
      if(ltfBear) eval.sellScore += 5;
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

   // 3b. Method 10 Big-Candle Momentum (>=60p + Clean Left-Side Void) Quality Booster (+20 / +25 pts)
   if(m10Buy)
      eval.buyScore += ((momFullVoid || momBodyPips >= 80.0) ? 25 : 20);
   if(m10Sell)
      eval.sellScore += ((momFullVoid || momBodyPips >= 80.0) ? 25 : 20);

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

      if(InpBlockAgainstHighFund)
      {
         if(eval.news.highImpactBias < 0) eval.buyMethodValid  = false;
         if(eval.news.highImpactBias > 0) eval.sellMethodValid = false;
      }
   }

   // 6b. Prime Session Liquidity Bonus (+5 pts during London/NY overlap OR Weekend 24/7 BTC Turbo Mode)
   if(IsPrimeTradingSessionNow() || IsBtcWeekendTurboActive(ctx.symbol))
   {
      if(eval.buyMethodValid)  eval.buyScore  += 5;
      if(eval.sellMethodValid) eval.sellScore += 5;
   }

   // 7. AI Self-Learning Method Penalties + Layer-2 Closed-Loop Strategy Coach Adjustments
   if(InpEnableSelfLearning)
   {
      if(eval.buyMethodValid)
      {
         bool healthyForBonusB = IsMethodHealthyInML(ctx, eval.buyMethodName);
         if(healthyForBonusB &&
            (eval.buyMethodName == "TREND+FIBO+SNR" || eval.buyMethodName == "FIBO+SNR+SAFE" ||
             eval.buyMethodName == "MTF_MULTI" || eval.buyMethodName == "SWEEP+CONFL" ||
             eval.buyMethodName == "ORB+CONFL"))
            eval.buyScore += ctx.learn.multiBonus;
         else if(eval.buyMethodName == "SNR_BREAK")
            eval.buyScore += ctx.learn.penBreak;
         else if(eval.buyMethodName == "SNR_BOUNCE" || eval.buyMethodName == "BB_REVERSAL")
            eval.buyScore += ctx.learn.penBounce;
         else if(eval.buyMethodName == "TREND+FIBO" || eval.buyMethodName == "EMA_MOMENTUM" ||
                 eval.buyMethodName == "ENGULF_PA" || eval.buyMethodName == "SESSION_ORB" ||
                 eval.buyMethodName == "LIQ_SWEEP")
            eval.buyScore += ctx.learn.penTrendFibo;
      }
      if(eval.sellMethodValid)
      {
         bool healthyForBonusS = IsMethodHealthyInML(ctx, eval.sellMethodName);
         if(healthyForBonusS &&
            (eval.sellMethodName == "TREND+FIBO+SNR" || eval.sellMethodName == "FIBO+SNR+SAFE" ||
             eval.sellMethodName == "MTF_MULTI" || eval.sellMethodName == "SWEEP+CONFL" ||
             eval.sellMethodName == "ORB+CONFL"))
            eval.sellScore += ctx.learn.multiBonus;
         else if(eval.sellMethodName == "SNR_BREAK")
            eval.sellScore += ctx.learn.penBreak;
         else if(eval.sellMethodName == "SNR_BOUNCE" || eval.sellMethodName == "BB_REVERSAL")
            eval.sellScore += ctx.learn.penBounce;
         else if(eval.sellMethodName == "TREND+FIBO" || eval.sellMethodName == "EMA_MOMENTUM" ||
                 eval.sellMethodName == "ENGULF_PA" || eval.sellMethodName == "SESSION_ORB" ||
                 eval.sellMethodName == "LIQ_SWEEP")
            eval.sellScore += ctx.learn.penTrendFibo;
      }
   }

   // 7b. Layer-2 Strategy Coach Score Boost / Revision Penalty (+5..-8 pts)
   if(InpEnableMLBridge && InpEnableMLStrategyCoach)
   {
      MethodRevisionRule bRule, sRule;
      if(eval.buyMethodValid && FindPairMethodRevisionRule(ctx, eval.buyMethodName, bRule))
         eval.buyScore += bRule.scoreAdj;
      if(eval.sellMethodValid && FindPairMethodRevisionRule(ctx, eval.sellMethodName, sRule))
         eval.sellScore += sRule.scoreAdj;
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
   else if(eval.revisedBlockedNote != "")
      eval.statusNote = eval.revisedBlockedNote;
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
//| Execute Multi-Layer Order (Tiered Layers/Lot + Dynamic Runner TP)|
//+------------------------------------------------------------------+
void ExecuteLayeredOrder(const PairContext &ctx, const ENUM_ORDER_TYPE orderType,
                         const int score, const string methodName,
                         const int reqLayers, const double lotMult,
                         const bool useRunnerTP2, const string tierTag,
                         const double mlProb = -1.0, const string mlVerdict = "N/A")
{
   string sym = ctx.symbol;
   if(!IsSymbolTradingAllowed(sym))
      return;

   int layersToOpen = MathMax(1, MathMin(InpEntryLayers, reqLayers));

   double slPips = 0.0, tp1Pips = 0.0, tp2Pips = 0.0;
   GetPairDynamicSLTP(sym, slPips, tp1Pips, tp2Pips);

   // Structural SL Buffer: place SL safely behind nearby SnR level + 0.25 ATR (capped at 1.25x base slPips)
   double liveAtrPips = GetPairLiveAtrPips(sym);
   if(ctx.eval.snr.valid && liveAtrPips > 0.0)
   {
      MqlTick stTick;
      if(SymbolInfoTick(sym, stTick) && stTick.ask > 0.0 && stTick.bid > 0.0)
      {
         double refP     = (orderType == ORDER_TYPE_BUY) ? stTick.ask : stTick.bid;
         double bufPips  = liveAtrPips * 0.25;
         double maxStructSL = MathRound(slPips * 1.10);
         if(orderType == ORDER_TYPE_BUY && ctx.eval.snr.supportLevel > 0.0 && ctx.eval.snr.supportLevel < refP)
         {
            double distToSup = PriceToPips(sym, refP - ctx.eval.snr.supportLevel);
            if(slPips >= distToSup - liveAtrPips * 0.5 && slPips < distToSup + bufPips)
               slPips = MathMax(slPips, MathMin(maxStructSL, MathRound(distToSup + bufPips)));
         }
         else if(orderType == ORDER_TYPE_SELL && ctx.eval.snr.resistanceLevel > refP)
         {
            double distToRes = PriceToPips(sym, ctx.eval.snr.resistanceLevel - refP);
            if(slPips >= distToRes - liveAtrPips * 0.5 && slPips < distToRes + bufPips)
               slPips = MathMax(slPips, MathMin(maxStructSL, MathRound(distToRes + bufPips)));
         }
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

   double clampedMult = MathMax(0.50, MathMin(2.00, lotMult));
   double lot         = NormalizeLayerLot(sym, InpLotPerLayer * clampedMult);

   // Equity-Based Risk Sizing: total risk across all layers <= InpRiskPercentPerSignal % of Equity
   if(InpUseRiskSizing && InpRiskPercentPerSignal > 0.0)
   {
      MqlTick riskTick;
      if(SymbolInfoTick(sym, riskTick) && riskTick.ask > 0.0 && riskTick.bid > 0.0)
      {
         double estRefP    = (orderType == ORDER_TYPE_BUY) ? riskTick.ask : riskTick.bid;
         double estSlP     = (orderType == ORDER_TYPE_BUY) ? NormalizePrice(sym, estRefP - slDist)
                                                           : NormalizePrice(sym, estRefP + slDist);
         double lossPer1   = 0.0;
         double equityNow  = AccountInfoDouble(ACCOUNT_EQUITY);
         if(equityNow > 0.0 && OrderCalcProfit(orderType, sym, 1.0, estRefP, estSlP, lossPer1) && MathAbs(lossPer1) > 0.0)
         {
            double riskBudgetTotal = equityNow * (InpRiskPercentPerSignal / 100.0) * clampedMult;
            double minVol          = SymbolInfoDouble(sym, SYMBOL_VOLUME_MIN);
            if(minVol <= 0.0) minVol = 0.01;
            double minVolLoss1     = MathAbs(lossPer1) * minVol;
            if(layersToOpen >= 2 && minVolLoss1 > riskBudgetTotal)
            {
               layersToOpen = 1;
               if(InpVerboseLogs)
                  PrintFormat("[RISK GUARD] %s: MinLot %.2f SL loss (%.2f) > budget %.2f -> diturunkan ke 1 layer",
                              sym, minVol, minVolLoss1, riskBudgetTotal);
            }
            double riskPerLayer    = riskBudgetTotal / (double)layersToOpen;
            double rawRiskLot      = riskPerLayer / MathAbs(lossPer1);
            lot                    = NormalizeLayerLot(sym, rawRiskLot);
         }
      }
   }

   if(lot <= 0.0)
      return;

   // Safety Money-Risk Cap for Tier S: 1 signal must never risk > 45% of Daily Max Loss
   double effMaxLossLim = GetEffectiveMaxLossLimit();
   if(clampedMult > 1.0 && InpEnableDailyLimits && effMaxLossLim > 0.0)
   {
      MqlTick capTick;
      if(SymbolInfoTick(sym, capTick) && capTick.ask > 0.0 && capTick.bid > 0.0)
      {
         double estRefP  = (orderType == ORDER_TYPE_BUY) ? capTick.ask : capTick.bid;
         double estSlP   = (orderType == ORDER_TYPE_BUY) ? NormalizePrice(sym, estRefP - slDist)
                                                         : NormalizePrice(sym, estRefP + slDist);
         double estLoss1 = 0.0;
         if(OrderCalcProfit(orderType, sym, lot, estRefP, estSlP, estLoss1) &&
            MathAbs(estLoss1) * layersToOpen > (effMaxLossLim * 0.45))
         {
            lot = NormalizeLayerLot(sym, InpLotPerLayer);
            if(InpVerboseLogs)
               PrintFormat("[TIER-S RISK CAP] %s: Total SL %.1f melebihi 45%% DailyMaxLoss -> lot disesuaikan ke %.2f",
                           sym, MathAbs(estLoss1) * layersToOpen, lot);
         }
      }
   }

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
            double riskPl = 0.0;
            double initRiskMoney = 0.0;
            if(OrderCalcProfit(orderType, sym, lot, entryPrice, slPrice, riskPl))
               initRiskMoney = MathAbs(riskPl);
            RecordPositionEntrySnapshot(resOrder, slPips, tp1Pips, initRiskMoney, ctx, orderType);
            AppendMLShadowLogRow(resOrder, TimeCurrent(), ctx, orderType, methodName, score, mlProb, mlVerdict);
         }
         g_statsDirty = true;
         PrintFormat("[ENTRY %s %s %s L%d/%d] Order #%I64u | Lot=%.2f | Method=%s | Price=%s | SL=%s (-%.0fp) | TP=%s (+%.0fp) | Score=%d",
                     tierTag, sym, (orderType == ORDER_TYPE_BUY ? "BUY" : "SELL"),
                     layer, layersToOpen, g_trade.ResultOrder(), lot, methodName,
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
   if(!HistorySelect(fromT, now + 86400))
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
               double desiredLockPips = (!isLayer1) ? MathMax(InpSLPlusDistancePips, refSlPips * 0.10) : InpSLPlusDistancePips;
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
                  modTag   = (desiredLockPips > InpSLPlusDistancePips + 1.0) ? "STEP/ATR TRAIL" : "AUTO SL+";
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
               double desiredLockPips = (!isLayer1) ? MathMax(InpSLPlusDistancePips, refSlPips * 0.10) : InpSLPlusDistancePips;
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
                  modTag   = (desiredLockPips > InpSLPlusDistancePips + 1.0) ? "STEP/ATR TRAIL" : "AUTO SL+";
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
   FileWriteString(h, StringFormat("  \"schemaVersion\": 1,\n  \"eaName\": \"MultiPair_SmartFiboNews_EA\",\n  \"eaVersion\": \"4.54\",\n  \"magicNumber\": %I64u,\n  \"updatedAtUtc\": %I64d,\n  \"serverTime\": \"%s\",\n  \"serverOffsetSec\": %I64d,\n",
                                   InpMagicNumber, (long)nowUtc,
                                   TimeToString(nowSrv, TIME_DATE | TIME_SECONDS), srvOffset));

   FileWriteString(h, StringFormat("  \"account\": {\n    \"login\": %I64d,\n    \"server\": \"%s\",\n    \"name\": \"%s\",\n    \"currency\": \"%s\",\n    \"isCent\": %s,\n    \"leverage\": %I64d,\n    \"balance\": %.2f,\n    \"equity\": %.2f,\n    \"floatingPL\": %.2f,\n    \"margin\": %.2f,\n    \"freeMargin\": %.2f,\n    \"marginLevel\": %.2f,\n    \"tradeAllowed\": %s,\n    \"algoAllowed\": %s\n  },\n",
                                   acctLogin, JsonEscapeStr(acctServer), JsonEscapeStr(acctName),
                                   JsonEscapeStr(acctCcy), (isCent ? "true" : "false"), acctLev,
                                   balance, equity, floating, margin, freeMargin, marginLvl,
                                   (AccountInfoInteger(ACCOUNT_TRADE_ALLOWED) ? "true" : "false"),
                                   (IsTerminalTradingAllowed() ? "true" : "false")));

   FileWriteString(h, StringFormat("  \"bot\": {\n    \"sessionMsg\": \"%s\",\n    \"globalGuardMsg\": \"%s\",\n    \"paceMode\": \"%s\",\n    \"paceBanner\": \"%s\",\n    \"modeSantai\": %s,\n    \"profitTargetReached\": %s,\n    \"lossLimitReached\": %s,\n    \"circuitBreakerEnabled\": %s,\n    \"circuitBreakerUntil\": %I64d,\n    \"consecGlobalSLToday\": %d,\n    \"entriesToday\": %d,\n    \"realizedPLToday\": %.2f,\n    \"floatingPLToday\": %.2f,\n    \"totalPLToday\": %.2f,\n    \"peakPLToday\": %.2f,\n    \"dailyMinTarget\": %.2f,\n    \"dailyMidTarget\": %.2f,\n    \"dailyMaxTarget\": %.2f,\n    \"dailyMaxLoss\": %.2f,\n    \"entryLayers\": %d,\n    \"lotPerLayer\": %.2f,\n    \"xauTurboMode\": %s,\n    \"xauTurboTF\": \"%s\",\n    \"xauTurboRefreshSec\": %d,\n    \"tpL1Pips\": %.1f,\n    \"tpL2Pips\": %.1f,\n    \"slMode\": \"%s\",\n    \"slPips\": %.1f,\n    \"dynamicPairSLTP\": %s,\n    \"slPlusOnTP1\": %s\n  },\n",
                                   JsonEscapeStr(sessionMsg), JsonEscapeStr(globalGuardMsg),
                                   GetPaceModeName(g_dailyStats.paceMode),
                                   JsonEscapeStr(GetPaceModeBanner(g_dailyStats.paceMode)),
                                   (g_dailyStats.minTargetReached ? "true" : "false"),
                                   (g_dailyStats.profitTargetReached ? "true" : "false"),
                                   (g_dailyStats.lossLimitReached ? "true" : "false"),
                                   (g_circuitBreakerEnabled ? "true" : "false"),
                                   (long)ServerTimeToUtc(g_dailyStats.circuitBreakerUntil),
                                   g_dailyStats.consecGlobalSLToday,
                                   g_dailyStats.entriesToday,
                                   g_dailyStats.realizedPLToday,
                                   g_dailyStats.floatingPLNow,
                                   g_dailyStats.totalPLToday,
                                   g_dailyStats.peakPLToday,
                                   GetEffectiveBoostTarget(), GetEffectiveNormalTarget(), GetEffectiveMaxProfitTarget(), GetEffectiveMaxLossLimit(),
                                   InpEntryLayers, InpLotPerLayer,
                                   (InpEnableXauTurbo ? "true" : "false"),
                                   TimeframeShortName(InpXauTurboScanTF),
                                   MathMax(1, InpXauTurboRefreshSec),
                                   InpTakeProfitPipsL1, InpTakeProfitPipsL2,
                                   (InpUseDynamicPairSLTP ? "DYNAMIC_PIPS" : "FIXED_PIPS"),
                                   InpStopLossPips,
                                   (InpUseDynamicPairSLTP ? "true" : "false"),
                                   (InpSLPlusOnTP1Hit ? "true" : "false")));

   FileWriteString(h, StringFormat("  \"mlEngine\": {\n    \"enabled\": %s,\n    \"strategyCoachEnabled\": %s,\n    \"shadowMode\": %s,\n    \"available\": %s,\n    \"isFresh\": %s,\n    \"phase\": \"%s\",\n    \"modelName\": \"%s\",\n    \"sampleCount\": %d,\n    \"targetSamples\": %d,\n    \"cvAcc\": %.4f,\n    \"cvAuc\": %.4f,\n    \"baselineWr\": %.4f,\n    \"simFilteredWr\": %.4f,\n    \"shadowEvaluated\": %d,\n    \"shadowAcc\": %.4f,\n    \"shadowLiftPct\": %.2f,\n    \"shadowNetPlLift\": %.2f,\n    \"readyToPromote\": %s,\n    \"minWinProb\": %.2f,\n    \"boostMethodsCount\": %d,\n    \"revisedMethodsCount\": %d\n  },\n",
                                   (InpEnableMLBridge ? "true" : "false"),
                                   (InpEnableMLStrategyCoach ? "true" : "false"),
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
                                   InpMLMinWinProb,
                                   g_mlState.boostMethodsCount,
                                   g_mlState.revisedMethodsCount));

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
      FileWriteString(h, StringFormat("    {\"symbol\": \"%s\", \"baseCcy\": \"%s\", \"quoteCcy\": \"%s\", \"scanTF\": \"%s\", \"mtfSummary\": \"%s\", \"htfTrend\": \"%s\", \"ltfStructure\": \"%s\", \"buyScore\": %d, \"sellScore\": %d, \"requiredScore\": %d, \"buyMethod\": \"%s\", \"sellMethod\": \"%s\", \"buyCandidates\": \"%s\", \"sellCandidates\": \"%s\", \"revisedNote\": \"%s\", \"buyMethodValid\": %s, \"sellMethodValid\": %s, \"spreadPips\": %.2f, \"atrPips\": %.1f, \"atrRatio\": %.2f, \"emaDistAtr\": %.2f, \"wickRatio\": %.2f, \"rsi\": %.1f, \"adx\": %.1f, ",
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
                                      JsonEscapeStr(ev.buyCandidatesCsv),
                                      JsonEscapeStr(ev.sellCandidatesCsv),
                                      JsonEscapeStr(ev.revisedBlockedNote),
                                      (ev.buyMethodValid ? "true" : "false"),
                                      (ev.sellMethodValid ? "true" : "false"),
                                      ev.spreadPips, ev.atrPips, ev.atrRatio,
                                      ev.emaDistAtr, ev.wickRatio,
                                      ev.rsiVal, ev.adxVal));
      FileWriteString(h, StringFormat("\"snrLabel\": \"%s\", \"fiboLabel\": \"%s\", \"newsBias\": \"%s\", \"newsBiasScore\": %d, \"inNewsWindow\": %s, \"xauNewsReady\": %s, \"newsBlocked\": %s, \"mtfBullCount\": %d, \"mtfBearCount\": %d, \"buyRoomAtr\": %.2f, \"sellRoomAtr\": %.2f, \"h1EmaSlopeAtr\": %.2f, \"statusNote\": \"%s\", \"openCount\": %d, \"openFloatingPL\": %.2f, \"aiWins\": %d, \"aiLosses\": %d, \"adaptiveMinScore\": %d, \"blockSoloBreak\": %s, \"requireFiboZone\": %s, \"mlBuyProb\": %.4f, \"mlSellProb\": %.4f, \"lastLesson\": \"%s\"}",
                                      JsonEscapeStr(ev.snr.label),
                                      JsonEscapeStr(ev.fibo.label),
                                      JsonEscapeStr(ev.news.biasLabel),
                                      ev.news.biasScore,
                                      (ev.news.inNewsWindow ? "true" : "false"),
                                      (ev.news.postReleaseReady ? "true" : "false"),
                                      (ev.news.blocked ? "true" : "false"),
                                      ev.mtfBullCount, ev.mtfBearCount,
                                      ev.buyRoomAtr, ev.sellRoomAtr, ev.h1EmaSlopeAtr,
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

   string paceTag = GetPaceModeBanner(g_dailyStats.paceMode);

   int totalLearnedWins   = 0;
   int totalLearnedLosses = 0;
   for(int p = 0; p < g_pairCount; p++)
   {
      totalLearnedWins   += g_pairs[p].learn.wins;
      totalLearnedLosses += g_pairs[p].learn.losses;
   }

   string txt = "";
   txt += "====================================================================\n";
   txt += "  MULTI-PAIR MASTER QUANT ENGINE (RR 1:2 + 3-STAGE PACING) v4.54\n";
   txt += "====================================================================\n";
   string dashFastM5 = (InpEnableXauFastMTF && InpEnableFastMtfBtcGbpJpy) ? "XAU+BTC+GBPJPY"
                       : (InpEnableXauFastMTF ? "XAU" : (InpEnableFastMtfBtcGbpJpy ? "BTC+GBPJPY" : "OFF"));
   txt += StringFormat("Mode & Entry : %d Pair | Gigi: %s | 10 Metode(+MOM>=%.0fp) | FreeRoll=%s\n",
                       g_pairCount, paceTag, InpMomentumMinBodyPips, (InpEnableFreeRollReEntry ? "ON" : "OFF"));
   txt += StringFormat("SL/TP & Trail: Dynamic ATR (XAU=%s) | EarlyCut=%s | Step/ATR Trail=%s | USDGuard=%d | Sesi: %s\n",
                       (InpUseDynamicXauSLTP ? "ON" : "OFF"),
                       (InpEnableEarlyRiskCut ? "ON" : "OFF"),
                       (InpEnableStepTrailingL2 ? "ON" : "OFF"),
                       (InpEnableUsdCorrGuard ? InpMaxSameUsdDirPairs : 0), sessionMsg);
   txt += StringFormat("Target Harian: Total %+.2f %s (Closed %+.2f | Float %+.2f) | Turbo<+%.1f | Boost<+%.1f | Max +%.1f / Loss -%.1f\n",
                       g_dailyStats.totalPLToday, acctCcy,
                       g_dailyStats.realizedPLToday, g_dailyStats.floatingPLNow,
                       GetEffectiveBoostTarget(), GetEffectiveNormalTarget(),
                       GetEffectiveMaxProfitTarget(), GetEffectiveMaxLossLimit());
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
         string coachStr = InpEnableMLStrategyCoach
                           ? StringFormat(" | Coach(Boost:%d/Rev:%d)", g_mlState.boostMethodsCount, g_mlState.revisedMethodsCount)
                           : "";
         txt += StringFormat("AI Layer2 ML : [%s] %s (%d/%d) | Model=%s | AUC=%.2f | Shadow=%s%s%s\n",
                             mlModeStr, g_mlState.phase, g_mlState.sampleCount, g_mlState.targetSamples,
                             g_mlState.modelName, g_mlState.cvAuc, shAccStr, coachStr,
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

   // 2. Manage Open Positions (Fast Auto SL+ -20 Distance across all pairs)
   ManageOpenPositions();

   // 3. Refresh MT5 Economic Calendar (every 60s), Layer-2 ML Advice & Closed-Loop Strategy Coach
   datetime prevCalRefresh = g_lastCalRefresh;
   RefreshEconomicCalendarIfNeeded();
   bool calJustRefreshed = (g_lastCalRefresh != prevCalRefresh);
   bool anyPendingMl     = false;
   for(int p0 = 0; p0 < g_pairCount; p0++)
   {
      if(g_pairs[p0].pendingMlSinceUtc > 0)
      {
         anyPendingMl = true;
         break;
      }
   }
   LoadMLAdviceIfNeeded(anyPendingMl);
   LoadMLStrategyFeedbackIfNeeded(false);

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
      globalGuardMsg = StringFormat("TARGET PROFIT HARIAN TERCAPAI (%+.2f / +%.1f %s) - Istirahat s/d besok",
                                    g_dailyStats.totalPLToday, GetEffectiveMaxProfitTarget(), acctCcy);
      globalCanTrade = false;
   }
   else if(g_dailyStats.lossLimitReached)
   {
      globalGuardMsg = StringFormat("BATAS MAX LOSS HARIAN TERCAPAI (%.2f / -%.1f %s) - Stop s/d besok",
                                    g_dailyStats.totalPLToday, GetEffectiveMaxLossLimit(), acctCcy);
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
   bool     forceUiRefresh          = false;
   bool     forceTelemetryHandshake = false;
   datetime nowUtcScan              = TimeGMT();

   for(int i = 0; i < g_pairCount; i++)
   {
      string sym = g_pairs[i].symbol;

      // Skip closed non-crypto pairs on Saturday/Sunday after initial sync so 100% of weekend scan focuses on BTCUSD
      if(IsWeekendNow() && !IsBitcoinSymbol(sym) && g_pairs[i].startupSynced)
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

      if(g_pairs[i].pendingMlSinceUtc > 0 && g_pairs[i].pendingMlBarTime != currentBarTime)
      {
         g_pairs[i].pendingMlSinceUtc = 0;
         g_pairs[i].pendingMlKey      = "";
      }

      datetime prevLastBarTime  = g_pairs[i].lastBarTime;
      bool     isBtcWkndTurbo   = IsBtcWeekendTurboActive(sym);
      bool     isXauTurbo       = IsXauTurboActive(sym);
      bool     isTurboMode      = (isBtcWkndTurbo || isXauTurbo);
      bool     isMomTargetPair  = (InpEnableMethodMomentum && (IsGoldSymbol(sym) || IsBitcoinSymbol(sym)));
      int      pairRefreshSec   = isBtcWkndTurbo ? MathMax(1, InpBtcWeekendRefreshSec)
                                  : (isXauTurbo ? MathMax(1, InpXauTurboRefreshSec)
                                     : (isMomTargetPair ? MathMin(3, MathMax(1, InpXauFastRefreshSec)) : InpXauFastRefreshSec));
      bool     isNewClosedBar   = (currentBarTime != g_pairs[i].lastBarTime);
      bool     isPendingMlCheck = (g_pairs[i].pendingMlSinceUtc > 0);
      bool     isXauLivePulse   = (!isNewClosedBar && (IsFastMtfSymbol(sym) || isMomTargetPair) &&
                                   pairRefreshSec > 0 && (nowUtcScan - g_pairs[i].lastFastRefresh) >= pairRefreshSec);

      if(!isNewClosedBar && !isXauLivePulse && !isPendingMlCheck)
         continue;

      if(!EvaluatePairConfluence(g_pairs[i], !isNewClosedBar))
         continue;

      g_pairs[i].lastFastRefresh = nowUtcScan;
      forceUiRefresh             = true;

      // Intrabar Entry Rules per Daily Pace Gear:
      // - PACE_TURBO (0-300): M1/3s Turbo Intrabar + Method 10 Momentum intrabar active
      // - PACE_BOOST (300-600): Only Method 10 Momentum (>=60p M5/M15) intrabar active; others use M5/M15 closed bars
      // - PACE_NORMAL (600-1500): Calm M15 closed bars only (no intrabar entries)
      bool allowTurboIntrabarEntry = false;
      bool hasMomentumTrigger = (g_pairs[i].eval.momentumImpulseId > 0 &&
                                 ((g_pairs[i].eval.buyMethodValid  && g_pairs[i].eval.buyMethodName  == "MOMENTUM") ||
                                  (g_pairs[i].eval.sellMethodValid && g_pairs[i].eval.sellMethodName == "MOMENTUM")));
      if(!isNewClosedBar)
      {
         bool inXauNewsBlock     = (isXauTurbo && g_pairs[i].eval.news.inNewsWindow);
         bool gearAllowsIntrabar = (g_dailyStats.paceMode == PACE_TURBO && (isTurboMode || hasMomentumTrigger)) ||
                                   (g_dailyStats.paceMode == PACE_BOOST && hasMomentumTrigger);
         if(gearAllowsIntrabar && !inXauNewsBlock && g_pairs[i].startupSynced &&
            currentBarTime != g_pairs[i].lastCloseTime &&
            currentBarTime != g_pairs[i].lastMlVetoBarTime)
         {
            int turboOffset = hasMomentumTrigger ? 0 : (isXauTurbo ? MathMax(0, InpXauTurboIntrabarOffset) : 3);
            int turboReq    = GetPairRequiredScore(g_pairs[i]) + turboOffset;
            bool buyIntraOk  = (g_pairs[i].eval.buyMethodValid  && g_pairs[i].eval.buyScore  >= turboReq &&
                                (isTurboMode || hasMomentumTrigger || g_pairs[i].eval.mtfBullCount >= 3));
            bool sellIntraOk = (g_pairs[i].eval.sellMethodValid && g_pairs[i].eval.sellScore >= turboReq &&
                                (isTurboMode || hasMomentumTrigger || g_pairs[i].eval.mtfBearCount >= 3));
            if(buyIntraOk || sellIntraOk)
            {
               allowTurboIntrabarEntry = true;
            }
         }
         if(!allowTurboIntrabarEntry)
         {
            g_pairs[i].pendingMlSinceUtc = 0;
            continue;
         }
      }

      if(isNewClosedBar)
         g_pairs[i].lastBarTime = currentBarTime;

      if(!g_pairs[i].startupSynced)
      {
         g_pairs[i].startupSynced = true;
         if(!isTurboMode)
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

      // Triple-Barrier Vertical Time-Stop: Cut dead sideways trades after InpTimeStopMinutes
      if(CountMyOpenPositionsForSymbol(sym) > 0 && TryVerticalTimeStop(g_pairs[i], dynSL))
         continue;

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
         effCooldownBars = MathMax(3, effCooldownBars * 3);
      if(g_pairs[i].lastLossCloseTime > 0 && effCooldownBars > 0)
      {
         int barsSinceLoss = iBarShift(sym, effTF, g_pairs[i].lastLossCloseTime, false);
         if(barsSinceLoss >= 0 && barsSinceLoss < effCooldownBars)
         {
            g_pairs[i].eval.statusNote = StringFormat("SL Cooldown %d/%d", barsSinceLoss, effCooldownBars);
            continue;
         }
      }

      // Volatility Regime Gate: skip dead/choppy market (ATR < 72% of 20-bar mean)
      double atrReg[];
      ArraySetAsSeries(atrReg, true);
      if(CopyBuffer(g_pairs[i].hATR, 0, 1, 20, atrReg) == 20)
      {
         double atrSum = 0.0;
         for(int k = 0; k < 20; k++) atrSum += atrReg[k];
         double atrMean = atrSum / 20.0;
         if(atrMean > 0.0 && atrReg[0] < atrMean * 0.72)
         {
            g_pairs[i].eval.statusNote = "Low Vol Regime";
            continue;
         }
      }

      // Determine Candidate Direction & Tiered Entry (Tier B / Tier A / Tier S / XAU News 1L)
      int requiredScore = GetPairRequiredScore(g_pairs[i]);
      if(isXauNewsWindow)
         requiredScore = MathMax(requiredScore, InpXauNewsMinScore);

      int tierBFloor    = (!isXauNewsWindow && InpEnableTieredEntry && g_dailyStats.paceMode == PACE_TURBO && g_pairs[i].learn.consecLosses == 0)
                          ? MathMax(64, requiredScore - InpTierBScoreOffset)
                          : requiredScore;

      bool buyCand  = (g_pairs[i].eval.buyMethodValid  &&
                       (g_pairs[i].eval.buyScore >= requiredScore ||
                        (g_pairs[i].eval.buyScore >= tierBFloor && g_pairs[i].eval.mtfBullCount >= 2)));
      bool sellCand = (g_pairs[i].eval.sellMethodValid &&
                       (g_pairs[i].eval.sellScore >= requiredScore ||
                        (g_pairs[i].eval.sellScore >= tierBFloor && g_pairs[i].eval.mtfBearCount >= 2)));

      // Same-Direction SL Lock Check: unlock automatically when HTF trend flips or new day begins
      if(g_pairs[i].blockedDir != 0)
      {
         if(g_pairs[i].eval.htfTrend != g_pairs[i].blockedAtHtfTrend || g_pairs[i].blockedDirDay != g_statsDayStart)
         {
            g_pairs[i].blockedDir   = 0;
            g_pairs[i].consecBuySL  = 0;
            g_pairs[i].consecSellSL = 0;
         }
         else
         {
            if(g_pairs[i].blockedDir == 1 && buyCand)
            {
               buyCand = false;
               g_pairs[i].eval.statusNote = "BUY Locked (2SL, Wait HTF Flip)";
            }
            if(g_pairs[i].blockedDir == -1 && sellCand)
            {
               sellCand = false;
               g_pairs[i].eval.statusNote = "SELL Locked (2SL, Wait HTF Flip)";
            }
         }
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
         if(isXauNewsWindow)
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

      // Structural MTF Alignment Gate (Backtest: MTF<=2 rugi -$270)
      if(InpMinMtfAligned > 0 && chosenMtfCnt < InpMinMtfAligned)
      {
         g_pairs[i].eval.statusNote = StringFormat("Filter MTF (%d<%d)", chosenMtfCnt, InpMinMtfAligned);
         continue;
      }

      // H1 EMA50 Slope Gate (Backtest: Slope<=0.20 rugi -$307)
      double alignedSlope = (chosenDir == ORDER_TYPE_BUY) ? g_pairs[i].eval.h1EmaSlopeAtr : -g_pairs[i].eval.h1EmaSlopeAtr;
      if(InpMinH1SlopeAtr > 0.0 && alignedSlope < InpMinH1SlopeAtr)
      {
         g_pairs[i].eval.statusNote = StringFormat("Filter H1Slope (%.2f<%.2f)", alignedSlope, InpMinH1SlopeAtr);
         continue;
      }

      // Block Weak Solo Methods without Multi-Confluence (Backtest: Solo TREND+FIBO -$95, Solo SNR_BOUNCE -$25, EURUSD FIBO+SNR+SAFE -$40)
      if(chosenMethod == "TREND+FIBO" || chosenMethod == "SNR_BOUNCE" ||
         (chosenMethod == "FIBO+SNR+SAFE" && StringFind(sym, "EURUSD") == 0))
      {
         g_pairs[i].eval.statusNote = StringFormat("Skip %s (%s)", chosenMethod, sym);
         continue;
      }

      // Compute Tier Sizing & Runner Mode BEFORE exact at-risk capacity check
      int    reqLayers  = InpEntryLayers;
      double lotMult    = 1.0;
      string tierTag    = "TIER-A";
      bool   useRunner  = (InpEnableRunnerTP2 && g_pairs[i].eval.adxVal >= 25.0 && chosenMtfCnt >= 3);

      // London-PreNY Sniper Guard (09:00-12:59 Server = 14:00-17:59 WIB): anti stop-hunt / whipsaw
      MqlDateTime srvTmNow;
      TimeToStruct(TimeCurrent(), srvTmNow);
      bool isLondonSniperWindow = (InpEnableLondonSniper && srvTmNow.hour >= 9 && srvTmNow.hour <= 12);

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
      else if(isLondonSniperWindow)
      {
         // London-PreNY Sniper Mode: only take A+ clean trends (Score +10, ADX >= 25), 1 safe layer
         if(chosenScore < (requiredScore + 10) || g_pairs[i].eval.adxVal < 25.0)
         {
            g_pairs[i].eval.statusNote = StringFormat("LDN Sniper (Sc:%d/%d ADX:%.0f/25)", chosenScore, requiredScore + 10, g_pairs[i].eval.adxVal);
            continue;
         }
         reqLayers = 1;
         lotMult   = 1.0;
         tierTag   = "LDN-SNIPER";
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
      else if(InpEnableTieredEntry && g_dailyStats.paceMode != PACE_NORMAL &&
              g_pairs[i].eval.adxVal >= 22.0 &&
              g_dailyStats.totalPLToday >= -GetEffectiveMaxLossLimit() * 0.50 &&
              chosenScore >= InpTierSMinScore && chosenMtfCnt >= 3 && chosenMethCnt >= 2)
      {
         // Tier S: High-conviction A+ setup (2 Layers x 1.35x lot + Runner TP2; active in TURBO & BOOST gears)
         reqLayers = InpEntryLayers;
         lotMult   = InpTierSLotMultiplier;
         tierTag   = "TIER-S";
      }

      // Exact At-Risk Capacity Checks (prevents over-allocation; SL+ runners don't block!)
      int curAtRisk = CountTotalAtRiskPositions();
      if(!InpAllowAllPairsAtOnce && curAtRisk > 0)
         continue;

      if(g_dailyStats.paceMode == PACE_NORMAL)
      {
         // In NORMAL gear (600-1500), cap maximum simultaneous at-risk exposure to 2 pairs (4 layers)
         int maxNormalAtRisk = InpEntryLayers * 2;
         if(curAtRisk + reqLayers > maxNormalAtRisk)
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

      // Closed-Loop Setup Handshake: Layer 1 Finds Setup -> Send to Layer 2 -> Layer 2 Evaluates & Allows -> Execute Entry
      double mlProb    = -1.0;
      string mlVerdict = "N/A";
      bool   mlLiveActive = (InpEnableMLBridge && !MQLInfoInteger(MQL_TESTER) && !MQLInfoInteger(MQL_OPTIMIZATION) &&
                             g_mlState.available && g_mlState.isFresh && g_mlState.phase != "WARMUP");
      if(mlLiveActive)
      {
         string evalMeth = (chosenDir == ORDER_TYPE_BUY) ? g_pairs[i].mlEvalBuyMethod  : g_pairs[i].mlEvalSellMethod;
         int    evalScr  = (chosenDir == ORDER_TYPE_BUY) ? g_pairs[i].mlEvalBuyScore   : g_pairs[i].mlEvalSellScore;
         string bestMeth = (chosenDir == ORDER_TYPE_BUY) ? g_pairs[i].mlBestBuyMethod  : g_pairs[i].mlBestSellMethod;
         string candsCsv = (chosenDir == ORDER_TYPE_BUY) ? g_pairs[i].eval.buyCandidatesCsv : g_pairs[i].eval.sellCandidatesCsv;

         bool methMatched = (evalMeth == chosenMethod ||
                             (evalMeth != "" && evalMeth != "-" && StringFind("|" + candsCsv + "|", "|" + evalMeth + "|") >= 0));
         bool setupSynced = (methMatched && MathAbs(evalScr - chosenScore) <= 12);

         if(!setupSynced)
         {
            long waitedSec = (g_pairs[i].pendingMlSinceUtc > 0) ? ((long)nowUtcScan - (long)g_pairs[i].pendingMlSinceUtc) : 0;
            if(g_pairs[i].pendingMlSinceUtc == 0 || waitedSec <= 4)
            {
               if(g_pairs[i].pendingMlSinceUtc == 0)
               {
                  g_pairs[i].pendingMlSinceUtc = nowUtcScan;
                  g_pairs[i].pendingMlBarTime  = currentBarTime;
                  g_pairs[i].pendingMlKey      = StringFormat("%s:%s", (chosenDir == ORDER_TYPE_BUY ? "BUY" : "SELL"), chosenMethod);
                  if(InpVerboseLogs)
                     PrintFormat("[L1->L2 SETUP HANDSHAKE] %s %s [%s S%d] dikirim ke Layer-2 ML untuk penilaian strategi...",
                                 sym, (chosenDir == ORDER_TYPE_BUY ? "BUY" : "SELL"), chosenMethod, chosenScore);
               }
               if(isNewClosedBar)
                  g_pairs[i].lastBarTime = prevLastBarTime;
               g_pairs[i].eval.statusNote = StringFormat("Kirim L2 [%s S%d]...", chosenMethod, chosenScore);
               forceTelemetryHandshake    = true;
               continue;
            }
         }

         g_pairs[i].pendingMlSinceUtc = 0;
         g_pairs[i].pendingMlKey      = "";

         // Adopt Layer-2's highest-probability strategy among active valid candidates on this bar
         if(bestMeth != "" && bestMeth != "-" && bestMeth != chosenMethod &&
            StringFind("|" + candsCsv + "|", "|" + bestMeth + "|") >= 0)
         {
            if(InpVerboseLogs)
               PrintFormat("[L2 BEST STRATEGY] %s %s: Layer-2 memilih strategi terbaik '%s' (menggantikan '%s')",
                           sym, (chosenDir == ORDER_TYPE_BUY ? "BUY" : "SELL"), bestMeth, chosenMethod);
            chosenMethod = bestMeth;
         }
      }

      bool hasMlPred = GetPairMLPrediction(sym, chosenDir, mlProb, mlVerdict);
      if(InpEnableMLBridge && hasMlPred && g_mlState.phase != "WARMUP")
      {
         bool mlAllows = (mlProb >= InpMLMinWinProb);
         if(!g_mlShadowMode && !mlAllows)
         {
            g_pairs[i].lastMlVetoBarTime = currentBarTime;
            g_pairs[i].eval.statusNote   = StringFormat("ML Veto (%.0f%%<%.0f%%)", mlProb * 100.0, InpMLMinWinProb * 100.0);
            if(InpVerboseLogs)
               PrintFormat("[ML ACTIVE VETO] %s %s [%s S%d] ditolak Layer-2 ML | WinProb=%.1f%% < Min=%.1f%% | Model=%s (N=%d AUC=%.2f)",
                           sym, (chosenDir == ORDER_TYPE_BUY ? "BUY" : "SELL"), chosenMethod, chosenScore,
                           mlProb * 100.0, InpMLMinWinProb * 100.0,
                           g_mlState.modelName, g_mlState.sampleCount, g_mlState.cvAuc);
            continue;
         }
         else if(!g_mlShadowMode && mlAllows && InpVerboseLogs)
         {
            PrintFormat("[L2 OKE -> ENTRY] %s %s [%s S%d] disetujui Layer-2 ML | WinProb=%.1f%% >= %.1f%% | Model=%s",
                        sym, (chosenDir == ORDER_TYPE_BUY ? "BUY" : "SELL"), chosenMethod, chosenScore,
                        mlProb * 100.0, InpMLMinWinProb * 100.0, g_mlState.modelName);
         }
         else if(g_mlShadowMode && InpVerboseLogs)
         {
            PrintFormat("[ML SHADOW] %s %s [%s S%d] | ML_Prob=%.1f%% (%s) | Phase=%s (%d/%d) | CV-AUC=%.2f | ShadowAcc=%.1f%% (%d graded)",
                        sym, (chosenDir == ORDER_TYPE_BUY ? "BUY" : "SELL"), chosenMethod, chosenScore,
                        mlProb * 100.0, (mlAllows ? "WOULD_ALLOW" : "WOULD_VETO"),
                        g_mlState.phase, g_mlState.sampleCount, g_mlState.targetSamples,
                        g_mlState.cvAuc, g_mlState.shadowAcc * 100.0, g_mlState.shadowEvaluated);
         }
      }

      g_pairs[i].lastCloseTime = currentBarTime;
      if(g_pairs[i].eval.momentumImpulseId > 0)
      {
         g_pairs[i].lastMomentumImpulseId = g_pairs[i].eval.momentumImpulseId;
         if(InpVerboseLogs && g_pairs[i].eval.momentumNote != "")
            PrintFormat("[METHOD-10 MOMENTUM] %s -> %s (Locked ImpulseID=%I64d)",
                        sym, g_pairs[i].eval.momentumNote, (long)g_pairs[i].eval.momentumImpulseId);
      }
      ExecuteLayeredOrder(g_pairs[i], chosenDir, chosenScore, chosenMethod, reqLayers, lotMult, useRunner, tierTag, mlProb, mlVerdict);
   }

   // 6. Update Chart Dashboard & Export VPS Hub Telemetry Bridge
   UpdateDashboard(sessionMsg, globalGuardMsg, forceUiRefresh || forceTelemetryHandshake);
   ExportLiveTelemetry(sessionMsg, globalGuardMsg, forceUiRefresh || forceTelemetryHandshake);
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
