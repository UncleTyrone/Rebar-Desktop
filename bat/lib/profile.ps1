<#
.SYNOPSIS
  Reads one of larp's reference launchers (docs\launchers\*.bat, reference\ in a package) at run time and
  turns it into what Rebar.bat must apply: the environment and the exact
  rebar.exe argument list. Nothing from the reference file is copied into
  Rebar.bat.

.DESCRIPTION
  * every  set "REBAR_X=value"  line becomes an environment entry; %REBAR_ROOT%,
    %REBAR_GAME_DIR%, %REBAR_GAME_EXE% and earlier entries are resolved;
  * the lines that only compute REBAR_ROOT / REBAR_GAME_DIR / REBAR_GAME_EXE are
    skipped (Rebar.bat sets those itself);
  * the final  ... bin\rebar.exe') run $env:REBAR_GAME_EXE <args> 2>&1 ...  line
    gives the argument list (nothing is hard-coded);
  * a line that is neither plain boilerplate nor one of the above is shown as a
    WARNING, never dropped silently;
  * afterwards REBAR_DLSS_PATH / REBAR_FSR_PATH / REBAR_SHADER_REPLACE are
    pointed at the folders that really exist (beside rebar.exe, else under
    %LOCALAPPDATA%\rebar), or cleared. A folder that does not exist is never named.

  Output: a temp .cmd of  set "NAME=value"  lines (-OutCmd), applied by the .bat
  with delayed expansion off (percent signs doubled, so & ^ ! % and spaces in
  values are safe), plus RBAT_RUN_ARGS and RBAT_LOG_PREFIX. -OutJson writes the
  same data as JSON (used by the tests).

  Exit codes: 0 ok (warnings may have been printed), 1 bad arguments,
  2 reference file missing or unreadable, 3 no rebar.exe run line found.
