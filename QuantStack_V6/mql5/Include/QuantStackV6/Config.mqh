//+------------------------------------------------------------------+
//|                                                       Config.mqh |
//|                     QUANT-STACK V6.1: Full Telegram Copier Config  |
//+------------------------------------------------------------------+
#ifndef __QS6_CONFIG_MQH__
#define __QS6_CONFIG_MQH__

#define QS6_VERSION             "6.2.0-DUAL-XAU"
#define QS6_SCHEMA_VERSION      "6.2.0"
#define QS6_FEATURE_SCHEMA_HASH "dual_xau_v62"
#define QS6_FEATURE_COUNT       28

input group "=== 1. Instrument & Identification ==="
input string                  InpSymbolOverride        = "";                          // Blank = current chart symbol (e.g. XAUUSD.vxc)
input string                  InpFilePrefix            = "";                          // File prefix ("" = default XAUUSD)
input double                  InpPipSizeOverride       = 0.0;                         // 0 = auto (0.10 for XAUUSD)
input ulong                   InpMagicNumber           = 20260601;                    // V6.0 Unique Magic Number
input int                     InpSlippagePoints        = 30;                          // Max execution deviation (points)
input bool                    InpWeekendOnly           = false;                       // Active ONLY on Weekend (Sat & Sun in WIB)
input int                     InpWeekendTzOffsetHours  = 7;                           // Timezone offset for Weekend schedule (7 = WIB UTC+7)

input group "=== 2. Cent Money Management & Equity Protection ==="
input bool                    InpUseFixedLot           = true;                        // Use fixed lot per layer instead of % risk sizing
input int                     InpEntryLayers           = 2;                           // Number of layers per signal (1 or 2)
input double                  InpFixedLotPerLayer      = 0.08;                        // Fixed lot per layer
input double                  InpFixedLotLayer2        = 0.00;                        // Optional Layer 2 lot (0=same as Layer 1)
input double                  InpFixedLotMaxIdeaRiskPct= 5.00;                        // Max total idea risk % in Fixed Lot mode (auto-scales wide SL)
input double                  InpLayer1TpR             = 1.15;                        // Layer 1 quick TP in R-multiple (clears spread+slippage)
input bool                    InpAutoBeL2OnL1Tp        = true;                        // Auto move Layer 2 SL to SL+ when Layer 1 hits TP1 (TG Copier)
input double                  InpBaseRiskPct           = 0.60;                        // Base Risk % per trade
input double                  InpHardRiskCapPct        = 1.25;                        // Absolute single-trade risk cap (%)
input double                  InpMaxOpenHeatPct        = 12.00;                       // Max simultaneous unprotected risk (%)
input int                     InpMaxSameDirPositions   = 1;                           // Max unprotected same-direction groups
input bool                    InpAllowSecondIfFirstBE  = true;                        // Allow 2nd group if 1st is BE-protected
input double                  InpMinLotRejectRatio     = 1.25;                        // Hard reject if min-lot risk > 1.25x budget
input double                  InpSoftDailyLossPct      = 8.00;                        // Soft daily loss limit (% -> throttle sizing)
input double                  InpHardDailyLossPct      = 0.00;                        // Hard daily loss limit (% -> 0=disabled, use Amount)
input double                  InpHardDailyLossAmount   = 400.0;                       // Hard daily loss limit (account currency, 0=disabled)
input double                  InpMaxWeeklyDdPct        = 25.00;                       // Weekly DD limit (% -> stop until next Monday)
input double                  InpHwmTier1DdPct         = 18.00;                       // HWM DD Tier 1 (% -> 0.50x risk)
input double                  InpHwmTier2DdPct         = 25.00;                       // HWM DD Tier 2 (% -> 0.25x risk)
input double                  InpHwmTier3HaltPct       = 35.00;                       // HWM DD Tier 3 (% -> Global Halt)
input int                     InpConsecSlPauseCount    = 99;                          // Consecutive SL count to trigger session pause (99=disabled for HF M1)
input int                     InpConsecSlPauseMinutes  = 15;                          // Pause duration (minutes)
input int                     InpConsecSlThrottleCount = 12;                          // Consecutive SL count to halve sizing

