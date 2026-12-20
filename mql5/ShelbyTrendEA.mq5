//+------------------------------------------------------------------+
//|                                              ShelbyTrendEA.mq5   |
//|  Multi-strategy EA for Forex majors and XAUUSD (MetaTrader 5)    |
//|                                                                  |
//|  Strategies (each can be switched on/off):                       |
//|   1. Trend Pullback   - H1 EMA50/200 + ADX trend, M15 EMA21 dip  |
//|   2. Two Candles      - M30 impulsive 2-candle box, limit at 50% |
//|   3. Asian Breakout   - Asian range, stop orders into London     |
//|   4. Bollinger Re-entry - candle opens outside, closes inside,   |
//|                          ONLY in trend direction, NO grid/hedge  |
//|   5. Mother Bar      - H4 big-candle break, retest, pin bar     |
//|                                                                  |
//|  Every position has its own SL and TP. No martingale, no grid,   |
//|  no averaging down, no lot increase after a loss.                |
//|                                                                  |
//|  Magic Numbers: strategy N uses (InpMagic + N), N = 1..5. Only   |
//|  positions/orders with those magics on its own symbol are used.  |
//+------------------------------------------------------------------+
#property copyright "ShelbyTrendEA"
#property version   "2.10"
#property description "Multi-strategy EA: trend pullback, two candles, Asian breakout, Bollinger re-entry, mother bar."
#property description "Risk-based lot size from the stop loss. No grid, no martingale."

#include <Trade/Trade.mqh>

//--- strategy ids (added to InpMagic)
#define STRAT_TREND   1
#define STRAT_TWOC    2
#define STRAT_ASIA    3
#define STRAT_BB      4
#define STRAT_MB      5
#define STRAT_COUNT   5

//=== Identity
input group "=== Identity (multi-EA safety) ==="
input ulong   InpMagic              = 7714020;      // Base Magic (strategies use Base+1..Base+5)
input string  InpTradeComment       = "ShelbyEA";   // Order comment prefix

//=== Strategy switches
input group "=== Strategies ON/OFF ==="
input bool    InpUseTrend           = true;         // 1. Trend Pullback
input bool    InpUseTwoCandles      = true;         // 2. Two Candles (M30 box, M5-style limit entry)
input bool    InpUseAsia            = true;         // 3. Asian Range Breakout
input bool    InpUseBB              = true;         // 4. Bollinger Re-entry (trend-filtered)
input bool    InpUseMotherBar       = true;         // 5. Mother Bar break & retest (H4)

//=== Shared trend filter
input group "=== Trend filter (shared) ==="
input ENUM_TIMEFRAMES InpTrendTF    = PERIOD_H1;    // Trend timeframe
input int     InpFastEMA            = 50;           // Fast EMA
input int     InpSlowEMA            = 200;          // Slow EMA
input int     InpADXPeriod          = 14;           // ADX period
input double  InpMinADX             = 20.0;         // Minimum ADX for Trend Pullback

//=== 1. Trend Pullback
input group "=== 1. Trend Pullback ==="
input ENUM_TIMEFRAMES InpSignalTF   = PERIOD_M15;   // Signal timeframe (also used for ATR/trailing)
input int     InpPullbackEMA        = 21;           // Pullback EMA
input int     InpRSIPeriod          = 14;           // RSI period
input double  InpRSIBuyMin          = 40.0;         // Buy: RSI above
input double  InpRSIBuyMax          = 70.0;         // Buy: RSI below
input double  InpRSISellMin         = 30.0;         // Sell: RSI above
input double  InpRSISellMax         = 60.0;         // Sell: RSI below

//=== 2. Two Candles
input group "=== 2. Two Candles ==="
input ENUM_TIMEFRAMES InpTCRoadmapTF = PERIOD_M30;  // Roadmap timeframe
input double  InpTCImpulseATR       = 1.0;          // 1st candle body >= ATR x this
input double  InpTCMinBodyRatio     = 0.6;          // 1st candle body / range >= this
input double  InpTCRetrace          = 0.5;          // Limit entry at this retrace of the box (0.5 = 50%)
input double  InpTCSLBufferATR      = 0.1;          // SL buffer beyond box (x roadmap ATR)
input int     InpTCExpiryBars       = 2;            // Delete limit after N roadmap bars
input bool    InpTCUseTrend         = true;         // Require H1 trend agreement

//=== 3. Asian Breakout
input group "=== 3. Asian Range Breakout (SERVER time) ==="
input int     InpAsiaStartHour      = 0;            // Asian range start hour
input int     InpAsiaEndHour        = 8;            // Asian range end hour (orders placed after this)
input int     InpLondonEndHour      = 16;           // Delete unfilled orders at this hour
input double  InpAsiaMinATR         = 1.5;          // Min range height (x signal ATR)
input double  InpAsiaMaxATR         = 10.0;         // Max range height (x signal ATR)
input double  InpAsiaBufferATR      = 0.1;          // Entry buffer beyond range (x signal ATR)
input bool    InpAsiaSLMid          = true;         // SL at range middle (false = opposite side)
input bool    InpAsiaFakeoutExit    = true;         // Close if a candle closes back inside the range
input bool    InpAsiaUseTrend       = false;        // Only break out in H1 trend direction

//=== 4. Bollinger Re-entry
input group "=== 4. Bollinger Re-entry ==="
input int     InpBBPeriod           = 20;           // Bollinger period
input double  InpBBDeviation        = 2.0;          // Bollinger deviation

//=== 5. Mother Bar
input group "=== 5. Mother Bar break & retest ==="
input ENUM_TIMEFRAMES InpMBTF       = PERIOD_H4;    // Mother Bar timeframe
input int     InpMBLookback         = 12;           // Bars back to search for a mother bar
input double  InpMBMinATR           = 1.2;          // Mother bar range >= ATR x this
input double  InpMBRetestATR        = 0.2;          // Retest tolerance beyond mother high/low (x ATR)
input double  InpMBMinWick          = 0.6;          // Pin bar: rejection wick >= this share of range
input double  InpMBMaxBody          = 0.35;         // Pin bar: body <= this share of range
input double  InpMBSLBufferATR      = 0.1;          // SL buffer beyond pin bar (x ATR)
input double  InpMBRewardRisk       = 3.0;          // Mother Bar take profit R:R
input bool    InpMBUseTrend         = false;        // Require H1 trend agreement

