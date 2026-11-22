#!/usr/bin/env python3
"""
MT5 Hybrid Layer-2 Local Machine Learning Engine (Shadow / Active Mode)
---------------------------------------------------------------------
Sidecar service for MultiPair_SmartFiboNews_EA.
- Trains lightweight local tabular ML models (LightGBM + Regularized Logistic Regression /
  Random Forest) on MP_SFN_TradeJournal_v4.csv.
- Performs live win-probability inference (< 5 ms) on every pair from MP_SFN_LiveTelemetry.json.
- Writes atomic MP_SFN_MLAdvice.csv (read by MT5 EA) and MP_SFN_MLReport.json (audit/monitoring).
- Automatically grades EA shadow entries logged in MP_SFN_MLShadowLog.csv against closed trade
  outcomes in MP_SFN_ClosedHistory.csv to prove real-world out-of-sample win-rate lift before
  promoting from SHADOW mode to ACTIVE veto mode.
"""

from __future__ import annotations

import argparse
import csv
import datetime as dt
import json
import logging
import math
import os
import pickle
import signal
import sys
import time
import warnings
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

import numpy as np
from sklearn.ensemble import ExtraTreesClassifier, RandomForestClassifier
from sklearn.linear_model import LogisticRegression
from sklearn.metrics import accuracy_score, roc_auc_score
from sklearn.model_selection import GroupKFold, StratifiedKFold
from sklearn.neural_network import MLPClassifier
from sklearn.pipeline import Pipeline
from sklearn.preprocessing import StandardScaler

try:
    import lightgbm as lgb

    HAS_LIGHTGBM = True
except Exception:
    lgb = None
    HAS_LIGHTGBM = False

try:
    from catboost import CatBoostClassifier

    HAS_CATBOOST = True
except Exception:
    CatBoostClassifier = None
    HAS_CATBOOST = False

try:
    from xgboost import XGBClassifier

    HAS_XGBOOST = True
except Exception:
    XGBClassifier = None
    HAS_XGBOOST = False

warnings.filterwarnings("ignore", category=UserWarning)

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [ML-L2] %(levelname)s %(message)s",
    datefmt="%Y-%m-%d %H:%M:%S",
)
LOG = logging.getLogger("mt5_ml_engine")

# File names inside MT5 MQL5/Files
JOURNAL_FILE = "MP_SFN_TradeJournal_v4.csv"
CLOSED_HISTORY_FILE = "MP_SFN_ClosedHistory.csv"
TELEMETRY_FILE = "MP_SFN_LiveTelemetry.json"
SHADOW_LOG_FILE = "MP_SFN_MLShadowLog.csv"
ADVICE_FILE = "MP_SFN_MLAdvice.csv"
REPORT_FILE = "MP_SFN_MLReport.json"
SHADOW_AUDIT_FILE = "MP_SFN_MLShadowAudit.csv"

# Lifecycle & Promotion Thresholds
MIN_TRAIN_SAMPLES = 20
MIN_CLASS_SAMPLES = 4
MIN_LGBM_SAMPLES = 50
MIN_TARGET_SAMPLES = 150
MIN_SHADOW_EVALUATED = 30
PROMOTE_MIN_CV_AUC = 0.56
PROMOTE_MIN_SHADOW_LIFT_PCT = 2.0
DEFAULT_MIN_WIN_PROB = 0.58
AUTO_THRESH_MIN = 0.54
AUTO_THRESH_MAX = 0.68
AUTO_THRESH_CEIL = 0.70
AUTO_THRESH_MIN_KEPT_RATIO = 0.45
RECENT_SL_GLOBAL_WINDOW_MIN = 240.0
RECENT_SL_PAIR_DECAY_MIN = 180.0
REVERSAL_METHODS = {"LIQ_SWEEP", "SWEEP+CONFL", "BB_REVERSAL", "SNR_BOUNCE", "SESSION_ORB", "ORB+CONFL"}

SYMBOL_GROUPS = ("XAU", "BTC", "EURUSD", "GBPUSD", "AUDUSD", "USDJPY", "GBPJPY", "OTHER")
METHOD_FAMILIES = (
    "MTF_MULTI",
    "TREND+FIBO+SNR",
    "TREND+FIBO",
    "FIBO+SNR+SAFE",
    "SNR_BOUNCE",
    "SNR_BREAK",
    "ENGULF_PA",
    "EMA_MOMENTUM",
    "LIQ_SWEEP",
    "SWEEP+CONFL",
    "BB_REVERSAL",
    "SESSION_ORB",
    "ORB+CONFL",
    "OTHER",
)

TYPICAL_SPREAD = {
    "XAU": 3.0,
    "BTC": 3.5,
    "EURUSD": 1.5,
    "GBPUSD": 2.0,
    "AUDUSD": 1.5,
    "USDJPY": 2.0,
    "GBPJPY": 3.0,
    "OTHER": 2.5,
}


def safe_float(val: Any, default: float = 0.0) -> float:
    try:
        if val is None or val == "":
            return default
        f = float(val)
        return default if (math.isnan(f) or math.isinf(f)) else f
    except Exception:
        return default


def safe_int(val: Any, default: int = 0) -> int:
    try:
        if val is None or val == "":
            return default
        return int(float(val))
    except Exception:
        return default


def normalize_symbol_group(symbol: str) -> str:
    u = (symbol or "").upper().strip()
    if "XAU" in u or "GOLD" in u:
        return "XAU"
    if "BTC" in u or "BITCOIN" in u:
        return "BTC"
    for major in ("EURUSD", "GBPUSD", "AUDUSD", "USDJPY", "GBPJPY"):
        if u.startswith(major):
            return major
    return "OTHER"


def normalize_method_family(method: str) -> str:
    u = (method or "").upper().strip()
    if u in METHOD_FAMILIES:
        return u
    if "MULTI" in u:
        return "MTF_MULTI"
    if "TREND+FIBO+SNR" in u:
        return "TREND+FIBO+SNR"
    if "TREND+FIBO" in u:
        return "TREND+FIBO"
    if "FIBO+SNR" in u:
        return "FIBO+SNR+SAFE"
    if "SWEEP" in u:
        return "SWEEP+CONFL" if "CONFL" in u else "LIQ_SWEEP"
    if "ORB" in u:
        return "ORB+CONFL" if "CONFL" in u else "SESSION_ORB"
    if "BOUNCE" in u:
        return "SNR_BOUNCE"
    if "BREAK" in u:
        return "SNR_BREAK"
    if "ENGULF" in u:
        return "ENGULF_PA"
    if "EMA" in u or "MOM" in u:
        return "EMA_MOMENTUM"
    if "BB" in u:
        return "BB_REVERSAL"
    return "OTHER"


def parse_mt5_datetime(s: str) -> Optional[dt.datetime]:
    s = (s or "").strip()
    for fmt in ("%Y.%m.%d %H:%M:%S", "%Y.%m.%d %H:%M", "%Y-%m-%d %H:%M:%S", "%Y-%m-%d %H:%M"):
        try:
            return dt.datetime.strptime(s, fmt)
        except ValueError:
            continue
    return None


def parse_news_bias_score(raw_val: Any, raw_label: Any = "") -> float:
    if raw_val is not None and raw_val != "":
        return max(-4.0, min(4.0, safe_float(raw_val, 0.0)))
    s = str(raw_label or "").strip()
    if "(" in s and ")" in s:
        inside = s.split("(")[-1].split(")")[0].replace("+", "").strip()
        return max(-4.0, min(4.0, safe_float(inside, 0.0)))
    return 0.0


