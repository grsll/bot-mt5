"use strict";

const fs = require("node:fs/promises");
const os = require("node:os");
const path = require("node:path");

const VALID_TIMEFRAMES = new Set(["M1", "M5", "M15", "M30", "H1", "H4"]);
const VALID_PERIODS = new Set(["today", "7d", "30d", "all", "custom"]);
const VALID_TIMEZONES = new Set(["WIB", "UTC", "BROKER"]);

function normalizePeriod(period, from = "", to = "") {
  const raw = String(period || "").trim().toLowerCase();
  if (raw === "custom" && (from || to)) return "custom";
  if (raw === "today" || raw === "all") return raw;
  const m = raw.match(/^(\d+)d$/);
  if (m) {
    const days = Math.max(1, Math.min(3650, parseInt(m[1], 10)));
    return `${days}d`;
  }
  return "all";
}

const CANONICAL_STRATEGIES = [
  { key: "Telegram Copier", code: "TG_SIGNAL_COPIER", implemented: true },
  { key: "M5 Fast Scalp", code: "S24_M5_FAST_SCALP", implemented: true },
  { key: "M1 Trend Swing", code: "S25_M1_TREND_SWING", implemented: true },
  { key: "EMA Ribbon PB", code: "S02_EMA_RIBBON_PB", implemented: true },
  { key: "Strong Engulfing", code: "S16_STRONG_ENGULF", implemented: true },
  { key: "M5 Swing PB", code: "S18_M5_SWING_PB", implemented: true },
  { key: "Strong PB HH", code: "S12_STRONG_PB_HH", implemented: true },
  { key: "Breakout", code: "PB_A_SESSION_BREAKOUT", implemented: true },
  { key: "Trend Following", code: "PB_B_TREND_PULLBACK", implemented: true },
  { key: "Fibo Retrace & Ext", code: "PB_F_FIBO_RETRACE", implemented: true },
  { key: "SNR Bounce", code: "PB_G_SNR_BOUNCE", implemented: true },
];

const DEFAULT_RUNTIME_CONFIG = {
  modeProfile: "DUAL",
  turboTrendRelax: true,
  pureEaEnabled: true,
  tgCopierEnabled: true,
  lotPureEa: 0.10,
  updatedAtUtc: 0,
  strategies: {
    TG_SIGNAL_COPIER: true,
    S24_M5_FAST_SCALP: true,
    S25_M1_TREND_SWING: true,
    S02_EMA_RIBBON_PB: true,
    S16_STRONG_ENGULF: true,
    S18_M5_SWING_PB: true,
    S12_STRONG_PB_HH: false,
    PB_A_SESSION_BREAKOUT: false,
    PB_B_TREND_PULLBACK: false,
    PB_F_FIBO_RETRACE: false,
    PB_G_SNR_BOUNCE: false,
  },
};

const RUNTIME_KEY_BY_CODE = {
  TG_SIGNAL_COPIER: "tg_copier",
  PURE_EA: "pure_ea",
  S24_M5_FAST_SCALP: "s24",
  S25_M1_TREND_SWING: "s25",
  S02_EMA_RIBBON_PB: "s02",
  S12_STRONG_PB_HH: "s12",
  S16_STRONG_ENGULF: "s16",
  S18_M5_SWING_PB: "s18",
  PB_A_SESSION_BREAKOUT: "pb_a",
  PB_B_TREND_PULLBACK: "pb_b",
  PB_F_FIBO_RETRACE: "pb_f",
  PB_G_SNR_BOUNCE: "pb_g",
};

const PAIR_PROFILES = {
  xau: {
    id: "xau",
    label: "XAUUSD",
    symbol: "XAUUSD.r",
    prefix: "",
    telemetryFile: "MP_SFN_LiveTelemetry.json",
    magicNumber: 20260601,
    pipSize: 0.1,
    schedule: "WEEKDAY",
    scheduleLabel: "Senin–Jumat (24/5)",
    weekendOnly: false,
    defaults: {
      modeProfile: "DUAL",
      weekendOnly: false,
      pureEaEnabled: true,
      tgCopierEnabled: true,
      lotTurbo: 0.08,
      lotBoost: 0.08,
      lotNormal: 0.08,
      lotPureEa: 0.10,
      minSlPips: 20.0,
      maxSlPips: 42.0,
      tp1R: 1.15,
      tp2R: 1.45,
      strategies: { ...DEFAULT_RUNTIME_CONFIG.strategies },
    },
  },
};

function resolvePairProfile(pair = "xau") {
  void pair;
  return PAIR_PROFILES.xau;
}

function pairFileName(profile, name) {
  return `qs6_${profile.prefix}${name}`;
}

function clampNum(v, min, max, fallback, digits = 2) {
  const n = toNum(v, fallback);
  if (!Number.isFinite(n)) return fallback;
  return round(Math.max(min, Math.min(max, n)), digits);
}

function normalizeRuntimeConfig(raw = {}, pair = "xau") {
  const profile = typeof pair === "object" && pair?.id ? pair : resolvePairProfile(pair);
  const defs = profile.defaults;
  const rawMode = String(raw.modeProfile || defs.modeProfile || "DUAL").toUpperCase();
  const modeProfile = rawMode === "HIGH_WR" ? "HIGH_WR" : rawMode === "COPIER" ? "COPIER" : "DUAL";
  const srcStrat = raw.strategies && typeof raw.strategies === "object" ? raw.strategies : {};
  const strategies = {};
  for (const def of CANONICAL_STRATEGIES) {
    strategies[def.code] =
      srcStrat[def.code] !== undefined
        ? Boolean(srcStrat[def.code])
        : Boolean(defs.strategies[def.code]);
  }
  const tgCopierEnabled =
    raw.tgCopierEnabled !== undefined
      ? Boolean(raw.tgCopierEnabled)
      : strategies.TG_SIGNAL_COPIER;
  strategies.TG_SIGNAL_COPIER = tgCopierEnabled;
  const pureEaEnabled =
    raw.pureEaEnabled !== undefined
      ? Boolean(raw.pureEaEnabled)
      : srcStrat.PURE_EA !== undefined
        ? Boolean(srcStrat.PURE_EA)
        : Boolean(defs.pureEaEnabled);

  const minSlPips = clampNum(raw.minSlPips, 5, 3000, defs.minSlPips, 1);
  const maxSlPips = Math.max(minSlPips, clampNum(raw.maxSlPips, 5, 5000, defs.maxSlPips, 1));
  const tp1R = clampNum(raw.tp1R, 0.25, 10, defs.tp1R, 2);
  const tp2R = clampNum(raw.tp2R, 0.30, 15, defs.tp2R, 2);
  const lotVal = clampNum(raw.lotFixed ?? raw.lotTurbo ?? raw.lotNormal, 0.01, 5.0, defs.lotTurbo, 2);
  const lotPureEa = clampNum(raw.lotPureEa, 0.01, 5.0, defs.lotPureEa, 2);
  return {
    pair: profile.id,
    symbol: profile.symbol,
    modeProfile,
    turboTrendRelax: modeProfile !== "HIGH_WR",
    pauseEa: Boolean(raw.pauseEa),
    tgCopierEnabled,
    pureEaEnabled,
    weekendOnly: raw.weekendOnly !== undefined ? Boolean(raw.weekendOnly) : Boolean(defs.weekendOnly),
    lotFixed: lotVal,
    lotTurbo: lotVal,
    lotBoost: lotVal,
    lotNormal: lotVal,
    lotPureEa,
    minSlPips,
    maxSlPips,
    tp1R,
    tp2R,
    updatedAtUtc: Math.max(0, Math.trunc(toNum(raw.updatedAtUtc, 0))),
    strategies,
  };
}

function parseRuntimeConfigTxt(text = "", pair = "xau") {
  if (!text || !String(text).trim()) return null;
  const profile = typeof pair === "object" && pair?.id ? pair : resolvePairProfile(pair);
  const defs = profile.defaults;
  const out = {
    modeProfile: defs.modeProfile,
    pauseEa: false,
    tgCopierEnabled: defs.tgCopierEnabled,
    pureEaEnabled: defs.pureEaEnabled,
    weekendOnly: defs.weekendOnly,
    lotTurbo: defs.lotTurbo,
    lotBoost: defs.lotBoost,
    lotNormal: defs.lotNormal,
    lotPureEa: defs.lotPureEa,
    minSlPips: defs.minSlPips,
    maxSlPips: defs.maxSlPips,
    tp1R: defs.tp1R,
    tp2R: defs.tp2R,
    updatedAtUtc: 0,
    strategies: { ...defs.strategies },
  };
  let found = false;
  for (const rawLine of String(text).replace(/\r/g, "").split("\n")) {
    const line = rawLine.trim();
    if (!line || line.startsWith("#")) continue;
    const eq = line.indexOf("=");
    if (eq <= 0) continue;
    const k = line.slice(0, eq).trim();
    const v = line.slice(eq + 1).trim();
    found = true;
    if (k === "pb_a") out.strategies.PB_A_SESSION_BREAKOUT = Number(v) !== 0;
    else if (k === "pb_b") out.strategies.PB_B_TREND_PULLBACK = Number(v) !== 0;
    else if (k === "s02") out.strategies.S02_EMA_RIBBON_PB = Number(v) !== 0;
    else if (k === "s12") out.strategies.S12_STRONG_PB_HH = Number(v) !== 0;
    else if (k === "s16") out.strategies.S16_STRONG_ENGULF = Number(v) !== 0;
    else if (k === "s18") out.strategies.S18_M5_SWING_PB = Number(v) !== 0;
    else if (k === "s24") out.strategies.S24_M5_FAST_SCALP = Number(v) !== 0;
    else if (k === "s25") out.strategies.S25_M1_TREND_SWING = Number(v) !== 0;
    else if (k === "pb_f") out.strategies.PB_F_FIBO_RETRACE = Number(v) !== 0;
    else if (k === "pb_g") out.strategies.PB_G_SNR_BOUNCE = Number(v) !== 0;
    else if (k === "tg_copier") {
      out.strategies.TG_SIGNAL_COPIER = Number(v) !== 0;
      out.tgCopierEnabled = out.strategies.TG_SIGNAL_COPIER;
    } else if (k === "pure_ea") out.pureEaEnabled = Number(v) !== 0;
    else if (k === "pause_ea") out.pauseEa = Number(v) !== 0;
    else if (k === "weekend_only") out.weekendOnly = Number(v) !== 0;
    else if (k === "lot_turbo") out.lotTurbo = toNum(v, defs.lotTurbo);
    else if (k === "lot_boost") out.lotBoost = toNum(v, defs.lotBoost);
    else if (k === "lot_normal") out.lotNormal = toNum(v, defs.lotNormal);
    else if (k === "lot_pure_ea") out.lotPureEa = toNum(v, defs.lotPureEa);
    else if (k === "min_sl_pips") out.minSlPips = toNum(v, defs.minSlPips);
    else if (k === "max_sl_pips") out.maxSlPips = toNum(v, defs.maxSlPips);
    else if (k === "tp1_r") out.tp1R = toNum(v, defs.tp1R);
    else if (k === "tp2_r") out.tp2R = toNum(v, defs.tp2R);
    else if (k === "mode_profile") out.modeProfile = v;
    else if (k === "updated_utc") out.updatedAtUtc = Math.max(0, Math.trunc(toNum(v, 0)));
  }
  return found ? normalizeRuntimeConfig(out, profile) : null;
}

function serializeRuntimeConfigTxt(cfg, pair = "xau") {
  const n = normalizeRuntimeConfig(cfg, pair);
  const lines = [
    `# QuantStackV6 Live Runtime Control (${n.symbol} · Dual System: TG Copier + Pure EA XAUUSD)`,
    `mode_profile=${n.modeProfile}`,
    `updated_utc=${n.updatedAtUtc}`,
    `pause_ea=${n.pauseEa ? 1 : 0}`,
    `weekend_only=${n.weekendOnly ? 1 : 0}`,
    `tg_copier=${n.tgCopierEnabled ? 1 : 0}`,
    `pure_ea=${n.pureEaEnabled ? 1 : 0}`,
    `pb_a=${n.strategies.PB_A_SESSION_BREAKOUT ? 1 : 0}`,
    `pb_b=${n.strategies.PB_B_TREND_PULLBACK ? 1 : 0}`,
    `s02=${n.strategies.S02_EMA_RIBBON_PB ? 1 : 0}`,
    `s12=${n.strategies.S12_STRONG_PB_HH ? 1 : 0}`,
    `s16=${n.strategies.S16_STRONG_ENGULF ? 1 : 0}`,
    `s18=${n.strategies.S18_M5_SWING_PB ? 1 : 0}`,
    `s24=${n.strategies.S24_M5_FAST_SCALP ? 1 : 0}`,
    `s25=${n.strategies.S25_M1_TREND_SWING ? 1 : 0}`,
    `pb_f=${n.strategies.PB_F_FIBO_RETRACE ? 1 : 0}`,
    `pb_g=${n.strategies.PB_G_SNR_BOUNCE ? 1 : 0}`,
    `lot_turbo=${n.lotTurbo.toFixed(2)}`,
    `lot_boost=${n.lotBoost.toFixed(2)}`,
    `lot_normal=${n.lotNormal.toFixed(2)}`,
    `lot_pure_ea=${n.lotPureEa.toFixed(2)}`,
    `min_sl_pips=${n.minSlPips.toFixed(1)}`,
    `max_sl_pips=${n.maxSlPips.toFixed(1)}`,
    `tp1_r=${n.tp1R.toFixed(2)}`,
    `tp2_r=${n.tp2R.toFixed(2)}`,
  ];
  return `${lines.join("\n")}\n`;
}

function toNum(value, fallback = 0) {
  const n = Number(value);
  return Number.isFinite(n) ? n : fallback;
}

function round(value, digits = 2) {
  const n = toNum(value, 0);
  const f = 10 ** digits;
  return Math.round(n * f) / f;
}

async function readTextSafe(filePath) {
  try {
    return await fs.readFile(filePath, "utf8");
  } catch {
    return null;
  }
}

async function readJsonSafe(filePath) {
  const raw = await readTextSafe(filePath);
  if (!raw) return null;
  try {
    return JSON.parse(raw);
  } catch {
    return null;
  }
}

async function statMtimeUtcSafe(filePath) {
  try {
    const st = await fs.stat(filePath);
    return Math.floor(st.mtimeMs / 1000);
  } catch {
    return null;
  }
}

function mapPlaybookToStrategy(rawPlaybook = "", rawComment = "") {
  const text = `${rawPlaybook} ${rawComment}`.toUpperCase();
  if (text.includes("TG_SIGNAL") || text.includes("TG_COPIER") || text.includes("TG_LIMIT") || text.includes("QS6_TGL")) {
    return "Telegram Copier";
  }
  if (text.includes("PB_SND") || text.includes("ACT_SND") || text.includes("SUPPLY_DEMAND") || text.includes("SND_")) {
    return "Supply & Demand (SND)";
  }
  if (text.includes("PB_AVG") || text.includes("ACT_AVG") || text.includes("AVERAGING") || text.includes("AVG_DEEP")) {
    return "Smart Averaging (AVG)";
  }
  if (text.includes("PB_G") || text.includes("SNR_BOUNCE")) {
    return "SNR Bounce";
  }
  if (text.includes("PB_F") || text.includes("ACT_F") || text.includes("FIBO")) {
    return "Fibo Retrace & Ext";
  }
  if (text.includes("PB_D") || text.includes("ACT_D") || text.includes("MOMENTUM")) {
    return "Momentum";
  }
  if (text.includes("S12_") || text.includes("S12_STRONG")) {
    return "Strong PB HH";
  }
  if (text.includes("S02_") || text.includes("RIBBON")) {
    return "EMA Ribbon PB";
  }
  if (text.includes("S16_") || text.includes("SENG") || text.includes("ENGULF")) {
    return "Strong Engulfing";
  }
  if (text.includes("S24_") || text.includes("M5FS") || text.includes("FAST_SCALP")) {
    return "M5 Fast Scalp";
  }
  if (text.includes("S25_") || text.includes("S25_SWG") || text.includes("TREND_SWING")) {
    return "M1 Trend Swing";
  }
  if (text.includes("S18_") || text.includes("M5SW")) {
    return "M5 Swing PB";
  }
  if (text.includes("S09_") || text.includes("SWP")) {
    return "Liq Sweep Pro";
  }
  if (text.includes("PB_B") || text.includes("PULLBACK") || text.includes("TREND")) {
    return "Trend Following";
  }
  if (text.includes("PB_A") || text.includes("BREAKOUT") || text.includes("SQUEEZE") || text.includes("ORB")) {
    return "Breakout";
  }
  return "Trend Following";
}

function classifyUtcSession(utcSec) {
  const d = new Date(toNum(utcSec, 0) * 1000);
  const hour = d.getUTCHours();
  const dow = d.getUTCDay();
  if (dow === 0 || dow === 6 || (dow === 5 && hour >= 20)) return "WEEKEND_CUTOFF";
  if (hour >= 21 || hour < 0) return "ROLLOVER";
  if (hour >= 0 && hour < 7) return "ASIA";
  if (hour >= 7 && hour < 12) return "LONDON";
  if (hour >= 12 && hour < 16) return "LDN_NY_OVERLAP";
  return "NEW_YORK";
}

function sessionDisplayLabel(sessionId) {
  if (sessionId === "ASIA") return "Asian Session";
  if (sessionId === "LONDON" || sessionId === "LONDON_OPEN") return "London Session";
  if (sessionId === "LDN_NY_OVERLAP") return "London–New York Overlap";
  if (sessionId === "NEW_YORK" || sessionId === "NY_LATE") return "New York Session";
  if (sessionId === "FRIDAY_CUTOFF") return "Friday Cutoff";
  if (sessionId === "ROLLOVER_DEAD" || sessionId === "ROLLOVER") return "Rollover Dead Zone";
  return "Weekend / Off-Market";
}

