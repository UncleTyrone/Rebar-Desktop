# get-runtimes.ps1 - the orchestrator the launchers (the unified .bat files) call: says which runtimes rebar.exe has and
# fetches the ones it lacks, but only those, and only when they are not already supplied.
#
# Runtimes (ids, in this order):
#   d3d12       Microsoft's Direct3D 12 Agility SDK 1.620.x   D3D12\D3D12Core.dll beside rebar.exe       get-d3d12.ps1
#   dlss        DLSS and DLSS frame generation models         nvngx_dlss.dll, nvngx_dlssg.dll in dlss\    get-nvidia-dlss.ps1
#   streamline  NVIDIA Streamline (sl.*.dll)                  streamline\ or dlss\                         get-nvidia-dlss.ps1
#   fsr         AMD FidelityFX (FSR upscaling / frame gen)    fsr\                                         get-amd-fsr.ps1
#   mfg         MFG Unlocker (RTX 20/30 only)                 mfg\                                         get-mfg-unlocker.ps1
#   shaders     the compiled replacement shaders              shader-replace\   (status only: built by cargo,
#                                                              shipped in the release packages; cannot be fetched)
#
# Everything the vendors own (Microsoft, NVIDIA, AMD, the MFG Unlocker's author) is fetched at run time from the
# vendor's own release location and stays under the vendor's licence; this repository never carries it. See the
# header of each get-*.ps1 for the exact source, licence, folder and REBAR_* variable.
#
# STATUS:  get-runtimes.ps1 -Status [-Json] [-ExeDir <dir>] [-Exe <path to rebar.exe>]
#   One line per runtime on stdout, TAB separated:   id<TAB>state<TAB>where<TAB>detail
#   state: OK        present and valid; where = the folder it was found in (beside rebar.exe, a REBAR_*_PATH,
#                    %LOCALAPPDATA%\rebar\..., REBAR_HOME\...)
#          MISSING   not found; where = the folder a fetch would fill (or - if none)
#          PARTIAL   some files only; where = that folder
#          INVALID   a file is empty / no PE / not validly signed / wrong version; where = that folder
#          NOTNEEDED sure it is of no use on this PC (DLSS, Streamline and MFG without an NVIDIA RTX GPU; MFG on
#                    RTX 40/50, which have the built-in unlocker; shaders switched off with REBAR_SHADER_REPLACE=0).
#                    When unsure (GPU unknown, or not recognised) it says MISSING, never NOTNEEDED.
#   detail: one sentence, with what a missing one costs (wording from docs/environment-variables.md and the source).
#   -Json prints the same as one JSON array of {id, state, where, detail} (non-ASCII is \u-escaped).
#
# FETCH:   get-runtimes.ps1 -Fetch <d3d12|dlss|streamline|fsr|mfg|all>[,...] [-Force] [-ExeDir <dir>] [-Exe <path>]
#                           [-To <dir>] [-Fallback] [-Proxy <url>] [-Log <file>] [-SkipSignatureCheck] [-Json]
#   Fetches ONLY what -Status says is not OK (with -Force: the named ones anyway), by calling the matching get-*.ps1,
#   then checks again and prints the new status (the TAB lines above, after the fetchers' own indented report).
#   'all' = every fetchable runtime that is MISSING / PARTIAL / INVALID and not NOTNEEDED. 'streamline' is fetched
#   together with 'dlss' (one flat dlss\ folder). Nothing is downloaded when everything asked for is already supplied.
#   -To with ONE runtime is that runtime's folder; with several it is a parent folder (<To>\D3D12, dlss, fsr, mfg).
#   -Fallback: where the folder beside rebar.exe is not writable, use %LOCALAPPDATA%\rebar\<name> (dlss, fsr, mfg).
#
# EXIT CODES:  0 everything requested is OK (including "already supplied, nothing to do")
#              1 bad arguments        2 (get-*.ps1 -Check only)
#              3 network failure      4 verification failure (hash / signature / size / HTTP 404)
#              5 target not writable (the message says the fallback: for dlss / fsr / mfg a folder under
#                %LOCALAPPDATA%\rebar and the REBAR_*_PATH to set; for d3d12 there is none: run elevated, or copy
#                rebar.exe to a writable folder)
#              6 not enough disk space
#
# Run:  powershell -NoProfile -ExecutionPolicy Bypass -File scripts\get\get-runtimes.ps1 -Status
#       (files downloaded from the internet may need Unblock-File first). Windows PowerShell 5.1; a 32-bit host works.
[CmdletBinding()]
param(
    [switch]$Status,
    [switch]$Json,
    [string[]]$Fetch = @(),
    [switch]$Force,
    [string]$ExeDir = '',
    [string]$Exe = '',
    [string]$To = '',
    [switch]$Fallback,
    [string]$Proxy = '',
    [string]$Log = '',
    [switch]$SkipSignatureCheck
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'get-common.ps1')
Initialize-Fetch -Log $Log -Proxy $Proxy -SkipSignatureCheck:$SkipSignatureCheck

