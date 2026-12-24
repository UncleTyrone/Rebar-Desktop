# tests/PcSetup.Tests.ps1: PC Setup checks, fixes (dry paths), save find/import, updater parse.

Assert-True ((Get-PcSetupTitleId) -ceq "7952987A") "title id is the Xbox package id"
$recLow = Get-RecommendedPcPreset 5.0
Assert-True ($null -ne $recLow -and $recLow.Console -ceq "series-s" -and $recLow.Texture -ceq "2 levels down") "under 7 GB recommends Series S and -2 textures"
$recMid = Get-RecommendedPcPreset 8.0
Assert-True ($null -ne $recMid -and $recMid.Console -ceq "series-s" -and $recMid.Texture -ceq "default") "8-10 GB recommends Series S"
Assert-True ($null -eq (Get-RecommendedPcPreset 16.0)) "16 GB needs no preset nudge"
Assert-True ($null -eq (Get-RecommendedPcPreset 0)) "unknown VRAM recommends nothing"

$managed = Get-PcSetupPagefileState @("C:\pagefile.sys 0 0")
Assert-equal "managed" $managed.Kind "0 0 is system managed"
$custom = Get-PcSetupPagefileState @("C:\pagefile.sys 1024 2048")
Assert-equal "custom" $custom.Kind "fixed sizes are custom"
Assert-equal 2048 $custom.MaxMb "custom max is the largest maximum"
$none = Get-PcSetupPagefileState @()
Assert-equal "none" $none.Kind "empty paging files means none"

$adapterOk = Get-PcSetupAdaptersCheck @(
    [pscustomobject]@{ Name = "NVIDIA GeForce RTX 5080"; Driver = "621.47" },
    [pscustomobject]@{ Name = "AMD Radeon(TM) Graphics"; Driver = "32.0.21045.35002" }
)
Assert-equal "ok" $adapterOk.Status "display adapters with driver versions are ok"
Assert-True ($adapterOk.Detail -match '621\.47') "the adapter card keeps the NVIDIA driver version"
Assert-True ($adapterOk.Detail -match '32\.0\.21045\.35002') "the adapter card keeps the AMD driver version"
$adapterMissing = Get-PcSetupAdaptersCheck @(
    [pscustomobject]@{ Name = "NVIDIA GeForce RTX 5080"; Driver = "621.47" },
    [pscustomobject]@{ Name = "AMD Radeon(TM) Graphics"; Driver = "" }
)
Assert-equal "warn" $adapterMissing.Status "a display adapter with no driver version warns"
Assert-True ($null -eq (Get-PcSetupAdaptersCheck @([pscustomobject]@{ Name = "NVIDIA GeForce RTX 5080"; Driver = "621.47" }))) "one display adapter needs no adapter card"

$okPage = Get-PcSetupPagefileCheck 32.0 @("?:\pagefile.sys")
Assert-equal "ok" $okPage.Status "managed pagefile is ok"
$badPage = Get-PcSetupPagefileCheck 32.0 @("C:\pagefile.sys 16 1024")
Assert-equal "bad" $badPage.Status "tiny custom pagefile is bad"
Assert-True ([string]$badPage.Fix -ne "") "tiny pagefile offers a Fix"

$reg = "`r`nHKEY_LOCAL_MACHINE\SYSTEM\...\GraphicsDrivers`r`n    HwSchMode    REG_DWORD    0x2`r`n`r`n"
Assert-equal "0x2" (ConvertFrom-RegQueryValue $reg "HwSchMode") "reg query lines are parsed"
Assert-equal ([uint32]2) (ConvertFrom-RegDword "0x2") "dword hex is read"

