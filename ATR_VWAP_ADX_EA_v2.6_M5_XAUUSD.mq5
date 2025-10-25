//+------------------------------------------------------------------+
//| Expert Advisor: ATR + VWAP + ADX Quick Trend EA (v2.6)           |
//| Description: Trend-following system using VWAP direction,        |
//|              ADX trend strength filter, and ATR-based risk logic |
//| Timeframes: M1–M15 (optimized for M5, XAUUSD)                    |
//| Author: Sutad Pongmanee & ChatGPT AI                             |
//| Date: 2025-10-26                                                 |
//| Version: 2.6                                                     |
//| License: Free for personal and research use                      |
//| Features:                                                        |
//|  - VWAP intraday direction tracking                              |
//|  - ADX filter for strong trend confirmation                      |
//|  - ATR-based dynamic Stop Loss / Take Profit                     |
//|  - EMA multi-timeframe trend filter (M5 + H1)                    |
//|  - Trailing Stop & Break-even automation                         |
//|  - Multi-order scaling-in logic                                  |
//|  - Trading session & spread control                              |
//+------------------------------------------------------------------+
#property copyright "© 2025 Sutad Pongmanee"
#property version   "2.6"
#property strict

#include <Trade\Trade.mqh>
CTrade trade;

//--- input parameters
input ENUM_TIMEFRAMES InpTimeframe      = PERIOD_M5;   // EA timeframe to operate (M1 or M5)
input double           InpLot           = 0.01;        // Fixed lot size (if UseRiskPercent = false)
input bool             UseRiskPercent   = false;       // Use % risk sizing
input double           RiskPercent      = 0.5;         // Risk percent of balance per trade (if UseRiskPercent=true)
input int              InpADXPeriod     = 14;          // ADX period
input double           InpADXThreshold  = 35.0;        // ADX threshold to accept trend
input int              InpATRPeriod     = 14;          // ATR period
input bool             UseEMAFilter     = true;        // Use EMA crossover filter
input int              InpEMA20Period   = 21;          // EMA 20 period
input int              InpEMA60Period   = 65;          // EMA 60 period
input int              InpEMA200Period  = 200;         // EMA 200 period for major trend
input bool             UseH1TrendFilter = true;        // Use H1 EMA for trend direction filter
input int              InpH1EMAPeriod   = 60;          // H1 EMA period for trend direction
input bool             UseSpreadFilter  = true;        // Use spread filter to avoid wide spreads
input double           MaxSpreadPoints  = 160.0;       // Maximum allowed spread in points (XAUUSD)
input double           MaxSpreadATR     = 3.0;         // Maximum spread as ATR multiple (XAUUSD)
input double           InpSL_Mult       = 2.5;         // SL = ATR * SL_Mult
input double           InpTP_Mult       = 6.0;         // TP = ATR * TP_Mult (0 = no TP)
input bool             AllowMultipleOrders = true;     // Allow more than one order per direction
input int              MaxOrdersPerDirection = 3;      // Max allowed per direction (if AllowMultipleOrders = true)
input bool             OpenOnNewBarOnly = true;        // Open trades only on new bar to avoid multi entries
input bool             UseTrailingStop = true;         // Enable trailing stop
input double           TrailingStopATR = 10.0;         // Trailing stop distance in ATR multiples
input double           TrailingStepATR = 3.0;          // Trailing step in ATR multiples
input bool             UseBreakEven = true;            // Enable break-even
input double           BreakEvenATR = 3.0;             // Break-even trigger in ATR multiples
input bool             UseSessionFilter = true;        // Enable session filter
input int              SessionStartHour = 7;           // Session start hour (server time)
input int              SessionEndHour = 22;            // Session end hour (server time)
input int              MagicNumber      = 20251025;    // Magic number
input string           TradeComment     = "VWAP_ADX_ATR";

//--- global
datetime lastActionBarTime = 0;
int adxHandle = INVALID_HANDLE;
int atrHandle = INVALID_HANDLE;
int ema20Handle = INVALID_HANDLE;
int ema60Handle = INVALID_HANDLE;
int ema200Handle = INVALID_HANDLE;
int h1EmaHandle = INVALID_HANDLE;

