//+------------------------------------------------------------------+
//|                                              ShelbyTrendEA.mq5   |
//|  Trend-pullback Expert Advisor for Forex majors and XAUUSD       |
//|  - Higher-timeframe trend filter (EMA 50/200 + ADX)              |
//|  - Lower-timeframe pullback entry (EMA touch + RSI momentum)     |
//|  - ATR stop loss, fixed R:R take profit, break-even, ATR trail   |
//|  - Risk-based lot sizing, daily loss cap, drawdown cap           |
//|  - Unique Magic Number: only touches its own positions           |
//+------------------------------------------------------------------+
#property copyright "ShelbyTrendEA"
#property version   "1.00"
#property description "Trend-pullback EA. Sizes every trade from the stop loss, not from leverage."

#include <Trade/Trade.mqh>

//--- Identity
input group "=== Identity (multi-EA safety) ==="
input ulong   InpMagic              = 7714021;      // Magic Number (unique per EA/chart)
input string  InpTradeComment       = "ShelbyTrend";// Order comment

//--- Timeframes
input group "=== Timeframes ==="
input ENUM_TIMEFRAMES InpSignalTF   = PERIOD_M15;   // Entry timeframe
input ENUM_TIMEFRAMES InpTrendTF    = PERIOD_H1;    // Trend timeframe

//--- Trend filter
input group "=== Trend filter (trend TF) ==="
input int     InpFastEMA            = 50;           // Fast EMA
input int     InpSlowEMA            = 200;          // Slow EMA
input int     InpADXPeriod          = 14;           // ADX period
input double  InpMinADX             = 20.0;         // Minimum ADX (trend strength)

//--- Entry
input group "=== Entry (signal TF) ==="
input int     InpPullbackEMA        = 21;           // Pullback EMA
input int     InpRSIPeriod          = 14;           // RSI period
input double  InpRSIBuyMin          = 40.0;         // Buy: RSI must be above
input double  InpRSIBuyMax          = 70.0;         // Buy: RSI must be below
input double  InpRSISellMin         = 30.0;         // Sell: RSI must be above
input double  InpRSISellMax         = 60.0;         // Sell: RSI must be below

//--- Exits
input group "=== Stop loss / Take profit ==="
input int     InpATRPeriod          = 14;           // ATR period
input double  InpSL_ATR             = 1.5;          // Stop loss = ATR x this
input double  InpRewardRisk         = 2.0;          // Take profit = SL x this (R:R)
input double  InpBE_TriggerR        = 1.0;          // Move to break-even at this many R
input double  InpBE_LockPoints      = 10;           // Points locked beyond entry at BE
input double  InpTrail_ATR          = 1.0;          // Trailing distance = ATR x this (0 = off)

//--- Risk
input group "=== Risk management ==="
input double  InpRiskPercent        = 2.0;          // Risk per trade (% of equity)
input double  InpMaxRiskAtMinLot    = 5.0;          // Max % risk allowed when forced to min lot
input double  InpMaxLots            = 5.0;          // Hard cap on lot size
input double  InpMaxMarginUsePct    = 30.0;         // Max % of free margin one trade may use
input double  InpDailyLossPct       = 6.0;          // Stop trading for the day after this loss %
input int     InpMaxTradesPerDay    = 4;            // Max new trades per day
input double  InpMaxDrawdownPct     = 30.0;         // Stop new trades if equity falls this % from peak

//--- Filters
input group "=== Filters ==="
input double  InpMaxSpreadATR       = 0.20;         // Max spread as fraction of ATR
input int     InpMaxSpreadPoints    = 0;            // Max spread in points (0 = off)
input bool    InpUseSession         = true;         // Trade only inside session hours
input int     InpSessionStartHour   = 9;            // Session start (SERVER time, hour)
input int     InpSessionEndHour     = 21;           // Session end (SERVER time, hour)
input bool    InpNoFridayLate       = true;         // No new trades on Friday after hour below
input int     InpFridayCutoffHour   = 18;           // Friday cutoff (SERVER time, hour)
input int     InpSlippagePoints     = 30;           // Max slippage (points)

//--- Globals
CTrade   g_trade;
int      g_hFastEMA   = INVALID_HANDLE;
int      g_hSlowEMA   = INVALID_HANDLE;
int      g_hADX       = INVALID_HANDLE;
int      g_hPullEMA   = INVALID_HANDLE;
int      g_hRSI       = INVALID_HANDLE;
int      g_hATR       = INVALID_HANDLE;
datetime g_lastBar    = 0;
string   g_peakKey    = "";
bool     g_ddAlerted  = false;

