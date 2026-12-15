#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "=== 1. Deploying EA MQL5 files ==="
mkdir -p /opt/mt5/mt5/MQL5/Experts/QuantStackV6 \
         /opt/mt5/mt5/MQL5/Include/QuantStackV6 \
         /opt/mt5/mt5/MQL5/Presets
cp -a "$REPO_DIR/ea/Experts/QuantStackV6/QuantStackV6.mq5" /opt/mt5/mt5/MQL5/Experts/QuantStackV6/
cp -a "$REPO_DIR/ea/Experts/QuantStackV6/QuantStackV6_PureEA.mq5" /opt/mt5/mt5/MQL5/Experts/QuantStackV6/
cp -a "$REPO_DIR/ea/Include/QuantStackV6/"*.mqh /opt/mt5/mt5/MQL5/Include/QuantStackV6/
cp -a "$REPO_DIR/ea/Presets/"*.set /opt/mt5/mt5/MQL5/Presets/

echo "=== 2. Deploying Telegram Copier scripts ==="
mkdir -p /opt/quant_stack_v6/data
cp -a "$REPO_DIR/copier/"*.py /opt/quant_stack_v6/
chmod +x /opt/quant_stack_v6/telegram_copier.py /opt/quant_stack_v6/setup_tg_userbot.py

echo "=== 3. Deploying systemd services ==="
cp -a "$REPO_DIR/systemd/"*.service /etc/systemd/system/
systemctl daemon-reload

echo "=== Done! ==="
echo "Next steps on a fresh VPS:"
echo "  1. Copy/create /root/vps-hub/.env (TELEGRAM_BOT_TOKEN, TG_API_ID, TG_API_HASH, TG_SOURCE_CHANNELS)"
echo "  2. Install Node deps: cd /root/vps-hub && npm install"
echo "  3. Install Python Telethon in /opt/quant_stack_v6/venv: pip install telethon"
echo "  4. Run 1-time OTP login: /opt/quant_stack_v6/venv/bin/python3 /opt/quant_stack_v6/setup_tg_userbot.py"
echo "  5. Compile EA in MetaEditor64 & enable services: systemctl enable --now quant-v6-telegram quant-v6-tg-copier"