function Write-StatusLines {
    param($States, [bool]$AsJson)
    if ($AsJson) {
        $objs = @()
        foreach ($s in $States) { $objs += [ordered]@{ id = $s.Id; state = $s.State; where = $s.Where; detail = $s.Detail } }
        $text = ConvertTo-Json -InputObject @($objs) -Depth 3
        $text = [regex]::Replace($text, '[^\x00-\x7F]', { param($m) ('\u{0:x4}' -f [int][char]$m.Value) })
        Write-Output $text
    } else {
        foreach ($s in $States) { Write-Output ("{0}`t{1}`t{2}`t{3}" -f $s.Id, $s.State, $s.Where, $s.Detail) }
    }
}

$groups = [ordered]@{
    d3d12            = @{ Script = 'get-d3d12.ps1';         Rows = @('d3d12');              Sub = 'D3D12';          Fallback = $false; Extra = @{} }
    sdl              = @{ Script = 'get-sdl3.ps1';          Rows = @('sdl');                Sub = '';               Fallback = $true;  Extra = @{} }
    dlss             = @{ Script = 'get-nvidia-dlss.ps1';   Rows = @('dlss', 'streamline'); Sub = 'dlss';           Fallback = $true;  Extra = @{} }
    'dlss-rr'        = @{ Script = 'get-dlss-rr.ps1';       Rows = @('dlss-rr');            Sub = 'dlss';           Fallback = $true;  Extra = @{} }
    'dlss-latewarp'  = @{ Script = 'get-dlss-latewarp.ps1'; Rows = @('dlss-latewarp');      Sub = 'dlss';           Fallback = $true;  Extra = @{} }
    'dlss-nr'        = @{ Script = 'get-dlss-nr.ps1';       Rows = @('dlss-nr');            Sub = 'dlss';           Fallback = $true;  Extra = @{} }
    'dlss-nr-compat' = @{ Script = 'get-dlss-nr.ps1';       Rows = @('dlss-nr-compat');     Sub = 'dlss-nr-compat'; Fallback = $false; Extra = @{ Compat = $true } }
    'dlss-int8'      = @{ Script = 'get-dlss-int8.ps1';     Rows = @('dlss-int8');          Sub = 'dlss-int8';      Fallback = $true;  Extra = @{} }
    fsr              = @{ Script = 'get-amd-fsr.ps1';       Rows = @('fsr');                Sub = 'fsr';            Fallback = $true;  Extra = @{} }
    xess             = @{ Script = 'get-intel-xess.ps1';    Rows = @('xess');               Sub = 'xess';           Fallback = $true;  Extra = @{} }
    mfg              = @{ Script = 'get-mfg-unlocker.ps1';  Rows = @('mfg');                Sub = 'mfg';            Fallback = $true;  Extra = @{} }
}

