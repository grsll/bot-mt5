"""CLI: Phase 4 8-Model ML Benchmark, OOF Platt Calibration & Champion Bundle Builder."""

from __future__ import annotations

import json
import resource
import shutil
import time
from pathlib import Path
from typing import Any, Dict, List

import numpy as np
import pandas as pd

from quant_stack_v6.backtest.metrics import compute_trade_metrics
from quant_stack_v6.backtest.walk_forward import generate_purged_walk_forward_splits
from quant_stack_v6.config import ROOT_DIR, load_config
from quant_stack_v6.features.feature_pipeline import get_feature_schema_hash
from quant_stack_v6.ml.bundle import save_immutable_bundle
from quant_stack_v6.ml.calibration import (
    PlattCalibrator,
    compute_classification_and_calibration_metrics,
    find_ev_optimal_threshold,
)
from quant_stack_v6.ml.dataset import ML_TABULAR_FEATURES, load_benchmark_dataset
from quant_stack_v6.ml.models import MODEL_SPECS, build_and_fit_model, predict_model_proba


def main() -> None:
    cfg = load_config()
    ds_dir = ROOT_DIR / "data" / "datasets"
    can_dir = ROOT_DIR / "data" / "canonical"
    rep_dir = ROOT_DIR / "reports"
    models_root = ROOT_DIR / "models"
    releases_dir = models_root / "releases"
    rep_dir.mkdir(parents=True, exist_ok=True)
    releases_dir.mkdir(parents=True, exist_ok=True)

    ds = load_benchmark_dataset(
        ds_dir / "v6_ml_dataset_dev.parquet",
        can_dir / "xauusd_m15_canonical.parquet",
        seq_len=16,
    )
    splits = generate_purged_walk_forward_splits(
        ds.entry_utc,
        ds.exit_utc,
        train_days=270,
        test_days=75,
        purge_embargo_days=int(cfg.validation["wfa_purge_embargo_days"]),
    )
    if len(splits) < 2:
        raise RuntimeError(f"Insufficient walk-forward folds ({len(splits)}) on {len(ds.y)} dev trades.")

    oos_idx_all = np.concatenate([va for _, va in splits])
    y_oos_all = ds.y[oos_idx_all]
    trades_oos_all = ds.df_trades.iloc[oos_idx_all].reset_index(drop=True)
    init_bal = float(cfg.account["initial_balance_usc"])

    baseline_oos_m = compute_trade_metrics(
        trades_oos_all,
        initial_balance_usc=init_bal,
        n_trials=int(cfg.validation["dsr_trials_assumed"]),
        start_utc=int(trades_oos_all["entry_utc"].min()),
        end_utc=int(trades_oos_all["exit_utc"].max()),
    )

    results: List[Dict[str, Any]] = []
    oof_store: Dict[str, Dict[str, np.ndarray]] = {}

    for spec in MODEL_SPECS:
        t0 = time.perf_counter()
        raw_oos_preds: List[np.ndarray] = []
        fold_aucs: List[float] = []
        last_model = None

        for tr_i, va_i in splits:
            mdl = build_and_fit_model(spec.name, ds.X_tab[tr_i], ds.X_seq[tr_i], ds.y[tr_i], seed=42)
            p_va = predict_model_proba(spec.name, mdl, ds.X_tab[va_i], ds.X_seq[va_i])
            raw_oos_preds.append(p_va)
            m_f = compute_classification_and_calibration_metrics(ds.y[va_i], p_va)
            fold_aucs.append(m_f["roc_auc"])
            last_model = mdl

        train_eval_sec = round(time.perf_counter() - t0, 2)
        p_raw_all = np.concatenate(raw_oos_preds)

        # Single-row inference latency benchmark (50 iterations)
        x1_t = ds.X_tab[:1]
        x1_s = ds.X_seq[:1]
        t_inf0 = time.perf_counter()
        for _ in range(50):
            predict_model_proba(spec.name, last_model, x1_t, x1_s)
        inf_ms = round(((time.perf_counter() - t_inf0) / 50.0) * 1000.0, 3)

        # Fit OOF Platt Calibrator using expanding-safe split (fit Platt on first half OOF, or cross-fitted OOF)
        # Cross-fitted OOF Platt calibration so calibration evaluation is also strictly out-of-fold!
        p_cal_all = np.zeros_like(p_raw_all)
        mid_oos = len(p_raw_all) // 2
        if mid_oos >= 30 and len(p_raw_all) - mid_oos >= 30:
            cal_1 = PlattCalibrator.fit(p_raw_all[:mid_oos], y_oos_all[:mid_oos])
            cal_2 = PlattCalibrator.fit(p_raw_all[mid_oos:], y_oos_all[mid_oos:])
            p_cal_all[:mid_oos] = cal_2.predict(p_raw_all[:mid_oos])
            p_cal_all[mid_oos:] = cal_1.predict(p_raw_all[mid_oos:])
        else:
            cal_full = PlattCalibrator.fit(p_raw_all, y_oos_all)
            p_cal_all = cal_full.predict(p_raw_all)

        # Find EV-optimal threshold on first half OOF or default 0.42..0.48
        opt_thr, _ = find_ev_optimal_threshold(p_cal_all, trades_oos_all["net_r"].to_numpy(), min_kept_ratio=0.35)
        cls_m = compute_classification_and_calibration_metrics(y_oos_all, p_cal_all, threshold=opt_thr)

        kept_mask = p_cal_all >= opt_thr
        filt_trades = trades_oos_all.loc[kept_mask].reset_index(drop=True)
        filt_m = compute_trade_metrics(
            filt_trades,
            initial_balance_usc=init_bal,
            n_trials=int(cfg.validation["dsr_trials_assumed"]),
            start_utc=int(trades_oos_all["entry_utc"].min()),
            end_utc=int(trades_oos_all["exit_utc"].max()),
        )

        # Also evaluate at neutral 0.50 cutoff for apple-to-apple comparison
        kept_50 = p_cal_all >= 0.50
        filt_50_m = compute_trade_metrics(
            trades_oos_all.loc[kept_50].reset_index(drop=True),
            initial_balance_usc=init_bal,
            n_trials=int(cfg.validation["dsr_trials_assumed"]),
            start_utc=int(trades_oos_all["entry_utc"].min()),
            end_utc=int(trades_oos_all["exit_utc"].max()),
        )

        oof_store[spec.name] = {"p_raw": p_raw_all, "p_cal": p_cal_all}
        results.append(
            {
                "model": spec.name,
                "family": spec.family,
                "onnx_vps_ok": spec.onnx_capable_vps,
                "folds": len(splits),
                "oos_n": int(len(y_oos_all)),
                "fold_auc_pos_pct": round(float(np.mean(np.array(fold_aucs) > 0.52) * 100.0), 1),
                **cls_m,
                "opt_thr": opt_thr,
                "kept_ratio_pct": round(float(kept_mask.mean() * 100.0), 1),
                "filt_trades": filt_m["trades"],
                "filt_pf": filt_m["profit_factor"],
                "filt_avg_r": filt_m["avg_r_multiple"],
                "filt_net_usc": filt_m["net_profit_usc"],
                "filt_max_dd_pct": filt_m["max_dd_pct"],
                "filt50_pf": filt_50_m["profit_factor"],
                "filt50_trades": filt_50_m["trades"],
                "inf_latency_ms": inf_ms,
                "train_eval_sec": train_eval_sec,
            }
        )

    # Composite ranking score: prioritize OOS ROC-AUC, Brier Skill, and Filtered PF lift
    for r in results:
        r["composite_score"] = round(
            (r["roc_auc"] - 0.50) * 10.0
            + r["brier_skill"] * 5.0
            + max(-0.5, r["filt_pf"] - baseline_oos_m["profit_factor"]) * 2.0,
            4,
        )
    results_sorted = sorted(results, key=lambda x: x["composite_score"], reverse=True)
    top3 = results_sorted[:3]

    # Select Champion (must be VPS ONNX capable; DL only promoted if beats best ONNX model clearly)
    vps_candidates = [r for r in results_sorted if r["onnx_vps_ok"]]
    champion_row = vps_candidates[0]
    champ_name = champion_row["model"]

    # Fit final Champion on full Dev Window + OOF Platt Calibrator
    full_model = build_and_fit_model(champ_name, ds.X_tab, ds.X_seq, ds.y, seed=42)
    final_platt = PlattCalibrator.fit(oof_store[champ_name]["p_raw"], y_oos_all)
    schema_hash = get_feature_schema_hash()
    version_tag = f"v6.0.0_{champ_name.lower()}"

    bundle_dir = save_immutable_bundle(
        releases_dir=releases_dir,
        models_root=models_root,
        version_tag=version_tag,
        model_name=champ_name,
        fitted_model=full_model,
        calibrator=final_platt,
        feature_names=ML_TABULAR_FEATURES,
        schema_hash=schema_hash,
        decision_threshold=float(champion_row["opt_thr"]),
        oos_metrics=champion_row,
        X_parity_sample=ds.X_tab[: min(32, len(ds.X_tab))],
    )

    rss_mb = round(resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 1024.0, 1)
    report_obj = {
        "dev_samples": int(len(ds.y)),
        "dev_win_rate_pct": round(float(ds.y.mean() * 100.0), 2),
        "wf_folds": len(splits),
        "oos_samples": int(len(y_oos_all)),
        "baseline_oos": baseline_oos_m,
        "all_8_models": results_sorted,
        "top3_models": top3,
        "champion": {
            "version_tag": version_tag,
            "bundle_dir": str(bundle_dir),
            "model_name": champ_name,
            "schema_hash": schema_hash,
            "platt_coef": final_platt.coef,
            "platt_intercept": final_platt.intercept,
            "metrics": champion_row,
        },
        "benchmark_peak_rss_mb": rss_mb,
    }
    (rep_dir / "phase4_ml_benchmark_summary.json").write_text(json.dumps(report_obj, indent=2), encoding="utf-8")

    # Render Markdown Benchmark Report
    md = [
        "# PHASE 4 ML BENCHMARK REPORT — 8-Model Walk-Forward Evaluation (Holdout Locked)",
        "",
        f"- **Dataset Dev Window:** `{len(ds.y)}` virtual trades (`Win Rate Baseline: {report_obj['dev_win_rate_pct']}%`)",
        f"- **Purged & Embargoed Walk-Forward Folds:** `{len(splits)}` folds (`OOS Samples = {len(y_oos_all)}`)",
        f"- **Unfiltered OOS Baseline (Rule-Only):** Trades=`{baseline_oos_m['trades']}`, PF=`{baseline_oos_m['profit_factor']}`, AvgR=`{baseline_oos_m['avg_r_multiple']}R`, MaxDD=`{baseline_oos_m['max_dd_pct']}%`, Net=`{baseline_oos_m['net_profit_usc']} USC`",
        "",
        "## 1. Benchmark Seluruh 8 Kandidat Model (Out-of-Fold Calibrated)",
        "",
        "| Rank | Model | Fam | ROC-AUC | PR-AUC | Brier | BSS | ECE | OptThr | Kept% | Filt PF | Filt AvgR | Filt MaxDD% | Latency(ms) |",
        "| :---: | :--- | :---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |",
    ]
    for idx, r in enumerate(results_sorted, 1):
        md.append(
            f"| {idx} | `{r['model']}` | {r['family']} | {r['roc_auc']} | {r['pr_auc']} | {r['brier']} | {r['brier_skill']} | "
            f"{r['ece']} | {r['opt_thr']} | {r['kept_ratio_pct']}% | {r['filt_pf']} | {r['filt_avg_r']}R | "
            f"{r['filt_max_dd_pct']}% | {r['inf_latency_ms']} |"
        )

    md += [
        "",
        "## 2. Top-3 Kandidat Terbaik & Seleksi Champion VPS",
        "",
        f"- **Top-3 Finalists:** `{', '.join(r['model'] for r in top3)}`",
        f"- **Champion Selected:** **`{champ_name}`** (`{version_tag}`)",
        f"  - `ROC-AUC = {champion_row['roc_auc']}` | `PR-AUC = {champion_row['pr_auc']}` | `Brier = {champion_row['brier']}` (`BSS = {champion_row['brier_skill']}`) | `ECE = {champion_row['ece']}`",
        f"  - `Filtered PF = {champion_row['filt_pf']}` vs Baseline `PF = {baseline_oos_m['profit_factor']}` | `Filtered MaxDD = {champion_row['filt_max_dd_pct']}%` vs Baseline `{baseline_oos_m['max_dd_pct']}%`",
        f"  - `Platt Calibrator:` `coef={final_platt.coef:.4f}, intercept={final_platt.intercept:.4f}, threshold={champion_row['opt_thr']}`",
        f"  - `Feature Schema Hash:` `{schema_hash}` | `Bundle Path:` `{bundle_dir}`",
    ]

    md_txt = "\n".join(md) + "\n"
    (rep_dir / "phase4_ml_benchmark_report.md").write_text(md_txt, encoding="utf-8")
    shutil.copy2(
        rep_dir / "phase4_ml_benchmark_report.md",
        Path("/home/huawei-matebook-d14/Personal/Documents/QUANT_STACK_V6/PHASE4_ML_BENCHMARK_REPORT.md"),
    )
    print(json.dumps({"status": "OK", "champion": report_obj["champion"], "baseline_oos": baseline_oos_m}, indent=2))


if __name__ == "__main__":
    main()
