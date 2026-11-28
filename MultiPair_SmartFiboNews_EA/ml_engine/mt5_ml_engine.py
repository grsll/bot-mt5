#!/usr/bin/env python3
"""
MT5 Hybrid Layer-2 Local Machine Learning Engine (Shadow / Active Mode)
---------------------------------------------------------------------
Sidecar service for MultiPair_SmartFiboNews_EA.
- Trains calibrated lean ensemble (L2 Logistic Regression + Shallow LightGBM: QUANT-LEAN-2)
  on MP_SFN_TradeJournal_v4.csv using 16 structural & technical features + R-Multiple targets.
- Validates strictly via Purged Walk-Forward CV (chronological + 60-min purge gap, zero leakage).
- Performs live win-probability inference (< 2 ms) on every pair from MP_SFN_LiveTelemetry.json.
- Writes atomic MP_SFN_MLAdvice.csv, MP_SFN_MLStrategyFeedback.csv, and MP_SFN_MLReport.json.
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
from sklearn.linear_model import LogisticRegression
from sklearn.metrics import accuracy_score, roc_auc_score
from sklearn.pipeline import Pipeline
from sklearn.preprocessing import StandardScaler

try:
    import lightgbm as lgb

    HAS_LIGHTGBM = True
except Exception:
    lgb = None
    HAS_LIGHTGBM = False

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
STRATEGY_FEEDBACK_FILE = "MP_SFN_MLStrategyFeedback.csv"
REPORT_FILE = "MP_SFN_MLReport.json"
SHADOW_AUDIT_FILE = "MP_SFN_MLShadowAudit.csv"

# Closed-Loop Strategy Revision Flags (Layer 2 -> Layer 1)
REV_TIGHT_EMA = 1     # Tighten max EMA21 distance ATR (prevent chasing / counter-spike)
REV_STRONG_ADX = 2    # Require stronger ADX + DI alignment (avoid chop/sideways)
REV_CLEAN_WICK = 4    # Tighten max opposing candle wick ratio
REV_STRICT_RSI = 8    # Tighten safe RSI corridor (BUY 38..55, SELL 45..60)
REV_REQ_MTF3 = 16     # Require >= 3 aligned MTF timeframes
REV_NO_SOLO = 32      # Disallow solo trigger: require >= 1 healthy companion method + key zone

# Lifecycle & Promotion Thresholds
MIN_TRAIN_SAMPLES = 30
MIN_CLASS_SAMPLES = 6
MIN_LGBM_SAMPLES = 40
MIN_TARGET_SAMPLES = 150
MIN_SHADOW_EVALUATED = 30
PROMOTE_MIN_CV_AUC = 0.56
PROMOTE_MIN_SHADOW_LIFT_PCT = 2.0
DEFAULT_MIN_WIN_PROB = 0.50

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
    "MOMENTUM",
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
    if u in ("MOMENTUM", "IMPULSE_MOM") or (u.startswith("MOMENTUM") and "EMA" not in u):
        return "MOMENTUM"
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
    return [
        "entry_score_norm",
        "ema_dist_atr",
        "rsi_aligned_norm",
        "adx_norm",
        "atr_ratio",
        "wick_ratio",
        "spread_norm",
        "is_prime_hour",
        "is_gold",
        "is_crypto",
        "mtf_aligned_norm",
        "room_to_snr_atr",
        "h1_slope_aligned",
        "vol_sweet_spot",
        "news_bias_aligned",
        "trend_momentum",
    ]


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
    mtf_aligned: int = 3,
    room_to_snr_atr: float = 2.0,
    h1_slope_atr: float = 0.0,
) -> np.ndarray:
    sym_g = normalize_symbol_group(symbol)
    meth_f = normalize_method_family(method)
    is_buy = (direction or "").upper().strip() == "BUY"
    dir_num = 1.0 if is_buy else -1.0

    score_norm = max(0.0, min(100.0, entry_score)) / 100.0
    raw_ema_c = max(0.0, min(4.0, ema_dist_atr))
    ema_c = min(0.65, raw_ema_c * 0.35) if meth_f == "MOMENTUM" else raw_ema_c

    rsi_c = max(0.0, min(100.0, rsi)) if rsi > 0.0 else 50.0
    rsi_aligned = rsi_c if is_buy else (100.0 - rsi_c)
    rsi_aligned_norm = (rsi_aligned - 50.0) / 50.0

    adx_c = max(0.0, min(100.0, adx))
    adx_norm = adx_c / 50.0
    atr_r = max(0.1, min(5.0, atr_ratio)) if atr_ratio > 0.0 else 1.0
    wick_c = max(0.0, min(4.0, wick_ratio))

    typ_sp = TYPICAL_SPREAD.get(sym_g, 2.5)
    spread_norm = max(0.0, min(5.0, (spread_pips / typ_sp) if spread_pips > 0.0 else 0.8))

    hr = int(entry_hour) % 24
    is_prime = 1.0 if (not is_weekend and 9 <= hr < 19) else 0.0
    is_gold = 1.0 if sym_g == "XAU" else 0.0
    is_crypto = 1.0 if sym_g == "BTC" else 0.0

    mtf_norm = max(0.0, min(4.0, float(mtf_aligned))) / 4.0
    room_atr = max(0.0, min(5.0, float(room_to_snr_atr)))
    h1_slope_aligned = max(-5.0, min(5.0, float(h1_slope_atr))) * dir_num

    vol_sweet_spot = math.exp(-(((atr_r - 1.05) / 0.50) ** 2))
    news_bias_aligned = max(-4.0, min(4.0, float(news_bias_score))) * dir_num
    trend_momentum = adx_norm * rsi_aligned_norm

    vec = [
        score_norm,
        ema_c,
        rsi_aligned_norm,
        adx_norm,
        atr_r,
        wick_c,
        spread_norm,
        is_prime,
        is_gold,
        is_crypto,
        mtf_norm,
        room_atr,
        h1_slope_aligned,
        vol_sweet_spot,
        news_bias_aligned,
        trend_momentum,
    ]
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
    trained_at_utc: int = 0
    validation_method: str = "PURGED_WALK_FORWARD"
    oos_samples: int = 0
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


def compute_sample_weights(meta_rows: List[Dict[str, Any]]) -> np.ndarray:
    """Combine exponential/linear time-decay with P/L-magnitude priority weighting."""
    n = len(meta_rows)
    if n == 0:
        return np.empty((0,), dtype=np.float64)
    w_time = np.linspace(0.65, 1.35, n, dtype=np.float64)
    abs_pls = np.asarray([abs(safe_float(m.get("netPL"), 0.0)) for m in meta_rows], dtype=np.float64)
    med_pl = max(1.0, float(np.median(abs_pls)))
    pl_ratio = np.clip(abs_pls / med_pl, 0.5, 2.5)
    w_pl = 0.70 + 0.30 * pl_ratio
    w = w_time * w_pl
    mean_w = float(np.mean(w))
    return (w / mean_w) if mean_w > 1e-6 else np.ones((n,), dtype=np.float64)


class HybridEnsembleModel:
    """
    QUANT-LEAN-2 (Calibrated Low-Variance Ensemble on 16 Structural Features):
    1. Regularized L2 Logistic Regression (linear calibration anchor) [55%]
    2. Shallow Regularized LightGBM (depth=2, leaves=4, N >= 40)        [45%]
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
        fitted: List[Tuple[str, Any, float]] = []

        # 1. Regularized L2 Logistic Regression (linear calibration anchor)
        lr_pipe = Pipeline(
            [
                ("scaler", StandardScaler()),
                (
                    "clf",
                    LogisticRegression(
                        C=0.35,
                        max_iter=500,
                        random_state=42,
                        solver="lbfgs",
                    ),
                ),
            ]
        )
        lr_pipe.fit(X, y, clf__sample_weight=sw)
        fitted.append(("LR", lr_pipe, 0.55))

        # 2. Shallow Regularized LightGBM (only when N >= MIN_LGBM_SAMPLES)
        if HAS_LIGHTGBM and lgb is not None and n >= MIN_LGBM_SAMPLES:
            try:
                min_child = max(6, n // 8)
                lgbm = lgb.LGBMClassifier(
                    n_estimators=55,
                    learning_rate=0.04,
                    max_depth=2,
                    num_leaves=4,
                    min_child_samples=min_child,
                    subsample=0.80,
                    subsample_freq=1,
                    colsample_bytree=0.80,
                    reg_alpha=1.0,
                    reg_lambda=3.0,
                    n_jobs=1,
                    random_state=42,
                    verbose=-1,
                )
                lgbm.fit(X, y, sample_weight=sw)
                fitted.append(("LGBM", lgbm, 0.45))
            except Exception as e:
                LOG.warning("LightGBM fit skipped: %s", e)

        total_w = sum(w for _, _, w in fitted)
        self.submodels = [(tag, mdl, w / total_w) for tag, mdl, w in fitted]
        self.model_name = "QUANT-LEAN-2" if len(self.submodels) >= 2 else "QUANT-LR-1"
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
        self._meta_rows: List[Dict[str, Any]] = []
        self._strategy_feedback_cache: Dict[str, Any] = {}

        self._last_journal_sig: Tuple[int, int] = (0, 0)
        self._last_closed_sig: Tuple[int, int] = (0, 0)
        self._last_shadow_sig: Tuple[int, int] = (0, 0)
        self._last_telemetry_sig: Tuple[int, int] = (0, 0)
        self._last_advice_write_utc: int = 0
        self._last_feedback_write_utc: int = 0
        self._last_monitored_syms: Tuple[str, ...] = ()
        self._cached_pair_predictions: Dict[str, Dict[str, Any]] = {}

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

        samples: List[Tuple[int, np.ndarray, int, Dict[str, Any]]] = []
        seen_keys = set()

        with open(journal_path, "r", encoding="utf-8", errors="ignore") as f:
            reader = csv.DictReader(f, delimiter=";")
            for idx_row, row in enumerate(reader):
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

                method = (row.get("Method") or "OTHER").strip()
                # Skip temporary/experimental stop-trail rows so they never pollute SmartFibo ML
                if method.upper().startswith("XAU_STOP_TRAIL"):
                    continue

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

                raw_mtf = row.get("MtfAligned")
                if (raw_mtf is None or raw_mtf == "") and len(extra_cols) >= 3:
                    raw_mtf = extra_cols[2]
                raw_room = row.get("RoomToSnrAtr")
                if (raw_room is None or raw_room == "") and len(extra_cols) >= 4:
                    raw_room = extra_cols[3]
                raw_slope = row.get("H1SlopeAtr")
                if (raw_slope is None or raw_slope == "") and len(extra_cols) >= 5:
                    raw_slope = extra_cols[4]
                raw_risk = row.get("InitRiskMoney")
                if (raw_risk is None or raw_risk == "") and len(extra_cols) >= 6:
                    raw_risk = extra_cols[5]
                raw_rmult = row.get("RMultiple")
                if (raw_rmult is None or raw_rmult == "") and len(extra_cols) >= 7:
                    raw_rmult = extra_cols[6]

                news_bias_score = parse_news_bias_score(raw_nb)
                in_news_win = safe_int(raw_nw, 0) > 0
                mtf_aligned = safe_int(raw_mtf, 3) if (raw_mtf not in (None, "")) else 3
                room_to_snr = safe_float(raw_room, 2.0) if (raw_room not in (None, "")) else 2.0
                h1_slope = safe_float(raw_slope, 0.0) if (raw_slope not in (None, "")) else 0.0
                init_risk_money = safe_float(raw_risk, 0.0)
                r_multiple = safe_float(raw_rmult, 0.0)
                if init_risk_money > 1e-6 and (raw_rmult in (None, "")):
                    r_multiple = net_pl / init_risk_money

                # R-Multiple target (universal across Cent & USD Standard accounts)
                if init_risk_money > 1e-6:
                    label = 1 if (reason == "TP" or r_multiple >= 0.30) else 0
                else:
                    label = 1 if (reason == "TP" or (reason == "SL+" and net_pl > 0.0) or (net_pl >= 2.0 and reason != "SL")) else 0

                parsed_dt = parse_mt5_datetime(close_time_str)
                is_weekend = (parsed_dt.weekday() >= 5) if parsed_dt else False
                close_ts = int(parsed_dt.timestamp()) if parsed_dt else idx_row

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
                    mtf_aligned=mtf_aligned,
                    room_to_snr_atr=room_to_snr,
                    h1_slope_atr=h1_slope,
                )
                meta = {
                    "closeTime": close_time_str,
                    "closeTs": close_ts,
                    "symbol": sym,
                    "direction": direction,
                    "method": method,
                    "methodFamily": normalize_method_family(method),
                    "entryScore": score,
                    "emaDistAtr": ema_dist,
                    "rsi": rsi,
                    "adx": adx,
                    "atrRatio": atr_ratio,
                    "wickRatio": wick_ratio,
                    "spreadPips": spread_pips,
                    "netPL": net_pl,
                    "rMultiple": r_multiple,
                    "label": label,
                }
                samples.append((close_ts, vec, label, meta))

        if not samples:
            return np.empty((0, len(feature_names()))), np.empty((0,), dtype=np.int32), []

        # Chronological sort so Purged Walk-Forward CV strictly respects time order
        samples.sort(key=lambda item: item[0])
        X_rows = [item[1] for item in samples]
        y_rows = [item[2] for item in samples]
        meta_rows = [item[3] for item in samples]
        return np.vstack(X_rows), np.asarray(y_rows, dtype=np.int32), meta_rows

    def train_and_validate(self) -> None:
        X, y, meta_rows = self.load_journal_dataset()
        self._meta_rows = meta_rows
        self._last_feedback_write_utc = 0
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
        oos_samples = 0

        min_cls = min(wins, losses)
        if self.model.trained and min_cls >= MIN_CLASS_SAMPLES and n >= MIN_TRAIN_SAMPLES:
            # Expanding-Window Purged Walk-Forward Validation (60-minute purge gap)
            min_init = max(MIN_TRAIN_SAMPLES, int(n * 0.40))
            rem = n - min_init
            n_folds = min(5, max(2, rem // 4)) if rem >= 4 else 0
            if n_folds >= 2:
                fold_bounds = np.linspace(min_init, n, n_folds + 1, dtype=int)
                oof_probs = np.zeros(n, dtype=np.float64)
                oos_mask = np.zeros(n, dtype=bool)
                close_ts_arr = np.asarray([safe_int(m.get("closeTs"), idx) for idx, m in enumerate(meta_rows)], dtype=np.int64)

                for f_idx in range(n_folds):
                    val_start = int(fold_bounds[f_idx])
                    val_end = int(fold_bounds[f_idx + 1])
                    if val_end <= val_start:
                        continue
                    first_val_ts = int(close_ts_arr[val_start])
                    if first_val_ts > 1_000_000_000:
                        tr_idx = np.where((np.arange(n) < val_start) & (close_ts_arr <= first_val_ts - 3600))[0]
                    else:
                        tr_idx = np.arange(val_start)
                    va_idx = np.arange(val_start, val_end)

                    if len(tr_idx) < MIN_TRAIN_SAMPLES:
                        continue
                    tr_y = y[tr_idx]
                    if int(np.sum(tr_y == 1)) < MIN_CLASS_SAMPLES or int(np.sum(tr_y == 0)) < MIN_CLASS_SAMPLES:
                        continue

                    fold_model = HybridEnsembleModel()
                    fold_model.fit(X[tr_idx], tr_y, sample_weight=sample_weights[tr_idx])
                    if not fold_model.trained:
                        continue
                    oof_probs[va_idx] = fold_model.predict_proba(X[va_idx])
                    oos_mask[va_idx] = True

                oos_samples = int(np.sum(oos_mask))
                if oos_samples >= 4:
                    y_oos = y[oos_mask]
                    p_oos = oof_probs[oos_mask]
                    oof_preds = (p_oos >= self.min_win_prob).astype(np.int32)
                    cv_acc = float(accuracy_score(y_oos, oof_preds))
                    if len(np.unique(y_oos)) >= 2:
                        try:
                            cv_auc = float(roc_auc_score(y_oos, p_oos))
                        except Exception:
                            cv_auc = 0.5
                    kept_mask = p_oos >= self.min_win_prob
                    kept_cnt = int(np.sum(kept_mask))
                    if kept_cnt > 0:
                        sim_filtered_wr = float(np.mean(y_oos[kept_mask]))
                        sim_kept_ratio = float(kept_cnt / oos_samples)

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
            trained_at_utc=now_utc,
            validation_method="PURGED_WALK_FORWARD",
            oos_samples=oos_samples,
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
            "Model trained: %s | phase=%s | N=%d (W:%d/L:%d, baseWR=%.1f%%) | CV Acc=%.1f%% AUC=%.3f | SimFilteredWR=%.1f%% (kept=%.0f%%)",
            self.metrics.model_name,
            self.metrics.phase,
            n,
            wins,
            losses,
            baseline_wr * 100.0,
            cv_acc * 100.0,
            cv_auc,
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
                        "isWin": (reason == "TP" or (reason == "SL+" and net_pl > 0.0) or (net_pl >= 2.0 and reason != "SL")),
                    }

        audit_lines = [
            "PosId;OpenTime;Symbol;Direction;Method;Score;MLProb;MLVerdict;ActualOutcome;NetPL;Correct"
        ]
        eval_wins = 0
        allowed_total = 0
        allowed_wins = 0

        with open(shadow_path, "r", encoding="utf-8", errors="ignore") as f:
            reader = csv.DictReader(f, delimiter=";")
            for row in reader:
                pos_id = (row.get("PosId") or "").strip()
                if not pos_id:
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

                predicted_allow = (ml_verdict == "ALLOW") or (ml_prob >= self.min_win_prob)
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

    def compute_and_write_strategy_feedback(
        self,
        monitored_symbols: List[str],
        now_utc: int,
        force_write: bool = False,
    ) -> Dict[str, Any]:
        sym_tuple = tuple(sorted(set(s for s in monitored_symbols if s)))
        if (
            not force_write
            and self._strategy_feedback_cache
            and sym_tuple == self._last_monitored_syms
            and (now_utc - self._last_feedback_write_utc) < 30
        ):
            return self._strategy_feedback_cache

        active_methods = [m for m in METHOD_FAMILIES if m != "OTHER"]
        meta_rows = self._meta_rows
        n_total = len(meta_rows)
        base_wr = self.metrics.baseline_wr if self.metrics.baseline_wr > 0.0 else 0.60
        recency_w = (
            np.linspace(0.65, 1.35, n_total, dtype=np.float64).tolist()
            if n_total > 0
            else []
        )

        global_stats: Dict[str, Dict[str, Any]] = {
            m: {"trades": 0, "wins": 0, "losses": 0, "netPL": 0.0, "wSum": 0.0, "wtSum": 0.0, "lossRows": []}
            for m in active_methods
        }
        pair_stats: Dict[Tuple[str, str], Dict[str, Any]] = {}
        seen_syms = set(sym_tuple)

        for idx, r in enumerate(meta_rows):
            mf = r.get("methodFamily") or normalize_method_family(r.get("method", ""))
            if mf not in global_stats:
                continue
            sym = (r.get("symbol") or "").strip()
            if sym:
                seen_syms.add(sym)
            w_i = recency_w[idx] if idx < len(recency_w) else 1.0
            is_win = int(r.get("label", 0)) == 1
            pl = safe_float(r.get("netPL"), 0.0)

            gs = global_stats[mf]
            gs["trades"] += 1
            gs["wins"] += 1 if is_win else 0
            gs["losses"] += 0 if is_win else 1
            gs["netPL"] += pl
            gs["wSum"] += w_i if is_win else 0.0
            gs["wtSum"] += w_i
            if not is_win:
                gs["lossRows"].append(r)

            if sym:
                ps = pair_stats.setdefault(
                    (sym, mf),
                    {"trades": 0, "wins": 0, "losses": 0, "netPL": 0.0, "wSum": 0.0, "wtSum": 0.0, "lossRows": []},
                )
                ps["trades"] += 1
                ps["wins"] += 1 if is_win else 0
                ps["losses"] += 0 if is_win else 1
                ps["netPL"] += pl
                ps["wSum"] += w_i if is_win else 0.0
                ps["wtSum"] += w_i
                if not is_win:
                    ps["lossRows"].append(r)

        def build_diagnosis(
            tier: str,
            meth: str,
            loss_rows: List[Dict[str, Any]],
        ) -> Tuple[int, float, float, float, str]:
            if tier not in ("REVISE", "STRICT_REVISE"):
                return 0, 1.25, 18.0, 0.90, "Healthy_Active" if tier == "BOOST" else "Standard"

            is_strict = tier == "STRICT_REVISE"
            flags = REV_REQ_MTF3 | (REV_NO_SOLO if is_strict else 0)
            rev_ema = 0.85 if is_strict else 0.95
            rev_adx = 25.0 if is_strict else 24.0
            rev_wick = 0.48 if is_strict else 0.58
            notes: List[str] = []
            if is_strict:
                notes.append("NoSolo")

            if loss_rows:
                emas = [safe_float(x.get("emaDistAtr"), 0.6) for x in loss_rows]
                adxs = [safe_float(x.get("adx"), 24.0) for x in loss_rows]
                wicks = [safe_float(x.get("wickRatio"), 0.25) for x in loss_rows]
                rsis_buy = [safe_float(x.get("rsi"), 50.0) for x in loss_rows if x.get("direction") == "BUY"]
                rsis_sell = [safe_float(x.get("rsi"), 50.0) for x in loss_rows if x.get("direction") == "SELL"]

                if meth != "MOMENTUM" and (max(emas) >= 1.10 or (sum(emas) / len(emas)) >= 0.88 or meth in ("LIQ_SWEEP", "SWEEP+CONFL", "SNR_BREAK")):
                    flags |= REV_TIGHT_EMA
                    notes.append(f"EMA<={rev_ema:.2f}")
                if min(adxs) < 24.0 or (sum(adxs) / len(adxs)) < 25.5 or meth == "MOMENTUM":
                    flags |= REV_STRONG_ADX
                    notes.append(f"ADX>={rev_adx:.0f}")
                if max(wicks) >= 0.55 or (sum(wicks) / len(wicks)) >= 0.42:
                    flags |= REV_CLEAN_WICK
                    notes.append(f"Wick<={rev_wick:.2f}")
                if (rsis_buy and max(rsis_buy) > 54.5) or (rsis_sell and (min(rsis_sell) < 45.5 or max(rsis_sell) > 60.0)):
                    flags |= REV_STRICT_RSI
                    notes.append("StrictRSI")
            else:
                flags |= REV_TIGHT_EMA | REV_STRONG_ADX
                notes.append(f"EMA<={rev_ema:.2f}+ADX>={rev_adx:.0f}")

            if (flags & (REV_TIGHT_EMA | REV_STRONG_ADX | REV_CLEAN_WICK | REV_STRICT_RSI)) == 0:
                flags |= REV_TIGHT_EMA | REV_STRONG_ADX
                notes.append(f"EMA<={rev_ema:.2f}+ADX>={rev_adx:.0f}")

            notes.append("MTF3")
            return flags, rev_ema, rev_adx, rev_wick, "+".join(notes[:4])

        enough_data = n_total >= 12
        global_summary: List[Dict[str, Any]] = []
        global_emp_wr: Dict[str, float] = {}

        for m in active_methods:
            gs = global_stats[m]
            emp_wr = (gs["wSum"] + 2.0 * base_wr) / (gs["wtSum"] + 2.0)
            global_emp_wr[m] = emp_wr
            g_tr = gs["trades"]
            g_w = gs["wins"]
            g_l = gs["losses"]
            g_pl = gs["netPL"]
            raw_wr = (g_w / g_tr) if g_tr > 0 else emp_wr

            g_tier = "NORMAL"
            g_adj = 0
            if enough_data:
                if g_l >= 4 and raw_wr <= 0.30 and g_pl < -25.0:
                    g_tier = "STRICT_REVISE"
                    g_adj = -8
                elif (g_l >= 3 and raw_wr <= 0.50 and g_pl < 0.0) or (g_tr >= 5 and g_pl < -15.0 and raw_wr < 0.65):
                    g_tier = "REVISE"
                    g_adj = -5
                elif g_tr >= 3 and g_pl > 10.0 and emp_wr >= 0.70 and g_w > g_l:
                    g_tier = "BOOST"
                    g_adj = 5 if emp_wr >= 0.80 else 3

            g_flags, g_ema, g_adx, g_wick, g_note = build_diagnosis(g_tier, m, gs["lossRows"])
            global_summary.append(
                {
                    "method": m,
                    "tier": g_tier,
                    "scoreAdj": g_adj,
                    "revFlags": g_flags,
                    "maxEmaAtr": g_ema,
                    "minAdx": g_adx,
                    "maxWick": g_wick,
                    "trades": g_tr,
                    "wins": g_w,
                    "losses": g_l,
                    "winRate": round(raw_wr, 4),
                    "effWinRate": round(emp_wr, 4),
                    "netPL": round(g_pl, 2),
                    "note": g_note,
                }
            )

        global_by_m = {item["method"]: item for item in global_summary}
        all_target_syms = sorted(seen_syms)
        csv_rows: List[str] = []
        pair_revisions_report: Dict[str, List[Dict[str, Any]]] = {}
        boost_total = 0
        revise_total = 0
        strict_total = 0

        # Emit global wildcard (*) fallback rules first
        for item in global_summary:
            csv_rows.append(
                f"*;{item['method']};{item['tier']};{item['scoreAdj']};{item['revFlags']};"
                f"{item['maxEmaAtr']:.2f};{item['minAdx']:.1f};{item['maxWick']:.2f};"
                f"{item['effWinRate']:.4f};{item['trades']};{item['wins']};{item['losses']};"
                f"{item['netPL']:.2f};{item['note']}"
            )

        # Emit per-pair specific closed-loop rules with anti-deadlock guard
        for sym in all_target_syms:
            sym_items: List[Dict[str, Any]] = []
            for m in active_methods:
                gs = global_stats[m]
                ps = pair_stats.get((sym, m))
                p_tr = ps["trades"] if ps else 0
                p_w = ps["wins"] if ps else 0
                p_l = ps["losses"] if ps else 0
                p_pl = ps["netPL"] if ps else 0.0
                p_w_sum = ps["wSum"] if ps else 0.0
                p_wt_sum = ps["wtSum"] if ps else 0.0

                eff_wr = (p_w_sum + 2.0 * global_emp_wr[m]) / (p_wt_sum + 2.0)
                p_raw_wr = (p_w / p_tr) if p_tr > 0 else eff_wr

                tier = "NORMAL"
                score_adj = 0
                if enough_data:
                    g_item = global_by_m[m]
                    if p_l >= 3 and p_raw_wr <= 0.34 and p_pl < 0.0:
                        tier = "STRICT_REVISE"
                        score_adj = -8
                    elif p_tr == 0 and g_item["tier"] == "STRICT_REVISE":
                        tier = "STRICT_REVISE"
                        score_adj = -7
                    elif (
                        (p_l >= 2 and (p_raw_wr <= 0.50 or eff_wr < 0.52) and p_pl < 0.0)
                        or (p_tr >= 4 and p_pl < -15.0 and p_raw_wr < 0.65)
                        or (p_tr < 2 and p_pl <= 0.0 and g_item["tier"] in ("REVISE", "STRICT_REVISE"))
                    ):
                        tier = "REVISE"
                        score_adj = -5
                    elif (p_tr >= 2 and p_pl > 0.0 and eff_wr >= 0.68 and p_w > p_l) or (
                        p_tr < 2 and p_l == 0 and g_item["tier"] == "BOOST"
                    ):
                        tier = "BOOST"
                        score_adj = 5 if eff_wr >= 0.80 else 3

                loss_pool = (ps["lossRows"] if (ps and len(ps["lossRows"]) >= 2) else ( (ps["lossRows"] if ps else []) + gs["lossRows"] ))
                flags, r_ema, r_adx, r_wick, r_note = build_diagnosis(tier, m, loss_pool)
                sym_items.append(
                    {
                        "symbol": sym,
                        "method": m,
                        "tier": tier,
                        "scoreAdj": score_adj,
                        "revFlags": flags,
                        "maxEmaAtr": r_ema,
                        "minAdx": r_adx,
                        "maxWick": r_wick,
                        "effWinRate": round(eff_wr, 4),
                        "trades": p_tr,
                        "wins": p_w,
                        "losses": p_l,
                        "netPL": round(p_pl, 2),
                        "note": r_note,
                    }
                )

            # Anti-Deadlock Guard: guarantee at least 4 best methods on each symbol are NOT locked with REV_NO_SOLO
            ranked_for_safety = sorted(
                sym_items,
                key=lambda x: (x["effWinRate"], x["netPL"], -x["losses"]),
                reverse=True,
            )
            for safe_item in ranked_for_safety[:4]:
                if safe_item["tier"] == "STRICT_REVISE":
                    safe_item["tier"] = "REVISE"
                    safe_item["scoreAdj"] = -5
                    safe_item["revFlags"] &= ~REV_NO_SOLO

            for it in sym_items:
                if it["tier"] == "BOOST":
                    boost_total += 1
                elif it["tier"] == "REVISE":
                    revise_total += 1
                elif it["tier"] == "STRICT_REVISE":
                    strict_total += 1

                csv_rows.append(
                    f"{sym};{it['method']};{it['tier']};{it['scoreAdj']};{it['revFlags']};"
                    f"{it['maxEmaAtr']:.2f};{it['minAdx']:.1f};{it['maxWick']:.2f};"
                    f"{it['effWinRate']:.4f};{it['trades']};{it['wins']};{it['losses']};"
                    f"{it['netPL']:.2f};{it['note']}"
                )
                if it["tier"] != "NORMAL" or it["trades"] > 0:
                    pair_revisions_report.setdefault(sym, []).append(it)

        header = f"#FBMETA;{now_utc};{n_total};{boost_total};{revise_total};{strict_total}"
        atomic_write_text(self.files_dir / STRATEGY_FEEDBACK_FILE, header + "\n" + "\n".join(csv_rows) + "\n")

        summary_obj = {
            "updatedAtUtc": now_utc,
            "boostCount": boost_total,
            "reviseCount": revise_total,
            "strictReviseCount": strict_total,
            "globalMethodRanking": sorted(
                global_summary,
                key=lambda x: (x["netPL"], x["effWinRate"]),
                reverse=True,
            ),
            "pairFeedback": pair_revisions_report,
        }
        self._strategy_feedback_cache = summary_obj
        self._last_feedback_write_utc = now_utc
        self._last_monitored_syms = sym_tuple
        return summary_obj

    def run_live_inference_and_write_outputs(self) -> None:
        telemetry_path = self.files_dir / TELEMETRY_FILE
        pairs_data: List[Dict[str, Any]] = []
        server_dt: Optional[dt.datetime] = None

        if telemetry_path.exists():
            try:
                with open(telemetry_path, "r", encoding="utf-8", errors="ignore") as f:
                    tele = json.load(f)
                pairs_data = tele.get("pairs") or []
                server_dt = parse_mt5_datetime(tele.get("serverTime") or "")
            except Exception as e:
                LOG.warning("Telemetry read skipped (%s)", e)

        now_utc = int(time.time())
        ref_dt = server_dt if server_dt is not None else dt.datetime.now(dt.timezone.utc)
        entry_hour = ref_dt.hour
        is_weekend = ref_dt.weekday() >= 5

        monitored_syms = [
            (p.get("symbol") or "").strip()
            for p in pairs_data
            if (p.get("symbol") or "").strip()
        ]
        fb_summary = self.compute_and_write_strategy_feedback(monitored_syms, now_utc)

        ready, blockers = self.is_ready_to_promote()
        effective_phase = "READY" if (self.metrics.phase != "WARMUP" and ready) else self.metrics.phase

        pair_preds: Dict[str, Dict[str, Any]] = {}
        advice_lines = [
            f"#META;{now_utc};{effective_phase};{self.metrics.sample_count};{MIN_TARGET_SAMPLES};"
            f"{self.metrics.cv_acc:.4f};{self.metrics.cv_auc:.4f};{self.metrics.baseline_wr:.4f};"
            f"{self.metrics.sim_filtered_wr:.4f};{self.shadow_stats.evaluated};"
            f"{self.shadow_stats.shadow_acc:.4f};{self.shadow_stats.wr_lift_pct:.2f};"
            f"{self.shadow_stats.net_pl_lift:.2f};{1 if ready else 0};{self.metrics.model_name};"
            f"{fb_summary.get('boostCount', 0)};{fb_summary.get('reviseCount', 0) + fb_summary.get('strictReviseCount', 0)}"
        ]

        if pairs_data:
            X_batch: List[np.ndarray] = []
            batch_keys: List[Tuple[str, str]] = []
            pair_meta_eval: Dict[str, Dict[str, Any]] = {}

            for p in pairs_data:
                sym = (p.get("symbol") or "").strip()
                if not sym:
                    continue
                buy_score = safe_float(p.get("buyScore"), 50.0)
                sell_score = safe_float(p.get("sellScore"), 50.0)
                raw_buy_meth = (p.get("buyMethod") or "-").strip()
                raw_sell_meth = (p.get("sellMethod") or "-").strip()
                buy_is_wait = raw_buy_meth in ("", "-")
                sell_is_wait = raw_sell_meth in ("", "-")
                buy_meth = "SNR_BOUNCE" if buy_is_wait else raw_buy_meth
                sell_meth = "SNR_BOUNCE" if sell_is_wait else raw_sell_meth
                eval_buy_score = max(buy_score, 72.0) if buy_is_wait else buy_score
                eval_sell_score = max(sell_score, 72.0) if sell_is_wait else sell_score

                ema_dist = safe_float(p.get("emaDistAtr"), 0.65)
                wick_r = safe_float(p.get("wickRatio"), 0.30)
                rsi = safe_float(p.get("rsi"), 50.0)
                adx = safe_float(p.get("adx"), 22.0)
                atr_ratio = safe_float(p.get("atrRatio"), 1.0)
                spread_p = safe_float(p.get("spreadPips"), 2.0)
                news_bias_s = parse_news_bias_score(p.get("newsBiasScore"), p.get("newsBias"))
                in_news_w = bool(p.get("inNewsWindow", False))

                mtf_bull = safe_int(p.get("mtfBullCount"), 3)
                mtf_bear = safe_int(p.get("mtfBearCount"), 3)
                buy_room = safe_float(p.get("buyRoomAtr"), 2.0)
                sell_room = safe_float(p.get("sellRoomAtr"), 2.0)
                h1_slope = safe_float(p.get("h1EmaSlopeAtr"), 0.0)

                pair_meta_eval[sym] = {
                    "rawBuyMeth": raw_buy_meth if raw_buy_meth else "-",
                    "rawSellMeth": raw_sell_meth if raw_sell_meth else "-",
                    "buyScore": int(round(buy_score)),
                    "sellScore": int(round(sell_score)),
                }

                X_batch.append(
                    build_feature_vector(
                        sym,
                        "BUY",
                        buy_meth,
                        eval_buy_score,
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
                        mtf_aligned=mtf_bull,
                        room_to_snr_atr=buy_room,
                        h1_slope_atr=h1_slope,
                    )
                )
                batch_keys.append((sym, "BUY"))

                X_batch.append(
                    build_feature_vector(
                        sym,
                        "SELL",
                        sell_meth,
                        eval_sell_score,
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
                        mtf_aligned=mtf_bear,
                        room_to_snr_atr=sell_room,
                        h1_slope_atr=h1_slope,
                    )
                )
                batch_keys.append((sym, "SELL"))

            if X_batch:
                probs = self.model.predict_proba(np.vstack(X_batch))
                dir_probs: Dict[Tuple[str, str], float] = {}
                for (sym, side), prob in zip(batch_keys, probs.tolist()):
                    dir_probs[(sym, side)] = float(prob)

                for sym, pm in pair_meta_eval.items():
                    bp = round(dir_probs.get((sym, "BUY"), 0.5), 4)
                    sp = round(dir_probs.get((sym, "SELL"), 0.5), 4)

                    bv = "ALLOW" if (effective_phase == "WARMUP" or bp >= self.min_win_prob) else "VETO"
                    sv = "ALLOW" if (effective_phase == "WARMUP" or sp >= self.min_win_prob) else "VETO"
                    eval_bm = pm["rawBuyMeth"]
                    eval_sm = pm["rawSellMeth"]
                    b_sc = pm["buyScore"]
                    s_sc = pm["sellScore"]

                    pair_preds[sym] = {
                        "BUY": bp,
                        "SELL": sp,
                        "buyVerdict": bv,
                        "sellVerdict": sv,
                        "evaluatedBuyMethod": eval_bm,
                        "evaluatedSellMethod": eval_sm,
                        "evaluatedBuyScore": b_sc,
                        "evaluatedSellScore": s_sc,
                        "bestBuyMethod": eval_bm,
                        "bestSellMethod": eval_sm,
                    }
                    advice_lines.append(
                        f"{sym};{bp:.4f};{sp:.4f};{bv};{sv};"
                        f"{eval_bm};{eval_sm};{b_sc};{s_sc};"
                        f"{eval_bm};{eval_sm}"
                    )

        self._cached_pair_predictions = pair_preds
        self._last_advice_write_utc = now_utc
        atomic_write_text(self.files_dir / ADVICE_FILE, "\n".join(advice_lines) + "\n")

        report = {
            "updatedAtUtc": now_utc,
            "phase": effective_phase,
            "modelName": self.metrics.model_name,
            "lightgbmAvailable": HAS_LIGHTGBM,
            "minWinProb": self.min_win_prob,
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
                "validationMethod": self.metrics.validation_method,
                "oosSamples": self.metrics.oos_samples,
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
                    "Set InpMLShadowMode=false in EA when readyToPromote=true to enable Active ML Veto."
                ),
            },
            "strategyFeedback": fb_summary,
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
        need_infer = force_all or need_retrain or need_audit or (tele_sig != self._last_telemetry_sig) or (now_utc - self._last_advice_write_utc >= 15)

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
    parser.add_argument("--poll-sec", type=float, default=1.0, help="Polling interval in seconds")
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
