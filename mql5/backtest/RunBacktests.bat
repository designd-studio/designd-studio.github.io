@echo off
REM Double-click to compile ShelbyEA and run all backtests in MetaTrader 5.
REM Edit the symbol names below if your broker uses different ones (e.g. XAUUSDm, GOLD).
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0RunBacktests.ps1" -Symbols XAUUSD,EURUSD
pause
