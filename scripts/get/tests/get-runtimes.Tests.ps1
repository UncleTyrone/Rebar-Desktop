# get-runtimes.Tests.ps1 - tests of scripts\get\get-runtimes.ps1, get-d3d12.ps1, get-nvidia-dlss.ps1, get-amd-fsr.ps1,
# get-mfg-unlocker.ps1 and their shared get-common.ps1.
#
# Run:  powershell -NoProfile -ExecutionPolicy Bypass -File scripts\get\tests\get-runtimes.Tests.ps1
#
# NO network and NO vendor file is needed: the tests build fake runtime folders in a temp directory (fake PE files, a
# fake Agility D3D12Core.dll that carries a VS_FIXEDFILEINFO), point REBAR_FETCH_BASE_OVERRIDE at an unroutable or a
# local address (a tiny HTTP server inside this script serves fake files, 404s, truncated bodies, zips with and
# without range support), and prove that nothing is downloaded when everything is supplied (REBAR_FETCH_TRACE records
# every network attempt). The Authenticode checks are skipped (REBAR_RUNTIMES_SKIP_SIGNATURE=1) except where a test
# is about them. The GPU is replaced by REBAR_RUNTIMES_GPU so the results do not depend on this machine.
$ErrorActionPreference = 'Stop'
$scripts = Split-Path -Parent $PSScriptRoot
$orch = Join-Path $scripts 'get-runtimes.ps1'
$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('rebar-rt-tests-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path $tmp | Out-Null

$script:pass = 0
$script:fail = 0
$script:skip = 0
function Assert-True {
    param($Cond, [string]$Message)
    if ($Cond) { $script:pass++ } else { $script:fail++; Write-Host "FAIL: $Message" -ForegroundColor Red }
}
function Assert-Eq {
    param($Actual, $Expected, [string]$Message)
    if ("$Actual" -eq "$Expected") { $script:pass++ } else { $script:fail++; Write-Host "FAIL: $Message (got '$Actual', expected '$Expected')" -ForegroundColor Red }
}
function Skip-Test {
    param([string]$Message)
    $script:skip++
    Write-Host "SKIP: $Message" -ForegroundColor Yellow
}
function Write-Section { param([string]$Name) Write-Host "-- $Name" -ForegroundColor Cyan }

# ---------------------------------------------------------------------------------------------------------------
# Fakes

function New-FakePe {
    param([string]$Path, [int]$Size = 4096, [int]$Machine = 0x8664, [byte[]]$Tail = @())
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $b = New-Object byte[] $Size
    $b[0] = 0x4D; $b[1] = 0x5A
    $b[0x3C] = 0x80
    $b[0x80] = 0x50; $b[0x81] = 0x45
    $b[0x84] = [byte]($Machine -band 0xFF); $b[0x85] = [byte](($Machine -shr 8) -band 0xFF)
    $rnd = [Guid]::NewGuid().ToByteArray()
    for ($i = 0; $i -lt 16; $i++) { $b[0x100 + $i] = $rnd[$i] }
    if ($Tail.Length -gt 0) { [Array]::Copy($Tail, 0, $b, 0x200, $Tail.Length) }
    [IO.File]::WriteAllBytes($Path, $b)
}

# A D3D12Core.dll stand-in: a PE with a VS_FIXEDFILEINFO of file version 1.<sdk>.<patch>.0.
function New-FakeAgility {
    param([string]$Path, [int]$Sdk = 620, [int]$Patch = 2, [int]$Major = 1)
    $v = New-Object System.Collections.Generic.List[byte]
    $v.AddRange([byte[]](0xBD, 0x04, 0xEF, 0xFE))
    $v.AddRange([BitConverter]::GetBytes([uint32]0x00010000))
    $v.AddRange([BitConverter]::GetBytes([uint32](($Major -shl 16) -bor $Sdk)))
    $v.AddRange([BitConverter]::GetBytes([uint32]($Patch -shl 16)))
    New-FakePe $Path 8192 0x8664 ($v.ToArray())
}

function New-Rig {
    param([string]$Name)
    $root = Join-Path $tmp $Name
    $bin = Join-Path $root 'bin'
    New-Item -ItemType Directory -Force -Path $bin | Out-Null
    [IO.File]::WriteAllText((Join-Path $bin 'rebar.exe'), 'not a real exe')
    [pscustomobject]@{ Root = $root; Bin = $bin; Local = (Join-Path $root 'lad') }
}

$dlssNames = 'nvngx_dlss.dll', 'nvngx_dlssg.dll'
$slNames = 'sl.interposer.dll', 'sl.common.dll', 'sl.dlss_g.dll', 'sl.reflex.dll', 'sl.pcl.dll'
$fsrNames = 'amd_fidelityfx_loader_dx12.dll', 'amd_fidelityfx_upscaler_dx12.dll', 'amd_fidelityfx_framegeneration_dx12.dll'
$xessNames = 'libxess.dll', 'libxess_fg.dll', 'libxell.dll'
$int8Names = @(
    'dlssg_sm86.dll',
    'dlssg_sm86\backend\sm86_backend.dll',
    'dlssg_sm86\kernels\fg_kernels.dll',
    'dlssg_sm86\runtime\nvngx_dlssg.dll',
    'dlssg_sm86\sr\nvngx_dlss.dll',
    'dlssg_sm86\sr\sr_kernels.dll',
    'dlssg_sm86\rr\nvngx_dlssd.dll',
    'dlssg_sm86\rr\rr_kernels.dll'
)
$allRuntimeIds = 'd3d12', 'sdl', 'dlss', 'dlss-rr', 'dlss-latewarp', 'dlss-nr', 'dlss-nr-compat', 'dlss-int8', 'streamline', 'fsr', 'xess', 'mfg', 'shaders'

function Add-Files { param([string]$Dir, [string[]]$Names) foreach ($n in $Names) { New-FakePe (Join-Path $Dir $n) } }

# Everything supplied, beside rebar.exe.
function Add-Full {
    param($Rig)
    New-FakeAgility (Join-Path $Rig.Bin 'D3D12\D3D12Core.dll')
    Add-Files $Rig.Bin @('SDL3.dll')
    Add-Files (Join-Path $Rig.Bin 'dlss') ($dlssNames + $slNames + @('nvngx_dlssd.dll', 'nvngx_latewarp.dll', 'nvngx_dlssnr.dll'))
    Add-Files (Join-Path $Rig.Bin 'dlss-nr-compat') @('nvngx_dlssnr.dll')
    Add-Files (Join-Path $Rig.Bin 'dlss-int8') $int8Names
    Add-Files (Join-Path $Rig.Bin 'fsr') $fsrNames
    Add-Files (Join-Path $Rig.Bin 'xess') $xessNames
    Add-Files (Join-Path $Rig.Bin 'mfg') @('MFGUnlocker.dll')
    $sr = Join-Path $Rig.Bin 'shader-replace'
    New-Item -ItemType Directory -Force -Path $sr | Out-Null
    [IO.File]::WriteAllBytes((Join-Path $sr '0123456789abcdef.pixel.dxil'), [byte[]](1, 2, 3, 4))
}

# ---------------------------------------------------------------------------------------------------------------
# Running the scripts in a clean environment

$defaultEnv = @{
    LOCALAPPDATA = (Join-Path $tmp 'lad-default')
    REBAR_RUNTIMES_GPU = 'NVIDIA GeForce RTX 3080'
    REBAR_RUNTIMES_SKIP_SIGNATURE = '1'
    REBAR_FETCH_BASE_OVERRIDE = 'http://127.0.0.1:9'
    REBAR_FETCH_TRACE = (Join-Path $tmp 'trace-default.txt')
    REBAR_FETCH_LOCK_WAIT_S = '3'
}

function Quote-Arg {
    param([string]$A)
    if ($A -eq '') { return '""' }
    if ($A -notmatch '[\s"]') { return $A }
    '"' + ($A -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"'
}

# Runs a script file in a new PowerShell with a clean REBAR_* environment (+ $Env). Returns Out, Err, Exit, Seconds.
function Invoke-Script {
    param([string]$Script, [string[]]$Arguments = @(), [hashtable]$Env = @{}, [string]$Cwd = '', [string]$Ps = $psExe, [string]$Path = $null, [int]$TimeoutS = 180, [switch]$Start)
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = $Ps
    $argText = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File ' + (Quote-Arg $Script)
    foreach ($a in $Arguments) { $argText += ' ' + (Quote-Arg $a) }
    $psi.Arguments = $argText
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    if ($Cwd) { $psi.WorkingDirectory = $Cwd }
    $envs = $psi.EnvironmentVariables
    foreach ($k in @($envs.Keys)) { if ($k -like 'REBAR_*') { $envs.Remove($k) } }
    $merged = @{}
    foreach ($k in $defaultEnv.Keys) { $merged[$k] = $defaultEnv[$k] }
    foreach ($k in $Env.Keys) { $merged[$k] = $Env[$k] }
    foreach ($k in $merged.Keys) {
        if ($null -eq $merged[$k]) { if ($envs.ContainsKey($k)) { $envs.Remove($k) } } else { $envs[$k] = [string]$merged[$k] }
    }
    if ($Path) { $envs['PATH'] = $Path }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $p = New-Object Diagnostics.Process
    $p.StartInfo = $psi
    [void]$p.Start()
    if ($Start) { return $p }
    $outTask = $p.StandardOutput.ReadToEndAsync()
    $errTask = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit($TimeoutS * 1000)) { try { $p.Kill() } catch { }; throw "timeout running $Script" }
    $p.WaitForExit()
    [pscustomobject]@{ Out = $outTask.Result; Err = $errTask.Result; Exit = $p.ExitCode; Seconds = $sw.Elapsed.TotalSeconds }
}

# -Status of the orchestrator as a hashtable id -> (State, Where, Detail), plus the raw lines and the exit code.
function Get-Status {
    param([string[]]$Arguments = @(), [hashtable]$Env = @{}, [string]$Cwd = '', [string]$Ps = $psExe)
    $r = Invoke-Script $orch (@('-Status') + $Arguments) $Env $Cwd $Ps
    $map = [ordered]@{}
    $lines = @($r.Out -split "`r?`n" | Where-Object { $_ -ne '' })
    foreach ($l in $lines) {
        $f = $l -split "`t"
        if ($f.Count -eq 4) { $map[$f[0]] = [pscustomobject]@{ State = $f[1]; Where = $f[2]; Detail = $f[3] } }
    }
    [pscustomobject]@{ Map = $map; Lines = $lines; Exit = $r.Exit; Err = $r.Err; Raw = $r.Out }
}

function Get-TraceCount { param([string]$File) if (Test-Path -LiteralPath $File) { return @(Get-Content -LiteralPath $File).Count } 0 }

# ---------------------------------------------------------------------------------------------------------------
# A tiny HTTP server (raw sockets, in a background runspace): routes by path.
#   $srv.Routes[path] = @{ Bytes = byte[]; Mode = 'normal'|'noranges'|'truncate'|'slow'|'404'|'redirect'; Location = path }
#   $srv.Log = list of "METHOD path range=..." lines

function Start-TestServer {
    $listener = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 0)
    $listener.Start()
    $port = ([Net.IPEndPoint]$listener.LocalEndpoint).Port
    $routes = [hashtable]::Synchronized(@{})
    $log = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList))
    $rs = [runspacefactory]::CreateRunspace()
    $rs.Open()
    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    [void]$ps.AddScript({
        param($listener, $routes, $log)
        while ($true) {
            try { $c = $listener.AcceptTcpClient() } catch { break }
            try {
                $c.ReceiveTimeout = 5000
                $s = $c.GetStream()
                $reader = New-Object IO.StreamReader($s, [Text.Encoding]::ASCII)
                $req = $reader.ReadLine()
                if (-not $req) { $c.Close(); continue }
                $hdr = @{}
                while ($true) {
                    $l = $reader.ReadLine()
                    if ($null -eq $l -or $l -eq '') { break }
                    $i = $l.IndexOf(':')
                    if ($i -gt 0) { $hdr[$l.Substring(0, $i).Trim().ToLowerInvariant()] = $l.Substring($i + 1).Trim() }
                }
                $parts = $req.Split(' ')
                $method = $parts[0]
                $path = $parts[1] -replace '^https?://[^/]+', ''
                $range = $hdr['range']
                [void]$log.Add(("{0} {1} range={2} host={3} target={4}" -f $method, $path, $range, $hdr['host'], $parts[1]))
                $r = $routes[$path]
                $ascii = [Text.Encoding]::ASCII
                if (-not $r -or $r.Mode -eq '404') {
                    $b = $ascii.GetBytes("HTTP/1.1 404 Not Found`r`nContent-Length: 0`r`nConnection: close`r`n`r`n")
                    $s.Write($b, 0, $b.Length)
                } elseif ($r.Mode -eq 'redirect') {
                    $b = $ascii.GetBytes("HTTP/1.1 302 Found`r`nLocation: $($r.Location)`r`nContent-Length: 0`r`nConnection: close`r`n`r`n")
                    $s.Write($b, 0, $b.Length)
                } else {
                    $bytes = [byte[]]$r.Bytes
                    $len = $bytes.Length
                    if ($r.Mode -ne 'noranges' -and $range -match '^bytes=(\d+)-(\d*)$') {
                        $a = [long]$Matches[1]
                        $z = $len - 1
                        if ($Matches[2] -ne '') { $z = [Math]::Min([long]$Matches[2], [long]($len - 1)) }
                        if ($a -ge $len) {
                            $b = $ascii.GetBytes("HTTP/1.1 416 Range Not Satisfiable`r`nContent-Length: 0`r`nConnection: close`r`n`r`n")
                            $s.Write($b, 0, $b.Length)
                        } else {
                            $n = $z - $a + 1
                            $h = $ascii.GetBytes("HTTP/1.1 206 Partial Content`r`nContent-Range: bytes $a-$z/$len`r`nContent-Length: $n`r`nConnection: close`r`n`r`n")
                            $s.Write($h, 0, $h.Length)
                            if ($method -ne 'HEAD') { $s.Write($bytes, [int]$a, [int]$n) }
                        }
                    } else {
                        $h = $ascii.GetBytes("HTTP/1.1 200 OK`r`nContent-Length: $len`r`nConnection: close`r`n`r`n")
                        $s.Write($h, 0, $h.Length)
                        if ($method -ne 'HEAD') {
                            if ($r.Mode -eq 'truncate') {
                                $s.Write($bytes, 0, [Math]::Min(1000, $len))
                            } elseif ($r.Mode -eq 'slow') {
                                $off = 0
                                while ($off -lt $len) {
                                    $n = [Math]::Min(2000, $len - $off)
                                    $s.Write($bytes, $off, $n); $s.Flush()
                                    $off += $n
                                    Start-Sleep -Milliseconds 300
                                }
                            } else {
                                $s.Write($bytes, 0, $len)
                            }
                        }
                    }
                }
                $s.Flush()
            } catch { } finally { try { $c.Close() } catch { } }
        }
    }).AddArgument($listener).AddArgument($routes).AddArgument($log)
    $handle = $ps.BeginInvoke()
    [pscustomobject]@{ Port = $port; Base = "http://127.0.0.1:$port"; Routes = $routes; Log = $log; Listener = $listener; Ps = $ps; Rs = $rs; Handle = $handle }
}

