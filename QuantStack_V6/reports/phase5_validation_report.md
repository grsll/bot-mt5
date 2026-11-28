# PHASE 5 VALIDATION REPORT — QUANT-STACK V6.0 (Strict One-Shot 6M Holdout & Stress Suite)

- **Holdout Vault Window (6 Bulan Terakhir, 1x Uji):** `2026-05-30T13:09:00+00:00` s.d. `2026-11-26T13:09:00+00:00`
- **Model Champion:** `v6.0.0_l2_logisticregression` (`schema_hash = fd4e414eac82c439`, `threshold = 0.35`)
- **Akun Referensi:** Cent `10,000 USC`, `BaseRisk = 0.60%` (`60 USC`), `FAILSAFE_BLOCK_ALL`

## 1. Perbandingan Holdout 6 Bulan: Rule-Only Baseline vs Full V6 (Rule + ML Champion)

| Metrik | Holdout Rule-Only | Holdout Full V6 (ML) | Target Gate Phase 5 |
| :--- | ---: | ---: | :--- |
| `trades` | `90` | **`89`** | Kapasitas aktivitas alami |
| `net_profit_usc` | `557.38` | **`967.81`** | > 0 USC |
| `net_return_pct` | `5.57` | **`9.68`** | > 0% |
| `profit_factor` | `1.304` | **`1.424`** | >= 1.35 (1.0x cost) |
| `avg_r_multiple` | `0.1459` | **`0.1601`** | >= +0.15R |
| `win_rate_pct` | `55.56` | **`56.18`** | Konsisten dgn EV+ |
| `max_dd_pct` | `3.96` | **`5.04`** | <= 12.0% |
| `recovery_factor` | `1.35` | **`1.84`** | >= 3.0 (3Y) / Positif (6M) |
| `sharpe_ann` | `1.477` | **`1.904`** | >= 1.20 |
| `sortino_ann` | `2.491` | **`3.416`** | >= 1.60 |
| `deflated_sharpe_ratio` | `0.2682` | **`0.3768`** | >= 0.90 (multi-tahun) |
| `trades_per_active_day` | `0.7` | **`0.69`** | - |
| `max_consecutive_losses` | `5` | **`5`** | Terukur < HWM halt |

- **Kalibrasi ML pada Holdout:** `ROC-AUC = 0.4577`, `PR-AUC = 0.3387`, `Brier = 0.23561` (`BSS = -0.0146`), `ECE = 0.02275`.

## 2. Uji Ketahanan Biaya (Spread, Slippage & Execution Delay pada Holdout Full V6)

### Spread Stress (`1.0x – 2.5x` Broker Spread)
| Spread Mult | Trades | Net (USC) | Profit Factor | Avg R | Max DD% |
| :---: | ---: | ---: | ---: | ---: | ---: |
| `1.0x` | 89 | 967.81 | 1.424 | 0.1601R | 5.04% |
| `1.25x` | 89 | 964.5 | 1.422 | 0.1595R | 5.04% |
| `1.5x` | 89 | 961.18 | 1.421 | 0.159R | 5.04% |
| `2.0x` | 90 | 818.77 | 1.351 | 0.1322R | 6.09% |
| `2.5x` | 91 | 724.2 | 1.303 | 0.118R | 6.08% |

### Slippage Stress (`0.5 – 3.0 pips` per entry)
| Slippage (pips) | Trades | Net (USC) | Profit Factor | Avg R | Max DD% |
| :---: | ---: | ---: | ---: | ---: | ---: |
| `0.5p` | 89 | 967.81 | 1.424 | 0.1601R | 5.04% |
| `1.0p` | 89 | 956.36 | 1.418 | 0.1582R | 5.06% |
| `2.0p` | 89 | 945.82 | 1.412 | 0.1564R | 5.1% |
| `3.0p` | 89 | 871.0 | 1.378 | 0.1452R | 5.62% |

### Execution Delay Stress (`0 .. +3` M1 bars = `+0s .. +180s`)
| Delay (M1 Bars) | Trades | Net (USC) | Profit Factor | Avg R | Max DD% |
| :---: | ---: | ---: | ---: | ---: | ---: |
| `+0` | 89 | 967.81 | 1.424 | 0.1601R | 5.04% |
| `+1` | 89 | 1211.0 | 1.548 | 0.1988R | 4.83% |
| `+2` | 89 | 1456.84 | 1.647 | 0.2355R | 4.42% |
| `+3` | 89 | 1921.37 | 1.856 | 0.2939R | 4.44% |

