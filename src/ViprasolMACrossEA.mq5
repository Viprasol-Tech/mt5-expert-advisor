//+------------------------------------------------------------------+
//|                                         ViprasolMACrossEA.mq5     |
//|              Part of MT5 Expert Advisor by Viprasol Tech Pvt Ltd  |
//|                                          https://viprasol.com     |
//+------------------------------------------------------------------+
#property copyright "2025 Viprasol Tech Private Limited"
#property link      "https://viprasol.com"
#property version   "2.00"
#property description "EMA crossover EA with trailing stop, break-even, ADX/RSI/session/spread"
#property description "filters, fixed-lot or risk-percent money management, max-trades-per-day cap,"
#property description "and an on-chart info dashboard. Built on the standard CTrade library."
#property strict

#include <Trade/Trade.mqh>
#include <Trade/PositionInfo.mqh>

//--- Money-management mode
enum ENUM_MM_MODE
  {
   MM_FIXED_LOT = 0,   // Fixed lot size
   MM_RISK_PCT  = 1    // Risk percent of equity
  };

//============================ INPUTS ================================

input group "=== Signal (EMA crossover) ==="
input int             FastPeriod   = 12;             // Fast EMA period
input int             SlowPeriod   = 26;             // Slow EMA period
input ENUM_MA_METHOD  MAMethod     = MODE_EMA;       // MA smoothing method
input ENUM_TIMEFRAMES SignalTF     = PERIOD_CURRENT; // Signal timeframe

input group "=== Money management ==="
input ENUM_MM_MODE    MMMode       = MM_RISK_PCT;    // Position sizing mode
input double          FixedLot     = 0.10;           // Fixed lot (MM_FIXED_LOT)
input double          RiskPercent  = 1.0;            // Risk per trade % (MM_RISK_PCT)
input double          MaxLotCap    = 5.0;            // Hard cap on computed lots

input group "=== Stops & targets (ATR) ==="
input int             ATRPeriod    = 14;             // ATR period for stops
input double          SL_ATR       = 2.0;            // Stop-loss  = SL_ATR * ATR
input double          TP_ATR       = 3.0;            // Take-profit= TP_ATR * ATR

input group "=== Trailing stop & break-even ==="
input bool            UseBreakEven = true;           // Enable break-even move
input double          BE_TriggerATR= 1.0;            // Profit (ATR) to arm break-even
input double          BE_OffsetPts = 5.0;            // Break-even offset (points, locked profit)
input bool            UseTrailing  = true;           // Enable ATR trailing stop
input double          Trail_ATR    = 2.0;            // Trailing distance = Trail_ATR * ATR
input double          Trail_StepPts= 10.0;           // Min improvement to modify SL (points)

input group "=== Entry filters ==="
input bool            UseADXFilter = true;           // Require trend strength (ADX)
input int             ADXPeriod    = 14;             // ADX period
input double          ADXMinLevel  = 20.0;           // Min ADX to allow entries
input bool            UseRSIFilter = true;           // Require RSI confirmation
input int             RSIPeriod    = 14;             // RSI period
input double          RSIBuyMax    = 70.0;           // Block longs if RSI above this
input double          RSISellMin   = 30.0;           // Block shorts if RSI below this
input bool            UseSpreadFilter = true;        // Block entries on wide spread
input double          MaxSpreadPts = 30.0;           // Max spread (points) to enter

input group "=== Session / time filter ==="
input bool            UseSession   = true;           // Restrict trading to a window
input int             SessionStartHour = 7;          // Session start hour (server time)
input int             SessionEndHour   = 20;         // Session end hour (server time)
input bool            TradeMonday  = true;           // Allow Monday
input bool            TradeTuesday = true;           // Allow Tuesday
input bool            TradeWednesday = true;         // Allow Wednesday
input bool            TradeThursday= true;           // Allow Thursday
input bool            TradeFriday  = true;           // Allow Friday
input bool            CloseOutsideSession = false;   // Close trades outside session

input group "=== Trade management ==="
input int             MaxTradesPerDay = 5;           // Max new trades per day (0 = unlimited)
input bool            ExitOnOppositeCross = true;    // Close on opposite EMA cross
input ulong           MagicNumber  = 20250101;       // EA magic number
input ulong           MaxSlippage  = 20;             // Max slippage (points)