function Stop-TestServer {
    param($Server)
    try { $Server.Listener.Stop() } catch { }
    try { [void]$Server.Ps.EndInvoke($Server.Handle) } catch { }
    try { $Server.Ps.Dispose(); $Server.Rs.Dispose() } catch { }
}

# ---------------------------------------------------------------------------------------------------------------
Write-Host "temp folder: $tmp"
$server = $null
try {

# =================================================================================================================
Write-Section 'the scripts are ASCII, CRLF, parse cleanly'
foreach ($f in (@(Get-ChildItem -LiteralPath $scripts -Filter 'get-*.ps1') + @(Get-Item -LiteralPath $PSCommandPath))) {
    $bytes = [IO.File]::ReadAllBytes($f.FullName)
    $nonAscii = @($bytes | Where-Object { $_ -gt 127 }).Count
    Assert-Eq $nonAscii 0 "$($f.Name) is ASCII only"
    $lf = 0; $crlf = 0
    for ($i = 0; $i -lt $bytes.Length; $i++) {
        if ($bytes[$i] -eq 10) { if ($i -gt 0 -and $bytes[$i - 1] -eq 13) { $crlf++ } else { $lf++ } }
    }
    Assert-Eq $lf 0 "$($f.Name) has CRLF line endings only (bare LF: $lf)"
    $errs = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$errs)
    Assert-Eq @($errs).Count 0 "$($f.Name) parses without errors"
}
Assert-Eq @(Get-ChildItem -LiteralPath $scripts -Recurse -File | Where-Object { $_.Extension -in @('.dll', '.exe', '.zip', '.nupkg', '.part') }).Count 0 'no vendor binary or archive is under scripts\'

# =================================================================================================================
Write-Section 'status: an empty rig'
$rig = New-Rig 'empty'
$s = Get-Status @('-ExeDir', $rig.Bin) @{ LOCALAPPDATA = $rig.Local }
Assert-Eq $s.Exit 0 'status exits 0'
Assert-Eq $s.Lines.Count 13 'status prints all thirteen runtime lines'
Assert-Eq (($s.Map.Keys) -join ',') ($allRuntimeIds -join ',') 'status ids are in the fixed order'
foreach ($id in $allRuntimeIds) {
    $wantState = if ($id -eq 'dlss-nr') { 'NOTNEEDED' } else { 'MISSING' }
    Assert-Eq $s.Map[$id].State $wantState "$id is $wantState in an empty RTX 3080 rig"
    Assert-True ($s.Map[$id].Detail.Length -gt 20) "$id has a detail sentence"
    Assert-True ($s.Map[$id].Where -ne '') "$id has a where"
}
Assert-True ($s.Map['d3d12'].Detail -match 'Windows. own Direct3D 12') 'd3d12 detail says what missing costs'
Assert-True ($s.Map['fsr'].Detail -match 'unavailable') 'fsr detail says FSR is unavailable'
Assert-Eq $s.Map['d3d12'].Where (Join-Path $rig.Bin 'D3D12') 'MISSING d3d12 names the folder a fetch would fill'
Assert-Eq $s.Err '' 'status writes nothing to stderr'
Assert-True (-not ($s.Raw -cmatch '(?m)^(WARNING|VERBOSE|DEBUG):')) 'status stdout holds nothing but the lines'

Write-Section 'status: a full rig'
$rig = New-Rig 'full'
Add-Full $rig
$s = Get-Status @('-ExeDir', $rig.Bin) @{ LOCALAPPDATA = $rig.Local }
foreach ($id in $allRuntimeIds) { Assert-Eq $s.Map[$id].State 'OK' "$id is OK in a full rig" }
Assert-Eq $s.Map['d3d12'].Where (Join-Path $rig.Bin 'D3D12') 'd3d12 where'
Assert-Eq $s.Map['sdl'].Where $rig.Bin 'sdl where'
Assert-Eq $s.Map['dlss'].Where (Join-Path $rig.Bin 'dlss') 'dlss where'
Assert-Eq $s.Map['dlss-nr-compat'].Where (Join-Path $rig.Bin 'dlss-nr-compat') 'dlss-nr-compat where'
Assert-Eq $s.Map['dlss-int8'].Where (Join-Path $rig.Bin 'dlss-int8') 'dlss-int8 where'
Assert-Eq $s.Map['streamline'].Where (Join-Path $rig.Bin 'dlss') 'streamline is found in the flat dlss folder'
Assert-Eq $s.Map['fsr'].Where (Join-Path $rig.Bin 'fsr') 'fsr where'
Assert-Eq $s.Map['xess'].Where (Join-Path $rig.Bin 'xess') 'xess where'
Assert-Eq $s.Map['mfg'].Where (Join-Path $rig.Bin 'mfg') 'mfg where'
Assert-Eq $s.Map['shaders'].Where (Join-Path $rig.Bin 'shader-replace') 'shaders where'
Assert-True ($s.Map['d3d12'].Detail -match '1\.620\.2\.0') 'd3d12 detail names the version read from the file'

Write-Section 'status: -Json'
$r = Invoke-Script $orch @('-Status', '-Json', '-ExeDir', $rig.Bin) @{ LOCALAPPDATA = $rig.Local }
$j = $r.Out | ConvertFrom-Json
Assert-Eq @($j).Count 13 'json has thirteen entries'
Assert-Eq $j[0].id 'd3d12' 'json first id'
Assert-Eq $j[3].state 'OK' 'json state'
Assert-True ($r.Out -notmatch '[^\x00-\x7F]') 'json is ASCII'
$one = New-Rig 'json-one'
$r1 = Invoke-Script $orch @('-Status', '-Json', '-ExeDir', $one.Bin) @{ LOCALAPPDATA = $one.Local }
$j1 = $r1.Out | ConvertFrom-Json
Assert-Eq @($j1).Count 13 'json is an array'

# =================================================================================================================
Write-Section 'd3d12: version, signature, PE, place'
foreach ($case in @(
    @{ Name = 'v621'; Sdk = 621; State = 'OK' },
    @{ Name = 'v620'; Sdk = 620; State = 'OK' },
    @{ Name = 'v618'; Sdk = 618; State = 'INVALID' },
    @{ Name = 'v614'; Sdk = 614; State = 'INVALID' })) {
    $rg = New-Rig ('d3d-' + $case.Name)
    New-FakeAgility (Join-Path $rg.Bin 'D3D12\D3D12Core.dll') $case.Sdk
    $st = Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local }
    Assert-Eq $st.Map['d3d12'].State $case.State "Agility $($case.Sdk) is $($case.State)"
}
$rg = New-Rig 'd3d-old'
New-FakeAgility (Join-Path $rg.Bin 'D3D12\D3D12Core.dll') 618
$st = Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local }
Assert-True ($st.Map['d3d12'].Detail -match '1\.618' -and $st.Map['d3d12'].Detail -match '1\.620') 'INVALID version says found and expected'
$rg = New-Rig 'd3d-nover'
New-FakePe (Join-Path $rg.Bin 'D3D12\D3D12Core.dll')
Assert-Eq (Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local }).Map['d3d12'].State 'INVALID' 'a PE with no Agility version is INVALID'
$rg = New-Rig 'd3d-empty'
New-Item -ItemType Directory -Force -Path (Join-Path $rg.Bin 'D3D12') | Out-Null
[IO.File]::WriteAllBytes((Join-Path $rg.Bin 'D3D12\D3D12Core.dll'), [byte[]]@())
Assert-Eq (Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local }).Map['d3d12'].State 'INVALID' 'an empty D3D12Core.dll is INVALID'
$rg = New-Rig 'd3d-x86'
New-FakeAgility (Join-Path $rg.Bin 'D3D12\D3D12Core.dll') 620
New-FakePe (Join-Path $rg.Bin 'D3D12\D3D12Core.dll') 8192 0x14C
Assert-Eq (Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local }).Map['d3d12'].State 'INVALID' 'a 32-bit file is INVALID'
$rg = New-Rig 'd3d-text'
New-Item -ItemType Directory -Force -Path (Join-Path $rg.Bin 'D3D12') | Out-Null
[IO.File]::WriteAllText((Join-Path $rg.Bin 'D3D12\D3D12Core.dll'), ('text ' * 200))
Assert-Eq (Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local }).Map['d3d12'].State 'INVALID' 'a text file named D3D12Core.dll is INVALID'
$rg = New-Rig 'd3d-unsigned'
New-FakeAgility (Join-Path $rg.Bin 'D3D12\D3D12Core.dll') 620
$st = Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local; REBAR_RUNTIMES_SKIP_SIGNATURE = $null }
Assert-Eq $st.Map['d3d12'].State 'INVALID' 'an unsigned D3D12Core.dll is INVALID when signatures are checked'
Assert-True ($st.Map['d3d12'].Detail -match 'signed') 'the INVALID detail says it is the signature'
$rg = New-Rig 'd3d-case'
New-FakeAgility (Join-Path $rg.Bin 'D3D12\d3d12core.DLL') 620
Assert-Eq (Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local }).Map['d3d12'].State 'OK' 'file name case does not matter'
$rg = New-Rig 'd3d-wrong-place'
New-FakeAgility (Join-Path $rg.Root 'D3D12\D3D12Core.dll') 620
Assert-Eq (Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local }).Map['d3d12'].State 'MISSING' 'D3D12 beside the PARENT of rebar.exe does not count (rebar.exe looks only beside itself)'
$rg = New-Rig 'd3d-lad'
New-FakeAgility (Join-Path $rg.Local 'rebar\D3D12\D3D12Core.dll') 620
Assert-Eq (Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local }).Map['d3d12'].State 'MISSING' 'D3D12 under %LOCALAPPDATA% does not count (no switch exists)'

# =================================================================================================================
Write-Section 'PARTIAL and INVALID'
$rg = New-Rig 'partial'
Add-Files (Join-Path $rg.Bin 'dlss') @('nvngx_dlss.dll', 'sl.interposer.dll', 'sl.common.dll', 'sl.dlss_g.dll', 'sl.reflex.dll')
Add-Files (Join-Path $rg.Bin 'fsr') @('amd_fidelityfx_loader_dx12.dll', 'amd_fidelityfx_upscaler_dx12.dll')
$st = Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local }
Assert-Eq $st.Map['dlss'].State 'PARTIAL' 'one of two dlss models is PARTIAL'
Assert-True ($st.Map['dlss'].Detail -match 'nvngx_dlssg\.dll') 'PARTIAL names the missing model'
Assert-Eq $st.Map['streamline'].State 'PARTIAL' 'four of five streamline files is PARTIAL'
Assert-True ($st.Map['streamline'].Detail -match 'sl\.pcl\.dll') 'PARTIAL names sl.pcl.dll'
Assert-Eq $st.Map['fsr'].State 'PARTIAL' 'two of three fsr files is PARTIAL'
Assert-True ($st.Map['fsr'].Detail -match 'framegeneration') 'PARTIAL names the missing fsr file'
Assert-Eq $st.Map['fsr'].Where (Join-Path $rg.Bin 'fsr') 'PARTIAL where is that folder'
$rg = New-Rig 'invalid-pe'
Add-Files (Join-Path $rg.Bin 'dlss') $dlssNames
[IO.File]::WriteAllBytes((Join-Path $rg.Bin 'dlss\nvngx_dlssg.dll'), [byte[]](1, 2, 3))
$st = Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local }
Assert-Eq $st.Map['dlss'].State 'INVALID' 'a 3-byte nvngx_dlssg.dll is INVALID'
Assert-True ($st.Map['dlss'].Detail -match 'nvngx_dlssg\.dll') 'INVALID names the file'
$rg = New-Rig 'sig'
Add-Files (Join-Path $rg.Bin 'fsr') $fsrNames
$st = Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local; REBAR_RUNTIMES_SKIP_SIGNATURE = $null }
Assert-Eq $st.Map['fsr'].State 'INVALID' 'unsigned AMD files are INVALID when signatures are checked'
Add-Files (Join-Path $rg.Bin 'dlss') $dlssNames
$st = Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local; REBAR_RUNTIMES_SKIP_SIGNATURE = $null }
Assert-Eq $st.Map['dlss'].State 'INVALID' 'unsigned NVIDIA files are INVALID when signatures are checked'