function parseSemicolonCsv(text) {
  if (!text || !text.trim()) return [];
  const lines = text
    .replace(/\r/g, "")
    .split("\n")
    .map((l) => l.trim())
    .filter(Boolean);
  if (lines.length < 2) return [];
  const headers = lines[0].split(";").map((h) => h.trim());
  const rows = [];
  for (let i = 1; i < lines.length; i += 1) {
    const cols = lines[i].split(";");
    const row = {};
    for (let c = 0; c < headers.length; c += 1) {
      row[headers[c]] = (cols[c] ?? "").trim();
    }
    if (cols.length > headers.length) {
      row._extraCols = cols.slice(headers.length).map((v) => String(v ?? "").trim());
    }
    rows.push(row);
  }
  return rows;
}

function inferExitReason(comment = "", netPL = 0) {
  const c = String(comment || "").toLowerCase();
  if (c.includes("[tp")) return "TP";
  if (c.includes("[sl")) return toNum(netPL, 0) > 0 ? "SL+" : "SL";
  if (c.includes("harvest") || c.includes("ratchet") || c.includes("daily_max")) return "HARVEST";
  if (c.includes("time")) return "TIME_STOP";
  return "CLOSED";
}

function describeExitReason(exitReason, comment = "", netPL = 0, rMultiple = 0) {
  const rTxt = Number.isFinite(Number(rMultiple)) ? `${rMultiple >= 0 ? "+" : ""}${round(rMultiple, 2)}R` : "";
  if (exitReason === "TP") {
    return `Take Profit tersentuh (${rTxt || "Target tercapai"})`;
  }
  if (exitReason === "SL+") {
    return `Profit terkunci otomatis oleh SL+ / Trailing (${rTxt})`;
  }
  if (exitReason === "SL") {
    return `Stop Loss struktural tersentuh (${rTxt})`;
  }
  if (exitReason === "HARVEST") {
    return `Auto-Harvest pengunci target / lantai profit harian (${rTxt})`;
  }
  if (exitReason === "TIME_STOP") {
    return `Vertical Time-Stop: momentum melambat melewati batas durasi bar (${rTxt})`;
  }
  return toNum(netPL, 0) >= 0
    ? `Posisi ditutup dalam kondisi profit (${comment || rTxt || "Closed"})`
    : `Posisi ditutup (${comment || rTxt || "Closed"})`;
}

function humanizeTriggerCode(rawCode = "", strategy = "Trend Following", direction = "") {
  const c = String(rawCode || "").toUpperCase();
  if (c.includes("ACTIVE_M5PB") || c.includes("M5PB")) return `Pullback Cepat EMA20 M5 (${direction || "TREND"})`;
  if (c.includes("TURBO_CONT")) return `Turbo Flag Continuation M5 (${direction || "TREND"})`;
  if (c.includes("ACTIVE_PB") || c.includes("TREND_PB")) return `Pullback EMA20 M15 Searah Tren H1 (${direction || "TREND"})`;
  if (c.includes("ASIA_ORB")) return `Breakout Range Sesi Asia (${direction || "ORB"})`;
  if (c.includes("BB_SQUEEZE")) return `Bollinger Squeeze Expansion (${direction || "BREAKOUT"})`;
  if (c.includes("ACTIVE_ORB")) return `Breakout 6-Bar / Bollinger (${direction || "BREAKOUT"})`;
  if (c.includes("LIQ_SWEEP")) return `Liquidity Sweep 3H + Rejection Wick (${direction || "SWEEP"})`;
  if (c.includes("MOMENTUM_IMPULSE")) return `Momentum Impulse Candle (${direction || "IMPULSE"})`;
  if (c.includes("FIBO_GOLD")) return `Fibonacci Golden Retrace -> Ext 127.2% (${direction || "FIBO"})`;
  if (c.includes("SNR_SUP") || c.includes("SNR_RES")) return `Pantulan S&R Struktural M15 (${direction || "SNR"})`;
  if (c.includes("MEAN_REV")) return `Bollinger + RSI Extreme Mean Reversion (${direction || "REVERSION"})`;
  return `${strategy}${direction ? ` (${direction})` : ""}`;
}

function synthesizeSignalReason(sig) {
  if (sig.reasonDetail) return sig.reasonDetail;
  const setupLabel = humanizeTriggerCode(sig.triggerCode || sig.signalId, sig.strategy, sig.direction);
  const probPct = round(toNum(sig.mlProb, 0) * 100, 1);
  const thrPct = round(toNum(sig.mlThreshold, 0.35) * 100, 1);
  const rv = String(sig.riskVerdict || "").toUpperCase();
  if (rv === "EXECUTED" || rv === "ALLOW") {
    return `${setupLabel} · Lolos ML Gate ${probPct}% (>= ${thrPct}%) · SL ${sig.slPips}p / TP ${sig.tpPips}p`;
  }
  if (rv === "ML_VETO" || sig.mlVerdict === "VETO") {
    return `${setupLabel} muncul, tetapi ditahan ML Gate karena probabilitas menang ${probPct}% < ambang ${thrPct}%`;
  }
  if (rv.includes("ML_FAILSAFE")) {
    return `${setupLabel} muncul, tetapi ditahan ML Fail-Safe karena koneksi ML Sidecar terganggu`;
  }
  return `${setupLabel} lolos ML (${probPct}%), namun ditahan Risk Guard (${sig.riskVerdict || "PROTECTION"})`;
}

function parseV6InitialBalance(text) {
  if (!text) return 0;
  for (const rawLine of String(text).split(/\r?\n/)) {
    const line = rawLine.trim();
    if (!line || line[0] !== "{") continue;
    try {
      const ev = JSON.parse(line);
      const bal = toNum(ev?.balance, 0);
      if (bal > 0) return round(bal, 2);
    } catch {
      // ignore malformed jsonl line
    }
  }
  return 0;
}

function parseV6RiskStateTxt(text) {
  if (!text) return null;
  const out = { curSrvDay: 0, dayStartEq: 0, weekStartEq: 0 };
  let found = false;
  for (const rawLine of String(text).split(/\r?\n/)) {
    const line = rawLine.trim();
    if (!line || line.startsWith("#")) continue;
    const eqIdx = line.indexOf("=");
    if (eqIdx <= 0) continue;
    const k = line.slice(0, eqIdx).trim();
    const v = line.slice(eqIdx + 1).trim();
    if (k === "cur_srv_day") { out.curSrvDay = Math.trunc(toNum(v, 0)); found = true; }
    else if (k === "day_start_eq") { out.dayStartEq = round(toNum(v, 0), 2); found = true; }
    else if (k === "week_start_eq") { out.weekStartEq = round(toNum(v, 0), 2); found = true; }
  }
  return found ? out : null;
}

/**
 * Parse `qs6_events.jsonl` into a ticket-keyed lookup of entry/close prices & planned SL/TP.
 */
function parseV6EventsLookup(text) {
  const map = new Map();
  if (!text) return map;
  for (const rawLine of String(text).split(/\r?\n/)) {
    const line = rawLine.trim();
    if (!line || line[0] !== "{") continue;
    try {
      const ev = JSON.parse(line);
      const tkt = ev?.ticket ? String(ev.ticket).trim() : "";
      if (!tkt) continue;
      const cur = map.get(tkt) || {};
      if (ev.type === "ENTRY") {
        if (toNum(ev.utc, 0) > 0) cur.openUtc = Math.trunc(toNum(ev.utc, 0));
        if (ev.playbook && ev.playbook !== "UNKNOWN") cur.playbook = String(ev.playbook).trim();
        if (ev.reason) cur.reason = String(ev.reason).trim();
        if (toNum(ev.entryPrice, 0) > 0) cur.openPrice = round(ev.entryPrice, 2);
        if (toNum(ev.sl, 0) > 0) cur.slPrice = round(ev.sl, 2);
        if (toNum(ev.tp, 0) > 0) cur.tpPrice = round(ev.tp, 2);
        if (toNum(ev.slPips, 0) > 0) cur.slPips = round(ev.slPips, 1);
        if (toNum(ev.tpPips, 0) > 0) cur.tpPips = round(ev.tpPips, 1);
        if (ev.direction) cur.direction = String(ev.direction).toUpperCase();
      } else if (ev.type === "CLOSE") {
        if (!cur.playbook && ev.playbook && ev.playbook !== "UNKNOWN") cur.playbook = String(ev.playbook).trim();
        if (toNum(ev.openPrice, 0) > 0) cur.openPrice = round(ev.openPrice, 2);
        if (toNum(ev.closePrice, 0) > 0) cur.closePrice = round(ev.closePrice, 2);
        if (ev.direction) cur.direction = String(ev.direction).toUpperCase();
      }
      map.set(tkt, cur);
    } catch {
      // ignore malformed jsonl line
    }
  }
  return map;
}

/**
 * Parse V6 closed deal ledger (`qs6_trade_journal.csv`) written by TradeJournal.mqh.
 * Accepts either a Map (by signalId) or Array of parsed signals for 1-to-1 correlation.
 */
function parseV6JournalCsv(text, signalLookup = [], eventLookup = null, pipSize = 0.1) {
  const rawRows = parseSemicolonCsv(text)
    .map((r) => ({
      closeUtc: Math.trunc(toNum(r.close_utc, 0)),
      positionId: String(r.position_id || "").trim(),
      symbol: r.symbol || "XAUUSD",
      lot: round(toNum(r.lot, 0), 2),
      netPL: round(toNum(r.net_pl, 0), 4),
      initRisk: round(toNum(r.init_risk, 0), 4),
      rMultipleRaw: r.r_multiple,
      comment: r.comment || "",
      playbook: String(r.playbook || "").trim(),
      direction: String(r.direction || "").trim().toUpperCase(),
      entryPx: round(toNum(r.entry_px, 0), 2),
      closePx: round(toNum(r.close_px, 0), 2),
    }))
    .filter((r) => r.closeUtc > 0 && r.positionId)
    .sort((a, b) => a.closeUtc - b.closeUtc);

  const dedupByPos = new Map();
  const rowQualityScore = (r) =>
    (r.playbook && r.playbook !== "UNKNOWN" ? 4 : 0) +
    (r.entryPx > 0 ? 2 : 0) +
    (r.comment ? 1 : 0);
  for (const r of rawRows) {
    const existing = dedupByPos.get(r.positionId);
    if (!existing || rowQualityScore(r) > rowQualityScore(existing)) {
      dedupByPos.set(r.positionId, r);
    }
  }
  const uniqueRows = Array.from(dedupByPos.values()).sort((a, b) => a.closeUtc - b.closeUtc);

  const isMap = signalLookup instanceof Map;
  const allSignals = !isMap && Array.isArray(signalLookup) ? signalLookup : [];
  const sigByTicket = new Map();
  for (const s of allSignals) {
    if (s.ticket && String(s.ticket) !== "0") {
      sigByTicket.set(String(s.ticket), s);
    }
  }
  const execSignals = !isMap && Array.isArray(signalLookup)
    ? signalLookup
        .filter(
          (s) =>
            (s.riskVerdict === "EXECUTED" || !s.riskVerdict) &&
            (!s.ticket || String(s.ticket) === "0"),
        )
        .slice()
        .sort((a, b) => a.decisionUtc - b.decisionUtc)
    : [];
  const usedExecIdx = new Set();

  const trades = [];
  for (const r of uniqueRows) {
    const rMultiple = round(toNum(r.rMultipleRaw, r.initRisk > 0 ? r.netPL / r.initRisk : 0), 4);
    let linkedSig = isMap
      ? signalLookup.get(r.positionId) || null
      : sigByTicket.get(r.positionId) || null;

    if (!linkedSig && execSignals.length > 0) {
      let bestIdx = -1;
      let bestScore = Infinity;
      for (let i = 0; i < execSignals.length; i += 1) {
        if (usedExecIdx.has(i)) continue;
        const s = execSignals[i];
        const dt = r.closeUtc - s.decisionUtc;
        if (dt < 0 || dt > 21600) continue;
        const riskDiff = Math.abs(toNum(s.riskMoney, 0) - r.initRisk);
        const lotMatch = s.lot > 0 ? Math.abs(s.lot - r.lot) < 0.005 : true;
        if (riskDiff <= 0.15 && lotMatch) {
          const score = riskDiff * 100000 + dt;
          if (score < bestScore) {
            bestScore = score;
            bestIdx = i;
          }
        }
      }
      if (bestIdx === -1) {
        for (let i = execSignals.length - 1; i >= 0; i -= 1) {
          if (usedExecIdx.has(i)) continue;
          const s = execSignals[i];
          const dt = r.closeUtc - s.decisionUtc;
          if (dt >= 0 && dt <= 21600) {
            bestIdx = i;
            break;
          }
        }
      }
      if (bestIdx !== -1) {
        usedExecIdx.add(bestIdx);
        linkedSig = execSignals[bestIdx];
      }
    }

    const evInfo = eventLookup instanceof Map ? eventLookup.get(r.positionId) || null : null;
    const csvPlaybook = r.playbook && r.playbook !== "UNKNOWN" ? r.playbook : "";
    const resolvedPlaybook = linkedSig?.playbook || csvPlaybook || evInfo?.playbook || "";
    const strategy = mapPlaybookToStrategy(resolvedPlaybook, `${r.comment} ${linkedSig?.signalId || ""}`);
    const session = classifyUtcSession(linkedSig ? linkedSig.decisionUtc : r.closeUtc);
    const direction =
      linkedSig?.direction ||
      evInfo?.direction ||
      (r.direction === "BUY" || r.direction === "SELL" ? r.direction : "") ||
      (r.comment.toUpperCase().includes("SELL")
        ? "SELL"
        : r.comment.toUpperCase().includes("BUY")
          ? "BUY"
          : "UNKNOWN");

    const openPrice = evInfo?.openPrice > 0 ? evInfo.openPrice : r.entryPx > 0 ? r.entryPx : null;
    const closePrice = evInfo?.closePrice > 0 ? evInfo.closePrice : r.closePx > 0 ? r.closePx : null;
    const slPrice = evInfo?.slPrice > 0 ? evInfo.slPrice : null;
    const tpPrice = evInfo?.tpPrice > 0 ? evInfo.tpPrice : null;
    const effPip = pipSize > 0 ? pipSize : 0.1;
    const slPipsVal = linkedSig?.slPips
      ? round(linkedSig.slPips, 1)
      : evInfo?.slPips
        ? round(evInfo.slPips, 1)
        : openPrice && slPrice
          ? round(Math.abs(openPrice - slPrice) / effPip, 1)
          : null;
    const tpPipsVal = linkedSig?.tpPips
      ? round(linkedSig.tpPips, 1)
      : evInfo?.tpPips
        ? round(evInfo.tpPips, 1)
        : openPrice && tpPrice
          ? round(Math.abs(tpPrice - openPrice) / effPip, 1)
          : null;
    let pips = null;
    if (openPrice && closePrice && (direction === "BUY" || direction === "SELL")) {
      pips = round((direction === "BUY" ? closePrice - openPrice : openPrice - closePrice) / effPip, 1);
    } else if (r.lot > 0) {
      pips = round(r.netPL / (r.lot * 10), 1);
    }

    const exitReason = inferExitReason(r.comment, r.netPL);
    const exitReasonLabel = describeExitReason(exitReason, r.comment, r.netPL, rMultiple);
    const triggerCode = linkedSig?.triggerCode || r.comment || "";
    const entryReason = linkedSig?.reasonDetail
      ? linkedSig.reasonDetail
      : linkedSig
        ? synthesizeSignalReason(linkedSig)
        : evInfo?.reason
          ? evInfo.reason
          : `${humanizeTriggerCode(r.comment, strategy, direction)} · Lot ${r.lot.toFixed(2)} · Risiko awal ${round(r.initRisk, 2)}`;

    trades.push({
      id: `${r.positionId}_${r.closeUtc}`,
      positionId: r.positionId,
      closeUtc: r.closeUtc,
      openUtc: linkedSig ? linkedSig.decisionUtc : evInfo?.openUtc || null,
      symbol: r.symbol,
      lot: r.lot,
      netPL: r.netPL,
      pips,
      openPrice,
      closePrice,
      slPrice,
      tpPrice,
      initRisk: r.initRisk,
      rMultiple,
      result: r.netPL > 0 ? "WIN" : r.netPL < 0 ? "LOSS" : "BE",
      exitReason,
      exitReasonLabel,
      strategy,
      playbook:
        resolvedPlaybook ||
        (strategy === "Breakout" ? "PB_A_SESSION_BREAKOUT" : "PB_B_TREND_PULLBACK"),
      session,
      regimeCode: linkedSig ? Math.trunc(toNum(linkedSig.regimeCode, 0)) : 0,
      direction,
      mlProb: linkedSig ? round(linkedSig.mlProb, 4) : null,
      mlThreshold: linkedSig?.mlThreshold ? round(linkedSig.mlThreshold, 4) : null,
      gearMode: linkedSig?.gearMode || null,
      entryTrigger: triggerCode,
      entryReason,
      slPips: slPipsVal,
      tpPips: tpPipsVal,
      comment: r.comment,
    });
  }
  return trades;
}

/**
 * Parse V6 signal decision audit (`qs6_signal_audit.csv`) written by TradeJournal.mqh.
 */
function parseV6SignalAuditCsv(text) {
  const rawRows = parseSemicolonCsv(text);
  const signals = [];
  for (const r of rawRows) {
    const decisionUtc = Math.trunc(toNum(r.decision_utc, 0));
    if (!decisionUtc) continue;
    const extra = Array.isArray(r._extraCols) ? r._extraCols : [];
    const triggerCode = r.trigger_code || extra[0] || "";
    const gearMode = r.gear_mode || extra[1] || "";
    const mlThreshold = round(toNum(r.ml_thr ?? extra[2], 0.35), 4);
    const ticketRaw = String(r.ticket ?? extra[3] ?? "").trim();
    const ticket = ticketRaw && ticketRaw !== "0" ? ticketRaw : "";
    const reasonDetail = r.reason_detail || extra[4] || "";
    const sigObj = {
      decisionUtc,
      signalId: r.signal_id || "",
      playbook: r.playbook || "",
      strategy: mapPlaybookToStrategy(r.playbook || "", `${r.signal_id || ""} ${triggerCode}`),
      regimeCode: Math.trunc(toNum(r.regime, 0)),
      direction: r.direction || "",
      slPips: round(toNum(r.sl_pips, 0), 1),
      tpPips: round(toNum(r.tp_pips, 0), 1),
      mlOk: r.ml_ok === "1" || r.ml_ok === "true",
      mlModel: r.ml_model || "",
      mlProb: round(toNum(r.ml_prob, 0), 5),
      mlVerdict: r.ml_verdict || "",
      riskVerdict: r.risk_verdict || "",
      lot: round(toNum(r.lot, 0), 2),
      riskMoney: round(toNum(r.risk_money, 0), 4),
      triggerCode,
      gearMode,
      mlThreshold,
      ticket,
      reasonDetail,
      humanReason: "",
    };
    sigObj.humanReason = synthesizeSignalReason(sigObj);
    signals.push(sigObj);
  }
  signals.sort((a, b) => a.decisionUtc - b.decisionUtc);
  return signals;
}

