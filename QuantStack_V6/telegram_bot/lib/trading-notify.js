"use strict";

const crypto = require("node:crypto");
const fs = require("node:fs/promises");
const path = require("node:path");
const { parseClosedHistoryCsv } = require("./trading");

let webpush = null;
try {
  webpush = require("web-push");
} catch {
  webpush = null;
}

const LIVE_TELEMETRY_FILE = "MP_SFN_LiveTelemetry.json";
const CLOSED_HISTORY_FILE = "MP_SFN_ClosedHistory.csv";
const MAX_HISTORY_ITEMS = 80;

function stripSymbolSuffix(symbol) {
  return String(symbol || "").replace(/\.[A-Za-z0-9]+$/, "");
}

function round2(n) {
  return Math.round((Number(n) || 0) * 100) / 100;
}

function formatWibClock(utcMs = Date.now()) {
  const d = new Date(utcMs + 7 * 3600 * 1000);
  const hh = String(d.getUTCHours()).padStart(2, "0");
  const mm = String(d.getUTCMinutes()).padStart(2, "0");
  const ss = String(d.getUTCSeconds()).padStart(2, "0");
  return `${hh}:${mm}:${ss}`;
}

function formatWibDateTime(utcMs = Date.now()) {
  const d = new Date(utcMs + 7 * 3600 * 1000);
  const yr = d.getUTCFullYear();
  const mo = String(d.getUTCMonth() + 1).padStart(2, "0");
  const dy = String(d.getUTCDate()).padStart(2, "0");
  const hh = String(d.getUTCHours()).padStart(2, "0");
  const mm = String(d.getUTCMinutes()).padStart(2, "0");
  const ss = String(d.getUTCSeconds()).padStart(2, "0");
  return `${yr}-${mo}-${dy} ${hh}:${mm}:${ss}`;
}

function formatPrice(val, symbol) {
  const n = Number(val);
  if (!Number.isFinite(n) || n === 0) return "-";
  const u = stripSymbolSuffix(symbol).toUpperCase();
  if (u.includes("XAU") || u.includes("BTC") || u.includes("ETH")) {
    return n.toFixed(2);
  }
  if (u.includes("JPY") || u.includes("XAG")) {
    return n.toFixed(3);
  }
  return n.toFixed(5);
}

function formatPl(val, currency = "USC") {
  const n = round2(val);
  const sign = n >= 0 ? "+" : "";
  return `${sign}${n.toFixed(2)} ${currency}`;
}

function formatPips(val) {
  const n = Math.round((Number(val) || 0) * 10) / 10;
  const sign = n >= 0 ? "+" : "";
  return `${sign}${n.toFixed(1)}p`;
}

async function writeJsonAtomic(filePath, obj) {
  const tmp = `${filePath}.tmp-${process.pid}-${Date.now()}`;
  await fs.writeFile(tmp, JSON.stringify(obj, null, 2), { mode: 0o600 });
  await fs.rename(tmp, filePath);
}

class TradingNotifier {
  constructor({
    mt5FilesDir,
    dataDir,
    pollIntervalMs = 2000,
    subject = "mailto:admin@vps-hub.local",
  }) {
    this.mt5FilesDir = mt5FilesDir;
    this.dataDir = dataDir;
    this.pollIntervalMs = pollIntervalMs;
    this.subject = subject;

    this.keysPath = path.join(dataDir, "trading-push-keys.json");
    this.subsPath = path.join(dataDir, "trading-push-subs.json");
    this.statePath = path.join(dataDir, "trading-notifications.json");

    this.vapidKeys = null;
    this.subscriptions = [];
    this.items = [];
    this.prefs = { includeManual: false };

    this.sseClients = new Set();
    this.seenOpenTickets = new Set();
    this.seenClosedIds = new Set();
    this.primedOpen = false;
    this.primedClosed = false;
    this.lastTelSig = "";
    this.lastHistSig = "";
    this.currency = "USC";
    this.isCent = true;

    this.pollTimer = null;
    this.heartbeatTimer = null;
    this.polling = false;
    this.persistQueue = Promise.resolve();
  }

  async init() {
    await fs.mkdir(this.dataDir, { recursive: true, mode: 0o700 });
    await this._loadOrCreateVapidKeys();
    await this._loadSubscriptions();
    await this._loadState();
  }