# =================================================================================================================
Write-Section 'found elsewhere: REBAR_* variables, %LOCALAPPDATA%, REBAR_HOME, other layouts'
$rg = New-Rig 'env-dlss'
$ext = Join-Path $rg.Root 'extern dlss'
Add-Files $ext $dlssNames
$st = Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local; REBAR_DLSS_PATH = $ext }
Assert-Eq $st.Map['dlss'].State 'OK' 'REBAR_DLSS_PATH with models is OK'
Assert-Eq $st.Map['dlss'].Where $ext 'where is the REBAR_DLSS_PATH folder (a path with a space)'
Assert-Eq $st.Map['streamline'].State 'MISSING' 'streamline is not there just because the models are'
Add-Files $ext $slNames
$st = Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local; REBAR_DLSS_PATH = $ext }
Assert-Eq $st.Map['streamline'].State 'OK' 'REBAR_DLSS_PATH is one of the places Streamline is looked for'
Assert-Eq $st.Map['streamline'].Where $ext 'streamline where is that folder'

$rg = New-Rig 'lad-dlss'
Add-Files (Join-Path $rg.Local 'rebar\dlss') ($dlssNames + $slNames)
$st = Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local }
Assert-Eq $st.Map['dlss'].State 'OK' 'dlss under %LOCALAPPDATA%\rebar is OK'
Assert-Eq $st.Map['dlss'].Where (Join-Path $rg.Local 'rebar\dlss') 'dlss where is the %LOCALAPPDATA% folder'
Assert-True ($st.Map['dlss'].Detail -match 'REBAR_DLSS_PATH=') 'the detail says which variable rebar.exe needs'
Assert-Eq $st.Map['streamline'].State 'OK' 'streamline under %LOCALAPPDATA%\rebar\dlss is OK'

$rg = New-Rig 'home-fsr'
$home1 = Join-Path $rg.Root 'my home'
Add-Files (Join-Path $home1 'fsr') $fsrNames
$st = Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local; REBAR_HOME = $home1 }
Assert-Eq $st.Map['fsr'].State 'OK' 'fsr under REBAR_HOME is OK'
Assert-Eq $st.Map['fsr'].Where (Join-Path $home1 'fsr') 'fsr where is REBAR_HOME\fsr'
$st = Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local }
Assert-Eq $st.Map['fsr'].State 'MISSING' 'without REBAR_HOME that folder is not looked in'

$rg = New-Rig 'env-fsr'
$fx = Join-Path $rg.Root 'fx'
Add-Files $fx $fsrNames
$st = Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local; REBAR_FSR_PATH = $fx }
Assert-Eq $st.Map['fsr'].State 'OK' 'REBAR_FSR_PATH with the files is OK'
Assert-Eq $st.Map['fsr'].Where $fx 'fsr where is REBAR_FSR_PATH'
$rg = New-Rig 'env-fsr-wrong'
Add-Files (Join-Path $rg.Bin 'fsr') $fsrNames
$empty = Join-Path $rg.Root 'emptyfx'
New-Item -ItemType Directory -Force -Path $empty | Out-Null
$st = Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local; REBAR_FSR_PATH = $empty }
Assert-Eq $st.Map['fsr'].State 'OK' 'files beside rebar.exe are found even when REBAR_FSR_PATH names an empty folder'
Assert-True ($st.Map['fsr'].Detail -match 'REBAR_FSR_PATH is set to') 'but the detail warns that rebar.exe will use the variable'
$st = Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local; REBAR_FSR_PATH = (Join-Path $rg.Root 'nonexistent') }
Assert-Eq $st.Map['fsr'].State 'OK' 'a REBAR_FSR_PATH to a missing folder does not hide files beside rebar.exe'

$rg = New-Rig 'sl-dir'
Add-Files (Join-Path $rg.Bin 'streamline') $slNames
$st = Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local }
Assert-Eq $st.Map['streamline'].State 'OK' 'streamline\ beside rebar.exe is OK'
Assert-Eq $st.Map['streamline'].Where (Join-Path $rg.Bin 'streamline') 'streamline where'
$rg = New-Rig 'sl-env'
$sx = Join-Path $rg.Root 'slx'
Add-Files $sx $slNames
$st = Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local; REBAR_STREAMLINE_DIR = $sx }
Assert-Eq $st.Map['streamline'].State 'OK' 'REBAR_STREAMLINE_DIR is OK'
Assert-Eq $st.Map['streamline'].Where $sx 'REBAR_STREAMLINE_DIR where'

# a larp-layout root passed as -ExeDir: the exe is in <root>\bin
$rg = New-Rig 'larp-layout'
Add-Full $rg
$st = Get-Status @('-ExeDir', $rg.Root) @{ LOCALAPPDATA = $rg.Local }
Assert-Eq $st.Map['d3d12'].State 'OK' '-ExeDir <root> finds <root>\bin\rebar.exe and so bin\D3D12'
Assert-Eq $st.Map['dlss'].Where (Join-Path $rg.Bin 'dlss') 'bin\dlss of the larp layout'
$rg = New-Rig 'larp-root-mfg'
Add-Files (Join-Path $rg.Root 'mfg') @('winmm.dll')
$st = Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local }
Assert-Eq $st.Map['mfg'].State 'OK' 'mfg\winmm.dll in the PARENT of rebar.exe is OK (mods.rs looks there)'
Assert-Eq $st.Map['mfg'].Where (Join-Path $rg.Root 'mfg') 'mfg where is <root>\mfg'
$rg = New-Rig 'mfg-lad'
Add-Files (Join-Path $rg.Local 'rebar\mfg-unlocker') @('MFGUnlocker.dll')
Assert-Eq (Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local }).Map['mfg'].State 'OK' 'mfg under %LOCALAPPDATA%\rebar\mfg-unlocker is OK'
$rg = New-Rig 'mfg-env'
$mf = Join-Path $rg.Root 'x\MFG.dll'
New-FakePe $mf
$st = Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local; REBAR_MFG_UNLOCKER_DLL = $mf }
Assert-Eq $st.Map['mfg'].State 'OK' 'REBAR_MFG_UNLOCKER_DLL naming a file is OK'
$st = Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local; REBAR_MFG_UNLOCKER_DLL = (Join-Path $rg.Root 'x\nope.dll') }
Assert-Eq $st.Map['mfg'].State 'MISSING' 'REBAR_MFG_UNLOCKER_DLL naming a missing file is MISSING'
$rg = New-Rig 'mfg-beside-winmm'
New-FakePe (Join-Path $rg.Bin 'winmm.dll')
Assert-Eq (Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local }).Map['mfg'].State 'OK' 'a winmm.dll proxy beside rebar.exe is OK'
$rg = New-Rig 'mfg-bad'
New-Item -ItemType Directory -Force -Path (Join-Path $rg.Bin 'mfg') | Out-Null
[IO.File]::WriteAllText((Join-Path $rg.Bin 'mfg\MFGUnlocker.dll'), 'junk')
Assert-Eq (Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local }).Map['mfg'].State 'INVALID' 'a junk MFGUnlocker.dll is INVALID'

# the shaders
$rg = New-Rig 'shaders'
$sd = Join-Path $rg.Bin 'shader-replace'
New-Item -ItemType Directory -Force -Path $sd | Out-Null
Assert-Eq (Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local }).Map['shaders'].State 'INVALID' 'an empty shader-replace folder is INVALID'
[IO.File]::WriteAllBytes((Join-Path $sd 'abc.pixel.dxil'), [byte[]](1))
Assert-Eq (Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local }).Map['shaders'].State 'OK' 'a folder with a .dxil is OK'
$se = Join-Path $rg.Root 'sr-elsewhere'
New-Item -ItemType Directory -Force -Path $se | Out-Null
[IO.File]::WriteAllBytes((Join-Path $se 'abc.pixel.dxil'), [byte[]](1))
$st = Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local; REBAR_SHADER_REPLACE = $se }
Assert-Eq $st.Map['shaders'].Where $se 'REBAR_SHADER_REPLACE names the folder'
Assert-Eq (Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local; REBAR_SHADER_REPLACE = '0' }).Map['shaders'].State 'NOTNEEDED' 'REBAR_SHADER_REPLACE=0 is NOTNEEDED'
$rg = New-Rig 'shaders-tree'
$tree = Join-Path $rg.Root 'target\release'
New-Item -ItemType Directory -Force -Path $tree | Out-Null
[IO.File]::WriteAllText((Join-Path $tree 'rebar.exe'), 'x')
$trsr = Join-Path $rg.Root 'shader-replace'
New-Item -ItemType Directory -Force -Path $trsr | Out-Null
[IO.File]::WriteAllBytes((Join-Path $trsr 'abc.pixel.dxil'), [byte[]](1))
Assert-Eq (Get-Status @('-ExeDir', $tree) @{ LOCALAPPDATA = $rg.Local }).Map['shaders'].State 'OK' 'the build tree layout (..\..\shader-replace) is OK'

# =================================================================================================================
Write-Section 'NOTNEEDED (GPU) and being conservative'
$rg = New-Rig 'gpu'
function Get-GpuStatus { param([string]$Gpu, $Rg) (Get-Status @('-ExeDir', $Rg.Bin) @{ LOCALAPPDATA = $Rg.Local; REBAR_RUNTIMES_GPU = $Gpu }).Map }
$m = Get-GpuStatus 'AMD Radeon RX 7800 XT' $rg
Assert-Eq $m['dlss'].State 'NOTNEEDED' 'AMD: dlss NOTNEEDED'
Assert-Eq $m['streamline'].State 'NOTNEEDED' 'AMD: streamline NOTNEEDED'
Assert-Eq $m['mfg'].State 'NOTNEEDED' 'AMD: mfg NOTNEEDED'
Assert-Eq $m['fsr'].State 'MISSING' 'AMD: fsr is still needed'
Assert-Eq $m['d3d12'].State 'MISSING' 'AMD: d3d12 is still needed'
Assert-True ($m['dlss'].Detail -match 'NVIDIA RTX') 'NOTNEEDED detail says why'
$m = Get-GpuStatus 'NVIDIA GeForce RTX 4070 Ti' $rg
Assert-Eq $m['dlss'].State 'MISSING' 'RTX 40: dlss needed'
Assert-Eq $m['mfg'].State 'MISSING' 'RTX 40: Universal MFG-Unlocker needed in pure vodka'
Assert-Eq $m['dlss-nr'].State 'NOTNEEDED' 'RTX 40: signed dlss-nr is RTX 50 only'
Assert-Eq $m['dlss-nr-compat'].State 'MISSING' 'RTX 40: dlss-nr-compat (openNR) applies'
Assert-Eq $m['dlss-int8'].State 'NOTNEEDED' 'RTX 40: dlss-int8 is RTX 20/30 only'
$m = Get-GpuStatus 'NVIDIA GeForce RTX 5080' $rg
Assert-Eq $m['mfg'].State 'NOTNEEDED' 'RTX 50: native Blackwell MFG, unlocker not needed'
Assert-True ($m['mfg'].Detail -match 'native Blackwell') 'RTX 50 detail says native Blackwell'
Assert-Eq $m['dlss-nr'].State 'MISSING' 'RTX 50: signed dlss-nr applies'
Assert-Eq $m['dlss-nr-compat'].State 'NOTNEEDED' 'RTX 50: uses signed dlss-nr instead of compat'
Assert-Eq $m['dlss-int8'].State 'NOTNEEDED' 'RTX 50: dlss-int8 is RTX 20/30 only'
$m = Get-GpuStatus 'NVIDIA GeForce RTX 3060 Laptop GPU' $rg
Assert-Eq $m['mfg'].State 'MISSING' 'RTX 30: mfg needed'
Assert-Eq $m['dlss-int8'].State 'MISSING' 'RTX 30: dlss-int8 needed'
Assert-Eq $m['dlss-nr-compat'].State 'MISSING' 'RTX 30: dlss-nr-compat applies'
$m = Get-GpuStatus 'NVIDIA GeForce RTX 2070' $rg
Assert-Eq $m['mfg'].State 'MISSING' 'RTX 20: mfg needed'
$m = Get-GpuStatus 'NVIDIA GeForce GTX 1660 SUPER' $rg
Assert-Eq $m['dlss'].State 'NOTNEEDED' 'GTX: dlss NOTNEEDED'
Assert-Eq $m['mfg'].State 'NOTNEEDED' 'GTX: mfg NOTNEEDED'
$m = Get-GpuStatus 'unknown' $rg
Assert-Eq $m['dlss'].State 'MISSING' 'GPU not detected: dlss MISSING, not NOTNEEDED'
Assert-Eq $m['mfg'].State 'MISSING' 'GPU not detected: mfg MISSING'
$m = Get-GpuStatus 'Acme Graphics 9000' $rg
Assert-Eq $m['dlss'].State 'MISSING' 'unrecognised vendor: dlss MISSING'
$m = Get-GpuStatus 'NVIDIA Graphics Device' $rg
Assert-Eq $m['dlss'].State 'MISSING' 'NVIDIA but not recognisable: dlss MISSING'
$m = Get-GpuStatus 'Intel(R) UHD Graphics|NVIDIA GeForce RTX 3060 Laptop GPU' $rg
Assert-Eq $m['dlss'].State 'MISSING' 'hybrid laptop with an RTX: dlss MISSING'
Assert-Eq $m['mfg'].State 'MISSING' 'hybrid laptop with an RTX 30: mfg MISSING'
$m = Get-GpuStatus 'Intel(R) UHD Graphics|AMD Radeon(TM) Graphics' $rg
Assert-Eq $m['dlss'].State 'NOTNEEDED' 'Intel + AMD: dlss NOTNEEDED'
$rg = New-Rig 'gpu-present'
Add-Files (Join-Path $rg.Bin 'dlss') ($dlssNames + $slNames)
$m = Get-GpuStatus 'AMD Radeon RX 7800 XT' $rg
Assert-Eq $m['dlss'].State 'OK' 'files that are there are OK even on an AMD PC'
$real = Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local; REBAR_RUNTIMES_GPU = $null }
Assert-Eq $real.Lines.Count 13 'the real GPU detection (WMI) works and prints thirteen lines'

