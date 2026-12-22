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

Assert-True ((Get-OptiScalerNeedsText ([pscustomobject]@{ OptiScaler = "x"; Ini = (Read-OptiScalerIniText "[FrameGen]`nFGInput=fsrfg`nFGOutput=nofg`n") }) $env:TEMP) -notmatch "MFG Unlocker") "an output that is not XeFG does not need the MFG Unlocker plugin"
Assert-Equal "5" (Read-OptiScalerIniText "[FrameGen]`nFGOutput=dlssg`n[DLSSG]`nInterpolationCount=5").Interpolation "the DLSS-G output's interpolation count is read"
$iniPath = [IO.Path]::Combine($exeDir, "OptiScaler.ini")
[IO.File]::WriteAllText($iniPath, "; made-up pack file`r`n[DLSS]`r`nRenderPresetOverride = true`r`nRenderPresetForAll = 1`r`n[Menu]`r`nScale = 1.0`r`n")
$new = Set-OptiScalerForRebar $iniPath 2
$back = Read-OptiScalerIniText ([IO.File]::ReadAllText($iniPath))
Assert-True ($back.Input -eq "dlssg" -and $back.Output -eq "dlssg" -and $back.Upscaler -eq "dlss" -and $back.Enabled -eq "true" -and $back.Interpolation -eq "1") "the ini is set up for rebar: DLSS-G in and out on DLSS, one generated frame at 2x"
Assert-Equal "streamline" (Get-OptiScalerRoute $back) "which is the DLSS and Streamline route"
Assert-Equal "MFGUnlocker" ((Get-OptiScalerRouteLines 2 | Where-Object { $_[1] -eq "FGNvngxReplacement" })[2]) "the nvngx replacement is the MFG Unlocker plugin's DLSS-G provider"
Assert-Equal "5" (Read-OptiScalerIniText "[FrameGen]`nFGOutput=xefg`n[XeFG]`nInterpolationCount=5").Interpolation "XeFG's interpolation count is read"
Assert-Equal "false" ((Get-OptiScalerRouteLines 4 | Where-Object { $_[1] -eq "Dxgi" })[2]) "OptiScaler does not pose as an NVIDIA card"
Assert-Equal "true" ((Get-OptiScalerRouteLines 4 | Where-Object { $_[1] -eq "LoadAsiPlugins" })[2]) "it loads plugins (MFG Unlocker)"
Assert-Equal "3,3" (@(Get-OptiScalerRouteLines 4 | Where-Object { $_[1] -eq "InterpolationCount" } | ForEach-Object { $_[2] }) -join ",") "4x is three generated frames, for XeFG and DLSSG"
Assert-Equal 1 @(Get-OptiScalerRouteLines 1).Count "1x is one line: Enabled=false"
foreach ($k in "DisableUI", "DisableHudless") { Assert-Equal "false" ((Get-OptiScalerRouteLines 2 | Where-Object { $_[1] -eq $k })[2]) "$k is off: OptiScaler uses the UI texture and HUD-less image Rebar's DLSS frame generation tags" }
Assert-Equal "true" ((Get-OptiScalerRouteLines 2 | Where-Object { $_[1] -eq "DisableHUDFix" })[2]) "and its HUD fix is off"
Assert-Equal 0 @(Get-OptiScalerRouteLines 6 | Where-Object { $_[2] -match "^(fsrfg|xefg)$" }).Count "nothing on the route is FSR or XeFG"
$mfgDir = Join-Path ([IO.Path]::GetTempPath()) ("rebar-mfg-" + [Guid]::NewGuid().ToString("N")); [void][IO.Directory]::CreateDirectory($mfgDir)
try {
    Assert-Equal "" (Install-MfgPlugin $mfgDir "") "no MFG Unlocker DLL: nothing copied"
    $mfgSrc = Join-Path $mfgDir "MFGUnlocker.dll"; [IO.File]::WriteAllText($mfgSrc, "mfg")
    $placed = Install-MfgPlugin $mfgDir $mfgSrc
    Assert-True ($placed -like "*OptiScaler\plugins\MFGUnlocker.asi" -and [IO.File]::Exists($placed)) "MFG Unlocker goes in as OptiScaler\plugins\MFGUnlocker.asi"
    Assert-Equal 64 (Get-OptiScalerPinnedAsset).Sha256.Length "the pinned OptiScaler build has a SHA-256"
    Assert-Equal 64 (Get-MfgUnlockerPinnedAsset).Sha256.Length "and so does MFG Unlocker"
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
    if ([string]$Uri -like '*MFG-Unlocker*') { [IO.File]::Copy($script:mfgZip, $OutFile, $true) } else { [IO.File]::Copy($script:optiZip, $OutFile, $true) }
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
    $mfgPack = Join-Path $dlWork "mfgpack"; [void][IO.Directory]::CreateDirectory($mfgPack)
    [IO.File]::WriteAllText((Join-Path $mfgPack "MFGUnlocker.dll"), "mfg plugin bytes")
    $script:mfgZip = Join-Path $dlWork "m.zip"; [IO.Compression.ZipFile]::CreateFromDirectory($mfgPack, $script:mfgZip)
    function Get-MfgUnlockerPinnedAsset { [pscustomobject]@{ Tag = "v0"; Name = "MFGUnlocker-v0.zip"; Url = "https://github.com/dashdogy/MFG-Unlocker/releases/download/v0/m.zip"; Size = 1; Sha256 = (Get-RebarFileSha256 $script:mfgZip) } }
    # Streamline and NVIDIA's DLLs: nothing is downloaded in a test; the fetch is a stub that writes the files it was asked for.
    $script:nvHome = Join-Path $dlWork "rebar-home"; [void][IO.Directory]::CreateDirectory($script:nvHome)
    $script:origHome = $env:REBAR_LAUNCHER_HOME; $env:REBAR_LAUNCHER_HOME = $script:nvHome
    $script:nvFetches = 0
    function Invoke-OptiScalerNvidiaFetch([string]$ExeDir, [string]$To) { $script:nvFetches++; foreach ($n in @(Get-OptiScalerNvidiaFiles) + @("sl.dlss.dll", "nvngx_dlss.dll")) { [IO.File]::WriteAllText((Join-Path $To $n), "nv $n") }; [pscustomobject]@{ Ok = $true; Message = "" } }
    $asset = Get-OptiScalerLatestAsset
    Assert-Equal "Optiscaler_9.9.9-final.zip" ([string]$asset.Name) "the stable archive with a digest is chosen, not the nightly"
    Assert-Equal "v9.9.9" ([string]$asset.Tag) "with the release tag"
    $dlExe = Join-Path $dlWork "exe"; [void][IO.Directory]::CreateDirectory($dlExe)
    $r = Install-OptiScalerRelease $dlExe
    Assert-True $r.Ok "the verified release installs: $($r.Message)"
    Assert-True ([IO.File]::Exists((Join-Path $dlExe "dxgi.dll"))) "OptiScaler.dll becomes dxgi.dll"
    Assert-Equal "mfg plugin bytes" ([IO.File]::ReadAllText((Join-Path $dlExe "OptiScaler\plugins\MFGUnlocker.asi"))) "MFG Unlocker comes with OptiScaler, as its plugin: 5x and 6x need nothing else"
    Assert-True ($r.Message -match 'MFG Unlocker') "and the message says so"
    Assert-Equal 1 $script:nvFetches "OptiScaler's install also fetched Streamline"
    foreach ($n in "sl.interposer.dll", "sl.common.dll", "sl.dlss_g.dll", "sl.reflex.dll", "sl.pcl.dll", "nvngx_dlssg.dll") { Assert-True ([IO.File]::Exists((Join-Path $dlExe "OptiScaler\streamline\$n"))) "$n is in OptiScaler\streamline\" }
    Assert-False ([IO.File]::Exists((Join-Path $dlExe "OptiScaler\streamline\sl.dlss.dll")) -or [IO.File]::Exists((Join-Path $dlExe "OptiScaler\streamline\nvngx_dlss.dll"))) "only what OptiScaler loads: not sl.dlss.dll or nvngx_dlss.dll"
    Assert-False ([IO.File]::Exists((Join-Path $dlExe "sl.interposer.dll")) -or [IO.File]::Exists((Join-Path $dlExe "nvngx_dlssg.dll"))) "and no Streamline file is put straight beside the exe"
    Assert-True ([IO.File]::Exists((Join-Path $dlExe "nvngx_dlss.dll"))) "nvngx_dlss.dll is beside rebar.exe, where OptiScaler looks for it (else it detects no DLSS and no DLSS-capable GPU)"
    Assert-True ($r.Message -match 'Streamline') "the message says so"
    Assert-Equal 0 @(Get-OptiScalerNvidiaMissing $dlExe).Count "nothing of them is missing"
    Assert-True ((Get-OptiScalerNeedsText ([pscustomobject]@{ OptiScaler = "x"; Ini = [pscustomobject]@{ Output = "fsr"; Interpolation = "1" } }) $dlExe) -eq "") "with them the panel has nothing to add for them"
    $nvExe = Join-Path $dlWork "exe-nv"; [void][IO.Directory]::CreateDirectory($nvExe)
    Assert-True ((Get-OptiScalerNeedsText ([pscustomobject]@{ OptiScaler = "x"; Ini = [pscustomobject]@{ Output = "fsr"; Interpolation = "1" } }) $nvExe) -match "Streamline") "without them the panel says so"
    $dlssSrc = Join-Path $nvExe "dlss"; [void][IO.Directory]::CreateDirectory($dlssSrc)
    foreach ($n in @(Get-OptiScalerNvidiaFiles) + @("sl.dlss.dll", "nvngx_dlss.dll")) { [IO.File]::WriteAllText((Join-Path $dlssSrc $n), "own $n") }
    [IO.File]::WriteAllText((Join-Path $nvExe "sl.common.dll"), "own sl.common.dll"); [IO.File]::WriteAllText((Join-Path $nvExe "nvngx_dlss.dll"), "someone elses")
    [IO.File]::WriteAllText((Join-Path $dlssSrc "nvngx_dlssd.dll"), "own nvngx_dlssd.dll")
    Remove-Item -LiteralPath (Join-Path $nvExe "nvngx_dlss.dll") -Force
    $r2 = Install-OptiScalerNvidiaFiles $nvExe
    Assert-True ($r2.Ok -and $script:nvFetches -eq 1) "files Rebar already has in dlss\ are copied, not downloaded: $($r2.Message)"
    Assert-Equal "own sl.interposer.dll" ([IO.File]::ReadAllText((Join-Path $nvExe "OptiScaler\streamline\sl.interposer.dll"))) "the copy is the file from dlss\"
    Assert-False ([IO.File]::Exists((Join-Path $nvExe "OptiScaler\streamline\nvngx_dlss.dll")) -or [IO.File]::Exists((Join-Path $nvExe "OptiScaler\streamline\sl.dlss.dll"))) "the ones OptiScaler does not load stay out"
    Assert-False ([IO.File]::Exists((Join-Path $nvExe "sl.common.dll"))) "a loose copy an earlier launcher put beside the exe (same bytes as Rebar's own) is taken away"
    Assert-Equal "own nvngx_dlss.dll" ([IO.File]::ReadAllText((Join-Path $nvExe "nvngx_dlss.dll"))) "nvngx_dlss.dll comes beside the exe from Rebar's dlss\"
    Assert-Equal "own nvngx_dlssd.dll" ([IO.File]::ReadAllText((Join-Path $nvExe "nvngx_dlssd.dll"))) "and nvngx_dlssd.dll (ray reconstruction) with it when Rebar has it"
    $iniPath = Join-Path $nvExe "OptiScaler.ini"; [void](Set-OptiScalerForRebar $iniPath 4)
    Assert-True ((Get-Content -LiteralPath $iniPath -Raw) -match ("(?m)^NvngxDlssPath\s*=\s*" + [regex]::Escape((Join-Path $nvExe "nvngx_dlss.dll")))) "OptiScaler.ini names that nvngx_dlss.dll outright"
    Assert-True ((Install-OptiScalerMfgPlugin $dlExe).Ok -and [IO.File]::Exists((Get-OptiScalerMfgPluginPath $dlExe))) "the plugin can be set up on its own"
    Assert-True ((Install-OptiScalerMfgPlugin $dlExe).Message -match 'already') "and an installed plugin is left alone"
    Assert-True ((Get-OptiScalerNeedsText ([pscustomobject]@{ OptiScaler = "x"; Ini = [pscustomobject]@{ Output = "xefg"; Interpolation = "5" } }) $dlExe) -eq "") "with the plugin there is nothing to say"
    Remove-Item -LiteralPath (Get-OptiScalerMfgPluginPath $dlExe) -Force
    Assert-True ((Get-OptiScalerNeedsText ([pscustomobject]@{ OptiScaler = "x"; Ini = [pscustomobject]@{ Output = "xefg"; Interpolation = "5" } }) $dlExe) -match "MFG Unlocker") "without it the panel says OptiScaler is missing its MFG Unlocker plugin"
    Assert-True ([IO.File]::Exists((Join-Path $dlExe "OptiScaler.ini")) -and [IO.File]::Exists((Join-Path $dlExe "Licenses\a.txt"))) "its ini and folders come along"
    Assert-False ([IO.File]::Exists((Join-Path $dlExe "setup_windows.bat")) -or [IO.File]::Exists((Join-Path $dlExe "!! README !!.txt"))) "its setup script and readme do not"
    $rmExe = Join-Path $dlWork "exe-rm"; [void][IO.Directory]::CreateDirectory($rmExe); [void](Install-OptiScalerMfgPlugin $rmExe)
    Assert-True (@(Remove-OptiScaler $rmExe) -contains "OptiScaler\plugins\MFGUnlocker.asi") "Remove takes the plugin out with OptiScaler"
    $script:optiZipSha = "b" * 64
    $dlExe2 = Join-Path $dlWork "exe2"; [void][IO.Directory]::CreateDirectory($dlExe2)
    $r = Install-OptiScalerRelease $dlExe2
    Assert-True (-not $r.Ok -and $r.Message -match 'SHA-256') "a download that differs from GitHub's digest is refused"
    Assert-False ([IO.File]::Exists((Join-Path $dlExe2 "dxgi.dll"))) "and nothing is installed"
    Assert-False (@(Get-ChildItem -LiteralPath ([IO.Path]::GetTempPath()) -Directory -Filter "rebar-optiscaler-dl-*" -ErrorAction SilentlyContinue).Count -gt 0) "the download folder is cleaned up"
    Assert-True (-not (Install-OptiScalerRelease "").Ok) "no rebar.exe folder is refused"

} finally {
    Remove-Item function:Invoke-RestMethod, function:Invoke-WebRequest, function:Invoke-OptiScalerNvidiaFetch -ErrorAction SilentlyContinue
    $env:REBAR_LAUNCHER_HOME = $script:origHome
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

# OptiScaler.ini at each multiplier: 1x is off, 2x to 6x are DLSS-G counts of 1 to 5.
$mxDir = Join-Path ([IO.Path]::GetTempPath()) ("rebar-mx-" + [Guid]::NewGuid().ToString("N")); [void][IO.Directory]::CreateDirectory($mxDir)
try {
    $ini = Join-Path $mxDir "OptiScaler.ini"
    [IO.File]::WriteAllText($ini, "[Upscalers]`r`nDx12Upscaler=auto`r`n[FrameGen]`r`nEnabled=auto`r`nFGInput=auto`r`nFGOutput=auto`r`n[XeFG]`r`nInterpolationCount=auto`r`n")
    $t = Set-OptiScalerForRebar $ini 6
    Assert-True ($t -match '(?m)^FGInput = DLSSG' -and $t -match '(?m)^FGOutput = DLSSG' -and $t -match '(?m)^Dx12Upscaler = dlss' -and $t -match '(?m)^InterpolationCount = 5') "6x: DLSS-G in and out on DLSS, count 5"
    Assert-Equal 6 (Get-FrameGenMultiplierFromIni (Read-OptiScalerIniText $t) 6) "6x is read back as 6x"
    $t = Set-OptiScalerForRebar $ini 3
    Assert-True ($t -match '(?m)^InterpolationCount = 2') "3x: count 2"
    $t = Set-OptiScalerForRebar $ini 1
    Assert-True ($t -match '(?m)^Enabled = false') "1x turns it off"
    Assert-Equal 1 (Get-FrameGenMultiplierFromIni (Read-OptiScalerIniText $t) 6) "and reads back as 1x"
    Assert-Equal 1 @(Get-FrameGenIniLines 1).Count "1x is one line: Enabled=false"
    Assert-Equal 4 (Get-FrameGenMultiplierFromIni (Read-OptiScalerIniText "[FrameGen]`nEnabled=true`n[XeFG]`nInterpolationCount=5") 4) "a count past the limit given is held to it"
} finally { Remove-Item -LiteralPath $mxDir -Recurse -Force -ErrorAction SilentlyContinue }
