"""CLI: Phase 3 Deterministic Baseline Strategy Replay & Dev Walk-Forward Audit (Holdout Locked)."""

from __future__ import annotations

import json
import shutil
from pathlib import Path
from typing import Any, Dict

import pandas as pd

from quant_stack_v6.backtest.labels import generate_ml_dataset
from quant_stack_v6.backtest.metrics import breakdown_by_column, compute_trade_metrics
from quant_stack_v6.backtest.replay_engine import run_m1_strategy_replay
from quant_stack_v6.backtest.walk_forward import (
    create_or_load_holdout_split,
    generate_purged_walk_forward_splits,
    run_monte_carlo_bootstrap,
)
from quant_stack_v6.config import ROOT_DIR, load_config
from quant_stack_v6.data_engine.utc_dst import SESSION_NAMES
from quant_stack_v6.features.feature_pipeline import build_causal_m15_feature_frame, get_feature_schema_hash
from quant_stack_v6.features.regime import REGIME_NAMES
from quant_stack_v6.strategies.aggregator import aggregate_signals
from quant_stack_v6.strategies.playbooks import generate_playbook_candidates


def main() -> None:
    cfg = load_config()
    can_dir = ROOT_DIR / "data" / "canonical"
    ds_dir = ROOT_DIR / "data" / "datasets"
    rep_dir = ROOT_DIR / "reports"
    ds_dir.mkdir(parents=True, exist_ok=True)
    rep_dir.mkdir(parents=True, exist_ok=True)

    m1 = pd.read_parquet(can_dir / "xauusd_m1_canonical.parquet")
    m15 = pd.read_parquet(can_dir / "xauusd_m15_canonical.parquet")
    h1 = pd.read_parquet(can_dir / "xauusd_h1_canonical.parquet")
    h4 = pd.read_parquet(can_dir / "xauusd_h4_canonical.parquet")

    # Lock the final 180 days as Phase 5 Holdout Vault
    holdout = create_or_load_holdout_split(
        min_utc=int(m1["bar_open_utc"].min()),
        max_utc=int(m1["bar_close_utc"].max()),
        holdout_days=int(cfg.validation["holdout_days"]),
        lock_path=ds_dir / "holdout_lock.json",
    )

    # STRICTLY filter to Dev Window (< holdout_start_utc) during Phase 3!
    m1_dev = m1[m1["bar_close_utc"] <= holdout.dev_end_utc].reset_index(drop=True)
    m15_dev = m15[m15["bar_close_utc"] <= holdout.dev_end_utc].reset_index(drop=True)
    h1_dev = h1[h1["bar_close_utc"] <= holdout.dev_end_utc].reset_index(drop=True)
    h4_dev = h4[h4["bar_close_utc"] <= holdout.dev_end_utc].reset_index(drop=True)

    feat_dev = build_causal_m15_feature_frame(
        m15_dev,
        h1_dev,
        h4_dev,
        max_spread_pips=float(cfg.session["max_spread_pips"]),
        max_spread_mult=float(cfg.session["max_spread_median_mult"]),
    )
    raw_cands = generate_playbook_candidates(feat_dev, min_sl_pips=float(cfg.strategy["min_sl_pips"]))
    agg_sigs = aggregate_signals(raw_cands)

    # Run combined portfolio replay on Dev Window
    trades_dev, eq_dev, replay_meta = run_m1_strategy_replay(m1_dev, feat_dev, agg_sigs, cfg)
    init_bal = float(cfg.account["initial_balance_usc"])
    overall_metrics = compute_trade_metrics(
        trades_dev,
        eq_df=eq_dev,
        initial_balance_usc=init_bal,
        n_trials=int(cfg.validation["dsr_trials_assumed"]),
        start_utc=int(m1_dev["bar_open_utc"].min()),
        end_utc=int(m1_dev["bar_close_utc"].max()),
    )

    # Standalone per-playbook replay (isolated evaluation)
    pb_isolated: Dict[str, Any] = {}
    for pb in ("PB_A_SESSION_BREAKOUT", "PB_B_TREND_PULLBACK", "PB_C_LIQ_SWEEP_REVERSION"):
        pb_sigs = aggregate_signals(raw_cands, allowed_playbooks=(pb,))
        t_pb, eq_pb, m_pb = run_m1_strategy_replay(m1_dev, feat_dev, pb_sigs, cfg)
        pb_isolated[pb] = {
            "metrics": compute_trade_metrics(
                t_pb,
                eq_df=eq_pb,
                initial_balance_usc=init_bal,
                n_trials=int(cfg.validation["dsr_trials_assumed"]),
                start_utc=int(m1_dev["bar_open_utc"].min()),
                end_utc=int(m1_dev["bar_close_utc"].max()),
            ),
            "meta": m_pb,
        }

    # Generate Triple-Barrier ML Dataset on Dev Window
    ml_df = generate_ml_dataset(trades_dev, out_path=ds_dir / "v6_ml_dataset_dev.parquet")
    trades_dev.to_parquet(ds_dir / "v6_virtual_trades_dev.parquet", index=False, compression="zstd")

    # Purged & Embargoed Walk-Forward splits audit on Dev trades
    wf_folds = []
    if not ml_df.empty:
        splits = generate_purged_walk_forward_splits(
            ml_df["entry_utc"].to_numpy(),
            ml_df["exit_utc"].to_numpy(),
            train_days=365,
            test_days=90,
            purge_embargo_days=int(cfg.validation["wfa_purge_embargo_days"]),
        )
        for idx, (tr_i, va_i) in enumerate(splits):
            va_trades = trades_dev.iloc[va_i]
            m_va = compute_trade_metrics(
                va_trades,
                initial_balance_usc=init_bal,
                n_trials=int(cfg.validation["dsr_trials_assumed"]),
                start_utc=int(va_trades["entry_utc"].min()),
                end_utc=int(va_trades["exit_utc"].max()),
            )
            wf_folds.append({"fold": idx + 1, "train_n": int(len(tr_i)), "test_n": int(len(va_i)), **m_va})

    mc_stats = run_monte_carlo_bootstrap(
        trades_dev,
        n_runs=int(cfg.validation["monte_carlo_runs"]),
        initial_balance_usc=init_bal,
    )

    by_pb = breakdown_by_column(trades_dev, "playbook")
    by_sess_raw = breakdown_by_column(trades_dev, "session_id")
    by_sess = {SESSION_NAMES.get(int(k), k): v for k, v in by_sess_raw.items()}
    by_reg_raw = breakdown_by_column(trades_dev, "regime_id")
    by_reg = {REGIME_NAMES.get(int(k), k): v for k, v in by_reg_raw.items()}
    by_exit = breakdown_by_column(trades_dev, "exit_reason")

    summary = {
        "schema_hash": get_feature_schema_hash(),
        "dev_window_utc": [
            pd.to_datetime(int(m1_dev["bar_open_utc"].min()), unit="s", utc=True).isoformat(),
            pd.to_datetime(int(m1_dev["bar_close_utc"].max()), unit="s", utc=True).isoformat(),
        ],
        "holdout_locked_utc": [
            pd.to_datetime(holdout.holdout_start_utc, unit="s", utc=True).isoformat(),
            pd.to_datetime(holdout.holdout_end_utc, unit="s", utc=True).isoformat(),
        ],
        "replay_meta": replay_meta,
        "combined_metrics": overall_metrics,
        "isolated_playbooks": pb_isolated,
        "breakdown_playbook": by_pb,
        "breakdown_session": by_sess,
        "breakdown_regime": by_reg,
        "breakdown_exit_reason": by_exit,
        "walk_forward_folds": wf_folds,
        "monte_carlo_10k": mc_stats,
        "ml_dataset_rows": int(len(ml_df)),
        "ml_win_label_rate_pct": round(float(ml_df["label_win"].mean() * 100.0), 2) if not ml_df.empty else 0.0,
    }
    (rep_dir / "phase3_baseline_summary.json").write_text(json.dumps(summary, indent=2), encoding="utf-8")

    # Render Markdown report
    lines = [
        "# PHASE 3 BASELINE REPORT — QUANT-STACK V6.0 (Dev Window Only, Holdout Locked)",
        "",
        f"- **Dev Window (UTC):** `{summary['dev_window_utc'][0]}` s.d. `{summary['dev_window_utc'][1]}`",
        f"- **Holdout Vault (Terkunci untuk Phase 5):** `{summary['holdout_locked_utc'][0]}` s.d. `{summary['holdout_locked_utc'][1]}`",
        f"- **Akun Referensi:** Cent (`10,000 USC` = `\\$100 USD`), `BaseRisk = 0.60%` (`60 USC`), `Feature Schema Hash = {summary['schema_hash']}`",
        "",
        "## 1. Performa Portofolio Gabungan (3 Playbook, Rule-Only Baseline)",
        "",
        "| Metrik | Nilai Dev Window |",
        "| :--- | ---: |",
    ]
    for k, v in overall_metrics.items():
        lines.append(f"| `{k}` | `{v}` |")

    lines += [
        "",
        "## 2. Evaluasi Terisolasi per Playbook (Rule-Only)",
        "",
        "| Playbook | Trades | Win Rate | Net (USC) | Profit Factor | Avg R | Max DD% | Sharpe | DSR |",
        "| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |",
    ]
    for pb, obj in pb_isolated.items():
        m = obj["metrics"]
        lines.append(
            f"| `{pb}` | {m['trades']} | {m['win_rate_pct']}% | {m['net_profit_usc']} | {m['profit_factor']} | "
            f"{m['avg_r_multiple']}R | {m['max_dd_pct']}% | {m['sharpe_ann']} | {m['deflated_sharpe_ratio']} |"
        )

    lines += [
        "",
        "## 3. Atribusi per Sesi, Rezim & Exit Reason (Combined)",
        "",
        "### Per Sesi",
        "| Sesi | Trades | WR% | Net (USC) | Avg R | PF |",
        "| :--- | ---: | ---: | ---: | ---: | ---: |",
    ]
    for sname, m in by_sess.items():
        lines.append(f"| `{sname}` | {m['trades']} | {m['win_rate_pct']}% | {m['net_usc']} | {m['avg_r']}R | {m['profit_factor']} |")

    lines += [
        "",
        "### Per Rezim",
        "| Rezim | Trades | WR% | Net (USC) | Avg R | PF |",
        "| :--- | ---: | ---: | ---: | ---: | ---: |",
    ]
    for rname, m in by_reg.items():
        lines.append(f"| `{rname}` | {m['trades']} | {m['win_rate_pct']}% | {m['net_usc']} | {m['avg_r']}R | {m['profit_factor']} |")

    lines += [
        "",
        "### Per Exit Reason",
        "| Exit Reason | Trades | WR% | Net (USC) | Avg R |",
        "| :--- | ---: | ---: | ---: | ---: |",
    ]
    for ename, m in by_exit.items():
        lines.append(f"| `{ename}` | {m['trades']} | {m['win_rate_pct']}% | {m['net_usc']} | {m['avg_r']}R |")

    lines += [
        "",
        "## 4. Purged & Embargoed Walk-Forward Folds (Rule-Only OOS Windows)",
        "",
        "| Fold | Train N | Test N | Net (USC) | PF | WR% | Avg R | Max DD% |",
        "| :---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |",
    ]
    for f_row in wf_folds:
        lines.append(
            f"| {f_row['fold']} | {f_row['train_n']} | {f_row['test_n']} | {f_row['net_profit_usc']} | "
            f"{f_row['profit_factor']} | {f_row['win_rate_pct']}% | {f_row['avg_r_multiple']}R | {f_row['max_dd_pct']}% |"
        )

    lines += [
        "",
        "## 5. Simulasi Monte Carlo Block-Bootstrap (`10,000` Run)",
        "",
        f"- **P5 / P50 / P95 Net Profit (USC):** `{mc_stats.get('net_usc_p05')}` / `{mc_stats.get('net_usc_p50')}` / `{mc_stats.get('net_usc_p95')}`",
        f"- **P5 / P50 Profit Factor:** `{mc_stats.get('pf_p05')}` / `{mc_stats.get('pf_p50')}`",
        f"- **P50 / P95 / P99 Max DD:** `{mc_stats.get('max_dd_pct_p50')}%` / `{mc_stats.get('max_dd_pct_p95')}%` / `{mc_stats.get('max_dd_pct_p99')}%`",
        f"- **Probabilitas Profit:** `{mc_stats.get('prob_profit_pct')}%` | **Probabilitas DD >= 15%:** `{mc_stats.get('prob_dd_gt_15pct')}%`",
        f"- **ML Dataset Tersimpan:** `{summary['ml_dataset_rows']}` baris (`label_win` positive rate = `{summary['ml_win_label_rate_pct']}%`)",
    ]

    rep_text = "\n".join(lines) + "\n"
    (rep_dir / "phase3_baseline_report.md").write_text(rep_text, encoding="utf-8")
    doc_out = Path("/home/huawei-matebook-d14/Personal/Documents/QUANT_STACK_V6/PHASE3_BASELINE_REPORT.md")
    shutil.copy2(rep_dir / "phase3_baseline_report.md", doc_out)
    print(json.dumps({"status": "OK", "overall_metrics": overall_metrics, "isolated_playbooks": {
        k: v["metrics"] for k, v in pb_isolated.items()
    }}, indent=2))


if __name__ == "__main__":
    main()
