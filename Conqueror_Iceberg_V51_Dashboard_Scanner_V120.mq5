// ABCDEFGHIJ Conqueror Iceberg Version 51
// Original Conqueror 25 signal engine and Version 50 display.

#property copyright "Zweli Dladla"
#property version   "51.20"
#property strict
#property description "Conqueror Iceberg V51 scanner for APEX DOMINION V120; clean chart with dashboard and arrows only."

#property indicator_chart_window
#property indicator_buffers 19
#property indicator_plots   3

#property indicator_label1 "Open;High;Low;Close"
#property indicator_type1  DRAW_COLOR_CANDLES
#property indicator_color1 clrLimeGreen,clrRed,clrSlateGray
#property indicator_label2 "BUY"
#property indicator_type2  DRAW_ARROW
#property indicator_color2 clrWhite
#property indicator_width2 2
#property indicator_label3 "SELL"
#property indicator_type3  DRAW_ARROW
#property indicator_color3 clrWhite
#property indicator_width3 2

input bool InpEADataOnly=false;                    // true: calculate signals/consensus without changing chart appearance

input group "Version 25 history"
input int    InpBaseCalculationBars=3000;
input int    InpM1CalculationBars=20000;
input int    InpVisibleHistoryMargin=300;
input int    InpMaximumDynamicBars=100000;        // 0 = no cap

input group "Version 25 signal engine (match in both indicators)"
input int    InpStartCorrectionBars=3;
input double InpStartInvalidationRange=0.15;
input int    InpMinimumStateLockBars=5;
input int    InpMatureTrendBars=12;
input int    InpReversalCandles=2;
input int    InpRangeLookback=10;
input int    InpStructureLookback=4;
input double InpOppositeBodyRange=0.10;
input double InpBreakoutBufferRange=0.02;
input double InpMatureBodyRange=0.60;
input double InpStrongBodyRange=1.20;

input group "Main chart"
input color InpBuyCandleColor=clrLimeGreen;
input color InpSellCandleColor=clrRed;
input int   InpArrowWidth=2;
input bool  InpShowSignalText=false;
input bool  InpForceCandlestickChart=true;
input bool  InpHideNativePriceCandles=false;
input bool  InpHideChartVolumes=true;
input bool  InpUseDarkChart=true;

input group "Trend scanner"
input bool InpShowDashboard=true;
input int  InpDashboardX=8;
input int  InpDashboardY=24;

input group "Confirmed reversal alerts"
input bool   InpEnableAlerts=true;
input bool   InpPopupAlert=true;
input bool   InpPushNotification=false;
input bool   InpEmailAlert=false;
input bool   InpSoundAlert=false;
input string InpSoundFile="alert.wav";
input bool   InpAlertOnAttach=false;

string ObjectPrefix="";
double OpenBuffer[];
double HighBuffer[];
double LowBuffer[];
double CloseBuffer[];
double CandleColorBuffer[];
double BuyArrowBuffer[];
double SellArrowBuffer[];
double BarTimeBuffer[];

double StateBuffer[];
double TrendAgeBuffer[];
double OppositeStreakBuffer[];
double SignalHighBuffer[];
double SignalLowBuffer[];
double CorrectionAvailableBuffer[];
double TransitionReasonBuffer[];
double ConfidenceBuffer[];
double DashboardDirectionBuffer[];  // buffer 16: +1 BUY, -1 SELL, 0 neutral/loading
double DashboardVotesBuffer[];     // buffer 17: winning dashboard vote count
double DashboardReadyBuffer[];     // buffer 18: number of ready timeframe readings

struct TrendMemory
  {
   int state;
   int trend_age;
   int opposite_streak;
   double signal_high;
   double signal_low;
   bool correction_available;
   int transition_reason;
   double confidence;
  };

int FurthestCalculatedBar=0;

int MaxInt(const int first,const int second)
  {
   return(first>second ? first : second);
  }

int MinInt(const int first,const int second)
  {
   return(first<second ? first : second);
  }

double ClampValue(const double value,
                  const double minimum,
                  const double maximum)
  {
   if(value<minimum)
      return(minimum);
   if(value>maximum)
      return(maximum);
   return(value);
  }

int CandleDirection(const int index,
                    const int rates_total,
                    const double &open[],
                    const double &close[])
  {
   if(close[index]>open[index])
      return(1);
   if(close[index]<open[index])
      return(-1);
   if(index+1<rates_total)
     {
      if(close[index]>close[index+1])
         return(1);
      if(close[index]<close[index+1])
         return(-1);
     }
   return(0);
  }

int InitialState(const int index,
                 const int rates_total,
                 const double &open[],
                 const double &close[])
  {
   int comparison_index=MinInt(index+3,rates_total-1);
   if(close[index]>close[comparison_index])
      return(1);
   if(close[index]<close[comparison_index])
      return(-1);
   int direction=CandleDirection(index,rates_total,open,close);
   return(direction!=0 ? direction : 1);
  }

double AveragePriorRange(const int index,
                         const int rates_total,
                         const double &high[],
                         const double &low[])
  {
   int first=index+1;
   int last=MinInt(index+InpRangeLookback,rates_total-1);
   double sum=0.0;
   int count=0;
   for(int bar=first; bar<=last; bar++)
     {
      double candle_range=high[bar]-low[bar];
      if(candle_range>0.0 && MathIsValidNumber(candle_range))
        {
         sum+=candle_range;
         count++;
        }
     }
   if(count>0)
      return(sum/(double)count);
   double fallback=high[index]-low[index];
   if(fallback<=0.0 || !MathIsValidNumber(fallback))
      fallback=(_Point>0.0 ? _Point : 0.00000001);
   return(fallback);
  }

double HighestPriorHigh(const int index,
                        const int rates_total,
                        const double &high[])
  {
   int first=index+1;
   int last=MinInt(index+InpStructureLookback,rates_total-1);
   double result=high[first];
   for(int bar=first+1; bar<=last; bar++)
      if(high[bar]>result)
         result=high[bar];
   return(result);
  }

double LowestPriorLow(const int index,
                      const int rates_total,
                      const double &low[])
  {
   int first=index+1;
   int last=MinInt(index+InpStructureLookback,rates_total-1);
   double result=low[first];
   for(int bar=first+1; bar<=last; bar++)
      if(low[bar]<result)
         result=low[bar];
   return(result);
  }

