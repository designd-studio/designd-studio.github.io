# =====================================================================
#  ShelbyEA - one-click compile + backtest for MetaTrader 5 (Windows)
#
#  What it does:
#   1. Finds your MT5 install and its data folder
#   2. Copies ShelbyTrendEA.mq5 into MQL5\Experts and compiles it
#   3. Runs the Strategy Tester for every strategy on its own, then all
#      together, on each symbol
#   4. Collects the reports and writes summary.csv next to this script
#
#  Before running: log in to your broker in MT5 once, then CLOSE MT5.
#  Usage: double-click RunBacktests.bat
#     or: powershell -ExecutionPolicy Bypass -File RunBacktests.ps1 -Symbols XAUUSD,EURUSD -RealTicks
# =====================================================================
param(
    [string[]]$Symbols     = @("XAUUSD", "EURUSD"),   # use your broker's names, e.g. XAUUSDm, GOLD
    [int]     $Months      = 12,                      # test period length, ending today
    [double]  $Deposit     = 1500,                    # 1500 = same % behaviour as $15 on a cent account
    [int]     $Leverage    = 1000,
    [switch]  $RealTicks,                             # slower, most accurate ("Every tick based on real ticks")
    [string]  $TerminalDir = "",                      # optional: folder that holds terminal64.exe
    [string]  $DataDir     = ""                       # optional: MT5 data folder (has MQL5 inside)
)

$ErrorActionPreference = "Stop"
$Symbols = @($Symbols | ForEach-Object { $_ -split "," } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$here = $PSScriptRoot

function Fail($msg) { Write-Host "`nERROR: $msg" -ForegroundColor Red; exit 1 }

# ---------------------------------------------------------------- find EA source
$src = @("$here\ShelbyTrendEA.mq5", "$here\..\ShelbyTrendEA.mq5") | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $src) { Fail "ShelbyTrendEA.mq5 not found. Put it in the same folder as this script." }
$src = (Resolve-Path $src).Path

# ---------------------------------------------------------------- find MT5
if (-not $DataDir -or -not $TerminalDir) {
    $candidates = @()
    $root = Join-Path $env:APPDATA "MetaQuotes\Terminal"
    if (Test-Path $root) {
        foreach ($d in Get-ChildItem $root -Directory) {
            $origin = Join-Path $d.FullName "origin.txt"
            if (-not (Test-Path $origin) -or -not (Test-Path (Join-Path $d.FullName "MQL5"))) { continue }
            $inst = (Get-Content $origin -Raw).Trim([char]0xFEFF, " ", "`r", "`n", [char]0)
            if (Test-Path (Join-Path $inst "terminal64.exe")) {
                $candidates += [pscustomobject]@{ Install = $inst; Data = $d.FullName }
            }
        }
    }
    if ($candidates.Count -eq 0) { Fail "No MT5 installation found. Re-run with -TerminalDir and -DataDir." }
    $pick = $candidates[0]
    if ($candidates.Count -gt 1) {
        Write-Host "Several MT5 terminals found:"
        for ($i = 0; $i -lt $candidates.Count; $i++) { Write-Host "  [$i] $($candidates[$i].Install)" }
        $n = Read-Host "Type the number of the one to use"
        $pick = $candidates[[int]$n]
    }
    if (-not $TerminalDir) { $TerminalDir = $pick.Install }
    if (-not $DataDir)     { $DataDir     = $pick.Data }
}
$terminal = Join-Path $TerminalDir "terminal64.exe"
$editor   = Join-Path $TerminalDir "metaeditor64.exe"
if (-not (Test-Path $terminal)) { Fail "terminal64.exe not found in $TerminalDir" }
if (-not (Test-Path $editor))   { Fail "metaeditor64.exe not found in $TerminalDir" }
Write-Host "MT5 install : $TerminalDir"
Write-Host "Data folder : $DataDir"

if (Get-Process terminal64 -ErrorAction SilentlyContinue) {
    Read-Host "MT5 is running. Close it completely, then press Enter"
    if (Get-Process terminal64 -ErrorAction SilentlyContinue) { Fail "MT5 is still running." }
}

# ---------------------------------------------------------------- compile
$experts = Join-Path $DataDir "MQL5\Experts"
Copy-Item $src (Join-Path $experts "ShelbyTrendEA.mq5") -Force
$log = Join-Path $here "compile.log"
if (Test-Path $log) { Remove-Item $log -Force }
Write-Host "`nCompiling..."
Start-Process -FilePath $editor -ArgumentList "/compile:`"$experts\ShelbyTrendEA.mq5`"", "/log:`"$log`"" -Wait
if (-not (Test-Path $log)) { Fail "Compiler produced no log." }
$logText = Get-Content $log -Raw -Encoding Unicode
if ($logText -notmatch "Result:\s*(\d+)\s*error") { $logText = Get-Content $log -Raw }
if ($logText -match "Result:\s*(\d+)\s*error") {
    if ([int]$Matches[1] -gt 0) {
        Write-Host $logText
        Fail "Compile failed with $($Matches[1]) error(s). Send compile.log to Claude."
    }
} else { Write-Host $logText; Fail "Could not read compile result. Send compile.log to Claude." }
Write-Host "Compiled OK." -ForegroundColor Green