/**
 * Parse V6 open position state snapshot (`qs6_open_state.csv`) written by PositionManager.mqh.
 */
function parseV6OpenStateCsv(text) {
  const rawRows = parseSemicolonCsv(text);
  return rawRows
    .filter((r) => r.ticket)
    .map((r) => {
      const extra = Array.isArray(r._extraCols) ? r._extraCols : [];
      return {
        ticket: String(r.ticket),
        entryUtc: Math.trunc(toNum(r.entry_utc, 0)),
        entryPrice: round(toNum(r.entry_price, 0), 2),
        initSlDist: round(toNum(r.init_sl_dist, 0), 2),
        riskMoney: round(toNum(r.risk_money, 0), 2),
        playbook: r.playbook || "",
        strategy: mapPlaybookToStrategy(r.playbook || "", ""),
        beMoved: r.be_moved === "1" || r.be_moved === "true",
        barsLimit: Math.trunc(toNum(r.bars_limit, 0)),
        groupId: Math.trunc(toNum(r.group_id, 0)),
        layerIndex: Math.max(1, Math.trunc(toNum(r.layer_idx, 1))),
        gearMode: r.gear_mode || extra[0] || "COPIER",
        mlProb: round(toNum(r.ml_prob ?? extra[1], 0), 4),
        mlThreshold: round(toNum(r.ml_thr ?? extra[2], 0.35), 4),
        entryTrigger: r.entry_trigger || extra[3] || "",
        entryReason: r.entry_reason || extra[4] || "",
      };
    });
}

function classifyGateStatus(rawSummary = "") {
  const u = String(rawSummary || "").toUpperCase();
  if (u.startsWith("PASS") || u.startsWith("EXECUTED") || u.startsWith("ALLOW")) return "pass";
  if (u.startsWith("ACTIVE")) return "active";
  if (u.startsWith("LOCKED")) return "locked";
  if (u.startsWith("BLOCK") || u.startsWith("VETO") || u.startsWith("OFFLINE")) return "block";
  return "wait";
}

function buildDecisionExplain({
  tele,
  mkt,
  bot,
  pair0,
  eaOnline,
  mlOnline,
  sessionCode,
  regimeCode,
  guardMsg,
  openPositions,
  latestSignal,
}) {
  const raw = tele?.decisionExplain;
  const paceMode = bot?.paceMode || "COPIER";
  const lotPerLayer = toNum(bot?.lotPerLayer, 0.08);
  const spreadPips = round(toNum(mkt?.spreadPips ?? pair0?.spreadPips, 0), 1);
  const atrRatio = round(toNum(mkt?.atrRatio ?? pair0?.atrRatio, 1.0), 2);
  const adx = round(toNum(mkt?.adx ?? pair0?.adx, 0), 1);
  const rsi = round(toNum(mkt?.rsi ?? pair0?.rsi, 50), 1);
  const h1Slope = round(toNum(mkt?.h1Slope ?? pair0?.h1EmaSlopeAtr, 0), 2);
  const trend = mkt?.trend || pair0?.htfTrend || "NEUTRAL";

  let state = raw?.state || "";
  let gateCode = raw?.gateCode || guardMsg || "IDLE";
  let headline = raw?.headline || "";
  let detail = raw?.detail || "";
  const cooldownSec = Math.max(0, Math.trunc(toNum(raw?.cooldownSec, 0)));

  let gDaily = raw?.gates?.daily || `PASS: Gigi ${paceMode} (Lot 2x${lotPerLayer.toFixed(2)})`;
  let gSession = raw?.gates?.session || `PASS: ${sessionDisplayLabel(sessionCode)}`;
  let gRegime = raw?.gates?.regime || `PASS: Spread ${spreadPips}p · Vol ${atrRatio}x`;
  let gSetup = raw?.gates?.setup || "WAIT: Memindai struktur harga M5/M15";
  let gMl = raw?.gates?.ml || "STANDBY: Pure EA Quality Gate aktif";
  let gRisk =
    raw?.gates?.risk ||
    (openPositions.length > 0
      ? `ACTIVE: ${openPositions.length} layer terbuka`
      : `PASS: Eksposur 0 posisi · Siap 2x${lotPerLayer.toFixed(2)} lot`);

  if (!eaOnline && !tele && !mkt) {
    state = "OFFLINE";
    gateCode = "EA_OFFLINE";
    headline = "EA Sedang Offline / Belum Mengirim Telemetri Live";
    detail = "Tidak ditemukan pembaruan heartbeat terbaru dari terminal MT5.";
    gDaily = "WAIT: Menunggu koneksi EA";
    gSession = "WAIT: Menunggu feed sesi";
    gRegime = "WAIT: Menunggu feed harga";
    gSetup = "WAIT: Menunggu evaluasi sinyal";
  } else if (!headline) {
    const gm = String(guardMsg || "").toUpperCase();
    if (bot?.profitTargetReached || gm.includes("DAILY_TARGET") || gm.includes("PROFIT_FLOOR")) {
      state = "DAILY_LOCKED";
      headline = gm.includes("FLOOR")
        ? "Belum Entry Baru: Profit Ratchet Harian Terkunci — Mengamankan Profit Hari Ini"
        : `Belum Entry Baru: Target Harian +${round(toNum(bot?.dailyMaxTarget, 500), 0)} Tercapai`;
      detail = "EA mengunci keuntungan hari ini dan berhenti membuka posisi baru sampai pergantian hari server berikutnya.";
      gDaily = "LOCKED: Target / lantai profit harian terkunci";
      gSetup = "STANDBY: Tidak memindai entry baru";
    } else if (bot?.lossLimitReached || gm.includes("LOSS_LIMIT") || gm.includes("HALT")) {
      state = "DAILY_LOCKED";
      headline = "Belum Entry: Proteksi Drawdown Harian Aktif";
      detail = "Circuit breaker ekuitas menahan pembukaan posisi baru untuk menjaga modal.";
      gDaily = "BLOCK: Batas rugi harian aktif";
    } else if (gm.startsWith("COOLDOWN")) {
      state = "WAIT_COOLDOWN";
      headline = `Belum Entry: Jeda Antar-Entry Aktif (Mode ${paceMode})`;
      detail = "Menunggu waktu jeda minimum setelah entry sebelumnya agar tidak menumpuk risiko di impuls yang sama.";
      gDaily = `WAIT: Cooldown Mode ${paceMode}`;
    } else if (gm.startsWith("ML_VETO")) {
      state = "BLOCKED_ML";
      headline = `Belum Entry: Setup Muncul Namun Ditolak ML Gate (${guardMsg})`;
      detail = latestSignal?.humanReason || "Probabilitas menang terkalibrasi dari model ML masih berada di bawah ambang minimum gigi aktif.";
      gSetup = "PASS: Kandidat setup terdeteksi";
      gMl = `VETO: ${guardMsg}`;
    } else if (gm.startsWith("ML_FAILSAFE")) {
      state = "BLOCKED_ML";
      headline = "Belum Entry: Ditahan Kebijakan ML Fail-Safe";
      detail = "ML Sidecar tidak merespons tepat waktu sehingga FAILSAFE_BLOCK_ALL menahan entry demi keamanan.";
      gMl = "BLOCK: ML Fail-Safe aktif";
    } else if (gm.startsWith("RISK_BLOCK:")) {
      const rCode = guardMsg.split(":")[1] || "RISK_GUARD";
      state = "BLOCKED_RISK";
      headline = `Belum Entry: Sinyal Lolos ML, Ditahan Risk Manager (${rCode})`;
      detail = `Pembukaan posisi baru ditahan oleh aturan manajemen risiko (${rCode}).`;
      gSetup = "PASS: Setup valid";
      gMl = "PASS: Lolos ML Gate";
      gRisk = `BLOCK: ${rCode}`;
    } else if (gm.startsWith("ENTERED_") || openPositions.length > 0) {
      state = "ACTIVE_ENTRY";
      headline =
        openPositions.length > 0
          ? `Sedang Entry Aktif (${openPositions.length} Layer Terbuka) — Memantau Proteksi SL+ & Target TP`
          : `Entry Terakhir Dieksekusi (${guardMsg})`;
      detail =
        openPositions[0]?.entryReason ||
        latestSignal?.humanReason ||
        `Tren ${trend} (ADX ${adx}, Slope ${h1Slope >= 0 ? "+" : ""}${h1Slope}, RSI ${rsi}).`;
    } else if (sessionCode === "WEEKEND" || sessionCode === "FRIDAY_CUTOFF" || sessionCode === "ROLLOVER_DEAD") {
      state = "WAIT_SESSION";
      headline = `Belum Entry: Jendela Sesi ${sessionDisplayLabel(sessionCode)} (Non-Trading Window)`;
      detail = "EA menahan entry baru di luar jam likuiditas utama untuk menghindari spread lebar dan gap pasar.";
      gSession = `WAIT: ${sessionDisplayLabel(sessionCode)}`;
    } else if (regimeCode === "CHAOTIC_EVENT") {
      state = "WAIT_REGIME";
      headline = `Belum Entry: Regime Pasar Chaotic / Spread & Berita Ditahan (Spread ${spreadPips}p, Vol ${atrRatio}x)`;
      detail = "Filter Regime mendeteksi kondisi tidak kondusif (berita High-Impact USD, spread melebar, atau lonjakan volatilitas ekstrem).";
      gRegime = `BLOCK: Chaotic (Spread ${spreadPips}p · Vol ${atrRatio}x)`;
    } else {
      state = "WAIT_SETUP";
      if (adx < 13) {
        headline = `Belum Entry: Kekuatan Tren H1 Masih Lemah (ADX ${adx} < 13.0)`;
        detail = `Pasar sedang sideways/konsolidasi (RSI ${rsi}, Spread ${spreadPips}p). Menunggu dorongan tren H1 terbentuk.`;
        gSetup = `WAIT: ADX H1 ${adx} < 13.0`;
      } else if ((trend === "BEAR" && h1Slope > 0.05) || (trend === "BULL" && h1Slope < -0.05)) {
        headline = `Belum Entry: Arah Tren H1 (${trend}) & Kemiringan EMA Slope (${h1Slope >= 0 ? "+" : ""}${h1Slope}) Belum Selaras`;
        detail = `Filter anti-lawan arah menahan entry karena arah besar H1 (${trend}) masih berlawanan dengan kemiringan slope jangka pendek (${h1Slope >= 0 ? "+" : ""}${h1Slope}).`;
        gSetup = `WAIT: Konflik H1 ${trend} vs Slope ${h1Slope >= 0 ? "+" : ""}${h1Slope}`;
      } else {
        headline = `Belum Entry: Memindai Pullback EMA20 & Candle Konfirmasi M5 (Tren ${trend} · ADX ${adx} · RSI ${rsi})`;
        detail = `Sesi & Regime sudah kondusif (Spread ${spreadPips}p, Vol ${atrRatio}x), menunggu harga masuk ke zona pullback EMA20 disertai penutupan candle rejection yang valid.`;
        gSetup = `WAIT: Tunggu pullback EMA20 & konfirmasi candle M5 (RSI ${rsi})`;
      }
    }
  }

  return {
    state: state || "WAIT_SETUP",
    gateCode,
    headline,
    detail,
    cooldownSec,
    updatedAtUtc: toNum(raw?.updatedAtUtc || tele?.updatedAtUtc || mkt?.updatedAtUtc, 0),
    gates: [
      { id: "daily", label: "1. Gigi & Harian", status: classifyGateStatus(gDaily), summary: gDaily },
      { id: "session", label: "2. Sesi Pasar", status: classifyGateStatus(gSession), summary: gSession },
      { id: "regime", label: "3. Regime & Spread", status: classifyGateStatus(gRegime), summary: gRegime },
      { id: "setup", label: "4. Setup Strategi", status: classifyGateStatus(gSetup), summary: gSetup },
      { id: "ml", label: "5. Quality Gate", status: classifyGateStatus(gMl), summary: gMl },
      { id: "risk", label: "6. Risk & Lot", status: classifyGateStatus(gRisk), summary: gRisk },
    ],
  };
}

/**
 * Compute EMA series `[{ time, value }]` from ascending candles `{ time, close }`.
 */
function computeEmaSeries(candles, period) {
  if (!Array.isArray(candles) || candles.length < period || period < 1) {
    return [];
  }
  const k = 2 / (period + 1);
  let sum = 0;
  for (let i = 0; i < period; i += 1) {
    sum += toNum(candles[i].close, 0);
  }
  let ema = sum / period;
  const result = [{ time: candles[period - 1].time, value: round(ema, 3) }];
  for (let i = period; i < candles.length; i += 1) {
    const close = toNum(candles[i].close, 0);
    ema = close * k + ema * (1 - k);
    result.push({ time: candles[i].time, value: round(ema, 3) });
  }
  return result;
}

/**
 * Compute Wilder's RSI series `[{ time, value }]` from ascending candles `{ time, close }`.
 */
function computeRsiSeries(candles, period = 14) {
  if (!Array.isArray(candles) || candles.length <= period || period < 1) {
    return [];
  }
  let gainSum = 0;
  let lossSum = 0;
  for (let i = 1; i <= period; i += 1) {
    const diff = toNum(candles[i].close, 0) - toNum(candles[i - 1].close, 0);
    if (diff >= 0) gainSum += diff;
    else lossSum -= diff;
  }
  let avgGain = gainSum / period;
  let avgLoss = lossSum / period;
  const out = [];
  const firstRsi = avgLoss === 0 ? 100 : 100 - 100 / (1 + avgGain / avgLoss);
  out.push({ time: candles[period].time, value: round(firstRsi, 2) });

  for (let i = period + 1; i < candles.length; i += 1) {
    const diff = toNum(candles[i].close, 0) - toNum(candles[i - 1].close, 0);
    const gain = diff > 0 ? diff : 0;
    const loss = diff < 0 ? -diff : 0;
    avgGain = (avgGain * (period - 1) + gain) / period;
    avgLoss = (avgLoss * (period - 1) + loss) / period;
    const rsi = avgLoss === 0 ? 100 : 100 - 100 / (1 + avgGain / avgLoss);
    out.push({ time: candles[i].time, value: round(rsi, 2) });
  }
  return out;
}

function getTzOffsetSec(tz = "WIB", serverOffsetSec = 7200) {
  if (tz === "UTC") return 0;
  if (tz === "BROKER") return toNum(serverOffsetSec, 7200);
  return 7 * 3600;
}

function formatDayKey(utcSec, tz = "WIB", serverOffsetSec = 7200) {
  const offset = getTzOffsetSec(tz, serverOffsetSec);
  const d = new Date((toNum(utcSec, 0) + offset) * 1000);
  return d.toISOString().slice(0, 10);
}

function parseDateBoundaryUtc(dateStr, endOfDay = false, tz = "WIB", serverOffsetSec = 7200) {
  const m = String(dateStr || "").trim().match(/^(\d{4})-(\d{2})-(\d{2})$/);
  if (!m) return null;
  const ms = Date.UTC(Number(m[1]), Number(m[2]) - 1, Number(m[3]), 0, 0, 0);
  const offset = getTzOffsetSec(tz, serverOffsetSec);
  const baseSec = Math.floor(ms / 1000) - offset;
  return endOfDay ? baseSec + 86399 : baseSec;
}

function filterTradesByPeriod(trades, period, nowUtc, opts = {}) {
  const clean = normalizePeriod(period, opts.from, opts.to);
  if (clean === "all") return trades;
  const now = nowUtc || Math.floor(Date.now() / 1000);
  const tz = opts.tz || "WIB";
  const serverOffsetSec = opts.serverOffsetSec ?? 7200;

  if (clean === "custom") {
    const fromSec = opts.from ? parseDateBoundaryUtc(opts.from, false, tz, serverOffsetSec) : null;
    const toSec = opts.to ? parseDateBoundaryUtc(opts.to, true, tz, serverOffsetSec) : null;
    return trades.filter((t) => {
      if (fromSec !== null && t.closeUtc < fromSec) return false;
      if (toSec !== null && t.closeUtc > toSec) return false;
      return true;
    });
  }

  let startUtc = 0;
  if (clean === "today") {
    const offset = getTzOffsetSec(tz, serverOffsetSec);
    startUtc = Math.floor((now + offset) / 86400) * 86400 - offset;
  } else {
    const m = clean.match(/^(\d+)d$/);
    const days = m ? parseInt(m[1], 10) : 30;
    startUtc = now - days * 86400;
  }
  return trades.filter((t) => t.closeUtc >= startUtc);
}

function getTzHour(utcSec, tz = "WIB", serverOffsetSec = 7200) {
  const offset = getTzOffsetSec(tz, serverOffsetSec);
  const d = new Date((toNum(utcSec, 0) + offset) * 1000);
  return d.getUTCHours();
}

/**
 * Compute pure analytics across performance, strategy breakdown, and session heatmap.
 */
