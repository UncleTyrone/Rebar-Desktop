<#
.SYNOPSIS
  Glue between Runtimes.bat and scripts\get\get-runtimes.ps1.

  -Mode status -Out <cmd>   runs  get-runtimes.ps1 -Status -ExeDir <dir>, prints
                            the table and writes RT_<id>=<state> lines to <cmd>.
                            Exit 0 ok, 1 the script failed or printed nothing usable.
  -Mode fetch -Ids a,b [-Force]   runs  get-runtimes.ps1 -Fetch a,b -ExeDir <dir> [-Force]
                            and explains the exit code. Exit = the script's exit code.

  Environment: RBAT_RUNTIMES_PS1 (the script), RBAT_EXEDIR (folder of rebar.exe).

  The script's interface (fixed):
    -Status          prints  id<TAB>state<TAB>where<TAB>detail  for d3d12, dlss,
                     streamline, fsr, mfg, shaders; state OK|MISSING|PARTIAL|INVALID|NOTNEEDED
    -Fetch <ids>     d3d12|dlss|fsr|mfg|all[,..]; fetches only what is not OK
    exit codes       0 ok, 1 bad arguments, 3 network, 4 verification,
                     5 target not writable, 6 disk space
#>
param(
    [Parameter(Mandatory = $true)][ValidateSet('status', 'fetch')][string]$Mode,
    [string]$Out,
    [string]$Ids,
    [switch]$Force
)
$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'common.ps1')

$script = $env:RBAT_RUNTIMES_PS1
$exeDir = $env:RBAT_EXEDIR
if (-not $script -or -not (Test-Path -LiteralPath $script)) { Write-Host 'ERROR: scripts\get\get-runtimes.ps1 was not found.'; exit 1 }
if (-not $exeDir) { Write-Host 'ERROR: the folder of rebar.exe is not known.'; exit 1 }

function Explain([int]$code) {
    switch ($code) {
        0 { 'Done.' }
        1 { 'The fetch script rejected its arguments (a bug in this launcher or an older script). Nothing was changed.' }
        3 { 'Could not download: the network is offline, blocked, or the vendor site did not answer. Check the connection (or a proxy / firewall) and try again.' }
        4 { 'The download did not pass verification (hash or signature mismatch). Nothing was installed. Try again later; if it repeats, report it.' }
        5 { 'The target folder is not writable. Install Rebar in a folder you can write to, or run the fetch from an administrator window.' }
        6 { 'Not enough free disk space for the download. Free some space and try again.' }
        default { 'The fetch script ended with an unexpected exit code ' + $code + '.' }
    }
}

if ($Mode -eq 'status') {
    $lines = @()
    $global:LASTEXITCODE = 0
    try { $lines = @(& $script -Status -ExeDir $exeDir 2>&1 | ForEach-Object { [string]$_ }) } catch { Write-Host ('ERROR: ' + $_.Exception.Message); exit 1 }
    $rows = @{}
    $order = @('d3d12', 'dlss', 'streamline', 'fsr', 'mfg', 'shaders')
    foreach ($l in $lines) {
        $f = $l.Split("`t")
        if ($f.Count -ge 2 -and ($order -contains $f[0].Trim())) {
            $rows[$f[0].Trim()] = @{ State = $f[1].Trim().ToUpperInvariant(); Where = $(if ($f.Count -gt 2) { $f[2].Trim() } else { '' }); Detail = $(if ($f.Count -gt 3) { $f[3].Trim() } else { '' }) }
        }
    }
    if ($rows.Count -eq 0) {
        Write-Host 'ERROR: get-runtimes.ps1 -Status printed no runtime rows:'
        foreach ($l in $lines) { Write-Host ('  ' + $l) }
        exit 1
    }
    $names = @{ d3d12 = 'D3D12 Agility SDK'; dlss = 'DLSS + frame generation'; streamline = 'NVIDIA Streamline'; fsr = 'AMD FSR (FidelityFX)'; mfg = 'MFG unlocker (optional)'; shaders = 'Replacement shaders' }
    $keys = @{ d3d12 = '1'; dlss = '2'; streamline = ' '; fsr = '3'; mfg = '4'; shaders = ' ' }
    $pairs = New-Object System.Collections.Generic.List[object]
    Write-Host ''
    Write-Host '   #  Runtime                    State       Where / detail'
    Write-Host '  --- -------------------------- ----------- ------------------------------------'
    foreach ($id in $order) {
        $st = 'UNKNOWN'; $wh = ''; $dt = ''
        if ($rows.ContainsKey($id)) { $st = $rows[$id].State; $wh = $rows[$id].Where; $dt = $rows[$id].Detail }
        $pairs.Add(@{ Name = 'RT_' + $id; Value = $st })
        $tail = (($wh + ' ' + $dt).Trim()) -replace '[^\x20-\x7E]', '?'
        Write-Host ('   ' + $keys[$id] + '  ' + $names[$id].PadRight(26) + ' ' + $st.PadRight(11) + ' ' + $tail)
    }
    Write-Host ''
    if ($Out) { Write-SetCmd -Path $Out -Pairs $pairs }
    exit 0
}

# fetch
if (-not $Ids) { Write-Host 'ERROR: no runtime named.'; exit 1 }
$argl = @{ Fetch = $Ids; ExeDir = $exeDir }
if ($Force) { $argl['Force'] = $true }
Write-Host ('Fetching: ' + $Ids + $(if ($Force) { ' (forced)' } else { '' }) + ' ...')
$global:LASTEXITCODE = 0
$rc = 0
try {
    & $script @argl 2>&1 | ForEach-Object { [string]$_ } | Write-Host
    $rc = $LASTEXITCODE
    if ($null -eq $rc) { $rc = 0 }
} catch {
    Write-Host ('ERROR: ' + $_.Exception.Message)
    $rc = 2
}
Write-Host ''
Write-Host ('Result (' + $rc + '): ' + (Explain $rc))
exit $rc
