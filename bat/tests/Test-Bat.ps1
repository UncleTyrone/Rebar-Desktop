<#
.SYNOPSIS
  Tests for bat\Rebar.bat, bat\Runtimes.bat and bat\lib\*.ps1 without the game,
  without a GPU requirement and without a gamepad.

.DESCRIPTION
  Everything runs in a temporary copy whose folder name has spaces, parentheses,
  an ampersand, ! ^ and a non-ASCII letter. A tiny fake rebar.exe (compiled with
  the .NET Framework csc.exe) records its arguments and REBAR_* environment, a
  fake game folder holds an empty game_scarlett_master.exe, and a fake
  get-runtimes.ps1 stub lives in %TEMP% (outside the repository). The real game
  is never started. Keys for the menus are piped in (choice reads them).

  Usage:  powershell -NoProfile -ExecutionPolicy Bypass -File bat\tests\Test-Bat.ps1 [-Only <word>] [-Keep]
  Exit code: number of failed checks (0 = all passed).

  Test hooks used (documented in README.md): RBAT_NOPAUSE, RBAT_TEST_GPU,
  RBAT_TEST_VRAM, RBAT_TEST_ADMIN, RBAT_TEST_DEVICES, RBAT_TEST_PICK,
  RBAT_TEST_ELEVATE, RBAT_TEST_DEFENDER, REBAR_RUNTIMES_SCRIPT.
#>
param([string]$Only = '', [switch]$Keep)

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$batSrc = Split-Path -Parent $here
# larp's launcher files stay where larp keeps them (docs\launchers); a package gets them as reference\.
$refDir = Join-Path (Split-Path -Parent $batSrc) 'docs\launchers'
$script:pass = 0
$script:fail = 0
$script:failures = New-Object System.Collections.Generic.List[string]

# Files here may hold the non-ASCII letter of the sandbox name: always read them as UTF-8.
function Get-Content {
    param([Parameter(Position = 0)][string]$Path, [string]$LiteralPath, [switch]$Raw)
    $p = if ($LiteralPath) { $LiteralPath } else { $Path }
    return [IO.File]::ReadAllText($p, [Text.Encoding]::UTF8)
}

function Check([bool]$Cond, [string]$Msg) {
    if ($Cond) { $script:pass++; Write-Host ('  ok   ' + $Msg) }
    else { $script:fail++; $script:failures.Add($Msg); Write-Host ('  FAIL ' + $Msg) -ForegroundColor Red }
}
function Section([string]$Name) { Write-Host ''; Write-Host ('== ' + $Name) -ForegroundColor Cyan }
function Want([string]$Name) { return ($Only -eq '' -or $Name -like ('*' + $Only + '*')) }

# ---- sandbox ---------------------------------------------------------------
$odd = 'rbat Test (x) & U' + [char]0x00FC + ' !^ ' + (Get-Random -Maximum 99999)
$base = Join-Path $env:TEMP $odd
New-Item -ItemType Directory -Force -Path $base | Out-Null
$ext = Join-Path $env:TEMP ('rbat-outside-' + (Get-Random -Maximum 99999))   # stubs that must stay outside the repo
New-Item -ItemType Directory -Force -Path $ext | Out-Null