input group "=== On-chart dashboard ==="
input bool            ShowDashboard = true;          // Draw info panel on the chart
input color           PanelText    = clrWhite;       // Dashboard text colour
input int             PanelFontSize= 9;              // Dashboard font size
input int             PanelX       = 12;             // Dashboard X offset (px)
input int             PanelY       = 22;             // Dashboard Y offset (px)

//============================ GLOBALS ===============================

CTrade        trade;
CPositionInfo posinfo;

int     fastHandle = INVALID_HANDLE;
int     slowHandle = INVALID_HANDLE;
int     atrHandle  = INVALID_HANDLE;
int     adxHandle  = INVALID_HANDLE;
int     rsiHandle  = INVALID_HANDLE;

#define MAX_SEND_ATTEMPTS   3    // tries per signal bar for a rejected close or order
#define MODIFY_BACKOFF_SEC  60   // pause SL modifies this long after the server rejects one

datetime g_tradeDay   = 0;     // day boundary for the per-day counter (0 = history not loaded yet)
int      g_tradesToday= 0;     // trades opened during g_tradeDay
datetime g_lastBar    = 0;     // open time of the last fully handled signal bar, seeded in OnInit
int      g_sendFailures = 0;   // rejected closes/orders on the bar being handled
datetime g_modifyPauseUntil = 0; // no SL modify before this time (back-off after a rejection)
string   g_panelPrefix= "VIPRASOL_EA_";
string   g_lastStatus = "Initialising";

//+------------------------------------------------------------------+
//| Expert initialization                                            |
//+------------------------------------------------------------------+
int OnInit()
  {
   if(FastPeriod >= SlowPeriod)
     {
      Print("FastPeriod must be smaller than SlowPeriod");
      return(INIT_PARAMETERS_INCORRECT);
     }
   if(MMMode == MM_FIXED_LOT && FixedLot <= 0.0)
     {
      Print("FixedLot must be positive in fixed-lot mode");
      return(INIT_PARAMETERS_INCORRECT);
     }
   if(MMMode == MM_RISK_PCT && RiskPercent <= 0.0)
     {
      Print("RiskPercent must be positive in risk-percent mode");
      return(INIT_PARAMETERS_INCORRECT);
     }
   if(SL_ATR <= 0.0 || TP_ATR <= 0.0)
     {
      Print("SL_ATR and TP_ATR must be positive");
      return(INIT_PARAMETERS_INCORRECT);
     }

   fastHandle = iMA(_Symbol, SignalTF, FastPeriod, 0, MAMethod, PRICE_CLOSE);
   slowHandle = iMA(_Symbol, SignalTF, SlowPeriod, 0, MAMethod, PRICE_CLOSE);
   atrHandle  = iATR(_Symbol, SignalTF, ATRPeriod);
   if(UseADXFilter) adxHandle = iADX(_Symbol, SignalTF, ADXPeriod);
   if(UseRSIFilter) rsiHandle = iRSI(_Symbol, SignalTF, RSIPeriod, PRICE_CLOSE);

   if(fastHandle == INVALID_HANDLE || slowHandle == INVALID_HANDLE || atrHandle == INVALID_HANDLE)
     {
      Print("Failed to create core indicator handles");
      return(INIT_FAILED);
     }
   if(UseADXFilter && adxHandle == INVALID_HANDLE)
     {
      Print("Failed to create ADX handle");
      return(INIT_FAILED);
     }
   if(UseRSIFilter && rsiHandle == INVALID_HANDLE)
     {
      Print("Failed to create RSI handle");
      return(INIT_FAILED);
     }

   trade.SetExpertMagicNumber(MagicNumber);
   trade.SetDeviationInPoints(MaxSlippage);
   trade.SetTypeFillingBySymbol(_Symbol);

   ResetDayCounterIfNeeded();
   // Seed the bar clock without trading, so the attach tick is never evaluated mid-bar
   g_lastBar = (datetime)SeriesInfoInteger(_Symbol, SignalTF, SERIES_LASTBAR_DATE);
   if(ShowDashboard) DrawDashboard();
   return(INIT_SUCCEEDED);
  }

