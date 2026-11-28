"""Phase 4 verification tests: Schema parity, ONNX bundle checksums, Platt calibration & FastAPI Sidecar."""

from pathlib import Path
import re
import numpy as np
from fastapi.testclient import TestClient

from quant_stack_v6.config import ROOT_DIR
from quant_stack_v6.features.feature_pipeline import CANONICAL_FEATURE_COLUMNS, get_feature_schema_hash
from quant_stack_v6.ml.calibration import PlattCalibrator, expected_calibration_error
from quant_stack_v6.sidecar.server import create_app


def test_mql5_python_schema_hash_parity():
    cfg_mqh = (ROOT_DIR / "mql5" / "Include" / "QuantStackV6" / "Config.mqh").read_text(encoding="utf-8")
    m = re.search(r'#define\s+QS6_FEATURE_SCHEMA_HASH\s+"([0-9a-f]+)"', cfg_mqh)
    assert m is not None, "QS6_FEATURE_SCHEMA_HASH missing in Config.mqh"
    assert m.group(1) == get_feature_schema_hash()


def test_platt_calibration_and_ece():
    rng = np.random.default_rng(7)
    raw = rng.uniform(0.2, 0.8, size=200)
    y = (rng.uniform(0, 1, size=200) < raw).astype(np.int32)
    cal = PlattCalibrator.fit(raw, y)
    p_cal = cal.predict(raw)
    assert np.all((p_cal >= 0.02) & (p_cal <= 0.98))
    ece = expected_calibration_error(y, p_cal)
    assert 0.0 <= ece <= 0.15


def test_sidecar_health_infer_and_fail_closed_validation():
    bundle_dir = ROOT_DIR / "models" / "current"
    assert bundle_dir.exists(), "Champion bundle models/current must exist"
    app = create_app(bundle_dir)
    client = TestClient(app)

    r_health = client.get("/v1/health")
    assert r_health.status_code == 200
    h = r_health.json()
    assert h["status"] == "OK"
    assert h["feature_schema_hash"] == get_feature_schema_hash()

    feats = {c: 0.1 for c in CANONICAL_FEATURE_COLUMNS}
    payload = {
        "schema_version": "6.0.0",
        "feature_schema_hash": get_feature_schema_hash(),
        "signal_id": "test_sig_001",
        "symbol": "XAUUSD.vxc",
        "timeframe": "M15",
        "bar_time_utc": 1795700000,
        "decision_utc": 1795700900,
        "playbook": "PB_B_TREND_PULLBACK",
        "regime": "1",
        "direction": "BUY",
        "planned_sl_pips": 55.0,
        "planned_tp_pips": 104.5,
        "planned_rr": 1.9,
        "features": feats,
    }
    r_inf = client.post("/v1/infer", json=payload)
    assert r_inf.status_code == 200
    resp = r_inf.json()
    assert resp["signal_id"] == "test_sig_001"
    assert resp["verdict"] in ("ALLOW", "VETO")
    assert 0.70 <= resp["suggested_edge_mult"] <= 1.25
    assert resp["inference_latency_ms"] < 25.0

    # Schema mismatch MUST return 422
    bad_schema = dict(payload, feature_schema_hash="deadbeef00000000")
    assert client.post("/v1/infer", json=bad_schema).status_code == 422

    # Missing feature MUST return 422
    bad_feats = dict(feats)
    bad_feats.pop("adx14_h1_norm")
    assert client.post("/v1/infer", json=dict(payload, features=bad_feats)).status_code == 422
