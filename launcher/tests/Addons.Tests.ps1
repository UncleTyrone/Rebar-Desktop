# tests/Addons.Tests.ps1: the frame generation add-ons (lib/Addons.ps1): what OptiScaler.ini says and
# which route that is, the lines the guide gives for rebar written into an ini (kept as it was the
# first time), an install that cannot go ahead, removal by the launcher's own record, and that a file
# is never taken for a tool by its name. Temp folders with made-up files only; no real DLL is used.

$dir = New-TempDir "addons [a]"
$exeDir = [IO.Path]::Combine($dir, "bin")
[void][IO.Directory]::CreateDirectory($exeDir)

# ---------------------------------------------------------------- OptiScaler.ini

$ini = Read-OptiScalerIniText "[FrameGen]`r`nEnabled = true`r`nFGInput = DLSSG`r`n; FGOutput = fsrfg`r`nFGOutput = xefg`r`n[XeFG]`r`nInterpolationCount = 2`r`n[DLSS]`r`nRenderPresetOverride = true`r`n"
Assert-True ($ini.Enabled -eq "true" -and $ini.Input -eq "dlssg" -and $ini.Output -eq "xefg") "OptiScaler.ini is read without regard to case, comments skipped"
Assert-Equal "2" $ini.Interpolation "with XeFG's interpolation count"
Assert-True $ini.PresetOverride "and a forced DLSS preset"
Assert-Equal "streamline" (Get-OptiScalerRoute $ini) "FGInput=dlssg answers for DLSS-G: the Streamline route"
Assert-Equal "streamline" (Get-OptiScalerRoute (Read-OptiScalerIniText "[FrameGen]`nFGInput=nukems`nFGOutput=xefg")) "and so does nukems"
Assert-Equal "own" (Get-OptiScalerRoute (Read-OptiScalerIniText "[FrameGen]`nFGInput=fsrfg`nFGOutput=xefg")) "another input is OptiScaler's own frame generation"
Assert-Equal "off" (Get-OptiScalerRoute (Read-OptiScalerIniText "[FrameGen]`nFGInput=dlssg`nFGOutput=nofg")) "nofg is off"
Assert-Equal "off" (Get-OptiScalerRoute (Read-OptiScalerIniText "[FrameGen]`nEnabled=false`nFGInput=dlssg`nFGOutput=xefg")) "Enabled=false is off"
Assert-Equal "off" (Get-OptiScalerRoute (Read-OptiScalerIniText "[FrameGen]`nFGInput=auto`nFGOutput=xefg")) "auto is not set"
Assert-Equal "off" (Get-OptiScalerRoute $null) "no ini is off"

# ---------------------------------------------------------------- setting a key

$t = Set-IniKeyText "[a]`r`nx = 1`r`n`r`n[B]`r`ny = 2 `r`n" "b" "Y" "3"
Assert-Equal "[a]`r`nx = 1`r`n`r`n[B]`r`nY = 3`r`n" $t "a key is replaced in its section, section and key without regard to case, CRLF kept"
$t = Set-IniKeyText "[a]`nx = 1`n; note`n[c]`nz = 0`n" "a" "w" "5"
Assert-Equal "[a]`nx = 1`nw = 5`n; note`n[c]`nz = 0`n" $t "a new key goes after the section's last entry (LF kept)"
$t = Set-IniKeyText "[a]`nx = 1`n" "XeFG" "InterpolationCount" "1"
Assert-Equal "[a]`nx = 1`n`n[XeFG]`nInterpolationCount = 1`n" $t "a missing section is added at the end"
Assert-Equal "[s]`nk = v`n" (Set-IniKeyText "" "s" "k" "v") "an empty file gets the section"
$t = Set-IniKeyText "[a]`nx = 1`n[b]`nx = 9`n" "a" "x" "2"
Assert-Equal "[a]`nx = 2`n[b]`nx = 9`n" $t "the same key in another section stays"

# ---------------------------------------------------------------- the guide's lines

