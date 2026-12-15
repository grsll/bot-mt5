#!/usr/bin/env node
"use strict";

const fs = require("node:fs");
const fsp = require("node:fs/promises");
const path = require("node:path");
const { renderCandlestickChart, renderEquityChart } = require("./telegram-charts");

function loadEnvFile(envPath) {
  try {
    const raw = fs.readFileSync(envPath, "utf8");
    for (const line of raw.split(/\r?\n/)) {
      const trimmed = line.trim();
      if (!trimmed || trimmed.startsWith("#")) continue;
      const eq = trimmed.indexOf("=");
      if (eq <= 0) continue;
      const k = trimmed.slice(0, eq).trim();
      let v = trimmed.slice(eq + 1).trim();
      if ((v.startsWith('"') && v.endsWith('"')) || (v.startsWith("'") && v.endsWith("'"))) {
        v = v.slice(1, -1);
      }
      if (!process.env[k]) process.env[k] = v;
    }
  } catch {
    // ignore
  }
}

loadEnvFile(path.join(__dirname, "..", ".env"));

const BOT_TOKEN = process.env.TELEGRAM_BOT_TOKEN || "";
const ADMIN_CHAT_IDS = new Set(
  String(process.env.TG_ADMIN_CHAT_IDS || "")
    .split(",")
    .map((s) => s.trim())
    .filter((s) => /^-?\d+$/.test(s))
);
const MT5_FILES_DIR = process.env.MT5_FILES_DIR || "/opt/mt5/mt5/MQL5/Files";
const STATE_FILE = path.join(__dirname, "..", "data", "telegram-bot-state.json");
const EVENTS_FILE = path.join(MT5_FILES_DIR, "qs6_events.jsonl");
const HEARTBEAT_FILE = path.join(MT5_FILES_DIR, "qs6_heartbeat.json");
const MARKET_FILE = path.join(MT5_FILES_DIR, "qs6_market_state.json");
const TELEMETRY_FILE = path.join(MT5_FILES_DIR, "MP_SFN_LiveTelemetry.json");
const JOURNAL_FILE = path.join(MT5_FILES_DIR, "qs6_trade_journal.csv");
const RUNTIME_CFG_FILE = path.join(MT5_FILES_DIR, "qs6_runtime_config.txt");
const RISK_STATE_FILE = path.join(MT5_FILES_DIR, "qs6_risk_state.txt");
const QUANT_DATA_DIR = process.env.QUANT_DATA_DIR || "/opt/quant_stack_v6/data";
const USD_NEWS_CACHE_FILE = path.join(QUANT_DATA_DIR, "usd_news_cache.json");
const NEWS_FEED_URL = "https://nfs.faireconomy.media/ff_calendar_thisweek.json";

function getActivePairFiles() {
  return {
    label: "XAUUSD",
    symbol: "XAUUSD.r",
    prefix: "",
    eventsFile: EVENTS_FILE,
    heartbeatFile: HEARTBEAT_FILE,
    marketFile: MARKET_FILE,
    telemetryFile: TELEMETRY_FILE,
    journalFile: JOURNAL_FILE,
    runtimeCfgFile: RUNTIME_CFG_FILE,
  };
}

if (!BOT_TOKEN) {
  console.error("[TG_MON] ERROR: TELEGRAM_BOT_TOKEN is not set.");
  process.exit(1);
}

const API_BASE = `https://api.telegram.org/bot${BOT_TOKEN}`;

let state = {
  chatIds: [],
  mutedChatIds: [],
  lastUpdateId: 0,
  lastEventLine: 0,
  lastEventFileSize: 0,
  eaOfflineAlerted: false,
  copierPaused: false,
  lastDailyRecapDate: "",
  notifiedNewsIds: [],
};

let cachedNewsEvents = [];
let lastNewsFetchMs = 0;

function isAuthorizedChat(chatId) {
  if (ADMIN_CHAT_IDS.size === 0) return false;
  return ADMIN_CHAT_IDS.has(String(chatId));
}

function loadState() {
  try {
    if (fs.existsSync(STATE_FILE)) {
      const parsed = JSON.parse(fs.readFileSync(STATE_FILE, "utf8"));
      const hadObsolete = "aiGateMode" in parsed || "lastAiSlReviewUtc" in parsed;
      state = { ...state, ...parsed };
      delete state.aiGateMode;
      delete state.lastAiSlReviewUtc;
      if (!Array.isArray(state.chatIds)) state.chatIds = [];
      if (!Array.isArray(state.mutedChatIds)) state.mutedChatIds = [];
      if (ADMIN_CHAT_IDS.size > 0) {
        state.chatIds = state.chatIds.filter((id) => ADMIN_CHAT_IDS.has(String(id)));
      }
      if (hadObsolete) {
        saveState();
      }
    }
  } catch (err) {
    console.error("[TG_MON] Failed to load state:", err.message);
  }
}

function saveState() {
  try {
    fs.mkdirSync(path.dirname(STATE_FILE), { recursive: true });
    fs.writeFileSync(STATE_FILE, JSON.stringify(state, null, 2));
  } catch (err) {
    console.error("[TG_MON] Failed to save state:", err.message);
  }
}

function escHtml(s) {
  return String(s ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;");
}

function fmtWib(utcSec) {
  const ms = (Number(utcSec) > 0 ? Number(utcSec) * 1000 : Date.now()) + 7 * 3600 * 1000;
  const d = new Date(ms);
  const yyyy = d.getUTCFullYear();
  const mm = String(d.getUTCMonth() + 1).padStart(2, "0");
  const dd = String(d.getUTCDate()).padStart(2, "0");
  const hh = String(d.getUTCHours()).padStart(2, "0");
  const mi = String(d.getUTCMinutes()).padStart(2, "0");
  const ss = String(d.getUTCSeconds()).padStart(2, "0");
  return `${yyyy}-${mm}-${dd} ${hh}:${mi}:${ss} WIB`;
}

function fmtWibTime(utcSec) {
  const ms = (Number(utcSec) > 0 ? Number(utcSec) * 1000 : Date.now()) + 7 * 3600 * 1000;
  const d = new Date(ms);
  const hh = String(d.getUTCHours()).padStart(2, "0");
  const mi = String(d.getUTCMinutes()).padStart(2, "0");
  return `${hh}:${mi} WIB`;
}

function fmtDur(sec) {
  const s = Math.max(0, Math.floor(Number(sec) || 0));
  if (s < 60) return `${s}d`;
  const m = Math.floor(s / 60);
  const rs = s % 60;
  if (m < 60) return `${m}m ${rs}d`;
  const h = Math.floor(m / 60);
  const rm = m % 60;
  return `${h}j ${rm}m`;
}

function fmtSign(val, decimals = 2) {
  const n = Number(val) || 0;
  const sign = n > 0 ? "+" : "";
  return `${sign}${n.toFixed(decimals)}`;
}

let cachedInitialBalance = 0;
function readInitialBalance() {
  if (cachedInitialBalance > 0) return cachedInitialBalance;
  try {
    const raw = fs.readFileSync(EVENTS_FILE, "utf8");
    for (const line of raw.split(/\r?\n/)) {
      const t = line.trim();
      if (!t || t[0] !== "{") continue;
      try {
        const ev = JSON.parse(t);
        const bal = Number(ev?.balance || 0);
        if (bal > 0) {
          cachedInitialBalance = bal;
          return bal;
        }
      } catch {
        // ignore
      }
    }
  } catch {
    // ignore
  }
  return 0;
}

function readTodayDayStartEq() {
  try {
    const raw = fs.readFileSync(RISK_STATE_FILE, "utf8");
    let curDay = 0;
    let dayStartEq = 0;
    for (const line of raw.split(/\r?\n/)) {
      const idx = line.indexOf("=");
      if (idx <= 0) continue;
      const k = line.slice(0, idx).trim();
      const v = line.slice(idx + 1).trim();
      if (k === "cur_srv_day") curDay = Math.trunc(Number(v || 0));
      else if (k === "day_start_eq") dayStartEq = Number(v || 0);
    }
    const wibDayNow = Math.floor((Math.floor(Date.now() / 1000) + 25200) / 86400);
    if (curDay === wibDayNow && dayStartEq > 0) return dayStartEq;
  } catch {
    // ignore
  }
  return 0;
}

function resolveAccountTodayPL(_equityOrBalance, fallbackPl) {
  // Always use trade-based realized/total PL so deposits/withdrawals never pollute PnL
  return Number(fallbackPl || 0);
}

async function tgCall(method, payload = {}, timeoutMs = 15000) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    const res = await fetch(`${API_BASE}/${method}`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(payload),
      signal: controller.signal,
    });
    return await res.json();
  } catch (err) {
    return { ok: false, description: err.message };
  } finally {
    clearTimeout(timer);
  }
}

async function sendMessage(chatId, htmlText, extra = {}) {
  const res = await tgCall("sendMessage", {
    chat_id: chatId,
    text: htmlText,
    parse_mode: "HTML",
    disable_web_page_preview: true,
    ...extra,
  });
  if (!res.ok) {
    console.error(`[TG_MON] sendMessage(${chatId}) failed:`, res.description);
  }
  return res;
}