//=== Exits
input group "=== Exits (Trend + Bollinger use ATR SL) ==="
input int     InpATRPeriod          = 14;           // ATR period
input double  InpSL_ATR             = 1.5;          // Stop loss = ATR x this
input double  InpRewardRisk         = 2.0;          // Take profit = SL distance x this (all strategies)
input double  InpBE_TriggerR        = 1.0;          // Break-even at this many R (0 = off)
input double  InpBE_LockPoints      = 10;           // Points locked beyond entry at break-even
input double  InpTrail_ATR          = 1.0;          // Trailing distance = ATR x this (0 = off)

//=== Risk
input group "=== Risk management ==="
input double  InpRiskPercent        = 2.0;          // Risk per trade (% of equity)
input double  InpMaxRiskAtMinLot    = 5.0;          // Max % risk allowed when forced to min lot
input double  InpMaxLots            = 5.0;          // Hard cap on lot size
input double  InpMaxMarginUsePct    = 30.0;         // Max % of free margin one trade may use
input int     InpMaxOpenTrades      = 1;            // Max open positions at once (all strategies)
input double  InpDailyLossPct       = 6.0;          // Stop for the day after this loss %
input int     InpMaxTradesPerDay    = 4;            // Max new trades per day (all strategies)
input double  InpMaxDrawdownPct     = 30.0;         // Stop new trades at this % drop from peak equity
input bool    InpResetPeak          = false;        // Reset stored peak equity on start

//=== Filters
input group "=== Filters ==="
input double  InpMaxSpreadATR       = 0.20;         // Max spread as fraction of signal ATR
input int     InpMaxSpreadPoints    = 0;            // Max spread in points (0 = off)
input bool    InpUseSession         = true;         // Session filter (strategies 1, 2, 4)
input int     InpSessionStartHour   = 8;            // Session start (SERVER hour)
input int     InpSessionEndHour     = 21;           // Session end (SERVER hour)
input bool    InpUseNews            = true;         // High-impact news filter (live only, MT5 calendar)
input int     InpNewsBeforeMin      = 30;           // Pause minutes before news
input int     InpNewsAfterMin       = 30;           // Pause minutes after news
input bool    InpNoFridayLate       = true;         // No new trades Friday after cutoff
input int     InpFridayCutoffHour   = 18;           // Friday cutoff (SERVER hour)
input bool    InpFridayCloseAll     = false;        // Close EA positions Friday at hour below
input int     InpFridayCloseHour    = 21;           // Friday close hour (SERVER hour)
input int     InpSlippagePoints     = 30;           // Max slippage (points)
input bool    InpShowPanel          = true;         // Show status panel on chart

//--- globals
CTrade   g_trade;
int      g_hFastEMA = INVALID_HANDLE, g_hSlowEMA = INVALID_HANDLE, g_hADX = INVALID_HANDLE;
int      g_hPullEMA = INVALID_HANDLE, g_hRSI = INVALID_HANDLE, g_hATR = INVALID_HANDLE;
int      g_hATR_RM  = INVALID_HANDLE, g_hBB = INVALID_HANDLE, g_hATR_MB = INVALID_HANDLE;
datetime g_lastSignalBar = 0, g_lastRoadmapBar = 0, g_lastMBBar = 0, g_asiaDay = 0;
string   g_peakKey   = "";
bool     g_ddAlerted = false;
string   g_block     = "";          // reason new trades are blocked (panel)
datetime g_newsTimes[];
datetime g_newsLoaded = 0;

//+------------------------------------------------------------------+
//| Init                                                             |
//+------------------------------------------------------------------+
int OnInit()
{
   if(InpMagic == 0 || InpMagic > ULONG_MAX - 10)
   { Print("Invalid Magic Number."); return INIT_PARAMETERS_INCORRECT; }
   if(InpRiskPercent <= 0.0 || InpRiskPercent > 10.0)
   { Print("Risk per trade must be between 0 and 10%."); return INIT_PARAMETERS_INCORRECT; }
   if(InpSL_ATR <= 0.0 || InpRewardRisk <= 0.0)
   { Print("SL ATR multiplier and R:R must be positive."); return INIT_PARAMETERS_INCORRECT; }
   if(InpAsiaStartHour < 0 || InpAsiaEndHour > 23 || InpAsiaStartHour >= InpAsiaEndHour || InpLondonEndHour <= InpAsiaEndHour)
   { Print("Asian hours must satisfy: 0 <= start < end < London end <= 24."); return INIT_PARAMETERS_INCORRECT; }
   if(InpTCRetrace <= 0.0 || InpTCRetrace >= 1.0)
   { Print("Two Candles retrace must be between 0 and 1."); return INIT_PARAMETERS_INCORRECT; }
   if(InpMBLookback < 4 || InpMBLookback > 100)
   { Print("Mother Bar lookback must be between 4 and 100."); return INIT_PARAMETERS_INCORRECT; }
   if(InpMaxOpenTrades < 1)
   { Print("Max open trades must be at least 1."); return INIT_PARAMETERS_INCORRECT; }

   g_trade.SetDeviationInPoints(InpSlippagePoints);
   g_trade.SetTypeFillingBySymbol(_Symbol);
   g_trade.SetMarginMode();

   g_hFastEMA = iMA(_Symbol, InpTrendTF, InpFastEMA, 0, MODE_EMA, PRICE_CLOSE);
   g_hSlowEMA = iMA(_Symbol, InpTrendTF, InpSlowEMA, 0, MODE_EMA, PRICE_CLOSE);
   g_hADX     = iADX(_Symbol, InpTrendTF, InpADXPeriod);
   g_hPullEMA = iMA(_Symbol, InpSignalTF, InpPullbackEMA, 0, MODE_EMA, PRICE_CLOSE);
   g_hRSI     = iRSI(_Symbol, InpSignalTF, InpRSIPeriod, PRICE_CLOSE);
   g_hATR     = iATR(_Symbol, InpSignalTF, InpATRPeriod);
   g_hATR_RM  = iATR(_Symbol, InpTCRoadmapTF, InpATRPeriod);
   g_hBB      = iBands(_Symbol, InpSignalTF, InpBBPeriod, 0, InpBBDeviation, PRICE_CLOSE);
   g_hATR_MB  = iATR(_Symbol, InpMBTF, InpATRPeriod);

   if(g_hFastEMA == INVALID_HANDLE || g_hSlowEMA == INVALID_HANDLE || g_hADX == INVALID_HANDLE ||
      g_hPullEMA == INVALID_HANDLE || g_hRSI == INVALID_HANDLE || g_hATR == INVALID_HANDLE ||
      g_hATR_RM == INVALID_HANDLE || g_hBB == INVALID_HANDLE || g_hATR_MB == INVALID_HANDLE)
   { Print("Failed to create indicator handles. Error: ", GetLastError()); return INIT_FAILED; }

   g_peakKey = "SHELBY_PEAK_" + IntegerToString((long)InpMagic);
   double eq = AccountInfoDouble(ACCOUNT_EQUITY);
   if(InpResetPeak || !GlobalVariableCheck(g_peakKey) || GlobalVariableGet(g_peakKey) < eq)
      GlobalVariableSet(g_peakKey, eq);

   PrintFormat("ShelbyEA v2.1 on %s | Base Magic %I64u | Risk %.2f%% | Max open %d",
               _Symbol, InpMagic, InpRiskPercent, InpMaxOpenTrades);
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
   if(g_hATR_RM  != INVALID_HANDLE) IndicatorRelease(g_hATR_RM);
   if(g_hBB      != INVALID_HANDLE) IndicatorRelease(g_hBB);
   if(g_hATR_MB  != INVALID_HANDLE) IndicatorRelease(g_hATR_MB);
   Comment("");
}