double StateConfidence(const int state,
                       const int candle_direction,
                       const int trend_age,
                       const double body_range,
                       const int opposite_streak,
                       const int transition_reason)
  {
   double age_quality=ClampValue((double)trend_age/
                                 (double)InpMatureTrendBars,0.0,1.0);
   double body_quality=ClampValue(body_range,0.0,1.5)/1.5;
   double support=0.0;
   if(candle_direction==state)
      support=7.0;
   else if(candle_direction==-state)
      support=-4.0*(double)opposite_streak;
   double confidence=64.0+20.0*age_quality+
                     8.0*body_quality+support;
   if(transition_reason>0)
      confidence+=5.0;
   return(ClampValue(confidence,51.0,96.0));
  }

void ResetMemory(TrendMemory &memory)
  {
   memory.state=0;
   memory.trend_age=0;
   memory.opposite_streak=0;
   memory.signal_high=EMPTY_VALUE;
   memory.signal_low=EMPTY_VALUE;
   memory.correction_available=true;
   memory.transition_reason=0;
   memory.confidence=0.0;
  }

void AdvanceClosedCandle(const int index,
                         const int rates_total,
                         const double &open[],
                         const double &high[],
                         const double &low[],
                         const double &close[],
                         TrendMemory &memory)
  {
   int direction=CandleDirection(index,rates_total,open,close);
   double average_range=AveragePriorRange(index,rates_total,high,low);
   double candle_body=MathAbs(close[index]-open[index]);
   double body_range=(average_range>0.0
                      ? candle_body/average_range : 0.0);
   memory.transition_reason=0;

   if(memory.state==0)
     {
      memory.state=InitialState(index,rates_total,open,close);
      memory.trend_age=1;
      memory.opposite_streak=0;
      memory.signal_high=high[index];
      memory.signal_low=low[index];
      memory.correction_available=true;
     }
   else
     {
      if(memory.trend_age<1000000)
         memory.trend_age++;

      if(!MathIsValidNumber(memory.signal_high) ||
         memory.signal_high==EMPTY_VALUE)
         memory.signal_high=high[index+1];
      if(!MathIsValidNumber(memory.signal_low) ||
         memory.signal_low==EMPTY_VALUE)
         memory.signal_low=low[index+1];

      bool close_moved_up=(close[index]>close[index+1]);
      bool close_moved_down=(close[index]<close[index+1]);
      bool bullish_opposite=(memory.state<0 && direction>0 &&
                             close_moved_up &&
                             body_range>=InpOppositeBodyRange);
      bool bearish_opposite=(memory.state>0 && direction<0 &&
                             close_moved_down &&
                             body_range>=InpOppositeBodyRange);
      if(bullish_opposite || bearish_opposite)
         memory.opposite_streak++;
      else
         memory.opposite_streak=0;

      bool start_window=(memory.correction_available &&
                         memory.trend_age>=2 &&
                         memory.trend_age<=InpStartCorrectionBars+1);
      double invalidation_distance=
                             InpStartInvalidationRange*average_range;
      bool buy_invalidated=(memory.state>0 &&
                            close[index]<
                            memory.signal_low-invalidation_distance);
      bool sell_invalidated=(memory.state<0 &&
                             close[index]>
                             memory.signal_high+invalidation_distance);
      bool early_failure=(start_window &&
                          (buy_invalidated || sell_invalidated));

      bool lock_released=(memory.trend_age>
                          InpMinimumStateLockBars);
      double breakout_buffer=InpBreakoutBufferRange*average_range;
      double prior_high=HighestPriorHigh(index,rates_total,high);
      double prior_low=LowestPriorLow(index,rates_total,low);
      bool bullish_breakout=(memory.state<0 && direction>0 &&
                             close_moved_up &&
                             close[index]>
                             prior_high+breakout_buffer);
      bool bearish_breakout=(memory.state>0 && direction<0 &&
                             close_moved_down &&
                             close[index]<
                             prior_low-breakout_buffer);
      bool opposite_breakout=(bullish_breakout || bearish_breakout);

      bool normal_reversal=(lock_released && opposite_breakout &&
                            memory.opposite_streak>=
                            InpReversalCandles);
      bool mature_reversal=(lock_released &&
                            memory.trend_age>=InpMatureTrendBars &&
                            opposite_breakout &&
                            memory.opposite_streak>=1 &&
                            body_range>=InpMatureBodyRange);
      bool strong_reversal=(lock_released && opposite_breakout &&
                            body_range>=InpStrongBodyRange);

      if(early_failure || normal_reversal || mature_reversal ||
         strong_reversal)
        {
         if(early_failure)
            memory.transition_reason=1;
         else if(mature_reversal)
            memory.transition_reason=2;
         else if(strong_reversal)
            memory.transition_reason=4;
         else
            memory.transition_reason=3;

         memory.state=-memory.state;
         memory.trend_age=1;
         memory.opposite_streak=0;
         memory.signal_high=high[index];
         memory.signal_low=low[index];
         memory.correction_available=(!early_failure);
        }
     }

   memory.confidence=StateConfidence(memory.state,direction,
                                     memory.trend_age,body_range,
                                     memory.opposite_streak,
                                     memory.transition_reason);
  }

int BaseHistoryBars(const ENUM_TIMEFRAMES timeframe)
  {
   return(timeframe==PERIOD_M1 ? InpM1CalculationBars : InpBaseCalculationBars);
  }

int LimitHistoryBars(long requested,const int maximum_oldest)
  {
   if(InpMaximumDynamicBars>0 && requested>InpMaximumDynamicBars)
      requested=InpMaximumDynamicBars;
   if(requested>maximum_oldest)
      requested=maximum_oldest;
   return(MaxInt(2,(int)requested));
  }

int RequiredOldestBar(const int maximum_oldest)
  {
   int base_bars=BaseHistoryBars(_Period);
   long first_visible=ChartGetInteger(0,CHART_FIRST_VISIBLE_BAR);
   long visible_bars=ChartGetInteger(0,CHART_VISIBLE_BARS);
   long requested=(long)base_bars;
   long visible_request=first_visible+visible_bars+
                        (long)InpVisibleHistoryMargin;
   if(visible_request>requested)
      requested=visible_request;
   return(LimitHistoryBars(requested,maximum_oldest));
  }