async function broadcast(htmlText) {
  const activeChats = state.chatIds.filter(
    (id) => isAuthorizedChat(id) && !state.mutedChatIds.includes(id)
  );
  if (activeChats.length === 0) return;
  for (const chatId of activeChats) {
    await sendMessage(chatId, htmlText);
  }
}

async function sendPhoto(chatId, pngBuffer, captionHtml = "") {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 20000);
  try {
    const form = new FormData();
    form.append("chat_id", String(chatId));
    if (captionHtml) {
      form.append("caption", captionHtml.slice(0, 1020));
      form.append("parse_mode", "HTML");
    }
    form.append("photo", new Blob([pngBuffer], { type: "image/png" }), "chart.png");
    const res = await fetch(`${API_BASE}/sendPhoto`, {
      method: "POST",
      body: form,
      signal: controller.signal,
    });
    const data = await res.json();
    if (!data.ok) {
      console.error(`[TG_MON] sendPhoto(${chatId}) failed:`, data.description);
    }
    return data;
  } catch (err) {
    console.error(`[TG_MON] sendPhoto(${chatId}) error:`, err.message);
    return { ok: false, description: err.message };
  } finally {
    clearTimeout(timer);
  }
}

async function broadcastPhoto(pngBuffer, captionHtml = "") {
  const activeChats = state.chatIds.filter(
    (id) => isAuthorizedChat(id) && !state.mutedChatIds.includes(id)
  );
  if (activeChats.length === 0) return;
  for (const chatId of activeChats) {
    await sendPhoto(chatId, pngBuffer, captionHtml);
  }
}

async function readJsonSafe(filePath) {
  try {
    const raw = await fsp.readFile(filePath, "utf8");
    return JSON.parse(raw);
  } catch {
    return null;
  }
}

function readRuntimeConfigMap() {
  const out = {};
  try {
    if (!fs.existsSync(RUNTIME_CFG_FILE)) return out;
    const raw = fs.readFileSync(RUNTIME_CFG_FILE, "utf8");
    for (const line of raw.split(/\r?\n/)) {
      const t = line.trim();
      if (!t || t.startsWith("#")) continue;
      const idx = t.indexOf("=");
      if (idx > 0) {
        out[t.slice(0, idx).trim()] = t.slice(idx + 1).trim();
      }
    }
  } catch {
    // ignore
  }
  return out;
}

function readRuntimeLot() {
  const map = readRuntimeConfigMap();
  const val = Number(map.lot_turbo || map.lot_normal || map.lot_boost || 0.08);
  return Number.isFinite(val) && val > 0 ? val.toFixed(2) : "0.08";
}

function readRuntimePureEaLot() {
  const map = readRuntimeConfigMap();
  const val = Number(map.lot_pure_ea || 0.10);
  return Number.isFinite(val) && val > 0 ? val.toFixed(2) : "0.10";
}

function readRuntimePauseEa() {
  const map = readRuntimeConfigMap();
  return Number(map.pause_ea || 0) !== 0;
}

function isCopierEffectivelyPaused() {
  const map = readRuntimeConfigMap();
  const runtimePaused = Number(map.pause_ea || 0) !== 0 || (map.tg_copier !== undefined && Number(map.tg_copier) === 0);
  return Boolean(state.copierPaused) || runtimePaused;
}

function isPureEaEffectivelyEnabled() {
  const map = readRuntimeConfigMap();
  if (Number(map.pause_ea || 0) !== 0) return false;
  return map.pure_ea === undefined ? true : Number(map.pure_ea) !== 0;
}

function writeRuntimeConfigPatch(patchObj = {}) {
  const cur = readRuntimeConfigMap();
  const merged = {
    mode_profile: cur.mode_profile || "DUAL",
    updated_utc: String(Math.floor(Date.now() / 1000)),
    pause_ea: cur.pause_ea ?? "0",
    weekend_only: cur.weekend_only ?? "0",
    tg_copier: cur.tg_copier ?? "1",
    pure_ea: cur.pure_ea ?? "1",
    pb_a: cur.pb_a ?? "0",
    pb_b: cur.pb_b ?? "0",
    s02: cur.s02 ?? "1",
    s12: cur.s12 ?? "0",
    s16: cur.s16 ?? "1",
    s18: cur.s18 ?? "1",
    s24: cur.s24 ?? "1",
    s25: cur.s25 ?? "1",
    pb_f: cur.pb_f ?? "0",
    pb_g: cur.pb_g ?? "0",
    lot_turbo: cur.lot_turbo ?? "0.08",
    lot_boost: cur.lot_boost ?? "0.08",
    lot_normal: cur.lot_normal ?? "0.08",
    lot_pure_ea: cur.lot_pure_ea ?? "0.10",
    min_sl_pips: cur.min_sl_pips ?? "20.0",
    max_sl_pips: cur.max_sl_pips ?? "42.0",
    tp1_r: cur.tp1_r ?? "1.15",
    tp2_r: cur.tp2_r ?? "1.45",
  };
  for (const [k, v] of Object.entries(patchObj)) {
    merged[k] = String(v);
  }
  merged.updated_utc = String(Math.floor(Date.now() / 1000));

  const lines = [
    `# QuantStackV6 Live Runtime Control (XAUUSD.r · Dual System: TG Copier + Pure EA)`,
    `mode_profile=${merged.mode_profile}`,
    `updated_utc=${merged.updated_utc}`,
    `pause_ea=${merged.pause_ea}`,
    `weekend_only=${merged.weekend_only}`,
    `tg_copier=${merged.tg_copier}`,
    `pure_ea=${merged.pure_ea}`,
    `pb_a=${merged.pb_a}`,
    `pb_b=${merged.pb_b}`,
    `s02=${merged.s02}`,
    `s12=${merged.s12}`,
    `s16=${merged.s16}`,
    `s18=${merged.s18}`,
    `s24=${merged.s24}`,
    `s25=${merged.s25}`,
    `pb_f=${merged.pb_f}`,
    `pb_g=${merged.pb_g}`,
    `lot_turbo=${merged.lot_turbo}`,
    `lot_boost=${merged.lot_boost}`,
    `lot_normal=${merged.lot_normal}`,
    `lot_pure_ea=${merged.lot_pure_ea}`,
    `min_sl_pips=${merged.min_sl_pips}`,
    `max_sl_pips=${merged.max_sl_pips}`,
    `tp1_r=${merged.tp1_r}`,
    `tp2_r=${merged.tp2_r}`,
  ];
  const body = `${lines.join("\n")}\n`;
  fs.mkdirSync(path.dirname(RUNTIME_CFG_FILE), { recursive: true });
  const tmp = `${RUNTIME_CFG_FILE}.tmp`;
  fs.writeFileSync(tmp, body, "utf8");
  fs.renameSync(tmp, RUNTIME_CFG_FILE);
  return merged;
}

async function buildLiveChartBuffer(tfInput = "M5", highlightTrade = null) {
  const pf = getActivePairFiles();
  const allowed = new Set(["M1", "M5", "M15", "M30", "H1", "H4"]);
  const tf = allowed.has(String(tfInput || "").toUpperCase()) ? String(tfInput).toUpperCase() : "M5";
  const ohlcvPath = path.join(MT5_FILES_DIR, `qs6_${pf.prefix}ohlcv_${tf}.json`);
  const [ohlcv, mkt, tel] = await Promise.all([
    readJsonSafe(ohlcvPath),
    readJsonSafe(pf.marketFile),
    readJsonSafe(pf.telemetryFile),
  ]);
  if (!ohlcv || !Array.isArray(ohlcv.candles) || ohlcv.candles.length < 5) {
    return null;
  }
  return renderCandlestickChart({
    tf,
    symbol: ohlcv.symbol || mkt?.symbol || pf.symbol,
    candles: ohlcv.candles,
    market: mkt || {},
    openPositions: Array.isArray(tel?.openPositions) ? tel.openPositions : [],
    highlightTrade,
  });
}

async function buildEquityChartBuffer() {
  try {
    const pf = getActivePairFiles();
    const [raw, hb] = await Promise.all([
      fsp.readFile(pf.journalFile, "utf8"),
      readJsonSafe(pf.heartbeatFile),
    ]);
    const lines = raw.split(/\r?\n/).filter((l) => l.trim().length > 0);
    if (lines.length <= 1) return null;
    const rows = lines.slice(1).map((l) => {
      const c = l.split(";");
      return {
        closeUtc: Number(c[0] || 0),
        netPl: Number(c[4] || 0),
        rMult: Number(c[6] || 0),
      };
    });
    return renderEquityChart({
      rows,
      balance: Number(hb?.balance || 0),
      equity: Number(hb?.equity || 0),
    });
  } catch {
    return null;
  }
}