//+------------------------------------------------------------------+
//| Get start of current server day                                  |
//+------------------------------------------------------------------+
datetime DayStart()
{
   MqlDateTime t;
   TimeToStruct(TimeCurrent(), t);
   t.hour = 0; t.min = 0; t.sec = 0;
   return StructToTime(t);
}

//+------------------------------------------------------------------+
//| Calculate intraday VWAP up to the current (most recent) bar      |
//| Typical Price = (High+Low+Close)/3 weighted by Volume            |
//+------------------------------------------------------------------+
double CalculateVWAP(string symbol, ENUM_TIMEFRAMES tf)
{
   // find index of bar at day start on given timeframe
   datetime day0 = DayStart();
   int startIndex = iBarShift(symbol, tf, day0, true);
   if(startIndex == -1) startIndex = Bars(symbol, tf) - 1;

   double cumPV = 0.0;
   double cumVol = 0.0;
   // iterate from day start bar down to current bar (index 0)
   int limit = MathMin(startIndex, 1500);
   for(int i = limit; i >= 0; i--)
   {
      double high = iHigh(symbol, tf, i);
      double low  = iLow(symbol, tf, i);
      double close= iClose(symbol, tf, i);
      double vol  = (double)iVolume(symbol, tf, i); // tick volume if real volume not available
      double typical = (high + low + close) / 3.0;
      cumPV += typical * vol;
      cumVol += vol;
   }
   if(cumVol <= 0.0) return 0.0;
   return cumPV / cumVol;
}

//+------------------------------------------------------------------+
//| Helper: check open positions count by direction                   |
//+------------------------------------------------------------------+
int PositionsCountByDirection(ENUM_POSITION_TYPE type)
{
   int count = 0;
   for(int i=0;i<PositionsTotal();i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(PositionSelectByTicket(ticket))
      {
         if((ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE) == type &&
            StringFind(PositionGetString(POSITION_COMMENT), TradeComment) >= 0 &&
            PositionGetInteger(POSITION_MAGIC) == MagicNumber)
            count++;
      }
   }
   return count;
}

//+------------------------------------------------------------------+
//| Open Buy Order Function                                          |
//+------------------------------------------------------------------+
bool OpenBuyOrder(string symbol, double lots, double sl, double tp, string comment)
{
   trade.SetExpertMagicNumber(MagicNumber);
   bool result = trade.Buy(lots, symbol, 0, sl, tp, comment);
   if(result)
   {
      PrintFormat("Buy order opened: lots=%.2f sl=%.5f tp=%.5f", lots, sl, tp);
   }
   else
   {
      PrintFormat("Buy order failed: %s", trade.ResultComment());
   }
   return result;
}

//+------------------------------------------------------------------+
//| Open Sell Order Function                                         |
//+------------------------------------------------------------------+
bool OpenSellOrder(string symbol, double lots, double sl, double tp, string comment)
{
   trade.SetExpertMagicNumber(MagicNumber);
   bool result = trade.Sell(lots, symbol, 0, sl, tp, comment);
   if(result)
   {
      PrintFormat("Sell order opened: lots=%.2f sl=%.5f tp=%.5f", lots, sl, tp);
   }
   else
   {
      PrintFormat("Sell order failed: %s", trade.ResultComment());
   }
   return result;
}

//+------------------------------------------------------------------+
//| Get Current ATR Value                                            |
//+------------------------------------------------------------------+
double GetCurrentATR()
{
   double atrValues[1];
   if(CopyBuffer(atrHandle, 0, 0, 1, atrValues) <= 0) return 0.0;
   return atrValues[0];
}

//+------------------------------------------------------------------+
//| Get Current EMA 20 Value                                         |
//+------------------------------------------------------------------+
double GetCurrentEMA20()
{
   double emaValues[1];
   if(CopyBuffer(ema20Handle, 0, 0, 1, emaValues) <= 0) return 0.0;
   return emaValues[0];
}

//+------------------------------------------------------------------+
//| Get Current EMA 60 Value                                         |
//+------------------------------------------------------------------+
double GetCurrentEMA60()
{
   double emaValues[1];
   if(CopyBuffer(ema60Handle, 0, 0, 1, emaValues) <= 0) return 0.0;
   return emaValues[0];
}

