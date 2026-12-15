//+------------------------------------------------------------------+
//|                                              ExecutionEngine.mqh |
//|   [9] Pre-Trade Checks, Filling Mode & Server-Side SL/TP Routing |
//+------------------------------------------------------------------+
#ifndef __QS6_EXECUTION_ENGINE_MQH__
#define __QS6_EXECUTION_ENGINE_MQH__

#include <Trade\Trade.mqh>
#include "Config.mqh"
#include "Types.mqh"

class CExecutionEngine
{
private:
   string m_symbol;
   CTrade m_trade;

   void ConfigureFilling()
   {
      long fm = SymbolInfoInteger(m_symbol, SYMBOL_FILLING_MODE);
      if((fm & SYMBOL_FILLING_FOK) != 0)      m_trade.SetTypeFilling(ORDER_FILLING_FOK);
      else if((fm & SYMBOL_FILLING_IOC) != 0) m_trade.SetTypeFilling(ORDER_FILLING_IOC);
      else                                    m_trade.SetTypeFilling(ORDER_FILLING_RETURN);
   }

   bool IsTicketInList(const ulong t, const ulong &arr[], const int cnt) const
   {
      if(t == 0) return false;
      for(int i = 0; i < cnt; i++)
      {
         if(arr[i] == t) return true;
      }
      return false;
   }

   bool IsTransientRetcode(const uint rc) const
   {
      return (rc == TRADE_RETCODE_REQUOTE ||
              rc == TRADE_RETCODE_PRICE_CHANGED ||
              rc == TRADE_RETCODE_PRICE_OFF ||
              rc == TRADE_RETCODE_TIMEOUT ||
              rc == TRADE_RETCODE_CONNECTION);
   }

   double m_lastSlipPips;

public:
   void Init(const string sym)
   {
      m_symbol = sym;
      m_lastSlipPips = 0.0;
      m_trade.SetExpertMagicNumber(InpMagicNumber);
      m_trade.SetDeviationInPoints(InpSlippagePoints);
      ConfigureFilling();
   }

   double LastSlippagePips() const { return m_lastSlipPips; }

