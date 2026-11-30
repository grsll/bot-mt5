//+------------------------------------------------------------------+
//|                                                       Config.mqh |
//|                     QUANT-STACK V6.0: Configuration & Constants  |
//+------------------------------------------------------------------+
#ifndef __QS6_CONFIG_MQH__
#define __QS6_CONFIG_MQH__

#define QS6_VERSION             "6.0.0"
#define QS6_SCHEMA_VERSION      "6.0.0"
#define QS6_FEATURE_SCHEMA_HASH "fd4e414eac82c439"
#define QS6_FEATURE_COUNT       28

enum ENUM_QS6_FAILSAFE_MODE
{
   FAILSAFE_BLOCK_ALL = 0   // Mandatory Policy: Block all new entries on ML failure/timeout
};

input group "=== 1. Instrument & Identification ==="
input string                  InpSymbolOverride        = "";                          // Blank = current chart symbol (e.g. XAUUSD.vxc)
input ulong                   InpMagicNumber           = 20260601;                    // V6.0 Unique Magic Number (Isolated from V4.54)
input int                     InpSlippagePoints        = 30;                          // Max execution deviation (points)

input group "=== 2. Cent Money Management & Equity Protection ==="
input bool                    InpUseFixedLot           = true;                        // Use fixed lot per layer instead of % risk sizing
input int                     InpEntryLayers           = 2;                           // Number of layers per signal (1 or 2)
input double                  InpFixedLotPerLayer      = 0.05;                        // Fallback fixed lot per layer
input double                  InpFixedLotLayer2        = 0.00;                        // Optional Layer 2 lot (0=same as Layer 1)
input double                  InpLayer1TpR             = 1.00;                        // Layer 1 quick TP in R-multiple (when 2 layers)
input bool                    InpAutoBeL2OnL1Tp        = true;                        // Auto move Layer 2 SL to SL+ when Layer 1 hits TP1
input double                  InpBaseRiskPct           = 0.60;                        // Base Risk % per trade
input double                  InpHardRiskCapPct        = 1.25;                        // Absolute single-trade risk cap (%)
input double                  InpMaxOpenHeatPct        = 12.00;                       // Max simultaneous unprotected risk (%)
input int                     InpMaxSameDirPositions   = 2;                           // Max unprotected same-direction groups
input bool                    InpAllowSecondIfFirstBE  = true;                        // Allow 2nd group if 1st is BE-protected
input double                  InpMinLotRejectRatio     = 1.25;                        // Hard reject if min-lot risk > 1.25x budget
input double                  InpSoftDailyLossPct      = 8.00;                        // Soft daily loss limit (% -> throttle sizing)
input double                  InpHardDailyLossPct      = 15.00;                       // Hard daily loss limit (% -> stop new entries)
input double                  InpMaxWeeklyDdPct        = 25.00;                       // Weekly DD limit (% -> stop until next Monday)
input double                  InpHwmTier1DdPct         = 18.00;                       // HWM DD Tier 1 (% -> 0.50x risk)
input double                  InpHwmTier2DdPct         = 25.00;                       // HWM DD Tier 2 (% -> 0.25x risk)
input double                  InpHwmTier3HaltPct       = 35.00;                       // HWM DD Tier 3 (% -> Global Halt)
input int                     InpConsecSlPauseCount    = 4;                           // Consecutive SL count to trigger session pause
input int                     InpConsecSlPauseMinutes  = 45;                          // Pause duration (minutes)
input int                     InpConsecSlThrottleCount = 8;                           // Consecutive SL count to halve sizing

input group "=== 2B. 3-Stage Daily Pacing (Turbo / Boost / Normal) ==="
input bool                    InpEnableDailyPacing     = true;                        // Enable 3-stage daily pacing (Turbo -> Boost -> Normal)
input double                  InpDailyTargetBoost      = 150.0;                       // Stage 1->2 threshold (0 -> +150 = TURBO)
input double                  InpDailyTargetNormal     = 300.0;                       // Stage 2->3 threshold (+150 -> +300 = BOOST)
input double                  InpDailyTargetMax        = 500.0;                       // Daily max target (+300 -> +500 = NORMAL, >=500 Stop)
input double                  InpTurboLotPerLayer      = 0.08;                        // TURBO fixed lot per layer (2x0.08 = 0.16 lot)
input double                  InpBoostLotPerLayer      = 0.06;                        // BOOST fixed lot per layer (2x0.06 = 0.12 lot)
input double                  InpNormalLotPerLayer     = 0.04;                        // NORMAL fixed lot per layer (2x0.04 = 0.08 lot)
input double                  InpBoostMlThrAdd         = 0.02;                        // Extra ML prob threshold in BOOST mode
input double                  InpNormalMlThrAdd        = 0.04;                        // Extra ML prob threshold in NORMAL mode
input int                     InpNormalGapMinutes      = 15;                          // Min cooldown minutes between entries in NORMAL mode
input bool                    InpCloseAllAtDailyMax    = true;                        // Auto close open positions when totalPLToday >= MaxTarget
input bool                    InpEnableBoostRatchet    = true;                        // Lock daily profit floor once Boost (+150) banked
input double                  InpRatchetFloorAtBoost   = 65.0;                        // Min daily PL floor once Boost (+150) reached
input bool                    InpEnableNormalRatchet   = true;                        // Lock daily profit floor once Normal (+300) banked
input double                  InpRatchetFloorAtNormal  = 220.0;                       // Min daily PL floor once Normal (+300) reached

