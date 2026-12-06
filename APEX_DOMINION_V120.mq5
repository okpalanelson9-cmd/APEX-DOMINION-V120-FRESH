//+------------------------------------------------------------------+
//| APEX DOMINION V120 - Conqueror Iceberg dashboard/arrow edition  |
//| Closed-candle signals from an 8-period exponential moving average.|
//+------------------------------------------------------------------+
#property copyright "Zweli fx | Forever Dinesty Investments"
#property version   "120.00"
#property strict
#property description "APEX DOMINION V120: Conqueror dashboard + confirmed arrow + EMA8 entry; opposite-arrow exit."
#include <Trade/Trade.mqh>

input string InpScannerIndicatorName = "Conqueror_Iceberg_V51_Dashboard_Scanner_V120"; // Indicator compiled in MQL5\Indicators
input bool   InpUseChartScannerIfAttached = true;    // Reuse the visible V120 scanner when already attached
input double InpLots = 0.0;                         // 0 = broker minimum; otherwise use this lot on every symbol
input double InpProfitTargetUSD = 3.50;           // Fixed maximum profit target per position, in USD
input bool   InpTargetInAccountCurrency = false;    // Treat TP amounts as account currency instead of USD
input int    InpMinDashboardAgreement = 6;          // Medium/Strong direction requires at least 6 of 11 votes
input int    InpEntryIntervalSeconds = 15;          // Seconds between additional entries on the same confirmed signal
input bool   InpUseSessionFilter = true;            // Keep the broker trading-session/gap filter enabled
input int    InpMaxOpenPositions = 5;               // Absolute cap: 1 to 5; actual cap scales with dashboard votes
input ulong  InpMagicNumber = 261118104;            // Keep the existing V109 magic number for position ownership
input ulong  InpDeviationPoints = 20;               // Allowed execution deviation in points
input bool   InpShowDashboard = false;              // Keep chart clean: use the Conqueror scanner dashboard only

enum EmaDirection
  {
   EMA_SELL = -1,
   EMA_NEUTRAL = 0,
   EMA_BUY = 1,
   EMA_UNAVAILABLE = 2
  };

#define MAIN_TIMEFRAME_COUNT 1

const string EA_NAME = "APEX DOMINION V120";
const int EMA_PERIOD = 8;
const int SCANNER_BUY_ARROW_BUFFER = 5;
const int SCANNER_SELL_ARROW_BUFFER = 6;
const int SCANNER_DASHBOARD_DIRECTION_BUFFER = 16;
const int SCANNER_DASHBOARD_VOTES_BUFFER = 17;
const int SCANNER_DASHBOARD_READY_BUFFER = 18;
const int DAY_SECONDS = 86400;
const int GAP_PAUSE_SECONDS = 3600;
const int FX_DISCOVERY_RETRY_SECONDS = 3;

CTrade g_trade;
int g_ema[MAIN_TIMEFRAME_COUNT] = {INVALID_HANDLE};
int g_scanner = INVALID_HANDLE;
EmaDirection g_alignmentDirection = EMA_NEUTRAL;
datetime g_signalCycleBar = 0;     // Active chart-timeframe bar identity for the latest confirmed arrow
datetime g_signalBarTime = 0;         // Chart-timeframe candle on which the scanner arrow appeared
datetime g_lastObservedArrowTime = 0;
EmaDirection g_lastArrowDirection = EMA_NEUTRAL;
string g_stateKey = "";
double g_lots = 0.0;
double g_profitTarget = 0.0;
string g_currency;
int g_currencyDigits = 2;
string g_fxCurrency;
double g_currencyScale = 1.0;
bool g_targetReady = false;
bool g_netting = false;
ulong g_checkedNetPosition = 0;
long g_checkedNetPositionUpdate = 0;
double g_checkedNetPositionVolume = 0.0;
bool g_netPositionOwn = false;
bool g_arrowBaselineSet = false;

struct FxLeg
  {
   string symbol;
   bool inverse;
  };

FxLeg g_fxFirst;
FxLeg g_fxSecond;
datetime g_nextFxSearch = 0;
long g_lastEntryAttemptMs = 0;
datetime g_lastEntryAttemptSignalCycle = 0;
long g_lastCloseAttemptMs = 0;
ulong g_unsettledTradeOrder = 0;
bool g_exitBuys = false;
bool g_exitSells = false;
string g_lastTrade = "";
string g_dashboard = "";

struct TradeSession
  {
   datetime opens;
   datetime closes;
  };

TradeSession g_sessions[];
datetime g_sessionMinute = 0;

// Keep the latest confirmed scanner signal across chart refreshes and EA restarts.
// The signal-cycle bar is an identity/cooldown key, not a timed entry window. MT5
// terminal globals are scoped to this trading account, symbol and magic number.
void SaveSignalState()
  {
   if(g_stateKey == "" || MQLInfoInteger(MQL_TESTER))
      return;
   // Save the confirmed arrow direction and its signal-cycle identity together.
   const long state = ((long)g_signalCycleBar + 1) * (int)g_alignmentDirection;
   if(GlobalVariableSet(g_stateKey, (double)state) == 0)
      PrintFormat("%s could not save its confirmed signal (error %d)", EA_NAME, GetLastError());
   else
      GlobalVariablesFlush();
  }

