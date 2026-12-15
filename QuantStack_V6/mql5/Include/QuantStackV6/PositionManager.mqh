//+------------------------------------------------------------------+
//|                                              PositionManager.mqh |
//|   [8] Breakeven (+1.0R), Closed-M15 ATR Trail & Time-Stop        |
//+------------------------------------------------------------------+
#ifndef __QS6_POSITION_MANAGER_MQH__
#define __QS6_POSITION_MANAGER_MQH__

#include <Trade\Trade.mqh>
#include "Config.mqh"
#include "Types.mqh"
#include "EventLogger.mqh"

class CPositionManager
{
private:
   string       m_symbol;
   CTrade       m_trade;
   datetime     m_lastIntrabarCheckSrv;
   CEventLogger m_ev;
   long         m_closedGroupIds[];

   string CleanField(const string raw) const
   {
      string s = raw;
      StringReplace(s, ";", ",");
      StringReplace(s, "\r", " ");
      StringReplace(s, "\n", " ");
      StringReplace(s, "\"", "'");
      return s;
   }

   bool HasOpenLayer1Sibling(const long groupId, const QS6PositionMeta &arr[], const int cnt) const
   {
      if(groupId <= 0) return false;
      for(int j = 0; j < cnt; j++)
      {
         if(arr[j].groupId == groupId && arr[j].layerIndex == 1 && PositionSelectByTicket(arr[j].ticket))
            return true;
      }
      return false;
   }

   void SaveState(const QS6PositionMeta &arr[], const int cnt) const
   {
      int fh = FileOpen(Qs6File("open_state.csv"), FILE_WRITE | FILE_CSV | FILE_ANSI, ';');
      if(fh == INVALID_HANDLE) return;
      FileWrite(fh, "ticket", "entry_utc", "entry_price", "init_sl_dist", "risk_money", "playbook",
                "be_moved", "bars_limit", "group_id", "layer_idx", "gear_mode",
                "entry_trigger", "entry_reason", "entry_slip_pips");
      for(int i = 0; i < cnt; i++)
      {
         FileWrite(fh, (long)arr[i].ticket, (long)arr[i].entryUtc, DoubleToString(arr[i].entryPrice, 3),
                   DoubleToString(arr[i].initSlDist, 4), DoubleToString(arr[i].riskMoney, 4),
                   CleanField(arr[i].playbook), arr[i].beMoved ? 1 : 0, arr[i].barsLimit,
                   (long)arr[i].groupId, arr[i].layerIndex, CleanField(arr[i].gearMode),
                   CleanField(arr[i].entryTrigger), CleanField(arr[i].entryReason),
                   DoubleToString(arr[i].entrySlipPips, 2));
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
      int fh = FileOpen(Qs6File("open_state.csv"), FILE_READ | FILE_CSV | FILE_ANSI, ';');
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
            string eTrig  = (!FileIsLineEnding(fh) && !FileIsEnding(fh)) ? FileReadString(fh) : "";
            string eRsn   = (!FileIsLineEnding(fh) && !FileIsEnding(fh)) ? FileReadString(fh) : "";
            double eSlip  = (!FileIsLineEnding(fh) && !FileIsEnding(fh)) ? StringToDouble(FileReadString(fh)) : 0.0;
            while(!FileIsLineEnding(fh) && !FileIsEnding(fh)) FileReadString(fh);
            if(PositionSelectByTicket(tkt))
            {
               QS6PositionMeta m;
               m.ticket = tkt; m.entryUtc = eUtc; m.entryPrice = ePx; m.initSlDist = slD;
               m.riskMoney = rMon; m.playbook = pb; m.beMoved = beM; m.barsLimit = bLim;
               m.groupId = grpId; m.layerIndex = lyrIdx;
               m.gearMode = gMode;
               m.entryTrigger = eTrig; m.entryReason = eRsn; m.entrySlipPips = eSlip;
               ArrayResize(arr, cnt + 1);
               arr[cnt++] = m;
            }
         }
         FileClose(fh);
      }

