"""Out-of-Fold Platt Calibration, Brier Skill Score, ECE & EV Threshold Optimization."""

from __future__ import annotations

from dataclasses import dataclass
from typing import Tuple

import numpy as np
from sklearn.linear_model import LogisticRegression
from sklearn.metrics import brier_score_loss, f1_score, precision_score, recall_score, roc_auc_score, average_precision_score


@dataclass(frozen=True)
class PlattCalibrator:
    """Logistic Platt scaler mapping raw probability p_raw -> calibrated probability."""

    coef: float
    intercept: float

    @staticmethod
    def _logit(p: np.ndarray) -> np.ndarray:
        p_clip = np.clip(np.asarray(p, dtype=np.float64), 1e-5, 1.0 - 1e-5)
        return np.log(p_clip / (1.0 - p_clip))

    @classmethod
    def fit(cls, p_raw_oof: np.ndarray, y_oof: np.ndarray) -> "PlattCalibrator":
        if len(y_oof) < 30 or len(np.unique(y_oof)) < 2:
            return cls(coef=1.0, intercept=0.0)
        z = cls._logit(p_raw_oof).reshape(-1, 1)
        lr = LogisticRegression(C=10.0, solver="lbfgs", max_iter=500)
        lr.fit(z, y_oof)
        return cls(coef=float(lr.coef_[0, 0]), intercept=float(lr.intercept_[0]))

    def predict(self, p_raw: np.ndarray) -> np.ndarray:
        z = self._logit(p_raw)
        lin = np.clip(self.coef * z + self.intercept, -20.0, 20.0)
        return np.clip(1.0 / (1.0 + np.exp(-lin)), 0.02, 0.98)


def expected_calibration_error(y_true: np.ndarray, y_prob: np.ndarray, n_bins: int = 10) -> float:
    """Compute 10-bin Expected Calibration Error (ECE)."""
    y_t = np.asarray(y_true, dtype=np.float64)
    y_p = np.asarray(y_prob, dtype=np.float64)
    bins = np.linspace(0.0, 1.0, n_bins + 1)
    ece = 0.0
    n = len(y_t)
    if n == 0:
        return 0.0
    for i in range(n_bins):
        lo, hi = bins[i], bins[i + 1]
        mask = (y_p >= lo) & (y_p <= hi if i == n_bins - 1 else y_p < hi)
        cnt = int(mask.sum())
        if cnt > 0:
            ece += (cnt / n) * abs(float(y_t[mask].mean()) - float(y_p[mask].mean()))
    return round(float(ece), 5)


def compute_classification_and_calibration_metrics(
    y_true: np.ndarray,
    p_prob: np.ndarray,
    threshold: float = 0.50,
) -> dict:
    y_t = np.asarray(y_true, dtype=np.int32)
    p_c = np.clip(np.asarray(p_prob, dtype=np.float64), 1e-6, 1.0 - 1e-6)
    preds = (p_c >= threshold).astype(np.int32)

    roc = float(roc_auc_score(y_t, p_c)) if len(np.unique(y_t)) >= 2 else 0.5
    pr = float(average_precision_score(y_t, p_c)) if len(np.unique(y_t)) >= 2 else float(y_t.mean())
    brier = float(brier_score_loss(y_t, p_c))
    prior = float(y_t.mean())
    brier_ref = float(brier_score_loss(y_t, np.full_like(p_c, prior)))
    bss = (1.0 - brier / brier_ref) if brier_ref > 1e-9 else 0.0
    ece = expected_calibration_error(y_t, p_c, n_bins=10)

    return {
        "roc_auc": round(roc, 4),
        "pr_auc": round(pr, 4),
        "brier": round(brier, 5),
        "brier_skill": round(bss, 4),
        "ece": round(ece, 5),
        "precision": round(float(precision_score(y_t, preds, zero_division=0)), 4),
        "recall": round(float(recall_score(y_t, preds, zero_division=0)), 4),
        "f1": round(float(f1_score(y_t, preds, zero_division=0)), 4),
    }


def find_ev_optimal_threshold(
    p_cal: np.ndarray,
    net_r: np.ndarray,
    min_kept_ratio: float = 0.30,
) -> Tuple[float, float]:
    """Select probability cutoff maximizing OOF post-cost Avg R * sqrt(N) stability score."""
    best_thr = 0.42
    best_score = -1e9
    n = len(p_cal)
    if n == 0:
        return best_thr, 0.0
    for thr in np.linspace(0.30, 0.62, 33):
        mask = p_cal >= thr
        cnt = int(mask.sum())
        if cnt < max(20, int(min_kept_ratio * n)):
            continue
        avg_r = float(net_r[mask].mean())
        # Penalize tiny subsets while rewarding positive expectancy
        score = avg_r * np.sqrt(cnt / n)
        if score > best_score:
            best_score = score
            best_thr = float(round(thr, 3))
    return best_thr, round(best_score, 5)