input group "=== 2B. 3-Stage Daily Pacing (Turbo / Boost / Normal) ==="
input bool                    InpEnableDailyPacing     = false;                       // Disable 3-stage daily pacing (fixed lot Copier mode)
input double                  InpDailyTargetBoost      = 250.0;                       // Stage 1->2 threshold (0 -> +250 = TURBO)
input double                  InpDailyTargetNormal     = 400.0;                       // Stage 2->3 threshold (+250 -> +400 = BOOST)
input double                  InpDailyTargetMax        = 800.0;                       // Daily max target (+400 -> +800 = NORMAL, >=800 HIGH_WR)
input double                  InpTurboLotPerLayer      = 0.08;                        // TURBO fixed lot per layer (2x0.08 = 0.16 lot)
input double                  InpBoostLotPerLayer      = 0.06;                        // BOOST fixed lot per layer (2x0.06 = 0.12 lot)
input double                  InpNormalLotPerLayer     = 0.04;                        // NORMAL fixed lot per layer (2x0.04 = 0.08 lot)
input int                     InpNormalGapMinutes      = 15;                          // Min cooldown minutes between entries in NORMAL mode
input bool                    InpCloseAllAtDailyMax    = false;                       // Auto close open positions once when totalPLToday >= MaxTarget
input bool                    InpSwitchHighWrAtDailyMax= false;                       // Disable auto-switch to HIGH_WR mode
input double                  InpRatchetFloorAtMaxTarget= 0.0;                        // Min daily PL floor once max target reached (0=disabled)
input bool                    InpEnableBoostRatchet    = false;                       // Lock daily profit floor once Boost banked
input double                  InpRatchetFloorAtBoost   = 120.0;                       // Min daily PL floor once Boost reached
input bool                    InpEnableNormalRatchet   = false;                       // Lock daily profit floor once Normal banked
input double                  InpRatchetFloorAtNormal  = 300.0;                       // Min daily PL floor once Normal reached

input group "=== 3. Session, Spread & News Shield ==="
input double                  InpMaxSpreadPips         = 6.50;                        // Hard max spread (pips)
input double                  InpMaxSpreadMedianMult   = 2.00;                        // Max spread vs rolling session median
input bool                    InpEnableNewsShield      = true;                        // Block entries around High-Impact USD news
input int                     InpNewsBeforeMin         = 15;                          // Minutes before USD High-Impact news
input int                     InpNewsAfterMin          = 15;                          // Minutes after USD High-Impact news
input bool                    InpAllowAsiaSession      = true;                        // Allow Asian session entries
input int                     InpTesterServerUtcOffsetHrs = 99;                     // Strategy Tester broker UTC offset (99=Auto EET/EEST +2/+3)
input double                  InpRegimeAdxMin          = 13.0;                        // Min H1 ADX for trend regime
input double                  InpRegimeH1DistMin       = 0.05;                        // Min H1 EMA50-200 ATR distance for trend
input double                  InpChaoticAtrMax         = 4.00;                        // Upper ATR ratio chaos filter
input double                  InpChaoticAtrMin         = 0.25;                        // Lower ATR ratio chaos filter
input double                  InpHighVolAtrRatio       = 1.65;                        // ATR ratio threshold for TREND_HIGH_VOL

input group "=== 4. Telegram Copier & Position Management ==="
input ENUM_TIMEFRAMES         InpSignalTimeframe       = PERIOD_M1;                   // Bar close cadence for Pure EA scalper (M1)
input int                     InpMinSignalGapMinutes   = 1;                           // Cooldown minutes between Pure EA entries
input double                  InpMinSlPips             = 20.0;                        // Structural SL floor (pips)
input double                  InpMaxSlPips             = 42.0;                        // Structural SL cap (pips)
input double                  InpActiveTpRR            = 1.45;                        // Target R-multiple for Pure EA TP (HF M1 Every-Tick Winner)
input double                  InpLayer2LockFracOnTp1   = 0.20;                        // L2 SL+ profit lock (+0.20R) when L1 hits TP1
input bool                    InpEnableIntrabarFastBE  = true;                        // Check live ticks every 5s for fast SL+ & trailing
input double                  InpBreakevenTriggerR     = 9.90;                        // Pure EA intrabar fast BE threshold (9.90 = let TP1/TP2 breathe; TG uses +55p Smart BE)
input double                  InpBreakevenLockFrac     = 0.15;                        // Lock +0.15R above entry on intrabar fast BE
input double                  InpTrailTriggerR         = 9.90;                        // Pure EA ATR trailing threshold (9.90 = fixed R runner)
input double                  InpTrailAtrMult          = 1.25;                        // ATR trailing multiplier
input double                  InpTimeStopMinProgressR  = 0.35;                        // Min R progress to avoid time-stop