//+------------------------------------------------------------------+
int OnInit()
{
   if(InpMagic == 0)
   {
      Print("Magic Number must not be 0.");
      return INIT_PARAMETERS_INCORRECT;
   }
   if(InpRiskPercent <= 0.0 || InpRiskPercent > 10.0)
   {
      Print("Risk per trade must be between 0 and 10%.");
      return INIT_PARAMETERS_INCORRECT;
   }
   if(InpSL_ATR <= 0.0 || InpRewardRisk <= 0.0)
   {
      Print("SL ATR multiplier and R:R must be positive.");
      return INIT_PARAMETERS_INCORRECT;
   }
   if(PeriodSeconds(InpTrendTF) < PeriodSeconds(InpSignalTF))
   {
      Print("Trend timeframe must be equal to or higher than the signal timeframe.");
      return INIT_PARAMETERS_INCORRECT;
   }

   g_trade.SetExpertMagicNumber(InpMagic);
   g_trade.SetDeviationInPoints(InpSlippagePoints);
   g_trade.SetTypeFillingBySymbol(_Symbol);
   g_trade.SetMarginMode();

   g_hFastEMA = iMA(_Symbol, InpTrendTF, InpFastEMA, 0, MODE_EMA, PRICE_CLOSE);
   g_hSlowEMA = iMA(_Symbol, InpTrendTF, InpSlowEMA, 0, MODE_EMA, PRICE_CLOSE);
   g_hADX     = iADX(_Symbol, InpTrendTF, InpADXPeriod);
   g_hPullEMA = iMA(_Symbol, InpSignalTF, InpPullbackEMA, 0, MODE_EMA, PRICE_CLOSE);
   g_hRSI     = iRSI(_Symbol, InpSignalTF, InpRSIPeriod, PRICE_CLOSE);
   g_hATR     = iATR(_Symbol, InpSignalTF, InpATRPeriod);

   if(g_hFastEMA == INVALID_HANDLE || g_hSlowEMA == INVALID_HANDLE || g_hADX == INVALID_HANDLE ||
      g_hPullEMA == INVALID_HANDLE || g_hRSI == INVALID_HANDLE || g_hATR == INVALID_HANDLE)
   {
      Print("Failed to create indicator handles. Error: ", GetLastError());
      return INIT_FAILED;
   }

   g_peakKey = "STEA_PEAK_" + IntegerToString((long)InpMagic);
   double eq = AccountInfoDouble(ACCOUNT_EQUITY);
   if(!GlobalVariableCheck(g_peakKey) || GlobalVariableGet(g_peakKey) < eq)
      GlobalVariableSet(g_peakKey, eq);

   PrintFormat("ShelbyTrendEA started on %s | Magic %I64u | Risk %.2f%%", _Symbol, InpMagic, InpRiskPercent);
   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   if(g_hFastEMA != INVALID_HANDLE) IndicatorRelease(g_hFastEMA);
   if(g_hSlowEMA != INVALID_HANDLE) IndicatorRelease(g_hSlowEMA);
   if(g_hADX     != INVALID_HANDLE) IndicatorRelease(g_hADX);
   if(g_hPullEMA != INVALID_HANDLE) IndicatorRelease(g_hPullEMA);
   if(g_hRSI     != INVALID_HANDLE) IndicatorRelease(g_hRSI);
   if(g_hATR     != INVALID_HANDLE) IndicatorRelease(g_hATR);
}

//+------------------------------------------------------------------+
void OnTick()
{
   UpdatePeakEquity();
   ManagePositions();

   //--- Act on new signal-TF bar only (closed-bar logic, no repainting)
   datetime barTime = iTime(_Symbol, InpSignalTF, 0);
   if(barTime == 0 || barTime == g_lastBar)
      return;
   g_lastBar = barTime;

   if(!TradingAllowed())
      return;
   if(CountOwnPositions() > 0)
      return;

   int signal = GetSignal();   // 1 = buy, -1 = sell, 0 = none
   if(signal != 0)
      OpenTrade(signal);
}

//+------------------------------------------------------------------+
//| Read one value from an indicator buffer                          |
//+------------------------------------------------------------------+
bool GetValue(const int handle, const int buffer, const int shift, double &value)
{
   double arr[1];
   if(CopyBuffer(handle, buffer, shift, 1, arr) != 1)
      return false;
   value = arr[0];
   return true;
}

