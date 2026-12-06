APEX DOMINION V120 — MT5 SOURCE PACKAGE

CONTENTS
  Experts/APEX_DOMINION_V120.mq5
  Indicators/Conqueror_Iceberg_V51_Dashboard_Scanner_V120.mq5
  .github/workflows/compile-mt5.yml

ENTRY RULES
  • Supported chart timeframes: M1, M2, M3 and M5 only.
  • The Dashboard Scanner must show MEDIUM or STRONG BUY/SELL (at least 6 of 11 votes).
  • A confirmed arrow must match the scanner direction. Opposite-direction arrows are ignored for entry.
  • EMA8 is the only technical confirmation used by the EA.
  • When EMA8 has not aligned at the arrow, the EA keeps that arrow active. It checks the latest
    closed candle and enters on the first tick when EMA8 finally agrees, provided the dashboard
    still agrees and no newer arrow has replaced the signal. No 2-candle or M2-specific wait.

EXIT AND TARGET
  • A BUY is closed on the next confirmed SELL arrow; a SELL is closed on the next confirmed BUY arrow.
  • This opposite-arrow exit is immediate on the next available market tick and does not wait for
    dashboard agreement or EMA8. It is a software-managed exit, not a broker-side stop-loss order.
  • Profit target is fixed at USD 3.50 per MT5 position (converted to account currency when needed).

CHART DISPLAY
  • Scanner chart output is limited to the Dashboard and BUY/SELL arrows over normal price candles.
  • Decorative indicator candle-colouring and BUY/SELL text labels are disabled by default.
  • The EA's duplicate text dashboard is disabled; the Conqueror scanner dashboard remains visible.

PRESERVED V110 DEFAULTS
  • Broker minimum lot when InpLots=0.
  • 15-second spacing between additional entries on the same signal.
  • Maximum 5 open EA positions, with the existing dashboard-vote position scaling.
  • Existing session filter, magic number, deviation and account-currency conversion behaviour.

INSTALL / COMPILE WITH GITHUB ACTIONS
  1. Extract the package into your GitHub repository root, preserving the folders.
  2. Commit and push the files to GitHub.
  3. Open Actions and run “Compile MT5 MQ5 files”.
  4. Open the completed workflow run and download the artifact named
     “APEX-DOMINION-V120-EX5-files”.
  5. Copy the scanner EX5 into MQL5/Indicators and the EA EX5 into MQL5/Experts.
  6. On MT5, open a chart on M1, M2, M3 or M5. Attach the V120 Dashboard Scanner first, then
     attach APEX DOMINION V120. Enable Algo Trading.

IMPORTANT
  • This package contains MQ5 source and the GitHub Actions workflow. It does not include EX5
    binaries because MetaEditor/MQL5 compilation is not available in this environment.
  • Compile successfully and test on a demo account before live use. Broker execution, spread,
    slippage, trading permissions and market conditions can affect fills and exits.