void LoadSignalState()
  {
   if(MQLInfoInteger(MQL_TESTER))
      return; // Test runs must not inherit a previous cycle from terminal globals.
   // V120 uses its own key so an old EMA-alignment state cannot become a scanner-arrow signal.
   g_stateKey = StringFormat("F120_%I64d_%s_%d_%I64u_",
                             AccountInfoInteger(ACCOUNT_LOGIN), _Symbol, (int)_Period, InpMagicNumber);
   if(StringLen(g_stateKey) > 60)
     {
      // Compress unusually long symbol names into a stable numeric hash.
      uint hash = (uint)2166136261;
      for(int i = 0; i < StringLen(_Symbol); ++i)
         hash = (hash ^ (uint)StringGetCharacter(_Symbol, i)) * (uint)16777619;
      g_stateKey = StringFormat("F120_%I64d_%u_%d_%I64u_",
                                AccountInfoInteger(ACCOUNT_LOGIN), hash, (int)_Period, InpMagicNumber);
     }
   double stored;
   if(!GlobalVariableGet(g_stateKey, stored) || !MathIsValidNumber(stored) || stored == 0.0)
      return;

   g_alignmentDirection = (stored > 0.0 ? EMA_BUY : EMA_SELL);
   g_lastArrowDirection = g_alignmentDirection;
   g_signalCycleBar = (datetime)((long)MathAbs(stored) - 1);
   g_signalBarTime = g_signalCycleBar - PeriodSeconds(_Period);
   g_lastObservedArrowTime = g_signalBarTime;
  }

bool RefreshTradingSessions(const datetime minute)
  {
   g_sessionMinute = minute;
   ArrayResize(g_sessions, 0);
   const datetime midnight = minute - minute % DAY_SECONDS;
   MqlDateTime date;
   if(!TimeToStruct(midnight, date))
      return false;

   for(int day = -2; day <= 2; ++day)
     {
      const ENUM_DAY_OF_WEEK weekday = (ENUM_DAY_OF_WEEK)((date.day_of_week + day + 7) % 7);
      const datetime dayStart = midnight + day * DAY_SECONDS;
      for(uint index = 0; ; ++index)
        {
         datetime from, to;
         if(!SymbolInfoSessionTrade(_Symbol, weekday, index, from, to))
            break;

         // The broker can encode the end as 24:00 or as an offset into tomorrow.
         const long startOffset = from % DAY_SECONDS;
         long endOffset = to;
         if(endOffset <= startOffset)
            endOffset += DAY_SECONDS;
         if(endOffset > 2 * DAY_SECONDS)
           {
            ArrayResize(g_sessions, 0);
            return false;
           }

         const int count = ArraySize(g_sessions);
         if(ArrayResize(g_sessions, count + 1, 16) != count + 1)
           {
            ArrayResize(g_sessions, 0);
            return false;
           }

         // Keep sessions sorted by start so contiguous sessions can be merged once.
         const datetime opens = dayStart + startOffset;
         int slot = count;
         while(slot > 0 && g_sessions[slot - 1].opens > opens)
           {
            g_sessions[slot] = g_sessions[slot - 1];
            --slot;
           }
         g_sessions[slot].opens = opens;
         g_sessions[slot].closes = dayStart + endOffset;
        }
     }

   int merged = 0;
   const int count = ArraySize(g_sessions);
   for(int i = 0; i < count; ++i)
     {
      if(merged == 0 || g_sessions[i].opens > g_sessions[merged - 1].closes)
         g_sessions[merged++] = g_sessions[i];
      else if(g_sessions[i].closes > g_sessions[merged - 1].closes)
         g_sessions[merged - 1].closes = g_sessions[i].closes;
     }

   if(ArrayResize(g_sessions, merged) != merged)
     {
      ArrayResize(g_sessions, 0);
      return false;
     }
   return merged > 0;
  }

string SessionBlockReason(const datetime now)
  {
   const datetime minute = now - now % 60;
   if(minute != g_sessionMinute && !RefreshTradingSessions(minute))
      return "Gap filter: broker session schedule unavailable";

   const int count = ArraySize(g_sessions);
   for(int i = 0; i < count; ++i)
     {
      if(now < g_sessions[i].opens || now >= g_sessions[i].closes)
         continue;
      if(now >= g_sessions[i].closes - GAP_PAUSE_SECONDS)
         return "Gap filter: within one hour of session close";
      if(now < g_sessions[i].opens + GAP_PAUSE_SECONDS)
         return "Gap filter: waiting until " +
                TimeToString(g_sessions[i].opens + GAP_PAUSE_SECONDS, TIME_DATE | TIME_MINUTES);
      return "";
     }
   return count == 0 ? "Gap filter: broker session schedule unavailable" : "Gap filter: market closed";
  }

string DirectionText(const EmaDirection direction)
  {
   switch(direction)
     {
      case EMA_BUY: return "BUY";
      case EMA_SELL: return "SELL";
      case EMA_NEUTRAL: return "NEUTRAL";
      default: return "LOADING";
     }
  }

double SelectedProfitTargetUSD()
  {
   return MathMin(InpProfitTargetUSD, 3.50);
  }

void ConfigureAccountCurrency()
  {
   g_currency = AccountInfoString(ACCOUNT_CURRENCY);
   g_currencyDigits = (int)AccountInfoInteger(ACCOUNT_CURRENCY_DIGITS);
   if(g_currencyDigits < 0 || g_currencyDigits > 8)
      g_currencyDigits = 2;

   g_fxCurrency = g_currency;
   StringToUpper(g_fxCurrency);
   g_currencyScale = 1.0;

   if(g_fxCurrency == "USC")
     {
      g_fxCurrency = "USD";
      g_currencyScale = 100.0;
     }
   else if(g_fxCurrency == "GBX" || g_currency == "GBp")
     {
      g_fxCurrency = "GBP";
      g_currencyScale = 100.0;
     }
   else if(g_fxCurrency == "ZAC")
     {
      g_fxCurrency = "ZAR";
      g_currencyScale = 100.0;
     }
  }