input group "=== 3. Session, Spread & News Shield ==="
input double                  InpMaxSpreadPips         = 6.50;                        // Hard max spread (pips)
input double                  InpMaxSpreadMedianMult   = 2.00;                        // Max spread vs rolling session median
input bool                    InpEnableNewsShield      = true;                        // Block entries around High-Impact USD news
input int                     InpNewsBeforeMin         = 30;                          // Minutes before USD High-Impact news
input int                     InpNewsAfterMin          = 15;                          // Minutes after USD High-Impact news
input bool                    InpAllowAsiaSession      = false;                       // Allow Asian session entries
input double                  InpRegimeAdxMin          = 13.0;                        // Min H1 ADX for trend regime
input double                  InpRegimeH1DistMin       = 0.10;                        // Min H1 EMA50-200 ATR distance for trend
input double                  InpChaoticAtrMax         = 3.50;                        // Upper ATR ratio chaos filter
input double                  InpChaoticAtrMin         = 0.25;                        // Lower ATR ratio chaos filter

input group "=== 4. Playbook & Position Management ==="
input bool                    InpEnableActiveMode      = true;                        // Enable active M5 Trend-Pullback engine
input ENUM_TIMEFRAMES         InpSignalTimeframe       = PERIOD_M5;                   // Bar close cadence for entry triggers (M5)
input int                     InpMinSignalGapMinutes   = 5;                           // Cooldown minutes between executed entries
input double                  InpMinSlPips             = 28.0;                        // Structural SL floor (pips)
input double                  InpMaxSlPips             = 60.0;                        // Structural SL cap (pips)
input double                  InpActiveTpRR            = 1.50;                        // Active mode target R-multiple for TP2 Runner
input bool                    InpActiveRequireTrend    = true;                        // Align Active PB_B with M15 EMA20/50 & H1 slope
input bool                    InpActiveEnablePbA       = false;                       // Enable Active Playbook A (Breakout/BB)
input bool                    InpActiveEnablePbB       = true;                        // Enable Active Playbook B (Trend Pullback)
input bool                    InpActiveEnablePbC       = false;                       // Enable Active Playbook C (Liq Sweep)
input bool                    InpActiveEnablePbD       = false;                       // Enable Active Playbook D (Momentum Impulse)
input bool                    InpActiveEnablePbE       = false;                       // Enable Active Playbook E (Mean Reversion)
input bool                    InpEnableTurboImpulsePb  = false;                       // Enable M5 Trend Continuation Impulse in TURBO mode
input double                  InpMinKaufmanErH1        = 0.00;                        // Min H1 Kaufman Efficiency Ratio (0=off)
input bool                    InpRequireH1DiAlign      = false;                       // Require H1 +DI/-DI directional alignment
input double                  InpLayer2LockFracOnTp1   = 0.35;                        // L2 SL+ profit lock (+0.35R) when L1 hits TP1
input bool                    InpEnableIntrabarFastBE  = true;                        // Check live ticks every 5s for fast SL+ & trailing
input double                  InpBreakevenTriggerR     = 0.80;                        // Move to SL+ after +0.80R
input double                  InpBreakevenLockFrac     = 0.15;                        // Lock +0.15R above entry on intrabar fast BE
input double                  InpTrailTriggerR         = 1.15;                        // Activate ATR trailing after +1.15R
input double                  InpTrailAtrMult          = 1.15;                        // ATR trailing multiplier
input int                     InpPbATimeStopBars       = 12;                          // Playbook A vertical time-stop (M5 bars)
input int                     InpPbBTimeStopBars       = 18;                          // Playbook B vertical time-stop (M5 bars)
input double                  InpTimeStopMinProgressR  = 0.50;                        // Min R progress to avoid time-stop

input group "=== 5. ML Inference Sidecar & Tester ONNX ==="
input string                  InpMLInferUrl            = "http://127.0.0.1:8765/v1/infer";
input string                  InpMLHealthUrl           = "http://127.0.0.1:8765/v1/health";
input int                     InpMLTimeoutMs           = 200;                         // Hard HTTP timeout (ms)
input ENUM_QS6_FAILSAFE_MODE  InpMLFailSafeMode        = FAILSAFE_BLOCK_ALL;          // Fail-safe policy on ML failure
input bool                    InpUseOnnxInTester       = true;                        // Use native ONNX in MT5 Strategy Tester
input string                  InpTesterOnnxFile        = "QuantStackV6\\model.onnx";  // MQL5\Files path for Tester parity
input double                  InpTesterPlattCoef       = 0.2520;                      // Platt coef (synced from v6.0.0_l2_logisticregression)
input double                  InpTesterPlattIntercept  = -0.2697;                     // Platt intercept (synced from bundle)
input double                  InpTesterDecisionThr     = 0.35;                        // Calibrated EV threshold

#endif
