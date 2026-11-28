"""Typed configuration loader for QUANT-STACK V6.0."""

from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path
from typing import Any, Dict

import yaml


ROOT_DIR = Path(__file__).resolve().parents[2]
DEFAULT_CONFIG_PATH = ROOT_DIR / "config" / "v6_config.yaml"


@dataclass(frozen=True)
class V6Config:
    raw: Dict[str, Any]

    @property
    def instrument(self) -> Dict[str, Any]:
        return self.raw["instrument"]

    @property
    def account(self) -> Dict[str, Any]:
        return self.raw["account"]

    @property
    def costs(self) -> Dict[str, Any]:
        return self.raw["costs"]

    @property
    def risk(self) -> Dict[str, Any]:
        return self.raw["risk"]

    @property
    def session(self) -> Dict[str, Any]:
        return self.raw["session"]

    @property
    def strategy(self) -> Dict[str, Any]:
        return self.raw["strategy"]

    @property
    def validation(self) -> Dict[str, Any]:
        return self.raw["validation"]


def load_config(path: Path | str | None = None) -> V6Config:
    cfg_path = Path(path) if path else DEFAULT_CONFIG_PATH
    with open(cfg_path, "r", encoding="utf-8") as f:
        data = yaml.safe_load(f)
    return V6Config(raw=data)
