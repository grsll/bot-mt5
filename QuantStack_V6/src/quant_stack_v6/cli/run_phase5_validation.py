"""CLI: Phase 5 One-Shot Holdout Evaluation, Stress Tests, Parameter Stability & Monte Carlo."""

from __future__ import annotations

import copy
import json
import shutil
from pathlib import Path
from typing import Any, Dict, List

import numpy as np
import pandas as pd

from quant_stack_v6.backtest.metrics import breakdown_by_column, compute_trade_metrics
from quant_stack_v6.backtest.replay_engine import run_m1_strategy_replay
from quant_stack_v6.backtest.walk_forward import create_or_load_holdout_split, run_monte_carlo_bootstrap
from quant_stack_v6.config import ROOT_DIR, V6Config, load_config
from quant_stack_v6.data_engine.utc_dst import SESSION_NAMES
from quant_stack_v6.features.feature_pipeline import build_causal_m15_feature_frame
from quant_stack_v6.features.regime import REGIME_NAMES
from quant_stack_v6.ml.calibration import compute_classification_and_calibration_metrics
from quant_stack_v6.sidecar.loader import load_verified_bundle
from quant_stack_v6.strategies.aggregator import aggregate_signals
from quant_stack_v6.strategies.playbooks import generate_playbook_candidates


def _mc_skip_and_jitter(trades_df: pd.DataFrame, n_runs: int = 10000, initial_bal: float = 10000.0) -> Dict[str, Any]:
    """Monte Carlo combining block bootstrap + random 10% trade skip + random slippage jitter."""
    if trades_df.empty or len(trades_df) < 10:
        return {"runs": 0}
    rng = np.random.default_rng(2026)
    pls = trades_df["net_usc"].to_numpy(dtype=np.float64)
    lots = trades_df["lot"].to_numpy(dtype=np.float64)
    n = len(pls)

    max_dds = np.empty(n_runs, dtype=np.float64)
    pfs = np.empty(n_runs, dtype=np.float64)
    finals = np.empty(n_runs, dtype=np.float64)

    for r in range(n_runs):
        # 10% random trade skip + shuffle + extra slippage jitter [0 .. 1.5 pips] * lot * 10 USC/pip
        keep = rng.random(n) >= 0.10
        idx = rng.permutation(np.where(keep)[0])
        if len(idx) == 0:
            idx = np.arange(n)
        jitter_cost = rng.uniform(0.0, 1.5, size=len(idx)) * lots[idx] * 10.0
        sim_pl = pls[idx] - jitter_cost
        bal = initial_bal + np.cumsum(sim_pl)
        hwm = np.maximum.accumulate(np.insert(bal, 0, initial_bal))[1:]
        dd_pct = np.where(hwm > 0, (hwm - bal) / hwm, 0.0) * 100.0
        max_dds[r] = float(dd_pct.max())
        finals[r] = float(bal[-1] - initial_bal)
        gw = float(sim_pl[sim_pl > 0].sum())
        gl = float(np.abs(sim_pl[sim_pl <= 0].sum()))
        pfs[r] = (gw / gl) if gl > 1e-9 else 99.0

    return {
        "runs": n_runs,
        "net_usc_p05": round(float(np.percentile(finals, 5)), 2),
        "net_usc_p50": round(float(np.percentile(finals, 50)), 2),
        "pf_p05": round(float(np.percentile(pfs, 5)), 3),
        "pf_p50": round(float(np.percentile(pfs, 50)), 3),
        "max_dd_pct_p50": round(float(np.percentile(max_dds, 50)), 2),
        "max_dd_pct_p95": round(float(np.percentile(max_dds, 95)), 2),
        "prob_profit_pct": round(float(np.mean(finals > 0.0) * 100.0), 2),
    }


