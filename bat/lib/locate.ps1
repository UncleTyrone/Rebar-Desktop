<#
.SYNOPSIS
  Finds everything Rebar.bat needs and writes it as a temp .cmd of
  set "RBAT_*=..." lines (-Out). Inputs come from the environment so that
  paths with spaces, &, ( ) and non-ASCII characters never pass through a
  command line:
    RBAT_BATDIR   the folder of the .bat (required)
    REBAR_ROOT    optional: the runtime root (default: the .bat's folder)
    REBAR_EXE     optional: rebar.exe to use
    REBAR_RUNTIMES_SCRIPT  optional: get-runtimes.ps1 to use
  -NoGpu / -NoNv skip the slower probes (used by Runtimes.bat).

  rebar.exe is looked for, in this order: REBAR_EXE; <root>\bin\rebar.exe;
  <root>\rebar.exe (and the same beside the .bat when the root differs);
  in a source checkout the newest of <repo>\target\release\rebar.exe and
  <repo>\builds\rebar-*-release\rebar.exe; finally the PATH.
#>
param(
    [Parameter(Mandatory = $true)][string]$Out,
    [switch]$NoGpu,
    [switch]$NoNv
)

$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'common.ps1')

$pairs = New-Object System.Collections.Generic.List[object]
function Put([string]$n, $v) { $script:pairs.Add(@{ Name = $n; Value = $(if ($null -eq $v) { '' } else { [string]$v }) }) }

$batDir = Get-FullDir $env:RBAT_BATDIR
$root = Get-FullDir $env:REBAR_ROOT
$rootNote = 'REBAR_ROOT'
if (-not $root) { $root = $batDir; $rootNote = 'the .bat folder' }
Put 'RBAT_BATDIR' $batDir
Put 'RBAT_ROOT' $root
Put 'RBAT_ROOT_NOTE' $rootNote
# larp's launcher files: in a package they sit in reference\ beside the .bat (scripts\build\build.ps1
# copies them there); in a source checkout they are docs\launchers of the repository.
$refDir = Join-Path $batDir 'reference'
if (-not (Test-Path -LiteralPath $refDir -PathType Container) -and $batDir) {
    $repoDocs = Join-Path (Split-Path -Parent $batDir) 'docs\launchers'
    if (Test-Path -LiteralPath $repoDocs -PathType Container) { $refDir = $repoDocs }
}
Put 'RBAT_REFDIR' $refDir

# ---- rebar.exe --------------------------------------------------------------
$exe = $null; $exeSrc = ''; $exeNote = ''
$ov = $env:REBAR_EXE
if ($ov -and $ov.Trim() -ne '') {
    $ovp = $ov.Trim().Trim('"').Trim()
    if (Test-Path -LiteralPath $ovp -PathType Leaf) { $exe = (Resolve-Path -LiteralPath $ovp).Path; $exeSrc = 'REBAR_EXE' }
    else { $exeNote = 'REBAR_EXE points to a file that does not exist (' + $ovp + '): ignored' }
}
if (-not $exe) {
    $bases = New-Object System.Collections.Generic.List[string]
    foreach ($b in @($root, $batDir)) { if ($b -and -not $bases.Contains($b)) { $bases.Add($b) } }
    foreach ($b in $bases) {
        foreach ($rel in @('bin\rebar.exe', 'rebar.exe')) {
            $c = Join-Path $b $rel
            if (-not $exe -and (Test-Path -LiteralPath $c -PathType Leaf)) { $exe = $c; $exeSrc = $rel + ' beside ' + $(if ($b -eq $root -and $rootNote -ne 'the .bat folder') { 'the root' } else { 'the .bat' }) }
        }
        if ($exe) { break }
    }
}
if (-not $exe -and $batDir) {
    $repo = Split-Path -Parent $batDir
    if ($repo) {
        $cands = New-Object System.Collections.Generic.List[object]
        $t = Join-Path $repo 'target\release\rebar.exe'
        if (Test-Path -LiteralPath $t -PathType Leaf) { $cands.Add((Get-Item -LiteralPath $t)) }
        $bd = Join-Path $repo 'builds'
        if (Test-Path -LiteralPath $bd -PathType Container) {
            foreach ($d in @(Get-ChildItem -LiteralPath $bd -Directory -Filter 'rebar-*-release' -ErrorAction SilentlyContinue)) {
                $f = Join-Path $d.FullName 'rebar.exe'
                if (Test-Path -LiteralPath $f -PathType Leaf) { $cands.Add((Get-Item -LiteralPath $f)) }
            }
        }
        if ($cands.Count -gt 0) {
            $best = $cands | Sort-Object LastWriteTime -Descending | Select-Object -First 1
            $exe = $best.FullName; $exeSrc = 'newest build in the source checkout'
        }
    }
}
if (-not $exe) {
    try { $gc = Get-Command 'rebar.exe' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1; if ($gc) { $exe = $gc.Source; $exeSrc = 'PATH' } } catch { }
}
$exeDir = ''
if ($exe) { $exeDir = Get-FullDir (Split-Path -Parent $exe) }
Put 'RBAT_EXE' $exe
Put 'RBAT_EXEDIR' $exeDir
Put 'RBAT_EXESRC' $exeSrc
Put 'RBAT_EXENOTE' $exeNote

