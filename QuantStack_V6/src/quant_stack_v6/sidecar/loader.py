"""SHA256-verified Immutable Model Bundle Loader for Python HTTP Sidecar."""

from __future__ import annotations

import hashlib
import json
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Dict, List

import numpy as np
import onnxruntime as ort


@dataclass
class LoadedBundle:
    model_id: str
    schema_version: str
    feature_schema_hash: str
    feature_names: List[str]
    platt_coef: float
    platt_intercept: float
    decision_threshold: float
    onnx_session: ort.InferenceSession
    input_name: str
    playbook_thresholds: Dict[str, float] = field(default_factory=dict)
    manifest: Dict[str, Any] = field(default_factory=dict)


def _sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def verify_bundle_checksums(bundle_dir: Path) -> None:
    sums_path = bundle_dir / "SHA256SUMS"
    if not sums_path.exists():
        raise FileNotFoundError(f"Missing SHA256SUMS in {bundle_dir}")
    for line in sums_path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line:
            continue
        expected_hash, fname = line.split(None, 1)
        target = bundle_dir / fname.strip()
        if not target.exists():
            raise FileNotFoundError(f"Missing bundled file {target}")
        actual = _sha256_file(target)
        if actual != expected_hash:
            raise RuntimeError(f"Checksum mismatch for {fname}: expected {expected_hash}, got {actual}")


def load_verified_bundle(bundle_dir: Path) -> LoadedBundle:
    resolved = bundle_dir.resolve()
    verify_bundle_checksums(resolved)

    schema_obj = json.loads((resolved / "feature_schema.json").read_text(encoding="utf-8"))
    platt_obj = json.loads((resolved / "platt_calibrator.json").read_text(encoding="utf-8"))
    manifest_obj = json.loads((resolved / "training_manifest.json").read_text(encoding="utf-8"))

    opts = ort.SessionOptions()
    opts.intra_op_num_threads = 1
    opts.inter_op_num_threads = 1
    sess = ort.InferenceSession(str(resolved / "model.onnx"), sess_options=opts, providers=["CPUExecutionProvider"])
    in_name = sess.get_inputs()[0].name

    pb_thrs_raw = platt_obj.get("playbook_thresholds") or {}
    pb_thrs = {str(k): float(v) for k, v in pb_thrs_raw.items()}

    return LoadedBundle(
        model_id=str(manifest_obj["model_id"]),
        schema_version=str(schema_obj["schema_version"]),
        feature_schema_hash=str(schema_obj["feature_schema_hash"]),
        feature_names=list(schema_obj["features"]),
        platt_coef=float(platt_obj["coef"]),
        platt_intercept=float(platt_obj["intercept"]),
        decision_threshold=float(platt_obj["decision_threshold"]),
        onnx_session=sess,
        input_name=in_name,
        playbook_thresholds=pb_thrs,
        manifest=manifest_obj,
    )


def infer_calibrated_prob(bundle: LoadedBundle, x_vec: np.ndarray) -> tuple[float, float]:
    """Run 1-row ONNX inference + Platt calibration."""
    x_in = np.asarray(x_vec, dtype=np.float32).reshape(1, len(bundle.feature_names))
    outputs = bundle.onnx_session.run(None, {bundle.input_name: x_in})
    probs_out = outputs[1] if len(outputs) > 1 else outputs[0]
    arr = np.asarray(probs_out, dtype=np.float64)
    raw_p = float(arr[0, 1] if arr.ndim == 2 and arr.shape[1] >= 2 else arr.ravel()[0])
    raw_c = float(np.clip(raw_p, 1e-5, 1.0 - 1e-5))
    logit = np.log(raw_c / (1.0 - raw_c))
    lin = float(np.clip(bundle.platt_coef * logit + bundle.platt_intercept, -20.0, 20.0))
    cal_p = float(np.clip(1.0 / (1.0 + np.exp(-lin)), 0.02, 0.98))
    return raw_c, cal_p