   bool ExecuteOrderLayer(const QS6SignalCandidate &sig, const double lot, const double tpPipsOverride,
                          const int layerIdx, const int totalLayers, const ulong excludeTicket,
                          ulong &ticketOut, double &fillPriceOut, double &slDistOut, string &errOut,
                          const double slPriceOverride = 0.0, const double tpPriceOverride = 0.0,
                          const bool exactTp = false)
   {
      ticketOut = 0;
      fillPriceOut = 0.0;
      slDistOut = 0.0;

      if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) || !MQLInfoInteger(MQL_TRADE_ALLOWED))
      { errOut = "TRADE_NOT_ALLOWED"; return false; }

      MqlTick tk;
      if(!SymbolInfoTick(m_symbol, tk) || tk.ask <= 0.0 || tk.bid <= 0.0 || tk.ask < tk.bid)
      { errOut = "INVALID_TICK"; return false; }

      int    digits   = (int)SymbolInfoInteger(m_symbol, SYMBOL_DIGITS);
      double pt       = SymbolInfoDouble(m_symbol, SYMBOL_POINT);
      double tickSz   = SymbolInfoDouble(m_symbol, SYMBOL_TRADE_TICK_SIZE);
      if(tickSz <= 0.0) tickSz = pt;
      double stopDist = (double)SymbolInfoInteger(m_symbol, SYMBOL_TRADE_STOPS_LEVEL) * pt + 2.0 * pt;

      double pip    = Qs6SymbolPipSize(m_symbol);
      double entryP = (sig.orderType == ORDER_TYPE_BUY) ? tk.ask : tk.bid;
      double slDist = sig.slPips * pip;
      double tpDist = ((tpPipsOverride > 0.0) ? tpPipsOverride : sig.tpPips) * pip;
      if(!exactTp && slDist > 0.0 && tpDist < slDist) tpDist = slDist;

      double slP = (slPriceOverride > 0.0) ? slPriceOverride : ((sig.orderType == ORDER_TYPE_BUY) ? (entryP - slDist) : (entryP + slDist));
      double tpP = (tpPriceOverride > 0.0) ? tpPriceOverride : ((sig.orderType == ORDER_TYPE_BUY) ? (entryP + tpDist) : (entryP - tpDist));
      slP = NormalizeDouble(MathRound(slP / tickSz) * tickSz, digits);
      tpP = NormalizeDouble(MathRound(tpP / tickSz) * tickSz, digits);

      bool stopsOk = (sig.orderType == ORDER_TYPE_BUY)
                     ? (slP > 0 && slP <= tk.bid - stopDist && tpP >= tk.ask + stopDist)
                     : (tpP > 0 && slP >= tk.ask + stopDist && tpP <= tk.bid - stopDist);
      if(!stopsOk) { errOut = "STOPS_LEVEL_VIOLATION"; return false; }

      double reqMargin = 0.0;
      if(!OrderCalcMargin(sig.orderType, m_symbol, lot, entryP, reqMargin) ||
         AccountInfoDouble(ACCOUNT_MARGIN_FREE) <= reqMargin * 1.05)
      { errOut = "INSUFFICIENT_MARGIN"; return false; }

      // Snapshot all pre-existing open position tickets so we NEVER collide with an older position
      ulong preTickets[];
      int   preCnt = 0;
      int   preTot = PositionsTotal();
      for(int p = 0; p < preTot; p++)
      {
         ulong ptkt = PositionGetTicket(p);
         if(ptkt > 0)
         {
            ArrayResize(preTickets, preCnt + 1);
            preTickets[preCnt++] = ptkt;
         }
      }

      string rawCmt = (totalLayers > 1)
                      ? StringFormat("QS6_L%d_%s", layerIdx, sig.reason)
                      : StringFormat("QS6_%s", sig.reason);
      string comment = StringSubstr(rawCmt, 0, 31);

      m_lastSlipPips = 0.0;
      bool ok = false;
      int maxExecTries = MQLInfoInteger(MQL_TESTER) ? 1 : 3;
      for(int attempt = 0; attempt < maxExecTries; attempt++)
      {
         if(attempt > 0)
         {
            Sleep(50);
            if(!SymbolInfoTick(m_symbol, tk) || tk.ask <= 0.0 || tk.bid <= 0.0 || tk.ask < tk.bid)
            { errOut = "INVALID_TICK_RETRY"; return false; }
            entryP = (sig.orderType == ORDER_TYPE_BUY) ? tk.ask : tk.bid;
            slP = (slPriceOverride > 0.0) ? slPriceOverride : ((sig.orderType == ORDER_TYPE_BUY) ? (entryP - slDist) : (entryP + slDist));
            tpP = (tpPriceOverride > 0.0) ? tpPriceOverride : ((sig.orderType == ORDER_TYPE_BUY) ? (entryP + tpDist) : (entryP - tpDist));
            slP = NormalizeDouble(MathRound(slP / tickSz) * tickSz, digits);
            tpP = NormalizeDouble(MathRound(tpP / tickSz) * tickSz, digits);
         }

         ok = (sig.orderType == ORDER_TYPE_BUY)
              ? m_trade.Buy(lot, m_symbol, entryP, slP, tpP, comment)
              : m_trade.Sell(lot, m_symbol, entryP, slP, tpP, comment);
         if(ok) break;
         if(!IsTransientRetcode(m_trade.ResultRetcode())) break;
      }

      if(!ok)
      {
         errOut = StringFormat("RETCODE_%u_%s", m_trade.ResultRetcode(), m_trade.ResultRetcodeDescription());
         return false;
      }

      ulong resOrd  = m_trade.ResultOrder();
      ulong resDeal = m_trade.ResultDeal();
      fillPriceOut  = (m_trade.ResultPrice() > 0.0) ? m_trade.ResultPrice() : entryP;
      // Positive slippage = adverse fill vs requested price (in symbol pips)
      m_lastSlipPips = (sig.orderType == ORDER_TYPE_BUY)
                       ? NormalizeDouble((fillPriceOut - entryP) / pip, 2)
                       : NormalizeDouble((entryP - fillPriceOut) / pip, 2);
      slDistOut     = MathAbs(fillPriceOut - slP);
      ticketOut     = resOrd;

      // 1. Resolve exact DEAL_POSITION_ID from execution deal if available in history
      if(resDeal > 0 && HistoryDealSelect(resDeal))
      {
         ulong dealPosId = (ulong)HistoryDealGetInteger(resDeal, DEAL_POSITION_ID);
         if(dealPosId > 0 && !IsTicketInList(dealPosId, preTickets, preCnt) &&
            (excludeTicket == 0 || dealPosId != excludeTicket))
         {
            ticketOut = dealPosId;
         }
      }

      // 2. Confirm new position ticket in terminal cache without ever selecting pre-existing tickets
      int maxTries = MQLInfoInteger(MQL_TESTER) ? 1 : 5;
      for(int att = 0; att < maxTries; att++)
      {
         if(ticketOut > 0 && !IsTicketInList(ticketOut, preTickets, preCnt) &&
            (excludeTicket == 0 || ticketOut != excludeTicket) && PositionSelectByTicket(ticketOut))
         {
            break;
         }
         ulong foundNew = 0;
         for(int i = PositionsTotal() - 1; i >= 0; i--)
         {
            ulong t = PositionGetTicket(i);
            if(t == 0 || IsTicketInList(t, preTickets, preCnt)) continue;
            if(excludeTicket > 0 && t == excludeTicket) continue;
            if(PositionSelectByTicket(t) && (ulong)PositionGetInteger(POSITION_MAGIC) == InpMagicNumber &&
               PositionGetString(POSITION_SYMBOL) == m_symbol)
            {
               foundNew = t;
               break;
            }
         }
         if(foundNew > 0)
         {
            ticketOut = foundNew;
            break;
         }
         if(!MQLInfoInteger(MQL_TESTER) && att + 1 < maxTries)
            Sleep(15);
      }

      // 3. In MT5 hedging mode PositionTicket == OrderTicket; never fall back to a pre-existing ticket
      if(ticketOut == 0 || IsTicketInList(ticketOut, preTickets, preCnt) || (excludeTicket > 0 && ticketOut == excludeTicket))
         ticketOut = resOrd;
      return true;
   }

   bool ExecuteOrder(const QS6SignalCandidate &sig, const double lot, ulong &ticketOut,
                     double &fillPriceOut, double &slDistOut, string &errOut)
   {
      return ExecuteOrderLayer(sig, lot, sig.tpPips, 1, 1, 0, ticketOut, fillPriceOut, slDistOut, errOut);
   }

   bool PlaceLimitOrderLayer(const ENUM_ORDER_TYPE baseOrderType, const double lot,
                             const double limitPrice, const double slPrice, const double tpPips,
                             const long groupId, const int layerIdx, const int expiryHours,
                             ulong &orderTicketOut, double &slDistOut, string &errOut,
                             const double tpPriceOverride = 0.0, const bool exactTp = false)
   {
      orderTicketOut = 0;
      slDistOut = 0.0;

      if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) || !MQLInfoInteger(MQL_TRADE_ALLOWED))
      { errOut = "TRADE_NOT_ALLOWED"; return false; }

      MqlTick tk;
      if(!SymbolInfoTick(m_symbol, tk) || tk.ask <= 0.0 || tk.bid <= 0.0 || tk.ask < tk.bid)
      { errOut = "INVALID_TICK"; return false; }

      int    digits   = (int)SymbolInfoInteger(m_symbol, SYMBOL_DIGITS);
      double pt       = SymbolInfoDouble(m_symbol, SYMBOL_POINT);
      double tickSz   = SymbolInfoDouble(m_symbol, SYMBOL_TRADE_TICK_SIZE);
      if(tickSz <= 0.0) tickSz = pt;
      double stopDist = (double)SymbolInfoInteger(m_symbol, SYMBOL_TRADE_STOPS_LEVEL) * pt + 2.0 * pt;

      double px = NormalizeDouble(MathRound(limitPrice / tickSz) * tickSz, digits);
      double sl = NormalizeDouble(MathRound(slPrice / tickSz) * tickSz, digits);
      double pipLim = Qs6SymbolPipSize(m_symbol);
      double slDistLim = (sl > 0.0) ? MathAbs(px - sl) : 0.0;
      double tpDist = tpPips * pipLim;
      if(!exactTp && slDistLim > 0.0 && tpDist < slDistLim) tpDist = slDistLim;
      double tp = (tpPriceOverride > 0.0) ? tpPriceOverride : ((baseOrderType == ORDER_TYPE_BUY) ? (px + tpDist) : (px - tpDist));
      tp = NormalizeDouble(MathRound(tp / tickSz) * tickSz, digits);

      bool validPrices = (baseOrderType == ORDER_TYPE_BUY)
                         ? (px <= tk.ask - stopDist && sl > 0.0 && sl <= px - stopDist && tp >= px + stopDist)
                         : (px >= tk.bid + stopDist && tp > 0.0 && sl >= px + stopDist && tp <= px - stopDist);
      if(!validPrices) { errOut = "LIMIT_STOPS_VIOLATION"; return false; }

      double reqMargin = 0.0;
      if(!OrderCalcMargin(baseOrderType, m_symbol, lot, px, reqMargin) ||
         AccountInfoDouble(ACCOUNT_MARGIN_FREE) <= reqMargin * 1.05)
      { errOut = "INSUFFICIENT_MARGIN"; return false; }

      ENUM_ORDER_TYPE_TIME timeType = (expiryHours > 0) ? ORDER_TIME_SPECIFIED : ORDER_TIME_GTC;
      datetime expTime = (expiryHours > 0) ? (TimeCurrent() + expiryHours * 3600) : 0;
      string comment = StringSubstr(StringFormat("QS6_TGL%d_%I64d", layerIdx, groupId), 0, 31);

      bool ok = (baseOrderType == ORDER_TYPE_BUY)
                ? m_trade.BuyLimit(lot, px, m_symbol, sl, tp, timeType, expTime, comment)
                : m_trade.SellLimit(lot, px, m_symbol, sl, tp, timeType, expTime, comment);
      if(!ok && timeType == ORDER_TIME_SPECIFIED && m_trade.ResultRetcode() == TRADE_RETCODE_INVALID_EXPIRATION)
      {
         ok = (baseOrderType == ORDER_TYPE_BUY)
              ? m_trade.BuyLimit(lot, px, m_symbol, sl, tp, ORDER_TIME_GTC, 0, comment)
              : m_trade.SellLimit(lot, px, m_symbol, sl, tp, ORDER_TIME_GTC, 0, comment);
      }
      if(!ok)
      {
         errOut = StringFormat("RETCODE_%u_%s", m_trade.ResultRetcode(), m_trade.ResultRetcodeDescription());
         return false;
      }

      orderTicketOut = m_trade.ResultOrder();
      slDistOut      = MathAbs(px - sl);
      return true;
   }
};

#endif