void LoadMemory(const int index,TrendMemory &memory)
  {
   ResetMemory(memory);
   if(index<0)
      return;
   if(StateBuffer[index]>0.5)
      memory.state=1;
   else if(StateBuffer[index]<-0.5)
      memory.state=-1;
   memory.trend_age=(int)MathRound(TrendAgeBuffer[index]);
   memory.opposite_streak=(int)MathRound(
                                  OppositeStreakBuffer[index]);
   memory.signal_high=SignalHighBuffer[index];
   memory.signal_low=SignalLowBuffer[index];
   memory.correction_available=(CorrectionAvailableBuffer[index]>0.5);
   memory.transition_reason=0;
   memory.confidence=ConfidenceBuffer[index];
  }

void StoreMemory(const int index,const TrendMemory &memory)
  {
   StateBuffer[index]=(double)memory.state;
   TrendAgeBuffer[index]=(double)memory.trend_age;
   OppositeStreakBuffer[index]=(double)memory.opposite_streak;
   SignalHighBuffer[index]=memory.signal_high;
   SignalLowBuffer[index]=memory.signal_low;
   CorrectionAvailableBuffer[index]=
                        (memory.correction_available ? 1.0 : 0.0);
   TransitionReasonBuffer[index]=(double)memory.transition_reason;
   ConfidenceBuffer[index]=memory.confidence;
  }

bool SignalInputsValid()
  {
   if(InpBaseCalculationBars<100 ||
      InpM1CalculationBars<1000 ||
      InpVisibleHistoryMargin<0 ||
      InpMaximumDynamicBars<0 ||
      (InpMaximumDynamicBars>0 && InpMaximumDynamicBars<1000) ||
      InpStartCorrectionBars<1 || InpStartCorrectionBars>5 ||
      InpStartInvalidationRange<0.01 ||
      InpStartInvalidationRange>2.0 ||
      InpMinimumStateLockBars<2 || InpMinimumStateLockBars>20 ||
      InpMatureTrendBars<6 || InpMatureTrendBars>40 ||
      InpMatureTrendBars<=InpMinimumStateLockBars ||
      InpReversalCandles<2 || InpReversalCandles>5 ||
      InpRangeLookback<3 || InpRangeLookback>100 ||
      InpStructureLookback<2 || InpStructureLookback>30 ||
      InpOppositeBodyRange<0.0 || InpOppositeBodyRange>2.0 ||
      InpBreakoutBufferRange<0.0 || InpBreakoutBufferRange>1.0 ||
      InpMatureBodyRange<0.10 || InpMatureBodyRange>3.0 ||
      InpStrongBodyRange<InpMatureBodyRange ||
      InpStrongBodyRange>5.0)
      return(false);
   return(true);
  }

datetime LastOpenBar=0;
ulong NextHistoryCheck=0;

int FindPreviousOpenBar(const datetime &time[],const int total)
  {
   int first=0;
   int last=total-1;
   while(first<=last)
     {
      int mid=first+(last-first)/2;
      if(time[mid]==LastOpenBar)
         return(mid);
      if(time[mid]>LastOpenBar)
         first=mid+1;
      else
         last=mid-1;
     }
   return(-1);
  }

// Preserve the Version 25 history window and seed. Use the bar timestamp to
// recognize new candles even when the total count stays at the chart limit.
int HistoryCalculationStart(const int total,const int previous,const datetime &time[],
                            const int maximum_oldest,bool &rebuild,bool &expanded)
  {
   rebuild=(previous<=0 || previous>total || LastOpenBar==0);
   int new_bars=0;
   if(!rebuild && time[0]!=LastOpenBar)
     {
      new_bars=FindPreviousOpenBar(time,total);
      rebuild=(new_bars<0);
     }

   int requested=0;
   ulong now=GetTickCount64();
   if(rebuild || new_bars>0 || now>=NextHistoryCheck)
     {
      requested=RequiredOldestBar(maximum_oldest);
      NextHistoryCheck=now+1000;
     }
   if(rebuild)
     {
      FurthestCalculatedBar=requested;
      return(requested);
     }

   FurthestCalculatedBar=MinInt(maximum_oldest,FurthestCalculatedBar+new_bars);
   expanded=(requested>FurthestCalculatedBar);
   if(expanded)
     {
      FurthestCalculatedBar=requested;
      return(requested);
     }
   if(new_bars==0)
      return(0);
   return(MinInt(new_bars+3,maximum_oldest));
  }

bool CandleDataValid(const double open,const double high,const double low,const double close)
  {
   return(MathIsValidNumber(open) && MathIsValidNumber(high) &&
          MathIsValidNumber(low) && MathIsValidNumber(close));
  }

void ResetHistoryBuffers()
  {
   ArrayInitialize(StateBuffer,0.0);
   ArrayInitialize(TrendAgeBuffer,0.0);
   ArrayInitialize(OppositeStreakBuffer,0.0);
   ArrayInitialize(SignalHighBuffer,EMPTY_VALUE);
   ArrayInitialize(SignalLowBuffer,EMPTY_VALUE);
   ArrayInitialize(CorrectionAvailableBuffer,1.0);
   ArrayInitialize(TransitionReasonBuffer,0.0);
   ArrayInitialize(ConfidenceBuffer,0.0);
  }

double StateColorIndex(const int state)
  {
   return(state==0 ? 2.0 : (state>0 ? 0.0 : 1.0));
  }

string TimeframeText(const ENUM_TIMEFRAMES timeframe)
  {
   return(StringSubstr(EnumToString(timeframe),7));
  }

//--- The scanner retains the same closed-candle trend memory as the chart.
#define SCAN_COUNT 11
#define SCAN_COLUMN_ROWS 6
#define SCAN_WIDTH 288
#define SCAN_COLUMN_WIDTH 138
#define SCAN_ROW 13
#define SCAN_ROWS_Y 91
#define SCAN_FOOTER_Y (SCAN_ROWS_Y+SCAN_COLUMN_ROWS*SCAN_ROW+4)
#define SCAN_HEIGHT (SCAN_FOOTER_Y+32)

const ENUM_TIMEFRAMES ScanFrames[SCAN_COUNT]=
  {PERIOD_MN1,PERIOD_W1,PERIOD_D1,PERIOD_H12,PERIOD_H4,PERIOD_H1,
   PERIOD_M30,PERIOD_M15,PERIOD_M5,PERIOD_M2,PERIOD_M1};