function New-Run {
    # Runs a program with a clean-ish environment and returns Code + Out.
    # With -CmdLine the command runs through cmd.exe with stdin read from a file
    # (a piped writer would prepend a BOM): that is how the menus get their keys.
    param([string]$File, [string]$Arguments, [string]$CmdLine = '', [hashtable]$Env = @{}, [string]$StdIn = '', [string]$Cwd = $env:TEMP, [int]$TimeoutSec = 180, [switch]$Utf8)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    if ($CmdLine) {
        $inFile = Join-Path $ext ('stdin-' + (Get-Random) + '.txt')
        [IO.File]::WriteAllBytes($inFile, (New-Object System.Text.UTF8Encoding($false)).GetBytes($StdIn))
        $psi.FileName = $env:ComSpec
        $psi.Arguments = '/d /c "' + $CmdLine + ' < "' + $inFile + '""'
    } else {
        $psi.FileName = $File
        $psi.Arguments = $Arguments
    }
    $psi.WorkingDirectory = $Cwd
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardInput = $true
    $psi.CreateNoWindow = $true
    $enc = if ($Utf8) { New-Object System.Text.UTF8Encoding($false) } else { [Text.Encoding]::GetEncoding([Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage) }
    $psi.StandardOutputEncoding = $enc
    $psi.StandardErrorEncoding = $enc
    foreach ($k in @('REBAR_ROOT', 'REBAR_EXE', 'REBAR_RUNTIMES_SCRIPT', 'RBAT_TEST_GPU', 'RBAT_TEST_VRAM', 'RBAT_TEST_ADMIN', 'RBAT_TEST_DEVICES', 'RBAT_TEST_PICK', 'RBAT_TEST_ELEVATE', 'RBAT_TEST_DEFENDER', 'RBAT_NO_DIALOG', 'RBAT_NOPAUSE', 'FAKE_OUT', 'FAKE_EXIT', 'STUB_LOG', 'STUB_STATES', 'STUB_EXIT', 'REBAR_PIPELINE_CACHE_DIR', 'REBAR_DLSS_PATH', 'REBAR_FSR_PATH', 'REBAR_SHADER_REPLACE', 'RBAT_SILENT_DIR', 'RBAT_TEST_WHERE', 'RBAT_TEST_NOPATH')) {
        if ($psi.EnvironmentVariables.ContainsKey($k)) { $psi.EnvironmentVariables.Remove($k) }
    }
    # The bats build/prefer their own silent choice.exe; tests hand them the prebuilt copy (no compile, nothing in %LOCALAPPDATA%).
    if ((Get-Variable -Name silentDir -Scope Script -ErrorAction SilentlyContinue) -and $script:silentDir) { $psi.EnvironmentVariables['RBAT_SILENT_DIR'] = $script:silentDir }
    foreach ($k in $Env.Keys) { $psi.EnvironmentVariables[$k] = [string]$Env[$k] }
    # The silent choice.exe (built below the fake rebar.exe) comes first on PATH: no beeps from the tests.
    if ((Get-Variable -Name silentDir -Scope Script -ErrorAction SilentlyContinue) -and $script:silentDir -and -not $Env.ContainsKey('RBAT_TEST_NOPATH')) {
        $psi.EnvironmentVariables['PATH'] = $script:silentDir + ';' + $psi.EnvironmentVariables['PATH']
    }
    $p = [System.Diagnostics.Process]::Start($psi)
    $so = $p.StandardOutput.ReadToEndAsync()
    $se = $p.StandardError.ReadToEndAsync()
    $p.StandardInput.BaseStream.Close()
    if (-not $p.WaitForExit($TimeoutSec * 1000)) { try { $p.Kill() } catch { }; return @{ Code = -999; Out = 'TIMEOUT' + $so.Result } }
    $p.WaitForExit()
    return @{ Code = $p.ExitCode; Out = ($so.Result + $se.Result) }
}

function Run-Ps([string]$Script, [string]$ArgText, [hashtable]$Env = @{}, [string]$StdIn = '') {
    return New-Run -CmdLine ('powershell.exe -NoProfile -ExecutionPolicy Bypass -File "' + $Script + '" ' + $ArgText) -Env $Env -StdIn $StdIn
}

function Run-Bat([string]$BatPath, [string]$Keys, [hashtable]$Env = @{}, [string]$Args_ = '', [string]$Cwd = $env:TEMP) {
    # One key per line: choice reads the first valid character of the stream.
    $stdin = ''
    if ($Keys) { foreach ($c in $Keys.ToCharArray()) { $stdin += ([string]$c + "`r`n") } }
    $Env['RBAT_NOPAUSE'] = '1'
    return New-Run -CmdLine ('"' + $BatPath + '" ' + $Args_) -Env $Env -StdIn $stdin -Cwd $Cwd
}

function Fetched([string]$log) { return ((Test-Path -LiteralPath $log) -and ((Get-Content -LiteralPath $log -Raw) -match 'FETCH')) }
function Read-SetCmd([string]$File) {
    $h = @{}
    foreach ($l in [IO.File]::ReadAllLines($File, [Text.Encoding]::UTF8)) {
        if ($l -match '^set "([A-Za-z_][A-Za-z0-9_]*)=(.*)"$') { $h[$Matches[1]] = $Matches[2].Replace('%%', '%') }
    }
    return $h
}

# fake rebar.exe
$fakeSrc = Join-Path $ext 'fake.cs'
[IO.File]::WriteAllText($fakeSrc, @'
using System;
using System.IO;
using System.Collections;
using System.Text;
using System.Threading;
class P {
  static int Main(string[] a) {
    string dir = AppDomain.CurrentDomain.BaseDirectory;
    string outp = Environment.GetEnvironmentVariable("FAKE_OUT");
    if (a.Length > 0 && a[0] == "sleep") { Thread.Sleep(60000); return 0; }
    if (a.Length > 0 && a[0] == "nv-profile") {
      string st = Path.Combine(dir, "fake-nv.txt");
      bool isStep2 = Environment.GetEnvironmentVariable("RBAT_TEST_ADMIN") == "1"
        && string.Equals(Environment.GetEnvironmentVariable("RBAT_ACTION"), "step2", StringComparison.OrdinalIgnoreCase);
      if (isStep2) {
        File.WriteAllText(st, "rebar.exe: profile \"Rebar\", shader heap 2048 MiB (0x00000000)");
        Console.WriteLine("shader heap setting written (2048 MiB).");
        if (outp != null) File.AppendAllText(outp, "NVPROFILE set\r\n");
        return 0;
      }
      if (File.Exists(st)) {
        Console.WriteLine(File.ReadAllText(st));
        return 0;
      }
      Console.WriteLine("writing the shader heap setting needs administrator rights");
      return 2;
    }
    if (a.Length > 0 && a[0] == "run") {
      StringBuilder sb = new StringBuilder();
      sb.Append("RUN");
      foreach (string s in a) sb.Append("|" + s);
      sb.Append("\r\n");
      ArrayList keys = new ArrayList();
      foreach (DictionaryEntry e in Environment.GetEnvironmentVariables()) {
        string k = (string)e.Key;
        if (k.StartsWith("REBAR_", StringComparison.OrdinalIgnoreCase)) keys.Add(k);
      }
      keys.Sort();
      foreach (string k in keys) sb.Append("ENV " + k + "=" + Environment.GetEnvironmentVariable(k) + "\r\n");
      sb.Append("CWD " + Environment.CurrentDirectory + "\r\n");
      if (outp != null) File.AppendAllText(outp, sb.ToString());
      Console.WriteLine("fake run started");
      Console.Error.WriteLine("fake stderr line");
      int rc = 0; int.TryParse(Environment.GetEnvironmentVariable("FAKE_EXIT"), out rc);
      return rc;
    }
    return 2;
  }
}
'@, (New-Object System.Text.UTF8Encoding($false)))
$csc = Join-Path ([Runtime.InteropServices.RuntimeEnvironment]::GetRuntimeDirectory()) 'csc.exe'
$fakeExe = Join-Path $ext 'rebar.exe'
$r = New-Run -File $csc -Arguments ('/nologo /out:"' + $fakeExe + '" "' + $fakeSrc + '"')
if (-not (Test-Path $fakeExe)) { Write-Host ('cannot build the fake rebar.exe: ' + $r.Out); exit 99 }

# A silent choice.exe for every batch run below. The real one calls the Beep API for each key that is
# not offered and at the end of the piped input, so a test run is LOUD on the speakers. This one reads
# the same piped keys one byte at a time, skips what is not offered without a sound, and sets the same
# errorlevel (the 1-based position of the key; 255 at the end of the input).
$silentDir = Join-Path $ext 'silent'
New-Item -ItemType Directory -Force -Path $silentDir | Out-Null
$choiceSrc = Join-Path $silentDir 'choice.cs'
[IO.File]::WriteAllText($choiceSrc, @'
using System;
using System.IO;
class C {
  static int Main(string[] a) {
    string set = "YN"; bool cs = false, nomsg = false; string msg = "";
    for (int i = 0; i < a.Length; i++) {
      string x = a[i]; string u = x.ToUpperInvariant();
      if (u == "/CS") cs = true;
      else if (u == "/N") nomsg = true;
      else if (u.StartsWith("/C")) { if (x.Length > 2 && (x[2] == ':' || x[2] == '=')) set = x.Substring(3); else if (x.Length > 2) set = x.Substring(2); else if (i + 1 < a.Length) set = a[++i]; }
      else if (u == "/M" && i + 1 < a.Length) msg = a[++i];
      else if (u.StartsWith("/M") && x.Length > 2) msg = x.Substring(2).TrimStart(':', '=');
      else if ((u == "/T" || u == "/D") && i + 1 < a.Length) i++;
    }
    Console.Out.Write(msg);
    if (!nomsg) Console.Out.Write("[" + string.Join(",", set.ToCharArray()) + "]?");
    Stream s = Console.OpenStandardInput();
    byte[] b = new byte[1];
    while (s.Read(b, 0, 1) == 1) {
      char c = (char)b[0];
      int idx = cs ? set.IndexOf(c) : set.ToUpperInvariant().IndexOf(char.ToUpperInvariant(c));
      if (idx >= 0) { Console.Out.WriteLine(set[idx]); return idx + 1; }
    }
    Console.Out.WriteLine();
    return 255;
  }
}
'@, (New-Object System.Text.UTF8Encoding($false)))
$r = New-Run -File $csc -Arguments ('/nologo /out:"' + (Join-Path $silentDir 'choice.exe') + '" "' + $choiceSrc + '"')
if (-not (Test-Path (Join-Path $silentDir 'choice.exe'))) { Write-Host ('cannot build the silent choice.exe: ' + $r.Out); exit 99 }

# fake get-runtimes.ps1 (outside the repo)
$stub = Join-Path $ext 'get-runtimes.ps1'
[IO.File]::WriteAllText($stub, @'
param([switch]$Status, [string]$Fetch, [string]$ExeDir, [switch]$Force)
$log = $env:STUB_LOG
if ($Status) {
    if ($log) { ('STATUS ExeDir=' + $ExeDir) | Add-Content -Encoding UTF8 $log }
    $st = @{ d3d12 = 'OK'; dlss = 'MISSING'; streamline = 'MISSING'; fsr = 'MISSING'; mfg = 'NOTNEEDED'; shaders = 'MISSING' }
    if ($env:STUB_STATES) { foreach ($kv in $env:STUB_STATES.Split(',')) { $p = $kv.Split('='); $st[$p[0]] = $p[1] } }
    foreach ($id in @('d3d12', 'dlss', 'streamline', 'fsr', 'mfg', 'shaders')) { "$id`t$($st[$id])`tsome\where`tdetail of $id" }
    exit 0
}
if ($Fetch) {
    if ($log) { ('FETCH ' + $Fetch + ' ExeDir=' + $ExeDir + ' Force=' + $Force.IsPresent) | Add-Content -Encoding UTF8 $log }
    Write-Host ('stub fetching ' + $Fetch)
    $c = 0; [void][int]::TryParse($env:STUB_EXIT, [ref]$c)
    exit $c
}
exit 1
'@, (New-Object System.Text.UTF8Encoding($false)))

function New-Sandbox([string]$Name, [string]$Layout = 'bin') {
    # Layout bin: .bat beside bin\rebar.exe; flat: beside rebar.exe.
    $root = Join-Path $base $Name
    New-Item -ItemType Directory -Force -Path $root | Out-Null
    foreach ($f in @('Rebar.bat', 'Runtimes.bat')) { Copy-Item -LiteralPath (Join-Path $batSrc $f) -Destination $root }
    Copy-Item -LiteralPath (Join-Path $batSrc 'lib') -Destination $root -Recurse
    Copy-Item -LiteralPath $refDir -Destination (Join-Path $root 'reference') -Recurse
    if ($Layout -eq 'bin') { New-Item -ItemType Directory -Force -Path (Join-Path $root 'bin') | Out-Null; Copy-Item $fakeExe (Join-Path $root 'bin\rebar.exe') }
    elseif ($Layout -eq 'flat') { Copy-Item $fakeExe (Join-Path $root 'rebar.exe') }
    $game = Join-Path $base ('Game & Co (' + $Name + ')')
    New-Item -ItemType Directory -Force -Path $game | Out-Null
    [IO.File]::WriteAllBytes((Join-Path $game 'game_scarlett_master.exe'), [byte[]]@())
    return @{ Root = $root; Game = $game; Bat = (Join-Path $root 'Rebar.bat'); Out = (Join-Path $root 'fake-out.txt'); Dump = (Join-Path $root 'fake-out.txt') }
}

function Get-Dump([string]$File) {
    # -> last RUN record: @{ Args; Env; Cwd }
    if (-not (Test-Path -LiteralPath $File)) { return $null }
    $res = $null
    foreach ($l in [IO.File]::ReadAllLines($File)) {
        if ($l.StartsWith('RUN|')) { $res = @{ Args = $l; Env = @{}; Cwd = '' } }
        elseif ($res -and $l.StartsWith('ENV ')) { $i = $l.IndexOf('='); $res.Env[$l.Substring(4, $i - 4)] = $l.Substring($i + 1) }
        elseif ($res -and $l.StartsWith('CWD ')) { $res.Cwd = $l.Substring(4) }
    }
    return $res
}

$sets = @(
    @{ F = '3-Play-SeriesS-KBM.bat'; S = 'series-s' }, @{ F = '3-Play-SeriesX-KBM.bat'; S = 'series-x' },
    @{ F = '4-Play-SeriesS-Gamepad-Xbox.bat'; S = 'series-s' }, @{ F = '4-Play-SeriesX-Gamepad-Xbox.bat'; S = 'series-x' },
    @{ F = '5-Play-SeriesS-Gamepad-PS.bat'; S = 'series-s' }, @{ F = '5-Play-SeriesX-Gamepad-PS.bat'; S = 'series-x' }
)
$runtimeVars = @('REBAR_DLSS_PATH', 'REBAR_FSR_PATH', 'REBAR_SHADER_REPLACE')

try {

# =============================================================================
if (Want 'profile') {
    Section 'profile.ps1 against all six reference launchers'
    $pr = Join-Path $base 'prof'
    New-Item -ItemType Directory -Force -Path $pr | Out-Null
    $exeDir = Join-Path $pr 'exe dir (x)'
    New-Item -ItemType Directory -Force -Path (Join-Path $exeDir 'dlss') | Out-Null     # only dlss exists beside the exe
    $gameExe = Join-Path $base 'Game & Co (profile)\game_scarlett_master.exe'
    foreach ($s in $sets) {
        $ref = Join-Path $refDir $s.F
        $oc = Join-Path $pr ($s.F + '.cmd'); $oj = Join-Path $pr ($s.F + '.json')
        $r = Run-Ps (Join-Path $batSrc 'lib\profile.ps1') ('-Reference "' + $ref + '" -RebarRoot "' + $pr + '" -GameExe "' + $gameExe + '" -ExeDir "' + $exeDir + '" -OutCmd "' + $oc + '" -OutJson "' + $oj + '" -Quiet') @{ LOCALAPPDATA = (Join-Path $pr 'nolocal') }
        Check ($r.Code -eq 0) ($s.F + ': exit 0')
        Check ($r.Out -notmatch 'WARNING') ($s.F + ': no warnings')
        $j = Get-Content -Raw $oj | ConvertFrom-Json
        Check ($j.args -eq ('--console ' + $s.S + ' --execute')) ($s.F + ': args equal --console ' + $s.S + ' --execute (got: ' + $j.args + ')')
        # independent parse of the reference file
        $want = [ordered]@{}
        foreach ($l in [IO.File]::ReadAllLines($ref)) {
            if ($l -match '^(?:if not defined REBAR_[A-Z0-9_]+ )?set "(REBAR_[A-Z0-9_]+)=(.*)"\s*$') {
                $n = $Matches[1]; if (@('REBAR_ROOT', 'REBAR_GAME_DIR', 'REBAR_GAME_EXE', 'REBAR_OLD_CP') -contains $n) { continue }
                $want[$n] = $Matches[2].Replace('%REBAR_ROOT%', $pr)
            }
        }
        $got = @{}; foreach ($e in $j.env) { $got[$e.name] = $e.value }
        $bad = @()
        foreach ($k in $want.Keys) {
            if ($runtimeVars -contains $k) { continue }
            if ($got[$k] -ne $want[$k]) { $bad += $k }
        }
        Check ($bad.Count -eq 0) ($s.F + ': emitted env equals the set lines of the file' + $(if ($bad) { ' (differs: ' + ($bad -join ',') + ')' } else { '' }))
        Check ($got.Count -eq $want.Count) ($s.F + ': same number of variables (' + $want.Count + ')')
        Check ($got['REBAR_DLSS_PATH'] -eq (Join-Path $exeDir 'dlss')) ($s.F + ': DLSS path points at the folder that exists')
        Check ($null -eq $got['REBAR_FSR_PATH'] -and $null -eq $got['REBAR_SHADER_REPLACE']) ($s.F + ': FSR / shader-replace unset because no such folder')
        # apply the temp .cmd the way the .bat does and read the variables back
        $chk = Join-Path $pr 'dump.bat'
        [IO.File]::WriteAllText($chk, "@echo off`r`nsetlocal DisableDelayedExpansion`r`nchcp 65001 >nul`r`ncall `"%%TCMD%%`"`r`nset REBAR_`r`nset RBAT_`r`n", (New-Object Text.UTF8Encoding($false)))
        $d = New-Run -File $env:ComSpec -Arguments ('/d /c ""' + $chk + '""') -Env @{ TCMD = $oc } -Utf8
        $okAll = $true
        foreach ($k in $want.Keys) { if ($runtimeVars -contains $k) { continue }; if ($d.Out -notmatch ('(?m)^' + [regex]::Escape($k + '=' + $want[$k]) + '\r?$')) { $okAll = $false } }
        Check $okAll ($s.F + ': cmd.exe applies the same values')
        Check ($d.Out -match ('(?m)^RBAT_RUN_ARGS=--console ' + $s.S + ' --execute\r?$')) ($s.F + ': RBAT_RUN_ARGS set')
    }
    # no runtime folders at all -> all three unset; LOCALAPPDATA fallback -> used
    $ref = Join-Path $refDir '3-Play-SeriesX-KBM.bat'
    $emptyExe = Join-Path $pr 'emptyexe'; New-Item -ItemType Directory -Force -Path $emptyExe | Out-Null
    $la = Join-Path $pr 'la'; New-Item -ItemType Directory -Force -Path (Join-Path $la 'rebar\fsr') | Out-Null
    $oj = Join-Path $pr 'la.json'
    $r = Run-Ps (Join-Path $batSrc 'lib\profile.ps1') ('-Reference "' + $ref + '" -RebarRoot "' + $pr + '" -GameExe "' + $gameExe + '" -ExeDir "' + $emptyExe + '" -OutJson "' + $oj + '" -Quiet') @{ LOCALAPPDATA = $la }
    $j = Get-Content -Raw $oj | ConvertFrom-Json; $got = @{}; foreach ($e in $j.env) { $got[$e.name] = $e.value }
    Check ($got['REBAR_FSR_PATH'] -eq (Join-Path $la 'rebar\fsr')) 'runtime folder falls back to %LOCALAPPDATA%\rebar\fsr when it exists'
    Check ($null -eq $got['REBAR_DLSS_PATH']) 'DLSS path unset when no folder exists anywhere'

    # synthetic reference: special characters, unrecognised lines, missing run line, missing file
    $syn = Join-Path $pr 'synthetic.bat'
    $lines = @(
        '@echo off', 'setlocal', 'set "REBAR_ROOT=%~dp0"', 'set "REBAR_GAME_EXE=%REBAR_GAME_DIR%\game_scarlett_master.exe"',
        'set "REBAR_AMP=a & b ^ c"', 'set "REBAR_PCT=50%% done %REBAR_ROOT%\x"', 'set "REBAR_BANG=hey! (there)"', 'set "REBAR_SPACE=  lead and trail  "',
        'goto :weird', 'set "NOTREBAR=1"', 'if exist "x" set "REBAR_COND=1"', 'set "REBAR_UNRES=%NOSUCH%\y"', 'set "RC=%ERRORLEVEL%"',
        'powershell.exe -NoProfile -Command "$log = (''rebar-syn-{0:yyyyMMdd}.log'' -f (Get-Date)); & (Join-Path $env:REBAR_ROOT ''bin\rebar.exe'') run $env:REBAR_GAME_EXE --console series-x --execute --extra \"two words\" 2>&1 | Tee-Object -FilePath $log; exit $LASTEXITCODE"'
    )
    [IO.File]::WriteAllText($syn, ($lines -join "`r`n") + "`r`n", [Text.Encoding]::ASCII)
    $oc = Join-Path $pr 'syn.cmd'; $oj = Join-Path $pr 'syn.json'
    $r = Run-Ps (Join-Path $batSrc 'lib\profile.ps1') ('-Reference "' + $syn + '" -RebarRoot "' + $pr + '" -GameExe "' + $gameExe + '" -ExeDir "' + $emptyExe + '" -OutCmd "' + $oc + '" -OutJson "' + $oj + '"') @{ LOCALAPPDATA = (Join-Path $pr 'nolocal') }
    Check ($r.Code -eq 0) 'synthetic reference: exit 0 with warnings'
    Check ($r.Out -match 'goto :weird') 'unrecognised line is shown as a warning (goto)'
    Check ($r.Out -match 'NOTREBAR') 'non-REBAR set line is warned about'
    Check ($r.Out -match 'conditionally') 'conditional set line is warned about'
    Check ($r.Out -match 'cannot resolve') 'unresolvable %NOSUCH% reference is warned about'
    $chk = Join-Path $pr 'dump2.bat'
    [IO.File]::WriteAllText($chk, "@echo off`r`nsetlocal DisableDelayedExpansion`r`nchcp 65001 >nul`r`ncall `"%%TCMD%%`"`r`nset REBAR_AMP`r`nset REBAR_PCT`r`nset REBAR_BANG`r`nset REBAR_SPACE`r`nset RBAT_RUN_ARGS`r`n", (New-Object Text.UTF8Encoding($false)))
    $d = New-Run -File $env:ComSpec -Arguments ('/d /c ""' + $chk + '""') -Env @{ TCMD = $oc } -Utf8
    Check ($d.Out -match 'REBAR_AMP=a & b \^ c') 'value with & and ^ survives cmd.exe'
    Check ($d.Out -match [regex]::Escape('REBAR_PCT=50% done ' + $pr + '\x')) 'value with % (and a resolved root) survives cmd.exe'
    Check ($d.Out -match [regex]::Escape('REBAR_BANG=hey! (there)')) 'value with ! and parentheses survives cmd.exe'
    Check ($d.Out -match 'REBAR_SPACE=  lead and trail  ') 'leading/trailing spaces in a value are kept'
    Check ($d.Out -match 'RBAT_RUN_ARGS=--console series-x --execute --extra \{Q\}two words\{Q\}') 'arguments are taken from the file, not hard-coded (extra args pass through)'
    $nolines = Join-Path $pr 'norun.bat'; [IO.File]::WriteAllText($nolines, "@echo off`r`nset `"REBAR_A=1`"`r`n", [Text.Encoding]::ASCII)
    $r = Run-Ps (Join-Path $batSrc 'lib\profile.ps1') ('-Reference "' + $nolines + '" -RebarRoot "' + $pr + '" -GameExe "' + $gameExe + '"')
    Check ($r.Code -eq 3) 'no rebar.exe run line: exit 3 (flags are not guessed)'
    $r = Run-Ps (Join-Path $batSrc 'lib\profile.ps1') ('-Reference "' + (Join-Path $pr 'nonexistent.bat') + '" -RebarRoot "' + $pr + '" -GameExe "' + $gameExe + '"')
    Check ($r.Code -eq 2) 'missing reference file: exit 2'
    $r = Run-Ps (Join-Path $batSrc 'lib\profile.ps1') ('-Reference "' + $ref + '"') @{ REBAR_ROOT = ''; REBAR_GAME_EXE = '' }
    Check ($r.Code -eq 1) 'no roots given: exit 1'
}

# =============================================================================
if (Want 'detect') {
    Section 'detect-gamepad.ps1 with fake device lists'
    $dg = Join-Path $batSrc 'lib\detect-gamepad.ps1'
    $cases = @(
        @{ N = 'nothing'; L = @(); E = 0 },
        @{ N = 'DualSense over USB'; L = @("PNP`tUSB\VID_054C&PID_0CE6\5&2B3C1D&0&1`tDualSense Wireless Controller`tUSB"); E = 11 },
        @{ N = 'DualSense over Bluetooth (HID node)'; L = @("PNP`tHID\{00001124-0000-1000-8000-00805F9B34FB}_VID&0002054C_PID&0CE6\8&1F2E&0&0000`tBluetooth HID Device`tHIDClass"); E = 11 },
        @{ N = 'DualSense paired but switched off (BTHENUM only)'; L = @("PNP`tBTHENUM\{00001124-0000-1000-8000-00805F9B34FB}_VID&0002054C_PID&0CE6\B&63B6B4E&0&88034C7D991C_C00000000`tBluetooth HID Device`tHIDClass"); E = 0 },
        @{ N = 'DualSense Edge'; L = @("PNP`tUSB\VID_054C&PID_0DF2\6&1`tDualSense Edge Wireless Controller`tUSB"); E = 11 },
        @{ N = 'DualShock 4 v1'; L = @("PNP`tUSB\VID_054C&PID_05C4\6&1`tWireless Controller`tUSB"); E = 11 },
        @{ N = 'DualShock 4 v2'; L = @("PNP`tHID\VID_054C&PID_09CC&MI_03\7&1`tHID-compliant game controller`tHIDClass"); E = 11 },
        @{ N = 'DualShock 4 USB wireless adapter'; L = @("PNP`tUSB\VID_054C&PID_0BA0\6&1`tDualShock 4 USB Wireless Adapter`tUSB"); E = 11 },
        @{ N = 'Xbox Series controller over USB'; L = @("PNP`tUSB\VID_045E&PID_0B12\3&1`tXbox Controller`tXboxComposite"); E = 10 },
        @{ N = 'Xbox Wireless Controller over Bluetooth'; L = @("PNP`tHID\{00001124-0000-1000-8000-00805F9B34FB}_VID&0002045E_PID&0B13\9&1&0&0000`tXbox Wireless Controller`tHIDClass"); E = 10 },
        @{ N = 'Xbox 360 pad (XInput compatible HID device)'; L = @("PNP`tHID\VID_045E&PID_028E&IG_00\8&1`tXINPUT compatible HID device`tHIDClass"); E = 10 },
        @{ N = 'Xbox Adaptive Controller'; L = @("PNP`tUSB\VID_045E&PID_0B0A\1`tXbox Adaptive Controller`tXboxComposite"); E = 10 },
        @{ N = 'Microsoft pad with a localized name (id first)'; L = @("PNP`tUSB\VID_045E&PID_0B12\3&1`tManette de jeu`tHIDClass"); E = 10 },
        @{ N = 'Sony pad with a localized name (id first)'; L = @("PNP`tHID\VID_054C&PID_0CE6\3&1`tHID-konformer Gamecontroller`tHIDClass"); E = 11 },
        @{ N = 'Xbox Wireless Adapter dongle (no pad)'; L = @("PNP`tUSB\VID_045E&PID_02FE\1`tXbox Wireless Adapter for Windows`tUSB"); E = 0 },
        @{ N = 'Xbox 360 wireless receiver (no pad)'; L = @("PNP`tUSB\VID_045E&PID_0719\1`tXbox 360 Wireless Receiver for Windows`tUSB"); E = 0 },
        @{ N = 'Microsoft keyboard and mouse'; L = @("PNP`tHID\VID_045E&PID_07F8&MI_00\1`tHID Keyboard Device`tKeyboard", "PNP`tHID\VID_045E&PID_0821\1`tHID-compliant mouse`tMouse"); E = 0 },
        @{ N = 'Sony headset'; L = @("PNP`tUSB\VID_054C&PID_0E00\1`tPULSE 3D Wireless Headset`tMEDIA", "PNP`tUSB\VID_054C&PID_0E01\1`tHeadset Microphone`tAudioEndpoint"); E = 0 },
        @{ N = 'USB hub and a Logitech mouse'; L = @("PNP`tUSB\VID_054C&PID_0000\1`tGeneric USB Hub`tUSB", "PNP`tHID\VID_046D&PID_C077\1`tHID-compliant mouse`tMouse"); E = 0 },
        @{ N = 'virtual gamepad buses are ignored'; L = @("PNP`tSWD\SYNTHETICGAMEPADENUM\SYNTHETICGAMEPAD0`tXBOX Synthetic Gamepad Bus`tHIDClass", "PNP`tROOT\SYSTEM\0003`tSteam Xbox Controller Enhanced Features Driver`tSystem", "PNP`tROOT\USB\0001`tNefarius Virtual Gamepad Emulation Bus G2`tUSB"); E = 0 },
        @{ N = 'xHCI and other controllers are not pads'; L = @("PNP`tPCI\VEN_1022&DEV_15B6\1`tUSB xHCI Compliant Host Controller`tUSB", "PNP`tPCI\VEN_8086&DEV_1\1`tStandard SATA AHCI Controller`tSCSIAdapter"); E = 0 },
        @{ N = '8BitDo (other)'; L = @("PNP`tHID\VID_2DC8&PID_3106\1`tHID-compliant game controller`tHIDClass"); E = 13 },
        @{ N = 'Logitech F310 in XInput mode (other)'; L = @("PNP`tHID\VID_046D&PID_C21D&IG_00\1`tXINPUT compatible HID device`tHIDClass"); E = 13 },
        @{ N = 'both Xbox and PlayStation'; L = @("PNP`tUSB\VID_045E&PID_0B12\3&1`tXbox Controller`tXboxComposite", "PNP`tUSB\VID_054C&PID_0CE6\5&1`tDualSense Wireless Controller`tUSB"); E = 12 },
        @{ N = 'PlayStation plus an unknown pad'; L = @("PNP`tUSB\VID_054C&PID_0CE6\5&1`tDualSense Wireless Controller`tUSB", "PNP`tHID\VID_2DC8&PID_3106\1`tHID-compliant game controller`tHIDClass"); E = 11 },
        @{ N = 'winmm: DualSense'; L = @("JOY`t054C`t0CE6`tWireless Controller"); E = 11 },
        @{ N = 'winmm: Xbox'; L = @("JOY`t045E`t028E`tController (Xbox 360 For Windows)"); E = 10 },
        @{ N = 'winmm: 8BitDo'; L = @("JOY`t2DC8`t3106`t8BitDo Pro 2"); E = 13 },
        @{ N = 'XInput slot but no PnP list: Xbox'; L = @("NOPNP", "XINPUT`t0"); E = 10 },
        @{ N = 'XInput slot, PnP list fine, nothing matched: other'; L = @("PNP`tHID\VID_046D&PID_C077\1`tHID-compliant mouse`tMouse", "XINPUT`t0"); E = 13 }
    )
    $i = 0
    foreach ($c in $cases) {
        $i++
        $f = Join-Path $base ('dev' + $i + '.txt')
        [IO.File]::WriteAllText($f, (($c.L -join "`r`n") + "`r`n"), [Text.Encoding]::ASCII)
        $r = Run-Ps $dg ('-FakeDevices "' + $f + '" -Quiet') @{}
        Check ($r.Code -eq $c.E) ($c.N + ': exit ' + $c.E + ' (got ' + $r.Code + ')')
    }
    $r = Run-Ps $dg '-Quiet' @{}
    Check (@(0, 10, 11, 12, 13) -contains $r.Code -and $r.Out -match 'RESULT:') ('real scan on this PC works: exit ' + $r.Code + ', ' + (($r.Out -split "`n" | Where-Object { $_ -match 'RESULT' }) -join ''))
}

# =============================================================================
if (Want 'locate') {
    Section 'locate.ps1: finding rebar.exe, the game folder and the helpers'
    $loc = Join-Path $batSrc 'lib\locate.ps1'
    function Locate([string]$batDir, [hashtable]$e = @{}) {
        $out = Join-Path $base ('loc-' + (Get-Random) + '.cmd')
        $e['RBAT_BATDIR'] = $batDir + '\'
        $e['RBAT_TEST_GPU'] = 'none'
        $r = Run-Ps $loc ('-Out "' + $out + '" -NoNv') $e
        if (-not (Test-Path $out)) { return @{ Code = $r.Code; S = @{}; Out = $r.Out } }
        return @{ Code = $r.Code; S = (Read-SetCmd $out); Out = $r.Out }
    }
    # A: larp layout
    $a = New-Sandbox 'locA' 'bin'; $x = Locate $a.Root
    Check ($x.S['RBAT_EXE'] -eq (Join-Path $a.Root 'bin\rebar.exe')) 'larp layout: finds bin\rebar.exe beside the .bat'
    Check ($x.S['RBAT_EXEDIR'] -eq (Join-Path $a.Root 'bin')) 'larp layout: exe folder is bin'
    Check ($x.S['RBAT_ROOT'] -eq $a.Root) 'root defaults to the .bat folder'
    Check ($x.S['RBAT_GAMESTATE'] -eq 'none') 'no game-dir.txt: state none'
    # B: package root
    $b = New-Sandbox 'locB' 'flat'; $x = Locate $b.Root
    Check ($x.S['RBAT_EXE'] -eq (Join-Path $b.Root 'rebar.exe')) 'package root: finds rebar.exe beside the .bat'
    # C: repo layout (bat\ in a checkout)
    $repo = Join-Path $base 'repoC'; $bd = Join-Path $repo 'bat'
    New-Item -ItemType Directory -Force -Path $bd, (Join-Path $repo 'target\release'), (Join-Path $repo 'builds\rebar-0.1.0-release'), (Join-Path $repo 'builds\rebar-0.2.0-release'), (Join-Path $repo 'scripts\get'), (Join-Path $repo 'docs') | Out-Null
    foreach ($p in @('target\release', 'builds\rebar-0.1.0-release', 'builds\rebar-0.2.0-release')) { Copy-Item $fakeExe (Join-Path $repo ($p + '\rebar.exe')) }
    (Get-Item (Join-Path $repo 'target\release\rebar.exe')).LastWriteTime = (Get-Date).AddDays(-3)
    (Get-Item (Join-Path $repo 'builds\rebar-0.1.0-release\rebar.exe')).LastWriteTime = (Get-Date).AddDays(-2)
    (Get-Item (Join-Path $repo 'builds\rebar-0.2.0-release\rebar.exe')).LastWriteTime = (Get-Date).AddDays(-1)
    Set-Content (Join-Path $repo 'scripts\get\get-runtimes.ps1') '# stub' ; Set-Content (Join-Path $repo 'docs\controls.example.ini') '; example'
    $x = Locate $bd
    Check ($x.S['RBAT_EXE'] -eq (Join-Path $repo 'builds\rebar-0.2.0-release\rebar.exe')) 'repo layout: newest of target\release and builds\rebar-*-release'
    Check ($x.S['RBAT_RUNTIMES_PS1'] -eq (Join-Path $repo 'scripts\get\get-runtimes.ps1')) 'repo layout: finds ..\scripts\get\get-runtimes.ps1'
    Check ($x.S['RBAT_CTRL_EXAMPLE'] -eq (Join-Path $repo 'docs\controls.example.ini')) 'repo layout: finds docs\controls.example.ini'
    (Get-Item (Join-Path $repo 'target\release\rebar.exe')).LastWriteTime = (Get-Date)
    $x = Locate $bd
    Check ($x.S['RBAT_EXE'] -eq (Join-Path $repo 'target\release\rebar.exe')) 'repo layout: target\release wins when it is the newest'
    # D: overrides
    $x = Locate $a.Root @{ REBAR_EXE = $fakeExe }
    Check ($x.S['RBAT_EXE'] -eq $fakeExe -and $x.S['RBAT_EXESRC'] -eq 'REBAR_EXE') 'REBAR_EXE overrides'
    $x = Locate $a.Root @{ REBAR_EXE = (Join-Path $base 'missing.exe') }
    Check ($x.S['RBAT_EXE'] -eq (Join-Path $a.Root 'bin\rebar.exe') -and $x.S['RBAT_EXENOTE'] -match 'does not exist') 'REBAR_EXE pointing nowhere is ignored with a note'
    $other = Join-Path $base 'otherroot'; New-Item -ItemType Directory -Force -Path $other | Out-Null
    $x = Locate $a.Root @{ REBAR_ROOT = $other }
    Check ($x.S['RBAT_ROOT'] -eq $other) 'REBAR_ROOT overrides the root'
    Check ($x.S['RBAT_EXE'] -eq (Join-Path $a.Root 'bin\rebar.exe')) 'with another root the exe is still found beside the .bat'
    # F: nothing
    $empty = Join-Path $base 'emptybat'; New-Item -ItemType Directory -Force -Path $empty | Out-Null
    $x = Locate $empty
    Check ($x.S['RBAT_EXE'] -eq '' -and $x.S['RBAT_SHOW_EXE'] -match 'NOT FOUND') 'nothing found: empty exe, readable message'
    # E: game-dir.txt variants
    $g = $a.Game
    $variants = @(
        @{ N = 'plain'; B = [Text.Encoding]::UTF8.GetBytes($g + "`r`n") },
        @{ N = 'UTF-8 BOM'; B = ([byte[]](0xEF, 0xBB, 0xBF) + [Text.Encoding]::UTF8.GetBytes($g + "`r`n")) },
        @{ N = 'trailing spaces'; B = [Text.Encoding]::UTF8.GetBytes($g + "   `r`n") },
        @{ N = 'quotes'; B = [Text.Encoding]::UTF8.GetBytes('"' + $g + '"' + "`r`n") },
        @{ N = 'trailing backslash'; B = [Text.Encoding]::UTF8.GetBytes($g + "\`r`n") },
        @{ N = 'blank lines first, LF only'; B = [Text.Encoding]::UTF8.GetBytes("`n`n  " + $g + "`n") },
        @{ N = 'UTF-16 LE with BOM'; B = ([byte[]](0xFF, 0xFE) + [Text.Encoding]::Unicode.GetBytes($g + "`r`n")) },
        @{ N = 'no line break at all'; B = [Text.Encoding]::UTF8.GetBytes($g) }
    )
    foreach ($v in $variants) {
        [IO.File]::WriteAllBytes((Join-Path $a.Root 'game-dir.txt'), $v.B)
        $x = Locate $a.Root
        Check ($x.S['RBAT_GAMESTATE'] -eq 'ok' -and $x.S['RBAT_GAMEDIR'] -eq $g -and $x.S['RBAT_GAMEEXE'] -eq (Join-Path $g 'game_scarlett_master.exe')) ('game-dir.txt (' + $v.N + ') is read and validated')
    }
    [IO.File]::WriteAllText((Join-Path $a.Root 'game-dir.txt'), (Join-Path $base 'moved away') + "`r`n")
    $x = Locate $a.Root
    Check ($x.S['RBAT_GAMESTATE'] -eq 'missing' -and $x.S['RBAT_SHOW_GAME'] -match 'moved or deleted') 'game folder moved/deleted: state missing'
    $noexe = Join-Path $base 'noexe'; New-Item -ItemType Directory -Force -Path $noexe | Out-Null
    [IO.File]::WriteAllText((Join-Path $a.Root 'game-dir.txt'), $noexe + "`r`n")
    $x = Locate $a.Root
    Check ($x.S['RBAT_GAMESTATE'] -eq 'invalid') 'folder without game_scarlett_master.exe: state invalid'
    [IO.File]::WriteAllBytes((Join-Path $a.Root 'game-dir.txt'), [byte[]]@())
    $x = Locate $a.Root
    Check ($x.S['RBAT_GAMESTATE'] -eq 'none') 'empty game-dir.txt: state none'
    # launch-choice.txt parsing
    [IO.File]::WriteAllText((Join-Path $a.Root 'launch-choice.txt'), "console=x`r`ninput=pad`r`npad=ps`r`nnvoffered=1`r`n")
    $x = Locate $a.Root
    Check ($x.S['LC_CONSOLE'] -eq 'X' -and $x.S['LC_INPUT'] -eq 'pad' -and $x.S['LC_PAD'] -eq 'ps' -and $x.S['LC_NVOFFERED'] -eq '1') 'launch-choice.txt is read'
    [IO.File]::WriteAllText((Join-Path $a.Root 'launch-choice.txt'), "console=Q & calc`r`ninput=banana`r`n")
    $x = Locate $a.Root
    Check ($x.S['LC_CONSOLE'] -eq '' -and $x.S['LC_INPUT'] -eq '') 'garbage in launch-choice.txt is dropped'
    # GPU / admin hooks
    $x = Locate $a.Root @{ RBAT_TEST_ADMIN = '1' }
    Check ($x.S['RBAT_ADMIN'] -eq '1') 'admin hook: RBAT_ADMIN=1'
    $out = Join-Path $base 'gpu.cmd'
    $null = Run-Ps $loc ('-Out "' + $out + '" -NoNv') @{ RBAT_BATDIR = ($a.Root + '\') }
    $s = Read-SetCmd $out
    Check (@('nvidia', 'amd', 'intel', 'other', 'none', 'unknown') -contains $s['RBAT_GPU']) ('real GPU probe works: ' + $s['RBAT_GPU'] + ' / ' + $s['RBAT_GPUNAME'] + ' / ' + $s['RBAT_VRAM_MB'] + ' MiB')
}

# =============================================================================
if (Want 'pick') {
    Section 'pick-folder.ps1 (step 1) without the dialog'
    $pf = Join-Path $batSrc 'lib\pick-folder.ps1'
    $a = New-Sandbox 'pick' 'bin'
    $r = Run-Ps $pf ('-Path "' + $a.Game + '"') @{ RBAT_ROOT = $a.Root }
    Check ($r.Code -eq 0 -and (Test-Path (Join-Path $a.Root 'game-dir.txt'))) 'valid folder: saved, exit 0'
    $txt = [IO.File]::ReadAllText((Join-Path $a.Root 'game-dir.txt'), [Text.Encoding]::UTF8)
    Check ($txt.Trim() -eq $a.Game) 'game-dir.txt holds the folder (UTF-8, no BOM)'
    Remove-Item (Join-Path $a.Root 'game-dir.txt')
    $emptyDir = Join-Path $base 'emptydir'; New-Item -ItemType Directory -Force -Path $emptyDir | Out-Null
    $r = Run-Ps $pf ('-Path "' + $emptyDir + '"') @{ RBAT_ROOT = $a.Root }
    Check ($r.Code -eq 1 -and -not (Test-Path (Join-Path $a.Root 'game-dir.txt'))) 'folder without the exe: exit 1, nothing written'
    $parent = Join-Path $base 'parentpick'; New-Item -ItemType Directory -Force -Path (Join-Path $parent 'inner') | Out-Null
    Copy-Item (Join-Path $a.Game 'game_scarlett_master.exe') (Join-Path $parent 'inner')
    $r = Run-Ps $pf ('-Path "' + $parent + '"') @{ RBAT_ROOT = $a.Root }
    Check ($r.Code -eq 0 -and $r.Out -match 'subfolder') 'one level up: the single subfolder with the exe is used'
    $r = Run-Ps $pf '' @{ RBAT_ROOT = $a.Root; RBAT_NO_DIALOG = '1' } ''
    Check ($r.Code -eq 2) ('dialog unavailable and an empty typed line: cancelled, exit 2 (got ' + $r.Code + ': ' + $r.Out.Trim() + ') codes: ' + (($r.Out.ToCharArray() | Where-Object { [int]$_ -gt 126 -or [int]$_ -lt 32 } | ForEach-Object { [int]$_ }) -join ','))
}

# =============================================================================
if (Want 'bat') {
    Section 'Rebar.bat: menu, guided flow, flags from the reference files'
    $a = New-Sandbox 'bat' 'bin'
    $dev = Join-Path $ext 'dev.txt'
    $none = Join-Path $ext 'none.txt'; [IO.File]::WriteAllText($none, "# no devices`r`n")
    $ps = Join-Path $ext 'ps.txt'; [IO.File]::WriteAllText($ps, "PNP`tUSB\VID_054C&PID_0CE6\5&1`tDualSense Wireless Controller`tUSB`r`n")
    $xb = Join-Path $ext 'xb.txt'; [IO.File]::WriteAllText($xb, "PNP`tUSB\VID_045E&PID_0B12\3&1`tXbox Controller`tXboxComposite`r`n")
    $both = Join-Path $ext 'both.txt'; [IO.File]::WriteAllText($both, "PNP`tUSB\VID_045E&PID_0B12\3&1`tXbox Controller`tXboxComposite`r`nPNP`tUSB\VID_054C&PID_0CE6\5&1`tDualSense Wireless Controller`tUSB`r`n")
    $oth = Join-Path $ext 'other.txt'; [IO.File]::WriteAllText($oth, "PNP`tHID\VID_2DC8&PID_3106\1`tHID-compliant game controller`tHIDClass`r`n")
    $envBase = @{ RBAT_TEST_GPU = 'nvidia'; RBAT_TEST_VRAM = '16303'; FAKE_OUT = $a.Dump; RBAT_TEST_DEVICES = $none; RBAT_TEST_PICK = $a.Game; RBAT_TEST_ELEVATE = 'run'; RBAT_TEST_DEFENDER = '1' }
    function E([hashtable]$more = @{}) { $h = @{}; foreach ($k in $envBase.Keys) { $h[$k] = $envBase[$k] }; foreach ($k in $more.Keys) { $h[$k] = $more[$k] }; return $h }

    # 1 menu and quit
    $r = Run-Bat $a.Bat 'Q' (E)
    Check ($r.Code -eq 0 -and $r.Out -match 'Rebar - launcher') 'menu shows and Q quits with exit 0'
    Check ($r.Out -match '\(not set - choose 1\)') 'menu says the game folder is not set'
    Check ($r.Out -match 'shader heap NOT set') 'menu shows the NVIDIA shader heap status'
    Check (@(Get-ChildItem $env:TEMP -Filter 'rebar-bat-*' -ErrorAction SilentlyContinue).Count -eq 0) 'temp state files are cleaned up'
    # path with weird characters printed intact
    Check ($r.Out -match [regex]::Escape($a.Root)) 'the weird root path is shown intact (& ( ) ! ^ and non-ASCII)' 

    # 2 play from nothing: step 1, NVIDIA offer (N), S/X, input
    $r = Run-Bat $a.Bat '3NXK' (E)
    Check ($r.Code -eq 0) 'guided flow: play from nothing exits 0'
    Check (Test-Path (Join-Path $a.Root 'game-dir.txt')) 'guided flow: step 1 ran first and wrote game-dir.txt'
    Check ($r.Out -match 'Set the NVIDIA shader heap now') 'guided flow: NVIDIA shader heap offered'
    $lc = Get-Content (Join-Path $a.Root 'launch-choice.txt') -Raw
    Check ($lc -match 'console=X' -and $lc -match 'input=kbm' -and $lc -match 'nvoffered=1') 'launch-choice.txt remembers console, input and that step 2 was offered'
    $d = Get-Dump $a.Dump
    Check ($null -ne $d -and $d.Args -match '^RUN\|run\|' -and $d.Args.EndsWith('|--console|series-x|--execute')) 'rebar.exe got: run <game exe> --console series-x --execute'
    Check ($d.Args -match [regex]::Escape((Join-Path $a.Game 'game_scarlett_master.exe'))) 'the game exe path (with & and parentheses) is passed intact'
    Check ($d.Env['REBAR_CONTROLS'] -eq 'mnk' -and $d.Env['REBAR_PROMPTS'] -eq 'keys' -and $d.Env['REBAR_MOUSE_CAMERA'] -eq 'direct' -and $d.Env['REBAR_KEYBOARD_DRIVING'] -eq '1') 'KBM environment applied (from 3-Play-SeriesX-KBM.bat)'
    Check ($d.Env['REBAR_CACHE_DIR'] -eq (Join-Path $a.Root 'cache') -and $d.Env['REBAR_DATA_DIR'] -eq (Join-Path $a.Root 'data')) 'cache and data folders are under the root'
    Check ($d.Env['REBAR_ROOT'] -eq $a.Root -and $d.Env['REBAR_GAME_DIR'] -eq $a.Game) 'REBAR_ROOT and REBAR_GAME_DIR set by the .bat'
    Check (-not $d.Env.ContainsKey('REBAR_DLSS_PATH') -and -not $d.Env.ContainsKey('REBAR_FSR_PATH') -and -not $d.Env.ContainsKey('REBAR_SHADER_REPLACE')) 'runtime paths are unset when no such folder exists'
    Check ($d.Cwd -eq $a.Root) 'the game starts with the root as the working directory'
    Check ((Test-Path (Join-Path $a.Root 'cache')) -and (Test-Path (Join-Path $a.Root 'data')) -and (Test-Path (Join-Path $a.Root 'logs')) -and (Test-Path (Join-Path $a.Root 'mods'))) 'cache, data, logs, mods created next to the .bat'
    $logs = @(Get-ChildItem (Join-Path $a.Root 'logs') -Filter 'rebar-seriesx-kbm-*.log')
    Check ($logs.Count -eq 1 -and (Get-Content $logs[0].FullName -Raw) -match 'fake run started') 'timestamped log under logs\ (name from the reference file) holds the output'
    Check ($r.Out -match 'controls.ini was not found' -and $r.Out -match 'controls.example.ini') 'missing controls.ini: told, example named, game still started'
    Check (-not (Test-Path (Join-Path $a.Root 'fake-nv.txt'))) 'declining the NVIDIA offer changed nothing'

    # 3 same as last time (Y); no second NVIDIA offer
    Remove-Item $a.Dump
    $r = Run-Bat $a.Bat '3Y' (E)
    $d = Get-Dump $a.Dump
    Check ($r.Out -notmatch 'Set the NVIDIA shader heap now') 'the NVIDIA offer is made only once'
    Check ($r.Out -match 'Series X, Keyboard \+ Mouse' -and $null -ne $d -and $d.Args.EndsWith('series-x|--execute')) 'same as last time starts Series X KBM'

    # runtime folders beside the exe are picked up
    New-Item -ItemType Directory -Force -Path (Join-Path $a.Root 'bin\dlss'), (Join-Path $a.Root 'bin\shader-replace') | Out-Null
    Remove-Item $a.Dump
    $r = Run-Bat $a.Bat '3Y' (E)
    $d = Get-Dump $a.Dump
    Check ($d.Env['REBAR_DLSS_PATH'] -eq (Join-Path $a.Root 'bin\dlss') -and $d.Env['REBAR_SHADER_REPLACE'] -eq (Join-Path $a.Root 'bin\shader-replace') -and -not $d.Env.ContainsKey('REBAR_FSR_PATH')) 'runtime paths point at the folders that really exist (fsr stays unset)'
    Remove-Item -Recurse (Join-Path $a.Root 'bin\dlss'), (Join-Path $a.Root 'bin\shader-replace')

    # 4 profiles: every Series x input combination, flags straight from the reference
    $combos = @(
        @{ K = 'SK'; F = '3-Play-SeriesS-KBM.bat'; Dev = $none }, @{ K = 'XK'; F = '3-Play-SeriesX-KBM.bat'; Dev = $none },
        @{ K = 'SG'; F = '4-Play-SeriesS-Gamepad-Xbox.bat'; Dev = $xb }, @{ K = 'XG'; F = '4-Play-SeriesX-Gamepad-Xbox.bat'; Dev = $xb },
        @{ K = 'SG'; F = '5-Play-SeriesS-Gamepad-PS.bat'; Dev = $ps }, @{ K = 'XG'; F = '5-Play-SeriesX-Gamepad-PS.bat'; Dev = $ps }
    )
    foreach ($c in $combos) {
        Remove-Item $a.Dump -ErrorAction SilentlyContinue
        Remove-Item (Join-Path $a.Root 'launch-choice.txt') -ErrorAction SilentlyContinue
        [IO.File]::WriteAllText((Join-Path $a.Root 'launch-choice.txt'), "nvoffered=1`r`n")
        $r = Run-Bat $a.Bat ('3' + $c.K) (E @{ RBAT_TEST_DEVICES = $c.Dev })
        $d = Get-Dump $a.Dump
        $ref = Join-Path $refDir $c.F
        $want = @{}
        foreach ($l in [IO.File]::ReadAllLines($ref)) { if ($l -match '^(?:if not defined REBAR_[A-Z0-9_]+ )?set "(REBAR_[A-Z0-9_]+)=(.*)"\s*$') { $n = $Matches[1]; if (@('REBAR_ROOT', 'REBAR_GAME_DIR', 'REBAR_GAME_EXE', 'REBAR_OLD_CP') -notcontains $n -and $runtimeVars -notcontains $n) { $want[$n] = $Matches[2].Replace('%REBAR_ROOT%', $a.Root) } } }
        $ok = ($null -ne $d)
        if ($ok) { foreach ($k in $want.Keys) { if ($d.Env[$k] -ne $want[$k]) { $ok = $false; Write-Host ('    differs: ' + $k + ' want [' + $want[$k] + '] got [' + $d.Env[$k] + ']') } } }
        Check $ok ($c.F + ': every REBAR_ variable of the file reaches rebar.exe')
        $sname = if ($c.F -match 'SeriesS') { 'series-s' } else { 'series-x' }
        Check ($null -ne $d -and $d.Args.EndsWith('|--console|' + $sname + '|--execute')) ($c.F + ': arguments --console ' + $sname + ' --execute')
    }

    # 5 gamepad detection outcomes
    $pad = @(
        @{ N = 'none found: warning, then X'; Dev = $none; K = '3XGX'; WarnRe = 'WARNING: no gamepad was detected'; Prompts = 'xbox' },
        @{ N = 'none found: warning, then P'; Dev = $none; K = '3XGP'; WarnRe = 'WARNING: no gamepad was detected'; Prompts = 'playstation' },
        @{ N = 'both found: asked, P'; Dev = $both; K = '3XGP'; WarnRe = 'Both an Xbox and a PlayStation'; Prompts = 'playstation' },
        @{ N = 'both found: asked, X'; Dev = $both; K = '3XGX'; WarnRe = 'Both an Xbox and a PlayStation'; Prompts = 'xbox' },
        @{ N = 'other found: not recognised, asked, X'; Dev = $oth; K = '3XGX'; WarnRe = 'not recognised'; Prompts = 'xbox' },
        @{ N = 'Xbox found: no question'; Dev = $xb; K = '3XG'; WarnRe = 'Xbox controller detected'; Prompts = 'xbox' },
        @{ N = 'PlayStation found: no question'; Dev = $ps; K = '3XG'; WarnRe = 'PlayStation controller detected'; Prompts = 'playstation' }
    )
    foreach ($c in $pad) {
        Remove-Item $a.Dump -ErrorAction SilentlyContinue
        [IO.File]::WriteAllText((Join-Path $a.Root 'launch-choice.txt'), "nvoffered=1`r`n")
        $r = Run-Bat $a.Bat $c.K (E @{ RBAT_TEST_DEVICES = $c.Dev })
        $d = Get-Dump $a.Dump
        Check ($r.Out -match $c.WarnRe -and $null -ne $d -and $d.Env['REBAR_PROMPTS'] -eq $c.Prompts -and $d.Env['REBAR_CONTROLS'] -eq 'pad') ($c.N + ' -> prompts ' + $c.Prompts)
    }
    Remove-Item $a.Dump -ErrorAction SilentlyContinue
    [IO.File]::WriteAllText((Join-Path $a.Root 'launch-choice.txt'), "nvoffered=1`r`n")
    $r = Run-Bat $a.Bat '3XGKK' (E @{ RBAT_TEST_DEVICES = $none })   # no pad: K = keyboard instead
    $d = Get-Dump $a.Dump
    Check ($null -ne $d -and $d.Env['REBAR_CONTROLS'] -eq 'mnk') 'no gamepad: way back to keyboard + mouse'
    Remove-Item $a.Dump -ErrorAction SilentlyContinue
    $r = Run-Bat $a.Bat '3XGBQ' (E @{ RBAT_TEST_DEVICES = $none })   # B = back to the menu, then quit
    Check (-not (Test-Path $a.Dump) -and $r.Code -eq 0) 'no gamepad: way back to the menu without starting'
    $lc = Get-Content (Join-Path $a.Root 'launch-choice.txt') -Raw
    Remove-Item $a.Dump -ErrorAction SilentlyContinue
    [IO.File]::WriteAllText((Join-Path $a.Root 'launch-choice.txt'), "nvoffered=1`r`n")
    $r = Run-Bat $a.Bat '3XGP' (E @{ RBAT_TEST_DEVICES = $none })
    $lc = Get-Content (Join-Path $a.Root 'launch-choice.txt') -Raw
    Check ($lc -match 'pad=ps' -and $lc -match 'input=pad') 'the manual pad choice is remembered'
    # same-as-last with a pad: detection still runs and wins
    Remove-Item $a.Dump -ErrorAction SilentlyContinue
    $r = Run-Bat $a.Bat '3Y' (E @{ RBAT_TEST_DEVICES = $xb })
    $d = Get-Dump $a.Dump
    Check ($r.Out -match 'Gamepad \(PlayStation\)' -and $d.Env['REBAR_PROMPTS'] -eq 'xbox') 'same as last time (gamepad): the connected Xbox pad overrides the remembered PlayStation choice'

    # 6 exit code passthrough
    Remove-Item $a.Dump -ErrorAction SilentlyContinue
    [IO.File]::WriteAllText((Join-Path $a.Root 'launch-choice.txt'), "console=x`r`ninput=kbm`r`nnvoffered=1`r`n")
    $r = Run-Bat $a.Bat '3Y' (E @{ FAKE_EXIT = '7' })
    Check ($r.Code -eq 7) 'the game exit code (7) is the exit code of Rebar.bat'
    Check ($r.Out -match 'exit code 7') 'a failing run is explained'

    # 7 game folder moved since game-dir.txt was written
    [IO.File]::WriteAllText((Join-Path $a.Root 'game-dir.txt'), (Join-Path $base 'gone away') + "`r`n")
    Remove-Item $a.Dump -ErrorAction SilentlyContinue
    $r = Run-Bat $a.Bat '3Y' (E)
    Check ($r.Out -match 'moved or deleted' -and (Get-Content (Join-Path $a.Root 'game-dir.txt') -Raw).Trim() -eq $a.Game) 'moved game folder: revalidated, step 1 offered and fixed'
    Check ($null -ne (Get-Dump $a.Dump)) 'after fixing the folder the game starts'

    # 8 reference folder missing
    $b = New-Sandbox 'noref' 'bin'; Remove-Item -Recurse -Force (Join-Path $b.Root 'reference')
    [IO.File]::WriteAllText((Join-Path $b.Root 'game-dir.txt'), $b.Game + "`r`n")
    $r = Run-Bat $b.Bat '3Q' (E @{ FAKE_OUT = $b.Dump })
    Check ($r.Out -match 'reference folder was not found' -and -not (Test-Path $b.Dump)) 'reference folder missing: says so and starts nothing'

    # 9 rebar.exe missing
    $c2 = New-Sandbox 'noexe' 'none'
    $r = Run-Bat $c2.Bat '3Q' (E @{ FAKE_OUT = $c2.Dump })
    Check ($r.Out -match 'rebar.exe was not found') 'rebar.exe missing: clear message, nothing started'
    $r = Run-Bat $c2.Bat '3Q' (E @{ FAKE_OUT = $c2.Dump; REBAR_EXE = $fakeExe })
    Check ($r.Out -match [regex]::Escape($fakeExe)) 'REBAR_EXE is used by the .bat'

    # 10 REBAR_ROOT elsewhere
    $rootElse = Join-Path $base 'else root (1)'; New-Item -ItemType Directory -Force -Path $rootElse | Out-Null
    [IO.File]::WriteAllText((Join-Path $rootElse 'game-dir.txt'), $a.Game + "`r`n")
    Remove-Item $a.Dump -ErrorAction SilentlyContinue
    [IO.File]::WriteAllText((Join-Path $a.Root 'launch-choice.txt'), "nvoffered=1`r`n")
    $r = Run-Bat $a.Bat '3SK' (E @{ REBAR_ROOT = $rootElse })
    $d = Get-Dump $a.Dump
    Check ($null -ne $d -and $d.Env['REBAR_DATA_DIR'] -eq (Join-Path $rootElse 'data') -and (Test-Path (Join-Path $rootElse 'logs'))) 'REBAR_ROOT moves cache / data / logs elsewhere'

    # 11 administrator by accident, and another rebar.exe running
    [IO.File]::WriteAllText((Join-Path $a.Root 'launch-choice.txt'), "console=x`r`ninput=kbm`r`nnvoffered=1`r`n")
    Remove-Item $a.Dump -ErrorAction SilentlyContinue
    $r = Run-Bat $a.Bat '3CY' (E @{ RBAT_TEST_ADMIN = '1' })
    Check ($r.Out -match 'running as administrator' -and $null -ne (Get-Dump $a.Dump)) 'running elevated: warned, [C] continues'
    Remove-Item $a.Dump -ErrorAction SilentlyContinue
    $r = Run-Bat $a.Bat '3BQ' (E @{ RBAT_TEST_ADMIN = '1' })
    Check (-not (Test-Path $a.Dump)) 'running elevated: [B] goes back without starting'
    $sleeper = Start-Process -FilePath (Join-Path $a.Root 'bin\rebar.exe') -ArgumentList 'sleep' -PassThru -WindowStyle Hidden
    Start-Sleep -Milliseconds 600
    Remove-Item $a.Dump -ErrorAction SilentlyContinue
    $r = Run-Bat $a.Bat '3BQ' (E)
    Check ($r.Out -match 'another rebar.exe is already running' -and -not (Test-Path $a.Dump)) 'another rebar.exe running: warned, [B] goes back'
    $r = Run-Bat $a.Bat '3CY' (E)
    Check ($null -ne (Get-Dump $a.Dump)) 'another rebar.exe running: [C] continues'
    try { $sleeper.Kill() } catch { }

    # 12 step 2 (NVIDIA shader heap): elevate (simulated), UAC refused, non-NVIDIA
    $n = New-Sandbox 'nv' 'bin'
    $ne = E @{ FAKE_OUT = $n.Dump }
    $r = Run-Bat $n.Bat '21Q' $ne
    Check ($r.Out -match 'UAC' -and (Test-Path (Join-Path $n.Root 'bin\fake-nv.txt')) -and (Get-Content $n.Dump -Raw) -match 'NVPROFILE set') 'step 2: elevated copy runs rebar.exe nv-profile'
    Check ($r.Out -match 'shader heap set: 2048 MiB') 'step 2: status afterwards shows 2048 MiB'
    Check ($r.Out -match 'Windows reports about 15 GB' -and $r.Out -match 'Suggestion: \[1\]') 'step 2: VRAM suggestion is shown'
    Remove-Item (Join-Path $n.Root 'bin\fake-nv.txt'), $n.Dump -ErrorAction SilentlyContinue
    $r = Run-Bat $n.Bat '22Q' $ne
    Check ((Get-Content $n.Dump -Raw) -match 'NVPROFILE set') 'step 2: option 2 applies shader heap via nv-profile'
    Remove-Item (Join-Path $n.Root 'bin\fake-nv.txt'), $n.Dump -ErrorAction SilentlyContinue
    $r = Run-Bat $n.Bat '21Q' (E @{ FAKE_OUT = $n.Dump; RBAT_TEST_ELEVATE = 'refuse' })
    Check ($r.Out -match 'refused or cancelled' -and -not (Test-Path (Join-Path $n.Root 'bin\fake-nv.txt')) -and $r.Code -eq 0) 'step 2: UAC refused -> message, nothing changed, back to the menu'
    $r = Run-Bat $n.Bat '23Q' $ne
    Check (-not (Test-Path (Join-Path $n.Root 'bin\fake-nv.txt'))) 'step 2: cancel does nothing'
    $r = Run-Bat $n.Bat '2NQ' (E @{ FAKE_OUT = $n.Dump; RBAT_TEST_GPU = 'amd' })
    Check ($r.Out -match 'No NVIDIA GPU was found' -and -not (Test-Path (Join-Path $n.Root 'bin\fake-nv.txt'))) 'step 2 on a non-NVIDIA GPU: skipped politely'
    $r = Run-Bat $n.Bat '21Q' (E @{ FAKE_OUT = $n.Dump; RBAT_TEST_ADMIN = '1' })
    Check ($r.Out -notmatch 'UAC' -and (Test-Path (Join-Path $n.Root 'bin\fake-nv.txt'))) 'step 2 when already elevated: no second UAC, applies directly'
    $r = Run-Bat $n.Bat '' (E @{ RBAT_TEST_ADMIN = '0' }) ('/elevated step2 "' + $n.Root + '" "' + (Join-Path $n.Root 'bin\rebar.exe') + '" 2048 ""')
    Check ($r.Out -match 'not running as administrator' -and $r.Code -eq 1) '/elevated without admin rights refuses to act'

    # guided flow: NVIDIA offered, accepted
    $m = New-Sandbox 'guided' 'bin'
    $r = Run-Bat $m.Bat '3Y1XK' (E @{ FAKE_OUT = $m.Dump })
    Check ((Test-Path (Join-Path $m.Root 'bin\fake-nv.txt')) -and $null -ne (Get-Dump $m.Dump)) 'guided flow: offer accepted -> step 2 runs, then the game starts'
    $m2 = New-Sandbox 'guided2' 'bin'
    [IO.File]::WriteAllText((Join-Path $m2.Root 'game-dir.txt'), $m2.Game + "`r`n")
    $r = Run-Bat $m2.Bat '3Y1XK' (E @{ FAKE_OUT = $m2.Dump; RBAT_TEST_ELEVATE = 'refuse' })
    Check ($r.Out -match 'refused or cancelled' -and $null -ne (Get-Dump $m2.Dump)) 'guided flow: UAC refused -> back on the way to the game, which starts'
    $m3 = New-Sandbox 'guided3' 'bin'
    [IO.File]::WriteAllText((Join-Path $m3.Root 'game-dir.txt'), $m3.Game + "`r`n")
    $r = Run-Bat $m3.Bat '3XK' (E @{ FAKE_OUT = $m3.Dump; RBAT_TEST_GPU = 'amd' })
    Check ($r.Out -notmatch 'shader heap now' -and $null -ne (Get-Dump $m3.Dump)) 'guided flow: no NVIDIA offer on an AMD GPU'
    $m4 = New-Sandbox 'guided4' 'bin'
    [IO.File]::WriteAllText((Join-Path $m4.Root 'game-dir.txt'), $m4.Game + "`r`n")
    New-Item -ItemType Directory -Force -Path (Join-Path $m4.Root 'bin') | Out-Null
    [IO.File]::WriteAllText((Join-Path $m4.Root 'bin\fake-nv.txt'), 'rebar.exe: profile "Rebar", shader heap 2048 MiB (0x80000000)')
    $r = Run-Bat $m4.Bat '3XK' (E @{ FAKE_OUT = $m4.Dump })
    Check ($r.Out -notmatch 'Set the NVIDIA shader heap now' -and $null -ne (Get-Dump $m4.Dump)) 'guided flow: no offer when the profile is already set'

    # 13 step 2b (Defender)
    $s2 = New-Sandbox 'def' 'bin'
    $r = Run-Bat $s2.Bat 'B1Q' (E @{ FAKE_OUT = $s2.Dump })
    Check ($r.Out -match '\(test\) would add the Defender exclusion for: ' + [regex]::Escape((Join-Path $s2.Root 'cache\pipelines'))) 'step 2b: add -> the pipeline cache folder in the elevated step'
    $r = Run-Bat $s2.Bat 'B2Q' (E)
    Check ($r.Out -match 'would remove the Defender') 'step 2b: remove'
    $r = Run-Bat $s2.Bat 'B3Q' (E)
    Check ($r.Out -notmatch 'would add' -and $r.Out -notmatch 'would remove') 'step 2b: cancel does nothing'
    $r = Run-Bat $s2.Bat 'B1Q' (E @{ RBAT_TEST_ELEVATE = 'refuse' })
    Check ($r.Out -match 'refused or cancelled') 'step 2b: UAC refused -> message and back to the menu'
    $r = Run-Bat $s2.Bat 'B1Q' (E @{ REBAR_PIPELINE_CACHE_DIR = (Join-Path $base 'my pipes (1)') })
    Check ($r.Out -match [regex]::Escape((Join-Path $base 'my pipes (1)'))) 'step 2b: REBAR_PIPELINE_CACHE_DIR is honoured'

    # 14 step 1 from the menu, run from another current directory
    $s1 = New-Sandbox 'step1' 'bin'
    $r = Run-Bat $s1.Bat '1Q' (E @{ RBAT_TEST_PICK = $s1.Game }) '' $env:SystemRoot
    Check ((Get-Content (Join-Path $s1.Root 'game-dir.txt') -Raw).Trim() -eq $s1.Game) 'step 1 from the menu writes game-dir.txt (run from another current directory)'
    $r = Run-Bat $s1.Bat '1Q' (E @{ RBAT_TEST_PICK = $base })
    Check ($r.Out -match 'ERROR: game_scarlett_master.exe not found' -and $r.Out -match 'create game-dir.txt yourself') 'step 1 with a wrong folder: error and the manual hint'

    # 15 help and missing lib
    $r = Run-Bat $a.Bat '' (E) '/?'
    Check ($r.Out -match 'REBAR_EXE' -and $r.Code -eq 0) '/? prints the usage'
    $lonely = Join-Path $base 'lonely'; New-Item -ItemType Directory -Force -Path $lonely | Out-Null; Copy-Item $a.Bat $lonely
    $r = Run-Bat (Join-Path $lonely 'Rebar.bat') '' (E)
    Check ($r.Code -eq 9 -and $r.Out -match 'helper folder') 'Rebar.bat without lib\ explains and stops'
}

# =============================================================================
if (Want 'runtimes') {
    Section 'Runtimes.bat with a fake get-runtimes.ps1'
    $a = New-Sandbox 'rt' 'bin'
    $log = Join-Path $ext 'stub.log'
    $re = @{ REBAR_RUNTIMES_SCRIPT = $stub; STUB_LOG = $log; RBAT_TEST_GPU = 'none' }
    function RE([hashtable]$more = @{}) { $h = @{}; foreach ($k in $re.Keys) { $h[$k] = $re[$k] }; foreach ($k in $more.Keys) { $h[$k] = $more[$k] }; return $h }
    $rb = Join-Path $a.Root 'Runtimes.bat'
    Remove-Item $log -ErrorAction SilentlyContinue
    $r = Run-Bat $rb 'Q' (RE)
    Check ($r.Code -eq 0 -and $r.Out -match 'D3D12 Agility SDK\s+OK' -and $r.Out -match 'DLSS \+ frame generation\s+MISSING' -and $r.Out -match 'NVIDIA Streamline' -and $r.Out -match 'Replacement shaders') 'table shows one row per runtime with its state'
    Check ($r.Out -match 'detail of d3d12' -and $r.Out -match 'some.where') 'rows show where and detail'
    Check ((Get-Content $log -Raw) -match [regex]::Escape('ExeDir=' + (Join-Path $a.Root 'bin'))) 'get-runtimes gets -ExeDir = the folder of rebar.exe'
    Remove-Item $log -ErrorAction SilentlyContinue
    $r = Run-Bat $rb '1Q' (RE)
    Check ($r.Out -match 'Already supplied' -and -not (Fetched $log)) 'row OK: key 1 does not start a fetch'
    Remove-Item $log -ErrorAction SilentlyContinue
    $r = Run-Bat $rb '4Q' (RE)
    Check ($r.Out -match 'Not needed on this PC' -and -not (Fetched $log)) 'row NOTNEEDED: key 4 does not start a fetch'
    Remove-Item $log -ErrorAction SilentlyContinue
    $r = Run-Bat $rb '2Q' (RE)
    Check ((Get-Content $log -Raw) -match 'FETCH dlss ExeDir=.* Force=False') 'key 2 fetches dlss (not forced)'
    Remove-Item $log -ErrorAction SilentlyContinue
    $r = Run-Bat $rb '3Q' (RE)
    Check ((Get-Content $log -Raw) -match 'FETCH fsr ') 'key 3 fetches fsr'
    Remove-Item $log -ErrorAction SilentlyContinue
    $r = Run-Bat $rb '2Q' (RE @{ STUB_STATES = 'dlss=OK,streamline=MISSING' })
    Check ((Get-Content $log -Raw) -match 'FETCH dlss ') 'DLSS OK but Streamline missing: key 2 still fetches'
    Remove-Item $log -ErrorAction SilentlyContinue
    $r = Run-Bat $rb '2Q' (RE @{ STUB_STATES = 'dlss=OK,streamline=OK' })
    Check ($r.Out -match 'Already supplied' -and -not (Fetched $log)) 'DLSS and Streamline both OK: key 2 does not fetch'
    Remove-Item $log -ErrorAction SilentlyContinue
    $r = Run-Bat $rb 'AQ' (RE @{ STUB_STATES = 'd3d12=OK,dlss=MISSING,streamline=MISSING,fsr=MISSING,mfg=MISSING' })
    $fl = (Get-Content $log -Raw)
    Check ($r.Out -match 'optional') 'A: the optional MFG unlocker is asked about'
    Remove-Item $log -ErrorAction SilentlyContinue
    $r = Run-Bat $rb 'ANQ' (RE @{ STUB_STATES = 'd3d12=OK,dlss=MISSING,streamline=MISSING,fsr=MISSING,mfg=MISSING' })
    Check ((Get-Content $log -Raw) -match 'FETCH dlss,fsr ') 'A (MFG declined): fetches only the missing ones, not d3d12 (already OK)'
    Remove-Item $log -ErrorAction SilentlyContinue
    $r = Run-Bat $rb 'AYQ' (RE @{ STUB_STATES = 'd3d12=MISSING,dlss=OK,streamline=OK,fsr=OK,mfg=MISSING' })
    Check ((Get-Content $log -Raw) -match 'FETCH d3d12,mfg ') 'A (MFG accepted): d3d12 and mfg only'
    Remove-Item $log -ErrorAction SilentlyContinue
    $r = Run-Bat $rb 'AQ' (RE @{ STUB_STATES = 'd3d12=OK,dlss=OK,streamline=OK,fsr=OK,mfg=OK' })
    Check ($r.Out -match 'already supplied' -and -not (Fetched $log)) 'A with everything supplied: no fetch'
    Remove-Item $log -ErrorAction SilentlyContinue
    $r = Run-Bat $rb 'F1YQ' (RE)
    Check ((Get-Content $log -Raw) -match 'FETCH d3d12 .* Force=True') 'F 1 Y: forced re-fetch of an OK row after confirmation'
    Remove-Item $log -ErrorAction SilentlyContinue
    $r = Run-Bat $rb 'F1NQ' (RE)
    Check (-not (Fetched $log)) 'F 1 N: declined, nothing fetched'
    Remove-Item $log -ErrorAction SilentlyContinue
    $r = Run-Bat $rb 'RQ' (RE)
    Check ((([regex]::Matches((Get-Content $log -Raw), 'STATUS')).Count) -eq 2) 'R refreshes the status'
    foreach ($e in @(@{ C = '3'; W = 'offline|network' }, @{ C = '4'; W = 'verification' }, @{ C = '5'; W = 'not writable' }, @{ C = '6'; W = 'disk space' }, @{ C = '1'; W = 'rejected its arguments' })) {
        $r = Run-Bat $rb '2Q' (RE @{ STUB_EXIT = $e.C })
        Check ($r.Out -match ('Result \(' + $e.C + '\):') -and $r.Out -match $e.W) ('exit code ' + $e.C + ' is explained in plain words')
    }
    # script locations
    $b = New-Sandbox 'rt2' 'bin'; $sub = Join-Path $b.Root 'scripts\get'; New-Item -ItemType Directory -Force -Path $sub | Out-Null; Copy-Item $stub (Join-Path $sub 'get-runtimes.ps1')
    Remove-Item $log -ErrorAction SilentlyContinue
    $r = Run-Bat (Join-Path $b.Root 'Runtimes.bat') 'Q' @{ STUB_LOG = $log; RBAT_TEST_GPU = 'none' }
    Check ($r.Out -match 'D3D12 Agility SDK') 'scripts\get\ beside the .bat is used'
    $r = Run-Bat $a.Bat '4Q' @{ REBAR_RUNTIMES_SCRIPT = $stub; STUB_LOG = $log; RBAT_TEST_GPU = 'none' }
    $r = Run-Bat $a.Bat '41QQ' (RE)
    Check ($r.Out -match 'Rebar - Runtimes' -and $r.Out -match 'Already supplied' -and $r.Out -match 'Rebar - launcher') 'Rebar.bat key 4 opens Runtimes.bat and returns to the menu'
    $r = Run-Bat $rb 'Q' @{ RBAT_TEST_GPU = 'none' }
    Check ($r.Out -match 'get-runtimes.ps1 was not found') 'no get-runtimes.ps1 anywhere: clear message'
}

# =============================================================================
if (Want 'silent') {
    Section 'silent choice: lib\silent-choice.ps1 and the launchers'
    $a = New-Sandbox 'silent' 'bin'
    $sd = Join-Path $base 'silent dir (1)'
    $sdExe = Join-Path $sd 'choice.exe'
    $sp = Join-Path $a.Root 'lib\silent-choice.ps1'
    $sLog = Join-Path $ext 'stub-silent.log'
    function FirstChoice([string]$Out) { return @($Out -split "`r?`n" | Where-Object { $_ -match 'choice\.exe\s*$' } | ForEach-Object { $_.Trim() })[0] }
    # build into a private folder (RBAT_SILENT_DIR), never into %LOCALAPPDATA%
    $r = Run-Ps $sp '' @{ RBAT_SILENT_DIR = $sd }
    Check ($r.Code -eq 0 -and $r.Out.Trim() -eq '' -and (Test-Path -LiteralPath $sdExe)) 'silent-choice.ps1 builds choice.exe, prints nothing, exit 0'
    $t1 = (Get-Item -LiteralPath $sdExe).LastWriteTimeUtc
    Start-Sleep -Milliseconds 1100
    $r = Run-Ps $sp '' @{ RBAT_SILENT_DIR = $sd }
    Check ($r.Code -eq 0 -and (Get-Item -LiteralPath $sdExe).LastWriteTimeUtc -eq $t1) 'second run: exe is up to date, not rebuilt'
    $blocker = Join-Path $base 'a-file.txt'; [IO.File]::WriteAllText($blocker, 'x')
    $r = Run-Ps $sp '' @{ RBAT_SILENT_DIR = (Join-Path $blocker 'sub') }
    Check ($r.Code -ne 0 -and $r.Out.Trim() -eq '') 'silent-choice.ps1 that cannot build: non-zero exit, prints nothing'

    # (b) errorlevels of the built exe (called by full path, stdin from a file)
    function Ch([string]$Cmd, [string]$In) { return (New-Run -CmdLine ('"' + $sdExe + '" ' + $Cmd) -StdIn $In -Env @{ RBAT_TEST_NOPATH = '1' }) }
    $r = Ch '/c ABC /n' "B`r`n";      Check ($r.Code -eq 2) 'offered key B -> errorlevel 2'
    $r = Ch '/c ABC /n' "A`r`n";      Check ($r.Code -eq 1) 'offered key A -> errorlevel 1'
    $r = Ch '/c ABC /n' 'c';          Check ($r.Code -eq 3) 'lower case c matches C (case-insensitive) -> 3'
    $r = Ch '/c ABC /n' "ZZ1`r`nB";   Check ($r.Code -eq 2) 'unoffered keys are skipped, the next offered key counts'
    $r = Ch '/c ABC /n' '';           Check ($r.Code -eq 255) 'empty input -> 255'
    $r = Ch '/c ABC /n' "xyz`r`n";    Check ($r.Code -eq 255) 'only unoffered keys, then end of input -> 255'
    $r = Ch '/c aBc /n /cs' 'b';      Check ($r.Code -eq 255) '/CS: b does not match B'
    $r = Ch '/c aBc /n /cs' 'B';      Check ($r.Code -eq 2) '/CS: B matches B -> 2'
    $r = Ch '/cs /c aBc /n' 'a';      Check ($r.Code -eq 1) '/CS before /C: a is 1'
    $r = Ch '/c YN /m "Go? "' 'n';    Check ($r.Code -eq 2 -and $r.Out -match 'Go\? \[Y,N\]\?') '/M text and the [Y,N]? tail are printed, n -> 2'
    $r = Ch '/c YN /n /m "Go? "' 'y'; Check ($r.Code -eq 1 -and $r.Out -notmatch '\[Y,N\]') '/N hides the choice list'
    $r = Ch '/t 5 /d N /c YN /n' 'Y'; Check ($r.Code -eq 1) '/T and /D are accepted with redirected input'

    # (a) the launchers put the silent folder first on PATH
    $wenv = @{ RBAT_SILENT_DIR = $sd; RBAT_TEST_WHERE = '1'; RBAT_TEST_NOPATH = '1' }
    $r = Run-Bat $a.Bat '' $wenv '/?'
    Check ((FirstChoice $r.Out) -ieq $sdExe) 'Rebar.bat: the first choice on PATH is the silent one (not System32)'
    $r = Run-Bat $a.Bat 'ZZQ' $wenv
    Check ($r.Code -eq 0 -and $r.Out -match 'Rebar - launcher' -and ((FirstChoice $r.Out) -ieq $sdExe)) 'Rebar.bat: unoffered keys then Q run on the silent choice, menu reached'
    $r = Run-Bat (Join-Path $a.Root 'Runtimes.bat') 'Q' @{ RBAT_SILENT_DIR = $sd; RBAT_TEST_WHERE = '1'; RBAT_TEST_NOPATH = '1'; REBAR_RUNTIMES_SCRIPT = $stub; STUB_LOG = $sLog; RBAT_TEST_GPU = 'none' }
    Check ((FirstChoice $r.Out) -ieq $sdExe) 'Runtimes.bat standalone: the first choice on PATH is the silent one'
    $r = Run-Bat $a.Bat '4QQ' @{ RBAT_SILENT_DIR = $sd; RBAT_TEST_NOPATH = '1'; REBAR_RUNTIMES_SCRIPT = $stub; STUB_LOG = $sLog; RBAT_TEST_GPU = 'none' }
    Check ($r.Out -match 'Rebar - Runtimes' -and $r.Code -eq 0) 'Rebar.bat key 4 -> Runtimes.bat -> back, all on the silent choice'
    # fallback: build impossible -> the bat carries on (checked with /? so that no choice runs at all)
    $r = Run-Bat $a.Bat '' @{ RBAT_SILENT_DIR = (Join-Path $blocker 'sub'); RBAT_TEST_WHERE = '1'; RBAT_TEST_NOPATH = '1' } '/?'
    $fc = FirstChoice $r.Out
    Check ($r.Code -eq 0 -and $r.Out -match 'unified launcher' -and ($fc -notlike ($blocker + '*'))) 'build failure: Rebar.bat still starts and falls back to the real choice (no crash)'
}

} finally {
    if (-not $Keep) {
        Get-Process -Name rebar -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path.StartsWith($base) } | ForEach-Object { try { $_.Kill() } catch { } }
        Start-Sleep -Milliseconds 300
        try { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue } catch { }
        try { Remove-Item -LiteralPath $ext -Recurse -Force -ErrorAction SilentlyContinue } catch { }
    } else { Write-Host ('kept: ' + $base + '  and  ' + $ext) }
}

Write-Host ''
Write-Host ('passed: ' + $script:pass + '   failed: ' + $script:fail)
foreach ($f in $script:failures) { Write-Host ('  FAILED: ' + $f) -ForegroundColor Red }
exit $script:fail