//+------------------------------------------------------------------+
//| Get Current EMA 200 Value                                        |
//+------------------------------------------------------------------+
double GetCurrentEMA200()
{
   double emaValues[1];
   if(CopyBuffer(ema200Handle, 0, 0, 1, emaValues) <= 0) return 0.0;
   return emaValues[0];
}

//+------------------------------------------------------------------+
//| Get Current H1 EMA Value                                         |
//+------------------------------------------------------------------+
double GetCurrentH1EMA()
{
   if(!UseH1TrendFilter) return 0.0;

   double emaValues[3];
   int copied = CopyBuffer(h1EmaHandle, 0, 0, 3, emaValues);
   if(copied < 1) return 0.0;

   // ตรวจสอบค่าว่าง (บางกรณี indicator ยังไม่มีค่า)
   if(emaValues[0] == 0.0 || emaValues[0] == EMPTY_VALUE)
      return 0.0;

   return emaValues[0];
}

//+------------------------------------------------------------------+
//| H1 Trend Direction Filter Function                               |
//+------------------------------------------------------------------+
bool IsH1TrendUp()
{
   if(!UseH1TrendFilter) return true;
   
   double h1Ema = GetCurrentH1EMA();
   if(h1Ema <= 0) return true; // If can't get H1 EMA, allow trading
   
   double currentPrice = iClose(_Symbol, InpTimeframe, 0);
   return (currentPrice > h1Ema);
}

bool IsH1TrendDown()
{
   if(!UseH1TrendFilter) return true;
   
   double h1Ema = GetCurrentH1EMA();
   if(h1Ema <= 0) return true; // If can't get H1 EMA, allow trading
   
   double currentPrice = iClose(_Symbol, InpTimeframe, 0);
   return (currentPrice < h1Ema);
}

//+------------------------------------------------------------------+
//| Spread Filter Function                                           |
//+------------------------------------------------------------------+
bool IsSpreadAcceptable()
{
   if(!UseSpreadFilter) return true;
   
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double point = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   
   if(ask <= 0 || bid <= 0 || point <= 0) return true; // If can't get prices, allow trading
   
   double spreadPoints = (ask - bid) / point;
   
   // Check spread in points
   if(spreadPoints > MaxSpreadPoints)
   {
      PrintFormat("Spread too wide: %.1f points (max: %.1f)", spreadPoints, MaxSpreadPoints);
      return false;
   }
   
   // Check spread as ATR multiple
   double atr = GetCurrentATR();
   if(atr > 0)
   {
      double spreadATR = (ask - bid) / atr;
      if(spreadATR > MaxSpreadATR)
      {
         PrintFormat("Spread too wide: %.2f ATR (max: %.2f)", spreadATR, MaxSpreadATR);
         return false;
      }
   }
   
   return true;
}

//+------------------------------------------------------------------+
//| Session Filter Function                                          |
//+------------------------------------------------------------------+
bool IsTradingSession()
{
   if(!UseSessionFilter) return true;
   
   MqlDateTime t;
   TimeToStruct(TimeCurrent(), t);
   
   // Check if current hour is within trading session
   if(t.hour >= SessionStartHour && t.hour < SessionEndHour)
      return true;
   
   return false;
}

//+------------------------------------------------------------------+
//| Trailing Stop Function                                           |
//+------------------------------------------------------------------+
void ManageTrailingStop()
{
   if(!UseTrailingStop) return;

   double atr = GetCurrentATR();
   if(atr <= 0) return;
   
   double trailingStop = atr * TrailingStopATR;
   double trailingStep = atr * TrailingStepATR;
   
   for(int i = 0; i < PositionsTotal(); i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(PositionSelectByTicket(ticket))
      {
         if(PositionGetInteger(POSITION_MAGIC) == MagicNumber && 
            StringFind(PositionGetString(POSITION_COMMENT), TradeComment) >= 0)
         {
            double openPrice = PositionGetDouble(POSITION_PRICE_OPEN);
            double currentSL = PositionGetDouble(POSITION_SL);
            double currentPrice = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) ? 
                                 SymbolInfoDouble(_Symbol, SYMBOL_BID) : 
                                 SymbolInfoDouble(_Symbol, SYMBOL_ASK);
            
            if(PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY)
            {
               // Buy position trailing stop
               double newSL = currentPrice - trailingStop;
               if(newSL > currentSL + trailingStep && newSL < currentPrice)
               {
                  trade.PositionModify(_Symbol, newSL, PositionGetDouble(POSITION_TP));
                  PrintFormat("Trailing stop updated for BUY #%d: new SL = %.5f", ticket, newSL);
               }
            }
            else
            {
               // Sell position trailing stop
               double newSL = currentPrice + trailingStop;
               if((currentSL == 0 || newSL < currentSL - trailingStep) && newSL < currentPrice)
               {
                  trade.PositionModify(_Symbol, newSL, PositionGetDouble(POSITION_TP));
                  PrintFormat("Trailing stop updated for SELL #%d: new SL = %.5f", ticket, newSL);
               }
            }
         }
      }
   }
}

