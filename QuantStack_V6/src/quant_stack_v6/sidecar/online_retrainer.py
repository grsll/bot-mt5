"""Semi-Online Rolling Retrainer, Feature Snapshot Logger & Adaptive Playbook Threshold Gate."""

from __future__ import annotations

import csv
import hashlib
import json
import math
import os
import shutil
import time
import urllib.request
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

import numpy as np
import onnx
import onnxruntime as ort

from quant_stack_v6.sidecar.loader import LoadedBundle, infer_calibrated_prob, load_verified_bundle


PLAYBOOK_CODE_MAP: Dict[str, float] = {
    "PB_A_SESSION_BREAKOUT": 0.0,
    "PB_B_TREND_PULLBACK": 1.0,
    "PB_C_LIQ_SWEEP_REVERSION": 2.0,
    "PB_D_MOMENTUM_IMPULSE": 0.0,
    "PB_E_MEAN_REVERSION": 2.0,
}

SCHEMA_VERSION = "6.0.0"
DEFAULT_SCHEMA_HASH = "fd4e414eac82c439"


def _sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def _atomic_write_json(path: Path, payload: Dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")
    os.replace(tmp, path)


def _read_json_safe(path: Path) -> Dict[str, Any]:
    if not path.exists():
        return {}
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        return data if isinstance(data, dict) else {}
    except Exception:
        return {}


def _resolve_playbook_name(raw_playbook: str, signal_id: str) -> str:
    pb = (raw_playbook or "").strip()
    sig = (signal_id or "").upper()
    if "_ACT_D_" in sig and (not pb or pb == "PB_A_SESSION_BREAKOUT"):
        return "PB_D_MOMENTUM_IMPULSE"
    if "_ACT_E_" in sig and not pb:
        return "PB_E_MEAN_REVERSION"
    return pb or "PB_A_SESSION_BREAKOUT"


def append_feature_snapshot(mt5_files_dir: Path, record: Dict[str, Any]) -> bool:
    """Append a live signal's 31 ordered features to qs6_feature_snapshots.jsonl."""
    sig_id = str(record.get("signal_id", ""))
    if not mt5_files_dir.exists() or sig_id.startswith(("test_", "smoke_")):
        return False
    snap_path = mt5_files_dir / "qs6_feature_snapshots.jsonl"
    try:
        line = json.dumps(record, separators=(",", ":")) + "\n"
        with open(snap_path, "a", encoding="utf-8") as f:
            f.write(line)
        return True
    except Exception:
        return False


def count_snapshot_rows(mt5_files_dir: Path) -> int:
    snap_path = mt5_files_dir / "qs6_feature_snapshots.jsonl"
    if not snap_path.exists():
        return 0
    try:
        with open(snap_path, "r", encoding="utf-8") as f:
            return sum(1 for ln in f if ln.strip())
    except Exception:
        return 0


def correlate_closed_trades(mt5_files_dir: Path) -> List[Dict[str, Any]]:
    """Deterministically join qs6_trade_journal.csv deals to executed signals in qs6_signal_audit.csv."""
    audit_path = mt5_files_dir / "qs6_signal_audit.csv"
    journal_path = mt5_files_dir / "qs6_trade_journal.csv"
    if not journal_path.exists():
        return []

    exec_signals: List[Dict[str, Any]] = []
    if audit_path.exists():
        with open(audit_path, "r", encoding="utf-8", errors="replace") as f:
            for r in csv.DictReader(f, delimiter=";"):
                verdict = (r.get("risk_verdict") or "").strip()
                if verdict and verdict != "EXECUTED":
                    continue
                try:
                    d_utc = int(float(r.get("decision_utc") or 0))
                except ValueError:
                    continue
                if d_utc <= 0:
                    continue
                sig_id = (r.get("signal_id") or "").strip()
                exec_signals.append(
                    {
                        "decision_utc": d_utc,
                        "signal_id": sig_id,
                        "playbook": _resolve_playbook_name(r.get("playbook") or "", sig_id),
                        "direction": (r.get("direction") or "").strip().upper(),
                        "lot": float(r.get("lot") or 0.0),
                        "risk_money": float(r.get("risk_money") or 0.0),
                    }
                )
        exec_signals.sort(key=lambda x: x["decision_utc"])

    used_idx = set()
    trades: List[Dict[str, Any]] = []
    with open(journal_path, "r", encoding="utf-8", errors="replace") as f:
        for r in csv.DictReader(f, delimiter=";"):
            try:
                close_utc = int(float(r.get("close_utc") or 0))
                net_pl = float(r.get("net_pl") or 0.0)
                init_risk = float(r.get("init_risk") or 0.0)
                lot = float(r.get("lot") or 0.0)
                r_mult = float(r.get("r_multiple") or (net_pl / init_risk if init_risk > 1e-6 else 0.0))
            except ValueError:
                continue
            if close_utc <= 0:
                continue

            best_idx = -1
            best_score = float("inf")
            for idx, sig in enumerate(exec_signals):
                if idx in used_idx:
                    continue
                dt = close_utc - sig["decision_utc"]
                if dt < 0 or dt > 21600:
                    continue
                risk_diff = abs(sig["risk_money"] - init_risk)
                lot_ok = abs(sig["lot"] - lot) < 0.005 if sig["lot"] > 0 else True
                if risk_diff <= 0.15 and lot_ok:
                    score = risk_diff * 100000.0 + dt
                    if score < best_score:
                        best_score = score
                        best_idx = idx

            if best_idx == -1:
                for idx in range(len(exec_signals) - 1, -1, -1):
                    if idx in used_idx:
                        continue
                    dt = close_utc - exec_signals[idx]["decision_utc"]
                    if 0 <= dt <= 21600:
                        best_idx = idx
                        break

            linked = None
            if best_idx != -1:
                used_idx.add(best_idx)
                linked = exec_signals[best_idx]

            cmt = (r.get("comment") or "").upper()
            if linked is not None:
                playbook = linked["playbook"]
                sig_id = linked["signal_id"]
                direction = linked["direction"]
                entry_utc = linked["decision_utc"]
            else:
                if "PB_B" in cmt or "PULLBACK" in cmt:
                    playbook = "PB_B_TREND_PULLBACK"
                elif "SWEEP" in cmt or "PB_C" in cmt:
                    playbook = "PB_C_LIQ_SWEEP_REVERSION"
                elif "MOMENTUM" in cmt or "PB_D" in cmt:
                    playbook = "PB_D_MOMENTUM_IMPULSE"
                elif "MEAN_REV" in cmt or "PB_E" in cmt:
                    playbook = "PB_E_MEAN_REVERSION"
                else:
                    playbook = "PB_A_SESSION_BREAKOUT"
                sig_id = ""
                direction = "BUY" if "BUY" in cmt else ("SELL" if "SELL" in cmt else "UNKNOWN")
                entry_utc = close_utc

            trades.append(
                {
                    "position_id": str(r.get("position_id") or f"{close_utc}_{len(trades)}"),
                    "signal_id": sig_id,
                    "playbook": playbook,
                    "direction": direction,
                    "entry_utc": entry_utc,
                    "close_utc": close_utc,
                    "net_pl": net_pl,
                    "init_risk": init_risk,
                    "r_multiple": r_mult,
                    "label_win": 1 if net_pl > 0.0 else 0,
                }
            )
    return trades


def sync_labeled_live_dataset(mt5_files_dir: Path, live_store_path: Path) -> List[Dict[str, Any]]:
    """Join closed trades with qs6_feature_snapshots.jsonl and persist deduplicated labeled rows."""
    snaps: Dict[str, Dict[str, Any]] = {}
    snap_path = mt5_files_dir / "qs6_feature_snapshots.jsonl"
    if snap_path.exists():
        for ln in snap_path.read_text(encoding="utf-8", errors="replace").splitlines():
            ln = ln.strip()
            if not ln:
                continue
            try:
                obj = json.loads(ln)
                sid = str(obj.get("signal_id") or "")
                if sid:
                    snaps[sid] = obj
            except Exception:
                continue

    existing_by_pos: Dict[str, Dict[str, Any]] = {}
    seen_sigs = set()
    if live_store_path.exists():
        for ln in live_store_path.read_text(encoding="utf-8", errors="replace").splitlines():
            ln = ln.strip()
            if not ln:
                continue
            try:
                obj = json.loads(ln)
                pid = str(obj.get("position_id") or "")
                sid = str(obj.get("signal_id") or "")
                if pid:
                    existing_by_pos[pid] = obj
                if sid:
                    seen_sigs.add(sid)
            except Exception:
                continue

    changed = False
    for tr in correlate_closed_trades(mt5_files_dir):
        pid = tr["position_id"]
        sid = tr["signal_id"]
        if pid in existing_by_pos or not sid or sid in seen_sigs:
            continue
        snap = snaps.get(sid)
        if not snap or not isinstance(snap.get("features_vec"), list):
            continue
        row = {
            "position_id": pid,
            "signal_id": sid,
            "playbook": tr["playbook"],
            "direction": tr["direction"],
            "entry_utc": int(tr["entry_utc"]),
            "exit_utc": int(tr["close_utc"]),
            "net_pl": float(tr["net_pl"]),
            "net_r": float(tr["r_multiple"]),
            "label_win": int(tr["label_win"]),
            "features_vec": [float(v) for v in snap["features_vec"]],
        }
        existing_by_pos[pid] = row
        seen_sigs.add(sid)
        changed = True

    rows = sorted(existing_by_pos.values(), key=lambda x: int(x.get("entry_utc", 0)))
    if changed:
        live_store_path.parent.mkdir(parents=True, exist_ok=True)
        tmp = live_store_path.with_name(live_store_path.name + ".tmp")
        tmp.write_text(
            "".join(json.dumps(r, separators=(",", ":")) + "\n" for r in rows),
            encoding="utf-8",
        )
        os.replace(tmp, live_store_path)
    return rows


class LivePlaybookTracker:
    """Cached rolling live trade statistics per playbook + adaptive threshold gate."""

    def __init__(self, mt5_files_dir: Path, ttl_sec: float = 30.0, window: int = 15) -> None:
        self.mt5_files_dir = mt5_files_dir
        self.ttl_sec = ttl_sec
        self.window = window
        self._last_refresh = 0.0
        self._rolling_stats: Dict[str, Dict[str, float | int]] = {}
        self._total_closed = 0

    def refresh_if_needed(self, force: bool = False) -> None:
        now = time.time()
        if not force and (now - self._last_refresh) < self.ttl_sec:
            return
        self._last_refresh = now
        trades = correlate_closed_trades(self.mt5_files_dir)
        self._total_closed = len(trades)
        by_pb: Dict[str, List[Dict[str, Any]]] = {}
        for tr in trades:
            by_pb.setdefault(tr["playbook"], []).append(tr)

        stats: Dict[str, Dict[str, float | int]] = {}
        for pb, items in by_pb.items():
            recent = items[-self.window :]
            n = len(recent)
            wins = sum(1 for x in recent if x["label_win"] == 1)
            losses = n - wins
            wr = (wins / n) if n > 0 else 0.0
            avg_r = (sum(float(x["r_multiple"]) for x in recent) / n) if n > 0 else 0.0
            stats[pb] = {
                "trades": n,
                "wins": wins,
                "losses": losses,
                "win_rate": round(wr, 4),
                "avg_r": round(avg_r, 4),
            }
        self._rolling_stats = stats

    def get_rolling_stats(self, force: bool = False) -> Dict[str, Dict[str, float | int]]:
        self.refresh_if_needed(force=force)
        return dict(self._rolling_stats)

    def get_effective_threshold(
        self,
        base_thr: float,
        playbook: str,
        signal_id: str,
        bundle_pb_thresholds: Optional[Dict[str, float]] = None,
    ) -> float:
        self.refresh_if_needed()
        pb_map = bundle_pb_thresholds or {}
        thr = float(pb_map.get(playbook, base_thr))
        if "_ACT_" in (signal_id or ""):
            thr = max(thr, 0.42)

        st = self._rolling_stats.get(playbook)
        if st:
            n = int(st["trades"])
            wr = float(st["win_rate"])
            avg_r = float(st["avg_r"])
            if n >= 5 and (wr < 0.25 or avg_r < -0.50):
                thr += 0.09
            elif n >= 3 and (wr < 0.35 or avg_r < -0.30):
                thr += 0.06
            elif n >= 4 and wr >= 0.60 and avg_r >= 0.25:
                thr -= 0.02

        return round(float(np.clip(thr, 0.38, 0.53)), 4)


def _sigmoid(x: np.ndarray) -> np.ndarray:
    xc = np.clip(x, -30.0, 30.0)
    return 1.0 / (1.0 + np.exp(-xc))


def fit_weighted_l2_logreg(
    X: np.ndarray,
    y: np.ndarray,
    sample_weight: np.ndarray,
    l2_reg: float = 4.0,
    max_iter: int = 25,
    tol: float = 1e-8,
) -> Tuple[np.ndarray, np.ndarray, np.ndarray, float]:
    """Fit weighted StandardScaler + L2 LogisticRegression via damped Newton-IRLS."""
    sw = np.asarray(sample_weight, dtype=np.float64)
    sw = sw / max(1e-9, float(sw.mean()))
    Xf = np.asarray(X, dtype=np.float64)
    yf = np.asarray(y, dtype=np.float64)

    mean = np.average(Xf, weights=sw, axis=0)
    var = np.average((Xf - mean) ** 2, weights=sw, axis=0)
    std = np.maximum(np.sqrt(var), 1e-6)
    Xs = (Xf - mean) / std

    n, d = Xs.shape
    Xa = np.hstack([Xs, np.ones((n, 1), dtype=np.float64)])
    theta = np.zeros(d + 1, dtype=np.float64)
    reg_diag = np.full(d + 1, l2_reg, dtype=np.float64)
    reg_diag[-1] = 0.0  # Do not regularize intercept

    def _loss(th: np.ndarray) -> float:
        p = np.clip(_sigmoid(Xa @ th), 1e-9, 1.0 - 1e-9)
        nll = -np.sum(sw * (yf * np.log(p) + (1.0 - yf) * np.log(1.0 - p)))
        return float(nll + 0.5 * np.sum(reg_diag * (th**2)))

    cur_loss = _loss(theta)
    for _ in range(max_iter):
        p = _sigmoid(Xa @ theta)
        D = np.maximum(sw * p * (1.0 - p), 1e-9)
        grad = Xa.T @ (sw * (p - yf)) + reg_diag * theta
        H = (Xa.T * D) @ Xa + np.diag(reg_diag + 1e-6)
        step = np.linalg.solve(H, grad)
        if np.max(np.abs(step)) < tol:
            break
        alpha = 1.0
        while alpha >= 1e-3:
            cand = theta - alpha * step
            cand_loss = _loss(cand)
            if cand_loss <= cur_loss + 1e-9:
                theta = cand
                cur_loss = cand_loss
                break
            alpha *= 0.5

    return mean, std, theta[:-1], float(theta[-1])


def fit_weighted_platt(p_raw: np.ndarray, y: np.ndarray, sample_weight: np.ndarray) -> Tuple[float, float]:
    """Fit 1D weighted logistic Platt calibration mapping raw prob -> calibrated prob."""
    if len(y) < 30 or len(np.unique(y)) < 2:
        return 1.0, 0.0
    pc = np.clip(np.asarray(p_raw, dtype=np.float64), 1e-5, 1.0 - 1e-5)
    z = np.log(pc / (1.0 - pc)).reshape(-1, 1)
    mean_z, std, w, b = fit_weighted_l2_logreg(z, y, sample_weight, l2_reg=0.1, max_iter=25)
    return float(w[0] / std[0]), float(b - (w[0] * float(mean_z[0]) / std[0]))


def _apply_platt(p_raw: np.ndarray, coef: float, intercept: float) -> np.ndarray:
    pc = np.clip(np.asarray(p_raw, dtype=np.float64), 1e-5, 1.0 - 1e-5)
    z = np.log(pc / (1.0 - pc))
    lin = np.clip(coef * z + intercept, -20.0, 20.0)
    return np.clip(_sigmoid(lin), 0.02, 0.98)


def _weighted_brier(y: np.ndarray, p: np.ndarray, w: np.ndarray) -> float:
    return float(np.average((np.asarray(y, dtype=np.float64) - np.asarray(p, dtype=np.float64)) ** 2, weights=w))


def _roc_auc(y: np.ndarray, p: np.ndarray) -> float:
    yt = np.asarray(y, dtype=np.int32)
    yp = np.asarray(p, dtype=np.float64)
    pos = yp[yt == 1]
    neg = yp[yt == 0]
    if len(pos) == 0 or len(neg) == 0:
        return 0.5
    wins = (pos[:, None] > neg[None, :]).astype(np.float64) + 0.5 * (pos[:, None] == neg[None, :]).astype(np.float64)
    return float(wins.mean())


def _find_weighted_ev_threshold(
    p_cal: np.ndarray,
    net_r: np.ndarray,
    w: np.ndarray,
    min_kept_ratio: float = 0.35,
) -> Tuple[float, float]:
    n = len(p_cal)
    if n == 0:
        return 0.42, 0.0
    best_thr = 0.42
    best_score = -1e9
    for thr in np.linspace(0.38, 0.52, 15):
        mask = p_cal >= thr
        cnt = int(mask.sum())
        if cnt < max(15, int(min_kept_ratio * n)):
            continue
        avg_r = float(np.average(net_r[mask], weights=w[mask]))
        score = avg_r * math.sqrt(cnt / n)
        if score > best_score:
            best_score = score
            best_thr = float(round(float(thr), 3))
    if best_score < -1e8:
        best_score = float(np.average(net_r, weights=w))
    return best_thr, round(best_score, 5)


def export_cloned_onnx(
    template_onnx_path: Path,
    out_onnx_path: Path,
    mean: np.ndarray,
    std: np.ndarray,
    w: np.ndarray,
    b: float,
    X_sample: np.ndarray,
) -> float:
    """Update Scaler + LinearClassifier nodes from template model.onnx and verify ORT parity."""
    m = onnx.load(str(template_onnx_path))
    scaler_node = next(n for n in m.graph.node if n.op_type == "Scaler")
    lc_node = next(n for n in m.graph.node if n.op_type == "LinearClassifier")

    inv_std = (1.0 / np.maximum(std, 1e-6)).astype(np.float32)
    off = mean.astype(np.float32)
    for attr in scaler_node.attribute:
        if attr.name == "offset":
            attr.floats[:] = off.tolist()
        elif attr.name == "scale":
            attr.floats[:] = inv_std.tolist()

    w32 = w.astype(np.float32)
    b32 = float(b)
    for attr in lc_node.attribute:
        if attr.name == "coefficients":
            attr.floats[:] = np.concatenate([-w32, w32]).tolist()
        elif attr.name == "intercepts":
            attr.floats[:] = [-b32, b32]

    out_onnx_path.parent.mkdir(parents=True, exist_ok=True)
    onnx.save(m, str(out_onnx_path))

    xs = X_sample.astype(np.float32)
    py_p = _sigmoid(((xs.astype(np.float64) - mean) / std) @ w + b)
    opts = ort.SessionOptions()
    opts.intra_op_num_threads = 1
    sess = ort.InferenceSession(str(out_onnx_path), sess_options=opts, providers=["CPUExecutionProvider"])
    in_name = sess.get_inputs()[0].name
    ort_p = np.asarray(sess.run(None, {in_name: xs})[1], dtype=np.float64)[:, 1]
    max_diff = float(np.max(np.abs(py_p - ort_p)))
    if max_diff > 1e-4:
        raise RuntimeError(f"ONNX parity check failed: max_diff={max_diff}")
    return round(max_diff, 7)


def _evaluate_incumbent_bundle(bundle: LoadedBundle, X: np.ndarray) -> np.ndarray:
    probs = np.zeros(len(X), dtype=np.float64)
    for i in range(len(X)):
        _, cal_p = infer_calibrated_prob(bundle, X[i])
        probs[i] = cal_p
    return probs


def run_rolling_retrain(
    seed_npz_path: Path,
    mt5_files_dir: Path,
    live_store_path: Path,
    models_root: Path,
    min_new_live_trades: int = 15,
    force: bool = False,
    force_promote: bool = False,
    reload_url: Optional[str] = None,
) -> Dict[str, Any]:
    """Run semi-online rolling retrain with purged WF validation and promotion gate."""
    state_path = mt5_files_dir / "qs6_online_ml_state.json"
    prev_state = _read_json_safe(state_path)
    last_retrain_live_count = int(prev_state.get("last_retrain_live_count", 0))

    live_rows = sync_labeled_live_dataset(mt5_files_dir, live_store_path)
    tracker = LivePlaybookTracker(mt5_files_dir, ttl_sec=0.0)
    rolling_stats = tracker.get_rolling_stats(force=True)
    live_count = len(live_rows)
    new_since = live_count - last_retrain_live_count
    snap_count = count_snapshot_rows(mt5_files_dir)

    cur_dir = (models_root / "current").resolve()
    cur_bundle = load_verified_bundle(cur_dir)

    if not force and new_since < min_new_live_trades:
        state_obj = {
            "updated_at_utc": int(time.time()),
            "status": "SKIPPED_INSUFFICIENT_NEW_TRADES",
            "phase_detail": "COLLECTING_LIVE_SAMPLES",
            "active_model_id": cur_bundle.model_id,
            "last_retrain_utc": int(prev_state.get("last_retrain_utc", 0)),
            "last_retrain_live_count": last_retrain_live_count,
            "live_labeled_count": live_count,
            "new_live_since_retrain": new_since,
            "target_new_live_trades": min_new_live_trades,
            "snapshot_count": snap_count,
            "playbook_rolling_stats": rolling_stats,
        }
        if mt5_files_dir.exists():
            _atomic_write_json(state_path, state_obj)
        return state_obj

    npz = np.load(seed_npz_path, allow_pickle=False)
    X_seed = np.asarray(npz["X_tab"], dtype=np.float32)
    y_seed = np.asarray(npz["y"], dtype=np.int32)
    r_seed = np.asarray(npz["net_r"], dtype=np.float64)
    e_seed = np.asarray(npz["entry_utc"], dtype=np.int64)
    x_seed = np.asarray(npz["exit_utc"], dtype=np.int64)
    feature_names = [str(f) for f in npz["feature_names"].tolist()]
    w_seed = np.linspace(0.85, 1.0, len(X_seed), dtype=np.float64)

    if live_count > 0:
        X_live = np.asarray([r["features_vec"] for r in live_rows], dtype=np.float32)
        y_live = np.asarray([r["label_win"] for r in live_rows], dtype=np.int32)
        r_live = np.asarray([r["net_r"] for r in live_rows], dtype=np.float64)
        e_live = np.asarray([r["entry_utc"] for r in live_rows], dtype=np.int64)
        x_live = np.asarray([r["exit_utc"] for r in live_rows], dtype=np.int64)
        pb_live = [str(r.get("playbook") or "") for r in live_rows]
        w_live = np.full(live_count, 3.0, dtype=np.float64)

        X_all = np.vstack([X_seed, X_live])
        y_all = np.concatenate([y_seed, y_live])
        r_all = np.concatenate([r_seed, r_live])
        e_all = np.concatenate([e_seed, e_live])
        x_all = np.concatenate([x_seed, x_live])
        w_all = np.concatenate([w_seed, w_live])
        pb_all = [""] * len(X_seed) + pb_live
    else:
        X_all, y_all, r_all, e_all, x_all, w_all = X_seed, y_seed, r_seed, e_seed, x_seed, w_seed
        pb_all = [""] * len(X_seed)

    order = np.argsort(e_all, kind="mergesort")
    X_all, y_all, r_all, e_all, x_all, w_all = (
        X_all[order],
        y_all[order],
        r_all[order],
        e_all[order],
        x_all[order],
        w_all[order],
    )
    pb_all = [pb_all[i] for i in order]

    # 5-fold chronological Purged Walk-Forward CV
    n = len(X_all)
    n_splits = 5
    fold_bounds = np.linspace(int(n * 0.25), n, n_splits + 1, dtype=int)
    oof_raw = np.full(n, np.nan, dtype=np.float64)
    for k in range(n_splits):
        vs, ve = int(fold_bounds[k]), int(fold_bounds[k + 1])
        if ve <= vs:
            continue
        val_start_utc = int(e_all[vs])
        tr_idx = np.where((np.arange(n) < vs) & (x_all <= val_start_utc))[0]
        if len(tr_idx) < 40 or len(np.unique(y_all[tr_idx])) < 2:
            continue
        mean_k, std_k, w_k, b_k = fit_weighted_l2_logreg(X_all[tr_idx], y_all[tr_idx], w_all[tr_idx])
        Xs_val = (X_all[vs:ve].astype(np.float64) - mean_k) / std_k
        oof_raw[vs:ve] = _sigmoid(Xs_val @ w_k + b_k)

    oof_mask = ~np.isnan(oof_raw)
    if int(oof_mask.sum()) < 30:
        raise RuntimeError("Insufficient OOF samples for purged walk-forward evaluation")

    platt_coef, platt_inter = fit_weighted_platt(oof_raw[oof_mask], y_all[oof_mask], w_all[oof_mask])
    cand_cal = _apply_platt(oof_raw[oof_mask], platt_coef, platt_inter)
    inc_cal = _evaluate_incumbent_bundle(cur_bundle, X_all[oof_mask])

    w_oof = w_all[oof_mask]
    y_oof = y_all[oof_mask]
    r_oof = r_all[oof_mask]

    cand_brier = _weighted_brier(y_oof, cand_cal, w_oof)
    inc_brier = _weighted_brier(y_oof, inc_cal, w_oof)
    cand_auc = _roc_auc(y_oof, cand_cal)
    inc_auc = _roc_auc(y_oof, inc_cal)

    cand_opt_thr, cand_ev_score = _find_weighted_ev_threshold(cand_cal, r_oof, w_oof)
    _, inc_ev_score = _find_weighted_ev_threshold(inc_cal, r_oof, w_oof)

    pb_thresholds: Dict[str, float] = {}
    pb_oof = np.array([pb_all[i] for i in np.where(oof_mask)[0]])
    for pb_name in PLAYBOOK_CODE_MAP:
        pmask = pb_oof == pb_name
        if int(pmask.sum()) >= 20:
            p_thr, _ = _find_weighted_ev_threshold(cand_cal[pmask], r_oof[pmask], w_oof[pmask], min_kept_ratio=0.30)
            pb_thresholds[pb_name] = p_thr

    promoted = force_promote or (
        cand_brier <= inc_brier + 0.0025 and cand_ev_score >= inc_ev_score - 0.005
    )

    version_tag = f"v6.1.{time.strftime('%Y%m%d_%H%M%S', time.gmtime())}_online_l2lr"
    if promoted:
        mean_f, std_f, w_f, b_f = fit_weighted_l2_logreg(X_all, y_all, w_all)
        releases_dir = models_root / "releases"
        bundle_dir = releases_dir / version_tag
        bundle_dir.mkdir(parents=True, exist_ok=True)
        parity_diff = export_cloned_onnx(
            cur_dir / "model.onnx",
            bundle_dir / "model.onnx",
            mean_f,
            std_f,
            w_f,
            b_f,
            X_all[: min(64, n)],
        )

        _atomic_write_json(
            bundle_dir / "platt_calibrator.json",
            {
                "coef": round(platt_coef, 8),
                "intercept": round(platt_inter, 8),
                "decision_threshold": float(cand_opt_thr),
                "playbook_thresholds": pb_thresholds,
            },
        )
        _atomic_write_json(
            bundle_dir / "feature_schema.json",
            {
                "schema_version": SCHEMA_VERSION,
                "feature_schema_hash": cur_bundle.feature_schema_hash or DEFAULT_SCHEMA_HASH,
                "features": feature_names,
            },
        )
        _atomic_write_json(
            bundle_dir / "training_manifest.json",
            {
                "model_id": version_tag,
                "model_name": "L2_LogisticRegression_Online",
                "onnx_parity_max_diff": parity_diff,
                "seed_samples": int(len(X_seed)),
                "live_samples": int(live_count),
                "oos_metrics": {
                    "oof_n": int(oof_mask.sum()),
                    "roc_auc": round(cand_auc, 4),
                    "brier": round(cand_brier, 5),
                    "opt_thr": float(cand_opt_thr),
                    "ev_score": round(cand_ev_score, 5),
                    "incumbent_brier": round(inc_brier, 5),
                    "incumbent_auc": round(inc_auc, 4),
                    "incumbent_ev_score": round(inc_ev_score, 5),
                },
            },
        )
        sums = [
            f"{_sha256_file(bundle_dir / fn)}  {fn}"
            for fn in ("model.onnx", "platt_calibrator.json", "feature_schema.json", "training_manifest.json")
        ]
        (bundle_dir / "SHA256SUMS").write_text("\n".join(sums) + "\n", encoding="utf-8")

        tmp_link = models_root / "current.tmp"
        cur_link = models_root / "current"
        if tmp_link.is_symlink() or tmp_link.exists():
            tmp_link.unlink()
        os.symlink(f"releases/{version_tag}", str(tmp_link))
        os.replace(tmp_link, cur_link)

        tester_onnx = mt5_files_dir / "QuantStackV6" / "model.onnx"
        if tester_onnx.parent.exists():
            shutil.copy2(bundle_dir / "model.onnx", tester_onnx)

        if reload_url:
            try:
                req = urllib.request.Request(reload_url, data=b"{}", method="POST")
                urllib.request.urlopen(req, timeout=3).read()
            except Exception:
                pass

    state_obj = {
        "updated_at_utc": int(time.time()),
        "status": "PROMOTED" if promoted else "REJECTED_BY_GATE",
        "phase_detail": "ONLINE_ACTIVE",
        "active_model_id": version_tag if promoted else cur_bundle.model_id,
        "candidate_model_id": version_tag,
        "last_retrain_utc": int(time.time()),
        "last_retrain_live_count": live_count,
        "live_labeled_count": live_count,
        "new_live_since_retrain": 0,
        "target_new_live_trades": min_new_live_trades,
        "snapshot_count": snap_count,
        "metrics": {
            "cand_brier": round(cand_brier, 5),
            "inc_brier": round(inc_brier, 5),
            "cand_auc": round(cand_auc, 4),
            "inc_auc": round(inc_auc, 4),
            "cand_ev_score": round(cand_ev_score, 5),
            "inc_ev_score": round(inc_ev_score, 5),
            "cand_opt_thr": float(cand_opt_thr),
            "playbook_thresholds": pb_thresholds,
        },
        "playbook_rolling_stats": rolling_stats,
    }
    if mt5_files_dir.exists():
        _atomic_write_json(state_path, state_obj)
    return state_obj