function formatPlaybookBadge(playbook = "") {
  const pb = String(playbook || "").toUpperCase();
  if (!pb || pb === "TG_SIGNAL_COPIER") return "📡 TG Copier";
  if (pb.includes("S24")) return "🤖 Pure EA (XAU) · M5 Fast Scalp";
  if (pb.includes("S25")) return "🤖 Pure EA (XAU) · M1 Trend Swing";
  if (pb.includes("S02")) return "🤖 Pure EA (XAU) · EMA Ribbon";
  if (pb.includes("S16")) return "🤖 Pure EA (XAU) · Strong Engulf";
  if (pb.includes("S18")) return "🤖 Pure EA (XAU) · M5 Swing PB";
  if (pb.includes("PB_A")) return "🤖 Pure EA (XAU) · Breakout";
  if (pb.includes("PB_B")) return "🤖 Pure EA (XAU) · Trend Pullback";
  if (pb.includes("PB_F")) return "🤖 Pure EA (XAU) · Fibo Retrace";
  if (pb.includes("PB_G")) return "🤖 Pure EA (XAU) · SNR Bounce";
  return `🤖 Pure EA (XAU) · ${escHtml(playbook)}`;
}

function sanitizeTgText(v) {
  let s = String(v ?? "");
  if (!s) return s;
  s = s.replace(/Sinyal\s+Telegram\s*\[(?:\[[^\]]*\]|[^\]])*\]\s*/gi, "TG Copier ");
  s = s.replace(/Full\s+Telegram\s+Copier/gi, "TG Copier");
  s = s.replace(/\bTG_SIGNAL_COPIER\b/gi, "TG Copier");
  s = s.replace(/\bREADY_TG_COPIER\b/gi, "READY");
  return s.replace(/\s{2,}/g, " ").trim();
}

function formatEventMessage(ev) {
  const ts = fmtWibTime(ev.utc);
  const gearLabel = sanitizeTgText(ev.gear || "DUAL");
  if (ev.type === "STARTUP") {
    return [
      `🚀 <b>QUANTSTACK V6.2 DUAL AKTIF</b> · ${escHtml(ev.symbol)} (${escHtml(gearLabel)})`,
      `💰 Bal <b>${Number(ev.balance || 0).toFixed(2)}</b> | Eq <b>${Number(ev.equity || 0).toFixed(2)} USC</b>`,
      `🕒 ${ts}`,
    ].join("\n");
  }

  if (ev.type === "ENTRY") {
    const isBuy = String(ev.direction).toUpperCase() === "BUY";
    const icon = isBuy ? "🟢" : "🔴";
    const src = formatPlaybookBadge(ev.playbook);
    const entryPx = Number(ev.entryPrice || 0);
    const slPx = Number(ev.sl || 0);
    const tpPx = Number(ev.tp || 0);
    const slPips = Number(ev.slPips || 0) > 0 ? Number(ev.slPips) : (entryPx > 0 && slPx > 0 ? Math.abs(entryPx - slPx) * 10 : 0);
    const tpPips = Number(ev.tpPips || 0) > 0 ? Number(ev.tpPips) : (entryPx > 0 && tpPx > 0 ? Math.abs(tpPx - entryPx) * 10 : 0);
    return [
      `${icon} <b>${escHtml(ev.direction)} ${escHtml(ev.symbol)}</b> · L${ev.layer}/${ev.totalLayers} · <b>${Number(ev.lot || 0).toFixed(2)} lot</b>`,
      `📍 <b>${entryPx.toFixed(2)}</b> | 🛑 <b>${slPx.toFixed(2)}</b> (-${slPips.toFixed(1)} pips) | 🎯 <b>${tpPx.toFixed(2)}</b> (+${tpPips.toFixed(1)} pips)`,
      `${src} · ${escHtml(gearLabel)} · <code>#${ev.ticket}</code> · ${ts}`,
    ].join("\n");
  }

  if (ev.type === "SL_PLUS") {
    const isBuy = String(ev.direction).toUpperCase() === "BUY";
    const entryPx = Number(ev.entryPrice || 0);
    const newSlPx = Number(ev.newSl || 0);
    const lockPips = entryPx > 0 && newSlPx > 0 ? (isBuy ? (newSlPx - entryPx) * 10 : (entryPx - newSlPx) * 10) : 0;
    return [
      `🛡️ <b>SL+ LOCK · ${escHtml(ev.direction)} L${ev.layer}</b> (<code>#${ev.ticket}</code>)`,
      `📍 ${entryPx.toFixed(2)} → 🔒 <b>${newSlPx.toFixed(2)}</b> (<b>${fmtSign(lockPips, 1)} pips</b> · ${fmtSign(ev.lockR)}R) · ${ts}`,
    ].join("\n");
  }

  if (ev.type === "CLOSE") {
    const out = String(ev.outcome || "CLOSED");
    let tag = "⚪ CLOSED";
    if (out === "TP_HIT") tag = "🎯 TP HIT";
    else if (out === "SL_PLUS_BE") tag = "🛡️ SL+ BE";
    else if (out === "SL_HIT") tag = "🛑 SL HIT";
    else if (out === "TIME_STOP") tag = "⏱️ TIME-STOP";
    else if (out === "EA_HARVEST_PROFIT") tag = "🏆 HARVEST";
    else if (out === "MANUAL_CLOSE") tag = "🖐️ MANUAL";

    const isBuy = String(ev.direction).toUpperCase() === "BUY";
    const openPx = Number(ev.openPrice || 0);
    const closePx = Number(ev.closePrice || 0);
    const movePips =
      openPx > 0 && closePx > 0
        ? (isBuy ? (closePx - openPx) * 10 : (openPx - closePx) * 10)
        : Number(ev.lot || 0) > 0
          ? Number(ev.netPl || 0) / (Number(ev.lot) * 10)
          : 0;
    const plEmoji = Number(ev.netPl) >= 0 ? "📈" : "📉";
    const dailyPlReal = resolveAccountTodayPL(ev.balance, ev.dailyRealized);
    const srcClose = formatPlaybookBadge(ev.playbook);
    return [
      `<b>${tag} · ${escHtml(ev.direction)} L${ev.layer}</b> (${Number(ev.lot || 0).toFixed(2)} lot)`,
      `${plEmoji} <b>${fmtSign(ev.netPl)} USC</b> (<b>${fmtSign(movePips, 1)} pips</b>) · ${openPx.toFixed(2)} → ${closePx.toFixed(2)}`,
      `${srcClose} | 📅 Hari ini: <b>${fmtSign(dailyPlReal)} USC</b> | Bal: <b>${Number(ev.balance || 0).toFixed(2)}</b>`,
      `⏳ ${fmtDur(ev.durationSec)} · <code>#${ev.ticket}</code> · ${ts}`,
    ].join("\n");
  }

  if (ev.type === "RISK_ALERT") {
    const codeStr = String(ev.code || "");
    const isGood = codeStr.includes("PLACED") || codeStr.includes("SET_BE") || codeStr.includes("HARVEST") || codeStr.includes("MODIFY");
    const icon = isGood ? "📌" : "⚠️";
    const dailyPlAlert = resolveAccountTodayPL(ev.equity || ev.balance, ev.dailyPL);
    return [
      `${icon} <b>${escHtml(codeStr)}</b>`,
      `${escHtml(ev.message)}`,
      `📅 Hari ini: <b>${fmtSign(dailyPlAlert)} USC</b> · Bal: <b>${Number(ev.balance || 0).toFixed(2)}</b> · ${ts}`,
    ].join("\n");
  }

  return null;
}

async function pollEventFile(filePath, lineKey, sizeKey) {
  try {
    if (!fs.existsSync(filePath)) return;
    const st = await fsp.stat(filePath);
    const prevSize = Number(state[sizeKey] || 0);

    if (st.size < prevSize) {
      state[lineKey] = 0;
    }
    state[sizeKey] = st.size;

    const raw = await fsp.readFile(filePath, "utf8");
    const lines = raw.split(/\r?\n/).filter((l) => l.trim().length > 0);
    if (lines.length <= Number(state[lineKey] || 0)) return;

    const newLines = lines.slice(Number(state[lineKey] || 0));
    state[lineKey] = lines.length;
    saveState();

    for (const line of newLines) {
      try {
        const ev = JSON.parse(line);
        const msg = formatEventMessage(ev);
        if (!msg) continue;
        if (ev.type === "ENTRY" || ev.type === "CLOSE") {
          try {
            const hl =
              ev.type === "ENTRY"
                ? { entryPrice: ev.entryPrice, sl: ev.sl, tp: ev.tp, direction: ev.direction }
                : { entryPrice: ev.openPrice, closePrice: ev.closePrice, direction: ev.direction };
            const png = await buildLiveChartBuffer("M5", hl);
            if (png) {
              await broadcastPhoto(png, msg);
              continue;
            }
          } catch (chartErr) {
            console.error("[TG_MON] Event chart render error:", chartErr.message);
          }
        }
        await broadcast(msg);
      } catch (parseErr) {
        console.error("[TG_MON] Bad JSONL line:", parseErr.message);
      }
    }
  } catch (err) {
    console.error("[TG_MON] pollEventFile(XAU) error:", err.message);
  }
}

async function pollEvents() {
  await pollEventFile(EVENTS_FILE, "lastEventLine", "lastEventFileSize");
}