//+------------------------------------------------------------------+
//| Signal logic                                                     |
//+------------------------------------------------------------------+
int GetSignal()
{
   double fast, slow, adx, pullEma, rsi1, rsi2;
   if(!GetValue(g_hFastEMA, 0, 1, fast))    return 0;
   if(!GetValue(g_hSlowEMA, 0, 1, slow))    return 0;
   if(!GetValue(g_hADX,     0, 1, adx))     return 0;   // buffer 0 = MAIN_LINE
   if(!GetValue(g_hPullEMA, 0, 1, pullEma)) return 0;
   if(!GetValue(g_hRSI,     0, 1, rsi1))    return 0;
   if(!GetValue(g_hRSI,     0, 2, rsi2))    return 0;

   double trendClose = iClose(_Symbol, InpTrendTF, 1);
   double o = iOpen (_Symbol, InpSignalTF, 1);
   double h = iHigh (_Symbol, InpSignalTF, 1);
   double l = iLow  (_Symbol, InpSignalTF, 1);
   double c = iClose(_Symbol, InpSignalTF, 1);
   if(trendClose == 0.0 || c == 0.0)
      return 0;

   if(adx < InpMinADX)
      return 0;

   bool upTrend   = (fast > slow && trendClose > fast);
   bool downTrend = (fast < slow && trendClose < fast);

   //--- Buy: uptrend, candle dipped into pullback EMA and closed back above it, bullish, RSI turning up
   if(upTrend && l <= pullEma && c > pullEma && c > o &&
      rsi1 > rsi2 && rsi1 > InpRSIBuyMin && rsi1 < InpRSIBuyMax)
      return 1;

   //--- Sell: mirror
   if(downTrend && h >= pullEma && c < pullEma && c < o &&
      rsi1 < rsi2 && rsi1 > InpRSISellMin && rsi1 < InpRSISellMax)
      return -1;

   return 0;
}

