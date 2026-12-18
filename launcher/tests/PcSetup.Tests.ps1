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
Assert-equal "rebar.exe" ([string]$exeAsset.name) "one-file releases prefer rebar.exe over a zip"
Assert-True ((Get-RebarUpdateRepo) -ceq "UncleTyrone/rebar-main") "updates only query UncleTyrone/rebar-main"
Assert-True ((Get-RebarUpdateUserAgent) -match '^Rebar-Launcher/') "user-agent starts with Rebar-Launcher"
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

$fps = Get-FpsFromLogText "noise 42.5 fps, 23.5 ms/frame more"
Assert-equal "42.5 fps, 23.5 ms/frame" $fps "fps regex reads the last frame line"
$fps2 = Get-FpsFromLogText "only 60 fps here"
Assert-True ($fps2 -match '^60 fps') "loose fps without ms/frame still parses"
