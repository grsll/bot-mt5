"""Unified 8-Model Benchmark Suite: Tree-Based (4), Statistical (1), Deep Learning (3)."""

from __future__ import annotations

from dataclasses import dataclass
from typing import Any, Dict, List

import numpy as np
import torch
import torch.nn as nn
from catboost import CatBoostClassifier
import lightgbm as lgb
from sklearn.ensemble import RandomForestClassifier
from sklearn.linear_model import LogisticRegression
from sklearn.pipeline import Pipeline
from sklearn.preprocessing import StandardScaler
import xgboost as xgb


torch.set_num_threads(1)


def _set_seed(seed: int = 42) -> None:
    np.random.seed(seed)
    torch.manual_seed(seed)


class _LSTMNet(nn.Module):
    def __init__(self, in_seq_dim: int, in_tab_dim: int, hidden: int = 24) -> None:
        super().__init__()
        self.rnn = nn.LSTM(in_seq_dim, hidden, num_layers=1, batch_first=True)
        self.head = nn.Sequential(
            nn.Dropout(0.25),
            nn.Linear(hidden + in_tab_dim, 24),
            nn.ReLU(),
            nn.Dropout(0.20),
            nn.Linear(24, 1),
        )

    def forward(self, x_seq: torch.Tensor, x_tab: torch.Tensor) -> torch.Tensor:
        out, _ = self.rnn(x_seq)
        last_h = out[:, -1, :]
        z = torch.cat([last_h, x_tab], dim=1)
        return self.head(z).squeeze(-1)


class _GRUNet(nn.Module):
    def __init__(self, in_seq_dim: int, in_tab_dim: int, hidden: int = 24) -> None:
        super().__init__()
        self.rnn = nn.GRU(in_seq_dim, hidden, num_layers=1, batch_first=True)
        self.head = nn.Sequential(
            nn.Dropout(0.25),
            nn.Linear(hidden + in_tab_dim, 24),
            nn.ReLU(),
            nn.Dropout(0.20),
            nn.Linear(24, 1),
        )

    def forward(self, x_seq: torch.Tensor, x_tab: torch.Tensor) -> torch.Tensor:
        out, _ = self.rnn(x_seq)
        last_h = out[:, -1, :]
        z = torch.cat([last_h, x_tab], dim=1)
        return self.head(z).squeeze(-1)


class _TCNNet(nn.Module):
    """Lightweight Causal Dilated 1D Temporal Convolutional Network."""

    def __init__(self, in_seq_dim: int, in_tab_dim: int, channels: int = 20) -> None:
        super().__init__()
        # Causal left-padding for kernel_size=3: dilation=1 -> pad=2, dilation=2 -> pad=4
        self.pad1 = nn.ConstantPad1d((2, 0), 0.0)
        self.conv1 = nn.Conv1d(in_seq_dim, channels, kernel_size=3, dilation=1)
        self.pad2 = nn.ConstantPad1d((4, 0), 0.0)
        self.conv2 = nn.Conv1d(channels, channels, kernel_size=3, dilation=2)
        self.act = nn.ReLU()
        self.drop = nn.Dropout(0.25)
        self.head = nn.Sequential(
            nn.Linear(channels + in_tab_dim, 24),
            nn.ReLU(),
            nn.Dropout(0.20),
            nn.Linear(24, 1),
        )

    def forward(self, x_seq: torch.Tensor, x_tab: torch.Tensor) -> torch.Tensor:
        # x_seq: (B, L, C) -> (B, C, L)
        x = x_seq.transpose(1, 2)
        x = self.drop(self.act(self.conv1(self.pad1(x))))
        x = self.drop(self.act(self.conv2(self.pad2(x))))
        last_h = x[:, :, -1]
        z = torch.cat([last_h, x_tab], dim=1)
        return self.head(z).squeeze(-1)