bool ReadFxLeg(const FxLeg &leg, double &factor)
  {
   MqlTick quote;
   if(leg.symbol == "" || !SymbolInfoTick(leg.symbol, quote) || quote.time <= 0 ||
      quote.bid <= 0.0 || quote.ask < quote.bid ||
      !MathIsValidNumber(quote.bid) || !MathIsValidNumber(quote.ask))
      return false;
   factor = leg.inverse ? 1.0 / quote.ask : quote.bid;
   return factor > 0.0 && MathIsValidNumber(factor);
  }

bool FindFxLeg(const string from, const string to, FxLeg &leg, double &factor)
  {
   // Search Market Watch first, then allow a hidden broker conversion symbol.
   for(int pass = 0; pass < 2; ++pass)
     {
      const bool selected = (pass == 0);
      const int total = SymbolsTotal(selected);
      for(int i = 0; i < total; ++i)
        {
         const string name = SymbolName(i, selected);
         if(name == "")
            continue;
         const string base = SymbolInfoString(name, SYMBOL_CURRENCY_BASE);
         const string quote = SymbolInfoString(name, SYMBOL_CURRENCY_PROFIT);
         const bool direct = base == from && quote == to;
         const bool inverse = base == to && quote == from;
         if(!direct && !inverse)
            continue;

         const long calculation = SymbolInfoInteger(name, SYMBOL_TRADE_CALC_MODE);
         if(calculation != SYMBOL_CALC_MODE_FOREX && calculation != SYMBOL_CALC_MODE_FOREX_NO_LEVERAGE)
           {
            string ticker = name;
            StringToUpper(ticker);
            StringReplace(ticker, "/", "");
            if(StringFind(ticker, base + quote) < 0)
               continue;
           }
         if(!selected && !SymbolSelect(name, true))
            continue;

         leg.symbol = name;
         leg.inverse = inverse;
         if(ReadFxLeg(leg, factor))
            return true;
        }
     }

   leg.symbol = "";
   return false;
  }

bool ReadFxRoute(double &factor)
  {
   double first, second = 1.0;
   if(!ReadFxLeg(g_fxFirst, first))
      return false;
   if(g_fxSecond.symbol != "" && !ReadFxLeg(g_fxSecond, second))
      return false;
   factor = first * second;
   return MathIsValidNumber(factor) && factor > 0.0;
  }

bool FindFxRoute(double &factor)
  {
   g_fxFirst.symbol = "";
   g_fxSecond.symbol = "";
   if(FindFxLeg("USD", g_fxCurrency, g_fxFirst, factor))
      return true;

   const string bridges[2] = {"EUR", "GBP"};
   for(int i = 0; i < 2; ++i)
     {
      if(bridges[i] == g_fxCurrency)
         continue;
      double first, second;
      if(FindFxLeg("USD", bridges[i], g_fxFirst, first) &&
         FindFxLeg(bridges[i], g_fxCurrency, g_fxSecond, second))
        {
         factor = first * second;
         return MathIsValidNumber(factor) && factor > 0.0;
        }
     }

   g_fxFirst.symbol = "";
   g_fxSecond.symbol = "";
   return false;
  }

void UpdateProfitTarget(const datetime now)
  {
   const double requested = SelectedProfitTargetUSD();
   if(InpTargetInAccountCurrency || g_fxCurrency == "USD")
     {
      g_profitTarget = InpTargetInAccountCurrency ? requested : requested * g_currencyScale;
      g_targetReady = MathIsValidNumber(g_profitTarget) && g_profitTarget > 0.0;
      return;
     }

   double rate;
   g_targetReady = false;
   if(!ReadFxRoute(rate))
     {
      if(now < g_nextFxSearch)
         return;
      g_nextFxSearch = now + FX_DISCOVERY_RETRY_SECONDS;
      if(!FindFxRoute(rate))
         return;
     }

   // Account profits are compared in the account currency. Round upward
   // to the account's smallest displayed unit to meet the converted target.
   const double units = MathPow(10.0, g_currencyDigits);
   const double unrounded = requested * rate * g_currencyScale;
   if(!MathIsValidNumber(unrounded) || unrounded <= 0.0)
      return;
   g_profitTarget = MathMax(1.0, MathCeil(unrounded * units - 1e-9)) / units;
   g_targetReady = MathIsValidNumber(g_profitTarget) && g_profitTarget > 0.0;
  }

string ConfigureEntryVolume()
  {
   const double minimum = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   const double maximum = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   const double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   g_lots = 0.0;
   if(!MathIsValidNumber(minimum) || !MathIsValidNumber(maximum) || !MathIsValidNumber(step) ||
      minimum <= 0.0 || maximum < minimum || step <= 0.0)
      return "Waiting for broker lot specifications";

   const double lots = (InpLots > 0.0 ? InpLots : minimum);
   if(lots < minimum - 1e-9 || lots > maximum + 1e-9 ||
      MathAbs((lots - minimum) / step - MathRound((lots - minimum) / step)) > 1e-7)
      return StringFormat("Broker rejects %.8g lots for %s (min %.8g, max %.8g, step %.8g)",
                          lots, _Symbol, minimum, maximum, step);

   g_lots = lots;
   return "";
  }