//+------------------------------------------------------------------+
//| Break-Even Function                                              |
//+------------------------------------------------------------------+
void ManageBreakEven()
{
   if(!UseBreakEven) return;
   
   double atr = GetCurrentATR();
   if(atr <= 0) return;
   
   double breakEvenDistance = atr * BreakEvenATR;
   
   for(int i = 0; i < PositionsTotal(); i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(PositionSelectByTicket(ticket))
      {
         if(PositionGetInteger(POSITION_MAGIC) == MagicNumber && 
            StringFind(PositionGetString(POSITION_COMMENT), TradeComment) >= 0)
         {
            double openPrice = PositionGetDouble(POSITION_PRICE_OPEN);
            double currentSL = PositionGetDouble(POSITION_SL);
            double currentPrice = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) ? 
                                 SymbolInfoDouble(_Symbol, SYMBOL_BID) : 
                                 SymbolInfoDouble(_Symbol, SYMBOL_ASK);
            
            if(PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY)
            {
               // Buy position break-even
               if(currentPrice >= openPrice + breakEvenDistance && currentSL < openPrice)
               {
                  trade.PositionModify(_Symbol, openPrice, PositionGetDouble(POSITION_TP));
                  PrintFormat("Break-even activated for BUY #%d: SL moved to %.5f", ticket, openPrice);
               }
            }
            else
            {
               // Sell position break-even
               if(currentPrice <= openPrice - breakEvenDistance && (currentSL == 0 || currentSL > openPrice))
               {
                  trade.PositionModify(_Symbol, openPrice, PositionGetDouble(POSITION_TP));
                  PrintFormat("Break-even activated for SELL #%d: SL moved to %.5f", ticket, openPrice);
               }
            }
         }
      }
   }
}

//+------------------------------------------------------------------+
//| Helper: calculate lot from risk percent using SL distance (in price) |
//| balance * risk% -> riskMoney, riskMoney / (SL_in_points * tickValue) |
//+------------------------------------------------------------------+
double CalcLotByRisk(string symbol, double SL_distance_price)
{
   double lot = InpLot;
   if(!UseRiskPercent || SL_distance_price <= 0) 
   {
      double step = SymbolInfoDouble(symbol, SYMBOL_VOLUME_STEP);
      int digits = (step == 0) ? 2 : (int)MathMax(0, MathRound(-MathLog10(step)));
      return NormalizeDouble(lot, digits);
   }
   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   double riskMoney = balance * RiskPercent / 100.0;
   // compute one lot value per point (tick)
   double tickValue, tickSize;
   if(!SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE, tickValue)) tickValue = 0;
   if(!SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_SIZE, tickSize)) tickSize = SymbolInfoDouble(symbol, SYMBOL_POINT);
   // approximate: value_per_lot_per_point = tickValue / (tickSize)
   double value_per_lot_per_point = 0.0;
   if(tickSize > 0 && tickValue != 0)
      value_per_lot_per_point = tickValue / tickSize;
   else
   {
      // fallback: assume $1 per pip per 0.01 lot (risky), but try to use margin info
      value_per_lot_per_point = 1.0;
   }
   // lot = riskMoney / (SL_distance_price * value_per_lot_per_point)
   double estimated_lot = riskMoney / (SL_distance_price * value_per_lot_per_point);
   // normalize to allowed step
   double step = SymbolInfoDouble(symbol, SYMBOL_VOLUME_STEP);
   double minlot = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MIN);
   double maxlot = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MAX);
   if(step <= 0) step = 0.01;
   // round down to step
   estimated_lot = MathFloor(estimated_lot / step) * step;
   if(estimated_lot < minlot) estimated_lot = minlot;
   if(estimated_lot > maxlot) estimated_lot = maxlot;
   return NormalizeDouble(estimated_lot, (int)MathMax(0, MathRound(-MathLog10(step))));
}