//+------------------------------------------------------------------+
//| Expert deinitialization                                          |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
   if(fastHandle != INVALID_HANDLE) IndicatorRelease(fastHandle);
   if(slowHandle != INVALID_HANDLE) IndicatorRelease(slowHandle);
   if(atrHandle  != INVALID_HANDLE) IndicatorRelease(atrHandle);
   if(adxHandle  != INVALID_HANDLE) IndicatorRelease(adxHandle);
   if(rsiHandle  != INVALID_HANDLE) IndicatorRelease(rsiHandle);
   ObjectsDeleteAll(0, g_panelPrefix);
  }

//+------------------------------------------------------------------+
//| Read the most recent two closed values of an indicator buffer    |
//| CopyBuffer fills a non-series array oldest-first, so copying     |
//| shifts 1..2 gives buf[0] = shift 2 and buf[1] = shift 1. (The    |
//| old 0..2 copy made "prev" the still-forming bar.)                |
//+------------------------------------------------------------------+
bool ReadBuf(const int handle, const int bufIndex, double &cur, double &prev)
  {
   double buf[];
   if(CopyBuffer(handle, bufIndex, 1, 2, buf) < 2)
      return(false);
   cur  = buf[1];   // shift 1: last closed bar
   prev = buf[0];   // shift 2: the closed bar before it
   return(true);
  }

//+------------------------------------------------------------------+
//| Read a single closed value of an indicator buffer                |
//+------------------------------------------------------------------+
bool ReadVal(const int handle, const int bufIndex, double &val)
  {
   double buf[];
   if(CopyBuffer(handle, bufIndex, 1, 1, buf) < 1)
      return(false);
   val = buf[0];
   return(true);
  }

//+------------------------------------------------------------------+
//| Reset the per-day trade counter when the server day changes.     |
//| The count is rebuilt from today's deal history, so a terminal    |
//| restart, VPS reboot or re-attach does not reset the daily cap.   |
//+------------------------------------------------------------------+
void ResetDayCounterIfNeeded()
  {
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   dt.hour = 0; dt.min = 0; dt.sec = 0;
   datetime dayStart = StructToTime(dt);
   if(dayStart == g_tradeDay)
      return;
   if(!HistorySelect(dayStart, dayStart + 86400))
      return;   // retry on the next tick (with a daily cap, entries wait for the count)

   int entries = 0;
   for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
     {
      ulong deal = HistoryDealGetTicket(i);
      if(deal != 0 &&
         HistoryDealGetString(deal, DEAL_SYMBOL) == _Symbol &&
         HistoryDealGetInteger(deal, DEAL_MAGIC) == (long)MagicNumber &&
         HistoryDealGetInteger(deal, DEAL_ENTRY) == DEAL_ENTRY_IN)
         entries++;
     }
   g_tradeDay    = dayStart;
   g_tradesToday = entries;
  }

//+------------------------------------------------------------------+
//| Current spread in points                                         |
//+------------------------------------------------------------------+
double SpreadPoints()
  {
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if(_Point <= 0.0) return(0.0);
   return((ask - bid) / _Point);
  }

//+------------------------------------------------------------------+
//| Session / day-of-week gate                                       |
//+------------------------------------------------------------------+
bool InSession()
  {
   if(!UseSession) return(true);
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);

   bool dayOk = false;
   switch(dt.day_of_week)
     {
      case 1: dayOk = TradeMonday;    break;
      case 2: dayOk = TradeTuesday;   break;
      case 3: dayOk = TradeWednesday; break;
      case 4: dayOk = TradeThursday;  break;
      case 5: dayOk = TradeFriday;    break;
      default: dayOk = false;         break; // weekend
     }
   if(!dayOk) return(false);

   int h = dt.hour;
   if(SessionStartHour <= SessionEndHour)
      return(h >= SessionStartHour && h < SessionEndHour);
   // Overnight window that wraps midnight
   return(h >= SessionStartHour || h < SessionEndHour);
  }

