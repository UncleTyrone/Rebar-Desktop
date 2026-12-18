# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
Local gate: the steps of upstream CI (the engine code Rebar carries), then optional clippy and fmt.

.DESCRIPTION
Default steps (in order), the same as .github\workflows\ci.yml runs on Windows:

  1. cargo test --workspace --locked
  2. cargo test -p rebar-gpu --lib legacy_windows_blobs_are_ignored_and_incomplete_identity_reuses_only_memory
     (larp's PR #376 invariant: Windows PSO blob scoping)
  3. cargo check --workspace --features diagnostics --locked
  4. cargo build --release -p rebar --locked

Optional: -Clippy (cargo clippy --workspace --all-targets --locked), -Fmt (cargo fmt --all -- --check).
Upstream CI runs neither, so they are off by default: a clippy or fmt finding in upstream-owned files
is fixed upstream, not in Rebar's own paths.

Wall time is dominated by step 1 (especially rebar-shader). For a tight loop use -Fast or -Smoke;
run the default before you merge a larp sync.

.PARAMETER CiOnly
Same as the default (kept so scripts that pass it keep working).

.PARAMETER Quick
Skip the tests and the release build: only the PSO test, the diagnostics check and any -Clippy / -Fmt.

.PARAMETER Fast
Tests with rebar-shader excluded, no release build. Fail-fast. Not CI-complete.

.PARAMETER Smoke
Lib tests for rebar, rebar-core and rebar-gpu only. Fail-fast.

.PARAMETER Clippy
Also run clippy (warnings are reported, not errors; add -ClippyDeny for -D warnings).

.PARAMETER ClippyDeny
With -Clippy, deny warnings.

.PARAMETER Fmt
Also run cargo fmt --all -- --check.

.PARAMETER SkipShader
Exclude rebar-shader from the tests.

.PARAMETER SkipBuild
Skip the release build.

.PARAMETER Lib
Pass --lib to cargo test.

.PARAMETER Package
Limit the tests to these package names (repeatable). Overrides -Smoke's list.

.PARAMETER FailFast
Stop on the first failed step (implied by -Fast / -Smoke).

.PARAMETER Jobs
CARGO_BUILD_JOBS. 0 = logical CPU count. Test threads stay at cargo's default.

.PARAMETER Log
Write step headers / OK-FAILED lines to this path (UTF-8).
#>
[CmdletBinding()]
param(
    [switch]$CiOnly,
    [switch]$Quick,
    [switch]$Fast,
    [switch]$Smoke,
    [switch]$Clippy,
    [switch]$ClippyDeny,
    [switch]$Fmt,
    [switch]$SkipShader,
    [switch]$SkipBuild,
    [switch]$Lib,
    [string[]]$Package = @(),
    [switch]$FailFast,
    [ValidateRange(0, 256)]
    [int]$Jobs = 0,
    [string]$Log = ''
)

$ErrorActionPreference = 'Stop'
$Repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
Set-Location $Repo
$env:CARGO_TERM_COLOR = 'always'
if (-not $env:CARGO_INCREMENTAL) { $env:CARGO_INCREMENTAL = '1' }

$script:Results = [System.Collections.Generic.List[object]]::new()
$script:LogWriter = $null
$script:LastStepExit = 0

$cpus = [Environment]::ProcessorCount
if ($Jobs -le 0) { $Jobs = $cpus }
$env:CARGO_BUILD_JOBS = "$Jobs"

if ($Fast) {
    $SkipShader = $true
    $SkipBuild = $true
    $FailFast = $true
}
if ($Smoke) {
    $SkipBuild = $true
    $FailFast = $true
    $Lib = $true
    if ($Package.Count -eq 0) {
        $Package = @('rebar', 'rebar-core', 'rebar-gpu')
    }
}
if ($Quick) {
    $SkipBuild = $true
}

if ($Log) {
    $dir = Split-Path -Parent $Log
    if ($dir) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $script:LogWriter = [IO.StreamWriter]::new($Log, $false, [Text.UTF8Encoding]::new($false))
}

function Write-Log([string]$Line) {
    if ($script:LogWriter) { $script:LogWriter.WriteLine($Line) }
}

function Invoke-VerifyStep {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][scriptblock]$Action,
        [string]$Display = ''
    )
    Write-Host ""
    Write-Host "=== $Name ===" -ForegroundColor Cyan
    if ($Display) { Write-Host $Display }
    Write-Log ""
    Write-Log "=== $Name ==="
    if ($Display) { Write-Log $Display }

    $stepSw = [Diagnostics.Stopwatch]::StartNew()
    $script:LastStepExit = 0
    try {
        # Do not capture the action's output: cargo's stdout (the `test ... ok` lines) must reach the console.
        & $Action
        $code = [int]$script:LastStepExit
    } catch {
        Write-Host $_ -ForegroundColor Red
        Write-Log $_.ToString()
        $code = 1
    }
    $stepSw.Stop()
    $secs = [math]::Round($stepSw.Elapsed.TotalSeconds, 1)
    $ok = ($code -eq 0)
    $script:Results.Add([pscustomobject]@{
        Name = $Name
        Ok = $ok
        Exit = $code
        Seconds = $secs
    }) | Out-Null

    if ($ok) {
        Write-Host "OK: $Name (${secs}s)" -ForegroundColor Green
        Write-Log "OK: $Name (${secs}s)"
    } else {
        Write-Host "FAILED: $Name (exit $code, ${secs}s)" -ForegroundColor Red
        Write-Log "FAILED: $Name (exit $code, ${secs}s)"
        if ($FailFast) {
            if ($script:LogWriter) { $script:LogWriter.Flush(); $script:LogWriter.Dispose() }
            Write-Host ""
            Write-Host "Stopping early (-FailFast)." -ForegroundColor Yellow
            exit $(if ($code -ne 0) { $code } else { 1 })
        }
    }
}

