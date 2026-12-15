"use strict";

const { Resvg } = require("@resvg/resvg-js");

const STORY_WIDTH = 1080;
const STORY_HEIGHT = 1920;

const THEMES = {
  aurora: {
    id: "aurora",
    label: "Aurora Glass",
    bgTop: "#040814",
    bgMid: "#091326",
    bgBottom: "#06181f",
    glow1: "#10b981",
    glow2: "#6366f1",
    glow3: "#06b6d4",
    cardBg: "#0d1629",
    cardOpacity: "0.84",
    cardBgAlt: "#132038",
    cardBorder: "#263a5e",
    highlight: "#38bdf8",
    text: "#f8fafc",
    muted: "#94a3b8",
    dim: "#64748b",
    accent: "#22d3ee",
    profit: "#34d399",
    profitSoft: "#064e3b",
    loss: "#fb7185",
    lossSoft: "#4c0519",
    warn: "#fbbf24",
    grid: "#1b2c4a",
    watermarkOpacity: "0.045",
  },
  luxe: {
    id: "luxe",
    label: "Black & Gold",
    bgTop: "#060608",
    bgMid: "#0d0b09",
    bgBottom: "#080706",
    glow1: "#eab308",
    glow2: "#b45309",
    glow3: "#f59e0b",
    cardBg: "#111014",
    cardOpacity: "0.92",
    cardBgAlt: "#19171d",
    cardBorder: "#3a311d",
    highlight: "#facc15",
    text: "#fafaf9",
    muted: "#a8a29e",
    dim: "#78716c",
    accent: "#fbbf24",
    profit: "#4ade80",
    profitSoft: "#052e16",
    loss: "#fb7185",
    lossSoft: "#4c0519",
    warn: "#f59e0b",
    grid: "#241f14",
    watermarkOpacity: "0.04",
  },
  editorial: {
    id: "editorial",
    label: "Swiss Editorial",
    bgTop: "#f5f4f0",
    bgMid: "#efede7",
    bgBottom: "#e7e4dc",
    glow1: "#10b981",
    glow2: "#0ea5e9",
    glow3: "#f59e0b",
    cardBg: "#ffffff",
    cardOpacity: "0.96",
    cardBgAlt: "#f4f4f5",
    cardBorder: "#18181b",
    highlight: "#18181b",
    text: "#09090b",
    muted: "#52525b",
    dim: "#71717a",
    accent: "#0284c7",
    profit: "#059669",
    profitSoft: "#d1fae5",
    loss: "#e11d48",
    lossSoft: "#ffe4e6",
    warn: "#d97706",
    grid: "#d4d4d8",
    watermarkOpacity: "0.045",
    isLight: true,
  },
  dark: {
    id: "dark",
    label: "Obsidian Dark",
    bgTop: "#060b12",
    bgMid: "#09101a",
    bgBottom: "#0c1522",
    glow1: "#10b981",
    glow2: "#3b82f6",
    glow3: "#0ea5e9",
    cardBg: "#0f1724",
    cardOpacity: "0.90",
    cardBgAlt: "#141f30",
    cardBorder: "#1e2e45",
    highlight: "#38bdf8",
    text: "#f8fafc",
    muted: "#94a3b8",
    dim: "#64748b",
    accent: "#38bdf8",
    profit: "#10b981",
    profitSoft: "#064e3b",
    loss: "#f43f5e",
    lossSoft: "#4c0519",
    warn: "#f59e0b",
    grid: "#162235",
    watermarkOpacity: "0.035",
  },
  midnight: {
    id: "midnight",
    label: "Midnight Purple",
    bgTop: "#09090f",
    bgMid: "#110d1f",
    bgBottom: "#171126",
    glow1: "#f59e0b",
    glow2: "#8b5cf6",
    glow3: "#ec4899",
    cardBg: "#13111f",
    cardOpacity: "0.90",
    cardBgAlt: "#1b182c",
    cardBorder: "#2d2645",
    highlight: "#c084fc",
    text: "#fafaf9",
    muted: "#a8a29e",
    dim: "#78716c",
    accent: "#fbbf24",
    profit: "#34d399",
    profitSoft: "#064e3b",
    loss: "#fb7185",
    lossSoft: "#4c0519",
    warn: "#fbbf24",
    grid: "#201b33",
    watermarkOpacity: "0.04",
  },
  light: {
    id: "light",
    label: "Clean Light",
    bgTop: "#f8fafc",
    bgMid: "#f1f5f9",
    bgBottom: "#e2e8f0",
    glow1: "#0ea5e9",
    glow2: "#10b981",
    glow3: "#6366f1",
    cardBg: "#ffffff",
    cardOpacity: "0.95",
    cardBgAlt: "#f1f5f9",
    cardBorder: "#cbd5e1",
    highlight: "#0284c7",
    text: "#0f172a",
    muted: "#475569",
    dim: "#64748b",
    accent: "#0284c7",
    profit: "#059669",
    profitSoft: "#d1fae5",
    loss: "#e11d48",
    lossSoft: "#ffe4e6",
    warn: "#d97706",
    grid: "#e2e8f0",
    watermarkOpacity: "0.035",
    isLight: true,
  },
};