function computeV6Analytics({
  trades = [],
  signals = [],
  account = {},
  period = "all",
  tz = "WIB",
  serverOffsetSec = 7200,
  nowUtc = Math.floor(Date.now() / 1000),
  runtimeConfig = null,
  from = "",
  to = "",
}) {
  const cleanPeriod = normalizePeriod(period, from, to);
  const filteredTrades = filterTradesByPeriod(trades, cleanPeriod, nowUtc, {
    from,
    to,
    tz,
    serverOffsetSec,
  })
    .slice()
    .sort((a, b) => toNum(a.closeUtc, 0) - toNum(b.closeUtc, 0));
  const todayTrades = filterTradesByPeriod(trades, "today", nowUtc, { tz, serverOffsetSec });

  let wins = 0;
  let losses = 0;
  let grossProfit = 0;
  let grossLoss = 0;
  let netProfit = 0;
  let peak = 0;
  let maxDdMoney = 0;
  const equityCurve = [];

  for (const t of filteredTrades) {
    netProfit += t.netPL;
    if (t.netPL > 0) {
      wins += 1;
      grossProfit += t.netPL;
    } else if (t.netPL < 0) {
      losses += 1;
      grossLoss += Math.abs(t.netPL);
    }
    if (netProfit > peak) peak = netProfit;
    const dd = peak - netProfit;
    if (dd > maxDdMoney) maxDdMoney = dd;
    const ptTime = toNum(t.closeUtc, 0);
    if (ptTime > 0) {
      const last = equityCurve[equityCurve.length - 1];
      if (last && last.time === ptTime) {
        last.cumPL = round(netProfit, 2);
        last.tradePL = round(last.tradePL + t.netPL, 2);
      } else {
        equityCurve.push({
          time: ptTime,
          cumPL: round(netProfit, 2),
          tradePL: round(t.netPL, 2),
        });
      }
    }
  }

  const baseBalance = Math.max(toNum(account.balance, 0), 1e-6);
  const totalTrades = filteredTrades.length;
  const winRate = totalTrades > 0 ? round((wins / totalTrades) * 100, 2) : 0;
  const profitFactor =
    grossLoss > 0 ? round(grossProfit / grossLoss, 2) : grossProfit > 0 ? 99.99 : 0;
  const maxDrawdownPct = toNum(account.balance, 0) > 0 ? round((maxDdMoney / baseBalance) * 100, 2) : 0;
  const currentDdMoney = Math.max(0, peak - netProfit);
  const currentDrawdownPct =
    toNum(account.balance, 0) > 0 ? round((currentDdMoney / baseBalance) * 100, 2) : 0;

  const realizedToday = todayTrades.reduce((acc, t) => acc + t.netPL, 0);
  const floatingPL = round(toNum(account.floatingPL, 0), 2);
  const todayPL = round(realizedToday + floatingPL, 2);

  // Strategy activity & performance
  const strategyBuckets = new Map();
  for (const def of CANONICAL_STRATEGIES) {
    strategyBuckets.set(def.key, {
      strategy: def.key,
      code: def.code,
      implemented: def.implemented,
      signalsCount: 0,
      allowedCount: 0,
      blockedCount: 0,
      totalTrades: 0,
      wins: 0,
      losses: 0,
      grossProfit: 0,
      grossLoss: 0,
      netPL: 0,
      sumR: 0,
      peak: 0,
      maxDdMoney: 0,
    });
  }

  for (const s of signals) {
    const b = strategyBuckets.get(s.strategy);
    if (!b) continue;
    b.signalsCount += 1;
    if (s.riskVerdict === "EXECUTED" || s.riskVerdict === "ALLOW") b.allowedCount += 1;
    else b.blockedCount += 1;
  }

  for (const t of filteredTrades) {
    const b = strategyBuckets.get(t.strategy);
    if (!b) continue;
    b.totalTrades += 1;
    b.netPL += t.netPL;
    b.sumR += t.rMultiple;
    if (t.netPL > 0) {
      b.wins += 1;
      b.grossProfit += t.netPL;
    } else if (t.netPL < 0) {
      b.losses += 1;
      b.grossLoss += Math.abs(t.netPL);
    }
    if (b.netPL > b.peak) b.peak = b.netPL;
    const dd = b.peak - b.netPL;
    if (dd > b.maxDdMoney) b.maxDdMoney = dd;
  }

  const activeStratMap = normalizeRuntimeConfig(runtimeConfig || {}).strategies;
  const strategyRows = [];
  for (const b of strategyBuckets.values()) {
    const wr = b.totalTrades > 0 ? round((b.wins / b.totalTrades) * 100, 2) : 0;
    const pf =
      b.grossLoss > 0 ? round(b.grossProfit / b.grossLoss, 2) : b.grossProfit > 0 ? 99.99 : 0;
    const expR = b.totalTrades > 0 ? round(b.sumR / b.totalTrades, 3) : 0;
    const ddPct = toNum(account.balance, 0) > 0 ? round((b.maxDdMoney / baseBalance) * 100, 2) : 0;
    const enabled = Boolean(activeStratMap[b.code]);
    strategyRows.push({
      strategy: b.strategy,
      code: b.code,
      enabled,
      signalsCount: b.signalsCount,
      totalTrades: b.totalTrades,
      wins: b.wins,
      losses: b.losses,
      winRate: wr,
      profitFactor: pf,
      netPL: round(b.netPL, 2),
      expectedR: expR,
      maxDrawdownPct: ddPct,
      status: enabled ? "ACTIVE" : "OFF",
    });
  }

  // Session breakdown
  const sessionOrder = [
    { id: "ASIA", name: "Asian Session" },
    { id: "LONDON", name: "London Session" },
    { id: "LDN_NY_OVERLAP", name: "London–New York Overlap" },
    { id: "NEW_YORK", name: "New York Session" },
  ];
  const sessionMap = new Map(
    sessionOrder.map((s) => [
      s.id,
      { id: s.id, name: s.name, trades: 0, wins: 0, losses: 0, netPL: 0, sumR: 0 },
    ]),
  );

  const hourlyHeatmap = Array.from({ length: 24 }, (_, hour) => ({
    hour,
    trades: 0,
    wins: 0,
    losses: 0,
    netPL: 0,
    winRate: 0,
  }));

  for (const t of filteredTrades) {
    const sb = sessionMap.get(t.session);
    if (sb) {
      sb.trades += 1;
      if (t.netPL > 0) sb.wins += 1;
      else if (t.netPL < 0) sb.losses += 1;
      sb.netPL += t.netPL;
      sb.sumR += t.rMultiple;
    }
    const h = getTzHour(t.closeUtc, tz, serverOffsetSec);
    const hb = hourlyHeatmap[h];
    if (hb) {
      hb.trades += 1;
      if (t.netPL > 0) hb.wins += 1;
      else if (t.netPL < 0) hb.losses += 1;
      hb.netPL += t.netPL;
    }
  }

  const sessions = Array.from(sessionMap.values()).map((s) => ({
    id: s.id,
    name: s.name,
    trades: s.trades,
    wins: s.wins,
    losses: s.losses,
    winRate: s.trades > 0 ? round((s.wins / s.trades) * 100, 2) : 0,
    netPL: round(s.netPL, 2),
    avgR: s.trades > 0 ? round(s.sumR / s.trades, 3) : 0,
  }));

  for (const hb of hourlyHeatmap) {
    hb.netPL = round(hb.netPL, 2);
    hb.winRate = hb.trades > 0 ? round((hb.wins / hb.trades) * 100, 2) : 0;
  }

  // Daily entry & P/L breakdown (grouped by entry day in selected tz)
  const dailyMap = new Map();
  for (const t of filteredTrades) {
    const entryTs = toNum(t.openUtc, 0) > 0 ? toNum(t.openUtc, 0) : toNum(t.closeUtc, 0);
    if (entryTs <= 0) continue;
    const dayKey = formatDayKey(entryTs, tz, serverOffsetSec);
    if (!dailyMap.has(dayKey)) {
      dailyMap.set(dayKey, {
        date: dayKey,
        entries: 0,
        wins: 0,
        losses: 0,
        lots: 0,
        netPL: 0,
      });
    }
    const row = dailyMap.get(dayKey);
    row.entries += 1;
    if (t.netPL > 0) row.wins += 1;
    else if (t.netPL < 0) row.losses += 1;
    row.lots += toNum(t.lot, 0);
    row.netPL += toNum(t.netPL, 0);
  }
  const dailyStats = Array.from(dailyMap.values())
    .sort((a, b) => (a.date < b.date ? 1 : a.date > b.date ? -1 : 0))
    .map((d) => ({
      date: d.date,
      entries: d.entries,
      wins: d.wins,
      losses: d.losses,
      winRate: d.entries > 0 ? round((d.wins / d.entries) * 100, 1) : 0,
      lots: round(d.lots, 2),
      netPL: round(d.netPL, 2),
    }));

  const todayKey = formatDayKey(nowUtc, tz, serverOffsetSec);
  const todayEntries = trades.reduce((acc, t) => {
    const entryTs = toNum(t.openUtc, 0) > 0 ? toNum(t.openUtc, 0) : toNum(t.closeUtc, 0);
    if (entryTs > 0 && formatDayKey(entryTs, tz, serverOffsetSec) === todayKey) {
      return acc + 1;
    }
    return acc;
  }, 0);
  const avgEntriesPerDay =
    dailyStats.length > 0 ? round(filteredTrades.length / dailyStats.length, 1) : 0;
  const maxEntriesDay =
    dailyStats.length > 0
      ? dailyStats.reduce((best, cur) => (cur.entries > best.entries ? cur : best), dailyStats[0])
      : null;

  return {
    performance: {
      period: cleanPeriod,
      netProfit: round(netProfit, 2),
      equity: round(toNum(account.equity, 0), 2),
      balance: round(toNum(account.balance, 0), 2),
      floatingPL,
      todayPL,
      winRate,
      profitFactor,
      totalTrades,
      wins,
      losses,
      currentDrawdownPct,
      maxDrawdownPct,
      todayEntries,
      avgEntriesPerDay,
      maxEntriesDay: maxEntriesDay ? { date: maxEntriesDay.date, entries: maxEntriesDay.entries } : null,
      equityCurve,
    },
    strategyRows,
    sessions,
    hourlyHeatmap,
    dailyStats,
  };
}

class QuantV6Monitor {
  constructor(options = {}) {
    this.mt5FilesDir = options.mt5FilesDir || "/opt/mt5/mt5/MQL5/Files";
    this.mt5LogsDir = options.mt5LogsDir || "/opt/mt5/mt5/MQL5/logs";
    this.quantV6Dir = options.quantV6Dir || "/opt/quant_stack_v6";
    this.mlBaseUrl = (options.mlBaseUrl || "http://127.0.0.1:8765").replace(/\/+$/, "");
    this.metrics = options.metrics || null;
    this.run = options.run || null;
  }

  async fetchMlHealth() {
    return null;
  }

  async readCoreSnapshot(pair = "xau") {
    const profile = resolvePairProfile(pair);
    const [
      telemetry,
      heartbeat,
      marketState,
      mlReport,
      tgMlReport,
      manifest,
      mlHealth,
      journalText,
      signalText,
      openStateText,
      eventsText,
      riskStateText,
    ] = await Promise.all([
      readJsonSafe(path.join(this.mt5FilesDir, profile.telemetryFile)),
      readJsonSafe(path.join(this.mt5FilesDir, pairFileName(profile, "heartbeat.json"))),
      readJsonSafe(path.join(this.mt5FilesDir, pairFileName(profile, "market_state.json"))),
      Promise.resolve(null),
      Promise.resolve(null),
      Promise.resolve(null),
      Promise.resolve(null),
      readTextSafe(path.join(this.mt5FilesDir, pairFileName(profile, "trade_journal.csv"))),
      readTextSafe(path.join(this.mt5FilesDir, pairFileName(profile, "signal_audit.csv"))),
      readTextSafe(path.join(this.mt5FilesDir, pairFileName(profile, "open_state.csv"))),
      readTextSafe(path.join(this.mt5FilesDir, pairFileName(profile, "events.jsonl"))),
      readTextSafe(path.join(this.mt5FilesDir, pairFileName(profile, "risk_state.txt"))),
    ]);

    const signals = parseV6SignalAuditCsv(signalText);
    const eventLookup = parseV6EventsLookup(eventsText);
    const trades = parseV6JournalCsv(journalText, signals, eventLookup, profile.pipSize || 0.1);
    const openState = parseV6OpenStateCsv(openStateText);
    const initialBalance = parseV6InitialBalance(eventsText);
    const riskState = parseV6RiskStateTxt(riskStateText);

    return {
      pairProfile: profile,
      telemetry,
      heartbeat,
      marketState,
      mlReport,
      tgMlReport,
      manifest,
      mlHealth,
      signals,
      trades,
      openState,
      initialBalance,
      riskState,
    };
  }

  async readRuntimeConfig(telemetry = null, pair = "xau") {
    const profile = resolvePairProfile(pair);
    const cfgPath = path.join(this.mt5FilesDir, pairFileName(profile, "runtime_config.txt"));
    const txt = await readTextSafe(cfgPath);
    const parsed = parseRuntimeConfigTxt(txt, profile);
    if (parsed) return parsed;
    if (telemetry && telemetry.runtimeConfig) {
      return normalizeRuntimeConfig(telemetry.runtimeConfig, profile);
    }
    return normalizeRuntimeConfig(profile.defaults, profile);
  }

  async updateRuntimeConfig(patch = {}, pair = "xau") {
    const profile = resolvePairProfile(patch.pair || pair);
    const cur = await this.readRuntimeConfig(null, profile.id);
    const nextStrategies = { ...cur.strategies };
    if (patch.strategies && typeof patch.strategies === "object") {
      for (const def of CANONICAL_STRATEGIES) {
        if (Object.prototype.hasOwnProperty.call(patch.strategies, def.code)) {
          nextStrategies[def.code] = Boolean(patch.strategies[def.code]);
        }
      }
    }
    let nextTgEnabled =
      patch.tgCopierEnabled !== undefined
        ? Boolean(patch.tgCopierEnabled)
        : nextStrategies.TG_SIGNAL_COPIER;
    if (patch.pauseEa !== undefined && patch.syncCopier === true) {
      nextTgEnabled = !Boolean(patch.pauseEa);
    }
    nextStrategies.TG_SIGNAL_COPIER = nextTgEnabled;

    const nextPureEaEnabled =
      patch.pureEaEnabled !== undefined
        ? Boolean(patch.pureEaEnabled)
        : patch.strategies && Object.prototype.hasOwnProperty.call(patch.strategies, "PURE_EA")
          ? Boolean(patch.strategies.PURE_EA)
          : cur.pureEaEnabled;

    const nextMode = patch.modeProfile ? String(patch.modeProfile).toUpperCase() : cur.modeProfile || "DUAL";
    const lotFixed = patch.lotFixed !== undefined ? patch.lotFixed : undefined;

    const next = normalizeRuntimeConfig(
      {
        modeProfile: nextMode,
        pauseEa: patch.pauseEa !== undefined ? Boolean(patch.pauseEa) : cur.pauseEa,
        tgCopierEnabled: nextTgEnabled,
        pureEaEnabled: nextPureEaEnabled,
        weekendOnly: patch.weekendOnly !== undefined ? Boolean(patch.weekendOnly) : cur.weekendOnly,
        lotFixed,
        lotTurbo: lotFixed !== undefined ? lotFixed : (patch.lotTurbo !== undefined ? patch.lotTurbo : cur.lotTurbo),
        lotBoost: lotFixed !== undefined ? lotFixed : (patch.lotBoost !== undefined ? patch.lotBoost : cur.lotBoost),
        lotNormal: lotFixed !== undefined ? lotFixed : (patch.lotNormal !== undefined ? patch.lotNormal : cur.lotNormal),
        lotPureEa: patch.lotPureEa !== undefined ? patch.lotPureEa : cur.lotPureEa,
        minSlPips: patch.minSlPips !== undefined ? patch.minSlPips : cur.minSlPips,
        maxSlPips: patch.maxSlPips !== undefined ? patch.maxSlPips : cur.maxSlPips,
        tp1R: patch.tp1R !== undefined ? patch.tp1R : cur.tp1R,
        tp2R: patch.tp2R !== undefined ? patch.tp2R : cur.tp2R,
        updatedAtUtc: Math.floor(Date.now() / 1000),
        strategies: nextStrategies,
      },
      profile,
    );

    await fs.mkdir(this.mt5FilesDir, { recursive: true });
    const cfgPath = path.join(this.mt5FilesDir, pairFileName(profile, "runtime_config.txt"));
    const tmpPath = `${cfgPath}.tmp`;
    await fs.writeFile(tmpPath, serializeRuntimeConfigTxt(next, profile), "utf8");
    await fs.rename(tmpPath, cfgPath);

    // Sync TG_SIGNAL_COPIER toggle with telegram-bot-state.json (primary XAUUSD pair only)
    if (
      profile.id === "xau" &&
      (patch.tgCopierEnabled !== undefined ||
        (patch.pauseEa !== undefined && patch.syncCopier === true) ||
        (patch.strategies && Object.prototype.hasOwnProperty.call(patch.strategies, "TG_SIGNAL_COPIER")))
    ) {
      const tgStatePath = path.join(__dirname, "..", "data", "telegram-bot-state.json");
      try {
        const rawSt = await fs.readFile(tgStatePath, "utf8");
        const st = JSON.parse(rawSt);
        st.copierPaused = !next.tgCopierEnabled;
        await fs.writeFile(tgStatePath, JSON.stringify(st, null, 2), "utf8");
      } catch { /* ignore if state file missing */ }
    }
    return next;
  }

  async getAdaptiveProfile({ pair = "xau" } = {}) {
    const pairProf = resolvePairProfile(pair);
    return {
      version: "2.0",
      pair: pairProf.id,
      pairLabel: pairProf.label,
      symbol: pairProf.symbol,
      enabled: false,
      totalSamples: 0,
      activeAdjustmentsCount: 0,
      rules: [],
      mlFeedback: null,
      updatedAtUtc: Math.floor(Date.now() / 1000),
    };
  }

  async updateAdaptiveProfile({ pair = "xau" } = {}) {
    return this.getAdaptiveProfile({ pair });
  }

