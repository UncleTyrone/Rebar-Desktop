# get-common.ps1 - shared helpers of scripts\get\get-*.ps1. Dot-sourced by them; it does nothing when run on its own.
#
# What it holds:
#   - the PRESENCE CHECK every get-*.ps1 and get-runtimes.ps1 shares (Get-RuntimeState): for each runtime the files
#     rebar.exe needs, the places rebar.exe looks for them (verified against apps/rebar/src/agility.rs,
#     crates/rebar-gpu/src/{dlss,slfg,ffx}.rs and apps/rebar/src/mods.rs), and the cheap validity checks
#     (size, PE, Authenticode for vendor DLLs, Agility SDK version from VS_FIXEDFILEINFO as agility.rs reads it);
#   - the download machinery: curl.exe with progress and resume (Invoke-WebRequest where there is no curl.exe), ranged
#     reads of single files out of a big zip, SHA-256 pins, a lock file against two instances, disk-space and
#     writability checks, and an install step that survives a locked or antivirus-held file.
#
# Nothing of any vendor is in this repository: the vendors' files are fetched at run time from the vendors' own
# release locations and stay under the vendors' licences (see the header of each get-*.ps1).
#
# Environment variables read here (all optional):
#   REBAR_FETCH_BASE_OVERRIDE  replaces "https://host" of every download URL (tests point it at an unroutable or local
#                              address to prove that nothing is downloaded when everything is supplied).
#   REBAR_FETCH_TRACE          a file; every network attempt appends one line "<time> <url>" to it (tests).
#   REBAR_FETCH_LOCK_WAIT_S    seconds to wait for another instance's lock (default 120).
#   REBAR_RUNTIMES_GPU         "name|name2" (or "unknown") replaces the GPU detection (tests).
#   REBAR_RUNTIMES_SKIP_SIGNATURE  "1" skips the Authenticode checks (tests; same as -SkipSignatureCheck).
#   REBAR_HOME, LOCALAPPDATA, REBAR_*_PATH ... : the places rebar.exe itself looks in (see Get-RuntimeCandidates).

$ProgressPreference = 'SilentlyContinue'

# ----------------------------------------------------------------------------------------------------------------
# Constants

# The Agility SDK version rebar.exe expects: D3D12SDKVersion 620 (apps/rebar/src/agility.rs, package 1.620.2).
$script:AgilityRequired = 620

# Exit codes shared by every get-*.ps1 and get-runtimes.ps1.
$script:ExitOk = 0
$script:ExitUsage = 1
$script:ExitMissing = 2        # -Check only: something is missing or invalid
$script:ExitNetwork = 3
$script:ExitVerify = 4
$script:ExitTarget = 5
$script:ExitDisk = 6

$script:FetchLogFile = ''
$script:FetchProxy = ''
$script:FetchNoSig = $false
$script:SigCache = @{}

# ----------------------------------------------------------------------------------------------------------------
# Console, log, errors

function Initialize-Fetch {
    param([string]$Log = '', [string]$Proxy = '', [switch]$SkipSignatureCheck)
    $script:FetchLogFile = ''
    if ($Log) {
        $full = Get-FullPath $Log
        if ($full) {
            try {
                $dir = Get-ParentDir $full
                if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
                $script:FetchLogFile = $full
            } catch { Write-Host ("  (the log file {0} cannot be used: {1})" -f $Log, $_.Exception.Message) }
        }
    }
    $script:FetchProxy = $Proxy
    $script:FetchNoSig = [bool]$SkipSignatureCheck -or ($env:REBAR_RUNTIMES_SKIP_SIGNATURE -eq '1')
    # TLS 1.2 (3072) and 1.3 (12288) on an old .NET / PowerShell whose default stops at TLS 1.0.
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072 } catch { }
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 12288 } catch { }
    try { [Net.ServicePointManager]::Expect100Continue = $false } catch { }
}

function Write-Info {
    param([string]$Message)
    Write-Host $Message
    Write-FetchLog $Message
}

function Write-FetchLog {
    param([string]$Message)
    if ($script:FetchLogFile) {
        try { Add-Content -LiteralPath $script:FetchLogFile -Value ("{0} {1}" -f (Get-Date -Format 's'), $Message) -Encoding ASCII -ErrorAction Stop } catch { }
    }
}

function New-FetchError {
    param([int]$Code, [string]$Message)
    $e = New-Object System.Exception($Message)
    $e.Data['FetchExit'] = $Code
    $e
}

function Stop-Fetch {
    param([int]$Code, [string]$Message)
    throw (New-FetchError $Code $Message)
}

# The exit code an error record stands for.
function Get-FetchExit {
    param($ErrorRecord)
    $ex = $ErrorRecord.Exception
    while ($ex) {
        if ($ex.Data -and $ex.Data.Contains('FetchExit')) { return [int]$ex.Data['FetchExit'] }
        $ex = $ex.InnerException
    }
    $ex = $ErrorRecord.Exception
    if ($ex -is [Net.WebException] -or $ex -is [Net.Sockets.SocketException] -or $ex -is [System.TimeoutException]) { return $script:ExitNetwork }
    if ($ex -is [IO.InvalidDataException]) { return $script:ExitVerify }
    if ($ex -is [UnauthorizedAccessException]) { return $script:ExitTarget }
    if ($ex -is [IO.IOException]) { return $script:ExitTarget }
    return $script:ExitUsage
}

# Runs the body of a script: prints the failure, returns the exit code.
function Exit-WithError {
    param($ErrorRecord)
    $code = Get-FetchExit $ErrorRecord
    $msg = $ErrorRecord.Exception.Message
    Write-Info ("  ERROR (exit {0}): {1}" -f $code, $msg)
    $code
}

# ----------------------------------------------------------------------------------------------------------------
# Paths

# Path helpers that never validate drives (Join-Path and Split-Path throw "Cannot find drive" for a missing drive
# letter such as a removed USB stick; these report the problem later, where it can be explained).
function Join-P {
    param([string]$A, [string]$B)
    [IO.Path]::Combine($A, $B)
}
function Get-ParentDir {
    param([string]$Path)
    try { return [IO.Path]::GetDirectoryName($Path) } catch { return $null }
}
function Get-LeafName {
    param([string]$Path)
    try { return [IO.Path]::GetFileName($Path) } catch { return $null }
}

