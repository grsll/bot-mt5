"""Immutable Versioned Model Bundle Exporter with ONNX Parity & SHA256SUMS."""

from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
from typing import Any, Dict, List

import numpy as np
import onnxruntime as ort
from skl2onnx import convert_sklearn
from skl2onnx.common.data_types import FloatTensorType
import onnxmltools
from onnxmltools.convert.common.data_types import FloatTensorType as OnnxMlFloatTensor

from quant_stack_v6.ml.calibration import PlattCalibrator
from quant_stack_v6.ml.models import predict_model_proba


def _sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def export_model_to_onnx(
    model_name: str,
    fitted_model: Any,
    n_features: int,
    out_onnx_path: Path,
) -> None:
    """Export tabular Champion (LightGBM/XGBoost/CatBoost/RF/LR) to ONNX float32."""
    if model_name == "LightGBM":
        onnx_model = onnxmltools.convert_lightgbm(
            fitted_model,
            initial_types=[("input", OnnxMlFloatTensor([None, n_features]))],
            zipmap=False,
        )
        onnxmltools.utils.save_model(onnx_model, str(out_onnx_path))
    elif model_name == "XGBoost":
        onnx_model = onnxmltools.convert_xgboost(
            fitted_model,
            initial_types=[("input", OnnxMlFloatTensor([None, n_features]))],
        )
        onnxmltools.utils.save_model(onnx_model, str(out_onnx_path))
    elif model_name == "CatBoost":
        fitted_model.save_model(str(out_onnx_path), format="onnx")
    elif model_name in ("RandomForest", "L2_LogisticRegression"):
        onnx_model = convert_sklearn(
            fitted_model,
            initial_types=[("input", FloatTensorType([None, n_features]))],
            options={id(fitted_model): {"zipmap": False}},
        )
        with open(out_onnx_path, "wb") as f:
            f.write(onnx_model.SerializeToString())
    else:
        raise ValueError(f"ONNX export not supported for {model_name}")


def verify_onnx_parity(
    model_name: str,
    fitted_model: Any,
    onnx_path: Path,
    X_sample: np.ndarray,
    tol: float = 1e-4,
) -> float:
    """Verify ONNXRuntime probability output matches Python native model within tolerance."""
    py_probs = predict_model_proba(model_name, fitted_model, X_sample, np.zeros((len(X_sample), 1, 1)))
    sess_opts = ort.SessionOptions()
    sess_opts.intra_op_num_threads = 1
    sess = ort.InferenceSession(str(onnx_path), sess_options=sess_opts, providers=["CPUExecutionProvider"])
    in_name = sess.get_inputs()[0].name
    outputs = sess.run(None, {in_name: X_sample.astype(np.float32)})
    # outputs[1] is typically (N, 2) probability matrix when zipmap=False
    probs_out = outputs[1] if len(outputs) > 1 else outputs[0]
    probs_arr = np.asarray(probs_out, dtype=np.float64)
    onnx_probs = probs_arr[:, 1] if probs_arr.ndim == 2 and probs_arr.shape[1] >= 2 else probs_arr.ravel()
    max_diff = float(np.max(np.abs(py_probs - onnx_probs)))
    if max_diff > tol:
        raise RuntimeError(f"ONNX parity failed for {model_name}: max_diff={max_diff} > {tol}")
    return round(max_diff, 7)


def save_immutable_bundle(
    releases_dir: Path,
    models_root: Path,
    version_tag: str,
    model_name: str,
    fitted_model: Any,
    calibrator: PlattCalibrator,
    feature_names: List[str],
    schema_hash: str,
    decision_threshold: float,
    oos_metrics: Dict[str, Any],
    X_parity_sample: np.ndarray,
) -> Path:
    """Create immutable versioned model bundle, verify ONNX parity & write SHA256SUMS."""
    bundle_dir = releases_dir / version_tag
    bundle_dir.mkdir(parents=True, exist_ok=True)

    onnx_path = bundle_dir / "model.onnx"
    export_model_to_onnx(model_name, fitted_model, len(feature_names), onnx_path)
    parity_diff = verify_onnx_parity(model_name, fitted_model, onnx_path, X_parity_sample)

    (bundle_dir / "platt_calibrator.json").write_text(
        json.dumps(
            {
                "coef": calibrator.coef,
                "intercept": calibrator.intercept,
                "decision_threshold": float(decision_threshold),
            },
            indent=2,
        ),
        encoding="utf-8",
    )
    (bundle_dir / "feature_schema.json").write_text(
        json.dumps(
            {
                "schema_version": "6.0.0",
                "feature_schema_hash": schema_hash,
                "features": feature_names,
            },
            indent=2,
        ),
        encoding="utf-8",
    )
    (bundle_dir / "training_manifest.json").write_text(
        json.dumps(
            {
                "model_id": version_tag,
                "model_name": model_name,
                "onnx_parity_max_diff": parity_diff,
                "oos_metrics": oos_metrics,
            },
            indent=2,
        ),
        encoding="utf-8",
    )

    sums_lines: List[str] = []
    for fname in ("model.onnx", "platt_calibrator.json", "feature_schema.json", "training_manifest.json"):
        sums_lines.append(f"{_sha256_file(bundle_dir / fname)}  {fname}")
    (bundle_dir / "SHA256SUMS").write_text("\n".join(sums_lines) + "\n", encoding="utf-8")

    # Atomic symlink update for models/current
    tmp_link = models_root / "current.tmp"
    cur_link = models_root / "current"
    if tmp_link.is_symlink() or tmp_link.exists():
        tmp_link.unlink()
    os.symlink(str(bundle_dir), str(tmp_link))
    os.replace(tmp_link, cur_link)
    return bundle_dir