  async getOverview({ period = "all", tz = "WIB", from = "", to = "", pair = "xau" } = {}) {
    const profile = resolvePairProfile(pair);
    const cleanPeriod = normalizePeriod(period, from, to);
    const cleanTz = VALID_TIMEZONES.has(tz) ? tz : "WIB";
    const [snap, xauHb] = await Promise.all([
      this.readCoreSnapshot(profile.id),
      readJsonSafe(path.join(this.mt5FilesDir, "qs6_heartbeat.json")),
    ]);
    const nowUtc = Math.floor(Date.now() / 1000);
    const wibDay = new Date((nowUtc + 25200) * 1000).getUTCDay(); // 0=Sun..6=Sat in WIB
    const isWeekendWib = wibDay === 0 || wibDay === 6;

    const tele = snap.telemetry;
    const runtimeConfig = await this.readRuntimeConfig(tele, profile.id);
    const hb = snap.heartbeat;
    const mkt = snap.marketState;
    const acct = tele?.account || {};
    const bot = tele?.bot || {};
    const pair0 = Array.isArray(tele?.pairs) && tele.pairs.length > 0 ? tele.pairs[0] : {};

    const updatedAtUtc = toNum(tele?.updatedAtUtc || hb?.utc || mkt?.updatedAtUtc, 0);
    const heartbeatAgeSec = updatedAtUtc > 0 ? Math.max(0, nowUtc - updatedAtUtc) : null;
    const eaOnline = heartbeatAgeSec !== null && heartbeatAgeSec <= 60;
    const mlOnline = Boolean(snap.mlHealth && snap.mlHealth.status === "OK");
    const tgMlUpdatedUtc = toNum(snap.tgMlReport?.updatedAtUtc, 0);
    const tgMlAgeSec = tgMlUpdatedUtc > 0 ? Math.max(0, nowUtc - tgMlUpdatedUtc) : null;
    const tgMlFresh = Boolean(snap.tgMlReport && tgMlAgeSec !== null && tgMlAgeSec <= 3600);
    const mlStatusLabel =
      profile.id !== "xau"
        ? "ADAPTIVE"
        : mlOnline
          ? "ONLINE"
          : tgMlFresh
            ? (snap.tgMlReport.assistantActive ? "ASSIST" : "SHADOW")
            : "PURE_EA";

    const analytics = computeV6Analytics({
      trades: snap.trades,
      signals: snap.signals,
      account: {
        balance: acct.balance ?? hb?.balance ?? 0,
        equity: acct.equity ?? hb?.equity ?? 0,
        floatingPL: acct.floatingPL ?? 0,
      },
      period: cleanPeriod,
      tz: cleanTz,
      serverOffsetSec: tele?.serverOffsetSec ?? 7200,
      nowUtc,
      runtimeConfig,
      from,
      to,
    });

    const latestSignal = snap.signals.length > 0 ? snap.signals[snap.signals.length - 1] : null;
    const latestTrade = snap.trades.length > 0 ? snap.trades[snap.trades.length - 1] : null;
    const openStateByTicket = new Map(snap.openState.map((m) => [String(m.ticket), m]));
    const sigByTicket = new Map(
      snap.signals.filter((s) => s.ticket).map((s) => [String(s.ticket), s]),
    );
    const rawOpenPositions = Array.isArray(tele?.openPositions) ? tele.openPositions : [];
    const openPositions = rawOpenPositions.map((p) => {
      const tkt = String(p.ticket || "");
      const meta = openStateByTicket.get(tkt);
      const sig = sigByTicket.get(tkt);
      const cmt = String(p.comment || "");
      const cmtLayerMatch = cmt.match(/QS6_(?:TG)?L(\d+)/i);
      const parsedCmtLayer = cmtLayerMatch ? Number(cmtLayerMatch[1]) : 1;
      const layerIndex = toNum(p.layerIndex ?? meta?.layerIndex, parsedCmtLayer);
      const gearMode = p.gearMode || meta?.gearMode || sig?.gearMode || bot.paceMode || "COPIER";
      const playbook = p.playbook || meta?.playbook || sig?.playbook || "TG_SIGNAL_COPIER";
      const strategy = mapPlaybookToStrategy(playbook, cmt);
      const mlProb = toNum(p.mlProb ?? meta?.mlProb ?? sig?.mlProb, 0);
      const mlThreshold = toNum(p.mlThreshold ?? meta?.mlThreshold ?? sig?.mlThreshold, 0.35);
      const entryTrigger = p.entryTrigger || meta?.entryTrigger || sig?.triggerCode || cmt;
      const layerRole =
        layerIndex >= 4
          ? "L4 · Zone Akhir"
          : layerIndex === 3
            ? "L3 · Zone Tengah"
            : layerIndex === 2
              ? "L2 · Zone Awal"
              : "L1 · Quick TP1";
      const fallbackReason = `${humanizeTriggerCode(entryTrigger, strategy, p.direction)} · ${layerRole}`;
      const entryReason = p.entryReason || meta?.entryReason || sig?.reasonDetail || fallbackReason;
      return {
        ...p,
        layerIndex,
        layerRole,
        gearMode,
        playbook,
        strategy,
        mlProb: mlProb > 0 ? round(mlProb, 4) : null,
        mlThreshold: round(mlThreshold, 4),
        entryTrigger,
        entryReason,
      };
    });
    const openExposureLots = round(
      openPositions.reduce((acc, p) => acc + toNum(p.volume, 0), 0),
      2,
    );
    const pendingOrders = Array.isArray(tele?.pendingOrders) ? tele.pendingOrders : [];

    const atrRatio = toNum(mkt?.atrRatio ?? pair0?.atrRatio, 1.0);
    const volatilityState = atrRatio >= 1.5 ? "HIGH" : atrRatio <= 0.7 ? "LOW" : "NORMAL";
    const sessionCode = mkt?.session || String(bot.sessionMsg || "").split(" ")[0] || "UNKNOWN";
    const regimeCode = mkt?.regime || pair0?.snrLabel || "UNKNOWN";
    const guardMsg = bot.globalGuardMsg || hb?.last_status || "UNKNOWN";
    const decisionExplain = buildDecisionExplain({
      tele,
      mkt,
      bot,
      pair0,
      eaOnline,
      mlOnline,
      sessionCode,
      regimeCode,
      guardMsg,
      openPositions,
      latestSignal,
    });
    const recentDecisions = snap.signals.slice(-8).reverse();

    const balanceVal = toNum(acct.balance ?? hb?.balance, 0);
    const isCent = Boolean(acct.isCent);
    const entryLayers = Math.max(1, Math.trunc(toNum(bot.entryLayers, 1)));
    const lotPerLayer = toNum(bot.lotPerLayer, 0);
    const isFixedLotMode = /Fixed/i.test(String(bot.paceBanner || "")) || lotPerLayer > 0;
    const bannerMatch = String(bot.paceBanner || "").match(/Risk\s+([0-9.]+)%/i);
    const riskPerTradePct = bannerMatch
      ? round(toNum(bannerMatch[1], 0.6), 2)
      : (isFixedLotMode && balanceVal > 0 && lotPerLayer > 0
          ? round(((entryLayers * lotPerLayer * 10 * 65) / balanceVal) * 100, 2)
          : 0.6);
    const isDemoUsdPreset = !isCent && riskPerTradePct >= 3.0;
    const minLotRejectorWarning =
      String(guardMsg).includes("MIN_LOT") ||
      (!isFixedLotMode && !isCent && riskPerTradePct <= 1.5 && balanceVal < 300) ||
      (!isFixedLotMode && isCent && balanceVal < 5000);

    const equityVal = toNum(acct.equity ?? hb?.equity, 0);
    const floatingNow = round(toNum(acct.floatingPL, 0), 2);
    const hasCashflowAll = acct.netCashflowAll !== undefined && acct.netCashflowAll !== null;
    const netCashflowAll = toNum(acct.netCashflowAll, 0);
    const netCashflowToday = toNum(acct.netCashflowToday, 0);
    const hasDayStartEq = Boolean(
      snap.riskState &&
      snap.riskState.curSrvDay === Math.floor((nowUtc + 25200) / 86400) &&
      snap.riskState.dayStartEq > 0,
    );

    // Account-level trading PnL excluding deposits/withdrawals (netCashflowAll / netCashflowToday from MT5 DEAL_TYPE_BALANCE)
    const acctTodayPL =
      hasCashflowAll && hasDayStartEq && equityVal > 0
        ? round(equityVal - snap.riskState.dayStartEq - netCashflowToday, 2)
        : null;
    const acctAllTimePL =
      hasCashflowAll && netCashflowAll > 0 && equityVal > 0
        ? round(equityVal - netCashflowAll, 2)
        : null;

    const liveTodayPL =
      acctTodayPL !== null
        ? acctTodayPL
        : analytics.performance.todayEntries > 0
          ? analytics.performance.todayPL
          : tele && bot.totalPLToday !== undefined && bot.totalPLToday !== null
            ? round(toNum(bot.totalPLToday, analytics.performance.todayPL), 2)
            : analytics.performance.todayPL;

    const resolvedNetProfit =
      cleanPeriod === "all" && acctAllTimePL !== null
        ? acctAllTimePL
        : cleanPeriod === "today" && acctTodayPL !== null
          ? acctTodayPL
          : cleanPeriod === "today"
            ? liveTodayPL
            : cleanPeriod === "all"
              ? round(analytics.performance.netProfit + floatingNow, 2)
              : analytics.performance.netProfit;

    const dailyLossLimit = round(toNum(bot.dailyMaxLoss, balanceVal * 0.03), 2);
    const dailyLossUsed = liveTodayPL < 0 ? round(Math.abs(liveTodayPL), 2) : 0;
    const dailyLossPct = dailyLossLimit > 0 ? round((dailyLossUsed / dailyLossLimit) * 100, 1) : 0;

    let consecLosses = 0;
    for (let i = snap.trades.length - 1; i >= 0; i -= 1) {
      if (snap.trades[i].netPL < 0) consecLosses += 1;
      else break;
    }

    const activeTeleAvailable = Boolean(tele || hb);

    const availablePairs = [
      {
        id: "xau",
        label: PAIR_PROFILES.xau.label,
        symbol: PAIR_PROFILES.xau.symbol,
        schedule: PAIR_PROFILES.xau.schedule,
        scheduleLabel: PAIR_PROFILES.xau.scheduleLabel,
        weekendOnly: false,
        pipSize: PAIR_PROFILES.xau.pipSize,
        online: Boolean(xauHb?.utc && nowUtc - toNum(xauHb.utc, 0) <= 60),
        activeNow: !isWeekendWib,
      },
    ];

    return {
      meta: {
        version: tele?.eaVersion || hb?.version || "6.1.0-PURE-EA",
        eaName: tele?.eaName || "QuantStackV6",
        pair: profile.id,
        pairProfile: {
          id: profile.id,
          label: profile.label,
          symbol: profile.symbol,
          schedule: profile.schedule,
          scheduleLabel: profile.scheduleLabel,
          weekendOnly: Boolean(runtimeConfig.weekendOnly),
          pipSize: profile.pipSize,
          isWeekendWib,
        },
        availablePairs,
        magicNumber: tele?.magicNumber || profile.magicNumber,
        symbol: mkt?.symbol || pair0?.symbol || hb?.symbol || profile.symbol,
        account: {
          login: acct.login || null,
          server: acct.server || "",
          currency: acct.currency || (isCent ? "USC" : "USD"),
          isCent,
          leverage: acct.leverage || null,
          tradeAllowed: Boolean(acct.tradeAllowed),
          algoAllowed: Boolean(acct.algoAllowed),
        },
        updatedAtUtc,
        serverTime: tele?.serverTime || mkt?.serverTime || "",
        serverOffsetSec: tele?.serverOffsetSec ?? 7200,
        heartbeatAgeSec,
        online: eaOnline,
        eaStatus: eaOnline ? "ONLINE" : "OFFLINE",
        mlStatus: mlStatusLabel,
        marketStatus: mkt && eaOnline ? "LIVE" : "STALE",
        session: sessionCode,
        sessionLabel: sessionDisplayLabel(sessionCode),
        regime: regimeCode,
        tz: cleanTz,
      },
      performance: {
        dataStatus: activeTeleAvailable ? "LIVE DATA" : "DATA UNAVAILABLE",
        ...analytics.performance,
        netProfit: resolvedNetProfit,
        todayPL: liveTodayPL,
      },
      market: {
        dataStatus: mkt ? "LIVE DATA" : tele ? "LIVE DATA" : "DATA UNAVAILABLE",
        symbol: mkt?.symbol || pair0?.symbol || profile.symbol,
        digits: mkt?.digits || 2,
        bid: mkt?.bid ?? null,
        ask: mkt?.ask ?? null,
        spreadPoints: mkt?.spreadPoints ?? null,
        spreadPips: round(toNum(mkt?.spreadPips ?? pair0?.spreadPips, 0), 2),
        atrM15Pips: round(toNum(mkt?.atrM15Pips ?? pair0?.atrPips, 0), 1),
        atrRatio: round(atrRatio, 3),
        volatilityState,
        rsi: round(toNum(mkt?.rsi ?? pair0?.rsi, 50), 2),
        adx: round(toNum(mkt?.adx ?? pair0?.adx, 0), 2),
        h1Slope: round(toNum(mkt?.h1Slope ?? pair0?.h1EmaSlopeAtr, 0), 3),
        trend: mkt?.trend || pair0?.htfTrend || "NEUTRAL",
        regime: regimeCode,
        session: sessionCode,
        updatedAtUtc: mkt?.updatedAtUtc || updatedAtUtc,
      },
      eaIntelligence: {
        dataStatus: activeTeleAvailable ? "LIVE DATA" : "DATA UNAVAILABLE",
        running: eaOnline,
        eaName: tele?.eaName || "QuantStackV6",
        eaVersion: tele?.eaVersion || "6.0.0",
        currentStrategy: latestSignal?.strategy || (openPositions[0] ? mapPlaybookToStrategy(openPositions[0].playbook, openPositions[0].comment) : "Dual System (TG Copier + Pure EA XAU)"),
        marketRegime: regimeCode,
        openPositionsCount: openPositions.length,
        pendingOrdersCount: pendingOrders.length,
        pendingOrders,
        signalStatus: guardMsg,
        decisionExplain,
        recentDecisions,
        lastExecutedTrade: latestTrade,
        lastSignalTimestamp: latestSignal ? latestSignal.decisionUtc : null,
        lastSignal: latestSignal,
        executionLatencyMs: snap.mlHealth ? round(toNum(snap.mlHealth.avg_latency_ms, 0), 2) : null,
        dailyTradeCount: filterTradesByPeriod(snap.trades, "today", nowUtc).length,
        openPositions,
        openStateMeta: snap.openState,
        strategyActivity: analytics.strategyRows,
      },
      strategyPerformance: {
        dataStatus: snap.trades.length > 0 || activeTeleAvailable ? "LIVE DATA" : "DATA UNAVAILABLE",
        rows: analytics.strategyRows,
      },
      runtimeConfig,
      sessionAnalytics: {
        dataStatus: snap.trades.length > 0 || activeTeleAvailable ? "LIVE DATA" : "DATA UNAVAILABLE",
        tz: cleanTz,
        sessions: analytics.sessions,
        hourlyHeatmap: analytics.hourlyHeatmap,
      },
      dailyStats: analytics.dailyStats,
      risk: {
        dataStatus: activeTeleAvailable ? "LIVE DATA" : "DATA UNAVAILABLE",
        paceMode: bot.paceMode || "COPIER",
        paceBanner: bot.paceBanner || "",
        dailyMinTarget: round(toNum(bot.dailyMinTarget, 250), 2),
        dailyMidTarget: round(toNum(bot.dailyMidTarget, 400), 2),
        dailyMaxTarget: round(toNum(bot.dailyMaxTarget, 800), 2),
        todayTargetProgress: liveTodayPL,
        profitTargetReached: Boolean(bot.profitTargetReached),
        dailyLossUsed,
        dailyLossLimit,
        dailyLossPct: Math.min(100, dailyLossPct),
        weeklyDrawdownPct: analytics.performance.currentDrawdownPct,
        weeklyDrawdownLimitPct: isFixedLotMode ? 25.0 : (isDemoUsdPreset ? 35.0 : 6.0),
        openExposureLots,
        maxOpenExposureLots: isFixedLotMode && lotPerLayer > 0 ? round(entryLayers * lotPerLayer * 2, 2) : 0.1,
        consecutiveLosses: consecLosses,
        maxConsecutiveLosses: isFixedLotMode ? 4 : 3,
        riskPerTradePct,
        equityProtectionActive: Boolean(bot.lossLimitReached),
        minLotRejectorWarning,
        minLotRejectorDetail: minLotRejectorWarning
          ? `Saldo ${balanceVal.toFixed(2)} ${acct.currency || "USD"} berada di bawah kebutuhan minimum risiko ${riskPerTradePct.toFixed(2)}% pada lot 0.01; Hard Min-Lot Rejector menahan entry berisiko tinggi.`
          : null,
        circuitBreakerEnabled: Boolean(bot.circuitBreakerEnabled ?? true),
        guardMessage: guardMsg,
      },
    };
  }

