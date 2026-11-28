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
   string m_symbol;
   CTrade m_trade;

   void SaveState(const QS6PositionMeta &arr[], const int cnt) const
   {
      int fh = FileOpen("qs6_open_state.csv", FILE_WRITE | FILE_CSV | FILE_ANSI, ';');
      if(fh == INVALID_HANDLE) return;
      FileWrite(fh, "ticket", "entry_utc", "entry_price", "init_sl_dist", "risk_money", "playbook", "be_moved", "bars_limit");
      for(int i = 0; i < cnt; i++)
      {
         FileWrite(fh, (long)arr[i].ticket, (long)arr[i].entryUtc, DoubleToString(arr[i].entryPrice, 3),
                   DoubleToString(arr[i].initSlDist, 4), DoubleToString(arr[i].riskMoney, 4),
                   arr[i].playbook, arr[i].beMoved ? 1 : 0, arr[i].barsLimit);
      }
      FileClose(fh);
   }

public:
   void Init(const string sym)
   {
      m_symbol = sym;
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
            if(header) { header = false; for(int k=0;k<7 && !FileIsLineEnding(fh);k++) FileReadString(fh); continue; }
            if(c0 == "") continue;
            ulong tkt = (ulong)StringToInteger(c0);
            datetime eUtc = (datetime)StringToInteger(FileReadString(fh));
            double ePx    = StringToDouble(FileReadString(fh));
            double slD    = StringToDouble(FileReadString(fh));
            double rMon   = StringToDouble(FileReadString(fh));
            string pb     = FileReadString(fh);
            bool beM      = (StringToInteger(FileReadString(fh)) > 0);
            int bLim      = (int)StringToInteger(FileReadString(fh));
            if(PositionSelectByTicket(tkt))
            {
               QS6PositionMeta m;
               m.ticket = tkt; m.entryUtc = eUtc; m.entryPrice = ePx; m.initSlDist = slD;
               m.riskMoney = rMon; m.playbook = pb; m.beMoved = beM; m.barsLimit = bLim;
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
            ArrayResize(arr, cnt + 1);
            arr[cnt++] = m;
         }
      }
      SaveState(arr, cnt);
   }

   void RegisterNew(const ulong ticket, const datetime utcNow, const double entryPx, const double slDist,
                    const double riskMoney, const string playbook, QS6PositionMeta &arr[], int &cnt) const
   {
      QS6PositionMeta m;
      m.ticket     = ticket;
      m.entryUtc   = utcNow;
      m.entryPrice = entryPx;
      m.initSlDist = slDist;
      m.riskMoney  = riskMoney;
      m.playbook   = playbook;
      m.beMoved    = false;
      m.barsLimit  = (playbook == "PB_A_SESSION_BREAKOUT" || playbook == "PB_D_MOMENTUM_IMPULSE") ? InpPbATimeStopBars : InpPbBTimeStopBars;
      ArrayResize(arr, cnt + 1);
      arr[cnt++] = m;
      SaveState(arr, cnt);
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
         int barsHeld = (int)((utcNow - arr[i].entryUtc) / 900);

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