  start() {
    if (this.pollTimer) return;
    this.pollOnce().catch(() => {});
    this.pollTimer = setInterval(() => {
      this.pollOnce().catch(() => {});
    }, this.pollIntervalMs);
    this.pollTimer.unref?.();

    this.heartbeatTimer = setInterval(() => {
      for (const res of this.sseClients) {
        try {
          res.write(": ping\n\n");
        } catch {
          this.sseClients.delete(res);
        }
      }
    }, 25000);
    this.heartbeatTimer.unref?.();
  }

  async stop() {
    if (this.pollTimer) {
      clearInterval(this.pollTimer);
      this.pollTimer = null;
    }
    if (this.heartbeatTimer) {
      clearInterval(this.heartbeatTimer);
      this.heartbeatTimer = null;
    }
    for (const res of this.sseClients) {
      try {
        res.end();
      } catch {}
    }
    this.sseClients.clear();
    await this.persistQueue.catch(() => {});
  }

  async _loadOrCreateVapidKeys() {
    if (!webpush) return;
    try {
      const raw = await fs.readFile(this.keysPath, "utf8");
      const parsed = JSON.parse(raw);
      if (parsed?.publicKey && parsed?.privateKey) {
        this.vapidKeys = parsed;
      }
    } catch {}
    if (!this.vapidKeys) {
      const gen = webpush.generateVAPIDKeys();
      this.vapidKeys = {
        publicKey: gen.publicKey,
        privateKey: gen.privateKey,
        subject: this.subject,
        createdAt: new Date().toISOString(),
      };
      await writeJsonAtomic(this.keysPath, this.vapidKeys);
    }
    webpush.setVapidDetails(
      this.vapidKeys.subject || this.subject,
      this.vapidKeys.publicKey,
      this.vapidKeys.privateKey,
    );
  }

  async _loadSubscriptions() {
    try {
      const raw = await fs.readFile(this.subsPath, "utf8");
      const parsed = JSON.parse(raw);
      if (Array.isArray(parsed)) {
        this.subscriptions = parsed.filter(
          (s) => s && typeof s.endpoint === "string" && s.keys?.p256dh && s.keys?.auth,
        );
      }
    } catch {}
  }

  async _loadState() {
    try {
      const raw = await fs.readFile(this.statePath, "utf8");
      const parsed = JSON.parse(raw);
      if (Array.isArray(parsed?.items)) {
        this.items = parsed.items.slice(0, MAX_HISTORY_ITEMS);
      }
      if (parsed?.prefs && typeof parsed.prefs === "object") {
        this.prefs.includeManual = Boolean(parsed.prefs.includeManual);
      }
    } catch {}
  }

  _queuePersist(fn) {
    this.persistQueue = this.persistQueue
      .then(fn)
      .catch((err) => console.error("[TradingNotifier] Persist error:", err.message));
    return this.persistQueue;
  }

  getSummary() {
    return {
      pushAvailable: Boolean(webpush && this.vapidKeys?.publicKey),
      vapidPublicKey: this.vapidKeys?.publicKey || "",
      pushSubscribedCount: this.subscriptions.length,
      prefs: { ...this.prefs },
      items: this.items,
    };
  }

  async addSubscription(sub, userAgent = "") {
    if (
      !sub ||
      typeof sub.endpoint !== "string" ||
      !/^https:\/\//i.test(sub.endpoint) ||
      !sub.keys?.p256dh ||
      !sub.keys?.auth
    ) {
      throw new Error("Format PushSubscription tidak valid.");
    }
    const clean = {
      endpoint: sub.endpoint.trim(),
      keys: {
        p256dh: String(sub.keys.p256dh).trim(),
        auth: String(sub.keys.auth).trim(),
      },
      userAgent: String(userAgent || "").slice(0, 180),
      addedAt: new Date().toISOString(),
    };
    const idx = this.subscriptions.findIndex((s) => s.endpoint === clean.endpoint);
    if (idx >= 0) {
      this.subscriptions[idx] = clean;
    } else {
      this.subscriptions.push(clean);
      if (this.subscriptions.length > 25) {
        this.subscriptions = this.subscriptions.slice(-25);
      }
    }
    await this._queuePersist(() => writeJsonAtomic(this.subsPath, this.subscriptions));
    return { pushSubscribedCount: this.subscriptions.length };
  }

  async removeSubscription(endpoint) {
    const ep = String(endpoint || "").trim();
    if (!ep) return { pushSubscribedCount: this.subscriptions.length };
    this.subscriptions = this.subscriptions.filter((s) => s.endpoint !== ep);
    await this._queuePersist(() => writeJsonAtomic(this.subsPath, this.subscriptions));
    return { pushSubscribedCount: this.subscriptions.length };
  }