  async getCandles({ tf = "M15", limit = 200, pair = "xau" } = {}) {
    const profile = resolvePairProfile(pair);
    const cleanTf = String(tf || "M15").toUpperCase();
    if (!VALID_TIMEFRAMES.has(cleanTf)) {
      const err = new Error("Timeframe tidak valid. Gunakan M1, M5, M15, M30, H1, atau H4.");
      err.status = 400;
      err.statusCode = 400;
      throw err;
    }
    const cleanLimit = Math.max(10, Math.min(300, Math.trunc(toNum(limit, 200))));
    const filePath = path.join(this.mt5FilesDir, pairFileName(profile, `ohlcv_${cleanTf}.json`));
    const [rawJson, tele, journalText, signalText] = await Promise.all([
      readJsonSafe(filePath),
      readJsonSafe(path.join(this.mt5FilesDir, profile.telemetryFile)),
      readTextSafe(path.join(this.mt5FilesDir, pairFileName(profile, "trade_journal.csv"))),
      readTextSafe(path.join(this.mt5FilesDir, pairFileName(profile, "signal_audit.csv"))),
    ]);

    if (!rawJson || !Array.isArray(rawJson.candles) || rawJson.candles.length === 0) {
      return {
        dataStatus: "DATA UNAVAILABLE",
        tf: cleanTf,
        symbol: rawJson?.symbol || profile.symbol,
        digits: rawJson?.digits || 2,
        updatedAtUtc: rawJson?.updatedAtUtc || null,
        candles: [],
        ema20: [],
        ema50: [],
        ema200: [],
        rsi14: [],
        openPositionLines: [],
        tradeMarkers: [],
      };
    }

    // Deduplicate & enforce strict ascending timestamps for TradingView Lightweight Charts
    const byTime = new Map();
    for (const row of rawJson.candles) {
      if (!Array.isArray(row) || row.length < 5) continue;
      const t = Math.trunc(toNum(row[0], 0));
      if (!t) continue;
      byTime.set(t, {
        time: t,
        open: toNum(row[1], 0),
        high: toNum(row[2], 0),
        low: toNum(row[3], 0),
        close: toNum(row[4], 0),
        volume: Math.trunc(toNum(row[5], 0)),
      });
    }
    const sorted = Array.from(byTime.values()).sort((a, b) => a.time - b.time);

    const ema20All = computeEmaSeries(sorted, 20);
    const ema50All = computeEmaSeries(sorted, 50);
    const ema200All = computeEmaSeries(sorted, 200);
    const rsi14All = computeRsiSeries(sorted, 14);

    const candles = sorted.slice(-cleanLimit);
    const minTime = candles.length > 0 ? candles[0].time : 0;

    const ema20 = ema20All.filter((p) => p.time >= minTime);
    const ema50 = ema50All.filter((p) => p.time >= minTime);
    const ema200 = ema200All.filter((p) => p.time >= minTime);
    const rsi14 = rsi14All.filter((p) => p.time >= minTime);

    const openPositionLines = (Array.isArray(tele?.openPositions) ? tele.openPositions : []).map((p) => ({
      ticket: p.ticket,
      direction: p.direction,
      openPrice: p.openPrice,
      sl: p.sl,
      tp: p.tp,
      slProtected: Boolean(p.slProtected),
      profit: p.profit,
    }));

    const signals = parseV6SignalAuditCsv(signalText);
    const trades = parseV6JournalCsv(journalText, signals, null, profile.pipSize || 0.1);
    const tradeMarkers = trades
      .filter((t) => t.closeUtc >= minTime)
      .slice(-40)
      .map((t) => ({
        time: t.closeUtc,
        position: t.direction === "SELL" ? "aboveBar" : "belowBar",
        direction: t.direction,
        netPL: t.netPL,
        pips: t.pips,
        rMultiple: t.rMultiple,
        strategy: t.strategy,
      }));

    return {
      dataStatus: "LIVE DATA",
      tf: cleanTf,
      symbol: rawJson.symbol || "XAUUSD",
      digits: rawJson.digits || 2,
      updatedAtUtc: rawJson.updatedAtUtc || null,
      candles,
      ema20,
      ema50,
      ema200,
      rsi14,
      openPositionLines,
      tradeMarkers,
    };
  }

  async getMlStatus(pair = "xau") {
    const pairProf = resolvePairProfile(pair);
    const nowUtc = Math.floor(Date.now() / 1000);
    if (pairProf.id !== "xau") {
      const adaptiveEa = await this.getAdaptiveProfile({ pair: pairProf.id });
      return {
        pair: pairProf.id,
        mode: "PURE_EA_ADAPTIVE",
        shadowAssistant: null,
        adaptiveEa,
        modelInfo: {
          dataStatus: "LIVE DATA",
          activeModel: `v6.1_${pairProf.id}_adaptive_ea`,
          modelVersion: "6.1.0-ADAPTIVE",
          modelType: "Adaptive Pure EA Learner (Isolated per Pair)",
          featureSchemaHash: `${pairProf.id}-pure-ea-isolated`,
          trainingTimestamp: adaptiveEa?.updatedAtUtc || nowUtc,
          lastInferenceUtc: adaptiveEa?.updatedAtUtc || nowUtc,
          status: adaptiveEa?.enabled ? "ACTIVE" : "OFF",
          onnxParityMaxDiff: null,
        },
        prediction: {
          dataStatus: "LIVE DATA",
          currentProbability: null,
          threshold: 0.55,
          signalClassification: adaptiveEa?.enabled ? "ADAPTIVE_EA" : "PURE_EA",
          lastReason: `Mode ${pairProf.label} terisolasi penuh (tanpa ML Telegram XAU). Adaptive Learner belajar khusus dari histori ${pairProf.label}.`,
          confidence: null,
          avgLatencyMs: 0,
          p95LatencyMs: 0,
          requestsServed: adaptiveEa?.totalSamples || 0,
          errorsCount: 0,
        },
        lifecycle: {
          dataStatus: "LIVE DATA",
          championModel: `Adaptive Pure EA (${pairProf.label})`,
          challengerModel: null,
          challengerStatus: "Isolated Weekend Engine",
          driftStatus: "OK",
          modelHealth: "HEALTHY",
          uptimeSec: 0,
          failSafePolicy: "PURE_EA_ISOLATED",
        },
      };
    }

    const [mlHealth, mlReport, tgMlReport, tgLearnerTimer, manifest, mkt, signalText, adaptiveEa] = await Promise.all([
      this.fetchMlHealth(),
      readJsonSafe(path.join(this.mt5FilesDir, "MP_SFN_MLReport.json")),
      readJsonSafe(path.join(this.mt5FilesDir, "qs6_tg_ml_report.json")),
      this.checkSystemdUnit("quant-v6-tg-learner.timer"),
      readJsonSafe(path.join(this.quantV6Dir, "models/current/training_manifest.json")),
      readJsonSafe(path.join(this.mt5FilesDir, "qs6_market_state.json")),
      readTextSafe(path.join(this.mt5FilesDir, "qs6_signal_audit.csv")),
      this.getAdaptiveProfile({ pair: "xau" }),
    ]);

    const signals = parseV6SignalAuditCsv(signalText);
    const lastSignal = signals.length > 0 ? signals[signals.length - 1] : null;
    const oos = manifest?.oos_metrics || {};
    const liveOk = Boolean(mlHealth && mlHealth.status === "OK");

    const tgUpdatedUtc = toNum(tgMlReport?.updatedAtUtc, 0);
    const tgAgeSec = tgUpdatedUtc > 0 ? Math.max(0, nowUtc - tgUpdatedUtc) : null;
    const tgFresh = Boolean(tgMlReport && tgAgeSec !== null && tgAgeSec <= 3600);
    const tgTimerActive = tgLearnerTimer === "active";
    const useShadowMode = !liveOk && Boolean(tgMlReport || tgTimerActive);
    const shadowOnline = Boolean(tgFresh || tgTimerActive);

    const shadowAssistant = tgMlReport
      ? {
          enabled: true,
          online: shadowOnline,
          fresh: tgFresh,
          ageSec: tgAgeSec,
          timerStatus: tgLearnerTimer,
          updatedAtUtc: tgUpdatedUtc || null,
          mode: tgMlReport.mode || "SHADOW_COLLECTING",
          assistantActive: Boolean(tgMlReport.assistantActive),
          capturedSnapshots: Math.trunc(toNum(tgMlReport.capturedSnapshots, 0)),
          labeledGroups: Math.trunc(toNum(tgMlReport.labeledGroups, 0)),
          minSamplesRequired: Math.trunc(toNum(tgMlReport.minSamplesRequired, 30)),
          progressPct: round(toNum(tgMlReport.progressPct, 0), 1),
          cvAuc: typeof tgMlReport.cvAuc === "number" ? round(tgMlReport.cvAuc, 4) : null,
          minCvAucRequired: round(toNum(tgMlReport.minCvAucRequired, 0.56), 2),
          historicalTgStats: tgMlReport.historicalTgStats || null,
          eaBlindspots: Array.isArray(tgMlReport.eaBlindspots) ? tgMlReport.eaBlindspots : [],
          winningFeatureInsights: Array.isArray(tgMlReport.winningFeatureInsights)
            ? tgMlReport.winningFeatureInsights
            : [],
          topModelWeights: Array.isArray(tgMlReport.topModelWeights) ? tgMlReport.topModelWeights : [],
          liveAdvisory: tgMlReport.liveAdvisory || null,
        }
      : null;

    if (useShadowMode && shadowAssistant) {
      const adv = shadowAssistant.liveAdvisory;
      const advProb = adv ? toNum(adv.confidence, null) : null;
      const remaining = Math.max(0, shadowAssistant.minSamplesRequired - shadowAssistant.labeledGroups);
      const shadowStatus = !shadowOnline
        ? "OFFLINE"
        : shadowAssistant.assistantActive
          ? "ACTIVE"
          : shadowAssistant.mode === "SHADOW_LOW_EDGE"
            ? "SHADOW_LOW_EDGE"
            : "SHADOW";

      let shadowReason = "";
      if (!shadowOnline) {
        shadowReason = "Shadow ML Learner sedang offline atau laporan kedaluwarsa (> 60 menit).";
      } else if (shadowAssistant.mode === "SHADOW_COLLECTING") {
        shadowReason = `Shadow Mode aktif (non-blocking): mengumpulkan ${remaining} grup sinyal Telegram berlabel lagi (${shadowAssistant.labeledGroups}/${shadowAssistant.minSamplesRequired}) sebelum melatih model & validasi 5-Fold CV AUC >= ${shadowAssistant.minCvAucRequired}. Eksekusi Pure EA tetap berjalan normal.`;
      } else if (shadowAssistant.mode === "SHADOW_LOW_EDGE") {
        shadowReason = `Shadow Mode aktif (non-blocking): dataset cukup (${shadowAssistant.labeledGroups} grup), namun CV AUC ${shadowAssistant.cvAuc ?? "-"} masih di bawah syarat minimum ${shadowAssistant.minCvAucRequired}. Model tetap observasi & tidak memblokir EA.`;
      } else if (adv) {
        shadowReason = `ML Asisten siap (CV AUC ${shadowAssistant.cvAuc ?? "-"}): arah potensial ${adv.potentialDir} (BUY ${(toNum(adv.buyProb, 0) * 100).toFixed(1)}% · SELL ${(toNum(adv.sellProb, 0) * 100).toFixed(1)}%).`;
      } else {
        shadowReason = `ML Asisten tervalidasi (CV AUC ${shadowAssistant.cvAuc ?? "-"}) dan menunggu bar M5 terbaru untuk skoring advisory non-blocking.`;
      }

      return {
        mode: "SHADOW_ASSISTANT",
        shadowAssistant,
        adaptiveEa,
        modelInfo: {
          dataStatus: shadowOnline ? "LIVE DATA" : "DATA UNAVAILABLE",
          activeModel: "v6.1_shadow_tg_assistant",
          modelVersion: "6.1.0-SHADOW",
          modelType: "L2 Logistic Regression (Pure Python · Timer 15m)",
          featureSchemaHash: "28-features-tg-blindspot",
          trainingTimestamp: shadowAssistant.updatedAtUtc,
          lastInferenceUtc: adv?.utc || shadowAssistant.updatedAtUtc || null,
          status: shadowStatus,
          onnxParityMaxDiff: null,
        },
        prediction: {
          dataStatus: shadowOnline ? "LIVE DATA" : "DATA UNAVAILABLE",
          currentProbability: advProb !== null ? round(advProb, 4) : null,
          threshold: 0.62,
          signalClassification: adv ? adv.potentialDir : shadowAssistant.mode,
          lastReason: shadowReason,
          confidence: advProb !== null ? round(advProb, 4) : null,
          avgLatencyMs: 0,
          p95LatencyMs: 0,
          requestsServed: shadowAssistant.capturedSnapshots,
          errorsCount: 0,
        },
        oosPerformance: {
          dataStatus: shadowAssistant.cvAuc !== null ? "LIVE DATA" : "HISTORICAL DATA",
          disclaimer:
            "Shadow ML Asisten belajar dari profil 28 fitur sinyal Telegram & EA Blindspot dengan validasi 5-fold CV AUC; berjalan non-blocking terhadap Pure EA.",
          validationMethod: "5_FOLD_CV_AUC_SHADOW",
          folds: 5,
          oosSamples: shadowAssistant.labeledGroups,
          precision: oos.precision ?? null,
          recall: oos.recall ?? null,
          f1: oos.f1 ?? null,
          prAuc: oos.pr_auc ?? null,
          rocAuc: shadowAssistant.cvAuc,
          brierScore: oos.brier ?? null,
          brierSkill: oos.brier_skill ?? null,
          ece: oos.ece ?? null,
          calibrationStatus:
            shadowAssistant.cvAuc === null
              ? "COLLECTING_DATA"
              : shadowAssistant.cvAuc >= shadowAssistant.minCvAucRequired
                ? "VALIDATED_EDGE"
                : "LOW_EDGE_SHADOW",
        },
        lifecycle: {
          dataStatus: shadowOnline ? "LIVE DATA" : "DATA UNAVAILABLE",
          championModel: "Shadow TG Assistant v6.1",
          challengerModel: "Pure EA v6.1 (Active)",
          challengerStatus: "Non-Blocking Shadow Mode",
          driftStatus: shadowAssistant.assistantActive
            ? "OK"
            : shadowAssistant.mode === "SHADOW_LOW_EDGE"
              ? "LOW_EDGE"
              : "COLLECTING",
          modelHealth: !shadowOnline
            ? "OFFLINE"
            : shadowAssistant.assistantActive
              ? "HEALTHY"
              : "SHADOW",
          uptimeSec: shadowAssistant.ageSec ?? 0,
          failSafePolicy: "NON_BLOCKING_SHADOW",
        },
      };
    }

    const lastInf = mlHealth?.last_inference || mlReport?.monitor?.last_inference || null;
    const prob = lastSignal ? lastSignal.mlProb : lastInf?.cal_prob ?? mkt?.lastMlProb ?? null;
    const threshold = toNum(
      lastSignal?.mlThreshold ?? lastInf?.threshold ?? mlReport?.minWinProb ?? oos.opt_thr,
      0.35,
    );
    const lastReason =
      lastInf?.reason ||
      (lastSignal
        ? lastSignal.humanReason
        : liveOk
          ? `Model aktif dan siap memvalidasi kandidat sinyal berikutnya (ambang probabilitas dasar ${(threshold * 100).toFixed(0)}%).`
          : "ML Sidecar sedang offline.");

    return {
      mode: liveOk ? "LEGACY_SIDECAR" : "OFFLINE",
      shadowAssistant,
      modelInfo: {
        dataStatus: liveOk || mlReport ? "LIVE DATA" : "DATA UNAVAILABLE",
        activeModel: mlHealth?.model_id || manifest?.model_id || mlReport?.modelName || "v6.0.0_l2_logisticregression",
        modelVersion: "6.0.0",
        modelType: manifest?.model_name ? `${manifest.model_name} (ONNXRuntime)` : "L2_LogisticRegression (ONNX)",
        featureSchemaHash: mlHealth?.feature_schema_hash || "fd4e414eac82c439",
        trainingTimestamp: mlReport?.updatedAtUtc || null,
        lastInferenceUtc: lastSignal ? lastSignal.decisionUtc : lastInf?.decision_utc || null,
        status: liveOk ? "ACTIVE" : "OFFLINE",
        onnxParityMaxDiff: manifest?.onnx_parity_max_diff ?? null,
      },
      prediction: {
        dataStatus: liveOk ? "LIVE DATA" : "DATA UNAVAILABLE",
        currentProbability: prob !== null ? round(prob, 4) : null,
        threshold: round(threshold, 2),
        signalClassification: lastSignal ? lastSignal.mlVerdict : lastInf?.verdict || (prob !== null ? (prob >= threshold ? "ALLOW" : "VETO") : "NO_SIGNAL_YET"),
        lastReason,
        confidence: prob !== null ? round(Math.abs(prob - 0.5) * 2, 4) : null,
        avgLatencyMs: round(toNum(mlHealth?.avg_latency_ms ?? mlReport?.monitor?.avg_latency_ms, 0), 3),
        p95LatencyMs: round(toNum(mlHealth?.p95_latency_ms ?? mlReport?.monitor?.p95_latency_ms, 0), 3),
        requestsServed: Math.trunc(toNum(mlHealth?.requests_served ?? mlReport?.monitor?.requests_served, 0)),
        errorsCount: Math.trunc(toNum(mlHealth?.errors_count ?? mlReport?.monitor?.errors_count, 0)),
      },
      oosPerformance: {
        dataStatus: manifest ? "HISTORICAL DATA" : "DATA UNAVAILABLE",
        disclaimer: "Metrik evaluasi out-of-sample klasifikasi/kalibrasi model ML; bukan bukti langsung profitabilitas trading live.",
        validationMethod: mlReport?.training?.validationMethod || "PURGED_WALK_FORWARD_9_FOLDS",
        folds: oos.folds ?? 9,
        oosSamples: oos.oos_n ?? mlReport?.training?.oosSamples ?? null,
        precision: oos.precision ?? null,
        recall: oos.recall ?? null,
        f1: oos.f1 ?? null,
        prAuc: oos.pr_auc ?? null,
        rocAuc: oos.roc_auc ?? null,
        brierScore: oos.brier ?? null,
        brierSkill: oos.brier_skill ?? null,
        ece: oos.ece ?? null,
        calibrationStatus: typeof oos.ece === "number" ? (oos.ece <= 0.05 ? "WELL_CALIBRATED" : "NEEDS_RECALIBRATION") : "UNKNOWN",
      },
      lifecycle: {
        dataStatus: liveOk || mlReport ? "LIVE DATA" : "DATA UNAVAILABLE",
        championModel: mlHealth?.model_id || manifest?.model_id || "v6.0.0_l2_logisticregression",
        challengerModel: null,
        challengerStatus: "No Challenger Registered",
        driftStatus: mlHealth?.drift_status || mlReport?.monitor?.drift_status || "UNKNOWN",
        modelHealth: liveOk ? (mlHealth.drift_status === "OK" ? "HEALTHY" : "DEGRADED") : "OFFLINE",
        uptimeSec: Math.trunc(toNum(mlHealth?.uptime_sec, 0)),
        failSafePolicy: "FAILSAFE_BLOCK_ALL",
      },
      adaptiveEa,
    };
  }