# ---- game folder ------------------------------------------------------------
$gdFile = Join-Path $root 'game-dir.txt'
$gd = $null
try { $gd = Read-GameDirFile $gdFile } catch { $gd = $null }
$gstate = 'none'; $gdir = ''; $gexe = ''; $gshow = '(not set - choose 1)'
if ($null -eq $gd) { $gstate = 'none' }
elseif ($gd -eq '') { $gstate = 'none'; $gshow = '(game-dir.txt is empty - choose 1)' }
elseif (-not (Test-Path -LiteralPath $gd -PathType Container)) { $gstate = 'missing'; $gshow = '(folder moved or deleted: ' + $gd + ' - choose 1)' }
elseif (-not (Test-Path -LiteralPath (Join-Path $gd 'game_scarlett_master.exe') -PathType Leaf)) { $gstate = 'invalid'; $gshow = '(no game_scarlett_master.exe in ' + $gd + ' - choose 1)' }
else { $gstate = 'ok'; $gdir = $gd; $gexe = Join-Path $gd 'game_scarlett_master.exe'; $gshow = $gd }
Put 'RBAT_GAMESTATE' $gstate
Put 'RBAT_GAMEDIR' $gdir
Put 'RBAT_GAMEEXE' $gexe
Put 'RBAT_SHOW_GAME' $gshow

# ---- runtimes script, controls example --------------------------------------
$rs = ''
$rov = $env:REBAR_RUNTIMES_SCRIPT
if ($rov -and (Test-Path -LiteralPath $rov.Trim().Trim('"') -PathType Leaf)) { $rs = (Resolve-Path -LiteralPath $rov.Trim().Trim('"')).Path }
else {
    foreach ($c in @((Join-Path $batDir 'scripts\get\get-runtimes.ps1'), (Join-Path (Split-Path -Parent $batDir) 'scripts\get\get-runtimes.ps1'))) {
        if (-not $rs -and $c -and (Test-Path -LiteralPath $c -PathType Leaf)) { $rs = $c }
    }
}
Put 'RBAT_RUNTIMES_PS1' $rs

$ex = ''
$exCands = @((Join-Path $batDir 'docs\controls.example.ini'), (Join-Path (Split-Path -Parent $batDir) 'docs\controls.example.ini'), (Join-Path $root 'docs\controls.example.ini'))
if ($exeDir) { $exCands += (Join-Path $exeDir 'docs\controls.example.ini'); $exCands += (Join-Path (Split-Path -Parent $exeDir) 'docs\controls.example.ini') }
foreach ($c in $exCands) { if (-not $ex -and $c -and (Test-Path -LiteralPath $c -PathType Leaf)) { $ex = $c } }
Put 'RBAT_CTRL_EXAMPLE' $ex

# ---- machine ----------------------------------------------------------------
Put 'RBAT_ADMIN' $(if (Test-IsAdmin) { '1' } else { '0' })
$running = 0
try { $running = @(Get-Process -Name 'rebar' -ErrorAction SilentlyContinue).Count } catch { }
Put 'RBAT_REBAR_RUNNING' $running

