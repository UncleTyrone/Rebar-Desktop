<#
.SYNOPSIS
  Step 1: choose the folder that holds game_scarlett_master.exe and write
  game-dir.txt into the Rebar root (env RBAT_ROOT).

  Exit codes: 0 saved, 1 the chosen folder has no game_scarlett_master.exe,
  2 cancelled, 3 the game-dir.txt could not be written.

  A folder picker opens. If it cannot (no desktop, no STA) or is cancelled, the
  path can be typed or pasted instead (an empty line cancels).
  Scripted use / tests: RBAT_TEST_PICK=<folder> (or -Path) skips the dialog;
  RBAT_NO_DIALOG=1 skips the dialog and asks for a typed path.
#>
param([string]$Path = $env:RBAT_TEST_PICK)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')

$rootDir = Get-FullDir $env:RBAT_ROOT
if (-not $rootDir) { Write-Host 'ERROR: RBAT_ROOT is not set.'; exit 3 }
$exeName = 'game_scarlett_master.exe'

function Find-GameFolder([string]$dir) {
    # The folder itself, or exactly one immediate subfolder that has the exe.
    if (-not $dir) { return $null }
    if (Test-Path -LiteralPath (Join-Path $dir $exeName) -PathType Leaf) { return $dir }
    $hits = @()
    try { $hits = @(Get-ChildItem -LiteralPath $dir -Directory -ErrorAction Stop | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName $exeName) -PathType Leaf }) } catch { }
    if ($hits.Count -eq 1) {
        Write-Host ('Note: ' + $exeName + ' is in the subfolder ' + $hits[0].Name + '; using that.')
        return $hits[0].FullName
    }
    return $null
}

$sel = $null
if ($Path) {
    $sel = Get-FullDir $Path
} else {
    $initial = ''
    try {
        $old = Read-GameDirFile (Join-Path $rootDir 'game-dir.txt')
        if ($old -and (Test-Path -LiteralPath $old -PathType Container)) { $initial = $old }
    } catch { }
    try {
        if ($env:RBAT_NO_DIALOG -eq '1') { throw 'dialog disabled by RBAT_NO_DIALOG' }
        Add-Type -AssemblyName System.Windows.Forms
        $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
        $dlg.Description = 'Select the game folder containing ' + $exeName
        $dlg.ShowNewFolderButton = $false
        if ($initial) { $dlg.SelectedPath = $initial }
        if ($dlg.ShowDialog() -eq 'OK') { $sel = Get-FullDir $dlg.SelectedPath } else { Write-Host 'The folder dialog was cancelled.' }
    } catch {
        Write-Host ('The folder dialog is not available here (' + $_.Exception.Message + ').')
    }
    if (-not $sel) {
        $typed = Read-Host 'Type or paste the full path of the game folder (empty line = cancel)'
        $typed = if ($typed) { ($typed -replace '^(\u00EF\u00BB\u00BF|\uFEFF)+', '').Trim() } else { '' }
        if ($typed.Trim('"').Trim() -ne '') { $sel = Get-FullDir $typed }
    }
}

if (-not $sel) { Write-Host 'Cancelled.'; exit 2 }

$found = Find-GameFolder $sel
if (-not $found) {
    Write-Host ('ERROR: ' + $exeName + ' not found in: ' + $sel)
    exit 1
}

try {
    if (-not (Test-Path -LiteralPath $rootDir -PathType Container)) { [void](New-Item -ItemType Directory -Force -Path $rootDir) }
    [IO.File]::WriteAllText((Join-Path $rootDir 'game-dir.txt'), $found + "`r`n", (New-Object System.Text.UTF8Encoding($false)))
} catch {
    Write-Host ('ERROR: cannot write game-dir.txt in ' + $rootDir + ': ' + $_.Exception.Message)
    exit 3
}
Write-Host ('OK! Saved game folder: ' + $found)
exit 0