//+------------------------------------------------------------------+
//| OnTick                                                            |
//+------------------------------------------------------------------+
void OnTick()
{
   static datetime lastCheckedBarTime = 0;
   string symbol = _Symbol;
   ENUM_TIMEFRAMES tf = InpTimeframe;

   // Manage existing positions (trailing stop and break-even)
   ManageTrailingStop();
   ManageBreakEven();

   // Check if we're in trading session
   if(!IsTradingSession()) return;

   // Check spread filter
   if(!IsSpreadAcceptable()) return;

   // get the current bar time on chosen timeframe
   datetime curBarTime = iTime(symbol, tf, 0);
   if(OpenOnNewBarOnly && curBarTime == lastCheckedBarTime)
      return; // do nothing until new bar
   // update last bar time
   if(OpenOnNewBarOnly) lastCheckedBarTime = curBarTime;

   // read indicators values on current bar (index 0)
   double adxValues[2];
   double atrValues[1];
   double ema20Values[2];
   double ema60Values[1];
   double ema200Values[1];
   
   if(CopyBuffer(adxHandle, 0, 0, 2, adxValues) < 2) return;
   if(CopyBuffer(atrHandle, 0, 0, 1, atrValues) <= 0) return;
   if(UseEMAFilter && CopyBuffer(ema20Handle, 0, 0, 2, ema20Values) < 2) return;
   if(UseEMAFilter && CopyBuffer(ema60Handle, 0, 0, 1, ema60Values) <= 0) return;
   if(UseEMAFilter && CopyBuffer(ema200Handle, 0, 0, 1, ema200Values) <= 0) return;
   
   double adx = adxValues[0];
   double adxPrev = adxValues[1];
   double atr_points = atrValues[0]; // ATR in price units (points)
   double ema20 = UseEMAFilter ? ema20Values[0] : 0.0;
   double ema20Prev = UseEMAFilter ? ema20Values[1] : 0.0;
   double ema60 = UseEMAFilter ? ema60Values[0] : 0.0;
   double ema200 = UseEMAFilter ? ema200Values[0] : 0.0;
   double vwap = CalculateVWAP(symbol, tf);
   if(vwap==0.0) return; // can't calculate VWAP -> abort

   double price = SymbolInfoDouble(symbol, SYMBOL_BID); // use BID for buy-check? We'll use close price for comparision
   double lastClose = iClose(symbol, tf, 0);

   // Determine trend direction
   bool trendStrong = (adx > InpADXThreshold);
   bool adxIncreasing = (adx > adxPrev); // ADX slope check

   double adxSlope = adx - adxPrev;
   if(adxSlope < 0.5) return;  // ต้องเพิ่มขึ้นอย่างน้อย 0.5 ถึงถือว่าเป็น “แรงจริง”

   // Avoid opening when ADX is weak or decreasing
   if(!trendStrong || !adxIncreasing) return;

   // EMA slope filter - only trade when EMA20 is trending
   bool emaSlopeUp = !UseEMAFilter || (ema20 > ema20Prev);
   bool emaSlopeDown = !UseEMAFilter || (ema20 < ema20Prev);

   // EMA 200 major trend filter
   bool majorTrendUp = !UseEMAFilter || (lastClose > ema200);
   bool majorTrendDown = !UseEMAFilter || (lastClose < ema200);

   // H1 Trend Direction Filter
   double h1Ema = GetCurrentH1EMA();
   bool h1TrendUp = (UseH1TrendFilter ? (iClose(_Symbol, InpTimeframe, 0) > h1Ema) : true);
   bool h1TrendDown = (UseH1TrendFilter ? (iClose(_Symbol, InpTimeframe, 0) < h1Ema) : true);
   
   // New EMA crossover strategy with slope filter, major trend filter, and H1 trend filter
   // Buy: Price > EMA60 AND EMA20 > EMA60 AND VWAP < EMA20 AND EMA20 slope up AND Price > EMA200 AND H1 trend up
   // Sell: Price < EMA60 AND EMA20 < EMA60 AND VWAP > EMA20 AND EMA20 slope down AND Price < EMA200 AND H1 trend down
   bool buyCond = !UseEMAFilter || (lastClose > ema60 && ema20 > ema60 && vwap < ema20 && emaSlopeUp && majorTrendUp);
   bool sellCond = !UseEMAFilter || (lastClose < ema60 && ema20 < ema60 && vwap > ema20 && emaSlopeDown && majorTrendDown);
   
   // Apply H1 trend filter
   if(UseH1TrendFilter)
   {
      buyCond = buyCond && h1TrendUp;
      sellCond = sellCond && h1TrendDown;
   }

   // Check existing positions allowed
   int buyCount  = PositionsCountByDirection(POSITION_TYPE_BUY);
   int sellCount = PositionsCountByDirection(POSITION_TYPE_SELL);

   if(!AllowMultipleOrders)
   {
      if(buyCond && buyCount > 0) buyCond = false;
      if(sellCond && sellCount > 0) sellCond = false;
   }
   else
   {
      if(buyCond && buyCount >= MaxOrdersPerDirection) buyCond = false;
      if(sellCond && sellCount >= MaxOrdersPerDirection) sellCond = false;
   }

   // Prevent trading during news-ish or low-liquidity? (user can add more filters)

   // Prepare SL and TP distances using ATR
   double sl_distance_price = atr_points * InpSL_Mult;
   double tp_distance_price = (InpTP_Mult > 0) ? atr_points * InpTP_Mult : 0.0;
   
   if(sl_distance_price <= 0.0) return;

   // Convert distances to price direction adjustments
   double point = SymbolInfoDouble(symbol, SYMBOL_POINT);
   double digits = (double)SymbolInfoInteger(symbol, SYMBOL_DIGITS);

   // Compute lot size
   double lots = InpLot;
   if(UseRiskPercent)
   {
      lots = CalcLotByRisk(symbol, sl_distance_price/point); // approximate pass in points
   }

   // Normalize price values
   double ask = SymbolInfoDouble(symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(symbol, SYMBOL_BID);

   // Open BUY
   if(buyCond)
   {
      double sl = bid - sl_distance_price;
      double tp = (tp_distance_price > 0) ? bid + tp_distance_price : 0.0;
      // normalize
      sl = NormalizeDouble(sl, (int)digits);
      tp = tp==0.0 ? 0.0 : NormalizeDouble(tp, (int)digits);
      // send buy market order
      bool ok = OpenBuyOrder(_Symbol, lots, sl, tp, TradeComment);
      if(ok)
      {
         double h1Ema = GetCurrentH1EMA();
         double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
         double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
         double point = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
         double spreadPoints = (ask - bid) / point;
         double spreadATR = (atr_points > 0) ? (ask - bid) / atr_points : 0.0;
         
         if(UseEMAFilter)
            PrintFormat("Buy opened: lots=%.2f sl=%.5f tp=%.5f adx=%.2f(%.2f) vwap=%.5f atr=%.5f ema20=%.5f(%.5f) ema60=%.5f ema200=%.5f h1ema=%.5f spread=%.1fp(%.2fATR)", lots, sl, tp, adx, adxPrev, vwap, atr_points, ema20, ema20Prev, ema60, ema200, h1Ema, spreadPoints, spreadATR);
         else
            PrintFormat("Buy opened: lots=%.2f sl=%.5f tp=%.5f adx=%.2f(%.2f) vwap=%.5f atr=%.5f h1ema=%.5f spread=%.1fp(%.2fATR)", lots, sl, tp, adx, adxPrev, vwap, atr_points, h1Ema, spreadPoints, spreadATR);
      }
   }

   // Open SELL
   if(sellCond)
   {
      double sl = ask + sl_distance_price;
      double tp = (tp_distance_price > 0) ? ask - tp_distance_price : 0.0;
      sl = NormalizeDouble(sl, (int)digits);
      tp = tp==0.0 ? 0.0 : NormalizeDouble(tp, (int)digits);
      bool ok = OpenSellOrder(_Symbol, lots, sl, tp, TradeComment);
      if(ok)
      {
         double h1Ema = GetCurrentH1EMA();
         double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
         double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
         double point = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
         double spreadPoints = (ask - bid) / point;
         double spreadATR = (atr_points > 0) ? (ask - bid) / atr_points : 0.0;
         
         if(UseEMAFilter)
            PrintFormat("Sell opened: lots=%.2f sl=%.5f tp=%.5f adx=%.2f(%.2f) vwap=%.5f atr=%.5f ema20=%.5f(%.5f) ema60=%.5f ema200=%.5f h1ema=%.5f spread=%.1fp(%.2fATR)", lots, sl, tp, adx, adxPrev, vwap, atr_points, ema20, ema20Prev, ema60, ema200, h1Ema, spreadPoints, spreadATR);
         else
            PrintFormat("Sell opened: lots=%.2f sl=%.5f tp=%.5f adx=%.2f(%.2f) vwap=%.5f atr=%.5f h1ema=%.5f spread=%.1fp(%.2fATR)", lots, sl, tp, adx, adxPrev, vwap, atr_points, h1Ema, spreadPoints, spreadATR);
      }
   }
}

//+------------------------------------------------------------------+
//| OnInit                                                            |
//+------------------------------------------------------------------+
int OnInit()
{
   // Create indicator handles
   adxHandle = iADX(_Symbol, InpTimeframe, InpADXPeriod);
   atrHandle = iATR(_Symbol, InpTimeframe, InpATRPeriod);
   ema20Handle = iMA(_Symbol, InpTimeframe, InpEMA20Period, 0, MODE_EMA, PRICE_CLOSE);
   ema60Handle = iMA(_Symbol, InpTimeframe, InpEMA60Period, 0, MODE_EMA, PRICE_CLOSE);
   ema200Handle = iMA(_Symbol, InpTimeframe, InpEMA200Period, 0, MODE_EMA, PRICE_CLOSE);
   h1EmaHandle = iMA(_Symbol, PERIOD_H1, InpH1EMAPeriod, 0, MODE_EMA, PRICE_CLOSE);
   
   if(adxHandle == INVALID_HANDLE)
   {
      Print("Failed to create ADX indicator handle");
      return(INIT_FAILED);
   }
   
   if(atrHandle == INVALID_HANDLE)
   {
      Print("Failed to create ATR indicator handle");
      return(INIT_FAILED);
   }
   
   if(UseEMAFilter && ema20Handle == INVALID_HANDLE)
   {
      Print("Failed to create EMA 20 indicator handle");
      return(INIT_FAILED);
   }
   
   if(UseEMAFilter && ema60Handle == INVALID_HANDLE)
   {
      Print("Failed to create EMA 60 indicator handle");
      return(INIT_FAILED);
   }
   
   if(UseEMAFilter && ema200Handle == INVALID_HANDLE)
   {
      Print("Failed to create EMA 200 indicator handle");
      return(INIT_FAILED);
   }
   
   if(UseH1TrendFilter && h1EmaHandle == INVALID_HANDLE)
   {
      Print("Failed to create H1 EMA indicator handle");
      return(INIT_FAILED);
   }
   
   Print("ATR_VWAP_ADX_EA initialized.");
   return(INIT_SUCCEEDED);
}

//+------------------------------------------------------------------+
//| OnDeinit                                                          |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   // Release indicator handles
   if(adxHandle != INVALID_HANDLE)
      IndicatorRelease(adxHandle);
   if(atrHandle != INVALID_HANDLE)
      IndicatorRelease(atrHandle);
   if(ema20Handle != INVALID_HANDLE)
      IndicatorRelease(ema20Handle);
   if(ema60Handle != INVALID_HANDLE)
      IndicatorRelease(ema60Handle);
   if(ema200Handle != INVALID_HANDLE)
      IndicatorRelease(ema200Handle);
   if(h1EmaHandle != INVALID_HANDLE)
      IndicatorRelease(h1EmaHandle);
      
   Print("ATR_VWAP_ADX_EA deinitialized.");
}

//+------------------------------------------------------------------+