  async updatePrefs({ includeManual } = {}) {
    if (typeof includeManual === "boolean") {
      this.prefs.includeManual = includeManual;
    }
    await this._queuePersist(() =>
      writeJsonAtomic(this.statePath, { prefs: this.prefs, items: this.items }),
    );
    return { prefs: { ...this.prefs } };
  }

  async clearHistory() {
    this.items = [];
    await this._queuePersist(() =>
      writeJsonAtomic(this.statePath, { prefs: this.prefs, items: this.items }),
    );
    return { ok: true };
  }

  attachSseClient(req, res) {
    res.setHeader("Content-Type", "text/event-stream; charset=utf-8");
    res.setHeader("Cache-Control", "no-cache, no-transform");
    res.setHeader("Connection", "keep-alive");
    res.setHeader("X-Accel-Buffering", "no");
    res.flushHeaders?.();
    res.write(
      `event: ready\ndata: ${JSON.stringify({
        pushAvailable: Boolean(webpush && this.vapidKeys?.publicKey),
        pushSubscribedCount: this.subscriptions.length,
        count: this.items.length,
      })}\n\n`,
    );
    this.sseClients.add(res);
    req.on("close", () => {
      this.sseClients.delete(res);
    });
  }

  async sendTest() {
    const now = Date.now();
    const alert = {
      id: `test-${now}-${crypto.randomBytes(3).toString("hex")}`,
      kind: "tp",
      badge: "TES NOTIF",
      symbol: "XAUUSD",
      direction: "SELL",
      title: "Tes Notifikasi Trading VPS Hub",
      body: `Push & Alert Suara aktif! Bot akan memberi kabar otomatis setiap Entry & TP/SL (${formatWibClock(now)} WIB).`,
      wibTime: formatWibDateTime(now),
      timestamp: now,
      isEa: true,
      isTest: true,
    };
    const pushStats = await this.emitAlert(alert);
    return { alert, ...pushStats };
  }

  async emitAlert(alert) {
    this.items.unshift(alert);
    if (this.items.length > MAX_HISTORY_ITEMS) {
      this.items.length = MAX_HISTORY_ITEMS;
    }
    this._queuePersist(() =>
      writeJsonAtomic(this.statePath, { prefs: this.prefs, items: this.items }),
    );

    const sseLine = `event: trade\nid: ${alert.id}\ndata: ${JSON.stringify(alert)}\n\n`;
    for (const res of this.sseClients) {
      try {
        res.write(sseLine);
      } catch {
        this.sseClients.delete(res);
      }
    }

    let pushSent = 0;
    let pushFailed = 0;
    if (webpush && this.vapidKeys && this.subscriptions.length > 0) {
      const payload = JSON.stringify({
        id: alert.id,
        kind: alert.kind,
        badge: alert.badge,
        title: alert.title,
        body: alert.body,
        symbol: alert.symbol,
        tag: `trade-${alert.kind}-${alert.symbol || "ea"}-${Math.floor(alert.timestamp / 3000)}`,
        url: "/#trading",
        timestamp: alert.timestamp,
      });

      const deadEndpoints = new Set();
      await Promise.allSettled(
        this.subscriptions.map(async (sub) => {
          try {
            await webpush.sendNotification(sub, payload, {
              TTL: 300,
              urgency: "high",
            });
            pushSent++;
          } catch (err) {
            pushFailed++;
            const code = Number(err?.statusCode || 0);
            if (code === 404 || code === 410) {
              deadEndpoints.add(sub.endpoint);
            }
          }
        }),
      );

      if (deadEndpoints.size > 0) {
        this.subscriptions = this.subscriptions.filter(
          (s) => !deadEndpoints.has(s.endpoint),
        );
        this._queuePersist(() => writeJsonAtomic(this.subsPath, this.subscriptions));
      }
    }

    return {
      sseClients: this.sseClients.size,
      pushSent,
      pushFailed,
    };
  }

  async pollOnce() {
    if (this.polling) return;
    this.polling = true;
    try {
      await this._pollOpenEntries();
      await this._pollClosedTrades();
    } finally {
      this.polling = false;
    }
  }