async function checkHeartbeat() {
  const hb = await readJsonSafe(HEARTBEAT_FILE);
  if (!hb || !hb.utc) return;
  const nowSec = Math.floor(Date.now() / 1000);
  const ageSec = nowSec - Number(hb.utc);
  if (ageSec > 180 && !state.eaOfflineAlerted) {
    state.eaOfflineAlerted = true;
    saveState();
    await broadcast(
      `🚨 <b>PERINGATAN: MT5 BOT TERHENTI</b>\n` +
      `━━━━━━━━━━━━━━━━━━━━\n` +
      `Terminal MT5 belum mengirim heartbeat selama <b>${fmtDur(ageSec)}</b>.\n` +
      `Terakhir aktif: ${fmtWib(hb.utc)}`
    );
  } else if (ageSec <= 90 && state.eaOfflineAlerted) {
    state.eaOfflineAlerted = false;
    saveState();
    await broadcast(
      `✅ <b>MT5 BOT KEMBALI ONLINE</b>\n` +
      `━━━━━━━━━━━━━━━━━━━━\n` +
      `Symbol: <b>${escHtml(hb.symbol)}</b> | Mode: <b>AUTO TRADE</b>\n` +
      `Balance: <b>${Number(hb.balance || 0).toFixed(2)} USC</b>`
    );
  }

  // Detect broker connection timeout/disconnect (EA alive, but balance/equity dropped to 0)
  if (ageSec <= 90) {
    const bal = Number(hb.balance || 0);
    const eq = Number(hb.equity || 0);
    if (bal <= 0 && eq <= 0) {
      if (!state.brokerDisconnectedSince) {
        state.brokerDisconnectedSince = nowSec;
        saveState();
      } else if (nowSec - Number(state.brokerDisconnectedSince) >= 45 && !state.brokerTimeoutAlerted) {
        state.brokerTimeoutAlerted = true;
        saveState();
        const dur = nowSec - Number(state.brokerDisconnectedSince);
        await broadcast(
          `⚠️ <b>PERINGATAN: MT5 TIMEOUT / PUTUS DARI BROKER</b>\n` +
          `━━━━━━━━━━━━━━━━━━━━\n` +
          `Koneksi MT5 ke server broker terputus/timeout selama <b>${fmtDur(dur)}</b>.\n` +
          `MT5 sedang otomatis mencari/reconnect Access Server lain.`
        );
      }
    } else {
      const wasAlerted = Boolean(state.brokerTimeoutAlerted);
      if (state.brokerDisconnectedSince || wasAlerted) {
        state.brokerDisconnectedSince = 0;
        state.brokerTimeoutAlerted = false;
        saveState();
      }
      if (wasAlerted) {
        await broadcast(
          `✅ <b>MT5 TERHUBUNG KEMBALI KE BROKER</b>\n` +
          `━━━━━━━━━━━━━━━━━━━━\n` +
          `Balance: <b>${bal.toFixed(2)} USC</b> | Equity: <b>${eq.toFixed(2)} USC</b>`
        );
      }
    }
  }
}

async function buildStatusReport() {
  const pf = getActivePairFiles();
  const [hb, mkt, tel] = await Promise.all([
    readJsonSafe(pf.heartbeatFile),
    readJsonSafe(pf.marketFile),
    readJsonSafe(pf.telemetryFile),
  ]);
  if (!hb && !mkt && !tel) return `⚠️ Data terminal MT5 ${pf.label} belum tersedia.`;
  const ageSec = hb?.utc ? Math.max(0, Math.floor(Date.now() / 1000) - Number(hb.utc)) : 9999;
  const onlineIcon = ageSec <= 120 ? "🟢 ONLINE" : `🔴 STALE (${fmtDur(ageSec)})`;
  const diag = tel?.decisionExplain || tel?.decisionDiag || {};
  const acc = tel?.account || {};
  const accLogin = acc.login ? ` · Akun <code>${escHtml(acc.login)}</code>` : "";
  const lot = readRuntimeLot();
  const lotEa = readRuntimePureEaLot();
  const copierState = isCopierEffectivelyPaused() ? "⏸️ PAUSED" : "▶️ AKTIF";
  const pureEaState = isPureEaEffectivelyEnabled() ? "▶️ AKTIF" : "⏸️ OFF";
  const stBal = Number(acc.balance ?? hb?.balance ?? 0);
  const stEq = Number(acc.equity ?? hb?.equity ?? 0);
  const stTodayPl = resolveAccountTodayPL(stEq || stBal, hb?.realized_today);
  return [
    `📊 <b>STATUS QUANTSTACK V6 (${pf.label})</b> · ${onlineIcon}${accLogin}`,
    `💵 ${escHtml(mkt?.symbol || hb?.symbol || pf.symbol)} <b>${mkt?.bid ?? "-"}</b> (Sp ${mkt?.spreadPips ?? "-"}p) · ${escHtml(mkt?.trend || "-")}`,
    `📡 TG Copier: <b>${copierState}</b> (Lot <b>${escHtml(lot)}</b>) | 🤖 Pure EA (XAU): <b>${pureEaState}</b> (Lot <b>${escHtml(lotEa)}</b>)`,
    `📌 Open: <b>${hb?.open_positions ?? 0}</b> | 💰 Bal: <b>${stBal.toFixed(2)}</b> | Eq: <b>${stEq.toFixed(2)} USC</b> | Hari ini: <b>${fmtSign(stTodayPl)} USC</b>`,
    `🔍 ${escHtml(sanitizeTgText(diag.headline || hb?.last_status || "READY"))}`,
  ].join("\n");
}

async function buildPositionsReport() {
  const pf = getActivePairFiles();
  const tel = await readJsonSafe(pf.telemetryFile);
  const list = Array.isArray(tel?.openPositions) ? tel.openPositions : [];
  if (list.length === 0) {
    return `📭 <b>POSISI TERBUKA (${pf.label}): 0</b>`;
  }
  const lines = [`📌 <b>POSISI TERBUKA · ${pf.label} (${list.length})</b>`];
  let totalPl = 0;
  for (const p of list) {
    totalPl += Number(p.profit || 0);
    const isBuy = String(p.direction).toUpperCase() === "BUY";
    const icon = isBuy ? "🟢" : "🔴";
    const slTag = p.slProtected ? "🛡️" : "🛑";
    const openPx = Number(p.openPrice || 0);
    const slPx = Number(p.sl || 0);
    const tpPx = Number(p.tp || 0);
    const slPips = openPx > 0 && slPx > 0 ? (isBuy ? (slPx - openPx) * 10 : (openPx - slPx) * 10) : null;
    const tpPips = openPx > 0 && tpPx > 0 ? (isBuy ? (tpPx - openPx) * 10 : (openPx - tpPx) * 10) : null;
    const slPipsTxt = slPips !== null ? ` (${fmtSign(slPips, 1)}p)` : "";
    const tpPipsTxt = tpPips !== null ? ` (${fmtSign(tpPips, 1)}p)` : "";
    lines.push(
      `${icon} <b>${escHtml(p.direction)} L${p.layerIndex || 1}</b> ${Number(p.volume || 0).toFixed(2)} lot · <b>${fmtSign(p.profit)} USC</b> (${fmtSign(p.pips, 1)} pips)\n` +
      `   ${openPx.toFixed(2)} → ${Number(p.currentPrice || 0).toFixed(2)} | ${slTag}${slPx.toFixed(2)}${slPipsTxt} | 🎯${tpPx.toFixed(2)}${tpPipsTxt}`
    );
  }
  lines.push(`💵 Total Floating: <b>${fmtSign(totalPl)} USC</b>`);
  return lines.join("\n");
}

async function buildBalanceReport() {
  const pf = getActivePairFiles();
  const [hb, tel] = await Promise.all([readJsonSafe(pf.heartbeatFile), readJsonSafe(pf.telemetryFile)]);
  const acc = tel?.account || {};
  const bal = Number(acc.balance ?? hb?.balance ?? 0);
  const eq = Number(acc.equity ?? hb?.equity ?? 0);
  const fpl = Number(acc.floatingPL ?? eq - bal);
  const bot = tel?.bot || {};
  const realToday = resolveAccountTodayPL(bal, bot.realizedPLToday ?? hb?.realized_today ?? 0);
  const totToday = resolveAccountTodayPL(eq, bot.totalPLToday ?? realToday + fpl);
  const lot = readRuntimeLot();
  const accInfo = acc.login ? ` · Akun <code>${escHtml(acc.login)}</code>` : "";
  return [
    `💰 <b>SALDO &amp; EQUITY (${pf.label})</b>${accInfo}`,
    `🏦 Bal: <b>${bal.toFixed(2)}</b> | Eq: <b>${eq.toFixed(2)} USC</b> (FPL <b>${fmtSign(fpl)}</b>)`,
    `📅 Realized Hari Ini: <b>${fmtSign(realToday)} USC</b> | Total: <b>${fmtSign(totToday)} USC</b>`,
    `⚙️ Mode: <b>AUTO TRADE</b> | Lot/Layer: <b>${escHtml(lot)}</b>`,
  ].join("\n");
}