void ShowStatus(const EmaDirection dashboardDirection,const int dashboardVotes,
                const int dashboardReady,const EmaDirection arrowDirection,
                const EmaDirection emaDirection,const int positions,const int positionLimit,
                const string status)
  {
   if(!InpShowDashboard)
      return;

   string agreement="WAIT";
   if(dashboardVotes>=8) agreement="STRONG";
   else if(dashboardVotes>=6) agreement="MEDIUM";
   string dashboard=EA_NAME+"   |   "+_Symbol+"  "+EnumToString(_Period)+"\n";
   dashboard+=StringFormat("Scanner: %s %s (%d/11, ready %d/11)\n",
                           agreement,DirectionText(dashboardDirection),dashboardVotes,dashboardReady);
   dashboard+="Arrow: "+DirectionText(arrowDirection)+"   |   EMA8: "+DirectionText(emaDirection)+"\n";
   dashboard+="Signal: "+(g_signalBarTime>0 ? "confirmed" : "waiting")+"   |   Lots: "+(g_lots>0.0 ? DoubleToString(g_lots,8) : "waiting")+"\n";
   string target=(g_targetReady ? DoubleToString(g_profitTarget,g_currencyDigits)+" "+g_currency : "waiting for currency conversion");
   dashboard+=StringFormat("Open %d/%d   |   TP %s per position\n",positions,positionLimit,target);
   dashboard+=status;
   if(g_lastTrade!="")
      dashboard+="\nLast request: "+g_lastTrade;
   if(dashboard==g_dashboard)
      return;
   Comment(dashboard);
   g_dashboard=dashboard;
  }

bool TradingEnabled()
  {
   return MQLInfoInteger(MQL_TRADE_ALLOWED) &&
          TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) &&
          AccountInfoInteger(ACCOUNT_TRADE_ALLOWED) &&
          AccountInfoInteger(ACCOUNT_TRADE_EXPERT);
  }

bool VerifyNetPosition(const ulong ticket)
  {
   const ulong identifier = (ulong)PositionGetInteger(POSITION_IDENTIFIER);
   const long changedAt = PositionGetInteger(POSITION_TIME_UPDATE_MSC);
   const double volume = PositionGetDouble(POSITION_VOLUME);
   const long typeAtStart = PositionGetInteger(POSITION_TYPE);
   if(identifier == 0 || changedAt <= 0 || volume <= 0.0)
      return false;

   if(g_checkedNetPosition == identifier && g_checkedNetPositionUpdate == changedAt &&
      g_checkedNetPositionVolume == volume)
      return g_netPositionOwn;

   if(!HistorySelectByPosition(identifier))
      return false;

   bool ownOpening = false;
   bool foreignDeal = false;
   double netVolume = 0.0;
   for(int i = HistoryDealsTotal() - 1; i >= 0; --i)
     {
      const ulong deal = HistoryDealGetTicket(i);
      if(deal == 0)
         return false;

      const long type = HistoryDealGetInteger(deal, DEAL_TYPE);
      if(type != DEAL_TYPE_BUY && type != DEAL_TYPE_SELL)
         continue;
      if((ulong)HistoryDealGetInteger(deal, DEAL_MAGIC) != InpMagicNumber)
        {
         foreignDeal = true;
         break;
        }
      const double dealVolume = HistoryDealGetDouble(deal, DEAL_VOLUME);
      netVolume += type == DEAL_TYPE_BUY ? dealVolume : -dealVolume;
      if(HistoryDealGetInteger(deal, DEAL_ENTRY) == DEAL_ENTRY_IN)
         ownOpening = true;
     }

   if(!PositionSelectByTicket(ticket) ||
      (ulong)PositionGetInteger(POSITION_IDENTIFIER) != identifier ||
      (ulong)PositionGetInteger(POSITION_MAGIC) != InpMagicNumber ||
      PositionGetInteger(POSITION_TIME_UPDATE_MSC) != changedAt ||
      PositionGetInteger(POSITION_TYPE) != typeAtStart ||
      PositionGetDouble(POSITION_VOLUME) != volume)
      return false;

   const double expectedVolume = typeAtStart == POSITION_TYPE_BUY ? volume : -volume;
   // Retry if the terminal has not yet received the full history of the live position.
   if(!foreignDeal && (!ownOpening || MathAbs(expectedVolume - netVolume) > 1e-8))
      return false;

   g_checkedNetPosition = identifier;
   g_checkedNetPositionUpdate = changedAt;
   g_checkedNetPositionVolume = volume;
   g_netPositionOwn = !foreignDeal;
   return g_netPositionOwn;
  }

bool OwnPosition(const ulong ticket)
  {
   if(ticket == 0 || !PositionSelectByTicket(ticket) ||
      PositionGetString(POSITION_SYMBOL) != _Symbol ||
      (ulong)PositionGetInteger(POSITION_MAGIC) != InpMagicNumber)
      return false;
   return !g_netting || VerifyNetPosition(ticket);
  }