# =================================================================================================================
Write-Section 'arguments, -Exe, paths, cwd, host'
$r = Invoke-Script $orch @()
Assert-Eq $r.Exit 1 'no arguments: exit 1'
Assert-True ($r.Out -match 'usage') 'no arguments: usage'
Assert-Eq (Invoke-Script $orch @('-Fetch', 'bogus')).Exit 1 '-Fetch bogus: exit 1'
Assert-Eq (Invoke-Script $orch @('-Fetch', 'shaders')).Exit 1 '-Fetch shaders: exit 1 (cannot be fetched)'
Assert-Eq (Invoke-Script (Join-Path $scripts 'get-mfg-unlocker.ps1') @('-Version', '9.9', '-ExeDir', $rg.Bin)).Exit 1 'an unpinned -Version: exit 1'
Assert-Eq (Invoke-Script (Join-Path $scripts 'get-amd-fsr.ps1') @('-To', 'C:\a<b', '-ExeDir', $rg.Bin)).Exit 1 'a -To that is no path: exit 1'

$rg = New-Rig 'exearg'
Add-Full $rg
$st = Get-Status @('-Exe', (Join-Path $rg.Bin 'rebar.exe')) @{ LOCALAPPDATA = $rg.Local }
Assert-Eq $st.Map['fsr'].State 'OK' '-Exe <path to rebar.exe> works'
$st = Get-Status @('-ExeDir', (Join-Path $rg.Root 'no-such-folder')) @{ LOCALAPPDATA = $rg.Local }
Assert-Eq $st.Exit 0 '-ExeDir at a missing folder: warns, goes on (exit 0)'
Assert-Eq $st.Lines.Count 13 '-ExeDir at a missing folder: still thirteen lines'
Assert-Eq $st.Map['d3d12'].State 'MISSING' '-ExeDir at a missing folder: d3d12 MISSING'
$nofolder = Join-Path $rg.Root 'plain'
New-Item -ItemType Directory -Force -Path $nofolder | Out-Null
$st = Get-Status @('-ExeDir', $nofolder) @{ LOCALAPPDATA = $rg.Local }
Assert-Eq $st.Exit 0 '-ExeDir at a folder without rebar.exe: exit 0'
Assert-Eq $st.Lines.Count 13 '-ExeDir at a folder without rebar.exe: thirteen lines'
$v = Invoke-Script $orch @('-Status', '-Verbose', '-ExeDir', $nofolder) @{ LOCALAPPDATA = $rg.Local }
Assert-True (($v.Out + $v.Err) -match 'no rebar\.exe') '-Verbose says rebar.exe was not found'

# spaces + non-ASCII + brackets in the path
$uni = New-Rig ('caf' + [char]0xE9 + ' ' + [char]0x4E2D + ' [x] & y')
Add-Full $uni
$ru = Invoke-Script $orch @('-Status', '-Json', '-ExeDir', $uni.Bin) @{ LOCALAPPDATA = $uni.Local }
$ju = $ru.Out | ConvertFrom-Json
Assert-Eq @($ju | Where-Object { $_.state -eq 'OK' }).Count 13 'a path with spaces, non-ASCII, [] and &: all thirteen OK'
Assert-True ($ru.Out -notmatch '[^\x00-\x7F]') 'json output stays ASCII for a non-ASCII path'
Assert-True ($ju[0].where.Contains([string][char]0xE9)) 'the non-ASCII path round-trips through json'

# UNC
$unc = '\\localhost\' + ($rg.Bin.Substring(0, 1)) + '$' + $rg.Bin.Substring(2)
if (Test-Path -LiteralPath $unc -ErrorAction SilentlyContinue) {
    $su = Get-Status @('-ExeDir', $unc) @{ LOCALAPPDATA = $rg.Local }
    Assert-Eq $su.Map['d3d12'].State 'OK' 'a UNC -ExeDir works'
    Assert-True ($su.Map['d3d12'].Where.StartsWith('\\localhost\')) 'UNC where stays UNC'
} else { Skip-Test 'UNC admin share \\localhost\C$ is not reachable here' }

# a different current directory and a relative -ExeDir
$cwd = New-Item -ItemType Directory -Force -Path (Join-Path $tmp 'cwd')
$st = Get-Status @('-ExeDir', 'exearg\bin') @{ LOCALAPPDATA = $rg.Local } $tmp
Assert-Eq $st.Map['d3d12'].State 'OK' 'a relative -ExeDir is relative to the current directory'
$st = Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local } $cwd.FullName
Assert-Eq $st.Map['d3d12'].State 'OK' 'running from another current directory'

# %LOCALAPPDATA% unset or empty
$st = Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $null }
Assert-Eq $st.Exit 0 '%LOCALAPPDATA% unset: exit 0'
Assert-Eq $st.Lines.Count 13 '%LOCALAPPDATA% unset: thirteen lines'
$st = Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = '' }
Assert-Eq $st.Lines.Count 13 '%LOCALAPPDATA% empty: thirteen lines'

# 32-bit host
$ps32 = Join-Path $env:SystemRoot 'SysWOW64\WindowsPowerShell\v1.0\powershell.exe'
if (Test-Path -LiteralPath $ps32) {
    $s32 = Get-Status @('-ExeDir', $rg.Bin) @{ LOCALAPPDATA = $rg.Local } '' $ps32
    Assert-Eq $s32.Lines.Count 13 'the 32-bit PowerShell host prints thirteen lines'
    Assert-Eq $s32.Map['d3d12'].State 'OK' 'the 32-bit host sees the runtimes'
} else { Skip-Test 'no 32-bit PowerShell on this machine' }

# -Log
$logf = Join-Path $tmp 'log\run.log'
$null = Invoke-Script (Join-Path $scripts 'get-amd-fsr.ps1') @('-ExeDir', $rg.Bin, '-Log', $logf) @{ LOCALAPPDATA = $rg.Local }
Assert-True ((Test-Path -LiteralPath $logf) -and ((Get-Content -LiteralPath $logf -Raw) -match 'already supplied')) '-Log writes the report to a file (and creates its folder)'

# =================================================================================================================
Write-Section 'check before fetching: nothing is downloaded when everything is supplied'
$rg = New-Rig 'nodl'
Add-Full $rg
$trace = Join-Path $tmp 'trace-nodl.txt'
$unroutable = @{ LOCALAPPDATA = $rg.Local; REBAR_FETCH_BASE_OVERRIDE = 'http://10.255.255.1'; REBAR_FETCH_TRACE = $trace }
$r = Invoke-Script $orch @('-Fetch', 'all', '-ExeDir', $rg.Bin) $unroutable
Assert-Eq $r.Exit 0 '-Fetch all with everything OK: exit 0'
Assert-True ($r.Seconds -lt 15) '-Fetch all with everything OK is quick (no connection attempt)'
Assert-Eq (Get-TraceCount $trace) 0 '-Fetch all with everything OK: no network attempt traced'
Assert-True ($r.Out -match 'nothing to fetch') '-Fetch all says there is nothing to fetch'
Assert-Eq ((($r.Out -split "`r?`n") | Where-Object { ($_ -split "`t").Count -eq 4 }).Count) 13 '-Fetch prints all thirteen status lines afterwards'
foreach ($id in 'd3d12', 'sdl', 'dlss', 'dlss-rr', 'dlss-latewarp', 'dlss-nr', 'dlss-nr-compat', 'dlss-int8', 'streamline', 'fsr', 'xess', 'mfg') {
    $r = Invoke-Script $orch @('-Fetch', $id, '-ExeDir', $rg.Bin) $unroutable
    Assert-Eq $r.Exit 0 "-Fetch $id with it OK: exit 0"
}
Assert-Eq (Get-TraceCount $trace) 0 'no -Fetch <id> made a network attempt'
foreach ($sc in 'get-d3d12', 'get-sdl3', 'get-nvidia-dlss', 'get-dlss-rr', 'get-dlss-latewarp', 'get-dlss-nr', 'get-dlss-int8', 'get-amd-fsr', 'get-intel-xess', 'get-mfg-unlocker') {
    $r = Invoke-Script (Join-Path $scripts "$sc.ps1") @('-ExeDir', $rg.Bin) $unroutable
    Assert-Eq $r.Exit 0 "$sc.ps1 with it OK: exit 0"
    Assert-True ($r.Out -match 'already supplied') "$sc.ps1 says it is already supplied"
}
Assert-Eq (Get-TraceCount $trace) 0 'no get-*.ps1 made a network attempt when supplied'
$r = Invoke-Script $orch @('-Fetch', 'dlss,fsr', '-ExeDir', $rg.Bin) $unroutable
Assert-Eq $r.Exit 0 'a comma list works'
# found elsewhere also counts: everything via env / LOCALAPPDATA / REBAR_HOME
$rg2 = New-Rig 'nodl-elsewhere'
$ed = Join-Path $rg2.Root 'e-dlss'; Add-Files $ed ($dlssNames + $slNames + @('nvngx_dlssd.dll', 'nvngx_latewarp.dll'))
$ef = Join-Path $rg2.Root 'e-fsr'; Add-Files $ef $fsrNames
$ex = Join-Path $rg2.Root 'e-xess'; Add-Files $ex $xessNames
$ei = Join-Path $rg2.Root 'e-int8'; Add-Files $ei $int8Names
$es = Join-Path $rg2.Root 'e-sdl'; Add-Files $es @('SDL3.dll')
New-FakeAgility (Join-Path $rg2.Bin 'D3D12\D3D12Core.dll')
Add-Files (Join-Path $rg2.Local 'rebar\mfg') @('MFGUnlocker.dll')
$r = Invoke-Script $orch @('-Fetch', 'all', '-ExeDir', $rg2.Bin) @{ LOCALAPPDATA = $rg2.Local; REBAR_DLSS_PATH = $ed; REBAR_FSR_PATH = $ef; REBAR_XESS_PATH = $ex; REBAR_DLSS_INT8_DIR = $ei; REBAR_SDL_PATH = $es; REBAR_FETCH_BASE_OVERRIDE = 'http://10.255.255.1'; REBAR_FETCH_TRACE = $trace }
Assert-Eq $r.Exit 0 '-Fetch all with everything supplied through variables and %LOCALAPPDATA%: exit 0'
Assert-Eq (Get-TraceCount $trace) 0 '... and no network attempt'
# not needed also needs no download
$rg3 = New-Rig 'nodl-amd'
New-FakeAgility (Join-Path $rg3.Bin 'D3D12\D3D12Core.dll')
Add-Files $rg3.Bin @('SDL3.dll')
Add-Files (Join-Path $rg3.Bin 'fsr') $fsrNames
Add-Files (Join-Path $rg3.Bin 'xess') $xessNames
$r = Invoke-Script $orch @('-Fetch', 'all', '-ExeDir', $rg3.Bin) @{ LOCALAPPDATA = $rg3.Local; REBAR_RUNTIMES_GPU = 'AMD Radeon RX 7900 XTX'; REBAR_FETCH_BASE_OVERRIDE = 'http://10.255.255.1'; REBAR_FETCH_TRACE = $trace }
Assert-Eq $r.Exit 0 '-Fetch all on an AMD PC with d3d12 + sdl + fsr + xess supplied: exit 0 (dlss/mfg NOTNEEDED)'
Assert-Eq (Get-TraceCount $trace) 0 '... and no network attempt'