function resolveTheme(name) {
  const key = String(name || "aurora").trim().toLowerCase();
  return THEMES[key] || THEMES.aurora;
}

function escXml(s) {
  return String(s ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&apos;");
}

function fmtMoney(val, ccy = "USD", signed = false) {
  const n = Number(val) || 0;
  const abs = Math.abs(n).toLocaleString("en-US", {
    minimumFractionDigits: 2,
    maximumFractionDigits: 2,
  });
  const sign = n < 0 ? "-" : signed && n > 0 ? "+" : "";
  if (ccy === "USC") return `${sign}${abs} USC`;
  return `${sign}$${abs}`;
}

function fmtNum(val, digits = 2, signed = false) {
  const n = Number(val) || 0;
  const sign = signed && n > 0 ? "+" : "";
  return `${sign}${n.toFixed(digits)}`;
}

function fmtTzDateTime(utcSec, tz = "WIB", serverOffsetSec = 7200) {
  const raw = Number(utcSec) || 0;
  if (raw <= 0) return "-";
  const offsetSec = tz === "UTC" ? 0 : tz === "SERVER" ? Number(serverOffsetSec) || 7200 : 7 * 3600;
  const d = new Date((raw + offsetSec) * 1000);
  const dd = String(d.getUTCDate()).padStart(2, "0");
  const mo = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"][d.getUTCMonth()];
  const yyyy = d.getUTCFullYear();
  const hh = String(d.getUTCHours()).padStart(2, "0");
  const mi = String(d.getUTCMinutes()).padStart(2, "0");
  return `${dd} ${mo} ${yyyy} · ${hh}:${mi} ${tz}`;
}

function fmtShortTime(utcSec, tz = "WIB", serverOffsetSec = 7200) {
  const raw = Number(utcSec) || 0;
  if (raw <= 0) return "-";
  const offsetSec = tz === "UTC" ? 0 : tz === "SERVER" ? Number(serverOffsetSec) || 7200 : 7 * 3600;
  const d = new Date((raw + offsetSec) * 1000);
  const dd = String(d.getUTCDate()).padStart(2, "0");
  const mm = String(d.getUTCMonth() + 1).padStart(2, "0");
  const hh = String(d.getUTCHours()).padStart(2, "0");
  const mi = String(d.getUTCMinutes()).padStart(2, "0");
  return `${dd}/${mm} ${hh}:${mi}`;
}

function wrapLines(text, maxChars = 44, maxLines = 4) {
  const clean = String(text || "-").replace(/\s+/g, " ").trim();
  if (!clean) return ["-"];
  const words = clean.split(" ");
  const lines = [];
  let cur = "";
  for (const w of words) {
    if ((cur ? cur.length + 1 : 0) + w.length <= maxChars) {
      cur = cur ? `${cur} ${w}` : w;
    } else {
      if (cur) lines.push(cur);
      cur = w.length > maxChars ? `${w.slice(0, maxChars - 1)}…` : w;
      if (lines.length >= maxLines) break;
    }
  }
  if (cur && lines.length < maxLines) lines.push(cur);
  if (lines.length === maxLines && words.join(" ").length > lines.join(" ").length) {
    const last = lines[maxLines - 1];
    lines[maxLines - 1] = last.length >= maxChars ? `${last.slice(0, maxChars - 1)}…` : `${last}…`;
  }
  return lines;
}

function renderStoryBackground(t, watermarkText = "QUANT") {
  const wm = String(watermarkText || "QUANT").replace(/\.vxc$/i, "");
  return `
  <defs>
    <linearGradient id="bgGrad" x1="0" y1="0" x2="0.3" y2="1">
      <stop offset="0%" stop-color="${t.bgTop}"/>
      <stop offset="50%" stop-color="${t.bgMid || t.bgTop}"/>
      <stop offset="100%" stop-color="${t.bgBottom}"/>
    </linearGradient>
    <radialGradient id="glowTop" cx="0.88" cy="0.12" r="0.58">
      <stop offset="0%" stop-color="${t.glow1}" stop-opacity="${t.isLight ? "0.14" : "0.28"}"/>
      <stop offset="100%" stop-color="${t.glow1}" stop-opacity="0"/>
    </radialGradient>
    <radialGradient id="glowMid" cx="0.12" cy="0.48" r="0.52">
      <stop offset="0%" stop-color="${t.glow3 || t.glow2}" stop-opacity="${t.isLight ? "0.10" : "0.18"}"/>
      <stop offset="100%" stop-color="${t.glow3 || t.glow2}" stop-opacity="0"/>
    </radialGradient>
    <radialGradient id="glowBot" cx="0.78" cy="0.88" r="0.55">
      <stop offset="0%" stop-color="${t.glow2}" stop-opacity="${t.isLight ? "0.12" : "0.22"}"/>
      <stop offset="100%" stop-color="${t.glow2}" stop-opacity="0"/>
    </radialGradient>
    <linearGradient id="accentBar" x1="0" y1="0" x2="1" y2="0">
      <stop offset="0%" stop-color="${t.profit}"/>
      <stop offset="55%" stop-color="${t.accent}"/>
      <stop offset="100%" stop-color="${t.glow2}"/>
    </linearGradient>
    <linearGradient id="eqFill" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="${t.profit}" stop-opacity="0.38"/>
      <stop offset="100%" stop-color="${t.profit}" stop-opacity="0.0"/>
    </linearGradient>
    <linearGradient id="eqLossFill" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="${t.loss}" stop-opacity="0.38"/>
      <stop offset="100%" stop-color="${t.loss}" stop-opacity="0.0"/>
    </linearGradient>
    <pattern id="dotGrid" width="40" height="40" patternUnits="userSpaceOnUse">
      <circle cx="2" cy="2" r="1.2" fill="${t.grid}" opacity="0.65"/>
    </pattern>
  </defs>
  <rect width="${STORY_WIDTH}" height="${STORY_HEIGHT}" fill="url(#bgGrad)"/>
  <rect width="${STORY_WIDTH}" height="${STORY_HEIGHT}" fill="url(#dotGrid)"/>
  <rect width="${STORY_WIDTH}" height="${STORY_HEIGHT}" fill="url(#glowTop)"/>
  <rect width="${STORY_WIDTH}" height="${STORY_HEIGHT}" fill="url(#glowMid)"/>
  <rect width="${STORY_WIDTH}" height="${STORY_HEIGHT}" fill="url(#glowBot)"/>
  <g transform="translate(540, 960) rotate(-14)">
    <text x="0" y="0" text-anchor="middle" font-family="DejaVu Sans" font-size="220" font-weight="bold" letter-spacing="18" fill="${t.text}" opacity="${t.watermarkOpacity || "0.04"}">${escXml(wm)}</text>
  </g>`;
}

function renderTopHeader(t, { badgeLeft, badgeRight, subtitle }) {
  return `
  <g>
    <rect x="64" y="108" width="330" height="54" rx="27" fill="${t.cardBg}" fill-opacity="${t.cardOpacity || "0.9"}" stroke="${t.cardBorder}" stroke-width="2"/>
    <circle cx="96" cy="135" r="7" fill="${t.profit}"/>
    <text x="116" y="143" font-family="DejaVu Sans" font-size="21" font-weight="bold" letter-spacing="2" fill="${t.text}">${escXml(badgeLeft)}</text>

    <rect x="746" y="108" width="270" height="54" rx="27" fill="${t.cardBgAlt}" stroke="${t.accent}" stroke-width="2"/>
    <text x="881" y="143" text-anchor="middle" font-family="Noto Sans Mono" font-size="22" font-weight="bold" fill="${t.accent}">${escXml(badgeRight)}</text>

    <text x="68" y="210" font-family="DejaVu Sans" font-size="23" font-weight="bold" letter-spacing="3.5" fill="${t.muted}">${escXml(subtitle)}</text>
  </g>`;
}

function renderFooter(t, leftText, rightText) {
  return `
  <g>
    <line x1="64" y1="1760" x2="1016" y2="1760" stroke="${t.cardBorder}" stroke-width="2"/>
    <text x="64" y="1812" font-family="Noto Sans Mono" font-size="21" fill="${t.muted}">${escXml(leftText)}</text>
    <text x="1016" y="1812" text-anchor="end" font-family="Noto Sans Mono" font-size="21" fill="${t.dim}">${escXml(rightText)}</text>
  </g>`;
}

function buildEquitySvg(t, points, x, y, w, h) {
  if (!Array.isArray(points) || points.length < 2) {
    return `
      <line x1="${x}" y1="${y + h / 2}" x2="${x + w}" y2="${y + h / 2}" stroke="${t.cardBorder}" stroke-width="2" stroke-dasharray="8 8"/>
      <text x="${x + w / 2}" y="${y + h / 2 + 8}" text-anchor="middle" font-family="DejaVu Sans" font-size="22" fill="${t.dim}">Belum cukup data equity curve</text>
    `;
  }
  const vals = points.map((p) => Number(p.cumPL) || 0);
  const minV = Math.min(0, ...vals);
  const maxV = Math.max(0, ...vals);
  const span = Math.max(1e-6, maxV - minV);
  const toX = (idx) => x + (idx / (vals.length - 1)) * w;
  const toY = (v) => y + h - ((v - minV) / span) * h;

  const coords = vals.map((v, i) => `${toX(i).toFixed(1)},${toY(v).toFixed(1)}`);
  const linePath = `M ${coords.join(" L ")}`;
  const areaPath = `${linePath} L ${(x + w).toFixed(1)},${(y + h).toFixed(1)} L ${x.toFixed(1)},${(y + h).toFixed(1)} Z`;
  const lastV = vals[vals.length - 1];
  const strokeCol = lastV >= 0 ? t.profit : t.loss;
  const fillUrl = lastV >= 0 ? "url(#eqFill)" : "url(#eqLossFill)";
  const zeroY = toY(0);

  return `
    <line x1="${x}" y1="${zeroY.toFixed(1)}" x2="${x + w}" y2="${zeroY.toFixed(1)}" stroke="${t.cardBorder}" stroke-width="2" stroke-dasharray="6 6"/>
    <path d="${areaPath}" fill="${fillUrl}"/>
    <path d="${linePath}" fill="none" stroke="${strokeCol}" stroke-width="5.5" stroke-linejoin="round" stroke-linecap="round"/>
    <circle cx="${toX(vals.length - 1).toFixed(1)}" cy="${toY(lastV).toFixed(1)}" r="15" fill="${strokeCol}" opacity="0.22"/>
    <circle cx="${toX(vals.length - 1).toFixed(1)}" cy="${toY(lastV).toFixed(1)}" r="8" fill="${strokeCol}" stroke="${t.cardBg}" stroke-width="3.5"/>
  `;
}

/**
 * Render IG Story (1080x1920) Recap Card from V6 overview & journal items.
 */
function renderRecapStorySvg({
  pairLabel = "XAUUSD",
  periodLabel = "ALL TIME",
  performance = {},
  trades = [],
  account = {},
  tz = "WIB",
  serverOffsetSec = 7200,
  theme = "aurora",
} = {}) {
  const t = resolveTheme(theme);
  const ccy = account?.currency || "USD";
  const netPL = Number(performance.netProfit) || 0;
  const plColor = netPL > 0 ? t.profit : netPL < 0 ? t.loss : t.text;
  const netText = fmtMoney(netPL, ccy, true);
  const heroFontSize = netText.length > 13 ? 74 : netText.length > 10 ? 88 : 104;

  const wins = Number(performance.wins) || 0;
  const losses = Number(performance.losses) || 0;
  const totalTrades = Number(performance.totalTrades) || trades.length || 0;
  const winRate = Number(performance.winRate) || 0;
  const pf = Number(performance.profitFactor) || 0;
  const maxDd = Number(performance.maxDrawdownPct) || 0;

  const totalWL = Math.max(1, wins + losses);
  const winBarW = Math.max(24, Math.round((wins / totalWL) * 872));

  let eqPoints = Array.isArray(performance.equityCurve) ? performance.equityCurve : [];
  if (eqPoints.length < 2 && trades.length >= 2) {
    const asc = trades.slice().sort((a, b) => (a.closeUtc || 0) - (b.closeUtc || 0));
    let cum = 0;
    eqPoints = asc.map((tr) => {
      cum += Number(tr.netPL) || 0;
      return { time: tr.closeUtc, cumPL: cum };
    });
  }

  const recentTrades = trades.slice(0, 5);
  const rowsSvg = recentTrades
    .map((tr, idx) => {
      const ry = 1208 + idx * 100;
      const isBuy = String(tr.direction).toUpperCase() === "BUY";
      const dirCol = isBuy ? t.profit : t.loss;
      const dirBg = isBuy ? t.profitSoft : t.lossSoft;
      const trPl = Number(tr.netPL) || 0;
      const trCol = trPl > 0 ? t.profit : trPl < 0 ? t.loss : t.muted;
      const strat = String(tr.strategy || "V6").slice(0, 18);
      const sess = String(tr.session || "-").replace(/_/g, " ");
      const timeStr = fmtShortTime(tr.closeUtc, tz, serverOffsetSec);
      const rStr = `${fmtNum(tr.rMultiple, 2, true)}R`;
      const plStr = fmtMoney(trPl, ccy, true);

      return `
      <g>
        <rect x="92" y="${ry}" width="896" height="84" rx="18" fill="${t.cardBgAlt}" stroke="${t.cardBorder}" stroke-width="1.5"/>
        <rect x="92" y="${ry + 16}" width="5" height="52" rx="2.5" fill="${trCol}"/>
        <rect x="114" y="${ry + 20}" width="82" height="44" rx="12" fill="${dirBg}"/>
        <text x="155" y="${ry + 49}" text-anchor="middle" font-family="Noto Sans Mono" font-size="20" font-weight="bold" fill="${dirCol}">${escXml(tr.direction || "-")}</text>

        <text x="216" y="${ry + 38}" font-family="DejaVu Sans" font-size="23" font-weight="bold" fill="${t.text}">${escXml(strat)}</text>
        <text x="216" y="${ry + 66}" font-family="Noto Sans Mono" font-size="17" fill="${t.muted}">${escXml(sess)} · ${escXml(timeStr)}</text>

        <text x="964" y="${ry + 39}" text-anchor="end" font-family="Noto Sans Mono" font-size="24" font-weight="bold" fill="${trCol}">${escXml(plStr)}</text>
        <text x="964" y="${ry + 67}" text-anchor="end" font-family="Noto Sans Mono" font-size="18" fill="${t.muted}">${escXml(rStr)} · ${escXml(tr.exitReason || "CLOSE")}</text>
      </g>`;
    })
    .join("");

  const emptyRows =
    recentTrades.length === 0
      ? `<text x="540" y="1420" text-anchor="middle" font-family="DejaVu Sans" font-size="26" fill="${t.dim}">Belum ada transaksi pada periode ini</text>`
      : "";

  const nowSec = Math.floor(Date.now() / 1000);
  const accTag = account?.login ? `MT5 #${account.login} · ${account.server || "Live"}` : "QUANT-STACK V6.0";

  return `<?xml version="1.0" encoding="UTF-8"?>
<svg xmlns="http://www.w3.org/2000/svg" width="${STORY_WIDTH}" height="${STORY_HEIGHT}" viewBox="0 0 ${STORY_WIDTH} ${STORY_HEIGHT}">
  ${renderStoryBackground(t, pairLabel)}
  ${renderTopHeader(t, {
    badgeLeft: "QUANT-STACK V6",
    badgeRight: pairLabel,
    subtitle: `TRADING JOURNAL · ${periodLabel}`,
  })}

  <!-- Hero P/L Card -->
  <rect x="64" y="246" width="952" height="410" rx="32" fill="${t.cardBg}" fill-opacity="${t.cardOpacity || "0.9"}" stroke="${t.cardBorder}" stroke-width="2"/>
  <rect x="64" y="246" width="952" height="7" rx="3.5" fill="url(#accentBar)"/>

  <text x="104" y="308" font-family="DejaVu Sans" font-size="21" font-weight="bold" letter-spacing="3" fill="${t.muted}">NET PROFIT / LOSS</text>
  <text x="976" y="308" text-anchor="end" font-family="Noto Sans Mono" font-size="21" font-weight="bold" fill="${t.accent}">${totalTrades} TRADES</text>
  <text x="104" y="416" font-family="Noto Sans Mono" font-size="${heroFontSize}" font-weight="bold" fill="${plColor}">${escXml(netText)}</text>

  <!-- Win/Loss Visual Ratio Bar -->
  <rect x="104" y="448" width="872" height="12" rx="6" fill="${t.loss}" fill-opacity="0.75"/>
  <rect x="104" y="448" width="${winBarW}" height="12" rx="6" fill="${t.profit}"/>

  <!-- 4 Stat Pills inside Hero -->
  <g>
    <rect x="104" y="492" width="208" height="126" rx="22" fill="${t.cardBgAlt}" stroke="${t.cardBorder}" stroke-width="1.5"/>
    <text x="126" y="532" font-family="DejaVu Sans" font-size="18" font-weight="bold" fill="${t.muted}">WIN RATE</text>
    <text x="126" y="586" font-family="Noto Sans Mono" font-size="34" font-weight="bold" fill="${t.text}">${escXml(fmtNum(winRate, 1))}%</text>

    <rect x="328" y="492" width="208" height="126" rx="22" fill="${t.cardBgAlt}" stroke="${t.cardBorder}" stroke-width="1.5"/>
    <text x="350" y="532" font-family="DejaVu Sans" font-size="18" font-weight="bold" fill="${t.muted}">PROFIT FACTOR</text>
    <text x="350" y="586" font-family="Noto Sans Mono" font-size="34" font-weight="bold" fill="${t.accent}">${escXml(fmtNum(pf, 2))}</text>

    <rect x="552" y="492" width="208" height="126" rx="22" fill="${t.cardBgAlt}" stroke="${t.cardBorder}" stroke-width="1.5"/>
    <text x="574" y="532" font-family="DejaVu Sans" font-size="18" font-weight="bold" fill="${t.muted}">WIN / LOSS</text>
    <text x="574" y="586" font-family="Noto Sans Mono" font-size="30" font-weight="bold" fill="${t.text}">${wins}W / ${losses}L</text>

    <rect x="776" y="492" width="200" height="126" rx="22" fill="${t.cardBgAlt}" stroke="${t.cardBorder}" stroke-width="1.5"/>
    <text x="798" y="532" font-family="DejaVu Sans" font-size="18" font-weight="bold" fill="${t.muted}">MAX DD</text>
    <text x="798" y="586" font-family="Noto Sans Mono" font-size="34" font-weight="bold" fill="${t.warn}">${escXml(fmtNum(maxDd, 1))}%</text>
  </g>

  <!-- Equity Curve Card -->
  <rect x="64" y="688" width="952" height="394" rx="32" fill="${t.cardBg}" fill-opacity="${t.cardOpacity || "0.9"}" stroke="${t.cardBorder}" stroke-width="2"/>
  <text x="104" y="746" font-family="DejaVu Sans" font-size="21" font-weight="bold" letter-spacing="3" fill="${t.muted}">EQUITY CURVE</text>
  <text x="976" y="746" text-anchor="end" font-family="Noto Sans Mono" font-size="20" fill="${t.dim}">${escXml(ccy)} · ${escXml(periodLabel)}</text>
  ${buildEquitySvg(t, eqPoints, 108, 784, 864, 258)}

  <!-- Recent Trades Card -->
  <rect x="64" y="1114" width="952" height="614" rx="32" fill="${t.cardBg}" fill-opacity="${t.cardOpacity || "0.9"}" stroke="${t.cardBorder}" stroke-width="2"/>
  <text x="104" y="1172" font-family="DejaVu Sans" font-size="21" font-weight="bold" letter-spacing="3" fill="${t.muted}">RECENT EXECUTIONS</text>
  <text x="976" y="1172" text-anchor="end" font-family="Noto Sans Mono" font-size="20" fill="${t.dim}">${escXml(tz)}</text>
  ${rowsSvg}
  ${emptyRows}

  ${renderFooter(t, accTag, fmtTzDateTime(nowSec, tz, serverOffsetSec))}
</svg>`;
}

/**
 * Render IG Story (1080x1920) Single Trade Card.
 */
function renderTradeStorySvg({
  trade = {},
  pairLabel = "XAUUSD",
  account = {},
  tz = "WIB",
  serverOffsetSec = 7200,
  theme = "aurora",
} = {}) {
  const t = resolveTheme(theme);
  const ccy = account?.currency || "USD";
  const netPL = Number(trade.netPL) || 0;
  const plColor = netPL > 0 ? t.profit : netPL < 0 ? t.loss : t.text;
  const isWin = String(trade.result || "").toUpperCase() === "WIN" || netPL > 0;
  const isBuy = String(trade.direction || "").toUpperCase() === "BUY";
  const dirColor = isBuy ? t.profit : t.loss;
  const dirBg = isBuy ? t.profitSoft : t.lossSoft;
  const resBg = isWin ? t.profitSoft : t.lossSoft;
  const resColor = isWin ? t.profit : t.loss;

  const netText = fmtMoney(netPL, ccy, true);
  const heroFontSize = netText.length > 13 ? 78 : netText.length > 10 ? 94 : 110;
  const rText = `${fmtNum(trade.rMultiple, 2, true)}R`;
  const mlText = trade.mlProb !== null && trade.mlProb !== undefined ? `${fmtNum(Number(trade.mlProb) * 100, 1)}%` : "-";
  const slTpText = `${fmtNum(trade.slPips, 1)}p / ${fmtNum(trade.tpPips, 1)}p`;
  const entryLines = wrapLines(trade.entryReason || trade.comment || "-", 44, 4);
  const exitLine = wrapLines(trade.exitReasonLabel || trade.exitReason || "CLOSED", 44, 2);

  return `<?xml version="1.0" encoding="UTF-8"?>
<svg xmlns="http://www.w3.org/2000/svg" width="${STORY_WIDTH}" height="${STORY_HEIGHT}" viewBox="0 0 ${STORY_WIDTH} ${STORY_HEIGHT}">
  ${renderStoryBackground(t, trade.symbol || pairLabel)}
  ${renderTopHeader(t, {
    badgeLeft: "TRADE JOURNAL",
    badgeRight: trade.symbol || pairLabel,
    subtitle: `EXECUTION CARD · #${trade.positionId || "-"}`,
  })}

  <!-- Hero Trade Card -->
  <rect x="64" y="248" width="952" height="500" rx="32" fill="${t.cardBg}" fill-opacity="${t.cardOpacity || "0.9"}" stroke="${t.cardBorder}" stroke-width="2"/>
  <rect x="64" y="248" width="952" height="7" rx="3.5" fill="url(#accentBar)"/>

  <rect x="104" y="294" width="150" height="56" rx="16" fill="${dirBg}"/>
  <text x="179" y="331" text-anchor="middle" font-family="Noto Sans Mono" font-size="28" font-weight="bold" fill="${dirColor}">${escXml(trade.direction || "-")}</text>

  <rect x="274" y="294" width="170" height="56" rx="16" fill="${resBg}"/>
  <text x="359" y="331" text-anchor="middle" font-family="Noto Sans Mono" font-size="26" font-weight="bold" fill="${resColor}">${escXml(trade.result || (isWin ? "WIN" : "LOSS"))}</text>

  <text x="976" y="331" text-anchor="end" font-family="Noto Sans Mono" font-size="24" font-weight="bold" fill="${t.accent}">${escXml(trade.gearMode || "V6")}</text>

  <text x="104" y="422" font-family="DejaVu Sans" font-size="36" font-weight="bold" fill="${t.text}">${escXml(trade.strategy || "Strategy")}</text>
  <text x="104" y="464" font-family="Noto Sans Mono" font-size="22" fill="${t.muted}">${escXml(String(trade.session || "-").replace(/_/g, " "))} · ${escXml(fmtTzDateTime(trade.closeUtc, tz, serverOffsetSec))}</text>

  <text x="104" y="608" font-family="Noto Sans Mono" font-size="${heroFontSize}" font-weight="bold" fill="${plColor}">${escXml(netText)}</text>

  <rect x="104" y="646" width="230" height="62" rx="18" fill="${resBg}"/>
  <text x="219" y="687" text-anchor="middle" font-family="Noto Sans Mono" font-size="32" font-weight="bold" fill="${resColor}">${escXml(rText)}</text>

  <rect x="354" y="646" width="290" height="62" rx="18" fill="${t.cardBgAlt}" stroke="${t.cardBorder}" stroke-width="1.5"/>
  <text x="499" y="686" text-anchor="middle" font-family="Noto Sans Mono" font-size="24" font-weight="bold" fill="${t.text}">EXIT: ${escXml(trade.exitReason || "CLOSE")}</text>

  <!-- Metrics Grid -->
  <g>
    <rect x="64" y="782" width="460" height="176" rx="28" fill="${t.cardBg}" fill-opacity="${t.cardOpacity || "0.9"}" stroke="${t.cardBorder}" stroke-width="2"/>
    <text x="102" y="838" font-family="DejaVu Sans" font-size="20" font-weight="bold" letter-spacing="2" fill="${t.muted}">LOT SIZE</text>
    <text x="102" y="914" font-family="Noto Sans Mono" font-size="48" font-weight="bold" fill="${t.text}">${escXml(fmtNum(trade.lot, 2))} lot</text>

    <rect x="556" y="782" width="460" height="176" rx="28" fill="${t.cardBg}" fill-opacity="${t.cardOpacity || "0.9"}" stroke="${t.cardBorder}" stroke-width="2"/>
    <text x="594" y="838" font-family="DejaVu Sans" font-size="20" font-weight="bold" letter-spacing="2" fill="${t.muted}">ML PROBABILITY</text>
    <text x="594" y="914" font-family="Noto Sans Mono" font-size="48" font-weight="bold" fill="${t.accent}">${escXml(mlText)}</text>

    <rect x="64" y="986" width="460" height="176" rx="28" fill="${t.cardBg}" fill-opacity="${t.cardOpacity || "0.9"}" stroke="${t.cardBorder}" stroke-width="2"/>
    <text x="102" y="1042" font-family="DejaVu Sans" font-size="20" font-weight="bold" letter-spacing="2" fill="${t.muted}">SL / TP DISTANCE</text>
    <text x="102" y="1118" font-family="Noto Sans Mono" font-size="36" font-weight="bold" fill="${t.text}">${escXml(slTpText)}</text>

    <rect x="556" y="986" width="460" height="176" rx="28" fill="${t.cardBg}" fill-opacity="${t.cardOpacity || "0.9"}" stroke="${t.cardBorder}" stroke-width="2"/>
    <text x="594" y="1042" font-family="DejaVu Sans" font-size="20" font-weight="bold" letter-spacing="2" fill="${t.muted}">INITIAL RISK</text>
    <text x="594" y="1118" font-family="Noto Sans Mono" font-size="42" font-weight="bold" fill="${t.text}">${escXml(fmtMoney(trade.initRisk, ccy, false))}</text>
  </g>

  <!-- Playbook & Thesis Card -->
  <rect x="64" y="1196" width="952" height="530" rx="32" fill="${t.cardBg}" fill-opacity="${t.cardOpacity || "0.9"}" stroke="${t.cardBorder}" stroke-width="2"/>
  <text x="104" y="1258" font-family="DejaVu Sans" font-size="21" font-weight="bold" letter-spacing="3" fill="${t.accent}">ENTRY THESIS &amp; PLAYBOOK</text>
  <text x="104" y="1306" font-family="Noto Sans Mono" font-size="22" font-weight="bold" fill="${t.muted}">${escXml(trade.playbook || "-")}</text>

  ${entryLines
    .map(
      (line, i) =>
        `<text x="104" y="${1366 + i * 42}" font-family="DejaVu Sans" font-size="27" fill="${t.text}">${escXml(line)}</text>`,
    )
    .join("\n  ")}

  <line x1="104" y1="1552" x2="976" y2="1552" stroke="${t.cardBorder}" stroke-width="2"/>
  <text x="104" y="1598" font-family="DejaVu Sans" font-size="20" font-weight="bold" letter-spacing="2" fill="${t.muted}">EXIT SUMMARY</text>
  ${exitLine
    .map(
      (line, i) =>
        `<text x="104" y="${1644 + i * 38}" font-family="DejaVu Sans" font-size="25" fill="${resColor}">${escXml(line)}</text>`,
    )
    .join("\n  ")}

  ${renderFooter(t, `MT5 #${account?.login || "-"} · ${trade.comment || ""}`, "QUANT-STACK V6.0")}
</svg>`;
}

function svgToStoryPng(svg) {
  const resvg = new Resvg(svg, {
    fitTo: { mode: "width", value: STORY_WIDTH },
    font: {
      loadSystemFonts: true,
      defaultFontFamily: "DejaVu Sans",
    },
  });
  return resvg.render().asPng();
}

function renderRecapStoryPng(opts) {
  return svgToStoryPng(renderRecapStorySvg(opts));
}

function renderTradeStoryPng(opts) {
  return svgToStoryPng(renderTradeStorySvg(opts));
}

module.exports = {
  STORY_WIDTH,
  STORY_HEIGHT,
  THEMES,
  resolveTheme,
  renderRecapStorySvg,
  renderTradeStorySvg,
  renderRecapStoryPng,
  renderTradeStoryPng,
};