$lines = @(Get-OptiScalerRebarLines 3 | ForEach-Object { "[$($_[0])] $($_[1])=$($_[2])" })
Assert-Equal "[Upscalers] Dx12Upscaler=dlss,[FrameGen] Enabled=true,[FrameGen] FGInput=dlssg,[FrameGen] FGOutput=dlssg,[DLSSG] InterpolationCount=2,[DLSS] RenderPresetOverride=auto,[Log] LogToFile=true,[Log] LogLevel=2,[FrameGen] FGNvngxReplacement=auto" ($lines -join ",") "3x is the DLSS-G output's interpolation count 2, with the guide's other lines"
Assert-Equal "1" (@(Get-OptiScalerRebarLines 1)[4][2]) "below 2x is 2x"
Assert-Equal "5" (@(Get-OptiScalerRebarLines 9)[4][2]) "above 6x is 6x"
Assert-Equal "auto" (@(Get-OptiScalerRebarLines 4 | Where-Object { $_[1] -eq "FGNvngxReplacement" })[0][2]) "up to 4x puts the Nvngx replacement back to auto (an earlier 5x run must not leave Arturs behind)"
Assert-True (@(Get-OptiScalerRebarLines 2 | Where-Object { $_[0] -eq "Log" -and $_[1] -eq "LogToFile" -and $_[2] -eq "true" }).Count -eq 1) "OptiScaler's own log file is turned on, so there is an OptiScaler.log to read"
Assert-Equal "Arturs" (@(Get-OptiScalerRebarLines 6 | Where-Object { $_[1] -eq "FGNvngxReplacement" })[0][2]) "5x and 6x ask for the DLSS Enabler provider"
$noteDir = Join-Path ([IO.Path]::GetTempPath()) ("rebar-opti-note-" + [Guid]::NewGuid().ToString("N")); [void][IO.Directory]::CreateDirectory($noteDir)
Assert-True ((Get-OptiScalerMultiplierNote 5 $noteDir) -match "dlss-enabler-headless.dll" -and (Get-OptiScalerMultiplierNote 5 $noteDir) -match "streamline") "5x names what is missing"
Assert-False ((Get-OptiScalerMultiplierNote 2 $noteDir) -match "dlss-enabler") "2x does not ask for DLSS Enabler"
[void][IO.Directory]::CreateDirectory((Join-Path $noteDir "streamline"))
Assert-True ((Get-OptiScalerMultiplierNote 2 $noteDir) -match "streamline") "an empty streamline\ folder is not enough: its files are needed"
foreach ($n in "sl.interposer.dll", "nvngx_dlssg.dll") { [IO.File]::WriteAllText((Join-Path $noteDir "streamline\$n"), "x") }
[IO.File]::WriteAllText((Join-Path $noteDir "dlss-enabler-headless.dll"), "x")
Assert-Equal "" (Get-OptiScalerMultiplierNote 6 $noteDir) "with both there is nothing to say"
Remove-Item -LiteralPath $noteDir -Recurse -Force
Assert-Equal "5" (Read-OptiScalerIniText "[FrameGen]`nFGOutput=dlssg`n[DLSSG]`nInterpolationCount=5").Interpolation "the DLSS-G output's interpolation count is read"
$iniPath = [IO.Path]::Combine($exeDir, "OptiScaler.ini")
[IO.File]::WriteAllText($iniPath, "; made-up pack file`r`n[DLSS]`r`nRenderPresetOverride = true`r`nRenderPresetForAll = 1`r`n[Menu]`r`nScale = 1.0`r`n")
$new = Set-OptiScalerForRebar $iniPath 2
$back = Read-OptiScalerIniText ([IO.File]::ReadAllText($iniPath))
Assert-True ($back.Input -eq "fsrfg" -and $back.Output -eq "xefg" -and $back.Enabled -eq "true" -and $back.Interpolation -eq "1") "the ini is set up for rebar: FSR frame generation in, XeFG out, one generated frame at 2x"
Assert-Equal "5" (Read-OptiScalerIniText "[FrameGen]`nFGOutput=xefg`n[XeFG]`nInterpolationCount=5").Interpolation "XeFG's interpolation count is read"
Assert-Equal "false" ((Get-XefgRouteLines 4 | Where-Object { $_[1] -eq "Dxgi" })[2]) "OptiScaler does not pose as an NVIDIA card"
Assert-Equal "true" ((Get-XefgRouteLines 4 | Where-Object { $_[1] -eq "LoadAsiPlugins" })[2]) "it loads plugins (MFG Unlocker)"
Assert-Equal "3" ((Get-XefgRouteLines 4 | Where-Object { $_[1] -eq "InterpolationCount" })[2]) "4x is three generated frames"
Assert-Equal 1 @(Get-XefgRouteLines 1).Count "1x is one line: Enabled=false"
$mfgDir = Join-Path ([IO.Path]::GetTempPath()) ("rebar-mfg-" + [Guid]::NewGuid().ToString("N")); [void][IO.Directory]::CreateDirectory($mfgDir)
try {
    Assert-Equal "" (Install-MfgPlugin $mfgDir "") "no MFG Unlocker DLL: nothing copied"
    $mfgSrc = Join-Path $mfgDir "MFGUnlocker.dll"; [IO.File]::WriteAllText($mfgSrc, "mfg")
    $placed = Install-MfgPlugin $mfgDir $mfgSrc
    Assert-True ($placed -like "*OptiScaler\plugins\MFGUnlocker.asi" -and [IO.File]::Exists($placed)) "MFG Unlocker goes in as OptiScaler\plugins\MFGUnlocker.asi"
    Assert-Equal 64 (Get-OptiScalerPinnedAsset).Sha256.Length "the pinned OptiScaler build has a SHA-256"
} finally { Remove-Item -LiteralPath $mfgDir -Recurse -Force -ErrorAction SilentlyContinue }
Assert-True ($new -match '(?m)^Scale = 1\.0' -and $new -match '; made-up pack file') "every other line stays"
Assert-True ([IO.File]::ReadAllText("$iniPath.before-rebar") -match 'RenderPresetOverride = true') "the file as it was is kept beside it"
[void](Set-OptiScalerForRebar $iniPath 4)
Assert-True ([IO.File]::ReadAllText("$iniPath.before-rebar") -match 'RenderPresetOverride = true') "a second set-up keeps the first copy"
Assert-Equal "3" (Read-OptiScalerIniText ([IO.File]::ReadAllText($iniPath))).Interpolation "and changes the multiplier"

