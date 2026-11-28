# PHASE 3 BASELINE REPORT — QUANT-STACK V6.0 (Dev Window Only, Holdout Locked)

- **Dev Window (UTC):** `2023-10-31T21:00:00+00:00` s.d. `2026-05-29T20:55:00+00:00`
- **Holdout Vault (Terkunci untuk Phase 5):** `2026-05-30T13:09:00+00:00` s.d. `2026-11-26T13:09:00+00:00`
- **Akun Referensi:** Cent (`10,000 USC` = `\$100 USD`), `BaseRisk = 0.60%` (`60 USC`), `Feature Schema Hash = fd4e414eac82c439`

## 1. Performa Portofolio Gabungan (3 Playbook, Rule-Only Baseline)

| Metrik | Nilai Dev Window |
| :--- | ---: |
| `trades` | `467` |
| `net_profit_usc` | `3441.54` |
| `net_return_pct` | `34.42` |
| `profit_factor` | `1.253` |
| `expected_payoff_usc` | `7.369` |
| `avg_r_multiple` | `0.1298` |
| `win_rate_pct` | `47.97` |
| `max_dd_pct` | `7.25` |
| `max_dd_usc` | `956.38` |
| `recovery_factor` | `3.6` |
| `sharpe_ann` | `1.181` |
| `sortino_ann` | `2.179` |
| `deflated_sharpe_ratio` | `0.6101` |
| `trades_per_active_day` | `0.69` |
| `max_consecutive_losses` | `8` |

## 2. Evaluasi Terisolasi per Playbook (Rule-Only)

| Playbook | Trades | Win Rate | Net (USC) | Profit Factor | Avg R | Max DD% | Sharpe | DSR |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `PB_A_SESSION_BREAKOUT` | 220 | 43.18% | 198.9 | 1.038 | 0.05R | 10.27% | -0.028 | 0.044 |
| `PB_B_TREND_PULLBACK` | 301 | 49.5% | 2148.19 | 1.256 | 0.1485R | 6.43% | 1.047 | 0.5201 |
| `PB_C_LIQ_SWEEP_REVERSION` | 0 | 0.0% | 0.0 | 0.0 | 0.0R | 0.0% | 0.0 | 0.0 |

## 3. Atribusi per Sesi, Rezim & Exit Reason (Combined)

### Per Sesi
| Sesi | Trades | WR% | Net (USC) | Avg R | PF |
| :--- | ---: | ---: | ---: | ---: | ---: |
| `LONDON_OPEN` | 251 | 41.43% | -238.22 | -0.0058R | 0.973 |
| `LDN_NY_OVERLAP` | 134 | 56.72% | 2407.71 | 0.3123R | 1.804 |
| `NY_LATE` | 82 | 53.66% | 1272.05 | 0.2467R | 1.704 |

### Per Rezim
| Rezim | Trades | WR% | Net (USC) | Avg R | PF |
| :--- | ---: | ---: | ---: | ---: | ---: |
| `TREND_NORMAL` | 308 | 46.43% | 1560.64 | 0.0831R | 1.157 |
| `TREND_HIGH_VOL` | 77 | 55.84% | 844.18 | 0.2815R | 1.627 |
| `RANGE_LOW_VOL` | 82 | 46.34% | 1036.72 | 0.1629R | 1.443 |

### Per Exit Reason
| Exit Reason | Trades | WR% | Net (USC) | Avg R |
| :--- | ---: | ---: | ---: | ---: |
| `SL` | 212 | 0.0% | -13057.88 | -1.0035R |
| `SL+` | 70 | 100.0% | 2731.91 | 0.6487R |
| `TIME_STOP` | 68 | 54.41% | 71.87 | 0.0152R |
| `TP` | 117 | 100.0% | 13695.64 | 1.9393R |

## 4. Purged & Embargoed Walk-Forward Folds (Rule-Only OOS Windows)

| Fold | Train N | Test N | Net (USC) | PF | WR% | Avg R | Max DD% |
| :---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 171 | 48 | 1305.89 | 2.079 | 56.25% | 0.473R | 2.82% |
| 2 | 214 | 42 | 213.61 | 1.186 | 50.0% | 0.0895R | 4.81% |
| 3 | 261 | 45 | 972.94 | 1.905 | 55.56% | 0.3315R | 3.54% |
| 4 | 303 | 57 | 865.74 | 1.54 | 56.14% | 0.2026R | 3.15% |
| 5 | 364 | 55 | -70.96 | 0.964 | 45.45% | -0.0101R | 5.06% |
| 6 | 418 | 32 | -71.25 | 0.938 | 40.62% | 0.0296R | 4.11% |
| 7 | 447 | 15 | 156.7 | 1.359 | 53.33% | 0.1992R | 1.55% |

## 5. Simulasi Monte Carlo Block-Bootstrap (`10,000` Run)

- **P5 / P50 / P95 Net Profit (USC):** `833.0` / `3551.67` / `6265.87`
- **P5 / P50 Profit Factor:** `1.058` / `1.262`
- **P50 / P95 / P99 Max DD:** `8.08%` / `15.22%` / `20.04%`
- **Probabilitas Profit:** `98.68%` | **Probabilitas DD >= 15%:** `5.49%`
- **ML Dataset Tersimpan:** `467` baris (`label_win` positive rate = `38.76%`)