# A full path: relative ones are relative to PowerShell's location (not the process' current directory).
function Get-FullPath {
    param([string]$Path)
    if (-not $Path) { return $null }
    $p = $Path.Trim().Trim('"').Trim()
    if (-not $p) { return $null }
    try {
        $p = [Environment]::ExpandEnvironmentVariables($p)
        if (-not [IO.Path]::IsPathRooted($p)) { $p = Join-P (Get-Location).ProviderPath $p }
        $full = [IO.Path]::GetFullPath($p)
        if ($full.Length -gt 3) { $full = $full.TrimEnd('\') }
        return $full
    } catch { return $null }
}

function Get-EnvPath {
    param([string]$Name)
    $v = [Environment]::GetEnvironmentVariable($Name)
    if ($null -eq $v -or -not $v.Trim()) { return $null }
    $full = Get-FullPath $v
    if ($full) { return $full }
    $null
}

function Test-File {
    param([string]$Path)
    if (-not $Path) { return $false }
    try { return (Test-Path -LiteralPath $Path -PathType Leaf) } catch { return $false }
}

function Test-Dir {
    param([string]$Path)
    if (-not $Path) { return $false }
    try { return (Test-Path -LiteralPath $Path -PathType Container) } catch { return $false }
}

# The folders of rebar's own state: REBAR_HOME and %LOCALAPPDATA%\rebar (what rebar.exe uses, from the environment).
function Get-HomeDirs {
    $dirs = @()
    $h = Get-EnvPath 'REBAR_HOME'
    if ($h) { $dirs += $h }
    $l = Get-EnvPath 'LOCALAPPDATA'
    if ($l) {
        $r = Join-P $l 'rebar'
        if (@($dirs | Where-Object { $_ -ieq $r }).Count -eq 0) { $dirs += $r }
    }
    , @($dirs)
}

# Where a download that cannot go beside rebar.exe goes: REBAR_HOME, else %LOCALAPPDATA%\rebar (the folder API
# when the variable is unset); $null if neither exists. -LocalOnly: never REBAR_HOME (rebar.exe looks for the MFG
# Unlocker under %LOCALAPPDATA%\rebar only).
function Get-FallbackHome {
    param([switch]$LocalOnly)
    $h = Get-EnvPath 'REBAR_HOME'
    if ($h -and -not $LocalOnly) { return $h }
    $l = Get-EnvPath 'LOCALAPPDATA'
    if (-not $l) { try { $l = [Environment]::GetFolderPath('LocalApplicationData') } catch { $l = $null } }
    if ($l) { return (Join-P $l 'rebar') }
    $null
}

# Where rebar.exe is: -Exe (a file, or a folder), -ExeDir (the exe's folder, or a runtime root with bin\rebar.exe),
# else beside these scripts, else the build tree. Never fails: with no rebar.exe it warns and goes on with the folder.
function Resolve-ExeInfo {
    param([string]$ExeDir = '', [string]$Exe = '')
    $note = ''
    $dir = $null
    $exePath = ''
    if ($Exe) {
        $full = Get-FullPath $Exe
        if ($full -and (Test-File $full)) { $dir = Get-ParentDir $full; $exePath = $full }
        elseif ($full -and (Test-Dir $full)) { $ExeDir = $full }
        elseif ($full) { $dir = Get-ParentDir $full; $note = "rebar.exe was not found at $full; going on with its folder" }
    }
    if (-not $dir -and $ExeDir) {
        $full = Get-FullPath $ExeDir
        if (-not $full) { $note = "the folder '$ExeDir' is not a usable path" }
        elseif (Test-File (Join-P $full 'rebar.exe')) { $dir = $full; $exePath = Join-P $full 'rebar.exe' }
        elseif (Test-File (Join-P $full 'bin\rebar.exe')) { $dir = Join-P $full 'bin'; $exePath = Join-P $dir 'rebar.exe' }
        else { $dir = $full; $note = "no rebar.exe in $full (going on: runtimes are looked for relative to that folder)" }
    }
    if (-not $dir) {
        $here = $PSScriptRoot
        if (-not $here) { $here = (Get-Location).ProviderPath }
        $parent = Get-ParentDir $here
        $tries = @($here, (Join-P $here 'bin'))
        if ($parent) {
            $tries += @($parent, (Join-P $parent 'bin'), (Join-P $parent 'target\release'))
        }
        foreach ($t in $tries) {
            if (Test-File (Join-P $t 'rebar.exe')) { $dir = $t; $exePath = Join-P $t 'rebar.exe'; break }
        }
        if (-not $dir) {
            if ($parent -and (Test-Dir (Join-P $parent 'bin'))) { $dir = Join-P $parent 'bin' }
            elseif ($parent) { $dir = $parent }
            else { $dir = $here }
            $note = "rebar.exe was not found near these scripts; using $dir (name it with -ExeDir or -Exe)"
        }
    }
    [pscustomobject]@{ Dir = $dir; ExePath = $exePath; Note = $note }
}

function New-RuntimeContext {
    param([string]$ExeDir = '', [string]$Exe = '')
    $info = Resolve-ExeInfo $ExeDir $Exe
    $root = $null
    try { $root = Get-ParentDir $info.Dir } catch { }
    [pscustomobject]@{
        ExeDir = $info.Dir
        ExePath = $info.ExePath
        ExeNote = $info.Note
        Root = $root
        ExeKnown = [bool]$info.ExePath
        Homes = (Get-HomeDirs)
    }
}

# ----------------------------------------------------------------------------------------------------------------
# File checks

function Format-Size {
    param([long]$Bytes)
    if ($Bytes -ge 1MB) { return ('{0:N1} MB' -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ('{0:N0} KB' -f ($Bytes / 1KB)) }
    return ("$Bytes bytes")
}

function Open-ShareRead {
    param([string]$Path)
    [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
}

function Get-Sha256 {
    param([string]$Path)
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $fs = Open-ShareRead $Path
        try { $bytes = $sha.ComputeHash($fs) } finally { $fs.Dispose() }
    } finally { $sha.Dispose() }
    ([BitConverter]::ToString($bytes) -replace '-', '').ToUpperInvariant()
}

# Get-Sha256 with a few retries (an antivirus scanner may hold a fresh file for a moment).
function Get-Sha256Retry {
    param([string]$Path)
    for ($i = 0; $i -lt 6; $i++) {
        try { return (Get-Sha256 $Path) } catch {
            if ($i -eq 5) { throw }
            Start-Sleep -Milliseconds 500
        }
    }
}

# $null if the file is a 64-bit PE image (MZ, PE\0\0, machine AMD64), else why not.
function Test-PeFile {
    param([string]$Path)
    try {
        $fs = Open-ShareRead $Path
        try {
            if ($fs.Length -lt 0x80) { return 'too short to be a program file' }
            $buf = New-Object byte[] 64
            [void]$fs.Read($buf, 0, 64)
            if ($buf[0] -ne 0x4D -or $buf[1] -ne 0x5A) { return 'not a Windows program file (no MZ header)' }
            $at = [BitConverter]::ToUInt32($buf, 0x3C)
            if ($at -gt ($fs.Length - 8)) { return 'not a Windows program file (bad PE offset)' }
            [void]$fs.Seek([long]$at, [IO.SeekOrigin]::Begin)
            $pe = New-Object byte[] 6
            [void]$fs.Read($pe, 0, 6)
            if ($pe[0] -ne 0x50 -or $pe[1] -ne 0x45 -or $pe[2] -ne 0 -or $pe[3] -ne 0) { return 'not a Windows program file (no PE header)' }
            $machine = [BitConverter]::ToUInt16($pe, 4)
            if ($machine -ne 0x8664) { return ('not a 64-bit (x64) file (machine 0x{0:X4})' -f $machine) }
            return $null
        } finally { $fs.Dispose() }
    } catch { return ('cannot be read: ' + $_.Exception.Message) }
}

# The Agility SDK version of a D3D12Core.dll the way agility.rs reads it: the first VS_FIXEDFILEINFO
# (signature 0xFEEF04BD) in the file; its file version is 1.<sdk>.<patch>.0. Returns $null when there is none or it
# is no 1.6xx version; else an object with Sdk (e.g. 620) and Text ("1.620.2.0").
function Get-AgilityVersion {
    param([string]$Path)
    try {
        $bytes = [IO.File]::ReadAllBytes($Path)
    } catch {
        try {
            $fs = Open-ShareRead $Path
            try { $bytes = New-Object byte[] $fs.Length; [void]$fs.Read($bytes, 0, $bytes.Length) } finally { $fs.Dispose() }
        } catch { return $null }
    }
    $text = [Text.Encoding]::GetEncoding(28591).GetString($bytes)
    $needle = [string]::new([char[]]@([char]0xBD, [char]0x04, [char]0xEF, [char]0xFE))
    $at = $text.IndexOf($needle, [StringComparison]::Ordinal)
    if ($at -lt 0 -or ($at + 16) -gt $bytes.Length) { return $null }
    $ms = [BitConverter]::ToUInt32($bytes, $at + 8)
    $ls = [BitConverter]::ToUInt32($bytes, $at + 12)
    $major = [int]($ms -shr 16)
    $minor = [int]($ms -band 0xFFFF)
    if ($major -ne 1 -or $minor -lt 600) { return $null }
    [pscustomobject]@{
        Sdk = $minor
        Text = ('{0}.{1}.{2}.{3}' -f $major, $minor, ([int]($ls -shr 16)), ([int]($ls -band 0xFFFF)))
    }
}

# $null if the file carries a valid Authenticode signature whose signer matches $Pattern (a regex on the subject),
# else why not. $Vendor is a name for the message. Skipped (null) with -SkipSignatureCheck.
function Test-VendorSignature {
    param([string]$Path, [string]$Pattern, [string]$Vendor)
    if ($script:FetchNoSig) { return $null }
    try {
        $fi = Get-Item -LiteralPath $Path -Force
        $key = '{0}|{1}|{2}|{3}' -f $fi.FullName.ToLowerInvariant(), $fi.Length, $fi.LastWriteTimeUtc.Ticks, $Pattern
        if ($script:SigCache.ContainsKey($key)) { return $script:SigCache[$key] }
        $sig = Get-AuthenticodeSignature -LiteralPath $Path
        $who = ''
        if ($sig.SignerCertificate) { $who = $sig.SignerCertificate.Subject }
        $result = $null
        if ($sig.Status -ne 'Valid') {
            $result = "not validly signed ($($sig.Status))"
        } elseif ($who -notmatch $Pattern) {
            $result = "signed by someone else than $Vendor ($who)"
        }
        $script:SigCache[$key] = $result
        return $result
    } catch { return ('signature cannot be checked: ' + $_.Exception.Message) }
}

# $null if a runtime file is good, else the reason it is not. $Kind: nvidia | amd | microsoft | agility | pe.
function Test-RuntimeFile {
    param([string]$Path, [string]$Kind)
    try {
        $fi = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    } catch { return ('cannot be read: ' + $_.Exception.Message) }
    if ($fi.Length -le 0) { return 'is empty (0 bytes)' }
    $pe = Test-PeFile $Path
    if ($pe) { return $pe }
    switch ($Kind) {
        'nvidia' { return (Test-VendorSignature $Path 'NVIDIA' 'NVIDIA') }
        'amd' { return (Test-VendorSignature $Path 'Advanced Micro Devices' 'AMD') }
        'microsoft' { return (Test-VendorSignature $Path '^CN=Microsoft (Corporation|Windows)' 'Microsoft') }
        'agility' {
            $sig = Test-VendorSignature $Path '^CN=Microsoft (Corporation|Windows)' 'Microsoft'
            if ($sig) { return $sig }
            $v = Get-AgilityVersion $Path
            if (-not $v) { return 'is no Direct3D 12 Agility SDK runtime (no 1.6xx file version)' }
            if ($v.Sdk -lt $script:AgilityRequired) {
                return ("is Agility SDK $($v.Text) but 1.$($script:AgilityRequired) is expected")
            }
            return $null
        }
        default { return $null }
    }
}

# ----------------------------------------------------------------------------------------------------------------
# GPU

# The video adapters: Name, Vendor (nvidia | amd | intel | microsoft | other | unknown).
function Get-GpuInfo {
    $names = @()
    $fake = $env:REBAR_RUNTIMES_GPU
    if ($fake) {
        if ($fake.Trim() -ieq 'unknown') { return , @() }
        foreach ($n in ($fake -split '\|')) { if ($n.Trim()) { $names += [pscustomobject]@{ Name = $n.Trim(); Pnp = '' } } }
    } else {
        $items = $null
        try { $items = @(Get-CimInstance -ClassName Win32_VideoController -ErrorAction Stop) } catch {
            try { $items = @(Get-WmiObject -Class Win32_VideoController -ErrorAction Stop) } catch { $items = $null }
        }
        if ($items) { foreach ($i in $items) { $names += [pscustomobject]@{ Name = [string]$i.Name; Pnp = [string]$i.PNPDeviceID } } }
    }
    $out = @()
    foreach ($n in $names) {
        $vendor = 'unknown'
        $pnp = $n.Pnp.ToUpperInvariant()
        if ($pnp -match 'VEN_10DE') { $vendor = 'nvidia' }
        elseif ($pnp -match 'VEN_(1002|1022)') { $vendor = 'amd' }
        elseif ($pnp -match 'VEN_8086') { $vendor = 'intel' }
        elseif ($pnp -match 'VEN_(1414|5143)') { $vendor = 'microsoft' }
        elseif ($n.Name -match 'NVIDIA|GeForce|Quadro|TITAN') { $vendor = 'nvidia' }
        elseif ($n.Name -match 'AMD|Radeon|ATI ') { $vendor = 'amd' }
        elseif ($n.Name -match 'Intel') { $vendor = 'intel' }
        elseif ($n.Name -match 'Microsoft|Hyper-V|Qualcomm') { $vendor = 'microsoft' }
        $out += [pscustomobject]@{ Name = $n.Name; Vendor = $vendor }
    }
    , @($out)
}

# mfg.rs's classify_adapter_description for the names of NVIDIA adapters: ada | blackwell | ampereturing | other.
function Get-NvidiaArch {
    param([string]$Name)
    $u = $Name.ToUpperInvariant()
    $hasAda = @($u -split '[^A-Z0-9]+' | Where-Object { $_ -eq 'ADA' }).Count -gt 0
    if ($hasAda -or $u.Contains('L40') -or ($u.Contains('RTX 40') -and -not $u.Contains('QUADRO'))) { return 'ada' }
    if (($u.Contains('RTX 50') -and -not $u.Contains('QUADRO')) -or $u.Contains('BLACKWELL')) { return 'blackwell' }
    if ($u.Contains('RTX 30') -or $u.Contains('RTX 20') -or $u.Contains('RTX A') -or $u.Contains('QUADRO RTX') -or $u.Contains('TITAN RTX')) { return 'ampereturing' }
    'other'
}

# What the PC's adapters say about the NVIDIA-only runtimes.
#   Rtx:             'yes' | 'no' | 'unsure' (any GeForce RTX / Ada / Blackwell / L40)
#   Blackwell:       'yes' | 'no' | 'unsure' (RTX 50 / Blackwell: native MFG + NVIDIA-signed DLSS 5 NR)
#   PreBlackwellRtx: 'yes' | 'no' | 'unsure' (RTX 20/30/40: Universal MFG-Unlocker + unsigned openNR)
#   Ampere:          'yes' | 'no' | 'unsure' (RTX 20/30: DLSS INT8 Accelerator)
# Conservative: 'no' only when every adapter is known not to match.
function Get-NvidiaNeed {
    $gpus = Get-GpuInfo
    $r = [pscustomobject]@{ Rtx = 'unsure'; Blackwell = 'unsure'; PreBlackwellRtx = 'unsure'; Ampere = 'unsure'; Names = '' }
    if (-not $gpus -or @($gpus).Count -eq 0) { return $r }
    $r.Names = (@($gpus | ForEach-Object { $_.Name }) -join '; ')
    $anyRtx = $false
    $anyUnsure = $false
    $anyBlackwell = $false
    $anyPreBlackwell = $false
    $anyAmpere = $false
    $allKnownArch = $true
    foreach ($g in $gpus) {
        if ($g.Vendor -eq 'nvidia') {
            if ($g.Name -match 'RTX|L40|TITAN V|Blackwell|\bADA\b') {
                $anyRtx = $true
                $arch = Get-NvidiaArch $g.Name
                if ($arch -eq 'blackwell') { $anyBlackwell = $true }
                elseif ($arch -eq 'ada') { $anyPreBlackwell = $true }
                elseif ($arch -eq 'ampereturing') { $anyPreBlackwell = $true; $anyAmpere = $true }
                else { $allKnownArch = $false; $anyUnsure = $true }
            } elseif ($g.Name -match 'GTX|GeForce (GT|MX|[0-9])|\bMX[0-9]|\bGT [0-9]') {
                # a GeForce without RTX hardware: no DLSS
            } else { $anyUnsure = $true }
        } elseif ($g.Vendor -in @('amd', 'intel', 'microsoft')) {
            # a known other vendor
        } else { $anyUnsure = $true }
    }
    if ($anyRtx) { $r.Rtx = 'yes' } elseif ($anyUnsure) { $r.Rtx = 'unsure' } else { $r.Rtx = 'no' }
    if ($anyBlackwell) { $r.Blackwell = 'yes' } elseif ($anyUnsure -or -not $allKnownArch) { $r.Blackwell = 'unsure' } else { $r.Blackwell = 'no' }
    if ($anyPreBlackwell) { $r.PreBlackwellRtx = 'yes' } elseif ($anyUnsure -or -not $allKnownArch) { $r.PreBlackwellRtx = 'unsure' } else { $r.PreBlackwellRtx = 'no' }
    if ($anyAmpere) { $r.Ampere = 'yes' } elseif ($anyUnsure -or -not $allKnownArch) { $r.Ampere = 'unsure' } else { $r.Ampere = 'no' }
    $r
}

# ----------------------------------------------------------------------------------------------------------------
# What each runtime is, where rebar.exe looks, and the presence check

function New-Cand {
    param([string]$Dir, [string]$Label, [bool]$Effective = $true, [string]$Var = '', [bool]$Dedicated = $true)
    [pscustomobject]@{ Dir = $Dir; Label = $Label; Effective = $Effective; Var = $Var; Dedicated = $Dedicated }
}

function Add-Cand {
    param($List, $Cand)
    if (-not $Cand.Dir) { return }
    foreach ($c in $List) { if ($c.Dir -ieq $Cand.Dir) { return } }
    [void]$List.Add($Cand)
}

# The files each runtime needs: Name, Kind (for Test-RuntimeFile), Cost (what is lost without it, from the docs).
function Get-RuntimeFiles {
    param([string]$Id)
    switch ($Id) {
        'd3d12' { return @(
            @{ Name = 'D3D12Core.dll'; Kind = 'agility'; Needed = $true })
        }
        'sdl' { return @(
            @{ Name = 'SDL3.dll'; Kind = 'pe'; Needed = $true })
        }
        'dlss' { return @(
            @{ Name = 'nvngx_dlss.dll'; Kind = 'nvidia'; Needed = $true },
            @{ Name = 'nvngx_dlssg.dll'; Kind = 'nvidia'; Needed = $true })
        }
        'dlss-rr' { return @(
            @{ Name = 'nvngx_dlssd.dll'; Kind = 'nvidia'; Needed = $true })
        }
        'dlss-latewarp' { return @(
            @{ Name = 'nvngx_latewarp.dll'; Kind = 'nvidia'; Needed = $true })
        }
        'dlss-nr' { return @(
            @{ Name = 'nvngx_dlssnr.dll'; Kind = 'nvidia'; Needed = $true })
        }
        'dlss-nr-compat' { return @(
            @{ Name = 'nvngx_dlssnr.dll'; Kind = 'pe'; Needed = $true })
        }
        'dlss-int8' { return @(
            @{ Name = 'dlssg_sm86.dll'; Kind = 'pe'; Needed = $true },
            @{ Name = 'dlssg_sm86\backend\sm86_backend.dll'; Kind = 'pe'; Needed = $true },
            @{ Name = 'dlssg_sm86\kernels\fg_kernels.dll'; Kind = 'pe'; Needed = $true },
            @{ Name = 'dlssg_sm86\runtime\nvngx_dlssg.dll'; Kind = 'pe'; Needed = $true },
            @{ Name = 'dlssg_sm86\sr\nvngx_dlss.dll'; Kind = 'pe'; Needed = $true },
            @{ Name = 'dlssg_sm86\sr\sr_kernels.dll'; Kind = 'pe'; Needed = $true },
            @{ Name = 'dlssg_sm86\rr\nvngx_dlssd.dll'; Kind = 'pe'; Needed = $true },
            @{ Name = 'dlssg_sm86\rr\rr_kernels.dll'; Kind = 'pe'; Needed = $true })
        }
        'streamline' { return @(
            @{ Name = 'sl.interposer.dll'; Kind = 'nvidia'; Needed = $true },
            @{ Name = 'sl.common.dll'; Kind = 'nvidia'; Needed = $true },
            @{ Name = 'sl.dlss_g.dll'; Kind = 'nvidia'; Needed = $true },
            @{ Name = 'sl.reflex.dll'; Kind = 'nvidia'; Needed = $true },
            @{ Name = 'sl.pcl.dll'; Kind = 'nvidia'; Needed = $true })
        }
        'fsr' { return @(
            @{ Name = 'amd_fidelityfx_loader_dx12.dll'; Kind = 'amd'; Needed = $true },
            @{ Name = 'amd_fidelityfx_upscaler_dx12.dll'; Kind = 'amd'; Needed = $true },
            @{ Name = 'amd_fidelityfx_framegeneration_dx12.dll'; Kind = 'amd'; Needed = $true })
        }
        'xess' { return @(
            @{ Name = 'libxess.dll'; Kind = 'pe'; Needed = $true },
            @{ Name = 'libxess_fg.dll'; Kind = 'pe'; Needed = $true },
            @{ Name = 'libxell.dll'; Kind = 'pe'; Needed = $true })
        }
        default { return @() }
    }
}

# The folders rebar.exe (and, marked not Effective, the places a launcher can point it at) holds a runtime in, best first.
function Get-RuntimeCandidates {
    param([string]$Id, $Ctx)
    $list = New-Object System.Collections.ArrayList
    $exe = $Ctx.ExeDir
    $bases = @($exe)
    if (-not $Ctx.ExeKnown -and $exe) { $bases += (Join-P $exe 'bin') }
    $homes = @($Ctx.Homes)
    switch ($Id) {
        'd3d12' {
            # apps/rebar/src/agility.rs: only D3D12\D3D12Core.dll beside the program, no switch.
            foreach ($b in $bases) { Add-Cand $list (New-Cand (Join-P $b 'D3D12') 'beside rebar.exe (D3D12\)' $true '') }
        }
        'sdl' {
            # SDL3.dll beside rebar.exe, or in REBAR_SDL_PATH / %LOCALAPPDATA%\rebar\sdl.
            $envSdl = Get-EnvPath 'REBAR_SDL_PATH'
            if ($envSdl) { Add-Cand $list (New-Cand $envSdl 'REBAR_SDL_PATH' $true 'REBAR_SDL_PATH') }
            foreach ($b in $bases) { Add-Cand $list (New-Cand $b 'beside rebar.exe' ($envSdl -eq $null) 'REBAR_SDL_PATH') }
            foreach ($h in $homes) { Add-Cand $list (New-Cand (Join-P $h 'sdl') "$h\sdl" $false 'REBAR_SDL_PATH') }
        }
        'dlss' {
            # crates/rebar-gpu/src/dlss.rs model_folder: REBAR_DLSS_PATH, else dlss\ beside the exe; NGX also looks in
            # the program's own folder.
            $env1 = Get-EnvPath 'REBAR_DLSS_PATH'
            if ($env1) { Add-Cand $list (New-Cand $env1 'REBAR_DLSS_PATH' $true 'REBAR_DLSS_PATH') }
            foreach ($b in $bases) { Add-Cand $list (New-Cand (Join-P $b 'dlss') 'beside rebar.exe (dlss\)' ($env1 -eq $null) 'REBAR_DLSS_PATH') }
            foreach ($b in $bases) { Add-Cand $list (New-Cand $b "rebar.exe's own folder" ($env1 -eq $null) '' $false) }
            foreach ($h in $homes) { Add-Cand $list (New-Cand (Join-P $h 'dlss') "$h\dlss" $false 'REBAR_DLSS_PATH') }
        }
        'dlss-rr' {
            # crates/rebar-gpu/src/rr.rs: nvngx_dlssd.dll in REBAR_DLSS_PATH or dlss\ beside rebar.exe.
            $env1 = Get-EnvPath 'REBAR_DLSS_PATH'
            if ($env1) { Add-Cand $list (New-Cand $env1 'REBAR_DLSS_PATH' $true 'REBAR_DLSS_PATH') }
            foreach ($b in $bases) { Add-Cand $list (New-Cand (Join-P $b 'dlss') 'beside rebar.exe (dlss\)' ($env1 -eq $null) 'REBAR_DLSS_PATH') }
            foreach ($h in $homes) { Add-Cand $list (New-Cand (Join-P $h 'dlss') "$h\dlss" $false 'REBAR_DLSS_PATH') }
        }
        'dlss-latewarp' {
            # crates/rebar-gpu/src/framewarp.rs: REBAR_LATEWARP_PATH, REBAR_DLSS_PATH, REBAR_STREAMLINE_DIR, or dlss\.
            $envL = Get-EnvPath 'REBAR_LATEWARP_PATH'
            if ($envL) { Add-Cand $list (New-Cand $envL 'REBAR_LATEWARP_PATH' $true 'REBAR_LATEWARP_PATH') }
            $envD = Get-EnvPath 'REBAR_DLSS_PATH'
            if ($envD) { Add-Cand $list (New-Cand $envD 'REBAR_DLSS_PATH' ($envL -eq $null) 'REBAR_DLSS_PATH') }
            foreach ($b in $bases) { Add-Cand $list (New-Cand (Join-P $b 'dlss') 'beside rebar.exe (dlss\)' ($envL -eq $null -and $envD -eq $null) 'REBAR_LATEWARP_PATH') }
            foreach ($h in $homes) { Add-Cand $list (New-Cand (Join-P $h 'dlss') "$h\dlss" $false 'REBAR_LATEWARP_PATH') }
        }
        'dlss-nr' {
            # crates/rebar-gpu/src/dlss/nr/runtime.rs: NVIDIA-signed nvngx_dlssnr.dll in dlss\ (RTX 50).
            $env1 = Get-EnvPath 'REBAR_DLSS_PATH'
            if ($env1) { Add-Cand $list (New-Cand $env1 'REBAR_DLSS_PATH' $true 'REBAR_DLSS_PATH') }
            foreach ($b in $bases) { Add-Cand $list (New-Cand (Join-P $b 'dlss') 'beside rebar.exe (dlss\)' ($env1 -eq $null) 'REBAR_DLSS_PATH') }
            foreach ($h in $homes) { Add-Cand $list (New-Cand (Join-P $h 'dlss') "$h\dlss" $false 'REBAR_DLSS_PATH') }
        }
        'dlss-nr-compat' {
            # crates/rebar-gpu/src/dlss/nr/runtime.rs: hardcoded program.join("dlss-nr-compat"), NEVER dlss\.
            foreach ($b in $bases) { Add-Cand $list (New-Cand (Join-P $b 'dlss-nr-compat') 'beside rebar.exe (dlss-nr-compat\)' $true '') }
        }
        'dlss-int8' {
            # crates/rebar-gpu/src/streamline.rs: REBAR_DLSS_INT8_DIR, else dlss-int8\ beside rebar.exe.
            $envI = Get-EnvPath 'REBAR_DLSS_INT8_DIR'
            if ($envI) { Add-Cand $list (New-Cand $envI 'REBAR_DLSS_INT8_DIR' $true 'REBAR_DLSS_INT8_DIR') }
            foreach ($b in $bases) { Add-Cand $list (New-Cand (Join-P $b 'dlss-int8') 'beside rebar.exe (dlss-int8\)' ($envI -eq $null) 'REBAR_DLSS_INT8_DIR') }
            foreach ($h in $homes) { Add-Cand $list (New-Cand (Join-P $h 'dlss-int8') "$h\dlss-int8" $false 'REBAR_DLSS_INT8_DIR') }
        }
        'streamline' {
            # crates/rebar-gpu/src/streamline.rs: REBAR_STREAMLINE_DIR (alone), else the first of <exe>\streamline,
            # <exe>\dlss, REBAR_DLSS_PATH holding sl.interposer.dll.
            $envS = Get-EnvPath 'REBAR_STREAMLINE_DIR'
            if ($envS) { Add-Cand $list (New-Cand $envS 'REBAR_STREAMLINE_DIR' $true 'REBAR_STREAMLINE_DIR') }
            foreach ($b in $bases) { Add-Cand $list (New-Cand (Join-P $b 'streamline') 'beside rebar.exe (streamline\)' ($envS -eq $null) 'REBAR_STREAMLINE_DIR') }
            foreach ($b in $bases) { Add-Cand $list (New-Cand (Join-P $b 'dlss') 'beside rebar.exe (dlss\)' ($envS -eq $null) 'REBAR_STREAMLINE_DIR') }
            $envD = Get-EnvPath 'REBAR_DLSS_PATH'
            if ($envD) { Add-Cand $list (New-Cand $envD 'REBAR_DLSS_PATH' ($envS -eq $null) 'REBAR_STREAMLINE_DIR') }
            foreach ($h in $homes) {
                Add-Cand $list (New-Cand (Join-P $h 'streamline') "$h\streamline" $false 'REBAR_STREAMLINE_DIR')
                Add-Cand $list (New-Cand (Join-P $h 'dlss') "$h\dlss" $false 'REBAR_STREAMLINE_DIR')
            }
        }
        'fsr' {
            # crates/rebar-gpu/src/ffx.rs library_path: REBAR_FSR_PATH (alone), else fsr\ beside the exe.
            $envF = Get-EnvPath 'REBAR_FSR_PATH'
            if ($envF) { Add-Cand $list (New-Cand $envF 'REBAR_FSR_PATH' $true 'REBAR_FSR_PATH') }
            foreach ($b in $bases) { Add-Cand $list (New-Cand (Join-P $b 'fsr') 'beside rebar.exe (fsr\)' ($envF -eq $null) 'REBAR_FSR_PATH') }
            foreach ($h in $homes) { Add-Cand $list (New-Cand (Join-P $h 'fsr') "$h\fsr" $false 'REBAR_FSR_PATH') }
        }
        'xess' {
            # crates/rebar-gpu/src/xess.rs & xefg.rs: REBAR_XESS_PATH, else xess\ beside rebar.exe.
            $envX = Get-EnvPath 'REBAR_XESS_PATH'
            if ($envX) { Add-Cand $list (New-Cand $envX 'REBAR_XESS_PATH' $true 'REBAR_XESS_PATH') }
            foreach ($b in $bases) { Add-Cand $list (New-Cand (Join-P $b 'xess') 'beside rebar.exe (xess\)' ($envX -eq $null) 'REBAR_XESS_PATH') }
            foreach ($h in $homes) { Add-Cand $list (New-Cand (Join-P $h 'xess') "$h\xess" $false 'REBAR_XESS_PATH') }
        }
        'mfg' {
            # crates/rebar-gpu/src/streamline.rs: REBAR_MFG_UNLOCKER=<path to MFGUnlocker.dll> (launchers auto-wire
            # <exe>\mfg, <root>\mfg, %LOCALAPPDATA%\rebar\{mfg,mfg-unlocker}).
            foreach ($b in $bases) {
                Add-Cand $list (New-Cand (Join-P $b 'mfg') 'beside rebar.exe (mfg\)' $true 'REBAR_MFG_UNLOCKER')
                $root = Get-ParentDir $b
                if ($root) { Add-Cand $list (New-Cand (Join-P $root 'mfg') "$root\mfg" $true 'REBAR_MFG_UNLOCKER') }
            }
            $local = Get-EnvPath 'LOCALAPPDATA'
            if ($local) {
                Add-Cand $list (New-Cand (Join-P $local 'rebar\mfg') '%LOCALAPPDATA%\rebar\mfg' $true 'REBAR_MFG_UNLOCKER')
                Add-Cand $list (New-Cand (Join-P $local 'rebar\mfg-unlocker') '%LOCALAPPDATA%\rebar\mfg-unlocker' $true 'REBAR_MFG_UNLOCKER')
            }
            foreach ($b in $bases) {
                Add-Cand $list (New-Cand (Join-P $b 'mfg-unlocker') 'beside rebar.exe (mfg-unlocker\)' $false 'REBAR_MFG_UNLOCKER')
                $root = Get-ParentDir $b
                if ($root) { Add-Cand $list (New-Cand (Join-P $root 'mfg-unlocker') "$root\mfg-unlocker" $false 'REBAR_MFG_UNLOCKER') }
            }
            foreach ($h in $homes) {
                Add-Cand $list (New-Cand (Join-P $h 'mfg') "$h\mfg" $false 'REBAR_MFG_UNLOCKER')
                Add-Cand $list (New-Cand (Join-P $h 'mfg-unlocker') "$h\mfg-unlocker" $false 'REBAR_MFG_UNLOCKER')
            }
            foreach ($b in $bases) { Add-Cand $list (New-Cand $b "rebar.exe's own folder (winmm.dll proxy)" $true '' $false) }
        }
    }
    , @($list)
}

# Looks at one folder for the files of a runtime. Present / Missing / Invalid (name, reason) lists.
function Test-RuntimeFolder {
    param([string]$Dir, [string]$Id)
    $present = @(); $missing = @(); $invalid = @()
    foreach ($f in (Get-RuntimeFiles $Id)) {
        $p = Join-P $Dir $f.Name
        if (-not (Test-File $p)) { $missing += $f.Name; continue }
        $why = Test-RuntimeFile $p $f.Kind
        if ($why) { $invalid += [pscustomobject]@{ Name = $f.Name; Why = $why } } else { $present += $f.Name }
    }
    [pscustomobject]@{ Dir = $Dir; Present = $present; Missing = $missing; Invalid = $invalid }
}

# The MFG Unlocker file in a folder: winmm.dll or MFGUnlocker.dll (the first that exists).
function Find-MfgFile {
    param([string]$Dir, [bool]$ExeFolder = $false)
    $names = @('winmm.dll', 'MFGUnlocker.dll')
    if ($ExeFolder) { $names = @('winmm.dll') }
    foreach ($n in $names) {
        $p = Join-P $Dir $n
        if (Test-File $p) { return $p }
    }
    $null
}

function New-State {
    param([string]$Id, [string]$State, [string]$Where, [string]$Detail)
    [pscustomobject]@{
        Id = $Id; State = $State; Where = $Where; Detail = ($Detail -replace '[\t\r\n]+', ' ')
        Missing = @(); Folder = ''; Dedicated = $true; Effective = $true; Var = ''
    }
}

# One line of advice when a runtime was found where rebar.exe does not look by itself.
function Get-UseNote {
    param($Cand, [string]$Dir, [string]$VarValue)
    if ($Cand.Effective) { return '' }
    if ($Cand.Var) {
        $now = [Environment]::GetEnvironmentVariable($Cand.Var)
        if ($now -and $now.Trim()) {
            return " NOTE: $($Cand.Var) is set to '$now', so rebar.exe will not look in $Dir; set it to $Dir."
        }
        return " NOTE: rebar.exe only uses it with $($Cand.Var)=$Dir (the launchers set it)."
    }
    ' NOTE: rebar.exe does not look there by itself.'
}

$script:CostText = @{
    d3d12 = "Without D3D12\D3D12Core.dll beside rebar.exe the loader's runtime is Windows' own Direct3D 12 (buffer views then fall back to by-element; no ID3D12Device15; see REBAR_AGILITY)."
    sdl = "Without SDL3.dll beside rebar.exe, DualSense and extended controller support via SDL3 (REBAR_DS_SDL) is unavailable."
    dlss = "Without nvngx_dlss.dll / nvngx_dlssg.dll in the DLSS model folder NGX has no DLSS models there: REBAR_UPSCALER falls back to FSR where ready, else the title's own upscaler; DLSS frame generation is not offered."
    'dlss-rr' = "Without nvngx_dlssd.dll in the DLSS folder, NVIDIA DLSS Ray Reconstruction (REBAR_RR) is unavailable."
    'dlss-latewarp' = "Without nvngx_latewarp.dll in the DLSS folder, NVIDIA Reflex 2 Frame Warp (frame_warp) is unavailable."
    'dlss-nr' = "Without NVIDIA-signed nvngx_dlssnr.dll in dlss\, DLSS 5 Neural Rendering (neural_rendering) is unavailable on RTX 50 cards."
    'dlss-nr-compat' = "Without nvngx_dlssnr.dll in dlss-nr-compat\ beside rebar.exe, DLSS 5 Neural Rendering (openNR) is unavailable on RTX 20/30/40 cards."
    'dlss-int8' = "Without dlss-int8\ (dlssg_sm86.dll and its backend DLLs), DLSS INT8 Acceleration (REBAR_DLSS_INT8) for RTX 20/30 cards is unavailable."
    streamline = "Without NVIDIA Streamline (sl.interposer.dll and plugins), DLSS Frame Generation and Universal MFG-Unlocker are unavailable."
    fsr = "Without amd_fidelityfx_loader_dx12.dll and its effect DLLs in the FSR folder (REBAR_FSR_PATH, or fsr\ beside rebar.exe) FSR upscaling and FSR frame generation are unavailable."
    xess = "Without Intel XeSS 3.0.2 (libxess.dll, libxess_fg.dll, libxell.dll) in xess\ (REBAR_XESS_PATH), Intel XeSS upscaling and XeSS Frame Generation (REBAR_XESS_FG) are unavailable."
    mfg = "Without Universal MFG-Unlocker (MFGUnlocker.dll), RTX 20/30/40 cards cannot unlock Multi Frame Generation (3x-6x on RTX 40, 2x-6x on RTX 20/30); RTX 50 cards have native Blackwell MFG."
}

# The state of any runtime id (d3d12, sdl, dlss, dlss-rr, dlss-latewarp, dlss-nr, dlss-nr-compat, dlss-int8,
# streamline, fsr, xess, mfg). Returns: Id, State (OK | MISSING | PARTIAL | INVALID | NOTNEEDED), Where, Detail,
# Missing, Folder, Dedicated, Effective, Var.
function Get-RuntimeState {
    param([string]$Id, $Ctx)
    if ($Id -eq 'mfg') { return (Get-MfgState $Ctx) }

    # NOTNEEDED for GPU-specific NVIDIA runtimes, only when sure; files that are there still count as OK.
    $notNeeded = $null
    if ($Id -in @('dlss', 'streamline', 'dlss-rr', 'dlss-latewarp')) {
        $need = Get-NvidiaNeed
        if ($need.Rtx -eq 'no') {
            $notNeeded = New-State $Id 'NOTNEEDED' '-' ("No NVIDIA RTX GPU in this PC ($($need.Names)): $Id needs an RTX card.")
        }
    } elseif ($Id -eq 'dlss-nr') {
        $need = Get-NvidiaNeed
        if ($need.Blackwell -eq 'no') {
            if ($need.Rtx -eq 'yes') {
                $notNeeded = New-State $Id 'NOTNEEDED' '-' ("This PC's NVIDIA RTX GPU ($($need.Names)) is RTX 20/30/40: use dlss-nr-compat (openNR) instead of the RTX 50 signed package.")
            } else {
                $notNeeded = New-State $Id 'NOTNEEDED' '-' ("No NVIDIA RTX 50 (Blackwell) GPU in this PC ($($need.Names)): dlss-nr needs RTX 50.")
            }
        }
    } elseif ($Id -eq 'dlss-nr-compat') {
        $need = Get-NvidiaNeed
        if ($need.PreBlackwellRtx -eq 'no') {
            if ($need.Blackwell -eq 'yes') {
                $notNeeded = New-State $Id 'NOTNEEDED' '-' ("This PC's NVIDIA RTX 50 GPU ($($need.Names)) uses NVIDIA-signed dlss-nr instead of dlss-nr-compat.")
            } else {
                $notNeeded = New-State $Id 'NOTNEEDED' '-' ("No NVIDIA RTX 20/30/40 GPU in this PC ($($need.Names)): dlss-nr-compat is for RTX 20/30/40.")
            }
        }
    } elseif ($Id -eq 'dlss-int8') {
        $need = Get-NvidiaNeed
        if ($need.Ampere -eq 'no') {
            if ($need.Rtx -eq 'yes') {
                $notNeeded = New-State $Id 'NOTNEEDED' '-' ("This PC's NVIDIA RTX GPU ($($need.Names)) is RTX 40/50: DLSS INT8 Accelerator is only for RTX 20/30 cards.")
            } else {
                $notNeeded = New-State $Id 'NOTNEEDED' '-' ("No NVIDIA RTX 20/30 GPU in this PC ($($need.Names)): DLSS INT8 Accelerator is for RTX 20/30 cards.")
            }
        }
    }

    $cands = Get-RuntimeCandidates $Id $Ctx
    $files = Get-RuntimeFiles $Id
    $reports = @()
    foreach ($c in $cands) {
        if (-not (Test-Dir $c.Dir)) { continue }
        $rep = Test-RuntimeFolder $c.Dir $Id
        $rep | Add-Member -NotePropertyName Cand -NotePropertyValue $c
        $reports += $rep
        if ($rep.Missing.Count -eq 0 -and $rep.Invalid.Count -eq 0) {
            # complete and good
            $detail = Get-OkDetail $Id $c.Dir
            $detail += (Get-UseNote $c $c.Dir '')
            $s = New-State $Id 'OK' $c.Dir $detail
            $s.Folder = $c.Dir; $s.Effective = $c.Effective; $s.Var = $c.Var
            return $s
        }
    }
    if ($notNeeded) { return $notNeeded }
    $default = $null
    foreach ($c in $cands) { if ($c.Dedicated) { $default = $c; break } }
    if (-not $default -and $cands.Count -gt 0) { $default = $cands[0] }
    $cost = $script:CostText[$Id]

    # INVALID beats PARTIAL beats MISSING
    $bad = @($reports | Where-Object { $_.Invalid.Count -gt 0 })
    if ($bad.Count -gt 0) {
        $rep = $bad[0]
        $why = (@($rep.Invalid | ForEach-Object { "$($_.Name) $($_.Why)" }) -join '; ')
        $s = New-State $Id 'INVALID' $rep.Dir ("$why (in $($rep.Dir)). $cost")
        $s.Missing = @(@($rep.Invalid | ForEach-Object { $_.Name }) + @($rep.Missing))
        $s.Folder = $rep.Dir; $s.Dedicated = $rep.Cand.Dedicated; $s.Effective = $rep.Cand.Effective; $s.Var = $rep.Cand.Var
        return $s
    }
    $part = @($reports | Where-Object { $_.Present.Count -gt 0 })
    if ($part.Count -gt 0) {
        $rep = $part[0]
        $s = New-State $Id 'PARTIAL' $rep.Dir ("Only part is there: missing $($rep.Missing -join ', ') (in $($rep.Dir)). $cost")
        $s.Missing = @($rep.Missing)
        $s.Folder = $rep.Dir; $s.Dedicated = $rep.Cand.Dedicated; $s.Effective = $rep.Cand.Effective; $s.Var = $rep.Cand.Var
        return $s
    }
    $where = '-'
    if ($default) { $where = $default.Dir }
    $s = New-State $Id 'MISSING' $where ("Not found (looked in: $(@($cands | ForEach-Object { $_.Dir }) -join ', ')). $cost")
    $s.Missing = @($files | ForEach-Object { $_.Name })
    if ($default) { $s.Folder = $default.Dir; $s.Effective = $default.Effective; $s.Var = $default.Var }
    $s
}

function Get-OkDetail {
    param([string]$Id, [string]$Dir)
    switch ($Id) {
        'd3d12' {
            $v = Get-AgilityVersion (Join-P $Dir 'D3D12Core.dll')
            $vt = 'unknown version'
            if ($v) { $vt = $v.Text }
            $sig = 'signed by Microsoft'
            if ($script:FetchNoSig) { $sig = 'signature not checked' }
            return "Direct3D 12 Agility SDK $vt (D3D12Core.dll), $sig."
        }
        'sdl' { return 'SDL3 3.4.20 present (SDL3.dll) for DualSense and controller input.' }
        'dlss' { return 'DLSS 310.9.16 and DLSS Frame Generation models present (nvngx_dlss.dll, nvngx_dlssg.dll).' }
        'dlss-rr' { return 'NVIDIA DLSS Ray Reconstruction 310.9.16 present (nvngx_dlssd.dll).' }
        'dlss-latewarp' { return 'NVIDIA Reflex 2 Frame Warp 310.7 present (nvngx_latewarp.dll).' }
        'dlss-nr' { return 'DLSS 5 Neural Rendering 310.9.16 (RTX 50 NVIDIA-signed) present (nvngx_dlssnr.dll).' }
        'dlss-nr-compat' { return 'DLSS 5 Neural Rendering 310.9.16 (RTX 20/30/40 openNR) present (dlss-nr-compat\nvngx_dlssnr.dll).' }
        'dlss-int8' { return 'DLSS INT8 Accelerator 0.4.3-bugfix2 present (dlssg_sm86.dll and backends) for RTX 20/30.' }
        'streamline' { return 'NVIDIA Streamline 2.14.16 present (sl.interposer.dll and its plugins) for DLSS Frame Generation and MFG Unlocker.' }
        'fsr' { return 'AMD FidelityFX 2.4.0 present (loader, upscaler, frame generation) for FSR upscaling and frame generation.' }
        'xess' { return 'Intel XeSS 3.0.2 present (libxess.dll, libxess_fg.dll, libxell.dll) for XeSS upscaling and frame generation.' }
    }
    ''
}

function Get-MfgState {
    param($Ctx)
    $cands = Get-RuntimeCandidates 'mfg' $Ctx
    $cost = $script:CostText['mfg']
    $badWhy = ''
    $badWhere = ''
    # Pure vodka uses REBAR_MFG_UNLOCKER=<path to DLL>; also accept legacy REBAR_MFG_UNLOCKER_DLL.
    $explicit = ''
    $explicitVar = ''
    $rawMfg = [Environment]::GetEnvironmentVariable('REBAR_MFG_UNLOCKER')
    if ($rawMfg -and $rawMfg.Trim() -and ($rawMfg.Trim() -notin @('0', '1', 'on', 'off', 'true', 'false', 'yes', 'no'))) {
        $explicit = $rawMfg.Trim()
        $explicitVar = 'REBAR_MFG_UNLOCKER'
    } else {
        $legacy = Get-EnvPath 'REBAR_MFG_UNLOCKER_DLL'
        if ($legacy) { $explicit = $legacy; $explicitVar = 'REBAR_MFG_UNLOCKER_DLL' }
    }
    if ($explicit) {
        if (Test-File $explicit) {
            $why = Test-PeFile $explicit
            if (-not $why -and (Get-Item -LiteralPath $explicit -Force).Length -le 0) { $why = 'is empty' }
            if (-not $why) {
                $s = New-State 'mfg' 'OK' (Get-ParentDir $explicit) "MFG Unlocker file $explicit ($explicitVar)."
                return $s
            }
            return (New-State 'mfg' 'INVALID' (Get-ParentDir $explicit) "$explicitVar=$explicit $why. $cost")
        }
        $s = New-State 'mfg' 'MISSING' (Get-ParentDir $explicit) "$explicitVar names $explicit, which does not exist (rebar.exe looks nowhere else then). $cost"
        $s.Missing = @('MFGUnlocker.dll')
        return $s
    }
    foreach ($c in $cands) {
        if (-not (Test-Dir $c.Dir)) { continue }
        $hit = Find-MfgFile $c.Dir (-not $c.Dedicated)
        if (-not $hit) { continue }
        $why = Test-PeFile $hit
        if (-not $why -and (Get-Item -LiteralPath $hit -Force).Length -le 0) { $why = 'is empty' }
        if ($why) { if (-not $badWhy) { $badWhy = "$hit $why"; $badWhere = $c.Dir }; continue }
        $d = "Universal MFG-Unlocker file $hit."
        $d += (Get-UseNote $c $c.Dir '')
        $s = New-State 'mfg' 'OK' $c.Dir $d
        $s.Folder = $c.Dir; $s.Effective = $c.Effective; $s.Var = $c.Var
        return $s
    }
    if ($badWhy) {
        $s = New-State 'mfg' 'INVALID' $badWhere "$badWhy. $cost"
        $s.Missing = @('MFGUnlocker.dll'); $s.Folder = $badWhere
        return $s
    }
    # Pure vodka: RTX 20, 30, and 40 all need Universal MFG-Unlocker (MFGUnlocker.dll); only RTX 50 has native MFG.
    $need = Get-NvidiaNeed
    if ($need.PreBlackwellRtx -eq 'no') {
        if ($need.Blackwell -eq 'yes') {
            return (New-State 'mfg' 'NOTNEEDED' '-' "This PC's NVIDIA RTX 50 GPU ($($need.Names)) supports native Blackwell Multi Frame Generation; Universal MFG-Unlocker is not needed.")
        }
        return (New-State 'mfg' 'NOTNEEDED' '-' "No NVIDIA RTX 20/30/40 GPU in this PC ($($need.Names)): Universal MFG-Unlocker is for Multi Frame Generation on RTX 20/30/40 cards.")
    }
    $default = $null
    foreach ($c in $cands) { if ($c.Dedicated) { $default = $c; break } }
    $where = '-'
    if ($default) { $where = $default.Dir }
    $s = New-State 'mfg' 'MISSING' $where ("Not found (looked in: $(@($cands | ForEach-Object { $_.Dir }) -join ', ')). $cost")
    $s.Missing = @('MFGUnlocker.dll')
    if ($default) { $s.Folder = $default.Dir; $s.Effective = $default.Effective }
    $s
}

# Compressed-model-free: the shader replacements (crates/rebar-gpu/src/shader_replace.rs folder()).
function Get-ShadersState {
    param($Ctx)
    $off = [Environment]::GetEnvironmentVariable('REBAR_SHADER_REPLACE')
    if ($off -and ($off.Trim() -in @('0', 'off', 'none'))) {
        return (New-State 'shaders' 'NOTNEEDED' '-' 'REBAR_SHADER_REPLACE=0: replacement shaders are switched off, every shader is the translation.')
    }
    $dirs = @()
    $env1 = Get-EnvPath 'REBAR_SHADER_REPLACE'
    if ($env1) { $dirs += $env1 }
    else {
        $exe = $Ctx.ExeDir
        if ($exe) {
            $dirs += (Join-P $exe 'shader-replace')
            $up = $null
            try { $up = Get-ParentDir (Get-ParentDir $exe) } catch { }
            if ($up) { $dirs += (Join-P $up 'shader-replace') }
        }
    }
    $cost = "Without it rebar.exe stops at start with 'no replacement shaders'. They are built by cargo and shipped in the release packages (...-FULL.zip), they cannot be fetched here."
    $emptyDir = $null
    foreach ($d in $dirs) {
        if (-not (Test-Dir $d)) { continue }
        $n = 0
        try { $n = @(Get-ChildItem -LiteralPath $d -Filter '*.dxil' -File -ErrorAction Stop).Count } catch { $n = 0 }
        if ($n -gt 0) { return (New-State 'shaders' 'OK' $d "$n replacement shaders (*.dxil).") }
        if (-not $emptyDir) { $emptyDir = $d }
    }
    if ($emptyDir) { return (New-State 'shaders' 'INVALID' $emptyDir "The folder $emptyDir holds no *.dxil files. $cost") }
    $where = '-'
    if ($dirs.Count -gt 0) { $where = $dirs[0] }
    New-State 'shaders' 'MISSING' $where ("Not found (looked in: $($dirs -join ', ')). $cost")
}

$script:RuntimeIds = @('d3d12', 'sdl', 'dlss', 'dlss-rr', 'dlss-latewarp', 'dlss-nr', 'dlss-nr-compat', 'dlss-int8', 'streamline', 'fsr', 'xess', 'mfg', 'shaders')

function Get-AllRuntimeStates {
    param($Ctx)
    $all = @()
    foreach ($id in $script:RuntimeIds) {
        if ($id -eq 'shaders') { $all += (Get-ShadersState $Ctx) } else { $all += (Get-RuntimeState $id $Ctx) }
    }
    , @($all)
}

# ----------------------------------------------------------------------------------------------------------------
# Disk, target, lock

function Add-NativeTypes {
    if (-not ('Rebar.FetchNative' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace Rebar {
    public static class FetchNative {
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        public static extern bool GetDiskFreeSpaceEx(string dir, out ulong avail, out ulong total, out ulong free);
    }
}
'@
    }
}

# Free bytes on the volume of $Dir (a folder, existing or not: the nearest existing parent is asked); -1 if unknown.
function Get-FreeBytes {
    param([string]$Dir)
    try {
        $d = $Dir
        while ($d -and -not (Test-Dir $d)) {
            $p = Get-ParentDir $d
            if (-not $p -or $p -eq $d) { break }
            $d = $p
        }
        if (-not $d) { return -1 }
        Add-NativeTypes
        $a = [uint64]0; $t = [uint64]0; $f = [uint64]0
        if ([Rebar.FetchNative]::GetDiskFreeSpaceEx($d, [ref]$a, [ref]$t, [ref]$f)) { return [long][Math]::Min([double]$a, [double][long]::MaxValue) }
    } catch { }
    -1
}

function Assert-FreeSpace {
    param([string]$Dir, [long]$Bytes)
    $env1 = $env:REBAR_FETCH_FAKE_FREE_BYTES
    $free = Get-FreeBytes $Dir
    if ($env1) { $fake = 0L; if ([long]::TryParse($env1, [ref]$fake)) { $free = $fake } }
    if ($free -ge 0 -and $free -lt $Bytes) {
        Stop-Fetch $script:ExitDisk ("Not enough disk space for {0}: about {1} are needed, {2} are free." -f $Dir, (Format-Size $Bytes), (Format-Size $free))
    }
}

# Creates the folder and proves a file can be written in it. Returns $null or the reason.
function Test-Writable {
    param([string]$Dir)
    try {
        if (-not (Test-Dir $Dir)) { New-Item -ItemType Directory -Force -Path $Dir -ErrorAction Stop | Out-Null }
        $probe = Join-P $Dir ('.rebar-write-test-' + [Guid]::NewGuid().ToString('N'))
        [IO.File]::WriteAllText($probe, 'x')
        Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
        return $null
    } catch { return $_.Exception.Message }
}

# One lock per target folder: a second instance waits for the first (REBAR_FETCH_LOCK_WAIT_S, default 120).
function Enter-FetchLock {
    param([string]$Dir)
    $wait = 120
    $w = 0
    if ($env:REBAR_FETCH_LOCK_WAIT_S -and [int]::TryParse($env:REBAR_FETCH_LOCK_WAIT_S, [ref]$w)) { $wait = $w }
    $path = Join-P $Dir '.rebar-fetch.lock'
    $deadline = (Get-Date).AddSeconds($wait)
    $told = $false
    while ($true) {
        try {
            $fs = New-Object IO.FileStream($path, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None, 4096, [IO.FileOptions]::DeleteOnClose)
            return $fs
        } catch [UnauthorizedAccessException] {
            Stop-Fetch $script:ExitTarget "Cannot write in ${Dir}: $($_.Exception.Message)"
        } catch [IO.IOException] {
            if ((Get-Date) -ge $deadline) {
                Stop-Fetch $script:ExitTarget "Another fetch into $Dir is still running (lock file $path) after $wait seconds. Wait for it, or delete the lock file if no other get-*.ps1 is running."
            }
            if (-not $told) { Write-Info "  Another fetch into $Dir is running; waiting for it (up to $wait s) ..."; $told = $true }
            Start-Sleep -Milliseconds 700
        }
    }
}

function Exit-FetchLock {
    param($Lock)
    if ($Lock) { try { $Lock.Dispose() } catch { } }
}

# ----------------------------------------------------------------------------------------------------------------
# Network

function Resolve-FetchUrl {
    param([string]$Url)
    $o = $env:REBAR_FETCH_BASE_OVERRIDE
    if ($o -and $o.Trim()) { return ($Url -replace '^https?://[^/]+', $o.Trim().TrimEnd('/')) }
    $Url
}

# Every network attempt goes through here first: traced, so a test can prove none was made.
function Use-Network {
    param([string]$Url)
    if ($env:REBAR_FETCH_TRACE) {
        try { Add-Content -LiteralPath $env:REBAR_FETCH_TRACE -Value ("{0} {1}" -f (Get-Date -Format 's'), $Url) -Encoding ASCII -ErrorAction Stop } catch { }
    }
    Write-FetchLog "GET $Url"
}

# The proxy to use for $Url: -Proxy, else the system's (Internet Options / WinHTTP), else none.
function Get-ProxyFor {
    param([string]$Url)
    if ($script:FetchProxy) { return $script:FetchProxy }
    try {
        $sp = [Net.WebRequest]::GetSystemWebProxy()
        $u = [Uri]$Url
        if ($sp -and -not $sp.IsBypassed($u)) {
            $p = $sp.GetProxy($u)
            if ($p -and $p.AbsoluteUri -ne $u.AbsoluteUri) { return $p.AbsoluteUri }
        }
    } catch { }
    ''
}

function Get-HttpStatus {
    param($Exception)
    $ex = $Exception
    while ($ex) {
        if ($ex -is [Net.WebException] -and $ex.Response) {
            try { return [int]$ex.Response.StatusCode } catch { }
        }
        $ex = $ex.InnerException
    }
    $null
}

# The error for an HTTP status or a transport failure: 404/410/400 mean "that file is not there": verification (4);
# the rest of the HTTP failures and every failure to talk to the server are network failures (3).
function New-HttpError {
    param([string]$Url, $Status, [string]$Detail)
    if ($Status -in @(400, 404, 410)) {
        return (New-FetchError $script:ExitVerify "The server has no file at $Url (HTTP $Status). The pinned version is no longer published there, or the address changed.")
    }
    if ($Status -in @(403, 429)) {
        return (New-FetchError $script:ExitNetwork "The server refused $Url (HTTP ${Status}: rate limit or block). Try again later, or use -Proxy.")
    }
    if ($Status) { return (New-FetchError $script:ExitNetwork "The server answered $Url with HTTP $Status.") }
    return (New-FetchError $script:ExitNetwork "Could not reach $Url ($Detail). Check the network connection, a proxy (-Proxy), or the system date.")
}

function Test-Interactive {
    try { return (-not [Console]::IsOutputRedirected) } catch { return $false }
}

# Downloads $Url into $Part (resuming a .part left by an interrupted run). Throws a FetchError. Does not verify.
function Receive-File {
    param([string]$Url, [string]$Part)
    $Url = Resolve-FetchUrl $Url
    Use-Network $Url
    $dir = Get-ParentDir $Part
    if (-not (Test-Dir $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $curl = Get-Command curl.exe -CommandType Application -ErrorAction SilentlyContinue
    if ($curl) {
        for ($attempt = 1; $attempt -le 2; $attempt++) {
            $resume = (Test-File $Part) -and ((Get-Item -LiteralPath $Part).Length -gt 0) -and $attempt -eq 1
            $args = @('--location', '--fail', '--show-error', '--connect-timeout', '20', '--retry', '2', '--retry-delay', '2',
                '--speed-limit', '1000', '--speed-time', '60', '--max-redirs', '10', '--proto-redir', '=https,http',
                '--write-out', '%{http_code}', '--output', $Part)
            if (Test-Interactive) { $args += '--progress-bar' } else { $args += '--silent' }
            if ($resume) { $args += @('-C', '-'); Write-Info "  continuing the interrupted download ($(Format-Size (Get-Item -LiteralPath $Part).Length) so far)" }
            $proxy = Get-ProxyFor $Url
            if ($proxy) { $args += @('--proxy', $proxy, '--proxy-anyauth', '--proxy-user', ':') }
            $args += $Url
            $out = & $curl.Source @args
            $rc = $LASTEXITCODE
            $http = ''
            if ($out) { $http = (@($out) -join '').Trim() }
            if ($rc -eq 0) { return }
            if ($rc -eq 33 -or ($rc -eq 22 -and $http -eq '416')) {
                # the server cannot resume (or the .part is complete or stale): start again from nothing
                Remove-Item -LiteralPath $Part -Force -ErrorAction SilentlyContinue
                continue
            }
            if ($rc -eq 22) {
                $st = 0; [void][int]::TryParse($http, [ref]$st)
                if ($st -eq 0) { $st = $null }
                if ($resume -and $st -and $st -ge 400) { Remove-Item -LiteralPath $Part -Force -ErrorAction SilentlyContinue }
                throw (New-HttpError $Url $st "curl exit $rc")
            }
            if ($rc -eq 23) {
                Stop-Fetch $script:ExitDisk "Could not write $Part (disk full or the folder is not writable)."
            }
            if ($rc -in @(35, 58, 60, 77, 80, 82, 83, 90, 91)) {
                throw (New-FetchError $script:ExitNetwork "TLS problem talking to $Url (curl exit $rc): check the system date, a proxy that inspects TLS, or an old Windows without TLS 1.2.")
            }
            throw (New-HttpError $Url $null "curl exit $rc")
        }
        throw (New-FetchError $script:ExitNetwork "The download of $Url could not be resumed or restarted.")
    }
    # No curl.exe (Windows before 1803): Invoke-WebRequest, no resume.
    Remove-Item -LiteralPath $Part -Force -ErrorAction SilentlyContinue
    $iwr = @{ Uri = $Url; OutFile = $Part; UseBasicParsing = $true; ErrorAction = 'Stop'; TimeoutSec = 0 }
    $proxy = Get-ProxyFor $Url
    if ($proxy) { $iwr['Proxy'] = $proxy; $iwr['ProxyUseDefaultCredentials'] = $true }
    try {
        Invoke-WebRequest @iwr
    } catch {
        Remove-Item -LiteralPath $Part -Force -ErrorAction SilentlyContinue
        throw (New-HttpError $Url (Get-HttpStatus $_.Exception) $_.Exception.Message)
    }
}

# A ranged GET: bytes First..Last of $Url, with three tries.
function Get-Range {
    param([string]$Url, [long]$First, [long]$Last)
    $lastErr = $null
    for ($try = 1; $try -le 3; $try++) {
        try {
            $q = [Net.HttpWebRequest]::Create($Url)
            $q.UserAgent = 'rebar-get'
            $q.Timeout = 30000
            $q.ReadWriteTimeout = 60000
            $q.AllowAutoRedirect = $true
            $q.AddRange([long]$First, [long]$Last)
            $proxy = Get-ProxyFor $Url
            if ($proxy) {
                $wp = New-Object Net.WebProxy($proxy)
                $wp.UseDefaultCredentials = $true
                $q.Proxy = $wp
            }
            $r = $q.GetResponse()
            try {
                if ([int]$r.StatusCode -ne 206) {
                    $nr = New-FetchError $script:ExitNetwork 'the server does not give parts of the file'
                    $nr.Data['NoRanges'] = $true
                    throw $nr
                }
                $m = New-Object IO.MemoryStream
                $r.GetResponseStream().CopyTo($m)
                return , $m.ToArray()
            } finally { $r.Close() }
        } catch {
            $lastErr = $_
            if ($_.Exception.Data.Contains('NoRanges')) { throw $_.Exception }
            $st = Get-HttpStatus $_.Exception
            if ($st -in @(400, 404, 410)) { throw (New-HttpError $Url $st '') }
            Start-Sleep -Milliseconds (500 * $try)
        }
    }
    $st = Get-HttpStatus $lastErr.Exception
    if ($lastErr.Exception.Data.Contains('FetchExit')) { throw $lastErr.Exception }
    throw (New-HttpError $Url $st $lastErr.Exception.Message)
}

# The directory of a zip on a server, without the zip: where it really is (after redirects) and its entries.
# Returns $null when the server cannot give ranges or the zip is zip64 (the caller then takes the whole archive).
function Get-ZipDirectory {
    param([string]$Url)
    $Url = Resolve-FetchUrl $Url
    Use-Network $Url
    try {
        $h = [Net.HttpWebRequest]::Create($Url)
        $h.Method = 'HEAD'; $h.UserAgent = 'rebar-get'; $h.Timeout = 30000
        $proxy = Get-ProxyFor $Url
        if ($proxy) { $wp = New-Object Net.WebProxy($proxy); $wp.UseDefaultCredentials = $true; $h.Proxy = $wp }
        $r = $h.GetResponse()
        $real = $r.ResponseUri.AbsoluteUri
        $length = $r.ContentLength
        $r.Close()
    } catch {
        $st = Get-HttpStatus $_.Exception
        throw (New-HttpError $Url $st $_.Exception.Message)
    }
    if ($length -le 22) { return $null }
    Use-Network $real
    $tailLen = [long][Math]::Min($length, 2MB)
    try { $tail = Get-Range $real ($length - $tailLen) ($length - 1) } catch {
        if ($_.Exception.Data.Contains('NoRanges')) { return $null }
        throw
    }
    $end = -1
    for ($i = $tail.Length - 22; $i -ge 0; $i--) {
        if ($tail[$i] -eq 0x50 -and $tail[$i + 1] -eq 0x4b -and $tail[$i + 2] -eq 5 -and $tail[$i + 3] -eq 6) { $end = $i; break }
    }
    if ($end -lt 0) { return $null }
    $dirSize = [BitConverter]::ToUInt32($tail, $end + 12)
    $dirAt = [BitConverter]::ToUInt32($tail, $end + 16)
    if ($dirAt -eq [uint32]::MaxValue -or $dirSize -eq [uint32]::MaxValue) { return $null }
    if ($dirAt -ge ($length - $tailLen)) {
        $from = [int]($dirAt - ($length - $tailLen))
        $dir = $tail[$from..($from + [int]$dirSize - 1)]
    } else {
        try { $dir = Get-Range $real $dirAt ($dirAt + $dirSize - 1) } catch {
            if ($_.Exception.Data.Contains('NoRanges')) { return $null }
            throw
        }
    }
    $entries = @()
    $at = 0
    while ($at + 46 -le $dir.Length -and [BitConverter]::ToUInt32($dir, $at) -eq 0x02014b50) {
        $nameLen = [BitConverter]::ToUInt16($dir, $at + 28)
        $extraLen = [BitConverter]::ToUInt16($dir, $at + 30)
        $noteLen = [BitConverter]::ToUInt16($dir, $at + 32)
        $entries += [pscustomobject]@{
            Name = [Text.Encoding]::UTF8.GetString($dir, $at + 46, $nameLen)
            Method = [BitConverter]::ToUInt16($dir, $at + 10)
            Packed = [long][BitConverter]::ToUInt32($dir, $at + 20)
            Size = [long][BitConverter]::ToUInt32($dir, $at + 24)
            HeaderAt = [long][BitConverter]::ToUInt32($dir, $at + 42)
        }
        $at += 46 + $nameLen + $extraLen + $noteLen
    }
    if ($entries.Count -eq 0) { return $null }
    [pscustomobject]@{ Url = $real; Length = $length; Entries = $entries }
}

# Takes one entry out of a zip on a server into $To (a .part path): its header, then its bytes, inflated.
function Save-ZipEntry {
    param($Zip, $Entry, [string]$To)
    $piece = Get-Range $Zip.Url $Entry.HeaderAt ($Entry.HeaderAt + 30 + 1024 + 4096 + $Entry.Packed - 1)
    if ($piece.Length -lt 30 -or [BitConverter]::ToUInt32($piece, 0) -ne 0x04034b50) { throw (New-FetchError $script:ExitVerify "no file header for $($Entry.Name) in the archive") }
    $dataAt = 30 + [BitConverter]::ToUInt16($piece, 26) + [BitConverter]::ToUInt16($piece, 28)
    if ($dataAt + $Entry.Packed -gt $piece.Length) { throw (New-FetchError $script:ExitVerify "the header of $($Entry.Name) is longer than expected") }
    $dir = Get-ParentDir $To
    if (-not (Test-Dir $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $out = [IO.File]::Open($To, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try {
        if ($Entry.Method -eq 0) { $out.Write($piece, $dataAt, [int]$Entry.Packed) }
        elseif ($Entry.Method -eq 8) {
            $in = New-Object IO.MemoryStream($piece, $dataAt, [int]$Entry.Packed)
            $z = New-Object IO.Compression.DeflateStream($in, [IO.Compression.CompressionMode]::Decompress)
            try { $z.CopyTo($out) } finally { $z.Dispose() }
        } else { throw (New-FetchError $script:ExitVerify "$($Entry.Name) is packed in a way this script does not know ($($Entry.Method))") }
        if ($out.Length -ne $Entry.Size) { throw (New-FetchError $script:ExitVerify "$($Entry.Name) came out $($out.Length) bytes long, not $($Entry.Size)") }
    } catch [IO.InvalidDataException] {
        throw (New-FetchError $script:ExitVerify "$($Entry.Name) is corrupt in the archive ($($_.Exception.Message))")
    } finally { $out.Dispose() }
}

# The zip entry whose path matches (case-insensitive) $Pattern; $null if none.
function Select-ZipEntry {
    param($Entries, [string]$Pattern)
    foreach ($e in $Entries) { if ($e.Name -match $Pattern) { return $e } }
    $null
}

# ----------------------------------------------------------------------------------------------------------------
# Verify + install

function Remove-Quietly {
    param([string]$Path)
    if ($Path) { Remove-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue }
}

# $Part (a verified temp file) becomes $Final. A file locked by a running rebar.exe or held by a scanner is retried,
# then set aside by renaming (Windows lets a loaded DLL be renamed, not overwritten). Afterwards the installed file
# is hashed again: a file an antivirus removed or replaced is an error, not a success.
function Install-Verified {
    param([string]$Part, [string]$Final, [string]$Sha256 = '')
    $installed = $false
    for ($i = 1; $i -le 4 -and -not $installed; $i++) {
        try {
            Move-Item -LiteralPath $Part -Destination $Final -Force -ErrorAction Stop
            $installed = $true
        } catch {
            if ($i -lt 4) { Start-Sleep -Milliseconds 1500 }
        }
    }
    if (-not $installed) {
        $old = '{0}.old-{1}' -f $Final, (Get-Date -Format 'yyyyMMddHHmmss')
        try {
            Rename-Item -LiteralPath $Final -NewName (Get-LeafName $old) -ErrorAction Stop
            Move-Item -LiteralPath $Part -Destination $Final -Force -ErrorAction Stop
            $installed = $true
            Write-Info ("  {0} was in use (rebar.exe running?): the old copy is set aside as {1}" -f (Get-LeafName $Final), (Get-LeafName $old))
        } catch {
            Remove-Quietly $Part
            Stop-Fetch $script:ExitTarget ("Cannot replace {0}: it is in use or protected ({1}). Close rebar.exe (and anything else using it), then run this again." -f $Final, $_.Exception.Message)
        }
    }
    Start-Sleep -Milliseconds 250
    if (-not (Test-File $Final)) {
        Stop-Fetch $script:ExitVerify ("{0} vanished right after it was written: an antivirus program probably removed it. Add an exclusion for {1}, or restore it from quarantine, then run this again." -f (Get-LeafName $Final), (Get-ParentDir $Final))
    }
    if ($Sha256) {
        $h = $null
        try { $h = Get-Sha256Retry $Final } catch {
            Stop-Fetch $script:ExitVerify ("{0} cannot be read back ({1}): an antivirus scan may hold it. Run this again in a minute." -f $Final, $_.Exception.Message)
        }
        if ($h -ne $Sha256) {
            Remove-Quietly $Final
            Stop-Fetch $script:ExitVerify ("{0} changed after it was written (SHA-256 {1}): removed. An antivirus program may have rewritten it." -f $Final, $h)
        }
    }
    # tidy the files set aside by earlier runs (still locked ones stay)
    try {
        $dir = Get-ParentDir $Final
        foreach ($f in (Get-ChildItem -LiteralPath $dir -Filter ((Get-LeafName $Final) + '.old-*') -File -ErrorAction SilentlyContinue)) { Remove-Quietly $f.FullName }
    } catch { }
}

# $Part must match the SHA-256 pin; else it is removed and the error says what was seen.
function Assert-Pinned {
    param([string]$Part, [string]$Name, [string]$Sha256, [switch]$KeepOnMismatch)
    $h = Get-Sha256Retry $Part
    if ($h -ne $Sha256) {
        if (-not $KeepOnMismatch) { Remove-Quietly $Part }
        Stop-Fetch $script:ExitVerify ("{0} is not the file this script is pinned to (SHA-256 {1}, expected {2}); removed, not installed." -f $Name, $h, $Sha256)
    }
}

# The vendor's signature on a part file before it is installed; removes the file when it fails.
function Assert-Signed {
    param([string]$Part, [string]$Name, [string]$Kind)
    $why = Test-RuntimeFile $Part $Kind
    if ($why) {
        Remove-Quietly $Part
        Stop-Fetch $script:ExitVerify ("{0} {1}; removed, not installed." -f $Name, $why)
    }
}

# ----------------------------------------------------------------------------------------------------------------
# The common run of every get-*.ps1

# Decides what to fetch where and calls $Fetcher ($TargetDir, [string[]]$Names, [bool]$Forced).
#   $Id            d3d12 | dlss | fsr | mfg      ($Alias: the state ids this script satisfies, e.g. dlss + streamline)
#   $DefaultSub    the folder name beside rebar.exe (D3D12, dlss, fsr, mfg)
#   $EnvVar        the variable that moves the folder ('' if none), $FallbackSub the folder under the home ('' if none)
#   $NeedBytes     disk space to reserve
# Returns the exit code.
function Invoke-RuntimeFetch {
    param(
        [string]$Id, [string[]]$StateIds, [string]$Title, [string]$DefaultSub, [string]$EnvVar, [string]$FallbackSub,
        [long]$NeedBytes, [scriptblock]$Fetcher, $Ctx, [switch]$FallbackLocalOnly,
        [string]$To = '', [switch]$Force, [switch]$Check, [switch]$UseFallback
    )
    if (-not $StateIds) { $StateIds = @($Id) }
    if ($Ctx.ExeNote) { Write-Info "  note: $($Ctx.ExeNote)" }
    $states = @()
    foreach ($sid in $StateIds) { $states += (Get-RuntimeState $sid $Ctx) }
    foreach ($s in $states) { Write-Info ("  {0,-10} {1,-9} {2}" -f $s.Id, $s.State, $s.Where) }
    $primary = $states[0]
    $allOk = (@($states | Where-Object { $_.State -ne 'OK' -and $_.State -ne 'NOTNEEDED' }).Count -eq 0)

    if ($Check) {
        foreach ($s in $states) { Write-Info ("    {0}" -f $s.Detail) }
        if ($allOk) { return $script:ExitOk }
        return $script:ExitMissing
    }
    if ($allOk -and -not $Force) {
        $note = ''
        foreach ($s in $states) { if ($s.State -eq 'OK') { $note = $s.Detail } }
        if ($primary.State -eq 'NOTNEEDED') { Write-Info "  nothing to do: $($primary.Detail)" }
        else { Write-Info "  already supplied, nothing to download: $note" }
        return $script:ExitOk
    }

    # the target folder
    $target = ''
    $why = ''
    if ($To) {
        $target = Get-FullPath $To
        if (-not $target) { Stop-Fetch $script:ExitUsage "-To '$To' is not a usable folder path." }
        $why = '-To'
    } else {
        $envDir = $null
        if ($EnvVar) { $envDir = Get-EnvPath $EnvVar }
        $bad = @($states | Where-Object { $_.State -in @('PARTIAL', 'INVALID') -and $_.Folder -and $_.Dedicated })
        if ($envDir) { $target = $envDir; $why = "$EnvVar names it" }
        elseif ($bad.Count -gt 0) { $target = $bad[0].Folder; $why = 'it holds part of them' }
        elseif ($DefaultSub) { $target = Join-P $Ctx.ExeDir $DefaultSub; $why = 'beside rebar.exe' }
        else { $target = $Ctx.ExeDir; $why = 'beside rebar.exe' }
    }
    Write-Info ("{0} -> {1} ({2})" -f $Title, $target, $why)

    $problem = Test-Writable $target
    if ($problem) {
        $fb = $null
        if ($FallbackSub) { $h = Get-FallbackHome -LocalOnly:$FallbackLocalOnly; if ($h) { $fb = Join-P $h $FallbackSub } }
        if ($UseFallback -and $fb -and -not $To) {
            Write-Info "  $target is not writable ($problem); using $fb instead (-Fallback)."
            $target = $fb
            $problem = Test-Writable $target
        }
        if ($problem) {
            $msg = "The target folder $target cannot be written to: $problem."
            if ($FallbackSub) {
                if ($fb) {
                    $msg += " Run again with -To `"$fb`" (or -Fallback)"
                    if ($EnvVar) { $msg += " and set $EnvVar=$fb for rebar.exe" }
                    $msg += '.'
                } else { $msg += " No fallback folder under %LOCALAPPDATA%\rebar is known (LOCALAPPDATA is unset): give -To a writable folder." }
            } else {
                $subName = if ($DefaultSub) { "$DefaultSub\" } else { "the program folder" }
                $msg += " rebar.exe only reads it from $subName beside itself (no switch): run this elevated (Run as administrator), or copy rebar.exe and its folder to a writable place such as your user folder, then run this again with -ExeDir pointing there."
            }
            Stop-Fetch $script:ExitTarget $msg
        }
    }

    # the files to fetch: what is missing or invalid in the target, or all with -Force
    $names = @()
    $forced = [bool]$Force
    $in = @()
    $fetchIds = @()
    foreach ($s in $states) {
        if ($Force -or ($s.State -ne 'OK' -and $s.State -ne 'NOTNEEDED')) {
            $fetchIds += $s.Id
            foreach ($f in (Get-RuntimeFiles $s.Id)) { $in += $f }
        }
    }
    if ($Id -eq 'mfg') {
        $names = @('MFGUnlocker.dll')
        if (-not $Force -and (Find-MfgFile $target)) {
            $p = Find-MfgFile $target
            if (-not (Test-PeFile $p)) { $names = @() }
        }
    } else {
        foreach ($f in $in) {
            $p = Join-P $target $f.Name
            $need = $true
            if (-not $Force -and (Test-File $p)) { if (-not (Test-RuntimeFile $p $f.Kind)) { $need = $false } }
            if ($need -and $names -notcontains $f.Name) { $names += $f.Name }
        }
    }
    if ($names.Count -eq 0 -and -not $Force) {
        Write-Info '  everything is in the target folder already.'
        return $script:ExitOk
    }

    Assert-FreeSpace $target $NeedBytes
    $lock = Enter-FetchLock $target
    try {
        # another instance may have finished while this one waited
        if (-not $Force) {
            $names2 = @()
            foreach ($n in $names) {
                $f = $in | Where-Object { $_.Name -eq $n } | Select-Object -First 1
                $p = Join-P $target $n
                if ($f -and (Test-File $p) -and -not (Test-RuntimeFile $p $f.Kind)) { continue }
                if ($Id -eq 'mfg' -and (Find-MfgFile $target)) { continue }
                $names2 += $n
            }
            $names = $names2
        }
        if ($names.Count -gt 0 -or $Force) {
            & $Fetcher $target $names $forced | Out-Null
        } else {
            Write-Info '  another fetch supplied them meanwhile.'
        }
    } finally { Exit-FetchLock $lock }

    # check again, in the target folder and as rebar.exe would see it
    $final = $script:ExitOk
    foreach ($sid in $fetchIds) {
        if ($sid -eq 'mfg') {
            $hit = Find-MfgFile $target
            if ($hit -and -not (Test-PeFile $hit)) { Write-Info "  mfg        OK        $target"; continue }
            Write-Info "  mfg        INVALID   $target"
            $final = $script:ExitVerify
            continue
        }
        $rep = Test-RuntimeFolder $target $sid
        if ($rep.Missing.Count -eq 0 -and $rep.Invalid.Count -eq 0) { Write-Info ("  {0,-10} OK        {1}" -f $sid, $target) }
        else {
            $left = @($rep.Missing) + @($rep.Invalid | ForEach-Object { "$($_.Name) ($($_.Why))" })
            Write-Info ("  {0,-10} INCOMPLETE {1}: {2}" -f $sid, $target, ($left -join ', '))
            $final = $script:ExitVerify
        }
    }
    if ($final -eq $script:ExitOk) {
        $first = $StateIds[0]
        $s = Get-RuntimeState $first $Ctx
        if ($s.State -eq 'OK' -and -not $s.Effective -and $EnvVar) {
            Write-Info ("  Set {0}={1} for rebar.exe to use it." -f $EnvVar, $target)
        } elseif ($s.State -eq 'OK' -and $s.Folder -and ($s.Folder -ine $target)) {
            Write-Info "  (rebar.exe will use the copy in $($s.Folder), which comes first.)"
        }
        Write-Info '  Done. They are used from the next start of rebar.exe.'
    }
    $final
}

# Wraps a get-*.ps1's body: runs it, turns an error into a printed message and the exit code.
function Invoke-FetchMain {
    param([scriptblock]$Body)
    try {
        $code = & $Body
        if ($null -eq $code) { $code = 0 }
        return [int]($code | Select-Object -Last 1)
    } catch {
        return (Exit-WithError $_)
    }
}

# ----------------------------------------------------------------------------------------------------------------
# Downloading pinned files

# One file from a URL into $Dir\$Name, checked against the SHA-256 $Sha256 and (when $Kind) the vendor's signature
# before it is installed. The download goes to $Dir\$Name.<pin>.part, so a part left by an interrupted run is resumed
# only by the same pin; a resumed part that fails the pin is thrown away once and fetched again from nothing.
function Receive-Pinned {
    param([string]$Url, [string]$Dir, [string]$Name, [string]$Sha256, [string]$Kind = '', [string]$Note = '')
    $part = Join-P $Dir ('{0}.{1}.part' -f $Name, $Sha256.Substring(0, 8).ToLowerInvariant())
    $final = Join-P $Dir $Name
    $resumed = Test-File $part
    for ($attempt = 1; $attempt -le 2; $attempt++) {
        Receive-File $Url $part
        if (-not (Test-File $part) -or (Get-Item -LiteralPath $part).Length -le 0) {
            Remove-Quietly $part
            Stop-Fetch $script:ExitNetwork "The download of $Url gave no data."
        }
        $h = Get-Sha256Retry $part
        if ($h -eq $Sha256) { break }
        Remove-Quietly $part
        if ($attempt -eq 1 -and $resumed) { Write-Info "  the continued download does not match; fetching $Name again from the start"; $resumed = $false; continue }
        Stop-Fetch $script:ExitVerify ("{0} from {1} is not the file this script is pinned to (SHA-256 {2}, expected {3}); removed, not installed." -f $Name, $Url, $h, $Sha256)
    }
    if ($Kind) { Assert-Signed $part $Name $Kind }
    Install-Verified $part $final $Sha256
    Write-Info ("  {0}  {1}{2}" -f $Name, (Format-Size (Get-Item -LiteralPath $final).Length), $Note)
}

# Takes files out of a zip: from the server in place where it gives ranges (only those files travel), else from the
# whole archive. $Items: @{ Pattern = regex on the path in the zip; Name = file name in $Dir; Sha = SHA-256 pin ('' for
# an unpinned text such as a licence); Kind = signature kind or ''; Optional = $true to ignore a missing entry or a
# failed one }.  $ArchiveSize / $ArchiveSha pin the archive itself (used for the whole-archive route).
function Install-ZipItems {
    param(
        [string]$Url, [string]$Dir, $Items, [string]$ArchiveName,
        [long]$ArchiveSize = 0, [string]$ArchiveSha = '', [long]$WholeNeed = 0
    )
    $done = @{}
    $zip = Get-ZipDirectory $Url
    if ($zip) {
        if ($ArchiveSize -gt 0 -and $zip.Length -ne $ArchiveSize) {
            Stop-Fetch $script:ExitVerify ("The archive at {0} is {1} bytes long, not {2} as pinned: it is not the release this script expects." -f $Url, $zip.Length, $ArchiveSize)
        }
        try {
            foreach ($it in $Items) {
                $entry = Select-ZipEntry $zip.Entries $it.Pattern
                if (-not $entry) {
                    if ($it.Optional) { continue }
                    Stop-Fetch $script:ExitVerify "The archive has no entry matching $($it.Pattern)."
                }
                $rel = ($it.Name -replace '/', '\')
                $finalPath = Join-P $Dir $rel
                $finalParent = Get-ParentDir $finalPath
                if ($finalParent -and -not (Test-Dir $finalParent)) { New-Item -ItemType Directory -Force -Path $finalParent | Out-Null }
                $part = $finalPath + '.part'
                try {
                    Save-ZipEntry $zip $entry $part
                    if ($it.Sha) { Assert-Pinned $part $it.Name $it.Sha }
                    if ($it.Kind) { Assert-Signed $part $it.Name $it.Kind }
                    Install-Verified $part $finalPath $it.Sha
                } catch {
                    Remove-Quietly $part
                    if ($it.Optional -and (Get-FetchExit $_) -ne $script:ExitTarget) { Write-Info "  ($($it.Name) skipped: $($_.Exception.Message))"; continue }
                    throw
                }
                $done[$it.Name] = $true
                Write-Info ("  {0}  {1}" -f $it.Name, (Format-Size (Get-Item -LiteralPath $finalPath).Length))
            }
            return
        } catch {
            if ((Get-FetchExit $_) -ne $script:ExitNetwork) { throw }
            Write-Info "  Taking the files out of the archive in place did not work ($($_.Exception.Message))."
        }
    } else {
        Write-Info '  The server does not offer parts of the archive in place.'
    }

    # The whole archive.
    if ($WholeNeed -gt 0) { Assert-FreeSpace $Dir $WholeNeed }
    Write-Info ("  Getting the whole archive instead{0} ..." -f $(if ($ArchiveSize -gt 0) { ' (' + (Format-Size $ArchiveSize) + ')' } else { '' }))
    $archive = Join-P $Dir ('{0}.part' -f $ArchiveName)
    for ($attempt = 1; $attempt -le 2; $attempt++) {
        Receive-File $Url $archive
        $len = (Get-Item -LiteralPath $archive).Length
        $bad = $false
        if ($ArchiveSize -gt 0 -and $len -ne $ArchiveSize) { $bad = $true }
        elseif ($ArchiveSha -and (Get-Sha256Retry $archive) -ne $ArchiveSha) { $bad = $true }
        if (-not $bad) { break }
        Remove-Quietly $archive
        if ($attempt -eq 2) { Stop-Fetch $script:ExitVerify "The archive $ArchiveName is not the pinned one (size $len); removed." }
    }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $z = $null
    try {
        try { $z = [IO.Compression.ZipFile]::OpenRead($archive) } catch {
            Remove-Quietly $archive
            Stop-Fetch $script:ExitVerify "The archive $ArchiveName is corrupt ($($_.Exception.Message)); removed. Run this again."
        }
        foreach ($it in $Items) {
            if ($done.ContainsKey($it.Name)) { continue }
            $entry = $null
            foreach ($e in $z.Entries) { if ($e.FullName -match $it.Pattern) { $entry = $e; break } }
            if (-not $entry) {
                if ($it.Optional) { continue }
                Stop-Fetch $script:ExitVerify "The archive has no entry matching $($it.Pattern)."
            }
            $rel = ($it.Name -replace '/', '\')
            $finalPath = Join-P $Dir $rel
            $finalParent = Get-ParentDir $finalPath
            if ($finalParent -and -not (Test-Dir $finalParent)) { New-Item -ItemType Directory -Force -Path $finalParent | Out-Null }
            $part = $finalPath + '.part'
            try {
                try { [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $part, $true) } catch [IO.InvalidDataException] {
                    Stop-Fetch $script:ExitVerify "$($it.Name) is corrupt in the archive ($($_.Exception.Message))."
                }
                if ($it.Sha) { Assert-Pinned $part $it.Name $it.Sha }
                if ($it.Kind) { Assert-Signed $part $it.Name $it.Kind }
                Install-Verified $part $finalPath $it.Sha
            } catch {
                Remove-Quietly $part
                if ($it.Optional -and (Get-FetchExit $_) -ne $script:ExitTarget) { Write-Info "  ($($it.Name) skipped: $($_.Exception.Message))"; continue }
                throw
            }
            Write-Info ("  {0}  {1}" -f $it.Name, (Format-Size (Get-Item -LiteralPath $finalPath).Length))
        }
    } finally {
        if ($z) { $z.Dispose() }
        Remove-Quietly $archive
    }
}