input group "=== 5. Pure EA Engine (XAUUSD Only · Rule-Only) ==="
input bool                    InpEnablePureEa          = true;                        // Enable internal Pure EA (XAUUSD Only, Rule-Only)
input int                     InpPureEaEntryLayers     = 1;                           // Pure EA layers per signal (1 = fast clean M1 scalper)
input double                  InpPureEaLotPerLayer     = 0.10;                        // Pure EA fixed lot per layer (HF M1 Every-Tick Winner: 1x0.10)
input double                  InpPureEaMaxSpreadPips   = 5.00;                        // Pure EA max spread cap (pips; keeps TG Copier at 6.5p)
input double                  InpPureEaNearTpBePips    = 5.0;                         // Pure EA auto-BE when <= 5.0 pips remaining to TP (0=off)
input double                  InpPureEaBeLockPips      = 1.0;                         // Pure EA BE profit lock (+1.0 pip = +10 points)
input bool                    InpPureEaAutoBeL2OnL1Tp  = false;                       // Pure EA L2 auto-BE on L1 TP1 (false avoids intrabar wick-outs)
input bool                    InpPureEaBlockHighVol    = false;                       // Allow active volatility trends for M1 scalping
input bool                    InpPureEaBlockNyLate     = false;                       // Allow NY session (UTC 20-21 rollover still blocked via mask)
input int                     InpPureEaStartUtcHour    = 0;                           // Pure EA UTC window start hour (0..23 inclusive)
input int                     InpPureEaEndUtcHour      = 24;                          // Pure EA UTC window end hour (exclusive; 24=all day)
input int                     InpPureEaBlockUtcHourMask= 3211312;                     // Block toxic UTC hours: 4,5 (pre-LDN), 16 (LDN Fix), 20,21 (rollover)
input bool                    InpEnableActiveMode      = true;                        // Enable active M1/M5 High-Frequency Scalper engine
input bool                    InpActiveRequireTrend    = true;                        // Align Active PB_B with M15 EMA20/50 & H1 slope
input bool                    InpActiveEnablePbA       = false;                       // Enable Active Playbook A (disabled in HF M1 Winner)
input bool                    InpActiveEnablePbB       = false;                       // Enable Active Playbook B (disabled in HF M1 Winner)
input bool                    InpActiveEnablePbC       = false;                       // Enable Active Playbook C (Liq Sweep)
input bool                    InpActiveEnablePbD       = false;                       // Enable Active Playbook D (Momentum Impulse)
input bool                    InpActiveEnablePbE       = false;                       // Enable Active Playbook E (Mean Reversion)
input bool                    InpActiveEnablePbF       = false;                       // Enable Active Playbook F (Fibo Retracement)
input bool                    InpActiveEnablePbG       = false;                       // Enable Active Playbook G (Structural SNR Bounce)
input int                     InpStrategyLabMask       = 25329666;                    // HF M1 Winner: S02(2)+S16(32768)+S18(131072)+S24(8388608)+S25(16777216)
input bool                    InpEnableTurboImpulsePb  = false;                       // Enable M5 Trend Continuation Impulse
input double                  InpMinKaufmanErH1        = 0.10;                        // Min H1 Kaufman Efficiency Ratio (0=off)
input bool                    InpErFilterTrendOnly     = true;                        // Apply MinKaufmanErH1 only to Trend PBs
input double                  InpPureEaSlopeTol        = 0.05;                        // Max counter-H1-slope tolerance in TURBO mode (ATR)
input double                  InpLabTrendAdxMin        = 13.0;                        // Min H1 ADX for S16/S18 trend playbooks
input bool                    InpRequireH1DiAlign      = false;                       // Require H1 +DI/-DI directional alignment
input int                     InpPbATimeStopBars       = 0;                           // Playbook A vertical time-stop (0=disabled)
input int                     InpPbBTimeStopBars       = 0;                           // Playbook B vertical time-stop (0=disabled)
input double                  InpQualityMinScoreTurbo  = 56.0;                        // Min Confluence Quality Score (0-100) in TURBO mode
input double                  InpQualityMinScoreBoost  = 58.0;                        // Min Confluence Quality Score (0-100) in BOOST mode
input double                  InpQualityMinScoreNormal = 62.0;                        // Min Confluence Quality Score (0-100) in NORMAL mode
input bool                    InpEnableM1FastScan      = false;                       // M1 timeframe already runs on closed M1 bars
input double                  InpQualityMinM1Fast      = 72.0;                        // Min Quality Score (0-100) for M1 fast scan
input double                  InpQualityMinM1FastNorm  = 75.0;                        // Min Quality Score (0-100) for M1 fast scan (NORMAL)
input bool                    InpEnableTpFastReentry   = true;                        // Fast re-entry after TP_HIT
input int                     InpTpFastReentryGapSec   = 0;                           // Cooldown seconds after TP_HIT
input double                  InpTpFastReentryMinQual  = 56.0;                        // Min Quality Score to bypass gap after TP_HIT
input double                  InpMaxEmaChaseAtr        = 1.60;                        // Anti-Chasing: max close distance from EMA (ATR)
input double                  InpMaxBarRangeAtr        = 2.60;                        // Anti-Climax: max signal bar range (ATR)
input double                  InpMaxSpreadToSlRatio    = 0.25;                        // Max spread / SL ratio (0.25 = 25%)
input int                     InpPlaybookSlPauseCount  = 0;                           // Per-playbook consecutive SL pause (0=off for HF portfolio)
input int                     InpPlaybookSlPauseMin    = 15;                          // Per-playbook pause duration (minutes)

#endif