      // Recover any live positions matching our MagicNumber missing from state file
      SyncLivePositions(arr, cnt);
      SaveState(arr, cnt);
   }

   void SyncLivePositions(QS6PositionMeta &arr[], int &cnt) const
   {
      bool added = false;
      long srvOffset = 0;
      datetime gmtNow = TimeGMT();
      datetime srvNow = TimeCurrent();
      if(MQLInfoInteger(MQL_TESTER))
      {
         if(InpTesterServerUtcOffsetHrs >= -12 && InpTesterServerUtcOffsetHrs <= 12)
            srvOffset = (long)InpTesterServerUtcOffsetHrs * 3600;
         else
         {
            MqlDateTime dtS;
            TimeToStruct((datetime)((long)srvNow - 7200), dtS);
            bool usDst = (dtS.mon > 3 && dtS.mon < 11) || (dtS.mon == 3 && dtS.day >= 8) || (dtS.mon == 11 && dtS.day < 7);
            srvOffset = usDst ? 10800 : 7200;
         }
      }
      else if(gmtNow > 0 && srvNow > 0)
         srvOffset = (long)MathRound((double)((long)srvNow - (long)gmtNow) / 900.0) * 900;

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
            datetime posSrvTime = (datetime)PositionGetInteger(POSITION_TIME);
            m.entryUtc   = (datetime)((long)posSrvTime - srvOffset);
            m.entryPrice = PositionGetDouble(POSITION_PRICE_OPEN);
            double sl    = PositionGetDouble(POSITION_SL);
            double vol   = PositionGetDouble(POSITION_VOLUME);
            m.initSlDist = (sl > 0.0) ? MathAbs(m.entryPrice - sl) : 6.0;
            m.riskMoney  = NormalizeDouble(m.initSlDist * vol * Qs6SymbolContractMult(m_symbol), 2);
            if(m.riskMoney <= 0.0) m.riskMoney = 48.0;
            string posCmt = PositionGetString(POSITION_COMMENT);
            bool isTgSynced = (StringFind(posCmt, "QS6_TGL") == 0 ||
                               StringFind(posCmt, "QS6_TG_") == 0 ||
                               StringFind(posCmt, "TG_COPIER") >= 0);
            m.playbook   = isTgSynced ? "TG_SIGNAL_COPIER" : "PURE_EA_SYNCED";
            m.beMoved    = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) ? (sl >= m.entryPrice) : (sl > 0 && sl <= m.entryPrice);
            m.barsLimit  = isTgSynced ? 0 : InpPbBTimeStopBars;
            // Pair with sibling layer opened within +-300s so group BE protection links both layers
            long matchedGrp = (long)m.entryUtc;
            for(int j = 0; j < cnt; j++)
            {
               if(MathAbs((long)arr[j].entryUtc - (long)m.entryUtc) <= 300 && arr[j].groupId > 0)
               {
                  matchedGrp = arr[j].groupId;
                  break;
               }
            }
            m.groupId    = matchedGrp;
            if(StringFind(posCmt, "QS6_L4_") >= 0 || StringFind(posCmt, "QS6_TGL4") >= 0) m.layerIndex = 4;
            else if(StringFind(posCmt, "QS6_L3_") >= 0 || StringFind(posCmt, "QS6_TGL3") >= 0) m.layerIndex = 3;
            else if(StringFind(posCmt, "QS6_L2_") >= 0 || StringFind(posCmt, "QS6_TGL2") >= 0) m.layerIndex = 2;
            else m.layerIndex = 1;
            m.gearMode   = "TURBO";
            m.entryTrigger = posCmt;
            m.entryReason  = "Auto-synced live V6 position (" + posCmt + ")";
            ArrayResize(arr, cnt + 1);
            arr[cnt++] = m;
            added = true;
         }
      }
      if(added) SaveState(arr, cnt);
   }

   void RegisterNew(const ulong ticket, const datetime utcNow, const double entryPx, const double slDist,
                    const double riskMoney, const string playbook, QS6PositionMeta &arr[], int &cnt,
                    const long groupId = 0, const int layerIndex = 1, const string gearMode = "TURBO",
                    const string entryTrigger = "", const string entryReason = "",
                    const double entrySlipPips = 0.0) const
   {
      QS6PositionMeta m;
      m.ticket        = ticket;
      m.entryUtc      = utcNow;
      m.entryPrice    = entryPx;
      m.initSlDist    = slDist;
      m.riskMoney     = riskMoney;
      m.playbook      = playbook;
      m.beMoved       = false;
      m.barsLimit     = (playbook == "TG_SIGNAL_COPIER") ? 0 : ((StringFind(playbook, "PB_A") >= 0) ? InpPbATimeStopBars : InpPbBTimeStopBars);
      m.groupId       = (groupId > 0) ? groupId : (long)utcNow;
      m.layerIndex    = MathMax(1, layerIndex);
      m.gearMode      = gearMode;
      m.entryTrigger  = entryTrigger;
      m.entryReason   = entryReason;
      m.entrySlipPips = entrySlipPips;
      ArrayResize(arr, cnt + 1);
      arr[cnt++] = m;
      SaveState(arr, cnt);
   }

   bool ProtectGroupToBreakeven(const long groupId, QS6PositionMeta &arr[], int &cnt, const int closedLayerIdx = 1)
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
            PrintFormat("[QS6_AUTO_BE] Group TP hit -> L%d #%I64u SL+ moved to %.2f (+%.2fR)", arr[i].layerIndex, arr[i].ticket, beLvl, lockFrac);
            m_ev.LogSlProtected(TimeGMT(), arr[i].ticket, arr[i].groupId, arr[i].layerIndex, m_symbol,
                                (ptType == POSITION_TYPE_BUY ? "BUY" : "SELL"), arr[i].entryPrice, beLvl,
                                lockFrac, StringFormat("L%d_TP_AUTO_SL_PLUS", closedLayerIdx));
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

   int ModifyExternalGroupSlTp(const string dirFilter, const ENUM_ORDER_TYPE otype, const double newSlPrice,
                               const double tp1Pips, const double tp2Pips,
                               QS6PositionMeta &arr[], int &cnt, string &summaryOut,
                               const double zoneLow = 0.0, const double zoneHigh = 0.0,
                               const double tp2Price = 0.0, const bool followGroupTp = false,
                               const double tp1Price = 0.0, const bool isGroup1FixedProfile = false,
                               const double nominalSlPrice = 0.0)
   {
      summaryOut = "";
      int digits = (int)SymbolInfoInteger(m_symbol, SYMBOL_DIGITS);
      double tickSize = SymbolInfoDouble(m_symbol, SYMBOL_TRADE_TICK_SIZE);
      if(tickSize <= 0.0) tickSize = 0.01;
      double pt = SymbolInfoDouble(m_symbol, SYMBOL_POINT);
      double stopDist = (double)SymbolInfoInteger(m_symbol, SYMBOL_TRADE_STOPS_LEVEL) * pt + 2.0 * pt;
      double pip = Qs6SymbolPipSize(m_symbol);

      MqlTick tk;
      if(!SymbolInfoTick(m_symbol, tk) || tk.bid <= 0.0 || tk.ask <= 0.0) return 0;

      int modified = 0;
      for(int i = 0; i < cnt; i++)
      {
         if(!PositionSelectByTicket(arr[i].ticket)) continue;
         ENUM_POSITION_TYPE ptType = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
         bool matchDir = (dirFilter == "ALL") ||
                         (otype == ORDER_TYPE_BUY && ptType == POSITION_TYPE_BUY) ||
                         (otype == ORDER_TYPE_SELL && ptType == POSITION_TYPE_SELL);
         if(!matchDir) continue;
         if(arr[i].playbook != "TG_SIGNAL_COPIER") continue;

         double openPx = PositionGetDouble(POSITION_PRICE_OPEN);
         double curSL  = PositionGetDouble(POSITION_SL);
         double curTP  = PositionGetDouble(POSITION_TP);
         double vol    = PositionGetDouble(POSITION_VOLUME);

         double targetSL = curSL;
         if(newSlPrice > 0.0)
         {
            bool validSl = (ptType == POSITION_TYPE_BUY)
                           ? (newSlPrice < tk.bid - stopDist && (openPx - newSlPrice) / pip <= 250.0)
                           : (newSlPrice > tk.ask + stopDist && (newSlPrice - openPx) / pip <= 250.0);
            if(validSl)
               targetSL = NormalizeDouble(MathRound(newSlPrice / tickSize) * tickSize, digits);
         }

         double targetTP = curTP;
         if(isGroup1FixedProfile)
         {
            double g1TpPips = 60.0;
            if(arr[i].layerIndex == 2)
            {
               double refSlDist = (nominalSlPrice > 0.0)
                                  ? MathAbs(openPx - nominalSlPrice)
                                  : ((targetSL > 0.0) ? MathAbs(openPx - targetSL) : (50.0 * pip));
               g1TpPips = MathMax(15.0, refSlDist / pip);
            }
            else if(arr[i].layerIndex == 3)
            {
               g1TpPips = 80.0;
            }
            else if(arr[i].layerIndex >= 4)
            {
               g1TpPips = 100.0;
            }
            double rawTp = (ptType == POSITION_TYPE_BUY) ? (openPx + g1TpPips * pip) : (openPx - g1TpPips * pip);
            rawTp = NormalizeDouble(MathRound(rawTp / tickSize) * tickSize, digits);
            bool validTp = (ptType == POSITION_TYPE_BUY)
                           ? (rawTp >= tk.ask + stopDist && rawTp >= openPx + 10.0 * pip)
                           : (rawTp <= tk.bid - stopDist && rawTp <= openPx - 10.0 * pip);
            if(validTp) targetTP = rawTp;
         }
         else
         {
            double candMidTp = (tp1Price > 0.0 && tp2Price > 0.0) ? (0.5 * (tp1Price + tp2Price)) : ((tp1Price > 0.0) ? tp1Price : tp2Price);
            double chosenTpPx = (arr[i].layerIndex <= 2)
                                ? ((tp1Price > 0.0) ? tp1Price : tp2Price)
                                : ((arr[i].layerIndex == 3) ? candMidTp : ((tp2Price > 0.0) ? tp2Price : tp1Price));
            if(followGroupTp && chosenTpPx > 0.0)
            {
               double rawTp = NormalizeDouble(MathRound(chosenTpPx / tickSize) * tickSize, digits);
               bool validTp = (ptType == POSITION_TYPE_BUY)
                              ? (rawTp >= tk.ask + stopDist && rawTp >= openPx + 10.0 * pip)
                              : (rawTp <= tk.bid - stopDist && rawTp <= openPx - 10.0 * pip);
               if(validTp) targetTP = rawTp;
            }
            else if(tp1Pips > 0.0 || tp2Pips > 0.0)
            {
               double useTpPips = followGroupTp
                                ? ((arr[i].layerIndex <= 2)
                                   ? ((tp1Pips >= 15.0) ? tp1Pips : ((tp2Pips >= 15.0) ? tp2Pips : 60.0))
                                   : ((tp2Pips >= 15.0) ? tp2Pips : ((tp1Pips >= 15.0) ? tp1Pips : 100.0)))
                                : ((arr[i].layerIndex <= 1) ? 100.0
                                 : (arr[i].layerIndex == 2) ? 80.0
                                 : (arr[i].layerIndex == 3) ? 70.0 : 60.0);
               double tpAnchorPx = openPx;
               if(!followGroupTp && zoneLow > 0.0 && zoneHigh > 0.0)
                  tpAnchorPx = (ptType == POSITION_TYPE_BUY) ? zoneLow : zoneHigh;
               double rawTp = (ptType == POSITION_TYPE_BUY) ? (tpAnchorPx + useTpPips * pip) : (tpAnchorPx - useTpPips * pip);
               if(!followGroupTp)
               {
                  double curSlDist = (targetSL > 0.0) ? MathAbs(openPx - targetSL) : 0.0;
                  double tpDistFromOpen = (ptType == POSITION_TYPE_BUY) ? (rawTp - openPx) : (openPx - rawTp);
                  if(curSlDist > 0.0 && tpDistFromOpen < curSlDist)
                     rawTp = (ptType == POSITION_TYPE_BUY) ? (openPx + curSlDist) : (openPx - curSlDist);
               }
               rawTp = NormalizeDouble(MathRound(rawTp / tickSize) * tickSize, digits);
               bool validTp = (ptType == POSITION_TYPE_BUY)
                              ? (rawTp >= tk.ask + stopDist && rawTp >= openPx + 10.0 * pip)
                              : (rawTp <= tk.bid - stopDist && rawTp <= openPx - 10.0 * pip);
               if(validTp) targetTP = rawTp;
            }
         }

         if(MathAbs(targetSL - curSL) >= tickSize || MathAbs(targetTP - curTP) >= tickSize)
         {
            if(m_trade.PositionModify(arr[i].ticket, targetSL, targetTP))
            {
               if(targetSL > 0.0 && MathAbs(openPx - targetSL) > 0.10)
               {
                  arr[i].initSlDist = MathAbs(openPx - targetSL);
                  arr[i].riskMoney  = NormalizeDouble(arr[i].initSlDist * vol * Qs6SymbolContractMult(m_symbol), 2);
               }
               modified++;
               if(StringLen(summaryOut) > 0) summaryOut += " | ";
               summaryOut += StringFormat("L%d #%I64u SL=%.2f TP=%.2f", arr[i].layerIndex, arr[i].ticket, targetSL, targetTP);
            }
         }
      }
      if(modified > 0) SaveState(arr, cnt);
      return modified;
   }

   bool FindLatestExternalGroup(const string dirFilter, const ENUM_ORDER_TYPE otype,
                                const QS6PositionMeta &arr[], const int cnt,
                                long &groupIdOut, double &l1EntryPxOut) const
   {
      groupIdOut = 0;
      l1EntryPxOut = 0.0;
      datetime latestUtc = 0;
      for(int i = cnt - 1; i >= 0; i--)
      {
         if(arr[i].playbook != "TG_SIGNAL_COPIER") continue;
         if(!PositionSelectByTicket(arr[i].ticket)) continue;
         ENUM_POSITION_TYPE ptType = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
         bool matchDir = (dirFilter == "ALL") ||
                         (otype == ORDER_TYPE_BUY && ptType == POSITION_TYPE_BUY) ||
                         (otype == ORDER_TYPE_SELL && ptType == POSITION_TYPE_SELL);
         if(!matchDir) continue;
         if(arr[i].entryUtc >= latestUtc)
         {
            latestUtc    = arr[i].entryUtc;
            groupIdOut   = arr[i].groupId;
            l1EntryPxOut = PositionGetDouble(POSITION_PRICE_OPEN);
         }
      }
      return (groupIdOut > 0);
   }

   void MarkGroupClosed(const long groupId)
   {
      if(groupId <= 0) return;
      if(HasGroupClosed(groupId)) return;
      int n = ArraySize(m_closedGroupIds);
      if(n >= 64)
      {
         for(int i = 1; i < n; i++) m_closedGroupIds[i - 1] = m_closedGroupIds[i];
         m_closedGroupIds[n - 1] = groupId;
      }
      else
      {
         ArrayResize(m_closedGroupIds, n + 1);
         m_closedGroupIds[n] = groupId;
      }
   }

   bool HasGroupClosed(const long groupId) const
   {
      if(groupId <= 0) return false;
      int n = ArraySize(m_closedGroupIds);
      for(int i = 0; i < n; i++)
         if(m_closedGroupIds[i] == groupId) return true;
      return false;
   }

   int CloseMarketEntryForGroupBE(QS6PositionMeta &arr[], int &cnt, string &summaryOut,
                                  const string onlyPlaybook = "TG_SIGNAL_COPIER")
   {
      summaryOut = "";
      SyncLivePositions(arr, cnt);
      PruneClosed(arr, cnt);
      double pip = Qs6SymbolPipSize(m_symbol);

      MqlTick tk;
      if(!SymbolInfoTick(m_symbol, tk) || tk.bid <= 0.0 || tk.ask <= 0.0) return 0;

      int closed = 0;
      for(int i = 0; i < cnt; i++)
      {
         if(StringLen(onlyPlaybook) > 0 && arr[i].playbook != onlyPlaybook) continue;
         // If any layer in this group has already closed/TP'd before SET_BE, do NOT close another layer (BE only)
         if(HasGroupClosed(arr[i].groupId)) continue;
         if(arr[i].layerIndex != 1) continue;
         if(StringFind(arr[i].entryTrigger, "TG_LIMIT_") >= 0) continue;
         if(!PositionSelectByTicket(arr[i].ticket)) continue;
         string posCmt = PositionGetString(POSITION_COMMENT);
         if(StringFind(posCmt, "QS6_LIM") >= 0) continue;

         ENUM_POSITION_TYPE ptType = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
         double openPx = PositionGetDouble(POSITION_PRICE_OPEN);
         double vol    = PositionGetDouble(POSITION_VOLUME);
         double refPx  = (ptType == POSITION_TYPE_BUY) ? tk.bid : tk.ask;
         double profPips = (ptType == POSITION_TYPE_BUY) ? ((refPx - openPx) / pip) : ((openPx - refPx) / pip);
         double netFloat = PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
         if(profPips < 8.0 || netFloat <= 0.0) continue;

         if(m_trade.PositionClose(arr[i].ticket))
         {
            closed++;
            if(StringLen(summaryOut) > 0) summaryOut += " | ";
            summaryOut += StringFormat("L1 #%I64u (%.2fL, %+.1fp)", arr[i].ticket, vol, profPips);
         }
      }
      if(closed > 0) PruneClosed(arr, cnt);
      return closed;
   }

   int ProtectAllProfitableToBE(const double lockPips, QS6PositionMeta &arr[], int &cnt, string &summaryOut,
                                const string onlyPlaybook = "", const bool allowExactBe = false)
   {
      summaryOut = "";
      SyncLivePositions(arr, cnt);
      PruneClosed(arr, cnt);
      int digits = (int)SymbolInfoInteger(m_symbol, SYMBOL_DIGITS);
      double tickSize = SymbolInfoDouble(m_symbol, SYMBOL_TRADE_TICK_SIZE);
      if(tickSize <= 0.0) tickSize = 0.01;
      double pt = SymbolInfoDouble(m_symbol, SYMBOL_POINT);
      double stopDist = (double)SymbolInfoInteger(m_symbol, SYMBOL_TRADE_STOPS_LEVEL) * pt + 2.0 * pt;
      double pip = Qs6SymbolPipSize(m_symbol);

      MqlTick tk;
      if(!SymbolInfoTick(m_symbol, tk) || tk.bid <= 0.0 || tk.ask <= 0.0) return 0;

      int moved = 0;
      for(int i = 0; i < cnt; i++)
      {
         if(StringLen(onlyPlaybook) > 0 && arr[i].playbook != onlyPlaybook) continue;
         if(!PositionSelectByTicket(arr[i].ticket)) continue;
         ENUM_POSITION_TYPE ptType = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
         double openPx = PositionGetDouble(POSITION_PRICE_OPEN);
         double curSL  = PositionGetDouble(POSITION_SL);
         double curTP  = PositionGetDouble(POSITION_TP);
         double refPx  = (ptType == POSITION_TYPE_BUY) ? tk.bid : tk.ask;
         double profPips = (ptType == POSITION_TYPE_BUY) ? ((refPx - openPx) / pip) : ((openPx - refPx) / pip);

         double effLockPips = -1.0;
         if(profPips >= lockPips + 13.0)
            effLockPips = lockPips;
         else if(allowExactBe && profPips >= 12.0)
            effLockPips = 5.0;
         else
            continue;

         double beLvl = (ptType == POSITION_TYPE_BUY) ? (openPx + effLockPips * pip) : (openPx - effLockPips * pip);
         beLvl = NormalizeDouble(MathRound(beLvl / tickSize) * tickSize, digits);
         bool improved = (ptType == POSITION_TYPE_BUY)
                         ? (beLvl > curSL + tickSize && beLvl <= tk.bid - stopDist)
                         : ((curSL <= 0.0 || beLvl < curSL - tickSize) && beLvl >= tk.ask + stopDist);
         if(improved && m_trade.PositionModify(arr[i].ticket, beLvl, curTP))
         {
            arr[i].beMoved = true;
            moved++;
            if(StringLen(summaryOut) > 0) summaryOut += " | ";
            summaryOut += StringFormat("#%I64u SL+=%.2f", arr[i].ticket, beLvl);
            double slD = MathMax(0.10, arr[i].initSlDist);
            m_ev.LogSlProtected(TimeGMT(), arr[i].ticket, arr[i].groupId, arr[i].layerIndex, m_symbol,
                                (ptType == POSITION_TYPE_BUY ? "BUY" : "SELL"), openPx, beLvl,
                                (effLockPips * pip) / slD, "CMD_SET_BE");
         }
      }
      if(moved > 0) SaveState(arr, cnt);
      return moved;
   }

   int CancelAllPendingOrders(const string reasonTag)
   {
      int cancelled = 0;
      for(int i = OrdersTotal() - 1; i >= 0; i--)
      {
         ulong otkt = OrderGetTicket(i);
         if(otkt == 0 || !OrderSelect(otkt)) continue;
         if((ulong)OrderGetInteger(ORDER_MAGIC) != InpMagicNumber) continue;
         if(OrderGetString(ORDER_SYMBOL) != m_symbol) continue;
         if(m_trade.OrderDelete(otkt))
            cancelled++;
      }
      if(cancelled > 0)
         PrintFormat("[QS6_PENDING] %s -> cancelled %d pending orders", reasonTag, cancelled);
      return cancelled;
   }

   int CancelPendingOrdersByGroup(const long groupId, const string reasonTag)
   {
      if(groupId <= 0) return 0;
      string tag = "_" + IntegerToString(groupId);
      int cancelled = 0;
      for(int i = OrdersTotal() - 1; i >= 0; i--)
      {
         ulong otkt = OrderGetTicket(i);
         if(otkt == 0 || !OrderSelect(otkt)) continue;
         if((ulong)OrderGetInteger(ORDER_MAGIC) != InpMagicNumber) continue;
         if(OrderGetString(ORDER_SYMBOL) != m_symbol) continue;
         string oc = OrderGetString(ORDER_COMMENT);
         if(StringFind(oc, tag) < 0) continue;
         if(m_trade.OrderDelete(otkt))
            cancelled++;
      }
      if(cancelled > 0)
         PrintFormat("[QS6_PENDING] %s (group %I64d) -> cancelled %d pending orders", reasonTag, groupId, cancelled);
      return cancelled;
   }

   int HoldExternalCopierPositions(const double bufferPips, QS6PositionMeta &arr[], int &cnt, string &summaryOut)
   {
      summaryOut = "";
      int held = 0;
      int digits = (int)SymbolInfoInteger(m_symbol, SYMBOL_DIGITS);
      double pt  = SymbolInfoDouble(m_symbol, SYMBOL_POINT);
      double tickSz = SymbolInfoDouble(m_symbol, SYMBOL_TRADE_TICK_SIZE);
      if(tickSz <= 0.0) tickSz = pt;
      double pip = Qs6SymbolPipSize(m_symbol);
      double bufDist = MathMax(10.0, bufferPips) * pip;
      double stopLvl = (double)SymbolInfoInteger(m_symbol, SYMBOL_TRADE_STOPS_LEVEL) * pt + 2.0 * pt;

      MqlTick tk;
      if(!SymbolInfoTick(m_symbol, tk)) return 0;

      for(int i = PositionsTotal() - 1; i >= 0; i--)
      {
         ulong tkt = PositionGetTicket(i);
         if(tkt == 0 || !PositionSelectByTicket(tkt)) continue;
         if((ulong)PositionGetInteger(POSITION_MAGIC) != InpMagicNumber) continue;
         if(PositionGetString(POSITION_SYMBOL) != m_symbol) continue;

         int mIdx = -1;
         for(int j = 0; j < cnt; j++)
            if(arr[j].ticket == tkt) { mIdx = j; break; }
         if(mIdx < 0 || arr[mIdx].playbook != "TG_SIGNAL_COPIER") continue;

         ENUM_POSITION_TYPE ptType = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
         double openPx = PositionGetDouble(POSITION_PRICE_OPEN);
         double curSl  = PositionGetDouble(POSITION_SL);
         double curTp  = PositionGetDouble(POSITION_TP);

         // Never widen SL if position is already protected in profit (BE / SL+)
         if(arr[mIdx].beMoved) continue;
         if(ptType == POSITION_TYPE_BUY  && curSl > 0.0 && curSl >= openPx) continue;
         if(ptType == POSITION_TYPE_SELL && curSl > 0.0 && curSl <= openPx) continue;

         double baseDist = (arr[mIdx].initSlDist > 0.0) ? arr[mIdx].initSlDist : (50.0 * pip);
         double maxDist  = MathMin(150.0 * pip, MathMax(baseDist + bufDist, 80.0 * pip));

         double targetSl = curSl;
         if(ptType == POSITION_TYPE_BUY)
         {
            double baseSl = (curSl > 0.0) ? curSl : (openPx - baseDist);
            double floorSl = openPx - maxDist;
            targetSl = MathMax(floorSl, baseSl - bufDist);
            targetSl = NormalizeDouble(MathRound(targetSl / tickSz) * tickSz, digits);
            if(targetSl > tk.bid - stopLvl) targetSl = NormalizeDouble(MathFloor((tk.bid - stopLvl) / tickSz) * tickSz, digits);
            if(curSl > 0.0 && targetSl >= curSl - tickSz) continue;
         }
         else
         {
            double baseSl = (curSl > 0.0) ? curSl : (openPx + baseDist);
            double ceilSl = openPx + maxDist;
            targetSl = MathMin(ceilSl, baseSl + bufDist);
            targetSl = NormalizeDouble(MathRound(targetSl / tickSz) * tickSz, digits);
            if(targetSl < tk.ask + stopLvl) targetSl = NormalizeDouble(MathCeil((tk.ask + stopLvl) / tickSz) * tickSz, digits);
            if(curSl > 0.0 && targetSl <= curSl + tickSz) continue;
         }

         if(m_trade.PositionModify(tkt, targetSl, curTp))
         {
            held++;
            if(StringLen(summaryOut) > 0) summaryOut += ", ";
            summaryOut += StringFormat("L%d #%I64u SL->%.2f", arr[mIdx].layerIndex, tkt, targetSl);
         }
      }

      // Also widen pending TG_SIGNAL_COPIER zone limit orders so they don't get invalid/tighter SL
      for(int i = OrdersTotal() - 1; i >= 0; i--)
      {
         ulong otkt = OrderGetTicket(i);
         if(otkt == 0 || !OrderSelect(otkt)) continue;
         if((ulong)OrderGetInteger(ORDER_MAGIC) != InpMagicNumber) continue;
         if(OrderGetString(ORDER_SYMBOL) != m_symbol) continue;
         string oc = OrderGetString(ORDER_COMMENT);
         if(StringFind(oc, "QS6_TGL") != 0) continue;

         ENUM_ORDER_TYPE ot = (ENUM_ORDER_TYPE)OrderGetInteger(ORDER_TYPE);
         double oPx = OrderGetDouble(ORDER_PRICE_OPEN);
         double oSl = OrderGetDouble(ORDER_SL);
         double oTp = OrderGetDouble(ORDER_TP);
         if(oSl <= 0.0) continue;

         double maxDist = MathMin(150.0 * pip, MathMax(MathAbs(oPx - oSl) + bufDist, 80.0 * pip));
         double newSl = oSl;
         if(ot == ORDER_TYPE_BUY_LIMIT || ot == ORDER_TYPE_BUY_STOP)
         {
            newSl = MathMax(oPx - maxDist, oSl - bufDist);
            newSl = NormalizeDouble(MathRound(newSl / tickSz) * tickSz, digits);
            if(newSl >= oSl - tickSz) continue;
         }
         else if(ot == ORDER_TYPE_SELL_LIMIT || ot == ORDER_TYPE_SELL_STOP)
         {
            newSl = MathMin(oPx + maxDist, oSl + bufDist);
            newSl = NormalizeDouble(MathRound(newSl / tickSz) * tickSz, digits);
            if(newSl <= oSl + tickSz) continue;
         }
         else continue;

         if(m_trade.OrderModify(otkt, oPx, newSl, oTp, ORDER_TIME_GTC, 0))
            held++;
      }
      return held;
   }

   int CloseAllPositions(const string reasonTag, QS6PositionMeta &arr[], int &cnt, const string onlyPlaybook = "")
   {
      int closed = 0;
      for(int i = PositionsTotal() - 1; i >= 0; i--)
      {
         ulong tkt = PositionGetTicket(i);
         if(tkt == 0 || !PositionSelectByTicket(tkt)) continue;
         if((ulong)PositionGetInteger(POSITION_MAGIC) != InpMagicNumber) continue;
         if(PositionGetString(POSITION_SYMBOL) != m_symbol) continue;
         if(StringLen(onlyPlaybook) > 0)
         {
            bool matchPb = false;
            for(int j = 0; j < cnt; j++)
            {
               if(arr[j].ticket == tkt && arr[j].playbook == onlyPlaybook)
               {
                  matchPb = true;
                  break;
               }
            }
            if(!matchPb) continue;
         }
         if(m_trade.PositionClose(tkt))
            closed++;
      }
      if(StringLen(onlyPlaybook) == 0 || onlyPlaybook == "TG_SIGNAL_COPIER")
         CancelAllPendingOrders(reasonTag);
      if(closed > 0)
      {
         PruneClosed(arr, cnt);
         PrintFormat("[QS6_HARVEST] %s -> closed %d open positions", reasonTag, closed);
      }
      return closed;
   }

   void ManageIntrabarFastProtection(const double sigAtr, QS6PositionMeta &arr[], int &cnt)
   {
      if(!InpEnableIntrabarFastBE) return;
      datetime srvNow = TimeCurrent();
      int fastThrottleSec = (InpPureEaNearTpBePips > 0.0) ? 1 : 5;
      if(srvNow > 0 && m_lastIntrabarCheckSrv > 0 && (srvNow - m_lastIntrabarCheckSrv) < fastThrottleSec)
         return;
      m_lastIntrabarCheckSrv = srvNow;
      SyncLivePositions(arr, cnt);
      PruneClosed(arr, cnt);
      if(cnt <= 0) return;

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
         bool deferL2Be = (InpAutoBeL2OnL1Tp && arr[i].layerIndex == 2 && HasOpenLayer1Sibling(arr[i].groupId, arr, cnt));
         if(!PositionSelectByTicket(arr[i].ticket)) continue;
         ENUM_POSITION_TYPE ptType = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
         double curSL = PositionGetDouble(POSITION_SL);
         double curTP = PositionGetDouble(POSITION_TP);
         double pip   = Qs6SymbolPipSize(m_symbol);
         double slD   = MathMax(pip, arr[i].initSlDist);
         double refPx = (ptType == POSITION_TYPE_BUY) ? tk.bid : tk.ask;

         double progR = (ptType == POSITION_TYPE_BUY) ? ((refPx - arr[i].entryPrice) / slD)
                                                      : ((arr[i].entryPrice - refPx) / slD);
         double progPips = (ptType == POSITION_TYPE_BUY) ? ((refPx - arr[i].entryPrice) / pip)
                                                         : ((arr[i].entryPrice - refPx) / pip);
         double targetSL = curSL;
         bool tgSmartBeTriggered = false;
         bool pureNearTpBeTriggered = false;

         // Smart BE specifically for Telegram Copier signals (+55 pips -> lock +15 pips, avoids premature clipping)
         if(arr[i].playbook == "TG_SIGNAL_COPIER" && !arr[i].beMoved && progPips >= 55.0)
         {
            double lockDist = 15.0 * pip;
            double tgBeLvl = (ptType == POSITION_TYPE_BUY) ? (arr[i].entryPrice + lockDist)
                                                           : (arr[i].entryPrice - lockDist);
            if((ptType == POSITION_TYPE_BUY && tgBeLvl > targetSL) ||
               (ptType == POSITION_TYPE_SELL && (targetSL <= 0 || tgBeLvl < targetSL)))
            {
               targetSL = tgBeLvl;
               tgSmartBeTriggered = true;
            }
         }

         // Near-TP auto-BE specifically for Pure EA (<= InpPureEaNearTpBePips to TP -> lock +InpPureEaBeLockPips)
         if(arr[i].playbook != "TG_SIGNAL_COPIER" && !deferL2Be && !arr[i].beMoved &&
            InpPureEaNearTpBePips > 0.0 && curTP > 0.0)
         {
            double remToTpPips = (ptType == POSITION_TYPE_BUY) ? ((curTP - refPx) / pip)
                                                               : ((refPx - curTP) / pip);
            double lockP = MathMax(0.0, InpPureEaBeLockPips);
            if(progPips > lockP && remToTpPips <= InpPureEaNearTpBePips)
            {
               double nearBeLvl = (ptType == POSITION_TYPE_BUY) ? (arr[i].entryPrice + lockP * pip)
                                                                : (arr[i].entryPrice - lockP * pip);
               if((ptType == POSITION_TYPE_BUY && nearBeLvl > targetSL) ||
                  (ptType == POSITION_TYPE_SELL && (targetSL <= 0 || nearBeLvl < targetSL)))
               {
                  targetSL = nearBeLvl;
                  pureNearTpBeTriggered = true;
               }
            }
         }

         if(arr[i].playbook != "TG_SIGNAL_COPIER" && !deferL2Be && !arr[i].beMoved && progR >= InpBreakevenTriggerR)
         {
            double beLvl = (ptType == POSITION_TYPE_BUY) ? (arr[i].entryPrice + InpBreakevenLockFrac * slD)
                                                         : (arr[i].entryPrice - InpBreakevenLockFrac * slD);
            if((ptType == POSITION_TYPE_BUY && beLvl > targetSL) ||
               (ptType == POSITION_TYPE_SELL && (targetSL <= 0 || beLvl < targetSL)))
               targetSL = beLvl;
         }

         if(arr[i].playbook != "TG_SIGNAL_COPIER" && progR >= InpTrailTriggerR && sigAtr > 0.0)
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
            bool wasUnprotected = !arr[i].beMoved;
            arr[i].beMoved = true;
            dirty = true;
            if(wasUnprotected)
            {
               double lockR = (ptType == POSITION_TYPE_BUY) ? ((targetSL - arr[i].entryPrice) / slD)
                                                            : ((arr[i].entryPrice - targetSL) / slD);
               string beTag = tgSmartBeTriggered ? "TG_SMART_BE_40P"
                            : (pureNearTpBeTriggered ? "PURE_EA_NEAR_TP_BE"
                            : (progR >= InpTrailTriggerR ? "ATR_TRAIL_SL_PLUS" : "INTRABAR_BE_LOCK"));
               m_ev.LogSlProtected(TimeGMT(), arr[i].ticket, arr[i].groupId, arr[i].layerIndex, m_symbol,
                                   (ptType == POSITION_TYPE_BUY ? "BUY" : "SELL"), arr[i].entryPrice, targetSL,
                                   lockR, beTag);
            }
         }
      }
      if(dirty) SaveState(arr, cnt);
   }

   void ManageOnClosedM15Bar(const datetime utcNow, const double closedM15Close, const double m15Atr,
                             QS6PositionMeta &arr[], int &cnt)
   {
      SyncLivePositions(arr, cnt);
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
         bool deferL2Be = (InpAutoBeL2OnL1Tp && arr[i].layerIndex == 2 && HasOpenLayer1Sibling(arr[i].groupId, arr, cnt));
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

         // 1. Vertical Time-Stop (never force-close a risk-free runner already locked at SL+)
         if(arr[i].barsLimit > 0 && !arr[i].beMoved && barsHeld >= arr[i].barsLimit && progR < InpTimeStopMinProgressR)
         {
            if(m_trade.PositionClose(arr[i].ticket))
               dirty = true;
            continue;
         }

         double targetSL = curSL;
         // 2. Breakeven >= +1.0R (Pure EA only; TG Copier uses Smart BE / manual BE)
         if(arr[i].playbook != "TG_SIGNAL_COPIER" && !deferL2Be && !arr[i].beMoved && progR >= InpBreakevenTriggerR)
         {
            double beLvl = (pt == POSITION_TYPE_BUY) ? (arr[i].entryPrice + InpBreakevenLockFrac * slD)
                                                     : (arr[i].entryPrice - InpBreakevenLockFrac * slD);
            if((pt == POSITION_TYPE_BUY && beLvl > targetSL) || (pt == POSITION_TYPE_SELL && (targetSL <= 0 || beLvl < targetSL)))
               targetSL = beLvl;
         }

         // 3. Closed-M15 ATR Trailing >= +1.3R (Pure EA only)
         if(arr[i].playbook != "TG_SIGNAL_COPIER" && progR >= InpTrailTriggerR && m15Atr > 0.0)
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