# -Check exit codes of the single scripts
$rgc = New-Rig 'check'
$r = Invoke-Script (Join-Path $scripts 'get-d3d12.ps1') @('-ExeDir', $rgc.Bin, '-Check')
Assert-Eq $r.Exit 2 'get-d3d12 -Check on a missing runtime: exit 2'
Assert-Eq (Invoke-Script (Join-Path $scripts 'get-amd-fsr.ps1') @('-ExeDir', $rgc.Bin, '-Check')).Exit 2 'get-amd-fsr -Check missing: exit 2'
Assert-Eq (Invoke-Script (Join-Path $scripts 'get-nvidia-dlss.ps1') @('-ExeDir', $rgc.Bin, '-Check')).Exit 2 'get-nvidia-dlss -Check missing: exit 2'
Assert-Eq (Invoke-Script (Join-Path $scripts 'get-mfg-unlocker.ps1') @('-ExeDir', $rgc.Bin, '-Check')).Exit 2 'get-mfg-unlocker -Check missing (RTX 30): exit 2'
Assert-Eq (Invoke-Script (Join-Path $scripts 'get-mfg-unlocker.ps1') @('-ExeDir', $rgc.Bin, '-Check') @{ REBAR_RUNTIMES_GPU = 'NVIDIA GeForce RTX 4090' }).Exit 2 'get-mfg-unlocker -Check missing on RTX 40 (pure vodka needs it): exit 2'
Assert-Eq (Invoke-Script (Join-Path $scripts 'get-mfg-unlocker.ps1') @('-ExeDir', $rgc.Bin, '-Check') @{ REBAR_RUNTIMES_GPU = 'NVIDIA GeForce RTX 5090' }).Exit 0 'get-mfg-unlocker -Check on RTX 50 (native Blackwell MFG): exit 0'
Assert-Eq (Invoke-Script (Join-Path $scripts 'get-intel-xess.ps1') @('-ExeDir', $rgc.Bin, '-Check')).Exit 2 'get-intel-xess -Check missing: exit 2'
Assert-Eq (Invoke-Script (Join-Path $scripts 'get-sdl3.ps1') @('-ExeDir', $rgc.Bin, '-Check')).Exit 2 'get-sdl3 -Check missing: exit 2'
Add-Full $rgc
Assert-Eq (Invoke-Script (Join-Path $scripts 'get-d3d12.ps1') @('-ExeDir', $rgc.Bin, '-Check')).Exit 0 'get-d3d12 -Check when OK: exit 0'
Assert-Eq (Invoke-Script (Join-Path $scripts 'get-amd-fsr.ps1') @('-ExeDir', $rgc.Bin, '-Check')).Exit 0 'get-amd-fsr -Check when OK: exit 0'
Assert-Eq (Invoke-Script (Join-Path $scripts 'get-intel-xess.ps1') @('-ExeDir', $rgc.Bin, '-Check')).Exit 0 'get-intel-xess -Check when OK: exit 0'
Assert-Eq (Invoke-Script (Join-Path $scripts 'get-sdl3.ps1') @('-ExeDir', $rgc.Bin, '-Check')).Exit 0 'get-sdl3 -Check when OK: exit 0'

# =================================================================================================================
Write-Section 'fetch with nothing to reach: exit 3, no half file left'
foreach ($c in @(
    @{ Script = 'get-d3d12.ps1'; Dir = 'D3D12' },
    @{ Script = 'get-nvidia-dlss.ps1'; Dir = 'dlss' },
    @{ Script = 'get-amd-fsr.ps1'; Dir = 'fsr' },
    @{ Script = 'get-mfg-unlocker.ps1'; Dir = 'mfg' })) {
    $rgn = New-Rig ('net-' + $c.Dir)
    $tr = Join-Path $tmp ("trace-net-" + $c.Dir + '.txt')
    $r = Invoke-Script (Join-Path $scripts $c.Script) @('-ExeDir', $rgn.Bin) @{ LOCALAPPDATA = $rgn.Local; REBAR_FETCH_TRACE = $tr }
    Assert-Eq $r.Exit 3 "$($c.Script): connection refused is a network failure (exit 3)"
    Assert-True ((Get-TraceCount $tr) -ge 1) "$($c.Script): the attempt was traced"
    $left = @()
    $d = Join-Path $rgn.Bin $c.Dir
    if (Test-Path -LiteralPath $d) { $left = @(Get-ChildItem -LiteralPath $d -Force -File | Where-Object { $_.Name -notlike '.rebar-*' }) }
    Assert-Eq $left.Count 0 "$($c.Script): no file is left behind after a network failure"
    Assert-True ($r.Out -match 'ERROR \(exit 3\)') "$($c.Script): the error is explained"
}
$rgn = New-Rig 'net-orch'
$r = Invoke-Script $orch @('-Fetch', 'fsr', '-ExeDir', $rgn.Bin) @{ LOCALAPPDATA = $rgn.Local }
Assert-Eq $r.Exit 3 'get-runtimes -Fetch fsr offline: exit 3'
Assert-True ($r.Out -match "fsr\tMISSING") 'get-runtimes prints the status afterwards (fsr still MISSING)'
$r = Invoke-Script $orch @('-Fetch', 'all', '-ExeDir', $rgn.Bin) @{ LOCALAPPDATA = $rgn.Local }
Assert-Eq $r.Exit 3 'get-runtimes -Fetch all offline: exit 3'

# =================================================================================================================
Write-Section 'a local server: 404, garbage, truncated, resume, redirect, proxy, no curl'
$server = Start-TestServer
$fsrBase = '/GPUOpen-LibrariesAndSDKs/FidelityFX-SDK/v2.4.0/Kits/FidelityFX/signedbin/'
$garbage = New-Object byte[] 3000
(New-Object Random 42).NextBytes($garbage)
foreach ($n in $fsrNames) { $server.Routes[$fsrBase + $n] = @{ Bytes = $garbage; Mode = 'normal' } }
$server.Routes['/GPUOpen-LibrariesAndSDKs/FidelityFX-SDK/v2.4.0/Kits/FidelityFX/docs/license.md'] = @{ Bytes = [Text.Encoding]::ASCII.GetBytes('licence'); Mode = 'normal' }
$fsrScript = Join-Path $scripts 'get-amd-fsr.ps1'

$rgs = New-Rig 'srv-garbage'
$r = Invoke-Script $fsrScript @('-ExeDir', $rgs.Bin) @{ LOCALAPPDATA = $rgs.Local; REBAR_FETCH_BASE_OVERRIDE = $server.Base }
Assert-Eq $r.Exit 4 'a file with the wrong SHA-256: exit 4'
Assert-True ($r.Out -match 'not the file this script is pinned to') 'the mismatch is explained'
$left = @(Get-ChildItem -LiteralPath (Join-Path $rgs.Bin 'fsr') -Force -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -notlike '.rebar-*' })
Assert-Eq $left.Count 0 'a hash mismatch removes the bad file and its .part'
Assert-Eq (Get-Status @('-ExeDir', $rgs.Bin) @{ LOCALAPPDATA = $rgs.Local }).Map['fsr'].State 'MISSING' 'after the mismatch the status is still MISSING'

foreach ($n in $fsrNames) { $server.Routes[$fsrBase + $n] = @{ Bytes = $garbage; Mode = '404' } }
$r = Invoke-Script $fsrScript @('-ExeDir', $rgs.Bin) @{ LOCALAPPDATA = $rgs.Local; REBAR_FETCH_BASE_OVERRIDE = $server.Base }
Assert-Eq $r.Exit 4 'HTTP 404: exit 4'
Assert-True ($r.Out -match 'HTTP 404') 'the 404 is named'
$left = @(Get-ChildItem -LiteralPath (Join-Path $rgs.Bin 'fsr') -Force -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -notlike '.rebar-*' })
Assert-Eq $left.Count 0 'a 404 leaves no file'

# interrupted download: only a .part, never the final name; the next run resumes
foreach ($n in $fsrNames) { $server.Routes[$fsrBase + $n] = @{ Bytes = (New-Object byte[] 5000); Mode = 'truncate' } }
$r = Invoke-Script $fsrScript @('-ExeDir', $rgs.Bin) @{ LOCALAPPDATA = $rgs.Local; REBAR_FETCH_BASE_OVERRIDE = $server.Base }
Assert-Eq $r.Exit 3 'a download cut short: exit 3'
$fdir = Join-Path $rgs.Bin 'fsr'
$parts = @(Get-ChildItem -LiteralPath $fdir -Force -File -Filter '*.part')
Assert-True ($parts.Count -ge 1) 'the interrupted download left a .part file'
Assert-True (-not (Test-Path -LiteralPath (Join-Path $fdir $fsrNames[0]))) 'the final file does not exist after an interruption'
Assert-Eq (Get-Status @('-ExeDir', $rgs.Bin) @{ LOCALAPPDATA = $rgs.Local }).Map['fsr'].State 'MISSING' 'a .part is not mistaken for a runtime'
$server.Log.Clear()
foreach ($n in $fsrNames) { $server.Routes[$fsrBase + $n] = @{ Bytes = $garbage; Mode = 'normal' } }
$r = Invoke-Script $fsrScript @('-ExeDir', $rgs.Bin) @{ LOCALAPPDATA = $rgs.Local; REBAR_FETCH_BASE_OVERRIDE = $server.Base }
Assert-Eq $r.Exit 4 'resumed then wrong hash: exit 4'
Assert-True (@($server.Log | Where-Object { $_ -match 'range=bytes=\d+-' }).Count -ge 1) 'the next run asked for the rest with a Range request (resume)'
$left = @(Get-ChildItem -LiteralPath $fdir -Force -File | Where-Object { $_.Name -notlike '.rebar-*' })
Assert-Eq $left.Count 0 'resume + mismatch leaves nothing'

# a redirect (GitHub's release URLs redirect)
$server.Routes[$fsrBase + $fsrNames[0]] = @{ Mode = 'redirect'; Location = '/real/loader.dll'; Bytes = @() }
$server.Routes['/real/loader.dll'] = @{ Bytes = $garbage; Mode = 'normal' }
$server.Log.Clear()
$r = Invoke-Script $fsrScript @('-ExeDir', $rgs.Bin) @{ LOCALAPPDATA = $rgs.Local; REBAR_FETCH_BASE_OVERRIDE = $server.Base }
Assert-True (@($server.Log | Where-Object { $_ -match '/real/loader.dll' }).Count -ge 1) 'a redirect is followed'
Assert-Eq $r.Exit 4 'a redirected file with the wrong hash: exit 4'

# no curl.exe: Invoke-WebRequest does it (404, refused, garbage)
$noCurl = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0'
foreach ($n in $fsrNames) { $server.Routes[$fsrBase + $n] = @{ Bytes = $garbage; Mode = 'normal' } }
$r = Invoke-Script $fsrScript @('-ExeDir', $rgs.Bin) @{ LOCALAPPDATA = $rgs.Local; REBAR_FETCH_BASE_OVERRIDE = $server.Base } '' $psExe $noCurl
Assert-Eq $r.Exit 4 'without curl.exe (Invoke-WebRequest): a wrong hash is exit 4'
foreach ($n in $fsrNames) { $server.Routes[$fsrBase + $n] = @{ Bytes = $garbage; Mode = '404' } }
$r = Invoke-Script $fsrScript @('-ExeDir', $rgs.Bin) @{ LOCALAPPDATA = $rgs.Local; REBAR_FETCH_BASE_OVERRIDE = $server.Base } '' $psExe $noCurl
Assert-Eq $r.Exit 4 'without curl.exe: 404 is exit 4'
$r = Invoke-Script $fsrScript @('-ExeDir', $rgs.Bin) @{ LOCALAPPDATA = $rgs.Local; REBAR_FETCH_BASE_OVERRIDE = 'http://127.0.0.1:9' } '' $psExe $noCurl
Assert-Eq $r.Exit 3 'without curl.exe: connection refused is exit 3'

# a proxy: the request goes to the proxy with the absolute URL (the host name cannot be resolved otherwise)
foreach ($n in $fsrNames) { $server.Routes[$fsrBase + $n] = @{ Bytes = $garbage; Mode = 'normal' } }
$server.Log.Clear()
$r = Invoke-Script $fsrScript @('-ExeDir', $rgs.Bin, '-Proxy', $server.Base) @{ LOCALAPPDATA = $rgs.Local; REBAR_FETCH_BASE_OVERRIDE = 'http://no-such-host.invalid' }
Assert-True (@($server.Log | Where-Object { $_ -match 'host=no-such-host\.invalid' }).Count -ge 1) '-Proxy sends curl through the proxy'
Assert-Eq $r.Exit 4 'via the proxy the file arrives (and fails its pin): exit 4'
$server.Log.Clear()
$r = Invoke-Script $fsrScript @('-ExeDir', $rgs.Bin, '-Proxy', $server.Base) @{ LOCALAPPDATA = $rgs.Local; REBAR_FETCH_BASE_OVERRIDE = 'http://no-such-host.invalid' } '' $psExe $noCurl
Assert-True (@($server.Log | Where-Object { $_ -match 'host=no-such-host\.invalid' }).Count -ge 1) '-Proxy sends Invoke-WebRequest through the proxy'
$r = Invoke-Script $fsrScript @('-ExeDir', $rgs.Bin) @{ LOCALAPPDATA = $rgs.Local; REBAR_FETCH_BASE_OVERRIDE = 'http://no-such-host.invalid' }
Assert-Eq $r.Exit 3 'an unresolvable host (DNS failure): exit 3'

