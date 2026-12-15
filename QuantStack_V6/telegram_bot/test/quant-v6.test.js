"use strict";

const { describe, it } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs/promises");
const os = require("node:os");
const path = require("node:path");
const {
  QuantV6Monitor,
  computeEmaSeries,
  parseV6JournalCsv,
  parseV6SignalAuditCsv,
  computeV6Analytics,
  parseRuntimeConfigTxt,
  serializeRuntimeConfigTxt,
  computeAdaptiveEaProfile,
  serializeAdaptiveProfileTxt,
} = require("../lib/quant-v6");

describe("QUANT-STACK V6.0 backend monitor", () => {
  it("computes EMA series accurately for ascending candles", () => {
    const candles = Array.from({ length: 25 }, (_, i) => ({
      time: 1700000000 + i * 900,
      close: 2600 + i * 2,
    }));
    assert.deepEqual(computeEmaSeries(candles.slice(0, 10), 20), []);
    const ema20 = computeEmaSeries(candles, 20);
    assert.equal(ema20.length, 6);
    assert.equal(ema20[0].time, candles[19].time);
    assert.equal(ema20[0].value, 2619);
    assert.ok(ema20[5].value > ema20[0].value);
  });

  it("handles missing or empty V6 files gracefully without fake data", async () => {
    const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), "qs6-empty-"));
    try {
      const mon = new QuantV6Monitor({
        mt5FilesDir: tmpDir,
        mt5LogsDir: tmpDir,
        quantV6Dir: tmpDir,
        mlBaseUrl: "http://127.0.0.1:59999",
      });
      const ov = await mon.getOverview({ period: "all", tz: "WIB" });
      assert.equal(ov.performance.totalTrades, 0);
      assert.equal(ov.performance.netProfit, 0);
      assert.equal(ov.meta.eaStatus, "OFFLINE");

      const candles = await mon.getCandles({ tf: "M15", limit: 100 });
      assert.equal(candles.dataStatus, "DATA UNAVAILABLE");
      assert.deepEqual(candles.candles, []);

      const journal = await mon.getJournal({});
      assert.equal(journal.total, 0);
      assert.deepEqual(journal.items, []);
    } finally {
      await fs.rm(tmpDir, { recursive: true, force: true });
    }
  });

  it("rejects invalid candle timeframes with 400 status", async () => {
    const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), "qs6-badtf-"));
    try {
      const mon = new QuantV6Monitor({ mt5FilesDir: tmpDir });
      await assert.rejects(() => mon.getCandles({ tf: "W1" }), (err) => err.statusCode === 400);
    } finally {
      await fs.rm(tmpDir, { recursive: true, force: true });
    }
  });

  it("parses V6 journal, filters periods, computes strategy/session analytics, and deduplicates candles", async () => {
    const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), "qs6-full-"));
    try {
      const now = 1795700000;
      await fs.writeFile(
        path.join(tmpDir, "MP_SFN_LiveTelemetry.json"),
        JSON.stringify({
          eaVersion: "6.0.0",
          magicNumber: 20260601,
          updatedAtUtc: now - 5,
          serverOffsetSec: 7200,
          account: {
            login: 123456,
            currency: "USC",
            isCent: true,
            balance: 10000,
            equity: 10120,
            floatingPL: 20,
          },
          bot: {
            sessionMsg: "LDN_NY_OVERLAP [TREND_NORMAL]",
            globalGuardMsg: "IDLE_S3_R1",
            dailyMaxLoss: 300,
            circuitBreakerEnabled: true,
          },
          openPositions: [],
        }),
      );
      await fs.writeFile(
        path.join(tmpDir, "qs6_market_state.json"),
        JSON.stringify({
          symbol: "XAUUSD.vxc",
          digits: 2,
          updatedAtUtc: now - 3,
          bid: 2650.25,
          ask: 2650.55,
          spreadPoints: 30,
          spreadPips: 3.0,
          atrM15Pips: 28.4,
          atrRatio: 1.12,
          rsi: 54.2,
          adx: 24.5,
          h1Slope: 0.31,
          trend: "BULL",
          regime: "TREND_NORMAL",
          session: "LDN_NY_OVERLAP",
        }),
      );
      await fs.writeFile(
        path.join(tmpDir, "qs6_signal_audit.csv"),
        [
          "decision_utc;signal_id;playbook;regime;direction;sl_pips;tp_pips;ml_ok;ml_model;ml_prob;ml_verdict;risk_verdict;lot;risk_money",
          `${now - 7200};sig1;PB_B_TREND_PULLBACK;1;BUY;40.0;76.0;1;v6;0.61000;ALLOW;EXECUTED;0.01;60.0000`,
          `${now - 900000};sig2;PB_A_SESSION_BREAKOUT;2;SELL;45.0;90.0;1;v6;0.54000;ALLOW;EXECUTED;0.01;60.0000`,
        ].join("\n"),
      );
      await fs.writeFile(
        path.join(tmpDir, "qs6_trade_journal.csv"),
        [
          "close_utc;position_id;symbol;lot;net_pl;init_risk;r_multiple;comment",
          `${now - 3600};1001;XAUUSD.vxc;0.01;120.0000;60.0000;2.0000;QS6_PB_B_BUY`,
          `${now - 864000};1000;XAUUSD.vxc;0.01;-60.0000;60.0000;-1.0000;QS6_PB_A_SELL`,
        ].join("\n"),
      );
      // Duplicate timestamp row + unsorted order
      const candles = [];
      for (let i = 0; i < 30; i += 1) {
        candles.push([now - (30 - i) * 900, 2640 + i, 2645 + i, 2638 + i, 2642 + i, 120]);
      }
      candles.push([candles[10][0], 2650, 2655, 2649, 2654, 150]);
      await fs.writeFile(
        path.join(tmpDir, "qs6_ohlcv_M15.json"),
        JSON.stringify({ symbol: "XAUUSD.vxc", tf: "M15", digits: 2, updatedAtUtc: now, candles }),
      );

      const mon = new QuantV6Monitor({
        mt5FilesDir: tmpDir,
        mt5LogsDir: tmpDir,
        quantV6Dir: tmpDir,
        mlBaseUrl: "http://127.0.0.1:1",
      });
      const ovAll = await mon.getOverview({ period: "all", tz: "WIB" });
      assert.equal(ovAll.performance.totalTrades, 2);
      assert.equal(ovAll.performance.netProfit, 60);
      assert.equal(ovAll.performance.winRate, 50);
      assert.equal(ovAll.performance.profitFactor, 2);
      assert.equal(ovAll.risk.minLotRejectorWarning, false);

      const sigs = parseV6SignalAuditCsv(await fs.readFile(path.join(tmpDir, "qs6_signal_audit.csv"), "utf8"));
      const trds = parseV6JournalCsv(await fs.readFile(path.join(tmpDir, "qs6_trade_journal.csv"), "utf8"));
      const res7d = computeV6Analytics({
        trades: trds,
        signals: sigs,
        account: { balance: 10000, equity: 10120, floatingPL: 20 },
        period: "7d",
        nowUtc: now,
      });
      assert.equal(res7d.performance.totalTrades, 1);
      assert.equal(res7d.performance.netProfit, 120);

      const cRes = await mon.getCandles({ tf: "M15", limit: 25 });
      assert.equal(cRes.dataStatus, "LIVE DATA");
      assert.equal(cRes.candles.length, 25);
      for (let i = 1; i < cRes.candles.length; i += 1) {
        assert.ok(cRes.candles[i].time > cRes.candles[i - 1].time);
      }
      assert.ok(cRes.ema20.length > 0);
    } finally {
      await fs.rm(tmpDir, { recursive: true, force: true });
    }
  });

  it("correlates closed [tp]/[sl] deals with executed signals by riskMoney and timestamp", async () => {
    const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), "qs6-corr-"));
    try {
      await fs.writeFile(
        path.join(tmpDir, "qs6_signal_audit.csv"),
        [
          "decision_utc;signal_id;playbook;regime;direction;sl_pips;tp_pips;ml_ok;ml_model;ml_prob;ml_verdict;risk_verdict;lot;risk_money",
          "1795749300;1795749300_ACT_SND_SELL;PB_SND_SUPPLY_DEMAND;2;SELL;108.9;152.5;1;v6;0.42741;ALLOW;EXECUTED;0.01;10.8900",
          "1795756200;1795756200_ACT_B_BUY;PB_B_TREND_PULLBACK;1;BUY;83.6;133.8;1;v6;0.51120;ALLOW;EXECUTED;0.01;8.3600",
        ].join("\n"),
      );
      await fs.writeFile(
        path.join(tmpDir, "qs6_trade_journal.csv"),
        [
          "close_utc;position_id;symbol;lot;net_pl;init_risk;r_multiple;comment",
          "1795756006;20317939545;XAUUSD.vx;0.01;-10.8200;10.8900;-0.9936;[sl 3639.62]",
          "1795757009;20317991683;XAUUSD.vx;0.01;13.4000;8.3600;1.6029;[tp 3646.49]",
        ].join("\n"),
      );
      const mon = new QuantV6Monitor({
        mt5FilesDir: tmpDir,
        mt5LogsDir: tmpDir,
        quantV6Dir: tmpDir,
        mlBaseUrl: "http://127.0.0.1:1",
      });
      const j = await mon.getJournal({ page: 1, pageSize: 10 });
      assert.equal(j.total, 2);
      assert.equal(j.items[0].positionId, "20317991683");
      assert.equal(j.items[0].direction, "BUY");
      assert.equal(j.items[0].strategy, "Trend Following");
      assert.equal(j.items[0].exitReason, "TP");
      assert.equal(j.items[0].mlProb, 0.5112);

      assert.equal(j.items[1].positionId, "20317939545");
      assert.equal(j.items[1].direction, "SELL");
      assert.equal(j.items[1].strategy, "Supply & Demand (SND)");
      assert.equal(j.items[1].exitReason, "SL");
      assert.equal(j.items[1].mlProb, 0.4274);
    } finally {
      await fs.rm(tmpDir, { recursive: true, force: true });
    }
  });

  it("exposes live decisionExplain (6-gate no-entry reason) and exact entryReason on open and closed trades", async () => {
    const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), "qs6-explain-"));
    try {
      const now = 1796001000;
      await fs.writeFile(
        path.join(tmpDir, "MP_SFN_LiveTelemetry.json"),
        JSON.stringify({
          eaVersion: "6.0.0",
          magicNumber: 20260601,
          updatedAtUtc: now - 2,
          serverOffsetSec: 7200,
          account: { login: 2531038734, currency: "USC", isCent: true, balance: 2721.12, equity: 2735.5, floatingPL: 14.38 },
          bot: {
            sessionMsg: "LONDON_OPEN [TREND_NORMAL]",
            globalGuardMsg: "ENTERED_TURBO_BUY(0.08+0.08)",
            paceMode: "TURBO",
            entryLayers: 2,
            lotPerLayer: 0.08,
          },
          decisionExplain: {
            state: "ACTIVE_ENTRY",
            gateCode: "ENTERED_BUY_ACTIVE_PB_UP",
            headline: "ENTRY DIEKSEKUSI: BUY ACTIVE_PB_UP (2 Layer · Total 0.16 Lot · Mode TURBO)",
            detail: "Pullback EMA20 M15 searah tren Bullish H1 (ADX 26.4, Slope +0.31, Body 48%, RSI 52.1).",
            cooldownSec: 280,
            updatedAtUtc: now - 2,
            gates: {
              daily: "PASS: Gigi TURBO (Today +14.38 | Lot 2x0.08)",
              session: "PASS: Sesi aktif",
              regime: "PASS: Regime & Spread valid",
              setup: "PASS: ACTIVE_PB_UP (BUY)",
              ml: "PASS: Prob 48.2% >= 35.0%",
              risk: "EXECUTED: 2L (0.16 lot)",
            },
          },
          openPositions: [
            {
              ticket: 900101,
              symbol: "XAUUSD.vxc",
              type: "BUY",
              direction: "BUY",
              isEa: true,
              volume: 0.08,
              openPrice: 3695.0,
              currentPrice: 3696.8,
              sl: 3690.5,
              tp: 3699.5,
              pips: 18.0,
              profit: 14.38,
              slProtected: true,
              layerIndex: 1,
              gearMode: "TURBO",
              playbook: "PB_B_TREND_PULLBACK",
              mlProb: 0.482,
              mlThreshold: 0.35,
              entryTrigger: "ACTIVE_PB_UP",
              entryReason: "Pullback EMA20 M15 searah tren Bullish H1 (ADX 26.4) | ML 48.2% >= 35.0% | Mode TURBO | Layer 1 TP1 Cepat",
            },
          ],
        }),
      );
      await fs.writeFile(
        path.join(tmpDir, "qs6_signal_audit.csv"),
        [
          "decision_utc;signal_id;playbook;regime;direction;sl_pips;tp_pips;ml_ok;ml_model;ml_prob;ml_verdict;risk_verdict;lot;risk_money;trigger_code;gear_mode;ml_thr;ticket;reason_detail",
          `${now - 600};sig_veto;PB_B_TREND_PULLBACK;1;SELL;45.0;67.5;1;v6;0.31200;VETO;ML_VETO;0.00;0.0000;ACTIVE_PB_DN;TURBO;0.3500;0;Pullback EMA20 M15 Bearish (ADX 22.1, RSI 48.0)`,
          `${now - 300};sig_exec;PB_B_TREND_PULLBACK;1;BUY;45.0;45.0;1;v6;0.48200;ALLOW;EXECUTED;0.08;36.0000;ACTIVE_PB_UP;TURBO;0.3500;900100;Pullback EMA20 M15 Bullish (ADX 26.4) | ML 48.2% >= 35.0% | Layer 1 TP1`,
        ].join("\n"),
      );
      await fs.writeFile(
        path.join(tmpDir, "qs6_trade_journal.csv"),
        [
          "close_utc;position_id;symbol;lot;net_pl;init_risk;r_multiple;comment",
          `${now - 120};900100;XAUUSD.vxc;0.08;12.6000;36.0000;0.3500;[sl 3696.58]`,
        ].join("\n"),
      );

      const mon = new QuantV6Monitor({
        mt5FilesDir: tmpDir,
        mt5LogsDir: tmpDir,
        quantV6Dir: tmpDir,
        mlBaseUrl: "http://127.0.0.1:1",
      });
      const ov = await mon.getOverview({ period: "all", tz: "WIB" });
      assert.equal(ov.eaIntelligence.decisionExplain.state, "ACTIVE_ENTRY");
      assert.equal(ov.eaIntelligence.decisionExplain.gates.length, 6);
      assert.equal(ov.eaIntelligence.decisionExplain.gates[4].status, "pass");
      assert.ok(ov.eaIntelligence.openPositions[0].entryReason.includes("Pullback EMA20 M15"));
      assert.equal(ov.eaIntelligence.recentDecisions.length, 2);
      assert.equal(ov.eaIntelligence.recentDecisions[1].riskVerdict, "ML_VETO");

      const j = await mon.getJournal({ search: "Pullback", page: 1, pageSize: 10 });
      assert.equal(j.total, 1);
      assert.equal(j.items[0].positionId, "900100");
      assert.equal(j.items[0].exitReason, "SL+");
      assert.ok(j.items[0].exitReasonLabel.includes("SL+"));
      assert.ok(j.items[0].entryReason.includes("ML 48.2%"));
    } finally {
      await fs.rm(tmpDir, { recursive: true, force: true });
    }
  });

  it("reads, updates, and reflects runtime strategy toggles and HIGH_WR mode profile in overview", async () => {
    const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), "qs6-rtcfg-"));
    try {
      const mon = new QuantV6Monitor({
        mt5FilesDir: tmpDir,
        mt5LogsDir: tmpDir,
        quantV6Dir: tmpDir,
        mlBaseUrl: "http://127.0.0.1:1",
      });

      const defCfg = await mon.readRuntimeConfig();
      assert.equal(defCfg.modeProfile, "3GEAR_TURBO");
      assert.equal(defCfg.turboTrendRelax, true);
      assert.equal(defCfg.strategies.PB_B_TREND_PULLBACK, true);
      assert.equal(defCfg.strategies.PB_F_FIBO_RETRACE, true);
      assert.equal(defCfg.strategies.PB_SND_SUPPLY_DEMAND, true);
      assert.equal(defCfg.strategies.PB_AVG_SMART_AVERAGING, true);
      assert.equal(defCfg.strategies.PB_A_SESSION_BREAKOUT, false);

      const ovBefore = await mon.getOverview({ period: "all", tz: "WIB" });
      const trendBefore = ovBefore.strategyPerformance.rows.find((r) => r.code === "PB_B_TREND_PULLBACK");
      const fiboBefore = ovBefore.strategyPerformance.rows.find((r) => r.code === "PB_F_FIBO_RETRACE");
      const sndBefore = ovBefore.strategyPerformance.rows.find((r) => r.code === "PB_SND_SUPPLY_DEMAND");
      const avgBefore = ovBefore.strategyPerformance.rows.find((r) => r.code === "PB_AVG_SMART_AVERAGING");
      const brkBefore = ovBefore.strategyPerformance.rows.find((r) => r.code === "PB_A_SESSION_BREAKOUT");
      assert.equal(trendBefore.status, "ACTIVE");
      assert.equal(trendBefore.enabled, true);
      assert.equal(fiboBefore.status, "ACTIVE");
      assert.equal(fiboBefore.enabled, true);
      assert.equal(sndBefore.status, "ACTIVE");
      assert.equal(sndBefore.enabled, true);
      assert.equal(avgBefore.status, "ACTIVE");
      assert.equal(avgBefore.enabled, true);
      assert.equal(brkBefore.status, "OFF");
      assert.equal(brkBefore.enabled, false);

      const updated = await mon.updateRuntimeConfig({
        modeProfile: "HIGH_WR",
        strategies: { PB_A_SESSION_BREAKOUT: true, PB_B_TREND_PULLBACK: false, PB_F_FIBO_RETRACE: true },
      });
      assert.equal(updated.modeProfile, "HIGH_WR");
      assert.equal(updated.turboTrendRelax, false);
      assert.equal(updated.strategies.PB_A_SESSION_BREAKOUT, true);
      assert.equal(updated.strategies.PB_B_TREND_PULLBACK, false);
      assert.equal(updated.strategies.PB_F_FIBO_RETRACE, true);
      assert.equal(updated.strategies.PB_SND_SUPPLY_DEMAND, true);
      assert.equal(updated.strategies.PB_AVG_SMART_AVERAGING, true);

      const rawTxt = await fs.readFile(path.join(tmpDir, "qs6_runtime_config.txt"), "utf8");
      const parsed = parseRuntimeConfigTxt(rawTxt);
      assert.equal(parsed.modeProfile, "HIGH_WR");
      assert.equal(parsed.strategies.PB_A_SESSION_BREAKOUT, true);
      assert.equal(parsed.strategies.PB_F_FIBO_RETRACE, true);
      assert.equal(parsed.strategies.PB_SND_SUPPLY_DEMAND, true);
      assert.equal(parsed.strategies.PB_AVG_SMART_AVERAGING, true);
      assert.ok(serializeRuntimeConfigTxt(parsed).includes("mode_profile=HIGH_WR"));
      assert.ok(serializeRuntimeConfigTxt(parsed).includes("pb_f=1"));
      assert.ok(serializeRuntimeConfigTxt(parsed).includes("pb_snd=1"));
      assert.ok(serializeRuntimeConfigTxt(parsed).includes("pb_avg=1"));

      const ovAfter = await mon.getOverview({ period: "all", tz: "WIB" });
      assert.equal(ovAfter.runtimeConfig.modeProfile, "HIGH_WR");
      const trendAfter = ovAfter.strategyPerformance.rows.find((r) => r.code === "PB_B_TREND_PULLBACK");
      const brkAfter = ovAfter.strategyPerformance.rows.find((r) => r.code === "PB_A_SESSION_BREAKOUT");
      assert.equal(trendAfter.status, "OFF");
      assert.equal(brkAfter.status, "ACTIVE");
    } finally {
      await fs.rm(tmpDir, { recursive: true, force: true });
    }
  });

  it("wires Shadow ML Assistant report into getMlStatus and overview meta.mlStatus", async () => {
    const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), "qs6-shadow-ml-"));
    try {
      const nowUtc = Math.floor(Date.now() / 1000);
      await fs.writeFile(
        path.join(tmpDir, "qs6_tg_ml_report.json"),
        JSON.stringify({
          updatedAtUtc: nowUtc - 120,
          mode: "SHADOW_COLLECTING",
          minSamplesRequired: 30,
          minCvAucRequired: 0.56,
          capturedSnapshots: 12,
          labeledGroups: 11,
          progressPct: 36.7,
          cvAuc: null,
          historicalTgStats: { trades: 21, wins: 13, wr: 61.9, netPl: -117.68 },
          eaBlindspots: [
            { code: "WAITING_PULLBACK_ZONE", label: "EA menunggu pullback", count: 6, pct: 50, wins: 2 },
          ],
          winningFeatureInsights: [
            { feature: "Spread / Median", winMean: 1.03, lossMean: 0.91, effectSize: 1.47 },
          ],
          topModelWeights: [],
          liveAdvisory: null,
          assistantActive: false,
        }),
      );

      const mon = new QuantV6Monitor({
        mt5FilesDir: tmpDir,
        mt5LogsDir: tmpDir,
        quantV6Dir: tmpDir,
        mlBaseUrl: "http://127.0.0.1:59999",
        run: async (_cmd, args) => (args.includes("quant-v6-tg-learner.timer") ? { stdout: "active\n" } : { stdout: "inactive\n" }),
      });

      const ml = await mon.getMlStatus();
      assert.equal(ml.mode, "SHADOW_ASSISTANT");
      assert.equal(ml.modelInfo.status, "SHADOW");
      assert.equal(ml.modelInfo.dataStatus, "LIVE DATA");
      assert.equal(ml.lifecycle.modelHealth, "SHADOW");
      assert.equal(ml.shadowAssistant.labeledGroups, 11);
      assert.equal(ml.shadowAssistant.progressPct, 36.7);
      assert.equal(ml.shadowAssistant.timerStatus, "active");

      const ov = await mon.getOverview({ period: "all", tz: "WIB" });
      assert.equal(ov.meta.mlStatus, "SHADOW");
    } finally {
      await fs.rm(tmpDir, { recursive: true, force: true });
    }
  });

  it("deduplicates equityCurve timestamps, supports N-day and custom periods, and computes daily entry counts", () => {
    // 2026-12-02T10:00:00Z = 1796205600
    const nowUtc = 1796205600;
    const day1 = 1796033506; // 2026-11-30 WIB
    const day2 = 1796119906; // 2026-12-01 WIB
    const day3 = 1796202000; // 2026-12-02 WIB
    const trades = [
      { closeUtc: day1, openUtc: day1 - 600, netPL: -5.5, lot: 0.05, rMultiple: -0.5, strategy: "Trend Following", session: "LONDON" },
      { closeUtc: day1, openUtc: day1 - 500, netPL: 10.5, lot: 0.05, rMultiple: 1.0, strategy: "Trend Following", session: "LONDON" },
      { closeUtc: day2, openUtc: day2 - 400, netPL: 20.0, lot: 0.08, rMultiple: 1.2, strategy: "Trend Following", session: "NEW_YORK" },
      { closeUtc: day3, openUtc: day3 - 300, netPL: 15.0, lot: 0.08, rMultiple: 0.9, strategy: "Trend Following", session: "LONDON" },
      { closeUtc: day3 + 60, openUtc: day3 - 100, netPL: -4.0, lot: 0.08, rMultiple: -0.3, strategy: "Trend Following", session: "LONDON" },
    ];

    const allRes = computeV6Analytics({
      trades,
      account: { balance: 1000, equity: 1036, floatingPL: 0 },
      period: "all",
      tz: "WIB",
      nowUtc,
    });

    // Duplicate closeUtc (day1) must be merged so timestamps are strictly ascending
    assert.equal(allRes.performance.equityCurve.length, 4);
    assert.equal(allRes.performance.equityCurve[0].time, day1);
    assert.equal(allRes.performance.equityCurve[0].cumPL, 5);
    for (let i = 1; i < allRes.performance.equityCurve.length; i++) {
      assert.ok(allRes.performance.equityCurve[i].time > allRes.performance.equityCurve[i - 1].time);
    }

    // Daily entry counts
    assert.equal(allRes.performance.todayEntries, 2);
    assert.equal(allRes.dailyStats.length, 3);
    assert.equal(allRes.dailyStats[0].date, "2026-12-02");
    assert.equal(allRes.dailyStats[0].entries, 2);
    assert.equal(allRes.dailyStats[0].netPL, 11);

    // Dynamic 1-day period ("1d") should include day2 & day3 (3 trades), excluding day1
    const oneDayRes = computeV6Analytics({
      trades,
      account: { balance: 1000, equity: 1036, floatingPL: 0 },
      period: "1d",
      tz: "WIB",
      nowUtc,
    });
    assert.equal(oneDayRes.performance.period, "1d");
    assert.equal(oneDayRes.performance.totalTrades, 3);
    assert.equal(oneDayRes.performance.netProfit, 31);

    // Custom date range
    const customRes = computeV6Analytics({
      trades,
      account: { balance: 1000, equity: 1036, floatingPL: 0 },
      period: "custom",
      from: "2026-12-01",
      to: "2026-12-01",
      tz: "WIB",
      nowUtc,
    });
    assert.equal(customRes.performance.totalTrades, 1);
    assert.equal(customRes.performance.netProfit, 20);
  });

  it("computes Adaptive EA Learner weights & serializes MQL5 profile cleanly", () => {
    const profile = computeAdaptiveEaProfile(
      {
        performance: { totalTrades: 85 },
        strategyPerformance: [
          { code: "PB_B_TREND_PULLBACK", name: "Trend Following", trades: 42, winRate: 66.7, profitFactor: 2.8, netPL: 626.14 },
          { code: "S12_STRONG_PB_HH", name: "Strong PB HH", trades: 10, winRate: 40.0, profitFactor: 0.74, netPL: -55.56 },
          { code: "PB_G_SNR_BOUNCE", name: "SNR Bounce", trades: 2, winRate: 0.0, profitFactor: 0, netPL: -20 },
          { code: "TG_SIGNAL_COPIER", name: "Telegram Copier", trades: 47, winRate: 66.0, profitFactor: 0.89, netPL: -58 },
        ],
        sessions: [
          { id: "ASIA", name: "Asian Session", trades: 30, winRate: 50.0, netPL: -91.56 },
          { id: "LONDON", name: "London Session", trades: 43, winRate: 69.8, netPL: 403.25 },
        ],
        hourlyHeatmap: [
          { hour: 12, trades: 8, winRate: 25.0, netPL: -198 },
          { hour: 18, trades: 9, winRate: 77.8, netPL: 261 },
          { hour: 4, trades: 2, winRate: 0.0, netPL: -40 },
        ],
      },
      { enabled: true, nowUtc: 1796300000 },
    );

    const pbB = profile.playbookRules.find((x) => x.code === "PB_B_TREND_PULLBACK");
    const s12 = profile.playbookRules.find((x) => x.code === "S12_STRONG_PB_HH");
    const pbG = profile.playbookRules.find((x) => x.code === "PB_G_SNR_BOUNCE");
    assert.equal(pbB.scoreAdj, 5);
    assert.equal(s12.scoreAdj, -3);
    assert.equal(pbG.scoreAdj, 0); // below min 8 trades guard
    assert.equal(profile.sessionRules.find((x) => x.code === "ASIA").thrAdj, 2);
    assert.equal(profile.sessionRules.find((x) => x.code === "LONDON").thrAdj, -2);
    assert.equal(profile.hourRules.find((x) => x.hour === 12).thrAdj, 4);
    assert.equal(profile.hourRules.find((x) => x.hour === 18).thrAdj, -3);
    assert.equal(profile.hourRules.find((x) => x.hour === 4).thrAdj, 0); // below min 5 trades guard

    const txt = serializeAdaptiveProfileTxt(profile);
    assert.match(txt, /^enabled=1$/m);
    assert.match(txt, /^pb_adj_PB_B_TREND_PULLBACK=5$/m);
    assert.match(txt, /^pb_adj_S12_STRONG_PB_HH=-3$/m);
    assert.match(txt, /^sess_thr_LONDON=-2$/m);
    assert.match(txt, /^hour_thr_12=4$/m);
    assert.match(txt, /^hour_thr_18=-3$/m);

    // Teacher-Student ML Center -> Adaptive EA feedback with safety guardrails
    const guided = computeAdaptiveEaProfile(
      {
        performance: { totalTrades: 85 },
        strategyRows: [
          { code: "PB_B_TREND_PULLBACK", strategy: "Trend Following", totalTrades: 42, winRate: 66.7, profitFactor: 2.8, netPL: 626 },
          { code: "PB_SND_SUPPLY_DEMAND", strategy: "Supply & Demand (SND)", totalTrades: 0, winRate: 0, profitFactor: 0, netPL: 0 },
          { code: "PB_F_FIBO_RETRACE", strategy: "Fibo Retrace & Ext", totalTrades: 0, winRate: 0, profitFactor: 0, netPL: 0 },
        ],
        sessions: [{ id: "LONDON", name: "London Session", trades: 43, winRate: 69.8, netPL: 403 }],
        hourlyHeatmap: [],
      },
      {
        enabled: true,
        nowUtc: 1796300000,
        tgMlReport: {
          updatedAtUtc: 1796299900,
          assistantActive: true,
          cvAuc: 0.64,
          labeledGroups: 34,
          eaBlindspots: [
            { code: "COUNTER_TREND_H1", count: 10, wins: 9 },
            { code: "WAITING_PULLBACK_ZONE", count: 8, wins: 3 },
          ],
          liveAdvisory: { utc: 1796299950, potentialDir: "BUY", confidence: 0.76 },
        },
      },
    );
    assert.equal(guided.playbookRules.find((x) => x.code === "PB_SND_SUPPLY_DEMAND").scoreAdj, 3);
    assert.equal(guided.playbookRules.find((x) => x.code === "PB_F_FIBO_RETRACE").scoreAdj, 2);
    assert.equal(guided.mlFeedback.rejectedHints.length, 1); // WAITING_PULLBACK_ZONE 37.5% rejected
    assert.equal(guided.mlFeedback.liveAdvisoryBonus.active, true);
    assert.equal(guided.mlFeedback.liveAdvisoryBonus.bonusPts, 4);
    const guidedTxt = serializeAdaptiveProfileTxt(guided);
    assert.match(guidedTxt, /^pb_adj_PB_SND_SUPPLY_DEMAND=3$/m);
    assert.match(guidedTxt, /^pb_adj_PB_F_FIBO_RETRACE=2$/m);
    assert.match(guidedTxt, /^ml_adv_dir=BUY$/m);
    assert.match(guidedTxt, /^ml_adv_bonus=4$/m);

    // Adaptive EA Learner v2: Recency weighting + Expectancy (R) + Strategy × Regime matrix
    const synthTrades = [
      // 8 TREND wins on PB_B -> boosted +6 playbook & +3 TREND regime
      ...Array.from({ length: 8 }, (_, i) => ({
        closeUtc: 1796000000 + i * 3600,
        playbook: "PB_B_TREND_PULLBACK",
        regimeCode: 1, // REGIME_TREND_NORMAL -> TREND
        session: "LONDON",
        netPL: 40,
        rMultiple: 1.4,
      })),
      // 6 RANGE losses on S12 -> penalized -4 RANGE regime
      ...Array.from({ length: 6 }, (_, i) => ({
        closeUtc: 1796100000 + i * 3600,
        playbook: "S12_STRONG_PB_HH",
        regimeCode: 3, // REGIME_RANGE_LOW_VOL -> RANGE
        session: "ASIA",
        netPL: -25,
        rMultiple: -1.0,
      })),
    ];
    const v2 = computeAdaptiveEaProfile(
      {
        performance: { totalTrades: synthTrades.length },
        strategyRows: [
          { code: "PB_B_TREND_PULLBACK", strategy: "Trend Following", totalTrades: 8, winRate: 100, profitFactor: 99, netPL: 320 },
          { code: "S12_STRONG_PB_HH", strategy: "Strong PB HH", totalTrades: 6, winRate: 0, profitFactor: 0, netPL: -150 },
        ],
        sessions: [],
        hourlyHeatmap: [],
      },
      { enabled: true, nowUtc: 1796300000, allTrades: synthTrades },
    );
    assert.equal(v2.version, "2.0");
    assert.equal(v2.playbookRules.find((x) => x.code === "PB_B_TREND_PULLBACK").scoreAdj, 6);
    assert.equal(v2.regimeRules.find((x) => x.code === "PB_B_TREND_PULLBACK" && x.regimeGroup === "TREND").scoreAdj, 3);
    assert.equal(v2.regimeRules.find((x) => x.code === "S12_STRONG_PB_HH" && x.regimeGroup === "RANGE").scoreAdj, -2);
    const v2Txt = serializeAdaptiveProfileTxt(v2);
    assert.match(v2Txt, /^version=2$/m);
    assert.match(v2Txt, /^pb_reg_adj_PB_B_TREND_PULLBACK_TREND=3$/m);
    assert.match(v2Txt, /^pb_reg_adj_S12_STRONG_PB_HH_RANGE=-2$/m);
  });

  it("enforces XAUUSD-only pair profile and live Mode/Lot/SL/TP overrides", async () => {
    const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), "qs6-xau-pair-"));
    try {
      const mon = new QuantV6Monitor({
        mt5FilesDir: tmpDir,
        mt5LogsDir: tmpDir,
        quantV6Dir: tmpDir,
        mlBaseUrl: "http://127.0.0.1:1",
      });

      const xauDef = await mon.readRuntimeConfig(null, "xau");
      assert.equal(xauDef.pair, "xau");
      assert.equal(xauDef.symbol, "XAUUSD.vxc");
      assert.equal(xauDef.weekendOnly, false);
      assert.equal(xauDef.lotTurbo, 0.08);
      assert.equal(xauDef.minSlPips, 30);
      assert.equal(xauDef.maxSlPips, 62);

      const xauUpdated = await mon.updateRuntimeConfig(
        {
          modeProfile: "HIGH_WR",
          weekendOnly: false,
          lotTurbo: 0.06,
          lotBoost: 0.04,
          lotNormal: 0.02,
          minSlPips: 35,
          maxSlPips: 65,
          tp1R: 1.3,
          tp2R: 2.0,
        },
        "xau",
      );
      assert.equal(xauUpdated.modeProfile, "HIGH_WR");
      assert.equal(xauUpdated.lotTurbo, 0.06);
      assert.equal(xauUpdated.minSlPips, 35);
      assert.equal(xauUpdated.maxSlPips, 65);
      assert.equal(xauUpdated.tp1R, 1.3);
      assert.equal(xauUpdated.tp2R, 2.0);

      const rawXauTxt = await fs.readFile(path.join(tmpDir, "qs6_runtime_config.txt"), "utf8");
      assert.match(rawXauTxt, /^mode_profile=HIGH_WR$/m);
      assert.match(rawXauTxt, /^lot_turbo=0\.06$/m);
      assert.match(rawXauTxt, /^min_sl_pips=35\.0$/m);
      assert.match(rawXauTxt, /^max_sl_pips=65\.0$/m);

      const ov = await mon.getOverview({ pair: "xau", period: "all", tz: "WIB" });
      assert.equal(ov.meta.pair, "xau");
      assert.equal(ov.meta.symbol, "XAUUSD.vxc");
      assert.equal(ov.meta.availablePairs.length, 1);
      assert.equal(ov.meta.availablePairs[0].id, "xau");
    } finally {
      await fs.rm(tmpDir, { recursive: true, force: true });
    }
  });

  it("generates 1080x1920 IG Story PNGs for recap and single trade", () => {
    const { renderRecapStoryPng, renderTradeStoryPng } = require("../lib/trading-story");
    const sampleTrade = {
      id: "1001_1796410589",
      positionId: "1001",
      closeUtc: 1796410589,
      symbol: "XAUUSD.vxc",
      lot: 0.06,
      netPL: 58.62,
      initRisk: 32.76,
      rMultiple: 1.79,
      result: "WIN",
      exitReason: "TP",
      exitReasonLabel: "Take Profit tersentuh (+1.79R)",
      strategy: "Momentum",
      playbook: "PB_D_MOMENTUM_IMPULSE",
      session: "NEW_YORK",
      direction: "BUY",
      mlProb: 0.92,
      gearMode: "TURBO",
      entryReason: "Momentum Impulse Bullish",
      slPips: 54.6,
      tpPips: 98.3,
      comment: "[tp 3768.56]",
    };
    const readPngDims = (buf) => ({
      sig: buf.subarray(0, 8).toString("hex"),
      width: buf.readUInt32BE(16),
      height: buf.readUInt32BE(20),
    });

    const recapPng = renderRecapStoryPng({
      pairLabel: "XAUUSD.vxc",
      periodLabel: "ALL TIME",
      performance: { netProfit: 120.5, winRate: 62.5, profitFactor: 1.65, wins: 5, losses: 3, maxDrawdownPct: 4.2, totalTrades: 8 },
      trades: [sampleTrade],
      account: { login: 12345, server: "Live", currency: "USC" },
      theme: "dark",
    });
    const tradePng = renderTradeStoryPng({
      trade: sampleTrade,
      pairLabel: "XAUUSD.vxc",
      account: { login: 12345, server: "Live", currency: "USC" },
      theme: "light",
    });

    for (const buf of [recapPng, tradePng]) {
      const dims = readPngDims(buf);
      assert.equal(dims.sig, "89504e470d0a1a0a");
      assert.equal(dims.width, 1080);
      assert.equal(dims.height, 1920);
    }
  });

  it("deduplicates duplicate position_id rows in qs6_trade_journal.csv and resolves CSV/event Copier playbook", async () => {
    const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), "qs6-dedup-"));
    try {
      const now = Math.floor(Date.now() / 1000) - 300;
      await fs.writeFile(
        path.join(tmpDir, "qs6_signal_audit.csv"),
        [
          "decision_utc;signal_id;playbook;regime;direction;sl_pips;tp_pips;risk_verdict;lot;risk_money;trigger_code;gear_mode;ticket;reason_detail",
          `${now - 320};TG_OPEN_11161;TG_SIGNAL_COPIER;3;SELL;50.0;60.0;EXECUTED;0.08;0.4000;TG_COPIER_SELL;COPIER;884804327;Sinyal Telegram [VVIP] Entry 3733.88 | L1 Market (1M)`,
        ].join("\n"),
      );
      await fs.writeFile(
        path.join(tmpDir, "qs6_events.jsonl"),
        [
          JSON.stringify({
            type: "ENTRY",
            utc: now - 320,
            ticket: 884804327,
            groupId: 1797205805,
            layer: 1,
            symbol: "XAUUSD.r",
            direction: "SELL",
            lot: 0.08,
            entryPrice: 3733.88,
            sl: 3740.5,
            tp: 3727.88,
            slPips: 50.0,
            tpPips: 60.0,
            playbook: "TG_SIGNAL_COPIER",
            reason: "Sinyal Telegram [VVIP] Entry 3733.88 | L1 Market (1M)",
          }),
          JSON.stringify({
            type: "ENTRY",
            utc: now - 250,
            ticket: 884804487,
            groupId: 1797205805,
            layer: 2,
            symbol: "XAUUSD.r",
            direction: "SELL",
            lot: 0.08,
            entryPrice: 3734.31,
            sl: 3740.5,
            tp: 3728.3,
            slPips: 61.9,
            tpPips: 60.1,
            playbook: "TG_SIGNAL_COPIER",
            reason: "Pending Limit Terpicu (TG_SIGNAL_COPIER) | Mode COPIER | Layer 2 (SL 61.9p, TP 60.1p)",
          }),
          JSON.stringify({
            type: "CLOSE",
            utc: now,
            ticket: 884804487,
            groupId: 0,
            symbol: "XAUUSD.r",
            direction: "SELL",
            lot: 0.08,
            openPrice: 0,
            closePrice: 3740.55,
            netPl: -49.92,
            playbook: "UNKNOWN",
          }),
        ].join("\n"),
      );
      await fs.writeFile(
        path.join(tmpDir, "qs6_trade_journal.csv"),
        [
          "close_utc;position_id;symbol;lot;net_pl;init_risk;r_multiple;comment;playbook;direction;entry_px;close_px;duration_sec;exit_reason;slippage_pips",
          `${now};884804327;XAUUSD.r;0.08;-53.3600;0.5300;-100.6792;[sl 3740.50];TG_SIGNAL_COPIER;SELL;3733.88;3740.55;322;SL_HIT;0.00`,
          `${now};884804487;XAUUSD.r;0.08;-49.9200;0.5000;-99.8400;[sl 3740.50];TG_SIGNAL_COPIER;SELL;3734.31;3740.55;256;SL_HIT;0.00`,
          `${now};884804487;XAUUSD.r;0.08;-49.9200;60.0000;-0.8320;[sl 3740.50];UNKNOWN;SELL;0.00;3740.55;0;SL_HIT;0.00`,
        ].join("\n"),
      );
      const mon = new QuantV6Monitor({
        mt5FilesDir: tmpDir,
        mt5LogsDir: tmpDir,
        quantV6Dir: tmpDir,
        mlBaseUrl: "http://127.0.0.1:1",
      });
      const j = await mon.getJournal({ page: 1, pageSize: 10 });
      assert.equal(j.total, 2);
      const tL1 = j.items.find((x) => x.positionId === "884804327");
      const tL2 = j.items.find((x) => x.positionId === "884804487");
      assert.ok(tL1);
      assert.ok(tL2);
      assert.ok(tL1.entryReason.includes("L1 Market"));
      assert.equal(tL2.playbook, "TG_SIGNAL_COPIER");
      assert.equal(tL2.strategy, "Telegram Copier");
      assert.equal(tL2.openPrice, 3734.31);
      assert.ok(tL2.entryReason.includes("Pending Limit Terpicu"));
      assert.ok(!tL2.entryReason.includes("L1 Market"));

      const ov = await mon.getOverview({ period: "all", tz: "WIB" });
      assert.equal(ov.performance.totalTrades, 2);
      assert.equal(ov.performance.netProfit, -103.28);
    } finally {
      await fs.rm(tmpDir, { recursive: true, force: true });
    }
  });

  it("uses journal-backed todayPL instead of partial post-restart bot.totalPLToday", async () => {
    const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), "qs6-todaypl-"));
    try {
      const now = Math.floor(Date.now() / 1000) - 60;
      await fs.writeFile(
        path.join(tmpDir, "MP_SFN_LiveTelemetry.json"),
        JSON.stringify({
          updatedAtUtc: now,
          account: { balance: 9408.12, equity: 9408.12, floatingPL: 0, currency: "USC", isCent: true },
          bot: { paceMode: "COPIER", totalPLToday: 30.7, realizedPLToday: 30.7 },
          market: { symbol: "XAUUSD.r", bid: 3736.7, ask: 3736.9 },
        }),
      );
      await fs.writeFile(
        path.join(tmpDir, "qs6_trade_journal.csv"),
        [
          "close_utc;position_id;symbol;lot;net_pl;init_risk;r_multiple;comment;playbook;direction;entry_px;close_px;duration_sec;exit_reason;slippage_pips",
          `${now - 200};884804327;XAUUSD.r;0.08;-53.3600;52.9600;-1.0076;[sl 3740.50];TG_SIGNAL_COPIER;SELL;3733.88;3740.55;322;SL_HIT;0.00`,
          `${now - 180};884804487;XAUUSD.r;0.08;-49.9200;49.5200;-1.0081;[sl 3740.50];TG_SIGNAL_COPIER;SELL;3734.31;3740.55;256;SL_HIT;0.00`,
          `${now - 160};884804488;XAUUSD.r;0.08;-30.6400;30.2400;-1.0132;[sl 3740.50];TG_SIGNAL_COPIER;SELL;3736.72;3740.55;119;SL_HIT;0.00`,
          `${now - 20};884879007;XAUUSD.r;0.05;42.0400;38.2000;1.1005;[tp 3736.86];TG_SIGNAL_COPIER;SELL;3742.86;3736.72;324;TP_HIT;0.00`,
        ].join("\n"),
      );
      const mon = new QuantV6Monitor({
        mt5FilesDir: tmpDir,
        mt5LogsDir: tmpDir,
        quantV6Dir: tmpDir,
        mlBaseUrl: "http://127.0.0.1:1",
      });
      const ov = await mon.getOverview({ period: "all", tz: "WIB" });
      assert.equal(ov.performance.todayEntries, 4);
      assert.equal(ov.performance.todayPL, -91.88);
      assert.equal(ov.performance.netProfit, -91.88);
    } finally {
      await fs.rm(tmpDir, { recursive: true, force: true });
    }
  });

  it("syncs account-level todayPL and netProfit with manual trade equity without adding manual rows to journal", async () => {
    const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), "qs6-acctpl-"));
    try {
      const now = Math.floor(Date.now() / 1000) - 60;
      const wibDay = Math.floor((now + 25200) / 86400);
      await fs.writeFile(
        path.join(tmpDir, "MP_SFN_LiveTelemetry.json"),
        JSON.stringify({
          updatedAtUtc: now,
          account: { balance: 9462.37, equity: 9462.37, floatingPL: 0, currency: "USC", isCent: true },
          bot: { paceMode: "COPIER", totalPLToday: -113.88, realizedPLToday: -113.88 },
          market: { symbol: "XAUUSD.r", bid: 3715.0, ask: 3715.2 },
        }),
      );
      await fs.writeFile(
        path.join(tmpDir, "qs6_events.jsonl"),
        JSON.stringify({ type: "STARTUP", utc: now - 3600, balance: 9500.0, equity: 9500.0 }) + "\n",
      );
      await fs.writeFile(
        path.join(tmpDir, "qs6_risk_state.txt"),
        `cur_srv_day=${wibDay}\nday_start_eq=9500.0000\nweek_start_eq=9500.0000\n`,
      );
      await fs.writeFile(
        path.join(tmpDir, "qs6_trade_journal.csv"),
        [
          "close_utc;position_id;symbol;lot;net_pl;init_risk;r_multiple;comment;playbook;direction;entry_px;close_px;duration_sec;exit_reason;slippage_pips",
          `${now - 100};884804327;XAUUSD.r;0.05;-113.8800;50.0000;-2.2776;[sl 3740.50];TG_SIGNAL_COPIER;SELL;3733.88;3740.55;322;SL_HIT;0.00`,
        ].join("\n"),
      );
      const mon = new QuantV6Monitor({
        mt5FilesDir: tmpDir,
        mt5LogsDir: tmpDir,
        quantV6Dir: tmpDir,
        mlBaseUrl: "http://127.0.0.1:1",
      });
      const ov = await mon.getOverview({ period: "all", tz: "WIB" });
      assert.equal(ov.performance.todayPL, -37.63);
      assert.equal(ov.performance.netProfit, -37.63);
      assert.equal(ov.performance.totalTrades, 1);

      const j = await mon.getJournal({ page: 1, pageSize: 10 });
      assert.equal(j.total, 1);
    } finally {
      await fs.rm(tmpDir, { recursive: true, force: true });
    }
  });

  it("reads, updates, and persists dual-system TG Copier + Pure EA XAUUSD runtime config", async () => {
    const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), "qs6-dual-sys-"));
    try {
      const mon = new QuantV6Monitor({
        mt5FilesDir: tmpDir,
        mt5LogsDir: tmpDir,
        quantV6Dir: tmpDir,
        mlBaseUrl: "http://127.0.0.1:1",
      });

      const defCfg = await mon.readRuntimeConfig(null, "xau");
      assert.equal(defCfg.modeProfile, "DUAL");
      assert.equal(defCfg.tgCopierEnabled, true);
      assert.equal(defCfg.pureEaEnabled, true);
      assert.equal(defCfg.lotPureEa, 0.1);
      assert.equal(defCfg.tp1R, 1.15);
      assert.equal(defCfg.tp2R, 1.45);
      assert.equal(defCfg.strategies.TG_SIGNAL_COPIER, true);
      assert.equal(defCfg.strategies.S24_M5_FAST_SCALP, true);
      assert.equal(defCfg.strategies.S25_M1_TREND_SWING, true);
      assert.equal(defCfg.strategies.S02_EMA_RIBBON_PB, true);
      assert.equal(defCfg.strategies.S12_STRONG_PB_HH, false);
      assert.equal(defCfg.strategies.S16_STRONG_ENGULF, true);
      assert.equal(defCfg.strategies.S18_M5_SWING_PB, true);
      assert.equal(defCfg.strategies.PB_A_SESSION_BREAKOUT, false);
      assert.equal(defCfg.strategies.PB_B_TREND_PULLBACK, false);
      assert.equal(defCfg.strategies.PB_F_FIBO_RETRACE, false);
      assert.equal(defCfg.strategies.PB_G_SNR_BOUNCE, false);

      const updated = await mon.updateRuntimeConfig(
        {
          pureEaEnabled: false,
          lotPureEa: 0.06,
          strategies: { PB_F_FIBO_RETRACE: true, S16_STRONG_ENGULF: false, S24_M5_FAST_SCALP: false },
        },
        "xau",
      );
      assert.equal(updated.tgCopierEnabled, true);
      assert.equal(updated.pureEaEnabled, false);
      assert.equal(updated.lotPureEa, 0.06);
      assert.equal(updated.strategies.PB_F_FIBO_RETRACE, true);
      assert.equal(updated.strategies.S02_EMA_RIBBON_PB, true);
      assert.equal(updated.strategies.S25_M1_TREND_SWING, true);
      assert.equal(updated.strategies.S24_M5_FAST_SCALP, false);
      assert.equal(updated.strategies.S16_STRONG_ENGULF, false);
      assert.equal(updated.strategies.TG_SIGNAL_COPIER, true);

      const rawTxt = await fs.readFile(path.join(tmpDir, "qs6_runtime_config.txt"), "utf8");
      assert.match(rawTxt, /^pure_ea=0$/m);
      assert.match(rawTxt, /^tg_copier=1$/m);
      assert.match(rawTxt, /^lot_pure_ea=0\.06$/m);
      assert.match(rawTxt, /^s24=0$/m);
      assert.match(rawTxt, /^s25=1$/m);
      assert.match(rawTxt, /^s02=1$/m);
      assert.match(rawTxt, /^s12=0$/m);
      assert.match(rawTxt, /^s16=0$/m);
      assert.match(rawTxt, /^s18=1$/m);
      assert.match(rawTxt, /^pb_f=1$/m);

      const parsed = parseRuntimeConfigTxt(rawTxt, "xau");
      assert.equal(parsed.tgCopierEnabled, true);
      assert.equal(parsed.pureEaEnabled, false);
      assert.equal(parsed.lotPureEa, 0.06);
      assert.equal(parsed.strategies.S16_STRONG_ENGULF, false);
      assert.equal(parsed.strategies.PB_F_FIBO_RETRACE, true);
      assert.ok(serializeRuntimeConfigTxt(parsed, "xau").includes("pure_ea=0"));
    } finally {
      await fs.rm(tmpDir, { recursive: true, force: true });
    }
  });
});
