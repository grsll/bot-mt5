# PHASE 4 ML BENCHMARK REPORT — 8-Model Walk-Forward Evaluation (Holdout Locked)

- **Dataset Dev Window:** `467` virtual trades (`Win Rate Baseline: 38.76%`)
- **Purged & Embargoed Walk-Forward Folds:** `9` folds (`OOS Samples = 348`)
- **Unfiltered OOS Baseline (Rule-Only):** Trades=`348`, PF=`1.326`, AvgR=`0.1621R`, MaxDD=`6.83%`, Net=`3306.0 USC`

## 1. Benchmark Seluruh 8 Kandidat Model (Out-of-Fold Calibrated)

| Rank | Model | Fam | ROC-AUC | PR-AUC | Brier | BSS | ECE | OptThr | Kept% | Filt PF | Filt AvgR | Filt MaxDD% | Latency(ms) |
| :---: | :--- | :---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | `L2_LogisticRegression` | STAT | 0.5262 | 0.4403 | 0.24092 | 0.0026 | 0.02533 | 0.35 | 89.9% | 1.428 | 0.2044R | 6.73% | 0.357 |
| 2 | `LSTM` | DL | 0.515 | 0.4471 | 0.24143 | 0.0005 | 0.0404 | 0.34 | 92.8% | 1.379 | 0.1843R | 6.35% | 0.445 |
| 3 | `CatBoost` | TREE | 0.5113 | 0.4468 | 0.24205 | -0.0021 | 0.05736 | 0.31 | 94.8% | 1.373 | 0.1788R | 6.72% | 0.34 |
| 4 | `RandomForest` | TREE | 0.508 | 0.4478 | 0.2417 | -0.0007 | 0.04529 | 0.34 | 92.0% | 1.38 | 0.1833R | 6.75% | 11.454 |
| 5 | `GRU` | DL | 0.51 | 0.4369 | 0.24164 | -0.0004 | 0.04267 | 0.33 | 98.6% | 1.354 | 0.1759R | 6.73% | 0.639 |
| 6 | `LightGBM` | TREE | 0.4948 | 0.4106 | 0.24461 | -0.0127 | 0.03824 | 0.31 | 93.1% | 1.372 | 0.1808R | 6.77% | 0.432 |
| 7 | `XGBoost` | TREE | 0.459 | 0.3834 | 0.24449 | -0.0122 | 0.04808 | 0.34 | 91.7% | 1.366 | 0.1789R | 6.81% | 0.192 |
| 8 | `TCN` | DL | 0.4568 | 0.4004 | 0.24344 | -0.0079 | 0.04965 | 0.3 | 100.0% | 1.326 | 0.1621R | 6.83% | 0.447 |

## 2. Top-3 Kandidat Terbaik & Seleksi Champion VPS

- **Top-3 Finalists:** `L2_LogisticRegression, LSTM, CatBoost`
- **Champion Selected:** **`L2_LogisticRegression`** (`v6.0.0_l2_logisticregression`)
  - `ROC-AUC = 0.5262` | `PR-AUC = 0.4403` | `Brier = 0.24092` (`BSS = 0.0026`) | `ECE = 0.02533`
  - `Filtered PF = 1.428` vs Baseline `PF = 1.326` | `Filtered MaxDD = 6.73%` vs Baseline `6.83%`
  - `Platt Calibrator:` `coef=0.2520, intercept=-0.2697, threshold=0.35`
  - `Feature Schema Hash:` `fd4e414eac82c439` | `Bundle Path:` `/home/huawei-matebook-d14/Projects/MT5/QuantStack_V6/models/releases/v6.0.0_l2_logisticregression`