  async _pollOpenEntries() {
    const telPath = path.join(this.mt5FilesDir, LIVE_TELEMETRY_FILE);
    const st = await fs.stat(telPath).catch(() => null);
    if (!st) return;
    const sig = `${st.mtimeMs}:${st.size}`;
    if (sig === this.lastTelSig) return;

    let data = null;
    try {
      const raw = await fs.readFile(telPath, "utf8");
      data = JSON.parse(raw);
    } catch {
      return;
    }
    this.lastTelSig = sig;

    if (data?.account?.currency) {
      this.currency = String(data.account.currency);
      this.isCent = Boolean(data.account.isCent);
    }

    const openList = Array.isArray(data?.openPositions) ? data.openPositions : [];
    if (!this.primedOpen) {
      for (const pos of openList) {
        if (pos?.ticket) this.seenOpenTickets.add(String(pos.ticket));
      }
      this.primedOpen = true;
      return;
    }

    const newPositions = [];
    for (const pos of openList) {
      const tk = String(pos?.ticket || "");
      if (!tk || this.seenOpenTickets.has(tk)) continue;
      this.seenOpenTickets.add(tk);
      const isEa = Boolean(pos.isEa);
      if (!isEa && !this.prefs.includeManual) continue;
      newPositions.push(pos);
    }

    if (newPositions.length === 0) return;

    // Group simultaneous layers (e.g. L1 + L2) on same symbol & direction into 1 clean notification
    const groups = new Map();
    for (const pos of newPositions) {
      const key = `${pos.symbol}|${pos.type}|${pos.isEa ? 1 : 0}`;
      if (!groups.has(key)) groups.set(key, []);
      groups.get(key).push(pos);
    }

    const now = Date.now();
    for (const list of groups.values()) {
      const first = list[0];
      const sym = stripSymbolSuffix(first.symbol);
      const dir = String(first.type || "BUY").toUpperCase();
      const layers = list.length;
      const totalVol = round2(list.reduce((s, p) => s + (Number(p.volume) || 0), 0));
      const openNum = Number(first.openPrice) || 0;
      const slNum = Number(first.sl) || 0;
      const pipMult = /XAU|GOLD/i.test(String(first.symbol || "")) ? 10 : /JPY/i.test(String(first.symbol || "")) ? 100 : 10000;
      const openP = formatPrice(first.openPrice, first.symbol);
      const slP = formatPrice(first.sl, first.symbol);
      const tps = [...new Set(list.map((p) => Number(p.tp)).filter((v) => v > 0))]
        .sort((a, b) => (dir === "BUY" ? a - b : b - a))
        .map((v) => {
          const pxStr = formatPrice(v, first.symbol);
          if (openNum > 0) {
            const pDiff = (dir === "BUY" ? v - openNum : openNum - v) * pipMult;
            return `${pxStr} (${pDiff >= 0 ? "+" : ""}${pDiff.toFixed(1)}p)`;
          }
          return pxStr;
        });
      const tpLabel = tps.length > 0 ? tps.join(" / ") : "-";
      const method =
        first.entryTrigger && first.entryTrigger !== "MANUAL"
          ? first.entryTrigger
          : first.method && first.method !== "MANUAL"
            ? first.method
            : first.isEa
              ? "EA"
              : "MANUAL";
      const scoreTag =
        Number(first.mlProb) > 0
          ? ` · ML ${(Number(first.mlProb) * 100).toFixed(1)}%`
          : Number(first.score) > 0
            ? ` S${first.score}`
            : "";
      const slDist = Number(first.slLockPips);
      const slCalcPips =
        Number.isFinite(slDist) && slDist !== 0
          ? slDist
          : openNum > 0 && slNum > 0
            ? (dir === "BUY" ? slNum - openNum : openNum - slNum) * pipMult
            : null;
      const slPipsTag =
        slCalcPips !== null && Number.isFinite(slCalcPips)
          ? ` (${slCalcPips >= 0 ? "+" : ""}${slCalcPips.toFixed(1)}p)`
          : "";
      const prefix = first.isEa ? "ENTRY" : "MANUAL ENTRY";
      const reasonSnippet = first.entryReason ? ` · ${String(first.entryReason).split("|")[0].trim()}` : "";

      const alert = {
        id: `entry-${first.ticket}-${now}`,
        kind: "entry",
        badge: first.isEa ? `ENTRY ${dir}` : `MANUAL ${dir}`,
        symbol: sym,
        direction: dir,
        layers,
        volume: totalVol,
        openPrice: openP,
        sl: slP,
        tp: tpLabel,
        method,
        entryReason: first.entryReason || "",
        score: Number(first.score) || 0,
        isEa: Boolean(first.isEa),
        title: `${prefix} ${dir} ${sym} (${layers}L · ${totalVol.toFixed(2)} lot)`,
        body: `Harga ${openP} | SL ${slP}${slPipsTag} | TP ${tpLabel} | ${method}${scoreTag}${reasonSnippet} · ${formatWibClock(now)} WIB`,
        wibTime: formatWibDateTime(now),
        timestamp: now,
      };
      await this.emitAlert(alert);
    }
  }

