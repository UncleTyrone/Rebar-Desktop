# lib/PlaySession.ps1: Playtime tracker (2-minute sleep-gap clamp, playtime.json),
# Win32 SetThreadExecutionState anti-sleep while running, and Live Now-Playing session bar.
# Pure PowerShell 5.1, ASCII only.

function Get-PlaytimePath([string]$HomeDir = "") {
    if ($HomeDir -eq "") { $HomeDir = Get-RebarHomeDir }
    [IO.Path]::Combine($HomeDir, "playtime.json")
}

function Read-PlaytimeRecord([string]$Path = "") {
    if ($Path -eq "") { $Path = Get-PlaytimePath }
    if ([IO.File]::Exists($Path)) {
        try {
            $r = Read-JsonFile $Path
            return [ordered]@{
                TotalSeconds = [int64](Get-CatalogProp $r "TotalSeconds" 0)
                Sessions     = [int](Get-CatalogProp $r "Sessions" 0)
                LastPlayedUtc = [string](Get-CatalogProp $r "LastPlayedUtc" "")
            }
        } catch { }
    }
    [ordered]@{ TotalSeconds = [int64]0; Sessions = 0; LastPlayedUtc = "" }
}

function Add-PlaytimeDelta($Record, [double]$ElapsedSeconds, [int]$SleepClampSeconds = 120) {
    # Clamps any single tick delta to <= 120 seconds so PC sleep/hibernate never inflates playtime.
    if ($ElapsedSeconds -le 0) { return $Record }
    $clamped = [int64][Math]::Min([Math]::Round($ElapsedSeconds), $SleepClampSeconds)
    $Record.TotalSeconds = [int64]$Record.TotalSeconds + $clamped
    $Record.LastPlayedUtc = (Get-Date).ToUniversalTime().ToString("o")
    $Record
}

function Save-PlaytimeRecord($Record, [string]$Path = "") {
    if ($Path -eq "") { $Path = Get-PlaytimePath }
    $dir = [IO.Path]::GetDirectoryName($Path)
    if ($dir -and -not [IO.Directory]::Exists($dir)) { [void][IO.Directory]::CreateDirectory($dir) }
    Write-JsonFile $Record $Path
    $Path
}

function Format-PlaytimeDuration([int64]$Seconds) {
    if ($Seconds -lt 60) { return "${Seconds}s" }
    $hrs = [Math]::Floor($Seconds / 3600)
    $mins = [Math]::Floor(($Seconds % 3600) / 60)
    if ($hrs -gt 0) { return "${hrs}h ${mins}m" }
    "${mins}m"
}

function Set-RebarAntiSleep([bool]$Active) {
    try {
        if ($null -eq ([System.Management.Automation.PSTypeName]"Rebar.PowerNative").Type) {
            Add-Type -TypeDefinition @'
using System.Runtime.InteropServices;
namespace Rebar {
public static class PowerNative {
    [DllImport("kernel32.dll")]
    public static extern uint SetThreadExecutionState(uint esFlags);
}
}
'@ -ErrorAction Stop
        }
        # ES_CONTINUOUS = 0x80000000, ES_SYSTEM_REQUIRED = 0x00000001, ES_DISPLAY_REQUIRED = 0x00000002
        $flags = if ($Active) { [uint32]0x80000003 } else { [uint32]0x80000000 }
        [void][Rebar.PowerNative]::SetThreadExecutionState($flags)
        return $true
    } catch { return $false }
}

function Update-PlaytimeUi($App) {
    $e = $App.El
    if (-not $e.ContainsKey("PlaytimeBadge")) { return }
    $rec = Read-PlaytimeRecord
    $e.PlaytimeBadge.Text = "Playtime: $(Format-PlaytimeDuration $rec.TotalSeconds) ($($rec.Sessions) sessions)"
}
