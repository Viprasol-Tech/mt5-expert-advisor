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

#define MAX_SEND_ATTEMPTS   3    // tries for a close/order the server rejected WITHOUT executing it
#define RETRY_BACKOFF_SEC   60   // pause SL modifies / session closes this long after a rejection

//--- A close or entry decided on a signal bar and not yet executed by the server
enum ENUM_PENDING { PENDING_NONE, PENDING_CLOSE, PENDING_BUY, PENDING_SELL };

datetime g_tradeDay   = 0;     // day the cached count below belongs to
int      g_tradesToday= 0;     // positions this EA opened today on this symbol (from deal history)
datetime g_lastBar    = 0;     // open time of the last fully handled signal bar (0 = seed on next tick)
ENUM_PENDING g_pending = PENDING_NONE; // action being retried
datetime g_pendingBar = 0;     // signal bar the pending action was decided on
int      g_pendingTries = 0;   // attempts made for the pending action
datetime g_modifyPauseUntil = 0; // no SL modify before this time (back-off after a rejection)
datetime g_closePauseUntil  = 0; // no outside-session close before this time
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
   if(MMMode == MM_FIXED_LOT && FixedLot < SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN))
     {
      PrintFormat("FixedLot %.2f is below the broker minimum %.2f", FixedLot,
                  SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN));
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

   // Globals keep their values when only the chart symbol/timeframe or inputs change,
   // so reset the per-run state here. g_lastBar = 0 makes the first tick seed the bar
   // clock without trading, so the attach tick is never evaluated mid-bar.
   g_lastBar = 0;
   g_pending = PENDING_NONE;
   g_tradeDay = 0;
   g_modifyPauseUntil = 0;
   g_closePauseUntil  = 0;
   RefreshTradesToday();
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
//| Start of the current server day                                  |
//+------------------------------------------------------------------+
datetime TodayStart()
  {
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   dt.hour = 0; dt.min = 0; dt.sec = 0;
   return(StructToTime(dt));
  }