//+------------------------------------------------------------------+
//| Position sizing                                                  |
//| Rounds DOWN to the lot step and caps it. Never rounds UP to the  |
//| broker minimum: that would risk a multiple of RiskPercent, so a  |
//| lot below the minimum returns 0 and the trade is skipped.        |
//+------------------------------------------------------------------+
double NormalizeVolume(const double requested)
  {
   double minLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double maxLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double lotStep = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double lots = MathMin(requested, maxLot);
   if(MaxLotCap > 0.0) lots = MathMin(lots, MaxLotCap);
   if(lotStep > 0.0) lots = MathFloor(lots / lotStep + 1e-9) * lotStep;   // 1e-9: 0.03/0.01 is 2.999...
   if(lots < minLot - 1e-9)
     {
      PrintFormat("Lot %.4f is below the broker minimum %.2f: trade skipped", requested, minLot);
      return(0.0);
     }
   return(NormalizeDouble(lots, 8));
  }

double LotForRisk(const double stopDistancePrice)
  {
   if(stopDistancePrice <= 0.0) return(0.0);
   double equity    = AccountInfoDouble(ACCOUNT_EQUITY);
   double riskMoney = equity * RiskPercent / 100.0;

   double tickValue = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   double tickSize  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tickValue <= 0.0 || tickSize <= 0.0) return(0.0);

   double moneyPerLot = (stopDistancePrice / tickSize) * tickValue;
   if(moneyPerLot <= 0.0) return(0.0);

   return(NormalizeVolume(riskMoney / moneyPerLot));
  }

double ComputeLots(const double stopDistancePrice)
  {
   if(MMMode == MM_FIXED_LOT)
      return(NormalizeVolume(FixedLot));
   return(LotForRisk(stopDistancePrice));
  }

//+------------------------------------------------------------------+
//| Ticket of this EA's position on this symbol (0 if none), left    |
//| selected. Matches symbol AND magic by ticket: on hedging accounts|
//| PositionSelect(_Symbol) picks the lowest ticket, which can be a  |
//| manual or another EA's trade and hide this EA's own position.    |
//+------------------------------------------------------------------+
ulong MyPositionTicket()
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);   // also selects the position
      if(ticket != 0 &&
         PositionGetString(POSITION_SYMBOL) == _Symbol &&
         PositionGetInteger(POSITION_MAGIC) == (long)MagicNumber)
         return(ticket);
     }
   return(0);
  }

bool HasOpenPosition()
  {
   return(MyPositionTicket() != 0);
  }

//+------------------------------------------------------------------+
//| True when the last CTrade request was executed by the server     |
//+------------------------------------------------------------------+
bool TradeDone()
  {
   uint rc = trade.ResultRetcode();
   return(rc == TRADE_RETCODE_DONE || rc == TRADE_RETCODE_DONE_PARTIAL || rc == TRADE_RETCODE_PLACED);
  }

//+------------------------------------------------------------------+
//| Minimum SL/TP distance from the price: broker stops level + 1 pt |
//+------------------------------------------------------------------+
double StopsDistance()
  {
   return((SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) + 1) * _Point);
  }

//+------------------------------------------------------------------+
//| Entry filter gate (ADX / RSI / spread)                           |
//+------------------------------------------------------------------+
bool FiltersAllowEntry(const bool wantLong, string &reason)
  {
   if(UseSpreadFilter)
     {
      double sp = SpreadPoints();
      if(sp > MaxSpreadPts)
        { reason = StringFormat("spread %.0f > %.0f", sp, MaxSpreadPts); return(false); }
     }

   if(UseADXFilter)
     {
      double adx;
      if(!ReadVal(adxHandle, 0, adx)) { reason = "ADX unavailable"; return(false); }
      if(adx < ADXMinLevel)
        { reason = StringFormat("ADX %.1f < %.1f", adx, ADXMinLevel); return(false); }
     }

   if(UseRSIFilter)
     {
      double rsi;
      if(!ReadVal(rsiHandle, 0, rsi)) { reason = "RSI unavailable"; return(false); }
      if(wantLong && rsi > RSIBuyMax)
        { reason = StringFormat("RSI %.1f > %.1f (long blocked)", rsi, RSIBuyMax); return(false); }
      if(!wantLong && rsi < RSISellMin)
        { reason = StringFormat("RSI %.1f < %.1f (short blocked)", rsi, RSISellMin); return(false); }
     }

   reason = "ok";
   return(true);
  }

