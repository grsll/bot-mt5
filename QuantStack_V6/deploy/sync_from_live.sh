#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="/root/vps-hub/quantstack"
mkdir -p "$REPO_DIR/ea/Experts/QuantStackV6" \
         "$REPO_DIR/ea/Include/QuantStackV6" \
         "$REPO_DIR/ea/Presets" \
         "$REPO_DIR/copier" \
         "$REPO_DIR/systemd"

# 1. Sync EA MQL5 source & presets
cp -a /opt/mt5/mt5/MQL5/Experts/QuantStackV6/QuantStackV6.mq5 "$REPO_DIR/ea/Experts/QuantStackV6/"
[ -f /opt/mt5/mt5/MQL5/Experts/QuantStackV6/QuantStackV6_PureEA.mq5 ] && cp -a /opt/mt5/mt5/MQL5/Experts/QuantStackV6/QuantStackV6_PureEA.mq5 "$REPO_DIR/ea/Experts/QuantStackV6/"
cp -a /opt/mt5/mt5/MQL5/Include/QuantStackV6/*.mqh "$REPO_DIR/ea/Include/QuantStackV6/"
cp -a /opt/mt5/mt5/MQL5/Presets/QuantStackV6_*.set "$REPO_DIR/ea/Presets/"

# 2. Sync Telegram Copier Python scripts
cp -a /opt/quant_stack_v6/telegram_copier.py \
      /opt/quant_stack_v6/telegram_signal_parser.py \
      /opt/quant_stack_v6/setup_tg_userbot.py \
      "$REPO_DIR/copier/"

# 3. Sync systemd service definitions
cp -a /etc/systemd/system/quant-v6-telegram.service \
      /etc/systemd/system/quant-v6-tg-copier.service \
      "$REPO_DIR/systemd/"

echo "Synced EA, Copier, and systemd services into $REPO_DIR"
