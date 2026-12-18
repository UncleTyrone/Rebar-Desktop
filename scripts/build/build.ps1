# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
Build Rebar (rebar.exe) into builds\<name>\.

.DESCRIPTION
Compiles a release (or diag) rebar.exe and packages it into
builds\rebar-<version>-<profile>\ (version from the workspace Cargo.toml).
The WPF/PowerShell launcher is **embedded in rebar.exe** at compile time
(apps/rebar/build_rebar.rs); a double-click, or `rebar.exe launcher`, unpacks it into
%LOCALAPPDATA%\rebar\launcher and opens it. No separate launcher folder is needed.

  builds\rebar-<version>-release\
    rebar.exe           (the whole release)

The launcher, larp's reference launcher files, the runtime fetch scripts (scripts\get) and the
compiled replacement shaders are all packed into rebar.exe. rebar.exe unpacks the shaders to
%LOCALAPPDATA%\rebar\shader-replace\<stamp> on first run when no shader-replace folder sits
beside it (or REBAR_SHADER_REPLACE names one). The .bat launchers (bat\) stay in the repository.
Rebar's code is the renamed larp tree (see sync\README.md); this script is Rebar's own.

.PARAMETER Profile
Cargo profile: release (default) or diag (adds the diagnostics feature).

.PARAMETER OutDir
Root for packaged builds. Default: <repo>\builds

.PARAMETER Clean
Delete OutDir entirely before packaging this build.

.PARAMETER Jobs
CARGO_BUILD_JOBS. 0 = logical CPU count. Default 0.
#>
[CmdletBinding()]
param(
    [ValidateSet("release", "diag")]
    [string]$Profile = "release",
    [string]$OutDir = "",
    [switch]$Clean,
    [int]$Jobs = 0
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$Repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
if ($OutDir -eq "") { $OutDir = Join-Path $Repo "builds" }

function Get-GitShortHash([string]$Dir) {
    try {
        $h = & git -C $Dir rev-parse --short HEAD 2>$null
        if ($LASTEXITCODE -eq 0 -and $h) { return ([string]$h).Trim() }
    } catch { }
    ""
}

function Get-RebarVersion([string]$Dir) {
    # apps\rebar\Cargo.toml holds vodka's release version (e.g. 0.7.7); fall back to workspace.package.version.
    $appToml = Join-Path $Dir "apps\rebar\Cargo.toml"
    if (Test-Path -LiteralPath $appToml) {
        $inPkg = $false
        foreach ($line in Get-Content -LiteralPath $appToml) {
            if ($line -match '^\s*\[package\]\s*$') { $inPkg = $true; continue }
            if ($inPkg -and $line -match '^\s*\[') { break }
            if ($inPkg -and $line -match '^\s*version\s*=\s*"([^"]+)"') { return $Matches[1] }
        }
    }
    $toml = Join-Path $Dir "Cargo.toml"
    if (-not (Test-Path -LiteralPath $toml)) { return "" }
    $inWorkspacePackage = $false
    foreach ($line in Get-Content -LiteralPath $toml) {
        if ($line -match '^\s*\[workspace\.package\]\s*$') {
            $inWorkspacePackage = $true
            continue
        }
        if ($inWorkspacePackage -and $line -match '^\s*\[') { break }
        if ($inWorkspacePackage -and $line -match '^\s*version\s*=\s*"([^"]+)"') {
            return $Matches[1]
        }
    }
    ""
}

function Get-PackageName([string]$ProfileName) {
    $ver = Get-RebarVersion $Repo
    if ($ver -eq "") { throw "No workspace.package.version in $Repo\Cargo.toml" }
    "rebar-$ver-$ProfileName"
}

function Get-FileSha256([string]$Path) {
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

Write-Host "Rebar build -> $OutDir  (profile=$Profile)"

if ($Jobs -eq 0) {
    $Jobs = [int]$env:NUMBER_OF_PROCESSORS
    if ($Jobs -lt 1) { $Jobs = 4 }
}
$env:CARGO_BUILD_JOBS = "$Jobs"

$TargetRoot = if ($env:CARGO_TARGET_DIR) { $env:CARGO_TARGET_DIR } else { Join-Path $Repo "target" }

Push-Location $Repo
try {
    $cargoArgs = @("build", "-p", "rebar", "--locked")
    if ($Profile -eq "release") {
        $cargoArgs += "--release"
    } else {
        $cargoArgs += @("--profile", "diag", "--features", "diagnostics")
    }
    # The speed build: whole-program fat LTO (Cargo.toml), one codegen unit and the x86-64-v3 baseline
    # (AVX2, BMI2, FMA; the title itself needs them). The three together are part of its measured frame rate.
    # The variables are restored after the build so a shell that calls this script is left as it was.
    $saved = @{}
    foreach ($n in 'RUSTFLAGS', 'CARGO_ENCODED_RUSTFLAGS', 'CARGO_PROFILE_RELEASE_CODEGEN_UNITS') { $saved[$n] = [Environment]::GetEnvironmentVariable($n) }
    if ($Profile -eq "release") {
        $env:RUSTFLAGS = '-C target-cpu=x86-64-v3'
        $env:CARGO_ENCODED_RUSTFLAGS = $null
        $env:CARGO_PROFILE_RELEASE_CODEGEN_UNITS = '1'
    }
    Write-Host ">> cargo $($cargoArgs -join ' ')"
    try { & cargo @cargoArgs } finally { foreach ($n in $saved.Keys) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) } }
    if ($LASTEXITCODE -ne 0) { throw "cargo build failed ($LASTEXITCODE)" }

    $exeSrc = Join-Path $TargetRoot "$Profile\rebar.exe"
    if (-not (Test-Path -LiteralPath $exeSrc)) {
        throw "Missing $exeSrc after cargo build."
    }

    if ($Clean -and (Test-Path -LiteralPath $OutDir)) {
        Write-Host ">> cleaning $OutDir"
        Remove-Item -LiteralPath $OutDir -Recurse -Force
    }
    New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

    $name = Get-PackageName $Profile
    $sha = Get-FileSha256 $exeSrc
    $pkg = Join-Path $OutDir $name
    Write-Host ">> packaging $pkg (overwrite in place)"
    New-Item -ItemType Directory -Force -Path $pkg | Out-Null
    # Copy over existing files so a running rebar.exe does not block the whole package.
    Copy-Item -LiteralPath $exeSrc -Destination (Join-Path $pkg "rebar.exe") -Force

    # A release is the exe alone. The launcher, larp's reference launcher files, the runtime fetch scripts and
    # the compiled replacement shaders are all packed into rebar.exe (apps/rebar/build_rebar.rs) and unpacked
    # under %LOCALAPPDATA%\rebar on first use. The .bat launchers (bat\) and docs stay in the repository.
    # Anything an earlier layout left in the package folder is removed (a locked file only warns).
    Get-ChildItem -LiteralPath $pkg -Force | Where-Object { $_.Name -ne "rebar.exe" } | ForEach-Object {
        try { Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction Stop }
        catch { Write-Warning "could not remove $($_.FullName): $($_.Exception.Message)" }
    }

    $mb = [math]::Round((Get-Item -LiteralPath (Join-Path $pkg "rebar.exe")).Length / 1MB, 1)
    Write-Host ""
    Write-Host "Done: $pkg"
    Write-Host "  rebar.exe only ($mb MB, launcher, reference files, fetch scripts and shaders embedded)"
    Write-Host "  version $(Get-RebarVersion $Repo), git $(Get-GitShortHash $Repo), SHA-256 $sha"
} finally {
    Pop-Location
}