//+------------------------------------------------------------------+
//| Count the entry orders this EA filled today on this symbol from  |
//| the deal history (distinct orders: partial fills count once, a   |
//| netting account's add-ons each count, and an order that executed |
//| despite an error reply is counted).                              |
//| Recounted at every cap check, so a restart, re-attach or history |
//| that synced late cannot reset the daily cap. False = no history. |
//+------------------------------------------------------------------+
bool RefreshTradesToday()
  {
   datetime dayStart = TodayStart();
   if(!HistorySelect(dayStart, dayStart + 86400))
      return(false);

   long ids[];
   for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
     {
      ulong deal = HistoryDealGetTicket(i);
      if(deal == 0 || HistoryDealGetString(deal, DEAL_SYMBOL) != _Symbol ||
         HistoryDealGetInteger(deal, DEAL_MAGIC) != (long)MagicNumber ||
         HistoryDealGetInteger(deal, DEAL_ENTRY) != DEAL_ENTRY_IN)
         continue;
      long id = HistoryDealGetInteger(deal, DEAL_ORDER);
      bool seen = false;
      for(int k = ArraySize(ids) - 1; k >= 0 && !seen; k--)
         seen = (ids[k] == id);
      if(!seen)
        {
         int n = ArraySize(ids);
         ArrayResize(ids, n + 1);
         ids[n] = id;
        }
     }
   g_tradeDay    = dayStart;
   g_tradesToday = ArraySize(ids);
   return(true);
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
      PrintFormat("Lot %.4f (requested %.4f, after caps and step) is below the broker minimum %.2f: trade skipped",
                  lots, requested, minLot);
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
   g_modifyPauseUntil = TimeCurrent() + RETRY_BACKOFF_SEC;
   PrintFormat("SL modify to %s rejected (%u %s): next try in %d s", DoubleToString(sl, _Digits),
               trade.ResultRetcode(), trade.ResultRetcodeDescription(), RETRY_BACKOFF_SEC);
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
         if(newSL == 0.0 || beSL < newSL) newSL = beSL;
        }
      if(UseTrailing)
        {
         double trailSL = NormalizeDouble(ask + Trail_ATR * atrCur, _Digits);
         if(newSL == 0.0 || trailSL < newSL) newSL = trailSL;   // keep a tighter break-even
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
//| Retcodes that mean the server did NOT execute the request, so a  |
//| resend cannot double a trade. Anything else (timeout, lost       |
//| connection, unknown error) may have executed and is not resent.  |
//+------------------------------------------------------------------+
bool SafeToResend()
  {
   uint rc = trade.ResultRetcode();
   return(rc == TRADE_RETCODE_REQUOTE || rc == TRADE_RETCODE_REJECT || rc == TRADE_RETCODE_INVALID_PRICE ||
          rc == TRADE_RETCODE_PRICE_CHANGED || rc == TRADE_RETCODE_PRICE_OFF);
  }

//+------------------------------------------------------------------+
//| Send the entry. SL/TP keep the broker's stops level, and the lot |
//| is sized on the stop actually sent PLUS the spread: a buy fills  |
//| at the ask but its stop triggers on the bid (and vice versa).    |
//| True = done (sent, or skipped for lot size 0); false = rejected. |
//+------------------------------------------------------------------+
bool OpenTrade(const bool wantLong, const double atrCur)
  {
   double ask     = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid     = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double minDist = StopsDistance();
   double slDist  = MathMax(SL_ATR * atrCur, minDist);
   double tpDist  = MathMax(TP_ATR * atrCur, minDist);
   double lots    = ComputeLots(slDist + (ask - bid));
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
      return(false);

   g_tradesToday++;
   g_lastStatus = StringFormat("Opened %s %.2f lots", (wantLong ? "LONG" : "SHORT"), lots);
   return(true);
  }

//+------------------------------------------------------------------+
//| One attempt at the pending close or entry. A close is dropped    |
//| once the position is gone (it never turns into a reversal) and  |
//| an entry once a position exists or its signal bar has passed. A  |
//| rejection is retried on later ticks only if the server did not   |
//| execute it, up to MAX_SEND_ATTEMPTS; an entry retry also needs   |
//| the session and spread gates to still pass. A partly filled      |
//| close keeps retrying the rest. Returns true if a request was sent|
//+------------------------------------------------------------------+
bool TryPending(const double atrCur, const datetime curBar)
  {
   if(g_pending == PENDING_NONE)
      return(false);
   ulong ticket  = MyPositionTicket();
   bool  isClose = (g_pending == PENDING_CLOSE);
   bool  moot    = isClose ? ticket == 0
                           : (ticket != 0 || curBar != g_pendingBar || !InSession() ||
                              (UseSpreadFilter && SpreadPoints() > MaxSpreadPts));
   if(moot)
     {
      g_pending = PENDING_NONE;
      return(false);
     }

   bool done;
   if(isClose)
     {
      done = trade.PositionClose(ticket) && trade.ResultRetcode() == TRADE_RETCODE_DONE;
      if(done) g_lastStatus = "Closed (opposite cross)";
     }
   else
      done = OpenTrade(g_pending == PENDING_BUY, atrCur);
   if(done)
     {
      g_pending = PENDING_NONE;
      return(true);
     }

   g_pendingTries++;
   bool partial = isClose && trade.ResultRetcode() == TRADE_RETCODE_DONE_PARTIAL;
   bool retry   = (partial || SafeToResend()) && g_pendingTries < MAX_SEND_ATTEMPTS;
   g_lastStatus = StringFormat("%s failed (%u)%s", (isClose ? "Close" : "Order"), trade.ResultRetcode(),
                               (retry ? ", retrying" : ""));
   if(!retry)
     {
      PrintFormat("%s not retried (result %u %s): check the position and the trade log", (isClose ? "Close" : "Order"),
                  trade.ResultRetcode(), trade.ResultRetcodeDescription());
      g_pending = PENDING_NONE;
     }
   return(true);
  }

//+------------------------------------------------------------------+
//| Record a new decision for this bar and make the first attempt    |
//+------------------------------------------------------------------+
void StartAction(const ENUM_PENDING action, const double atrCur, const datetime bar)
  {
   g_pending      = action;
   g_pendingBar   = bar;
   g_pendingTries = 0;
   TryPending(atrCur, bar);
  }

//+------------------------------------------------------------------+
//| Decide on the latest closed bar. Returns true when the bar is    |
//| decided, false to re-evaluate on the next tick because the data  |
//| it needs (indicators, today's deal history) is not ready yet.    |
//+------------------------------------------------------------------+
bool ProcessSignalBar(const double atrCur, const datetime bar)
  {
   double fastCur, fastPrev, slowCur, slowPrev;
   if(atrCur <= 0.0 || !ReadBuf(fastHandle, 0, fastCur, fastPrev) || !ReadBuf(slowHandle, 0, slowCur, slowPrev))
     {
      g_lastStatus = "Waiting for indicator data";
      return(false);
     }

   bool crossUp   = (fastPrev <= slowPrev) && (fastCur > slowCur);
   bool crossDown = (fastPrev >= slowPrev) && (fastCur < slowCur);

   if(MyPositionTicket() != 0)
     {
      long type = PositionGetInteger(POSITION_TYPE);
      if(ExitOnOppositeCross &&
         ((type == POSITION_TYPE_BUY && crossDown) || (type == POSITION_TYPE_SELL && crossUp)))
         StartAction(PENDING_CLOSE, atrCur, bar);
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
   if(MaxTradesPerDay > 0)
     {
      if(!RefreshTradesToday())
        {
         g_lastStatus = "Waiting for deal history";
         return(false);
        }
      if(g_tradesToday >= MaxTradesPerDay)
        {
         g_lastStatus = "Signal blocked: daily cap";
         return(true);
        }
     }

   // Filter data must be ready before deciding an entry (the exit above does not need it)
   double adx, rsi;
   if((UseADXFilter && !ReadVal(adxHandle, 0, adx)) || (UseRSIFilter && !ReadVal(rsiHandle, 0, rsi)))
     {
      g_lastStatus = "Waiting for indicator data";
      return(false);
     }
   string reason;
   if(!FiltersAllowEntry(crossUp, reason))
     {
      g_lastStatus = "Blocked: " + reason;
      return(true);
     }
   StartAction(crossUp ? PENDING_BUY : PENDING_SELL, atrCur, bar);
   return(true);
  }

//+------------------------------------------------------------------+
//| Expert tick                                                      |
//+------------------------------------------------------------------+
void OnTick()
  {
   if(TodayStart() != g_tradeDay)
      RefreshTradesToday();

   double atrCur = 0.0;
   bool atrOk = ReadVal(atrHandle, 0, atrCur);

   // Trailing / break-even run on every tick for responsiveness
   if(atrOk)
      ManageOpenPosition(atrCur);

   // Close positions outside the session window if requested (backs off after a rejection)
   ulong ticket = MyPositionTicket();
   if(CloseOutsideSession && ticket != 0 && !InSession())
     {
      if(TimeCurrent() >= g_closePauseUntil)
        {
         if(trade.PositionClose(ticket) && TradeDone())
            g_lastStatus = "Closed (outside session)";
         else
           {
            g_closePauseUntil = TimeCurrent() + RETRY_BACKOFF_SEC;
            g_lastStatus = StringFormat("Close failed (%u), next try in %d s", trade.ResultRetcode(),
                                        RETRY_BACKOFF_SEC);
           }
        }
      if(ShowDashboard) DrawDashboard();
      return;
     }

   // Signal logic once per bar, on closed bars only. The first tick seeds the bar clock without
   // trading, so the attach tick never trades mid-bar; a bar is marked done only once the data it
   // needs was ready, and a rejected close or entry is retried by TryPending.
   datetime curBar = (datetime)SeriesInfoInteger(_Symbol, SignalTF, SERIES_LASTBAR_DATE);
   if(curBar != 0)
     {
      // A tick that just sent a retry leaves the new-bar decision for the next tick, so it
      // reads the position list after that request, never in the same instant.
      bool sentRetry = atrOk && TryPending(atrCur, curBar);
      if(g_lastBar == 0)
         g_lastBar = curBar;
      else if(!sentRetry && curBar != g_lastBar && atrOk && ProcessSignalBar(atrCur, curBar))
         g_lastBar = curBar;
     }

   if(ShowDashboard) DrawDashboard();
  }
//+------------------------------------------------------------------+