//+------------------------------------------------------------------+
//| Open a trade with ATR stop and R:R target                         |
//+------------------------------------------------------------------+
void OpenTrade(const int signal)
{
   double atr;
   if(!GetValue(g_hATR, 0, 1, atr) || atr <= 0.0)
      return;

   MqlTick tick;
   if(!SymbolInfoTick(_Symbol, tick))
      return;

   double point     = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   int    digits    = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double stopsLvl  = (double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * point;

   double slDist = MathMax(atr * InpSL_ATR, stopsLvl + 5 * point);
   double tpDist = slDist * InpRewardRisk;

   ENUM_ORDER_TYPE type = (signal > 0) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
   double entry = (signal > 0) ? tick.ask : tick.bid;
   double sl    = (signal > 0) ? entry - slDist : entry + slDist;
   double tp    = (signal > 0) ? entry + tpDist : entry - tpDist;
   sl = NormalizeDouble(sl, digits);
   tp = NormalizeDouble(tp, digits);

   double lots = CalcLots(type, entry, sl);
   if(lots <= 0.0)
      return;

   bool ok = (signal > 0) ? g_trade.Buy (lots, _Symbol, 0.0, sl, tp, InpTradeComment)
                          : g_trade.Sell(lots, _Symbol, 0.0, sl, tp, InpTradeComment);
   if(!ok || (g_trade.ResultRetcode() != TRADE_RETCODE_DONE && g_trade.ResultRetcode() != TRADE_RETCODE_PLACED))
      PrintFormat("Order failed: retcode %u (%s)", g_trade.ResultRetcode(), g_trade.ResultRetcodeDescription());
   else
      PrintFormat("%s %.2f lots @ %s | SL %s | TP %s", (signal > 0 ? "BUY" : "SELL"), lots,
                  DoubleToString(entry, digits), DoubleToString(sl, digits), DoubleToString(tp, digits));
}

//+------------------------------------------------------------------+
//| Lot size from risk % and stop distance                            |
//+------------------------------------------------------------------+
double CalcLots(const ENUM_ORDER_TYPE type, const double entry, const double sl)
{
   double equity  = AccountInfoDouble(ACCOUNT_EQUITY);
   double minLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double maxLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double step    = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   if(equity <= 0.0 || step <= 0.0)
      return 0.0;

   double pnlOneLot = 0.0;
   if(!OrderCalcProfit(type, _Symbol, 1.0, entry, sl, pnlOneLot))
   {
      Print("OrderCalcProfit failed: ", GetLastError());
      return 0.0;
   }
   double lossPerLot = MathAbs(pnlOneLot);
   if(lossPerLot <= 0.0)
      return 0.0;

   double riskMoney = equity * InpRiskPercent / 100.0;
   double lots = MathFloor((riskMoney / lossPerLot) / step) * step;

   if(lots < minLot)
   {
      double riskAtMin = lossPerLot * minLot / equity * 100.0;
      if(riskAtMin <= InpMaxRiskAtMinLot)
      {
         lots = minLot;
         PrintFormat("Using min lot %.2f (risk %.2f%% of equity).", minLot, riskAtMin);
      }
      else
      {
         PrintFormat("Trade skipped: min lot would risk %.2f%% of equity (limit %.2f%%). Use a cent account or more capital.",
                     riskAtMin, InpMaxRiskAtMinLot);
         return 0.0;
      }
   }

   lots = MathMin(lots, MathMin(maxLot, InpMaxLots));

   //--- Margin check: shrink until it fits the allowed share of free margin
   double freeMargin = AccountInfoDouble(ACCOUNT_MARGIN_FREE);
   double allowed    = freeMargin * InpMaxMarginUsePct / 100.0;
   double margin     = 0.0;
   while(lots >= minLot)
   {
      if(!OrderCalcMargin(type, _Symbol, lots, entry, margin))
         return 0.0;
      if(margin <= allowed)
         break;
      lots -= step;
   }
   if(lots < minLot)
   {
      Print("Trade skipped: not enough free margin.");
      return 0.0;
   }

   int volDigits = (int)MathMax(0.0, MathCeil(-MathLog10(step)));
   return NormalizeDouble(lots, volDigits);
}

//+------------------------------------------------------------------+
//| Break-even and ATR trailing for this EA's positions only          |
//+------------------------------------------------------------------+
void ManagePositions()
{
   if(CountOwnPositions() == 0)
      return;

   double atr;
   if(!GetValue(g_hATR, 0, 1, atr) || atr <= 0.0)
      return;

   MqlTick tick;
   if(!SymbolInfoTick(_Symbol, tick))
      return;

   double point    = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   int    digits   = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double minDist  = (double)MathMax(SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL),
                                     SymbolInfoInteger(_Symbol, SYMBOL_TRADE_FREEZE_LEVEL)) * point;
   double minStep  = 5 * point;   // avoid spamming tiny modifications

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !IsOwnPosition())
         continue;

      long   type  = PositionGetInteger(POSITION_TYPE);
      double open  = PositionGetDouble(POSITION_PRICE_OPEN);
      double sl    = PositionGetDouble(POSITION_SL);
      double tp    = PositionGetDouble(POSITION_TP);
      if(sl == 0.0)
         continue;

      double newSL = sl;

      if(type == POSITION_TYPE_BUY)
      {
         double profitDist = tick.bid - open;
         if(sl < open)
         {
            double riskDist = open - sl;
            if(profitDist >= riskDist * InpBE_TriggerR)
               newSL = open + InpBE_LockPoints * point;
         }
         else if(InpTrail_ATR > 0.0)
         {
            double trail = tick.bid - atr * InpTrail_ATR;
            if(trail > sl + minStep)
               newSL = trail;
         }
         newSL = NormalizeDouble(newSL, digits);
         if(newSL > sl + point / 2 && newSL <= tick.bid - minDist)
         {
            if(!g_trade.PositionModify(ticket, newSL, tp))
               PrintFormat("Modify failed #%I64u: %u", ticket, g_trade.ResultRetcode());
         }
      }
      else if(type == POSITION_TYPE_SELL)
      {
         double profitDist = open - tick.ask;
         if(sl > open)
         {
            double riskDist = sl - open;
            if(profitDist >= riskDist * InpBE_TriggerR)
               newSL = open - InpBE_LockPoints * point;
         }
         else if(InpTrail_ATR > 0.0)
         {
            double trail = tick.ask + atr * InpTrail_ATR;
            if(trail < sl - minStep)
               newSL = trail;
         }
         newSL = NormalizeDouble(newSL, digits);
         if(newSL < sl - point / 2 && newSL >= tick.ask + minDist)
         {
            if(!g_trade.PositionModify(ticket, newSL, tp))
               PrintFormat("Modify failed #%I64u: %u", ticket, g_trade.ResultRetcode());
         }
      }
   }
}