const color ScanGreen=C'71,230,114';
const color ScanRed=C'255,100,101';
const color ScanMuted=C'167,177,184';
const color ScanGold=C'253,211,103';
const color ScanBase=C'11,16,19';
const color ScanEdge=C'48,64,68';

enum ScannerStatus
  {
   SCAN_LOADING=0,
   SCAN_SHORT_HISTORY,
   SCAN_READY
  };

struct ScannerReading
  {
   datetime open_time;
   datetime first_time;
   ulong retry_at;
   int series_bars;
   ScannerStatus status;
   int direction;
   int strength;
   TrendMemory memory;
  };

ScannerReading FrameReading[SCAN_COUNT];
MqlRates FrameRates[];
double FrameOpen[],FrameHigh[],FrameLow[],FrameClose[];
int ChartScanRow=-1;

string ScanName(const string suffix)
  {
   return(ObjectPrefix+"scanner_"+suffix);
  }

string SideText(const int side)
  {
   if(side>0)
      return("BUY");
   if(side<0)
      return("SELL");
   return("LOADING");
  }

color SideColor(const int side)
  {
   if(side>0)
      return(ScanGreen);
   if(side<0)
      return(ScanRed);
   return(ScanMuted);
  }

void ScannerBox(const string suffix,const int x,const int y,const int width,
                const int height,const color background,const color border)
  {
   string name=ScanName(suffix);
   ObjectCreate(0,name,OBJ_RECTANGLE_LABEL,0,0,0);
   ObjectSetInteger(0,name,OBJPROP_CORNER,CORNER_LEFT_UPPER);
   ObjectSetInteger(0,name,OBJPROP_XDISTANCE,InpDashboardX+x);
   ObjectSetInteger(0,name,OBJPROP_YDISTANCE,InpDashboardY+y);
   ObjectSetInteger(0,name,OBJPROP_XSIZE,width);
   ObjectSetInteger(0,name,OBJPROP_YSIZE,height);
   ObjectSetInteger(0,name,OBJPROP_BGCOLOR,background);
   ObjectSetInteger(0,name,OBJPROP_COLOR,border);
   ObjectSetInteger(0,name,OBJPROP_BORDER_TYPE,BORDER_FLAT);
   ObjectSetInteger(0,name,OBJPROP_BACK,false);
   ObjectSetInteger(0,name,OBJPROP_SELECTABLE,false);
   ObjectSetInteger(0,name,OBJPROP_HIDDEN,true);
  }

void ScannerLabel(const string suffix,const int x,const int y,const string value,
                  const color foreground,const int size,const bool bold=false)
  {
   string name=ScanName(suffix);
   ObjectCreate(0,name,OBJ_LABEL,0,0,0);
   ObjectSetInteger(0,name,OBJPROP_CORNER,CORNER_LEFT_UPPER);
   ObjectSetInteger(0,name,OBJPROP_ANCHOR,ANCHOR_LEFT_UPPER);
   ObjectSetInteger(0,name,OBJPROP_XDISTANCE,InpDashboardX+x);
   ObjectSetInteger(0,name,OBJPROP_YDISTANCE,InpDashboardY+y);
   ObjectSetInteger(0,name,OBJPROP_FONTSIZE,size);
   ObjectSetInteger(0,name,OBJPROP_COLOR,foreground);
   ObjectSetInteger(0,name,OBJPROP_BACK,false);
   ObjectSetInteger(0,name,OBJPROP_SELECTABLE,false);
   ObjectSetInteger(0,name,OBJPROP_HIDDEN,true);
   ObjectSetString(0,name,OBJPROP_FONT,(bold ? "Arial Bold" : "Arial"));
   ObjectSetString(0,name,OBJPROP_TEXT,value);
  }

void SetScannerLabel(const string suffix,const string value,const color foreground)
  {
   string name=ScanName(suffix);
   ObjectSetString(0,name,OBJPROP_TEXT,value);
   ObjectSetInteger(0,name,OBJPROP_COLOR,foreground);
  }

void CreateScanner()
  {
   ArraySetAsSeries(FrameRates,true);
   ZeroMemory(FrameReading);
   ChartScanRow=-1;

   ScannerBox("panel",0,0,SCAN_WIDTH,SCAN_HEIGHT,ScanBase,ScanGreen);
   ScannerBox("symbol_bg",6,33,SCAN_WIDTH-12,17,C'103,30,35',C'103,30,35');
   ScannerBox("headline_bg",6,52,SCAN_WIDTH-12,18,C'17,36,26',ScanEdge);
   ScannerLabel("brand",12,3,"ABCDEFGHIJ CONQUEROR ICEBERG",ScanGold,9,true);
   ScannerLabel("title",12,18,"VERSION 51   /   TREND SCANNER",clrWhite,8,true);
   ScannerLabel("symbol",12,34,StringSubstr(_Symbol,0,24)+"   "+TimeframeText(_Period),clrWhite,9,true);
   ScannerLabel("headline",12,53,"LOADING HISTORY",ScanMuted,9,true);
   ScannerLabel("votes",12,70,"BUY 0   SELL 0   READY 0/11",ScanMuted,8);

   for(int col=0; col<2; col++)
     {
      string key=IntegerToString(col);
      int x=12+col*SCAN_COLUMN_WIDTH;
      ScannerLabel("tf_header_"+key,x,81,"TF",ScanMuted,7,true);
      ScannerLabel("side_header_"+key,x+33,81,"TREND",ScanMuted,7,true);
      ScannerLabel("power_header_"+key,x+82,81,"STRENGTH",ScanMuted,7,true);
     }

   for(int i=0; i<SCAN_COUNT; i++)
     {
      string row=IntegerToString(i);
      int x=12+(i/SCAN_COLUMN_ROWS)*SCAN_COLUMN_WIDTH;
      int y=SCAN_ROWS_Y+(i%SCAN_COLUMN_ROWS)*SCAN_ROW;
      color fill=(i%2==0 ? C'16,23,27' : ScanBase);
      if(ScanFrames[i]==_Period)
        {
         fill=C'22,48,36';
         ChartScanRow=i;
        }
      ScannerBox("row_"+row,x-5,y,SCAN_COLUMN_WIDTH-1,SCAN_ROW,fill,fill);
      ScannerLabel("tf_"+row,x,y,TimeframeText(ScanFrames[i]),clrWhite,8,true);
      ScannerLabel("side_"+row,x+33,y,"LOADING",ScanMuted,8,true);
      ScannerLabel("power_"+row,x+82,y,"-",ScanMuted,8);
     }

   ScannerLabel("contact",12,SCAN_FOOTER_Y,"Zweli Dladla   +27618344101",clrWhite,9,true);
   ScannerLabel("channels",12,SCAN_FOOTER_Y+15,"WhatsApp / Calls / Telegram",ScanMuted,8);
  }

