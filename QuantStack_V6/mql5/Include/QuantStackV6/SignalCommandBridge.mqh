//+------------------------------------------------------------------+
//|                                          SignalCommandBridge.mqh |
//|   [13] External Telegram Signal Copier Command Bridge            |
//+------------------------------------------------------------------+
#ifndef __QS6_SIGNAL_COMMAND_BRIDGE_MQH__
#define __QS6_SIGNAL_COMMAND_BRIDGE_MQH__

#include "Config.mqh"
#include "Types.mqh"

struct QS6ExternalSignal
{
   bool            valid;
   string          id;
   string          action;     // "OPEN", "MODIFY", "SET_BE", "CLOSE_ALL"
   string          sigMode;    // "FULL" or "INSTANT"
   datetime        utc;
   string          source;
   string          symbol;
   ENUM_ORDER_TYPE orderType;
   string          direction;
   double          zoneLow;
   double          zoneHigh;
   double          slPrice;
   double          tp1Pips;
   double          tp2Pips;
   double          tp1Price;
   double          tp2Price;
   string          rawText;
};

class CSignalCommandBridge
{
private:
   string m_lastProcessedId;

   string FindOldestQueuedCommand() const
   {
      string oldest = "";
      string found = "";
      long h = FileFindFirst("qs6_ext_cmd_*.txt", found);
      if(h != INVALID_HANDLE)
      {
         do
         {
            if(StringLen(found) > 0 && StringFind(found, ".tmp") < 0)
            {
               if(oldest == "" || StringCompare(found, oldest) < 0)
                  oldest = found;
            }
         }
         while(FileFindNext(h, found));
         FileFindClose(h);
      }
      if(oldest != "")
         return oldest;
      if(FileIsExist("qs6_ext_signal.txt"))
         return "qs6_ext_signal.txt";
      return "";
   }

public:
   void Init()
   {
      m_lastProcessedId = "";
   }

   bool HasPendingCommand() const
   {
      if(MQLInfoInteger(MQL_TESTER)) return false;
      return (StringLen(FindOldestQueuedCommand()) > 0);
   }

   bool PollCommand(QS6ExternalSignal &out)
   {
      ZeroMemory(out);
      out.valid = false;
      if(MQLInfoInteger(MQL_TESTER)) return false;

      string fname = FindOldestQueuedCommand();
      if(fname == "" || !FileIsExist(fname)) return false;

      int fh = FileOpen(fname, FILE_READ | FILE_TXT | FILE_ANSI);
      if(fh == INVALID_HANDLE) return false;

      out.action = "OPEN";
      out.sigMode = "FULL";
      string dirStr = "";
      while(!FileIsEnding(fh))
      {
         string line = FileReadString(fh);
         StringTrimLeft(line);
         StringTrimRight(line);
         if(StringLen(line) == 0 || StringGetCharacter(line, 0) == '#') continue;
         int eq = StringFind(line, "=");
         if(eq <= 0) continue;
         string k = StringSubstr(line, 0, eq);
         string v = StringSubstr(line, eq + 1);
         StringTrimLeft(k); StringTrimRight(k);
         StringTrimLeft(v); StringTrimRight(v);

         if(k == "id")             out.id       = v;
         else if(k == "action")
         {
            StringToUpper(v);
            if(v == "MODIFY" || v == "SET_BE" || v == "CLOSE_ALL" || v == "LIMIT") out.action = v;
            else out.action = "OPEN";
         }
         else if(k == "sig_mode")
         {
            StringToUpper(v);
            if(v == "INSTANT" || v == "LIMIT" || v == "MODIFY") out.sigMode = v;
            else out.sigMode = "FULL";
         }
         else if(k == "utc")       out.utc      = (datetime)StringToInteger(v);
         else if(k == "source")    out.source   = v;
         else if(k == "symbol")    out.symbol   = v;
         else if(k == "direction") dirStr       = v;
         else if(k == "zone_low")  out.zoneLow  = StringToDouble(v);
         else if(k == "zone_high") out.zoneHigh = StringToDouble(v);
         else if(k == "sl_price")  out.slPrice  = StringToDouble(v);
         else if(k == "tp1_pips")  out.tp1Pips  = StringToDouble(v);
         else if(k == "tp2_pips")  out.tp2Pips  = StringToDouble(v);
         else if(k == "tp1_price") out.tp1Price = StringToDouble(v);
         else if(k == "tp2_price") out.tp2Price = StringToDouble(v);
         else if(k == "raw_text")  out.rawText  = v;
      }
      FileClose(fh);
      FileDelete(fname);

      StringToUpper(dirStr);
      if(dirStr == "BUY")
      {
         out.orderType = ORDER_TYPE_BUY;
         out.direction = "BUY";
      }
      else if(dirStr == "SELL")
      {
         out.orderType = ORDER_TYPE_SELL;
         out.direction = "SELL";
      }
      else if(out.action == "SET_BE" || out.action == "CLOSE_ALL" || out.action == "MODIFY")
      {
         out.orderType = ORDER_TYPE_BUY;
         out.direction = "ALL";
      }
      else
      {
         return false;
      }

      if(StringLen(out.id) == 0) out.id = StringFormat("EXT_%I64d", (long)TimeGMT());
      if(out.id == m_lastProcessedId) return false;
      m_lastProcessedId = out.id;

      if(out.zoneLow > out.zoneHigh && out.zoneHigh > 0.0)
      {
         double tmp = out.zoneLow;
         out.zoneLow = out.zoneHigh;
         out.zoneHigh = tmp;
      }

      out.valid = true;
      return true;
   }
};

#endif