// A netting account merges same-symbol entries into one position. Count the
// distinct EA entry orders so the confidence-based 1-5 cap still applies.
int CountNettingEntryOrders(const ulong identifier)
  {
   if(identifier==0 || !HistorySelectByPosition(identifier))
      return 1; // Conservative fallback: treat the existing net position as one layer.

   ulong orders[];
   for(int i=0; i<HistoryDealsTotal(); ++i)
     {
      ulong deal=HistoryDealGetTicket(i);
      if(deal==0)
         continue;
      long type=HistoryDealGetInteger(deal,DEAL_TYPE);
      if((type!=DEAL_TYPE_BUY && type!=DEAL_TYPE_SELL) ||
         HistoryDealGetInteger(deal,DEAL_ENTRY)!=DEAL_ENTRY_IN ||
         (ulong)HistoryDealGetInteger(deal,DEAL_MAGIC)!=InpMagicNumber)
         continue;

      ulong order=(ulong)HistoryDealGetInteger(deal,DEAL_ORDER);
      bool found=false;
      for(int j=0; j<ArraySize(orders); ++j)
         if(orders[j]==order)
           {
            found=true;
            break;
           }
      if(!found)
        {
         int size=ArraySize(orders);
         if(ArrayResize(orders,size+1)!=size+1)
            return (int)MathMax(1,size);
         orders[size]=order;
        }
     }
   return (int)MathMax(1,ArraySize(orders));
  }

bool BlockingActiveOrder(const bool includeForeignNettingOrders = true)
  {
   for(int i = OrdersTotal() - 1; i >= 0; --i)
     {
      if(OrderGetTicket(i) != 0 && OrderGetString(ORDER_SYMBOL) == _Symbol &&
         ((includeForeignNettingOrders && g_netting) || (ulong)OrderGetInteger(ORDER_MAGIC) == InpMagicNumber))
         return true;
     }

   // A placed or partially filled order may arrive in the terminal after the server reply.
   if(g_unsettledTradeOrder != 0)
     {
      if(!HistoryOrderSelect(g_unsettledTradeOrder))
         return true;
      g_unsettledTradeOrder = 0;
     }
   return false;
  }

int CountPositions(bool &hasBuy, bool &hasSell)
  {
   int count = 0;
   hasBuy = false;
   hasSell = false;
   for(int i = PositionsTotal() - 1; i >= 0; --i)
     {
      if(!OwnPosition(PositionGetTicket(i)))
         continue;
      ++count;
      if(PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY)
         hasBuy = true;
      else
         hasSell = true;
     }
   return count;
  }

void OnTradeTransaction(const MqlTradeTransaction &transaction,
                        const MqlTradeRequest &request,
                        const MqlTradeResult &result)
  {
   if(transaction.symbol==_Symbol && g_netting &&
      (transaction.type==TRADE_TRANSACTION_DEAL_ADD ||
       transaction.type==TRADE_TRANSACTION_DEAL_UPDATE ||
       transaction.type==TRADE_TRANSACTION_DEAL_DELETE))
      g_checkedNetPosition=0;
  }

void ReportTradeRequest(const string action, const bool submitted)
  {
   uint code = g_trade.ResultRetcode();
   if(code == TRADE_RETCODE_PLACED || code == TRADE_RETCODE_DONE_PARTIAL)
      g_unsettledTradeOrder = g_trade.ResultOrder();
   g_lastTrade = action + " - " + g_trade.ResultRetcodeDescription();
   if(!submitted || (code != TRADE_RETCODE_DONE && code != TRADE_RETCODE_DONE_PARTIAL &&
                     code != TRADE_RETCODE_PLACED))
      PrintFormat("%s %s [%u] %s", EA_NAME, action, code, g_trade.ResultComment());
  }

bool ManageExits(const bool canTrade, const long tickMs, const EmaDirection direction)
  {
   bool exitPending = false;
   bool canSendClose = canTrade &&
                      (g_lastCloseAttemptMs == 0 || tickMs - g_lastCloseAttemptMs >= 1000);
   for(int i = PositionsTotal() - 1; i >= 0; --i)
     {
      ulong ticket = PositionGetTicket(i);
      if(!OwnPosition(ticket))
         continue;

      bool buy = PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY;
      bool signalExit = (buy ? g_exitBuys : g_exitSells);
      double positionTarget=g_profitTarget;
      if(!signalExit &&
         (!g_targetReady || PositionGetDouble(POSITION_PROFIT) + 1e-8 < positionTarget))
         continue;
      exitPending = true;
      if(!canSendClose || BlockingActiveOrder(false))
         continue;

      g_lastCloseAttemptMs = tickMs;
      bool submitted = g_trade.PositionClose(ticket, InpDeviationPoints);
      string reason = (signalExit ? "Signal exit" : "Profit target");
      if((buy && direction == EMA_SELL) || (!buy && direction == EMA_BUY))
         reason = "Reversal close";
      ReportTradeRequest(StringFormat("%s #%I64u", reason, ticket), submitted);
     }
   return exitPending;
  }

EmaDirection EmaDirectionAtShift(const ENUM_TIMEFRAMES timeframe,const int handle,const int shift)
  {
   if(handle==INVALID_HANDLE || shift<1 || BarsCalculated(handle)<shift+1)
      return EMA_UNAVAILABLE;
   double closePrice[1],average[1];
   if(CopyClose(_Symbol,timeframe,shift,1,closePrice)!=1 ||
      CopyBuffer(handle,0,shift,1,average)!=1 ||
      !MathIsValidNumber(closePrice[0]) || !MathIsValidNumber(average[0]) ||
      closePrice[0]==EMPTY_VALUE || average[0]==EMPTY_VALUE)
      return EMA_UNAVAILABLE;
   if(closePrice[0]>average[0]) return EMA_BUY;
   if(closePrice[0]<average[0]) return EMA_SELL;
   return EMA_NEUTRAL;
  }

