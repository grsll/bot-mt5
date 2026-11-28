# QUANT-STACK V6.0 — Shadow Deployment Runbook (VPS Coexistence)

1. **Prinsip Nol Gangguan:** Biarkan `/opt/mt5/` (Legacy `V4.54`, akun `375193288`, `mt5-terminal.service`, `mt5-ml-engine.service`) berjalan tanpa perubahan apa pun.
2. **Direktori Terisolasi V6.0:** Buat `/opt/quant_stack_v6/` untuk kode `src/quant_stack_v6/`, `models/releases/v6.0.0_l2_logisticregression/`, `models/current`, dan `venv/` ringan (`fastapi`, `uvicorn`, `onnxruntime`, `numpy`, `pydantic` — **tanpa `torch` atau library training berat**).
3. **Install Systemd Sidecar:**
   - Salin `deploy/quant-v6-ml.service` ke `/etc/systemd/system/quant-v6-ml.service`.
   - Jalankan `systemctl daemon-reload && systemctl enable --now quant-v6-ml.service`.
   - Verifikasi `curl -s http://127.0.0.1:8765/v1/health` mengembalikan `"status":"OK"` dan `"feature_schema_hash":"fd4e414eac82c439"`.
4. **Whitelist HTTP Localhost di MT5 Shadow Instance:**
   - Pada terminal MT5 akun Demo Shadow (atau chart terpisah dengan `MagicNumber = 20260601`), buka `Tools -> Options -> Expert Advisors -> Allow WebRequest for listed URL` dan tambahkan `http://127.0.0.1:8765`.
5. **Observasi Wajib Minimal 30 Hari Shadow:**
   - Pantau `deploy/health_watchdog.py` setiap menit via cron/systemd timer.
   - Audit `qs6_signal_audit.csv` dan `qs6_trade_journal.csv` terhadap hasil backtest sebelum meminta persetujuan user untuk masuk ke **Phase 6 (Controlled Live Rollout 0.25% risk)**.