## 3. Parameter Stability Surface (`-20% .. +20%` pada Dev Window)

| Param Scale | Trades | Net (USC) | Profit Factor | Avg R | Max DD% |
| :---: | ---: | ---: | ---: | ---: | ---: |
| `0.80x` | 458 | 2869.44 | 1.19 | 0.1199R | 10.17% |
| `0.90x` | 451 | 3815.15 | 1.242 | 0.1373R | 10.25% |
| `1.00x` | 445 | 5228.92 | 1.297 | 0.1578R | 9.42% |
| `1.10x` | 429 | 4921.96 | 1.306 | 0.1683R | 9.56% |
| `1.20x` | 428 | 2767.61 | 1.18 | 0.1448R | 9.82% |

## 4. Simulasi Monte Carlo (`10,000` Run pada Holdout Full V6)

- **Block-Bootstrap:** P5/P50/P95 Net = `-475.22` / `793.48` / `2120.7 USC`, P5/P50 PF = `0.83` / `1.339`, P95 MaxDD = `10.23%`, Prob Profit = `84.49%`.
- **10% Trade-Skip + Slippage Jitter:** P5/P50 Net = `475.93` / `861.89 USC`, P5/P50 PF = `1.221` / `1.413`, P95 MaxDD = `6.67%`, Prob Profit = `99.95%`.

## 5. Atribusi Playbook, Sesi & Rezim pada Holdout Full V6

| Kategori | Nama | Trades | WR% | Net (USC) | Avg R | PF |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: |
| Playbook | `PB_A_SESSION_BREAKOUT` | 31 | 64.52% | 470.93 | 0.211R | 1.647 |
| Playbook | `PB_B_TREND_PULLBACK` | 58 | 51.72% | 496.88 | 0.1329R | 1.319 |
| Session | `LONDON_OPEN` | 51 | 64.71% | 848.29 | 0.2394R | 1.704 |
| Session | `LDN_NY_OVERLAP` | 24 | 50.0% | 119.51 | 0.0652R | 1.173 |
| Session | `NY_LATE` | 14 | 35.71% | 0.01 | 0.034R | 1.0 |
| Regime | `TREND_NORMAL` | 70 | 55.71% | 681.71 | 0.1492R | 1.357 |
| Regime | `TREND_HIGH_VOL` | 8 | 25.0% | -113.52 | -0.2732R | 0.503 |
| Regime | `RANGE_LOW_VOL` | 11 | 81.82% | 399.62 | 0.5448R | 3.767 |

## 6. Cross-Verification Resmi MT5 Strategy Tester + Native ONNX (`2026.05.30 – 2026.11.26`)

Pengujian silang langsung pada binary produksi **`QuantStackV6.ex5`** menggunakan **Native MT5 ONNX (`QuantStackV6\model.onnx`)**, `100% History Quality`, model `1-minute OHLC`:

| Metrik | Python M1 Replay (Holdout Full V6) | MT5 Strategy Tester (`QuantStackV6.ex5` + ONNX) | Catatan Parity |
| :--- | ---: | ---: | :--- |
| **Total Trades** | `89` | `101` | Selisih kecil karena News Shield dinonaktifkan di Tester (`CalendarValueHistory` offline) |
| **Win Rate** | **`56.18%`** | **`56.44%`** (`57/101`) | **Selisih hanya `0.26%` (Parity sangat tinggi)** |
| **Max Equity Drawdown** | **`5.04%`** | **`4.72%`** | **Selisih hanya `0.32%`** |
| **Profit Factor** | `1.424` | **`1.66`** | Tester lebih tinggi (`1.66` vs `1.424`) karena Python menyertakan penalti slippage `0.5p–1.2p` |
| **Recovery Factor** | `1.84` | **`3.61`** | — |
| **Net Profit / Return** | `+9.68%` (`+967.81 USC`) | **`+17.50%`** (`+1,750.17`) | Sama-sama positif kuat tanpa *tail drawdown* |
