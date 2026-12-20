# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
Build Rebar (rebar.exe) into builds\<name>\.

.DESCRIPTION
Compiles a release (or diag) rebar.exe, writes the normal build into
builds\rebar-<version>-<profile>\ (version from the workspace Cargo.toml), and packages
the zip into packages\rebar-<version>-<profile>.zip. The build folder holds INSTALL.bat,
rebar.exe, and a plain README.txt. The zip contains that folder only. One run both
builds and packages.

The WPF/PowerShell launcher is embedded in rebar.exe at compile time
(apps/rebar/build_rebar.rs); a double-click, or `rebar.exe launcher`, unpacks it into
%LOCALAPPDATA%\rebar\launcher and opens it.

The launcher, reference launcher files, the runtime fetch scripts (scripts\get) and the
compiled replacement shaders are packed into rebar.exe. The .bat launchers (bat\) stay
in the repository. Rebar's code is the renamed vodka tree (see sync\README.md).

.PARAMETER Profile
Cargo profile: release (default) or diag (adds the diagnostics feature).

.PARAMETER OutDir
Root for normal builds. Default: <repo>\builds

.PARAMETER PackageDir
Root for release zips. Default: <repo>\packages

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
    [string]$PackageDir = "",
    [switch]$Clean,
    [int]$Jobs = 0
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$Repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
if ($OutDir -eq "") { $OutDir = Join-Path $Repo "builds" }
if ($PackageDir -eq "") { $PackageDir = Join-Path $Repo "packages" }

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

function Write-RebarInstallBat([string]$Path, [string]$PackageName) {
    $shortcut = 'powershell -NoProfile -ExecutionPolicy Bypass -Command "$dest=$env:DEST; $desk=$env:REBAR_DESKTOP_DIR; if (-not $desk) { $desk=[Environment]::GetFolderPath(''Desktop'') }; $s=(New-Object -ComObject WScript.Shell).CreateShortcut((Join-Path $desk ''Rebar.lnk'')); $s.TargetPath=(Join-Path $dest ''rebar.exe''); $s.Arguments=''launcher --play --exit-on-close''; $s.WorkingDirectory=$dest; $s.Description=''Rebar''; $s.Save()"'
    # Always asks first, in a Windows message box. A Rebar shortcut already on the desktop is not asked about:
    # a notice says it will be updated. Exit 0 = write the shortcut (add or update), 1 = leave the desktop alone.
    $ask = 'powershell -NoProfile -ExecutionPolicy Bypass -Command "Add-Type -AssemblyName System.Windows.Forms; $d=$env:REBAR_DESKTOP_DIR; if (-not $d) { $d=[Environment]::GetFolderPath(''Desktop'') }; $f=New-Object System.Windows.Forms.Form; $f.TopMost=$true; if (Test-Path (Join-Path $d ''Rebar.lnk'')) { [void][System.Windows.Forms.MessageBox]::Show($f,''A Rebar shortcut is already on your desktop. It will be updated to start this version.'',''Install Rebar'',''OK'',''Information''); exit 0 }; $r=[System.Windows.Forms.MessageBox]::Show($f,''Add a Rebar shortcut to your desktop?'',''Install Rebar'',''YesNo'',''Question''); if ($r -eq ''Yes'') { exit 0 } else { exit 1 }"'
    $lines = @(
        "@echo off",
        "setlocal EnableExtensions",
        "set `"HERE=%~dp0`"",
        "set `"NAME=$PackageName`"",
        "set `"SRC=%HERE%`"",
        "if not `"%REBAR_INSTALL_ROOT%`"==`"`" (set `"DESTROOT=%REBAR_INSTALL_ROOT%`") else (set `"DESTROOT=C:\Rebar\builds`")",
        "set `"DEST=%DESTROOT%\%NAME%`"",
        "if not exist `"%SRC%rebar.exe`" (",
        "  echo Could not find rebar.exe beside INSTALL.bat.",
        "  exit /b 1",
        ")",
        "if not exist `"%DESTROOT%`" mkdir `"%DESTROOT%`"",
        "if not exist `"%DEST%`" mkdir `"%DEST%`"",
        "copy /Y `"%SRC%rebar.exe`" `"%DEST%\rebar.exe`" >nul",
        "if errorlevel 1 (",
        "  echo Could not copy rebar.exe. Close Rebar and run INSTALL.bat again.",
        "  exit /b 1",
        ")",
        "if exist `"%SRC%README.txt`" copy /Y `"%SRC%README.txt`" `"%DEST%\README.txt`" >nul",
        "if exist `"%SRC%INSTALL.bat`" copy /Y `"%SRC%INSTALL.bat`" `"%DEST%\INSTALL.bat`" >nul",
        "if `"%REBAR_INSTALL_NOSHORTCUT%`"==`"1`" goto :noshortcut",
        "if `"%REBAR_INSTALL_SHORTCUT%`"==`"1`" goto :shortcut",
        $ask,
        "if errorlevel 1 goto :noshortcut",
        ":shortcut",
        $shortcut,
        "set `"MADE=Desktop shortcut: Rebar`"",
        "goto :done",
        ":noshortcut",
        "set `"MADE=Desktop shortcut: not added`"",
        ":done",
        "echo Installed Rebar to %DEST%",
        "echo %MADE%",
        "exit /b 0",
        ""
    )
    $text = ($lines -join "`r`n")
    [IO.File]::WriteAllText($Path, $text, [System.Text.Encoding]::ASCII)
}