bool PublishScannerReading(const int row,ScannerReading &reading,
                           const ScannerStatus status,const int side,const int strength)
  {
   if(status==reading.status && side==reading.direction && strength==reading.strength)
      return(false);

   reading.status=status;
   reading.direction=side;
   reading.strength=strength;
   if(!InpEADataOnly && InpShowDashboard)
     {
      string key=IntegerToString(row);
      string text=(status==SCAN_SHORT_HISTORY ? "N/A" : SideText(side));
      string power=(status==SCAN_READY ? IntegerToString(strength)+"%" : "-");
      SetScannerLabel("side_"+key,text,SideColor(side));
      SetScannerLabel("power_"+key,power,(status==SCAN_READY ? clrWhite : ScanMuted));
     }
   return(true);
  }

void CopyFramePrices(const int count)
  {
   ArrayResize(FrameOpen,count);
   ArrayResize(FrameHigh,count);
   ArrayResize(FrameLow,count);
   ArrayResize(FrameClose,count);
   for(int i=1; i<count; i++)
     {
      FrameOpen[i]=FrameRates[i].open;
      FrameHigh[i]=FrameRates[i].high;
      FrameLow[i]=FrameRates[i].low;
      FrameClose[i]=FrameRates[i].close;
     }
  }

bool RefreshTimeframe(const int row,ScannerReading &reading)
  {
   ulong now=GetTickCount64();
   if(now<reading.retry_at)
      return(false);

   ENUM_TIMEFRAMES timeframe=ScanFrames[row];
   int lookback=MaxInt(InpRangeLookback,InpStructureLookback);
   int minimum_bars=lookback+6;
   bool synchronized=(bool)SeriesInfoInteger(_Symbol,timeframe,SERIES_SYNCHRONIZED);
   datetime newest=(datetime)SeriesInfoInteger(_Symbol,timeframe,SERIES_LASTBAR_DATE);
   int available=(int)SeriesInfoInteger(_Symbol,timeframe,SERIES_BARS_COUNT);
   if(!synchronized || newest<=0 || available<minimum_bars)
     {
      // CopyRates starts the asynchronous history request from an indicator.
      CopyRates(_Symbol,timeframe,0,minimum_bars,FrameRates);
      reading.first_time=0;
      reading.retry_at=now+1000;
      if(reading.status==SCAN_READY)
         return(false);
      ScannerStatus status=(synchronized && available>0 && available<minimum_bars
                            ? SCAN_SHORT_HISTORY : SCAN_LOADING);
      return(PublishScannerReading(row,reading,status,0,0));
     }

   datetime first=(datetime)SeriesInfoInteger(_Symbol,timeframe,SERIES_FIRSTDATE);
   if(reading.status==SCAN_READY && newest==reading.open_time &&
      first==reading.first_time && available==reading.series_bars)
      return(false);

   int oldest=LimitHistoryBars(BaseHistoryBars(timeframe),available-lookback-2);
   int new_bars=-1;
   if(reading.status==SCAN_READY && reading.first_time>0 &&
      first>=reading.first_time && newest>reading.open_time)
      new_bars=iBarShift(_Symbol,timeframe,reading.open_time,true);

   bool resume=(new_bars>0 && new_bars<=oldest &&
                available-reading.series_bars<=new_bars);
   int start=(resume ? new_bars : oldest);
   int requested=start+lookback+2;
   if(CopyRates(_Symbol,timeframe,0,requested,FrameRates)!=requested ||
      FrameRates[0].time!=newest ||
      (resume && FrameRates[new_bars].time!=reading.open_time))
     {
      reading.retry_at=now+1000;
      return(false);
     }

   CopyFramePrices(requested);
   TrendMemory memory;
   if(resume)
      memory=reading.memory;
   else
      ResetMemory(memory);

   for(int bar=start; bar>=1; bar--)
     {
      if(CandleDataValid(FrameOpen[bar],FrameHigh[bar],FrameLow[bar],FrameClose[bar]))
         AdvanceClosedCandle(bar,requested,FrameOpen,FrameHigh,FrameLow,FrameClose,memory);
     }
   if(memory.state==0)
     {
      reading.retry_at=now+1000;
      return(false);
     }

   reading.open_time=newest;
   reading.first_time=first;
   reading.series_bars=available;
   reading.retry_at=0;
   reading.memory=memory;
   return(PublishScannerReading(row,reading,SCAN_READY,memory.state,
                                (int)MathRound(memory.confidence)));
  }

string AgreementLabel(const int count)
  {
   if(count>=8)
      return("STRONG ");
   if(count>=6)
      return("MEDIUM ");
   return("");
  }

bool UpdateScanner(bool changed=false)
  {
   int buys=0;
   int sells=0;
   int ready=0;
   int highest_direction=0;
   for(int i=0; i<SCAN_COUNT; i++)
     {
      if(i!=ChartScanRow && RefreshTimeframe(i,FrameReading[i]))
         changed=true;
      if(FrameReading[i].status!=SCAN_READY)
         continue;

      ready++;
      int direction=FrameReading[i].direction;
      if(highest_direction==0)
         highest_direction=direction;
      if(direction>0)
         buys++;
      else if(direction<0)
         sells++;
     }

   // A tied vote follows the highest timeframe with a confirmed signal.
   int side=(buys==sells ? highest_direction : (buys>sells ? 1 : -1));
   int votes=MaxInt(buys,sells);

   // Publish live dashboard values for iCustom/CopyBuffer consumers.
   DashboardDirectionBuffer[0]=(double)side;
   DashboardVotesBuffer[0]=(double)votes;
   DashboardReadyBuffer[0]=(double)ready;

   if(!changed)
      return(false);

   if(!InpEADataOnly && InpShowDashboard)
     {
      string headline="LOADING HISTORY";
      if(side!=0)
         headline=StringFormat("OVERALL  %s%s   %d/%d",AgreementLabel(votes),
                               SideText(side),votes,SCAN_COUNT);
      SetScannerLabel("headline",headline,SideColor(side));
      SetScannerLabel("votes",StringFormat("BUY %d   SELL %d   READY %d/%d",
                      buys,sells,ready,SCAN_COUNT),ScanMuted);
     }
   return(true);
  }

