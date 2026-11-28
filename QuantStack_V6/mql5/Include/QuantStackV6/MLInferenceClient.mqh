//+------------------------------------------------------------------+
//|                                            MLInferenceClient.mqh |
//|  [6] HTTP Localhost Sidecar (Live) + Native ONNX (Tester)        |
//|      Mandatory Policy: FAILSAFE_BLOCK_ALL (Zero Stale Reuse)     |
//+------------------------------------------------------------------+
#ifndef __QS6_ML_INFERENCE_CLIENT_MQH__
#define __QS6_ML_INFERENCE_CLIENT_MQH__

#include "Config.mqh"
#include "Types.mqh"

class CMLInferenceClient
{
private:
   long m_onnxHandle;
   bool m_onnxReady;

   string JsonExtractStr(const string &json, const string key) const
   {
      string pat = "\"" + key + "\":\"";
      int p = StringFind(json, pat);
      if(p < 0) return "";
      int s = p + StringLen(pat);
      int e = StringFind(json, "\"", s);
      if(e < 0) return "";
      return StringSubstr(json, s, e - s);
   }

   double JsonExtractNum(const string &json, const string key, const double defVal) const
   {
      string pat = "\"" + key + "\":";
      int p = StringFind(json, pat);
      if(p < 0) return defVal;
      int s = p + StringLen(pat);
      int e = s;
      int len = StringLen(json);
      while(e < len)
      {
         ushort ch = StringGetCharacter(json, e);
         if(ch == ',' || ch == '}' || ch == ' ')
            break;
         e++;
      }
      string sub = StringSubstr(json, s, e - s);
      return StringToDouble(sub);
   }

   double ComputeBoundedEdge(const double pCal, const double rr) const
   {
      double b = MathMax(0.5, rr);
      double kelly = (pCal * b - (1.0 - pCal)) / b;
      if(kelly <= 0.0) return 0.70;
      double frac = MathMin(1.0, (0.20 * kelly) / MathMax(1e-6, InpBaseRiskPct / 100.0));
      return MathMax(0.70, MathMin(1.25, 0.75 + 0.50 * frac));
   }

public:
   bool Init()
   {
      m_onnxHandle = INVALID_HANDLE;
      m_onnxReady  = false;
      if(MQLInfoInteger(MQL_TESTER) && InpUseOnnxInTester)
      {
         m_onnxHandle = OnnxCreate(InpTesterOnnxFile, ONNX_DEFAULT);
         if(m_onnxHandle != INVALID_HANDLE)
         {
            long inShape[]   = {1, 31}; // 28 canonical + playbook_code + dir_code + planned_rr
            long outShape0[] = {1};
            long outShape1[] = {1, 2};
            OnnxSetInputShape(m_onnxHandle, 0, inShape);
            OnnxSetOutputShape(m_onnxHandle, 0, outShape0);
            OnnxSetOutputShape(m_onnxHandle, 1, outShape1);
            m_onnxReady = true;
         }
         else
            PrintFormat("[QS6_ML] Tester ONNX load failed (%s) err=%d -> FAILSAFE_BLOCK_ALL active", InpTesterOnnxFile, GetLastError());
      }
      return true;
   }

   void Release()
   {
      if(m_onnxHandle != INVALID_HANDLE)
      {
         OnnxRelease(m_onnxHandle);
         m_onnxHandle = INVALID_HANDLE;
      }
      m_onnxReady = false;
   }