def main() -> None:
    cfg = load_config()
    can_dir = ROOT_DIR / "data" / "canonical"
    ds_dir = ROOT_DIR / "data" / "datasets"
    rep_dir = ROOT_DIR / "reports"
    rep_dir.mkdir(parents=True, exist_ok=True)

    m1 = pd.read_parquet(can_dir / "xauusd_m1_canonical.parquet")
    m15 = pd.read_parquet(can_dir / "xauusd_m15_canonical.parquet")
    h1 = pd.read_parquet(can_dir / "xauusd_h1_canonical.parquet")
    h4 = pd.read_parquet(can_dir / "xauusd_h4_canonical.parquet")

    holdout = create_or_load_holdout_split(
        min_utc=int(m1["bar_open_utc"].min()),
        max_utc=int(m1["bar_close_utc"].max()),
        holdout_days=int(cfg.validation["holdout_days"]),
        lock_path=ds_dir / "holdout_lock.json",
    )

    bundle = load_verified_bundle(ROOT_DIR / "models" / "current")
    init_bal = float(cfg.account["initial_balance_usc"])
    n_trials = int(cfg.validation["dsr_trials_assumed"])

    # 1. Build full causal features across entire 3Y span (zero look-ahead) so warmup is seamless at holdout start
    feat_all = build_causal_m15_feature_frame(
        m15,
        h1,
        h4,
        max_spread_pips=float(cfg.session["max_spread_pips"]),
        max_spread_mult=float(cfg.session["max_spread_median_mult"]),
    )
    raw_cands_all = generate_playbook_candidates(feat_all, min_sl_pips=float(cfg.strategy["min_sl_pips"]))
    agg_sigs_all = aggregate_signals(raw_cands_all)

    # Filter M1/M15 strictly around Holdout (+2 days prior warmup for M15 pointer, signals >= holdout_start_utc)
    m1_hold = m1[m1["bar_open_utc"] >= holdout.holdout_start_utc - 2 * 86400].reset_index(drop=True)
    feat_hold = feat_all[feat_all["bar_close_utc"] >= holdout.holdout_start_utc - 2 * 86400].reset_index(drop=True)
    sigs_hold = [s for s in agg_sigs_all if s.decision_utc >= holdout.holdout_start_utc]

    # A. Holdout Rule-Only vs Full V6 (Rule + ML Champion ONNX)
    t_rule, eq_rule, meta_rule = run_m1_strategy_replay(
        m1_hold, feat_hold, sigs_hold, cfg, ml_bundle=None, eval_start_utc=holdout.holdout_start_utc
    )
    m_rule = compute_trade_metrics(
        t_rule, eq_df=eq_rule, initial_balance_usc=init_bal, n_trials=n_trials,
        start_utc=holdout.holdout_start_utc, end_utc=holdout.holdout_end_utc
    )

    t_v6, eq_v6, meta_v6 = run_m1_strategy_replay(
        m1_hold, feat_hold, sigs_hold, cfg, ml_bundle=bundle, eval_start_utc=holdout.holdout_start_utc
    )
    m_v6 = compute_trade_metrics(
        t_v6, eq_df=eq_v6, initial_balance_usc=init_bal, n_trials=n_trials,
        start_utc=holdout.holdout_start_utc, end_utc=holdout.holdout_end_utc
    )

    # ML calibration check on Holdout Rule-Only trades vs V6
    hold_ml_cal = {}
    if not t_rule.empty:
        # Score all Holdout rule signals via Champion bundle
        from quant_stack_v6.backtest.replay_engine import _eval_ml_bundle
        probs_r = []
        sig_map = {s.decision_utc: s for s in sigs_hold}
        for _, tr in t_rule.iterrows():
            # Match signal by closest entry_utc
            s_match = sig_map.get(int(tr["entry_utc"]))
            if s_match is None:
                probs_r.append(0.5)
            else:
                _, pc = _eval_ml_bundle(bundle, tr.to_dict(), s_match)
                probs_r.append(pc)
        y_h = ((t_rule["exit_reason"] == "TP") | (t_rule["net_r"] >= 0.30)).astype(int).to_numpy()
        hold_ml_cal = compute_classification_and_calibration_metrics(y_h, np.asarray(probs_r), bundle.decision_threshold)

    # B. Spread Stress Sweep on Holdout (Full V6)
    spread_stress = []
    for mult in (1.0, 1.25, 1.50, 2.00, 2.50):
        t_s, eq_s, _ = run_m1_strategy_replay(
            m1_hold, feat_hold, sigs_hold, cfg, spread_mult=mult, ml_bundle=bundle, eval_start_utc=holdout.holdout_start_utc
        )
        ms = compute_trade_metrics(t_s, eq_df=eq_s, initial_balance_usc=init_bal, n_trials=n_trials,
                                   start_utc=holdout.holdout_start_utc, end_utc=holdout.holdout_end_utc)
        spread_stress.append({"spread_mult": mult, **ms})

    # C. Slippage Stress Sweep on Holdout (Full V6)
    slippage_stress = []
    for slip in (0.5, 1.0, 2.0, 3.0):
        t_s, eq_s, _ = run_m1_strategy_replay(
            m1_hold, feat_hold, sigs_hold, cfg, slippage_override_pips=slip, ml_bundle=bundle, eval_start_utc=holdout.holdout_start_utc
        )
        ms = compute_trade_metrics(t_s, eq_df=eq_s, initial_balance_usc=init_bal, n_trials=n_trials,
                                   start_utc=holdout.holdout_start_utc, end_utc=holdout.holdout_end_utc)
        slippage_stress.append({"slippage_pips": slip, **ms})

    # D. Execution Delay Sweep (0, +1, +2, +3 M1 bars = 0s .. +180s)
    delay_stress = []
    for d_bars in (0, 1, 2, 3):
        t_s, eq_s, _ = run_m1_strategy_replay(
            m1_hold, feat_hold, sigs_hold, cfg, entry_delay_m1_bars=d_bars, ml_bundle=bundle, eval_start_utc=holdout.holdout_start_utc
        )
        ms = compute_trade_metrics(t_s, eq_df=eq_s, initial_balance_usc=init_bal, n_trials=n_trials,
                                   start_utc=holdout.holdout_start_utc, end_utc=holdout.holdout_end_utc)
        delay_stress.append({"delay_m1_bars": d_bars, **ms})

    # E. Parameter Stability Plateau (-20% .. +20%) on DEV WINDOW (avoiding Holdout overfitting)
    m1_dev = m1[m1["bar_close_utc"] <= holdout.dev_end_utc].reset_index(drop=True)
    feat_dev = feat_all[feat_all["bar_close_utc"] <= holdout.dev_end_utc].reset_index(drop=True)
    param_stability = []
    for scale in (0.80, 0.90, 1.00, 1.10, 1.20):
        raw_s = generate_playbook_candidates(feat_dev, min_sl_pips=float(cfg.strategy["min_sl_pips"]) * scale)
        sigs_s = aggregate_signals(raw_s)
        cfg_mod = copy.deepcopy(cfg.raw)
        cfg_mod["strategy"]["trail_atr_mult"] = float(cfg.strategy["trail_atr_mult"]) * scale
        cfg_mod["strategy"]["breakeven_trigger_r"] = float(cfg.strategy["breakeven_trigger_r"]) * scale
        t_p, eq_p, _ = run_m1_strategy_replay(m1_dev, feat_dev, sigs_s, V6Config(cfg_mod), ml_bundle=bundle)
        mp = compute_trade_metrics(t_p, eq_df=eq_p, initial_balance_usc=init_bal, n_trials=n_trials)
        param_stability.append({"scale": scale, **mp})

    # F. 10,000-Run Monte Carlo on Holdout Full V6
    mc_hold_boot = run_monte_carlo_bootstrap(t_v6, n_runs=10000, initial_balance_usc=init_bal)
    mc_hold_skip = _mc_skip_and_jitter(t_v6, n_runs=10000, initial_bal=init_bal)

    # G. Breakdowns on Holdout Full V6
    by_pb = breakdown_by_column(t_v6, "playbook")
    by_sess = {SESSION_NAMES.get(int(k), k): v for k, v in breakdown_by_column(t_v6, "session_id").items()}
    by_reg = {REGIME_NAMES.get(int(k), k): v for k, v in breakdown_by_column(t_v6, "regime_id").items()}

    summary = {
        "holdout_utc": [
            pd.to_datetime(holdout.holdout_start_utc, unit="s", utc=True).isoformat(),
            pd.to_datetime(holdout.holdout_end_utc, unit="s", utc=True).isoformat(),
        ],
        "champion_model": bundle.model_id,
        "holdout_rule_only": {"metrics": m_rule, "meta": meta_rule},
        "holdout_full_v6": {"metrics": m_v6, "meta": meta_v6},
        "holdout_ml_calibration": hold_ml_cal,
        "spread_stress": spread_stress,
        "slippage_stress": slippage_stress,
        "delay_stress": delay_stress,
        "dev_param_stability": param_stability,
        "mc_holdout_bootstrap_10k": mc_hold_boot,
        "mc_holdout_skip_jitter_10k": mc_hold_skip,
        "breakdown_playbook": by_pb,
        "breakdown_session": by_sess,
        "breakdown_regime": by_reg,
    }
    (rep_dir / "phase5_validation_summary.json").write_text(json.dumps(summary, indent=2), encoding="utf-8")

    # Render Markdown report
    lines = [
        "# PHASE 5 VALIDATION REPORT — QUANT-STACK V6.0 (Strict One-Shot 6M Holdout & Stress Suite)",
        "",
        f"- **Holdout Vault Window (6 Bulan Terakhir, 1x Uji):** `{summary['holdout_utc'][0]}` s.d. `{summary['holdout_utc'][1]}`",
        f"- **Model Champion:** `{bundle.model_id}` (`schema_hash = {bundle.feature_schema_hash}`, `threshold = {bundle.decision_threshold}`)",
        "- **Akun Referensi:** Cent `10,000 USC`, `BaseRisk = 0.60%` (`60 USC`), `FAILSAFE_BLOCK_ALL`",
        "",
        "## 1. Perbandingan Holdout 6 Bulan: Rule-Only Baseline vs Full V6 (Rule + ML Champion)",
        "",
        "| Metrik | Holdout Rule-Only | Holdout Full V6 (ML) | Target Gate Phase 5 |",
        "| :--- | ---: | ---: | :--- |",
    ]
    gate_notes = {
        "trades": "Kapasitas aktivitas alami",
        "net_profit_usc": "> 0 USC",
        "net_return_pct": "> 0%",
        "profit_factor": ">= 1.35 (1.0x cost)",
        "avg_r_multiple": ">= +0.15R",
        "max_dd_pct": "<= 12.0%",
        "recovery_factor": ">= 3.0 (3Y) / Positif (6M)",
        "sharpe_ann": ">= 1.20",
        "sortino_ann": ">= 1.60",
        "deflated_sharpe_ratio": ">= 0.90 (multi-tahun)",
        "win_rate_pct": "Konsisten dgn EV+",
        "max_consecutive_losses": "Terukur < HWM halt",
    }
    for k in ("trades", "net_profit_usc", "net_return_pct", "profit_factor", "avg_r_multiple",
              "win_rate_pct", "max_dd_pct", "recovery_factor", "sharpe_ann", "sortino_ann",
              "deflated_sharpe_ratio", "trades_per_active_day", "max_consecutive_losses"):
        lines.append(f"| `{k}` | `{m_rule[k]}` | **`{m_v6[k]}`** | {gate_notes.get(k, '-')} |")

    if hold_ml_cal:
        lines += [
            "",
            f"- **Kalibrasi ML pada Holdout:** `ROC-AUC = {hold_ml_cal['roc_auc']}`, `PR-AUC = {hold_ml_cal['pr_auc']}`, "
            f"`Brier = {hold_ml_cal['brier']}` (`BSS = {hold_ml_cal['brier_skill']}`), `ECE = {hold_ml_cal['ece']}`.",
        ]

    lines += [
        "",
        "## 2. Uji Ketahanan Biaya (Spread, Slippage & Execution Delay pada Holdout Full V6)",
        "",
        "### Spread Stress (`1.0x – 2.5x` Broker Spread)",
        "| Spread Mult | Trades | Net (USC) | Profit Factor | Avg R | Max DD% |",
        "| :---: | ---: | ---: | ---: | ---: | ---: |",
    ]
    for s in spread_stress:
        lines.append(f"| `{s['spread_mult']}x` | {s['trades']} | {s['net_profit_usc']} | {s['profit_factor']} | {s['avg_r_multiple']}R | {s['max_dd_pct']}% |")

    lines += [
        "",
        "### Slippage Stress (`0.5 – 3.0 pips` per entry)",
        "| Slippage (pips) | Trades | Net (USC) | Profit Factor | Avg R | Max DD% |",
        "| :---: | ---: | ---: | ---: | ---: | ---: |",
    ]
    for s in slippage_stress:
        lines.append(f"| `{s['slippage_pips']}p` | {s['trades']} | {s['net_profit_usc']} | {s['profit_factor']} | {s['avg_r_multiple']}R | {s['max_dd_pct']}% |")

    lines += [
        "",
        "### Execution Delay Stress (`0 .. +3` M1 bars = `+0s .. +180s`)",
        "| Delay (M1 Bars) | Trades | Net (USC) | Profit Factor | Avg R | Max DD% |",
        "| :---: | ---: | ---: | ---: | ---: | ---: |",
    ]
    for s in delay_stress:
        lines.append(f"| `+{s['delay_m1_bars']}` | {s['trades']} | {s['net_profit_usc']} | {s['profit_factor']} | {s['avg_r_multiple']}R | {s['max_dd_pct']}% |")

    lines += [
        "",
        "## 3. Parameter Stability Surface (`-20% .. +20%` pada Dev Window)",
        "",
        "| Param Scale | Trades | Net (USC) | Profit Factor | Avg R | Max DD% |",
        "| :---: | ---: | ---: | ---: | ---: | ---: |",
    ]
    for s in param_stability:
        lines.append(f"| `{s['scale']:.2f}x` | {s['trades']} | {s['net_profit_usc']} | {s['profit_factor']} | {s['avg_r_multiple']}R | {s['max_dd_pct']}% |")

    lines += [
        "",
        "## 4. Simulasi Monte Carlo (`10,000` Run pada Holdout Full V6)",
        "",
        f"- **Block-Bootstrap:** P5/P50/P95 Net = `{mc_hold_boot.get('net_usc_p05')}` / `{mc_hold_boot.get('net_usc_p50')}` / `{mc_hold_boot.get('net_usc_p95')} USC`, "
        f"P5/P50 PF = `{mc_hold_boot.get('pf_p05')}` / `{mc_hold_boot.get('pf_p50')}`, P95 MaxDD = `{mc_hold_boot.get('max_dd_pct_p95')}%`, Prob Profit = `{mc_hold_boot.get('prob_profit_pct')}%`.",
        f"- **10% Trade-Skip + Slippage Jitter:** P5/P50 Net = `{mc_hold_skip.get('net_usc_p05')}` / `{mc_hold_skip.get('net_usc_p50')} USC`, "
        f"P5/P50 PF = `{mc_hold_skip.get('pf_p05')}` / `{mc_hold_skip.get('pf_p50')}`, P95 MaxDD = `{mc_hold_skip.get('max_dd_pct_p95')}%`, Prob Profit = `{mc_hold_skip.get('prob_profit_pct')}%`.",
        "",
        "## 5. Atribusi Playbook, Sesi & Rezim pada Holdout Full V6",
        "",
        "| Kategori | Nama | Trades | WR% | Net (USC) | Avg R | PF |",
        "| :--- | :--- | ---: | ---: | ---: | ---: | ---: |",
    ]
    for k, v in by_pb.items():
        lines.append(f"| Playbook | `{k}` | {v['trades']} | {v['win_rate_pct']}% | {v['net_usc']} | {v['avg_r']}R | {v['profit_factor']} |")
    for k, v in by_sess.items():
        lines.append(f"| Session | `{k}` | {v['trades']} | {v['win_rate_pct']}% | {v['net_usc']} | {v['avg_r']}R | {v['profit_factor']} |")
    for k, v in by_reg.items():
        lines.append(f"| Regime | `{k}` | {v['trades']} | {v['win_rate_pct']}% | {v['net_usc']} | {v['avg_r']}R | {v['profit_factor']} |")

    rep_txt = "\n".join(lines) + "\n"
    (rep_dir / "phase5_validation_report.md").write_text(rep_txt, encoding="utf-8")
    shutil.copy2(
        rep_dir / "phase5_validation_report.md",
        Path("/home/huawei-matebook-d14/Personal/Documents/QUANT_STACK_V6/PHASE5_VALIDATION_REPORT.md"),
    )
    print(json.dumps({"status": "OK", "holdout_rule_only": m_rule, "holdout_full_v6": m_v6, "holdout_ml_cal": hold_ml_cal}, indent=2))


if __name__ == "__main__":
    main()