async function buildStatsAndHistory(mode = "stats") {
  try {
    const pf = getActivePairFiles();
    const raw = await fsp.readFile(pf.journalFile, "utf8");
    const lines = raw.split(/\r?\n/).filter((l) => l.trim().length > 0);
    if (lines.length <= 1) return "📭 Belum ada riwayat trade tertutup.";
    const rows = lines.slice(1).map((l) => {
      const c = l.split(";");
      return {
        closeUtc: Number(c[0] || 0),
        posId: c[1] || "",
        symbol: c[2] || "",
        lot: Number(c[3] || 0),
        netPl: Number(c[4] || 0),
        initRisk: Number(c[5] || 0),
        rMult: Number(c[6] || 0),
        comment: c[7] || "",
      };
    });

    if (mode === "history") {
      const evMap = new Map();
      try {
        const evRaw = await fsp.readFile(pf.eventsFile, "utf8");
        for (const el of evRaw.split(/\r?\n/)) {
          const t = el.trim();
          if (!t || t[0] !== "{") continue;
          try {
            const ev = JSON.parse(t);
            const tk = ev?.ticket ? String(ev.ticket) : "";
            if (!tk) continue;
            const cur = evMap.get(tk) || {};
            if (ev.type === "ENTRY") {
              if (Number(ev.entryPrice) > 0) cur.openPrice = Number(ev.entryPrice);
              if (Number(ev.sl) > 0) cur.sl = Number(ev.sl);
              if (Number(ev.tp) > 0) cur.tp = Number(ev.tp);
              if (ev.direction) cur.direction = String(ev.direction).toUpperCase();
            } else if (ev.type === "CLOSE") {
              if (Number(ev.openPrice) > 0) cur.openPrice = Number(ev.openPrice);
              if (Number(ev.closePrice) > 0) cur.closePrice = Number(ev.closePrice);
              if (ev.direction) cur.direction = String(ev.direction).toUpperCase();
            }
            evMap.set(tk, cur);
          } catch {
            // ignore
          }
        }
      } catch {
        // ignore
      }

      const recent = rows.slice(-8).reverse();
      const out = [`🧾 <b>8 TRADE TERAKHIR</b>`, `━━━━━━━━━━━━━━━━━━━━`];
      for (const r of recent) {
        const icon = r.netPl > 0 ? (r.comment.includes("[tp") ? "🎯" : "🛡️") : "🛑";
        const info = evMap.get(String(r.posId));
        let pipsVal = r.lot > 0 ? r.netPl / (r.lot * 10) : 0;
        let priceLine = "";
        if (info && info.openPrice > 0 && info.closePrice > 0) {
          const isBuy = info.direction === "BUY";
          if (info.direction === "BUY" || info.direction === "SELL") {
            pipsVal = isBuy ? (info.closePrice - info.openPrice) * 10 : (info.openPrice - info.closePrice) * 10;
          }
          priceLine = ` · ${info.openPrice.toFixed(2)} → ${info.closePrice.toFixed(2)}`;
        }
        out.push(
          `${icon} <code>#${r.posId}</code> ${r.lot.toFixed(2)}L | <b>${fmtSign(r.netPl)} USC</b> (<b>${fmtSign(pipsVal, 1)} pips</b>)\n` +
          `   ${escHtml(sanitizeTgText(r.comment))}${priceLine} · ${fmtWib(r.closeUtc)}`
        );
      }
      return out.join("\n");
    }

    const w = rows.filter((r) => r.netPl > 0);
    const l = rows.filter((r) => r.netPl <= 0);
    const gw = w.reduce((a, b) => a + b.netPl, 0);
    const gl = Math.abs(l.reduce((a, b) => a + b.netPl, 0));
    const net = gw - gl;
    const initBal = readInitialBalance();
    const hbStats = await readJsonSafe(pf.heartbeatFile);
    const telStats = await readJsonSafe(pf.telemetryFile);
    const curEq = Number(telStats?.account?.equity ?? hbStats?.equity ?? 0);
    const netCashflowAll = Number(telStats?.account?.netCashflowAll || 0);
    const baseCap = netCashflowAll > 0 ? netCashflowAll : initBal;
    const acctNet = baseCap > 0 && curEq > 0 ? curEq - baseCap : net;
    const wrPct = rows.length > 0 ? (w.length / rows.length) * 100 : 0;
    const pfVal = gl > 0 ? gw / gl : gw > 0 ? 99.9 : 0;
    const avgW = w.length > 0 ? gw / w.length : 0;
    const avgL = l.length > 0 ? gl / l.length : 0;

    return [
      `📈 <b>STATISTIK PERFORMA (QUANTSTACK V6)</b>`,
      `━━━━━━━━━━━━━━━━━━━━`,
      `🔢 Total Trade: <b>${rows.length}</b> (${w.length}W / ${l.length}L)`,
      `🎯 Win Rate: <b>${wrPct.toFixed(1)}%</b> | Profit Factor: <b>${pfVal.toFixed(2)}x</b>`,
      `💵 Net P/L: <b>${fmtSign(acctNet)} USC</b> (Avg +${avgW.toFixed(1)} / -${avgL.toFixed(1)})`,
    ].join("\n");
  } catch {
    return "⚠️ Gagal membaca trade journal.";
  }
}

async function buildConfigReport() {
  try {
    const lot = readRuntimeLot();
    const lotEa = readRuntimePureEaLot();
    const copierOn = !isCopierEffectivelyPaused();
    const pureEaOn = isPureEaEffectivelyEnabled();
    const map = readRuntimeConfigMap();
    const activePbs = [];
    if ((map.s24 ?? "1") !== "0") activePbs.push("S24 FastScalp");
    if ((map.s25 ?? "1") !== "0") activePbs.push("S25 TrendSwing");
    if ((map.s02 ?? "1") !== "0") activePbs.push("S02 Ribbon");
    if ((map.s16 ?? "1") !== "0") activePbs.push("S16 Engulf");
    if ((map.s18 ?? "1") !== "0") activePbs.push("S18 SwingPB");
    if ((map.s12 ?? "0") !== "0") activePbs.push("S12 StrongPB");
    if ((map.pb_a ?? "0") !== "0") activePbs.push("PB_A Breakout");
    if ((map.pb_b ?? "0") !== "0") activePbs.push("PB_B Pullback");
    if ((map.pb_f ?? "0") !== "0") activePbs.push("PB_F Fibo");
    if ((map.pb_g ?? "0") !== "0") activePbs.push("PB_G SNR");
    return [
      `📡 <b>KONFIGURASI DUAL SYSTEM (XAUUSD.r)</b>`,
      `━━━━━━━━━━━━━━━━━━━━`,
      `${copierOn ? "✅" : "⏸️"} <b>TG Copier (G1/G2):</b> ${copierOn ? "AKTIF" : "PAUSED"} · Lot <b>${escHtml(lot)}</b>`,
      `${pureEaOn ? "✅" : "⏸️"} <b>Pure EA (XAUUSD Only · Rule-Only):</b> ${pureEaOn ? "AKTIF" : "OFF"} · Lot <b>${escHtml(lotEa)}</b>`,
      `🧩 Playbook Pure EA: <b>${activePbs.length > 0 ? escHtml(activePbs.join(" + ")) : "OFF"}</b>`,
      `⚙️ Filter HF Scalper M1: <b>ER&gt;=0.10 · Q&gt;=56 · SL 20-42p · TP 1.45R · 1L · BE +1p @5p ke TP</b>`,
      `🔒 Prioritas Lock: <b>Grup 1 &gt; Pure EA &gt; Grup 2</b> (tunggu <b>BE+ &amp; searah</b>)`,
      ``,
      `Ubah lot TG: <code>/lot 0.10</code> | Lot EA: <code>/lotea 0.08</code> | Toggle EA: <code>/pureea on|off</code>`,
    ].join("\n");
  } catch {
    return "⚠️ File runtime config belum ditemukan.";
  }
}

function buildHelpText() {
  return [
    `🤖 <b>QUANT-STACK V6.2 — DUAL SYSTEM MONITOR</b>`,
    `━━━━━━━━━━━━━━━━━━━━`,
    `Notifikasi otomatis aktif untuk: <b>TG Copier (G1/G2), Pure EA (XAUUSD), TP, SL, SL+ (BE), &amp; Heartbeat MT5</b>.`,
    ``,
    `<b>Perintah Tersedia:</b>`,
    `/panel — Panel Kontrol Cepat (Toggle TG Copier &amp; Pure EA, BE+, Close All)`,
    `/pureea [on|off] — Aktifkan / matikan Pure EA (XAUUSD Only)`,
    `/lot [angka] — Cek atau ubah Lot TG Copier per Layer (contoh: <code>/lot 0.10</code>)`,
    `/lotea [angka] — Cek atau ubah Lot Pure EA per Layer (contoh: <code>/lotea 0.05</code>)`,
    `/status — Status akun MT5, TG Copier, &amp; Pure EA`,
    `/positions — Daftar posisi terbuka &amp; floating P/L`,
    `/balance — Saldo, equity, &amp; P/L hari ini`,
    `/stats — Statistik performa + Grafik`,
    `/history — 8 riwayat close trade terakhir`,
    `/chart [M5|M15|H1|H4] — Chart Candlestick live + EMA20/50 + SL/TP`,
    `/equity — Grafik Equity Curve &amp; KPI`,
    `/news — Jadwal Berita High-Impact USD Minggu Ini`,
    `/config — Ringkasan konfigurasi &amp; aturan prioritas lock`,
    `/mute — Matikan sementara notifikasi push`,
    `/unmute — Aktifkan kembali notifikasi push`,
    `/help — Bantuan perintah`,
  ].join("\n");
}