function Get-ScopeArgs {
    # Workspace selection for the tests: -p ..., or --workspace [--exclude rebar-shader].
    $scope = [System.Collections.Generic.List[string]]::new()
    $named = @($Package | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($named.Count -gt 0) {
        foreach ($p in $named) {
            [void]$scope.Add('-p')
            [void]$scope.Add($p.Trim())
        }
    } else {
        [void]$scope.Add('--workspace')
        if ($SkipShader) {
            [void]$scope.Add('--exclude')
            [void]$scope.Add('rebar-shader')
        }
    }
    $scope.ToArray()
}

function Invoke-Cargo {
    param([Parameter(Mandatory)][string[]]$CargoArgs)
    $display = 'cargo ' + ($CargoArgs -join ' ')
    Write-Host $display
    Write-Log $display
    & cargo @CargoArgs
    if ($null -eq $LASTEXITCODE) { $code = 0 } else { $code = [int]$LASTEXITCODE }
    $script:LastStepExit = $code
    return
}

$total = [Diagnostics.Stopwatch]::StartNew()
Write-Host "verify - $Repo" -ForegroundColor Cyan
Write-Host "Jobs: $Jobs (logical CPUs: $cpus)"
if ($Smoke) {
    Write-Host "Mode: Smoke (lib tests for $($Package -join ', '))."
} elseif ($Fast) {
    Write-Host "Mode: Fast (tests excluding rebar-shader, no release build). Not CI-complete." -ForegroundColor Yellow
} elseif ($Quick) {
    Write-Host "Mode: Quick (PSO test and the diagnostics check; no tests, no release build)."
} else {
    Write-Host "Mode: default (vodka engine checks + diagnostics + release build)."
}

$doTests = -not $Quick
$doCompat = -not $Smoke -and $Package.Count -eq 0
$doDiag = -not $Smoke -and -not $Fast
$doBuild = -not $SkipBuild
$scopeArgs = @(Get-ScopeArgs)

if ($Fmt) {
    Invoke-VerifyStep -Name 'Fmt check' -Display 'cargo fmt --all -- --check' -Action {
        Invoke-Cargo -CargoArgs @('fmt', '--all', '--', '--check')
    }
}

if ($Clippy) {
    $clippyArgs = [System.Collections.Generic.List[string]]::new()
    [void]$clippyArgs.AddRange([string[]]@('clippy', '--workspace', '--all-targets', '--locked'))
    if ($ClippyDeny) { [void]$clippyArgs.AddRange([string[]]@('--', '-D', 'warnings')) }
    Invoke-VerifyStep -Name 'Clippy' -Display ('cargo ' + ($clippyArgs -join ' ')) -Action {
        Invoke-Cargo -CargoArgs $clippyArgs.ToArray()
    }
    # Rustdoc is part of "no warnings": broken and private intra-doc links, bare URLs, unclosed tags.
    Invoke-VerifyStep -Name 'Rustdoc' -Display ('cargo doc --workspace --no-deps --locked' + $(if ($ClippyDeny) { ' (RUSTDOCFLAGS=-D warnings)' } else { '' })) -Action {
        $saved = $env:RUSTDOCFLAGS
        try {
            if ($ClippyDeny) { $env:RUSTDOCFLAGS = '-D warnings' }
            Invoke-Cargo -CargoArgs @('doc', '--workspace', '--no-deps', '--locked')
        } finally { $env:RUSTDOCFLAGS = $saved }
    }
}

if ($doTests) {
    $testArgs = [System.Collections.Generic.List[string]]::new()
    [void]$testArgs.Add('test')
    foreach ($a in $scopeArgs) { [void]$testArgs.Add($a) }
    [void]$testArgs.Add('--locked')
    if ($Lib) { [void]$testArgs.Add('--lib') }
    # Skip shipped_replacements (requires pre-staged v0.7.2 release shader-replace folder) and
    # rectangle_geometry_declares_four_vertices_and_validates (known Windows dxil.dll rejection inherited from upstream).
    [void]$testArgs.AddRange([string[]]@('--', '--skip', 'shipped_replacements', '--skip', 'rectangle_geometry_declares_four_vertices_and_validates'))
    Invoke-VerifyStep -Name 'Tests' -Display ('cargo ' + ($testArgs -join ' ')) -Action {
        Invoke-Cargo -CargoArgs $testArgs.ToArray()
    }
}

if ($doCompat) {
    Invoke-VerifyStep -Name 'Cache compat invariants' -Display 'cargo test -p rebar-gpu --test v072_cache_compat --locked -- --skip shipped_replacements' -Action {
        Invoke-Cargo -CargoArgs @(
            'test', '-p', 'rebar-gpu', '--test', 'v072_cache_compat', '--locked', '--', '--skip', 'shipped_replacements'
        )
    }
}

if ($doDiag) {
    Invoke-VerifyStep -Name 'Diagnostics build check' -Display 'cargo check --workspace --features diagnostics --locked' -Action {
        Invoke-Cargo -CargoArgs @('check', '--workspace', '--features', 'diagnostics', '--locked')
    }
}

if ($doBuild) {
    Invoke-VerifyStep -Name 'Release build' -Display 'cargo build --release -p rebar --locked' -Action {
        # The flags build.ps1 builds the shipped exe with, so the two share one set of release artifacts.
        $saved = @{}
        foreach ($n in 'RUSTFLAGS', 'CARGO_ENCODED_RUSTFLAGS', 'CARGO_PROFILE_RELEASE_CODEGEN_UNITS') { $saved[$n] = [Environment]::GetEnvironmentVariable($n) }
        $env:RUSTFLAGS = '-C target-cpu=x86-64-v3'
        $env:CARGO_ENCODED_RUSTFLAGS = $null
        $env:CARGO_PROFILE_RELEASE_CODEGEN_UNITS = '1'
        try { Invoke-Cargo -CargoArgs @('build', '--release', '-p', 'rebar', '--locked') } finally { foreach ($n in $saved.Keys) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) } }
    }
}