$gpu = 'unknown'; $gpuName = ''; $vram = 0
if (-not $NoGpu) {
    if ($env:RBAT_TEST_GPU) {
        $gpu = $env:RBAT_TEST_GPU; $gpuName = 'Test GPU (' + $gpu + ')'; if ($env:RBAT_TEST_VRAM) { $vram = [int]$env:RBAT_TEST_VRAM }
    } else {
        $adapters = @()
        try { $adapters = @(Get-CimInstance -ClassName Win32_VideoController -ErrorAction Stop) } catch {
            try { $adapters = @(Get-WmiObject -Class Win32_VideoController -ErrorAction Stop) } catch { }
        }
        $rank = @{ nvidia = 3; amd = 2; intel = 1; other = 0 }
        $bestRank = -1
        foreach ($a in $adapters) {
            $pnp = [string]$a.PNPDeviceID
            if ($pnp -notmatch '(?i)^PCI\\') { continue }       # real PCI adapters only (not virtual displays)
            $kind = 'other'
            if ($pnp -match '(?i)VEN_10DE') { $kind = 'nvidia' } elseif ($pnp -match '(?i)VEN_1002') { $kind = 'amd' } elseif ($pnp -match '(?i)VEN_8086') { $kind = 'intel' }
            $mb = 0
            if ($a.AdapterRAM) { $mb = [int]([double]$a.AdapterRAM / 1MB) }
            # AdapterRAM is capped at 4 GB: the registry has the real size.
            try {
                $dev = ''
                if ($pnp -match '(?i)(VEN_[0-9A-F]{4}&DEV_[0-9A-F]{4})') { $dev = $Matches[1].ToUpperInvariant() }
                $cls = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}'
                foreach ($k in @(Get-ChildItem -LiteralPath $cls -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match '^\d{4}$' })) {
                    $p = Get-ItemProperty -LiteralPath $k.PSPath -ErrorAction SilentlyContinue
                    if ($p -and $p.MatchingDeviceId -and ([string]$p.MatchingDeviceId).ToUpperInvariant().Replace('PCI\', '') -like ($dev + '*')) {
                        $q = $p.'HardwareInformation.qwMemorySize'
                        if ($q -is [byte[]]) { $q = [BitConverter]::ToUInt64($q, 0) }
                        if ($q) { $mb = [int]([double]$q / 1MB) }
                    }
                }
            } catch { }
            if ($rank[$kind] -gt $bestRank) { $bestRank = $rank[$kind]; $gpu = $kind; $gpuName = [string]$a.Name; $vram = $mb }
        }
        if ($bestRank -lt 0 -and $adapters.Count -eq 0) { $gpu = 'unknown' } elseif ($bestRank -lt 0) { $gpu = 'none' }
    }
}
Put 'RBAT_GPU' $gpu
Put 'RBAT_GPUNAME' ($gpuName -replace '"', '')
Put 'RBAT_VRAM_MB' $vram

# ---- NVIDIA shader heap ----------------------------------------------------
$nv = 'unavailable'; $nvLine = ''; $nvMb = 0
if ($gpu -eq 'nvidia' -and $exe -and -not $NoNv) {
    $s = Get-NvState $exe
    $nv = $s.State; $nvLine = $s.Line; $nvMb = $s.Mb
}
Put 'RBAT_NV' $nv
Put 'RBAT_NVLINE' $nvLine
$show = $gpuName
if (-not $show) { $show = '(not detected)' }
if ($gpu -eq 'nvidia') {
    if ($nv -eq 'set') { $show += ' - shader heap set: ' + $nvMb + ' MiB' }
    elseif ($nv -eq 'notset') { $show += ' - shader heap NOT set (step 2 recommended)' }
    else { $show += ' - shader heap status unavailable' }
} elseif ($gpu -ne 'unknown' -and $gpu -ne 'none') { $show += ' - not NVIDIA: step 2 is not needed' }
Put 'RBAT_SHOW_GPU' $show
Put 'RBAT_SHOW_EXE' $(if ($exe) { $exe } else { '(NOT FOUND - see README.md; REBAR_EXE overrides)' })

# ---- last choices (launch-choice.txt next to the .bat) -----------------------
$lc = @{ console = ''; input = ''; pad = ''; nvoffered = '' }
$lcFile = Join-Path $batDir 'launch-choice.txt'
if (Test-Path -LiteralPath $lcFile -PathType Leaf) {
    try {
        foreach ($l in [IO.File]::ReadAllLines($lcFile)) {
            if ($l -match '^\s*([A-Za-z]+)\s*=\s*(.*?)\s*$') {
                $k = $Matches[1].ToLowerInvariant(); $v = $Matches[2].ToLowerInvariant()
                if ($lc.ContainsKey($k)) { $lc[$k] = $v }
            }
        }
    } catch { }
}
if ($lc.console -notin @('s', 'x')) { $lc.console = '' }
if ($lc.input -notin @('kbm', 'pad')) { $lc.input = '' }
if ($lc.pad -notin @('xbox', 'ps')) { $lc.pad = '' }
if ($lc.nvoffered -ne '1') { $lc.nvoffered = '' }
$lastTxt = '(none yet)'
if ($lc.console -and $lc.input) {
    $lastTxt = 'Series ' + $lc.console.ToUpperInvariant() + ', '
    if ($lc.input -eq 'kbm') { $lastTxt += 'Keyboard + Mouse' }
    else {
        $lastTxt += 'Gamepad'
        if ($lc.pad -eq 'xbox') { $lastTxt += ' (Xbox)' } elseif ($lc.pad -eq 'ps') { $lastTxt += ' (PlayStation)' }
    }
}
Put 'RBAT_SHOW_LAST' $lastTxt
Put 'LC_CONSOLE' $lc.console.ToUpperInvariant()
Put 'LC_INPUT' $lc.input
Put 'LC_PAD' $lc.pad
Put 'LC_NVOFFERED' $lc.nvoffered

Write-SetCmd -Path $Out -Pairs $pairs
exit 0
