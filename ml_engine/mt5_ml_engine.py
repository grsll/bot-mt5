#!/usr/bin/env python3
"""
MT5 Hybrid Layer-2 Local Machine Learning Engine (QUANT-CORE-3)
---------------------------------------------------------------
Sidecar service for MultiPair_SmartFiboNews_EA (v4.25+).
- Compact 3-model ensemble optimized for 2 vCPU / 4 GB RAM VPS:
  1. CatBoost Depth-3 (Symmetric Oblivious Trees)       [42%]
  2. LightGBM (Monotonic Leaf-wise GBDT)                [38%]
  3. Regularized L2 Logistic Regression (Linear anchor) [20%]
- Purged Chronological Walk-Forward Validation (strictly out-of-sample,
  setup-group isolated, time-purged to prevent future-to-past leakage).
- Leak-free Platt Scaling (Sigmoid Probability Calibration) with nested-OOF
  verification gate + Brier Score, Log Loss, ECE, and Reliability Diagram.
- Scheduled Periodic Retraining (weekly / min new trades) with Candidate vs
  Production evaluation gate, automatic previous-model backup, and rollback.
- Writes atomic MP_SFN_MLAdvice.csv (backward-compatible with EA v4.25) and
  MP_SFN_MLReport.json (full training, walk-forward, calibration, & registry audit).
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
import shutil
import signal
import sys
import time
import warnings
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

import numpy as np
from sklearn.linear_model import LogisticRegression
from sklearn.metrics import accuracy_score, brier_score_loss, log_loss, roc_auc_score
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

warnings.filterwarnings("ignore", category=UserWarning)

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [ML-L2] %(levelname)s %(message)s",
    datefmt="%Y-%m-%d %H:%M:%S",
)
LOG = logging.getLogger("mt5_ml_engine")

# Schema version for persisted production model artifacts (v2 = QUANT-CORE-3 + WF + Platt)
MODEL_SCHEMA_VERSION = 2

# File names inside MT5 MQL5/Files
JOURNAL_FILE = "MP_SFN_TradeJournal_v4.csv"
CLOSED_HISTORY_FILE = "MP_SFN_ClosedHistory.csv"
TELEMETRY_FILE = "MP_SFN_LiveTelemetry.json"
SHADOW_LOG_FILE = "MP_SFN_MLShadowLog.csv"
ADVICE_FILE = "MP_SFN_MLAdvice.csv"
REPORT_FILE = "MP_SFN_MLReport.json"
SHADOW_AUDIT_FILE = "MP_SFN_MLShadowAudit.csv"
RETRAIN_TRIGGER_FILE = "MP_SFN_MLRetrain.trigger"
ROLLBACK_TRIGGER_FILE = "MP_SFN_MLRollback.trigger"

# State / Registry artifacts inside state_dir
PROD_MODEL_FILE = "production_model.pkl"
PROD_META_FILE = "production_meta.json"
PREV_MODEL_FILE = "previous_production_model.pkl"
PREV_META_FILE = "previous_production_meta.json"
CAND_MODEL_FILE = "candidate_model.pkl"
CAND_META_FILE = "candidate_meta.json"
LEGACY_MODEL_FILE = "hybrid_ml_model.pkl"
SCHEDULER_STATE_FILE = "scheduler_state.json"
REGISTRY_HISTORY_FILE = "model_registry_history.jsonl"

# Lifecycle, Walk-Forward, Calibration & Promotion Thresholds
MIN_TRAIN_SAMPLES = 20
MIN_CLASS_SAMPLES = 4
MIN_TARGET_SAMPLES = 150
MIN_SHADOW_EVALUATED = 30
PROMOTE_MIN_CV_AUC = 0.56
PROMOTE_MAX_BRIER = 0.26
PROMOTE_MIN_SHADOW_LIFT_PCT = 2.0
DEFAULT_MIN_WIN_PROB = 0.58
AUTO_THRESH_MIN = 0.54
AUTO_THRESH_MAX = 0.68
AUTO_THRESH_CEIL = 0.70
AUTO_THRESH_MIN_KEPT_RATIO = 0.45

# Purged Walk-Forward & Platt Calibration Defaults
WF_MAX_SPLITS = 5
WF_MIN_OOS_SAMPLES = 10
WF_PURGE_GAP_MIN = 60.0
MIN_PLATT_SAMPLES = 30
MIN_PLATT_CLASS_SAMPLES = 5
MIN_NESTED_PLATT_PRIOR = 16

# Scheduled Retraining Defaults
DEFAULT_RETRAIN_INTERVAL_HOURS = 168.0  # 7 days (weekly)
DEFAULT_RETRAIN_MIN_NEW_SAMPLES = 20    # min new trades before weekly retrain
DEFAULT_RETRAIN_MAX_NEW_SAMPLES = 40    # safety valve during high-volume weeks (min 24h cooldown)
MIN_FAST_RETRAIN_COOLDOWN_HOURS = 24.0

# Autonomous Recent-SL Regime Brake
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


def prob_to_logit(probs: np.ndarray) -> np.ndarray:
    p = np.clip(np.asarray(probs, dtype=np.float64), 1e-4, 1.0 - 1e-4)
    return np.log(p / (1.0 - p))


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
    schema_version: int = MODEL_SCHEMA_VERSION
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
    # Walk-Forward & Calibration audit metrics
    validation_method: str = "PURGED_WALK_FORWARD"
    wf_folds: int = 0
    wf_oos_samples: int = 0
    wf_purged_rows: int = 0
    wf_purge_gap_min: float = WF_PURGE_GAP_MIN
    calibration_method: str = "RAW_SHRINKAGE"
    brier_score: float = 0.0
    raw_brier_score: float = 0.0
    log_loss: float = 0.0
    raw_log_loss: float = 0.0
    ece: float = 0.0
    platt_slope: float = 1.0
    platt_intercept: float = 0.0
    reliability_bins: List[Dict[str, Any]] = field(default_factory=list)
    train_elapsed_sec: float = 0.0

    @classmethod
    def from_dict(cls, data: Dict[str, Any]) -> "TrainingMetrics":
        valid_keys = {f.name for f in cls.__dataclass_fields__.values()}
        filtered = {k: v for k, v in data.items() if k in valid_keys}
        return cls(**filtered)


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


@dataclass
class SchedulerState:
    last_retrain_attempt_utc: int = 0
    last_retrain_attempt_samples: int = 0
    last_decision: str = "INIT"
    last_decision_reason: str = "Awaiting bootstrap training"
    retrain_count: int = 0
    promotion_count: int = 0
    rejection_count: int = 0
    rollback_count: int = 0

    @classmethod
    def from_dict(cls, data: Dict[str, Any]) -> "SchedulerState":
        valid_keys = {f.name for f in cls.__dataclass_fields__.values()}
        filtered = {k: v for k, v in data.items() if k in valid_keys}
        return cls(**filtered)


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
    """Combine linear time-decay with P/L-magnitude priority weighting (fold-local safe)."""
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


def build_setup_group_key(meta: Dict[str, Any], row_idx: int) -> str:
    ct = meta.get("closeDt")
    if isinstance(ct, dt.datetime):
        bucket = f"{ct.strftime('%Y%m%d_%H')}_{ct.minute // 20}"
    else:
        bucket = f"row_{row_idx}"
    return f"{meta.get('symbol', '')}|{meta.get('direction', '')}|{meta.get('method', '')}|{bucket}"


def build_purged_walk_forward_splits(
    meta_rows: List[Dict[str, Any]],
    y: np.ndarray,
    max_splits: int = WF_MAX_SPLITS,
    purge_gap_min: float = WF_PURGE_GAP_MIN,
) -> Tuple[List[Tuple[np.ndarray, np.ndarray]], int, float]:
    """
    Build strictly chronological expanding-window Walk-Forward splits with:
    1. Setup-group isolation (L1/L2 split rows of the same trade never straddle train/val).
    2. Time-based purging / embargo gap before each validation window.
    3. Strict future-to-past separation (max(tr_idx) < min(va_idx) always).
    """
    n = len(y)
    if n < MIN_TRAIN_SAMPLES + WF_MIN_OOS_SAMPLES:
        return [], 0, purge_gap_min

    group_keys = [build_setup_group_key(m, i) for i, m in enumerate(meta_rows)]

    # Build contiguous chronological setup blocks so adjacent L1/L2 rows stay atomic
    blocks: List[List[int]] = []
    for idx in range(n):
        if blocks and group_keys[blocks[-1][-1]] == group_keys[idx]:
            blocks[-1].append(idx)
        else:
            blocks.append([idx])

    # Find initial training end block with enough samples & both classes represented
    min_init_rows = max(MIN_TRAIN_SAMPLES, int(round(0.35 * n)))
    init_block_end = 0
    for min_cls_req in (MIN_CLASS_SAMPLES, 2):
        acc_rows = 0
        acc_wins = 0
        acc_losses = 0
        found = 0
        for b_idx, b_rows in enumerate(blocks):
            acc_rows += len(b_rows)
            b_w = int(np.sum(y[b_rows] == 1))
            acc_wins += b_w
            acc_losses += len(b_rows) - b_w
            if acc_rows >= min_init_rows and acc_wins >= min_cls_req and acc_losses >= min_cls_req:
                if (n - acc_rows) >= WF_MIN_OOS_SAMPLES:
                    found = b_idx + 1
                    break
        if found > 0:
            init_block_end = found
            break

    if init_block_end <= 0 or init_block_end >= len(blocks):
        return [], 0, purge_gap_min

    oos_blocks = blocks[init_block_end:]
    if len(oos_blocks) < 2:
        return [], 0, purge_gap_min

    # Choose 2..max_splits contiguous chronological validation folds
    n_folds = min(max_splits, max(2, len(oos_blocks) // 3))
    n_folds = min(n_folds, len(oos_blocks))

    # Partition oos_blocks as evenly as possible by row count
    fold_block_lists: List[List[int]] = [[] for _ in range(n_folds)]
    total_oos_rows = sum(len(b) for b in oos_blocks)
    target_per_fold = max(1.0, total_oos_rows / float(n_folds))
    cur_fold = 0
    cur_rows = 0
    for b_pos, b_rows in enumerate(oos_blocks):
        remaining_blocks = len(oos_blocks) - b_pos
        remaining_folds = n_folds - cur_fold
        if cur_fold < n_folds - 1 and cur_rows >= target_per_fold and remaining_blocks >= remaining_folds:
            cur_fold += 1
            cur_rows = 0
        fold_block_lists[cur_fold].extend(b_rows)
        cur_rows += len(b_rows)

    splits: List[Tuple[np.ndarray, np.ndarray]] = []
    total_purged = 0
    used_gaps: List[float] = []

    for va_list in fold_block_lists:
        if not va_list:
            continue
        va_idx = np.asarray(sorted(va_list), dtype=np.int32)
        val_start_idx = int(va_idx[0])
        val_groups = {group_keys[i] for i in va_idx}
        val_dts = [meta_rows[i].get("closeDt") for i in va_idx if isinstance(meta_rows[i].get("closeDt"), dt.datetime)]
        val_start_dt = min(val_dts) if val_dts else None

        # Candidate training rows strictly preceding val_start_idx and outside val_groups
        base_tr = [i for i in range(0, val_start_idx) if group_keys[i] not in val_groups]
        group_purged = val_start_idx - len(base_tr)

        chosen_tr: Optional[List[int]] = None
        chosen_gap = 0.0
        for gap_min in (purge_gap_min, 30.0, 15.0, 0.0):
            if gap_min > purge_gap_min:
                continue
            if gap_min > 0.0 and val_start_dt is not None:
                cand_tr = []
                for i in base_tr:
                    cdt = meta_rows[i].get("closeDt")
                    if isinstance(cdt, dt.datetime):
                        delta_min = (val_start_dt - cdt).total_seconds() / 60.0
                        if delta_min < gap_min:
                            continue
                    cand_tr.append(i)
            else:
                cand_tr = list(base_tr)

            if len(cand_tr) >= MIN_TRAIN_SAMPLES:
                y_tr = y[cand_tr]
                tr_w = int(np.sum(y_tr == 1))
                tr_l = len(y_tr) - tr_w
                if tr_w >= 2 and tr_l >= 2:
                    chosen_tr = cand_tr
                    chosen_gap = gap_min
                    break

        if chosen_tr is None:
            continue

        time_purged = len(base_tr) - len(chosen_tr)
        total_purged += group_purged + time_purged
        used_gaps.append(chosen_gap)
        splits.append((np.asarray(chosen_tr, dtype=np.int32), va_idx))

    eff_gap = float(min(used_gaps)) if used_gaps else purge_gap_min
    return splits, total_purged, eff_gap


def fit_platt_calibrator(
    raw_probs: np.ndarray,
    y_true: np.ndarray,
    min_samples: int = MIN_PLATT_SAMPLES,
    min_class: int = MIN_PLATT_CLASS_SAMPLES,
) -> Tuple[Optional[LogisticRegression], float, float]:
    """Fit regularized 1D Platt Scaling (Sigmoid calibration) on log-odds of raw probabilities."""
    n = len(y_true)
    if n < min_samples:
        return None, 1.0, 0.0
    wins = int(np.sum(y_true == 1))
    losses = n - wins
    if wins < min_class or losses < min_class:
        return None, 1.0, 0.0
    if float(np.std(raw_probs)) < 1e-5:
        return None, 1.0, 0.0

    try:
        logits = prob_to_logit(raw_probs).reshape(-1, 1)
        lr = LogisticRegression(C=1.0, solver="lbfgs", max_iter=200)
        lr.fit(logits, y_true)
        slope = float(lr.coef_[0][0])
        intercept = float(lr.intercept_[0])
        # Reject degenerate/inverted calibration (negative slope would flip probabilities)
        if not math.isfinite(slope) or not math.isfinite(intercept) or slope <= 0.05:
            return None, 1.0, 0.0
        return lr, slope, intercept
    except Exception as e:
        LOG.warning("Platt calibration fit skipped: %s", e)
        return None, 1.0, 0.0


def apply_platt_calibrator(calibrator: Optional[LogisticRegression], raw_probs: np.ndarray) -> np.ndarray:
    raw_arr = np.asarray(raw_probs, dtype=np.float64)
    if calibrator is None:
        return np.clip(raw_arr, 0.08, 0.92)
    logits = prob_to_logit(raw_arr).reshape(-1, 1)
    cal = np.asarray(calibrator.predict_proba(logits)[:, 1], dtype=np.float64)
    return np.clip(cal, 0.05, 0.95)


def compute_calibration_metrics(
    y_true: np.ndarray,
    probs: np.ndarray,
    n_bins: int = 5,
) -> Tuple[float, float, float, List[Dict[str, Any]]]:
    """Compute Brier Score, Log Loss, Expected Calibration Error (ECE), and Reliability bins."""
    n = len(y_true)
    if n == 0:
        return 0.0, 0.0, 0.0, []

    p = np.clip(np.asarray(probs, dtype=np.float64), 1e-6, 1.0 - 1e-6)
    y_arr = np.asarray(y_true, dtype=np.int32)

    brier = float(brier_score_loss(y_arr, p))
    ll = float(log_loss(y_arr, p, labels=[0, 1]))

    edges = np.linspace(0.0, 1.0, n_bins + 1)
    ece = 0.0
    rel_bins: List[Dict[str, Any]] = []
    for idx in range(n_bins):
        lo = float(edges[idx])
        hi = float(edges[idx + 1])
        if idx == n_bins - 1:
            mask = (p >= lo) & (p <= hi)
        else:
            mask = (p >= lo) & (p < hi)
        cnt = int(np.sum(mask))
        if cnt == 0:
            continue
        mean_pred = float(np.mean(p[mask]))
        actual_wr = float(np.mean(y_arr[mask]))
        ece += (cnt / n) * abs(actual_wr - mean_pred)
        rel_bins.append(
            {
                "range": f"{lo:.2f}-{hi:.2f}",
                "count": cnt,
                "meanPred": round(mean_pred, 4),
                "actualWr": round(actual_wr, 4),
            }
        )

    return round(brier, 4), round(ll, 4), round(ece, 4), rel_bins


class HybridEnsembleModel:
    """
    QUANT-CORE-3 (Compact 3-Model Calibrated Ensemble for 2 vCPU / 4 GB RAM VPS):
    1. CatBoost Depth-3 (Symmetric Oblivious Trees, seed 42)        [42%]
    2. LightGBM (Monotonic Leaf-wise GBDT)                          [38%]
    3. Regularized L2 Logistic Regression (Linear stability anchor) [20%]
    + Optional Leak-Free Platt Scaling (Sigmoid Calibration)
    """

    def __init__(self) -> None:
        self.schema_version = MODEL_SCHEMA_VERSION
        self.model_name = "WARMUP_PRIOR"
        self.prior_prob = 0.55
        self.submodels: List[Tuple[str, Any, float]] = []
        self.trained = False
        self.calibrator: Optional[LogisticRegression] = None
        self.calibration_method = "RAW_SHRINKAGE"
        self.platt_slope = 1.0
        self.platt_intercept = 0.0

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
        self.calibrator = None
        self.calibration_method = "RAW_SHRINKAGE"
        self.platt_slope = 1.0
        self.platt_intercept = 0.0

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

        # 1. CatBoost Depth-3 (Symmetric/Oblivious Decision Trees — strong on small tabular datasets)
        if HAS_CATBOOST and CatBoostClassifier is not None:
            try:
                cb = CatBoostClassifier(
                    iterations=100,
                    depth=3,
                    learning_rate=0.045,
                    l2_leaf_reg=4.0,
                    random_seed=42,
                    thread_count=1,
                    allow_writing_files=False,
                    verbose=False,
                )
                cb.fit(X, y, sample_weight=sw)
                fitted.append(("CAT3", cb, 0.42))
            except Exception as e:
                LOG.warning("CatBoost fit skipped: %s", e)

        # 2. LightGBM with Monotonic Constraints (fast, low RAM, domain-constrained)
        if HAS_LIGHTGBM and lgb is not None:
            try:
                min_child = max(4, min(16, n // 10))
                lgbm = lgb.LGBMClassifier(
                    n_estimators=80,
                    learning_rate=0.04,
                    num_leaves=7,
                    max_depth=3,
                    min_child_samples=min_child,
                    subsample=0.85,
                    subsample_freq=1,
                    colsample_bytree=0.85,
                    reg_alpha=0.6,
                    reg_lambda=2.0,
                    monotone_constraints=mono_vec,
                    n_jobs=1,
                    random_state=42,
                    verbose=-1,
                )
                lgbm.fit(X, y, sample_weight=sw)
                fitted.append(("LGBM", lgbm, 0.38))
            except Exception as e:
                LOG.warning("LightGBM fit skipped: %s", e)

        # 3. Regularized L2 Logistic Regression (linear calibration stability anchor)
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
        fitted.append(("LR", lr_pipe, 0.20))

        total_w = sum(w for _, _, w in fitted)
        self.submodels = [(tag, mdl, w / total_w) for tag, mdl, w in fitted]
        self.model_name = "QUANT-CORE-3" if len(self.submodels) == 3 else "+".join(tag for tag, _, _ in self.submodels)
        self.trained = True
        return self.model_name, self._extract_feature_importances()

    def set_platt_calibrator(
        self,
        calibrator: Optional[LogisticRegression],
        slope: float,
        intercept: float,
    ) -> None:
        if calibrator is not None and slope > 0.05:
            self.calibrator = calibrator
            self.calibration_method = "PLATT_SIGMOID"
            self.platt_slope = float(slope)
            self.platt_intercept = float(intercept)
        else:
            self.calibrator = None
            self.calibration_method = "RAW_SHRINKAGE"
            self.platt_slope = 1.0
            self.platt_intercept = 0.0

    def predict_raw_proba(self, X: np.ndarray) -> np.ndarray:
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
        return np.clip(probs, 0.02, 0.98)

    def predict_proba(self, X: np.ndarray) -> np.ndarray:
        raw_p = self.predict_raw_proba(X)
        if not self.trained:
            return np.clip(raw_p, 0.08, 0.92)
        if self.calibrator is not None:
            return apply_platt_calibrator(self.calibrator, raw_p)
        return np.clip(raw_p, 0.08, 0.92)

    def to_state_dict(self) -> Dict[str, Any]:
        """Serialize as a plain dict so unpickling never depends on __main__ module name."""
        return {
            "schema_version": self.schema_version,
            "model_name": self.model_name,
            "prior_prob": self.prior_prob,
            "submodels": self.submodels,
            "trained": self.trained,
            "calibrator": self.calibrator,
            "calibration_method": self.calibration_method,
            "platt_slope": self.platt_slope,
            "platt_intercept": self.platt_intercept,
        }

    @classmethod
    def from_state_dict(cls, payload: Any) -> Optional["HybridEnsembleModel"]:
        if isinstance(payload, cls):
            return payload if getattr(payload, "schema_version", 0) == MODEL_SCHEMA_VERSION else None
        if not isinstance(payload, dict) or payload.get("schema_version") != MODEL_SCHEMA_VERSION:
            return None
        mdl = cls()
        mdl.schema_version = int(payload["schema_version"])
        mdl.model_name = str(payload.get("model_name", "WARMUP_PRIOR"))
        mdl.prior_prob = float(payload.get("prior_prob", 0.55))
        mdl.submodels = list(payload.get("submodels") or [])
        mdl.trained = bool(payload.get("trained", False))
        mdl.calibrator = payload.get("calibrator")
        mdl.calibration_method = str(payload.get("calibration_method", "RAW_SHRINKAGE"))
        mdl.platt_slope = float(payload.get("platt_slope", 1.0))
        mdl.platt_intercept = float(payload.get("platt_intercept", 0.0))
        return mdl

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


def atomic_write_pickle(dest: Path, obj: Any) -> None:
    tmp = dest.with_suffix(dest.suffix + ".tmp")
    with open(tmp, "wb") as f:
        pickle.dump(obj, f)
    os.replace(tmp, dest)


def atomic_copy_file(src: Path, dest: Path) -> None:
    tmp = dest.with_suffix(dest.suffix + ".tmp")
    shutil.copy2(src, tmp)
    os.replace(tmp, dest)


class MT5LocalMLEngine:
    def __init__(
        self,
        files_dir: Path,
        state_dir: Path,
        min_win_prob: float = DEFAULT_MIN_WIN_PROB,
        retrain_interval_hours: float = DEFAULT_RETRAIN_INTERVAL_HOURS,
        retrain_min_new_samples: int = DEFAULT_RETRAIN_MIN_NEW_SAMPLES,
        retrain_max_new_samples: int = DEFAULT_RETRAIN_MAX_NEW_SAMPLES,
    ) -> None:
        self.files_dir = files_dir
        self.state_dir = state_dir
        self.min_win_prob = min_win_prob
        self.retrain_interval_hours = max(1.0, float(retrain_interval_hours))
        self.retrain_min_new_samples = max(1, int(retrain_min_new_samples))
        self.retrain_max_new_samples = max(self.retrain_min_new_samples, int(retrain_max_new_samples))
        self.state_dir.mkdir(parents=True, exist_ok=True)

        self.model = HybridEnsembleModel()
        self.metrics = TrainingMetrics()
        self.shadow_stats = ShadowAuditStats()
        self.scheduler_state = SchedulerState()
        self._production_loaded = False
        self._journal_sample_count = 0

        self._last_journal_sig: Tuple[int, int] = (0, 0)
        self._last_closed_sig: Tuple[int, int] = (0, 0)
        self._last_shadow_sig: Tuple[int, int] = (0, 0)
        self._last_telemetry_sig: Tuple[int, int] = (0, 0)
        self._last_advice_write_utc: int = 0
        self._cached_pair_predictions: Dict[str, Dict[str, Any]] = {}
        self._cached_server_offset_sec: Optional[int] = None
        self._cached_closed_setups_sig: Tuple[int, int] = (0, 0)
        self._cached_closed_setups: List[Dict[str, Any]] = []

        self._load_scheduler_state()
        self._load_production_state()

    @staticmethod
    def _file_sig(path: Path) -> Tuple[int, int]:
        try:
            st = path.stat()
            return (int(st.st_mtime_ns), int(st.st_size))
        except OSError:
            return (0, 0)

    def _load_scheduler_state(self) -> None:
        path = self.state_dir / SCHEDULER_STATE_FILE
        if not path.exists():
            return
        try:
            with open(path, "r", encoding="utf-8") as f:
                self.scheduler_state = SchedulerState.from_dict(json.load(f))
        except Exception as e:
            LOG.warning("Failed to load scheduler state: %s", e)

    def _save_scheduler_state(self) -> None:
        try:
            atomic_write_text(
                self.state_dir / SCHEDULER_STATE_FILE,
                json.dumps(asdict(self.scheduler_state), indent=2) + "\n",
            )
        except Exception as e:
            LOG.warning("Failed to save scheduler state: %s", e)

    def _append_registry_history(self, event: str, metrics: TrainingMetrics, reason: str) -> None:
        rec = {
            "timestampUtc": int(time.time()),
            "event": event,
            "modelName": metrics.model_name,
            "sampleCount": metrics.sample_count,
            "wfOosSamples": metrics.wf_oos_samples,
            "wfFolds": metrics.wf_folds,
            "wfAuc": metrics.cv_auc,
            "wfAcc": metrics.cv_acc,
            "brier": metrics.brier_score,
            "logLoss": metrics.log_loss,
            "ece": metrics.ece,
            "calibration": metrics.calibration_method,
            "threshold": metrics.calibrated_threshold,
            "reason": reason,
        }
        try:
            with open(self.state_dir / REGISTRY_HISTORY_FILE, "a", encoding="utf-8") as f:
                f.write(json.dumps(rec) + "\n")
        except Exception as e:
            LOG.warning("Failed to append registry history: %s", e)

    def _load_model_pair(self, model_path: Path, meta_path: Path) -> Tuple[Optional[HybridEnsembleModel], Optional[TrainingMetrics]]:
        if not model_path.exists() or not meta_path.exists():
            return None, None
        try:
            with open(meta_path, "r", encoding="utf-8") as f:
                meta = TrainingMetrics.from_dict(json.load(f))
            if meta.schema_version != MODEL_SCHEMA_VERSION:
                LOG.info(
                    "Stored model schema mismatch (found v%d, expected v%d) -> will re-bootstrap",
                    meta.schema_version,
                    MODEL_SCHEMA_VERSION,
                )
                return None, None
            with open(model_path, "rb") as f:
                raw_payload = pickle.load(f)
            mdl = HybridEnsembleModel.from_state_dict(raw_payload)
            if mdl is None:
                return None, None
            return mdl, meta
        except Exception as e:
            LOG.warning("Failed to load model artifact %s: %s", model_path.name, e)
            return None, None

    def _load_production_state(self) -> None:
        mdl, meta = self._load_model_pair(self.state_dir / PROD_MODEL_FILE, self.state_dir / PROD_META_FILE)
        if mdl is not None and meta is not None:
            self.model = mdl
            self.metrics = meta
            self._production_loaded = True
            LOG.info(
                "Loaded persisted production model: %s | N=%d | WF AUC=%.3f Brier=%.4f Cal=%s | trainedAt=%d",
                meta.model_name,
                meta.sample_count,
                meta.cv_auc,
                meta.brier_score,
                meta.calibration_method,
                meta.trained_at_utc,
            )
            return

        # Automatic fallback to previous backup if active production file is missing/corrupted
        prev_mdl, prev_meta = self._load_model_pair(self.state_dir / PREV_MODEL_FILE, self.state_dir / PREV_META_FILE)
        if prev_mdl is not None and prev_meta is not None:
            self.model = prev_mdl
            self.metrics = prev_meta
            self._production_loaded = True
            self._persist_production_artifacts(prev_mdl, prev_meta)
            LOG.warning("Active production model invalid -> automatically restored previous backup (%s, N=%d)", prev_meta.model_name, prev_meta.sample_count)
            self._append_registry_history("AUTO_ROLLBACK_STARTUP", prev_meta, "Active production artifact missing/corrupted")

    def _persist_production_artifacts(self, mdl: HybridEnsembleModel, meta: TrainingMetrics) -> None:
        prod_mdl_p = self.state_dir / PROD_MODEL_FILE
        prod_meta_p = self.state_dir / PROD_META_FILE
        atomic_write_pickle(prod_mdl_p, mdl.to_state_dict())
        atomic_write_text(prod_meta_p, json.dumps(asdict(meta), indent=2) + "\n")
        # Sync legacy filename for backward compatibility with any external inspection script
        try:
            atomic_copy_file(prod_mdl_p, self.state_dir / LEGACY_MODEL_FILE)
        except Exception as e:
            LOG.warning("Failed to sync legacy model copy: %s", e)

    def _backup_production_to_previous(self) -> bool:
        prod_mdl_p = self.state_dir / PROD_MODEL_FILE
        prod_meta_p = self.state_dir / PROD_META_FILE
        if not prod_mdl_p.exists() or not prod_meta_p.exists():
            return False
        try:
            atomic_copy_file(prod_mdl_p, self.state_dir / PREV_MODEL_FILE)
            atomic_copy_file(prod_meta_p, self.state_dir / PREV_META_FILE)
            return True
        except Exception as e:
            LOG.warning("Failed to backup current production model: %s", e)
            return False

    def rollback_to_previous_model(self, reason: str = "Manual rollback") -> bool:
        prev_mdl_p = self.state_dir / PREV_MODEL_FILE
        prev_meta_p = self.state_dir / PREV_META_FILE
        prev_mdl, prev_meta = self._load_model_pair(prev_mdl_p, prev_meta_p)
        if prev_mdl is None or prev_meta is None:
            LOG.error("Rollback failed: no valid previous_production model backup found in %s", self.state_dir)
            return False

        self.model = prev_mdl
        self.metrics = prev_meta
        self._production_loaded = True
        self._persist_production_artifacts(prev_mdl, prev_meta)
        now_utc = int(time.time())
        self.scheduler_state.rollback_count += 1
        self.scheduler_state.last_decision = "ROLLBACK"
        self.scheduler_state.last_decision_reason = reason
        self.scheduler_state.last_retrain_attempt_utc = now_utc
        self._save_scheduler_state()
        self._append_registry_history("ROLLBACK", prev_meta, reason)
        LOG.warning(
            "ROLLBACK COMPLETE: Restored %s (N=%d, WF AUC=%.3f, Brier=%.4f) | reason=%s",
            prev_meta.model_name,
            prev_meta.sample_count,
            prev_meta.cv_auc,
            prev_meta.brier_score,
            reason,
        )
        return True

    def load_journal_dataset(self) -> Tuple[np.ndarray, np.ndarray, List[Dict[str, Any]]]:
        journal_path = self.files_dir / JOURNAL_FILE
        if not journal_path.exists():
            return np.empty((0, len(feature_names()))), np.empty((0,), dtype=np.int32), []

        records: List[Tuple[dt.datetime, int, np.ndarray, int, Dict[str, Any]]] = []
        seen_keys = set()

        with open(journal_path, "r", encoding="utf-8", errors="ignore") as f:
            reader = csv.DictReader(f, delimiter=";")
            for row_idx, row in enumerate(reader):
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
                meta = {
                    "closeTime": close_time_str,
                    "closeDt": parsed_dt,
                    "symbol": sym,
                    "direction": direction,
                    "method": method,
                    "netPL": net_pl,
                    "label": label,
                }
                sort_dt = parsed_dt if parsed_dt is not None else dt.datetime.min
                records.append((sort_dt, row_idx, vec, label, meta))

        if not records:
            return np.empty((0, len(feature_names()))), np.empty((0,), dtype=np.int32), []

        # Enforce strict chronological order for Purged Walk-Forward Validation
        records.sort(key=lambda r: (r[0], r[1]))
        X_rows = [r[2] for r in records]
        y_rows = [r[3] for r in records]
        meta_rows = [r[4] for r in records]
        return np.vstack(X_rows), np.asarray(y_rows, dtype=np.int32), meta_rows

    def _count_journal_samples(self) -> int:
        journal_path = self.files_dir / JOURNAL_FILE
        if not journal_path.exists():
            return 0
        seen_keys = set()
        count = 0
        try:
            with open(journal_path, "r", encoding="utf-8", errors="ignore") as f:
                reader = csv.DictReader(f, delimiter=";")
                for row in reader:
                    sym = (row.get("Symbol") or "").strip()
                    direction = (row.get("Direction") or "").strip().upper()
                    if not sym or direction not in ("BUY", "SELL"):
                        continue
                    dedup_key = (
                        (row.get("CloseTime") or "").strip(),
                        sym,
                        direction,
                        (row.get("OpenPrice") or "").strip(),
                        (row.get("ClosePrice") or "").strip(),
                    )
                    if dedup_key in seen_keys:
                        continue
                    seen_keys.add(dedup_key)
                    net_pl = safe_float(row.get("NetPL"), 0.0)
                    reason = (row.get("ExitReason") or "").strip().upper()
                    if reason == "MANUAL" and abs(net_pl) < 1e-6:
                        continue
                    count += 1
        except Exception as e:
            LOG.warning("Journal row count failed: %s", e)
            return self._journal_sample_count
        return count

    def should_trigger_retrain(self, now_utc: int, journal_samples: int, force_retrain: bool = False) -> Tuple[bool, str]:
        if force_retrain:
            return True, "Forced retrain requested"

        if not self._production_loaded:
            return True, "Bootstrap initial v2 production model"

        # If currently in WARMUP_PRIOR and dataset just became trainable, bootstrap once
        if not self.model.trained and journal_samples >= MIN_TRAIN_SAMPLES:
            ref_n = max(self.metrics.sample_count, self.scheduler_state.last_retrain_attempt_samples)
            if journal_samples > ref_n:
                return True, f"Warmup-to-trained bootstrap (N={journal_samples})"

        ref_samples = max(self.metrics.sample_count, self.scheduler_state.last_retrain_attempt_samples)
        new_samples = max(0, journal_samples - ref_samples)
        ref_utc = max(self.metrics.trained_at_utc, self.scheduler_state.last_retrain_attempt_utc)
        elapsed_hours = ((now_utc - ref_utc) / 3600.0) if ref_utc > 0 else 9999.0

        # Policy 1: Scheduled weekly (or configured interval) retrain with min new samples
        if new_samples >= self.retrain_min_new_samples and elapsed_hours >= self.retrain_interval_hours:
            return (
                True,
                f"Scheduled periodic retrain (+{new_samples} new trades, {elapsed_hours:.1f}h >= {self.retrain_interval_hours:.0f}h)",
            )

        # Policy 2: High-activity safety valve (at most once per 24h when many trades accumulate)
        if new_samples >= self.retrain_max_new_samples and elapsed_hours >= MIN_FAST_RETRAIN_COOLDOWN_HOURS:
            return (
                True,
                f"Sample-cap retrain (+{new_samples} >= {self.retrain_max_new_samples} new trades, {elapsed_hours:.1f}h elapsed)",
            )

        return False, f"Waiting (+{new_samples}/{self.retrain_min_new_samples} trades, {elapsed_hours:.1f}h/{self.retrain_interval_hours:.0f}h)"

    def evaluate_candidate_promotion(
        self,
        cand_model: HybridEnsembleModel,
        cand_metrics: TrainingMetrics,
    ) -> Tuple[bool, str]:
        """Decide whether a newly trained candidate should replace the active production model."""
        if not self._production_loaded or self.metrics.trained_at_utc == 0:
            return True, "BOOTSTRAP_PROMOTE (no prior v2 production model)"

        if not cand_model.trained:
            if not self.model.trained:
                return True, "WARMUP_UPDATE (insufficient samples for model training)"
            return False, "REJECT (candidate fell back to WARMUP_PRIOR while production is trained)"

        if not self.model.trained and cand_model.trained:
            return True, "PROMOTE (upgraded from WARMUP_PRIOR to trained model)"

        prod = self.metrics
        # Guard 1: Reject clear simultaneous degradation in both discrimination (AUC) and probability quality (Brier)
        if (
            prod.wf_oos_samples >= WF_MIN_OOS_SAMPLES
            and cand_metrics.wf_oos_samples >= WF_MIN_OOS_SAMPLES
            and cand_metrics.brier_score > prod.brier_score + 0.035
            and cand_metrics.cv_auc < prod.cv_auc - 0.03
        ):
            return (
                False,
                f"REJECT (OOS regression: Brier {cand_metrics.brier_score:.4f} vs {prod.brier_score:.4f}, AUC {cand_metrics.cv_auc:.3f} vs {prod.cv_auc:.3f})",
            )

        # Guard 2: Reject severe Log Loss blow-up
        if (
            prod.log_loss > 0.0
            and cand_metrics.log_loss > 0.0
            and cand_metrics.log_loss > prod.log_loss + 0.12
        ):
            return (
                False,
                f"REJECT (LogLoss blowup: {cand_metrics.log_loss:.4f} vs prod {prod.log_loss:.4f})",
            )

        # Guard 3: Reject sub-random AUC collapse when current production has positive edge
        if (
            prod.wf_oos_samples >= WF_MIN_OOS_SAMPLES
            and cand_metrics.wf_oos_samples >= WF_MIN_OOS_SAMPLES
            and prod.cv_auc >= 0.53
            and cand_metrics.cv_auc < 0.48
        ):
            return (
                False,
                f"REJECT (WF AUC collapsed to {cand_metrics.cv_auc:.3f} vs prod {prod.cv_auc:.3f})",
            )

        return (
            True,
            f"PROMOTE (N={cand_metrics.sample_count}, WF AUC={cand_metrics.cv_auc:.3f}, Brier={cand_metrics.brier_score:.4f}, LogLoss={cand_metrics.log_loss:.4f})",
        )

    def train_and_evaluate_candidate(self) -> Tuple[HybridEnsembleModel, TrainingMetrics]:
        t0 = time.monotonic()
        X, y, meta_rows = self.load_journal_dataset()
        n = len(y)
        self._journal_sample_count = n
        wins = int(np.sum(y == 1)) if n > 0 else 0
        losses = int(np.sum(y == 0)) if n > 0 else 0
        baseline_wr = (wins / n) if n > 0 else 0.0

        now_utc = int(time.time())
        cand_model = HybridEnsembleModel()
        full_weights = compute_sample_weights(meta_rows)
        model_name, top_feats = cand_model.fit(X, y, sample_weight=full_weights)

        wf_acc = 0.0
        wf_auc = 0.5
        sim_filtered_wr = baseline_wr
        sim_kept_ratio = 1.0
        eff_thresh_min = min(AUTO_THRESH_MIN, self.min_win_prob)
        calibrated_thresh = self.min_win_prob
        net_pls = np.asarray([safe_float(m.get("netPL"), 0.0) for m in meta_rows], dtype=np.float64)

        wf_folds = 0
        wf_oos_samples = 0
        wf_purged_rows = 0
        wf_purge_gap_min = WF_PURGE_GAP_MIN
        brier_score = 0.0
        raw_brier_score = 0.0
        ll_score = 0.0
        raw_ll_score = 0.0
        ece_score = 0.0
        rel_bins: List[Dict[str, Any]] = []
        cal_method = "RAW_SHRINKAGE"
        platt_slope = 1.0
        platt_intercept = 0.0

        min_cls = min(wins, losses)
        if cand_model.trained and min_cls >= MIN_CLASS_SAMPLES:
            splits, wf_purged_rows, wf_purge_gap_min = build_purged_walk_forward_splits(
                meta_rows,
                y,
                max_splits=WF_MAX_SPLITS,
                purge_gap_min=WF_PURGE_GAP_MIN,
            )
            wf_folds = len(splits)

            if wf_folds >= 2:
                oof_raw_probs = np.zeros(n, dtype=np.float64)
                oof_nested_cal_probs = np.zeros(n, dtype=np.float64)
                oof_mask = np.zeros(n, dtype=bool)
                nested_cal_mask = np.zeros(n, dtype=bool)

                prior_oof_indices: List[int] = []
                for tr_idx, va_idx in splits:
                    # Compute sample weights strictly inside the training fold (no future P/L median leakage)
                    tr_meta = [meta_rows[int(i)] for i in tr_idx]
                    tr_weights = compute_sample_weights(tr_meta)
                    fold_model = HybridEnsembleModel()
                    fold_model.fit(X[tr_idx], y[tr_idx], sample_weight=tr_weights)
                    fold_raw = fold_model.predict_raw_proba(X[va_idx])
                    oof_raw_probs[va_idx] = fold_raw
                    oof_mask[va_idx] = True

                    # Leak-free nested Platt evaluation: fit calibrator ONLY on earlier OOF folds
                    if len(prior_oof_indices) >= MIN_NESTED_PLATT_PRIOR:
                        p_idx = np.asarray(prior_oof_indices, dtype=np.int32)
                        nested_lr, nested_slope, _ = fit_platt_calibrator(
                            oof_raw_probs[p_idx],
                            y[p_idx],
                            min_samples=MIN_NESTED_PLATT_PRIOR,
                            min_class=3,
                        )
                        if nested_lr is not None and nested_slope > 0.05:
                            oof_nested_cal_probs[va_idx] = apply_platt_calibrator(nested_lr, fold_raw)
                            nested_cal_mask[va_idx] = True
                        else:
                            oof_nested_cal_probs[va_idx] = np.clip(fold_raw, 0.08, 0.92)
                    else:
                        oof_nested_cal_probs[va_idx] = np.clip(fold_raw, 0.08, 0.92)

                    prior_oof_indices.extend(int(i) for i in va_idx)

                wf_oos_samples = int(np.sum(oof_mask))
                if wf_oos_samples >= WF_MIN_OOS_SAMPLES:
                    y_oos = y[oof_mask]
                    raw_oos = np.clip(oof_raw_probs[oof_mask], 0.08, 0.92)
                    pl_oos = net_pls[oof_mask]
                    oos_baseline_wr = float(np.mean(y_oos))

                    raw_brier_score, raw_ll_score, raw_ece, raw_bins = compute_calibration_metrics(y_oos, raw_oos)

                    # Self-verifying Platt Scaling gate:
                    # 1) Fit candidate Platt calibrator on all chronological OOS raw predictions
                    # 2) Verify on leak-free nested-OOF subset that Platt does not degrade LogLoss/Brier
                    prod_platt, p_slope, p_intercept = fit_platt_calibrator(
                        oof_raw_probs[oof_mask],
                        y_oos,
                        min_samples=MIN_PLATT_SAMPLES,
                        min_class=MIN_PLATT_CLASS_SAMPLES,
                    )

                    accept_platt = False
                    if prod_platt is not None:
                        nested_cnt = int(np.sum(nested_cal_mask))
                        if nested_cnt >= 10 and len(np.unique(y[nested_cal_mask])) >= 2:
                            nb_raw, nll_raw, _, _ = compute_calibration_metrics(
                                y[nested_cal_mask], np.clip(oof_raw_probs[nested_cal_mask], 0.08, 0.92)
                            )
                            nb_cal, nll_cal, _, _ = compute_calibration_metrics(
                                y[nested_cal_mask], oof_nested_cal_probs[nested_cal_mask]
                            )
                            # Accept Platt if it improves or preserves probability quality on unseen nested folds
                            if (nll_cal <= nll_raw + 0.02) and (nb_cal <= nb_raw + 0.01):
                                accept_platt = True
                        else:
                            # Fallback check when too few nested folds exist yet: ensure in-OOF Brier & LogLoss strictly improve
                            cal_oos_check = apply_platt_calibrator(prod_platt, oof_raw_probs[oof_mask])
                            cb_chk, cll_chk, _, _ = compute_calibration_metrics(y_oos, cal_oos_check)
                            if (cll_chk < raw_ll_score) and (cb_chk <= raw_brier_score):
                                accept_platt = True

                    if accept_platt and prod_platt is not None:
                        cand_model.set_platt_calibrator(prod_platt, p_slope, p_intercept)
                        cal_method = "PLATT_SIGMOID"
                        platt_slope = round(p_slope, 4)
                        platt_intercept = round(p_intercept, 4)
                        # Use honest nested-OOF calibrated probabilities where available for threshold & metrics
                        eval_oos_probs = np.where(
                            nested_cal_mask[oof_mask],
                            oof_nested_cal_probs[oof_mask],
                            apply_platt_calibrator(prod_platt, oof_raw_probs[oof_mask]),
                        )
                        brier_score, ll_score, ece_score, rel_bins = compute_calibration_metrics(y_oos, eval_oos_probs)
                    else:
                        eval_oos_probs = raw_oos
                        brier_score, ll_score, ece_score, rel_bins = raw_brier_score, raw_ll_score, raw_ece, raw_bins

                    try:
                        if len(np.unique(y_oos)) >= 2:
                            wf_auc = float(roc_auc_score(y_oos, eval_oos_probs))
                    except Exception:
                        wf_auc = 0.5

                    # Auto-Threshold Selection on strictly out-of-sample Walk-Forward predictions
                    med_abs_pl = max(1e-6, float(np.median(np.abs(pl_oos))))
                    best_obj = -1e18
                    best_t: Optional[float] = None
                    min_kept_n = max(6, int(round(0.35 * wf_oos_samples)))
                    cands = sorted(set([round(eff_thresh_min, 2), 0.54, 0.56, 0.58, 0.60, 0.62, 0.64, 0.66, 0.68]))
                    for t_cand in cands:
                        if t_cand < eff_thresh_min - 1e-9 or t_cand > AUTO_THRESH_MAX + 1e-9:
                            continue
                        mask = eval_oos_probs >= t_cand
                        k_cnt = int(np.sum(mask))
                        k_ratio = k_cnt / float(wf_oos_samples)
                        if k_cnt < min_kept_n or k_ratio < AUTO_THRESH_MIN_KEPT_RATIO:
                            continue
                        k_wr = float(np.mean(y_oos[mask]))
                        norm_pl = float(np.sum(pl_oos[mask])) / med_abs_pl
                        obj = norm_pl + 0.80 * (k_wr - oos_baseline_wr) * k_cnt
                        if obj > best_obj:
                            best_obj = obj
                            best_t = t_cand

                    calibrated_thresh = float(best_t) if best_t is not None else float(eff_thresh_min)
                    oos_preds = (eval_oos_probs >= calibrated_thresh).astype(np.int32)
                    wf_acc = float(accuracy_score(y_oos, oos_preds))

                    kept_mask = eval_oos_probs >= calibrated_thresh
                    kept_cnt = int(np.sum(kept_mask))
                    if kept_cnt > 0:
                        sim_filtered_wr = float(np.mean(y_oos[kept_mask]))
                        sim_kept_ratio = float(kept_cnt / float(wf_oos_samples))
                    else:
                        sim_filtered_wr = 0.0
                        sim_kept_ratio = 0.0

        phase = "SHADOW" if cand_model.trained else "WARMUP"
        elapsed_sec = round(time.monotonic() - t0, 3)

        cand_metrics = TrainingMetrics(
            schema_version=MODEL_SCHEMA_VERSION,
            phase=phase,
            model_name=model_name,
            sample_count=n,
            win_count=wins,
            loss_count=losses,
            baseline_wr=round(baseline_wr, 4),
            cv_acc=round(wf_acc, 4),
            cv_auc=round(wf_auc, 4),
            sim_filtered_wr=round(sim_filtered_wr, 4),
            sim_kept_ratio=round(sim_kept_ratio, 4),
            calibrated_threshold=round(calibrated_thresh, 4),
            trained_at_utc=now_utc,
            top_features=[{"feature": k, "importance": v} for k, v in top_feats],
            validation_method="PURGED_WALK_FORWARD",
            wf_folds=wf_folds,
            wf_oos_samples=wf_oos_samples,
            wf_purged_rows=wf_purged_rows,
            wf_purge_gap_min=round(wf_purge_gap_min, 1),
            calibration_method=cal_method,
            brier_score=brier_score,
            raw_brier_score=raw_brier_score,
            log_loss=ll_score,
            raw_log_loss=raw_ll_score,
            ece=ece_score,
            platt_slope=platt_slope,
            platt_intercept=platt_intercept,
            reliability_bins=rel_bins,
            train_elapsed_sec=elapsed_sec,
        )
        return cand_model, cand_metrics

    def run_scheduled_retrain_cycle(self, trigger_reason: str) -> bool:
        """Train candidate model, persist candidate artifact, run promotion gate, backup & promote if passed."""
        LOG.info("Starting candidate retraining cycle | trigger=%s", trigger_reason)
        cand_model, cand_metrics = self.train_and_evaluate_candidate()

        # Always persist latest candidate artifact for inspection/audit
        try:
            atomic_write_pickle(self.state_dir / CAND_MODEL_FILE, cand_model.to_state_dict())
            atomic_write_text(self.state_dir / CAND_META_FILE, json.dumps(asdict(cand_metrics), indent=2) + "\n")
        except Exception as e:
            LOG.warning("Failed to persist candidate artifact: %s", e)

        promote, decision_reason = self.evaluate_candidate_promotion(cand_model, cand_metrics)
        now_utc = int(time.time())
        self.scheduler_state.retrain_count += 1
        self.scheduler_state.last_retrain_attempt_utc = now_utc
        self.scheduler_state.last_retrain_attempt_samples = cand_metrics.sample_count

        if promote:
            backed_up = self._backup_production_to_previous()
            self.model = cand_model
            self.metrics = cand_metrics
            self._production_loaded = True
            self._persist_production_artifacts(cand_model, cand_metrics)

            self.scheduler_state.promotion_count += 1
            self.scheduler_state.last_decision = "PROMOTED"
            self.scheduler_state.last_decision_reason = f"{decision_reason} (backup={'yes' if backed_up else 'none'})"
            self._save_scheduler_state()
            self._append_registry_history("PROMOTED", cand_metrics, decision_reason)

            LOG.info(
                "PROMOTED %s | phase=%s | N=%d (OOS=%d, folds=%d, purged=%d) | WF Acc=%.1f%% AUC=%.3f | Brier=%.4f (raw=%.4f) LL=%.4f ECE=%.4f Cal=%s | Thresh=%.2f | SimWR=%.1f%% (kept=%.0f%%) | %.2fs",
                cand_metrics.model_name,
                cand_metrics.phase,
                cand_metrics.sample_count,
                cand_metrics.wf_oos_samples,
                cand_metrics.wf_folds,
                cand_metrics.wf_purged_rows,
                cand_metrics.cv_acc * 100.0,
                cand_metrics.cv_auc,
                cand_metrics.brier_score,
                cand_metrics.raw_brier_score,
                cand_metrics.log_loss,
                cand_metrics.ece,
                cand_metrics.calibration_method,
                cand_metrics.calibrated_threshold,
                cand_metrics.sim_filtered_wr * 100.0,
                cand_metrics.sim_kept_ratio * 100.0,
                cand_metrics.train_elapsed_sec,
            )
            return True

        # Candidate rejected -> keep active production model untouched
        self.scheduler_state.rejection_count += 1
        self.scheduler_state.last_decision = "REJECTED"
        self.scheduler_state.last_decision_reason = decision_reason
        self._save_scheduler_state()
        self._append_registry_history("REJECTED", cand_metrics, decision_reason)

        LOG.warning(
            "CANDIDATE REJECTED (production unchanged) | %s | Cand WF AUC=%.3f Brier=%.4f LL=%.4f (%.2fs)",
            decision_reason,
            cand_metrics.cv_auc,
            cand_metrics.brier_score,
            cand_metrics.log_loss,
            cand_metrics.train_elapsed_sec,
        )
        return False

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
            reasons.append(f"wf_auc {self.metrics.cv_auc:.3f}<{PROMOTE_MIN_CV_AUC:.2f}")
        if self.metrics.brier_score > 0.0 and self.metrics.brier_score > PROMOTE_MAX_BRIER:
            reasons.append(f"brier {self.metrics.brier_score:.4f}>{PROMOTE_MAX_BRIER:.2f}")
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
        ref_samples = max(self.metrics.sample_count, self.scheduler_state.last_retrain_attempt_samples)
        pending_new_samples = max(0, self._journal_sample_count - ref_samples)
        ref_utc = max(self.metrics.trained_at_utc, self.scheduler_state.last_retrain_attempt_utc)
        hours_since_train = round(((now_utc - ref_utc) / 3600.0), 2) if ref_utc > 0 else 0.0
        has_rollback_backup = (self.state_dir / PREV_MODEL_FILE).exists() and (self.state_dir / PREV_META_FILE).exists()

        report = {
            "updatedAtUtc": now_utc,
            "phase": effective_phase,
            "modelName": self.metrics.model_name,
            "lightgbmAvailable": HAS_LIGHTGBM,
            "catboostAvailable": HAS_CATBOOST,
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
                "trainElapsedSec": self.metrics.train_elapsed_sec,
                "topFeatures": self.metrics.top_features,
            },
            "validation": {
                "method": self.metrics.validation_method,
                "folds": self.metrics.wf_folds,
                "oosSamples": self.metrics.wf_oos_samples,
                "purgedRows": self.metrics.wf_purged_rows,
                "purgeGapMin": self.metrics.wf_purge_gap_min,
            },
            "calibration": {
                "method": self.metrics.calibration_method,
                "brierScore": self.metrics.brier_score,
                "rawBrierScore": self.metrics.raw_brier_score,
                "logLoss": self.metrics.log_loss,
                "rawLogLoss": self.metrics.raw_log_loss,
                "ece": self.metrics.ece,
                "plattSlope": self.metrics.platt_slope,
                "plattIntercept": self.metrics.platt_intercept,
                "reliabilityBins": self.metrics.reliability_bins,
            },
            "scheduler": {
                "retrainIntervalHours": self.retrain_interval_hours,
                "minNewSamples": self.retrain_min_new_samples,
                "maxNewSamples": self.retrain_max_new_samples,
                "journalSampleCount": self._journal_sample_count,
                "newSamplesPending": pending_new_samples,
                "hoursSinceLastAttempt": hours_since_train,
                "lastDecision": self.scheduler_state.last_decision,
                "lastDecisionReason": self.scheduler_state.last_decision_reason,
                "retrainCount": self.scheduler_state.retrain_count,
                "promotionCount": self.scheduler_state.promotion_count,
                "rejectionCount": self.scheduler_state.rejection_count,
                "rollbackCount": self.scheduler_state.rollback_count,
                "rollbackBackupAvailable": has_rollback_backup,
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

    def tick(self, force_all: bool = False, force_retrain: bool = False) -> None:
        now_utc = int(time.time())

        # Handle runtime rollback / manual retrain trigger files (zero-downtime operator controls)
        rollback_trigger = self.files_dir / ROLLBACK_TRIGGER_FILE
        if rollback_trigger.exists():
            try:
                rollback_trigger.unlink()
            except OSError:
                pass
            if self.rollback_to_previous_model(reason="Operator trigger file MP_SFN_MLRollback.trigger"):
                force_all = True

        retrain_trigger = self.files_dir / RETRAIN_TRIGGER_FILE
        if retrain_trigger.exists():
            try:
                retrain_trigger.unlink()
            except OSError:
                pass
            force_retrain = True

        journal_sig = self._file_sig(self.files_dir / JOURNAL_FILE)
        closed_sig = self._file_sig(self.files_dir / CLOSED_HISTORY_FILE)
        shadow_sig = self._file_sig(self.files_dir / SHADOW_LOG_FILE)
        tele_sig = self._file_sig(self.files_dir / TELEMETRY_FILE)

        journal_changed = journal_sig != self._last_journal_sig
        if force_all or force_retrain or journal_changed:
            self._last_journal_sig = journal_sig
            self._journal_sample_count = self._count_journal_samples()

        need_retrain, retrain_reason = self.should_trigger_retrain(
            now_utc=now_utc,
            journal_samples=self._journal_sample_count,
            force_retrain=force_retrain,
        )

        if journal_changed and not need_retrain:
            LOG.info("Journal updated (N=%d) -> skipping retrain (%s)", self._journal_sample_count, retrain_reason)

        retrained = False
        if need_retrain:
            self.run_scheduled_retrain_cycle(trigger_reason=retrain_reason)
            retrained = True

        need_audit = (
            force_all
            or retrained
            or (closed_sig != self._last_closed_sig)
            or (shadow_sig != self._last_shadow_sig)
        )
        need_infer = (
            force_all
            or retrained
            or journal_changed
            or need_audit
            or (tele_sig != self._last_telemetry_sig)
            or (now_utc - self._last_advice_write_utc >= 20)
        )

        if need_audit:
            self._last_closed_sig = closed_sig
            self._last_shadow_sig = shadow_sig
            self.audit_shadow_predictions()

        if need_infer:
            self._last_telemetry_sig = tele_sig
            self.run_live_inference_and_write_outputs()


def main() -> int:
    parser = argparse.ArgumentParser(description="MT5 Hybrid Layer-2 Local ML Sidecar Engine (QUANT-CORE-3)")
    parser.add_argument("--files-dir", required=True, help="Path to MT5 MQL5/Files directory")
    parser.add_argument("--state-dir", default="./state", help="Path to persist ML model state & rollback registry")
    parser.add_argument("--poll-sec", type=float, default=2.0, help="Polling interval in seconds")
    parser.add_argument("--min-win-prob", type=float, default=DEFAULT_MIN_WIN_PROB, help="Base win prob threshold")
    parser.add_argument(
        "--retrain-interval-hours",
        type=float,
        default=DEFAULT_RETRAIN_INTERVAL_HOURS,
        help="Scheduled retrain interval in hours (default: 168 = weekly)",
    )
    parser.add_argument(
        "--retrain-min-new-samples",
        type=int,
        default=DEFAULT_RETRAIN_MIN_NEW_SAMPLES,
        help="Minimum new trades required before scheduled retrain (default: 20)",
    )
    parser.add_argument(
        "--retrain-max-new-samples",
        type=int,
        default=DEFAULT_RETRAIN_MAX_NEW_SAMPLES,
        help="Sample-cap safety valve for earlier retrain with 24h cooldown (default: 40)",
    )
    parser.add_argument("--force-retrain", action="store_true", help="Force an immediate candidate retrain cycle")
    parser.add_argument("--rollback", action="store_true", help="Rollback active production model to previous backup and exit")
    parser.add_argument("--once", action="store_true", help="Run a single pass and exit")
    args = parser.parse_args()

    engine = MT5LocalMLEngine(
        files_dir=Path(args.files_dir),
        state_dir=Path(args.state_dir),
        min_win_prob=args.min_win_prob,
        retrain_interval_hours=args.retrain_interval_hours,
        retrain_min_new_samples=args.retrain_min_new_samples,
        retrain_max_new_samples=args.retrain_max_new_samples,
    )

    if args.rollback:
        ok = engine.rollback_to_previous_model(reason="CLI --rollback")
        if ok:
            engine.audit_shadow_predictions()
            engine.run_live_inference_and_write_outputs()
            return 0
        return 1

    if args.once:
        engine.tick(force_all=True, force_retrain=args.force_retrain)
        return 0

    running = True

    def handle_sig(signum: int, _frame: Any) -> None:
        nonlocal running
        LOG.info("Received signal %d, shutting down cleanly...", signum)
        running = False

    signal.signal(signal.SIGTERM, handle_sig)
    signal.signal(signal.SIGINT, handle_sig)

    LOG.info(
        "Started MT5 Layer-2 Local ML Engine (QUANT-CORE-3) | files_dir=%s | catboost=%s lightgbm=%s | poll=%.1fs | schedule=%.0fh / +%d..%d trades",
        args.files_dir,
        HAS_CATBOOST,
        HAS_LIGHTGBM,
        args.poll_sec,
        args.retrain_interval_hours,
        args.retrain_min_new_samples,
        args.retrain_max_new_samples,
    )
    engine.tick(force_all=True, force_retrain=args.force_retrain)

    while running:
        try:
            engine.tick(force_all=False)
        except Exception as exc:
            LOG.exception("Unexpected error in ML engine loop: %s", exc)
        time.sleep(max(0.5, args.poll_sec))

    return 0


if __name__ == "__main__":
    sys.exit(main())