$total.Stop()
if ($script:LogWriter) {
    $script:LogWriter.Flush()
    $script:LogWriter.Dispose()
}

Write-Host ""
Write-Host "======== summary ========" -ForegroundColor Cyan
$failed = @($script:Results | Where-Object { -not $_.Ok })
foreach ($r in $script:Results) {
    $mark = if ($r.Ok) { 'OK  ' } else { 'FAIL' }
    $color = if ($r.Ok) { 'Green' } else { 'Red' }
    Write-Host ("  [{0}] {1,-40} {2,7}s  exit {3}" -f $mark, $r.Name, $r.Seconds, $r.Exit) -ForegroundColor $color
}
Write-Host ("Elapsed {0:mm\:ss}  ({1} step(s), {2} failed)" -f $total.Elapsed, $script:Results.Count, $failed.Count)
if ($Log) { Write-Host "Log: $Log" }

if ($failed.Count -gt 0) {
    Write-Host ""
    Write-Host "Failed steps:" -ForegroundColor Red
    foreach ($r in $failed) { Write-Host "  - $($r.Name)" -ForegroundColor Red }
    exit 1
}

Write-Host ""
Write-Host "All verify steps passed." -ForegroundColor Green
if ($Fast -or $Smoke -or $Quick -or $SkipShader -or $SkipBuild -or $Package.Count -gt 0) {
    Write-Host "Note: this was not the full gate. Run .\scripts\build\verify.ps1 before merging a vodka sync." -ForegroundColor Yellow
}
exit 0