# GPU preference value name is the full exe path; spaces must round-trip (Start-Process reg.exe does not).
$gpuPrefDir = New-TempDir "gpupref space"
$gpuPrefExe = [IO.Path]::Combine($gpuPrefDir, "rebar.exe")
[IO.File]::WriteAllText($gpuPrefExe, "x")
$gpuPrefSub = "Software\Microsoft\DirectX\UserGpuPreferences"
try {
    Set-HkcuStringValue $gpuPrefSub $gpuPrefExe "GpuPreference=2;"
    Assert-equal "GpuPreference=2;" (Get-HkcuStringValue $gpuPrefSub $gpuPrefExe) "HKCU string values keep a path with spaces"
    $gpuPrefCheck = Get-PcSetupGpuPrefCheck 2 $gpuPrefExe
    Assert-equal "ok" $gpuPrefCheck.Status "High performance GPU preference is detected for a spaced path"
    $heapSet = Get-PcSetupNvProfileCheck $true $gpuPrefExe 2048
    Assert-equal "ok" $heapSet.Status "a raised shader heap is ok"
    $heapMiss = Get-PcSetupNvProfileCheck $true $gpuPrefExe -1
    Assert-equal "info" $heapMiss.Status "a shader heap that could not be read stays unchecked"
    $gpuPrefMsg = Invoke-PcSetupFix -Id "gpupref" -Exe $gpuPrefExe
    Assert-True ($gpuPrefMsg -match 'High performance') "gpupref fix reports success with a spaced path"
} finally {
    try {
        $k = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($gpuPrefSub, $true)
        if ($null -ne $k) { try { $k.DeleteValue($gpuPrefExe, $false) } finally { $k.Dispose() } }
    } catch { }
}

$dir = New-TempDir "pcsetup"
$game = [IO.Path]::Combine($dir, "game")
[void](New-Item -ItemType Directory -Force -Path $game)
$gf = Get-PcSetupGameFilesCheck $game
Assert-equal "bad" $gf.Status "missing game files are bad"
[IO.File]::WriteAllText([IO.Path]::Combine($game, "appdata0.rpf"), "x")
$ttp = [IO.Path]::Combine($game, "data\ttdb\graphics")
[void](New-Item -ItemType Directory -Force -Path $ttp)
[IO.File]::WriteAllText([IO.Path]::Combine($ttp, "ttdb_graphics.ttpf"), "x")
$gf2 = Get-PcSetupGameFilesCheck $game
Assert-equal "ok" $gf2.Status "present game files are ok"

$remap = Get-PcSetupRemappersCheck @("notepad.exe")
Assert-equal "ok" $remap.Status "no remappers is ok"
$remap2 = Get-PcSetupRemappersCheck @("ds4windows.exe", "chrome.exe")
Assert-equal "warn" $remap2.Status "a remapper warns"
Assert-True ($remap2.Detail -match 'DS4Windows') "remapper name is named"