function parseGoldSignalJs(text) {
  if (!text || text.trim().length < 10) return null;
  const clean = text.trim();
  const low = clean.toLowerCase();
  const ignore = [
    /\bhit\s*risk\b/,
    /\bhit\s*\+?\d+\s*pips?\b/,
    /\bstandby\s+setup\b/,
    /\bsilahkan\s+secure\b/,
    /\bfly\s+again\b/,
    /\bprofit\s+running\b/,
  ];
  if (ignore.some((re) => re.test(low))) return null;
  const mLimit = low.match(/\b(buy+|sell+)\s+limit\b/);
  const isLimit = Boolean(mLimit);
  if (!isLimit && !/\b(xauusd|gold)\b/.test(low)) return null;
  const mDir = mLimit || low.match(/\b(buy+|sell+)\b/);
  if (!mDir) return null;
  const rawDir = mDir[1].toUpperCase();
  const direction = rawDir.startsWith("BUY") ? "BUY" : "SELL";

  const mSl = clean.match(/\bsl\b[^0-9]{0,12}(\d{4}(?:\.\d{1,2})?)/i);
  if (!mSl) return null;
  const slPrice = Number(mSl[1]);
  if (!Number.isFinite(slPrice) || slPrice < 1500 || slPrice > 9999) return null;

  let zoneLow = 0;
  let zoneHigh = 0;
  const mZone = clean.match(/(?:@|entry\s*:?\s*)(\d{4}(?:\.\d{1,2})?)\s*[-–/]+\s*(\d{4}(?:\.\d{1,2})?)/i);
  if (mZone) {
    const a = Number(mZone[1]);
    const b = Number(mZone[2]);
    zoneLow = Math.min(a, b);
    zoneHigh = Math.max(a, b);
  } else {
    const mSingle = clean.match(/(?:@|entry\s*:?\s*)(\d{4}(?:\.\d{1,2})?)/i);
    if (mSingle) {
      zoneLow = Number(mSingle[1]);
      zoneHigh = zoneLow;
    }
  }

  const tps = [];
  for (const m of clean.matchAll(/(?:take\s*profit|tp\d*)\s*[^0-9\n]{0,10}(\d{2,4})\s*pips?/gi)) {
    const v = Number(m[1]);
    if (v >= 15 && v <= 1000 && !tps.includes(v)) tps.push(v);
  }
  tps.sort((a, b) => a - b);
  const tp1Pips = tps.length >= 1 ? tps[0] : 60;
  const tp2Pips = tps.length >= 2 ? tps[1] : Math.max(100, tp1Pips + 40);

  if (isLimit && zoneLow <= 0) return null;

  return { symbol: "XAUUSD.r", direction, isLimit, zoneLow, zoneHigh, slPrice, tp1Pips, tp2Pips };
}

function dispatchExternalSignalToEa(sig, sourceName, rawText, action = "OPEN", sigMode = "FULL") {
  const sigId = `CMD_${action}_${Date.now()}`;
  const safeSrc = String(sourceName || "TG_PANEL").replace(/[\r\n=]/g, " ").slice(0, 48);
  const safeRaw = String(rawText || "").replace(/[\r\n=]/g, " ").slice(0, 180);
  const body = [
    `id=${sigId}`,
    `action=${action}`,
    `sig_mode=${sigMode}`,
    `utc=${Math.floor(Date.now() / 1000)}`,
    `source=${safeSrc}`,
    `symbol=${sig.symbol || "XAUUSD.r"}`,
    `direction=${sig.direction || "ALL"}`,
    `zone_low=${Number(sig.zoneLow || 0).toFixed(2)}`,
    `zone_high=${Number(sig.zoneHigh || 0).toFixed(2)}`,
    `sl_price=${Number(sig.slPrice || 0).toFixed(2)}`,
    `tp1_pips=${Number(sig.tp1Pips || 0).toFixed(1)}`,
    `tp2_pips=${Number(sig.tp2Pips || 0).toFixed(1)}`,
    `tp1_price=${Number(sig.tp1Price || 0).toFixed(2)}`,
    `tp2_price=${Number(sig.tp2Price || 0).toFixed(2)}`,
    `raw_text=${safeRaw}`,
  ].join("\n") + "\n";

  const tmp = path.join(MT5_FILES_DIR, "qs6_ext_signal.tmp");
  const dst = path.join(MT5_FILES_DIR, "qs6_ext_signal.txt");
  fs.writeFileSync(tmp, body, "utf8");
  fs.renameSync(tmp, dst);
}

async function buildControlPanelPayload(confirmClose = false) {
  const [hb, tel] = await Promise.all([readJsonSafe(HEARTBEAT_FILE), readJsonSafe(TELEMETRY_FILE)]);
  const copierPaused = isCopierEffectivelyPaused();
  const pureEaOn = isPureEaEffectivelyEnabled();
  const lot = readRuntimeLot();
  const lotEa = readRuntimePureEaLot();
  const openCnt = Array.isArray(tel?.openPositions) ? tel.openPositions.length : Number(hb?.open_positions || 0);
  const fpl = Number(tel?.account?.floatingPL ?? 0);
  const bal = Number(tel?.account?.balance ?? hb?.balance ?? 0);

  const text = [
    `🎛️ <b>PANEL KONTROL QUANTSTACK V6.2 (XAUUSD)</b>`,
    `📡 TG Copier (G1/G2): <b>${copierPaused ? "⏸️ PAUSED" : "▶️ AKTIF"}</b> | Lot: <b>${escHtml(lot)}</b>`,
    `🤖 Pure EA (XAUUSD): <b>${pureEaOn ? "▶️ AKTIF" : "⏸️ OFF"}</b> | Lot: <b>${escHtml(lotEa)}</b>`,
    `🔒 Prioritas: <b>Grup 1 &gt; Pure EA &gt; Grup 2</b> (BE+ &amp; Searah)`,
    `📌 Open: <b>${openCnt}</b> (FPL <b>${fmtSign(fpl)} USC</b>) | 💰 Bal: <b>${bal.toFixed(2)} USC</b> · ${fmtWibTime(Date.now() / 1000)}`,
  ].join("\n");

  const keyboard = [
    [
      {
        text: copierPaused ? "▶️ TG Copier" : "⏸️ TG Copier",
        callback_data: "panel:toggle_copier",
      },
      {
        text: pureEaOn ? "⏸️ Pure EA (XAU)" : "▶️ Pure EA (XAU)",
        callback_data: "panel:toggle_pure_ea",
      },
    ],
    [
      { text: "🛡️ Lock All BE+ (+5p)", callback_data: "panel:set_be" },
      { text: "🔄 Refresh", callback_data: "panel:refresh" },
    ],
  ];

  if (confirmClose) {
    keyboard.push([
      { text: "✅ YA, CLOSE SEMUA POSISI", callback_data: "panel:close_all_confirm" },
      { text: "❌ Batal", callback_data: "panel:refresh" },
    ]);
  } else {
    keyboard.push([{ text: "🚨 Close All Posisi (Darurat)", callback_data: "panel:close_all_ask" }]);
  }

  return { text, reply_markup: { inline_keyboard: keyboard } };
}

async function fetchHighImpactUsdNews(force = false) {
  const now = Date.now();
  if (!force && cachedNewsEvents.length > 0 && now - lastNewsFetchMs < 4 * 3600 * 1000) {
    return cachedNewsEvents;
  }
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 10000);
  try {
    const res = await fetch(NEWS_FEED_URL, { signal: controller.signal });
    if (!res.ok) return cachedNewsEvents;
    const arr = await res.json();
    if (Array.isArray(arr)) {
      cachedNewsEvents = arr
        .filter((e) => String(e.country).toUpperCase() === "USD" && String(e.impact).toLowerCase() === "high")
        .map((e) => ({
          id: `${e.date}_${e.title}`,
          title: e.title || "USD High-Impact News",
          timeMs: Date.parse(e.date),
          forecast: e.forecast || "-",
          previous: e.previous || "-",
        }))
        .filter((e) => Number.isFinite(e.timeMs))
        .sort((a, b) => a.timeMs - b.timeMs);
      lastNewsFetchMs = now;
      try {
        fs.mkdirSync(path.dirname(USD_NEWS_CACHE_FILE), { recursive: true });
        const tmp = `${USD_NEWS_CACHE_FILE}.tmp`;
        fs.writeFileSync(tmp, JSON.stringify({ updatedAtUtc: Math.floor(now / 1000), events: cachedNewsEvents }), "utf8");
        fs.renameSync(tmp, USD_NEWS_CACHE_FILE);
      } catch {
        // ignore cache write failure
      }
    }
  } catch (err) {
    console.error("[TG_MON] fetchHighImpactUsdNews error:", err.message);
  } finally {
    clearTimeout(timer);
  }
  return cachedNewsEvents;
}

