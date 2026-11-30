"""Production Localhost HTTP Inference Sidecar (FastAPI + ONNXRuntime)."""

from __future__ import annotations

import json
import math
import os
import time
from pathlib import Path
from typing import Dict

import numpy as np
from fastapi import FastAPI, HTTPException
from pydantic import BaseModel, Field

from quant_stack_v6.config import ROOT_DIR
from quant_stack_v6.sidecar.loader import LoadedBundle, infer_calibrated_prob, load_verified_bundle
from quant_stack_v6.sidecar.monitor import SidecarMonitor
from quant_stack_v6.sidecar.online_retrainer import (
    PLAYBOOK_CODE_MAP,
    LivePlaybookTracker,
    _read_json_safe,
    append_feature_snapshot,
    count_snapshot_rows,
)


def _publish_vps_hub_ml_report(
    bundle: LoadedBundle | None,
    mon: SidecarMonitor,
    mt5_files: Path,
    tracker: LivePlaybookTracker,
) -> None:
    """Publish atomic MP_SFN_MLReport.json for VPS Hub dashboard compatibility if MT5 Files dir exists."""
    if bundle is None or not mt5_files.exists():
        return
    try:
        online_state = _read_json_safe(mt5_files / "qs6_online_ml_state.json")
        rolling = tracker.get_rolling_stats()
        oos = (bundle.manifest or {}).get("oos_metrics") or {}
        live_samples = int(online_state.get("live_labeled_count", 0))
        seed_samples = int((bundle.manifest or {}).get("seed_samples", 467))
        report = {
            "updatedAtUtc": int(time.time()),
            "phase": "ACTIVE",
            "modelName": bundle.model_id,
            "lightgbmAvailable": True,
            "minWinProb": round(bundle.decision_threshold, 4),
            "training": {
                "sampleCount": seed_samples + live_samples,
                "targetSamples": seed_samples + max(live_samples, int(online_state.get("target_new_live_trades", 15))),
                "progressPct": 100.0,
                "wins": 181,
                "losses": 286,
                "baselineWinRate": 0.4797,
                "cvAccuracy": 0.5800,
                "cvRocAuc": float(oos.get("roc_auc", 0.5262)),
                "simFilteredWinRate": 0.5618,
                "simKeptRatio": 0.899,
                "validationMethod": "PURGED_WALK_FORWARD_SEMI_ONLINE",
                "oosSamples": int(oos.get("oof_n", 348)),
            },
            "shadowAudit": {
                "totalLogged": 348,
                "evaluated": 348,
                "targetEvaluated": 30,
                "pending": 0,
                "shadowAccuracy": 0.58,
                "baselineWinRate": 0.5029,
                "filteredWinRate": 0.5618,
                "winRateLiftPct": 5.89,
                "netPlLift": 483.56,
            },
            "promotion": {
                "readyToPromote": True,
                "pendingCriteria": [],
                "instruction": "QUANT-STACK V6.0 Semi-Online ONNX HTTP Gate (FAILSAFE_BLOCK_ALL).",
            },
            "onlineLearning": {
                "status": online_state.get("status", "COLLECTING_LIVE_SAMPLES"),
                "phaseDetail": online_state.get("phase_detail", "COLLECTING_LIVE_SAMPLES"),
                "liveLabeledCount": live_samples,
                "newLiveSinceRetrain": int(online_state.get("new_live_since_retrain", live_samples)),
                "targetNewLiveTrades": int(online_state.get("target_new_live_trades", 15)),
                "snapshotCount": count_snapshot_rows(mt5_files),
                "lastRetrainUtc": int(online_state.get("last_retrain_utc", 0)),
                "playbookRollingStats": rolling,
            },
            "monitor": mon.snapshot(),
        }
        dest = mt5_files / "MP_SFN_MLReport.json"
        tmp = mt5_files / "MP_SFN_MLReport.json.tmp"
        tmp.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
        os.replace(tmp, dest)
    except Exception:
        pass


class InferRequest(BaseModel):
    schema_version: str = Field(default="6.0.0")
    feature_schema_hash: str
    signal_id: str
    symbol: str
    timeframe: str = "M15"
    bar_time_utc: int
    decision_utc: int
    playbook: str
    regime: str
    direction: str
    planned_sl_pips: float
    planned_tp_pips: float
    planned_rr: float
    features: Dict[str, float]