//+------------------------------------------------------------------+
//| Main loop                                                        |
//+------------------------------------------------------------------+
void OnTick()
{
   UpdatePeakEquity();
   FridayClose();
   ManagePendings();
   ManagePositions();

   bool newSignalBar  = IsNewBar(InpSignalTF,    g_lastSignalBar);
   bool newRoadmapBar = IsNewBar(InpTCRoadmapTF, g_lastRoadmapBar);
   bool newMBBar      = IsNewBar(InpMBTF,        g_lastMBBar);

   if(newSignalBar && InpUseAsia && InpAsiaFakeoutExit)
      AsiaFakeoutExit();

   bool canTrade = CommonChecks();

   if(canTrade)
   {
      if(InpUseAsia)
         CheckAsia();
      if(newSignalBar && InpUseTrend && SessionOK())
         CheckTrendPullback();
      if(newSignalBar && InpUseBB && SessionOK())
         CheckBollinger();
      if(newRoadmapBar && InpUseTwoCandles && SessionOK())
         CheckTwoCandles();
      if(newMBBar && InpUseMotherBar)
         CheckMotherBar();
   }

   if(InpShowPanel)
      DrawPanel();
}

//+------------------------------------------------------------------+
//| Helpers                                                          |
//+------------------------------------------------------------------+
bool IsNewBar(const ENUM_TIMEFRAMES tf, datetime &last)
{
   datetime t = iTime(_Symbol, tf, 0);
   if(t == 0 || t == last)
      return false;
   last = t;
   return true;
}

bool GetValue(const int handle, const int buffer, const int shift, double &value)
{
   double arr[1];
   if(CopyBuffer(handle, buffer, shift, 1, arr) != 1)
      return false;
   value = arr[0];
   return true;
}

ulong StratMagic(const int id)     { return InpMagic + (ulong)id; }
bool  IsOwnMagic(const ulong m)    { return (m > InpMagic && m <= InpMagic + STRAT_COUNT); }
int   StratOf(const ulong m)       { return (int)(m - InpMagic); }

string StratName(const int id)
{
   switch(id)
   {
      case STRAT_TREND: return "Trend";
      case STRAT_TWOC:  return "TwoCandles";
      case STRAT_ASIA:  return "Asia";
      case STRAT_BB:    return "Bollinger";
      case STRAT_MB:    return "MotherBar";
   }
   return "?";
}

int VolumeDigits()
{
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   return (int)MathMax(0.0, MathCeil(-MathLog10(step)));
}

//--- trend direction from the trend timeframe: 1 up, -1 down, 0 none
int TrendDir(const bool requireADX)
{
   double fast, slow, adx;
   if(!GetValue(g_hFastEMA, 0, 1, fast) || !GetValue(g_hSlowEMA, 0, 1, slow))
      return 0;
   if(requireADX)
   {
      if(!GetValue(g_hADX, 0, 1, adx) || adx < InpMinADX)
         return 0;
   }
   double c = iClose(_Symbol, InpTrendTF, 1);
   if(c == 0.0)
      return 0;
   if(fast > slow && c > fast) return 1;
   if(fast < slow && c < fast) return -1;
   return 0;
}

//+------------------------------------------------------------------+
//| Counting own positions / orders                                  |
//+------------------------------------------------------------------+
int CountPositions(const int stratId = 0)
{
   int n = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(PositionGetTicket(i) == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      ulong m = (ulong)PositionGetInteger(POSITION_MAGIC);
      if(!IsOwnMagic(m)) continue;
      if(stratId == 0 || StratOf(m) == stratId) n++;
   }
   return n;
}

int CountPendings(const int stratId = 0)
{
   int n = 0;
   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      ulong t = OrderGetTicket(i);
      if(t == 0) continue;
      if(OrderGetString(ORDER_SYMBOL) != _Symbol) continue;
      ulong m = (ulong)OrderGetInteger(ORDER_MAGIC);
      if(!IsOwnMagic(m)) continue;
      if(stratId == 0 || StratOf(m) == stratId) n++;
   }
   return n;
}

void DeletePendings(const int stratId = 0)
{
   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      ulong t = OrderGetTicket(i);
      if(t == 0) continue;
      if(OrderGetString(ORDER_SYMBOL) != _Symbol) continue;
      ulong m = (ulong)OrderGetInteger(ORDER_MAGIC);
      if(!IsOwnMagic(m)) continue;
      if(stratId != 0 && StratOf(m) != stratId) continue;
      if(!g_trade.OrderDelete(t))
         PrintFormat("Delete order #%I64u failed: %u", t, g_trade.ResultRetcode());
   }
}