$exitCode = 0
try {
    $ids = @()
    foreach ($f in $Fetch) { foreach ($p in ($f -split '[,;\s]+')) { if ($p) { $ids += $p.ToLowerInvariant() } } }
    if (-not $Status -and $ids.Count -eq 0) {
        Write-Host 'usage: get-runtimes.ps1 -Status [-Json] [-ExeDir <dir>] [-Exe <path>]'
        Write-Host '       get-runtimes.ps1 -Fetch <d3d12|sdl|dlss|dlss-rr|dlss-latewarp|dlss-nr|dlss-nr-compat|dlss-int8|streamline|fsr|xess|mfg|all>[,...] [-Force] [-ExeDir <dir>] [-Exe <path>] [-To <dir>] [-Fallback] [-Proxy <url>] [-Log <file>]'
        exit 1
    }
    $ctx = New-RuntimeContext -ExeDir $ExeDir -Exe $Exe
    if ($ctx.ExeNote) { Write-Verbose $ctx.ExeNote }

    if ($ids.Count -eq 0) {
        $states = Get-AllRuntimeStates $ctx
        Write-StatusLines $states $Json.IsPresent
        exit 0
    }

    # ---- fetch
    # 'all' matches vodka's bulk_packages(): fetches every standard runtime needed by this PC; experimental
    # 745 MB DLSS 5 Neural Rendering packages (dlss-nr / dlss-nr-compat) are opt-in by explicit name.
    $want = @()
    foreach ($id in $ids) {
        switch ($id) {
            'all'            { $want += @('d3d12', 'sdl', 'dlss', 'dlss-rr', 'dlss-latewarp', 'dlss-int8', 'fsr', 'xess', 'mfg') }
            'streamline'     { $want += 'dlss' }
            'd3d12'          { $want += 'd3d12' }
            'sdl'            { $want += 'sdl' }
            'dlss'           { $want += 'dlss' }
            'dlss-rr'        { $want += 'dlss-rr' }
            'dlss-latewarp'  { $want += 'dlss-latewarp' }
            'dlss-nr'        { $want += 'dlss-nr' }
            'dlss-nr-compat' { $want += 'dlss-nr-compat' }
            'dlss-int8'      { $want += 'dlss-int8' }
            'fsr'            { $want += 'fsr' }
            'xess'           { $want += 'xess' }
            'mfg'            { $want += 'mfg' }
            'shaders'        { Write-Host "shaders cannot be fetched: the replacement shaders are built by cargo and shipped in the release packages."; exit 1 }
            default          { Write-Host "unknown runtime '$id' (known: d3d12, sdl, dlss, dlss-rr, dlss-latewarp, dlss-nr, dlss-nr-compat, dlss-int8, streamline, fsr, xess, mfg, all)"; exit 1 }
        }
    }
    $want = @($want | Select-Object -Unique)
    $isAll = ($ids -contains 'all')
    $explicitStreamline = ($ids -contains 'streamline')

    $before = Get-AllRuntimeStates $ctx
    $byId = @{}
    foreach ($s in $before) { $byId[$s.Id] = $s }
    foreach ($s in $before) { if ($s.Id -ne 'shaders') { Write-Host ("  {0,-14} {1,-9} {2}" -f $s.Id, $s.State, $s.Where) } }

    $need = @()
    foreach ($g in $want) {
        $rows = $groups[$g].Rows
        if ($g -eq 'dlss' -and $explicitStreamline -and ($ids -notcontains 'dlss') -and -not $isAll) { $rows = @('streamline') }
        $bad = @($rows | Where-Object { $byId[$_].State -in @('MISSING', 'PARTIAL', 'INVALID') })
        if ($Force -and -not $isAll) { $need += $g; continue }
        if ($Force -and $isAll) {
            # With -Fetch all -Force, still skip runtimes that are NOTNEEDED for this GPU.
            $applicable = @($rows | Where-Object { $byId[$_].State -ne 'NOTNEEDED' })
            if ($applicable.Count -gt 0) { $need += $g }
            continue
        }
        if ($bad.Count -gt 0) { $need += $g }
        else { Write-Host ("  {0}: nothing to fetch ({1})" -f $g, ((@($rows | ForEach-Object { $byId[$_].State }) | Select-Object -Unique) -join '/')) }
    }

    foreach ($g in $need) {
        $spec = $groups[$g]
        $args2 = @{ ExeDir = $ctx.ExeDir }
        foreach ($ek in $spec.Extra.Keys) { $args2[$ek] = $spec.Extra[$ek] }
        if ($ctx.ExePath) { $args2['Exe'] = $ctx.ExePath }
        if ($To) {
            if ($need.Count -eq 1) { $args2['To'] = $To }
            elseif ($spec.Sub) { $args2['To'] = (Join-P $To $spec.Sub) }
            else { $args2['To'] = $To }
        }
        if ($Force) { $args2['Force'] = $true }
        if ($Fallback -and $spec.Fallback) { $args2['Fallback'] = $true }
        if ($Proxy) { $args2['Proxy'] = $Proxy }
        if ($Log) { $args2['Log'] = $Log }
        if ($SkipSignatureCheck) { $args2['SkipSignatureCheck'] = $true }
        Write-Host ''
        Write-Host ("== {0}" -f $spec.Script)
        $global:LASTEXITCODE = 0
        & (Join-Path $PSScriptRoot $spec.Script) @args2
        $rc = $LASTEXITCODE
        if ($rc -ne 0) {
            Write-Host ("== {0} exited with {1}" -f $spec.Script, $rc)
            if ($exitCode -eq 0) { $exitCode = $rc }
        }
    }

    # ---- check again, print the new status
    $after = Get-AllRuntimeStates $ctx
    $asked = @()
    foreach ($g in $want) { $asked += $groups[$g].Rows }
    if ($explicitStreamline -and ($ids -notcontains 'dlss') -and -not $isAll) { $asked = @($asked | Where-Object { $_ -ne 'dlss' }) }
    $notOk = @($after | Where-Object { $asked -contains $_.Id -and $_.State -in @('MISSING', 'PARTIAL', 'INVALID') })
    # a runtime that was not asked for by name but missing under 'all' still counts; one only 'streamline'-less is optional
    if ($exitCode -eq 0 -and $notOk.Count -gt 0) {
        # a fetch that reported success but left it not OK: verification failure
        foreach ($n in $notOk) { Write-Host ("  still {0}: {1} - {2}" -f $n.State, $n.Id, $n.Detail) }
        $exitCode = 4
    }
    Write-Host ''
    Write-StatusLines $after $Json.IsPresent
    if ($exitCode -ne 0) { Write-FetchLog "exit $exitCode" }
    exit $exitCode
} catch {
    $c = Get-FetchExit $_
    Write-Host ("ERROR (exit {0}): {1}" -f $c, $_.Exception.Message)
    exit $c
}