$srcData = [IO.Path]::Combine($dir, "other", "data")
$slot = [IO.Path]::Combine($srcData, (Get-PcSetupTitleId), "saves", "p1", "t", "SARC0001")
[void](New-Item -ItemType Directory -Force -Path $slot)
[IO.File]::WriteAllText([IO.Path]::Combine($slot, "0"), "save")
$srcStorage = [IO.Path]::Combine($srcData, (Get-PcSetupTitleId), "storage", "bin")
[void](New-Item -ItemType Directory -Force -Path $srcStorage)
[IO.File]::WriteAllText([IO.Path]::Combine($srcStorage, "a"), "storage")
$destData = [IO.Path]::Combine($dir, "mine", "data")
[void](New-Item -ItemType Directory -Force -Path $destData)
$found = @(Find-PcSetupSaveSources $destData $srcData)
Assert-True ($found.Count -ge 1) "find_saves sees the other install"
Assert-True ($found[0].Slots -ge 1) "story slots are counted"
$savesBrowse = [IO.Path]::Combine($srcData, (Get-PcSetupTitleId), "saves")
Assert-equal $srcData (Resolve-SaveDataDir $savesBrowse) "browsing the saves folder resolves to the data folder"
Assert-equal $srcData (Resolve-SaveDataDir ([IO.Path]::Combine($srcData, (Get-PcSetupTitleId)))) "browsing the title folder resolves to the data folder"
$foundSaves = @(Find-PcSetupSaveSources $destData $savesBrowse)
Assert-True ($foundSaves.Count -ge 1) "find_saves works when Browse picks the saves folder"
$foreignApp = [IO.Path]::Combine($dir, "foreign-app", "data")
$foreignSlot = [IO.Path]::Combine($foreignApp, (Get-PcSetupTitleId), "saves", "p1", "SARC0002")
[void](New-Item -ItemType Directory -Force -Path $foreignSlot)
[IO.File]::WriteAllText([IO.Path]::Combine($foreignSlot, "0"), "x")
# LocalAppData scan is live; Extra still finds a non-larp/rebar tree by browse.
$foundForeign = @(Find-PcSetupSaveSources $destData $foreignApp)
Assert-True (@($foundForeign | Where-Object { $_.DataDir -eq ([IO.Path]::GetFullPath($foreignApp).TrimEnd('\')) }).Count -ge 1) "browse finds a non-larp AppData-style data folder"
$ownSlot = [IO.Path]::Combine($destData, (Get-PcSetupTitleId), "saves", "old")
[void](New-Item -ItemType Directory -Force -Path $ownSlot)
[IO.File]::WriteAllText([IO.Path]::Combine($ownSlot, "x"), "old")
$msg = Import-PcSetupSaves $srcData $destData
Assert-True ($msg -match 'Imported') "import reports a count"
Assert-True ([IO.Directory]::Exists([IO.Path]::Combine($destData, (Get-PcSetupTitleId), "saves", "p1"))) "imported tree is there"
Assert-True ([IO.Directory]::Exists([IO.Path]::Combine($destData, (Get-PcSetupTitleId), "storage", "bin"))) "storage is imported with saves"
$backups = @([IO.Directory]::GetDirectories([IO.Path]::Combine($destData, (Get-PcSetupTitleId))) | Where-Object { [IO.Path]::GetFileName($_) -like "saves-backup-*" })
Assert-equal 1 $backups.Count "previous saves were backed up"
$msgFromSaves = Import-PcSetupSaves $savesBrowse $destData
Assert-True ($msgFromSaves -match 'Imported') "import accepts a saves-folder path"

$a = ConvertTo-RebarSemVer "1.2.5"
$b = ConvertTo-RebarSemVer "v1.3.0"
Assert-True ((Compare-RebarSemVer $a $b) -lt 0) "1.2.5 is older than 1.3.0"
$c = ConvertTo-RebarSemVer "1.3.1-rc.3"
$d = ConvertTo-RebarSemVer "1.3.1"
Assert-True ((Compare-RebarSemVer $c $d) -lt 0) "pre-release sorts before the final"
$test1 = ConvertTo-RebarSemVer "1.3.1-rc.3-test1"
$rc3 = ConvertTo-RebarSemVer "1.3.1-rc.3"
Assert-True ((Compare-RebarSemVer $test1 $rc3) -lt 0) "rc.3-test1 sorts before rc.3 so the release is an update"
Assert-True ((Compare-RebarSemVer $rc3 $test1) -gt 0) "rc.3 is newer than rc.3-test1"
Assert-equal 0 (Compare-RebarSemVer $rc3 $rc3) "identical tags compare equal"
$test2 = ConvertTo-RebarSemVer "1.3.1-rc.3-test2"
Assert-True ((Compare-RebarSemVer $test1 $test2) -lt 0) "test1 sorts before test2 on the same line"
Assert-equal "1.3.1-rc.3" (ConvertFrom-RebarReleaseTag "Rebar-v1.3.1-rc.3") "Rebar-v prefix strips to the semver"
Assert-equal "1.3.1-rc.3" (ConvertFrom-RebarReleaseTag "rebar-v1.3.1-rc.3") "prefix strip is case-insensitive"
Assert-equal "1.3.1-rc.3" (ConvertFrom-RebarReleaseTag "v1.3.1-rc.3") "plain v tags still parse for compare"
Assert-True (Test-RebarReleaseTag "Rebar-v1.3.1-rc.3") "Rebar-v1.3.1-rc.3 is a product release tag"
Assert-True (Test-RebarReleaseTag "Rebar-1.3.1-rc.3") "Rebar- without the inner v is still accepted"
Assert-False (Test-RebarReleaseTag "v1.3.1-rc.3") "plain larp sync tags are not Rebar product releases"
Assert-equal 0 (Compare-RebarSemVer (ConvertTo-RebarSemVer "1.3.1-rc.3") (ConvertTo-RebarSemVer "Rebar-v1.3.1-rc.3")) "workspace version matches Rebar-v tag"
Assert-True ((Compare-RebarSemVer (ConvertTo-RebarSemVer "1.3.1-rc.3-test1") (ConvertTo-RebarSemVer "Rebar-v1.3.1-rc.3")) -lt 0) "test1 sees Rebar-v1.3.1-rc.3 as newer"
$pick = Select-RebarProductRelease @(
    [pscustomobject]@{ tag_name = "v1.3.1-rc.3"; name = "larp sync" },
    [pscustomobject]@{ tag_name = "Rebar-v1.3.1-rc.2"; name = "older rebar" },
    [pscustomobject]@{ tag_name = "Rebar-v1.3.1-rc.3"; name = "current rebar" },
    [pscustomobject]@{ tag_name = "Rebar-v1.3.1-rc.3-test1"; name = "test" }
)
Assert-equal "Rebar-v1.3.1-rc.3" ([string]$pick.tag_name) "product pick ignores plain v* and prefers rc.3 over test1"
$exeAsset = Get-RebarReleaseAsset @([pscustomobject]@{ name = "notes.txt" }, [pscustomobject]@{ name = "rebar.exe" }, [pscustomobject]@{ name = "FULL.zip" }) ""
Assert-equal "rebar.exe" ([string]$exeAsset.name) "a release with no packaged zip still offers rebar.exe"
$zipAsset = Get-RebarReleaseAsset @([pscustomobject]@{ name = "rebar.exe" }, [pscustomobject]@{ name = "rebar-0.8.1-release.zip" }, [pscustomobject]@{ name = "FULL.zip" }) ""
Assert-equal "rebar-0.8.1-release.zip" ([string]$zipAsset.name) "packaged releases prefer the rebar zip"
$prevInstallRoot = $env:REBAR_INSTALL_ROOT
Remove-Item Env:REBAR_INSTALL_ROOT -ErrorAction SilentlyContinue
Assert-equal "C:\Rebar\builds" (Get-RebarInstallRoot) "default install root is the lowercase C:\Rebar\builds folder"
if ($null -eq $prevInstallRoot -or $prevInstallRoot -eq "") { Remove-Item Env:REBAR_INSTALL_ROOT -ErrorAction SilentlyContinue } else { $env:REBAR_INSTALL_ROOT = $prevInstallRoot }

$zipRoot = New-TempDir "rebar-zip"
$stage = [IO.Path]::Combine($zipRoot, "stage")
$pkg = [IO.Path]::Combine($stage, "rebar-0.8.1-release")
[void][IO.Directory]::CreateDirectory($pkg)
[IO.File]::WriteAllText([IO.Path]::Combine($pkg, "INSTALL.bat"), "@echo off`r`n")
[IO.File]::WriteAllText([IO.Path]::Combine($pkg, "rebar.exe"), "exe")
[IO.File]::WriteAllText([IO.Path]::Combine($pkg, "README.txt"), "Rebar 0.8.1`r`n")
$zipPath = [IO.Path]::Combine($zipRoot, "rebar-0.8.1-release.zip")
Add-Type -AssemblyName System.IO.Compression.FileSystem
[System.IO.Compression.ZipFile]::CreateFromDirectory($stage, $zipPath)
$layout = Get-RebarReleaseZipLayout $zipPath
Assert-equal "rebar-0.8.1-release" ([string]$layout.PackageName) "zip layout names the release folder"
$prevRoot = $env:REBAR_INSTALL_ROOT
$prevSkip = $env:REBAR_INSTALL_NOSHORTCUT
$env:REBAR_INSTALL_ROOT = [IO.Path]::Combine($zipRoot, "install")
$env:REBAR_INSTALL_NOSHORTCUT = "1"
try {
    $installed = Install-RebarReleaseZip $zipPath
    Assert-True ([IO.File]::Exists([string]$installed.ExePath)) "install copies rebar.exe into the install root"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine([IO.Path]::GetDirectoryName([string]$installed.ExePath), "README.txt"))) "install copies the plain README"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine([IO.Path]::GetDirectoryName([string]$installed.ExePath), "INSTALL.bat"))) "install copies INSTALL.bat into the release folder"
    Assert-equal "" ([string]$installed.Shortcut) "tests skip the desktop shortcut"

    # The caller asks first: no shortcut unless told to, and an existing one is replaced so it follows the new build.
    $prevDesk = $env:REBAR_DESKTOP_DIR
    Remove-Item Env:REBAR_INSTALL_NOSHORTCUT -ErrorAction SilentlyContinue
    $env:REBAR_DESKTOP_DIR = [IO.Path]::Combine($zipRoot, "desktop")
    [void][IO.Directory]::CreateDirectory($env:REBAR_DESKTOP_DIR)
    try {
        $lnkWant = [IO.Path]::Combine($env:REBAR_DESKTOP_DIR, "Rebar.lnk")
        Assert-equal $lnkWant (Get-RebarDesktopShortcutPath) "the desktop shortcut path follows REBAR_DESKTOP_DIR"
        $none = Install-RebarReleaseZip $zipPath "" $false
        Assert-equal "" ([string]$none.Shortcut) "declining the shortcut writes none"
        Assert-True (-not [IO.File]::Exists($lnkWant)) "declining leaves the desktop alone"
        $first = Install-RebarReleaseZip $zipPath "" $true
        Assert-True ([IO.File]::Exists($lnkWant)) "accepting writes the desktop shortcut"
        $env:REBAR_INSTALL_ROOT = [IO.Path]::Combine($zipRoot, "install2")
        $second = Install-RebarReleaseZip $zipPath "" $true
        $target = (New-Object -ComObject WScript.Shell).CreateShortcut($lnkWant).TargetPath
        Assert-equal ([string]$second.ExePath) $target "an existing shortcut is replaced to point at the new install"
    } finally {
        if ($null -eq $prevDesk -or $prevDesk -eq "") { Remove-Item Env:REBAR_DESKTOP_DIR -ErrorAction SilentlyContinue } else { $env:REBAR_DESKTOP_DIR = $prevDesk }
    }
} finally {
    if ($null -eq $prevRoot -or $prevRoot -eq "") { Remove-Item Env:REBAR_INSTALL_ROOT -ErrorAction SilentlyContinue } else { $env:REBAR_INSTALL_ROOT = $prevRoot }
    if ($null -eq $prevSkip -or $prevSkip -eq "") { Remove-Item Env:REBAR_INSTALL_NOSHORTCUT -ErrorAction SilentlyContinue } else { $env:REBAR_INSTALL_NOSHORTCUT = $prevSkip }
}

$badStage = [IO.Path]::Combine($zipRoot, "bad")
[void][IO.Directory]::CreateDirectory($badStage)
[IO.File]::WriteAllText([IO.Path]::Combine($badStage, "INSTALL.bat"), "@echo off`r`n")
$badZip = [IO.Path]::Combine($zipRoot, "bad.zip")
[System.IO.Compression.ZipFile]::CreateFromDirectory($badStage, $badZip)
$badThrew = $false
try { [void](Get-RebarReleaseZipLayout $badZip) } catch { $badThrew = $true }
Assert-True $badThrew "a zip without the release folder is refused"
Assert-True ((Get-RebarUpdateRepo) -ceq "UncleTyrone/Rebar-Desktop") "updates only query UncleTyrone/Rebar-Desktop"
Assert-True ((Get-RebarUpdateUserAgent) -match '^Rebar-Launcher/') "user-agent starts with Rebar-Launcher"
Assert-True ((Get-RebarUpdateUserAgent) -match 'Rebar-Desktop') "user-agent names the Rebar-Desktop repository"
Assert-equal "GitHub blocked the update repository." (Get-RebarUpdateHttpError 451 "" "fallback") "a blocked repository is reported plainly"
Assert-equal "The update repository was not found." (Get-RebarUpdateHttpError 404 "" "fallback") "a missing repository is reported plainly"
Assert-equal "GitHub refused the update request headers." (Get-RebarUpdateHttpError 431 "" "fallback") "an oversized header response is reported plainly"
$quoted = ConvertTo-RebarCurlArguments @("-A", "Rebar Launcher", "https://example.test/a.zip")
Assert-True ($quoted -match '"Rebar Launcher"') "curl arguments with spaces are quoted"
Assert-equal "Rebar-" (Get-RebarReleaseTagPrefix) "product tags use the Rebar- prefix"
$links = @(Get-RebarCommunityLinks)
Assert-True (@($links | Where-Object { $_.Id -eq "fluxer" -and $_.Url -match 'fluxer\.gg/ujtj7ikc' }).Count -eq 1) "Fluxer link is the README URL"
Assert-True (@($links | Where-Object { $_.Id -eq "releases" -and $_.Url -match '/releases$' -and $_.Url -notmatch 'latest' }).Count -eq 1) "releases link lists Rebar-v tags, not /latest alone"
Assert-True (@($links | Where-Object { $_.Url -match '(?i)ko-fi|kofi' }).Count -eq 0) "no Ko-fi link"

$keys = @(Get-PortedSwitchKeys)
Assert-True ($keys -contains "REBAR_ULTRAWIDE") "ultrawide is a ported switch"
Assert-True ($keys -contains "REBAR_RR") "ray reconstruction is a ported switch"
Assert-True ($keys -contains "REBAR_SHARPENER") "sharpener is a ported switch"
Assert-True ($keys -contains "REBAR_AUDIO_ASYNC") "audio async is a ported switch"
$specs = Get-SwitchChoiceSpec
Assert-True ($specs.Contains("REBAR_ULTRAWIDE")) "ultrawide has choices"
Assert-True ($specs.Contains("REBAR_DLSS_INT8")) "DLSS INT8 has choices"
$rows = @(Get-GameSettingRows)
Assert-True (@($rows | Where-Object { $_.key -ceq "REBAR_ULTRAWIDE" }).Count -eq 1) "Game Settings shows ultrawide"
Assert-True (@($rows | Where-Object { $_.key -ceq "REBAR_DEPTH_OF_FIELD" }).Count -eq 1) "Game Settings shows depth of field"
Assert-True (@(Get-GamePageOrder).Count -le 12) "categories still fit one row ($(@(Get-GamePageOrder).Count))"

Assert-equal "Updating 3 mods..." (Get-ModsUpdateSummary @() $false 3) "an update in progress says how many mods are installing"
Assert-equal "Updating 1 mod..." (Get-ModsUpdateSummary @() $false 1) "a single mod update says it is installing"
Assert-equal "Updating VISE Plugin Loader. 3 mods left." (Get-ModsUpdateSummary @() $false 3 "VISE Plugin Loader") "a batch names the mod being updated"
Assert-equal "Updating Custom Radio..." (Get-ModsUpdateSummary @() $false 1 "Custom Radio") "the last mod in a batch is named"
Assert-equal "Checking installed mods for updates..." (Get-ModsUpdateSummary @() $true) "a check in progress still says it is checking"
Assert-equal "All mods updated." (Get-UiModsUpdateFinishText @(
    [pscustomobject]@{ Name = "VISE"; Tag = "v0.9.9" },
    [pscustomobject]@{ Name = "Custom Radio"; Tag = "v2.0.2" }
) @()) "a finished batch says every mod updated"
Assert-equal "Updated VISE v0.9.9." (Get-UiModsUpdateFinishText @([pscustomobject]@{ Name = "VISE"; Tag = "v0.9.9" }) @()) "one updated mod names that mod"
$updApp = @{
    ModsUpdateMap = @{ vise = [pscustomobject]@{ Id = "vise"; Name = "VISE"; Version = "v0.9.7"; Latest = "v0.9.9"; HasUpdate = $true; Error = "" } }
    ModsUpdateTargets = @([pscustomobject]@{ Id = "vise"; Name = "VISE"; Version = "v0.9.7" })
    ModsPageSnapshot = [pscustomobject]@{ Entries = @([pscustomobject]@{ Kind = "managed"; Id = "vise"; Version = "v0.9.7" }) }
    ModsPageDataEpoch = 0
}
Set-UiInstalledModUpdated $updApp ([pscustomobject]@{ Ok = $true; Id = "vise"; Name = "VISE"; Tag = "v0.9.9" })
Assert-False ([bool]$updApp.ModsUpdateMap.vise.HasUpdate) "a finished mod drops UPDATE AVAILABLE"
Assert-equal "v0.9.9" ([string]$updApp.ModsUpdateMap.vise.Version) "and the update row shows the new version"
Assert-equal "v0.9.9" ([string]$updApp.ModsPageSnapshot.Entries[0].Version) "and the installed card shows the new version"
Assert-equal "v0.9.9" ([string]$updApp.ModsUpdateTargets[0].Version) "and the next check starts from the new version"

$fps = Get-FpsFromLogText "noise 42.5 fps, 23.5 ms/frame more"
Assert-equal "42.5 fps, 23.5 ms/frame" $fps "fps regex reads the last frame line"
$fps2 = Get-FpsFromLogText "only 60 fps here"
Assert-True ($fps2 -match '^60 fps') "loose fps without ms/frame still parses"