  async getJournal({
    search = "",
    strategy = "",
    session = "",
    result = "",
    from = "",
    to = "",
    page = 1,
    pageSize = 25,
    pair = "xau",
  } = {}) {
    const profile = resolvePairProfile(pair);
    const [journalText, signalText, eventsText, hbMtime] = await Promise.all([
      readTextSafe(path.join(this.mt5FilesDir, pairFileName(profile, "trade_journal.csv"))),
      readTextSafe(path.join(this.mt5FilesDir, pairFileName(profile, "signal_audit.csv"))),
      readTextSafe(path.join(this.mt5FilesDir, pairFileName(profile, "events.jsonl"))),
      statMtimeUtcSafe(path.join(this.mt5FilesDir, pairFileName(profile, "heartbeat.json"))),
    ]);

    const signals = parseV6SignalAuditCsv(signalText);
    const eventLookup = parseV6EventsLookup(eventsText);
    let items = parseV6JournalCsv(journalText, signals, eventLookup, profile.pipSize || 0.1).slice().reverse();

    const q = String(search || "").trim().toLowerCase();
    if (q) {
      items = items.filter(
        (t) =>
          t.positionId.toLowerCase().includes(q) ||
          t.comment.toLowerCase().includes(q) ||
          t.strategy.toLowerCase().includes(q) ||
          String(t.entryReason || "").toLowerCase().includes(q) ||
          String(t.exitReasonLabel || "").toLowerCase().includes(q),
      );
    }
    if (strategy) {
      items = items.filter((t) => t.strategy === strategy);
    }
    if (session) {
      items = items.filter((t) => t.session === session);
    }
    if (result) {
      items = items.filter((t) => t.result === result.toUpperCase());
    }
    if (from) {
      const fromMs = Date.parse(from);
      if (Number.isFinite(fromMs)) {
        const fromSec = Math.floor(fromMs / 1000);
        items = items.filter((t) => t.closeUtc >= fromSec);
      }
    }
    if (to) {
      const toMs = Date.parse(to);
      if (Number.isFinite(toMs)) {
        const toSec = Math.floor(toMs / 1000) + 86399;
        items = items.filter((t) => t.closeUtc <= toSec);
      }
    }

    const total = items.length;
    const cleanSize = Math.max(5, Math.min(100, Math.trunc(toNum(pageSize, 25))));
    const totalPages = Math.max(1, Math.ceil(total / cleanSize));
    const cleanPage = Math.max(1, Math.min(totalPages, Math.trunc(toNum(page, 1))));
    const startIdx = (cleanPage - 1) * cleanSize;

    return {
      dataStatus: journalText !== null || hbMtime !== null ? "LIVE DATA" : "DATA UNAVAILABLE",
      isolationNote: "Menampilkan khusus ledger QUANT-STACK V6.0 (Magic 20260601); arsip legacy V4.54 dipisahkan.",
      total,
      page: cleanPage,
      pageSize: cleanSize,
      totalPages,
      items: items.slice(startIdx, startIdx + cleanSize),
    };
  }

  async checkSystemdUnit(unit) {
    if (!this.run) return "unknown";
    try {
      const res = await this.run("systemctl", ["is-active", unit]);
      const out = String(res?.stdout || res || "").trim();
      return out || "unknown";
    } catch {
      return "inactive";
    }
  }

  async tailMt5ExpertsLogs(limit = 60) {
    const candidateDirs = [
      this.mt5LogsDir,
      path.join(path.dirname(this.mt5LogsDir), "Logs"),
    ];
    for (const dir of candidateDirs) {
      try {
        const entries = await fs.readdir(dir);
        const logFiles = entries.filter((f) => /^\d{8}\.log$/i.test(f)).sort();
        if (logFiles.length === 0) continue;
        const latest = logFiles[logFiles.length - 1];
        const buf = await fs.readFile(path.join(dir, latest));
        const text =
          buf.length >= 2 && ((buf[0] === 0xff && buf[1] === 0xfe) || buf[1] === 0x00)
            ? buf.toString("utf16le")
            : buf.toString("utf8");
        return text
          .replace(/\r/g, "")
          .split("\n")
          .map((l) => l.trim())
          .filter(Boolean)
          .slice(-limit);
      } catch {
        // try next candidate directory
      }
    }
    return [];
  }

  async getSystemHealth() {
    const nowUtc = Math.floor(Date.now() / 1000);
    const [
      mt5Unit,
      mlUnit,
      tgLearnerTimer,
      mlHealth,
      tgMlReport,
      hb,
      teleMtime,
      marketMtime,
      m15Mtime,
      sysMetrics,
      expertLogs,
    ] = await Promise.all([
      this.checkSystemdUnit("mt5-terminal.service"),
      this.checkSystemdUnit("quant-v6-ml.service"),
      this.checkSystemdUnit("quant-v6-tg-learner.timer"),
      this.fetchMlHealth(),
      readJsonSafe(path.join(this.mt5FilesDir, "qs6_tg_ml_report.json")),
      readJsonSafe(path.join(this.mt5FilesDir, "qs6_heartbeat.json")),
      statMtimeUtcSafe(path.join(this.mt5FilesDir, "MP_SFN_LiveTelemetry.json")),
      statMtimeUtcSafe(path.join(this.mt5FilesDir, "qs6_market_state.json")),
      statMtimeUtcSafe(path.join(this.mt5FilesDir, "qs6_ohlcv_M15.json")),
      this.metrics ? this.metrics.get().catch(() => null) : Promise.resolve(null),
      this.tailMt5ExpertsLogs(50),
    ]);

    const hbUtc = toNum(hb?.utc, 0);
    const hbAge = hbUtc > 0 ? Math.max(0, nowUtc - hbUtc) : null;
    const tgMlUpdatedUtc = toNum(tgMlReport?.updatedAtUtc, 0);
    const tgMlFresh = Boolean(tgMlReport && tgMlUpdatedUtc > 0 && nowUtc - tgMlUpdatedUtc <= 3600);
    const totalMem = os.totalmem();
    const freeMem = os.freemem();

    return {
      dataStatus: "LIVE DATA",
      checkedAtUtc: nowUtc,
      services: {
        mt5Terminal: mt5Unit,
        mlSidecar: mlUnit === "active" ? mlUnit : tgLearnerTimer === "active" ? "active (shadow)" : mlUnit,
        eaHeartbeat: hbAge !== null && hbAge <= 60 ? "active" : "stale",
        eaHeartbeatAgeSec: hbAge,
        mlApiHealth: mlHealth?.status || (tgMlFresh ? (tgMlReport.mode || "SHADOW_COLLECTING") : "OFFLINE"),
        marketFeed: marketMtime && nowUtc - marketMtime <= 30 ? "LIVE" : "STALE",
      },
      files: {
        telemetryAgeSec: teleMtime ? Math.max(0, nowUtc - teleMtime) : null,
        marketStateAgeSec: marketMtime ? Math.max(0, nowUtc - marketMtime) : null,
        ohlcvM15AgeSec: m15Mtime ? Math.max(0, nowUtc - m15Mtime) : null,
      },
      host: sysMetrics || {
        cpuLoad1m: round(os.loadavg()[0], 2),
        cpuCores: os.cpus().length,
        memUsedPct: round(((totalMem - freeMem) / totalMem) * 100, 1),
        uptimeSec: Math.floor(os.uptime()),
      },
      logs: expertLogs,
    };
  }
}

const ADAPTIVE_MIN_PLAYBOOK_TRADES = 8;
const ADAPTIVE_MIN_SESSION_TRADES = 10;
const ADAPTIVE_MIN_HOUR_TRADES = 5;
const ADAPTIVE_MIN_REGIME_TRADES = 6;
const ADAPTIVE_RECENCY_HALF_LIFE = 20;
const ADAPTIVE_ML_BLINDSPOT_MIN_CNT = 8;
const ADAPTIVE_ML_BLINDSPOT_MIN_WR = 65.0;

function mapRegimeCodeToGroup(code) {
  const c = Math.trunc(toNum(code, 0));
  if (c === 1 || c === 2) return "TREND";
  if (c === 3) return "RANGE";
  return "";
}

function computeRecencyBucketStats(tradeList, halfLife = ADAPTIVE_RECENCY_HALF_LIFE) {
  if (!Array.isArray(tradeList) || tradeList.length === 0) return null;
  const sorted = [...tradeList].sort((a, b) => toNum(a.closeUtc, 0) - toNum(b.closeUtc, 0));
  const n = sorted.length;
  let sumW = 0;
  let sumWWin = 0;
  let sumWR = 0;
  let sumWPl = 0;
  let wins = 0;
  let sumR = 0;
  let sumPl = 0;
  for (let i = 0; i < n; i++) {
    const t = sorted[i];
    const age = n - 1 - i;
    const w = Math.pow(0.5, age / Math.max(1, halfLife));
    const pl = toNum(t.netPL, 0);
    const r = toNum(t.rMultiple, 0);
    sumW += w;
    if (pl > 0) {
      sumWWin += w;
      wins += 1;
    }
    sumWR += w * r;
    sumWPl += w * pl;
    sumR += r;
    sumPl += pl;
  }
  return {
    trades: n,
    wins,
    winRate: round((wins / n) * 100, 1),
    expR: round(sumR / n, 3),
    netPL: round(sumPl, 2),
    recencyWr: sumW > 0 ? round((sumWWin / sumW) * 100, 1) : 0,
    recencyExpR: sumW > 0 ? round(sumWR / sumW, 3) : 0,
    recencyNetPL: round(sumWPl, 2),
  };
}