const ENUM_CHART_PROPERTY_INTEGER AppearanceKeys[]=
  {CHART_MODE,CHART_FOREGROUND,CHART_SHOW_VOLUMES,CHART_SHOW_GRID,
   CHART_COLOR_BACKGROUND,CHART_COLOR_FOREGROUND,CHART_COLOR_CHART_UP,
   CHART_COLOR_CHART_DOWN,CHART_COLOR_CANDLE_BULL,CHART_COLOR_CANDLE_BEAR,
   CHART_COLOR_CHART_LINE};

long OriginalAppearance[];
bool AppearanceSaved=false;
bool NativeCandlesHidden=false;
bool TimerActive=false;
ulong LastFallbackRefresh=0;
datetime LastObservedClosed=0;

datetime DisplayedLabels[];
datetime LabelFirstTime=0;
datetime LabelLastTime=0;
double LabelPriceGap=0.0;

void SaveAndApplyChartAppearance()
  {
   int count=ArraySize(AppearanceKeys);
   ArrayResize(OriginalAppearance,count);
   for(int i=0; i<count; i++)
      OriginalAppearance[i]=ChartGetInteger(0,AppearanceKeys[i]);
   AppearanceSaved=true;

   if(InpForceCandlestickChart)
      ChartSetInteger(0,CHART_MODE,CHART_CANDLES);
   ChartSetInteger(0,CHART_FOREGROUND,false);
   if(InpHideChartVolumes)
      ChartSetInteger(0,CHART_SHOW_VOLUMES,CHART_VOLUME_HIDE);
   if(InpUseDarkChart)
     {
      ChartSetInteger(0,CHART_SHOW_GRID,false);
      ChartSetInteger(0,CHART_COLOR_BACKGROUND,clrBlack);
      ChartSetInteger(0,CHART_COLOR_FOREGROUND,clrSilver);
     }
  }

void HideNativeCandles()
  {
   if(!InpHideNativePriceCandles || NativeCandlesHidden)
      return;
   long background=ChartGetInteger(0,CHART_COLOR_BACKGROUND);
   ChartSetInteger(0,CHART_COLOR_CHART_UP,background);
   ChartSetInteger(0,CHART_COLOR_CHART_DOWN,background);
   ChartSetInteger(0,CHART_COLOR_CANDLE_BULL,background);
   ChartSetInteger(0,CHART_COLOR_CANDLE_BEAR,background);
   ChartSetInteger(0,CHART_COLOR_CHART_LINE,background);
   NativeCandlesHidden=true;
  }

bool BindSeriesBuffer(const int index,double &buffer[],const ENUM_INDEXBUFFER_TYPE type)
  {
   return(SetIndexBuffer(index,buffer,type) && ArraySetAsSeries(buffer,true));
  }

int OnInit()
  {
   // The hidden iCustom instance also uses series indexing for CopyRates.
   ArraySetAsSeries(FrameRates,true);
   ZeroMemory(FrameReading);
   ChartScanRow=-1;

   if(!SignalInputsValid() || InpArrowWidth<1 || InpArrowWidth>5 ||
      InpDashboardX<0 || InpDashboardY<0)
     {
      Print("Conqueror Iceberg Version 51 Main Chart: invalid input settings.");
      return(INIT_PARAMETERS_INCORRECT);
     }

   if(!BindSeriesBuffer(0,OpenBuffer,INDICATOR_DATA) ||
      !BindSeriesBuffer(1,HighBuffer,INDICATOR_DATA) ||
      !BindSeriesBuffer(2,LowBuffer,INDICATOR_DATA) ||
      !BindSeriesBuffer(3,CloseBuffer,INDICATOR_DATA) ||
      !BindSeriesBuffer(4,CandleColorBuffer,INDICATOR_COLOR_INDEX) ||
      !BindSeriesBuffer(5,BuyArrowBuffer,INDICATOR_DATA) ||
      !BindSeriesBuffer(6,SellArrowBuffer,INDICATOR_DATA) ||
      !BindSeriesBuffer(7,BarTimeBuffer,INDICATOR_CALCULATIONS) ||
      !BindSeriesBuffer(8,StateBuffer,INDICATOR_CALCULATIONS) ||
      !BindSeriesBuffer(9,TrendAgeBuffer,INDICATOR_CALCULATIONS) ||
      !BindSeriesBuffer(10,OppositeStreakBuffer,INDICATOR_CALCULATIONS) ||
      !BindSeriesBuffer(11,SignalHighBuffer,INDICATOR_CALCULATIONS) ||
      !BindSeriesBuffer(12,SignalLowBuffer,INDICATOR_CALCULATIONS) ||
      !BindSeriesBuffer(13,CorrectionAvailableBuffer,INDICATOR_CALCULATIONS) ||
      !BindSeriesBuffer(14,TransitionReasonBuffer,INDICATOR_CALCULATIONS) ||
      !BindSeriesBuffer(15,ConfidenceBuffer,INDICATOR_CALCULATIONS) ||
      !BindSeriesBuffer(16,DashboardDirectionBuffer,INDICATOR_DATA) ||
      !BindSeriesBuffer(17,DashboardVotesBuffer,INDICATOR_DATA) ||
      !BindSeriesBuffer(18,DashboardReadyBuffer,INDICATOR_DATA))
      return(INIT_FAILED);

   DashboardDirectionBuffer[0]=0.0;
   DashboardVotesBuffer[0]=0.0;
   DashboardReadyBuffer[0]=0.0;

   for(int plot=0; plot<3; plot++)
      PlotIndexSetDouble(plot,PLOT_EMPTY_VALUE,EMPTY_VALUE);
   PlotIndexSetInteger(0,PLOT_COLOR_INDEXES,3);
   PlotIndexSetInteger(0,PLOT_LINE_COLOR,0,(int)InpBuyCandleColor);
   PlotIndexSetInteger(0,PLOT_LINE_COLOR,1,(int)InpSellCandleColor);
   PlotIndexSetInteger(1,PLOT_ARROW,233);
   PlotIndexSetInteger(2,PLOT_ARROW,234);
   PlotIndexSetInteger(1,PLOT_ARROW_SHIFT,6);
   PlotIndexSetInteger(2,PLOT_ARROW_SHIFT,-6);
   PlotIndexSetInteger(1,PLOT_LINE_WIDTH,InpArrowWidth);
   PlotIndexSetInteger(2,PLOT_LINE_WIDTH,InpArrowWidth);
   IndicatorSetString(INDICATOR_SHORTNAME,"Conqueror Iceberg V51 Main Chart EA buffers");
   IndicatorSetInteger(INDICATOR_DIGITS,_Digits);

   LastObservedClosed=0;
   ObjectPrefix="C51Iceberg_"+IntegerToString((long)GetTickCount64())+"_";
   if(!InpEADataOnly)
     {
      SaveAndApplyChartAppearance();
      if(InpShowDashboard)
         CreateScanner();
     }
   // The EA-only instance also needs a timer to refresh the ten non-chart rows.
   if(InpEADataOnly || InpShowDashboard || InpShowSignalText)
      TimerActive=EventSetTimer(1);
   if(!InpEADataOnly)
      ChartRedraw(0);
   return(INIT_SUCCEEDED);
  }

