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

public:
   void Init(const string sym)
   {
      m_symbol = sym;
      m_trade.SetExpertMagicNumber(InpMagicNumber);
      m_trade.SetDeviationInPoints(InpSlippagePoints);
      ConfigureFilling();
   }

   bool ExecuteOrderLayer(const QS6SignalCandidate &sig, const double lot, const double tpPipsOverride,
                          const int layerIdx, const int totalLayers, const ulong excludeTicket,
                          ulong &ticketOut, double &fillPriceOut, double &slDistOut, string &errOut)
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

      double entryP = (sig.orderType == ORDER_TYPE_BUY) ? tk.ask : tk.bid;
      double slDist = sig.slPips * 0.10;
      double tpDist = ((tpPipsOverride > 0.0) ? tpPipsOverride : sig.tpPips) * 0.10;

      double slP = (sig.orderType == ORDER_TYPE_BUY) ? (entryP - slDist) : (entryP + slDist);
      double tpP = (sig.orderType == ORDER_TYPE_BUY) ? (entryP + tpDist) : (entryP - tpDist);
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

      string rawCmt = (totalLayers > 1)
                      ? StringFormat("QS6_L%d_%s", layerIdx, sig.reason)
                      : StringFormat("QS6_%s", sig.reason);
      string comment = StringSubstr(rawCmt, 0, 31);
      bool ok = (sig.orderType == ORDER_TYPE_BUY)
                ? m_trade.Buy(lot, m_symbol, entryP, slP, tpP, comment)
                : m_trade.Sell(lot, m_symbol, entryP, slP, tpP, comment);
      if(!ok)
      {
         errOut = StringFormat("RETCODE_%u_%s", m_trade.ResultRetcode(), m_trade.ResultRetcodeDescription());
         return false;
      }

      ulong resOrd = m_trade.ResultOrder();
      fillPriceOut = (m_trade.ResultPrice() > 0.0) ? m_trade.ResultPrice() : entryP;
      slDistOut    = slDist;
      ticketOut    = resOrd;
      // Locate actual PositionTicket by order/magic if netting/hedging differs
      if(!PositionSelectByTicket(ticketOut) || (excludeTicket > 0 && ticketOut == excludeTicket))
      {
         for(int i = PositionsTotal() - 1; i >= 0; i--)
         {
            ulong t = PositionGetTicket(i);
            if(excludeTicket > 0 && t == excludeTicket) continue;
            if(PositionSelectByTicket(t) && (ulong)PositionGetInteger(POSITION_MAGIC) == InpMagicNumber &&
               PositionGetString(POSITION_SYMBOL) == m_symbol)
            {
               ticketOut = t;
               break;
            }
         }
      }
      return true;
   }

   bool ExecuteOrder(const QS6SignalCandidate &sig, const double lot, ulong &ticketOut,
                     double &fillPriceOut, double &slDistOut, string &errOut)
   {
      return ExecuteOrderLayer(sig, lot, sig.tpPips, 1, 1, 0, ticketOut, fillPriceOut, slDistOut, errOut);
   }
};

#endif
