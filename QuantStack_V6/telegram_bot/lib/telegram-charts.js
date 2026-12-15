"use strict";

const { Resvg } = require("@resvg/resvg-js");

function escXml(s) {
  return String(s ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;");
}

function fmtWibHm(utcSec) {
  const d = new Date((Number(utcSec) || 0) * 1000 + 7 * 3600 * 1000);
  const hh = String(d.getUTCHours()).padStart(2, "0");
  const mm = String(d.getUTCMinutes()).padStart(2, "0");
  return `${hh}:${mm}`;
}

function fmtWibFull(utcSec) {
  const ms = (Number(utcSec) > 0 ? Number(utcSec) * 1000 : Date.now()) + 7 * 3600 * 1000;
  const d = new Date(ms);
  const mm = String(d.getUTCMonth() + 1).padStart(2, "0");
  const dd = String(d.getUTCDate()).padStart(2, "0");
  const hh = String(d.getUTCHours()).padStart(2, "0");
  const mi = String(d.getUTCMinutes()).padStart(2, "0");
  return `${dd}/${mm} ${hh}:${mi} WIB`;
}

function computeEma(values, period) {
  const out = new Array(values.length).fill(null);
  if (values.length === 0) return out;
  const k = 2 / (period + 1);
  let ema = values[0];
  out[0] = ema;
  for (let i = 1; i < values.length; i++) {
    ema = values[i] * k + ema * (1 - k);
    out[i] = ema;
  }
  return out;
}

function svgToPng(svg) {
  const resvg = new Resvg(svg, {
    fitTo: { mode: "width", value: 1200 },
    font: {
      loadSystemFonts: true,
      defaultFontFamily: "DejaVu Sans",
    },
  });
  return resvg.render().asPng();
}

/**
 * Render live Candlestick + EMA20/EMA50 + Volume + Entry/SL/TP overlay chart as PNG Buffer.
 */
function renderCandlestickChart({
  tf = "M5",
  symbol = "XAUUSD.r",
  candles = [],
  market = {},
  openPositions = [],
  highlightTrade = null,
}) {
  const W = 1200;
  const H = 700;
  const padL = 24;
  const padR = 96;
  const topHeader = 78;
  const plotTop = topHeader + 14;
  const plotBottom = H - 46;
  const plotW = W - padL - padR;
  const plotH = plotBottom - plotTop;
  const priceTop = plotTop + 8;
  const priceBottom = plotBottom - 8;
  const priceH = priceBottom - priceTop;

  const visibleCount = Math.min(65, candles.length);
  const startIdx = Math.max(0, candles.length - visibleCount);
  const vis = candles.slice(startIdx);

  if (vis.length < 2) {
    throw new Error("Not enough candle data");
  }

  let minP = Infinity;
  let maxP = -Infinity;
  for (let i = 0; i < vis.length; i++) {
    const [, , hi, lo] = vis[i];
    if (hi > maxP) maxP = hi;
    if (lo < minP) minP = lo;
  }

  // Include trade lines in visible Y range (clamped gently so chart never gets squished)
  const rawSpan = Math.max(1.0, maxP - minP);
  const overlayLines = [];
  const considerLevel = (price, label, color, dashed = true) => {
    const p = Number(price);
    if (!Number.isFinite(p) || p <= 0) return;
    if (Math.abs(p - (maxP + minP) / 2) <= rawSpan * 2.2) {
      if (p > maxP) maxP = p;
      if (p < minP) minP = p;
      overlayLines.push({ price: p, label, color, dashed });
    }
  };

  const fmtDiffPips = (fromPx, toPx, dir) => {
    const a = Number(fromPx);
    const b = Number(toPx);
    if (!Number.isFinite(a) || !Number.isFinite(b) || a <= 0 || b <= 0) return "";
    const isSell = String(dir || "").toUpperCase() === "SELL";
    const diff = isSell ? (a - b) * 10 : (b - a) * 10;
    return ` (${diff >= 0 ? "+" : ""}${diff.toFixed(1)}p)`;
  };

  if (highlightTrade) {
    const hlDir = highlightTrade.direction || (highlightTrade.tp > 0 && highlightTrade.entryPrice > 0
      ? (highlightTrade.tp >= highlightTrade.entryPrice ? "BUY" : "SELL")
      : (highlightTrade.sl > 0 && highlightTrade.entryPrice > 0
          ? (highlightTrade.sl < highlightTrade.entryPrice ? "BUY" : "SELL")
          : "BUY"));
    considerLevel(highlightTrade.entryPrice, `ENTRY ${Number(highlightTrade.entryPrice).toFixed(2)}`, "#38BDF8", true);
    if (highlightTrade.sl > 0) {
      const slTag = fmtDiffPips(highlightTrade.entryPrice, highlightTrade.sl, hlDir);
      considerLevel(highlightTrade.sl, `SL ${Number(highlightTrade.sl).toFixed(2)}${slTag}`, "#F43F5E", true);
    }
    if (highlightTrade.tp > 0) {
      const tpTag = fmtDiffPips(highlightTrade.entryPrice, highlightTrade.tp, hlDir);
      considerLevel(highlightTrade.tp, `TP ${Number(highlightTrade.tp).toFixed(2)}${tpTag}`, "#10B981", true);
    }
    if (highlightTrade.closePrice > 0) {
      const clTag = fmtDiffPips(highlightTrade.entryPrice, highlightTrade.closePrice, hlDir);
      considerLevel(highlightTrade.closePrice, `CLOSE ${Number(highlightTrade.closePrice).toFixed(2)}${clTag}`, "#A855F7", false);
    }
  } else if (Array.isArray(openPositions) && openPositions.length > 0) {
    for (const pos of openPositions.slice(0, 2)) {
      const tag = `L${pos.layerIndex || 1}`;
      considerLevel(pos.openPrice, `${tag} ${pos.direction} ${Number(pos.openPrice).toFixed(2)}`, "#38BDF8", true);
      if (pos.sl > 0) {
        const slTag = fmtDiffPips(pos.openPrice, pos.sl, pos.direction);
        considerLevel(pos.sl, `${tag} ${pos.slProtected ? "SL+" : "SL"} ${Number(pos.sl).toFixed(2)}${slTag}`, pos.slProtected ? "#22C55E" : "#F43F5E", true);
      }
      if (pos.tp > 0) {
        const tpTag = fmtDiffPips(pos.openPrice, pos.tp, pos.direction);
        considerLevel(pos.tp, `${tag} TP ${Number(pos.tp).toFixed(2)}${tpTag}`, "#10B981", true);
      }
    }
  }

  const padRange = Math.max(0.5, (maxP - minP) * 0.08);
  minP -= padRange;
  maxP += padRange;
  const span = Math.max(0.5, maxP - minP);

  const yOf = (p) => priceTop + ((maxP - p) / span) * priceH;
  const stepX = plotW / vis.length;
  const xOf = (i) => padL + (i + 0.5) * stepX;
  const bodyW = Math.max(4, Math.min(11, stepX * 0.64));

  // Grid lines (6 horizontal price levels)
  const gridParts = [];
  const yTicks = 6;
  for (let t = 0; t <= yTicks; t++) {
    const p = minP + (span * t) / yTicks;
    const y = yOf(p);
    gridParts.push(`<line x1="${padL}" y1="${y.toFixed(1)}" x2="${W - padR}" y2="${y.toFixed(1)}" stroke="#1E293B" stroke-width="1"/>`);
    gridParts.push(`<text x="${W - padR + 8}" y="${(y + 4).toFixed(1)}" fill="#94A3B8" font-size="12" font-family="DejaVu Sans Mono">${p.toFixed(2)}</text>`);
  }

  // Vertical time grid
  const xEvery = Math.max(1, Math.floor(vis.length / 7));
  for (let i = 0; i < vis.length; i += xEvery) {
    const x = xOf(i);
    gridParts.push(`<line x1="${x.toFixed(1)}" y1="${plotTop}" x2="${x.toFixed(1)}" y2="${plotBottom}" stroke="#162032" stroke-width="1"/>`);
    gridParts.push(`<text x="${x.toFixed(1)}" y="${H - 18}" text-anchor="middle" fill="#64748B" font-size="11" font-family="DejaVu Sans Mono">${fmtWibHm(vis[i][0])}</text>`);
  }

  // Candlesticks
  const candleParts = [];
  for (let i = 0; i < vis.length; i++) {
    const [, o, h, l, c] = vis[i];
    const x = xOf(i);
    const bull = c >= o;
    const col = bull ? "#10B981" : "#F43F5E";

    const yh = yOf(h);
    const yl = yOf(l);
    const yo = yOf(o);
    const yc = yOf(c);
    const topB = Math.min(yo, yc);
    const hB = Math.max(1.5, Math.abs(yc - yo));
    candleParts.push(`<line x1="${x.toFixed(1)}" y1="${yh.toFixed(1)}" x2="${x.toFixed(1)}" y2="${yl.toFixed(1)}" stroke="${col}" stroke-width="1.5"/>`);
    candleParts.push(
      `<rect x="${(x - bodyW / 2).toFixed(1)}" y="${topB.toFixed(1)}" width="${bodyW.toFixed(1)}" height="${hB.toFixed(1)}" fill="${col}" rx="1"/>`
    );
  }

  // Live current price line
  const lastClose = Number(market.bid || vis[vis.length - 1][4]);
  const lastY = yOf(lastClose);

  // Overlay trade lines
  const overlaySvg = overlayLines
    .map((ov) => {
      const y = yOf(ov.price);
      const dash = ov.dashed ? 'stroke-dasharray="6,4"' : "";
      return `
        <line x1="${padL}" y1="${y.toFixed(1)}" x2="${W - padR}" y2="${y.toFixed(1)}" stroke="${ov.color}" stroke-width="1.6" ${dash}/>
        <rect x="${padL + 8}" y="${(y - 19).toFixed(1)}" width="${Math.max(106, ov.label.length * 7.6 + 14).toFixed(0)}" height="18" rx="4" fill="${ov.color}" fill-opacity="0.92"/>
        <text x="${padL + 15}" y="${(y - 6).toFixed(1)}" fill="#0B101B" font-size="11" font-weight="bold" font-family="DejaVu Sans Mono">${escXml(ov.label)}</text>
      `;
    })
    .join("");

  const trend = String(market.trend || "NEUTRAL").toUpperCase();
  const trendColor = trend === "BULL" ? "#10B981" : trend === "BEAR" ? "#F43F5E" : "#94A3B8";
  const spreadStr = market.spreadPips != null ? `${Number(market.spreadPips).toFixed(1)}p` : "-";
  const adxStr = market.adx != null ? Number(market.adx).toFixed(1) : "-";
  const rsiStr = market.rsi != null ? Number(market.rsi).toFixed(1) : "-";
  const sessStr = market.session || "-";

  const svg = `<?xml version="1.0" encoding="UTF-8"?>
<svg xmlns="http://www.w3.org/2000/svg" width="${W}" height="${H}" viewBox="0 0 ${W} ${H}">
  <rect width="${W}" height="${H}" fill="#0A0F1A"/>
  <!-- Top Header Bar -->
  <rect x="0" y="0" width="${W}" height="${topHeader}" fill="#0F172A"/>
  <line x1="0" y1="${topHeader}" x2="${W}" y2="${topHeader}" stroke="#1E293B" stroke-width="1"/>

  <text x="24" y="34" fill="#F8FAFC" font-size="22" font-weight="bold" font-family="DejaVu Sans">${escXml(symbol)}</text>
  <rect x="200" y="15" width="54" height="24" rx="6" fill="#1E293B" stroke="#38BDF8" stroke-width="1"/>
  <text x="227" y="32" text-anchor="middle" fill="#38BDF8" font-size="13" font-weight="bold" font-family="DejaVu Sans Mono">${escXml(tf)}</text>

  <rect x="264" y="15" width="96" height="24" rx="6" fill="${trendColor}" fill-opacity="0.18" stroke="${trendColor}" stroke-width="1"/>
  <text x="312" y="32" text-anchor="middle" fill="${trendColor}" font-size="12" font-weight="bold" font-family="DejaVu Sans Mono">H1 ${escXml(trend)}</text>

  <rect x="370" y="15" width="128" height="24" rx="6" fill="#1E293B"/>
  <text x="434" y="32" text-anchor="middle" fill="#E2E8F0" font-size="12" font-weight="bold" font-family="DejaVu Sans">PURE EA V6.1</text>

  <text x="24" y="60" fill="#94A3B8" font-size="13" font-family="DejaVu Sans Mono">
    Bid: ${lastClose.toFixed(2)}  |  Spread: ${escXml(spreadStr)}  |  Sesi: ${escXml(sessStr)}
  </text>

  <!-- Timestamp top-right -->
  <text x="${W - 24}" y="60" text-anchor="end" fill="#64748B" font-size="12" font-family="DejaVu Sans Mono">${escXml(fmtWibFull(market.updatedAtUtc))}</text>

  <!-- Chart Frame -->
  <rect x="${padL}" y="${plotTop}" width="${plotW}" height="${plotH}" fill="#0D1424" stroke="#1E293B" stroke-width="1" rx="6"/>

  <!-- Grid -->
  ${gridParts.join("\n  ")}

  <!-- Candles -->
  ${candleParts.join("\n  ")}

  <!-- Live Price Line & Tag -->
  <line x1="${padL}" y1="${lastY.toFixed(1)}" x2="${W - padR}" y2="${lastY.toFixed(1)}" stroke="#E2E8F0" stroke-width="1" stroke-dasharray="3,3" stroke-opacity="0.65"/>
  <rect x="${W - padR + 2}" y="${(lastY - 11).toFixed(1)}" width="86" height="22" rx="4" fill="#38BDF8"/>
  <text x="${W - padR + 45}" y="${(lastY + 4).toFixed(1)}" text-anchor="middle" fill="#0A0F1A" font-size="12" font-weight="bold" font-family="DejaVu Sans Mono">${lastClose.toFixed(2)}</text>

  <!-- Trade Overlays -->
  ${overlaySvg}
</svg>`;

  return svgToPng(svg);
}

/**
 * Render Equity Curve + Per-Trade R-Multiple Bar Chart + KPI Strip as PNG Buffer.
 */
function renderEquityChart({ rows = [], balance = 0, equity = 0 }) {
  const W = 1200;
  const H = 720;

  const wins = rows.filter((r) => r.netPl > 0);
  const losses = rows.filter((r) => r.netPl <= 0);
  const grossWin = wins.reduce((a, b) => a + b.netPl, 0);
  const grossLoss = Math.abs(losses.reduce((a, b) => a + b.netPl, 0));
  const netPl = grossWin - grossLoss;
  const wr = rows.length > 0 ? (wins.length / rows.length) * 100 : 0;
  const pf = grossLoss > 0 ? grossWin / grossLoss : grossWin > 0 ? 99.9 : 0;
  const avgW = wins.length > 0 ? grossWin / wins.length : 0;
  const avgL = losses.length > 0 ? grossLoss / losses.length : 0;

  // Build cumulative equity curve points (starts at 0)
  const curve = [0];
  let cum = 0;
  for (const r of rows) {
    cum += r.netPl;
    curve.push(cum);
  }

  const padL = 78;
  const padR = 32;
  const eqTop = 170;
  const eqBottom = 450;
  const eqW = W - padL - padR;
  const eqH = eqBottom - eqTop;

  let minC = Math.min(0, ...curve);
  let maxC = Math.max(0, ...curve);
  const cPad = Math.max(15, (maxC - minC) * 0.12);
  minC -= cPad;
  maxC += cPad;
  const cSpan = Math.max(1, maxC - minC);

  const yEq = (v) => eqTop + ((maxC - v) / cSpan) * eqH;
  const xEq = (i) => padL + (curve.length > 1 ? (i / (curve.length - 1)) * eqW : eqW / 2);

  const lineColor = netPl >= 0 ? "#10B981" : "#F43F5E";
  const curvePath = curve.map((v, i) => `${i === 0 ? "M" : "L"}${xEq(i).toFixed(1)},${yEq(v).toFixed(1)}`).join(" ");
  const zeroY = yEq(0);
  const areaPath = `${curvePath} L${xEq(curve.length - 1).toFixed(1)},${zeroY.toFixed(1)} L${xEq(0).toFixed(1)},${zeroY.toFixed(1)} Z`;

  // Equity grid
  const eqGrid = [];
  for (let t = 0; t <= 4; t++) {
    const val = minC + (cSpan * t) / 4;
    const y = yEq(val);
    eqGrid.push(`<line x1="${padL}" y1="${y.toFixed(1)}" x2="${W - padR}" y2="${y.toFixed(1)}" stroke="#1E293B" stroke-width="1"/>`);
    eqGrid.push(`<text x="${padL - 10}" y="${(y + 4).toFixed(1)}" text-anchor="end" fill="#94A3B8" font-size="11" font-family="DejaVu Sans Mono">${val >= 0 ? "+" : ""}${val.toFixed(0)}</text>`);
  }

  // R-multiple bar chart (bottom panel)
  const barTop = 505;
  const barBottom = 675;
  const barH = barBottom - barTop;
  const recentR = rows.slice(-40);
  const maxAbsR = Math.max(1.5, ...recentR.map((r) => Math.abs(r.rMult || 0)));
  const yR = (v) => barTop + ((maxAbsR - v) / (2 * maxAbsR)) * barH;
  const zeroRY = yR(0);
  const barStep = recentR.length > 0 ? eqW / recentR.length : eqW;
  const bw = Math.max(6, Math.min(22, barStep * 0.68));

  const rBars = recentR
    .map((r, i) => {
      const rv = Number(r.rMult || 0);
      const x = padL + (i + 0.5) * barStep - bw / 2;
      const y1 = yR(rv);
      const top = Math.min(y1, zeroRY);
      const h = Math.max(2, Math.abs(y1 - zeroRY));
      const col = rv >= 0 ? "#10B981" : "#F43F5E";
      return `<rect x="${x.toFixed(1)}" y="${top.toFixed(1)}" width="${bw.toFixed(1)}" height="${h.toFixed(1)}" fill="${col}" rx="2"/>`;
    })
    .join("\n  ");

  const cardW = 272;
  const cardY = 66;
  const cardH = 74;
  const cards = [
    {
      title: "NET P/L (USC)",
      val: `${netPl >= 0 ? "+" : ""}${netPl.toFixed(2)}`,
      sub: `Bal ${Number(balance).toFixed(2)} | Eq ${Number(equity).toFixed(2)}`,
      col: lineColor,
    },
    {
      title: "WIN RATE",
      val: `${wr.toFixed(1)}%`,
      sub: `${wins.length} Win / ${losses.length} Loss (${rows.length} Total)`,
      col: wr >= 50 ? "#10B981" : "#F59E0B",
    },
    {
      title: "PROFIT FACTOR",
      val: `${pf.toFixed(2)}x`,
      sub: `Gross +${grossWin.toFixed(1)} / -${grossLoss.toFixed(1)}`,
      col: pf >= 1.2 ? "#10B981" : "#F43F5E",
    },
    {
      title: "AVG WIN / AVG LOSS",
      val: `+${avgW.toFixed(1)} / -${avgL.toFixed(1)}`,
      sub: `Payoff Ratio: ${avgL > 0 ? (avgW / avgL).toFixed(2) : "—"}x`,
      col: "#38BDF8",
    },
  ];

  const cardsSvg = cards
    .map((c, idx) => {
      const x = 24 + idx * (cardW + 21);
      return `
        <rect x="${x}" y="${cardY}" width="${cardW}" height="${cardH}" rx="10" fill="#111827" stroke="#1E293B" stroke-width="1"/>
        <text x="${x + 16}" y="${cardY + 22}" fill="#64748B" font-size="11" font-weight="bold" font-family="DejaVu Sans">${escXml(c.title)}</text>
        <text x="${x + 16}" y="${cardY + 47}" fill="${c.col}" font-size="22" font-weight="bold" font-family="DejaVu Sans Mono">${escXml(c.val)}</text>
        <text x="${x + 16}" y="${cardY + 65}" fill="#94A3B8" font-size="11" font-family="DejaVu Sans">${escXml(c.sub)}</text>
      `;
    })
    .join("\n");

  const lastX = xEq(curve.length - 1);
  const lastY = yEq(curve[curve.length - 1]);

  const svg = `<?xml version="1.0" encoding="UTF-8"?>
<svg xmlns="http://www.w3.org/2000/svg" width="${W}" height="${H}" viewBox="0 0 ${W} ${H}">
  <defs>
    <linearGradient id="eqGrad" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="${lineColor}" stop-opacity="0.32"/>
      <stop offset="100%" stop-color="${lineColor}" stop-opacity="0.02"/>
    </linearGradient>
  </defs>
  <rect width="${W}" height="${H}" fill="#0A0F1A"/>

  <!-- Header -->
  <text x="24" y="38" fill="#F8FAFC" font-size="21" font-weight="bold" font-family="DejaVu Sans">QUANT-STACK V6.1 PURE EA — PERFORMANCE DASHBOARD</text>
  <text x="${W - 24}" y="38" text-anchor="end" fill="#64748B" font-size="12" font-family="DejaVu Sans Mono">${escXml(fmtWibFull(Date.now() / 1000))}</text>

  <!-- KPI Cards -->
  ${cardsSvg}

  <!-- Equity Curve Panel -->
  <text x="${padL}" y="${eqTop - 10}" fill="#CBD5E1" font-size="13" font-weight="bold" font-family="DejaVu Sans">CUMULATIVE P/L CURVE (USC)</text>
  <rect x="${padL}" y="${eqTop}" width="${eqW}" height="${eqH}" rx="8" fill="#0D1424" stroke="#1E293B" stroke-width="1"/>
  ${eqGrid.join("\n  ")}
  <line x1="${padL}" y1="${zeroY.toFixed(1)}" x2="${W - padR}" y2="${zeroY.toFixed(1)}" stroke="#475569" stroke-width="1.2" stroke-dasharray="5,4"/>
  <path d="${areaPath}" fill="url(#eqGrad)"/>
  <path d="${curvePath}" fill="none" stroke="${lineColor}" stroke-width="3" stroke-linejoin="round" stroke-linecap="round"/>
  <circle cx="${lastX.toFixed(1)}" cy="${lastY.toFixed(1)}" r="5" fill="${lineColor}" stroke="#F8FAFC" stroke-width="2"/>

  <!-- Per-Trade R-Multiple Panel -->
  <text x="${padL}" y="${barTop - 10}" fill="#CBD5E1" font-size="13" font-weight="bold" font-family="DejaVu Sans">PER-TRADE R-MULTIPLE (LAST ${recentR.length} DEALS)</text>
  <rect x="${padL}" y="${barTop}" width="${eqW}" height="${barH}" rx="8" fill="#0D1424" stroke="#1E293B" stroke-width="1"/>
  <line x1="${padL}" y1="${zeroRY.toFixed(1)}" x2="${W - padR}" y2="${zeroRY.toFixed(1)}" stroke="#475569" stroke-width="1.2"/>
  <text x="${padL - 10}" y="${(barTop + 14).toFixed(1)}" text-anchor="end" fill="#10B981" font-size="11" font-family="DejaVu Sans Mono">+${maxAbsR.toFixed(1)}R</text>
  <text x="${padL - 10}" y="${(zeroRY + 4).toFixed(1)}" text-anchor="end" fill="#94A3B8" font-size="11" font-family="DejaVu Sans Mono">0.0R</text>
  <text x="${padL - 10}" y="${(barBottom - 4).toFixed(1)}" text-anchor="end" fill="#F43F5E" font-size="11" font-family="DejaVu Sans Mono">-${maxAbsR.toFixed(1)}R</text>
  ${rBars}
</svg>`;

  return svgToPng(svg);
}

module.exports = {
  renderCandlestickChart,
  renderEquityChart,
};