# d3d12 against a server with no ranges and a wrong-size archive
$nupath = '/v3-flatcontainer/microsoft.direct3d.d3d12/1.620.2/microsoft.direct3d.d3d12.1.620.2.nupkg'
$server.Routes[$nupath] = @{ Bytes = $garbage; Mode = 'noranges' }
$rgd = New-Rig 'srv-d3d12'
$r = Invoke-Script (Join-Path $scripts 'get-d3d12.ps1') @('-ExeDir', $rgd.Bin) @{ LOCALAPPDATA = $rgd.Local; REBAR_FETCH_BASE_OVERRIDE = $server.Base }
Assert-Eq $r.Exit 4 'd3d12: a wrong package (no ranges, wrong size): exit 4'
Assert-True (-not (Test-Path -LiteralPath (Join-Path $rgd.Bin 'D3D12\D3D12Core.dll'))) 'd3d12: nothing installed'
$server.Routes[$nupath] = @{ Bytes = $garbage; Mode = '404' }
Assert-Eq (Invoke-Script (Join-Path $scripts 'get-d3d12.ps1') @('-ExeDir', $rgd.Bin) @{ LOCALAPPDATA = $rgd.Local; REBAR_FETCH_BASE_OVERRIDE = $server.Base }).Exit 4 'd3d12: HTTP 404: exit 4'

# Ctrl+C / killed mid-way: lock released, .part stays, final does not exist, next run is not blocked
$rgk = New-Rig 'srv-kill'
$slow = New-Object byte[] 400000
foreach ($n in $fsrNames) { $server.Routes[$fsrBase + $n] = @{ Bytes = $slow; Mode = 'slow' } }
$p = Invoke-Script $fsrScript @('-ExeDir', $rgk.Bin) @{ LOCALAPPDATA = $rgk.Local; REBAR_FETCH_BASE_OVERRIDE = $server.Base } -Start
Start-Sleep -Seconds 4
$kd = Join-Path $rgk.Bin 'fsr'
$sawPart = [bool](Get-ChildItem -LiteralPath $kd -Force -File -Filter '*.part' -ErrorAction SilentlyContinue)
try { $p.Kill() } catch { }
$p.WaitForExit()
Start-Sleep -Milliseconds 800
Assert-True $sawPart 'while downloading there is a .part'
Assert-True (-not (Test-Path -LiteralPath (Join-Path $kd $fsrNames[0]))) 'a killed run leaves no final file'
Assert-True (-not (Test-Path -LiteralPath (Join-Path $kd '.rebar-fetch.lock'))) 'a killed run releases (deletes) its lock file'
Assert-Eq (Get-Status @('-ExeDir', $rgk.Bin) @{ LOCALAPPDATA = $rgk.Local }).Map['fsr'].State 'MISSING' 'after a kill the status is MISSING, not PARTIAL'
foreach ($n in $fsrNames) { $server.Routes[$fsrBase + $n] = @{ Bytes = $garbage; Mode = 'normal' } }
$r = Invoke-Script $fsrScript @('-ExeDir', $rgk.Bin) @{ LOCALAPPDATA = $rgk.Local; REBAR_FETCH_BASE_OVERRIDE = $server.Base }
Assert-Eq $r.Exit 4 'the run after a kill goes on (and ends at the hash check)'

# =================================================================================================================
Write-Section 'target problems: not writable, disk space, lock'
$rgt = New-Rig 'target'
$r = Invoke-Script (Join-Path $scripts 'get-d3d12.ps1') @('-ExeDir', $rgt.Bin, '-To', 'Z:\no\such\drive\D3D12') @{ LOCALAPPDATA = $rgt.Local }
Assert-Eq $r.Exit 5 'd3d12: a target on a missing drive: exit 5'
Assert-True ($r.Out -match 'elevated') 'd3d12: says to run elevated or copy rebar.exe (there is no fallback folder)'
$r = Invoke-Script (Join-Path $scripts 'get-nvidia-dlss.ps1') @('-ExeDir', 'Z:\no\such\drive\bin') @{ LOCALAPPDATA = $rgt.Local }
Assert-Eq $r.Exit 5 'dlss: rebar.exe on an unwritable place: exit 5'
Assert-True ($r.Out.Contains((Join-Path $rgt.Local 'rebar\dlss'))) 'dlss: names the %LOCALAPPDATA%\rebar\dlss fallback'
Assert-True ($r.Out -match 'REBAR_DLSS_PATH=') 'dlss: names the exact REBAR_DLSS_PATH to set'
$r = Invoke-Script (Join-Path $scripts 'get-amd-fsr.ps1') @('-ExeDir', 'Z:\no\such\drive\bin') @{ LOCALAPPDATA = $rgt.Local }
Assert-Eq $r.Exit 5 'fsr: unwritable: exit 5'
Assert-True ($r.Out -match 'REBAR_FSR_PATH=') 'fsr: names REBAR_FSR_PATH'
$r = Invoke-Script (Join-Path $scripts 'get-mfg-unlocker.ps1') @('-ExeDir', 'Z:\no\such\drive\bin') @{ LOCALAPPDATA = $rgt.Local }
Assert-Eq $r.Exit 5 'mfg: unwritable: exit 5'
Assert-True ($r.Out.Contains((Join-Path $rgt.Local 'rebar\mfg-unlocker'))) 'mfg: names the %LOCALAPPDATA%\rebar\mfg-unlocker fallback'
$r = Invoke-Script (Join-Path $scripts 'get-amd-fsr.ps1') @('-ExeDir', 'Z:\no\such\drive\bin', '-Fallback') @{ LOCALAPPDATA = $rgt.Local }
Assert-True ($r.Out.Contains((Join-Path $rgt.Local 'rebar\fsr'))) '-Fallback takes the %LOCALAPPDATA%\rebar\fsr folder'
Assert-Eq $r.Exit 3 '-Fallback then goes on to the download (refused: exit 3)'
$r = Invoke-Script $orch @('-Fetch', 'fsr', '-ExeDir', 'Z:\no\such\drive\bin') @{ LOCALAPPDATA = $rgt.Local }
Assert-Eq $r.Exit 5 'get-runtimes passes exit 5 up'
$fileTarget = Join-Path $tmp 'a-file'
[IO.File]::WriteAllText($fileTarget, 'x')
Assert-Eq (Invoke-Script (Join-Path $scripts 'get-amd-fsr.ps1') @('-ExeDir', $rgt.Bin, '-To', $fileTarget) @{ LOCALAPPDATA = $rgt.Local }).Exit 5 'a target that is a file: exit 5'
# no LOCALAPPDATA and no fallback
$r = Invoke-Script (Join-Path $scripts 'get-amd-fsr.ps1') @('-ExeDir', 'Z:\no\such\drive\bin') @{ LOCALAPPDATA = $null }
Assert-Eq $r.Exit 5 'unwritable with %LOCALAPPDATA% unset: exit 5'

# disk space
$rgf = New-Rig 'disk'
$r = Invoke-Script (Join-Path $scripts 'get-amd-fsr.ps1') @('-ExeDir', $rgf.Bin) @{ LOCALAPPDATA = $rgf.Local; REBAR_FETCH_FAKE_FREE_BYTES = '1000' }
Assert-Eq $r.Exit 6 'not enough disk space: exit 6'
Assert-True ($r.Out -match 'Not enough disk space') 'the disk message is explained'
Assert-Eq (Invoke-Script $orch @('-Fetch', 'all', '-ExeDir', $rgf.Bin) @{ LOCALAPPDATA = $rgf.Local; REBAR_FETCH_FAKE_FREE_BYTES = '1000' }).Exit 6 'get-runtimes passes exit 6 up'