async function buildNewsReport() {
  const list = await fetchHighImpactUsdNews();
  const now = Date.now();
  const upcoming = list.filter((e) => e.timeMs >= now - 30 * 60 * 1000).slice(0, 8);
  if (upcoming.length === 0) {
    return `📰 <b>BERITA HIGH-IMPACT USD</b>\n━━━━━━━━━━━━━━━━━━━━\nTidak ada jadwal berita merah USD yang tersisa minggu ini.`;
  }
  const lines = [`📰 <b>JADWAL HIGH-IMPACT NEWS USD</b>`, `━━━━━━━━━━━━━━━━━━━━`];
  for (const e of upcoming) {
    lines.push(
      `🔴 <b>${escHtml(e.title)}</b>\n` +
      `   🕒 ${fmtWib(e.timeMs / 1000)} | Fcst: ${escHtml(e.forecast)} | Prev: ${escHtml(e.previous)}`
    );
  }
  return lines.join("\n");
}

async function checkNewsAndDailyRecap() {
  const now = Date.now();
  const copierPaused = isCopierEffectivelyPaused();
  const list = await fetchHighImpactUsdNews();
  if (!Array.isArray(state.notifiedNewsIds)) state.notifiedNewsIds = [];
  for (const e of list) {
    const diffMin = (e.timeMs - now) / 60000;
    if (diffMin > 0 && diffMin <= 16 && !state.notifiedNewsIds.includes(e.id)) {
      state.notifiedNewsIds.push(e.id);
      if (state.notifiedNewsIds.length > 60) state.notifiedNewsIds = state.notifiedNewsIds.slice(-40);
      saveState();
      if (copierPaused) continue;
      const resumeTime = fmtWibTime((e.timeMs + 15 * 60 * 1000) / 1000);
      await broadcast(
        `⚠️ <b>NEWS USD (${Math.ceil(diffMin)}m lagi)</b>\n` +
        `🔴 <b>${escHtml(e.title)}</b> (${fmtWibTime(e.timeMs / 1000)})\n` +
        `🛡️ Entry stop otomatis · Jalan lagi <b>${resumeTime}</b>`
      );
    }
  }

  const wib = new Date(now + 7 * 3600 * 1000);
  const wibDate = `${wib.getUTCFullYear()}-${String(wib.getUTCMonth() + 1).padStart(2, "0")}-${String(wib.getUTCDate()).padStart(2, "0")}`;
  if (wib.getUTCHours() === 23 && wib.getUTCMinutes() >= 55 && state.lastDailyRecapDate !== wibDate) {
    state.lastDailyRecapDate = wibDate;
    saveState();
    const [bal, stats, png] = await Promise.all([
      buildBalanceReport(),
      buildStatsAndHistory("stats"),
      buildEquityChartBuffer(),
    ]);
    const recapMsg = `🌙 <b>REKAP HARIAN OTOMATIS (${wibDate})</b>\n\n${bal}\n\n${stats}`;
    if (png) await broadcastPhoto(png, recapMsg);
    else await broadcast(recapMsg);
  }
}

async function handleCallbackQuery(cq) {
  const chatId = cq?.message?.chat?.id;
  const msgId = cq?.message?.message_id;
  const data = String(cq?.data || "");
  if (!chatId || !msgId) return;

  if (!isAuthorizedChat(chatId)) {
    console.warn(`[TG_MON] Unauthorized callback blocked: chat_id=${chatId} data=${data}`);
    await tgCall("answerCallbackQuery", {
      callback_query_id: cq.id,
      text: "Akses ditolak.",
      show_alert: true,
    });
    return;
  }

  let toast = "OK";
  let confirmClose = false;
  if (data === "panel:toggle_copier") {
    const nextPaused = !isCopierEffectivelyPaused();
    state.copierPaused = nextPaused;
    saveState();
    writeRuntimeConfigPatch({ tg_copier: nextPaused ? 0 : 1, pause_ea: 0 });
    toast = nextPaused ? "TG Copier dijeda (PAUSED)" : "TG Copier aktif kembali";
  } else if (data === "panel:toggle_pure_ea") {
    const nextOn = !isPureEaEffectivelyEnabled();
    writeRuntimeConfigPatch({ pure_ea: nextOn ? 1 : 0, pause_ea: 0 });
    toast = nextOn ? "Pure EA (XAUUSD) DIAKTIFKAN" : "Pure EA (XAUUSD) DIMATIKAN";
  } else if (data === "panel:set_be") {
    dispatchExternalSignalToEa({}, "TG_PANEL", "Manual Lock BE+", "SET_BE");
    toast = "Perintah Lock BE+ (+5p) dikirim ke EA!";
  } else if (data === "panel:close_all_ask") {
    confirmClose = true;
    toast = "Konfirmasi Close All posisi terbuka";
  } else if (data === "panel:close_all_confirm") {
    dispatchExternalSignalToEa({}, "TG_PANEL", "Manual Emergency Close All", "CLOSE_ALL");
    toast = "Perintah CLOSE ALL dikirim ke EA!";
  } else if (data === "panel:refresh") {
    toast = "Panel diperbarui";
  }

  await tgCall("answerCallbackQuery", { callback_query_id: cq.id, text: toast });
  const panel = await buildControlPanelPayload(confirmClose);
  await tgCall("editMessageText", {
    chat_id: chatId,
    message_id: msgId,
    text: panel.text,
    parse_mode: "HTML",
    reply_markup: panel.reply_markup,
  });
}

function handleLotCommand(arg = "") {
  const clean = String(arg || "").trim().replace(",", ".");
  if (!clean) {
    const curLot = readRuntimeLot();
    return (
      `📦 <b>LOT PER LAYER SAAT INI: ${escHtml(curLot)}</b>\n` +
      `Untuk mengubah lot manual:\n<code>/lot 0.08</code> (rentang 0.01 – 10.00)`
    );
  }
  const val = Number(clean);
  if (!Number.isFinite(val) || val < 0.01 || val > 10.0) {
    return "⚠️ Lot tidak valid. Masukkan angka antara <code>0.01</code> sampai <code>10.00</code>.\nContoh: <code>/lot 0.08</code>";
  }
  const lotStr = val.toFixed(2);
  writeRuntimeConfigPatch({
    lot_turbo: lotStr,
    lot_boost: lotStr,
    lot_normal: lotStr,
  });
  return `✅ <b>Lot TG Copier per Layer diperbarui → ${lotStr}</b>\nBerlaku untuk entry Market &amp; Pending Limit berikutnya.`;
}

function handlePureEaLotCommand(arg = "") {
  const clean = String(arg || "").trim().replace(",", ".");
  if (!clean) {
    const curLot = readRuntimePureEaLot();
    return (
      `🤖 <b>LOT PURE EA (XAUUSD) SAAT INI: ${escHtml(curLot)}</b>\n` +
      `Untuk mengubah lot Pure EA:\n<code>/lotea 0.05</code> (rentang 0.01 – 10.00)`
    );
  }
  const val = Number(clean);
  if (!Number.isFinite(val) || val < 0.01 || val > 10.0) {
    return "⚠️ Lot Pure EA tidak valid. Masukkan angka antara <code>0.01</code> sampai <code>10.00</code>.\nContoh: <code>/lotea 0.05</code>";
  }
  const lotStr = val.toFixed(2);
  writeRuntimeConfigPatch({ lot_pure_ea: lotStr });
  return `✅ <b>Lot Pure EA (XAUUSD) diperbarui → ${lotStr}</b>\nBerlaku untuk sinyal Pure EA berikutnya.`;
}

function handlePureEaToggleCommand(arg = "") {
  const clean = String(arg || "").trim().toLowerCase();
  if (!clean) {
    const on = isPureEaEffectivelyEnabled();
    return (
      `🤖 <b>STATUS PURE EA (XAUUSD): ${on ? "▶️ AKTIF" : "⏸️ OFF"}</b>\n` +
      `Gunakan <code>/pureea on</code> atau <code>/pureea off</code>.`
    );
  }
  if (clean === "on" || clean === "1" || clean === "aktif") {
    writeRuntimeConfigPatch({ pure_ea: 1, pause_ea: 0 });
    return `✅ <b>Pure EA (XAUUSD Only) DIAKTIFKAN</b>\nMode: Rule-Only · Blokir TREND_HIGH_VOL &amp; NY_LATE · Prioritas: G1 &gt; Pure EA &gt; G2.`;
  }
  if (clean === "off" || clean === "0" || clean === "pause" || clean === "mati") {
    writeRuntimeConfigPatch({ pure_ea: 0 });
    return `⏸️ <b>Pure EA (XAUUSD) DIMATIKAN</b>\nTG Copier tetap berjalan sesuai statusnya.`;
  }
  return "⚠️ Gunakan <code>/pureea on</code> atau <code>/pureea off</code>.";
}