function New-RebarReleaseZip([string]$PackageDir, [string]$PackageName, [string]$ZipPath) {
    $stage = Join-Path ([IO.Path]::GetTempPath()) ("rebar-zip-" + [Guid]::NewGuid().ToString("N"))
    [void][IO.Directory]::CreateDirectory($stage)
    try {
        $inner = Join-Path $stage $PackageName
        [void][IO.Directory]::CreateDirectory($inner)
        Copy-Item -LiteralPath (Join-Path $PackageDir "INSTALL.bat") -Destination (Join-Path $inner "INSTALL.bat") -Force
        Copy-Item -LiteralPath (Join-Path $PackageDir "rebar.exe") -Destination (Join-Path $inner "rebar.exe") -Force
        Copy-Item -LiteralPath (Join-Path $PackageDir "README.txt") -Destination (Join-Path $inner "README.txt") -Force
        if (Test-Path -LiteralPath $ZipPath) { Remove-Item -LiteralPath $ZipPath -Force }
        Add-Type -AssemblyName System.IO.Compression
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [System.IO.Compression.ZipFile]::Open($ZipPath, [System.IO.Compression.ZipArchiveMode]::Create)
        try {
            [void][System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, (Join-Path $inner "INSTALL.bat"), ($PackageName + "/INSTALL.bat"))
            [void][System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, (Join-Path $inner "rebar.exe"), ($PackageName + "/rebar.exe"))
            [void][System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, (Join-Path $inner "README.txt"), ($PackageName + "/README.txt"))
        } finally { $zip.Dispose() }
    } finally {
        try { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue } catch { }
    }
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
    $ver = Get-RebarVersion $Repo
    $sha = Get-FileSha256 $exeSrc
    $pkg = Join-Path $OutDir $name
    Write-Host ">> packaging $pkg (overwrite in place)"
    New-Item -ItemType Directory -Force -Path $pkg | Out-Null
    # Copy over existing files so a running rebar.exe does not block the whole package.
    Copy-Item -LiteralPath $exeSrc -Destination (Join-Path $pkg "rebar.exe") -Force

    . (Join-Path $PSScriptRoot "package-readme.ps1")
    $notesDir = Join-Path $Repo "launcher\relnotes"
    [void](Write-RebarPlainChangelogFile $notesDir (Join-Path $notesDir "CHANGELOG.txt"))
    $readme = New-RebarPackageReadme $ver $name $notesDir
    [IO.File]::WriteAllText((Join-Path $pkg "README.txt"), $readme, [System.Text.Encoding]::ASCII)

    # Keep rebar.exe, INSTALL.bat, and the plain README. Anything an earlier layout left in
    # the package folder is removed (a locked file only warns).
    Get-ChildItem -LiteralPath $pkg -Force | Where-Object { $_.Name -ne "rebar.exe" -and $_.Name -ne "README.txt" -and $_.Name -ne "INSTALL.bat" } | ForEach-Object {
        try { Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction Stop }
        catch { Write-Warning "could not remove $($_.FullName): $($_.Exception.Message)" }
    }

    $installBat = Join-Path $pkg "INSTALL.bat"
    Write-RebarInstallBat $installBat $name
    $looseBat = Join-Path $OutDir "INSTALL.bat"
    if (Test-Path -LiteralPath $looseBat) { Remove-Item -LiteralPath $looseBat -Force }
    $oldZip = Join-Path $OutDir "$name.zip"
    if (Test-Path -LiteralPath $oldZip) { Remove-Item -LiteralPath $oldZip -Force }
    New-Item -ItemType Directory -Force -Path $PackageDir | Out-Null
    $zipPath = Join-Path $PackageDir "$name.zip"
    Write-Host ">> writing $zipPath"
    New-RebarReleaseZip $pkg $name $zipPath

    $mb = [math]::Round((Get-Item -LiteralPath (Join-Path $pkg "rebar.exe")).Length / 1MB, 1)
    Write-Host ""
    Write-Host "Done: $pkg"
    Write-Host "  INSTALL.bat, rebar.exe ($mb MB), and README.txt"
    Write-Host "  $zipPath  ($name\INSTALL.bat, rebar.exe, README.txt)"
    Write-Host "  version $ver, git $(Get-GitShortHash $Repo), SHA-256 $sha"
} finally {
    Pop-Location
}
