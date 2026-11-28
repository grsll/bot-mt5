"""Tests for Semi-Online ML Rolling Retrainer, Snapshot Logger, and Adaptive Playbook Threshold Gate."""

from __future__ import annotations

import json
from pathlib import Path
import shutil

import numpy as np
from fastapi.testclient import TestClient

from quant_stack_v6.config import ROOT_DIR
from quant_stack_v6.features.feature_pipeline import CANONICAL_FEATURE_COLUMNS, get_feature_schema_hash
from quant_stack_v6.sidecar.loader import load_verified_bundle
from quant_stack_v6.sidecar.online_retrainer import (
    LivePlaybookTracker,
    correlate_closed_trades,
    run_rolling_retrain,
    sync_labeled_live_dataset,
)
from quant_stack_v6.sidecar.server import create_app


def _write_mock_mt5_files(mt5_dir: Path, n_live: int = 8) -> None:
    mt5_dir.mkdir(parents=True, exist_ok=True)
    audit_lines = [
        "decision_utc;signal_id;playbook;regime;direction;sl_pips;tp_pips;ml_ok;ml_model;ml_prob;ml_verdict;risk_verdict;lot;risk_money"
    ]
    journal_lines = [
        "close_utc;position_id;symbol;lot;net_pl;init_risk;r_multiple;comment"
    ]
    snap_lines = []
    base_t = 1795750000
    for i in range(n_live):
        t0 = base_t + i * 1800
        if i < 5:
            pb = "PB_B_TREND_PULLBACK"
            sig_id = f"{t0}_ACT_B_BUY"
            pl = -8.50
            rm = -1.0
        else:
            pb = "PB_A_SESSION_BREAKOUT"
            sig_id = f"{t0}_ACT_A_BUY"
            pl = 13.60
            rm = 1.6
        risk = round(8.0 + i * 0.13, 4)
        audit_lines.append(
            f"{t0};{sig_id};{pb};1;BUY;40.0;64.0;1;v6.0.0;0.48000;ALLOW;EXECUTED;0.01;{risk:.4f}"
        )
        journal_lines.append(
            f"{t0 + 600};{2031800000 + i};XAUUSD.vx;0.01;{pl:.4f};{risk:.4f};{rm:.4f};[sl]"
        )
        rng = np.random.default_rng(100 + i)
        fvec = rng.normal(0.0, 0.5, size=31).tolist()
        fvec[28] = 1.0 if pb == "PB_B_TREND_PULLBACK" else 0.0
        fvec[29] = 1.0
        fvec[30] = 1.6
        snap_lines.append(
            json.dumps(
                {
                    "signal_id": sig_id,
                    "decision_utc": t0,
                    "bar_time_utc": t0 - 300,
                    "playbook": pb,
                    "regime": "1",
                    "direction": "BUY",
                    "planned_rr": 1.6,
                    "features_vec": [round(float(x), 6) for x in fvec],
                }
            )
        )

    (mt5_dir / "qs6_signal_audit.csv").write_text("\n".join(audit_lines) + "\n", encoding="utf-8")
    (mt5_dir / "qs6_trade_journal.csv").write_text("\n".join(journal_lines) + "\n", encoding="utf-8")
    (mt5_dir / "qs6_feature_snapshots.jsonl").write_text("\n".join(snap_lines) + "\n", encoding="utf-8")


def test_adaptive_threshold_tightens_losing_playbook_and_logs_snapshot(tmp_path: Path):
    mt5_dir = tmp_path / "mt5_files"
    _write_mock_mt5_files(mt5_dir, n_live=8)

    tracker = LivePlaybookTracker(mt5_dir, ttl_sec=0.0)
    thr_b = tracker.get_effective_threshold(0.35, "PB_B_TREND_PULLBACK", "1795800000_ACT_B_BUY")
    thr_a = tracker.get_effective_threshold(0.35, "PB_A_SESSION_BREAKOUT", "1795800000_ACT_A_BUY")
    assert thr_b >= 0.50, f"Expected tightened threshold for 0W/5L PB_B, got {thr_b}"
    assert thr_a <= 0.42, f"Expected base/relaxed Active threshold for 3W PB_A, got {thr_a}"

    app = create_app(ROOT_DIR / "models" / "current", mt5_files_dir=mt5_dir)
    client = TestClient(app)
    feats = {c: 0.1 for c in CANONICAL_FEATURE_COLUMNS}
    payload = {
        "schema_version": "6.0.0",
        "feature_schema_hash": get_feature_schema_hash(),
        "signal_id": "1795900000_ACT_B_BUY",
        "symbol": "XAUUSD.vx",
        "timeframe": "M15",
        "bar_time_utc": 1795899700,
        "decision_utc": 1795900000,
        "playbook": "PB_B_TREND_PULLBACK",
        "regime": "1",
        "direction": "BUY",
        "planned_sl_pips": 40.0,
        "planned_tp_pips": 64.0,
        "planned_rr": 1.6,
        "features": feats,
    }
    resp = client.post("/v1/infer", json=payload)
    assert resp.status_code == 200
    body = resp.json()
    assert body["decision_threshold"] == thr_b
    assert body["verdict"] == "VETO"

    snaps = (mt5_dir / "qs6_feature_snapshots.jsonl").read_text(encoding="utf-8").splitlines()
    assert any("1795900000_ACT_B_BUY" in s for s in snaps)

    r_status = client.get("/v1/online-status")
    assert r_status.status_code == 200
    assert r_status.json()["rolling_stats"]["PB_B_TREND_PULLBACK"]["losses"] == 5


def test_rolling_retrain_joins_live_trains_onnx_and_reloads(tmp_path: Path):
    mt5_dir = tmp_path / "mt5_files"
    (mt5_dir / "QuantStackV6").mkdir(parents=True, exist_ok=True)
    _write_mock_mt5_files(mt5_dir, n_live=10)

    models_root = tmp_path / "models"
    rel_dir = models_root / "releases" / "v6.0.0_l2_logisticregression"
    shutil.copytree(ROOT_DIR / "models" / "releases" / "v6.0.0_l2_logisticregression", rel_dir)
    (models_root / "current").symlink_to(rel_dir)

    live_store = tmp_path / "live" / "qs6_labeled_live_trades.jsonl"
    trades = correlate_closed_trades(mt5_dir)
    assert len(trades) == 10
    rows = sync_labeled_live_dataset(mt5_dir, live_store)
    assert len(rows) == 10

    res = run_rolling_retrain(
        seed_npz_path=ROOT_DIR / "data" / "datasets" / "v6_seed_dataset.npz",
        mt5_files_dir=mt5_dir,
        live_store_path=live_store,
        models_root=models_root,
        min_new_live_trades=15,
        force=False,
    )
    assert res["status"] == "SKIPPED_INSUFFICIENT_NEW_TRADES"
    assert res["live_labeled_count"] == 10

    res2 = run_rolling_retrain(
        seed_npz_path=ROOT_DIR / "data" / "datasets" / "v6_seed_dataset.npz",
        mt5_files_dir=mt5_dir,
        live_store_path=live_store,
        models_root=models_root,
        min_new_live_trades=15,
        force=True,
        force_promote=True,
    )
    assert res2["status"] == "PROMOTED"
    reloaded = load_verified_bundle(models_root / "current")
    assert reloaded.model_id == res2["active_model_id"]
    assert (mt5_dir / "QuantStackV6" / "model.onnx").exists()

    app = create_app(models_root / "current", mt5_files_dir=mt5_dir)
    client = TestClient(app)
    assert client.post("/v1/admin/reload").status_code == 200