# two instances: the second waits for the first's lock, then gives up with exit 5
$rgl = New-Rig 'lock'
$ld = Join-Path $rgl.Bin 'fsr'
New-Item -ItemType Directory -Force -Path $ld | Out-Null
$holder = New-Object IO.FileStream((Join-Path $ld '.rebar-fetch.lock'), [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
try {
    $r = Invoke-Script (Join-Path $scripts 'get-amd-fsr.ps1') @('-ExeDir', $rgl.Bin) @{ LOCALAPPDATA = $rgl.Local; REBAR_FETCH_LOCK_WAIT_S = '2' }
    Assert-Eq $r.Exit 5 'a held lock: the second instance waits, then exit 5'
    Assert-True ($r.Out -match 'Another fetch') 'the lock message is explained'
} finally { $holder.Dispose() }
Remove-Item -LiteralPath (Join-Path $ld '.rebar-fetch.lock') -Force -ErrorAction SilentlyContinue
$holder = New-Object IO.FileStream((Join-Path $ld '.rebar-fetch.lock'), [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
$p2 = Invoke-Script (Join-Path $scripts 'get-amd-fsr.ps1') @('-ExeDir', $rgl.Bin) @{ LOCALAPPDATA = $rgl.Local; REBAR_FETCH_LOCK_WAIT_S = '30' } -Start
Start-Sleep -Seconds 3
$holder.Dispose()
Assert-True ($p2.WaitForExit(60000)) 'the second instance goes on when the first lets go'
Assert-Eq $p2.ExitCode 3 'and then does its own work (here: refused connection, exit 3)'

# =================================================================================================================
Write-Section 'in-process: the library'
. (Join-Path $scripts 'get-common.ps1')
Initialize-Fetch
$env:LOCALAPPDATA = Join-Path $tmp 'lad-inproc'
$env:REBAR_RUNTIMES_SKIP_SIGNATURE = '1'
foreach ($k in @([Environment]::GetEnvironmentVariables().Keys)) { if ($k -like 'REBAR_*' -and $k -notin @('REBAR_RUNTIMES_SKIP_SIGNATURE')) { Remove-Item "Env:$k" -ErrorAction SilentlyContinue } }
$env:REBAR_RUNTIMES_GPU = 'NVIDIA GeForce RTX 3080'

# TLS 1.2 on an old default
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls
Initialize-Fetch
Assert-True (([int][Net.ServicePointManager]::SecurityProtocol -band 3072) -eq 3072) 'Initialize-Fetch turns TLS 1.2 on'

# PE / Agility
$lib = Join-Path $tmp 'lib'
New-FakePe (Join-Path $lib 'a.dll')
Assert-Eq (Test-PeFile (Join-Path $lib 'a.dll')) $null 'a fake PE passes Test-PeFile'
[IO.File]::WriteAllBytes((Join-Path $lib 'short.dll'), [byte[]](0x4D, 0x5A))
Assert-True ([bool](Test-PeFile (Join-Path $lib 'short.dll'))) 'a 2-byte MZ fails Test-PeFile'
New-FakeAgility (Join-Path $lib 'ag.dll') 620 2
$av = Get-AgilityVersion (Join-Path $lib 'ag.dll')
Assert-Eq $av.Sdk 620 'Get-AgilityVersion reads the sdk'
Assert-Eq $av.Text '1.620.2.0' 'Get-AgilityVersion reads the whole version'
New-FakeAgility (Join-Path $lib 'sys.dll') 0 0 10
Assert-Eq (Get-AgilityVersion (Join-Path $lib 'sys.dll')) $null 'a 10.x file version is no Agility runtime (agility.rs: major 1, minor >= 600)'
New-FakeAgility (Join-Path $lib 'old.dll') 599 0 1
Assert-Eq (Get-AgilityVersion (Join-Path $lib 'old.dll')) $null '1.599 is no Agility runtime'

# signatures, for real, against a Microsoft-signed system file
$script:FetchNoSig = $false
$k32 = Join-Path $env:SystemRoot 'System32\kernel32.dll'
Assert-Eq (Test-VendorSignature $k32 '^CN=Microsoft (Corporation|Windows)' 'Microsoft') $null 'a Microsoft-signed system DLL passes the Microsoft check'
Assert-True ([bool](Test-VendorSignature $k32 'NVIDIA' 'NVIDIA')) 'a Microsoft-signed DLL fails the NVIDIA check'
Assert-True ([bool](Test-VendorSignature (Join-Path $lib 'a.dll') 'NVIDIA' 'NVIDIA')) 'an unsigned file fails'
Assert-True ([bool](Test-VendorSignature (Join-Path $lib 'nonexistent.dll') 'NVIDIA' 'NVIDIA')) 'a missing file fails (no crash)'
$script:FetchNoSig = $true

# free space and writability
Assert-True ((Get-FreeBytes $tmp) -gt 0) 'Get-FreeBytes works on a temp folder'
Assert-True ((Get-FreeBytes (Join-Path $tmp 'not\yet\there')) -gt 0) 'Get-FreeBytes asks the nearest existing parent'
Assert-True ((Get-FreeBytes 'Z:\nothing') -le 0 -or $true) 'Get-FreeBytes does not throw on a missing drive'
Assert-Eq (Test-Writable (Join-Path $tmp 'w1\w2')) $null 'Test-Writable creates and proves a folder'
Assert-True ([bool](Test-Writable 'Z:\none\such')) 'Test-Writable reports a missing drive'

# proxy choice
$script:FetchProxy = 'http://proxy.example:3128'
Assert-Eq (Get-ProxyFor 'https://github.com/x') 'http://proxy.example:3128' '-Proxy wins'
$script:FetchProxy = ''

# URL override and tracing
$env:REBAR_FETCH_BASE_OVERRIDE = 'http://127.0.0.1:9'
Assert-Eq (Resolve-FetchUrl 'https://github.com/a/b?c=d') 'http://127.0.0.1:9/a/b?c=d' 'REBAR_FETCH_BASE_OVERRIDE replaces scheme and host'
Remove-Item Env:REBAR_FETCH_BASE_OVERRIDE
Assert-Eq (Resolve-FetchUrl 'https://github.com/a') 'https://github.com/a' 'without the override the URL is unchanged'

# error mapping
Assert-Eq (Get-FetchExit ([pscustomobject]@{ Exception = (New-FetchError 4 'x') })) 4 'Get-FetchExit reads the FetchExit code'
Assert-Eq (Get-FetchExit ([pscustomobject]@{ Exception = (New-Object UnauthorizedAccessException 'x') })) 5 'UnauthorizedAccess is exit 5'
Assert-Eq (Get-FetchExit ([pscustomobject]@{ Exception = (New-Object IO.InvalidDataException 'x') })) 4 'InvalidData (a corrupt zip) is exit 4'
Assert-Eq (New-HttpError 'u' 404 '').Data['FetchExit'] 4 'HTTP 404 is exit 4'
Assert-Eq (New-HttpError 'u' 429 '').Data['FetchExit'] 3 'HTTP 429 (rate limit) is exit 3'
Assert-Eq (New-HttpError 'u' 503 '').Data['FetchExit'] 3 'HTTP 503 is exit 3'
Assert-Eq (New-HttpError 'u' $null 'dns').Data['FetchExit'] 3 'no response is exit 3'

function Get-ExitOf {
    param([scriptblock]$Block)
    try { & $Block | Out-Null; return 0 } catch { return (Get-FetchExit $_) }
}

# ---- Install-Verified: a loaded DLL is set aside, a held file is an error
Write-Section 'in-process: install over a locked file'
$ins = Join-Path $tmp 'install'
New-Item -ItemType Directory -Force -Path $ins | Out-Null
Add-Type -Namespace RebarTest -Name Native -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode, SetLastError = true)]
public static extern System.IntPtr LoadLibraryW(string path);
[System.Runtime.InteropServices.DllImport("kernel32.dll")]
public static extern bool FreeLibrary(System.IntPtr h);
'@
$loaded = Join-Path $ins 'loaded.dll'
Copy-Item -LiteralPath (Join-Path $env:SystemRoot 'System32\version.dll') -Destination $loaded
$h = [RebarTest.Native]::LoadLibraryW($loaded)
Assert-True ($h -ne [IntPtr]::Zero) 'a DLL is loaded into this process (test setup)'
$newPe = Join-Path $ins 'loaded.dll.part'
New-FakePe $newPe
$newHash = Get-Sha256 $newPe
$res = Get-ExitOf { Install-Verified $newPe $loaded $newHash }
Assert-Eq $res 0 'a DLL loaded by a running process is replaced (the old copy is set aside)'
Assert-Eq (Get-Sha256 $loaded) $newHash 'the new file is in place'
[void][RebarTest.Native]::FreeLibrary($h)

# a file another process holds open (no sharing): not replaceable, not renamable: exit 5 with advice
$held = Join-Path $ins 'held.dll'
New-FakePe $held
$holdStream = New-Object IO.FileStream($held, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::None)
try {
    $part2 = Join-Path $ins 'held.dll.part'
    New-FakePe $part2
    $res = Get-ExitOf { Install-Verified $part2 $held (Get-Sha256 $part2) }
    Assert-Eq $res 5 'a file held open by another process: exit 5'
    $msg = ''
    try { Install-Verified $part2 $held '' } catch { $msg = $_.Exception.Message }
    Assert-True ($msg -match 'Close rebar\.exe') 'the message tells the user to close rebar.exe'
    Assert-True (-not (Test-Path -LiteralPath $part2)) 'the temp file of a failed install is removed'
} finally { $holdStream.Dispose() }
# a file that is not what it was said to be after install (antivirus rewrote it): removed, exit 4
$swap = Join-Path $ins 'swap.dll'
$part3 = Join-Path $ins 'swap.dll.part'
New-FakePe $part3
$res = Get-ExitOf { Install-Verified $part3 $swap ('0' * 64) }
Assert-Eq $res 4 'an installed file that does not match its hash is exit 4'
Assert-True (-not (Test-Path -LiteralPath $swap)) '... and it is removed'
# the .old-* leftovers are tidied
Set-Content -LiteralPath (Join-Path $ins 'tidy.dll.old-20200101000000') 'x'
$part4 = Join-Path $ins 'tidy.dll.part'
New-FakePe $part4
Install-Verified $part4 (Join-Path $ins 'tidy.dll') ''
Assert-True (-not (Test-Path -LiteralPath (Join-Path $ins 'tidy.dll.old-20200101000000'))) 'files set aside earlier are tidied after an install'

# ---- Install-ZipItems against the local server
Write-Section 'in-process: zip handling (ranged read, whole archive, corrupt, wrong pin)'
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
function New-FakeZip {
    param([string]$Path, $Entries)
    if (Test-Path -LiteralPath $Path) { Remove-Item -LiteralPath $Path -Force }
    $z = [IO.Compression.ZipFile]::Open($Path, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($k in $Entries.Keys) {
            $b = [byte[]]$Entries[$k]
            $e = $z.CreateEntry($k, [IO.Compression.CompressionLevel]::Optimal)
            $s = $e.Open()
            try { $s.Write($b, 0, $b.Length) } finally { $s.Dispose() }
        }
    } finally { $z.Dispose() }
}
$zd = Join-Path $tmp 'zip'
New-Item -ItemType Directory -Force -Path $zd | Out-Null
New-FakePe (Join-Path $zd 'src-a.dll') 60000
New-FakePe (Join-Path $zd 'src-b.dll') 30000
$bytesA = [IO.File]::ReadAllBytes((Join-Path $zd 'src-a.dll'))
$bytesB = [IO.File]::ReadAllBytes((Join-Path $zd 'src-b.dll'))
$shaA = Get-Sha256 (Join-Path $zd 'src-a.dll')
$shaB = Get-Sha256 (Join-Path $zd 'src-b.dll')
$entries = [ordered]@{ 'bin/x64/a.dll' = $bytesA; 'bin/x64/b.dll' = $bytesB; 'license.txt' = [Text.Encoding]::ASCII.GetBytes('the licence') }
New-FakeZip (Join-Path $zd 'ok.zip') $entries
$zipBytes = [IO.File]::ReadAllBytes((Join-Path $zd 'ok.zip'))
$server.Routes['/z/ok.zip'] = @{ Bytes = $zipBytes; Mode = 'normal' }
$server.Routes['/z/noranges.zip'] = @{ Bytes = $zipBytes; Mode = 'noranges' }
$bad = $zipBytes.Clone()
$flip = 30 + 'bin/x64/a.dll'.Length + 3
$bad[$flip] = $bad[$flip] -bxor 0xFF
$bad[$flip + 1] = $bad[$flip + 1] -bxor 0xFF
$server.Routes['/z/corrupt.zip'] = @{ Bytes = $bad; Mode = 'normal' }
$notzip = New-Object byte[] 5000
(New-Object Random 7).NextBytes($notzip)
$server.Routes['/z/notzip.zip'] = @{ Bytes = $notzip; Mode = 'normal' }
$items = @(
    @{ Pattern = '^bin/x64/a\.dll$'; Name = 'a.dll'; Sha = $shaA; Kind = ''; Optional = $false },
    @{ Pattern = '^bin/x64/b\.dll$'; Name = 'b.dll'; Sha = $shaB; Kind = ''; Optional = $false },
    @{ Pattern = '^license\.txt$'; Name = 'lic.txt'; Sha = ''; Kind = ''; Optional = $true },
    @{ Pattern = '^no-such-entry\.txt$'; Name = 'nothing.txt'; Sha = ''; Kind = ''; Optional = $true }
)
$env:REBAR_FETCH_TRACE = Join-Path $tmp 'trace-inproc.txt'

$d1 = Join-Path $tmp 'z1'
New-Item -ItemType Directory -Force -Path $d1 | Out-Null
$server.Log.Clear()
$res = Get-ExitOf { Install-ZipItems -Url "$($server.Base)/z/ok.zip" -Dir $d1 -Items $items -ArchiveName 'ok.zip' -ArchiveSize $zipBytes.Length }
Assert-Eq $res 0 'ranged: the zip items install'
Assert-Eq (Get-Sha256 (Join-Path $d1 'a.dll')) $shaA 'ranged: a.dll has the right hash'
Assert-Eq (Get-Sha256 (Join-Path $d1 'b.dll')) $shaB 'ranged: b.dll has the right hash'
Assert-True (Test-Path -LiteralPath (Join-Path $d1 'lic.txt')) 'ranged: the optional licence is saved'
Assert-True (-not (Test-Path -LiteralPath (Join-Path $d1 'nothing.txt'))) 'ranged: an optional missing entry is ignored'
Assert-Eq @($server.Log | Where-Object { $_ -match '^GET /z/ok\.zip range= ' }).Count 0 'ranged: the archive was never fetched whole'
Assert-True (@($server.Log | Where-Object { $_ -match '^GET /z/ok\.zip range=bytes=' }).Count -ge 2) 'ranged: only parts were asked for'
Assert-Eq @(Get-ChildItem -LiteralPath $d1 -Force -File -Filter '*.part').Count 0 'ranged: no .part is left'

$d2 = Join-Path $tmp 'z2'
New-Item -ItemType Directory -Force -Path $d2 | Out-Null
$res = Get-ExitOf { Install-ZipItems -Url "$($server.Base)/z/noranges.zip" -Dir $d2 -Items $items -ArchiveName 'noranges.zip' -ArchiveSize $zipBytes.Length }
Assert-Eq $res 0 'no range support: the whole archive route installs the items'
Assert-Eq (Get-Sha256 (Join-Path $d2 'a.dll')) $shaA 'whole archive: a.dll has the right hash'
Assert-Eq @(Get-ChildItem -LiteralPath $d2 -Force -File | Where-Object { $_.Name -like '*.part' -or $_.Name -like '*.zip*' }).Count 0 'whole archive: the archive and parts are removed'

$d3 = Join-Path $tmp 'z3'
New-Item -ItemType Directory -Force -Path $d3 | Out-Null
$res = Get-ExitOf { Install-ZipItems -Url "$($server.Base)/z/corrupt.zip" -Dir $d3 -Items $items -ArchiveName 'corrupt.zip' }
Assert-Eq $res 4 'a corrupt entry in the zip: exit 4'
Assert-True (-not (Test-Path -LiteralPath (Join-Path $d3 'a.dll'))) 'a corrupt entry is not installed'
Assert-Eq @(Get-ChildItem -LiteralPath $d3 -Force -File -Filter '*.part').Count 0 'a corrupt entry leaves no .part'

$d4 = Join-Path $tmp 'z4'
New-Item -ItemType Directory -Force -Path $d4 | Out-Null
$res = Get-ExitOf { Install-ZipItems -Url "$($server.Base)/z/notzip.zip" -Dir $d4 -Items $items -ArchiveName 'notzip.zip' }
Assert-Eq $res 4 'something that is no zip at all: exit 4'
Assert-Eq @(Get-ChildItem -LiteralPath $d4 -Force -File).Count 0 'no zip: nothing left'

$d5 = Join-Path $tmp 'z5'
New-Item -ItemType Directory -Force -Path $d5 | Out-Null
$wrong = @(@{ Pattern = '^bin/x64/a\.dll$'; Name = 'a.dll'; Sha = ('A' * 64); Kind = ''; Optional = $false })
$res = Get-ExitOf { Install-ZipItems -Url "$($server.Base)/z/ok.zip" -Dir $d5 -Items $wrong -ArchiveName 'ok.zip' }
Assert-Eq $res 4 'a wrong pin on a zip entry: exit 4'
Assert-True (-not (Test-Path -LiteralPath (Join-Path $d5 'a.dll'))) 'a wrong pin installs nothing'
Assert-Eq @(Get-ChildItem -LiteralPath $d5 -Force -File).Count 0 'a wrong pin leaves nothing'

$res = Get-ExitOf { Install-ZipItems -Url "$($server.Base)/z/ok.zip" -Dir $d5 -Items $items -ArchiveName 'ok.zip' -ArchiveSize 12345 }
Assert-Eq $res 4 'an archive of another size than pinned: exit 4'
$required = @(@{ Pattern = '^missing/entry\.dll$'; Name = 'entry.dll'; Sha = ''; Kind = ''; Optional = $false })
Assert-Eq (Get-ExitOf { Install-ZipItems -Url "$($server.Base)/z/ok.zip" -Dir $d5 -Items $required -ArchiveName 'ok.zip' }) 4 'a required entry that is not in the archive: exit 4'
Assert-Eq (Get-ExitOf { Install-ZipItems -Url "$($server.Base)/z/nothing-here.zip" -Dir $d5 -Items $items -ArchiveName 'x.zip' }) 4 'a zip URL that 404s: exit 4'
Assert-Eq (Get-ExitOf { Install-ZipItems -Url 'http://127.0.0.1:9/z/ok.zip' -Dir $d5 -Items $items -ArchiveName 'x.zip' }) 3 'a zip server that is down: exit 3'
# an unpinned item with a signature kind and no signature: refused
$signedKind = @(@{ Pattern = '^bin/x64/a\.dll$'; Name = 'a.dll'; Sha = $shaA; Kind = 'nvidia'; Optional = $false })
$script:FetchNoSig = $false
$res = Get-ExitOf { Install-ZipItems -Url "$($server.Base)/z/ok.zip" -Dir $d5 -Items $signedKind -ArchiveName 'ok.zip' }
$script:FetchNoSig = $true
Assert-Eq $res 4 'a file with the right hash but no vendor signature: exit 4'
Assert-True (-not (Test-Path -LiteralPath (Join-Path $d5 'a.dll'))) '... and it is not installed'

# ---- Receive-Pinned
Write-Section 'in-process: pinned single files'
$server.Routes['/p/file.bin'] = @{ Bytes = $bytesA; Mode = 'normal' }
$d6 = Join-Path $tmp 'p1'
New-Item -ItemType Directory -Force -Path $d6 | Out-Null
$res = Get-ExitOf { Receive-Pinned -Url "$($server.Base)/p/file.bin" -Dir $d6 -Name 'file.dll' -Sha256 $shaA }
Assert-Eq $res 0 'Receive-Pinned installs a file with the right hash'
Assert-Eq (Get-Sha256 (Join-Path $d6 'file.dll')) $shaA 'Receive-Pinned: right content'
Assert-Eq @(Get-ChildItem -LiteralPath $d6 -Force -File -Filter '*.part').Count 0 'Receive-Pinned: no .part left'
$res = Get-ExitOf { Receive-Pinned -Url "$($server.Base)/p/file.bin" -Dir $d6 -Name 'other.dll' -Sha256 $shaB }
Assert-Eq $res 4 'Receive-Pinned: wrong hash is exit 4'
Assert-True (-not (Test-Path -LiteralPath (Join-Path $d6 'other.dll'))) 'Receive-Pinned: a wrong file is not kept'
# a stale .part of the same pin from a different (wrong) prefix: restarted from nothing
$partName = 'resume.dll.' + $shaA.Substring(0, 8).ToLowerInvariant() + '.part'
[IO.File]::WriteAllBytes((Join-Path $d6 $partName), (New-Object byte[] 500))
$server.Log.Clear()
$res = Get-ExitOf { Receive-Pinned -Url "$($server.Base)/p/file.bin" -Dir $d6 -Name 'resume.dll' -Sha256 $shaA }
Assert-Eq $res 0 'a corrupted .part is thrown away and the file is fetched again from the start'
Assert-Eq (Get-Sha256 (Join-Path $d6 'resume.dll')) $shaA 'after the restart the content is right'
Assert-True (@($server.Log | Where-Object { $_ -match 'range= ' }).Count -ge 1) 'the restart was a plain GET'

# ---- Invoke-RuntimeFetch: what is fetched where
Write-Section 'in-process: Invoke-RuntimeFetch decides what and where'
$script:calls = @()
$recorder = {
    param($dir, $names, $forced)
    $script:calls += , @($dir, (@($names) -join ','), [bool]$forced)
    foreach ($n in $names) { New-FakePe (Join-Path $dir $n) }
}
function Invoke-Fsr {
    param($Ctx, [scriptblock]$Fetcher = $recorder, [switch]$Force, [string]$To = '', [switch]$Check)
    $script:calls = @()
    $r = Invoke-RuntimeFetch -Id 'fsr' -StateIds @('fsr') -Title 'test' -DefaultSub 'fsr' -EnvVar 'REBAR_FSR_PATH' -FallbackSub 'fsr' `
        -NeedBytes 1 -Fetcher $Fetcher -Ctx $Ctx -To $To -Force:$Force -Check:$Check 6>$null
    @($r)[-1]
}
function Reset-Env { foreach ($k in 'REBAR_FSR_PATH', 'REBAR_DLSS_PATH', 'REBAR_STREAMLINE_DIR', 'REBAR_HOME') { Remove-Item "Env:$k" -ErrorAction SilentlyContinue } }
Reset-Env
$ru = New-Rig 'rf1'
$env:LOCALAPPDATA = $ru.Local
$ctx = New-RuntimeContext -ExeDir $ru.Bin
$code = Invoke-Fsr $ctx
Assert-Eq $code 0 'missing fsr: the fetch ran and everything is OK afterwards (exit 0)'
Assert-Eq $script:calls.Count 1 'the fetcher is called once'
Assert-Eq $script:calls[0][0] (Join-Path $ru.Bin 'fsr') 'target: fsr\ beside rebar.exe'
Assert-Eq ($script:calls[0][1] -split ',').Count 3 'all three files are fetched when none is there'
$code = Invoke-Fsr $ctx
Assert-Eq $script:calls.Count 0 'everything OK: the fetcher is NOT called'
Assert-Eq $code 0 'everything OK: exit 0'
$code = Invoke-Fsr $ctx -Force
Assert-Eq $script:calls.Count 1 '-Force: the fetcher is called even though everything is OK'
Assert-Eq ($script:calls[0][1] -split ',').Count 3 '-Force: all files'
Assert-True $script:calls[0][2] '-Force: the fetcher is told it is forced'
$code = Invoke-Fsr $ctx -Check
Assert-Eq $code 0 '-Check on OK: exit 0, no fetch'

$ru = New-Rig 'rf2'
$env:LOCALAPPDATA = $ru.Local
Add-Files (Join-Path $ru.Bin 'fsr') @('amd_fidelityfx_loader_dx12.dll', 'amd_fidelityfx_upscaler_dx12.dll')
$ctx = New-RuntimeContext -ExeDir $ru.Bin
$code = Invoke-Fsr $ctx
Assert-Eq $script:calls[0][1] 'amd_fidelityfx_framegeneration_dx12.dll' 'PARTIAL: only the missing file is fetched'
Assert-Eq $code 0 'PARTIAL then fetched: exit 0'

$ru = New-Rig 'rf3'
$env:LOCALAPPDATA = $ru.Local
Add-Files (Join-Path $ru.Bin 'fsr') $fsrNames
[IO.File]::WriteAllBytes((Join-Path $ru.Bin 'fsr\amd_fidelityfx_upscaler_dx12.dll'), [byte[]](1, 2))
$ctx = New-RuntimeContext -ExeDir $ru.Bin
$code = Invoke-Fsr $ctx
Assert-Eq $script:calls[0][1] 'amd_fidelityfx_upscaler_dx12.dll' 'INVALID: only the bad file is fetched again'

$ru = New-Rig 'rf4'
$env:LOCALAPPDATA = $ru.Local
$envDir = Join-Path $ru.Root 'my fsr'
$env:REBAR_FSR_PATH = $envDir
$ctx = New-RuntimeContext -ExeDir $ru.Bin
$code = Invoke-Fsr $ctx
Assert-Eq $script:calls[0][0] $envDir 'REBAR_FSR_PATH names the target (rebar.exe would read only that folder)'
Reset-Env
$code = Invoke-Fsr $ctx -To (Join-Path $ru.Root 'chosen')
Assert-Eq $script:calls[0][0] (Join-Path $ru.Root 'chosen') '-To names the target'

$ru = New-Rig 'rf5'
$env:LOCALAPPDATA = $ru.Local
Add-Files (Join-Path $ru.Local 'rebar\fsr') @('amd_fidelityfx_loader_dx12.dll')
$ctx = New-RuntimeContext -ExeDir $ru.Bin
$code = Invoke-Fsr $ctx
Assert-Eq $script:calls[0][0] (Join-Path $ru.Local 'rebar\fsr') 'a partial folder under %LOCALAPPDATA%\rebar is completed in place'
Assert-Eq ($script:calls[0][1] -split ',').Count 2 '... fetching only what it lacks'

# failure in the fetcher: the error comes up, the lock is released
$ru = New-Rig 'rf6'
$env:LOCALAPPDATA = $ru.Local
$ctx = New-RuntimeContext -ExeDir $ru.Bin
$thrower = { param($dir, $names, $forced) throw (New-FetchError 3 'simulated') }
$res = Get-ExitOf { Invoke-RuntimeFetch -Id 'fsr' -StateIds @('fsr') -Title 't' -DefaultSub 'fsr' -EnvVar 'REBAR_FSR_PATH' -FallbackSub 'fsr' -NeedBytes 1 -Fetcher $thrower -Ctx $ctx 6>$null }
Assert-Eq $res 3 'an error in the fetcher comes up with its exit code'
Assert-True (-not (Test-Path -LiteralPath (Join-Path $ru.Bin 'fsr\.rebar-fetch.lock'))) 'the lock is released after an error'
# a fetcher that "succeeds" but installs junk: verification failure
$junker = { param($dir, $names, $forced) foreach ($n in $names) { [IO.File]::WriteAllText((Join-Path $dir $n), 'junk') } }
$code = Invoke-Fsr $ctx $junker
Assert-Eq $code 4 'junk left by a fetcher is caught by the final check (exit 4)'

# dlss + streamline in one run
$ru = New-Rig 'rf7'
$env:LOCALAPPDATA = $ru.Local
Add-Files (Join-Path $ru.Bin 'streamline') $slNames
$ctx = New-RuntimeContext -ExeDir $ru.Bin
$script:calls = @()
$r = Invoke-RuntimeFetch -Id 'dlss' -StateIds @('dlss', 'streamline') -Title 't' -DefaultSub 'dlss' -EnvVar 'REBAR_DLSS_PATH' -FallbackSub 'dlss' -NeedBytes 1 -Fetcher $recorder -Ctx $ctx 6>$null
Assert-Eq $script:calls.Count 1 'dlss + streamline: one fetch'
Assert-Eq $script:calls[0][1] 'nvngx_dlss.dll,nvngx_dlssg.dll' 'streamline already OK elsewhere: only the models are fetched'
Assert-Eq $script:calls[0][0] (Join-Path $ru.Bin 'dlss') 'models go to dlss\ beside rebar.exe'

# NOTNEEDED
$ru = New-Rig 'rf8'
$env:LOCALAPPDATA = $ru.Local
$env:REBAR_RUNTIMES_GPU = 'AMD Radeon RX 7900 XT'
$ctx = New-RuntimeContext -ExeDir $ru.Bin
$script:calls = @()
$r = Invoke-RuntimeFetch -Id 'dlss' -StateIds @('dlss', 'streamline') -Title 't' -DefaultSub 'dlss' -EnvVar 'REBAR_DLSS_PATH' -FallbackSub 'dlss' -NeedBytes 1 -Fetcher $recorder -Ctx $ctx 6>$null
Assert-Eq $script:calls.Count 0 'NOTNEEDED: nothing is fetched'
Assert-Eq @($r)[-1] 0 'NOTNEEDED: exit 0'
$script:calls = @()
$r = Invoke-RuntimeFetch -Id 'dlss' -StateIds @('dlss', 'streamline') -Title 't' -DefaultSub 'dlss' -EnvVar 'REBAR_DLSS_PATH' -FallbackSub 'dlss' -NeedBytes 1 -Fetcher $recorder -Ctx $ctx -Force 6>$null
Assert-Eq $script:calls.Count 1 'NOTNEEDED with -Force: fetched anyway'
$env:REBAR_RUNTIMES_GPU = 'NVIDIA GeForce RTX 3080'

# =================================================================================================================
Write-Section 'real downloads are exercised by hand (see the report); here: the pins are well-formed'
$pinText = (Get-Content -LiteralPath (Join-Path $scripts 'get-nvidia-dlss.ps1') -Raw) + (Get-Content -LiteralPath (Join-Path $scripts 'get-amd-fsr.ps1') -Raw) + (Get-Content -LiteralPath (Join-Path $scripts 'get-d3d12.ps1') -Raw) + (Get-Content -LiteralPath (Join-Path $scripts 'get-mfg-unlocker.ps1') -Raw)
$hashes = [regex]::Matches($pinText, "'([0-9A-F]{64})'") | ForEach-Object { $_.Groups[1].Value }
Assert-True ($hashes.Count -ge 17) "there are at least 17 pinned SHA-256 values (found $($hashes.Count))"
Assert-Eq @($hashes | Select-Object -Unique).Count $hashes.Count 'no pin is used twice'
Assert-True ((Get-Content -LiteralPath (Join-Path $scripts 'get-d3d12.ps1') -Raw) -match "1\.620\.2") 'the Agility pin is the 1.620.x package agility.rs expects'

} finally {
    if ($server) { Stop-TestServer $server }
    Remove-Item -Recurse -Force -LiteralPath $tmp -ErrorAction SilentlyContinue
}

Write-Host ''
Write-Host ("{0} passed, {1} failed, {2} skipped" -f $script:pass, $script:fail, $script:skip)
if ($script:fail -gt 0) { exit 1 }
exit 0
