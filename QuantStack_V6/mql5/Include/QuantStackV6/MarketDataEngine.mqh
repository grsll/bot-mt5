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
   bool     m_weekendOnly;
   datetime m_lastM15BarOpen;
   datetime m_lastM1BarOpen;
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
      m_pipSize = Qs6SymbolPipSize(sym);
      m_weekendOnly = InpWeekendOnly;
      m_lastM15BarOpen = 0;
      m_lastM1BarOpen  = 0;
      m_spreadHistCount = 0;
      m_spreadHistPos = 0;
      ArrayInitialize(m_spreadHist, (m_pipSize >= 1.0) ? 15.0 : 2.8);
      bool ok = SymbolSelect(m_symbol, true);
      if(!MQLInfoInteger(MQL_TESTER))
      {
         datetime b0 = iTime(m_symbol, InpSignalTimeframe, 0);
         if(b0 > 0) m_lastM15BarOpen = b0;
         datetime m1b0 = iTime(m_symbol, PERIOD_M1, 0);
         if(m1b0 > 0) m_lastM1BarOpen = m1b0;
      }
      return ok;
   }

   string SymbolName() const { return m_symbol; }
   double PipSize()    const { return m_pipSize; }
   bool   IsWeekendOnly() const { return m_weekendOnly; }
   void   SetWeekendOnly(const bool v) { m_weekendOnly = v; }

   bool IsWeekendWindowUtc(const datetime utcTime) const
   {
      datetime localT = (datetime)((long)utcTime + (long)InpWeekendTzOffsetHours * 3600);
      MqlDateTime dt;
      TimeToStruct(localT, dt);
      return (dt.day_of_week == 6 || dt.day_of_week == 0); // Saturday or Sunday in configured TZ (default WIB)
   }

   datetime NowUtc() const
   {
      if(MQLInfoInteger(MQL_TESTER))
         return ServerToUtc(TimeCurrent());
      datetime g = TimeGMT();
      if(g > 0) return g;
      return (datetime)(TimeCurrent() - GetServerUtcOffsetSec());
   }

   long GetServerUtcOffsetSec() const
   {
      if(MQLInfoInteger(MQL_TESTER))
      {
         if(InpTesterServerUtcOffsetHrs >= -12 && InpTesterServerUtcOffsetHrs <= 12)
            return (long)InpTesterServerUtcOffsetHrs * 3600;
         datetime srvT = TimeCurrent();
         datetime approxUtc = (datetime)((long)srvT - 7200);
         return IsUsDstUtc(approxUtc) ? 10800 : 7200;
      }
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

      if(m_weekendOnly)
      {
         // Weekend-only pair (e.g. BTCUSD): standby Mon-Fri, active 24/7 on Sat & Sun
         if(!IsWeekendWindowUtc(utcTime))
            return SESS_WEEKEND;
      }
      else
      {
         if(wd == 6) return SESS_WEEKEND;
         if(wd == 0 && utcMin < rollEnd) return SESS_WEEKEND;
         if(wd == 5 && utcMin >= (18 * 60 + 30)) return SESS_FRIDAY_CUTOFF;
         if(utcMin >= rollStart && utcMin < rollEnd) return SESS_ROLLOVER_DEAD;
      }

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

   bool CheckNewClosedM1Bar(datetime &closedBarOpenUtcOut, datetime &closedBarCloseUtcOut)
   {
      datetime bar0Srv = iTime(m_symbol, PERIOD_M1, 0);
      if(bar0Srv <= 0 || bar0Srv == m_lastM1BarOpen)
         return false;
      datetime bar1Srv = iTime(m_symbol, PERIOD_M1, 1);
      if(bar1Srv <= 0)
         return false;
      m_lastM1BarOpen      = bar0Srv;
      closedBarOpenUtcOut  = ServerToUtc(bar1Srv);
      closedBarCloseUtcOut = closedBarOpenUtcOut + 60;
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

   string FormatWibHHMM(const datetime utcTs) const
   {
      MqlDateTime dt;
      TimeToStruct((datetime)((long)utcTs + 25200), dt); // WIB = UTC+7
      return StringFormat("%02d:%02d WIB", dt.hour, dt.min);
   }

   bool GetActiveUsdNewsInfo(const datetime utcNow, string &eventNameOut, datetime &eventUtcOut,
                             datetime &resumeUtcOut, int &remMinOut) const
   {
      eventNameOut = "";
      eventUtcOut  = 0;
      resumeUtcOut = 0;
      remMinOut    = 0;
      if(!InpEnableNewsShield || m_weekendOnly)
         return false;
      // In Strategy Tester, CalendarValueHistory may be unavailable -> skip gracefully
      if(MQLInfoInteger(MQL_TESTER))
         return false;

      datetime srvNow = TimeCurrent();
      datetime gmtNow = (utcNow > 0) ? utcNow : TimeGMT();
      if(srvNow <= 0 || gmtNow <= 0)
         return false;

      MqlCalendarValue vals[];
      datetime fromT = srvNow - InpNewsAfterMin * 60;
      datetime toT   = srvNow + InpNewsBeforeMin * 60;
      ResetLastError();
      if(!CalendarValueHistory(vals, fromT, toT, "US"))
         return false;

      int cnt = ArraySize(vals);
      int matched = 0;
      datetime latestEvSrv = 0;
      datetime firstEvSrv  = 0;
      for(int i = 0; i < cnt; i++)
      {
         MqlCalendarEvent ev;
         if(!CalendarEventById(vals[i].event_id, ev))
            continue;
         if(ev.importance < CALENDAR_IMPORTANCE_HIGH)
            continue;

         datetime evSrv = vals[i].time;
         if(matched == 0 || evSrv < firstEvSrv) firstEvSrv = evSrv;
         if(evSrv > latestEvSrv) latestEvSrv = evSrv;
         if(StringLen(ev.name) > 0 && StringFind(eventNameOut, ev.name) < 0)
         {
            if(matched < 2)
               eventNameOut += (StringLen(eventNameOut) > 0 ? ", " : "") + ev.name;
            else if(matched == 2)
               eventNameOut += " (+lainnya)";
         }
         matched++;
      }

      if(matched == 0)
         return false;

      if(StringLen(eventNameOut) == 0)
         eventNameOut = "USD High-Impact News";

      long srvMinusGmt = (long)srvNow - (long)gmtNow;
      datetime resumeSrv = latestEvSrv + InpNewsAfterMin * 60;
      eventUtcOut  = (datetime)((long)firstEvSrv - srvMinusGmt);
      resumeUtcOut = (datetime)((long)resumeSrv - srvMinusGmt);
      long remSec  = (long)resumeSrv - (long)srvNow;
      remMinOut    = (remSec > 0) ? (int)((remSec + 59) / 60) : 1;
      return true;
   }

   bool IsUsdNewsShieldActive(const datetime utcNow) const
   {
      string evName = "";
      datetime evUtc = 0, resUtc = 0;
      int remMin = 0;
      return GetActiveUsdNewsInfo(utcNow, evName, evUtc, resUtc, remMin);
   }
};

#endif