# ---------------------------------------------------------------- finding, installing, removing

$fake = [IO.Path]::Combine($exeDir, "dxgi.dll")
[IO.File]::WriteAllBytes($fake, [byte[]](0x4D, 0x5A, 0, 0))
Assert-Equal "" (Get-AddonTool $fake) "a file named dxgi.dll is not OptiScaler by its name"
Assert-Equal "" (Get-AddonTool ([IO.Path]::Combine($exeDir, "missing.dll"))) "nor is a file that is not there"
$found = Find-FrameGenAddons $exeDir ([IO.Path]::Combine($dir, "home"))
Assert-True ($found.OptiScaler -eq "" -and $found.Mfg -eq "") "no tool is found in a folder of made-up files"
Assert-Equal 1 @($found.Other).Count "the dxgi.dll is named as another mod's proxy"
$text = Get-FrameGenAddonsText $found
Assert-True ($text.OptiScaler -match '^Not installed' -and $text.Other -match 'dxgi\.dll') "and the panel says so"
Assert-Equal "" (Find-FrameGenAddons "" "").ExeDir "no rebar.exe: nothing is looked for"

$r = Install-OptiScaler ([IO.Path]::Combine($dir, "nothing here")) $exeDir
Assert-True (-not $r.Ok -and $r.Message -match 'No OptiScaler\.dll') "a folder without OptiScaler is refused"
$sevenZip = [IO.Path]::Combine($dir, "OptiScaler_0.9.5.7z")
[IO.File]::WriteAllBytes($sevenZip, [byte[]](0x37, 0x7A))
$r = Install-OptiScaler $sevenZip $exeDir
Assert-True (-not $r.Ok -and $r.Message -match '7-Zip') "a .7z is refused with what to do"
Assert-True (-not (Install-OptiScaler $dir "").Ok) "no rebar.exe folder is refused"
Assert-Equal "" (Find-OptiScalerSource $dir) "a folder with no OptiScaler.dll gives no source"

