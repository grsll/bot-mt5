//+------------------------------------------------------------------+
//|                                              PositionManager.mqh |
//|   [8] Breakeven (+1.0R), Closed-M15 ATR Trail & Time-Stop        |
//+------------------------------------------------------------------+
#ifndef __QS6_POSITION_MANAGER_MQH__
#define __QS6_POSITION_MANAGER_MQH__

#include <Trade\Trade.mqh>
#include "Config.mqh"
#include "Types.mqh"

class CPositionManager
{
private:
   string   m_symbol;
   CTrade   m_trade;
   datetime m_lastIntrabarCheckSrv;

   string CleanField(const string raw) const
   {
      string s = raw;
      StringReplace(s, ";", ",");
      StringReplace(s, "\r", " ");
      StringReplace(s, "\n", " ");
      StringReplace(s, "\"", "'");
      return s;
   }

   void SaveState(const QS6PositionMeta &arr[], const int cnt) const
   {
      int fh = FileOpen("qs6_open_state.csv", FILE_WRITE | FILE_CSV | FILE_ANSI, ';');
      if(fh == INVALID_HANDLE) return;
      FileWrite(fh, "ticket", "entry_utc", "entry_price", "init_sl_dist", "risk_money", "playbook",
                "be_moved", "bars_limit", "group_id", "layer_idx", "gear_mode", "ml_prob", "ml_thr",
                "entry_trigger", "entry_reason");
      for(int i = 0; i < cnt; i++)
      {
         FileWrite(fh, (long)arr[i].ticket, (long)arr[i].entryUtc, DoubleToString(arr[i].entryPrice, 3),
                   DoubleToString(arr[i].initSlDist, 4), DoubleToString(arr[i].riskMoney, 4),
                   CleanField(arr[i].playbook), arr[i].beMoved ? 1 : 0, arr[i].barsLimit,
                   (long)arr[i].groupId, arr[i].layerIndex, CleanField(arr[i].gearMode),
                   DoubleToString(arr[i].mlProb, 4), DoubleToString(arr[i].mlThr, 4),
                   CleanField(arr[i].entryTrigger), CleanField(arr[i].entryReason));
      }
      FileClose(fh);
   }

public:
   void Init(const string sym)
   {
      m_symbol = sym;
      m_lastIntrabarCheckSrv = 0;
      m_trade.SetExpertMagicNumber(InpMagicNumber);
      m_trade.SetDeviationInPoints(InpSlippagePoints);
   }