function computeAdaptiveEaProfile(
  analytics,
  {
    enabled = true,
    nowUtc = Math.floor(Date.now() / 1000),
    tgMlReport = null,
    tgTrades = [],
    allTrades = [],
    serverOffsetSec = 7200,
  } = {},
) {
  const stratRows = Array.isArray(analytics?.strategyRows)
    ? analytics.strategyRows
    : Array.isArray(analytics?.strategyPerformance)
      ? analytics.strategyPerformance
      : [];
  const sessRows = Array.isArray(analytics?.sessions) ? analytics.sessions : [];
  const hourRows = Array.isArray(analytics?.hourlyHeatmap) ? analytics.hourlyHeatmap : [];
  const totalSamples = Math.trunc(toNum(analytics?.performance?.totalTrades, 0));

  // Build chronological trade buckets for Recency Weighting, Expectancy (R), & Strategy × Regime
  const allClosed = Array.isArray(allTrades) ? allTrades : [];
  const eaTradesByPb = new Map();
  const eaTradesByPbReg = new Map();
  const tradesBySess = new Map();
  const tradesByHour = new Map();
  for (const t of allClosed) {
    const pb = String(t.playbook || "").toUpperCase();
    if (pb && pb !== "TG_SIGNAL_COPIER") {
      if (!eaTradesByPb.has(pb)) eaTradesByPb.set(pb, []);
      eaTradesByPb.get(pb).push(t);
      const rGrp = mapRegimeCodeToGroup(t.regimeCode);
      if (rGrp) {
        const k = `${pb}::${rGrp}`;
        if (!eaTradesByPbReg.has(k)) eaTradesByPbReg.set(k, []);
        eaTradesByPbReg.get(k).push(t);
      }
    }
    if (t.session) {
      if (!tradesBySess.has(t.session)) tradesBySess.set(t.session, []);
      tradesBySess.get(t.session).push(t);
    }
    const h = getTzHour(t.closeUtc, "WIB", serverOffsetSec);
    if (!tradesByHour.has(h)) tradesByHour.set(h, []);
    tradesByHour.get(h).push(t);
  }

  const playbookRules = [];
  for (const s of stratRows) {
    if (!s.code || s.code === "TG_SIGNAL_COPIER") continue;
    const pbRec = computeRecencyBucketStats(eaTradesByPb.get(s.code));
    const trades = pbRec ? pbRec.trades : Math.trunc(toNum(s.totalTrades ?? s.trades, 0));
    const wr = round(toNum(s.winRate, pbRec ? pbRec.winRate : 0), 1);
    const pf = round(toNum(s.profitFactor, 0), 2);
    const netPL = round(toNum(s.netPL, pbRec ? pbRec.netPL : 0), 2);
    const expR = pbRec ? pbRec.expR : round(toNum(s.expectedR, 0), 3);
    const recencyWr = pbRec ? pbRec.recencyWr : wr;
    const recencyExpR = pbRec ? pbRec.recencyExpR : expR;
    const recTag = pbRec ? `RecWR ${recencyWr}%, Exp ${recencyExpR >= 0 ? "+" : ""}${recencyExpR}R` : `WR ${wr}%`;

    let scoreAdj = 0;
    let status = "NEUTRAL";
    let reason = `Netral (${recTag}, ${trades} trade).`;

    if (trades < ADAPTIVE_MIN_PLAYBOOK_TRADES) {
      status = "COLLECTING";
      reason = `Menunggu min ${ADAPTIVE_MIN_PLAYBOOK_TRADES} trade (saat ini ${trades}).`;
    } else if (
      (pbRec && recencyExpR >= 0.30 && recencyWr >= 55 && netPL > 0) ||
      (!pbRec && wr >= 68 && netPL > 0 && pf >= 2.2)
    ) {
      scoreAdj = 6;
      status = "BOOSTED";
      reason = `Expectancy sangat kuat (${recTag}, PF ${pf}x, +${netPL}) → bonus +6 pts.`;
    } else if (
      (pbRec && recencyExpR >= 0.15 && recencyWr >= 50 && netPL > 0) ||
      (!pbRec && wr >= 62 && netPL > 0 && pf >= 1.5)
    ) {
      scoreAdj = 5;
      status = "BOOSTED";
      reason = `Performa kuat (${recTag}, PF ${pf}x, +${netPL}) → bonus +5 pts.`;
    } else if (
      (pbRec && recencyExpR >= 0.05 && recencyWr >= 50 && netPL > 0) ||
      (wr >= 55 && netPL > 0)
    ) {
      scoreAdj = 2;
      status = "BOOSTED";
      reason = `Stabil profit (${recTag}, +${netPL}) → bonus +2 pts.`;
    } else if (
      (pbRec && recencyExpR <= -0.30 && recencyWr <= 38 && netPL < 0) ||
      (wr <= 35 && netPL < 0)
    ) {
      scoreAdj = -4;
      status = "PENALIZED";
      reason = `Expectancy buruk (${recTag}, ${netPL}) → penalti -4 pts agar EA utamakan strategi lain.`;
    } else if (
      (pbRec && recencyExpR <= -0.18 && netPL < 0) ||
      (wr <= 42 && netPL < 0)
    ) {
      scoreAdj = -3;
      status = "PENALIZED";
      reason = `Performa lemah (${recTag}, ${netPL}) → penalti -3 pts agar tidak ulangi kesalahan.`;
    } else if (
      (pbRec && recencyExpR <= -0.08 && netPL < 0) ||
      (wr < 48 && netPL < 0)
    ) {
      scoreAdj = -2;
      status = "PENALIZED";
      reason = `Masih negatif (${recTag}, ${netPL}) → penalti -2 pts.`;
    }

    playbookRules.push({
      code: s.code,
      name: s.strategy || s.name || s.code,
      trades,
      winRate: wr,
      expR,
      recencyWr,
      recencyExpR,
      profitFactor: pf,
      netPL,
      scoreAdj,
      status,
      reason,
    });
  }

  // Upgrade 3: Strategy × Market Regime (TREND vs RANGE) Matrix
  const pbNameByCode = new Map(playbookRules.map((p) => [p.code, p.name]));
  const regimeRules = [];
  for (const [key, list] of eaTradesByPbReg.entries()) {
    const [pbCode, regimeGroup] = key.split("::");
    const st = computeRecencyBucketStats(list);
    if (!st || st.trades < ADAPTIVE_MIN_REGIME_TRADES) continue;
    let scoreAdj = 0;
    let status = "NEUTRAL";
    let reason = `Netral di ${regimeGroup} (RecWR ${st.recencyWr}%, Exp ${st.recencyExpR >= 0 ? "+" : ""}${st.recencyExpR}R, ${st.trades} trade).`;
    if (st.recencyExpR >= 0.20 && st.recencyWr >= 58 && st.netPL > 0) {
      scoreAdj = 3;
      status = "BOOSTED";
      reason = `Cocok di market ${regimeGroup} (RecWR ${st.recencyWr}%, Exp +${st.recencyExpR}R, ${st.trades} trade) → +3 pts.`;
    } else if (st.recencyExpR <= -0.18 && st.recencyWr <= 45 && st.netPL < 0) {
      scoreAdj = -2;
      status = "PENALIZED";
      reason = `Lemah di market ${regimeGroup} (RecWR ${st.recencyWr}%, Exp ${st.recencyExpR}R, ${st.trades} trade) → -2 pts.`;
    }
    regimeRules.push({
      code: pbCode,
      name: pbNameByCode.get(pbCode) || pbCode,
      regimeGroup,
      trades: st.trades,
      winRate: st.winRate,
      recencyWr: st.recencyWr,
      expR: st.expR,
      recencyExpR: st.recencyExpR,
      netPL: st.netPL,
      scoreAdj,
      status,
      reason,
    });
  }

  const sessCodeMap = {
    ASIA: "ASIA",
    LONDON: "LONDON",
    LDN_NY_OVERLAP: "OVERLAP",
    NEW_YORK: "NY",
  };
  const sessionRules = [];
  for (const sr of sessRows) {
    const code = sessCodeMap[sr.id] || sr.id;
    const sRec = computeRecencyBucketStats(tradesBySess.get(sr.id));
    const trades = Math.trunc(toNum(sr.trades, 0));
    const wr = round(toNum(sr.winRate, 0), 1);
    const netPL = round(toNum(sr.netPL, 0), 2);
    const effWr = sRec ? sRec.recencyWr : wr;
    const effExpR = sRec ? sRec.recencyExpR : round(toNum(sr.avgR, 0), 3);
    const effPl = sRec ? sRec.recencyNetPL : netPL;
    let thrAdj = 0;
    let status = "NEUTRAL";
    let reason = `Filter normal (RecWR ${effWr}%, ${trades} trade).`;

    if (trades < ADAPTIVE_MIN_SESSION_TRADES) {
      status = "COLLECTING";
      reason = `Menunggu min ${ADAPTIVE_MIN_SESSION_TRADES} trade sesi (saat ini ${trades}).`;
    } else if ((effWr <= 46 || effExpR <= -0.18) && (effPl < 0 || netPL < 0)) {
      thrAdj = 3;
      status = "TIGHTENED";
      reason = `Sesi rawan rugi (RecWR ${effWr}%, Exp ${effExpR >= 0 ? "+" : ""}${effExpR}R) → Gate +3%.`;
    } else if (effWr <= 52 && (effPl < 0 || netPL < 0)) {
      thrAdj = 2;
      status = "TIGHTENED";
      reason = `Sesi kurang optimal (RecWR ${effWr}%, ${netPL}) → Gate +2%.`;
    } else if (effWr >= 65 && effPl > 0 && netPL > 0) {
      thrAdj = -2;
      status = "RELAXED";
      reason = `Sesi unggulan (RecWR ${effWr}%, +${netPL}) → lebih responsif (-2%).`;
    }

    sessionRules.push({
      id: sr.id,
      code,
      name: sr.name || sr.id,
      trades,
      winRate: wr,
      recencyWr: effWr,
      recencyExpR: effExpR,
      netPL,
      thrAdj,
      status,
      reason,
    });
  }

  const hourRules = [];
  for (const hr of hourRows) {
    const hour = Math.trunc(toNum(hr.hour, 0));
    const hRec = computeRecencyBucketStats(tradesByHour.get(hour));
    const trades = Math.trunc(toNum(hr.trades, 0));
    const wr = round(toNum(hr.winRate, 0), 1);
    const netPL = round(toNum(hr.netPL, 0), 2);
    const effWr = hRec ? hRec.recencyWr : wr;
    const effPl = hRec ? hRec.recencyNetPL : netPL;
    let thrAdj = 0;
    let status = "NEUTRAL";
    let reason = "";
    const hh = String(hour).padStart(2, "0");

    if (trades >= ADAPTIVE_MIN_HOUR_TRADES) {
      if (effWr <= 38 && (effPl < 0 || netPL < 0)) {
        thrAdj = 4;
        status = "TIGHTENED";
        reason = `Jam ${hh}:00 WIB rawan SL (RecWR ${effWr}%, ${netPL}, ${trades} trade) → diperketat +4%.`;
      } else if (effWr < 50 && (effPl < 0 || netPL < 0)) {
        thrAdj = 2;
        status = "TIGHTENED";
        reason = `Jam ${hh}:00 WIB negatif (RecWR ${effWr}%, ${netPL}, ${trades} trade) → diperketat +2%.`;
      } else if (effWr >= 68 && effPl > 0 && netPL > 0) {
        thrAdj = -3;
        status = "RELAXED";
        reason = `Jam ${hh}:00 WIB kuat (RecWR ${effWr}%, +${netPL}, ${trades} trade) → lebih sigap (-3%).`;
      }
    }

    hourRules.push({ hour, label: `${hh}:00`, trades, winRate: wr, recencyWr: effWr, netPL, thrAdj, status, reason });
  }

  // ---- Teacher-Student Bridge: ML Center (Telegram) -> Adaptive EA Learner ----
  const appliedHints = [];
  const rejectedHints = [];
  const pbByCode = new Map(playbookRules.map((p) => [p.code, p]));
  const sessById = new Map(sessionRules.map((s) => [s.id, s]));
  const hourByNum = new Map(hourRules.map((h) => [h.hour, h]));

  const applyPbBonus = (code, delta, sourceReason) => {
    const row = pbByCode.get(code);
    if (!row) return;
    const prev = row.scoreAdj;
    row.scoreAdj = Math.max(-8, Math.min(6, prev + delta));
    if (row.scoreAdj !== prev) {
      row.status = row.scoreAdj > 0 ? "BOOSTED" : row.scoreAdj < 0 ? "PENALIZED" : "NEUTRAL";
      row.mlGuided = true;
      row.reason = `${row.reason} + Masukan ML Tele: ${sourceReason}`;
    }
  };

  // Channel A: Validated winning EA Blindspots from ML Center (min 8 count & >= 65% WR)
  const blindspots = Array.isArray(tgMlReport?.eaBlindspots) ? tgMlReport.eaBlindspots : [];
  for (const bs of blindspots) {
    const cnt = Math.trunc(toNum(bs.count, 0));
    const wins = Math.trunc(toNum(bs.wins, 0));
    const wr = cnt > 0 ? round((wins / cnt) * 100, 1) : 0;
    const code = String(bs.code || "");
    if (cnt < ADAPTIVE_ML_BLINDSPOT_MIN_CNT) {
      rejectedHints.push({
        code,
        title: `${code} (${wins}/${cnt} win · ${wr}%)`,
        reason: `Menunggu min ${ADAPTIVE_ML_BLINDSPOT_MIN_CNT} sampel blindspot Telegram.`,
      });
      continue;
    }
    if (wr < ADAPTIVE_ML_BLINDSPOT_MIN_WR) {
      rejectedHints.push({
        code,
        title: `${code} (${wins}/${cnt} win · ${wr}%)`,
        reason: `Diabaikan pagar aman (WR ${wr}% < ${ADAPTIVE_ML_BLINDSPOT_MIN_WR}%) — tidak ikut ditiru EA.`,
      });
      continue;
    }
    if (code === "COUNTER_TREND_H1") {
      applyPbBonus("PB_SND_SUPPLY_DEMAND", 3, `blindspot zona SND (${wins}/${cnt} win, ${wr}%) → +3 pts.`);
      applyPbBonus("PB_F_FIBO_RETRACE", 2, `blindspot pantulan Fibo (${wins}/${cnt} win, ${wr}%) → +2 pts.`);
      appliedHints.push({
        channel: "BLINDSPOT",
        code,
        title: `Pantulan Zona Counter-H1 (${wins}/${cnt} win · ${wr}%)`,
        action: "Supply & Demand (SND) +3 pts & Fibo Retrace +2 pts",
        detail: `Telegram menang ${wins}/${cnt} kali (${wr}%) di pantulan zona saat EA diam → EA didorong berani mencoba SND/Fibo bila Quality Gate lolos.`,
      });
    } else if (code === "WAITING_PULLBACK_ZONE") {
      applyPbBonus("PB_B_TREND_PULLBACK", 2, `blindspot pullback cepat (${wins}/${cnt} win, ${wr}%) → +2 pts.`);
      appliedHints.push({
        channel: "BLINDSPOT",
        code,
        title: `Entry Momentum Cepat (${wins}/${cnt} win · ${wr}%)`,
        action: "Trend Following +2 pts",
        detail: `Telegram menang ${wins}/${cnt} kali (${wr}%) sebelum pullback selesai → dorongan halus +2 pts untuk Trend Following.`,
      });
    }
  }

  // Channel B: Strictly profitable Telegram Copier sessions & WIB hours (>= 68% WR & netPL > 0)
  const tgSessMap = new Map();
  const tgHourMap = new Map();
  for (const t of Array.isArray(tgTrades) ? tgTrades : []) {
    const sKey = t.session;
    if (sKey) {
      const sb = tgSessMap.get(sKey) || { trades: 0, wins: 0, netPL: 0 };
      sb.trades += 1;
      if (t.netPL > 0) sb.wins += 1;
      sb.netPL += toNum(t.netPL, 0);
      tgSessMap.set(sKey, sb);
    }
    const h = getTzHour(t.closeUtc, "WIB", serverOffsetSec);
    const hb = tgHourMap.get(h) || { trades: 0, wins: 0, netPL: 0 };
    hb.trades += 1;
    if (t.netPL > 0) hb.wins += 1;
    hb.netPL += toNum(t.netPL, 0);
    tgHourMap.set(h, hb);
  }

  for (const [sId, st] of tgSessMap.entries()) {
    const wr = st.trades > 0 ? round((st.wins / st.trades) * 100, 1) : 0;
    const pl = round(st.netPL, 2);
    if (st.trades >= 8 && wr >= 68 && pl > 0) {
      const sRow = sessById.get(sId);
      if (sRow) {
        const nextThr = Math.max(-4, sRow.thrAdj - 2);
        if (nextThr !== sRow.thrAdj) {
          sRow.thrAdj = nextThr;
          sRow.status = sRow.thrAdj > 0 ? "TIGHTENED" : sRow.thrAdj < 0 ? "RELAXED" : "NEUTRAL";
          sRow.reason = `${sRow.reason} + Telegram profit di sesi ini (WR ${wr}%, +${pl}) → dilonggarkan -2%.`;
          appliedHints.push({
            channel: "TG_SESSION",
            code: sRow.code,
            title: `Sesi ${sRow.name} Profit di Telegram (WR ${wr}%, +${pl})`,
            action: `Gate sesi -2% (jadi ${sRow.thrAdj > 0 ? "+" : ""}${sRow.thrAdj}%)`,
            detail: `Telegram terbukti profit di ${sRow.name} (${st.wins}/${st.trades} win, +${pl}) → EA diberi ruang lebih fleksibel.`,
          });
        }
      }
    }
  }

  for (const [hr, ht] of tgHourMap.entries()) {
    const wr = ht.trades > 0 ? round((ht.wins / ht.trades) * 100, 1) : 0;
    const pl = round(ht.netPL, 2);
    if (ht.trades >= 5 && wr >= 68 && pl > 0) {
      const hRow = hourByNum.get(hr);
      if (hRow) {
        const nextThr = Math.max(-4, hRow.thrAdj - 2);
        if (nextThr !== hRow.thrAdj) {
          hRow.thrAdj = nextThr;
          hRow.status = hRow.thrAdj > 0 ? "TIGHTENED" : hRow.thrAdj < 0 ? "RELAXED" : "NEUTRAL";
          hRow.reason = `${hRow.reason ? `${hRow.reason} ` : ""}Telegram profit di jam ${hRow.label} WIB (WR ${wr}%, +${pl}) → dilonggarkan -2%.`;
          appliedHints.push({
            channel: "TG_HOUR",
            code: `HOUR_${hRow.label}`,
            title: `Jam ${hRow.label} WIB Profit di Telegram (WR ${wr}%, +${pl})`,
            action: `Gate jam -2% (jadi ${hRow.thrAdj > 0 ? "+" : ""}${hRow.thrAdj}%)`,
            detail: `Telegram menang ${ht.wins}/${ht.trades} kali (+${pl}) di jam ${hRow.label} WIB → pelonggaran halus -2% untuk EA.`,
          });
        }
      }
    }
  }

  // Channel C: Live Directional Advisory from validated ML Center model (assistantActive && CV AUC >= min)
  let liveAdvisoryBonus = { active: false, direction: "", bonusPts: 0, expiresUtc: 0, confidence: 0, reason: "Menunggu model ML Center tervalidasi (30 grup & CV AUC >= 0.56)." };
  const adv = tgMlReport?.liveAdvisory;
  const advUtc = Math.trunc(toNum(adv?.utc, 0));
  const advConf = round(toNum(adv?.confidence, 0), 3);
  const advDir = String(adv?.potentialDir || "").toUpperCase();
  if (
    tgMlReport?.assistantActive &&
    (advDir === "BUY" || advDir === "SELL") &&
    advConf >= 0.6 &&
    advUtc > 0 &&
    nowUtc - advUtc <= 900
  ) {
    const bonusPts = advConf >= 0.72 ? 4 : 3;
    const expiresUtc = advUtc + 900;
    liveAdvisoryBonus = {
      active: true,
      direction: advDir,
      bonusPts,
      expiresUtc,
      confidence: advConf,
      reason: `ML Center tervalidasi (CV AUC ${tgMlReport.cvAuc ?? "-"}) mendukung arah ${advDir} (${(advConf * 100).toFixed(0)}%) → bonus +${bonusPts} pts untuk kandidat EA searah.`,
    };
    appliedHints.push({
      channel: "LIVE_ADVISORY",
      code: `ADV_${advDir}`,
      title: `Advisory Arah ${advDir} (${(advConf * 100).toFixed(0)}%)`,
      action: `+${bonusPts} pts kandidat EA ${advDir}`,
      detail: liveAdvisoryBonus.reason,
    });
  }

  const mlFeedback = {
    connected: Boolean(tgMlReport),
    tgReportUpdatedUtc: Math.trunc(toNum(tgMlReport?.updatedAtUtc, 0)),
    tgMode: tgMlReport?.mode || "NO_DATA",
    labeledGroups: Math.trunc(toNum(tgMlReport?.labeledGroups, 0)),
    minSamplesRequired: Math.trunc(toNum(tgMlReport?.minSamplesRequired, 30)),
    cvAuc: typeof tgMlReport?.cvAuc === "number" ? round(tgMlReport.cvAuc, 4) : null,
    activeHintsCount: appliedHints.length,
    appliedHints,
    rejectedHints,
    liveAdvisoryBonus,
  };

  const activeRegimes = regimeRules.filter((r) => r.scoreAdj !== 0);
  const activeHours = hourRules.filter((h) => h.thrAdj !== 0);
  const insights = [];
  for (const h of appliedHints.slice(0, 3)) {
    insights.push({
      category: "ML TELE → EA",
      tone: "good",
      title: `${h.action}`,
      detail: h.detail,
    });
  }
  for (const r of activeRegimes.slice(0, 3)) {
    insights.push({
      category: `REGIME ${r.regimeGroup}`,
      tone: r.scoreAdj > 0 ? "good" : "bad",
      title: `${r.name} × ${r.regimeGroup} (${r.scoreAdj > 0 ? "+" : ""}${r.scoreAdj} pts)`,
      detail: r.reason,
    });
  }
  for (const p of playbookRules.filter((x) => x.scoreAdj !== 0)) {
    insights.push({
      category: "STRATEGI",
      tone: p.scoreAdj > 0 ? "good" : "bad",
      title: `${p.name} (${p.scoreAdj > 0 ? "+" : ""}${p.scoreAdj} pts)`,
      detail: p.reason,
    });
  }
  for (const s of sessionRules.filter((x) => x.thrAdj !== 0)) {
    insights.push({
      category: "SESI",
      tone: s.thrAdj < 0 ? "good" : "warn",
      title: `${s.name} (${s.thrAdj > 0 ? "+" : ""}${s.thrAdj}% Gate)`,
      detail: s.reason,
    });
  }
  for (const h of [...activeHours].sort((a, b) => Math.abs(b.netPL) - Math.abs(a.netPL)).slice(0, 6)) {
    insights.push({
      category: "JAM WIB",
      tone: h.thrAdj < 0 ? "good" : "bad",
      title: `Jam ${h.label} WIB (${h.thrAdj > 0 ? "+" : ""}${h.thrAdj}% Gate)`,
      detail: h.reason,
    });
  }

  return {
    version: "2.0",
    recencyHalfLife: ADAPTIVE_RECENCY_HALF_LIFE,
    enabled: Boolean(enabled),
    updatedAtUtc: nowUtc,
    totalSamples,
    minSamples: {
      playbook: ADAPTIVE_MIN_PLAYBOOK_TRADES,
      session: ADAPTIVE_MIN_SESSION_TRADES,
      hour: ADAPTIVE_MIN_HOUR_TRADES,
      regime: ADAPTIVE_MIN_REGIME_TRADES,
      blindspot: ADAPTIVE_ML_BLINDSPOT_MIN_CNT,
      blindspotWr: ADAPTIVE_ML_BLINDSPOT_MIN_WR,
    },
    activeAdjustmentsCount:
      playbookRules.filter((x) => x.scoreAdj !== 0).length +
      activeRegimes.length +
      sessionRules.filter((x) => x.thrAdj !== 0).length +
      activeHours.length +
      (liveAdvisoryBonus.active ? 1 : 0),
    playbookRules,
    regimeRules,
    activeRegimeRules: activeRegimes,
    sessionRules,
    hourRules,
    activeHourRules: activeHours,
    mlFeedback,
    insights,
  };
}

function serializeAdaptiveProfileTxt(profile) {
  const lines = [
    "# QuantStackV6 Adaptive EA Learner Profile v2 (Recency + ExpR + Regime)",
    `version=2`,
    `enabled=${profile.enabled ? 1 : 0}`,
    `updated_utc=${Math.trunc(toNum(profile.updatedAtUtc, 0))}`,
    `total_samples=${Math.trunc(toNum(profile.totalSamples, 0))}`,
  ];
  for (const p of profile.playbookRules || []) {
    if (p.scoreAdj !== 0) {
      lines.push(`pb_adj_${p.code}=${p.scoreAdj}`);
    }
  }
  for (const r of profile.regimeRules || []) {
    if (r.scoreAdj !== 0) {
      lines.push(`pb_reg_adj_${r.code}_${r.regimeGroup}=${r.scoreAdj}`);
    }
  }
  for (const s of profile.sessionRules || []) {
    lines.push(`sess_thr_${s.code}=${s.thrAdj}`);
  }
  for (const h of profile.hourRules || []) {
    if (h.thrAdj !== 0) {
      lines.push(`hour_thr_${String(h.hour).padStart(2, "0")}=${h.thrAdj}`);
    }
  }
  const adv = profile.mlFeedback?.liveAdvisoryBonus;
  if (adv && adv.active && (adv.direction === "BUY" || adv.direction === "SELL") && adv.bonusPts > 0) {
    lines.push(`ml_adv_dir=${adv.direction}`);
    lines.push(`ml_adv_bonus=${Math.trunc(adv.bonusPts)}`);
    lines.push(`ml_adv_exp=${Math.trunc(adv.expiresUtc)}`);
  }
  return `${lines.join("\n")}\n`;
}

module.exports = {
  QuantV6Monitor,
  VALID_TIMEFRAMES,
  computeEmaSeries,
  parseV6JournalCsv,
  parseV6SignalAuditCsv,
  parseV6OpenStateCsv,
  computeV6Analytics,
  parseRuntimeConfigTxt,
  serializeRuntimeConfigTxt,
  computeAdaptiveEaProfile,
  serializeAdaptiveProfileTxt,
};