//+------------------------------------------------------------------+
//| Send an SL modify; after a rejection, pause modifies for a while |
//| instead of re-sending the same request on every tick.            |
//+------------------------------------------------------------------+
void ModifyStop(const ulong ticket, const double sl, const double tp)
  {
   if(trade.PositionModify(ticket, sl, tp) && TradeDone())
      return;
   g_modifyPauseUntil = TimeCurrent() + MODIFY_BACKOFF_SEC;
   PrintFormat("SL modify to %s rejected (%u %s): next try in %d s", DoubleToString(sl, _Digits),
               trade.ResultRetcode(), trade.ResultRetcodeDescription(), MODIFY_BACKOFF_SEC);
  }

//+------------------------------------------------------------------+
//| Break-even and trailing-stop management on the open position.    |
//| The new SL keeps the broker's stops level from the price, and no |
//| modify is sent while the SL or TP is inside the freeze level.    |
//+------------------------------------------------------------------+
void ManageOpenPosition(const double atrCur)
  {
   if(TimeCurrent() < g_modifyPauseUntil) return;
   ulong ticket = MyPositionTicket();
   if(ticket == 0 || !posinfo.SelectByTicket(ticket)) return;

   long   type     = posinfo.PositionType();
   double openPx   = posinfo.PriceOpen();
   double curSL    = posinfo.StopLoss();
   double curTP    = posinfo.TakeProfit();
   double step     = Trail_StepPts * _Point;
   double minDist  = StopsDistance();
   double freeze   = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_FREEZE_LEVEL) * _Point;

   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double newSL = curSL;

   if(type == POSITION_TYPE_BUY)
     {
      double profit = bid - openPx;
      // Break-even
      if(UseBreakEven && profit >= BE_TriggerATR * atrCur)
        {
         double beSL = NormalizeDouble(openPx + BE_OffsetPts * _Point, _Digits);
         if(beSL > newSL) newSL = beSL;
        }
      // Trailing
      if(UseTrailing)
        {
         double trailSL = NormalizeDouble(bid - Trail_ATR * atrCur, _Digits);
         if(trailSL > newSL) newSL = trailSL;
        }
      // Keep the stops level below the bid; only ratchet upward by >= step
      newSL = MathMin(newSL, NormalizeDouble(bid - minDist, _Digits));
      bool frozen = (curSL > 0.0 && bid - curSL <= freeze) || (curTP > 0.0 && curTP - bid <= freeze);
      if(!frozen && newSL > 0.0 && (curSL == 0.0 || newSL - curSL >= step))
         ModifyStop(ticket, newSL, curTP);
     }
   else if(type == POSITION_TYPE_SELL)
     {
      double profit = openPx - ask;
      if(UseBreakEven && profit >= BE_TriggerATR * atrCur)
        {
         double beSL = NormalizeDouble(openPx - BE_OffsetPts * _Point, _Digits);
         if(curSL == 0.0 || beSL < newSL) newSL = beSL;
        }
      if(UseTrailing)
        {
         double trailSL = NormalizeDouble(ask + Trail_ATR * atrCur, _Digits);
         if(curSL == 0.0 || trailSL < newSL) newSL = trailSL;
        }
      // Keep the stops level above the ask; only ratchet downward by >= step
      if(newSL > 0.0) newSL = MathMax(newSL, NormalizeDouble(ask + minDist, _Digits));
      bool frozen = (curSL > 0.0 && curSL - ask <= freeze) || (curTP > 0.0 && ask - curTP <= freeze);
      if(!frozen && newSL > 0.0 && (curSL == 0.0 || curSL - newSL >= step))
         ModifyStop(ticket, newSL, curTP);
     }
  }