string MarkerName(const datetime when)
  {
   return(ObjectPrefix+"signal_"+IntegerToString((long)when));
  }

void ResetSignalLabels()
  {
   if(ArraySize(DisplayedLabels)>0)
      ObjectsDeleteAll(0,ObjectPrefix+"signal_",0,OBJ_TEXT);
   ArrayResize(DisplayedLabels,0);
   LabelFirstTime=0;
   LabelLastTime=0;
   LabelPriceGap=0.0;
  }

bool UpdateSignalLabels()
  {
   int size=ArraySize(BarTimeBuffer);
   if(!InpShowSignalText || LastOpenBar==0 || size<2 ||
      (datetime)BarTimeBuffer[0]!=LastOpenBar)
      return(false);

   int first_visible=(int)ChartGetInteger(0,CHART_FIRST_VISIBLE_BAR);
   int visible_bars=(int)ChartGetInteger(0,CHART_VISIBLE_BARS);
   int height=(int)ChartGetInteger(0,CHART_HEIGHT_IN_PIXELS,0);
   if(first_visible<0 || visible_bars<=0 || height<=0)
      return(false);
   int oldest=(int)MathMin(size-1,MinInt(first_visible+12,FurthestCalculatedBar));
   int newest=(int)MathMax(1,first_visible-visible_bars-12);
   if(newest>oldest)
      return(false);
   datetime first=(datetime)BarTimeBuffer[oldest];
   datetime last=(datetime)BarTimeBuffer[newest];
   if(first<=0 || last<=0)
      return(false);

   double upper=ChartGetDouble(0,CHART_PRICE_MAX,0);
   double lower=ChartGetDouble(0,CHART_PRICE_MIN,0);
   double gap=MathMax(5.0*_Point,(upper-lower)*17.0/(double)height);
   bool gap_changed=(LabelPriceGap<=0.0 || MathAbs(gap-LabelPriceGap)>0.08*LabelPriceGap);
   if(!gap_changed && first==LabelFirstTime && last==LabelLastTime)
      return(false);
   if(!gap_changed)
      gap=LabelPriceGap;

   int previous_count=ArraySize(DisplayedLabels);
   bool changed=false;
   for(int i=0; i<previous_count; i++)
     {
      datetime when=DisplayedLabels[i];
      if(when<first || when>last)
        {
         ObjectDelete(0,MarkerName(when));
         changed=true;
        }
     }

   ArrayResize(DisplayedLabels,oldest-newest+1);
   int count=0;
   for(int i=oldest; i>=newest; i--)
     {
      bool buy=(BuyArrowBuffer[i]!=EMPTY_VALUE);
      if(!buy && SellArrowBuffer[i]==EMPTY_VALUE)
         continue;
      datetime when=(datetime)BarTimeBuffer[i];
      DisplayedLabels[count++]=when;
      if(!gap_changed && when>=LabelFirstTime && when<=LabelLastTime)
         continue;

      double price=(buy ? BuyArrowBuffer[i]-gap : SellArrowBuffer[i]+gap);
      string name=MarkerName(when);
      if(!ObjectCreate(0,name,OBJ_TEXT,0,when,price))
         continue;
      ObjectSetInteger(0,name,OBJPROP_ANCHOR,(buy ? ANCHOR_UPPER : ANCHOR_LOWER));
      ObjectSetInteger(0,name,OBJPROP_COLOR,clrWhite);
      ObjectSetInteger(0,name,OBJPROP_FONTSIZE,10);
      ObjectSetInteger(0,name,OBJPROP_BACK,true);
      ObjectSetInteger(0,name,OBJPROP_SELECTABLE,false);
      ObjectSetInteger(0,name,OBJPROP_HIDDEN,true);
      ObjectSetString(0,name,OBJPROP_FONT,"Arial Bold");
      ObjectSetString(0,name,OBJPROP_TEXT,(buy ? "BUY" : "SELL"));
      changed=true;
     }

   ArrayResize(DisplayedLabels,count);
   LabelFirstTime=first;
   LabelLastTime=last;
   LabelPriceGap=gap;
   return(changed);
  }

void RefreshDisplay(const bool scanner_changed=false)
  {
   bool changed=false;
   if(!InpEADataOnly)
      changed=UpdateSignalLabels();
   if(UpdateScanner(scanner_changed))
      changed=true;
   if(changed && !InpEADataOnly)
      ChartRedraw(0);
  }

void OnTimer()
  {
   RefreshDisplay();
  }

void OnChartEvent(const int id,const long &lparam,const double &dparam,const string &sparam)
  {
   if(!InpEADataOnly && id==CHARTEVENT_CHART_CHANGE)
     {
      NextHistoryCheck=0;
      if(UpdateSignalLabels())
         ChartRedraw(0);
     }
  }