//+------------------------------------------------------------------+
//| Safety gate for any NEW setup                                    |
//+------------------------------------------------------------------+
bool CommonChecks()
{
   g_block = "";
   if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) || !MQLInfoInteger(MQL_TRADE_ALLOWED))
   { g_block = "AutoTrading disabled"; return false; }
   if(SymbolInfoInteger(_Symbol, SYMBOL_TRADE_MODE) != SYMBOL_TRADE_MODE_FULL)
   { g_block = "Symbol not fully tradable"; return false; }

   MqlDateTime t;
   TimeToStruct(TimeCurrent(), t);
   if(t.day_of_week == 0 || t.day_of_week == 6)
   { g_block = "Weekend"; return false; }
   if(InpNoFridayLate && t.day_of_week == 5 && t.hour >= InpFridayCutoffHour)
   { g_block = "Friday cutoff"; return false; }

   if(CountPositions() >= InpMaxOpenTrades)
   { g_block = "Max open trades"; return false; }

   if(NewsBlocked())
   { g_block = "High-impact news window"; return false; }

   if(!SpreadOK())
   { g_block = "Spread too wide"; return false; }

   //--- drawdown from peak equity
   double eq   = AccountInfoDouble(ACCOUNT_EQUITY);
   double peak = GlobalVariableCheck(g_peakKey) ? GlobalVariableGet(g_peakKey) : eq;
   if(peak > 0.0 && eq < peak * (1.0 - InpMaxDrawdownPct / 100.0))
   {
      if(!g_ddAlerted)
      {
         Alert(StringFormat("ShelbyEA (%s): equity drawdown limit hit. New trades stopped.", _Symbol));
         g_ddAlerted = true;
      }
      g_block = "Max drawdown reached";
      return false;
   }

   //--- daily loss and trade count
   double realized = 0.0;
   int    entries  = 0;
   TodayStats(realized, entries);
   double floating = 0.0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(PositionGetTicket(i) == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(!IsOwnMagic((ulong)PositionGetInteger(POSITION_MAGIC))) continue;
      floating += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
   }
   double dayStartBalance = AccountInfoDouble(ACCOUNT_BALANCE) - realized;
   if(dayStartBalance > 0.0 && (realized + floating) <= -dayStartBalance * InpDailyLossPct / 100.0)
   { g_block = "Daily loss limit"; return false; }
   if(entries >= InpMaxTradesPerDay)
   { g_block = "Max trades today"; return false; }

   return true;
}

bool SessionOK()
{
   if(!InpUseSession)
      return true;
   MqlDateTime t;
   TimeToStruct(TimeCurrent(), t);
   if(InpSessionStartHour <= InpSessionEndHour)
      return (t.hour >= InpSessionStartHour && t.hour < InpSessionEndHour);
   return (t.hour >= InpSessionStartHour || t.hour < InpSessionEndHour);
}

bool SpreadOK()
{
   double atr;
   if(!GetValue(g_hATR, 0, 1, atr) || atr <= 0.0)
      return false;
   MqlTick tick;
   if(!SymbolInfoTick(_Symbol, tick))
      return false;
   double spread = tick.ask - tick.bid;
   if(spread > atr * InpMaxSpreadATR)
      return false;
   if(InpMaxSpreadPoints > 0 && spread / SymbolInfoDouble(_Symbol, SYMBOL_POINT) > InpMaxSpreadPoints)
      return false;
   return true;
}

//--- realized P/L and entries today, this EA's magics on this symbol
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
      ulong d = HistoryDealGetTicket(i);
      if(d == 0) continue;
      if(!IsOwnMagic((ulong)HistoryDealGetInteger(d, DEAL_MAGIC))) continue;
      if(HistoryDealGetString(d, DEAL_SYMBOL) != _Symbol) continue;
      if(HistoryDealGetInteger(d, DEAL_ENTRY) == DEAL_ENTRY_IN)
         entries++;
      profit += HistoryDealGetDouble(d, DEAL_PROFIT)
              + HistoryDealGetDouble(d, DEAL_SWAP)
              + HistoryDealGetDouble(d, DEAL_COMMISSION);
   }
}

//--- high-impact news from the MT5 economic calendar (not available in the tester)
bool NewsBlocked()
{
   if(!InpUseNews || MQLInfoInteger(MQL_TESTER) || MQLInfoInteger(MQL_OPTIMIZATION))
      return false;

   datetime now = TimeTradeServer();
   if(now - g_newsLoaded > 900)
   {
      g_newsLoaded = now;
      ArrayResize(g_newsTimes, 0);
      string curs[2];
      curs[0] = SymbolInfoString(_Symbol, SYMBOL_CURRENCY_BASE);
      curs[1] = SymbolInfoString(_Symbol, SYMBOL_CURRENCY_PROFIT);
      for(int c = 0; c < 2; c++)
      {
         if(c == 1 && curs[1] == curs[0]) break;
         MqlCalendarValue vals[];
         if(CalendarValueHistory(vals, now - 2 * 3600, now + 24 * 3600, NULL, curs[c]) <= 0)
            continue;
         for(int i = 0; i < ArraySize(vals); i++)
         {
            MqlCalendarEvent ev;
            if(!CalendarEventById(vals[i].event_id, ev)) continue;
            if(ev.importance != CALENDAR_IMPORTANCE_HIGH) continue;
            int n = ArraySize(g_newsTimes);
            ArrayResize(g_newsTimes, n + 1);
            g_newsTimes[n] = vals[i].time;
         }
      }
   }

   for(int i = 0; i < ArraySize(g_newsTimes); i++)
      if(now >= g_newsTimes[i] - InpNewsBeforeMin * 60 && now <= g_newsTimes[i] + InpNewsAfterMin * 60)
         return true;
   return false;
}

//+------------------------------------------------------------------+
//| Lot size from risk % and stop distance                           |
//+------------------------------------------------------------------+
double CalcLots(const bool isBuy, const double entry, const double sl)
{
   ENUM_ORDER_TYPE type = isBuy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   double minLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double maxLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double step   = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   if(equity <= 0.0 || step <= 0.0)
      return 0.0;

   double pnl = 0.0;
   if(!OrderCalcProfit(type, _Symbol, 1.0, entry, sl, pnl))
   { Print("OrderCalcProfit failed: ", GetLastError()); return 0.0; }
   double lossPerLot = MathAbs(pnl);
   if(lossPerLot <= 0.0)
      return 0.0;

   double lots = MathFloor((equity * InpRiskPercent / 100.0 / lossPerLot) / step) * step;
   if(lots < minLot)
   {
      double riskAtMin = lossPerLot * minLot / equity * 100.0;
      if(riskAtMin > InpMaxRiskAtMinLot)
      {
         PrintFormat("Trade skipped: min lot would risk %.2f%% of equity (limit %.2f%%). Use a cent account or more capital.",
                     riskAtMin, InpMaxRiskAtMinLot);
         return 0.0;
      }
      lots = minLot;
      PrintFormat("Using min lot %.2f (risk %.2f%% of equity).", minLot, riskAtMin);
   }
   lots = MathMin(lots, MathMin(maxLot, InpMaxLots));

   double allowed = AccountInfoDouble(ACCOUNT_MARGIN_FREE) * InpMaxMarginUsePct / 100.0;
   double margin  = 0.0;
   while(lots >= minLot)
   {
      if(!OrderCalcMargin(type, _Symbol, lots, entry, margin))
         return 0.0;
      if(margin <= allowed)
         break;
      lots -= step;
   }
   if(lots < minLot)
   { Print("Trade skipped: not enough free margin."); return 0.0; }

   return NormalizeDouble(lots, VolumeDigits());
}

