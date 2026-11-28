"""CLI: Build Canonical Parquet Dataset & Data Quality Audit from Raw MT5 + External Data."""

from __future__ import annotations

import json
from pathlib import Path

from quant_stack_v6.config import ROOT_DIR, load_config
from quant_stack_v6.data_engine.canonical import save_canonical_bundle
from quant_stack_v6.data_engine.ingestion import (
    load_external_gcf_daily,
    load_raw_m1_csv,
    load_raw_usd_calendar,
    load_symbol_meta,
)
from quant_stack_v6.data_engine.validation import validate_and_clean_m1


def main() -> None:
    cfg = load_config()
    raw_dir = ROOT_DIR / "data" / "raw"
    can_dir = ROOT_DIR / "data" / "canonical"

    meta = load_symbol_meta(raw_dir / "qs6_symbol_meta.json")
    point = float(meta.get("point", cfg.instrument["point"]))
    pip_size = float(cfg.instrument["pip_size"])

    df_m1_raw = load_raw_m1_csv(raw_dir / "qs6_xauusd_m1_raw.csv", point=point, pip_size=pip_size)
    df_cal = load_raw_usd_calendar(raw_dir / "qs6_usd_calendar_raw.csv")
    df_gcf = load_external_gcf_daily(raw_dir / "external_gcf_daily.json")

    df_m1_clean, report = validate_and_clean_m1(df_m1_raw, df_gcf=df_gcf)
    counts = save_canonical_bundle(
        df_m1_clean=df_m1_clean,
        cal_df=df_cal,
        quality_report=report,
        out_dir=can_dir,
        before_min=int(cfg.session["news_shield_before_min"]),
        after_min=int(cfg.session["news_shield_after_min"]),
    )
    print(json.dumps({"status": "OK", "counts": counts, "report_summary": {
        "first_bar_utc": report["first_bar_utc"],
        "last_bar_utc": report["last_bar_utc"],
        "coverage_days": report["coverage_days"],
        "dropped_invalid_ohlc": report["dropped_invalid_ohlc"],
        "suspect_spike_bars": report["suspect_spike_bars"],
        "intraday_gaps_gt5m": report["intraday_gaps_gt5m"],
        "external_gcf_crosscheck": report["external_gcf_crosscheck"],
    }}, indent=2))


if __name__ == "__main__":
    main()
