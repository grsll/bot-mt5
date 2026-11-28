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
input double                  InpBaseRiskPct           = 0.60;                        // Base Risk % per trade (0.60% = 60 USC on 10k Cent)
input double                  InpHardRiskCapPct        = 1.25;                        // Absolute single-trade risk cap (%)
input double                  InpMaxOpenHeatPct        = 1.50;                        // Max simultaneous unprotected risk (%)
input int                     InpMaxSameDirPositions   = 1;                           // Max unprotected same-direction positions
input bool                    InpAllowSecondIfFirstBE  = true;                        // Allow 2nd position only if 1st is BE-protected
input double                  InpMinLotRejectRatio     = 1.25;                        // Hard reject if min-lot risk > 1.25x budget
input double                  InpSoftDailyLossPct      = 2.00;                        // Soft daily loss limit (% -> 0.5x risk)
input double                  InpHardDailyLossPct      = 3.00;                        // Hard daily loss limit (% -> stop new entries)
input double                  InpMaxWeeklyDdPct        = 6.00;                        // Weekly DD limit (% -> stop until next Monday)
input double                  InpHwmTier1DdPct         = 8.00;                        // HWM DD Tier 1 (% -> 0.50x risk)
input double                  InpHwmTier2DdPct         = 12.00;                       // HWM DD Tier 2 (% -> 0.25x risk)
input double                  InpHwmTier3HaltPct       = 15.00;                       // HWM DD Tier 3 (% -> Global Halt)
input int                     InpConsecSlPauseCount    = 3;                           // Consecutive SL count to trigger session pause
input int                     InpConsecSlPauseMinutes  = 120;                         // Pause duration (minutes)
input int                     InpConsecSlThrottleCount = 5;                           // Consecutive SL count to halve sizing

input group "=== 3. Session, Spread & News Shield ==="
input double                  InpMaxSpreadPips         = 4.50;                        // Hard max spread (pips)
input double                  InpMaxSpreadMedianMult   = 1.60;                        // Max spread vs rolling session median
input bool                    InpEnableNewsShield      = true;                        // Block entries around High-Impact USD news
input int                     InpNewsBeforeMin         = 30;                          // Minutes before USD High-Impact news
input int                     InpNewsAfterMin          = 15;                          // Minutes after USD High-Impact news
input bool                    InpAllowAsiaSession      = false;                       // Allow Asian session entries
input double                  InpRegimeAdxMin          = 20.0;                        // Min H1 ADX for trend regime
input double                  InpRegimeH1DistMin       = 0.45;                        // Min H1 EMA50-200 ATR distance for trend
input double                  InpChaoticAtrMax         = 2.80;                        // Upper ATR ratio chaos filter
input double                  InpChaoticAtrMin         = 0.45;                        // Lower ATR ratio chaos filter

input group "=== 4. Playbook & Position Management ==="
input bool                    InpEnableActiveMode      = false;                       // Enable loosened playbooks (A/B/C/D) for active frequency
input ENUM_TIMEFRAMES         InpSignalTimeframe       = PERIOD_M15;                  // Bar close cadence for entry triggers
input int                     InpMinSignalGapMinutes   = 0;                           // Cooldown minutes between executed entries (active mode)
input double                  InpMinSlPips             = 35.0;                        // Structural SL floor (pips)
input double                  InpBreakevenTriggerR     = 1.00;                        // Move to BE+ after +1.0R
input double                  InpBreakevenLockFrac     = 0.10;                        // Lock +0.10R above entry
input double                  InpTrailTriggerR         = 1.30;                        // Activate closed-M15 ATR trailing after +1.3R
input double                  InpTrailAtrMult          = 1.20;                        // ATR trailing multiplier
input int                     InpPbATimeStopBars       = 16;                          // Playbook A vertical time-stop (M15 bars)
input int                     InpPbBTimeStopBars       = 32;                          // Playbook B vertical time-stop (M15 bars)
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
