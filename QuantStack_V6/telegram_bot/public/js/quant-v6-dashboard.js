(function () {
  "use strict";

  const TIMEFRAMES = ["M1", "M5", "M15", "M30", "H1", "H4"];
  const TF_SECONDS = { M1: 60, M5: 300, M15: 900, M30: 1800, H1: 3600, H4: 14400 };
  const CHART_STYLES = [
    { id: "candles", label: "Candles" },
    { id: "hollow", label: "Hollow" },
    { id: "area", label: "Area" },
  ];
  const PERIODS = [
    { id: "today", label: "Today" },
    { id: "7d", label: "7D" },
    { id: "30d", label: "30D" },
    { id: "all", label: "All" },
  ];
  const SUBTABS = [
    { id: "live", label: "Live" },
    { id: "history", label: "Riwayat" },
    { id: "settings", label: "Pengaturan" },
  ];
  const TIMEZONES = ["WIB", "UTC", "BROKER"];
  const STRATEGIES = [
    "Telegram Copier",
  ];
  const SESSIONS = ["ASIA", "LONDON", "LDN_NY_OVERLAP", "NEW_YORK"];

  const state = {
    mounted: false,
    rootEl: null,
    helpers: null,
    pair: "xau",
    subtab: "live",
    period: "all",
    customDays: "",
    customFrom: "",
    customTo: "",
    entryGroupMode: "daily",
    entryCustomFrom: "",
    entryCustomTo: "",
    tz: "WIB",
    tf: "M15",
    chartStyle: "candles",
    chartFullscreen: false,
    overlays: {
      ema20: false,
      ema50: false,
      ema200: false,
      rsi14: false,
      volume: false,
      lines: true,
    },
    overview: null,
    candlesData: null,
    mlData: null,
    systemData: null,
    journalData: null,
    journalFilter: {
      search: "",
      strategy: "",
      session: "",
      result: "",
      from: "",
      to: "",
      page: 1,
      pageSize: 25,
    },
    expandedTradeId: null,
    searchDebounce: null,
    es: null,
    candleTimer: null,
    auxTimer: null,
    clockTimer: null,
    resizeObserver: null,
    mainChart: null,
    candleSeries: null,
    areaSeries: null,
    volumeSeries: null,
    ema20Series: null,
    ema50Series: null,
    ema200Series: null,
    rsiChart: null,
    rsiSeries: null,
    priceLines: [],
    bidPriceLine: null,
    askPriceLine: null,
    equityChart: null,
    equitySeries: null,
  };

  function esc(v) {
    return String(v ?? "")
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;")
      .replace(/'/g, "&#39;");
  }

  function fmtStrategyLabel(s) {
    const v = String(s || "");
    if (v === "Telegram Copier") return "TG Copier (G1/G2)";
    if (v === "M5 Fast Scalp") return "Pure EA · M5 Fast Scalp (S24)";
    if (v === "M1 Trend Swing") return "Pure EA · M1 Trend Swing (S25)";
    if (v === "EMA Ribbon PB") return "Pure EA · EMA Ribbon PB (S02)";
    if (v === "Strong PB HH") return "Pure EA · Strong PB HH (S12)";
    if (v === "Strong Engulfing") return "Pure EA · Strong Engulf (S16)";
    if (v === "M5 Swing PB") return "Pure EA · M5 Swing PB (S18)";
    if (v === "Breakout") return "Pure EA · Breakout (PB_A)";
    if (v === "Trend Following") return "Pure EA · Trend Pullback (PB_B)";
    if (v === "Fibo Retrace & Ext") return "Pure EA · Fibo Retrace (PB_F)";
    if (v === "SNR Bounce") return "Pure EA · SNR Bounce (PB_G)";
    return v;
  }

  function fmtReasonLabel(reason) {
    let s = String(reason || "");
    if (!s) return s;
    s = s.replace(/Sinyal\s+Telegram\s*\[(?:\[[^\]]*\]|[^\]])*\]\s*/gi, "QuantStack V6 ");
    s = s.replace(/Sinyal\s+Telegram\b/gi, "QuantStack V6");
    s = s.replace(/\(\s*TG_SIGNAL_COPIER\s*\)/gi, "(Auto Trade)");
    s = s.replace(/\bTG_SIGNAL_COPIER\b/gi, "Auto Trade");
    s = s.replace(/\bMode\s+COPIER\b/gi, "Mode AUTO");
    s = s.replace(/\bTelegram\s+Copier\b/gi, "Auto Trade");
    s = s.replace(/\bTG\s*Copier\b/gi, "Auto Trade");
    s = s.replace(/\bTelegram\b/gi, "Signal");
    return s.replace(/\s{2,}/g, " ").trim();
  }

  function num(v, fallback = 0) {
    const n = Number(v);
    return Number.isFinite(n) ? n : fallback;
  }

  function fmtMoney(v, currency = "USD", signed = false) {
    const n = num(v, 0);
    const abs = Math.abs(n).toLocaleString("en-US", {
      minimumFractionDigits: 2,
      maximumFractionDigits: 2,
    });
    const sign = n < 0 ? "-" : signed && n > 0 ? "+" : "";
    return `${sign}${abs} ${currency}`;
  }

  function fmtNum(v, digits = 2, signed = false) {
    if (v === null || v === undefined || !Number.isFinite(Number(v))) return "-";
    const n = Number(v);
    const sign = signed && n > 0 ? "+" : "";
    return `${sign}${n.toFixed(digits)}`;
  }

  function tagClass(status) {
    const s = String(status || "").toUpperCase();
    if (s.includes("LIVE")) return "live";
    if (s.includes("HIST") || s.includes("SIM")) return "historical";
    return "unavailable";
  }

  function dotClass(ok, warn = false) {
    if (ok) return "good";
    return warn ? "warn" : "bad";
  }

  function formatUtcTime(utcSec, tz = "WIB", serverOffsetSec = 7200) {
    const baseMs = utcSec ? utcSec * 1000 : Date.now();
    let offsetMs = 7 * 3600 * 1000;
    if (tz === "UTC") offsetMs = 0;
    else if (tz === "BROKER") offsetMs = num(serverOffsetSec, 7200) * 1000;
    const d = new Date(baseMs + offsetMs);
    const hh = String(d.getUTCHours()).padStart(2, "0");
    const mm = String(d.getUTCMinutes()).padStart(2, "0");
    const ss = String(d.getUTCSeconds()).padStart(2, "0");
    return `${hh}:${mm}:${ss}`;
  }

  function formatUtcDateTime(utcSec, tz = "WIB", serverOffsetSec = 7200) {
    if (!utcSec) return "-";
    let offsetMs = 7 * 3600 * 1000;
    if (tz === "UTC") offsetMs = 0;
    else if (tz === "BROKER") offsetMs = num(serverOffsetSec, 7200) * 1000;
    const d = new Date(utcSec * 1000 + offsetMs);
    const yr = d.getUTCFullYear();
    const mo = String(d.getUTCMonth() + 1).padStart(2, "0");
    const dy = String(d.getUTCDate()).padStart(2, "0");
    const hh = String(d.getUTCHours()).padStart(2, "0");
    const mm = String(d.getUTCMinutes()).padStart(2, "0");
    return `${yr}-${mo}-${dy} ${hh}:${mm}`;
  }

  async function apiGet(path) {
    if (state.helpers && typeof state.helpers.api === "function") {
      return state.helpers.api(path);
    }
    const res = await fetch(path, { credentials: "same-origin" });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    return res.json();
  }

  async function apiPost(path, body) {
    if (state.helpers && typeof state.helpers.apiPost === "function") {
      return state.helpers.apiPost(path, body);
    }
    const res = await fetch(path, {
      method: "POST",
      credentials: "same-origin",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(body || {}),
    });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    return res.json();
  }

  /* ---------------- Section A: Compact Command Topbar ---------------- */
  function renderTopBarHtml(ov) {
    const meta = ov?.meta || {};
    const acct = meta.account || {};
    const rt = ov?.runtimeConfig || {};
    const sysOnline = Boolean(meta.online);
    const eaOnline = meta.eaStatus === "ONLINE";
    const eaPaused = Boolean(rt.pauseEa);
    const tgOn = !eaPaused && rt.tgCopierEnabled !== false;
    const pureEaOn = !eaPaused && rt.pureEaEnabled !== false;
    const localClock = formatUtcTime(null, "WIB", meta.serverOffsetSec);

    return `
      <header class="qs6-topbar">
        <div class="qs6-brand-group">
          <div class="qs6-brand-mark qs6-mono">QS</div>
          <div class="qs6-brand-title">
            <div class="qs6-brand-row">
              <strong>QUANTSTACK V6</strong>
              <span class="qs6-tag ${sysOnline ? "live" : "unavailable"}">${sysOnline ? "ONLINE" : "OFFLINE"}</span>
            </div>
            <span class="qs6-mono">${esc(meta.symbol || "XAUUSD")} · #${esc(acct.login || "-")} · ${esc(acct.server || "MT5")}</span>
          </div>
        </div>

        <div class="qs6-status-strip">
          <div class="qs6-pill">
            <span class="qs6-dot ${tgOn ? "good" : "warn"}"></span>
            <span class="qs6-pill-label">TG COPIER</span>
            <strong class="qs6-mono">${tgOn ? "AKTIF" : "OFF"}</strong>
          </div>
          <div class="qs6-pill">
            <span class="qs6-dot ${pureEaOn ? "good" : "warn"}"></span>
            <span class="qs6-pill-label">PURE EA (XAU)</span>
            <strong class="qs6-mono">${pureEaOn ? "AKTIF" : "OFF"}</strong>
          </div>
          <div class="qs6-pill">
            <span class="qs6-dot ${eaOnline ? "good" : "bad"}"></span>
            <span class="qs6-pill-label">MT5</span>
            <strong class="qs6-mono">${esc(meta.eaStatus || "OFFLINE")}</strong>
          </div>
          <div class="qs6-pill qs6-mono" id="qs6-clock-pill">
            <span class="qs6-pill-label">WIB</span>
            <strong id="qs6-live-clock">${esc(localClock)}</strong>
          </div>
        </div>

        <div class="qs6-top-actions">
          <button
            type="button"
            class="qs6-btn qs6-bot-power-btn ${eaPaused ? "is-paused" : "is-running"}"
            data-action="toggle-bot-power"
            data-paused="${eaPaused ? "1" : "0"}"
            title="${eaPaused ? "Bot sedang PAUSED. Klik untuk mengaktifkan kembali." : "Bot sedang AKTIF. Klik untuk menjeda entry baru."}"
          >
            <span class="qs6-dot ${eaPaused ? "bad" : "good"}"></span>
            <span>${eaPaused ? "Bot MATI · Hidupkan" : "Bot AKTIF · Matikan"}</span>
          </button>
          <div class="qs6-seg-group" aria-label="Filter Periode">
            ${PERIODS.map(
              (p) =>
                `<button type="button" class="qs6-seg-btn ${state.period === p.id ? "active" : ""}" data-action="period" data-period="${p.id}">${p.label}</button>`,
            ).join("")}
          </div>
          <button type="button" class="qs6-btn" data-action="refresh">Segarkan</button>
        </div>
      </header>
    `;
  }

  function renderGuardBannerHtml(ov) {
    const risk = ov?.risk || {};
    const eaPaused = Boolean(ov?.runtimeConfig?.pauseEa);
    const banners = [];
    if (eaPaused) {
      banners.push(`
        <div class="qs6-guard-banner is-paused">
          <div>
            <strong>BOT DIMATIKAN (PAUSED):</strong> Entry baru dihentikan sementara. Posisi yang sudah terbuka tetap dikelola SL/TP/Trailing oleh EA.
          </div>
          <button type="button" class="qs6-btn qs6-bot-power-btn is-paused" data-action="toggle-bot-power" data-paused="1">
            <span class="qs6-dot good"></span>
            <span>Hidupkan Bot</span>
          </button>
        </div>
      `);
    }
    if (risk.minLotRejectorWarning || risk.equityProtectionActive) {
      const msg = risk.minLotRejectorDetail || `Guard aktif: ${risk.guardMessage || "PROTECTION"}`;
      banners.push(`
        <div class="qs6-guard-banner">
          <div>
            <strong>RISK GUARD ACTIVE:</strong> ${esc(msg)}
          </div>
          <span class="qs6-tag historical">PROTECTION</span>
        </div>
      `);
    }
    return banners.join("");
  }

  /* ---------------- Section B: Compact 5-Card KPI Ribbon ---------------- */
  function renderPerfHtml(ov) {
    const perf = ov?.performance || {};
    const acct = ov?.meta?.account || {};
    const ccy = acct.currency || "USD";
    const net = num(perf.netProfit, 0);
    const netCls = net > 0 ? "pos" : net < 0 ? "neg" : "";
    const today = num(perf.todayPL, 0);
    const todayCls = today > 0 ? "pos" : today < 0 ? "neg" : "";
    const flt = num(perf.floatingPL, 0);
    const fltCls = flt > 0 ? "pos" : flt < 0 ? "neg" : "";
    const openCount = ov?.eaIntelligence?.openPositionsCount ?? 0;

    return `
      <div class="qs6-kpi-matrix cols-5">
        <div class="qs6-kpi-cell">
          <span class="qs6-kpi-title">Equity</span>
          <strong class="qs6-kpi-val qs6-mono" id="qs6-val-equity">${esc(fmtMoney(perf.equity, ccy))}</strong>
          <span class="qs6-kpi-sub qs6-mono">Bal: <span id="qs6-val-balance">${esc(fmtMoney(perf.balance, ccy))}</span></span>
        </div>
        <div class="qs6-kpi-cell">
          <span class="qs6-kpi-title">Floating P/L</span>
          <strong class="qs6-kpi-val qs6-mono ${fltCls}" id="qs6-val-float">${esc(fmtMoney(flt, ccy, true))}</strong>
          <span class="qs6-kpi-sub qs6-mono" id="qs6-val-open-sub">${esc(openCount)} posisi aktif</span>
        </div>
        <div class="qs6-kpi-cell">
          <span class="qs6-kpi-title">Today P/L</span>
          <strong class="qs6-kpi-val qs6-mono ${todayCls}" id="qs6-val-todaypl">${esc(fmtMoney(today, ccy, true))}</strong>
          <span class="qs6-kpi-sub qs6-mono" id="qs6-val-daily-sub">${esc(perf.todayEntries ?? 0)} trade hari ini</span>
        </div>
        <div class="qs6-kpi-cell">
          <span class="qs6-kpi-title">Net Profit (${esc(state.period.toUpperCase())})</span>
          <strong class="qs6-kpi-val qs6-mono ${netCls}" id="qs6-val-netprofit">${esc(fmtMoney(net, ccy, true))}</strong>
          <span class="qs6-kpi-sub qs6-mono"><span id="qs6-val-wl">${esc(perf.wins ?? 0)}W / ${esc(perf.losses ?? 0)}L</span> · <span id="qs6-val-winrate">${esc(fmtNum(perf.winRate, 1))}%</span></span>
        </div>
        <div class="qs6-kpi-cell">
          <span class="qs6-kpi-title">Drawdown</span>
          <strong class="qs6-kpi-val qs6-mono ${num(perf.currentDrawdownPct, 0) > 3 ? "neg" : ""}" id="qs6-val-dd">${esc(fmtNum(perf.currentDrawdownPct, 2))}%</strong>
          <span class="qs6-kpi-sub qs6-mono">Max DD <span id="qs6-val-maxdd">${esc(fmtNum(perf.maxDrawdownPct, 2))}%</span></span>
        </div>
      </div>
    `;
  }

  /* ---------------- Sub-Tab Navigation Dock ---------------- */
  function getSubNavBadges(ov, _ml, jRes) {
    const openCount = num(ov?.eaIntelligence?.openPositionsCount, 0);
    const jTotal = jRes?.total ?? ov?.performance?.totalTrades ?? 0;
    const rt = ov?.runtimeConfig || {};
    const lotFixed = num(rt.lotFixed ?? rt.lotTurbo ?? rt.lotNormal, 0.08);

    return {
      live: { text: openCount > 0 ? `${openCount} AKTIF` : "SIAP", cls: openCount > 0 ? "good" : "" },
      history: { text: `${jTotal}`, cls: "" },
      settings: { text: `${fmtNum(lotFixed, 2)} lot`, cls: "good" },
    };
  }

  function renderSubNavHtml(ov, _ml, jRes) {
    const badges = getSubNavBadges(ov, _ml, jRes);
    const mkt = ov?.market || {};
    const digits = num(mkt.digits, 2);

    return `
      <div class="qs6-bezel-shell qs6-subnav-shell">
        <nav class="qs6-subnav" aria-label="Navigasi QuantStack V6">
          <div class="qs6-subnav-tabs" role="tablist">
            ${SUBTABS.map((t) => {
              const b = badges[t.id] || { text: "", cls: "" };
              const isAct = state.subtab === t.id;
              return `
                <button
                  type="button"
                  role="tab"
                  aria-selected="${isAct ? "true" : "false"}"
                  class="qs6-subnav-btn ${isAct ? "active" : ""}"
                  data-action="subtab"
                  data-subtab="${t.id}"
                >
                  <span>${esc(t.label)}</span>
                  <span class="qs6-subnav-badge qs6-mono ${b.cls}" id="qs6-nav-badge-${t.id}">${esc(b.text)}</span>
                </button>
              `;
            }).join("")}
          </div>

          <div class="qs6-subnav-ticker qs6-mono">
            <span class="qs6-subnav-ticker-item">
              <span class="qs6-pill-label">${esc(mkt.symbol || "XAUUSD")}</span>
              <strong style="color:var(--qs6-accent)" id="qs6-nav-bidask">${fmtNum(mkt.bid, digits)} / ${fmtNum(mkt.ask, digits)}</strong>
            </span>
          </div>
        </nav>
      </div>
    `;
  }

  /* ---------------- Cockpit Right Rail: Positions, 6-Gate & Daily Gear ---------------- */
  function renderDecisionExplainBoxHtml(ov) {
    const ea = ov?.eaIntelligence || {};
    const exp = ea.decisionExplain || {};
    const st = String(exp.state || "WAIT_SETUP").toUpperCase();
    const gates = Array.isArray(exp.gates) ? exp.gates : [];

    let boxCls = "";
    let stateLabel = "BELUM ENTRY · MENUNGGU SETUP";
    let chipCls = "warn";
    if (st === "ACTIVE_ENTRY") {
      boxCls = "is-active";
      stateLabel = "ENTRY AKTIF · POSISI TERBUKA";
      chipCls = "good";
    } else if (st === "BLOCKED_RISK" || st === "WAIT_REGIME" || st === "OFFLINE") {
      boxCls = "is-blocked";
      stateLabel = st === "BLOCKED_RISK" ? "DITAHAN RISK GUARD" : "MENUNGGU SINYAL TG";
      chipCls = "bad";
    } else if (st === "DAILY_LOCKED") {
      boxCls = "is-locked";
      stateLabel = "TARGET HARIAN TERKUNCI";
      chipCls = "good";
    } else if (st === "WAIT_SESSION") {
      stateLabel = "BELUM ENTRY · FILTER SESI";
      chipCls = "warn";
    } else if (st === "WAIT_COOLDOWN") {
      stateLabel = "BELUM ENTRY · COOLDOWN JEDA";
      chipCls = "warn";
    }

    const cleanSummary = (s) => String(s || "").replace(/^(PASS|WAIT|STANDBY|BLOCK|VETO|LOCKED|ACTIVE|EXECUTED):\s*/i, "");

    return `
      <div class="qs6-explain-box ${boxCls}">
        <div class="qs6-explain-top">
          <div style="display:flex;flex-wrap:wrap;align-items:center;gap:6px;">
            <span class="qs6-status-chip ${chipCls} qs6-mono">${esc(stateLabel)}</span>
            <span class="qs6-mono" style="font-size:10.5px;color:var(--qs6-muted);">Kode: <strong style="color:var(--qs6-text)">${esc(exp.gateCode || ea.signalStatus || "SCAN")}</strong></span>
          </div>
          ${
            num(exp.cooldownSec, 0) > 0
              ? `<span class="qs6-countdown-pill qs6-mono">Jeda ${Math.floor(num(exp.cooldownSec) / 60)}m ${num(exp.cooldownSec) % 60}s</span>`
              : `<span class="qs6-mono" style="font-size:10px;color:var(--qs6-muted);">Live 6-Gate</span>`
          }
        </div>
        <div class="qs6-explain-headline">${esc(exp.headline || `Memantau struktur pasar ${ov?.market?.symbol || "XAUUSD"}...`)}</div>
        ${exp.detail ? `<div class="qs6-explain-detail">${esc(exp.detail)}</div>` : ""}
        ${
          gates.length > 0
            ? `<div class="qs6-gates-grid">
                ${gates
                  .map((g) => {
                    const stKey = g.status || "wait";
                    const badgeTxt =
                      stKey === "pass"
                        ? "LOLOS"
                        : stKey === "active"
                          ? "AKTIF"
                          : stKey === "locked"
                            ? "LOCKED"
                            : stKey === "block"
                              ? "TAHAN"
                              : "TUNGGU";
                    return `
                      <div class="qs6-gate-card status-${esc(stKey)}" title="${esc(g.summary || "")}">
                        <div class="qs6-gate-head">
                          <span class="qs6-gate-title">${esc(g.label)}</span>
                          <span class="qs6-gate-badge ${esc(stKey)} qs6-mono">${badgeTxt}</span>
                        </div>
                        <div class="qs6-gate-summary">${esc(cleanSummary(g.summary))}</div>
                      </div>
                    `;
                  })
                  .join("")}
              </div>`
            : ""
        }
      </div>
    `;
  }

  function renderLiveOpenPositionsHtml(ov) {
    const ea = ov?.eaIntelligence || {};
    const openPos = Array.isArray(ea.openPositions) ? ea.openPositions : [];
    const pendOrds = Array.isArray(ea.pendingOrders) ? ea.pendingOrders : [];
    const srvOff = ov?.meta?.serverOffsetSec ?? 7200;
    const ccy = ov?.meta?.account?.currency || "USD";
    const digits = num(ov?.market?.digits, 2);
    const flt = num(ov?.performance?.floatingPL, 0);
    const fltClr = flt > 0 ? "var(--qs6-profit)" : flt < 0 ? "var(--qs6-loss)" : "var(--qs6-muted)";
    const totalLot = openPos.reduce((sum, p) => sum + num(p.volume, 0), 0);
    const lotCfg = num(ov?.runtimeConfig?.lotFixed ?? ov?.runtimeConfig?.lotTurbo ?? ov?.runtimeConfig?.lotNormal, 0.08);

    return `
      <section class="qs6-panel qs6-live-entries ${openPos.length > 0 || pendOrds.length > 0 ? "has-active" : ""}">
        <div class="qs6-panel-head">
          <div class="qs6-panel-title">
            <span class="qs6-dot ${openPos.length > 0 ? "good" : pendOrds.length > 0 ? "warn" : ea.running ? "good" : "bad"}"></span>
            <h2>Posisi Aktif (${openPos.length})${pendOrds.length > 0 ? ` · Pending (${pendOrds.length})` : ""}</h2>
          </div>
          <div class="qs6-pos-head-meta qs6-mono">
            ${
              openPos.length > 0
                ? `<span class="qs6-status-chip qs6-mono">Total ${fmtNum(totalLot, 2)} lot</span>
                   <strong style="font-size:12px;color:${fltClr};">${fmtMoney(flt, ccy, true)}</strong>`
                : `<span style="font-size:11px;color:var(--qs6-muted);font-weight:600;">Siap ${fmtNum(lotCfg, 2)} lot/layer</span>`
            }
          </div>
        </div>

        ${
          openPos.length > 0
            ? `<div class="qs6-pos-grid">
                ${openPos
                  .map((p) => {
                    const pl = num(p.profit, 0);
                    const plClr = pl > 0 ? "var(--qs6-profit)" : pl < 0 ? "var(--qs6-loss)" : "var(--qs6-muted)";
                    const isBuy = String(p.direction || "").toUpperCase() === "BUY";
                    const dirCls = isBuy ? "good" : "bad";
                    const openPx = num(p.openPrice, 0);
                    const curPx = num(p.currentPrice, 0);
                    const sl = num(p.sl, 0);
                    const tp = num(p.tp, 0);
                    const vol = num(p.volume, 0);
                    const fallbackPips =
                      openPx > 0 && curPx > 0 ? (isBuy ? (curPx - openPx) * 10 : (openPx - curPx) * 10) : 0;
                    const movedPips = Number.isFinite(Number(p.pips)) ? num(p.pips, fallbackPips) : fallbackPips;
                    const isProfitSide = movedPips >= 0;
                    const movedClr = movedPips > 0 ? "var(--qs6-profit)" : movedPips < 0 ? "var(--qs6-loss)" : "var(--qs6-text)";

                    const remTpPips = tp > 0 && curPx > 0 ? Math.max(0, (isBuy ? tp - curPx : curPx - tp) * 10) : null;
                    const totalTpPips = tp > 0 && openPx > 0 ? Math.max(0.1, (isBuy ? tp - openPx : openPx - tp) * 10) : null;
                    const tpPct =
                      isProfitSide && totalTpPips !== null
                        ? Math.max(0, Math.min(100, Math.round((movedPips / totalTpPips) * 100)))
                        : 0;

                    const remSlPips = sl > 0 && curPx > 0 ? Math.max(0, (isBuy ? curPx - sl : sl - curPx) * 10) : null;
                    const totalSlPips = sl > 0 && openPx > 0 ? Math.max(0.1, (isBuy ? openPx - sl : sl - openPx) * 10) : null;
                    const slPct =
                      !isProfitSide && totalSlPips !== null
                        ? Math.max(0, Math.min(100, Math.round((Math.abs(movedPips) / totalSlPips) * 100)))
                        : 0;

                    const proxText = isProfitSide
                      ? remTpPips !== null
                        ? `🎯 Dekat TP: <strong>${fmtNum(remTpPips, 1)} pips lagi</strong> (${tpPct}% ke TP)`
                        : "🎯 TP belum diset"
                      : remSlPips !== null
                        ? `🛑 Jarak ke SL: <strong>${fmtNum(remSlPips, 1)} pips lagi</strong> (${slPct}% ke SL)`
                        : "🛑 SL belum diset";
                    const proxSub = isProfitSide
                      ? remSlPips !== null
                        ? `${p.slProtected ? "Jarak SL+" : "Jarak SL"}: ${fmtNum(remSlPips, 1)}p`
                        : ""
                      : remTpPips !== null
                        ? `Ke TP: ${fmtNum(remTpPips, 1)}p`
                        : "";
                    const barPct = isProfitSide ? tpPct : slPct;
                    const barCls = isProfitSide ? "good" : slPct >= 70 ? "bad" : "warn";

                    const slSignedPips =
                      sl > 0 && openPx > 0 ? (isBuy ? (sl - openPx) * 10 : (openPx - sl) * 10) : null;
                    const tpSignedPips =
                      tp > 0 && openPx > 0 ? (isBuy ? (tp - openPx) * 10 : (openPx - tp) * 10) : null;
                    const slLabelWithPips =
                      sl > 0
                        ? `${fmtNum(sl, digits)}${slSignedPips !== null ? ` (${fmtNum(slSignedPips, 1, true)}p)` : ""}`
                        : "-";
                    const tpLabelWithPips =
                      tp > 0
                        ? `${fmtNum(tp, digits)}${tpSignedPips !== null ? ` (${fmtNum(tpSignedPips, 1, true)}p)` : ""}`
                        : "-";

                    return `
                      <div class="qs6-pos-card qs6-mono">
                        <div class="qs6-pos-top">
                          <div style="display:flex;align-items:center;gap:6px;flex-wrap:wrap;">
                            <strong>#${esc(p.ticket)}</strong>
                            <span style="font-size:10px;color:var(--qs6-muted)">${esc(p.layerRole || (p.layerIndex === 2 ? "L2 Runner" : "L1 TP1"))}</span>
                            <span class="qs6-status-chip ${dirCls}">${esc(p.direction)} ${fmtNum(vol, 2)} lot</span>
                            <span class="qs6-status-chip ${p.slProtected ? "good" : "warn"}">${p.slProtected ? "SL+ LOCKED" : "SL ARMED"}</span>
                          </div>
                          <div style="text-align:right;">
                            <strong style="font-size:13px;color:${plClr}">${fmtMoney(pl, ccy, true)}</strong>
                            <span style="font-size:10.5px;color:${movedClr};margin-left:4px;font-weight:700;">(${fmtNum(movedPips, 1, true)}p)</span>
                          </div>
                        </div>
                        <div class="qs6-pos-prices qs6-pos-prices-4">
                          <div><span>Jumlah Lot</span><strong>${fmtNum(vol, 2)} lot</strong></div>
                          <div><span>Entry &rarr; Now</span><strong>${fmtNum(openPx, digits)} &rarr; ${fmtNum(curPx, digits)}</strong></div>
                          <div><span>Jalan dari Entry</span><strong style="color:${movedClr}">${fmtNum(movedPips, 1, true)} pips</strong></div>
                          <div><span>SL / TP (Pips)</span><strong>${slLabelWithPips} / ${tpLabelWithPips}</strong></div>
                        </div>
                        <div class="qs6-pos-prox">
                          <div class="qs6-pos-prox-top">
                            <span style="color:${isProfitSide ? "var(--qs6-profit)" : "var(--qs6-loss)"}">${proxText}</span>
                            ${proxSub ? `<span class="qs6-muted">${esc(proxSub)}</span>` : ""}
                          </div>
                          <div class="qs6-bar-track"><div class="qs6-bar-fill ${barCls}" style="width:${barPct}%"></div></div>
                        </div>
                        <div class="qs6-pos-reason">
                          <strong>Alasan Entry:</strong> ${esc(fmtReasonLabel(p.entryReason || p.comment || "Setup Trend Pullback V6"))}
                        </div>
                      </div>
                    `;
                  })
                  .join("")}
              </div>`
            : pendOrds.length === 0
              ? `<div class="qs6-pos-empty-strip">
                  <span class="qs6-mono" style="color:var(--qs6-accent);font-weight:600;">0 POSISI TERBUKA</span>
                  <span>Menunggu sinyal entry berikutnya.</span>
                </div>`
              : ""
        }
        ${
          pendOrds.length > 0
            ? `<div class="qs6-subhead" style="margin-top:${openPos.length > 0 ? "12px" : "0"};">
                 <span>Pending Limit / Stop Orders (${pendOrds.length})</span>
                 <span class="qs6-mono" style="color:var(--qs6-warn);font-size:11px;">Menunggu harga menyentuh zona entry</span>
               </div>
               <div class="qs6-table-wrap">
                 <table class="qs6-table qs6-mono">
                   <thead><tr><th>Ticket</th><th>Type</th><th>Lot</th><th>Entry</th><th>SL / TP</th><th>Expiry</th></tr></thead>
                   <tbody>
                     ${pendOrds
                       .map((o) => {
                         const isB = String(o.direction || "").toUpperCase() === "BUY";
                         const op = num(o.openPrice, 0);
                         const slv = num(o.sl, 0);
                         const tpv = num(o.tp, 0);
                         const expStr = o.expirationUtc > 0 ? esc(formatUtcDateTime(o.expirationUtc, state.tz, srvOff)) : "GTC";
                         return `<tr>
                           <td>#${esc(o.ticket)}</td>
                           <td style="color:${isB ? "var(--qs6-profit)" : "var(--qs6-loss)"}">${esc(o.type || o.direction)}</td>
                           <td>${fmtNum(o.volume, 2)}</td>
                           <td>${fmtNum(op, digits)}</td>
                           <td>${slv > 0 ? fmtNum(slv, digits) : "-"} / ${tpv > 0 ? fmtNum(tpv, digits) : "-"}</td>
                           <td style="color:var(--qs6-muted)">${expStr}</td>
                         </tr>`;
                       })
                       .join("")}
                   </tbody>
                 </table>
               </div>`
            : ""
        }
      </section>
    `;
  }

  function renderCockpitGearSummaryHtml(ov) {
    const ea = ov?.eaIntelligence || {};
    const ccy = ov?.meta?.account?.currency || "USD";
    const srvOff = ov?.meta?.serverOffsetSec ?? 7200;

    const latestDec = Array.isArray(ea.recentDecisions) && ea.recentDecisions.length > 0 ? ea.recentDecisions[0] : null;
    const lastTrade = ea.lastExecutedTrade || null;
    if (!latestDec && !lastTrade) return "";

    return `
      <section class="qs6-panel qs6-cockpit-gear-card">
        <div class="qs6-panel-head">
          <div class="qs6-panel-title">
            <h2>Sinyal &amp; Trade Terakhir</h2>
          </div>
          <span class="qs6-status-chip good qs6-mono">${esc(ov?.meta?.symbol || "XAUUSD")}</span>
        </div>

        ${
          latestDec
            ? `<div class="qs6-decision-item">
                <div class="qs6-decision-item-top qs6-mono">
                  <span>
                    <strong style="color:${latestDec.direction === "BUY" ? "var(--qs6-profit)" : "var(--qs6-loss)"}">${esc(latestDec.direction)}</strong>
                    · ${esc(fmtStrategyLabel(latestDec.strategy))}
                  </span>
                  <span style="color:var(--qs6-muted)">Quality ${fmtNum(num(latestDec.mlProb, 0) * 100, 1)}% · ${esc(formatUtcDateTime(latestDec.decisionUtc, state.tz, srvOff))}</span>
                </div>
                <div class="qs6-decision-item-reason">${esc(latestDec.humanReason || latestDec.reasonDetail || "-")}</div>
              </div>`
            : `<div class="qs6-decision-item">
                <div class="qs6-decision-item-top qs6-mono">
                  <span>Trade Terakhir <strong>#${esc(lastTrade.positionId)}</strong> (${esc(lastTrade.direction)})</span>
                  <strong style="color:${num(lastTrade.netPL) >= 0 ? "var(--qs6-profit)" : "var(--qs6-loss)"}">${fmtMoney(lastTrade.netPL, ccy, true)}</strong>
                </div>
                <div class="qs6-decision-item-reason">${esc(fmtReasonLabel(lastTrade.entryReason || "-"))}</div>
              </div>`
        }
      </section>
    `;
  }

  /* ---------------- Section C: Market Overview & Candlestick ---------------- */
  function renderMarketSectionHtml(ov, candlesRes) {
    const mkt = ov?.market || {};
    const digits = num(mkt.digits, 2);
    const trend = mkt.trend || "NEUTRAL";
    const trendCls = trend === "BULL" ? "pos" : trend === "BEAR" ? "neg" : "accent";
    const vol = mkt.volatilityState || "NORMAL";
    const volCls = vol === "HIGH" ? "neg" : vol === "LOW" ? "accent" : "pos";
    const chartStatus = candlesRes?.dataStatus || mkt.dataStatus || "LIVE DATA";

    return `
      <section class="qs6-panel qs6-chart-panel ${state.chartFullscreen ? "is-fullscreen" : ""}" id="qs6-chart-panel">
        <div class="qs6-panel-head">
          <div class="qs6-panel-title">
            <h2>Live Chart · ${esc(mkt.symbol || "XAUUSD")}</h2>
            <span class="qs6-tag ${tagClass(chartStatus)}" id="qs6-mkt-tag">${esc(chartStatus)}</span>
          </div>
          <span class="qs6-panel-sub qs6-mono" id="qs6-mkt-updated">
            ${mkt.updatedAtUtc ? `Feed @ ${esc(formatUtcTime(mkt.updatedAtUtc, state.tz, ov?.meta?.serverOffsetSec))} ${esc(state.tz)}` : "Menunggu feed..."}
          </span>
        </div>

        <div class="qs6-market-strip cols-3">
          <div class="qs6-mkt-stat">
            <span>Bid / Ask</span>
            <strong class="qs6-mono accent" id="qs6-mkt-bidask">${fmtNum(mkt.bid, digits)} / ${fmtNum(mkt.ask, digits)}</strong>
          </div>
          <div class="qs6-mkt-stat">
            <span>Spread</span>
            <strong class="qs6-mono" id="qs6-mkt-spread">${mkt.spreadPoints ?? "-"} pts (${fmtNum(mkt.spreadPips, 1)}p)</strong>
          </div>
          <div class="qs6-mkt-stat">
            <span>Sesi Pasar</span>
            <strong class="qs6-mono" id="qs6-mkt-session">${esc(mkt.session || "-")}</strong>
          </div>
        </div>

        <div class="qs6-chart-toolbar">
          <div class="qs6-toolbar-left">
            <div class="qs6-seg-group" aria-label="Timeframe">
              ${TIMEFRAMES.map(
                (tf) =>
                  `<button type="button" class="qs6-seg-btn qs6-mono ${state.tf === tf ? "active" : ""}" data-action="tf" data-tf="${tf}">${tf}</button>`,
              ).join("")}
            </div>
            <div class="qs6-seg-group" aria-label="Chart Style">
              ${CHART_STYLES.map(
                (st) =>
                  `<button type="button" class="qs6-seg-btn ${state.chartStyle === st.id ? "active" : ""}" data-action="chart-style" data-style="${st.id}">${st.label}</button>`,
              ).join("")}
            </div>
          </div>

          <div class="qs6-toolbar-right">
            <div class="qs6-overlay-toggles">
              <button type="button" class="qs6-toggle-chip ${state.overlays.lines ? "active" : ""}" data-action="overlay" data-overlay="lines">
                SL/TP
              </button>
            </div>
            <div class="qs6-seg-group" aria-label="Chart Zoom">
              <button type="button" class="qs6-seg-btn qs6-mono" data-action="zoom-out" title="Zoom Out">-</button>
              <button type="button" class="qs6-seg-btn qs6-mono" data-action="zoom-in" title="Zoom In">+</button>
              <button type="button" class="qs6-seg-btn" data-action="zoom-reset" title="Default View">Reset</button>
              <button type="button" class="qs6-seg-btn" data-action="zoom-fit" title="Fit All">Fit</button>
              <button type="button" class="qs6-seg-btn ${state.chartFullscreen ? "active" : ""}" data-action="chart-fullscreen" title="Fullscreen">${state.chartFullscreen ? "Exit" : "Full"}</button>
            </div>
          </div>
        </div>

        <div>
          <div class="qs6-chart-hud qs6-mono">
            <div class="qs6-chart-hud-ohlc">
              <strong style="color:var(--qs6-text)" id="qs6-hud-title">${esc(mkt.symbol || "XAUUSD")} · ${esc(state.tf)}</strong>
              <span id="qs6-leg-ohlc">O - H - L - C -</span>
            </div>
            <span class="qs6-countdown-pill" id="qs6-bar-countdown">Next ${esc(state.tf)}: --:--</span>
          </div>
          <div class="qs6-chart-wrap" id="qs6-chart-wrap">
            <div class="qs6-chart-canvas" id="qs6-candlestick-canvas"></div>
            <div id="qs6-rsi-wrap" style="display:${state.overlays.rsi14 ? "block" : "none"};border-top:1px solid rgba(148,163,184,0.14);margin-top:4px;padding-top:4px;">
              <div style="display:flex;justify-content:space-between;align-items:center;font-size:11px;color:var(--qs6-muted);padding:0 6px 2px;">
                <span>RSI (14)</span>
                <span class="qs6-mono" id="qs6-rsi-val" style="color:#22D3EE">-</span>
              </div>
              <div id="qs6-rsi-canvas" style="width:100%;height:96px;"></div>
            </div>
            ${
              !candlesRes || !Array.isArray(candlesRes.candles) || candlesRes.candles.length === 0
                ? `<div class="qs6-empty-overlay" id="qs6-chart-empty">
                    <span class="qs6-tag unavailable">DATA UNAVAILABLE</span>
                    <span>Data candle ${esc(state.tf)} belum tersedia dari terminal MT5</span>
                  </div>`
                : ""
            }
          </div>
        </div>
      </section>
    `;
  }

  /* ---------------- Section D: EA Intelligence Center ---------------- */
  function renderEaIntelligenceHtml(ov) {
    const ea = ov?.eaIntelligence || {};
    const ccy = ov?.meta?.account?.currency || "USD";
    const srvOff = ov?.meta?.serverOffsetSec ?? 7200;
    const rows = Array.isArray(ea.strategyActivity) ? ea.strategyActivity : [];
    const maxSig = Math.max(1, ...rows.map((r) => Math.max(r.signalsCount || 0, r.totalTrades || 0)));
    const openPos = Array.isArray(ea.openPositions) ? ea.openPositions : [];
    const pendOrds = Array.isArray(ea.pendingOrders) ? ea.pendingOrders : [];

    return `
      <section class="qs6-panel">
        <div class="qs6-panel-head">
          <div class="qs6-panel-title">
            <h2>EA Intelligence Center</h2>
            <span class="qs6-tag ${tagClass(ea.dataStatus)}">${esc(ea.dataStatus || "LIVE DATA")}</span>
          </div>
          <span class="qs6-status-chip ${ea.running ? "good" : "bad"} qs6-mono">${ea.running ? "RUNNING" : "STOPPED"} · v${esc(ea.eaVersion || "6.0.0")}</span>
        </div>

        <div class="qs6-kv-grid">
          <div class="qs6-kv-item">
            <span>Active Playbook</span>
            <strong class="qs6-mono accent">${esc(ea.currentStrategy || "-")}</strong>
          </div>
          <div class="qs6-kv-item">
            <span>Market Regime</span>
            <strong class="qs6-mono">${esc(ea.marketRegime || "-")}</strong>
          </div>
          <div class="qs6-kv-item">
            <span>Signal Status</span>
            <strong class="qs6-mono">${esc(ea.signalStatus || "-")}</strong>
          </div>
          <div class="qs6-kv-item">
            <span>Open / Pending</span>
            <strong class="qs6-mono">${esc(ea.openPositionsCount ?? 0)} / ${esc(ea.pendingOrdersCount ?? 0)}</strong>
          </div>
          <div class="qs6-kv-item">
            <span>ML Latency</span>
            <strong class="qs6-mono">${ea.executionLatencyMs !== null ? `${fmtNum(ea.executionLatencyMs, 2)} ms` : "-"}</strong>
          </div>
          <div class="qs6-kv-item">
            <span>Daily Trades</span>
            <strong class="qs6-mono">${esc(ea.dailyTradeCount ?? 0)}</strong>
          </div>
          <div class="qs6-kv-item">
            <span>Last Signal</span>
            <strong class="qs6-mono">${ea.lastSignalTimestamp ? esc(formatUtcDateTime(ea.lastSignalTimestamp, state.tz, srvOff)) : "None"}</strong>
          </div>
          <div class="qs6-kv-item" style="grid-column: span 2;">
            <span>Last Executed Trade</span>
            <strong class="qs6-mono">${ea.lastExecutedTrade ? `#${esc(ea.lastExecutedTrade.positionId)} ${esc(ea.lastExecutedTrade.direction)} ${fmtMoney(ea.lastExecutedTrade.netPL, ccy, true)}${ea.lastExecutedTrade.pips !== null && ea.lastExecutedTrade.pips !== undefined ? ` (${fmtNum(ea.lastExecutedTrade.pips, 1, true)} pips)` : ""}` : "Belum ada eksekusi V6"}</strong>
            ${ea.lastExecutedTrade?.entryReason ? `<span style="font-size:10.5px;color:var(--qs6-muted);margin-top:2px;">${esc(fmtReasonLabel(ea.lastExecutedTrade.entryReason))}</span>` : ""}
          </div>
        </div>

        <div class="qs6-subhead">
          <span>Log Evaluasi Sinyal &amp; Alasan Entry Terakhir</span>
          <span class="qs6-mono">${esc((ea.recentDecisions || []).length)} tercatat</span>
        </div>
        <div class="qs6-decision-feed">
          ${
            Array.isArray(ea.recentDecisions) && ea.recentDecisions.length > 0
              ? ea.recentDecisions
                  .slice(0, 6)
                  .map((d) => {
                    const rv = String(d.riskVerdict || "").toUpperCase();
                    const isExec = rv === "EXECUTED" || rv === "ALLOW";
                    const vChip = isExec ? "good" : rv.includes("VETO") ? "warn" : "bad";
                    const vLabel = isExec ? "ENTRY DIEKSEKUSI" : rv === "ML_VETO" ? "DITAHAN ML GATE" : `DITAHAN (${d.riskVerdict || "FILTER"})`;
                    return `
                      <div class="qs6-decision-item">
                        <div class="qs6-decision-item-top qs6-mono">
                          <span>
                            <strong style="color:${d.direction === "BUY" ? "var(--qs6-profit)" : "var(--qs6-loss)"}">${esc(d.direction)}</strong>
                            · ${esc(fmtStrategyLabel(d.strategy))}
                            ${d.gearMode ? `· <span style="color:var(--qs6-accent)">${esc(d.gearMode)}</span>` : ""}
                          </span>
                          <span style="display:inline-flex;align-items:center;gap:6px;">
                            <span style="color:var(--qs6-muted)">ML ${fmtNum(num(d.mlProb, 0) * 100, 1)}%</span>
                            <span class="qs6-status-chip ${vChip}">${esc(vLabel)}</span>
                            <span style="color:var(--qs6-muted)">${esc(formatUtcDateTime(d.decisionUtc, state.tz, srvOff))}</span>
                          </span>
                        </div>
                        <div class="qs6-decision-item-reason">${esc(d.humanReason || d.reasonDetail || "-")}</div>
                      </div>
                    `;
                  })
                  .join("")
              : `<div class="qs6-decision-item">
                  <div class="qs6-decision-item-reason">
                    Belum ada sinyal kandidat baru di ledger aktif hari ini. Setiap kali harga membentuk kandidat setup (baik yang <strong>dieksekusi entry</strong> maupun yang <strong>ditahan ML / Risk Gate</strong>), alasannya akan tercatat otomatis di sini.
                  </div>
                </div>`
          }
        </div>

        ${
          openPos.length > 0
            ? `<div class="qs6-subhead"><span>Active Open Positions (${openPos.length})</span></div>
               <div class="qs6-table-wrap">
                 <table class="qs6-table qs6-mono">
                   <thead><tr><th>Ticket</th><th>Dir</th><th>Lot</th><th>Open</th><th>SL / TP</th><th>P/L</th></tr></thead>
                   <tbody>
                     ${openPos
                       .map((p) => {
                         const isB = String(p.direction || "").toUpperCase() === "BUY";
                         const op = num(p.openPrice, 0);
                         const cur = num(p.currentPrice, 0);
                         const slv = num(p.sl, 0);
                         const tpv = num(p.tp, 0);
                         const slP = op > 0 && slv > 0 ? ` (${fmtNum(isB ? (slv - op) * 10 : (op - slv) * 10, 1, true)}p)` : "";
                         const tpP = op > 0 && tpv > 0 ? ` (${fmtNum(isB ? (tpv - op) * 10 : (op - tpv) * 10, 1, true)}p)` : "";
                         const mvP = Number.isFinite(Number(p.pips))
                           ? num(p.pips, 0)
                           : op > 0 && cur > 0
                             ? (isB ? (cur - op) * 10 : (op - cur) * 10)
                             : 0;
                         return `<tr>
                           <td>#${esc(p.ticket)}</td>
                           <td style="color:${isB ? "var(--qs6-profit)" : "var(--qs6-loss)"}">${esc(p.direction)}</td>
                           <td>${fmtNum(p.volume, 2)}</td>
                           <td>${fmtNum(op, 2)}</td>
                           <td>${slv > 0 ? fmtNum(slv, 2) + slP : "-"} / ${tpv > 0 ? fmtNum(tpv, 2) + tpP : "-"}</td>
                           <td style="color:${num(p.profit) >= 0 ? "var(--qs6-profit)" : "var(--qs6-loss)"}">${fmtMoney(p.profit, ccy, true)} (${fmtNum(mvP, 1, true)}p)</td>
                         </tr>`;
                       })
                       .join("")}
                   </tbody>
                 </table>
               </div>`
            : ""
        }

        ${
          pendOrds.length > 0
            ? `<div class="qs6-subhead"><span>Pending Limit / Stop Orders (${pendOrds.length})</span></div>
               <div class="qs6-table-wrap">
                 <table class="qs6-table qs6-mono">
                   <thead><tr><th>Ticket</th><th>Type</th><th>Lot</th><th>Entry</th><th>SL / TP</th><th>Expiry</th></tr></thead>
                   <tbody>
                     ${pendOrds
                       .map((o) => {
                         const isB = String(o.direction || "").toUpperCase() === "BUY";
                         const op = num(o.openPrice, 0);
                         const slv = num(o.sl, 0);
                         const tpv = num(o.tp, 0);
                         const expStr = o.expirationUtc > 0 ? esc(formatUtcDateTime(o.expirationUtc, state.tz, srvOff)) : "GTC";
                         return `<tr>
                           <td>#${esc(o.ticket)}</td>
                           <td style="color:${isB ? "var(--qs6-profit)" : "var(--qs6-loss)"}">${esc(o.type || o.direction)}</td>
                           <td>${fmtNum(o.volume, 2)}</td>
                           <td>${fmtNum(op, 2)}</td>
                           <td>${slv > 0 ? fmtNum(slv, 2) : "-"} / ${tpv > 0 ? fmtNum(tpv, 2) : "-"}</td>
                           <td style="color:var(--qs6-muted)">${expStr}</td>
                         </tr>`;
                       })
                       .join("")}
                   </tbody>
                 </table>
               </div>`
            : ""
        }

        <div class="qs6-subhead">
          <span>Strategy Activity Breakdown</span>
          <span class="qs6-mono">Signals / Trades / WR / Exp R</span>
        </div>
        <div class="qs6-bar-list">
          ${rows
            .map((r) => {
              const pct = Math.min(100, Math.round((Math.max(r.signalsCount || 0, r.totalTrades || 0) / maxSig) * 100));
              const fillCls = r.expectedR > 0 ? "good" : r.totalTrades === 0 ? "warn" : "bad";
              return `
                <div class="qs6-bar-row">
                  <div class="qs6-bar-meta">
                    <span><strong>${esc(fmtStrategyLabel(r.strategy))}</strong> <span class="qs6-status-chip ${r.status === "ACTIVE" ? "good" : ""}">${esc(r.status)}</span></span>
                    <span class="qs6-mono" style="color:var(--qs6-muted)">
                      Sig ${esc(r.signalsCount)} · Trd ${esc(r.totalTrades)} · WR ${fmtNum(r.winRate, 1)}% · E[R] ${fmtNum(r.expectedR, 2, true)}
                    </span>
                  </div>
                  <div class="qs6-bar-track">
                    <div class="qs6-bar-fill ${fillCls}" style="width:${r.signalsCount || r.totalTrades ? Math.max(8, pct) : 0}%"></div>
                  </div>
                </div>
              `;
            })
            .join("")}
        </div>
      </section>
    `;
  }

  /* ---------------- Section E: Machine Learning Center ---------------- */
  function renderMlCenterHtml(ml) {
    const info = ml?.modelInfo || {};
    const pred = ml?.prediction || {};
    const oos = ml?.oosPerformance || {};
    const life = ml?.lifecycle || {};
    const srvOff = state.overview?.meta?.serverOffsetSec ?? 7200;

    if (ml?.mode === "SHADOW_ASSISTANT" && ml?.shadowAssistant) {
      const sh = ml.shadowAssistant;
      const pct = Math.max(0, Math.min(100, num(sh.progressPct, 0)));
      const hist = sh.historicalTgStats || {};
      const blindspots = Array.isArray(sh.eaBlindspots) ? sh.eaBlindspots : [];
      const insights = Array.isArray(sh.winningFeatureInsights) ? sh.winningFeatureInsights.slice(0, 4) : [];
      const adv = sh.liveAdvisory || null;

      const chipCls = !sh.online ? "bad" : sh.assistantActive ? "good" : "warn";
      const chipLabel = !sh.online
        ? "OFFLINE"
        : sh.assistantActive
          ? "ASSIST ACTIVE"
          : sh.mode === "SHADOW_LOW_EDGE"
            ? "SHADOW · LOW EDGE"
            : "SHADOW MODE";

      const ageTxt =
        sh.ageSec === null || sh.ageSec === undefined
          ? "-"
          : sh.ageSec < 60
            ? `${sh.ageSec}s lalu`
            : `${Math.floor(sh.ageSec / 60)}m lalu`;

      const blindspotHtml = blindspots.length
        ? blindspots
            .map(
              (b) => `
              <div class="qs6-kv-item" style="grid-column: span 2;">
                <span>${esc(b.code)} · ${esc(b.count)}x (${fmtNum(b.pct, 0)}%) · Win ${esc(b.wins)}</span>
                <strong style="font-size:11.5px;font-weight:500;">${esc(b.label)}</strong>
              </div>`,
            )
            .join("")
        : `<div class="qs6-kv-item" style="grid-column: span 4;"><span>EA Blindspots</span><strong class="qs6-mono">Belum ada blindspot tercatat</strong></div>`;

      const insightHtml = insights.length
        ? insights
            .map((f) => {
              const eff = num(f.effectSize, 0);
              return `
              <div class="qs6-kv-item">
                <span>${esc(f.feature)}</span>
                <strong class="qs6-mono ${eff >= 0 ? "pos" : "accent"}">W ${fmtNum(f.winMean, 2)} / L ${fmtNum(f.lossMean, 2)}</strong>
              </div>`;
            })
            .join("")
        : `<div class="qs6-kv-item" style="grid-column: span 4;"><span>Feature Insights</span><strong class="qs6-mono">Menunggu sampel win &amp; loss</strong></div>`;

      return `
        <section class="qs6-panel">
          <div class="qs6-panel-head">
            <div class="qs6-panel-title">
              <h2>Machine Learning Center</h2>
              <span class="qs6-tag ${tagClass(info.dataStatus)}">${esc(info.dataStatus || "LIVE DATA")}</span>
            </div>
            <span class="qs6-status-chip ${chipCls} qs6-mono">${esc(chipLabel)}</span>
          </div>

          <div class="qs6-subhead"><span>Shadow ML Assistant</span><span class="qs6-mono">${esc(info.featureSchemaHash || "28-features")}</span></div>
          <div class="qs6-kv-grid">
            <div class="qs6-kv-item" style="grid-column: span 2;">
              <span>Active Model</span>
              <strong class="qs6-mono accent">${esc(info.activeModel || "v6.1_shadow_tg_assistant")}</strong>
            </div>
            <div class="qs6-kv-item">
              <span>Mode</span>
              <strong class="qs6-mono">${esc(sh.mode || "SHADOW_COLLECTING")}</strong>
            </div>
            <div class="qs6-kv-item" style="grid-column: span 2;">
              <span>Engine</span>
              <strong class="qs6-mono">${esc(info.modelType || "L2 Logistic Regression (Pure Python · Timer 15m)")}</strong>
            </div>
            <div class="qs6-kv-item">
              <span>Last Update</span>
              <strong class="qs6-mono">${sh.updatedAtUtc ? esc(formatUtcTime(sh.updatedAtUtc, state.tz, srvOff)) : "-"} (${esc(ageTxt)})</strong>
            </div>
          </div>

          <div class="qs6-subhead">
            <span>Shadow Learning Progress</span>
            <span class="qs6-mono">Target ≥ ${esc(sh.minSamplesRequired)} Grup · CV AUC ≥ ${fmtNum(sh.minCvAucRequired, 2)}</span>
          </div>
          <div class="qs6-kv-grid cols-4">
            <div class="qs6-kv-item">
              <span>Labeled Groups</span>
              <strong class="qs6-mono accent">${esc(sh.labeledGroups)} / ${esc(sh.minSamplesRequired)} (${fmtNum(pct, 1)}%)</strong>
            </div>
            <div class="qs6-kv-item">
              <span>Snapshots</span>
              <strong class="qs6-mono">${esc(sh.capturedSnapshots)}</strong>
            </div>
            <div class="qs6-kv-item">
              <span>5-Fold CV AUC</span>
              <strong class="qs6-mono ${sh.cvAuc !== null && sh.cvAuc >= sh.minCvAucRequired ? "pos" : ""}">${sh.cvAuc !== null ? fmtNum(sh.cvAuc, 3) : "Pending"}</strong>
            </div>
            <div class="qs6-kv-item">
              <span>Signal Hist</span>
              <strong class="qs6-mono ${num(hist.wr, 0) >= 50 ? "pos" : "neg"}">${hist.trades ? `${fmtNum(hist.wr, 1)}% (${esc(hist.wins)}/${esc(hist.trades)})` : "-"}</strong>
            </div>
          </div>
          <div class="qs6-prob-gauge" title="Progres Pengumpulan Dataset Shadow ML (${fmtNum(pct, 1)}%)">
            <div class="qs6-prob-fill ${sh.assistantActive ? "allow" : ""}" style="width:${Math.round(pct)}%"></div>
          </div>
          ${
            adv
              ? `<div class="qs6-kv-grid cols-4" style="margin-top:8px;">
                  <div class="qs6-kv-item"><span>Advisory Dir</span><strong class="qs6-mono accent">${esc(adv.potentialDir || "NONE")}</strong></div>
                  <div class="qs6-kv-item"><span>BUY Prob</span><strong class="qs6-mono">${fmtNum(num(adv.buyProb, 0) * 100, 1)}%</strong></div>
                  <div class="qs6-kv-item"><span>SELL Prob</span><strong class="qs6-mono">${fmtNum(num(adv.sellProb, 0) * 100, 1)}%</strong></div>
                  <div class="qs6-kv-item"><span>Confidence</span><strong class="qs6-mono pos">${fmtNum(num(adv.confidence, 0) * 100, 1)}%</strong></div>
                </div>`
              : ""
          }
          ${
            pred.lastReason
              ? `<div class="qs6-disclaimer" style="margin-top:6px;color:var(--qs6-text);">
                  <strong style="color:var(--qs6-accent)">Status Shadow ML:</strong> ${esc(pred.lastReason)}
                </div>`
              : ""
          }

          <div class="qs6-subhead">
            <span>EA Blindspots (Sinyal Telegram vs Pure EA)</span>
            <span class="qs6-tag live">LIVE LEARNING</span>
          </div>
          <div class="qs6-kv-grid cols-4">${blindspotHtml}</div>

          <div class="qs6-subhead">
            <span>Top Feature Insights (Win vs Loss Mean)</span>
            <span class="qs6-mono">28-Feature Profile</span>
          </div>
          <div class="qs6-kv-grid cols-4">${insightHtml}</div>

          <div class="qs6-subhead">
            <span>Model Lifecycle &amp; Policy</span>
            <span class="qs6-mono">Updated ${esc(ageTxt)}</span>
          </div>
          <div class="qs6-kv-grid cols-4">
            <div class="qs6-kv-item">
              <span>Policy</span>
              <strong class="qs6-mono">NON-BLOCKING</strong>
            </div>
            <div class="qs6-kv-item">
              <span>Learner Timer</span>
              <strong class="qs6-mono ${sh.timerStatus === "active" ? "pos" : "neg"}">${esc(String(sh.timerStatus || "unknown").toUpperCase())} (15M)</strong>
            </div>
            <div class="qs6-kv-item">
              <span>Assistant</span>
              <strong class="qs6-mono ${sh.assistantActive ? "pos" : "accent"}">${sh.assistantActive ? "ACTIVE" : "SHADOW"}</strong>
            </div>
            <div class="qs6-kv-item">
              <span>Model Health</span>
              <strong class="qs6-mono ${life.modelHealth === "HEALTHY" ? "pos" : life.modelHealth === "SHADOW" ? "accent" : "neg"}">${esc(life.modelHealth || "OFFLINE")}</strong>
            </div>
          </div>
        </section>
      `;
    }

    const prob = pred.currentProbability;
    const thr = num(pred.threshold, 0.35);
    const probPct = prob !== null ? Math.max(0, Math.min(100, Math.round(prob * 100))) : 0;
    const thrPct = Math.max(0, Math.min(100, Math.round(thr * 100)));
    const allow = prob !== null && prob >= thr;

    return `
      <section class="qs6-panel">
        <div class="qs6-panel-head">
          <div class="qs6-panel-title">
            <h2>Machine Learning Center</h2>
            <span class="qs6-tag ${tagClass(info.dataStatus)}">${esc(info.dataStatus || "LIVE DATA")}</span>
          </div>
          <span class="qs6-status-chip ${info.status === "ACTIVE" ? "good" : "bad"} qs6-mono">${esc(info.status || "OFFLINE")}</span>
        </div>

        <div class="qs6-subhead"><span>Model Information</span><span class="qs6-mono">${esc(info.featureSchemaHash || "-")}</span></div>
        <div class="qs6-kv-grid">
          <div class="qs6-kv-item" style="grid-column: span 2;">
            <span>Active Model</span>
            <strong class="qs6-mono accent">${esc(info.activeModel || "-")}</strong>
          </div>
          <div class="qs6-kv-item">
            <span>Version</span>
            <strong class="qs6-mono">v${esc(info.modelVersion || "6.0.0")}</strong>
          </div>
          <div class="qs6-kv-item" style="grid-column: span 2;">
            <span>Model Type</span>
            <strong class="qs6-mono">${esc(info.modelType || "-")}</strong>
          </div>
          <div class="qs6-kv-item">
            <span>Last Inference</span>
            <strong class="qs6-mono">${info.lastInferenceUtc ? esc(formatUtcTime(info.lastInferenceUtc, state.tz, srvOff)) : "None"}</strong>
          </div>
        </div>

        <div class="qs6-subhead">
          <span>Prediction Monitoring</span>
          <span class="qs6-mono">Threshold ${fmtNum(thr, 2)} · Req ${esc(pred.requestsServed ?? 0)}</span>
        </div>
        <div class="qs6-kv-grid cols-4">
          <div class="qs6-kv-item">
            <span>Win Prob</span>
            <strong class="qs6-mono ${allow ? "pos" : "accent"}">${prob !== null ? fmtNum(prob * 100, 1) + "%" : "-"}</strong>
          </div>
          <div class="qs6-kv-item">
            <span>Classification</span>
            <strong class="qs6-mono">${esc(pred.signalClassification || "NO_SIGNAL_YET")}</strong>
          </div>
          <div class="qs6-kv-item">
            <span>Confidence</span>
            <strong class="qs6-mono">${pred.confidence !== null ? fmtNum(pred.confidence * 100, 1) + "%" : "-"}</strong>
          </div>
          <div class="qs6-kv-item">
            <span>Latency (Avg/P95)</span>
            <strong class="qs6-mono">${fmtNum(pred.avgLatencyMs, 2)} / ${fmtNum(pred.p95LatencyMs, 2)} ms</strong>
          </div>
        </div>
        <div class="qs6-prob-gauge" title="Predicted Win Probability vs Decision Threshold">
          <div class="qs6-prob-fill ${allow ? "allow" : ""}" style="width:${probPct}%"></div>
          <div class="qs6-prob-thr" style="left:${thrPct}%"></div>
        </div>
        ${
          pred.lastReason
            ? `<div class="qs6-disclaimer" style="margin-top:6px;color:var(--qs6-text);">
                <strong style="color:var(--qs6-accent)">Alasan Keputusan ML:</strong> ${esc(pred.lastReason)}
              </div>`
            : ""
        }

        <div class="qs6-subhead">
          <span>Out-of-Sample Model Performance (${esc(oos.folds ?? 9)}-Fold Walk-Forward, N=${esc(oos.oosSamples ?? "-")})</span>
          <span class="qs6-tag ${tagClass(oos.dataStatus)}">${esc(oos.dataStatus || "HISTORICAL DATA")}</span>
        </div>
        <div class="qs6-kv-grid cols-4">
          <div class="qs6-kv-item">
            <span>Precision</span>
            <strong class="qs6-mono">${fmtNum(oos.precision, 3)}</strong>
          </div>
          <div class="qs6-kv-item">
            <span>Recall</span>
            <strong class="qs6-mono">${fmtNum(oos.recall, 3)}</strong>
          </div>
          <div class="qs6-kv-item">
            <span>F1 Score</span>
            <strong class="qs6-mono accent">${fmtNum(oos.f1, 3)}</strong>
          </div>
          <div class="qs6-kv-item">
            <span>PR-AUC</span>
            <strong class="qs6-mono">${fmtNum(oos.prAuc, 3)}</strong>
          </div>
          <div class="qs6-kv-item">
            <span>Brier Score</span>
            <strong class="qs6-mono">${fmtNum(oos.brierScore, 4)}</strong>
          </div>
          <div class="qs6-kv-item">
            <span>Calibration ECE</span>
            <strong class="qs6-mono pos">${fmtNum(oos.ece, 4)}</strong>
          </div>
          <div class="qs6-kv-item" style="grid-column: span 2;">
            <span>Calibration Status</span>
            <strong class="qs6-mono pos">${esc(oos.calibrationStatus || "UNKNOWN")}</strong>
          </div>
        </div>
        <div class="qs6-disclaimer">
          ${esc(oos.disclaimer || "Metrik evaluasi out-of-sample mengukur kalibrasi klasifikasi ML; bukan bukti langsung profitabilitas trading.")}
        </div>

        <div class="qs6-subhead">
          <span>Model Lifecycle &amp; Drift</span>
          <span class="qs6-mono">Uptime ${esc(life.uptimeSec ?? 0)}s</span>
        </div>
        <div class="qs6-kv-grid cols-4">
          <div class="qs6-kv-item">
            <span>Champion</span>
            <strong class="qs6-mono">${esc(life.championModel ? "v6.0.0 L2" : "-")}</strong>
          </div>
          <div class="qs6-kv-item">
            <span>Challenger</span>
            <strong class="qs6-mono">${esc(life.challengerModel || "None Registered")}</strong>
          </div>
          <div class="qs6-kv-item">
            <span>Drift Status</span>
            <strong class="qs6-mono ${life.driftStatus === "OK" ? "pos" : "neg"}">${esc(life.driftStatus || "UNKNOWN")}</strong>
          </div>
          <div class="qs6-kv-item">
            <span>Model Health</span>
            <strong class="qs6-mono ${life.modelHealth === "HEALTHY" ? "pos" : "neg"}">${esc(life.modelHealth || "OFFLINE")}</strong>
          </div>
        </div>
      </section>
    `;
  }

  /* ---------------- Section F: Strategy Performance ---------------- */
  function renderStrategyPerfHtml(ov) {
    const sp = ov?.strategyPerformance || {};
    const rows = Array.isArray(sp.rows) ? sp.rows : [];
    const ccy = ov?.meta?.account?.currency || "USD";
    const maxAbsPl = Math.max(1, ...rows.map((r) => Math.abs(num(r.netPL, 0))));

    return `
      <section class="qs6-panel">
        <div class="qs6-panel-head">
          <div class="qs6-panel-title">
            <h2>Strategy Performance</h2>
            <span class="qs6-tag ${tagClass(sp.dataStatus)}">${esc(sp.dataStatus || "LIVE DATA")}</span>
          </div>
          <span class="qs6-panel-sub qs6-mono">Periode: ${esc(state.period.toUpperCase())} · Klik ON/OFF untuk toggle live</span>
        </div>

        <div class="qs6-table-wrap">
          <table class="qs6-table">
            <thead>
              <tr>
                <th>Strategy</th>
                <th>Trades</th>
                <th>Win Rate</th>
                <th>PF</th>
                <th>Net P/L</th>
                <th>Exp R</th>
                <th>Max DD</th>
                <th>Toggle</th>
              </tr>
            </thead>
            <tbody class="qs6-mono">
              ${rows
                .map((r) => {
                  const pl = num(r.netPL, 0);
                  const plColor = pl > 0 ? "var(--qs6-profit)" : pl < 0 ? "var(--qs6-loss)" : "var(--qs6-muted)";
                  const isOn = r.enabled !== undefined ? Boolean(r.enabled) : r.status === "ACTIVE";
                  return `
                    <tr>
                      <td style="font-family:inherit;font-weight:600">${esc(fmtStrategyLabel(r.strategy))}</td>
                      <td>${esc(r.totalTrades)}</td>
                      <td>${fmtNum(r.winRate, 1)}%</td>
                      <td>${fmtNum(r.profitFactor, 2)}x</td>
                      <td style="color:${plColor}">${fmtMoney(pl, ccy, true)}</td>
                      <td>${fmtNum(r.expectedR, 2, true)}R</td>
                      <td>${fmtNum(r.maxDrawdownPct, 2)}%</td>
                      <td>
                        <button type="button" class="qs6-strat-toggle ${isOn ? "on" : "off"}" data-action="toggle-strategy" data-code="${esc(r.code || "")}" data-enabled="${isOn ? "1" : "0"}" title="Klik untuk ${isOn ? "matikan" : "aktifkan"} strategi ${esc(fmtStrategyLabel(r.strategy))}">
                          ${isOn ? "ON" : "OFF"}
                        </button>
                      </td>
                    </tr>
                  `;
                })
                .join("")}
            </tbody>
          </table>
        </div>

        <div class="qs6-subhead"><span>Strategy Net P/L Comparison</span></div>
        <div class="qs6-bar-list">
          ${rows
            .map((r) => {
              const pl = num(r.netPL, 0);
              const w = Math.min(100, Math.round((Math.abs(pl) / maxAbsPl) * 100));
              const cls = pl > 0 ? "good" : pl < 0 ? "bad" : "warn";
              return `
                <div class="qs6-bar-row">
                  <div class="qs6-bar-meta">
                    <span>${esc(fmtStrategyLabel(r.strategy))}</span>
                    <span class="qs6-mono" style="color:${pl > 0 ? "var(--qs6-profit)" : pl < 0 ? "var(--qs6-loss)" : "var(--qs6-muted)"}">${fmtMoney(pl, ccy, true)}</span>
                  </div>
                  <div class="qs6-bar-track">
                    <div class="qs6-bar-fill ${cls}" style="width:${pl !== 0 ? Math.max(6, w) : 0}%"></div>
                  </div>
                </div>
              `;
            })
            .join("")}
        </div>
      </section>
    `;
  }

  /* ---------------- Section G: Session Analytics & 24H Heatmap ---------------- */
  function renderSessionAnalyticsHtml(ov) {
    const sa = ov?.sessionAnalytics || {};
    const sessions = Array.isArray(sa.sessions) ? sa.sessions : [];
    const heatmap = Array.isArray(sa.hourlyHeatmap) ? sa.hourlyHeatmap : [];
    const ccy = ov?.meta?.account?.currency || "USD";

    return `
      <section class="qs6-panel">
        <div class="qs6-panel-head">
          <div class="qs6-panel-title">
            <h2>Session Analytics</h2>
            <span class="qs6-tag ${tagClass(sa.dataStatus)}">${esc(sa.dataStatus || "LIVE DATA")}</span>
          </div>
          <span class="qs6-panel-sub qs6-mono">TZ: ${esc(sa.tz || state.tz)}</span>
        </div>

        <div class="qs6-table-wrap">
          <table class="qs6-table">
            <thead>
              <tr><th>Session</th><th>Trades</th><th>Win Rate</th><th>Avg R</th><th>Net P/L</th></tr>
            </thead>
            <tbody class="qs6-mono">
              ${sessions
                .map((s) => {
                  const pl = num(s.netPL, 0);
                  const clr = pl > 0 ? "var(--qs6-profit)" : pl < 0 ? "var(--qs6-loss)" : "var(--qs6-muted)";
                  return `
                    <tr>
                      <td style="font-family:inherit;font-weight:600">${esc(s.name)}</td>
                      <td>${esc(s.trades)}</td>
                      <td>${fmtNum(s.winRate, 1)}%</td>
                      <td>${fmtNum(s.avgR, 2, true)}R</td>
                      <td style="color:${clr}">${fmtMoney(pl, ccy, true)}</td>
                    </tr>
                  `;
                })
                .join("")}
            </tbody>
          </table>
        </div>

        <div class="qs6-subhead">
          <span>24-Hour Performance Heatmap (${esc(state.tz)})</span>
          <span class="qs6-mono">00:00 - 23:00</span>
        </div>
        <div class="qs6-heatmap-grid">
          ${heatmap
            .map((h) => {
              const pl = num(h.netPL, 0);
              const cls = h.trades === 0 ? "flat" : pl > 0 ? "pos" : pl < 0 ? "neg" : "flat";
              const hrLabel = String(h.hour).padStart(2, "0");
              const title = `Jam ${hrLabel}:00 (${state.tz}) | Trades: ${h.trades} | WR: ${h.winRate}% | P/L: ${fmtMoney(pl, ccy, true)}`;
              return `
                <div class="qs6-hm-cell ${cls}" title="${esc(title)}">
                  <span class="qs6-hm-hr qs6-mono">${hrLabel}:00</span>
                  <span class="qs6-hm-pl qs6-mono" style="color:${pl > 0 ? "var(--qs6-profit)" : pl < 0 ? "var(--qs6-loss)" : "var(--qs6-muted)"}">
                    ${h.trades > 0 ? fmtNum(pl, 0, true) : "-"}
                  </span>
                </div>
              `;
            })
            .join("")}
        </div>
      </section>
    `;
  }

  /* ---------------- Section I: Risk Management Monitor ---------------- */
  function renderRiskMonitorHtml(ov) {
    const risk = ov?.risk || {};
    const ccy = ov?.meta?.account?.currency || "USD";

    const dailyPct = Math.min(100, num(risk.dailyLossPct, 0));
    const weeklyPct = Math.min(100, Math.round((num(risk.weeklyDrawdownPct, 0) / Math.max(0.1, num(risk.weeklyDrawdownLimitPct, 6))) * 100));
    const expPct = Math.min(100, Math.round((num(risk.openExposureLots, 0) / Math.max(0.01, num(risk.maxOpenExposureLots, 0.1))) * 100));
    const consecPct = Math.min(100, Math.round((num(risk.consecutiveLosses, 0) / Math.max(1, num(risk.maxConsecutiveLosses, 3))) * 100));
    const dMin = Math.max(1, num(risk.dailyMinTarget, 150));
    const dMid = Math.max(dMin, num(risk.dailyMidTarget, 300));
    const dMax = Math.max(dMid, num(risk.dailyMaxTarget, 500));
    const dProg = num(risk.todayTargetProgress, 0);
    const dTargetPct = Math.max(0, Math.min(100, Math.round((Math.max(0, dProg) / dMax) * 100)));
    const rt = ov?.runtimeConfig || {};
    const effectivePace = rt.modeProfile === "HIGH_WR" ? "HIGH-WR" : (risk.paceMode || "TURBO");
    const paceLabel = rt.modeProfile === "HIGH_WR"
      ? `MODE HIGH-WR (Filter Ketat · 2x${fmtNum(num(risk.lotPerLayer, 0.08), 2)})`
      : (risk.paceBanner || `MODE ${effectivePace}`);

    const barClass = (pct) => (pct >= 80 ? "bad" : pct >= 50 ? "warn" : "good");
    const statusChipCls = risk.equityProtectionActive ? "bad" : risk.minLotRejectorWarning ? "warn" : "good";
    const statusChipTxt = risk.equityProtectionActive
      ? "HALTED"
      : risk.minLotRejectorWarning
        ? "MIN-LOT GUARD"
        : risk.profitTargetReached
          ? "TARGET LOCKED"
          : effectivePace;

    return `
      <section class="qs6-panel">
        <div class="qs6-panel-head">
          <div class="qs6-panel-title">
            <h2>Risk &amp; Daily Gear Monitor</h2>
            <span class="qs6-tag ${tagClass(risk.dataStatus)}">${esc(risk.dataStatus || "LIVE DATA")}</span>
          </div>
          <span class="qs6-status-chip ${statusChipCls} qs6-mono">
            ${esc(statusChipTxt)}
          </span>
        </div>

        <div class="qs6-bar-list">
          <div class="qs6-bar-row">
            <div class="qs6-bar-meta">
              <span>${esc(paceLabel)} (0 -> ${fmtNum(dMin, 0)} -> ${fmtNum(dMid, 0)} -> ${fmtNum(dMax, 0)})</span>
              <span class="qs6-mono">${fmtMoney(dProg, ccy)} / ${fmtMoney(dMax, ccy)} (${fmtNum(dTargetPct, 0)}%)</span>
            </div>
            <div class="qs6-bar-track"><div class="qs6-bar-fill good" style="width:${dTargetPct}%"></div></div>
          </div>

          <div class="qs6-bar-row">
            <div class="qs6-bar-meta">
              <span>Daily Loss Limit</span>
              <span class="qs6-mono">${fmtMoney(risk.dailyLossUsed, ccy)} / ${fmtMoney(risk.dailyLossLimit, ccy)} (${fmtNum(dailyPct, 1)}%)</span>
            </div>
            <div class="qs6-bar-track"><div class="qs6-bar-fill ${barClass(dailyPct)}" style="width:${dailyPct}%"></div></div>
          </div>

          <div class="qs6-bar-row">
            <div class="qs6-bar-meta">
              <span>Weekly Drawdown</span>
              <span class="qs6-mono">${fmtNum(risk.weeklyDrawdownPct, 2)}% / ${fmtNum(risk.weeklyDrawdownLimitPct, 1)}%</span>
            </div>
            <div class="qs6-bar-track"><div class="qs6-bar-fill ${barClass(weeklyPct)}" style="width:${weeklyPct}%"></div></div>
          </div>

          <div class="qs6-bar-row">
            <div class="qs6-bar-meta">
              <span>Open Exposure</span>
              <span class="qs6-mono">${fmtNum(risk.openExposureLots, 2)} / ${fmtNum(risk.maxOpenExposureLots, 2)} lot</span>
            </div>
            <div class="qs6-bar-track"><div class="qs6-bar-fill ${barClass(expPct)}" style="width:${expPct}%"></div></div>
          </div>

          <div class="qs6-bar-row">
            <div class="qs6-bar-meta">
              <span>Consecutive Losses</span>
              <span class="qs6-mono">${esc(risk.consecutiveLosses ?? 0)} / ${esc(risk.maxConsecutiveLosses ?? 3)}</span>
            </div>
            <div class="qs6-bar-track"><div class="qs6-bar-fill ${barClass(consecPct)}" style="width:${consecPct}%"></div></div>
          </div>
        </div>

        <div class="qs6-kv-grid cols-4">
          <div class="qs6-kv-item">
            <span>Risk / Trade</span>
            <strong class="qs6-mono accent">${fmtNum(risk.riskPerTradePct, 2)}%</strong>
          </div>
          <div class="qs6-kv-item">
            <span>Circuit Breaker</span>
            <strong class="qs6-mono ${risk.circuitBreakerEnabled ? "pos" : "bad"}">${risk.circuitBreakerEnabled ? "ARMED" : "OFF"}</strong>
          </div>
          <div class="qs6-kv-item">
            <span>Min-Lot Rejector</span>
            <strong class="qs6-mono ${risk.minLotRejectorWarning ? "accent" : "pos"}">${risk.minLotRejectorWarning ? "HOLDING" : "PASS"}</strong>
          </div>
          <div class="qs6-kv-item">
            <span>Guard Code</span>
            <strong class="qs6-mono">${esc(risk.guardMessage || "-")}</strong>
          </div>
        </div>

        ${renderModeProfileControlHtml(ov)}
      </section>
    `;
  }

  /* ---------------- Section: Dual-System Settings (TG Copier + Pure EA XAUUSD) ---------------- */
  function renderCopierSettingsHtml(ov) {
    const rt = ov?.runtimeConfig || {};
    const risk = ov?.risk || {};
    const ccy = ov?.meta?.account?.currency || "USD";
    const lotFixed = num(rt.lotFixed ?? rt.lotTurbo ?? rt.lotNormal, 0.08);
    const lotPureEa = num(rt.lotPureEa, 0.10);
    const tgOn = rt.tgCopierEnabled !== false && rt.strategies?.TG_SIGNAL_COPIER !== false;
    const pureEaOn = rt.pureEaEnabled !== false;

    return `
      <section class="qs6-panel qs6-copier-cfg-panel">
        <div class="qs6-panel-head">
          <div class="qs6-panel-title">
            <h2>Pengaturan Dual System (XAUUSD)</h2>
            <span class="qs6-status-chip good qs6-mono">G1 &gt; PURE EA &gt; G2 · BE+ LOCK</span>
          </div>
          <button type="button" class="qs6-btn qs6-btn-primary" data-action="save-copier-cfg">Simpan Lot</button>
        </div>

        <div class="qs6-copier-cfg-grid">
          <label class="qs6-cfg-field">
            <span>TG Copier (G1/G2)</span>
            <button type="button" class="qs6-strat-toggle ${tgOn ? "on" : "off"}" data-action="toggle-system" data-system="tg_copier" data-enabled="${tgOn ? "1" : "0"}">
              ${tgOn ? "ON" : "OFF"}
            </button>
          </label>
          <label class="qs6-cfg-field">
            <span>Lot TG Copier / Layer</span>
            <input type="number" step="0.01" min="0.01" max="5.00" class="qs6-input qs6-mono" data-cfg-field="lotFixed" value="${lotFixed.toFixed(2)}" />
          </label>
          <label class="qs6-cfg-field">
            <span>Pure EA (XAUUSD Only)</span>
            <button type="button" class="qs6-strat-toggle ${pureEaOn ? "on" : "off"}" data-action="toggle-system" data-system="pure_ea" data-enabled="${pureEaOn ? "1" : "0"}">
              ${pureEaOn ? "ON" : "OFF"}
            </button>
          </label>
          <label class="qs6-cfg-field">
            <span>Lot Pure EA / Layer</span>
            <input type="number" step="0.01" min="0.01" max="5.00" class="qs6-input qs6-mono" data-cfg-field="lotPureEa" value="${lotPureEa.toFixed(2)}" />
          </label>
          <div class="qs6-copier-auto-note">
            <strong>Prioritas &amp; Lock:</strong> Grup 1 &gt; Pure EA (XAUUSD Rule-Only, Zero ML) &gt; Grup 2. Entry sumber lain ditahan sampai posisi aktif <strong>BE+ &amp; searah</strong>.<br />
            <strong>Pure EA HF M1 (6M Every-Tick Validated):</strong> <code>S02+S16+S18+S24+S25</code> · <code>M1</code> · <code>11.5/hari</code> · <code>SL 20-42p / TP 1.45R</code> · <code>1x0.10 Lot</code> · <code>BE +1p saat 5p ke TP</code>.
          </div>
        </div>

        <div class="qs6-copier-risk-strip qs6-mono">
          <span>Daily Loss: <strong>${esc(fmtMoney(risk.dailyLossUsed, ccy))} / ${esc(fmtMoney(risk.dailyLossLimit, ccy))}</strong></span>
          <span>·</span>
          <span>Open Exposure: <strong>${fmtNum(risk.openExposureLots, 2)} lot</strong></span>
          <span>·</span>
          <span>Max Risk Idea: <strong>5% Equity</strong></span>
        </div>
      </section>
    `;
  }

  /* ---------------- Section J: System Monitoring & Logs ---------------- */
  function renderSystemMonitorHtml(sys) {
    const svc = sys?.services || {};
    const files = sys?.files || {};
    const host = sys?.host || {};
    const logs = Array.isArray(sys?.logs) ? sys.logs : [];

    const okChip = (val, goodVal = "active") => {
      const s = String(val || "").toLowerCase();
      const good = s === goodVal.toLowerCase() || s === "ok" || s === "live";
      const warn = !good && (s.includes("shadow") || s.startsWith("active"));
      const cls = good ? "good" : warn ? "warn" : "bad";
      return `<span class="qs6-status-chip ${cls} qs6-mono">${esc(String(val || "unknown").toUpperCase())}</span>`;
    };

    const cpuTxt = host.cpuPercent !== undefined ? `${fmtNum(host.cpuPercent, 1)}%` : host.cpuLoad1m !== undefined ? `Load ${fmtNum(host.cpuLoad1m, 2)}` : "-";
    const ramTxt = host.memory?.usedPercent !== undefined ? `${fmtNum(host.memory.usedPercent, 1)}%` : host.memUsedPct !== undefined ? `${fmtNum(host.memUsedPct, 1)}%` : "-";

    return `
      <section class="qs6-panel">
        <div class="qs6-panel-head">
          <div class="qs6-panel-title">
            <h2>System Monitoring</h2>
            <span class="qs6-tag ${tagClass(sys?.dataStatus || "LIVE DATA")}">${esc(sys?.dataStatus || "LIVE DATA")}</span>
          </div>
          <button type="button" class="qs6-btn" data-action="refresh-logs">Refresh Logs</button>
        </div>

        <div class="qs6-kv-grid cols-4">
          <div class="qs6-kv-item">
            <span>MT5 Terminal</span>
            <div>${okChip(svc.mt5Terminal, "active")}</div>
          </div>
          <div class="qs6-kv-item">
            <span>Status Bot</span>
            <div>${okChip("active", "active")}</div>
          </div>
          <div class="qs6-kv-item">
            <span>EA Heartbeat</span>
            <strong class="qs6-mono ${svc.eaHeartbeat === "active" ? "pos" : "neg"}">${esc(svc.eaHeartbeat || "-")} (${svc.eaHeartbeatAgeSec ?? "-"}s)</strong>
          </div>
          <div class="qs6-kv-item">
            <span>VPS CPU / RAM</span>
            <strong class="qs6-mono">${esc(cpuTxt)} · ${esc(ramTxt)}</strong>
          </div>
        </div>

        <div class="qs6-subhead">
          <span>MT5 Experts &amp; EA Event Logs (Tail ${logs.length})</span>
        </div>
        <div class="qs6-log-box qs6-mono" id="qs6-log-box">
          ${
            logs.length > 0
              ? logs.slice().reverse().map((line) => `<div class="qs6-log-line">${esc(line)}</div>`).join("")
              : `<div class="qs6-log-line">Belum ada log terminal MT5 terbaca.</div>`
          }
        </div>
      </section>
    `;
  }

  /* ---------------- Section H: Trade Journal ---------------- */
  function renderJournalBodyHtml(jRes, ov) {
    const items = Array.isArray(jRes?.items) ? jRes.items : [];
    const total = num(jRes?.total, 0);
    const page = num(jRes?.page, 1);
    const totalPages = num(jRes?.totalPages, 1);
    const ccy = ov?.meta?.account?.currency || "USD";
    const srvOff = ov?.meta?.serverOffsetSec ?? 7200;

    return `
      <div class="qs6-table-wrap">
        <table class="qs6-table">
          <thead>
            <tr>
              <th>Waktu</th>
              <th>Ticket</th>
              <th>Dir</th>
              <th>Lot</th>
              <th>Pips</th>
              <th>R-Mult</th>
              <th>Net P/L</th>
              <th>Hasil</th>
              <th>Sumber / Alasan</th>
            </tr>
          </thead>
          <tbody class="qs6-mono">
            ${
              items.length > 0
                ? items
                    .map((t) => {
                      const plColor = t.netPL > 0 ? "var(--qs6-profit)" : t.netPL < 0 ? "var(--qs6-loss)" : "var(--qs6-muted)";
                      const expanded = state.expandedTradeId === t.id;
                      const exitBadgeCls = t.exitReason === "TP" || t.exitReason === "SL+" || t.exitReason === "HARVEST" ? "good" : t.exitReason === "SL" ? "bad" : "warn";
                      const tradePips =
                        t.pips !== null && t.pips !== undefined && Number.isFinite(Number(t.pips))
                          ? Number(t.pips)
                          : num(t.lot, 0) > 0
                            ? num(t.netPL, 0) / (num(t.lot, 0) * 10)
                            : null;
                      const priceMoveHtml =
                        num(t.openPrice, 0) > 0 && num(t.closePrice, 0) > 0
                          ? `Entry <strong>${fmtNum(t.openPrice, 2)}</strong> &rarr; Exit <strong>${fmtNum(t.closePrice, 2)}</strong> (${tradePips !== null ? `${fmtNum(tradePips, 1, true)} pips` : "-"}) | `
                          : "";
                      const slDetailTxt =
                        num(t.slPrice, 0) > 0
                          ? `SL ${fmtNum(t.slPrice, 2)}${t.slPips !== null ? ` (-${fmtNum(t.slPips, 1)}p)` : ""}`
                          : `SL ${t.slPips !== null ? `${fmtNum(t.slPips, 1)}p` : "-"}`;
                      const tpDetailTxt =
                        num(t.tpPrice, 0) > 0
                          ? `TP ${fmtNum(t.tpPrice, 2)}${t.tpPips !== null ? ` (+${fmtNum(t.tpPips, 1)}p)` : ""}`
                          : `TP ${t.tpPips !== null ? `${fmtNum(t.tpPips, 1)}p` : "-"}`;
                      const detailRow = expanded
                        ? `<tr class="qs6-expand-row"><td colspan="9" style="font-family:inherit;line-height:1.5;">
                            <div><strong style="color:var(--qs6-accent)">Entry (#${esc(t.positionId)}):</strong> ${esc(fmtReasonLabel(t.entryReason || "-"))}</div>
                            <div><strong style="color:${plColor}">Exit (${esc(t.exitReason || "CLOSED")}):</strong> ${esc(t.exitReasonLabel || "-")} · Comment: <code>${esc(t.comment || "-")}</code></div>
                            <div class="qs6-mono" style="font-size:11px;color:var(--qs6-muted);margin-top:3px;">
                              ${priceMoveHtml}${slDetailTxt} / ${tpDetailTxt} · Risk ${fmtMoney(t.initRisk, ccy)}
                            </div>
                          </td></tr>`
                        : "";
                      return `
                        <tr class="qs6-clickable" data-action="expand-trade" data-trade-id="${esc(t.id)}" title="Klik untuk melihat rincian entry & exit">
                          <td>${esc(formatUtcDateTime(t.closeUtc, state.tz, srvOff))}</td>
                          <td>#${esc(t.positionId)}</td>
                          <td style="color:${t.direction === "BUY" ? "var(--qs6-profit)" : "var(--qs6-loss)"}">${esc(t.direction)}</td>
                          <td>${fmtNum(t.lot, 2)}</td>
                          <td style="color:${plColor};font-weight:700;">${tradePips !== null ? `${fmtNum(tradePips, 1, true)}p` : "-"}</td>
                          <td style="color:${plColor}">${fmtNum(t.rMultiple, 2, true)}R</td>
                          <td style="color:${plColor}">${fmtMoney(t.netPL, ccy, true)}</td>
                          <td>
                            <span class="qs6-status-chip ${t.result === "WIN" ? "good" : t.result === "LOSS" ? "bad" : ""}">${esc(t.result)}</span>
                          </td>
                          <td class="qs6-reason-cell">
                            <span class="qs6-status-chip ${exitBadgeCls} qs6-mono" style="margin-right:5px;">${esc(t.exitReason || "CLOSE")}</span>${esc(fmtReasonLabel(t.entryReason || t.comment || "-"))}
                          </td>
                        </tr>
                        ${detailRow}
                      `;
                    })
                    .join("")
                : `<tr><td colspan="9" style="text-align:center;padding:22px;color:var(--qs6-muted);font-family:inherit">
                    Belum ada riwayat trade tertutup.
                  </td></tr>`
            }
          </tbody>
        </table>
      </div>

      <div class="qs6-pagination qs6-mono">
        <span>Total: ${esc(total)} trades · Page ${esc(page)} / ${esc(totalPages)}</span>
        <div style="display:flex;gap:6px">
          <button type="button" class="qs6-btn" data-action="journal-prev" ${page <= 1 ? "disabled" : ""}>Prev</button>
          <button type="button" class="qs6-btn" data-action="journal-next" ${page >= totalPages ? "disabled" : ""}>Next</button>
        </div>
      </div>
    `;
  }

  function aggregateEntryStats(rawRows, mode, customFrom, customTo) {
    const src = Array.isArray(rawRows) ? rawRows : [];
    const filtered =
      mode === "custom"
        ? src.filter((r) => (!customFrom || r.date >= customFrom) && (!customTo || r.date <= customTo))
        : src;

    if (mode === "daily" || mode === "custom") {
      return filtered.map((r) => ({
        key: r.date,
        label: r.date,
        from: r.date,
        to: r.date,
        entries: num(r.entries, 0),
        wins: num(r.wins, 0),
        losses: num(r.losses, 0),
        netPL: num(r.netPL, 0),
      }));
    }

    const map = new Map();
    for (const r of filtered) {
      const dStr = String(r.date || "");
      if (!/^\d{4}-\d{2}-\d{2}$/.test(dStr)) continue;
      let key = "";
      let label = "";
      let from = dStr;
      let to = dStr;

      if (mode === "weekly") {
        const dt = new Date(`${dStr}T00:00:00Z`);
        const dow = (dt.getUTCDay() + 6) % 7; // Mon=0 .. Sun=6
        const mon = new Date(dt.getTime() - dow * 86400 * 1000);
        const sun = new Date(mon.getTime() + 6 * 86400 * 1000);
        from = mon.toISOString().slice(0, 10);
        to = sun.toISOString().slice(0, 10);
        key = from;
        label = `${from} ~ ${to.slice(5)}`;
      } else {
        // monthly
        key = dStr.slice(0, 7);
        const [yr, mo] = key.split("-").map((x) => parseInt(x, 10));
        const lastDay = new Date(Date.UTC(yr, mo, 0)).getUTCDate();
        from = `${key}-01`;
        to = `${key}-${String(lastDay).padStart(2, "0")}`;
        label = key;
      }

      const cur = map.get(key) || { key, label, from, to, entries: 0, wins: 0, losses: 0, netPL: 0 };
      cur.entries += num(r.entries, 0);
      cur.wins += num(r.wins, 0);
      cur.losses += num(r.losses, 0);
      cur.netPL = Math.round((cur.netPL + num(r.netPL, 0)) * 100) / 100;
      map.set(key, cur);
    }

    return Array.from(map.values()).sort((a, b) => (a.key < b.key ? 1 : -1));
  }

  function renderDailyEntryRailHtml(ov) {
    const rawRows = Array.isArray(ov?.dailyStats) ? ov.dailyStats : [];
    const perf = ov?.performance || {};
    const ccy = ov?.meta?.account?.currency || "USC";
    const rows = aggregateEntryStats(rawRows, "daily", "", "");
    const maxEntries = rows.reduce((m, r) => Math.max(m, num(r.entries, 0)), 1);

    const totEntries = rows.reduce((s, r) => s + r.entries, 0);
    const totWins = rows.reduce((s, r) => s + r.wins, 0);
    const totLosses = rows.reduce((s, r) => s + r.losses, 0);
    const totPL = rows.reduce((s, r) => s + r.netPL, 0);
    const totWL = totWins + totLosses;
    const wrPct = totWL > 0 ? (totWins / totWL) * 100 : 0;
    const avgPerDay = rows.length > 0 ? totEntries / rows.length : 0;
    const bestRow = rows.reduce((best, r) => (!best || r.netPL > best.netPL ? r : best), null);

    return `
      <section class="qs6-panel qs6-daily-rail-panel">
        <div class="qs6-panel-head">
          <div class="qs6-panel-title">
            <h2>Ringkasan Entry (MT5)</h2>
            <span class="qs6-tag">${esc(state.period.toUpperCase())}</span>
          </div>
          <span class="qs6-panel-sub qs6-mono">Hari ini: <strong>${esc(perf.todayEntries ?? 0)}x</strong> · Avg ${esc(fmtNum(avgPerDay, 1))}/hr</span>
        </div>

        <div class="qs6-entry-summary-strip qs6-mono">
          <div class="qs6-entry-stat">
            <span>Total Entry</span>
            <strong>${esc(totEntries)}x</strong>
            <small>Avg ${esc(fmtNum(avgPerDay, 1))}/hr · Hari ini ${esc(perf.todayEntries ?? 0)}x</small>
          </div>
          <div class="qs6-entry-stat">
            <span>Win Rate</span>
            <strong style="color:${wrPct >= 55 ? "var(--qs6-profit)" : "var(--qs6-text)"}">${esc(fmtNum(wrPct, 1))}%</strong>
            <small>${esc(totWins)}W / ${esc(totLosses)}L</small>
          </div>
          <div class="qs6-entry-stat">
            <span>Net P/L</span>
            <strong class="${totPL > 0 ? "pos" : totPL < 0 ? "neg" : ""}">${esc(fmtMoney(totPL, ccy, true))}</strong>
            <small>${bestRow ? `Best: ${esc(bestRow.label)}` : "-"}</small>
          </div>
        </div>

        ${
          rows.length === 0
            ? `<div class="qs6-empty-inline">Belum ada histori entry pada periode ini.</div>`
            : `<div class="qs6-daily-list qs6-daily-list-fill">
                ${rows
                  .slice(0, 10)
                  .map((r) => {
                    const pct = Math.max(8, Math.round((num(r.entries, 0) / maxEntries) * 100));
                    const plCls = r.netPL > 0 ? "pos" : r.netPL < 0 ? "neg" : "";
                    return `
                      <button type="button" class="qs6-daily-row" data-action="jump-range" data-from="${esc(r.from)}" data-to="${esc(r.to)}" title="Klik untuk filter Trade Journal periode ${esc(r.label)}">
                        <div class="qs6-daily-row-top qs6-mono">
                          <span>${esc(r.label)}</span>
                          <strong>${esc(r.entries)} entry</strong>
                          <span class="qs6-muted">${esc(r.wins)}W/${esc(r.losses)}L</span>
                          <span class="${plCls}">${esc(fmtMoney(r.netPL, ccy, true))}</span>
                        </div>
                        <div class="qs6-daily-bar-track"><div class="qs6-daily-bar-fill" style="width:${pct}%"></div></div>
                      </button>
                    `;
                  })
                  .join("")}
              </div>`
        }
        <div class="qs6-daily-rail-foot qs6-muted">Klik baris periode untuk memfilter tabel Trade Journal di bawah.</div>
      </section>
    `;
  }

  function renderTradeJournalSectionHtml(jRes, ov) {
    const f = state.journalFilter;
    const perf = ov?.performance || {};
    const ccy = ov?.meta?.account?.currency || "USD";

    return `
      <section class="qs6-panel">
        <div class="qs6-panel-head">
          <div class="qs6-panel-title">
            <h2>Riwayat Trade</h2>
            <span class="qs6-tag ${tagClass(jRes?.dataStatus || "LIVE DATA")}">${esc(jRes?.dataStatus || "LIVE DATA")}</span>
          </div>
          <div style="display:flex;gap:8px;flex-wrap:wrap;">
            <button type="button" class="qs6-btn" data-action="export-csv">Export CSV</button>
          </div>
        </div>

        <div class="qs6-history-summary qs6-mono">
          <span>Periode: <strong>${esc(state.period.toUpperCase())}</strong></span>
          <span>Net P/L: <strong class="${num(perf.netProfit, 0) >= 0 ? "pos" : "neg"}">${esc(fmtMoney(perf.netProfit, ccy, true))}</strong></span>
          <span>Total: <strong>${esc(perf.totalTrades ?? 0)}</strong> (${esc(perf.wins ?? 0)}W / ${esc(perf.losses ?? 0)}L · ${esc(fmtNum(perf.winRate, 1))}%)</span>
          <span>Hari ini: <strong>${esc(perf.todayEntries ?? 0)} entry</strong></span>
        </div>

        <div class="qs6-toolbar">
          <input type="search" class="qs6-input" placeholder="Cari ticket / alasan / comment..." value="${esc(f.search)}" data-filter="search" />
          <select class="qs6-select" data-filter="result" aria-label="Filter Result">
            <option value="">Semua Hasil</option>
            <option value="WIN" ${f.result === "WIN" ? "selected" : ""}>WIN</option>
            <option value="LOSS" ${f.result === "LOSS" ? "selected" : ""}>LOSS</option>
          </select>
          <input type="date" class="qs6-input" value="${esc(f.from)}" data-filter="from" aria-label="Dari tanggal" />
          <input type="date" class="qs6-input" value="${esc(f.to)}" data-filter="to" aria-label="Sampai tanggal" />
        </div>

        <div id="qs6-journal-body-slot">
          ${renderJournalBodyHtml(jRes, ov)}
        </div>
      </section>
    `;
  }

  /* ---------------- Chart Management ---------------- */
  function destroyMainChartOnly() {
    if (state.mainChart) {
      try {
        state.mainChart.remove();
      } catch {}
      state.mainChart = null;
    }
    state.candleSeries = null;
    state.areaSeries = null;
    state.volumeSeries = null;
    state.ema20Series = null;
    state.ema50Series = null;
    state.ema200Series = null;
    if (state.rsiChart) {
      try {
        state.rsiChart.remove();
      } catch {}
    }
    state.rsiChart = null;
    state.rsiSeries = null;
    state.priceLines = [];
    state.bidPriceLine = null;
    state.askPriceLine = null;
  }

  function destroyCharts() {
    if (state.resizeObserver) {
      try {
        state.resizeObserver.disconnect();
      } catch {}
      state.resizeObserver = null;
    }
    destroyMainChartOnly();
    if (state.equityChart) {
      try {
        state.equityChart.remove();
      } catch {}
      state.equityChart = null;
    }
    state.equitySeries = null;
  }

  function getActivePriceSeries() {
    return state.chartStyle === "area" && state.areaSeries ? state.areaSeries : state.candleSeries;
  }

  function updateLegendBar(bar, ema20Val, ema50Val, ema200Val, volVal) {
    const el = document.getElementById("qs6-leg-ohlc");
    if (!el || !bar) return;
    const digits = num(state.candlesData?.digits ?? state.overview?.market?.digits, 2);
    const openVal = num(bar.open ?? bar.value, 0);
    const highVal = num(bar.high ?? bar.value, 0);
    const lowVal = num(bar.low ?? bar.value, 0);
    const closeVal = num(bar.close ?? bar.value, 0);
    const diff = closeVal - openVal;
    const pct = openVal > 0 ? (diff / openVal) * 100 : 0;
    const cls = closeVal >= openVal ? "color:var(--qs6-profit)" : "color:var(--qs6-loss)";
    const parts = [
      `O <strong>${fmtNum(openVal, digits)}</strong>`,
      `H <strong>${fmtNum(highVal, digits)}</strong>`,
      `L <strong>${fmtNum(lowVal, digits)}</strong>`,
      `C <strong style="${cls}">${fmtNum(closeVal, digits)}</strong>`,
      `<span style="${cls}">${fmtNum(diff, digits, true)} (${fmtNum(pct, 2, true)}%)</span>`,
    ];
    const v = volVal ?? bar.volume;
    if (state.overlays.volume && Number.isFinite(v)) {
      parts.push(`<span>Vol ${Number(v).toLocaleString("en-US")}</span>`);
    }
    if (state.overlays.ema20 && Number.isFinite(ema20Val)) {
      parts.push(`<span style="color:var(--qs6-ema20)">E20 ${fmtNum(ema20Val, digits)}</span>`);
    }
    if (state.overlays.ema50 && Number.isFinite(ema50Val)) {
      parts.push(`<span style="color:var(--qs6-ema50)">E50 ${fmtNum(ema50Val, digits)}</span>`);
    }
    if (state.overlays.ema200 && Number.isFinite(ema200Val)) {
      parts.push(`<span style="color:var(--qs6-ema200)">E200 ${fmtNum(ema200Val, digits)}</span>`);
    }
    el.innerHTML = parts.join(" · ");
  }

  function updateBarCountdown() {
    const el = document.getElementById("qs6-bar-countdown");
    if (!el) return;
    const bars = state.candlesData?.candles;
    const tfSec = TF_SECONDS[state.tf] || 900;
    if (!Array.isArray(bars) || bars.length === 0) {
      el.textContent = `Next ${state.tf}: --:--`;
      return;
    }
    const lastTime = bars[bars.length - 1].time;
    const nowUtc = Math.floor(Date.now() / 1000);
    let rem = lastTime + tfSec - nowUtc;
    if (rem < -120) {
      el.textContent = `${state.tf} MARKET IDLE`;
      return;
    }
    if (rem < 0) rem = 0;
    const hh = Math.floor(rem / 3600);
    const mm = Math.floor((rem % 3600) / 60);
    const ss = rem % 60;
    const txt =
      hh > 0
        ? `${String(hh).padStart(2, "0")}:${String(mm).padStart(2, "0")}:${String(ss).padStart(2, "0")}`
        : `${String(mm).padStart(2, "0")}:${String(ss).padStart(2, "0")}`;
    el.textContent = `Next ${state.tf}: ${txt}`;
  }

  function frameChartDefault() {
    const len = state.candlesData?.candles?.length || 0;
    if (!state.mainChart || len === 0) return;
    state.mainChart.timeScale().setVisibleLogicalRange({
      from: Math.max(0, len - 75),
      to: len + 6,
    });
  }

  function applyChartStyleOptions() {
    if (!state.candleSeries || !state.areaSeries) return;
    const isArea = state.chartStyle === "area";
    const isHollow = state.chartStyle === "hollow";
    state.candleSeries.applyOptions({
      visible: !isArea,
      upColor: isHollow ? "rgba(50, 213, 131, 0.10)" : "#32D583",
      downColor: "#FF6B78",
      borderVisible: true,
      borderUpColor: "#32D583",
      borderDownColor: "#FF6B78",
      wickUpColor: "rgba(50, 213, 131, 0.85)",
      wickDownColor: "rgba(255, 107, 120, 0.85)",
    });
    state.areaSeries.applyOptions({ visible: isArea });
  }

  function updateBidAskPriceLines() {
    const targetSeries = getActivePriceSeries();
    const altSeries = state.chartStyle === "area" ? state.candleSeries : state.areaSeries;
    if (!targetSeries) return;

    for (const s of [targetSeries, altSeries]) {
      if (!s) continue;
      if (state.bidPriceLine) {
        try {
          s.removePriceLine(state.bidPriceLine);
        } catch {}
      }
      if (state.askPriceLine) {
        try {
          s.removePriceLine(state.askPriceLine);
        } catch {}
      }
    }
    state.bidPriceLine = null;
    state.askPriceLine = null;

    const mkt = state.overview?.market;
    const bid = num(mkt?.bid, 0);
    const ask = num(mkt?.ask, 0);
    if (bid > 0) {
      state.bidPriceLine = targetSeries.createPriceLine({
        price: bid,
        color: "#2AD18C",
        lineWidth: 1,
        lineStyle: 2,
        axisLabelVisible: true,
        title: "BID",
      });
    }
    if (ask > 0 && ask > bid) {
      state.askPriceLine = targetSeries.createPriceLine({
        price: ask,
        color: "rgba(255, 107, 120, 0.72)",
        lineWidth: 1,
        lineStyle: 3,
        axisLabelVisible: false,
        title: "ASK",
      });
    }
  }

  function toChartEquityPoints(curve) {
    if (!Array.isArray(curve) || curve.length === 0) return [];
    const sorted = curve
      .map((p) => ({ time: Number(p?.time), value: Number(p?.cumPL) }))
      .filter((p) => Number.isFinite(p.time) && p.time > 0 && Number.isFinite(p.value))
      .sort((a, b) => a.time - b.time);
    const out = [];
    for (const pt of sorted) {
      const last = out[out.length - 1];
      if (last && last.time === pt.time) {
        last.value = pt.value;
      } else {
        out.push(pt);
      }
    }
    return out;
  }

  function initMiniEquityChart() {
    const wrap = document.getElementById("qs6-mini-equity-canvas");
    const points = toChartEquityPoints(state.overview?.performance?.equityCurve);
    if (!wrap || !window.LightweightCharts || points.length === 0) return;

    const chart = window.LightweightCharts.createChart(wrap, {
      width: wrap.clientWidth || 180,
      height: wrap.clientHeight || 72,
      layout: {
        background: { type: "solid", color: "#080E17" },
        textColor: "#98A7B8",
        fontFamily: "Geist Mono, monospace",
        fontSize: 9,
        attributionLogo: false,
      },
      grid: {
        vertLines: { visible: false },
        horzLines: { color: "rgba(255, 255, 255, 0.055)", style: 1 },
      },
      rightPriceScale: { visible: false, borderVisible: false },
      timeScale: { borderVisible: false, visible: false },
      crosshair: { horzLine: { visible: false }, vertLine: { visible: false } },
      handleScroll: false,
      handleScale: false,
    });

    const lastVal = points[points.length - 1]?.value ?? 0;
    const lineColor = lastVal >= 0 ? "#32D583" : "#FF6B78";
    const series = chart.addAreaSeries({
      lineColor,
      topColor: lastVal >= 0 ? "rgba(50, 213, 131, 0.30)" : "rgba(255, 107, 120, 0.30)",
      bottomColor: "rgba(8, 14, 23, 0.02)",
      lineWidth: 2,
      priceLineVisible: false,
      lastValueVisible: false,
    });
    try {
      series.setData(points);
      chart.timeScale().fitContent();
    } catch {}
    state.equityChart = chart;
    state.equitySeries = series;
  }

  function applyCandlesToChart() {
    const res = state.candlesData;
    if (!state.candleSeries || !res || !Array.isArray(res.candles)) return;

    applyChartStyleOptions();
    state.candleSeries.setData(res.candles);
    if (state.areaSeries) {
      state.areaSeries.setData(res.candles.map((c) => ({ time: c.time, value: c.close })));
    }

    if (state.volumeSeries) {
      state.volumeSeries.applyOptions({ visible: state.overlays.volume });
      state.volumeSeries.setData(
        res.candles.map((c) => ({
          time: c.time,
          value: c.volume || 0,
          color: c.close >= c.open ? "rgba(50, 213, 131, 0.24)" : "rgba(255, 107, 120, 0.24)",
        })),
      );
    }

    if (state.ema20Series) {
      state.ema20Series.applyOptions({ visible: state.overlays.ema20 });
      state.ema20Series.setData(res.ema20 || []);
    }
    if (state.ema50Series) {
      state.ema50Series.applyOptions({ visible: state.overlays.ema50 });
      state.ema50Series.setData(res.ema50 || []);
    }
    if (state.ema200Series) {
      state.ema200Series.applyOptions({ visible: state.overlays.ema200 });
      state.ema200Series.setData(res.ema200 || []);
    }
    const rsiWrap = document.getElementById("qs6-rsi-wrap");
    if (rsiWrap) rsiWrap.style.display = state.overlays.rsi14 ? "block" : "none";
    if (state.rsiSeries) {
      state.rsiSeries.setData(res.rsi14 || []);
      const lastRsi = res.rsi14?.length ? res.rsi14[res.rsi14.length - 1].value : null;
      const rsiValEl = document.getElementById("qs6-rsi-val");
      if (rsiValEl) rsiValEl.textContent = Number.isFinite(lastRsi) ? fmtNum(lastRsi, 2) : "-";
    }

    for (const pl of state.priceLines) {
      try {
        state.candleSeries.removePriceLine(pl);
      } catch {}
    }
    state.priceLines = [];

    if (state.overlays.lines && Array.isArray(res.openPositionLines)) {
      for (const pos of res.openPositionLines) {
        const isBuy = String(pos.direction || "").toUpperCase() === "BUY";
        const op = num(pos.openPrice, 0);
        if (op > 0) {
          state.priceLines.push(
            state.candleSeries.createPriceLine({
              price: op,
              color: "#2AD18C",
              lineWidth: 1,
              lineStyle: 2,
              axisLabelVisible: true,
              title: `${pos.direction} #${pos.ticket}`,
            }),
          );
        }
        if (num(pos.sl, 0) > 0) {
          const slPips = op > 0 ? (isBuy ? (num(pos.sl) - op) * 10 : (op - num(pos.sl)) * 10) : null;
          state.priceLines.push(
            state.candleSeries.createPriceLine({
              price: num(pos.sl),
              color: pos.slProtected ? "#22C55E" : "#FF6B78",
              lineWidth: 1,
              lineStyle: 3,
              axisLabelVisible: true,
              title: `${pos.slProtected ? "SL+" : "SL"}${slPips !== null ? ` (${fmtNum(slPips, 1, true)}p)` : ""}`,
            }),
          );
        }
        if (num(pos.tp, 0) > 0) {
          const tpPips = op > 0 ? (isBuy ? (num(pos.tp) - op) * 10 : (op - num(pos.tp)) * 10) : null;
          state.priceLines.push(
            state.candleSeries.createPriceLine({
              price: num(pos.tp),
              color: "#32D583",
              lineWidth: 1,
              lineStyle: 3,
              axisLabelVisible: true,
              title: `TP${tpPips !== null ? ` (${fmtNum(tpPips, 1, true)}p)` : ""}`,
            }),
          );
        }
      }
    }

    updateBidAskPriceLines();

    if (Array.isArray(res.tradeMarkers)) {
      state.candleSeries.setMarkers(
        res.tradeMarkers.map((m) => ({
          time: m.time,
          position: m.position || "belowBar",
          color: m.netPL >= 0 ? "#32D583" : "#FF6B78",
          shape: m.direction === "SELL" ? "arrowDown" : "arrowUp",
          text: `${m.direction} ${m.pips !== null && m.pips !== undefined ? `${fmtNum(m.pips, 1, true)}p` : `${m.netPL >= 0 ? "+" : ""}${fmtNum(m.rMultiple, 1)}R`}`,
        })),
      );
    }

    if (res.candles.length > 0) {
      const last = res.candles[res.candles.length - 1];
      const lastE20 = res.ema20?.length ? res.ema20[res.ema20.length - 1].value : undefined;
      const lastE50 = res.ema50?.length ? res.ema50[res.ema50.length - 1].value : undefined;
      const lastE200 = res.ema200?.length ? res.ema200[res.ema200.length - 1].value : undefined;
      updateLegendBar(last, lastE20, lastE50, lastE200, last.volume);
    }
    updateBarCountdown();
  }

  function initMainCandlestickChart() {
    const wrap = document.getElementById("qs6-candlestick-canvas");
    if (!wrap || !window.LightweightCharts || state.subtab !== "live") return;

    const tzOffsetSec =
      state.tz === "UTC"
        ? 0
        : state.tz === "BROKER"
          ? num(state.overview?.meta?.serverOffsetSec, 7200)
          : 7 * 3600;

    const LWC = window.LightweightCharts;
    const months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
    const sym = state.overview?.market?.symbol || "XAUUSD";

    const chart = LWC.createChart(wrap, {
      width: wrap.clientWidth || 720,
      height: wrap.clientHeight || 420,
      layout: {
        background: { type: "solid", color: "#080E17" },
        textColor: "#98A7B8",
        fontFamily: "Geist Mono, monospace",
        fontSize: 11,
        attributionLogo: false,
      },
      watermark: {
        visible: true,
        fontSize: 26,
        horzAlign: "center",
        vertAlign: "center",
        color: "rgba(242, 246, 250, 0.045)",
        text: `${sym} · ${state.tf} · QUANT-STACK V6.0`,
      },
      grid: {
        vertLines: { color: "rgba(255, 255, 255, 0.05)", style: 1 },
        horzLines: { color: "rgba(255, 255, 255, 0.05)", style: 1 },
      },
      crosshair: {
        mode: LWC.CrosshairMode.Normal,
        vertLine: { color: "#2AD18C", width: 1, style: 3, labelBackgroundColor: "#142336" },
        horzLine: { color: "#2AD18C", width: 1, style: 3, labelBackgroundColor: "#142336" },
      },
      rightPriceScale: {
        borderColor: "rgba(255, 255, 255, 0.13)",
        scaleMargins: { top: 0.1, bottom: 0.24 },
      },
      timeScale: {
        borderColor: "rgba(255, 255, 255, 0.13)",
        barSpacing: 10,
        minBarSpacing: 4,
        rightOffset: 8,
        timeVisible: true,
        secondsVisible: false,
        tickMarkFormatter: (time, tickMarkType) => {
          const unixSec = typeof time === "number" ? time : 0;
          const d = new Date((unixSec + tzOffsetSec) * 1000);
          const yr = d.getUTCFullYear();
          const mo = months[d.getUTCMonth()];
          const dy = String(d.getUTCDate()).padStart(2, "0");
          const hh = String(d.getUTCHours()).padStart(2, "0");
          const mm = String(d.getUTCMinutes()).padStart(2, "0");
          const ss = String(d.getUTCSeconds()).padStart(2, "0");
          const TMT = LWC.TickMarkType || {};
          if (tickMarkType === TMT.Year || tickMarkType === 0) return `${yr}`;
          if (tickMarkType === TMT.Month || tickMarkType === 1) return `${mo} '${String(yr).slice(-2)}`;
          if (tickMarkType === TMT.DayOfMonth || tickMarkType === 2) return `${dy} ${mo}`;
          if (tickMarkType === TMT.TimeWithSeconds || tickMarkType === 4) return `${hh}:${mm}:${ss}`;
          return `${hh}:${mm}`;
        },
      },
      localization: {
        timeFormatter: (unixSec) => {
          const d = new Date((unixSec + tzOffsetSec) * 1000);
          const mo = String(d.getUTCMonth() + 1).padStart(2, "0");
          const dy = String(d.getUTCDate()).padStart(2, "0");
          const hh = String(d.getUTCHours()).padStart(2, "0");
          const mm = String(d.getUTCMinutes()).padStart(2, "0");
          return `${dy}/${mo} ${hh}:${mm}`;
        },
      },
    });

    const candleSeries = chart.addCandlestickSeries({
      upColor: "#32D583",
      downColor: "#FF6B78",
      borderVisible: true,
      borderUpColor: "#32D583",
      borderDownColor: "#FF6B78",
      wickUpColor: "rgba(50, 213, 131, 0.85)",
      wickDownColor: "rgba(255, 107, 120, 0.85)",
    });

    const areaSeries = chart.addAreaSeries({
      visible: state.chartStyle === "area",
      lineColor: "#2AD18C",
      topColor: "rgba(42, 209, 140, 0.28)",
      bottomColor: "rgba(8, 14, 23, 0.02)",
      lineWidth: 2,
    });

    const volumeSeries = chart.addHistogramSeries({
      priceFormat: { type: "volume" },
      priceScaleId: "qs6-vol",
    });
    chart.priceScale("qs6-vol").applyOptions({
      scaleMargins: { top: 0.85, bottom: 0 },
    });

    const curved = LWC.LineType?.Curved ?? 2;
    const ema20Series = chart.addLineSeries({
      color: "#2AD18C",
      lineWidth: 1.5,
      lineType: curved,
      priceLineVisible: false,
      lastValueVisible: false,
    });
    const ema50Series = chart.addLineSeries({
      color: "#38BDF8",
      lineWidth: 1.5,
      lineType: curved,
      priceLineVisible: false,
      lastValueVisible: false,
    });
    const ema200Series = chart.addLineSeries({
      color: "#F7C152",
      lineWidth: 1.5,
      lineType: curved,
      lineStyle: 2,
      priceLineVisible: false,
      lastValueVisible: false,
    });

    state.mainChart = chart;
    state.candleSeries = candleSeries;
    state.areaSeries = areaSeries;
    state.volumeSeries = volumeSeries;
    state.ema20Series = ema20Series;
    state.ema50Series = ema50Series;
    state.ema200Series = ema200Series;

    const rsiCanvas = document.getElementById("qs6-rsi-canvas");
    if (rsiCanvas) {
      const rsiChart = LWC.createChart(rsiCanvas, {
        width: rsiCanvas.clientWidth || wrap.clientWidth,
        height: 96,
        layout: { background: { color: "transparent" }, textColor: "#8C98AD", fontFamily: "Geist Mono, monospace", fontSize: 10 },
        grid: { vertLines: { color: "rgba(148,163,184,0.06)" }, horzLines: { color: "rgba(148,163,184,0.08)" } },
        rightPriceScale: { borderColor: "rgba(148,163,184,0.16)", scaleMargins: { top: 0.1, bottom: 0.1 } },
        timeScale: { borderColor: "rgba(148,163,184,0.16)", timeVisible: true, secondsVisible: false },
        crosshair: { mode: LWC.CrosshairMode.Normal },
      });
      const rsiSeries = rsiChart.addLineSeries({
        color: "#22D3EE",
        lineWidth: 1.6,
        priceLineVisible: false,
        lastValueVisible: true,
        autoscaleInfoProvider: () => ({ priceRange: { minValue: 15, maxValue: 85 } }),
      });
      rsiSeries.createPriceLine({ price: 70, color: "rgba(248,113,113,0.45)", lineWidth: 1, lineStyle: 2, axisLabelVisible: true, title: "70" });
      rsiSeries.createPriceLine({ price: 50, color: "rgba(148,163,184,0.30)", lineWidth: 1, lineStyle: 2, axisLabelVisible: false, title: "" });
      rsiSeries.createPriceLine({ price: 30, color: "rgba(52,211,153,0.45)", lineWidth: 1, lineStyle: 2, axisLabelVisible: true, title: "30" });
      chart.timeScale().subscribeVisibleLogicalRangeChange((range) => {
        if (range && state.rsiChart) {
          try {
            state.rsiChart.timeScale().setVisibleLogicalRange(range);
          } catch {}
        }
      });
      state.rsiChart = rsiChart;
      state.rsiSeries = rsiSeries;
    }

    applyCandlesToChart();
    if (state.candlesData?.candles?.length) {
      frameChartDefault();
    }

    chart.subscribeCrosshairMove((param) => {
      if (!param || !param.time) {
        const bars = state.candlesData?.candles;
        if (bars?.length) {
          const last = bars[bars.length - 1];
          const l20 = state.candlesData.ema20?.at(-1)?.value;
          const l50 = state.candlesData.ema50?.at(-1)?.value;
          const l200 = state.candlesData.ema200?.at(-1)?.value;
          updateLegendBar(last, l20, l50, l200, last.volume);
        }
        return;
      }
      const bar = param.seriesData.get(candleSeries) || param.seriesData.get(areaSeries);
      if (!bar) return;
      const e20 = param.seriesData.get(ema20Series)?.value;
      const e50 = param.seriesData.get(ema50Series)?.value;
      const e200 = param.seriesData.get(ema200Series)?.value;
      const volPoint = param.seriesData.get(volumeSeries)?.value;
      updateLegendBar(bar, e20, e50, e200, volPoint);
    });
  }

  function syncChartDimensions() {
    const cWrap = document.getElementById("qs6-candlestick-canvas");
    if (cWrap && state.mainChart && cWrap.clientWidth > 0 && cWrap.clientHeight > 0) {
      state.mainChart.applyOptions({ width: cWrap.clientWidth, height: cWrap.clientHeight });
    }
    const rWrap = document.getElementById("qs6-rsi-canvas");
    if (rWrap && state.rsiChart && rWrap.clientWidth > 0) {
      state.rsiChart.applyOptions({ width: rWrap.clientWidth, height: 96 });
    }
    const eqWrap = document.getElementById("qs6-mini-equity-canvas");
    if (eqWrap && state.equityChart && eqWrap.clientWidth > 0 && eqWrap.clientHeight > 0) {
      state.equityChart.applyOptions({ width: eqWrap.clientWidth, height: eqWrap.clientHeight });
      state.equityChart.timeScale().fitContent();
    }
  }

  function setupResizeObserver() {
    if (state.resizeObserver) state.resizeObserver.disconnect();
    if (typeof ResizeObserver === "undefined") return;
    state.resizeObserver = new ResizeObserver(() => {
      syncChartDimensions();
    });
    const cWrap = document.getElementById("qs6-candlestick-canvas");
    if (cWrap) state.resizeObserver.observe(cWrap);
  }

  function switchSubtab(nextTab) {
    const resolved = SUBTABS.some((t) => t.id === nextTab) ? nextTab : "live";
    state.subtab = resolved;

    document.querySelectorAll('#qs6-terminal-root [data-action="subtab"][role="tab"]').forEach((btn) => {
      const active = btn.dataset.subtab === resolved;
      btn.classList.toggle("active", active);
      btn.setAttribute("aria-selected", active ? "true" : "false");
    });

    document.querySelectorAll("#qs6-terminal-root .qs6-tab-pane").forEach((pane) => {
      pane.hidden = pane.dataset.pane !== resolved;
    });

    if (resolved === "live") {
      requestAnimationFrame(() => {
        if (!state.mainChart) {
          initMainCandlestickChart();
          setupResizeObserver();
        } else {
          syncChartDimensions();
        }
      });
    }
  }

  function updateSubNavBadgesInPlace() {
    const badges = getSubNavBadges(state.overview, null, state.journalData);
    for (const t of SUBTABS) {
      const el = document.getElementById(`qs6-nav-badge-${t.id}`);
      const b = badges[t.id];
      if (el && b) {
        el.textContent = b.text;
        el.className = `qs6-subnav-badge qs6-mono ${b.cls}`;
      }
    }
    const mkt = state.overview?.market || {};
    const digits = num(mkt.digits, 2);
    const navBidAsk = document.getElementById("qs6-nav-bidask");
    if (navBidAsk) navBidAsk.textContent = `${fmtNum(mkt.bid, digits)} / ${fmtNum(mkt.ask, digits)}`;
  }

  /* ---------------- Live Info & Diagnostics Guide (Tab 4: Informasi) ---------------- */
  function renderInfoGuideHtml(ov) {
    const ea = ov?.eaIntelligence || {};
    const exp = ea.decisionExplain || {};
    const risk = ov?.risk || {};
    const perf = ov?.performance || {};
    const mkt = ov?.market || {};
    const ccy = ov?.meta?.account?.currency || "USC";

    const rt = ov?.runtimeConfig || {};
    const equity = Math.max(0, num(perf.equity, 0));
    const paceMode = String(risk.paceMode || "TURBO").toUpperCase();
    const baseLot = num(
      risk.lotPerLayer,
      paceMode === "NORMAL" ? 0.04 : paceMode === "BOOST" ? 0.06 : 0.08,
    );
    const maxRiskPct = 5.0;
    const maxRiskMoney = equity * (maxRiskPct / 100.0);

    // Live simulation of flexible lot sizing under 5% idea risk cap
    const calcLot = (layers, slPips) => {
      if (equity <= 0 || slPips <= 0) return baseLot;
      const lossPer1Lot = slPips * 10.0;
      const raw = maxRiskMoney / (layers * lossPer1Lot);
      const floored = Math.max(0.01, Math.floor((raw + 1e-9) * 100) / 100);
      return Math.min(baseLot, floored);
    };

    const simSlPips = 60;
    const eaEstLot = calcLot(2, simSlPips);
    const eaCapped = eaEstLot < baseLot - 1e-6;

    const gateTone = (txt) => {
      const u = String(txt || "").toUpperCase();
      if (u.startsWith("PASS") || u.startsWith("ACTIVE") || u.startsWith("EXECUTED")) return "good";
      if (u.startsWith("BLOCK") || u.startsWith("VETO") || u.startsWith("LOCKED") || u.startsWith("OFF")) return "bad";
      return "warn";
    };

    const gates = [
      { label: "1. Target & Daily Guard", val: exp.dailyGate || `Mode ${paceMode}` },
      { label: "2. Sesi Trading", val: exp.sessionGate || mkt.session || "-" },
      { label: "3. Regime / Spread / News", val: exp.regimeGate || mkt.regime || "-" },
      { label: "4. Setup Strategi", val: exp.setupGate || "-" },
      { label: "5. Risk & Eksposur", val: exp.riskGate || "-" },
    ];

    const headline = exp.headline || (ea.openPositionsCount > 0 ? "Posisi Berjalan (Monitoring SL+/TP)" : "QuantStack V6 Siap");
    const detail = exp.detail || "Mode Auto-Trade aktif. Eksekusi mengikuti sinyal dengan proteksi Risk Manager & SL+.";
    const coolSec = num(exp.cooldownSec, 0);

    return `
      <section class="qs6-panel qs6-info-guide">
        <div class="qs6-panel-head">
          <div class="qs6-panel-title">
            <h2>Pusat Informasi &amp; Diagnostik Live</h2>
            <span class="qs6-sub">Status eksekutor, manajemen lot fleksibel, dan aturan proteksi aktif</span>
          </div>
          <span class="qs6-status-chip good qs6-mono">AUTO TRADE</span>
        </div>

        <div class="qs6-info-grid">
          <div class="qs6-info-card">
            <div class="qs6-info-card-head">
              <h3>1. Kenapa Bot Belum Entry Sekarang?</h3>
              <span class="qs6-status-chip ${exp.state === "ACTIVE_ENTRY" ? "good" : exp.state?.includes("BLOCK") || exp.state === "DAILY_LOCKED" ? "bad" : "warn"} qs6-mono">${esc(exp.gateCode || ea.signalStatus || "SCAN")}</span>
            </div>
            <div class="qs6-info-headline">${esc(headline)}</div>
            <p class="qs6-info-desc">${esc(detail)}</p>
            ${coolSec > 0 ? `<div class="qs6-info-callout qs6-mono">⏳ Cooldown aktif: ${Math.floor(coolSec / 60)}m ${coolSec % 60}s tersisa</div>` : ""}
            <div class="qs6-info-gates">
              ${gates
                .map(
                  (g) => `
                  <div class="qs6-info-gate-row">
                    <span class="qs6-info-gate-lbl">${esc(g.label)}</span>
                    <span class="qs6-status-chip ${gateTone(g.val)} qs6-mono">${esc(g.val)}</span>
                  </div>`,
                )
                .join("")}
            </div>
          </div>

          <div class="qs6-info-card">
            <div class="qs6-info-card-head">
              <h3>2. Kenapa Lot Entry Kecil / Fleksibel?</h3>
              <span class="qs6-status-chip good qs6-mono">CAP ${maxRiskPct.toFixed(0)}% / IDE</span>
            </div>
            <p class="qs6-info-desc">
              Lot di mode <strong>TURBO (${fmtNum(num(rt.lotTurbo, 0.08), 2)})</strong>, <strong>BOOST (${fmtNum(num(rt.lotBoost, 0.06), 2)})</strong>, dan <strong>NORMAL (${fmtNum(num(rt.lotNormal, 0.04), 2)})</strong> bersifat <strong>fleksibel</strong>. EA membatasi total risiko 1 sinyal maksimal <strong>${maxRiskPct.toFixed(0)}% dari Equity</strong>.
            </p>
            <div class="qs6-info-calc-box qs6-mono">
              <div class="qs6-info-calc-row">
                <span>Equity Live</span>
                <strong>${esc(fmtMoney(equity, ccy))}</strong>
              </div>
              <div class="qs6-info-calc-row">
                <span>Batas Risiko Maks (5% / Ide)</span>
                <strong>${esc(fmtMoney(maxRiskMoney, ccy))}</strong>
              </div>
              <div class="qs6-info-calc-row">
                <span>Target Lot Mode ${esc(paceMode)}</span>
                <strong>${fmtNum(baseLot, 2)} lot / layer</strong>
              </div>
              <div class="qs6-info-calc-row">
                <span>Estimasi Lot Entry (2 Layer, SL ~60p)</span>
                <strong style="color:${eaCapped ? "var(--qs6-warn)" : "var(--qs6-profit)"}">${fmtNum(eaEstLot, 2)} lot/layer ${eaCapped ? "(auto-scale)" : "(full)"}</strong>
              </div>
            </div>
            <p class="qs6-info-note">
              Semakin tinggi equity atau semakin ketat jarak SL, lot otomatis naik kembali mendekati target mode (${fmtNum(baseLot, 2)} lot).
            </p>
          </div>

          <div class="qs6-info-card qs6-info-card-wide">
            <div class="qs6-info-card-head">
              <h3>3. Aturan Eksekusi &amp; Proteksi</h3>
              <span class="qs6-status-chip good qs6-mono">XAUUSD LIVE</span>
            </div>
            <div class="qs6-info-rules-grid">
              <div class="qs6-info-rule">
                <strong>📡 100% Eksekusi Otomatis Terproteksi</strong>
                <p>Seluruh sinyal valid dieksekusi langsung ke MT5 dengan proteksi Risk Manager &amp; SL+.</p>
              </div>
              <div class="qs6-info-rule">
                <strong>🛡️ Eksekusi 2 Layer + Standar SL/TP EA</strong>
                <p>Entry dibuka 2 layer (<strong>TP1 1.25R</strong> &amp; <strong>TP2 1.80R</strong>) dengan batas SL struktural (<strong>30–62p</strong>), auto-BE+ Layer 2 saat TP1 tersentuh, serta <strong>Intrabar Fast BE+ &amp; Trailing</strong>.</p>
              </div>
              <div class="qs6-info-rule">
                <strong>🚦 Risk Guard &amp; News Shield USD</strong>
                <p>Menjaga batas risiko maksimal <strong>5% per ide</strong>, <strong>News Shield ±15m</strong> sebelum/sesudah berita High-Impact USD, serta target harian &amp; batas drawdown.</p>
              </div>
            </div>
          </div>
        </div>
      </section>
    `;
  }

  /* ---------------- Adaptive EA Learner Panel (Tab 3: Strategi & ML) ---------------- */
  function renderAdaptiveEaPanelHtml(ml) {
    const ad = ml?.adaptiveEa;
    if (!ad) {
      return `
        <section class="qs6-panel qs6-adaptive-panel">
          <div class="qs6-panel-head">
            <div class="qs6-panel-title">
              <h2>Adaptive EA Learner (Pengarah Strategi &amp; Jam Scan)</h2>
              <span class="qs6-tag">LOADING</span>
            </div>
          </div>
          <div class="qs6-empty-inline">Menyiapkan profil pembelajaran adaptif dari histori MT5...</div>
        </section>
      `;
    }

    const enabled = Boolean(ad.enabled);
    const pairTag = "XAUUSD";
    const fileLabel = "qs6_adaptive_profile.txt";
    const pbRules = Array.isArray(ad.playbookRules) ? ad.playbookRules : [];
    const regRules = Array.isArray(ad.activeRegimeRules) ? ad.activeRegimeRules : [];
    const sessRules = Array.isArray(ad.sessionRules) ? ad.sessionRules : [];
    const activeHours = Array.isArray(ad.activeHourRules) ? ad.activeHourRules : [];
    const insights = Array.isArray(ad.insights) ? ad.insights : [];
    const mlFb = ad.mlFeedback || null;
    const appliedHints = Array.isArray(mlFb?.appliedHints) ? mlFb.appliedHints : [];
    const rejectedHints = Array.isArray(mlFb?.rejectedHints) ? mlFb.rejectedHints : [];
    const srvOff = num(state.overview?.meta?.serverOffsetSec, 7200);

    return `
      <section class="qs6-panel qs6-adaptive-panel">
        <div class="qs6-panel-head">
          <div class="qs6-panel-title">
            <h2>Adaptive EA Learner v2 · ${esc(pairTag)} (Recency + ExpR + Regime)</h2>
            <span class="qs6-status-chip ${enabled ? "good" : "warn"} qs6-mono">${enabled ? "AKTIF · AUTO-GUIDE" : "NONAKTIF"}</span>
          </div>
          <div class="qs6-adaptive-actions">
            <span class="qs6-panel-sub qs6-mono">${esc(ad.totalSamples ?? 0)} trade · ${esc(ad.activeAdjustmentsCount ?? 0)} aturan aktif</span>
            <button type="button" class="qs6-btn" data-action="relearn-adaptive" title="Hitung ulang aturan adaptif dari histori MT5 terbaru">Pelajari Ulang</button>
            <button type="button" class="qs6-strat-toggle ${enabled ? "on" : "off"}" data-action="toggle-adaptive" data-enabled="${enabled ? "1" : "0"}" title="Aktifkan atau matikan pengarahan adaptif ke EA MT5">
              ${enabled ? "ON" : "OFF"}
            </button>
          </div>
        </div>

        <p class="qs6-info-desc">
          Mesin belajar <strong>v2</strong> khusus dari histori <strong>${esc(pairTag)}</strong> (<code>${esc(fileLabel)}</code>):
          memberi bobot lebih tinggi pada <strong>20 trade terbaru (Recency)</strong>, menilai strategi berdasarkan <strong>Expectancy (R-Multiple)</strong>, serta memetakan kecocokan <strong>Strategi &times; Regime (TREND vs RANGE)</strong>.
          <em>Min sampel: ${esc(ad.minSamples?.playbook ?? 8)}/strategi, ${esc(ad.minSamples?.regime ?? 6)}/regime, ${esc(ad.minSamples?.session ?? 10)}/sesi, ${esc(ad.minSamples?.hour ?? 5)}/jam.</em>
        </p>

        <div class="qs6-adaptive-grid">
          <div class="qs6-info-card">
            <div class="qs6-info-card-head">
              <h3>Bobot Strategi EA (Bonus / Penalti Skor)</h3>
              <span class="qs6-tag qs6-mono">-8 s/d +6 PTS</span>
            </div>
            <div class="qs6-adaptive-list">
              ${pbRules
                .filter((p) => p.trades > 0 || p.scoreAdj !== 0)
                .map((p) => {
                  const cls = p.scoreAdj > 0 ? "good" : p.scoreAdj < 0 ? "bad" : "warn";
                  const badge =
                    p.scoreAdj > 0
                      ? `+${p.scoreAdj} pts`
                      : p.scoreAdj < 0
                        ? `${p.scoreAdj} pts`
                        : p.status === "COLLECTING"
                          ? `${p.trades}/${ad.minSamples?.playbook ?? 8}`
                          : "0 pts";
                  return `
                    <div class="qs6-adaptive-row">
                      <div class="qs6-adaptive-row-main">
                        <strong>${esc(p.name)}</strong>
                        <span class="qs6-muted">${esc(p.reason)}</span>
                      </div>
                      <span class="qs6-status-chip ${cls} qs6-mono">${esc(badge)}</span>
                    </div>
                  `;
                })
                .join("") || `<div class="qs6-empty-inline">Belum ada trade Pure EA yang tercatat.</div>`}
            </div>
            ${
              regRules.length > 0
                ? `<div class="qs6-adaptive-hours">
                    <span class="qs6-adaptive-hours-lbl">Kombinasi Strategi &times; Regime Aktif (TREND vs RANGE):</span>
                    <div class="qs6-adaptive-hour-chips">
                      ${regRules
                        .map(
                          (r) =>
                            `<span class="qs6-status-chip ${r.scoreAdj > 0 ? "good" : "bad"} qs6-mono" title="${esc(r.reason)}">${esc(r.name)} &times; ${esc(r.regimeGroup)} (${r.scoreAdj > 0 ? "+" : ""}${r.scoreAdj} pts)</span>`,
                        )
                        .join("")}
                    </div>
                  </div>`
                : ""
            }
          </div>

          <div class="qs6-info-card">
            <div class="qs6-info-card-head">
              <h3>Penyesuaian Sesi &amp; Jam Rawan (WIB)</h3>
              <span class="qs6-tag qs6-mono">-5% s/d +15% GATE</span>
            </div>
            <div class="qs6-adaptive-list">
              ${sessRules
                .map((s) => {
                  const cls = s.thrAdj < 0 ? "good" : s.thrAdj > 0 ? "bad" : "warn";
                  const badge = s.thrAdj > 0 ? `+${s.thrAdj}% ketat` : s.thrAdj < 0 ? `${s.thrAdj}% cepat` : "Normal";
                  return `
                    <div class="qs6-adaptive-row">
                      <div class="qs6-adaptive-row-main">
                        <strong>${esc(s.name)}</strong>
                        <span class="qs6-muted">${esc(s.reason)}</span>
                      </div>
                      <span class="qs6-status-chip ${cls} qs6-mono">${esc(badge)}</span>
                    </div>
                  `;
                })
                .join("")}
            </div>
            ${
              activeHours.length > 0
                ? `<div class="qs6-adaptive-hours">
                    <span class="qs6-adaptive-hours-lbl">Penyesuaian Jam WIB Aktif:</span>
                    <div class="qs6-adaptive-hour-chips">
                      ${activeHours
                        .map(
                          (h) =>
                            `<span class="qs6-status-chip ${h.thrAdj > 0 ? "bad" : "good"} qs6-mono" title="${esc(h.reason)}">${esc(h.label)} (${h.thrAdj > 0 ? "+" : ""}${h.thrAdj}%)</span>`,
                        )
                        .join("")}
                    </div>
                  </div>`
                : `<div class="qs6-info-note">Belum ada jam WIB dengan minimal ${esc(ad.minSamples?.hour ?? 5)} trade yang menyimpang jauh.</div>`
            }
          </div>
        </div>

        ${
          mlFb
            ? `<div class="qs6-info-card">
                <div class="qs6-info-card-head">
                  <h3>Masukan dari ML Center Telegram (Teacher &rarr; Student)</h3>
                  <span class="qs6-status-chip ${appliedHints.length > 0 ? "good" : "warn"} qs6-mono">
                    ${mlFb.connected ? `TERHUBUNG · ${appliedHints.length} MASUKAN AKTIF` : "BELUM ADA DATA ML"}
                  </span>
                </div>
                <p class="qs6-info-desc">
                  Hanya pola sinyal Telegram yang <strong>terbukti menang (&ge; ${esc(ad.minSamples?.blindspotWr ?? 65)}% WR, min ${esc(ad.minSamples?.blindspot ?? 8)} sampel)</strong> atau sesi/jam Telegram yang <strong>net profit</strong> yang diteruskan sebagai dorongan halus ke EA.
                  ${mlFb.liveAdvisoryBonus?.active ? ` <strong>Advisory aktif: ${esc(mlFb.liveAdvisoryBonus.direction)} (+${esc(mlFb.liveAdvisoryBonus.bonusPts)} pts).</strong>` : ` <em>(${esc(mlFb.liveAdvisoryBonus?.reason || "Advisory arah menunggu 30 grup berlabel")})</em>`}
                </p>
                <div class="qs6-adaptive-list">
                  ${appliedHints
                    .map(
                      (h) => `
                      <div class="qs6-adaptive-row">
                        <div class="qs6-adaptive-row-main">
                          <strong>${esc(h.title)}</strong>
                          <span class="qs6-muted">${esc(h.detail)}</span>
                        </div>
                        <span class="qs6-status-chip good qs6-mono">${esc(h.action)}</span>
                      </div>`,
                    )
                    .join("")}
                  ${rejectedHints
                    .map(
                      (r) => `
                      <div class="qs6-adaptive-row">
                        <div class="qs6-adaptive-row-main">
                          <strong>${esc(r.title)}</strong>
                          <span class="qs6-muted">${esc(r.reason)}</span>
                        </div>
                        <span class="qs6-status-chip warn qs6-mono">DITAHAN GUARD</span>
                      </div>`,
                    )
                    .join("")}
                </div>
              </div>`
            : ""
        }

        ${
          insights.length > 0
            ? `<div class="qs6-adaptive-insights">
                <span class="qs6-adaptive-hours-lbl">Yang Sedang Dipelajari &amp; Diterapkan ke EA (${esc(formatUtcDateTime(ad.updatedAtUtc, state.tz, srvOff))}):</span>
                <div class="qs6-adaptive-insight-grid">
                  ${insights
                    .slice(0, 6)
                    .map(
                      (ins) => `
                        <div class="qs6-adaptive-insight-item">
                          <span class="qs6-status-chip ${ins.tone || "warn"} qs6-mono">${esc(ins.category)}</span>
                          <div>
                            <strong>${esc(ins.title)}</strong>
                            <p>${esc(ins.detail)}</p>
                          </div>
                        </div>
                      `,
                    )
                    .join("")}
                </div>
              </div>`
            : ""
        }
      </section>
    `;
  }

  /* ---------------- Full Render & Surgical Updates ---------------- */
  function renderFull() {
    if (!state.rootEl || !state.overview) return;
    destroyCharts();

    const ov = state.overview;
    const cRes = state.candlesData;
    if (!SUBTABS.some((t) => t.id === state.subtab)) state.subtab = "live";

    state.rootEl.innerHTML = `
      <div class="qs6-terminal" id="qs6-terminal-root">
        <div id="qs6-topbar-slot">${renderTopBarHtml(ov)}</div>
        <div id="qs6-guard-slot">${renderGuardBannerHtml(ov)}</div>
        <div id="qs6-perf-slot">${renderPerfHtml(ov)}</div>
        <div id="qs6-subnav-slot">${renderSubNavHtml(ov, null, state.journalData)}</div>

        <div class="qs6-tab-stage">
          <div class="qs6-tab-pane" data-pane="live" ${state.subtab === "live" ? "" : "hidden"}>
            <div class="qs6-cockpit-stack">
              <div id="qs6-open-pos-slot">${renderLiveOpenPositionsHtml(ov)}</div>
              <div id="qs6-market-slot" class="qs6-cockpit-main">${renderMarketSectionHtml(ov, cRes)}</div>
            </div>
          </div>

          <div class="qs6-tab-pane" data-pane="history" ${state.subtab === "history" ? "" : "hidden"}>
            <div class="qs6-stack-gap">
              <div id="qs6-journal-slot">${renderTradeJournalSectionHtml(state.journalData, ov)}</div>
            </div>
          </div>

          <div class="qs6-tab-pane" data-pane="settings" ${state.subtab === "settings" ? "" : "hidden"}>
            <div class="qs6-stack-gap">
              <div id="qs6-copier-cfg-slot">${renderCopierSettingsHtml(ov)}</div>
              <div id="qs6-strategy-slot">${renderStrategyPerfHtml(ov)}</div>
              <div id="qs6-system-slot">${renderSystemMonitorHtml(state.systemData)}</div>
            </div>
          </div>
        </div>
      </div>
    `;

    if (state.subtab === "live") {
      initMainCandlestickChart();
    }
    setupResizeObserver();
  }

  function applySurgicalTick(payload) {
    if (!state.mounted || !payload) return;
    const prevTrades = state.overview?.performance?.totalTrades ?? 0;
    const prevOpenCount = state.overview?.eaIntelligence?.openPositionsCount ?? 0;

    if (state.overview) {
      if (payload.meta) state.overview.meta = payload.meta;
      if (payload.market) state.overview.market = payload.market;
      if (payload.performance && state.period === "all") state.overview.performance = payload.performance;
      if (payload.dailyStats && state.period === "all") state.overview.dailyStats = payload.dailyStats;
      if (payload.risk) state.overview.risk = payload.risk;
      if (payload.eaIntelligence) state.overview.eaIntelligence = payload.eaIntelligence;
      if (payload.runtimeConfig) state.overview.runtimeConfig = payload.runtimeConfig;
    }

    const topSlot = document.getElementById("qs6-topbar-slot");
    if (topSlot && state.overview) topSlot.innerHTML = renderTopBarHtml(state.overview);
    const guardSlot = document.getElementById("qs6-guard-slot");
    if (guardSlot && state.overview) guardSlot.innerHTML = renderGuardBannerHtml(state.overview);
    const openSlot = document.getElementById("qs6-open-pos-slot");
    if (openSlot && state.overview) openSlot.innerHTML = renderLiveOpenPositionsHtml(state.overview);
    const editingCopierCfg = Boolean(document.activeElement?.closest?.(".qs6-copier-cfg-panel"));
    const cfgSlot = document.getElementById("qs6-copier-cfg-slot");
    if (cfgSlot && state.overview && !editingCopierCfg) cfgSlot.innerHTML = renderCopierSettingsHtml(state.overview);
    const stratSlot = document.getElementById("qs6-strategy-slot");
    if (stratSlot && state.overview) stratSlot.innerHTML = renderStrategyPerfHtml(state.overview);

    updateSubNavBadgesInPlace();

    const ov = state.overview;
    const ccy = ov?.meta?.account?.currency || "USD";
    const perf = ov?.performance || {};
    const mkt = ov?.market || {};
    const digits = num(mkt.digits, 2);

    const setTxt = (id, val) => {
      const el = document.getElementById(id);
      if (el) el.textContent = val;
    };
    setTxt("qs6-val-equity", fmtMoney(perf.equity, ccy));
    setTxt("qs6-val-balance", fmtMoney(perf.balance, ccy));
    setTxt("qs6-val-float", fmtMoney(perf.floatingPL, ccy, true));
    setTxt("qs6-val-open-sub", `${ov?.eaIntelligence?.openPositionsCount ?? 0} posisi aktif`);
    setTxt("qs6-val-todaypl", fmtMoney(perf.todayPL, ccy, true));
    setTxt("qs6-val-daily-sub", `${perf.todayEntries ?? 0} trade hari ini`);
    setTxt("qs6-val-netprofit", fmtMoney(perf.netProfit, ccy, true));
    setTxt("qs6-val-wl", `${perf.wins ?? 0}W / ${perf.losses ?? 0}L`);
    setTxt("qs6-val-winrate", `${fmtNum(perf.winRate, 1)}%`);
    setTxt("qs6-val-dd", `${fmtNum(perf.currentDrawdownPct, 2)}%`);
    setTxt("qs6-val-maxdd", `${fmtNum(perf.maxDrawdownPct, 2)}%`);
    setTxt("qs6-mkt-bidask", `${fmtNum(mkt.bid, digits)} / ${fmtNum(mkt.ask, digits)}`);
    setTxt("qs6-mkt-spread", `${mkt.spreadPoints ?? "-"} pts (${fmtNum(mkt.spreadPips, 1)}p)`);
    setTxt("qs6-mkt-session", mkt.session || "-");

    const newTrades = perf.totalTrades ?? prevTrades;
    const newOpenCount = ov?.eaIntelligence?.openPositionsCount ?? prevOpenCount;
    if (newOpenCount !== prevOpenCount) {
      reloadCandlesOnly(false).catch(() => {});
    }
    if (newTrades !== prevTrades) {
      reloadJournalOnly().catch(() => {});
    }

    if (state.candleSeries && state.candlesData?.candles?.length && mkt.bid) {
      const lastBar = state.candlesData.candles[state.candlesData.candles.length - 1];
      const bid = num(mkt.bid);
      const updated = {
        ...lastBar,
        high: Math.max(lastBar.high, bid),
        low: Math.min(lastBar.low, bid),
        close: bid,
      };
      state.candlesData.candles[state.candlesData.candles.length - 1] = updated;
      try {
        state.candleSeries.update(updated);
        state.areaSeries?.update({ time: updated.time, value: bid });
      } catch {}
    }
    updateBidAskPriceLines();
    updateBarCountdown();

    if (state.helpers?.updateSidebarBadge && ov) {
      state.helpers.updateSidebarBadge({ openSummary: { count: ov.eaIntelligence?.openPositionsCount || 0 } });
    }
  }

  function buildJournalQuery() {
    const f = state.journalFilter;
    const p = new URLSearchParams({
      page: String(f.page),
      pageSize: String(f.pageSize),
    });
    if (f.search) p.set("search", f.search);
    if (f.strategy) p.set("strategy", f.strategy);
    if (f.session) p.set("session", f.session);
    if (f.result) p.set("result", f.result);
    if (f.from) p.set("from", f.from);
    if (f.to) p.set("to", f.to);
    p.set("pair", state.pair || "xau");
    return p.toString();
  }

  async function loadAllData(fitChart = false) {
    const pq = `pair=${encodeURIComponent(state.pair || "xau")}`;
    const [ov, candlesRes, sysRes, journalRes] = await Promise.all([
      apiGet(`/api/v6/overview?${pq}&period=${encodeURIComponent(state.period)}&tz=${encodeURIComponent(state.tz)}`),
      apiGet(`/api/v6/candles?${pq}&tf=${encodeURIComponent(state.tf)}&limit=220`),
      apiGet("/api/v6/system"),
      apiGet(`/api/v6/journal?${buildJournalQuery()}`),
    ]);
    if (!state.mounted) return;
    state.overview = ov;
    state.candlesData = candlesRes;
    state.mlData = null;
    state.systemData = sysRes;
    state.journalData = journalRes;
    if (state.helpers?.updateSidebarBadge) {
      state.helpers.updateSidebarBadge({ openSummary: { count: ov.eaIntelligence?.openPositionsCount || 0 } });
    }
    renderFull();
    if (fitChart && state.mainChart && candlesRes?.candles?.length) {
      frameChartDefault();
    }
  }

  async function reloadCandlesOnly(fitChart = false) {
    const candlesRes = await apiGet(`/api/v6/candles?pair=${encodeURIComponent(state.pair || "xau")}&tf=${encodeURIComponent(state.tf)}&limit=220`);
    if (!state.mounted) return;
    const hadEmpty = Boolean(document.getElementById("qs6-chart-empty"));
    const nowEmpty = !candlesRes || !Array.isArray(candlesRes.candles) || candlesRes.candles.length === 0;
    state.candlesData = candlesRes;

    if (!state.mainChart || hadEmpty !== nowEmpty) {
      const mktSlot = document.getElementById("qs6-market-slot");
      if (mktSlot) {
        destroyMainChartOnly();
        mktSlot.innerHTML = renderMarketSectionHtml(state.overview, candlesRes);
        if (state.subtab === "live") {
          initMainCandlestickChart();
          setupResizeObserver();
          if (fitChart && state.mainChart && candlesRes?.candles?.length) {
            frameChartDefault();
          }
        }
      }
      return;
    }

    const sym = state.overview?.market?.symbol || "XAUUSD";
    document.querySelectorAll('#qs6-chart-panel [data-action="tf"]').forEach((b) => {
      b.classList.toggle("active", b.dataset.tf === state.tf);
    });
    const hudTitle = document.getElementById("qs6-hud-title");
    if (hudTitle) hudTitle.textContent = `${sym} · ${state.tf}`;
    const mktTag = document.getElementById("qs6-mkt-tag");
    if (mktTag && candlesRes?.dataStatus) {
      mktTag.className = `qs6-tag ${tagClass(candlesRes.dataStatus)}`;
      mktTag.textContent = candlesRes.dataStatus;
    }
    state.mainChart.applyOptions({
      watermark: { text: `${sym} · ${state.tf} · QUANT-STACK V6.0` },
    });
    applyCandlesToChart();
    if (fitChart) {
      frameChartDefault();
    }
  }

  async function reloadJournalOnly() {
    const jRes = await apiGet(`/api/v6/journal?${buildJournalQuery()}`);
    if (!state.mounted) return;
    state.journalData = jRes;
    const bodySlot = document.getElementById("qs6-journal-body-slot");
    if (bodySlot) bodySlot.innerHTML = renderJournalBodyHtml(jRes, state.overview);
    updateSubNavBadgesInPlace();
  }

  function exportJournalCsv() {
    const items = state.journalData?.items || [];
    const header = "close_utc,position_id,symbol,strategy,session,direction,lot,open_price,close_price,pips,sl_pips,tp_pips,ml_prob,r_multiple,net_pl,result,exit_reason,entry_reason,comment";
    const rows = items.map((t) =>
      [
        t.closeUtc,
        t.positionId,
        t.symbol,
        `"${String(t.strategy || "").replace(/"/g, '""')}"`,
        t.session,
        t.direction,
        t.lot,
        t.openPrice ?? "",
        t.closePrice ?? "",
        t.pips ?? "",
        t.slPips ?? "",
        t.tpPips ?? "",
        t.mlProb ?? "",
        t.rMultiple,
        t.netPL,
        t.result,
        `"${String(t.exitReasonLabel || t.exitReason || "").replace(/"/g, '""')}"`,
        `"${String(fmtReasonLabel(t.entryReason || "")).replace(/"/g, '""')}"`,
        `"${String(t.comment || "").replace(/"/g, '""')}"`,
      ].join(","),
    );
    const blob = new Blob([[header, ...rows].join("\n")], { type: "text/csv;charset=utf-8;" });
    const url = URL.createObjectURL(blob);
    const a = document.createElement("a");
    a.href = url;
    a.download = `quant-stack-v6-journal-p${state.journalFilter.page}.csv`;
    document.body.appendChild(a);
    a.click();
    a.remove();
    URL.revokeObjectURL(url);
  }

  /* ---------------- Event Delegation ---------------- */
  function handleRootClick(ev) {
    const btn = ev.target.closest("[data-action]");
    if (!btn || !state.mounted) return;
    const action = btn.dataset.action;

    if (action === "subtab") {
      switchSubtab(btn.dataset.subtab);
    } else if (action === "entry-group-mode") {
      const nextMode = btn.dataset.mode;
      if (nextMode && nextMode !== state.entryGroupMode) {
        state.entryGroupMode = nextMode;
        const dailyRail = document.getElementById("qs6-daily-rail-slot");
        if (dailyRail && state.overview) dailyRail.innerHTML = renderDailyEntryRailHtml(state.overview);
      }
    } else if (action === "entry-custom-apply") {
      const fInp = document.getElementById("qs6-entry-from");
      const tInp = document.getElementById("qs6-entry-to");
      state.entryCustomFrom = fInp?.value || "";
      state.entryCustomTo = tInp?.value || "";
      const dailyRail = document.getElementById("qs6-daily-rail-slot");
      if (dailyRail && state.overview) dailyRail.innerHTML = renderDailyEntryRailHtml(state.overview);
      if (state.entryCustomFrom || state.entryCustomTo) {
        state.journalFilter.from = state.entryCustomFrom;
        state.journalFilter.to = state.entryCustomTo;
        state.journalFilter.page = 1;
        reloadJournalOnly().catch(() => {});
      }
    } else if (action === "entry-custom-reset") {
      state.entryCustomFrom = "";
      state.entryCustomTo = "";
      const dailyRail = document.getElementById("qs6-daily-rail-slot");
      if (dailyRail && state.overview) dailyRail.innerHTML = renderDailyEntryRailHtml(state.overview);
    } else if (action === "jump-range") {
      const fromD = btn.dataset.from || "";
      const toD = btn.dataset.to || "";
      if (fromD && toD) {
        state.journalFilter.from = fromD;
        state.journalFilter.to = toD;
        state.journalFilter.page = 1;
        reloadJournalOnly().catch(() => {});
      }
    } else if (action === "period") {
      const next = btn.dataset.period;
      if (next && next !== state.period) {
        state.period = next;
        state.customDays = "";
        loadAllData(false).catch(() => {});
      }
    } else if (action === "apply-days") {
      const inp = document.getElementById("qs6-manual-days");
      const raw = parseInt(inp?.value || "", 10);
      if (Number.isFinite(raw) && raw >= 1) {
        const days = Math.min(3650, raw);
        state.customDays = String(days);
        state.period = `${days}d`;
        loadAllData(false).catch(() => {});
      }
    } else if (action === "journal-preset") {
      const daysAttr = btn.dataset.days;
      if (daysAttr === "all") {
        state.journalFilter.from = "";
        state.journalFilter.to = "";
        state.journalFilter.page = 1;
        state.period = "all";
        state.customDays = "";
        loadAllData(false).catch(() => {});
      } else {
        const days = Math.max(1, Math.min(3650, parseInt(daysAttr || "1", 10) || 1));
        const offsetMs = state.tz === "UTC" ? 0 : 7 * 3600 * 1000;
        const nowLocal = new Date(Date.now() + offsetMs);
        const toDate = nowLocal.toISOString().slice(0, 10);
        const fromLocal = new Date(nowLocal.getTime() - (days - 1) * 86400 * 1000);
        const fromDate = fromLocal.toISOString().slice(0, 10);
        state.journalFilter.from = fromDate;
        state.journalFilter.to = toDate;
        state.journalFilter.page = 1;
        state.period = days === 1 ? "today" : `${days}d`;
        state.customDays = days === 1 ? "" : String(days);
        loadAllData(false).catch(() => {});
      }
    } else if (action === "journal-apply-days") {
      const inp = document.getElementById("qs6-journal-manual-days");
      const raw = parseInt(inp?.value || "", 10);
      if (Number.isFinite(raw) && raw >= 1) {
        const days = Math.min(3650, raw);
        const offsetMs = state.tz === "UTC" ? 0 : 7 * 3600 * 1000;
        const nowLocal = new Date(Date.now() + offsetMs);
        const toDate = nowLocal.toISOString().slice(0, 10);
        const fromLocal = new Date(nowLocal.getTime() - (days - 1) * 86400 * 1000);
        const fromDate = fromLocal.toISOString().slice(0, 10);
        state.journalFilter.from = fromDate;
        state.journalFilter.to = toDate;
        state.journalFilter.page = 1;
        state.period = days === 1 ? "today" : `${days}d`;
        state.customDays = String(days);
        loadAllData(false).catch(() => {});
      }
    } else if (action === "jump-day") {
      const d = btn.dataset.date;
      if (d) {
        state.journalFilter.from = d;
        state.journalFilter.to = d;
        state.journalFilter.page = 1;
        switchSubtab("journal");
        const fromEl = state.rootEl?.querySelector('[data-filter="from"]');
        const toEl = state.rootEl?.querySelector('[data-filter="to"]');
        if (fromEl) fromEl.value = d;
        if (toEl) toEl.value = d;
        reloadJournalOnly().catch(() => {});
      }
    } else if (action === "tz") {
      const next = btn.dataset.tz;
      if (next && next !== state.tz) {
        state.tz = next;
        loadAllData(false).catch(() => {});
      }
    } else if (action === "tf") {
      const next = btn.dataset.tf;
      if (next && next !== state.tf) {
        state.tf = next;
        reloadCandlesOnly(true).catch(() => {});
      }
    } else if (action === "chart-style") {
      const next = btn.dataset.style;
      if (next && next !== state.chartStyle) {
        state.chartStyle = next;
        document.querySelectorAll('#qs6-chart-panel [data-action="chart-style"]').forEach((b) => {
          b.classList.toggle("active", b.dataset.style === state.chartStyle);
        });
        applyCandlesToChart();
      }
    } else if (action === "zoom-in" || action === "zoom-out") {
      if (state.mainChart) {
        const ts = state.mainChart.timeScale();
        const range = ts.getVisibleLogicalRange();
        if (range) {
          const span = Math.max(8, range.to - range.from);
          const nextSpan = action === "zoom-in" ? Math.max(12, span * 0.72) : Math.min(260, span * 1.35);
          ts.setVisibleLogicalRange({ from: range.to - nextSpan, to: range.to });
        }
      }
    } else if (action === "zoom-reset") {
      frameChartDefault();
    } else if (action === "zoom-fit") {
      state.mainChart?.timeScale().fitContent();
    } else if (action === "chart-fullscreen") {
      state.chartFullscreen = !state.chartFullscreen;
      const panel = document.getElementById("qs6-chart-panel");
      if (panel) panel.classList.toggle("is-fullscreen", state.chartFullscreen);
      btn.classList.toggle("active", state.chartFullscreen);
      btn.textContent = state.chartFullscreen ? "Exit" : "Full";
      requestAnimationFrame(() => {
        syncChartDimensions();
      });
    } else if (action === "overlay") {
      const key = btn.dataset.overlay;
      if (key && Object.prototype.hasOwnProperty.call(state.overlays, key)) {
        state.overlays[key] = !state.overlays[key];
        btn.classList.toggle("active", state.overlays[key]);
        applyCandlesToChart();
      }
    } else if (action === "refresh") {
      loadAllData(false).catch(() => {});
    } else if (action === "refresh-logs") {
      apiGet("/api/v6/system")
        .then((sysRes) => {
          if (!state.mounted) return;
          state.systemData = sysRes;
          const sysSlot = document.getElementById("qs6-system-slot");
          if (sysSlot) sysSlot.innerHTML = renderSystemMonitorHtml(sysRes);
        })
        .catch(() => {});
    } else if (action === "notif") {
      state.helpers?.openNotifDialog?.();
    } else if (action === "expand-trade") {
      const id = btn.dataset.tradeId;
      state.expandedTradeId = state.expandedTradeId === id ? null : id;
      const bodySlot = document.getElementById("qs6-journal-body-slot");
      if (bodySlot) bodySlot.innerHTML = renderJournalBodyHtml(state.journalData, state.overview);
    } else if (action === "journal-prev") {
      if (state.journalFilter.page > 1) {
        state.journalFilter.page -= 1;
        reloadJournalOnly().catch(() => {});
      }
    } else if (action === "journal-next") {
      const maxP = num(state.journalData?.totalPages, 1);
      if (state.journalFilter.page < maxP) {
        state.journalFilter.page += 1;
        reloadJournalOnly().catch(() => {});
      }
    } else if (action === "export-csv") {
      exportJournalCsv();
    } else if (action === "toggle-bot-power") {
      if (btn.disabled) return;
      const nextPaused = btn.dataset.paused !== "1";
      btn.disabled = true;
      btn.textContent = nextPaused ? "Mematikan..." : "Menghidupkan...";
      apiPost(`/api/v6/runtime-config?pair=${encodeURIComponent(state.pair || "xau")}`, {
        pair: state.pair || "xau",
        pauseEa: nextPaused,
        syncCopier: true,
      })
        .then((res) => {
          if (!state.mounted || !res?.runtimeConfig) return;
          if (state.overview) state.overview.runtimeConfig = res.runtimeConfig;
          const topSlot = document.getElementById("qs6-topbar-slot");
          if (topSlot && state.overview) topSlot.innerHTML = renderTopBarHtml(state.overview);
          const guardSlot = document.getElementById("qs6-guard-slot");
          if (guardSlot && state.overview) guardSlot.innerHTML = renderGuardBannerHtml(state.overview);
          if (state.helpers?.toast) {
            state.helpers.toast(
              res.runtimeConfig.pauseEa
                ? "Bot dimatikan (PAUSED) — tidak ada entry baru"
                : "Bot dihidupkan (AKTIF)",
              res.runtimeConfig.pauseEa ? "warn" : "ok",
            );
          }
        })
        .catch((err) => {
          btn.disabled = false;
          const topSlot = document.getElementById("qs6-topbar-slot");
          if (topSlot && state.overview) topSlot.innerHTML = renderTopBarHtml(state.overview);
          if (state.helpers?.toast) state.helpers.toast(err?.message || "Gagal mengubah status bot", "err");
        });
    } else if (action === "toggle-system") {
      if (btn.disabled) return;
      const sysKey = btn.dataset.system;
      const nextEnabled = btn.dataset.enabled !== "1";
      const payload = { pair: state.pair || "xau" };
      if (sysKey === "tg_copier") payload.tgCopierEnabled = nextEnabled;
      else if (sysKey === "pure_ea") payload.pureEaEnabled = nextEnabled;
      btn.disabled = true;
      apiPost(`/api/v6/runtime-config?pair=${encodeURIComponent(state.pair || "xau")}`, payload)
        .then((res) => {
          if (!state.mounted || !res?.runtimeConfig) return;
          if (state.overview) state.overview.runtimeConfig = res.runtimeConfig;
          const topSlot = document.getElementById("qs6-topbar-slot");
          if (topSlot && state.overview) topSlot.innerHTML = renderTopBarHtml(state.overview);
          const cfgSlot = document.getElementById("qs6-copier-cfg-slot");
          if (cfgSlot && state.overview) cfgSlot.innerHTML = renderCopierSettingsHtml(state.overview);
          const stratSlot = document.getElementById("qs6-strategy-slot");
          if (stratSlot && state.overview) stratSlot.innerHTML = renderStrategyPerfHtml(state.overview);
          if (state.helpers?.toast) {
            const lbl = sysKey === "pure_ea" ? "Pure EA (XAUUSD)" : "TG Copier";
            state.helpers.toast(`${lbl} ${nextEnabled ? "DIAKTIFKAN" : "DIMATIKAN"}`, nextEnabled ? "ok" : "warn");
          }
        })
        .catch((err) => {
          btn.disabled = false;
          if (state.helpers?.toast) state.helpers.toast(err?.message || "Gagal mengubah status sistem", "err");
        });
    } else if (action === "toggle-strategy") {
      if (btn.disabled) return;
      const code = btn.dataset.code;
      const nextEnabled = btn.dataset.enabled !== "1";
      if (!code) return;
      btn.disabled = true;
      apiPost(`/api/v6/runtime-config?pair=${encodeURIComponent(state.pair || "xau")}`, {
        pair: state.pair || "xau",
        strategies: { [code]: nextEnabled },
      })
        .then((res) => {
          if (!state.mounted || !res?.runtimeConfig) return;
          if (state.overview) {
            state.overview.runtimeConfig = res.runtimeConfig;
            if (Array.isArray(state.overview.strategyPerformance?.rows)) {
              for (const row of state.overview.strategyPerformance.rows) {
                if (row.code === code) {
                  row.enabled = nextEnabled;
                  row.status = nextEnabled ? "ACTIVE" : "OFF";
                }
              }
            }
          }
          const topSlot = document.getElementById("qs6-topbar-slot");
          if (topSlot && state.overview) topSlot.innerHTML = renderTopBarHtml(state.overview);
          const cfgSlot = document.getElementById("qs6-copier-cfg-slot");
          if (cfgSlot && state.overview) cfgSlot.innerHTML = renderCopierSettingsHtml(state.overview);
          const stratSlot = document.getElementById("qs6-strategy-slot");
          if (stratSlot && state.overview) stratSlot.innerHTML = renderStrategyPerfHtml(state.overview);
          if (state.helpers?.toast) {
            state.helpers.toast(`Strategi ${code} ${nextEnabled ? "ON" : "OFF"}`, nextEnabled ? "ok" : "warn");
          }
        })
        .catch((err) => {
          btn.disabled = false;
          if (state.helpers?.toast) state.helpers.toast(err?.message || "Gagal toggle strategi", "err");
        });
    } else if (action === "save-copier-cfg") {
      const panel = btn.closest(".qs6-copier-cfg-panel");
      if (!panel || btn.disabled) return;
      const getVal = (field) => panel.querySelector(`[data-cfg-field="${field}"]`);
      const lotFixed = Number(getVal("lotFixed")?.value);
      const lotPureEa = Number(getVal("lotPureEa")?.value);
      const payload = {
        pair: "xau",
        modeProfile: "DUAL",
        weekendOnly: false,
        lotFixed,
        lotTurbo: lotFixed,
        lotBoost: lotFixed,
        lotNormal: lotFixed,
        lotPureEa: Number.isFinite(lotPureEa) && lotPureEa > 0 ? lotPureEa : undefined,
      };
      const origLabel = btn.textContent;
      btn.disabled = true;
      btn.textContent = "Menyimpan...";
      apiPost(`/api/v6/runtime-config?pair=${encodeURIComponent(state.pair || "xau")}`, payload)
        .then((res) => {
          if (!state.mounted || !res?.runtimeConfig) return;
          if (state.overview) state.overview.runtimeConfig = res.runtimeConfig;
          btn.textContent = "Tersimpan ✓";
          updateSubNavBadgesInPlace();
          setTimeout(() => {
            if (!state.mounted) return;
            const cfgSlot = document.getElementById("qs6-copier-cfg-slot");
            if (cfgSlot && state.overview) cfgSlot.innerHTML = renderCopierSettingsHtml(state.overview);
          }, 700);
        })
        .catch((err) => {
          btn.disabled = false;
          btn.textContent = origLabel;
          if (state.helpers?.toast) state.helpers.toast(err?.message || "Gagal menyimpan pengaturan", "err");
        });
    }
  }

  function handleRootInput(ev) {
    const el = ev.target;
    if (!el || !el.dataset.filter || !state.mounted) return;
    if (el.dataset.filter === "search") {
      state.journalFilter.search = el.value;
      state.journalFilter.page = 1;
      clearTimeout(state.searchDebounce);
      state.searchDebounce = setTimeout(() => {
        reloadJournalOnly().catch(() => {});
      }, 250);
    }
  }

  function handleRootChange(ev) {
    const el = ev.target;
    if (!el || !el.dataset.filter || !state.mounted) return;
    const key = el.dataset.filter;
    if (key !== "search" && Object.prototype.hasOwnProperty.call(state.journalFilter, key)) {
      state.journalFilter[key] = el.value;
      state.journalFilter.page = 1;
      reloadJournalOnly().catch(() => {});
    }
  }

  function startLiveStreams() {
    stopLiveStreams();
    const pq = `pair=${encodeURIComponent(state.pair || "xau")}`;
    if (typeof EventSource !== "undefined") {
      const es = new EventSource(`/api/v6/stream?${pq}`);
      es.addEventListener("ready", (ev) => {
        try {
          applySurgicalTick(JSON.parse(ev.data));
        } catch {}
      });
      es.addEventListener("tick", (ev) => {
        try {
          applySurgicalTick(JSON.parse(ev.data));
        } catch {}
      });
      state.es = es;
    }

    state.candleTimer = setInterval(() => {
      if (!state.mounted) return;
      apiGet(`/api/v6/candles?pair=${encodeURIComponent(state.pair || "xau")}&tf=${encodeURIComponent(state.tf)}&limit=220`)
        .then((res) => {
          if (!state.mounted) return;
          state.candlesData = res;
          if (state.mainChart) {
            applyCandlesToChart();
          }
        })
        .catch(() => {});
    }, 15000);

    state.auxTimer = setInterval(() => {
      if (!state.mounted) return;
      apiGet("/api/v6/system")
        .then((sysRes) => {
          if (!state.mounted) return;
          state.systemData = sysRes;
          const sysSlot = document.getElementById("qs6-system-slot");
          if (sysSlot) sysSlot.innerHTML = renderSystemMonitorHtml(sysRes);
          updateSubNavBadgesInPlace();
        })
        .catch(() => {});
    }, 15000);

    state.clockTimer = setInterval(() => {
      const el = document.getElementById("qs6-live-clock");
      if (el) {
        el.textContent = formatUtcTime(null, state.tz, state.overview?.meta?.serverOffsetSec);
      }
      updateBarCountdown();
    }, 1000);
  }

  function stopLiveStreams() {
    if (state.es) {
      try {
        state.es.close();
      } catch {}
      state.es = null;
    }
    if (state.candleTimer) {
      clearInterval(state.candleTimer);
      state.candleTimer = null;
    }
    if (state.auxTimer) {
      clearInterval(state.auxTimer);
      state.auxTimer = null;
    }
    if (state.clockTimer) {
      clearInterval(state.clockTimer);
      state.clockTimer = null;
    }
    if (state.searchDebounce) {
      clearTimeout(state.searchDebounce);
      state.searchDebounce = null;
    }
  }

  function handleRootKeydown(ev) {
    if (ev.key !== "Enter" || !state.mounted) return;
    if (ev.target?.id === "qs6-manual-days") {
      ev.preventDefault();
      state.rootEl?.querySelector('[data-action="apply-days"]')?.click();
    } else if (ev.target?.id === "qs6-journal-manual-days") {
      ev.preventDefault();
      state.rootEl?.querySelector('[data-action="journal-apply-days"]')?.click();
    }
  }

  async function mount(containerEl, helpers = {}) {
    if (!containerEl) return;
    if (
      state.mounted &&
      state.rootEl === containerEl &&
      document.getElementById("qs6-terminal-root")
    ) {
      state.helpers = helpers;
      await loadAllData(false);
      return;
    }
    unmount();
    state.mounted = true;
    state.rootEl = containerEl;
    state.helpers = helpers;
    document.body.classList.add("qs6-active-tab");
    containerEl.addEventListener("click", handleRootClick);
    containerEl.addEventListener("input", handleRootInput);
    containerEl.addEventListener("change", handleRootChange);
    containerEl.addEventListener("keydown", handleRootKeydown);
    await loadAllData(true);
    startLiveStreams();
  }

  function unmount() {
    if (!state.mounted && !state.rootEl) return;
    state.mounted = false;
    state.chartFullscreen = false;
    stopLiveStreams();
    destroyCharts();
    if (state.rootEl) {
      state.rootEl.removeEventListener("click", handleRootClick);
      state.rootEl.removeEventListener("input", handleRootInput);
      state.rootEl.removeEventListener("change", handleRootChange);
      state.rootEl.removeEventListener("keydown", handleRootKeydown);
      state.rootEl = null;
    }
    document.body.classList.remove("qs6-active-tab");
  }

  function isMounted() {
    return state.mounted;
  }

  window.QuantV6Dashboard = {
    mount,
    unmount,
    isMounted,
  };
})();