void ProcessAlert(const datetime when,const double price,const bool signal,const int state)
  {
   if(when<=LastObservedClosed)
      return;
   bool initial=(LastObservedClosed==0);
   LastObservedClosed=when;
   if(!InpEnableAlerts || !signal || (initial && !InpAlertOnAttach))
      return;

   string side=SideText(state);
   string message=StringFormat("Conqueror Iceberg V51 | %s %s | %s confirmed at %s",
                               _Symbol,TimeframeText(_Period),side,DoubleToString(price,_Digits));
   if(InpPopupAlert)
      Alert(message);
   if(InpPushNotification)
      SendNotification(message);
   if(InpEmailAlert)
      SendMail("Conqueror Iceberg V51 "+side,message);
   if(InpSoundAlert && StringLen(InpSoundFile)>0)
      PlaySound(InpSoundFile);
  }

void ClearPlot(const int index)
  {
   OpenBuffer[index]=EMPTY_VALUE;
   HighBuffer[index]=EMPTY_VALUE;
   LowBuffer[index]=EMPTY_VALUE;
   CloseBuffer[index]=EMPTY_VALUE;
   CandleColorBuffer[index]=0.0;
   BuyArrowBuffer[index]=EMPTY_VALUE;
   SellArrowBuffer[index]=EMPTY_VALUE;
  }

void ResetPlotBuffers()
  {
   ArrayInitialize(OpenBuffer,EMPTY_VALUE);
   ArrayInitialize(HighBuffer,EMPTY_VALUE);
   ArrayInitialize(LowBuffer,EMPTY_VALUE);
   ArrayInitialize(CloseBuffer,EMPTY_VALUE);
   ArrayInitialize(CandleColorBuffer,0.0);
   ArrayInitialize(BuyArrowBuffer,EMPTY_VALUE);
   ArrayInitialize(SellArrowBuffer,EMPTY_VALUE);
  }

void PaintCandle(const int index,const double open,const double high,
                 const double low,const double close,const TrendMemory &memory)
  {
   // Leave the decorative candle plot empty; native terminal candles remain visible.
   OpenBuffer[index]=EMPTY_VALUE;
   HighBuffer[index]=EMPTY_VALUE;
   LowBuffer[index]=EMPTY_VALUE;
   CloseBuffer[index]=EMPTY_VALUE;
   CandleColorBuffer[index]=0.0;

   BuyArrowBuffer[index]=EMPTY_VALUE;
   SellArrowBuffer[index]=EMPTY_VALUE;
   if(memory.transition_reason==0)
      return;
   double gap=MathMax(5.0*_Point,(high-low)*0.18);
   if(memory.state>0)
      BuyArrowBuffer[index]=low-gap;
   else
      SellArrowBuffer[index]=high+gap;
  }

int OnCalculate(const int rates_total,const int prev_calculated,const datetime &time[],
                const double &open[],const double &high[],const double &low[],const double &close[],
                const long &tick_volume[],const long &volume[],const int &spread[])
  {
   int lookback=MaxInt(InpRangeLookback,InpStructureLookback);
   if(rates_total<lookback+6)
     {
      if(ChartScanRow>=0 && PublishScannerReading(ChartScanRow,FrameReading[ChartScanRow],
                                                 SCAN_SHORT_HISTORY,0,0))
         RefreshDisplay(true);
      return(0);
     }

   ArraySetAsSeries(time,true);
   ArraySetAsSeries(open,true);
   ArraySetAsSeries(high,true);
   ArraySetAsSeries(low,true);
   ArraySetAsSeries(close,true);

   bool rebuild=false;
   bool expanded=false;
   int maximum_oldest=rates_total-lookback-2;
   int oldest=HistoryCalculationStart(rates_total,prev_calculated,time,maximum_oldest,rebuild,expanded);
   if(rebuild)
     {
      ResetHistoryBuffers();
      ResetPlotBuffers();
     }
   if(rebuild || expanded)
      ResetSignalLabels();

   TrendMemory memory;
   if(oldest>0)
     {
      if(rebuild)
         ResetMemory(memory);
      else
         LoadMemory(oldest+1,memory);

      for(int bar=oldest; bar>=1; bar--)
        {
         if(!CandleDataValid(open[bar],high[bar],low[bar],close[bar]))
           {
            memory.transition_reason=0;
            ClearPlot(bar);
           }
         else
           {
            AdvanceClosedCandle(bar,rates_total,open,high,low,close,memory);
            PaintCandle(bar,open[bar],high[bar],low[bar],close[bar],memory);
           }
         BarTimeBuffer[bar]=(double)time[bar];
         StoreMemory(bar,memory);
        }
     }

   // The open candle inherits the original Version 25 confirmed trend.
   LoadMemory(1,memory);
   if(memory.state==0)
      memory.state=InitialState(1,rates_total,open,close);
   PaintCandle(0,open[0],high[0],low[0],close[0],memory);
   StoreMemory(0,memory);
   LastOpenBar=time[0];

   BarTimeBuffer[0]=(double)time[0];
   if(!InpEADataOnly)
      HideNativeCandles();
   if(oldest>0)
     {
      if(!InpEADataOnly)
         ProcessAlert(time[1],close[1],TransitionReasonBuffer[1]>0.0,memory.state);
      bool scanner_changed=false;
      if(ChartScanRow>=0 && StateBuffer[1]!=0.0)
         scanner_changed=PublishScannerReading(ChartScanRow,FrameReading[ChartScanRow],
                                               SCAN_READY,memory.state,
                                               (int)MathRound(memory.confidence));
      RefreshDisplay(scanner_changed);
     }
   else if(!TimerActive && (InpShowDashboard || InpShowSignalText))
     {
      ulong now=GetTickCount64();
      if(now>=LastFallbackRefresh)
        {
         RefreshDisplay();
         LastFallbackRefresh=now+1000;
        }
     }
   return(rates_total);
  }

void OnDeinit(const int reason)
  {
   if(TimerActive)
      EventKillTimer();
   if(ObjectPrefix!="")
      ObjectsDeleteAll(0,ObjectPrefix);
   if(AppearanceSaved)
     {
      for(int i=0; i<ArraySize(AppearanceKeys); i++)
         ChartSetInteger(0,AppearanceKeys[i],OriginalAppearance[i]);
      ChartRedraw(0);
     }
  }