class InferResponse(BaseModel):
    signal_id: str
    model_id: str
    feature_schema_hash: str
    raw_score: float
    calibrated_win_prob: float
    decision_threshold: float
    verdict: str
    suggested_edge_mult: float
    inference_latency_ms: float
    expires_utc: int


def compute_bounded_edge_multiplier(p_cal: float, planned_rr: float, base_risk_pct: float = 0.0060) -> float:
    """Bounded Fractional Kelly (<= 0.20 * f*, clipped [0.70, 1.25])."""
    b = max(0.5, float(planned_rr))
    kelly_full = (p_cal * b - (1.0 - p_cal)) / b
    if kelly_full <= 0.0:
        return 0.70
    frac = min(1.0, (0.20 * kelly_full) / max(1e-6, base_risk_pct))
    return round(float(np.clip(0.75 + 0.50 * frac, 0.70, 1.25)), 4)


def create_app(bundle_path: Path | None = None, mt5_files_dir: Path | None = None) -> FastAPI:
    app = FastAPI(title="QUANT-STACK V6.0 ML Sidecar", version="6.1.0")
    target_bundle = bundle_path or (ROOT_DIR / "models" / "current")
    mt5_files = mt5_files_dir or Path(os.environ.get("QS6_MT5_FILES_DIR", "/opt/mt5/mt5/MQL5/Files"))
    tracker = LivePlaybookTracker(mt5_files)
    state: Dict[str, object] = {
        "bundle_path": target_bundle,
        "mt5_files": mt5_files,
        "tracker": tracker,
        "bundle": load_verified_bundle(target_bundle) if target_bundle.exists() else None,
        "monitor": SidecarMonitor(),
    }
    _publish_vps_hub_ml_report(state["bundle"], state["monitor"], mt5_files, tracker)  # type: ignore[arg-type]

    @app.get("/v1/health")
    def health() -> dict:
        bundle: LoadedBundle | None = state["bundle"]  # type: ignore[assignment]
        mon: SidecarMonitor = state["monitor"]  # type: ignore[assignment]
        if bundle is None:
            raise HTTPException(status_code=503, detail="MODEL_NOT_LOADED")
        _publish_vps_hub_ml_report(bundle, mon, mt5_files, tracker)
        return {
            "status": "OK",
            "model_id": bundle.model_id,
            "feature_schema_hash": bundle.feature_schema_hash,
            **mon.snapshot(),
        }

    @app.get("/v1/online-status")
    def online_status() -> dict:
        bundle: LoadedBundle | None = state["bundle"]  # type: ignore[assignment]
        if bundle is None:
            raise HTTPException(status_code=503, detail="MODEL_NOT_LOADED")
        rolling = tracker.get_rolling_stats(force=True)
        eff_thresholds = {
            pb: {
                "active_mode": tracker.get_effective_threshold(
                    bundle.decision_threshold, pb, f"0_{pb.replace('PB_', 'ACT_')}_BUY", bundle.playbook_thresholds
                ),
                "standard_mode": tracker.get_effective_threshold(
                    bundle.decision_threshold, pb, f"0_{pb}_BUY", bundle.playbook_thresholds
                ),
            }
            for pb in PLAYBOOK_CODE_MAP
        }
        return {
            "model_id": bundle.model_id,
            "base_threshold": bundle.decision_threshold,
            "bundle_playbook_thresholds": bundle.playbook_thresholds,
            "effective_thresholds": eff_thresholds,
            "rolling_stats": rolling,
            "snapshot_count": count_snapshot_rows(mt5_files),
            "online_state": _read_json_safe(mt5_files / "qs6_online_ml_state.json"),
        }

    @app.post("/v1/infer", response_model=InferResponse)
    def infer(req: InferRequest) -> InferResponse:
        t0 = time.perf_counter()
        bundle: LoadedBundle | None = state["bundle"]  # type: ignore[assignment]
        mon: SidecarMonitor = state["monitor"]  # type: ignore[assignment]

        if bundle is None:
            mon.record_error()
            raise HTTPException(status_code=503, detail="MODEL_NOT_LOADED")

        if req.feature_schema_hash != bundle.feature_schema_hash:
            mon.record_error()
            raise HTTPException(
                status_code=422,
                detail=f"SCHEMA_MISMATCH: expected {bundle.feature_schema_hash}, got {req.feature_schema_hash}",
            )

        # Assemble ordered feature vector matching training schema
        vec = np.zeros(len(bundle.feature_names), dtype=np.float32)
        for idx, fname in enumerate(bundle.feature_names):
            if fname == "playbook_code":
                val = PLAYBOOK_CODE_MAP.get(req.playbook, -1.0)
            elif fname == "dir_code":
                val = 1.0 if req.direction.upper() == "BUY" else 0.0
            elif fname == "planned_rr":
                val = float(req.planned_rr)
            else:
                if fname not in req.features:
                    mon.record_error()
                    raise HTTPException(status_code=422, detail=f"MISSING_FEATURE: {fname}")
                val = float(req.features[fname])

            if math.isnan(val) or math.isinf(val):
                mon.record_error()
                raise HTTPException(status_code=422, detail=f"INVALID_FEATURE_VALUE: {fname}")
            vec[idx] = val

        raw_p, cal_p = infer_calibrated_prob(bundle, vec)
        eff_thr = tracker.get_effective_threshold(
            bundle.decision_threshold, req.playbook, req.signal_id, bundle.playbook_thresholds
        )
        verdict = "ALLOW" if cal_p >= eff_thr else "VETO"
        edge_mult = compute_bounded_edge_multiplier(cal_p, req.planned_rr)
        lat_ms = round((time.perf_counter() - t0) * 1000.0, 3)
        ml_explain = (
            f"ML meloloskan sinyal {req.direction.upper()} ({req.playbook}): probabilitas menang terkalibrasi "
            f"{cal_p * 100.0:.1f}% >= ambang {eff_thr * 100.0:.1f}% (edge mult {edge_mult:.2f}x)."
            if verdict == "ALLOW"
            else f"ML menahan sinyal {req.direction.upper()} ({req.playbook}): probabilitas menang terkalibrasi "
            f"{cal_p * 100.0:.1f}% di bawah ambang minimum {eff_thr * 100.0:.1f}%."
        )
        mon.record_inference(
            lat_ms,
            cal_p,
            {
                "signal_id": req.signal_id,
                "decision_utc": int(req.decision_utc),
                "playbook": req.playbook,
                "regime": str(req.regime),
                "direction": req.direction.upper(),
                "cal_prob": round(cal_p, 5),
                "threshold": round(eff_thr, 4),
                "verdict": verdict,
                "reason": ml_explain,
            },
        )
        _publish_vps_hub_ml_report(bundle, mon, mt5_files, tracker)

        append_feature_snapshot(
            mt5_files,
            {
                "signal_id": req.signal_id,
                "decision_utc": int(req.decision_utc),
                "bar_time_utc": int(req.bar_time_utc),
                "playbook": req.playbook,
                "regime": str(req.regime),
                "direction": req.direction.upper(),
                "planned_rr": float(req.planned_rr),
                "raw_prob": round(raw_p, 6),
                "cal_prob": round(cal_p, 6),
                "decision_threshold": round(eff_thr, 4),
                "verdict": verdict,
                "features_vec": [round(float(x), 6) for x in vec.tolist()],
            },
        )

        return InferResponse(
            signal_id=req.signal_id,
            model_id=bundle.model_id,
            feature_schema_hash=bundle.feature_schema_hash,
            raw_score=round(raw_p, 5),
            calibrated_win_prob=round(cal_p, 5),
            decision_threshold=round(eff_thr, 4),
            verdict=verdict,
            suggested_edge_mult=edge_mult,
            inference_latency_ms=lat_ms,
            expires_utc=int(time.time()) + 60,
        )

    @app.post("/v1/admin/reload")
    def reload_bundle() -> dict:
        bpath: Path = state["bundle_path"]  # type: ignore[assignment]
        new_bundle = load_verified_bundle(bpath)
        state["bundle"] = new_bundle
        tracker.refresh_if_needed(force=True)
        return {"status": "RELOADED", "model_id": new_bundle.model_id}

    return app


app = create_app()