EmaDirection EmaDirectionAtTime(const ENUM_TIMEFRAMES timeframe,const int handle,const datetime barTime)
  {
   if(barTime<=0)
      return EMA_UNAVAILABLE;
   int shift=iBarShift(_Symbol,timeframe,barTime,true);
   if(shift<1)
      return EMA_UNAVAILABLE;
   return EmaDirectionAtShift(timeframe,handle,shift);
  }

bool ReadDashboard(EmaDirection &direction,int &votes,int &ready)
  {
   direction=EMA_NEUTRAL;
   votes=0;
   ready=0;
   if(g_scanner==INVALID_HANDLE || BarsCalculated(g_scanner)<1)
      return false;
   double sideValue[1],voteValue[1],readyValue[1];
   if(CopyBuffer(g_scanner,SCANNER_DASHBOARD_DIRECTION_BUFFER,0,1,sideValue)!=1 ||
      CopyBuffer(g_scanner,SCANNER_DASHBOARD_VOTES_BUFFER,0,1,voteValue)!=1 ||
      CopyBuffer(g_scanner,SCANNER_DASHBOARD_READY_BUFFER,0,1,readyValue)!=1)
      return false;
   if(!MathIsValidNumber(sideValue[0]) || !MathIsValidNumber(voteValue[0]) ||
      !MathIsValidNumber(readyValue[0]))
      return false;
   int side=(int)MathRound(sideValue[0]);
   votes=(int)MathRound(voteValue[0]);
   ready=(int)MathRound(readyValue[0]);
   if(side>0) direction=EMA_BUY;
   else if(side<0) direction=EMA_SELL;
   return ready>=0 && ready<=11 && votes>=0 && votes<=11;
  }

bool ReadClosedArrow(EmaDirection &direction,datetime &barTime,bool &dataReady)
  {
   direction=EMA_NEUTRAL;
   dataReady=false;
   barTime=iTime(_Symbol,_Period,1);
   if(g_scanner==INVALID_HANDLE || barTime<=0 || BarsCalculated(g_scanner)<2)
      return false;
   double buyArrow[1],sellArrow[1];
   if(CopyBuffer(g_scanner,SCANNER_BUY_ARROW_BUFFER,1,1,buyArrow)!=1 ||
      CopyBuffer(g_scanner,SCANNER_SELL_ARROW_BUFFER,1,1,sellArrow)!=1)
      return false;
   dataReady=true;
   bool buy=(buyArrow[0]!=EMPTY_VALUE && MathIsValidNumber(buyArrow[0]));
   bool sell=(sellArrow[0]!=EMPTY_VALUE && MathIsValidNumber(sellArrow[0]));
   if(buy==sell)
      return false;
   direction=(buy ? EMA_BUY : EMA_SELL);
   return true;
  }

int DynamicPositionLimit(const int votes)
  {
   // 6 votes = 1 position; 7 = 2; 8 = 3; 9 = 4; 10-11 = 5.
   return (int)MathMax(1,MathMin(5,votes-5));
  }

long EntryCooldownRemainingV120(const long tickMs)
  {
   if(g_signalCycleBar<=0 || g_lastEntryAttemptSignalCycle!=g_signalCycleBar || g_lastEntryAttemptMs<=0)
      return 0;
   return (long)InpEntryIntervalSeconds*1000-(tickMs-g_lastEntryAttemptMs);
  }

int OnInit()
  {
   if(_Period!=PERIOD_M1 && _Period!=PERIOD_M2 && _Period!=PERIOD_M3 && _Period!=PERIOD_M5)
     {
      Print(EA_NAME+": supported chart timeframes are M1, M2, M3 and M5 only.");
      return INIT_FAILED;
     }

   if(!MathIsValidNumber(InpLots) || InpLots<0.0 ||
      !MathIsValidNumber(InpProfitTargetUSD) || InpProfitTargetUSD<=0.0 ||
      InpMinDashboardAgreement<6 || InpMinDashboardAgreement>11 ||
      InpEntryIntervalSeconds<1 || InpMaxOpenPositions<1 || InpMaxOpenPositions>5 ||
      InpMagicNumber==0 || InpScannerIndicatorName=="")
      return INIT_PARAMETERS_INCORRECT;

   g_netting=AccountInfoInteger(ACCOUNT_MARGIN_MODE)!=ACCOUNT_MARGIN_MODE_RETAIL_HEDGING;
   ConfigureAccountCurrency();

   string volumeStatus=ConfigureEntryVolume();
   if(volumeStatus!="")
      Print(EA_NAME+" "+volumeStatus);

   g_trade.SetExpertMagicNumber(InpMagicNumber);
   g_trade.SetDeviationInPoints(InpDeviationPoints);
   g_trade.SetAsyncMode(false);
   g_trade.SetMarginMode();
   if(!g_trade.SetTypeFillingBySymbol(_Symbol))
      g_trade.SetTypeFilling(ORDER_FILLING_RETURN);

   g_ema[0]=iMA(_Symbol,_Period,EMA_PERIOD,0,MODE_EMA,PRICE_CLOSE);
   if(g_ema[0]==INVALID_HANDLE)
     {
      PrintFormat("%s: failed to create %s EMA8 handle, error %d.",EA_NAME,EnumToString(_Period),GetLastError());
      return INIT_FAILED;
     }

   // Reuse the visible V120 scanner first to avoid running the 11-timeframe
   // calculation twice. If it is not attached, load a private data-only copy.
   if(InpUseChartScannerIfAttached)
      g_scanner=ChartIndicatorGet(0,0,"Conqueror Iceberg V51 Main Chart EA buffers");
   if(g_scanner==INVALID_HANDLE)
      g_scanner=iCustom(_Symbol,_Period,InpScannerIndicatorName,true);
   if(g_scanner==INVALID_HANDLE)
     {
      PrintFormat("%s: cannot load %s. Attach/compile the V120 scanner in MQL5\\Indicators. Error %d.",
                  EA_NAME,InpScannerIndicatorName,GetLastError());
      return INIT_FAILED;
     }

   LoadSignalState();
   // Ignore any arrow already printed before this EA was attached. A saved confirmed
   // signal remains active across an EA restart; a new arrow replaces it.
   g_arrowBaselineSet=false;
   if(InpShowDashboard)
      Comment(EA_NAME+"\nWaiting for Conqueror Iceberg dashboard and arrow data...");
   Print(EA_NAME+" initialized on "+_Symbol+" "+EnumToString(_Period)+". Scanner agreement minimum: "+
         IntegerToString(InpMinDashboardAgreement)+"/11.");
   return INIT_SUCCEEDED;
  }