async function handleCommand(chatId, text, msgObj = null) {
  if (!isAuthorizedChat(chatId)) {
    console.warn(`[TG_MON] Unauthorized message blocked: chat_id=${chatId}`);
    return;
  }

  const rawText = String(text || "").trim();
  if (!rawText.startsWith("/")) {
    const parsed = parseGoldSignalJs(rawText);
    if (parsed) {
      const fwdSrc = msgObj?.forward_from_chat?.title || msgObj?.forward_origin?.chat?.title || "TG_FORWARD";
      const act = parsed.isLimit ? "LIMIT" : "OPEN";
      const mode = parsed.isLimit ? "LIMIT" : "FULL";
      dispatchExternalSignalToEa(parsed, fwdSrc, rawText, act, mode);
      const icon = parsed.direction === "BUY" ? "🟢" : "🔴";
      const titleLbl = parsed.isLimit ? `📌 <b>PENDING ${parsed.direction} LIMIT (FORWARD)</b>` : `📥 <b>SINYAL FORWARD TERDETEKSI</b>`;
      const actionLbl = parsed.isLimit ? `XAUUSD.r ${parsed.direction} LIMIT (GTC)` : `XAUUSD.r ${parsed.direction}`;
      const execDesc = parsed.isLimit ? "pasang 3 Pending Limit zona (GTC)" : "eksekusi 1 Market + 3 Limit zona (GTC)";
      await sendMessage(
        chatId,
        `${titleLbl}\n` +
        `━━━━━━━━━━━━━━━━━━━━\n` +
        `📡 Sumber: <b>${escHtml(fwdSrc)}</b>\n` +
        `${icon} Aksi: <b>${actionLbl}</b>\n` +
        `📍 Zona: <b>${parsed.zoneLow.toFixed(2)} - ${parsed.zoneHigh.toFixed(2)}</b>\n` +
        `🛑 SL: <b>${parsed.slPrice.toFixed(2)}</b>\n` +
        `🎯 TP1: <b>${parsed.tp1Pips.toFixed(0)}p</b> | TP2: <b>${parsed.tp2Pips.toFixed(0)}p</b>\n` +
        `⚡ <i>Dikirim ke EA MT5 untuk ${execDesc}...</i>`
      );
      return;
    }
  }

  const parts = rawText.split(/\s+/);
  const cmd = parts[0].toLowerCase().replace(/@.*$/, "");
  const arg1 = parts[1] || "";

  if (!state.chatIds.includes(chatId)) {
    state.chatIds.push(chatId);
    saveState();
    console.log(`[TG_MON] Registered chat_id=${chatId}`);
  }

  if (cmd === "/start") {
    state.mutedChatIds = state.mutedChatIds.filter((id) => id !== chatId);
    saveState();
    const status = await buildStatusReport();
    await sendMessage(
      chatId,
      `✅ <b>Bot Monitor QuantStack V6 Terhubung!</b>\nChat ID <code>${chatId}</code> terdaftar untuk notifikasi real-time Entry, TP, SL, SL+, dan status MT5.\n\n${status}`
    );
    return;
  }
  if (cmd === "/lot") return void (await sendMessage(chatId, handleLotCommand(arg1)));
  if (cmd === "/lotea") return void (await sendMessage(chatId, handlePureEaLotCommand(arg1)));
  if (cmd === "/pureea") return void (await sendMessage(chatId, handlePureEaToggleCommand(arg1)));
  if (cmd === "/chart") {
    const pf = getActivePairFiles();
    const tf = arg1 ? arg1.toUpperCase() : "M5";
    const png = await buildLiveChartBuffer(tf);
    if (!png) return void (await sendMessage(chatId, `⚠️ Data chart ${pf.label} ${escHtml(tf)} belum tersedia.`));
    const caption = `📊 <b>Chart Live ${pf.label} (${escHtml(tf)})</b> — EMA20 (Cyan) &amp; EMA50 (Amber)\nGunakan <code>/chart M5</code>, <code>/chart M15</code>, <code>/chart H1</code>, atau <code>/chart H4</code>`;
    return void (await sendPhoto(chatId, png, caption));
  }
  if (cmd === "/equity") {
    const png = await buildEquityChartBuffer();
    if (!png) return void (await sendMessage(chatId, "📭 Belum ada data trade tertutup untuk membuat grafik equity."));
    const caption = await buildStatsAndHistory("stats");
    return void (await sendPhoto(chatId, png, caption));
  }
  if (cmd === "/panel") {
    const panel = await buildControlPanelPayload(false);
    return void (await sendMessage(chatId, panel.text, { reply_markup: panel.reply_markup }));
  }
  if (cmd === "/news") return void (await sendMessage(chatId, await buildNewsReport()));
  if (cmd === "/status") return void (await sendMessage(chatId, await buildStatusReport()));
  if (cmd === "/positions") return void (await sendMessage(chatId, await buildPositionsReport()));
  if (cmd === "/balance") return void (await sendMessage(chatId, await buildBalanceReport()));
  if (cmd === "/stats") {
    const textStats = await buildStatsAndHistory("stats");
    const png = await buildEquityChartBuffer();
    if (png) return void (await sendPhoto(chatId, png, textStats));
    return void (await sendMessage(chatId, textStats));
  }
  if (cmd === "/history") return void (await sendMessage(chatId, await buildStatsAndHistory("history")));
  if (cmd === "/config" || cmd === "/strategies") return void (await sendMessage(chatId, await buildConfigReport()));
  if (cmd === "/mute") {
    if (!state.mutedChatIds.includes(chatId)) state.mutedChatIds.push(chatId);
    saveState();
    return void (await sendMessage(chatId, "🔕 Notifikasi push dimatikan sementara. Ketik /unmute untuk mengaktifkan lagi."));
  }
  if (cmd === "/unmute") {
    state.mutedChatIds = state.mutedChatIds.filter((id) => id !== chatId);
    saveState();
    return void (await sendMessage(chatId, "🔔 Notifikasi push diaktifkan kembali!"));
  }
  await sendMessage(chatId, buildHelpText());
}

let pollingUpdates = false;
async function pollTelegramUpdates() {
  if (pollingUpdates) return;
  pollingUpdates = true;
  try {
    const res = await tgCall(
      "getUpdates",
      { offset: state.lastUpdateId + 1, timeout: 20, allowed_updates: ["message", "callback_query"] },
      28000
    );
    if (res.ok && Array.isArray(res.result)) {
      for (const upd of res.result) {
        if (upd.update_id > state.lastUpdateId) {
          state.lastUpdateId = upd.update_id;
          saveState();
        }
        if (upd.callback_query) {
          await handleCallbackQuery(upd.callback_query);
          continue;
        }
        const msg = upd.message;
        const msgText = msg?.text || msg?.caption || "";
        if (msg && msg.chat && msgText) {
          await handleCommand(msg.chat.id, msgText, msg);
        }
      }
    }
  } catch (err) {
    console.error("[TG_MON] pollTelegramUpdates error:", err.message);
  } finally {
    pollingUpdates = false;
    setTimeout(pollTelegramUpdates, 500);
  }
}

async function bootstrap() {
  loadState();
  if (state.lastEventLine === 0 && fs.existsSync(EVENTS_FILE)) {
    try {
      const raw = fs.readFileSync(EVENTS_FILE, "utf8");
      const lines = raw.split(/\r?\n/).filter((l) => l.trim().length > 0);
      state.lastEventLine = lines.length;
      state.lastEventFileSize = fs.statSync(EVENTS_FILE).size;
      saveState();
    } catch {
      // ignore
    }
  }

  const me = await tgCall("getMe");
  if (me.ok) {
    console.log(`[TG_MON] Connected as @${me.result.username} (id=${me.result.id}) | chats=${state.chatIds.length}`);
    const cmdRes = await tgCall("setMyCommands", {
      commands: [
        { command: "panel", description: "Panel kontrol cepat (Pause Bot, BE+, Close All)" },
        { command: "pureea", description: "Aktifkan / matikan Pure EA (XAUUSD)" },
        { command: "lotea", description: "Cek atau ubah Lot Pure EA per Layer" },
        { command: "lot", description: "Cek atau ubah Lot TG Copier per Layer" },
        { command: "status", description: "Status akun MT5, simbol & bot" },
        { command: "positions", description: "Posisi terbuka & floating P/L" },
        { command: "balance", description: "Saldo, equity & P/L hari ini" },
        { command: "stats", description: "Statistik performa + grafik" },
        { command: "history", description: "8 riwayat close trade terakhir" },
        { command: "chart", description: "Chart candlestick live (M5/M15/H1/H4)" },
        { command: "equity", description: "Grafik Equity Curve & KPI" },
        { command: "news", description: "Jadwal berita High-Impact USD" },
        { command: "config", description: "Ringkasan konfigurasi bot" },
        { command: "mute", description: "Matikan sementara notifikasi" },
        { command: "unmute", description: "Aktifkan kembali notifikasi" },
        { command: "help", description: "Daftar perintah bot" },
      ],
    });
    if (!cmdRes.ok) {
      console.error("[TG_MON] setMyCommands failed:", cmdRes.description);
    }
  } else {
    console.error("[TG_MON] getMe failed:", me.description);
  }

  setInterval(pollEvents, 1500);
  setInterval(checkHeartbeat, 30000);
  setInterval(checkNewsAndDailyRecap, 60000);
  checkNewsAndDailyRecap().catch(() => {});
  pollTelegramUpdates();
}

bootstrap();
