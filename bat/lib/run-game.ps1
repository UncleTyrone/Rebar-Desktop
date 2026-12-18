<#
.SYNOPSIS
  Starts the game the way the reference launchers do: rebar.exe run <game exe>
  <args from the reference file>, output shown and written to a timestamped log
  under <root>\logs. Passes the exit code through.
  Environment: RBAT_EXE, REBAR_GAME_EXE, RBAT_RUN_ARGS, RBAT_LOG_PREFIX,
  REBAR_ROOT (all set by Rebar.bat from the profile).
#>
$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'common.ps1')

$exe = $env:RBAT_EXE
$game = $env:REBAR_GAME_EXE
$root = $env:REBAR_ROOT
if (-not $exe -or -not $game -or -not $root) { Write-Host 'ERROR: run-game.ps1 is missing RBAT_EXE / REBAR_GAME_EXE / REBAR_ROOT.'; exit 1 }
$tokens = Split-ArgString ($env:RBAT_RUN_ARGS -replace '\{Q\}', '"')
$prefix = $env:RBAT_LOG_PREFIX
if (-not $prefix) { $prefix = 'rebar' }
$logDir = Join-Path $root 'logs'
if (-not (Test-Path -LiteralPath $logDir)) { [void](New-Item -ItemType Directory -Force -Path $logDir) }
$log = Join-Path $logDir ($prefix + '-' + (Get-Date).ToString('yyyyMMdd-HHmmss') + '.log')
Write-Host ('Log: ' + $log)

$w = $null
try { $w = New-Object System.IO.StreamWriter($log, $false, (New-Object System.Text.UTF8Encoding($false))); $w.AutoFlush = $true } catch { Write-Host ('WARNING: cannot write the log: ' + $_.Exception.Message) }
try {
    & $exe run $game @tokens 2>&1 | ForEach-Object {
        $line = [string]$_
        if ($w) { $w.WriteLine($line) }
        $line
    }
    $rc = $LASTEXITCODE
} finally {
    if ($w) { $w.Dispose() }
}
if ($null -eq $rc) { $rc = 1 }
exit $rc
