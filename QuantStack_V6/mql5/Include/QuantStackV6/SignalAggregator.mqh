//+------------------------------------------------------------------+
//|                                             SignalAggregator.mqh |
//|           [5] Conflict Resolution & Top-Priority Selection       |
//+------------------------------------------------------------------+
#ifndef __QS6_SIGNAL_AGGREGATOR_MQH__
#define __QS6_SIGNAL_AGGREGATOR_MQH__

#include "Types.mqh"

class CSignalAggregator
{
public:
   bool Resolve(const QS6SignalCandidate &cands[], const int count, QS6SignalCandidate &selectedOut, int &agreeCountOut) const
   {
      ZeroMemory(selectedOut);
      selectedOut.valid = false;
      agreeCountOut = 0;
      if(count <= 0) return false;

      bool hasBuy = false, hasSell = false;
      int bestIdx = -1;
      int validCnt = 0;
      for(int i = 0; i < count; i++)
      {
         if(!cands[i].valid) continue;
         validCnt++;
         if(cands[i].orderType == ORDER_TYPE_BUY)  hasBuy = true;
         if(cands[i].orderType == ORDER_TYPE_SELL) hasSell = true;
         if(bestIdx < 0 || cands[i].priority > cands[bestIdx].priority)
            bestIdx = i;
      }

      // Cancel conflicting BUY & SELL signals on the same closed bar
      if(hasBuy && hasSell)
         return false;

      if(bestIdx >= 0)
      {
         selectedOut = cands[bestIdx];
         agreeCountOut = validCnt;
         return true;
      }
      return false;
   }
};

#endif