  async _pollClosedTrades() {
    const histPath = path.join(this.mt5FilesDir, CLOSED_HISTORY_FILE);
    const st = await fs.stat(histPath).catch(() => null);
    if (!st) return;
    const sig = `${st.mtimeMs}:${st.size}`;
    if (sig === this.lastHistSig) return;

    let raw = "";
    try {
      raw = await fs.readFile(histPath, "utf8");
    } catch {
      return;
    }
    this.lastHistSig = sig;

    const trades = parseClosedHistoryCsv(raw);
    if (!this.primedClosed) {
      for (const t of trades) {
        if (t?.id) this.seenClosedIds.add(t.id);
      }
      this.primedClosed = true;
      return;
    }

    const newClosed = [];
    for (const t of trades) {
      if (!t?.id || this.seenClosedIds.has(t.id)) continue;
      this.seenClosedIds.add(t.id);
      if (t.positionId) this.seenOpenTickets.delete(String(t.positionId));
      if (!t.isEa && !this.prefs.includeManual) continue;
      newClosed.push(t);
    }

    if (newClosed.length === 0) return;

    // Group simultaneous multi-layer closes (e.g. L1+L2 hitting SL together) into 1 clean alert
    const groups = new Map();
    for (const t of newClosed) {
      const bucket =
        t.exitReason === "TP"
          ? "TP"
          : t.exitReason === "SL+"
            ? "SL+"
            : t.exitReason === "SL" || t.exitReason === "STOP_OUT"
              ? "SL"
              : t.netPL >= 0
                ? "WIN"
                : "LOSS";
      const key = `${t.symbol}|${t.direction}|${bucket}|${t.isEa ? 1 : 0}`;
      if (!groups.has(key)) groups.set(key, { bucket, items: [] });
      groups.get(key).items.push(t);
    }

    const now = Date.now();
    for (const { bucket, items } of groups.values()) {
      const first = items[0];
      const sym = first.displaySymbol || stripSymbolSuffix(first.symbol);
      const dir = first.direction;
      const layers = items.length;
      const totalVol = round2(items.reduce((s, t) => s + (Number(t.volume) || 0), 0));
      const totalPl = round2(items.reduce((s, t) => s + (Number(t.netPL) || 0), 0));
      const avgPips =
        items.reduce((s, t) => s + (Number(t.pips) || 0), 0) / Math.max(1, layers);
      const openP = first.openPriceStr || formatPrice(first.openPrice, first.symbol);
      const closeP = first.closePriceStr || formatPrice(first.closePrice, first.symbol);
      const method = first.method && first.method !== "UNKNOWN" ? first.method : first.isEa ? "EA" : "MANUAL";
      const scoreTag = first.entryScore > 0 ? ` S${first.entryScore}` : "";
      const plStr = formatPl(totalPl, this.currency);
      const pipsStr = formatPips(avgPips);

      let kind = "close";
      let badge = "CLOSED";
      let headline = "CLOSED";

      if (bucket === "TP" || (bucket === "WIN" && totalPl > 0)) {
        kind = "tp";
        badge = "TP HIT";
        headline = "TP HIT!";
      } else if (bucket === "SL+") {
        kind = "tp";
        badge = "SL+ PROFIT";
        headline = "SL+ PROFIT!";
      } else if (bucket === "SL" || totalPl < 0) {
        kind = "sl";
        badge = first.exitReason === "EA_CLOSE" ? "CUT LOSS" : "SL HIT";
        headline = first.exitReason === "EA_CLOSE" ? "SMART CUT-LOSS" : "SL HIT!";
      }

      const alert = {
        id: `close-${first.dealTicket || first.positionId || now}-${now}`,
        kind,
        badge,
        symbol: sym,
        direction: dir,
        layers,
        volume: totalVol,
        netPL: totalPl,
        currency: this.currency,
        pips: Math.round(avgPips * 10) / 10,
        exitReason: first.exitReason,
        method,
        score: first.entryScore || 0,
        isEa: Boolean(first.isEa),
        title: `${headline} ${sym} ${dir} (${plStr})`,
        body: `${layers}L (${totalVol.toFixed(2)} lot) | ${pipsStr} | ${openP} → ${closeP} | ${method}${scoreTag} · ${formatWibClock(now)} WIB`,
        wibTime: formatWibDateTime(now),
        timestamp: now,
      };
      await this.emitAlert(alert);
    }
  }
}

module.exports = { TradingNotifier };