def feature_names() -> List[str]:
    names = [
        "direction_num",
        "entry_score",
        "ema_dist_atr",
        "rsi",
        "rsi_aligned",
        "adx",
        "atr_ratio",
        "wick_ratio",
        "spread_norm",
        "hour_sin",
        "hour_cos",
        "is_prime_hour",
        "is_weekend",
        "is_crypto",
        "is_gold",
    ]
    names.extend([f"sym_{g}" for g in SYMBOL_GROUPS])
    names.extend([f"meth_{m}" for m in METHOD_FAMILIES])
    names.extend(
        [
            "score_per_spread",
            "trend_momentum",
            "overext_wick",
            "vol_sweet_spot",
            "score_x_vol",
            "rsi_extreme",
            "adx_strong",
            "low_wick_clean",
            "news_bias_aligned",
            "in_news_window",
            "fund_tech_synergy",
        ]
    )
    return names


def build_feature_vector(
    symbol: str,
    direction: str,
    method: str,
    entry_score: float,
    ema_dist_atr: float,
    rsi: float,
    adx: float,
    atr_ratio: float,
    wick_ratio: float,
    spread_pips: float,
    entry_hour: int,
    is_weekend: bool,
    news_bias_score: float = 0.0,
    in_news_window: bool = False,
) -> np.ndarray:
    sym_g = normalize_symbol_group(symbol)
    meth_f = normalize_method_family(method)
    is_buy = (direction or "").upper().strip() == "BUY"
    dir_num = 1.0 if is_buy else -1.0

    score_c = max(0.0, min(100.0, entry_score))
    ema_c = max(0.0, min(4.0, ema_dist_atr))
    rsi_c = max(0.0, min(100.0, rsi)) if rsi > 0.0 else 50.0
    rsi_aligned = rsi_c if is_buy else (100.0 - rsi_c)
    adx_c = max(0.0, min(100.0, adx))
    atr_r = max(0.1, min(5.0, atr_ratio)) if atr_ratio > 0.0 else 1.0
    wick_c = max(0.0, min(4.0, wick_ratio))
    typ_sp = TYPICAL_SPREAD.get(sym_g, 2.5)
    spread_norm = max(0.0, min(5.0, (spread_pips / typ_sp) if spread_pips > 0.0 else 0.8))

    hr = int(entry_hour) % 24
    angle = 2.0 * math.pi * (hr / 24.0)
    hour_sin = math.sin(angle)
    hour_cos = math.cos(angle)
    is_prime = 1.0 if (not is_weekend and 9 <= hr < 19) else 0.0
    wknd = 1.0 if is_weekend else 0.0
    is_crypto = 1.0 if sym_g == "BTC" else 0.0
    is_gold = 1.0 if sym_g == "XAU" else 0.0

    # Quant non-linear interaction features + Fundamental Synergy
    score_norm = score_c / 100.0
    sp_safe = max(0.3, spread_norm)
    rsi_a_norm = (rsi_aligned - 50.0) / 50.0
    adx_norm = adx_c / 50.0
    score_per_spread = score_norm / sp_safe
    trend_momentum = adx_norm * rsi_a_norm
    overext_wick = ema_c * wick_c
    vol_sweet_spot = math.exp(-(((atr_r - 1.05) / 0.50) ** 2))
    score_x_vol = score_norm * vol_sweet_spot
    rsi_extreme = abs(rsi_a_norm)
    adx_strong = 1.0 if adx_c >= 25.0 else 0.0
    low_wick_clean = (1.0 if wick_c <= 0.45 else 0.0) * score_norm

    bias_clamped = max(-4.0, min(4.0, float(news_bias_score)))
    news_bias_aligned = bias_clamped * dir_num
    news_win_flag = 1.0 if in_news_window else 0.0
    fund_tech_synergy = score_norm * (news_bias_aligned / 2.0)

    vec: List[float] = [
        dir_num,
        score_c,
        ema_c,
        rsi_c,
        rsi_aligned,
        adx_c,
        atr_r,
        wick_c,
        spread_norm,
        hour_sin,
        hour_cos,
        is_prime,
        wknd,
        is_crypto,
        is_gold,
    ]
    for g in SYMBOL_GROUPS:
        vec.append(1.0 if sym_g == g else 0.0)
    for m in METHOD_FAMILIES:
        vec.append(1.0 if meth_f == m else 0.0)
    vec.extend(
        [
            score_per_spread,
            trend_momentum,
            overext_wick,
            vol_sweet_spot,
            score_x_vol,
            rsi_extreme,
            adx_strong,
            low_wick_clean,
            news_bias_aligned,
            news_win_flag,
            fund_tech_synergy,
        ]
    )

    return np.asarray(vec, dtype=np.float64)


@dataclass
class TrainingMetrics:
    phase: str = "WARMUP"
    model_name: str = "WARMUP_PRIOR"
    sample_count: int = 0
    win_count: int = 0
    loss_count: int = 0
    baseline_wr: float = 0.0
    cv_acc: float = 0.0
    cv_auc: float = 0.5
    sim_filtered_wr: float = 0.0
    sim_kept_ratio: float = 1.0
    calibrated_threshold: float = DEFAULT_MIN_WIN_PROB
    trained_at_utc: int = 0
    top_features: List[Dict[str, Any]] = field(default_factory=list)


@dataclass
class ShadowAuditStats:
    total_logged: int = 0
    evaluated: int = 0
    pending: int = 0
    correct: int = 0
    shadow_acc: float = 0.0
    baseline_wr: float = 0.0
    filtered_wr: float = 0.0
    wr_lift_pct: float = 0.0
    vetoed_count: int = 0
    vetoed_losses_saved: int = 0
    vetoed_wins_missed: int = 0
    saved_loss_amount: float = 0.0
    missed_win_amount: float = 0.0
    net_pl_lift: float = 0.0


def get_monotonic_constraints() -> List[int]:
    """Domain-enforced monotonic rules for tree models (+1=increasing, -1=decreasing, 0=free)."""
    pos_feats = {
        "entry_score",
        "score_per_spread",
        "trend_momentum",
        "vol_sweet_spot",
        "score_x_vol",
        "low_wick_clean",
        "news_bias_aligned",
        "fund_tech_synergy",
    }
    neg_feats = {
        "ema_dist_atr",
        "wick_ratio",
        "spread_norm",
        "overext_wick",
    }
    constraints: List[int] = []
    for name in feature_names():
        if name in pos_feats:
            constraints.append(1)
        elif name in neg_feats:
            constraints.append(-1)
        else:
            constraints.append(0)
    return constraints


def compute_sample_weights(meta_rows: List[Dict[str, Any]]) -> np.ndarray:
    """Combine exponential/linear time-decay with P/L-magnitude priority weighting."""
    n = len(meta_rows)
    if n == 0:
        return np.empty((0,), dtype=np.float64)
    w_time = np.linspace(0.65, 1.35, n, dtype=np.float64)
    abs_pls = np.asarray([abs(safe_float(m.get("netPL"), 0.0)) for m in meta_rows], dtype=np.float64)
    med_pl = max(5.0, float(np.median(abs_pls)))
    pl_ratio = np.clip(abs_pls / med_pl, 0.5, 2.5)
    w_pl = 0.70 + 0.30 * pl_ratio
    w = w_time * w_pl
    mean_w = float(np.mean(w))
    return (w / mean_w) if mean_w > 1e-6 else np.ones((n,), dtype=np.float64)