[IO.File]::WriteAllText([IO.Path]::Combine($exeDir, "libxess_fg.dll"), "x")
[void][IO.Directory]::CreateDirectory([IO.Path]::Combine($exeDir, "D3D12_Optiscaler"))
[IO.File]::WriteAllText([IO.Path]::Combine($exeDir, "kept.txt"), "x")
[IO.File]::WriteAllLines([IO.Path]::Combine($exeDir, (Get-OptiScalerRecordName)), [string[]]@("libxess_fg.dll", "D3D12_Optiscaler\", "dxgi.dll", "gone-already.dll"))
$gone = @(Remove-OptiScaler $exeDir)
Assert-Equal "libxess_fg.dll,D3D12_Optiscaler\" ($gone -join ",") "Remove takes out what the launcher recorded, files and folders"
Assert-True ([IO.File]::Exists($fake)) "but never a proxy that is not OptiScaler, even when recorded"
Assert-True ([IO.File]::Exists([IO.Path]::Combine($exeDir, "kept.txt"))) "and nothing it did not put there"
Assert-False ([IO.File]::Exists([IO.Path]::Combine($exeDir, (Get-OptiScalerRecordName)))) "the record goes with them"
Assert-Equal 0 @(Remove-MfgUnlocker $exeDir ([IO.Path]::Combine($dir, "home"))).Count "no MFG Unlocker: nothing is removed"
$dirs = @(Get-MfgUnlockerDirs $exeDir "C:\home")
Assert-Equal @($exeDir, [IO.Path]::Combine($exeDir, "mfg"), [IO.Path]::Combine($dir, "mfg"), "C:\home\mfg", "C:\home\mfg-unlocker") $dirs "MFG Unlocker is looked for where rebar.exe looks"
Assert-True (@(Get-OptiScalerNames) -contains "dxgi.dll" -and @(Get-OptiScalerNames).Count -eq 9) "OptiScaler's nine proxy names, as rebar.exe has them"

# One-click OptiScaler: latest release lookup, verified download, unpack, install; Streamline copied where OptiScaler looks.
function Invoke-RestMethod {
    param($Uri, $Headers, $TimeoutSec, $ErrorAction)
    [pscustomobject]@{ tag_name = "v9.9.9"; draft = $false; prerelease = $false; assets = @(
        [pscustomobject]@{ name = "Optiscaler_9.9.9-nightly.zip"; size = 100; browser_download_url = "https://evil.invalid/x.zip"; digest = "sha256:" + ("a" * 64) }
        [pscustomobject]@{ name = "Optiscaler_9.9.9-final.zip"; size = $script:optiZipSize; browser_download_url = "https://github.com/optiscaler/OptiScaler/releases/download/v9.9.9/Optiscaler_9.9.9-final.zip"; digest = "sha256:" + $script:optiZipSha }
    ) }
}
function Invoke-WebRequest {
    param($Uri, $OutFile, $Headers, [switch]$UseBasicParsing, $TimeoutSec, $ErrorAction)
    [IO.File]::Copy($script:optiZip, $OutFile, $true)
}
try {
    $dlWork = Join-Path ([IO.Path]::GetTempPath()) ("rebar-opti-dl-" + [Guid]::NewGuid().ToString("N")); [void][IO.Directory]::CreateDirectory($dlWork)
    $pack = Join-Path $dlWork "pack"; [void][IO.Directory]::CreateDirectory((Join-Path $pack "Licenses"))
    [IO.File]::WriteAllText((Join-Path $pack "OptiScaler.dll"), "not a real dll")
    [IO.File]::WriteAllText((Join-Path $pack "OptiScaler.ini"), "[FrameGen]`r`nEnabled=auto`r`n")
    [IO.File]::WriteAllText((Join-Path $pack "setup_windows.bat"), "echo")
    [IO.File]::WriteAllText((Join-Path $pack "!! README !!.txt"), "readme")
    [IO.File]::WriteAllText((Join-Path $pack "Licenses\a.txt"), "gpl")
    $script:optiZip = Join-Path $dlWork "o.zip"
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::CreateFromDirectory($pack, $script:optiZip)
    $script:optiZipSize = ([IO.FileInfo]$script:optiZip).Length
    $script:optiZipSha = (Get-RebarFileSha256 $script:optiZip).ToLowerInvariant()
    $origTool = ${function:Get-AddonTool}
    function Get-AddonTool([string]$Path) { if ([IO.Path]::GetFileName($Path) -eq "OptiScaler.dll" -and [IO.File]::Exists($Path)) { return "optiscaler" }; & $origTool $Path }
    # The one-click install uses the pinned build; here the pinned build is the mocked archive.
    function Get-OptiScalerPinnedAsset { Get-OptiScalerLatestAsset }
    $asset = Get-OptiScalerLatestAsset
    Assert-Equal "Optiscaler_9.9.9-final.zip" ([string]$asset.Name) "the stable archive with a digest is chosen, not the nightly"
    Assert-Equal "v9.9.9" ([string]$asset.Tag) "with the release tag"
    $dlExe = Join-Path $dlWork "exe"; [void][IO.Directory]::CreateDirectory($dlExe)
    $r = Install-OptiScalerRelease $dlExe
    Assert-True $r.Ok "the verified release installs: $($r.Message)"
    Assert-True ([IO.File]::Exists((Join-Path $dlExe "dxgi.dll"))) "OptiScaler.dll becomes dxgi.dll"
    Assert-True ([IO.File]::Exists((Join-Path $dlExe "OptiScaler.ini")) -and [IO.File]::Exists((Join-Path $dlExe "Licenses\a.txt"))) "its ini and folders come along"
    Assert-False ([IO.File]::Exists((Join-Path $dlExe "setup_windows.bat")) -or [IO.File]::Exists((Join-Path $dlExe "!! README !!.txt"))) "its setup script and readme do not"
    $script:optiZipSha = "b" * 64
    $dlExe2 = Join-Path $dlWork "exe2"; [void][IO.Directory]::CreateDirectory($dlExe2)
    $r = Install-OptiScalerRelease $dlExe2
    Assert-True (-not $r.Ok -and $r.Message -match 'SHA-256') "a download that differs from GitHub's digest is refused"
    Assert-False ([IO.File]::Exists((Join-Path $dlExe2 "dxgi.dll"))) "and nothing is installed"
    Assert-False (@(Get-ChildItem -LiteralPath ([IO.Path]::GetTempPath()) -Directory -Filter "rebar-optiscaler-dl-*" -ErrorAction SilentlyContinue).Count -gt 0) "the download folder is cleaned up"
    Assert-True (-not (Install-OptiScalerRelease "").Ok) "no rebar.exe folder is refused"

    # Streamline goes where OptiScaler looks.
    $slSrc = Join-Path $dlWork "dlss"; [void][IO.Directory]::CreateDirectory($slSrc)
    foreach ($n in "sl.interposer.dll", "sl.common.dll", "sl.dlss_g.dll") { [IO.File]::WriteAllText((Join-Path $slSrc $n), $n) }
    $sync = Sync-OptiScalerStreamline $dlExe @($slSrc)
    Assert-True (-not $sync.Ok -and @($sync.Missing) -contains "nvngx_dlssg.dll") "a source without nvngx_dlssg.dll is reported, naming it"
    [IO.File]::WriteAllText((Join-Path $slSrc "nvngx_dlssg.dll"), "g")
    foreach ($n in "sl.dlss.dll", "sl.reflex.dll", "sl.pcl.dll") { [IO.File]::WriteAllText((Join-Path $slSrc $n), $n) }
    $sync = Sync-OptiScalerStreamline $dlExe @("", (Join-Path $dlWork "nowhere"), $slSrc)
    Assert-True $sync.Ok "with everything in a source folder it is copied: $($sync.Message)"
    Assert-True ([IO.File]::Exists((Join-Path $dlExe "streamline\sl.interposer.dll")) -and [IO.File]::Exists((Join-Path $dlExe "streamline\nvngx_dlssg.dll"))) "into streamline\ beside rebar.exe"
    Assert-True ((Sync-OptiScalerStreamline $dlExe @()).Ok) "a second run has nothing left to do"
    Assert-Equal "" (Get-OptiScalerMultiplierNote 4 $dlExe) "and OptiScaler's 4x needs nothing more"
    $ds = Read-OptiScalerIniText "[FrameGen]`nEnabled=true`nFGInput=dlssg`nFGOutput=dlssg`n"
    $foundFake = [pscustomobject]@{ OptiScaler = "x"; Route = "streamline"; Ini = $ds }
    Assert-True (Test-OptiScalerNeedsStreamline $foundFake) "the DLSS-G output needs Streamline"
    Assert-False (Test-OptiScalerNeedsStreamline ([pscustomobject]@{ OptiScaler = "x"; Route = "own"; Ini = (Read-OptiScalerIniText "[FrameGen]`nFGInput=fsr3`nFGOutput=fsr3`n") })) "the other outputs do not"
    $slRows = [pscustomobject]@{ Items = @([pscustomobject]@{ Id = "streamline"; Present = $false }, [pscustomobject]@{ Id = "dlss"; Present = $false }) }
    Assert-Equal "streamline,dlss" ((@(Get-RuntimeLaunchWarnings $slRows ([ordered]@{ REBAR_UPSCALER = "fsr"; REBAR_FRAME_GENERATOR = "fsr" }) $true) | ForEach-Object { [string]$_.Item.Id }) -join ",") "launch warns for Streamline and DLSS when OptiScaler uses the DLSS-G output"
    Assert-Equal "" ((@(Get-RuntimeLaunchWarnings $slRows ([ordered]@{ REBAR_UPSCALER = "fsr"; REBAR_FRAME_GENERATOR = "fsr" })) | ForEach-Object { [string]$_.Item.Id }) -join ",") "and not otherwise"
} finally {
    Remove-Item function:Invoke-RestMethod, function:Invoke-WebRequest -ErrorAction SilentlyContinue
    if ($null -ne $origTool) { ${function:Get-AddonTool} = $origTool }
    if ($null -ne $dlWork -and [IO.Directory]::Exists($dlWork)) { Remove-Item -LiteralPath $dlWork -Recurse -Force -ErrorAction SilentlyContinue }
}

# A file in use cannot be overwritten but can be renamed (rebar.exe and the launcher load OptiScaler's DLLs): it is swapped, not an error.
$lockDir = Join-Path ([IO.Path]::GetTempPath()) ("rebar-lock-" + [Guid]::NewGuid().ToString("N")); [void][IO.Directory]::CreateDirectory($lockDir)
try {
    $srcFile = Join-Path $lockDir "new.dll"; $dstFile = Join-Path $lockDir "dst.dll"
    [IO.File]::WriteAllText($srcFile, "new bytes"); [IO.File]::WriteAllText($dstFile, "old bytes")
    $hold = New-Object IO.FileStream $dstFile, ([IO.FileMode]::Open), ([IO.FileAccess]::Read), ([IO.FileShare]::Read -bor [IO.FileShare]::Delete)
    try {
        Copy-AddonFile $srcFile $dstFile
        Assert-Equal "new bytes" ([IO.File]::ReadAllText($dstFile)) "an in-use file is replaced by renaming the old one aside"
        Assert-True ([IO.File]::Exists("$dstFile.rebar-old")) "and the old copy waits as .rebar-old"
    } finally { $hold.Dispose() }
    Remove-AddonLeftovers $lockDir
    Assert-False ([IO.File]::Exists("$dstFile.rebar-old")) "it is cleaned up once nothing holds it"
    $same = Join-Path $lockDir "same.dll"; [IO.File]::WriteAllText($same, "new bytes")
    $keep = New-Object IO.FileStream $same, ([IO.FileMode]::Open), ([IO.FileAccess]::Read), ([IO.FileShare]::Read)
    try { Copy-AddonFile $srcFile $same; Assert-True $true "identical bytes in use are left alone" } finally { $keep.Dispose() }
} finally { Remove-Item -LiteralPath $lockDir -Recurse -Force -ErrorAction SilentlyContinue }

# DLSS Enabler includes its own OptiScaler: a separate one beside it is refused, never installed as a second copy.
$ceDir = Join-Path ([IO.Path]::GetTempPath()) ("rebar-clash-" + [Guid]::NewGuid().ToString("N")); [void][IO.Directory]::CreateDirectory($ceDir)
try {
    Assert-Equal "" (Get-OptiScalerEnablerConflict $ceDir) "an empty folder has no clash"
    [IO.File]::WriteAllText((Join-Path $ceDir "dlss-enabler-headless.dll"), "x")
    Assert-Equal "" (Get-OptiScalerEnablerConflict $ceDir) "a lone dlss-enabler-headless.dll is not DLSS Enabler itself"
    [IO.File]::WriteAllText((Join-Path $ceDir "dlss-enabler-upscaler.dll"), "x")
    Assert-True ((Get-OptiScalerEnablerConflict $ceDir) -match 'already includes its own OptiScaler') "its own OptiScaler build (dlss-enabler-upscaler.dll) means DLSS Enabler is installed"
    $pk = Join-Path $ceDir "pack"; [void][IO.Directory]::CreateDirectory($pk); [IO.File]::WriteAllText((Join-Path $pk "OptiScaler.dll"), "x")
    $r = Install-OptiScaler $pk $ceDir
    Assert-True (-not $r.Ok -and $r.Message -match 'one or the other') "installing OptiScaler next to DLSS Enabler is refused"
    Assert-False ([IO.File]::Exists((Join-Path $ceDir "dxgi.dll"))) "and nothing is copied"
    $r = Install-OptiScalerRelease $ceDir
    Assert-True (-not $r.Ok -and $r.Message -match 'one or the other') "the one-click download refuses before downloading anything"
    Assert-True ((Find-DlssEnabler $ceDir).Installed) "Find-DlssEnabler reports it as installed"
} finally { Remove-Item -LiteralPath $ceDir -Recurse -Force -ErrorAction SilentlyContinue }

# Removing a file that is in use (a loaded DLL) renames it aside instead of failing.
$rmDir = Join-Path ([IO.Path]::GetTempPath()) ("rebar-rm-" + [Guid]::NewGuid().ToString("N")); [void][IO.Directory]::CreateDirectory($rmDir)
try {
    $busy = Join-Path $rmDir "busy.dll"; [IO.File]::WriteAllText($busy, "x")
    $hold = New-Object IO.FileStream $busy, ([IO.FileMode]::Open), ([IO.FileAccess]::Read), ([IO.FileShare]::Read -bor [IO.FileShare]::Delete)
    try { Remove-AddonPath $busy } finally { $hold.Dispose() }
    Assert-False ([IO.File]::Exists($busy)) "an in-use file no longer has its name (so nothing loads it)"
    Remove-AddonLeftovers $rmDir
    Assert-False ([IO.File]::Exists("$busy.rebar-old")) "and nothing is left once it is free"
    $free = Join-Path $rmDir "free.dll"; [IO.File]::WriteAllText($free, "x"); Remove-AddonPath $free
    Assert-False ([IO.File]::Exists($free)) "a free file is simply deleted"
} finally { Remove-Item -LiteralPath $rmDir -Recurse -Force -ErrorAction SilentlyContinue }

# DLSS Enabler: nvngx.ini carries OptiScaler's keys; 1x is off, up to 6x.
$deDir = Join-Path ([IO.Path]::GetTempPath()) ("rebar-de-" + [Guid]::NewGuid().ToString("N")); [void][IO.Directory]::CreateDirectory($deDir)
try {
    $s0 = Get-DlssEnablerState $deDir
    Assert-True (-not $s0.Installed -and $s0.Text -match 'never both') "no DLSS Enabler: not installed, and the text says it is one or the other"
    [IO.File]::WriteAllText((Join-Path $deDir "dlss-enabler-upscaler.dll"), "x")
    $s1 = Get-DlssEnablerState $deDir
    Assert-True ($s1.Installed -and $s1.IniPath -eq (Join-Path $deDir "nvngx.ini") -and $s1.Multiplier -eq 0) "installed, with nvngx.ini as its ini and no multiplier set yet"
    Assert-True ($s1.Text -match 'nvngx\.ini was not found') "a missing nvngx.ini is said so"
    [void](Set-OptiScalerForRebar $s1.IniPath 6)
    $s2 = Get-DlssEnablerState $deDir
    Assert-Equal 6 $s2.Multiplier "6x is written to nvngx.ini and read back"
    Assert-True ((Get-Content -LiteralPath $s1.IniPath -Raw) -match '(?m)^InterpolationCount\s*=\s*5') "6x is XeFG's count of 5"
    [void](Set-OptiScalerForRebar $s1.IniPath 3)
    Assert-Equal 3 (Get-DlssEnablerState $deDir).Multiplier "3x replaces it"
    Assert-True ((Get-Content -LiteralPath $s1.IniPath -Raw) -match '(?m)^InterpolationCount\s*=\s*2') "and its count is 2"
    [void](Set-OptiScalerForRebar $s1.IniPath 1)
    Assert-Equal 1 (Get-DlssEnablerState $deDir).Multiplier "1x turns frame generation off"
    Assert-Equal 1 @(Get-FrameGenIniLines 1).Count "1x is one line: Enabled=false"
    Assert-Equal 4 (Get-FrameGenMultiplierFromIni (Read-OptiScalerIniText "[FrameGen]`nEnabled=true`n[DLSSG]`nInterpolationCount=5") 4) "a 6x ini reads as 4x for OptiScaler alone (its limit)"
} finally { Remove-Item -LiteralPath $deDir -Recurse -Force -ErrorAction SilentlyContinue }

# OptiScaler / DLSS Enabler cannot see Rebar's nvngx_dlss.dll in %LOCALAPPDATA%: its path goes into [Libraries].
$dlDir = Join-Path ([IO.Path]::GetTempPath()) ("rebar-dl-" + [Guid]::NewGuid().ToString("N")); [void][IO.Directory]::CreateDirectory($dlDir)
try {
    $dlss = Join-Path $dlDir "nvngx_dlss.dll"
    Assert-Equal "" (Find-DlssRuntimeFile @($dlDir) "") "no nvngx_dlss.dll: nothing found"
    [IO.File]::WriteAllText($dlss, "x")
    Assert-Equal $dlss (Find-DlssRuntimeFile @("", $dlDir) "") "the folder that holds nvngx_dlss.dll is found"
    $ini = Join-Path $dlDir "nvngx.ini"
    [IO.File]::WriteAllText($ini, "[Libraries]`r`nNvngxDlssPath=auto`r`n[FrameGen]`r`nEnabled=auto`r`n")
    $t = Set-OptiScalerForRebar $ini 3 $dlss
    Assert-True ($t -match [regex]::Escape("NvngxDlssPath=$dlss") -or $t -match [regex]::Escape("NvngxDlssPath = $dlss")) "NvngxDlssPath points at Rebar's nvngx_dlss.dll"
    $t2 = Set-OptiScalerForRebar $ini 3 ""
    Assert-True ($t2 -match [regex]::Escape($dlss)) "a later setup with no path found keeps the one written"
} finally { Remove-Item -LiteralPath $dlDir -Recurse -Force -ErrorAction SilentlyContinue }

# DLSS Enabler bundles OptiScaler 0.9.4: no dlssg output, no Arturs. Its ini gets the lines that version reads.
$lgDir = Join-Path ([IO.Path]::GetTempPath()) ("rebar-lg-" + [Guid]::NewGuid().ToString("N")); [void][IO.Directory]::CreateDirectory($lgDir)
try {
    $old094 = "[Upscalers]`r`nDx12Upscaler=auto`r`n[FrameGen]`r`n; nofg, dlssg, nukems, fsrfg, upscaler, fsrfg30 - Default (auto) is nofg`r`nEnabled=auto`r`nFGInput=auto`r`n; nofg, fsrfg, xefg, nukems`r`nFGOutput=auto`r`n[XeFG]`r`nInterpolationCount=auto`r`n"
    Assert-True (Test-OptiScalerLegacyIni $old094) "an ini without FGNvngxReplacement is 0.9.4's"
    Assert-False (Test-OptiScalerLegacyIni "[FrameGen]`r`nFGNvngxReplacement=auto`r`n") "an ini with it is newer"
    $ini = Join-Path $lgDir "nvngx.ini"; [IO.File]::WriteAllText($ini, $old094)
    # What an earlier Rebar wrote: the newer lines.
    [IO.File]::WriteAllText("$ini.before-rebar", $old094)
    $wrong = Set-IniKeyText (Set-IniKeyText (Set-IniKeyText $old094 "FrameGen" "FGOutput" "dlssg") "FrameGen" "FGNvngxReplacement" "Arturs") "DLSSG" "InterpolationCount" "5"
    [IO.File]::WriteAllText($ini, $wrong)
    $t = Set-OptiScalerForRebar $ini 6 "" -Enabler
    Assert-True ($t -match '(?m)^FGOutput = xefg' -and $t -match '(?m)^FGInput = fsrfg') "0.9.4 has the XeFG output and the FSR frame generation input: the working setup's lines"
    Assert-True ($t -match '(?m)^InterpolationCount = 5' -and $t -match '(?m)^OptiDllPath = .*OptiScaler\r?$') "6x is a count of 5, and the OptiScaler\ folder beside rebar.exe is where it looks"
    Assert-True ($t -notmatch 'FGNvngxReplacement\s*=' -and $t -notmatch '(?m)^\[DLSSG\]') "the keys 0.9.4 does not know are taken out again"
    Assert-True ($t -match '(?m)^Enabled = true') "frame generation is on"
    $off = Set-OptiScalerForRebar $ini 1 ""
    Assert-True ($off -match '(?m)^Enabled = false') "1x turns it off"
    $x2 = Remove-IniKeyText "[A]`nk=1`n`n[B]`nz=2`n" "A" "k"
    Assert-True ($x2 -notmatch '\[A\]' -and $x2 -match '\[B\]') "a section left empty goes with its last key"
    # nvngx_dlss.dll is copied beside rebar.exe from Rebar's folder.
    $src = Join-Path $lgDir "src"; $exe = Join-Path $lgDir "exe"; [void][IO.Directory]::CreateDirectory($src); [void][IO.Directory]::CreateDirectory($exe)
    [IO.File]::WriteAllText((Join-Path $src "nvngx_dlss.dll"), "dlss"); [IO.File]::WriteAllText((Join-Path $src "nvngx_dlssd.dll"), "rr")
    $copied = @(Copy-DlssBesideExe $exe (Join-Path $src "nvngx_dlss.dll"))
    Assert-Equal 2 $copied.Count "nvngx_dlss.dll and nvngx_dlssd.dll are copied beside rebar.exe"
    Assert-True ([IO.File]::Exists((Join-Path $exe "nvngx_dlss.dll"))) "the copy is there"
} finally { Remove-Item -LiteralPath $lgDir -Recurse -Force -ErrorAction SilentlyContinue }

# A newer DLSS Enabler gets the same lines.
$nwDir = Join-Path ([IO.Path]::GetTempPath()) ("rebar-nw-" + [Guid]::NewGuid().ToString("N")); [void][IO.Directory]::CreateDirectory($nwDir)
try {
    $ini = Join-Path $nwDir "nvngx.ini"; [IO.File]::WriteAllText($ini, "[FrameGen]`r`nFGNvngxReplacement=auto`r`nFGInput=auto`r`n")
    $t = Set-OptiScalerForRebar $ini 6 "" -Enabler
    Assert-True ($t -match '(?m)^FGInput = fsrfg' -and $t -match '(?m)^FGOutput = xefg' -and $t -match '(?m)^InterpolationCount = 5') "6x: FSR frame generation in, XeFG out, count 5"
    $t = Set-OptiScalerForRebar $ini 2 "" -Enabler
    Assert-True ($t -match '(?m)^InterpolationCount = 1') "2x: count 1"
} finally { Remove-Item -LiteralPath $nwDir -Recurse -Force -ErrorAction SilentlyContinue }