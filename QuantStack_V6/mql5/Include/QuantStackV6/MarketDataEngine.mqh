//+------------------------------------------------------------------+
//|                                             MarketDataEngine.mqh |
//|  [1] Closed-Bar Gate, UTC/DST Session Engine & USD News Shield   |
//+------------------------------------------------------------------+
#ifndef __QS6_MARKET_DATA_ENGINE_MQH__
#define __QS6_MARKET_DATA_ENGINE_MQH__

#include "Config.mqh"
#include "Types.mqh"

class CMarketDataEngine
{
private:
   string   m_symbol;
   double   m_pipSize;
   datetime m_lastM15BarOpen;
   double   m_spreadHist[96];
   int      m_spreadHistCount;
   int      m_spreadHistPos;

   int DayOfWeekUtc(const datetime t) const
   {
      MqlDateTime dt;
      TimeToStruct(t, dt);
      return dt.day_of_week; // 0=Sun..6=Sat
   }

   // Compute Nth Sunday (1..5) or Last Sunday (nth=0) of month in day-of-month
   int NthSundayOfMonth(const int year, const int month, const int nth) const
   {
      MqlDateTime d;
      ZeroMemory(d);
      d.year = year;
      d.mon  = month;
      d.day  = 1;
      datetime t1 = StructToTime(d);
      TimeToStruct(t1, d);
      int firstSun = 1 + ((7 - d.day_of_week) % 7);
      if(nth > 0)
         return firstSun + (nth - 1) * 7;

      // Last Sunday: step forward by 7 while still in same month
      int daysInMonth = 31;
      if(month == 2)
         daysInMonth = ((year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)) ? 29 : 28;
      else if(month == 4 || month == 6 || month == 9 || month == 11)
         daysInMonth = 30;
      int cur = firstSun;
      while(cur + 7 <= daysInMonth)
         cur += 7;
      return cur;
   }

public:
   bool Init(const string sym)
   {
      m_symbol = sym;
      m_pipSize = 0.10; // XAUUSD standard pip = $0.10
      m_lastM15BarOpen = 0;
      m_spreadHistCount = 0;
      m_spreadHistPos = 0;
      ArrayInitialize(m_spreadHist, 2.8);
      return SymbolSelect(m_symbol, true);
   }

   string SymbolName() const { return m_symbol; }
   double PipSize()    const { return m_pipSize; }

   datetime NowUtc() const
   {
      datetime g = TimeGMT();
      if(g > 0) return g;
      return (datetime)(TimeCurrent() - GetServerUtcOffsetSec());
   }

   long GetServerUtcOffsetSec() const
   {
      datetime srv = TimeTradeServer();
      if(srv <= 0) srv = TimeCurrent();
      datetime g = TimeGMT();
      if(g <= 0) return 7200;
      long raw = (long)srv - (long)g;
      return (long)MathRound((double)raw / 900.0) * 900;
   }

   datetime ServerToUtc(const datetime srvTime) const
   {
      return (datetime)((long)srvTime - GetServerUtcOffsetSec());
   }

   bool IsUsDstUtc(const datetime utcTime) const
   {
      MqlDateTime dt;
      TimeToStruct(utcTime, dt);
      if(dt.mon < 3 || dt.mon > 11) return false;
      if(dt.mon > 3 && dt.mon < 11) return true;
      if(dt.mon == 3)
      {
         int sun2 = NthSundayOfMonth(dt.year, 3, 2);
         return (dt.day > sun2) || (dt.day == sun2 && dt.hour >= 7);
      }
      int sun1 = NthSundayOfMonth(dt.year, 11, 1);
      return (dt.day < sun1) || (dt.day == sun1 && dt.hour < 6);
   }

   bool IsUkDstUtc(const datetime utcTime) const
   {
      MqlDateTime dt;
      TimeToStruct(utcTime, dt);
      if(dt.mon < 3 || dt.mon > 10) return false;
      if(dt.mon > 3 && dt.mon < 10) return true;
      int lastSun = NthSundayOfMonth(dt.year, dt.mon, 0);
      if(dt.mon == 3)
         return (dt.day > lastSun) || (dt.day == lastSun && dt.hour >= 1);
      return (dt.day < lastSun) || (dt.day == lastSun && dt.hour < 1);
   }