   bool QueryPrediction(const string sym, const QS6FeatureVector &fv, const QS6SignalCandidate &sig,
                        const datetime utcNow, QS6MLResponse &respOut)
   {
      ZeroMemory(respOut);
      respOut.ok = false;

      // Build aligned 28 features (flip rsi14_dir_aligned if SELL)
      double fvals[28];
      for(int i = 0; i < 28; i++) fvals[i] = fv.vals[i];
      if(sig.direction == "SELL") fvals[13] = -fvals[12];

      // 1. Strategy Tester Native ONNX Path
      if(MQLInfoInteger(MQL_TESTER))
      {
         if(!m_onnxReady)
         {
            respOut.errorReason = "TESTER_ONNX_NOT_READY";
            return false;
         }
         matrixf xin(1, 31);
         for(int i = 0; i < 28; i++) xin[0][i] = (float)fvals[i];
         xin[0][28] = (float)sig.playbookCode;
         xin[0][29] = (float)((sig.direction == "BUY") ? 1.0 : 0.0);
         xin[0][30] = (float)sig.plannedRR;

         long outLabel[];
         ArrayResize(outLabel, 1);
         matrixf outProbs(1, 2);
         if(!OnnxRun(m_onnxHandle, ONNX_NO_CONVERSION, xin, outLabel, outProbs))
         {
            respOut.errorReason = StringFormat("ONNX_RUN_ERR_%d", GetLastError());
            return false;
         }
         double rawP = MathMax(1e-5, MathMin(1.0 - 1e-5, (double)outProbs[0][1]));
         double logit = MathLog(rawP / (1.0 - rawP));
         double lin   = MathMax(-20.0, MathMin(20.0, InpTesterPlattCoef * logit + InpTesterPlattIntercept));
         double calP  = MathMax(0.02, MathMin(0.98, 1.0 / (1.0 + MathExp(-lin))));

         respOut.ok = true;
         respOut.modelId = "ONNX_TESTER";
         respOut.rawScore = rawP;
         respOut.calibratedProb = calP;
         respOut.decisionThreshold = InpTesterDecisionThr;
         respOut.verdict = (calP >= InpTesterDecisionThr) ? "ALLOW" : "VETO";
         respOut.suggestedEdgeMult = ComputeBoundedEdge(calP, sig.plannedRR);
         respOut.expiresUtc = utcNow + 60;
         return true;
      }

      // 2. Live / Shadow Localhost HTTP Sidecar Path
      static const string fnames[28] = {
         "ema50_200_dist_h1_atr","h1_ema50_slope_atr","h4_ema50_200_dist_atr","adx14_h1_norm",
         "di_diff_h1_norm","kaufman_er_h1","dist_to_asia_high_atr","dist_to_asia_low_atr",
         "dist_to_pdh_atr","dist_to_pdl_atr","ema20_dist_m15_atr","ema50_dist_m15_atr",
         "rsi14_m15_norm","rsi14_dir_aligned","body_to_range_ratio","upper_wick_ratio",
         "lower_wick_ratio","bar_range_to_atr","zscore_vwap_m15","atr_ratio_m15_50",
         "atr_ratio_h1_100","bb_width_pct_rank_100","spread_to_atr_ratio","spread_to_session_median",
         "utc_hour_sin","utc_hour_cos","session_id_norm","is_friday"
      };

      string featJson = "{";
      for(int i = 0; i < 28; i++)
      {
         featJson += StringFormat("\"%s\":%.6f", fnames[i], fvals[i]);
         if(i < 27) featJson += ",";
      }
      featJson += "}";

      string body = StringFormat(
         "{\"schema_version\":\"%s\",\"feature_schema_hash\":\"%s\",\"signal_id\":\"%s\","
         "\"symbol\":\"%s\",\"timeframe\":\"M15\",\"bar_time_utc\":%I64d,\"decision_utc\":%I64d,"
         "\"playbook\":\"%s\",\"regime\":\"%d\",\"direction\":\"%s\","
         "\"planned_sl_pips\":%.2f,\"planned_tp_pips\":%.2f,\"planned_rr\":%.3f,\"features\":%s}",
         QS6_SCHEMA_VERSION, QS6_FEATURE_SCHEMA_HASH, sig.signalId, sym,
         (long)fv.barOpenUtc, (long)sig.decisionUtc, sig.playbook, (int)sig.regime, sig.direction,
         sig.slPips, sig.tpPips, sig.plannedRR, featJson
      );

      char postData[], resultData[];
      string headers = "Content-Type: application/json\r\n";
      string resHeaders = "";
      StringToCharArray(body, postData, 0, WHOLE_ARRAY, CP_UTF8);
      int len = ArraySize(postData);
      if(len > 0 && postData[len - 1] == 0) ArrayResize(postData, len - 1);

      ResetLastError();
      int code = WebRequest("POST", InpMLInferUrl, headers, InpMLTimeoutMs, postData, resultData, resHeaders);
      if(code != 200)
      {
         respOut.errorReason = StringFormat("HTTP_%d_ERR_%d", code, GetLastError());
         return false;
      }

      string respJson = CharArrayToString(resultData, 0, WHOLE_ARRAY, CP_UTF8);
      string respSig  = JsonExtractStr(respJson, "signal_id");
      string respHash = JsonExtractStr(respJson, "feature_schema_hash");
      if(respSig != sig.signalId || respHash != QS6_FEATURE_SCHEMA_HASH)
      {
         respOut.errorReason = "RESPONSE_ID_OR_SCHEMA_MISMATCH";
         return false;
      }

      datetime expUtc = (datetime)(long)JsonExtractNum(respJson, "expires_utc", 0.0);
      if(expUtc <= utcNow)
      {
         respOut.errorReason = "EXPIRED_PREDICTION";
         return false;
      }

      respOut.ok = true;
      respOut.modelId = JsonExtractStr(respJson, "model_id");
      respOut.rawScore = JsonExtractNum(respJson, "raw_score", 0.5);
      respOut.calibratedProb = JsonExtractNum(respJson, "calibrated_win_prob", 0.0);
      respOut.decisionThreshold = JsonExtractNum(respJson, "decision_threshold", 0.5);
      respOut.verdict = JsonExtractStr(respJson, "verdict");
      respOut.suggestedEdgeMult = JsonExtractNum(respJson, "suggested_edge_mult", 1.0);
      respOut.expiresUtc = expUtc;
      return true;
   }
};

#endif