#>
param(
    [Parameter(Mandatory = $true)][string]$Reference,
    [string]$RebarRoot = $env:REBAR_ROOT,
    [string]$GameExe = $env:REBAR_GAME_EXE,
    [string]$ExeDir = $env:RBAT_EXEDIR,
    [string]$OutCmd,
    [string]$OutJson,
    [switch]$Quiet
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')

function Say([string]$t) { if (-not $Quiet) { Write-Host $t } }
function Warn([string]$t) { Write-Host ('WARNING: ' + $t); $script:warnings.Add($t) }

$script:warnings = New-Object System.Collections.Generic.List[string]

if (-not $RebarRoot -or -not $GameExe) { Write-Host 'ERROR: profile.ps1 needs the REBAR_ROOT and the game exe (-RebarRoot, -GameExe or the environment).'; exit 1 }
if (-not (Test-Path -LiteralPath $Reference -PathType Leaf)) {
    Write-Host ('ERROR: reference launcher not found: ' + $Reference)
    exit 2
}
try { $raw = [IO.File]::ReadAllText($Reference) } catch { Write-Host ('ERROR: cannot read ' + $Reference + ': ' + $_.Exception.Message); exit 2 }

$root = Get-FullDir $RebarRoot
$gameExe = $GameExe.Trim().Trim('"')
$gameDir = ''
try { $gameDir = Split-Path -Parent $gameExe } catch { }
$known = @{ 'REBAR_ROOT' = $root; 'REBAR_GAME_EXE' = $gameExe; 'REBAR_GAME_DIR' = $gameDir }
if ($env:LOCALAPPDATA) { $known['LOCALAPPDATA'] = $env:LOCALAPPDATA }

$computed = @('REBAR_ROOT', 'REBAR_GAME_DIR', 'REBAR_GAME_EXE', 'REBAR_OLD_CP', 'REBAR_ANSI_CP')
$env_ = New-Object System.Collections.Specialized.OrderedDictionary
$argText = $null
$logPrefix = $null

# Lines that are plain batch plumbing (no environment, no command line).
$benign = @(
    '^@?echo(\s|\.|\(|$)', '^setlocal\b', '^endlocal\b', '^title\b', '^pause\b', '^exit\b', '^pushd\b', '^popd\b',
    '^mkdir\b', '^md\b', '^net\s+session\b', '^\)\s*$', '^\)\s*else\s*\(\s*$', '^rem\b', '^::', '^choice\b', '^cls\b',
    '^set\s+/p\s', '^goto\b.*\bEOF\b', '^chcp\b', '^for\s+/f\b.*\(.chcp.\)', '^if\s+defined\s+REBAR_OLD_CP\s+chcp\b',
    '^goto\s+:?(rebar_\w+|done)\s*$', '^if\s+.*\s+goto\s+:?(rebar_\w+|done)\s*$', '^:(rebar_\w+|done)\s*$',
    '^for\s+/f\b.*reg\s+query\b.*\bCodePage\b', '^if\s+defined\s+REBAR_ANSI_CP\s+chcp\b', '^"[^"]*rebar\.exe"\s+zip-logs\s*$'
)

$n = 0
foreach ($line in ($raw -split "`r?`n")) {
    $n++
    $t = $line.Trim()
    if ($t -eq '') { continue }
    if ($benign | Where-Object { $t -imatch $_ }) { continue }

    # if not defined NAME set "NAME=value": the profile starts with nothing defined, so the default is what is applied.
    $t = [regex]::Replace($t, '^if\s+not\s+defined\s+REBAR_\w+\s+(?=set\s)', '', 'IgnoreCase')
    # set "NAME=value"  /  set NAME=value
    $m = [regex]::Match($t, '^set\s+"([A-Za-z_][A-Za-z0-9_]*)=(.*)"\s*$', 'IgnoreCase')
    if (-not $m.Success) { $m = [regex]::Match($t, '^set\s+([A-Za-z_][A-Za-z0-9_]*)=(.*)$', 'IgnoreCase') }
    if ($m.Success) {
        $name = $m.Groups[1].Value
        $val = $m.Groups[2].Value
        $uname = $name.ToUpperInvariant()
        if ($computed -contains $uname) { continue }
        if ($uname -eq 'RC') { continue }
        if ($uname -notlike 'REBAR_*') { Warn ("line $n of the reference sets $name, which is not a REBAR_ variable: not applied") ; continue }
        # %NAME% references; anything else (substring forms, unknown names) is reported.
        $bad = $false
        $sb = New-Object System.Text.StringBuilder
        $pos = 0
        foreach ($mm in [regex]::Matches($val, '%([A-Za-z_][A-Za-z0-9_]*)(:[^%]*)?%')) {
            [void]$sb.Append($val.Substring($pos, $mm.Index - $pos))
            $pos = $mm.Index + $mm.Length
            $nm = $mm.Groups[1].Value.ToUpperInvariant()
            if ($mm.Groups[2].Success -and $mm.Groups[2].Value -ne '') { $bad = $true; [void]$sb.Append($mm.Value) }
            elseif ($known.ContainsKey($nm)) { [void]$sb.Append([string]$known[$nm]) }
            elseif ($env_.Contains($nm)) { [void]$sb.Append([string]$env_[$nm]) }
            else { $bad = $true; [void]$sb.Append($mm.Value) }
        }
        [void]$sb.Append($val.Substring($pos))
        $resolved = $sb.ToString()
        if ($bad) {
            Warn ("line $n of the reference: $name has a reference this helper cannot resolve ($val): not applied")
            continue
        }
        $resolved = $resolved.Replace('%%', '%')
        $env_[$uname] = $resolved
        continue
    }

    # The rebar.exe run line.
    if ($t -match '(?i)rebar\.exe''\)\s+run\s+\$env:REBAR_GAME_EXE\s+(?<args>.*?)\s*2>&1') {
        # inside powershell -Command "..." a quote is written \"; give the real text back
        $argText = $Matches['args'].Trim().Replace('\"', '"')
        if ($t -match "\('(?<p>[A-Za-z0-9._-]+)-\{0:") { $logPrefix = $Matches['p'] }
        continue
    }

    # A conditional line is boilerplate unless it sets a REBAR_ variable.
    if ($t -imatch '^if\b') {
        if ($t -imatch '\bset\s+"?REBAR_(?!ROOT=|GAME_DIR=|GAME_EXE=)') { Warn ("line $n of the reference sets a variable conditionally, which is not applied: $t"); continue }
        if ($t -imatch '^if\s+(not\s+)?(exist\b|errorlevel\b|defined\b|"[^"]*"\s*(==|equ|neq)\s*"[^"]*"|\S+\s*==\s*\S+)') {
            $rest = $t
            if ($rest -imatch '(\(|\bmkdir\b|\bmd\b|\bpause\b|\bexit\b|\becho\b|\bset\s+"?REBAR_(ROOT|GAME_DIR|GAME_EXE)=)') { continue }
        }
    }

    Warn ("line $n of the reference is not recognised and is not applied: $t")
}

if (-not $argText) {
    Write-Host 'ERROR: no  ... rebar.exe'') run $env:REBAR_GAME_EXE <args> 2>&1  line found in the reference launcher.'
    Write-Host ('       ' + $Reference)
    Write-Host '       Not guessing the flags: nothing was started.'
    exit 3
}
if (-not $logPrefix) { $logPrefix = 'rebar-' + [IO.Path]::GetFileNameWithoutExtension($Reference) -replace '[^A-Za-z0-9._-]', '-' }

# Runtime folders: where they REALLY are.
$exeDirFull = ''
if ($ExeDir) { $exeDirFull = Get-FullDir $ExeDir }
$overrides = [ordered]@{}
$runtimeVars = [ordered]@{ 'REBAR_DLSS_PATH' = 'dlss'; 'REBAR_FSR_PATH' = 'fsr'; 'REBAR_SHADER_REPLACE' = 'shader-replace' }
foreach ($k in $runtimeVars.Keys) {
    $leaf = $runtimeVars[$k]
    $found = $null
    # A deliberate "off" the user set in the environment is kept.
    $cur = [Environment]::GetEnvironmentVariable($k)
    if ($k -eq 'REBAR_SHADER_REPLACE' -and $cur -and ($cur.Trim() -in @('0', 'off', 'none'))) { $overrides[$k] = $cur.Trim(); continue }
    $cands = New-Object System.Collections.Generic.List[string]
    if ($exeDirFull) {
        $cands.Add((Join-Path $exeDirFull $leaf))
        $cands.Add((Join-Path (Join-Path $exeDirFull 'bin') $leaf))
        $par = Split-Path -Parent $exeDirFull
        if ($par) { $cands.Add((Join-Path $par $leaf)); $par2 = Split-Path -Parent $par; if ($par2) { $cands.Add((Join-Path $par2 $leaf)) } }
    }
    if ($env:LOCALAPPDATA) { $cands.Add((Join-Path (Join-Path $env:LOCALAPPDATA 'rebar') $leaf)) }
    foreach ($c in $cands) { if (Test-Path -LiteralPath $c -PathType Container) { $found = $c; break } }
    if ($found) { $overrides[$k] = $found } else { $overrides[$k] = $null }
}
foreach ($k in $overrides.Keys) { $env_[$k] = $overrides[$k] }

# Output.
$pairs = New-Object System.Collections.Generic.List[object]
foreach ($k in $env_.Keys) { $pairs.Add(@{ Name = $k; Value = $env_[$k] }) }
# A set ".." line cannot hold a quote: run-game.ps1 turns {Q} back into one.
$pairs.Add(@{ Name = 'RBAT_RUN_ARGS'; Value = $argText.Replace('"', '{Q}') })
$pairs.Add(@{ Name = 'RBAT_LOG_PREFIX'; Value = $logPrefix })
if ($OutCmd) { Write-SetCmd -Path $OutCmd -Pairs $pairs }

if ($OutJson) {
    $obj = [ordered]@{
        reference = $Reference
        env       = @($env_.Keys | ForEach-Object { [ordered]@{ name = $_; value = $env_[$_] } })
        args      = $argText
        logPrefix = $logPrefix
        warnings  = @($script:warnings)
    }
    [IO.File]::WriteAllText($OutJson, ($obj | ConvertTo-Json -Depth 5), (New-Object System.Text.UTF8Encoding($false)))
}

Say ('Profile:   ' + (Split-Path -Leaf $Reference))
Say ('Command:   rebar.exe run <game exe> ' + $argText)
foreach ($k in $env_.Keys) {
    $v = $env_[$k]
    if ($null -eq $v) { Say ('  ' + $k + ' = (not set: no such folder)') } else { Say ('  ' + $k + ' = ' + $v) }
}
exit 0
