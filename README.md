# MultiPair SmartFiboNews EA + Hybrid AI Layer-2 (`QUANT-STACK-7`)

Automated Multi-Pair MetaTrader 5 Expert Advisor (`MQL5`) paired with a lightweight local Machine Learning sidecar (`Python`) and real-time telemetry bridge for **VPS Hub** (`vpshub.my.id/#trading`).

---

## Key Features

### 1. Layer-1 Quantitative Strategy Engine (`MultiPair_SmartFiboNews_EA.mq5`)
- **8-Pair Simultaneous Scanner:** `XAUUSD`, `BTCUSD`, `EURUSD`, `GBPUSD`, `AUDUSD`, `USDJPY`, `GBPJPY`, and `XAGUSD` (adaptive M5/M15 scanning + M1 weekend crypto turbo for `BTCUSD`).
- **9-Method Confluence Scoring:** Trend+EMA+Fibonacci, SnR Bounce, SnR Breakout/SBR-RBS, SMC Liquidity Sweep, Fast MTF Momentum, Bollinger+RSI Reversal, Price Action Engulfing, and Asian Range / London-NY ORB.
- **Tiered Execution & Risk Management:**
  - `TIER-S` (A+ high-conviction 2 layers), `TIER-A` (standard 2 layers), `TIER-B` (1-layer fast harvest), and `NEWS-1L` (1-layer XAUUSD news entry).
  - Dynamic ATR/Pair SL & TP, Auto **SL+** lock on TP1, **Free-Roll Re-Entry**, **USD Correlation Guard**, **Anti-Reversal LTF & Fibo Invalidation Guards**, **Same-Direction SL Cooldown (`45m`)**, **Circuit Breaker** (auto-pause after 3 consecutive SL weekday / 2 on Weekend), and **Daily Profit/Loss Limits**.
- **XAUUSD High-Safety News Entry (`1 Layer` Only):**
  - Non-XAUUSD pairs are strictly blocked during High-Impact news windows (`±30 min`).
  - `XAUUSD` can enter **1 Layer (`NEWS-1L`)** only if **5 safety gates** pass: post-release anti-spike delay (`60s`), released fundamental bias alignment (`|Bias| >= 1`), technical+fundamental confluence `>= 82` with `>= 3/4` MTF alignment, clean candle (`wickRatio <= 0.75`), and tight spread (`<= 4.5 pips`).
- **Server-Time Rules + WIB Display:** All trading schedules, daily resets, rollover windows, and circuit breaker timers evaluate strictly on **Broker Server Time (`TimeCurrent()`)**, while dashboard messages and logs convert display times to **WIB (UTC+7)**.

### 2. Layer-2 Local Machine Learning Sidecar (`ml_engine/mt5_ml_engine.py`)
- **`QUANT-STACK-7` (8-Submodel Super-Ensemble):**
  - `CatBoost` (Depth-3 & Depth-4 Symmetric Trees)
  - `LightGBM` + *Monotonic Constraints*
  - `XGBoost` + *Monotonic Constraints*
  - `RandomForest` & `ExtraTrees`
  - `Neural Network MLP` (`48 -> 24` ReLU)
  - `L2 Logistic Regression` + *Bayesian Shrinkage*
- **48 Features (Technical + Fundamental + Quant Interactions):**
  - `entry_score`, `ema_dist_atr`, `rsi`, `adx`, `atr_ratio`, `wick_ratio`, `spread_norm`, cyclical session hours (`hour_sin`/`hour_cos`), symbol & method one-hot encodings, 8 non-linear Quant interaction features (`score_per_spread`, `trend_momentum`, `overext_wick`, `vol_sweet_spot`, `score_x_vol`, etc.), and 3 fundamental features (`news_bias_aligned`, `in_news_window`, `fund_tech_synergy`).
- **Continuous Online Retraining & Autonomous Regime Self-Calibration:**
  - Automatically retrains every time a closed trade is appended to `MP_SFN_TradeJournal_v4.csv` using **Time-Decay × P/L-Magnitude** sample weighting.
  - **Auto-Calibrated Threshold (`0.54–0.68`):** Sweeps Out-of-Fold CV predictions on every retrain to maximize Net P/L + WR lift, syncing the dynamic threshold back to the EA via `MP_SFN_MLAdvice.csv`.
  - **Recent-SL Regime Brake & Structure-Aware Veto:** Reads EA-only setups from `MP_SFN_ClosedHistory.csv` (cached) and live telemetry to tighten the global veto threshold (`+0.02` per trailing SL, up to `+0.06`, ceil `0.70`), apply a 180-min decaying probability penalty per `(symbol, direction)` after SL/cut-loss streaks (resets immediately on TP win), and penalize/veto counter-LTF or broken-Fibo signals while preserving valid `LIQ_SWEEP` stop-hunts.
- **Two-Way Remote Control (`MP_SFN_Control.json`):** Supports live 1-click toggling of **Circuit Breaker (`ON/OFF`)** and **ML Filter (`ACTIVE/SHADOW`)** from VPS Hub without restarting MT5.

---

## Architecture

```text
MT5 Terminal (ValetaxIntl-Live8)
  ├── MultiPair_SmartFiboNews_EA.ex5
  │     ├── Reads:  MP_SFN_MLAdvice.csv (every 2s) & MP_SFN_Control.json
  │     └── Writes: MP_SFN_LiveTelemetry.json, MP_SFN_ClosedHistory.csv, MP_SFN_TradeJournal_v4.csv
  │
  ├── ml_engine/mt5_ml_engine.py (systemd: mt5-ml-engine.service, MemoryMax=512M)
  │     └── Trains QUANT-STACK-7 on TradeJournal -> Infers <5ms -> Writes MP_SFN_MLAdvice.csv
  │
  └── VPS Hub Dashboard (vpshub.my.id/#trading)
        └── Real-time KPIs, ML Sidecar metrics, Confluence Radar, P/L Charts & Remote Toggles
```

---

## Repository Structure

```text
.
├── MultiPair_SmartFiboNews_EA.mq5   # Main MQL5 Expert Advisor source (v4.22)
├── MultiPair_SmartFiboNews_EA.ex5   # Compiled MT5 binary
├── open_mt5_vps_tunnel.sh           # SSH tunnel helper for VNC MT5 monitoring
└── ml_engine/
    ├── mt5_ml_engine.py             # QUANT-STACK-7 local ML sidecar service
    ├── mt5-ml-engine.service        # systemd unit configuration (MemoryMax=512M)
    └── requirements.txt             # Python dependencies (catboost, xgboost, lightgbm, scikit-learn)
```