# ---------------------------------------------------------------- scenarios
$scenarios = [ordered]@{
    "S1_Trend"      = @{ T = "true";  C = "false"; A = "false"; B = "false"; M = "false" }
    "S2_TwoCandles" = @{ T = "false"; C = "true";  A = "false"; B = "false"; M = "false" }
    "S3_Asia"       = @{ T = "false"; C = "false"; A = "true";  B = "false"; M = "false" }
    "S4_Bollinger"  = @{ T = "false"; C = "false"; A = "false"; B = "true";  M = "false" }
    "S5_MotherBar"  = @{ T = "false"; C = "false"; A = "false"; B = "false"; M = "true"  }
    "ALL"           = @{ T = "true";  C = "true";  A = "true";  B = "true";  M = "true"  }
}

$profiles = Join-Path $DataDir "MQL5\Profiles\Tester"
New-Item -ItemType Directory -Force -Path $profiles | Out-Null
$reportRel = "ShelbyReports"
$reportDir = Join-Path $DataDir $reportRel
New-Item -ItemType Directory -Force -Path $reportDir | Out-Null
$iniDir = Join-Path $here "ini"
New-Item -ItemType Directory -Force -Path $iniDir | Out-Null

$from  = (Get-Date).AddMonths(-$Months).ToString("yyyy.MM.dd")
$to    = (Get-Date).ToString("yyyy.MM.dd")
$model = if ($RealTicks) { 4 } else { 1 }   # 4 = real ticks, 1 = 1-minute OHLC

function Get-Stat($html, $label) {
    $pattern = [regex]::Escape($label) + '\s*</td>\s*<td[^>]*>\s*<b>\s*([^<]+?)\s*</b>'
    if ($html -match $pattern) { return $Matches[1] } else { return "" }
}

$results = @()
foreach ($sym in $Symbols) {
    foreach ($name in $scenarios.Keys) {
        $s   = $scenarios[$name]
        $tag = "${sym}_$name"
        $set = "Shelby_$name.set"

        @(
            "InpUseTrend=$($s.T)"
            "InpUseTwoCandles=$($s.C)"
            "InpUseAsia=$($s.A)"
            "InpUseBB=$($s.B)"
            "InpUseMotherBar=$($s.M)"
            "InpShowPanel=false"
            "InpUseNews=false"
        ) | Out-File -FilePath (Join-Path $profiles $set) -Encoding Unicode

        $ini = Join-Path $iniDir "$tag.ini"
        @(
            "[Tester]"
            "Expert=ShelbyTrendEA.ex5"
            "ExpertParameters=$set"
            "Symbol=$sym"
            "Period=M15"
            "Model=$model"
            "Optimization=0"
            "FromDate=$from"
            "ToDate=$to"
            "ForwardMode=0"
            "Deposit=$Deposit"
            "Leverage=1:$Leverage"
            "ExecutionMode=0"
            "Visual=0"
            "Report=$reportRel\$tag"
            "ReplaceReport=1"
            "ShutdownTerminal=1"
        ) | Out-File -FilePath $ini -Encoding ASCII

        Write-Host "`nTesting $tag  ($from -> $to, model $model)..."
        Start-Process -FilePath $terminal -ArgumentList "/config:`"$ini`"" -Wait

        $rep = Get-ChildItem $reportDir -Filter "$tag.htm*" -ErrorAction SilentlyContinue | Select-Object -First 1
        $row = [ordered]@{ Symbol = $sym; Scenario = $name; NetProfit = ""; ProfitFactor = ""; Trades = "";
                           WinRate = ""; MaxEquityDD = ""; Report = "" }
        if ($rep) {
            $html = Get-Content $rep.FullName -Raw -Encoding Unicode
            if ($html -notmatch "Total Net Profit") { $html = Get-Content $rep.FullName -Raw }
            $row.NetProfit    = Get-Stat $html "Total Net Profit:"
            $row.ProfitFactor = Get-Stat $html "Profit Factor:"
            $row.Trades       = Get-Stat $html "Total Trades:"
            $row.WinRate      = Get-Stat $html "Profit Trades (% of total):"
            $row.MaxEquityDD  = Get-Stat $html "Equity Drawdown Maximal:"
            $row.Report       = $rep.Name
            Copy-Item $rep.FullName (Join-Path $here $rep.Name) -Force
        } else {
            Write-Host "  No report produced (symbol name wrong, no history, or tester error)." -ForegroundColor Yellow
        }
        $results += [pscustomobject]$row
    }
}

$csv = Join-Path $here "summary.csv"
$results | Export-Csv -Path $csv -NoTypeInformation
Write-Host "`n================ RESULTS ================" -ForegroundColor Cyan
$results | Format-Table Symbol, Scenario, NetProfit, ProfitFactor, Trades, WinRate, MaxEquityDD -AutoSize
Write-Host "Saved: $csv"
Write-Host "Reports copied next to this script. Send summary.csv (and the .htm reports) to Claude."
