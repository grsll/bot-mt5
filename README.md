# MultiPair SmartFiboNews EA + Hybrid AI Layer-2 (`QUANT-CORE-3`)

Automated Multi-Pair MetaTrader 5 Expert Advisor (`MQL5` v4.25) paired with a lightweight local Machine Learning sidecar (`Python`) and real-time telemetry bridge for **VPS Hub** (`vpshub.my.id/#trading`).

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
- **`QUANT-CORE-3` (Compact 3-Model Calibrated Ensemble for 2 vCPU / 4 GB RAM):**
  - `CatBoost` (Depth-3 Symmetric Oblivious Trees, `42%`)
  - `LightGBM` + *Monotonic Constraints* (`38%`)
  - `L2 Logistic Regression` + *Bayesian Shrinkage* (`20%`)
- **48 Features (Technical + Fundamental + Quant Interactions):**
  - `entry_score`, `ema_dist_atr`, `rsi`, `adx`, `atr_ratio`, `wick_ratio`, `spread_norm`, cyclical session hours (`hour_sin`/`hour_cos`), symbol & method one-hot encodings, 8 non-linear Quant interaction features (`score_per_spread`, `trend_momentum`, `overext_wick`, `vol_sweet_spot`, `score_x_vol`, etc.), and 3 fundamental features (`news_bias_aligned`, `in_news_window`, `fund_tech_synergy`).
- **Purged Chronological Walk-Forward Validation + Platt Calibration:**
  - Replaces random/non-chronological CV with strictly expanding-window **Purged Walk-Forward Validation** (setup-group isolated + 60-minute time purge/embargo gap) to eliminate future-to-past leakage.
  - Leak-free **Platt Scaling (Sigmoid Calibration)** gated by nested out-of-fold **Brier Score** and **Log Loss** checks, exporting `brierScore`, `logLoss`, `ece`, and `reliabilityBins` to `MP_SFN_MLReport.json`.
- **Scheduled Periodic Retraining + Rollback Registry:**
  - Freezes the active `production_model.pkl` for `<5ms` inference and retrains periodically (default weekly `168h` with `>= 20` new trades, or safety cap `>= 40` trades with `24h` cooldown).
  - Evaluates `candidate_model.pkl` against production OOS metrics before promotion, automatically backing up `previous_production_model.pkl` for instant `--rollback` or `MP_SFN_MLRollback.trigger` recovery.
  - **Auto-Threshold (`0.54–0.68`) + Recent-SL Regime Brake:** Sweeps honest Walk-Forward OOS predictions to maximize Net P/L + WR lift, syncing the dynamic threshold back to the EA via `MP_SFN_MLAdvice.csv`, while tightening global/per-pair penalties after trailing SL streaks.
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
  │     └── Scheduled QUANT-CORE-3 (Purged WF + Platt) -> Infers <5ms -> Writes MP_SFN_MLAdvice.csv
  │
  └── VPS Hub Dashboard (vpshub.my.id/#trading)
        └── Real-time KPIs, ML Sidecar metrics, Confluence Radar, P/L Charts & Remote Toggles
```

---

## Active Architecture: QUANT-STACK V6.2 Dual System (`XAUUSD.r`)

- **EA (`QuantStack_V6/mql5/`):** `QuantStackV6.mq5` (Dual System: **TG Copier G1/G2** + **Pure EA XAUUSD HF M1 Scalper**, Zero ML, Zero Grid) & standalone `QuantStackV6_PureEA.mq5`.
  - **Pure EA (`HF_SCALP_M1`):** `S02 + S16 + S18 + S24_M5_FAST_SCALP + S25_M1_TREND_SWING`, M1 close trigger, `1 x 0.10 lot`, structural `SL 20–42p`, `TP 1.45R`, **Near-TP Auto-BE (`<= 5.0p` ke TP -> kunci `BE +1.0 pip / +10 poin`)**, blokir jam UTC `[4,5,16,20,21]`.
  - **Uniform BE+ Lock (`Grup 1 > Pure EA > Grup 2`):** Anti-hedging lintas sistem & anti-tumpuk selama posisi aktif belum `BE+`.
  - **6M Every-Tick (`Model=0`) Verified (`2026.06.15–2026.12.14`, Cent `12,000 USC`):** `+3,699.0 USC` (`PF 1.12`, `WR 45.68%`, `1,574` entries / `12.02/hari kalender` di `130/131` hari, `EqDD 9.25%`).
- **Telegram Signal Copier (`QuantStack_V6/copier/`):** Python Telethon multi-group parser & priority coordinator (`Group 1 > Pure EA > Group 2`), 1 Market + 3 Zone Limits, auto-BE & cutloss/hold management, `17/17` unit test pass.
- **Telegram Monitor Bot & Hub Dashboard (`QuantStack_V6/telegram_bot/`):** Real-time Node.js Telegram monitor bot, live chart PNGs, runtime config toggles (`/lotea`, `/lot`, `/pureea`), & dashboard UI.

---

## Repository Structure

```text
.
├── QuantStack_V6/
│   ├── mql5/                         # QuantStackV6.mq5 (Dual) + QuantStackV6_PureEA.mq5 + Presets
│   ├── copier/                       # Python Telegram Signal Copier (G1/G2 priority + tests)
│   ├── telegram_bot/                 # Node.js Telegram Monitor Bot + VPS Hub Dashboard & tests
│   ├── deploy/                       # systemd units & VPS sync/deploy scripts
│   └── reports/                      # 6M Every-Tick & H1/H2 backtest summary JSONs
├── MultiPair_SmartFiboNews_EA/       # Legacy MultiPair SmartFiboNews EA (v4.54)
└── open_mt5_vps_tunnel.sh            # SSH tunnel helper for VNC MT5 monitoring
```