//+------------------------------------------------------------------+
//| Order senders                                                    |
//+------------------------------------------------------------------+
bool SendMarket(const int stratId, const bool isBuy, const double slDist, const double rr = 0.0)
{
   MqlTick tick;
   if(!SymbolInfoTick(_Symbol, tick))
      return false;
   int    digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double point  = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   double minD   = (double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * point + 5 * point;
   double dist   = MathMax(slDist, minD);

   double entry = isBuy ? tick.ask : tick.bid;
   double sl    = NormalizeDouble(isBuy ? entry - dist : entry + dist, digits);
   double rrUse = (rr > 0.0) ? rr : InpRewardRisk;
   double tp    = NormalizeDouble(isBuy ? entry + dist * rrUse : entry - dist * rrUse, digits);
   double lots  = CalcLots(isBuy, entry, sl);
   if(lots <= 0.0)
      return false;

   g_trade.SetExpertMagicNumber(StratMagic(stratId));
   string cmt = InpTradeComment + "|" + StratName(stratId);
   bool ok = isBuy ? g_trade.Buy(lots, _Symbol, 0.0, sl, tp, cmt)
                   : g_trade.Sell(lots, _Symbol, 0.0, sl, tp, cmt);
   uint rc = g_trade.ResultRetcode();
   if(!ok || (rc != TRADE_RETCODE_DONE && rc != TRADE_RETCODE_PLACED))
   {
      PrintFormat("[%s] market order failed: %u (%s)", StratName(stratId), rc, g_trade.ResultRetcodeDescription());
      return false;
   }
   PrintFormat("[%s] %s %.2f @ %s SL %s TP %s", StratName(stratId), isBuy ? "BUY" : "SELL", lots,
               DoubleToString(entry, digits), DoubleToString(sl, digits), DoubleToString(tp, digits));
   return true;
}

//--- pending order; type must be BUY_STOP/SELL_STOP/BUY_LIMIT/SELL_LIMIT
bool SendPending(const int stratId, const ENUM_ORDER_TYPE type, double price, double sl)
{
   MqlTick tick;
   if(!SymbolInfoTick(_Symbol, tick))
      return false;
   int    digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double point  = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   double minD   = (double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * point + 2 * point;

   bool isBuy = (type == ORDER_TYPE_BUY_STOP || type == ORDER_TYPE_BUY_LIMIT);
   price = NormalizeDouble(price, digits);
   sl    = NormalizeDouble(sl, digits);

   //--- price must be on the right side of the market
   if(type == ORDER_TYPE_BUY_STOP   && price < tick.ask + minD) return false;
   if(type == ORDER_TYPE_SELL_STOP  && price > tick.bid - minD) return false;
   if(type == ORDER_TYPE_BUY_LIMIT  && price > tick.ask - minD) return false;
   if(type == ORDER_TYPE_SELL_LIMIT && price < tick.bid + minD) return false;

   double dist = MathAbs(price - sl);
   if(dist < minD)
      return false;
   double tp = NormalizeDouble(isBuy ? price + dist * InpRewardRisk : price - dist * InpRewardRisk, digits);

   double lots = CalcLots(isBuy, price, sl);
   if(lots <= 0.0)
      return false;

   g_trade.SetExpertMagicNumber(StratMagic(stratId));
   string cmt = InpTradeComment + "|" + StratName(stratId);
   bool ok = false;
   switch(type)
   {
      case ORDER_TYPE_BUY_STOP:   ok = g_trade.BuyStop  (lots, price, _Symbol, sl, tp, ORDER_TIME_GTC, 0, cmt); break;
      case ORDER_TYPE_SELL_STOP:  ok = g_trade.SellStop (lots, price, _Symbol, sl, tp, ORDER_TIME_GTC, 0, cmt); break;
      case ORDER_TYPE_BUY_LIMIT:  ok = g_trade.BuyLimit (lots, price, _Symbol, sl, tp, ORDER_TIME_GTC, 0, cmt); break;
      case ORDER_TYPE_SELL_LIMIT: ok = g_trade.SellLimit(lots, price, _Symbol, sl, tp, ORDER_TIME_GTC, 0, cmt); break;
      default: return false;
   }
   uint rc = g_trade.ResultRetcode();
   if(!ok || (rc != TRADE_RETCODE_DONE && rc != TRADE_RETCODE_PLACED))
   {
      PrintFormat("[%s] pending order failed: %u (%s)", StratName(stratId), rc, g_trade.ResultRetcodeDescription());
      return false;
   }
   PrintFormat("[%s] %s %.2f @ %s SL %s TP %s", StratName(stratId), EnumToString(type), lots,
               DoubleToString(price, digits), DoubleToString(sl, digits), DoubleToString(tp, digits));
   return true;
}

//+------------------------------------------------------------------+
//| STRATEGY 1: Trend Pullback                                       |
//+------------------------------------------------------------------+
void CheckTrendPullback()
{
   if(CountPositions(STRAT_TREND) > 0)
      return;
   int trend = TrendDir(true);
   if(trend == 0)
      return;

   double ema, rsi1, rsi2, atr;
   if(!GetValue(g_hPullEMA, 0, 1, ema) || !GetValue(g_hRSI, 0, 1, rsi1) ||
      !GetValue(g_hRSI, 0, 2, rsi2) || !GetValue(g_hATR, 0, 1, atr) || atr <= 0.0)
      return;

   double o = iOpen(_Symbol, InpSignalTF, 1), h = iHigh(_Symbol, InpSignalTF, 1);
   double l = iLow (_Symbol, InpSignalTF, 1), c = iClose(_Symbol, InpSignalTF, 1);
   if(c == 0.0)
      return;

   if(trend > 0 && l <= ema && c > ema && c > o && rsi1 > rsi2 && rsi1 > InpRSIBuyMin && rsi1 < InpRSIBuyMax)
      SendMarket(STRAT_TREND, true, atr * InpSL_ATR);
   else if(trend < 0 && h >= ema && c < ema && c < o && rsi1 < rsi2 && rsi1 > InpRSISellMin && rsi1 < InpRSISellMax)
      SendMarket(STRAT_TREND, false, atr * InpSL_ATR);
}

//+------------------------------------------------------------------+
//| STRATEGY 2: Two Candles                                          |
//| Roadmap TF: an impulsive candle followed by a same-direction     |
//| continuation candle. Box their high/low. Limit order at the      |
//| retrace level (default 50%), SL beyond the box, TP = R:R.        |
//| Unfilled order is deleted after N roadmap bars (no chasing).     |
//+------------------------------------------------------------------+
void CheckTwoCandles()
{
   if(CountPositions(STRAT_TWOC) > 0 || CountPendings(STRAT_TWOC) > 0)
      return;

   double atr;
   if(!GetValue(g_hATR_RM, 0, 1, atr) || atr <= 0.0)
      return;

   //--- bar 2 = impulsive candle, bar 1 = continuation candle
   double o2 = iOpen(_Symbol, InpTCRoadmapTF, 2), c2 = iClose(_Symbol, InpTCRoadmapTF, 2);
   double h2 = iHigh(_Symbol, InpTCRoadmapTF, 2), l2 = iLow  (_Symbol, InpTCRoadmapTF, 2);
   double o1 = iOpen(_Symbol, InpTCRoadmapTF, 1), c1 = iClose(_Symbol, InpTCRoadmapTF, 1);
   double h1 = iHigh(_Symbol, InpTCRoadmapTF, 1), l1 = iLow  (_Symbol, InpTCRoadmapTF, 1);
   if(c1 == 0.0 || c2 == 0.0)
      return;

   double body2  = MathAbs(c2 - o2);
   double range2 = h2 - l2;
   if(range2 <= 0.0 || body2 < atr * InpTCImpulseATR || body2 / range2 < InpTCMinBodyRatio)
      return;

   bool bull = (c2 > o2 && c1 > o1 && c1 > c2);
   bool bear = (c2 < o2 && c1 < o1 && c1 < c2);
   if(!bull && !bear)
      return;

   if(InpTCUseTrend)
   {
      int trend = TrendDir(false);
      if((bull && trend <= 0) || (bear && trend >= 0))
         return;
   }

   double boxHigh = MathMax(h1, h2);
   double boxLow  = MathMin(l1, l2);
   double height  = boxHigh - boxLow;
   double buffer  = atr * InpTCSLBufferATR;

   if(bull)
   {
      double entry = boxHigh - height * InpTCRetrace;
      double sl    = boxLow - buffer;
      SendPending(STRAT_TWOC, ORDER_TYPE_BUY_LIMIT, entry, sl);
   }
   else
   {
      double entry = boxLow + height * InpTCRetrace;
      double sl    = boxHigh + buffer;
      SendPending(STRAT_TWOC, ORDER_TYPE_SELL_LIMIT, entry, sl);
   }
}

//+------------------------------------------------------------------+
//| STRATEGY 3: Asian Range Breakout                                 |
//+------------------------------------------------------------------+
bool GetAsiaRange(const datetime day, double &hi, double &lo)
{
   datetime from = day + InpAsiaStartHour * 3600;
   datetime to   = day + InpAsiaEndHour * 3600 - 1;
   double highs[], lows[];
   int nh = CopyHigh(_Symbol, PERIOD_M15, from, to, highs);
   int nl = CopyLow (_Symbol, PERIOD_M15, from, to, lows);
   if(nh < 4 || nl < 4)
      return false;
   hi = highs[ArrayMaximum(highs)];
   lo = lows [ArrayMinimum(lows)];
   return (hi > lo);
}

void CheckAsia()
{
   datetime day = iTime(_Symbol, PERIOD_D1, 0);
   if(day == 0 || day == g_asiaDay)
      return;
   MqlDateTime t;
   TimeToStruct(TimeCurrent(), t);
   if(t.hour < InpAsiaEndHour || t.hour >= InpLondonEndHour)
      return;
   if(CountPositions(STRAT_ASIA) > 0 || CountPendings(STRAT_ASIA) > 0)
      return;

   double hi, lo, atr;
   if(!GetAsiaRange(day, hi, lo) || !GetValue(g_hATR, 0, 1, atr) || atr <= 0.0)
      return;

   double height = hi - lo;
   MqlTick tick;
   if(!SymbolInfoTick(_Symbol, tick))
      return;

   //--- skip the day if the range is unusable or price already left it (no chasing)
   if(height < atr * InpAsiaMinATR || height > atr * InpAsiaMaxATR ||
      tick.bid > hi || tick.ask < lo)
   {
      g_asiaDay = day;
      PrintFormat("[Asia] skipped today: range %.5f, ATR %.5f, price outside=%s",
                  height, atr, (tick.bid > hi || tick.ask < lo) ? "yes" : "no");
      return;
   }

   int trend = InpAsiaUseTrend ? TrendDir(false) : 0;
   double buf = atr * InpAsiaBufferATR + (tick.ask - tick.bid);
   double mid = (hi + lo) / 2.0;
   bool placed = false;

   if(!InpAsiaUseTrend || trend > 0)
      if(SendPending(STRAT_ASIA, ORDER_TYPE_BUY_STOP, hi + buf, InpAsiaSLMid ? mid : lo - buf)) placed = true;
   if(!InpAsiaUseTrend || trend < 0)
      if(SendPending(STRAT_ASIA, ORDER_TYPE_SELL_STOP, lo - buf, InpAsiaSLMid ? mid : hi + buf)) placed = true;

   g_asiaDay = day;   // one attempt per day
   if(!placed)
      Print("[Asia] no orders placed today (filters, lot size or price levels).");
}

//--- close a breakout trade if a signal-TF candle closes back inside the Asian range
void AsiaFakeoutExit()
{
   double c = iClose(_Symbol, InpSignalTF, 1);
   if(c == 0.0)
      return;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if((ulong)PositionGetInteger(POSITION_MAGIC) != StratMagic(STRAT_ASIA)) continue;

      datetime opened = (datetime)PositionGetInteger(POSITION_TIME);
      // only judge candles that closed after the entry
      if(iTime(_Symbol, InpSignalTF, 1) < opened)
         continue;
      int shift = iBarShift(_Symbol, PERIOD_D1, opened);
      datetime day = iTime(_Symbol, PERIOD_D1, shift);
      double hi, lo;
      if(!GetAsiaRange(day, hi, lo))
         continue;

      long type = PositionGetInteger(POSITION_TYPE);
      bool fake = (type == POSITION_TYPE_BUY && c < hi) || (type == POSITION_TYPE_SELL && c > lo);
      if(fake)
      {
         if(g_trade.PositionClose(ticket))
            PrintFormat("[Asia] fake breakout exit #%I64u", ticket);
         else
            PrintFormat("[Asia] fake breakout close failed #%I64u: %u", ticket, g_trade.ResultRetcode());
      }
   }
}

//+------------------------------------------------------------------+
//| STRATEGY 4: Bollinger Re-entry (trend-filtered, no grid)         |
//| Candle opens outside a band and closes back inside it.           |
//| Buy only at the lower band in an uptrend, sell only at the upper |
//| band in a downtrend. Counter-trend band trades are what blow     |
//| accounts with the grid-style band bots, so they are blocked.     |
//+------------------------------------------------------------------+
void CheckBollinger()
{
   if(CountPositions(STRAT_BB) > 0)
      return;
   int trend = TrendDir(false);
   if(trend == 0)
      return;

   double upper, lower, atr;
   if(!GetValue(g_hBB, 1, 1, upper) || !GetValue(g_hBB, 2, 1, lower) ||
      !GetValue(g_hATR, 0, 1, atr) || atr <= 0.0)
      return;

   double o = iOpen(_Symbol, InpSignalTF, 1), c = iClose(_Symbol, InpSignalTF, 1);
   if(c == 0.0)
      return;

   if(trend > 0 && o < lower && c > lower)
      SendMarket(STRAT_BB, true, atr * InpSL_ATR);
   else if(trend < 0 && o > upper && c < upper)
      SendMarket(STRAT_BB, false, atr * InpSL_ATR);
}

//+------------------------------------------------------------------+
//| STRATEGY 5: Mother Bar break & retest                            |
//| 1. Mother bar: a big candle (range >= ATR x InpMBMinATR).        |
//| 2. A later candle CLOSES beyond its high (buy) / low (sell).     |
//| 3. No close back inside since the break.                         |
//| 4. Last closed candle retests the level and is a pin bar         |
//|    (hammer for buy, shooting star for sell) closing outside.     |
//| Entry at market after the pin bar closes. SL beyond the pin bar. |
//+------------------------------------------------------------------+
void CheckMotherBar()
{
   if(CountPositions(STRAT_MB) > 0)
      return;

   double atr;
   if(!GetValue(g_hATR_MB, 0, 1, atr) || atr <= 0.0)
      return;

   MqlRates r[];
   ArraySetAsSeries(r, true);
   int need = InpMBLookback + 2;
   if(CopyRates(_Symbol, InpMBTF, 0, need, r) < need)
      return;

   //--- bar 1 = candidate pin bar (last closed)
   double range1 = r[1].high - r[1].low;
   if(range1 <= 0.0)
      return;
   double body1      = MathAbs(r[1].close - r[1].open);
   double lowerWick1 = MathMin(r[1].open, r[1].close) - r[1].low;
   double upperWick1 = r[1].high - MathMax(r[1].open, r[1].close);
   bool hammer   = (lowerWick1 >= range1 * InpMBMinWick && body1 <= range1 * InpMBMaxBody);
   bool shooting = (upperWick1 >= range1 * InpMBMinWick && body1 <= range1 * InpMBMaxBody);
   if(!hammer && !shooting)
      return;

   int    trend = InpMBUseTrend ? TrendDir(false) : 0;
   double tol   = atr * InpMBRetestATR;
   double buf   = atr * InpMBSLBufferATR;

   //--- most recent mother bar first (index 3+ leaves room for a break bar before the pin bar)
   for(int m = 3; m <= InpMBLookback; m++)
   {
      if(r[m].high - r[m].low < atr * InpMBMinATR)
         continue;
      double mh = r[m].high, ml = r[m].low;

      //--- BUY: close above mother high, held above, hammer retests it
      if(hammer && (!InpMBUseTrend || trend > 0))
      {
         int brk = -1;
         for(int b = m - 1; b >= 2; b--)
            if(r[b].close > mh) { brk = b; break; }
         if(brk > 0)
         {
            bool held = true;
            for(int k = brk; k >= 1; k--)
               if(r[k].close <= mh) { held = false; break; }
            if(held && r[1].low <= mh + tol)
            {
               MqlTick tick;
               if(!SymbolInfoTick(_Symbol, tick)) return;
               double sl = MathMin(r[1].low, mh) - buf;
               if(tick.ask > sl)
                  SendMarket(STRAT_MB, true, tick.ask - sl, InpMBRewardRisk);
               return;
            }
         }
      }

      //--- SELL: close below mother low, held below, shooting star retests it
      if(shooting && (!InpMBUseTrend || trend < 0))
      {
         int brk = -1;
         for(int b = m - 1; b >= 2; b--)
            if(r[b].close < ml) { brk = b; break; }
         if(brk > 0)
         {
            bool held = true;
            for(int k = brk; k >= 1; k--)
               if(r[k].close >= ml) { held = false; break; }
            if(held && r[1].high >= ml - tol)
            {
               MqlTick tick;
               if(!SymbolInfoTick(_Symbol, tick)) return;
               double sl = MathMax(r[1].high, ml) + buf;
               if(sl > tick.bid)
                  SendMarket(STRAT_MB, false, sl - tick.bid, InpMBRewardRisk);
               return;
            }
         }
      }
   }
}

//+------------------------------------------------------------------+
//| Pending order housekeeping: OCO, expiry, exposure, news          |
//+------------------------------------------------------------------+
void ManagePendings()
{
   if(CountPendings() == 0)
      return;

   //--- exposure cap reached: no more fills allowed
   if(CountPositions() >= InpMaxOpenTrades)
   { DeletePendings(); return; }

   //--- OCO for Asia: one side filled, remove the other
   if(CountPositions(STRAT_ASIA) > 0)
      DeletePendings(STRAT_ASIA);

   //--- news window: pull pending orders
   if(NewsBlocked())
   { DeletePendings(); return; }

   //--- expiry
   datetime now = TimeCurrent();
   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      ulong t = OrderGetTicket(i);
      if(t == 0) continue;
      if(OrderGetString(ORDER_SYMBOL) != _Symbol) continue;
      ulong m = (ulong)OrderGetInteger(ORDER_MAGIC);
      if(!IsOwnMagic(m)) continue;

      datetime setup  = (datetime)OrderGetInteger(ORDER_TIME_SETUP);
      datetime expiry = 0;
      int sid = StratOf(m);
      if(sid == STRAT_TWOC)
         expiry = setup + InpTCExpiryBars * PeriodSeconds(InpTCRoadmapTF);
      else if(sid == STRAT_ASIA)
      {
         datetime day = iTime(_Symbol, PERIOD_D1, iBarShift(_Symbol, PERIOD_D1, setup));
         expiry = day + InpLondonEndHour * 3600;
      }
      if(expiry > 0 && now >= expiry)
      {
         if(g_trade.OrderDelete(t))
            PrintFormat("[%s] pending #%I64u expired", StratName(sid), t);
      }
   }
}