   ENUM_QS6_SESSION ClassifySessionUtc(const datetime utcTime) const
   {
      MqlDateTime dt;
      TimeToStruct(utcTime, dt);
      int wd = dt.day_of_week; // 0=Sun..6=Sat
      int utcMin = dt.hour * 60 + dt.min;

      bool usDst = IsUsDstUtc(utcTime);
      bool ukDst = IsUkDstUtc(utcTime);

      int rollStart = usDst ? (20 * 60 + 45) : (21 * 60 + 45);
      int rollEnd   = usDst ? (21 * 60 + 30) : (22 * 60 + 30);

      if(wd == 6) return SESS_WEEKEND;
      if(wd == 0 && utcMin < rollEnd) return SESS_WEEKEND;
      if(wd == 5 && utcMin >= (18 * 60 + 30)) return SESS_FRIDAY_CUTOFF;
      if(utcMin >= rollStart && utcMin < rollEnd) return SESS_ROLLOVER_DEAD;

      int ldnMin = (utcMin + (ukDst ? 60 : 0)) % 1440;
      int nyMin  = (utcMin - (usDst ? 240 : 300) + 1440) % 1440;

      bool inLdn = (ldnMin >= 8 * 60 && ldnMin < 16 * 60 + 30);
      bool inNy  = (nyMin >= 8 * 60 && nyMin < 17 * 60);

      if(inLdn && inNy) return SESS_LDN_NY_OVERLAP;
      if(inLdn)         return SESS_LONDON_OPEN;
      if(inNy)          return SESS_NY_LATE;
      if(!inLdn && !inNy && (utcMin >= rollEnd || utcMin < 8 * 60))
         return SESS_ASIA;
      return SESS_NY_LATE;
   }

   bool CheckNewClosedM15Bar(datetime &closedBarOpenUtcOut, datetime &closedBarCloseUtcOut)
   {
      return CheckNewClosedSignalBar(PERIOD_M15, closedBarOpenUtcOut, closedBarCloseUtcOut);
   }

   bool CheckNewClosedSignalBar(const ENUM_TIMEFRAMES tf, datetime &closedBarOpenUtcOut, datetime &closedBarCloseUtcOut)
   {
      datetime bar0Srv = iTime(m_symbol, tf, 0);
      if(bar0Srv <= 0 || bar0Srv == m_lastM15BarOpen)
         return false;
      datetime bar1Srv = iTime(m_symbol, tf, 1);
      if(bar1Srv <= 0)
         return false;
      int sec = PeriodSeconds(tf);
      if(sec <= 0) sec = 900;
      m_lastM15BarOpen = bar0Srv;
      closedBarOpenUtcOut  = ServerToUtc(bar1Srv);
      closedBarCloseUtcOut = closedBarOpenUtcOut + sec;
      return true;
   }

   double CurrentSpreadPips()
   {
      MqlTick tk;
      if(!SymbolInfoTick(m_symbol, tk) || tk.ask <= tk.bid)
         return 99.0;
      double sp = (tk.ask - tk.bid) / m_pipSize;
      m_spreadHist[m_spreadHistPos] = sp;
      m_spreadHistPos = (m_spreadHistPos + 1) % 96;
      if(m_spreadHistCount < 96) m_spreadHistCount++;
      return sp;
   }

   double RollingMedianSpreadPips() const
   {
      if(m_spreadHistCount <= 0) return 2.8;
      double tmp[];
      ArrayResize(tmp, m_spreadHistCount);
      for(int i = 0; i < m_spreadHistCount; i++) tmp[i] = m_spreadHist[i];
      ArraySort(tmp);
      return tmp[m_spreadHistCount / 2];
   }

   bool IsUsdNewsShieldActive(const datetime utcNow) const
   {
      if(!InpEnableNewsShield)
         return false;
      // In Strategy Tester, CalendarValueHistory may be unavailable -> skip gracefully
      if(MQLInfoInteger(MQL_TESTER))
         return false;

      datetime srvNow = TimeCurrent();
      MqlCalendarValue vals[];
      datetime fromT = srvNow - InpNewsAfterMin * 60;
      datetime toT   = srvNow + InpNewsBeforeMin * 60;
      ResetLastError();
      if(!CalendarValueHistory(vals, fromT, toT, "US"))
         return false;

      int cnt = ArraySize(vals);
      for(int i = 0; i < cnt; i++)
      {
         MqlCalendarEvent ev;
         if(!CalendarEventById(vals[i].event_id, ev))
            continue;
         if(ev.importance >= CALENDAR_IMPORTANCE_HIGH)
            return true;
      }
      return false;
   }
};

#endif