class HybridEnsembleModel:
    """
    QUANT-STACK-7 (8-Submodel Deep Tabular & Tree Super-Ensemble + 45 Quant Features):
    1. CatBoost Depth-3 (Symmetric Oblivious Trees, seed 42)        [18%]
    2. CatBoost Depth-4 (Symmetric Oblivious Trees, seed 77)        [12%]
    3. LightGBM (Monotonic Leaf-wise GBDT)                          [15%]
    4. XGBoost (Monotonic Depth-wise GBDT)                          [13%]
    5. RandomForest (Bagged Decision Trees)                         [13%]
    6. ExtraTrees (Extremely Randomized Trees)                      [11%]
    7. Neural Network MLP (48->24 ReLU Multi-Layer Perceptron)      [ 8%]
    8. Regularized L2 Logistic Regression (Linear calibration)      [10%]
    """

    def __init__(self) -> None:
        self.model_name = "WARMUP_PRIOR"
        self.prior_prob = 0.55
        self.submodels: List[Tuple[str, Any, float]] = []
        self.trained = False

    def fit(
        self,
        X: np.ndarray,
        y: np.ndarray,
        sample_weight: Optional[np.ndarray] = None,
    ) -> Tuple[str, List[Tuple[str, float]]]:
        n = len(y)
        wins = int(np.sum(y == 1))
        losses = int(np.sum(y == 0))
        self.prior_prob = float((wins + 5.0) / (n + 10.0))  # Bayesian shrinkage prior
        self.submodels = []

        if n < MIN_TRAIN_SAMPLES or wins < MIN_CLASS_SAMPLES or losses < MIN_CLASS_SAMPLES:
            self.trained = False
            self.model_name = "WARMUP_PRIOR"
            return self.model_name, []

        sw = (
            np.asarray(sample_weight, dtype=np.float64)
            if (sample_weight is not None and len(sample_weight) == n)
            else np.ones((n,), dtype=np.float64)
        )
        mono_vec = get_monotonic_constraints()
        fitted: List[Tuple[str, Any, float]] = []

        # 1 & 2. Multi-Depth CatBoost (Symmetric/Oblivious Decision Trees)
        if HAS_CATBOOST and CatBoostClassifier is not None:
            try:
                cb1 = CatBoostClassifier(
                    iterations=110,
                    depth=3,
                    learning_rate=0.045,
                    l2_leaf_reg=3.5,
                    random_seed=42,
                    thread_count=1,
                    allow_writing_files=False,
                    verbose=False,
                )
                cb1.fit(X, y, sample_weight=sw)
                fitted.append(("CAT3", cb1, 0.18))

                cb2 = CatBoostClassifier(
                    iterations=90,
                    depth=4,
                    learning_rate=0.04,
                    l2_leaf_reg=5.0,
                    random_seed=77,
                    thread_count=1,
                    allow_writing_files=False,
                    verbose=False,
                )
                cb2.fit(X, y, sample_weight=sw)
                fitted.append(("CAT4", cb2, 0.12))
            except Exception as e:
                LOG.warning("CatBoost fit skipped: %s", e)

        # 3. LightGBM with Monotonic Constraints
        if HAS_LIGHTGBM and lgb is not None:
            try:
                min_child = max(4, min(16, n // 10))
                lgbm = lgb.LGBMClassifier(
                    n_estimators=85,
                    learning_rate=0.04,
                    num_leaves=7,
                    max_depth=3,
                    min_child_samples=min_child,
                    subsample=0.85,
                    subsample_freq=1,
                    colsample_bytree=0.85,
                    reg_alpha=0.6,
                    reg_lambda=1.8,
                    monotone_constraints=mono_vec,
                    n_jobs=1,
                    random_state=42,
                    verbose=-1,
                )
                lgbm.fit(X, y, sample_weight=sw)
                fitted.append(("LGBM", lgbm, 0.15))
            except Exception as e:
                LOG.warning("LightGBM fit skipped: %s", e)

        # 4. XGBoost with Monotonic Constraints
        if HAS_XGBOOST and XGBClassifier is not None:
            try:
                xgb = XGBClassifier(
                    n_estimators=85,
                    learning_rate=0.04,
                    max_depth=3,
                    min_child_weight=1.2,
                    subsample=0.85,
                    colsample_bytree=0.85,
                    reg_alpha=0.6,
                    reg_lambda=1.8,
                    monotone_constraints=tuple(mono_vec),
                    nthread=1,
                    random_state=42,
                    eval_metric="logloss",
                    verbosity=0,
                )
                xgb.fit(X, y, sample_weight=sw)
                fitted.append(("XGB", xgb, 0.13))
            except Exception as e:
                LOG.warning("XGBoost fit skipped: %s", e)

        # 5 & 6. RandomForest + ExtraTrees (Variance & Noise Reduction)
        min_leaf = max(3, min(8, n // 11))
        rf = RandomForestClassifier(
            n_estimators=80,
            max_depth=3,
            min_samples_leaf=min_leaf,
            max_features="sqrt",
            n_jobs=1,
            random_state=42,
        )
        rf.fit(X, y, sample_weight=sw)
        fitted.append(("RF", rf, 0.13))

        et = ExtraTreesClassifier(
            n_estimators=80,
            max_depth=4,
            min_samples_leaf=min_leaf,
            max_features="sqrt",
            n_jobs=1,
            random_state=42,
        )
        et.fit(X, y, sample_weight=sw)
        fitted.append(("ET", et, 0.11))

        # 7. Neural Network MLP (48 -> 24 ReLU smooth non-linear decision boundary)
        try:
            mlp_pipe = Pipeline(
                [
                    ("scaler", StandardScaler()),
                    (
                        "mlp",
                        MLPClassifier(
                            hidden_layer_sizes=(48, 24),
                            activation="relu",
                            alpha=1.2,
                            max_iter=400,
                            random_state=42,
                        ),
                    ),
                ]
            )
            mlp_pipe.fit(X, y)
            fitted.append(("MLP", mlp_pipe, 0.08))
        except Exception as e:
            LOG.warning("MLP fit skipped: %s", e)

        # 8. Regularized L2 Logistic Regression (linear calibration anchor)
        lr_pipe = Pipeline(
            [
                ("scaler", StandardScaler()),
                (
                    "clf",
                    LogisticRegression(
                        C=0.45,
                        max_iter=500,
                        random_state=42,
                        solver="lbfgs",
                    ),
                ),
            ]
        )
        lr_pipe.fit(X, y, clf__sample_weight=sw)
        fitted.append(("LR", lr_pipe, 0.10))

        total_w = sum(w for _, _, w in fitted)
        self.submodels = [(tag, mdl, w / total_w) for tag, mdl, w in fitted]
        self.model_name = "QUANT-STACK-7" if len(self.submodels) >= 6 else "+".join(tag for tag, _, _ in self.submodels)
        self.trained = True
        return self.model_name, self._extract_feature_importances()

    def predict_proba(self, X: np.ndarray) -> np.ndarray:
        if not self.trained or not self.submodels:
            return np.full((X.shape[0],), self.prior_prob, dtype=np.float64)

        probs = np.zeros((X.shape[0],), dtype=np.float64)
        used_w = 0.0
        for _tag, mdl, w in self.submodels:
            p_sub = np.asarray(mdl.predict_proba(X)[:, 1], dtype=np.float64)
            probs += w * p_sub
            used_w += w

        if used_w > 0.0:
            probs /= used_w
        else:
            probs = np.full((X.shape[0],), self.prior_prob, dtype=np.float64)

        # Mild Bayesian shrinkage toward prior to prevent small-sample overconfidence
        probs = 0.92 * probs + 0.08 * self.prior_prob
        return np.clip(probs, 0.08, 0.92)

    def _extract_feature_importances(self) -> List[Tuple[str, float]]:
        fnames = feature_names()
        scores = np.zeros(len(fnames), dtype=np.float64)
        try:
            for tag, mdl, w in self.submodels:
                if tag == "LR" and hasattr(mdl, "named_steps"):
                    coefs = np.abs(np.asarray(mdl.named_steps["clf"].coef_[0], dtype=np.float64))
                    if len(coefs) == len(fnames) and coefs.sum() > 0:
                        scores += w * (coefs / coefs.sum())
                elif hasattr(mdl, "feature_importances_"):
                    imp = np.abs(np.asarray(mdl.feature_importances_, dtype=np.float64))
                    if len(imp) == len(fnames) and imp.sum() > 0:
                        scores += w * (imp / imp.sum())
        except Exception:
            return []

        pairs = sorted(zip(fnames, scores.tolist()), key=lambda x: x[1], reverse=True)
        return [(k, round(v, 4)) for k, v in pairs[:8] if v > 0.0]


def atomic_write_text(dest: Path, content: str) -> None:
    tmp = dest.with_suffix(dest.suffix + ".tmp")
    with open(tmp, "w", encoding="utf-8", newline="\n") as f:
        f.write(content)
    os.replace(tmp, dest)


class MT5LocalMLEngine:
    def __init__(
        self,
        files_dir: Path,
        state_dir: Path,
        min_win_prob: float = DEFAULT_MIN_WIN_PROB,
    ) -> None:
        self.files_dir = files_dir
        self.state_dir = state_dir
        self.min_win_prob = min_win_prob
        self.state_dir.mkdir(parents=True, exist_ok=True)

        self.model = HybridEnsembleModel()
        self.metrics = TrainingMetrics()
        self.shadow_stats = ShadowAuditStats()

        self._last_journal_sig: Tuple[int, int] = (0, 0)
        self._last_closed_sig: Tuple[int, int] = (0, 0)
        self._last_shadow_sig: Tuple[int, int] = (0, 0)
        self._last_telemetry_sig: Tuple[int, int] = (0, 0)
        self._last_advice_write_utc: int = 0
        self._cached_pair_predictions: Dict[str, Dict[str, Any]] = {}
        self._cached_server_offset_sec: Optional[int] = None
        self._cached_closed_setups_sig: Tuple[int, int] = (0, 0)
        self._cached_closed_setups: List[Dict[str, Any]] = []

    @staticmethod
    def _file_sig(path: Path) -> Tuple[int, int]:
        try:
            st = path.stat()
            return (int(st.st_mtime_ns), int(st.st_size))
        except OSError:
            return (0, 0)

    def load_journal_dataset(self) -> Tuple[np.ndarray, np.ndarray, List[Dict[str, Any]]]:
        journal_path = self.files_dir / JOURNAL_FILE
        if not journal_path.exists():
            return np.empty((0, len(feature_names()))), np.empty((0,), dtype=np.int32), []

        X_rows: List[np.ndarray] = []
        y_rows: List[int] = []
        meta_rows: List[Dict[str, Any]] = []
        seen_keys = set()

        with open(journal_path, "r", encoding="utf-8", errors="ignore") as f:
            reader = csv.DictReader(f, delimiter=";")
            for row in reader:
                sym = (row.get("Symbol") or "").strip()
                direction = (row.get("Direction") or "").strip().upper()
                if not sym or direction not in ("BUY", "SELL"):
                    continue

                close_time_str = (row.get("CloseTime") or "").strip()
                open_p = (row.get("OpenPrice") or "").strip()
                close_p = (row.get("ClosePrice") or "").strip()
                dedup_key = (close_time_str, sym, direction, open_p, close_p)
                if dedup_key in seen_keys:
                    continue
                seen_keys.add(dedup_key)

                net_pl = safe_float(row.get("NetPL"), 0.0)
                reason = (row.get("ExitReason") or "").strip().upper()
                # Skip ambiguous zero-PL manual closes
                if reason == "MANUAL" and abs(net_pl) < 1e-6:
                    continue

                label = 1 if (net_pl > 0.0 or reason in ("TP", "SL+")) else 0
                method = (row.get("Method") or "OTHER").strip()
                score = safe_float(row.get("EntryScore"), 75.0)
                ema_dist = safe_float(row.get("EmaDistATR"), 0.7)
                rsi = safe_float(row.get("RSI"), 50.0)
                adx = safe_float(row.get("ADX"), 22.0)
                atr_ratio = safe_float(row.get("AtrRatio"), 1.0)
                wick_ratio = safe_float(row.get("WickRatio"), 0.3)
                entry_hour = safe_int(row.get("EntryHour"), 12)
                spread_pips = safe_float(row.get("SpreadPips"), 0.0)
                extra_cols = row.get(None) or []
                raw_nb = row.get("NewsBias")
                if (raw_nb is None or raw_nb == "") and len(extra_cols) >= 1:
                    raw_nb = extra_cols[0]
                raw_nw = row.get("InNewsWindow")
                if (raw_nw is None or raw_nw == "") and len(extra_cols) >= 2:
                    raw_nw = extra_cols[1]
                news_bias_score = parse_news_bias_score(raw_nb)
                in_news_win = safe_int(raw_nw, 0) > 0

                parsed_dt = parse_mt5_datetime(close_time_str)
                is_weekend = (parsed_dt.weekday() >= 5) if parsed_dt else False

                vec = build_feature_vector(
                    symbol=sym,
                    direction=direction,
                    method=method,
                    entry_score=score,
                    ema_dist_atr=ema_dist,
                    rsi=rsi,
                    adx=adx,
                    atr_ratio=atr_ratio,
                    wick_ratio=wick_ratio,
                    spread_pips=spread_pips,
                    entry_hour=entry_hour,
                    is_weekend=is_weekend,
                    news_bias_score=news_bias_score,
                    in_news_window=in_news_win,
                )
                X_rows.append(vec)
                y_rows.append(label)
                meta_rows.append(
                    {
                        "closeTime": close_time_str,
                        "symbol": sym,
                        "direction": direction,
                        "method": method,
                        "netPL": net_pl,
                        "label": label,
                    }
                )

        if not X_rows:
            return np.empty((0, len(feature_names()))), np.empty((0,), dtype=np.int32), []

        return np.vstack(X_rows), np.asarray(y_rows, dtype=np.int32), meta_rows

    def train_and_validate(self) -> None:
        X, y, meta_rows = self.load_journal_dataset()
        n = len(y)
        wins = int(np.sum(y == 1)) if n > 0 else 0
        losses = int(np.sum(y == 0)) if n > 0 else 0
        baseline_wr = (wins / n) if n > 0 else 0.0
        sample_weights = compute_sample_weights(meta_rows)

        now_utc = int(time.time())
        model_name, top_feats = self.model.fit(X, y, sample_weight=sample_weights)

        cv_acc = 0.0
        cv_auc = 0.5
        sim_filtered_wr = baseline_wr
        sim_kept_ratio = 1.0
        eff_thresh_min = min(AUTO_THRESH_MIN, self.min_win_prob)
        calibrated_thresh = self.min_win_prob
        net_pls = np.asarray([safe_float(m.get("netPL"), 0.0) for m in meta_rows], dtype=np.float64)
        med_abs_pl = max(1e-6, float(np.median(np.abs(net_pls)))) if n > 0 else 1.0

        # Build setup-level CV group keys so L1 & L2 split rows of the same trade do not leak across folds
        cv_groups: List[str] = []
        for idx_m, m in enumerate(meta_rows):
            ct = parse_mt5_datetime(str(m.get("closeTime") or ""))
            if ct is not None:
                bucket = f"{ct.strftime('%Y%m%d_%H')}_{ct.minute // 20}"
            else:
                bucket = f"row_{idx_m}"
            cv_groups.append(f"{m.get('symbol','')}|{m.get('direction','')}|{m.get('method','')}|{bucket}")

        min_cls = min(wins, losses)
        if self.model.trained and min_cls >= MIN_CLASS_SAMPLES:
            unique_groups = len(set(cv_groups))
            n_splits = min(5, min_cls, unique_groups)
            if n_splits >= 2:
                # Prefer GroupKFold when every fold retains both classes; else fallback to StratifiedKFold
                splits: List[Tuple[np.ndarray, np.ndarray]] = []
                if unique_groups >= n_splits:
                    gkf = GroupKFold(n_splits=n_splits)
                    cand_splits = list(gkf.split(X, y, groups=cv_groups))
                    if all(len(np.unique(y[tr])) >= 2 for tr, _ in cand_splits):
                        splits = cand_splits
                if not splits:
                    skf = StratifiedKFold(n_splits=n_splits, shuffle=True, random_state=42)
                    splits = list(skf.split(X, y))

                oof_probs = np.zeros(n, dtype=np.float64)
                for tr_idx, va_idx in splits:
                    fold_model = HybridEnsembleModel()
                    fold_model.fit(X[tr_idx], y[tr_idx], sample_weight=sample_weights[tr_idx])
                    oof_probs[va_idx] = fold_model.predict_proba(X[va_idx])

                try:
                    cv_auc = float(roc_auc_score(y, oof_probs))
                except Exception:
                    cv_auc = 0.5

                # Auto-Calibrated Threshold: currency-normalized Net P/L + WR Lift on grouped OOF CV predictions
                best_obj = -1e18
                best_t: Optional[float] = None
                min_kept_n = max(8, int(round(0.35 * n)))
                cands = sorted(set([round(eff_thresh_min, 2), 0.54, 0.56, 0.58, 0.60, 0.62, 0.64, 0.66, 0.68]))
                for t_cand in cands:
                    if t_cand < eff_thresh_min - 1e-9 or t_cand > AUTO_THRESH_MAX + 1e-9:
                        continue
                    mask = oof_probs >= t_cand
                    k_cnt = int(np.sum(mask))
                    k_ratio = (k_cnt / n) if n > 0 else 0.0
                    if k_cnt < min_kept_n or k_ratio < AUTO_THRESH_MIN_KEPT_RATIO:
                        continue
                    k_wr = float(np.mean(y[mask]))
                    norm_pl = float(np.sum(net_pls[mask])) / med_abs_pl
                    # Currency-independent composite objective: normalized Net P/L + WR lift bonus
                    obj = norm_pl + 0.80 * (k_wr - baseline_wr) * k_cnt
                    if obj > best_obj:
                        best_obj = obj
                        best_t = t_cand

                calibrated_thresh = float(best_t) if best_t is not None else float(eff_thresh_min)
                oof_preds = (oof_probs >= calibrated_thresh).astype(np.int32)
                cv_acc = float(accuracy_score(y, oof_preds))

                kept_mask = oof_probs >= calibrated_thresh
                kept_cnt = int(np.sum(kept_mask))
                if kept_cnt > 0:
                    sim_filtered_wr = float(np.mean(y[kept_mask]))
                    sim_kept_ratio = float(kept_cnt / n)
                else:
                    sim_filtered_wr = 0.0
                    sim_kept_ratio = 0.0

        phase = "WARMUP"
        if self.model.trained:
            phase = "SHADOW"

        self.metrics = TrainingMetrics(
            phase=phase,
            model_name=model_name,
            sample_count=n,
            win_count=wins,
            loss_count=losses,
            baseline_wr=round(baseline_wr, 4),
            cv_acc=round(cv_acc, 4),
            cv_auc=round(cv_auc, 4),
            sim_filtered_wr=round(sim_filtered_wr, 4),
            sim_kept_ratio=round(sim_kept_ratio, 4),
            calibrated_threshold=round(calibrated_thresh, 4),
            trained_at_utc=now_utc,
            top_features=[{"feature": k, "importance": v} for k, v in top_feats],
        )

        # Persist trained model artifact
        try:
            model_path = self.state_dir / "hybrid_ml_model.pkl"
            tmp_pkl = self.state_dir / "hybrid_ml_model.pkl.tmp"
            with open(tmp_pkl, "wb") as f:
                pickle.dump(self.model, f)
            os.replace(tmp_pkl, model_path)
        except Exception as e:
            LOG.warning("Failed to persist model pickle: %s", e)

        LOG.info(
            "Model trained: %s | phase=%s | N=%d (W:%d/L:%d, baseWR=%.1f%%) | CV Acc=%.1f%% AUC=%.3f | AutoThresh=%.2f | SimFilteredWR=%.1f%% (kept=%.0f%%)",
            self.metrics.model_name,
            self.metrics.phase,
            n,
            wins,
            losses,
            baseline_wr * 100.0,
            cv_acc * 100.0,
            cv_auc,
            calibrated_thresh,
            sim_filtered_wr * 100.0,
            sim_kept_ratio * 100.0,
        )

    def audit_shadow_predictions(self) -> None:
        shadow_path = self.files_dir / SHADOW_LOG_FILE
        closed_path = self.files_dir / CLOSED_HISTORY_FILE
        stats = ShadowAuditStats()

        if not shadow_path.exists():
            self.shadow_stats = stats
            return

        # Index closed positions by PositionId from MP_SFN_ClosedHistory.csv
        closed_by_pos: Dict[str, Dict[str, Any]] = {}
        if closed_path.exists():
            with open(closed_path, "r", encoding="utf-8", errors="ignore") as f:
                reader = csv.reader(f, delimiter=";")
                for row in reader:
                    if not row or len(row) < 16:
                        continue
                    pos_id = row[0].strip()
                    if not pos_id.isdigit():
                        continue
                    net_pl = safe_float(row[14], 0.0)
                    reason = row[15].strip().upper()
                    closed_by_pos[pos_id] = {
                        "closeTime": row[3].strip(),
                        "symbol": row[4].strip(),
                        "direction": row[5].strip().upper(),
                        "netPL": net_pl,
                        "reason": reason,
                        "isWin": (net_pl > 0.0 or reason in ("TP", "SL+")),
                    }

        audit_lines = [
            "PosId;OpenTime;Symbol;Direction;Method;Score;MLProb;MLVerdict;ActualOutcome;NetPL;Correct"
        ]
        eval_wins = 0
        allowed_total = 0
        allowed_wins = 0

        with open(shadow_path, "r", encoding="utf-8", errors="ignore") as f:
            all_rows = list(csv.DictReader(f, delimiter=";"))

        # Prevent ACTIVE-mode (ALLOW-only) entries from diluting Shadow Audit WR-lift metrics
        has_shadow_rows = any(((r.get("Mode") or "SHADOW").strip().upper() == "SHADOW") for r in all_rows)
        for row in all_rows:
            pos_id = (row.get("PosId") or "").strip()
            if not pos_id:
                continue
            row_mode = (row.get("Mode") or "SHADOW").strip().upper()
            if has_shadow_rows and row_mode != "SHADOW":
                continue
            stats.total_logged += 1
            ml_prob = safe_float(row.get("MLProb"), -1.0)
            ml_verdict = (row.get("MLVerdict") or "N/A").strip().upper()
            ml_phase = (row.get("MLPhase") or "WARMUP").strip().upper()
            if ml_prob < 0.0 or ml_phase == "WARMUP":
                stats.pending += 1
                continue

            closed = closed_by_pos.get(pos_id)
            if closed is None:
                stats.pending += 1
                continue

            stats.evaluated += 1
            is_win = bool(closed["isWin"])
            net_pl = float(closed["netPL"])
            if is_win:
                eval_wins += 1

            predicted_allow = (
                (ml_verdict == "ALLOW")
                if ml_verdict in ("ALLOW", "VETO")
                else (ml_prob >= self.min_win_prob)
            )
            correct = (predicted_allow and is_win) or ((not predicted_allow) and (not is_win))
            if correct:
                stats.correct += 1

            if predicted_allow:
                allowed_total += 1
                if is_win:
                    allowed_wins += 1
            else:
                stats.vetoed_count += 1
                if not is_win:
                    stats.vetoed_losses_saved += 1
                    stats.saved_loss_amount += abs(net_pl)
                else:
                    stats.vetoed_wins_missed += 1
                    stats.missed_win_amount += abs(net_pl)

            audit_lines.append(
                f"{pos_id};{row.get('OpenTime','')};{row.get('Symbol','')};{row.get('Direction','')};"
                f"{row.get('Method','')};{row.get('Score','')};{ml_prob:.3f};"
                f"{'ALLOW' if predicted_allow else 'VETO'};{'WIN' if is_win else 'LOSS'};"
                f"{net_pl:.2f};{1 if correct else 0}"
            )

        if stats.evaluated > 0:
            stats.shadow_acc = round(stats.correct / stats.evaluated, 4)
            stats.baseline_wr = round(eval_wins / stats.evaluated, 4)
            stats.filtered_wr = (
                round(allowed_wins / allowed_total, 4) if allowed_total > 0 else stats.baseline_wr
            )
            stats.wr_lift_pct = round((stats.filtered_wr - stats.baseline_wr) * 100.0, 2)
            stats.saved_loss_amount = round(stats.saved_loss_amount, 2)
            stats.missed_win_amount = round(stats.missed_win_amount, 2)
            stats.net_pl_lift = round(stats.saved_loss_amount - stats.missed_win_amount, 2)

        self.shadow_stats = stats
        if len(audit_lines) > 1:
            atomic_write_text(self.files_dir / SHADOW_AUDIT_FILE, "\n".join(audit_lines) + "\n")

    def is_ready_to_promote(self) -> Tuple[bool, List[str]]:
        reasons: List[str] = []
        if self.metrics.sample_count < MIN_TARGET_SAMPLES:
            reasons.append(f"samples {self.metrics.sample_count}/{MIN_TARGET_SAMPLES}")
        if self.shadow_stats.evaluated < MIN_SHADOW_EVALUATED:
            reasons.append(f"shadow_graded {self.shadow_stats.evaluated}/{MIN_SHADOW_EVALUATED}")
        if self.metrics.cv_auc < PROMOTE_MIN_CV_AUC:
            reasons.append(f"cv_auc {self.metrics.cv_auc:.3f}<{PROMOTE_MIN_CV_AUC:.2f}")
        if self.shadow_stats.wr_lift_pct < PROMOTE_MIN_SHADOW_LIFT_PCT and self.shadow_stats.net_pl_lift <= 0.0:
            reasons.append(f"shadow_lift {self.shadow_stats.wr_lift_pct:+.1f}%<+{PROMOTE_MIN_SHADOW_LIFT_PCT:.1f}%")
        return (len(reasons) == 0), reasons

    def _load_cached_closed_setups(self) -> List[Dict[str, Any]]:
        """
        Parse & deduplicate EA-only closed setups from MP_SFN_ClosedHistory.csv,
        cached by file (mtime_ns, size) so 2-3s telemetry ticks avoid full CSV re-parsing.
        """
        closed_path = self.files_dir / CLOSED_HISTORY_FILE
        if not closed_path.exists():
            self._cached_closed_setups_sig = (0, 0)
            self._cached_closed_setups = []
            return []

        cur_sig = self._file_sig(closed_path)
        if cur_sig == self._cached_closed_setups_sig and self._cached_closed_setups is not None:
            return self._cached_closed_setups

        raw_deals: List[Dict[str, Any]] = []
        try:
            with open(closed_path, "r", encoding="utf-8", errors="ignore") as f:
                reader = csv.reader(f, delimiter=";")
                for row in reader:
                    if not row or len(row) < 16:
                        continue
                    if not row[0].strip().isdigit():
                        continue
                    # Strictly EA deals only (ignore manual trades in IsEA column row[17])
                    if len(row) >= 18 and row[17].strip() != "1":
                        continue
                    open_dt = parse_mt5_datetime(row[2].strip())
                    close_dt = parse_mt5_datetime(row[3].strip())
                    if close_dt is None:
                        continue
                    sym = row[4].strip()
                    direction = row[5].strip().upper()
                    if not sym or direction not in ("BUY", "SELL"):
                        continue
                    net_pl = safe_float(row[14], 0.0)
                    reason = row[15].strip().upper()
                    has_loss_reason = (net_pl < 0.0) and (reason in ("SL", "EA_CLOSE", "STOP_OUT"))
                    raw_deals.append(
                        {
                            "open_dt": open_dt or close_dt,
                            "has_open_dt": (open_dt is not None),
                            "close_dt": close_dt,
                            "symbol": sym,
                            "direction": direction,
                            "net_pl": net_pl,
                            "has_loss_reason": has_loss_reason,
                        }
                    )
        except Exception as e:
            LOG.warning("Recent-SL brake history read failed: %s", e)
            return self._cached_closed_setups

        raw_deals.sort(key=lambda d: (d["open_dt"], d["close_dt"]))

        # Deduplicate multi-layer deals belonging to the exact same setup (indexed by symbol+direction)
        grouped_by_key: Dict[Tuple[str, str], List[Dict[str, Any]]] = {}
        setups: List[Dict[str, Any]] = []
        for deal in raw_deals:
            key = (deal["symbol"], deal["direction"])
            bucket_list = grouped_by_key.setdefault(key, [])
            matched: Optional[Dict[str, Any]] = None
            for prev in reversed(bucket_list):
                if deal["has_open_dt"] and prev["has_open_dt"]:
                    same_setup = abs((deal["open_dt"] - prev["first_open_dt"]).total_seconds()) <= 20.0
                else:
                    same_setup = abs((deal["close_dt"] - prev["first_close_dt"]).total_seconds()) <= 60.0
                if same_setup:
                    matched = prev
                    break
            if matched is not None:
                matched["net_pl"] += deal["net_pl"]
                if deal["close_dt"] > matched["close_dt"]:
                    matched["close_dt"] = deal["close_dt"]
                matched["has_loss_reason"] = matched["has_loss_reason"] or deal["has_loss_reason"]
            else:
                rec = {
                    "symbol": deal["symbol"],
                    "direction": deal["direction"],
                    "first_open_dt": deal["open_dt"],
                    "first_close_dt": deal["close_dt"],
                    "has_open_dt": deal["has_open_dt"],
                    "close_dt": deal["close_dt"],
                    "net_pl": deal["net_pl"],
                    "has_loss_reason": deal["has_loss_reason"],
                }
                bucket_list.append(rec)
                setups.append(rec)

        for s in setups:
            s["is_win"] = (s["net_pl"] > 0.0)
            s["is_sl_loss"] = (s["net_pl"] < 0.0) and bool(s["has_loss_reason"])

        setups.sort(key=lambda s: s["close_dt"])
        self._cached_closed_setups_sig = cur_sig
        self._cached_closed_setups = setups
        return setups

    def compute_recent_sl_regime_brake(
        self, ref_dt: dt.datetime
    ) -> Tuple[int, float, Dict[Tuple[str, str], Dict[str, Any]]]:
        """
        Autonomous Recent-SL Regime Brake:
        Uses cached EA-only grouped setups from MP_SFN_ClosedHistory.csv and computes:
        1. Global trailing consecutive SL streak (within 4h server-time window) -> +0.02 per SL (max +0.06).
        2. Per-(symbol, direction) trailing SL decay multiplier (180-min linear decay, resets immediately on WIN).
        """
        setups = self._load_cached_closed_setups()
        if not setups:
            return 0, 0.0, {}

        naive_ref = ref_dt.replace(tzinfo=None)

        # 1. Global trailing consecutive SL streak within RECENT_SL_GLOBAL_WINDOW_MIN
        global_consec_sl = 0
        for s in reversed(setups):
            age_min = (naive_ref - s["close_dt"]).total_seconds() / 60.0
            if age_min < -5.0:
                continue
            if age_min > RECENT_SL_GLOBAL_WINDOW_MIN:
                break
            if s["is_win"]:
                break
            if s["is_sl_loss"]:
                global_consec_sl += 1

        regime_boost = round(min(0.06, 0.02 * global_consec_sl), 4)

        # 2. Per-(symbol, direction) trailing SL decay penalty (resets immediately on WIN)
        by_key: Dict[Tuple[str, str], List[Dict[str, Any]]] = {}
        for s in setups:
            by_key.setdefault((s["symbol"], s["direction"]), []).append(s)

        pair_dir_brakes: Dict[Tuple[str, str], Dict[str, Any]] = {}
        for key, evs in by_key.items():
            consec_sl = 0
            latest_sl_dt: Optional[dt.datetime] = None
            for s in reversed(evs):
                age_min = (naive_ref - s["close_dt"]).total_seconds() / 60.0
                if age_min < -5.0:
                    continue
                if s["is_win"]:
                    break
                if s["is_sl_loss"]:
                    if age_min > RECENT_SL_PAIR_DECAY_MIN:
                        break
                    consec_sl += 1
                    if latest_sl_dt is None:
                        latest_sl_dt = s["close_dt"]
            if consec_sl > 0 and latest_sl_dt is not None:
                age_min = max(0.0, (naive_ref - latest_sl_dt).total_seconds() / 60.0)
                if age_min < RECENT_SL_PAIR_DECAY_MIN:
                    decay = max(0.0, 1.0 - (age_min / RECENT_SL_PAIR_DECAY_MIN))
                    base_drop = 0.16 if consec_sl == 1 else (0.28 if consec_sl == 2 else 0.38)
                    mult = round(max(0.55, 1.0 - base_drop * decay), 4)
                    pair_dir_brakes[key] = {
                        "consecSL": consec_sl,
                        "ageMin": round(age_min, 1),
                        "multiplier": mult,
                    }

        return global_consec_sl, regime_boost, pair_dir_brakes

    def run_live_inference_and_write_outputs(self) -> None:
        telemetry_path = self.files_dir / TELEMETRY_FILE
        pairs_data: List[Dict[str, Any]] = []
        server_dt: Optional[dt.datetime] = None
        tele_updated_utc: int = 0

        if telemetry_path.exists():
            try:
                with open(telemetry_path, "r", encoding="utf-8", errors="ignore") as f:
                    tele = json.load(f)
                pairs_data = tele.get("pairs") or []
                server_dt = parse_mt5_datetime(tele.get("serverTime") or "")
                tele_updated_utc = safe_int(tele.get("updatedAtUtc"), 0)
                if tele.get("serverOffsetSec") is not None:
                    self._cached_server_offset_sec = safe_int(tele.get("serverOffsetSec"), 0)
            except Exception as e:
                LOG.warning("Telemetry read skipped (%s)", e)

        now_utc = int(time.time())
        # Keep ref_dt strictly in Broker Server Time AND ticking smoothly even during quiet periods
        if self._cached_server_offset_sec is not None:
            ref_dt = dt.datetime.fromtimestamp(
                now_utc + self._cached_server_offset_sec, tz=dt.timezone.utc
            ).replace(tzinfo=None)
        elif server_dt is not None:
            elapsed_s = max(0, now_utc - tele_updated_utc) if tele_updated_utc > 0 else 0
            ref_dt = server_dt + dt.timedelta(seconds=elapsed_s)
        else:
            ref_dt = dt.datetime.now(dt.timezone.utc).replace(tzinfo=None)

        entry_hour = ref_dt.hour
        is_weekend = ref_dt.weekday() >= 5

        # Autonomous Threshold Calibration + Recent-SL Regime Brake
        global_consec_sl, regime_boost, pair_dir_brakes = self.compute_recent_sl_regime_brake(ref_dt)
        eff_thresh_min = min(AUTO_THRESH_MIN, self.min_win_prob)
        base_thresh = self.metrics.calibrated_threshold if self.model.trained else self.min_win_prob
        effective_min_prob = round(min(AUTO_THRESH_CEIL, max(eff_thresh_min, base_thresh + regime_boost)), 4)

        ready, blockers = self.is_ready_to_promote()
        effective_phase = "READY" if (self.metrics.phase != "WARMUP" and ready) else self.metrics.phase

        pair_preds: Dict[str, Dict[str, Any]] = {}
        advice_lines = [
            f"#META;{now_utc};{effective_phase};{self.metrics.sample_count};{MIN_TARGET_SAMPLES};"
            f"{self.metrics.cv_acc:.4f};{self.metrics.cv_auc:.4f};{self.metrics.baseline_wr:.4f};"
            f"{self.metrics.sim_filtered_wr:.4f};{self.shadow_stats.evaluated};"
            f"{self.shadow_stats.shadow_acc:.4f};{self.shadow_stats.wr_lift_pct:.2f};"
            f"{self.shadow_stats.net_pl_lift:.2f};{1 if ready else 0};{self.metrics.model_name};"
            f"{effective_min_prob:.4f};{global_consec_sl}"
        ]

        if pairs_data:
            X_batch: List[np.ndarray] = []
            batch_keys: List[Tuple[str, str]] = []
            for p in pairs_data:
                sym = (p.get("symbol") or "").strip()
                if not sym:
                    continue
                buy_score = safe_float(p.get("buyScore"), 50.0)
                sell_score = safe_float(p.get("sellScore"), 50.0)
                buy_meth = (p.get("buyMethod") or "TREND+FIBO").strip()
                sell_meth = (p.get("sellMethod") or "TREND+FIBO").strip()
                if buy_meth in ("", "-"):
                    buy_meth = "TREND+FIBO"
                if sell_meth in ("", "-"):
                    sell_meth = "TREND+FIBO"
                ema_dist = safe_float(p.get("emaDistAtr"), 0.65)
                wick_r = safe_float(p.get("wickRatio"), 0.30)
                rsi = safe_float(p.get("rsi"), 50.0)
                adx = safe_float(p.get("adx"), 22.0)
                atr_ratio = safe_float(p.get("atrRatio"), 1.0)
                spread_p = safe_float(p.get("spreadPips"), 2.0)
                news_bias_s = parse_news_bias_score(p.get("newsBiasScore"), p.get("newsBias"))
                in_news_w = bool(p.get("inNewsWindow", False))

                X_batch.append(
                    build_feature_vector(
                        sym,
                        "BUY",
                        buy_meth,
                        buy_score,
                        ema_dist,
                        rsi,
                        adx,
                        atr_ratio,
                        wick_r,
                        spread_p,
                        entry_hour,
                        is_weekend,
                        news_bias_score=news_bias_s,
                        in_news_window=in_news_w,
                    )
                )
                batch_keys.append((sym, "BUY"))
                X_batch.append(
                    build_feature_vector(
                        sym,
                        "SELL",
                        sell_meth,
                        sell_score,
                        ema_dist,
                        rsi,
                        adx,
                        atr_ratio,
                        wick_r,
                        spread_p,
                        entry_hour,
                        is_weekend,
                        news_bias_score=news_bias_s,
                        in_news_window=in_news_w,
                    )
                )
                batch_keys.append((sym, "SELL"))

            if X_batch:
                # Build live structure + method context per symbol for post-inference reversal guard
                pair_struct: Dict[str, Tuple[str, str, str, str]] = {}
                for p in pairs_data:
                    s_key = (p.get("symbol") or "").strip()
                    if s_key:
                        pair_struct[s_key] = (
                            (p.get("ltfStructure") or "").strip().upper(),
                            (p.get("fiboLabel") or "").strip().upper(),
                            normalize_method_family((p.get("buyMethod") or "").strip()),
                            normalize_method_family((p.get("sellMethod") or "").strip()),
                        )

                probs = self.model.predict_proba(np.vstack(X_batch))
                for (sym, side), prob in zip(batch_keys, probs.tolist()):
                    adj_prob = float(prob)
                    ltf_s, fibo_lbl, buy_m, sell_m = pair_struct.get(sym, ("", "", "", ""))
                    side_meth = buy_m if side == "BUY" else sell_m
                    is_counter_ltf = (side == "SELL" and ltf_s == "BULL") or (side == "BUY" and ltf_s == "BEAR")

                    # 1. Counter-LTF Structure Penalty (softer 0.88x for weekday/reversal methods so valid sweeps survive)
                    if is_counter_ltf:
                        if (not is_weekend) and (side_meth in REVERSAL_METHODS):
                            adj_prob *= 0.88
                        elif not is_weekend:
                            adj_prob *= 0.85
                        else:
                            adj_prob *= 0.78

                    # 2. Invalidated Fibo Swing Guard (deep >115% breach OR >105% + opposite LTF flip; preserves LIQ_SWEEP wicks)
                    if fibo_lbl:
                        parts_f = fibo_lbl.split()
                        if len(parts_f) >= 2:
                            f_dir = parts_f[0]
                            f_pct = safe_float(parts_f[1].rstrip("%"), 0.0)
                            same_swing = (side == "SELL" and f_dir == "DN") or (side == "BUY" and f_dir == "UP")
                            if same_swing and (f_pct > 115.0 or (f_pct > 105.0 and is_counter_ltf)):
                                adj_prob = min(adj_prob, 0.35)

                    # 3. Recent-SL Regime Brake: auto-penalize (symbol, direction) after recent SL streak
                    brake = pair_dir_brakes.get((sym, side))
                    if brake is not None:
                        adj_prob *= float(brake["multiplier"])

                    adj_prob = max(0.05, min(0.95, adj_prob))
                    entry = pair_preds.setdefault(sym, {})
                    entry[side] = round(adj_prob, 4)

                for sym, pred in pair_preds.items():
                    bp = pred.get("BUY", 0.5)
                    sp = pred.get("SELL", 0.5)
                    bv = "ALLOW" if (effective_phase == "WARMUP" or bp >= effective_min_prob) else "VETO"
                    sv = "ALLOW" if (effective_phase == "WARMUP" or sp >= effective_min_prob) else "VETO"
                    pred["buyVerdict"] = bv
                    pred["sellVerdict"] = sv
                    advice_lines.append(f"{sym};{bp:.4f};{sp:.4f};{bv};{sv}")

        self._cached_pair_predictions = pair_preds
        self._last_advice_write_utc = now_utc
        atomic_write_text(self.files_dir / ADVICE_FILE, "\n".join(advice_lines) + "\n")

        active_brakes_json = {
            f"{sym}:{side}": info for (sym, side), info in pair_dir_brakes.items()
        }
        report = {
            "updatedAtUtc": now_utc,
            "phase": effective_phase,
            "modelName": self.metrics.model_name,
            "lightgbmAvailable": HAS_LIGHTGBM,
            "minWinProb": effective_min_prob,
            "baseMinWinProb": self.min_win_prob,
            "calibratedThreshold": self.metrics.calibrated_threshold,
            "regimeBrake": {
                "globalConsecSL": global_consec_sl,
                "thresholdBoost": regime_boost,
                "activePairBrakes": active_brakes_json,
            },
            "training": {
                "sampleCount": self.metrics.sample_count,
                "targetSamples": MIN_TARGET_SAMPLES,
                "progressPct": round(min(100.0, (self.metrics.sample_count / MIN_TARGET_SAMPLES) * 100.0), 1),
                "wins": self.metrics.win_count,
                "losses": self.metrics.loss_count,
                "baselineWinRate": self.metrics.baseline_wr,
                "cvAccuracy": self.metrics.cv_acc,
                "cvRocAuc": self.metrics.cv_auc,
                "simFilteredWinRate": self.metrics.sim_filtered_wr,
                "simKeptRatio": self.metrics.sim_kept_ratio,
                "trainedAtUtc": self.metrics.trained_at_utc,
                "topFeatures": self.metrics.top_features,
            },
            "shadowAudit": {
                "totalLogged": self.shadow_stats.total_logged,
                "evaluated": self.shadow_stats.evaluated,
                "targetEvaluated": MIN_SHADOW_EVALUATED,
                "pending": self.shadow_stats.pending,
                "shadowAccuracy": self.shadow_stats.shadow_acc,
                "baselineWinRate": self.shadow_stats.baseline_wr,
                "filteredWinRate": self.shadow_stats.filtered_wr,
                "winRateLiftPct": self.shadow_stats.wr_lift_pct,
                "vetoedCount": self.shadow_stats.vetoed_count,
                "vetoedLossesSaved": self.shadow_stats.vetoed_losses_saved,
                "vetoedWinsMissed": self.shadow_stats.vetoed_wins_missed,
                "savedLossAmount": self.shadow_stats.saved_loss_amount,
                "missedWinAmount": self.shadow_stats.missed_win_amount,
                "netPlLift": self.shadow_stats.net_pl_lift,
            },
            "promotion": {
                "readyToPromote": ready,
                "pendingCriteria": blockers,
                "instruction": (
                    "Toggle ML Filter to ACTIVE via VPS Hub (MP_SFN_Control.json) or set InpMLShadowMode=false in EA."
                ),
            },
            "pairPredictions": pair_preds,
        }
        atomic_write_text(self.files_dir / REPORT_FILE, json.dumps(report, indent=2) + "\n")

    def tick(self, force_all: bool = False) -> None:
        journal_sig = self._file_sig(self.files_dir / JOURNAL_FILE)
        closed_sig = self._file_sig(self.files_dir / CLOSED_HISTORY_FILE)
        shadow_sig = self._file_sig(self.files_dir / SHADOW_LOG_FILE)
        tele_sig = self._file_sig(self.files_dir / TELEMETRY_FILE)

        need_retrain = force_all or (journal_sig != self._last_journal_sig)
        need_audit = force_all or need_retrain or (closed_sig != self._last_closed_sig) or (shadow_sig != self._last_shadow_sig)
        now_utc = int(time.time())
        need_infer = force_all or need_retrain or need_audit or (tele_sig != self._last_telemetry_sig) or (now_utc - self._last_advice_write_utc >= 20)

        if need_retrain:
            self._last_journal_sig = journal_sig
            self.train_and_validate()

        if need_audit:
            self._last_closed_sig = closed_sig
            self._last_shadow_sig = shadow_sig
            self.audit_shadow_predictions()

        if need_infer:
            self._last_telemetry_sig = tele_sig
            self.run_live_inference_and_write_outputs()


def main() -> int:
    parser = argparse.ArgumentParser(description="MT5 Hybrid Layer-2 Local ML Sidecar Engine")
    parser.add_argument("--files-dir", required=True, help="Path to MT5 MQL5/Files directory")
    parser.add_argument("--state-dir", default="./state", help="Path to persist ML model state")
    parser.add_argument("--poll-sec", type=float, default=2.0, help="Polling interval in seconds")
    parser.add_argument("--min-win-prob", type=float, default=DEFAULT_MIN_WIN_PROB, help="Win prob threshold")
    parser.add_argument("--once", action="store_true", help="Run a single train+audit+infer pass and exit")
    args = parser.parse_args()

    engine = MT5LocalMLEngine(
        files_dir=Path(args.files_dir),
        state_dir=Path(args.state_dir),
        min_win_prob=args.min_win_prob,
    )

    if args.once:
        engine.tick(force_all=True)
        return 0

    running = True

    def handle_sig(signum: int, _frame: Any) -> None:
        nonlocal running
        LOG.info("Received signal %d, shutting down cleanly...", signum)
        running = False

    signal.signal(signal.SIGTERM, handle_sig)
    signal.signal(signal.SIGINT, handle_sig)

    LOG.info(
        "Started MT5 Layer-2 Local ML Engine | files_dir=%s | lightgbm=%s | poll=%.1fs",
        args.files_dir,
        HAS_LIGHTGBM,
        args.poll_sec,
    )
    engine.tick(force_all=True)

    while running:
        try:
            engine.tick(force_all=False)
        except Exception as exc:
            LOG.exception("Unexpected error in ML engine loop: %s", exc)
        time.sleep(max(0.5, args.poll_sec))

    return 0


if __name__ == "__main__":
    sys.exit(main())