//+------------------------------------------------------------------+
//| Friday close                                                     |
//+------------------------------------------------------------------+
void FridayClose()
{
   if(!InpFridayCloseAll)
      return;
   MqlDateTime t;
   TimeToStruct(TimeCurrent(), t);
   if(t.day_of_week != 5 || t.hour < InpFridayCloseHour)
      return;

   DeletePendings();
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(!IsOwnMagic((ulong)PositionGetInteger(POSITION_MAGIC))) continue;
      if(!g_trade.PositionClose(ticket))
         PrintFormat("Friday close failed #%I64u: %u", ticket, g_trade.ResultRetcode());
   }
}

//+------------------------------------------------------------------+
//| Break-even and ATR trailing for this EA's positions only         |
//+------------------------------------------------------------------+
void ManagePositions()
{
   if(CountPositions() == 0)
      return;
   double atr;
   if(!GetValue(g_hATR, 0, 1, atr) || atr <= 0.0)
      return;
   MqlTick tick;
   if(!SymbolInfoTick(_Symbol, tick))
      return;

   double point   = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   int    digits  = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double minDist = (double)MathMax(SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL),
                                    SymbolInfoInteger(_Symbol, SYMBOL_TRADE_FREEZE_LEVEL)) * point;
   double minStep = 5 * point;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(!IsOwnMagic((ulong)PositionGetInteger(POSITION_MAGIC))) continue;

      long   type = PositionGetInteger(POSITION_TYPE);
      double open = PositionGetDouble(POSITION_PRICE_OPEN);
      double sl   = PositionGetDouble(POSITION_SL);
      double tp   = PositionGetDouble(POSITION_TP);
      if(sl == 0.0) continue;

      double newSL = sl;
      if(type == POSITION_TYPE_BUY)
      {
         if(sl < open)
         {
            if(InpBE_TriggerR > 0.0 && tick.bid - open >= (open - sl) * InpBE_TriggerR)
               newSL = open + InpBE_LockPoints * point;
         }
         else if(InpTrail_ATR > 0.0)
         {
            double trail = tick.bid - atr * InpTrail_ATR;
            if(trail > sl + minStep) newSL = trail;
         }
         newSL = NormalizeDouble(newSL, digits);
         if(newSL > sl + point / 2 && newSL <= tick.bid - minDist)
            if(!g_trade.PositionModify(ticket, newSL, tp))
               PrintFormat("Modify failed #%I64u: %u", ticket, g_trade.ResultRetcode());
      }
      else if(type == POSITION_TYPE_SELL)
      {
         if(sl > open)
         {
            if(InpBE_TriggerR > 0.0 && open - tick.ask >= (sl - open) * InpBE_TriggerR)
               newSL = open - InpBE_LockPoints * point;
         }
         else if(InpTrail_ATR > 0.0)
         {
            double trail = tick.ask + atr * InpTrail_ATR;
            if(trail < sl - minStep) newSL = trail;
         }
         newSL = NormalizeDouble(newSL, digits);
         if(newSL < sl - point / 2 && newSL >= tick.ask + minDist)
            if(!g_trade.PositionModify(ticket, newSL, tp))
               PrintFormat("Modify failed #%I64u: %u", ticket, g_trade.ResultRetcode());
      }
   }
}