//+------------------------------------------------------------------+
//| Gatekeeper: all safety checks before a new trade                  |
//+------------------------------------------------------------------+
bool TradingAllowed()
{
   if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) || !MQLInfoInteger(MQL_TRADE_ALLOWED))
      return false;
   if(SymbolInfoInteger(_Symbol, SYMBOL_TRADE_MODE) != SYMBOL_TRADE_MODE_FULL)
      return false;

   MqlDateTime t;
   TimeToStruct(TimeCurrent(), t);

   if(InpUseSession)
   {
      bool inSession = (InpSessionStartHour <= InpSessionEndHour)
                       ? (t.hour >= InpSessionStartHour && t.hour < InpSessionEndHour)
                       : (t.hour >= InpSessionStartHour || t.hour < InpSessionEndHour);
      if(!inSession)
         return false;
   }
   if(InpNoFridayLate && t.day_of_week == 5 && t.hour >= InpFridayCutoffHour)
      return false;

   //--- Spread filter
   double atr;
   if(!GetValue(g_hATR, 0, 1, atr) || atr <= 0.0)
      return false;
   MqlTick tick;
   if(!SymbolInfoTick(_Symbol, tick))
      return false;
   double spread = tick.ask - tick.bid;
   double point  = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   if(spread > atr * InpMaxSpreadATR)
      return false;
   if(InpMaxSpreadPoints > 0 && spread / point > InpMaxSpreadPoints)
      return false;

   //--- Drawdown from peak equity
   double eq   = AccountInfoDouble(ACCOUNT_EQUITY);
   double peak = GlobalVariableCheck(g_peakKey) ? GlobalVariableGet(g_peakKey) : eq;
   if(peak > 0.0 && eq < peak * (1.0 - InpMaxDrawdownPct / 100.0))
   {
      if(!g_ddAlerted)
      {
         Alert(StringFormat("ShelbyTrendEA (%s): equity drawdown limit hit. New trades stopped.", _Symbol));
         g_ddAlerted = true;
      }
      return false;
   }

   //--- Daily loss and daily trade count (this EA + this symbol only)
   double realizedToday = 0.0;
   int    tradesToday   = 0;
   TodayStats(realizedToday, tradesToday);

   double floating = 0.0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(PositionGetTicket(i) == 0 || !IsOwnPosition())
         continue;
      floating += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
   }

   double dayStartBalance = AccountInfoDouble(ACCOUNT_BALANCE) - realizedToday;
   if(dayStartBalance > 0.0 && (realizedToday + floating) <= -dayStartBalance * InpDailyLossPct / 100.0)
      return false;
   if(tradesToday >= InpMaxTradesPerDay)
      return false;

   return true;
}

//+------------------------------------------------------------------+
//| Today's realized P/L and entries for this EA on this symbol       |
//+------------------------------------------------------------------+
void TodayStats(double &profit, int &entries)
{
   profit  = 0.0;
   entries = 0;
   datetime dayStart = iTime(_Symbol, PERIOD_D1, 0);
   if(dayStart == 0 || !HistorySelect(dayStart, TimeCurrent() + 60))
      return;

   int total = HistoryDealsTotal();
   for(int i = 0; i < total; i++)
   {
      ulong deal = HistoryDealGetTicket(i);
      if(deal == 0)
         continue;
      if((ulong)HistoryDealGetInteger(deal, DEAL_MAGIC) != InpMagic)
         continue;
      if(HistoryDealGetString(deal, DEAL_SYMBOL) != _Symbol)
         continue;

      long entry = HistoryDealGetInteger(deal, DEAL_ENTRY);
      if(entry == DEAL_ENTRY_IN)
         entries++;

      profit += HistoryDealGetDouble(deal, DEAL_PROFIT)
              + HistoryDealGetDouble(deal, DEAL_SWAP)
              + HistoryDealGetDouble(deal, DEAL_COMMISSION);
   }
}

//+------------------------------------------------------------------+
//| Position filters: Magic Number + symbol                           |
//+------------------------------------------------------------------+
bool IsOwnPosition()
{
   return ((ulong)PositionGetInteger(POSITION_MAGIC) == InpMagic &&
           PositionGetString(POSITION_SYMBOL) == _Symbol);
}

int CountOwnPositions()
{
   int count = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(PositionGetTicket(i) == 0)
         continue;
      if(IsOwnPosition())
         count++;
   }
   return count;
}

//+------------------------------------------------------------------+
void UpdatePeakEquity()
{
   double eq = AccountInfoDouble(ACCOUNT_EQUITY);
   if(!GlobalVariableCheck(g_peakKey) || eq > GlobalVariableGet(g_peakKey))
      GlobalVariableSet(g_peakKey, eq);
}
//+------------------------------------------------------------------+