//+------------------------------------------------------------------+
//| On-chart dashboard                                               |
//+------------------------------------------------------------------+
void SetLabel(const string name, const string text, const int row)
  {
   string obj = g_panelPrefix + name;
   if(ObjectFind(0, obj) < 0)
     {
      ObjectCreate(0, obj, OBJ_LABEL, 0, 0, 0);
      ObjectSetInteger(0, obj, OBJPROP_CORNER, CORNER_LEFT_UPPER);
      ObjectSetInteger(0, obj, OBJPROP_XDISTANCE, PanelX);
      ObjectSetInteger(0, obj, OBJPROP_YDISTANCE, PanelY + row * (PanelFontSize + 7));
      ObjectSetInteger(0, obj, OBJPROP_FONTSIZE, PanelFontSize);
      ObjectSetInteger(0, obj, OBJPROP_COLOR, PanelText);
      ObjectSetString(0, obj, OBJPROP_FONT, "Consolas");
      ObjectSetInteger(0, obj, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, obj, OBJPROP_HIDDEN, true);
     }
   ObjectSetString(0, obj, OBJPROP_TEXT, text);
  }

void DrawDashboard()
  {
   if(!ShowDashboard) return;
   double atr = 0.0; ReadVal(atrHandle, 0, atr);
   double adx = 0.0; if(UseADXFilter) ReadVal(adxHandle, 0, adx);
   double rsi = 0.0; if(UseRSIFilter) ReadVal(rsiHandle, 0, rsi);

   string mm = (MMMode == MM_FIXED_LOT) ? StringFormat("Fixed %.2f", FixedLot)
                                        : StringFormat("Risk %.2f%%", RiskPercent);
   string pos = "flat";
   if(HasOpenPosition())
      pos = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) ? "LONG" : "SHORT";

   int r = 0;
   SetLabel("title", "Viprasol MA Cross EA  v2.0", r++);
   SetLabel("sym",   StringFormat("%s  TF=%s", _Symbol, EnumToString((ENUM_TIMEFRAMES)Period())), r++);
   SetLabel("mm",    "MM: " + mm + StringFormat("   Spread: %.0f", SpreadPoints()), r++);
   SetLabel("ind",   StringFormat("ATR=%.5f  ADX=%.1f  RSI=%.1f", atr, adx, rsi), r++);
   SetLabel("trades",StringFormat("Trades today: %d / %s", g_tradesToday,
                       (MaxTradesPerDay > 0 ? IntegerToString(MaxTradesPerDay) : "inf")), r++);
   SetLabel("sess",  "Session: " + (InSession() ? "OPEN" : "CLOSED") + "   Pos: " + pos, r++);
   SetLabel("status","Status: " + g_lastStatus, r++);
   ChartRedraw(0);
  }

//+------------------------------------------------------------------+
//| A close or order the server did not execute: retry on the next   |
//| tick, but give the bar up after MAX_SEND_ATTEMPTS so a rejecting |
//| server is not hammered on every tick.                            |
//+------------------------------------------------------------------+
bool SendFailed(const string what)
  {
   g_sendFailures++;
   g_lastStatus = StringFormat("%s failed (%u), try %d/%d", what, trade.ResultRetcode(),
                               g_sendFailures, MAX_SEND_ATTEMPTS);
   return(g_sendFailures >= MAX_SEND_ATTEMPTS);
  }

//+------------------------------------------------------------------+
//| Send the entry. SL/TP keep the broker's stops level and the lot  |
//| is sized on the stop actually sent. False = retry next tick.     |
//+------------------------------------------------------------------+
bool OpenTrade(const bool wantLong, const double atrCur)
  {
   double ask     = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid     = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double minDist = StopsDistance();
   double slDist  = MathMax(SL_ATR * atrCur, minDist);
   double tpDist  = MathMax(TP_ATR * atrCur, minDist);
   double lots    = ComputeLots(slDist);
   if(lots <= 0.0)
     {
      g_lastStatus = "Skipped: lot size 0 (see Experts log)";
      return(true);
     }

   bool sent;
   if(wantLong)
      sent = trade.Buy(lots, _Symbol, ask, NormalizeDouble(bid - slDist, _Digits),
                       NormalizeDouble(bid + tpDist, _Digits), "Viprasol MA cross long");
   else
      sent = trade.Sell(lots, _Symbol, bid, NormalizeDouble(ask + slDist, _Digits),
                        NormalizeDouble(ask - tpDist, _Digits), "Viprasol MA cross short");
   if(!(sent && TradeDone()))
      return(SendFailed("Order"));

   g_tradesToday++;
   g_lastStatus = StringFormat("Opened %s %.2f lots", (wantLong ? "LONG" : "SHORT"), lots);
   return(true);
  }