//+------------------------------------------------------------------+
void UpdatePeakEquity()
{
   double eq = AccountInfoDouble(ACCOUNT_EQUITY);
   if(!GlobalVariableCheck(g_peakKey) || eq > GlobalVariableGet(g_peakKey))
      GlobalVariableSet(g_peakKey, eq);
}

//+------------------------------------------------------------------+
//| Status panel                                                     |
//+------------------------------------------------------------------+
void DrawPanel()
{
   static datetime last = 0;
   if(TimeCurrent() == last)
      return;
   last = TimeCurrent();

   double realized; int entries;
   TodayStats(realized, entries);
   string cur = AccountInfoString(ACCOUNT_CURRENCY);
   string s = "ShelbyEA v2.1  |  " + _Symbol + "  |  Base Magic " + IntegerToString((long)InpMagic) + "\n";
   s += StringFormat("Equity: %.2f %s   Today P/L: %.2f   Trades today: %d/%d\n",
                     AccountInfoDouble(ACCOUNT_EQUITY), cur, realized, entries, InpMaxTradesPerDay);
   s += StringFormat("Trend(H1): %s   Open: %d/%d   Pending: %d\n",
                     TrendDir(false) > 0 ? "UP" : (TrendDir(false) < 0 ? "DOWN" : "FLAT"),
                     CountPositions(), InpMaxOpenTrades, CountPendings());
   s += StringFormat("Strategies: Trend[%s] TwoCandles[%s] Asia[%s] Bollinger[%s] MotherBar[%s]\n",
                     InpUseTrend ? "on" : "off", InpUseTwoCandles ? "on" : "off",
                     InpUseAsia ? "on" : "off", InpUseBB ? "on" : "off", InpUseMotherBar ? "on" : "off");
   s += "Status: " + (g_block == "" ? "Ready" : "Blocked - " + g_block);
   Comment(s);
}
//+------------------------------------------------------------------+