void OnDeinit(const int reason)
  {
   for(int i=0;i<MAIN_TIMEFRAME_COUNT;i++)
      if(g_ema[i]!=INVALID_HANDLE)
         IndicatorRelease(g_ema[i]);
   if(g_scanner!=INVALID_HANDLE)
      IndicatorRelease(g_scanner);
   if(InpShowDashboard)
      Comment("");
  }

void OnTick()
  {
   MqlTick tick;
   if(!SymbolInfoTick(_Symbol,tick) || tick.bid<=0.0 || tick.ask<=0.0 || tick.time_msc<=0)
      return;

   string volumeBlock=ConfigureEntryVolume();
   UpdateProfitTarget(tick.time);

   EmaDirection dashboardDirection=EMA_NEUTRAL;
   int dashboardVotes=0, dashboardReady=0;
   bool dashboardReadyNow=ReadDashboard(dashboardDirection,dashboardVotes,dashboardReady);

   EmaDirection observedArrow=EMA_NEUTRAL;
   datetime observedArrowTime=0;
   bool arrowDataReady=false;
   bool arrowFound=ReadClosedArrow(observedArrow,observedArrowTime,arrowDataReady);
   if(arrowDataReady)
     {
      if(!g_arrowBaselineSet)
        {
         // Baseline the latest closed candle once buffers are genuinely readable;
         // do not mistake an old arrow on the chart for a fresh entry signal.
         g_lastObservedArrowTime=observedArrowTime;
         g_arrowBaselineSet=true;
        }
      else if(observedArrowTime!=g_lastObservedArrowTime)
        {
         g_lastObservedArrowTime=observedArrowTime;
         if(arrowFound)
           {
            g_signalBarTime=observedArrowTime;
            g_lastArrowDirection=observedArrow;
            g_alignmentDirection=observedArrow;
            g_signalCycleBar=iTime(_Symbol,_Period,0);
            SaveSignalState();

            // An opposite confirmed chart arrow is the EA's virtual stop-loss trigger.
            if(observedArrow==EMA_SELL)
               g_exitBuys=true;
            else if(observedArrow==EMA_BUY)
               g_exitSells=true;
           }
        }
     }

   bool hasBuy=false,hasSell=false;
   int positions=CountPositions(hasBuy,hasSell);
   if(!hasBuy) g_exitBuys=false;
   if(!hasSell) g_exitSells=false;
   bool canTrade=TradingEnabled();

   // Process arrow exits and individual profit targets before evaluating a new entry.
   bool exitPending=ManageExits(canTrade,tick.time_msc,g_lastArrowDirection);
   positions=CountPositions(hasBuy,hasSell);
   if(!hasBuy) g_exitBuys=false;
   if(!hasSell) g_exitSells=false;
   if(positions>0 && (g_exitBuys || g_exitSells || exitPending))
     {
      ShowStatus(dashboardDirection,dashboardVotes,dashboardReady,g_lastArrowDirection,
                 EMA_NEUTRAL,positions,InpMaxOpenPositions,
                 canTrade ? "Closing after opposite arrow / profit target" : "Enable Algo Trading to close positions");
      return;
     }

   if(!canTrade)
     {
      ShowStatus(dashboardDirection,dashboardVotes,dashboardReady,g_lastArrowDirection,
                 EMA_NEUTRAL,positions,InpMaxOpenPositions,"Algo Trading unavailable");
      return;
     }
   if(volumeBlock!="")
     {
      ShowStatus(dashboardDirection,dashboardVotes,dashboardReady,g_lastArrowDirection,
                 EMA_NEUTRAL,positions,InpMaxOpenPositions,volumeBlock);
      return;
     }
   if(!dashboardReadyNow)
     {
      ShowStatus(dashboardDirection,dashboardVotes,dashboardReady,g_lastArrowDirection,
                 EMA_NEUTRAL,positions,InpMaxOpenPositions,"Waiting for scanner dashboard data");
      return;
     }
   if(dashboardVotes<InpMinDashboardAgreement || dashboardReady<InpMinDashboardAgreement ||
      dashboardDirection==EMA_NEUTRAL)
     {
      ShowStatus(dashboardDirection,dashboardVotes,dashboardReady,g_lastArrowDirection,
                 EMA_NEUTRAL,positions,InpMaxOpenPositions,
                 StringFormat("Waiting for at least %d matching dashboard votes",InpMinDashboardAgreement));
      return;
     }
   if(g_signalBarTime<=0 || g_alignmentDirection==EMA_NEUTRAL)
     {
      ShowStatus(dashboardDirection,dashboardVotes,dashboardReady,g_lastArrowDirection,
                 EMA_NEUTRAL,positions,InpMaxOpenPositions,"Waiting for a new confirmed scanner arrow");
      return;
     }

   if(dashboardDirection!=g_alignmentDirection)
     {
      ShowStatus(dashboardDirection,dashboardVotes,dashboardReady,g_lastArrowDirection,
                 EMA_NEUTRAL,positions,InpMaxOpenPositions,
                 "Arrow direction does not match the dashboard trend; trade skipped");
      return;
     }

   // Keep the latest arrow active. EMA8 is checked on the latest closed chart-timeframe candle,
   // so a signal may wait several bars and enter immediately when EMA8 finally agrees.
   EmaDirection emaDirection=EmaDirectionAtShift(_Period,g_ema[0],1);
   if(emaDirection!=g_alignmentDirection)
     {
      ShowStatus(dashboardDirection,dashboardVotes,dashboardReady,g_lastArrowDirection,
                 emaDirection,positions,InpMaxOpenPositions,
                 "Waiting for EMA8 to confirm the active arrow");
      return;
     }

   if(InpUseSessionFilter)
     {
      string pause=SessionBlockReason(tick.time);
      if(pause!="")
        {
         ShowStatus(dashboardDirection,dashboardVotes,dashboardReady,g_lastArrowDirection,
                    emaDirection,positions,InpMaxOpenPositions,pause);
         return;
        }
     }

   if(!g_targetReady)
     {
      ShowStatus(dashboardDirection,dashboardVotes,dashboardReady,g_lastArrowDirection,
                 emaDirection,positions,InpMaxOpenPositions,
                 "Waiting for broker quotes to convert USD TP to "+g_fxCurrency);
      return;
     }
   if(BlockingActiveOrder())
     {
      ShowStatus(dashboardDirection,dashboardVotes,dashboardReady,g_lastArrowDirection,
                 emaDirection,positions,InpMaxOpenPositions,"Waiting for active order to settle");
      return;
     }

   const int confidenceLimit=MathMin(InpMaxOpenPositions,DynamicPositionLimit(dashboardVotes));
   const int positionLimit=confidenceLimit;
   positions=CountPositions(hasBuy,hasSell);
   bool buying=(g_alignmentDirection==EMA_BUY);
   if((buying && hasSell) || (!buying && hasBuy))
     {
      ShowStatus(dashboardDirection,dashboardVotes,dashboardReady,g_lastArrowDirection,
                 emaDirection,positions,positionLimit,
                 "Waiting for opposite positions to close after the new arrow");
      return;
     }
   int activeSlots=positions;
   if(g_netting && PositionSelect(_Symbol))
     {
      ulong netTicket=(ulong)PositionGetInteger(POSITION_TICKET);
      if(!OwnPosition(netTicket))
        {
         ShowStatus(dashboardDirection,dashboardVotes,dashboardReady,g_lastArrowDirection,
                    emaDirection,positions,positionLimit,
                    "Existing netting position is not solely owned by this EA");
         return;
        }
      activeSlots=CountNettingEntryOrders((ulong)PositionGetInteger(POSITION_IDENTIFIER));
     }
   if(activeSlots>=positionLimit)
     {
      ShowStatus(dashboardDirection,dashboardVotes,dashboardReady,g_lastArrowDirection,
                 emaDirection,activeSlots,positionLimit,
                 "Position cap for current dashboard confidence reached");
      return;
     }

   long remaining=EntryCooldownRemainingV120(tick.time_msc);
   if(remaining>0)
     {
      ShowStatus(dashboardDirection,dashboardVotes,dashboardReady,g_lastArrowDirection,
                 emaDirection,positions,positionLimit,
                 StringFormat("Next additional entry for this signal in %d s",(int)((remaining+999)/1000)));
      return;
     }

   MqlTick latest;
   if(!SymbolInfoTick(_Symbol,latest) || latest.time_msc<tick.time_msc ||
      latest.time/60!=tick.time/60)
      return;

   g_lastEntryAttemptSignalCycle=g_signalCycleBar;
   g_lastEntryAttemptMs=latest.time_msc;
   bool submitted=(buying ? g_trade.Buy(g_lots,_Symbol,0.0,0.0,0.0,EA_NAME)
                          : g_trade.Sell(g_lots,_Symbol,0.0,0.0,0.0,EA_NAME));
   ReportTradeRequest(buying ? "BUY" : "SELL",submitted);
   positions=CountPositions(hasBuy,hasSell);
   activeSlots=positions;
   if(g_netting && PositionSelect(_Symbol) && OwnPosition((ulong)PositionGetInteger(POSITION_TICKET)))
      activeSlots=CountNettingEntryOrders((ulong)PositionGetInteger(POSITION_IDENTIFIER));
   ShowStatus(dashboardDirection,dashboardVotes,dashboardReady,g_lastArrowDirection,
              emaDirection,activeSlots,positionLimit,
              StringFormat("%s request: dashboard %d/11 + chart arrow + EMA8 confirmed",
                           buying ? "BUY" : "SELL",dashboardVotes));
  }