//+------------------------------------------------------------------+
//| Decide on the latest closed bar. Returns true when the bar is    |
//| done, false to retry on the next tick (indicator data not ready, |
//| or a close/order the server did not execute).                    |
//+------------------------------------------------------------------+
bool ProcessSignalBar(const double atrCur)
  {
   double fastCur, fastPrev, slowCur, slowPrev, adx, rsi;
   if(!ReadBuf(fastHandle, 0, fastCur, fastPrev) || !ReadBuf(slowHandle, 0, slowCur, slowPrev) ||
      (UseADXFilter && !ReadVal(adxHandle, 0, adx)) || (UseRSIFilter && !ReadVal(rsiHandle, 0, rsi)))
     {
      g_lastStatus = "Waiting for indicator data";
      return(false);
     }

   bool crossUp   = (fastPrev <= slowPrev) && (fastCur > slowCur);
   bool crossDown = (fastPrev >= slowPrev) && (fastCur < slowCur);

   ulong ticket = MyPositionTicket();
   if(ticket != 0)
     {
      long type = PositionGetInteger(POSITION_TYPE);
      if(ExitOnOppositeCross &&
         ((type == POSITION_TYPE_BUY && crossDown) || (type == POSITION_TYPE_SELL && crossUp)))
        {
         if(!(trade.PositionClose(ticket) && TradeDone()))
            return(SendFailed("Close"));
         g_lastStatus = "Closed (opposite cross)";
        }
      return(true);
     }

   if(!crossUp && !crossDown)
     {
      g_lastStatus = "No signal";
      return(true);
     }
   if(!InSession())
     {
      g_lastStatus = "Signal blocked: session";
      return(true);
     }
   // g_tradeDay == 0: today's deal history has not loaded yet, so the count is unknown
   if(MaxTradesPerDay > 0 && (g_tradeDay == 0 || g_tradesToday >= MaxTradesPerDay))
     {
      g_lastStatus = (g_tradeDay == 0) ? "Signal blocked: deal history not loaded"
                                       : "Signal blocked: daily cap";
      return(true);
     }

   bool wantLong = crossUp;
   string reason;
   if(!FiltersAllowEntry(wantLong, reason))
     {
      g_lastStatus = "Blocked: " + reason;
      return(true);
     }
   return(OpenTrade(wantLong, atrCur));
  }

//+------------------------------------------------------------------+
//| Expert tick                                                      |
//+------------------------------------------------------------------+
void OnTick()
  {
   ResetDayCounterIfNeeded();

   double atrCur = 0.0;
   bool atrOk = ReadVal(atrHandle, 0, atrCur);

   // Trailing / break-even run on every tick for responsiveness
   if(atrOk)
      ManageOpenPosition(atrCur);

   // Close positions outside the session window if requested
   ulong ticket = MyPositionTicket();
   if(CloseOutsideSession && ticket != 0 && !InSession())
     {
      if(trade.PositionClose(ticket) && TradeDone())
         g_lastStatus = "Closed (outside session)";
      else
         g_lastStatus = StringFormat("Close failed (%u)", trade.ResultRetcode());
      if(ShowDashboard) DrawDashboard();
      return;
     }

   // Signal logic once per bar, on closed bars only. g_lastBar is seeded in OnInit (or on the
   // first tick if history was not ready), so the attach tick never trades mid-bar, and it only
   // advances once the bar is fully handled, so a failed read, close or order retries next tick.
   datetime curBar = (datetime)SeriesInfoInteger(_Symbol, SignalTF, SERIES_LASTBAR_DATE);
   if(g_lastBar == 0)
      g_lastBar = curBar;
   if(curBar != g_lastBar && atrOk && ProcessSignalBar(atrCur))
     {
      g_lastBar      = curBar;
      g_sendFailures = 0;
     }

   if(ShowDashboard) DrawDashboard();
  }
//+------------------------------------------------------------------+