class TorchHybridWrapper:
    """Trains lightweight PyTorch sequence+tabular net on CPU with early stopping."""

    def __init__(self, arch: str, seed: int = 42, epochs: int = 28, lr: float = 1.5e-3) -> None:
        self.arch = arch
        self.seed = seed
        self.epochs = epochs
        self.lr = lr
        self.scaler = StandardScaler()
        self.net: nn.Module | None = None

    def fit(self, X_tab: np.ndarray, X_seq: np.ndarray, y: np.ndarray) -> None:
        _set_seed(self.seed)
        n = len(y)
        # Chronological internal validation split (last 15% of training fold) for early stopping
        val_n = max(12, int(n * 0.15))
        tr_n = n - val_n
        X_tab_tr = self.scaler.fit_transform(X_tab[:tr_n]).astype(np.float32)
        X_tab_va = self.scaler.transform(X_tab[tr_n:]).astype(np.float32)

        seq_dim = X_seq.shape[2]
        tab_dim = X_tab.shape[1]
        if self.arch == "LSTM":
            self.net = _LSTMNet(seq_dim, tab_dim)
        elif self.arch == "GRU":
            self.net = _GRUNet(seq_dim, tab_dim)
        else:
            self.net = _TCNNet(seq_dim, tab_dim)

        opt = torch.optim.AdamW(self.net.parameters(), lr=self.lr, weight_decay=1e-2)
        loss_fn = nn.BCEWithLogitsLoss()

        xt_tr = torch.from_numpy(X_tab_tr)
        xs_tr = torch.from_numpy(X_seq[:tr_n].astype(np.float32))
        yt_tr = torch.from_numpy(y[:tr_n].astype(np.float32))

        xt_va = torch.from_numpy(X_tab_va)
        xs_va = torch.from_numpy(X_seq[tr_n:].astype(np.float32))
        yt_va = torch.from_numpy(y[tr_n:].astype(np.float32))

        best_loss = 1e9
        best_state = None
        batch_size = 64

        for _ep in range(self.epochs):
            self.net.train()
            perm = torch.randperm(tr_n)
            for s in range(0, tr_n, batch_size):
                idx = perm[s : s + batch_size]
                opt.zero_grad()
                logits = self.net(xs_tr[idx], xt_tr[idx])
                loss = loss_fn(logits, yt_tr[idx])
                loss.backward()
                torch.nn.utils.clip_grad_norm_(self.net.parameters(), 1.0)
                opt.step()

            self.net.eval()
            with torch.no_grad():
                val_logits = self.net(xs_va, xt_va)
                v_loss = float(loss_fn(val_logits, yt_va).item())
                if v_loss < best_loss:
                    best_loss = v_loss
                    best_state = {k: v.clone() for k, v in self.net.state_dict().items()}

        if best_state is not None:
            self.net.load_state_dict(best_state)

    def predict_proba(self, X_tab: np.ndarray, X_seq: np.ndarray) -> np.ndarray:
        assert self.net is not None
        self.net.eval()
        xt = torch.from_numpy(self.scaler.transform(X_tab).astype(np.float32))
        xs = torch.from_numpy(X_seq.astype(np.float32))
        with torch.no_grad():
            logits = self.net(xs, xt)
            probs = torch.sigmoid(logits).cpu().numpy()
        return np.clip(probs.astype(np.float64), 1e-5, 1.0 - 1e-5)


@dataclass(frozen=True)
class ModelSpec:
    name: str
    family: str  # TREE, STAT, DL
    onnx_capable_vps: bool


MODEL_SPECS: List[ModelSpec] = [
    ModelSpec("LightGBM", "TREE", True),
    ModelSpec("XGBoost", "TREE", True),
    ModelSpec("CatBoost", "TREE", True),
    ModelSpec("RandomForest", "TREE", True),
    ModelSpec("L2_LogisticRegression", "STAT", True),
    ModelSpec("LSTM", "DL", False),
    ModelSpec("GRU", "DL", False),
    ModelSpec("TCN", "DL", False),
]


def build_and_fit_model(
    name: str,
    X_tab: np.ndarray,
    X_seq: np.ndarray,
    y: np.ndarray,
    seed: int = 42,
) -> Any:
    if name == "LightGBM":
        mdl = lgb.LGBMClassifier(
            n_estimators=90,
            learning_rate=0.035,
            max_depth=3,
            num_leaves=7,
            min_child_samples=max(12, len(y) // 18),
            subsample=0.80,
            subsample_freq=1,
            colsample_bytree=0.80,
            reg_alpha=1.5,
            reg_lambda=4.0,
            n_jobs=1,
            random_state=seed,
            verbose=-1,
        )
        mdl.fit(X_tab, y)
        return mdl

    if name == "XGBoost":
        mdl = xgb.XGBClassifier(
            n_estimators=90,
            learning_rate=0.035,
            max_depth=3,
            min_child_weight=max(6, len(y) // 30),
            subsample=0.80,
            colsample_bytree=0.80,
            reg_alpha=1.5,
            reg_lambda=4.0,
            eval_metric="logloss",
            n_jobs=1,
            random_state=seed,
        )
        mdl.fit(X_tab, y)
        return mdl

    if name == "CatBoost":
        mdl = CatBoostClassifier(
            iterations=140,
            learning_rate=0.035,
            depth=4,
            l2_leaf_reg=6.0,
            thread_count=1,
            random_seed=seed,
            verbose=0,
        )
        mdl.fit(X_tab, y)
        return mdl

    if name == "RandomForest":
        mdl = RandomForestClassifier(
            n_estimators=180,
            max_depth=5,
            min_samples_leaf=max(8, len(y) // 25),
            max_features="sqrt",
            n_jobs=1,
            random_state=seed,
        )
        mdl.fit(X_tab, y)
        return mdl

    if name == "L2_LogisticRegression":
        mdl = Pipeline(
            [
                ("scaler", StandardScaler()),
                ("clf", LogisticRegression(C=0.25, max_iter=600, solver="lbfgs", random_state=seed)),
            ]
        )
        mdl.fit(X_tab, y)
        return mdl

    if name in ("LSTM", "GRU", "TCN"):
        mdl = TorchHybridWrapper(name, seed=seed)
        mdl.fit(X_tab, X_seq, y)
        return mdl

    raise ValueError(f"Unknown model name: {name}")


def predict_model_proba(name: str, mdl: Any, X_tab: np.ndarray, X_seq: np.ndarray) -> np.ndarray:
    if name in ("LSTM", "GRU", "TCN"):
        return mdl.predict_proba(X_tab, X_seq)
    probs = np.asarray(mdl.predict_proba(X_tab)[:, 1], dtype=np.float64)
    return np.clip(probs, 1e-5, 1.0 - 1e-5)