   void LoadState(QS6PositionMeta &arr[], int &cnt) const
   {
      cnt = 0;
      ArrayResize(arr, 0);
      int fh = FileOpen("qs6_open_state.csv", FILE_READ | FILE_CSV | FILE_ANSI, ';');
      if(fh != INVALID_HANDLE)
      {
         bool header = true;
         while(!FileIsEnding(fh))
         {
            string c0 = FileReadString(fh);
            if(header) { header = false; while(!FileIsLineEnding(fh) && !FileIsEnding(fh)) FileReadString(fh); continue; }
            if(c0 == "") { while(!FileIsLineEnding(fh) && !FileIsEnding(fh)) FileReadString(fh); continue; }
            ulong tkt = (ulong)StringToInteger(c0);
            datetime eUtc = (datetime)StringToInteger(FileReadString(fh));
            double ePx    = StringToDouble(FileReadString(fh));
            double slD    = StringToDouble(FileReadString(fh));
            double rMon   = StringToDouble(FileReadString(fh));
            string pb     = FileReadString(fh);
            bool beM      = (StringToInteger(FileReadString(fh)) > 0);
            int bLim      = (int)StringToInteger(FileReadString(fh));
            long grpId    = (!FileIsLineEnding(fh) && !FileIsEnding(fh)) ? (long)StringToInteger(FileReadString(fh)) : (long)eUtc;
            int lyrIdx    = (!FileIsLineEnding(fh) && !FileIsEnding(fh)) ? (int)StringToInteger(FileReadString(fh)) : 1;
            string gMode  = (!FileIsLineEnding(fh) && !FileIsEnding(fh)) ? FileReadString(fh) : "TURBO";
            double mlP    = (!FileIsLineEnding(fh) && !FileIsEnding(fh)) ? StringToDouble(FileReadString(fh)) : 0.0;
            double mlT    = (!FileIsLineEnding(fh) && !FileIsEnding(fh)) ? StringToDouble(FileReadString(fh)) : 0.35;
            string eTrig  = (!FileIsLineEnding(fh) && !FileIsEnding(fh)) ? FileReadString(fh) : "";
            string eRsn   = (!FileIsLineEnding(fh) && !FileIsEnding(fh)) ? FileReadString(fh) : "";
            while(!FileIsLineEnding(fh) && !FileIsEnding(fh)) FileReadString(fh);
            if(PositionSelectByTicket(tkt))
            {
               QS6PositionMeta m;
               m.ticket = tkt; m.entryUtc = eUtc; m.entryPrice = ePx; m.initSlDist = slD;
               m.riskMoney = rMon; m.playbook = pb; m.beMoved = beM; m.barsLimit = bLim;
               m.groupId = grpId; m.layerIndex = lyrIdx;
               m.gearMode = gMode; m.mlProb = mlP; m.mlThr = mlT;
               m.entryTrigger = eTrig; m.entryReason = eRsn;
               ArrayResize(arr, cnt + 1);
               arr[cnt++] = m;
            }
         }
         FileClose(fh);
      }

      // Recover any live positions matching our MagicNumber missing from state file
      int total = PositionsTotal();
      for(int i = 0; i < total; i++)
      {
         ulong tkt = PositionGetTicket(i);
         if(tkt == 0 || !PositionSelectByTicket(tkt)) continue;
         if((ulong)PositionGetInteger(POSITION_MAGIC) != InpMagicNumber) continue;
         if(PositionGetString(POSITION_SYMBOL) != m_symbol) continue;
         bool found = false;
         for(int j = 0; j < cnt; j++) if(arr[j].ticket == tkt) { found = true; break; }
         if(!found)
         {
            QS6PositionMeta m;
            m.ticket     = tkt;
            m.entryUtc   = (datetime)PositionGetInteger(POSITION_TIME);
            m.entryPrice = PositionGetDouble(POSITION_PRICE_OPEN);
            double sl    = PositionGetDouble(POSITION_SL);
            m.initSlDist = (sl > 0.0) ? MathAbs(m.entryPrice - sl) : 6.0;
            m.riskMoney  = 60.0;
            m.playbook   = "PB_B_TREND_PULLBACK";
            m.beMoved    = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) ? (sl >= m.entryPrice) : (sl > 0 && sl <= m.entryPrice);
            m.barsLimit  = InpPbBTimeStopBars;
            m.groupId    = (long)m.entryUtc;
            string posCmt = PositionGetString(POSITION_COMMENT);
            m.layerIndex = (StringFind(posCmt, "QS6_L2_") >= 0) ? 2 : 1;
            m.gearMode   = "TURBO";
            m.mlProb     = 0.0;
            m.mlThr      = 0.35;
            m.entryTrigger = posCmt;
            m.entryReason  = "Recovered live V6 position (" + posCmt + ")";
            ArrayResize(arr, cnt + 1);
            arr[cnt++] = m;
         }
      }
      SaveState(arr, cnt);
   }

   void RegisterNew(const ulong ticket, const datetime utcNow, const double entryPx, const double slDist,
                    const double riskMoney, const string playbook, QS6PositionMeta &arr[], int &cnt,
                    const long groupId = 0, const int layerIndex = 1, const string gearMode = "TURBO",
                    const double mlProb = 0.0, const double mlThr = 0.35,
                    const string entryTrigger = "", const string entryReason = "") const
   {
      QS6PositionMeta m;
      m.ticket       = ticket;
      m.entryUtc     = utcNow;
      m.entryPrice   = entryPx;
      m.initSlDist   = slDist;
      m.riskMoney    = riskMoney;
      m.playbook     = playbook;
      m.beMoved      = false;
      m.barsLimit    = (playbook == "PB_A_SESSION_BREAKOUT" || playbook == "PB_D_MOMENTUM_IMPULSE") ? InpPbATimeStopBars : InpPbBTimeStopBars;
      m.groupId      = (groupId > 0) ? groupId : (long)utcNow;
      m.layerIndex   = MathMax(1, layerIndex);
      m.gearMode     = gearMode;
      m.mlProb       = mlProb;
      m.mlThr        = mlThr;
      m.entryTrigger = entryTrigger;
      m.entryReason  = entryReason;
      ArrayResize(arr, cnt + 1);
      arr[cnt++] = m;
      SaveState(arr, cnt);
   }

   bool ProtectGroupToBreakeven(const long groupId, QS6PositionMeta &arr[], int &cnt)
   {
      if(groupId <= 0) return false;
      int digits = (int)SymbolInfoInteger(m_symbol, SYMBOL_DIGITS);
      double tickSize = SymbolInfoDouble(m_symbol, SYMBOL_TRADE_TICK_SIZE);
      if(tickSize <= 0) tickSize = 0.01;
      double pt = SymbolInfoDouble(m_symbol, SYMBOL_POINT);
      double stopDist = (double)SymbolInfoInteger(m_symbol, SYMBOL_TRADE_STOPS_LEVEL) * pt + 2.0 * pt;

      MqlTick tk;
      if(!SymbolInfoTick(m_symbol, tk)) return false;

      bool anyModified = false;
      for(int i = 0; i < cnt; i++)
      {
         if(arr[i].groupId != groupId || arr[i].beMoved) continue;
         if(!PositionSelectByTicket(arr[i].ticket)) continue;

         ENUM_POSITION_TYPE ptType = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
         double curSL = PositionGetDouble(POSITION_SL);
         double curTP = PositionGetDouble(POSITION_TP);
         double slD   = MathMax(0.10, arr[i].initSlDist);

         double lockFrac = (InpLayer2LockFracOnTp1 > 0.0) ? InpLayer2LockFracOnTp1 : InpBreakevenLockFrac;
         double beLvl = (ptType == POSITION_TYPE_BUY) ? (arr[i].entryPrice + lockFrac * slD)
                                                      : (arr[i].entryPrice - lockFrac * slD);
         beLvl = NormalizeDouble(MathRound(beLvl / tickSize) * tickSize, digits);

         bool improved = (ptType == POSITION_TYPE_BUY)
                         ? (beLvl > curSL + tickSize && beLvl <= tk.bid - stopDist)
                         : ((curSL <= 0 || beLvl < curSL - tickSize) && beLvl >= tk.ask + stopDist);
         if(improved && m_trade.PositionModify(arr[i].ticket, beLvl, curTP))
         {
            arr[i].beMoved = true;
            anyModified = true;
            PrintFormat("[QS6_AUTO_BE] L1 TP1 hit -> L2 #%I64u SL+ moved to %.2f (+%.2fR)", arr[i].ticket, beLvl, lockFrac);
         }
      }
      if(anyModified) SaveState(arr, cnt);
      return anyModified;
   }

   void PruneClosed(QS6PositionMeta &arr[], int &cnt) const
   {
      int outCnt = 0;
      for(int i = 0; i < cnt; i++)
      {
         if(PositionSelectByTicket(arr[i].ticket))
         {
            if(outCnt != i) arr[outCnt] = arr[i];
            outCnt++;
         }
      }
      if(outCnt != cnt)
      {
         cnt = outCnt;
         ArrayResize(arr, cnt);
         SaveState(arr, cnt);
      }
   }

   void RemoveByTicket(const ulong ticket, QS6PositionMeta &arr[], int &cnt) const
   {
      int outCnt = 0;
      for(int i = 0; i < cnt; i++)
      {
         if(arr[i].ticket != ticket)
         {
            if(outCnt != i) arr[outCnt] = arr[i];
            outCnt++;
         }
      }
      if(outCnt != cnt)
      {
         cnt = outCnt;
         ArrayResize(arr, cnt);
         SaveState(arr, cnt);
      }
   }

   int CloseAllPositions(const string reasonTag, QS6PositionMeta &arr[], int &cnt)
   {
      int closed = 0;
      for(int i = PositionsTotal() - 1; i >= 0; i--)
      {
         ulong tkt = PositionGetTicket(i);
         if(tkt == 0 || !PositionSelectByTicket(tkt)) continue;
         if((ulong)PositionGetInteger(POSITION_MAGIC) != InpMagicNumber) continue;
         if(PositionGetString(POSITION_SYMBOL) != m_symbol) continue;
         if(m_trade.PositionClose(tkt))
            closed++;
      }
      if(closed > 0)
      {
         PruneClosed(arr, cnt);
         PrintFormat("[QS6_HARVEST] %s -> closed %d open positions", reasonTag, closed);
      }
      return closed;
   }

   void ManageIntrabarFastProtection(const double sigAtr, QS6PositionMeta &arr[], int &cnt)
   {
      if(!InpEnableIntrabarFastBE || cnt <= 0) return;
      datetime srvNow = TimeCurrent();
      if(srvNow > 0 && m_lastIntrabarCheckSrv > 0 && (srvNow - m_lastIntrabarCheckSrv) < 5)
         return;
      m_lastIntrabarCheckSrv = srvNow;

      MqlTick tk;
      if(!SymbolInfoTick(m_symbol, tk) || tk.bid <= 0.0 || tk.ask <= 0.0) return;

      int digits = (int)SymbolInfoInteger(m_symbol, SYMBOL_DIGITS);
      double tickSize = SymbolInfoDouble(m_symbol, SYMBOL_TRADE_TICK_SIZE);
      if(tickSize <= 0) tickSize = 0.01;
      double pt = SymbolInfoDouble(m_symbol, SYMBOL_POINT);
      double stopDist = (double)SymbolInfoInteger(m_symbol, SYMBOL_TRADE_STOPS_LEVEL) * pt + 2.0 * pt;
      double minStep = MathMax(tickSize * 5.0, 0.15); // min 1.5 pips step to avoid order-modify spam

      bool dirty = false;
      for(int i = 0; i < cnt; i++)
      {
         if(!PositionSelectByTicket(arr[i].ticket)) continue;
         ENUM_POSITION_TYPE ptType = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
         double curSL = PositionGetDouble(POSITION_SL);
         double curTP = PositionGetDouble(POSITION_TP);
         double slD   = MathMax(0.10, arr[i].initSlDist);
         double refPx = (ptType == POSITION_TYPE_BUY) ? tk.bid : tk.ask;

         double progR = (ptType == POSITION_TYPE_BUY) ? ((refPx - arr[i].entryPrice) / slD)
                                                      : ((arr[i].entryPrice - refPx) / slD);
         double targetSL = curSL;

         if(!arr[i].beMoved && progR >= InpBreakevenTriggerR)
         {
            double beLvl = (ptType == POSITION_TYPE_BUY) ? (arr[i].entryPrice + InpBreakevenLockFrac * slD)
                                                         : (arr[i].entryPrice - InpBreakevenLockFrac * slD);
            if((ptType == POSITION_TYPE_BUY && beLvl > targetSL) ||
               (ptType == POSITION_TYPE_SELL && (targetSL <= 0 || beLvl < targetSL)))
               targetSL = beLvl;
         }

         if(progR >= InpTrailTriggerR && sigAtr > 0.0)
         {
            double trDist = InpTrailAtrMult * sigAtr;
            double trLvl  = (ptType == POSITION_TYPE_BUY) ? (refPx - trDist) : (refPx + trDist);
            if((ptType == POSITION_TYPE_BUY && trLvl > targetSL + minStep) ||
               (ptType == POSITION_TYPE_SELL && (targetSL <= 0 || trLvl < targetSL - minStep)))
               targetSL = trLvl;
         }

         targetSL = NormalizeDouble(MathRound(targetSL / tickSize) * tickSize, digits);
         bool improved = (ptType == POSITION_TYPE_BUY)
                         ? (targetSL > curSL + tickSize && targetSL <= tk.bid - stopDist)
                         : ((curSL <= 0 || targetSL < curSL - tickSize) && targetSL >= tk.ask + stopDist);
         if(improved && m_trade.PositionModify(arr[i].ticket, targetSL, curTP))
         {
            arr[i].beMoved = true;
            dirty = true;
         }
      }
      if(dirty) SaveState(arr, cnt);
   }

   void ManageOnClosedM15Bar(const datetime utcNow, const double closedM15Close, const double m15Atr,
                             QS6PositionMeta &arr[], int &cnt)
   {
      PruneClosed(arr, cnt);
      if(cnt <= 0) return;

      int digits = (int)SymbolInfoInteger(m_symbol, SYMBOL_DIGITS);
      double tickSize = SymbolInfoDouble(m_symbol, SYMBOL_TRADE_TICK_SIZE);
      if(tickSize <= 0) tickSize = 0.01;
      double stopDist = (double)SymbolInfoInteger(m_symbol, SYMBOL_TRADE_STOPS_LEVEL) * SymbolInfoDouble(m_symbol, SYMBOL_POINT) + 2.0 * SymbolInfoDouble(m_symbol, SYMBOL_POINT);

      MqlTick tk;
      if(!SymbolInfoTick(m_symbol, tk)) return;

      bool dirty = false;
      for(int i = 0; i < cnt; i++)
      {
         if(!PositionSelectByTicket(arr[i].ticket)) continue;
         ENUM_POSITION_TYPE pt = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
         double curSL = PositionGetDouble(POSITION_SL);
         double curTP = PositionGetDouble(POSITION_TP);
         double slD   = MathMax(0.10, arr[i].initSlDist);

         double progR = (pt == POSITION_TYPE_BUY) ? ((closedM15Close - arr[i].entryPrice) / slD)
                                                  : ((arr[i].entryPrice - closedM15Close) / slD);
         int barSec = PeriodSeconds(InpSignalTimeframe);
         if(barSec <= 0) barSec = 900;
         int barsHeld = (int)((utcNow - arr[i].entryUtc) / barSec);

         // 1. Vertical Time-Stop
         if(barsHeld >= arr[i].barsLimit && progR < InpTimeStopMinProgressR)
         {
            if(m_trade.PositionClose(arr[i].ticket))
               dirty = true;
            continue;
         }

         double targetSL = curSL;
         // 2. Breakeven >= +1.0R
         if(!arr[i].beMoved && progR >= InpBreakevenTriggerR)
         {
            double beLvl = (pt == POSITION_TYPE_BUY) ? (arr[i].entryPrice + InpBreakevenLockFrac * slD)
                                                     : (arr[i].entryPrice - InpBreakevenLockFrac * slD);
            if((pt == POSITION_TYPE_BUY && beLvl > targetSL) || (pt == POSITION_TYPE_SELL && (targetSL <= 0 || beLvl < targetSL)))
               targetSL = beLvl;
         }

         // 3. Closed-M15 ATR Trailing >= +1.3R
         if(progR >= InpTrailTriggerR && m15Atr > 0.0)
         {
            double trDist = InpTrailAtrMult * m15Atr;
            double trLvl  = (pt == POSITION_TYPE_BUY) ? (closedM15Close - trDist) : (closedM15Close + trDist);
            if((pt == POSITION_TYPE_BUY && trLvl > targetSL) || (pt == POSITION_TYPE_SELL && (targetSL <= 0 || trLvl < targetSL)))
               targetSL = trLvl;
         }

         targetSL = NormalizeDouble(MathRound(targetSL / tickSize) * tickSize, digits);
         bool improved = (pt == POSITION_TYPE_BUY) ? (targetSL > curSL + tickSize && targetSL <= tk.bid - stopDist)
                                                   : ((curSL <= 0 || targetSL < curSL - tickSize) && targetSL >= tk.ask + stopDist);
         if(improved)
         {
            if(m_trade.PositionModify(arr[i].ticket, targetSL, curTP))
            {
               arr[i].beMoved = true;
               dirty = true;
            }
         }
      }
      if(dirty) SaveState(arr, cnt);
   }
};

#endif
