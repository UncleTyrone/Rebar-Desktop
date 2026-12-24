# tests/ModManager.Tests.ps1: PE64 guard, zip-slip/proxy blocklist, curated catalog, PortWatch parser,
# manifest install/uninstall, TrueKeys bindings.ini toggle, and inline .ini editor.

$script:PrevModLauncherHome = $env:REBAR_LAUNCHER_HOME
$env:REBAR_LAUNCHER_HOME = New-TempDir "modmgr-home"
try {

# Security guards
Assert-True (Test-SafeZipEntryName "mods/example.dll" $false) "normal dll allowed"
Assert-False (Test-SafeZipEntryName "../escape.dll" $false) "zip-slip .. blocked"
Assert-False (Test-SafeZipEntryName "C:\evil.dll" $false) "drive-rooted path blocked"
Assert-False (Test-SafeZipEntryName "d3d12.dll" $false) "system proxy d3d12.dll blocked"
Assert-False (Test-SafeZipEntryName "version.dll" $false) "system proxy version.dll blocked"
Assert-False (Test-SafeZipEntryName "xinput1_4.dll" $false) "xinput1_4.dll blocked unless VISE allowlist"
Assert-True (Test-SafeZipEntryName "xinput1_4.dll" $true) "xinput1_4.dll allowed for VISE prerequisite"
$viseRelease = [pscustomobject]@{
    assets = @(
        [pscustomobject]@{ name = "VISE-Developer-SDK-0.9.0-windows-x64.zip" },
        [pscustomobject]@{ name = "VISE-Kelvaroq-0.9.0-windows-x64.zip" },
        [pscustomobject]@{ name = "VISE-Runner-Bundle-0.9.0-windows-x64.zip" }
    )
}
$visePick = Get-ViseWindowsRunnerAsset $viseRelease
Assert-Equal "VISE-Runner-Bundle-0.9.0-windows-x64.zip" ([string]$visePick.name) "VISE install picks the Windows runner bundle, not the SDK listed before it"
Assert-True (Test-ViseRuntimeRelativePath "plugins\vise-luau.asi") "the Luau plugin is part of the VISE runtime"
Assert-False (Test-ViseRuntimeRelativePath "plugins\.disabled\vise-console.asi") "disabled VISE plugins stay out of the install"

# PE64 header check (synthetic minimal PE64 vs non-PE file)
$tmp = New-TempDir "modmgr"
$fixtureDir = [IO.Path]::Combine($tmp, "fixtures")
[void][IO.Directory]::CreateDirectory($fixtureDir)
$badDll = [IO.Path]::Combine($fixtureDir, "bad.dll")
[IO.File]::WriteAllText($badDll, "not a dll")
Assert-False (Test-Pe64Binary $badDll) "plain text file rejected by PE64 check"

$goodDll = [IO.Path]::Combine($fixtureDir, "good.dll")
$bytes = New-Object byte[] 128
$bytes[0] = 0x4D; $bytes[1] = 0x5A # MZ
$bytes[60] = 0x40                   # e_lfanew = 64
$bytes[64] = 0x50; $bytes[65] = 0x45; $bytes[66] = 0; $bytes[67] = 0 # PE\0\0
$bytes[68] = 0x64; $bytes[69] = 0x86 # AMD64 (0x8664)
[IO.File]::WriteAllBytes($goodDll, $bytes)
Assert-True (Test-Pe64Binary $goodDll) "valid MZ+PE+AMD64 binary passes PE64 check"

# SHA-256 verification + install + manifest + uninstall
$sha = Get-RebarFileSha256 $goodDll
Assert-True (Test-Sha256Hex $sha) "SHA-256 hex is 64 hex chars"
$modsOut = [IO.Path]::Combine($tmp, "mods")
$inst = Install-ModArchiveOrFile $goodDll $modsOut "test-mod" "Test Mod" "v1.0" "unit" $false $sha
Assert-Equal 1 $inst.Files.Count "1 file installed"
Assert-True ([IO.File]::Exists([IO.Path]::Combine($modsOut, "good.dll"))) "good.dll copied to mods dir"
$removed = Remove-InstalledModByManifest "test-mod"
Assert-Equal 1 $removed "manifest uninstall removes installed file"
Assert-False ([IO.File]::Exists([IO.Path]::Combine($modsOut, "good.dll"))) "good.dll deleted by uninstall"

# A download is saved under a temporary name; the mod must keep the name its author gave it
$dlTmp = [IO.Path]::Combine($fixtureDir, "rebar-moddl-0123456789abcdef.dll")
[IO.File]::Copy($goodDll, $dlTmp, $true)
$named = Install-ModArchiveOrFile $dlTmp $modsOut "named-mod" "Named Mod" "v1.0" "unit" $false "" $false "Achievements.dll"
Assert-True ([IO.File]::Exists([IO.Path]::Combine($modsOut, "Achievements.dll"))) "loose download installs under the release file name"
Assert-False ([IO.File]::Exists([IO.Path]::Combine($modsOut, "rebar-moddl-0123456789abcdef.dll"))) "and not under its temporary download name"
[void](Remove-InstalledModByManifest "named-mod")

# A release with a bare .asi and a config beside it installs both; the config is never the main file
function Invoke-RestMethod {
    param($Uri, $Headers, $TimeoutSec, $ErrorAction)
    [pscustomobject]@{ tag_name = "v0.1.0"; draft = $false; prerelease = $false; assets = @(
        [pscustomobject]@{ name = "ManualTransmission.ini"; size = 3183; browser_download_url = "https://example.invalid/ManualTransmission.ini"; digest = "" }
        [pscustomobject]@{ name = "ManualTransmission.asi"; size = 372224; browser_download_url = "https://example.invalid/ManualTransmission.asi"; digest = "" }
    ) }
}
function Invoke-WebRequest {
    param($Uri, $OutFile, $Headers, [switch]$UseBasicParsing, $TimeoutSec, $ErrorAction)
    [IO.File]::WriteAllText($OutFile, "Gear = 1`r`n")
}
try {
    $eqMod = [pscustomobject]@{ Id = "eq"; Name = "Eq"; Repo = "owner/eq"; Host = "github.com"; ApiType = "github"; AssetPattern = '(?i)\.(zip|dll|asi)$' }
    $eqAsset = Get-ModReleaseAsset $eqMod
    Assert-Equal "ManualTransmission.asi" ([string]$eqAsset.Name) "the .asi is the main file, not the .ini"
    Assert-Equal 1 @($eqAsset.Companions).Count "the .ini rides along as a companion"
    # A release with no config files (a zip, say) must not trip strict mode in the companion step.
    $plainAsset = [pscustomobject]@{ Name = "Mod.zip"; Tag = "v1"; Url = "https://example.invalid/Mod.zip"; Sha256 = ""; Size = 1 }
    Add-Member -InputObject $plainAsset -NotePropertyName Companions -NotePropertyValue @() -Force
    Assert-Equal 0 @(Install-ModCompanionFiles $plainAsset $tmp).Count "an asset with an empty companion list installs nothing extra"
    $bareAsset = [pscustomobject]@{ Name = "Mod.zip" }
    Assert-Equal 0 @(Install-ModCompanionFiles $bareAsset $tmp).Count "an asset with no companion list installs nothing extra"
    $eqDir = [IO.Path]::Combine($tmp, "eqmods")
    [void][IO.Directory]::CreateDirectory($eqDir)
    $got = @(Install-ModCompanionFiles $eqAsset $eqDir)
    Assert-True ([IO.File]::Exists([IO.Path]::Combine($eqDir, "ManualTransmission.ini"))) "the companion .ini is placed beside the mod"
    [IO.File]::WriteAllText([IO.Path]::Combine($eqDir, "ManualTransmission.ini"), "Gear = 5`r`n")
    [void](Install-ModCompanionFiles $eqAsset $eqDir)
    Assert-True (([IO.File]::ReadAllText([IO.Path]::Combine($eqDir, "ManualTransmission.ini"))).Contains("Gear = 5")) "an .ini the user already has is kept"
} finally {
    Remove-Item function:Invoke-RestMethod, function:Invoke-WebRequest -ErrorAction SilentlyContinue
}

# Asset resolution on every host. Invoke-RestMethod hands back a JSON array as ONE object, so the mock does the same.
function Invoke-RestMethod {
    param($Uri, $Headers, $TimeoutSec, $ErrorAction)
    if ($Uri -match '/releases/latest') { throw "404 Not Found" }
    if ($Uri -match 'api\.github\.com') {
        # a repo that only ever published pre-releases, one of which is a big Windows x86_64 package
        return ,@(
            [pscustomobject]@{ tag_name = "v2-beta"; draft = $false; prerelease = $true; assets = @(
                [pscustomobject]@{ name = "Tool-v2-linux-x86_64.zip"; size = 5000000; browser_download_url = "https://example.invalid/linux.zip"; digest = "" }
                [pscustomobject]@{ name = "Tool-v2-windows-x86_64.zip"; size = 1500000000; browser_download_url = "https://example.invalid/win.zip"; digest = "" }
                [pscustomobject]@{ name = "Tool-v2-build-assets.zip"; size = 4000000; browser_download_url = "https://example.invalid/dev.zip"; digest = "" }
            ) }
        )
    }
    if ($Uri -match '/api/v1/repos/') {
        return ,@([pscustomobject]@{ tag_name = "v1.0.0"; draft = $false; assets = @([pscustomobject]@{ name = "mod-1.0.0.zip"; size = 4000; browser_download_url = "https://example.invalid/g.zip" }) })
    }
    if ($Uri -match '/api/v4/projects/') {
        return ,@([pscustomobject]@{ tag_name = "v1.0.1"; assets = [pscustomobject]@{ count = 2; sources = @(); links = @(
            [pscustomobject]@{ name = "Release v1.0.1"; direct_asset_url = "https://gitlab.example/-/raw/main/release/Cool%20Mod%20v1.0.1.zip" }
            [pscustomobject]@{ name = "Setup.exe"; direct_asset_url = "https://gitlab.example/Setup.exe" }
        ) } })
    }
    throw "unexpected $Uri"
}
try {
    $pre = Get-ModReleaseAsset ([pscustomobject]@{ Id = "t"; Repo = "o/tool"; Host = "github.com"; ApiType = "github"; AssetPattern = '(?i)\.(zip|dll|asi|luau)$' })
    Assert-Equal "Tool-v2-windows-x86_64.zip" ([string]$pre.Name) "a pre-release-only repo resolves, x86_64 Windows builds and large packages included, dev bundles skipped"
    $gt = Get-ModReleaseAsset ([pscustomobject]@{ Id = "t"; Repo = "o/mod"; Host = "codeberg.org"; ApiType = "gitea"; AssetPattern = '(?i)\.(zip|dll|asi|luau)$' })
    Assert-Equal "mod-1.0.0.zip" ([string]$gt.Name) "Codeberg/Gitea releases resolve"
    $gl = Get-ModReleaseAsset ([pscustomobject]@{ Id = "t"; Repo = "o/mod"; Host = "gitlab.com"; ApiType = "gitlab"; AssetPattern = '(?i)\.(zip|dll|asi|luau)$' })
    Assert-Equal "Cool Mod v1.0.1.zip" ([string]$gl.Name) "GitLab releases resolve and take the file name from the link"
    Assert-True (Test-ModAssetUsable "Mod-x64.zip" 100 "https://x") "x64 packages are usable"
    Assert-False (Test-ModAssetUsable "Mod-x86.zip" 100 "https://x") "32-bit packages are skipped"
    Assert-False (Test-ModAssetUsable "Mod.exe" 100 "https://x") "installers are not mod packages"
} finally {
    Remove-Item function:Invoke-RestMethod -ErrorAction SilentlyContinue
}
$pwCat = Build-UnifiedModsCatalog ([pscustomobject]@{ SnapshotOnly = $false; Mods = @(
    [pscustomobject]@{ Id = "cb"; Name = "Cb"; Repo = "o/cb"; Host = "codeberg.org"; Category = "misc"; Summary = ""; Version = ""; Likes = 0; VodkaVerified = $false; VodkaLabel = ""; CanInstall = $false; ProjectUrl = "https://x" }
    [pscustomobject]@{ Id = "gl"; Name = "Gl"; Repo = "o/gl"; Host = "gitlab.com"; Category = "misc"; Summary = ""; Version = ""; Likes = 0; VodkaVerified = $false; VodkaLabel = ""; CanInstall = $false; ProjectUrl = "https://x" }
    [pscustomobject]@{ Id = "ot"; Name = "Ot"; Repo = "o/ot"; Host = "example.org"; Category = "misc"; Summary = ""; Version = ""; Likes = 0; VodkaVerified = $false; VodkaLabel = ""; CanInstall = $false; ProjectUrl = "https://x" }
) }) @()
Assert-Equal "direct" ([string](@($pwCat.Mods | Where-Object { $_.Id -eq "cb" })[0].InstallKind)) "Codeberg mods install in one click"
Assert-Equal "direct" ([string](@($pwCat.Mods | Where-Object { $_.Id -eq "gl" })[0].InstallKind)) "GitLab mods install in one click"
Assert-Equal "browser-watch" ([string](@($pwCat.Mods | Where-Object { $_.Id -eq "ot" })[0].InstallKind)) "unknown hosts still use the browser"

# Curated mods, including the PortWatch Rich Presence bridge
$curated = @(Get-CuratedModsCatalog)
Assert-Equal 12 $curated.Count "all 12 curated mods present"
$communityCatalog = @(Get-CommunityModsCatalog)
Assert-Equal 2 $communityCatalog.Count "community catalog lists Robbery Partner and the Eq Transmission fork"
$robberyMod = @($communityCatalog | Where-Object { $_.Id -eq "robbery-partner" })[0]
Assert-Equal "UncleTyrone/robbery-partner" ([string]$robberyMod.Repo) "Robbery Partner installs from its GitHub release"
Assert-Equal "vise" ([string]$robberyMod.Prereq) "Robbery Partner asks for VISE"
Assert-Equal '(?i)^robbery_partner\.luau$' ([string]$robberyMod.AssetPattern) "Robbery Partner picks the Luau script"
$eqForkMod = @($communityCatalog | Where-Object { $_.Id -eq "eq-transmission-control-fork" })[0]
Assert-Equal "UncleTyrone/Eq-Transmission-control" ([string]$eqForkMod.Repo) "Eq Transmission fork installs from its GitHub release"
Assert-Equal "MonolithBI/Eq-Transmission-control" ([string]$eqForkMod.ForkOf) "Eq Transmission fork names the original repo"
Assert-True ([bool]$eqForkMod.Recommended) "Eq Transmission fork is recommended over the original"
Assert-Equal "vise" ([string]$eqForkMod.Prereq) "Eq Transmission fork asks for VISE"
Assert-Equal "plugins" ([string]$eqForkMod.TargetKind) "Eq Transmission fork installs into plugins"
$rpcMod = @($curated | Where-Object { $_.Id -eq "gta-vi-rich-presence" })[0]
Assert-Equal "vise" ([string]$rpcMod.Prereq) "GTA VI Rich Presence asks for VISE"
Assert-Equal "discord-rpc" ([string]$rpcMod.TargetKind) "and installs as the Rich Presence bridge"
$tk = @($curated | Where-Object { $_.Id -eq "truekeys" })[0]
Assert-True $tk.ModifiesGameDir "TrueKeys carries ModifiesGameDir warning flag"
$vw = @($curated | Where-Object { $_.Id -eq "variable-weather" })[0]
Assert-True $vw.LocksWeatherFix "VarIable Weather carries REBAR_WEATHER_FIX=0 lock flag"

# TrueKeys bindings.ini toggle
$bDir = [IO.Path]::Combine($tmp, "bdir")
[void][IO.Directory]::CreateDirectory($bDir)
$bIni = [IO.Path]::Combine($bDir, "bindings.ini")
[IO.File]::WriteAllText($bIni, "Enabled = 1`r`nAimSensitivity = 1.0`r`n")
Assert-True (Set-VodkaBindingsEnabledForTrueKeys $bDir $false) "bindings.ini toggled off"
Assert-True (([IO.File]::ReadAllText($bIni)) -match 'Enabled = 0') "Enabled = 0 written"
Assert-True (Set-VodkaBindingsEnabledForTrueKeys $bDir $true) "bindings.ini restored on uninstall"
Assert-True (([IO.File]::ReadAllText($bIni)) -match 'Enabled = 1') "Enabled = 1 restored"

# PortWatch mods catalog parser + vodka >=75% filter
$pwJson = @'
{
  "mods": [
    {
      "id": "demo-good",
      "name": "Demo Good",
      "repo": "author/demo-good",
      "forge": "github",
      "category": "menus",
      "status": "listed",
      "likes": 12,
      "summary": "Works great",
      "works": [ { "build": "vodka", "n": 4, "yes": 4 } ]
    },
    {
      "id": "demo-low",
      "name": "Demo Low",
      "repo": "author/demo-low",
      "forge": "github",
      "category": "fun",
      "status": "listed",
      "likes": 3,
      "summary": "Mostly broken",
      "works": [ { "build": "vodka", "n": 4, "yes": 2 } ]
    }
  ]
}
'@
$cat = ConvertFrom-PortwatchModsCatalog $pwJson $pwJson
Assert-Equal 2 $cat.Mods.Count "2 mods parsed"
$vOnly = @(Get-FilteredPortwatchMods $cat "" "all" $true)
Assert-Equal 1 $vOnly.Count "Vodka-verified >=75% filter keeps only Demo Good"
Assert-Equal "demo-good" $vOnly[0].Id "Demo Good selected"

# gta6-mods.fr WP REST parser + unified catalog deduplication + filters
$g6Json = @'
[
  {
    "id": 901,
    "slug": "demo-good",
    "link": "https://gta6-mods.fr/mods/demo-good/",
    "title": { "rendered": "Demo Good &amp; Enhanced" },
    "excerpt": { "rendered": "<p>Community mirror of Demo Good.</p>" },
    "content": { "rendered": "<a href=\"https://github.com/author/demo-good\">GitHub</a>" },
    "class_list": ["mod_category-menus"]
  },
  {
    "id": 902,
    "slug": "vice-neon",
    "link": "https://gta6-mods.fr/mods/vice-neon/",
    "title": { "rendered": "Vice Neon Shaders" },
    "excerpt": { "rendered": "<p>Bright neon reshade pack.</p>" },
    "content": { "rendered": "<p>Turnstile zip</p>" },
    "class_list": ["mod_category-graphics"]
  }
]
'@
$g6 = @(ConvertFrom-Gta6ModsJson $g6Json)
Assert-Equal 2 $g6.Count "2 gta6-mods.fr mods parsed"
Assert-Equal "author/demo-good" $g6[0].Repo "GitHub repo extracted from post content"
Assert-Equal "github" $g6[0].InstallMode "GitHub-backed gta6-mods post uses 1-click github install"
Assert-Equal "browser-watch" $g6[1].InstallMode "Turnstile-gated gta6-mods post uses browser-watch auto-install"

$unified = Build-UnifiedModsCatalog $cat $g6
$demoMatches = @($unified.Mods | Where-Object { $_.Repo -eq "author/demo-good" })
Assert-Equal 1 $demoMatches.Count "duplicate author/demo-good across PortWatch and gta6-mods.fr deduplicated"
$gfx = @(Get-FilteredUnifiedMods $unified "" "community" "Graphics" $false)
Assert-Equal 1 $gfx.Count "source=community + category=Graphics filters down to Vice Neon Shaders"
Assert-Equal "Vice Neon Shaders" $gfx[0].Name "Vice Neon Shaders matched"
$communityListed = @(Get-FilteredUnifiedMods $unified "" "community" "all" $false)
Assert-Equal 3 $communityListed.Count "Community filter keeps the gta6-mods entry and both catalog mods"
Assert-True (@($communityListed | Where-Object { $_.Id -eq "robbery-partner" }).Count -eq 1) "Robbery Partner is in the community catalog"
Assert-True (@($communityListed | Where-Object { $_.Id -eq "eq-transmission-control-fork" }).Count -eq 1) "Eq Transmission fork is in the community catalog"

$pwEq = Build-UnifiedModsCatalog ([pscustomobject]@{ SnapshotOnly = $false; Mods = @(
    [pscustomobject]@{ Id = "eq-transmission-control"; Name = "Eq Transmission Control"; Repo = "MonolithBI/Eq-Transmission-control"; Host = "github.com"; Category = "fun"; Summary = "Original gearbox."; Version = "v0.1.0"; Likes = 4; VodkaVerified = $true; VodkaLabel = "Verified"; CanInstall = $true; ProjectUrl = "https://github.com/MonolithBI/Eq-Transmission-control" }
) }) @()
$eqFork = @($pwEq.Mods | Where-Object { $_.Repo -eq "UncleTyrone/Eq-Transmission-control" })[0]
$eqOrig = @($pwEq.Mods | Where-Object { $_.Repo -eq "MonolithBI/Eq-Transmission-control" })[0]
Assert-True ($null -ne $eqFork) "the recommended Eq fork stays listed beside the PortWatch original"
Assert-True ($null -ne $eqOrig) "the original Eq Transmission Control stays listed"
Assert-Equal "community" ([string]$eqFork.Source) "the fork is a community catalog mod"
Assert-Equal "portwatch" ([string]$eqOrig.Source) "the original stays a PortWatch mod"
Assert-Equal "MonolithBI/Eq-Transmission-control" ([string]$eqFork.ForkOf) "the fork card names the original repo"
Assert-True ([bool]$eqFork.Recommended) "the fork is marked recommended"
Assert-False ([bool]$eqOrig.Recommended) "the original is not marked recommended"
Assert-True ([string]$eqOrig.Summary -like "*recommended fork*") "the original summary points at the recommended fork"
$eqOrder = @($pwEq.Mods | Where-Object { $_.Name -eq "Eq Transmission Control" })
Assert-Equal "UncleTyrone/Eq-Transmission-control" ([string]$eqOrder[0].Repo) "the recommended fork sorts above the original"
$forkSearch = @(Get-FilteredUnifiedMods $pwEq "MonolithBI" "community" "all" $false)
Assert-Equal 1 $forkSearch.Count "searching the original repo finds the fork"
Assert-Equal "eq-transmission-control-fork" ([string]$forkSearch[0].Id) "that search result is the fork"

$offlineCommunity = @(Get-FilteredUnifiedMods (Build-UnifiedModsCatalog $null @()) "" "community" "all" $false)
Assert-Equal 2 $offlineCommunity.Count "both community mods stay listed when the live catalogs are empty"

# Visual INI structured parser & round-trip writer
$iniRaw = "; Top comment`r`n[General]`r`nEnabled = true`r`nHotKey = F4 ; toggle menu`r`n"
$parsedIni = ConvertFrom-IniStructure $iniRaw
$pairs = @($parsedIni.Lines | Where-Object { $_.Kind -eq "pair" })
Assert-Equal 2 $pairs.Count "2 key/value settings parsed from INI"
Assert-True (Test-IniBooleanSetting "Enabled" "true").IsBool "boolean INI setting detected"
Assert-True (-not (Test-IniBooleanSetting "hands_off" "off" 'hold DOWN is the map. Or "off".').IsBool) "a button setting that reads off stays a text box"
Assert-True (Test-IniBooleanSetting "hud" "off" "Show the gauge.").IsBool "a plain on/off setting is still a toggle"
$pairs[0].Value = "false"
$rebuiltIni = ConvertTo-IniText $parsedIni
Assert-True ($rebuiltIni -match 'Enabled = false') "edited value written cleanly"
Assert-True ($rebuiltIni -match '; toggle menu') "inline comment preserved on save"
$iniEditorSrc = [IO.File]::ReadAllText((Join-Path $RebarAppRoot "lib\ModManager.ps1"))
Assert-True ($iniEditorSrc.Contains('$tb.Height = 36') -and $iniEditorSrc.Contains('$tb.MinHeight = 36')) "the visual config editor text boxes are tall enough for the letters"
Assert-False ($iniEditorSrc.Contains('$tb.Height = 28')) "the visual config editor does not squeeze text boxes"

# Inline .ini save helper
$iniPath = [IO.Path]::Combine($tmp, "test.ini")
[void](Save-ModIniFile $iniPath "[Settings]`r`nKey=Val`r`n")
Assert-True ([IO.File]::Exists($iniPath)) "Save-ModIniFile writes .ini file"

# GTA VI Rich Presence package install, without touching the real Local AppData bridge
$prevRpcHome = $env:REBAR_GTA6_RPC_HOME
$prevRpcStart = $env:REBAR_GTA6_RPC_STARTUP
$rpcHome = [IO.Path]::Combine($tmp, "rpc-home")
$rpcStart = [IO.Path]::Combine($tmp, "startup", "GTA6-Discord-RPC.vbs")
$env:REBAR_GTA6_RPC_HOME = $rpcHome
$env:REBAR_GTA6_RPC_STARTUP = $rpcStart
try {
    $fakeExe = [IO.Path]::Combine($tmp, "rebar.exe")
    [IO.File]::WriteAllText($fakeExe, "rebar")
    $rpcZip = [IO.Path]::Combine($tmp, "gta6-discord-rpc-windows-x64.zip")
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zipOut = [System.IO.Compression.ZipFile]::Open($rpcZip, "Create")
    try {
        $exeEntry = $zipOut.CreateEntry("gta6_rpc.exe")
        $exeStream = $exeEntry.Open()
        try { $exeStream.Write($bytes, 0, $bytes.Length) } finally { $exeStream.Dispose() }
        foreach ($pair in @(
            @{ Name = "config.json"; Text = '{ "application_id": "1581823566062686361", "process_names": ["vodka.exe"], "paths": { "vise_json": "auto" } }' },
            @{ Name = "places.json"; Text = "{}" },
            @{ Name = "scripts/discord_rpc.luau"; Text = "-- rpc" }
        )) {
            $entry = $zipOut.CreateEntry($pair.Name)
            $writer = New-Object System.IO.StreamWriter ($entry.Open())
            try { $writer.Write($pair.Text) } finally { $writer.Dispose() }
        }
    } finally { $zipOut.Dispose() }
    $sibling = [IO.Path]::Combine([IO.Path]::GetDirectoryName($tmp), "rebar-sibling-vise")
    [void][IO.Directory]::CreateDirectory($sibling)
    [IO.File]::WriteAllBytes([IO.Path]::Combine($sibling, "xinput1_4.dll"), $bytes)
    [IO.File]::WriteAllBytes([IO.Path]::Combine($sibling, "vise_core.dll"), $bytes)
    try {
        Sync-RebarManagedMods $fakeExe
        Assert-False (Test-RebarViseStore) "an isolated mods root does not import VISE from a sibling folder"
    } finally {
        Remove-Item -LiteralPath $sibling -Recurse -Force -ErrorAction SilentlyContinue
    }
    $before = Get-GtaViRichPresenceStatus $fakeExe
    Assert-False ([bool]$before.Installed) "Rich Presence starts uninstalled in the test home"
    Assert-False ([bool]$before.BridgePresent) "the isolated test home has no leftover bridge"
    $rpcInst = Install-GtaViRichPresenceFromPackage $rpcZip $fakeExe ([IO.Path]::Combine($tmp, "data")) "v-test" -NoStart
    Assert-True ([IO.File]::Exists([IO.Path]::Combine($rpcHome, "gta6_rpc.exe"))) "the bridge program is installed"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarScriptsStoreDir), "discord_rpc.luau"))) "the VISE script is kept in Rebar\mods"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine($tmp, "scripts", "discord_rpc.luau"))) "the VISE script is deployed beside the selected build"
    Assert-True ([IO.File]::Exists($rpcStart)) "the startup launcher is written"
    $cfg = [IO.File]::ReadAllText([IO.Path]::Combine($rpcHome, "config.json")) | ConvertFrom-Json
    Assert-True (@($cfg.process_names) -contains "rebar.exe") "the bridge is told to watch rebar.exe"
    Assert-True ([string]$cfg.paths.vise_json -like "*discord_rpc.json") "the VISE data path is set"
    $afterPkg = Get-GtaViRichPresenceStatus $fakeExe
    Assert-True ([bool]$afterPkg.BridgePresent -and [bool]$afterPkg.ScriptInstalled) "the package writes the bridge and the VISE script"
    Assert-False ([bool]$afterPkg.Installed) "the package alone is not installed until VISE is beside the build"
    Assert-True (@($rpcInst.Files).Count -ge 3) "the install records the files it wrote"
    [IO.File]::WriteAllBytes([IO.Path]::Combine($tmp, "xinput1_4.dll"), $bytes)
    [IO.File]::WriteAllBytes([IO.Path]::Combine($tmp, "vise_core.dll"), $bytes)
    $after = Get-GtaViRichPresenceStatus $fakeExe
    Assert-True ([bool]$after.Installed -and [bool]$after.ScriptInstalled -and [bool]$after.ViseInstalled) "status reports installed once the bridge, script, and VISE are present"
    $fakeApp = @{ Settings = [pscustomobject]@{ Exe = $fakeExe } }
    Assert-True (Test-CatalogModInstalled $fakeApp "gta-vi-rich-presence") "catalog treats Rich Presence as installed on this build"
    Assert-True (Test-CatalogModInstalled $fakeApp "vise") "catalog treats VISE as installed on this build"
    [IO.File]::Delete([IO.Path]::Combine($tmp, "scripts", "discord_rpc.luau"))
    [IO.File]::Delete([IO.Path]::Combine($tmp, "xinput1_4.dll"))
    [IO.File]::Delete([IO.Path]::Combine($tmp, "vise_core.dll"))
    $storeScript = [IO.Path]::Combine((Get-RebarScriptsStoreDir), "discord_rpc.luau")
    if ([IO.File]::Exists($storeScript)) { [IO.File]::Delete($storeScript) }
    $wiped = Get-GtaViRichPresenceStatus $fakeExe
    Assert-True ([bool]$wiped.BridgePresent) "the AppData bridge can remain after the build is wiped"
    Assert-False ([bool]$wiped.Installed) "a leftover AppData bridge does not mark a fresh build as installed"
    Assert-False ([bool]$wiped.ViseInstalled) "the wiped build no longer has VISE"
    Assert-False ([bool]$wiped.ScriptInstalled) "the wiped build no longer has the VISE script"
    Assert-False (Test-CatalogModInstalled $fakeApp "gta-vi-rich-presence") "catalog does not keep Rich Presence installed from the leftover bridge"
    Assert-False (Test-CatalogModInstalled $fakeApp "vise") "catalog does not keep VISE installed from a stale manifest"
    [void](Save-ModManifest "test-mod" "Test Mod" "v1.0" "unit" @([IO.Path]::Combine($tmp, "missing-mod.dll")) $tmp $false)
    Assert-False (Test-CatalogModInstalled $fakeApp "test-mod") "catalog ignores a manifest whose files are gone"

    # Installed Mods lists managed packages, not VISE's own plugin files
    [IO.File]::WriteAllBytes([IO.Path]::Combine($tmp, "xinput1_4.dll"), $bytes)
    [IO.File]::WriteAllBytes([IO.Path]::Combine($tmp, "vise_core.dll"), $bytes)
    [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($tmp, "plugins"))
    [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($tmp, "scripts"))
    [IO.File]::WriteAllText([IO.Path]::Combine($tmp, "plugins", "vise-menu.asi"), "asi")
    [IO.File]::WriteAllText([IO.Path]::Combine($tmp, "plugins", "community-hook.asi"), "asi")
    [IO.File]::WriteAllText([IO.Path]::Combine($tmp, "scripts", "discord_rpc.luau"), "-- rpc")
    [IO.File]::WriteAllText([IO.Path]::Combine($rpcHome, "gta6_rpc.exe"), "rpc")
    [void](Save-ModManifest "vise" "VISE Plugin Loader" "v0.9.1" "prerequisite" @(
        [IO.Path]::Combine($tmp, "xinput1_4.dll"),
        [IO.Path]::Combine($tmp, "vise_core.dll"),
        [IO.Path]::Combine($tmp, "plugins", "vise-menu.asi")
    ) $tmp $false)
    [void](Save-ModManifest "gta-vi-rich-presence" "GTA VI Rich Presence" "v1.1.0" "portwatch" @(
        [IO.Path]::Combine($rpcHome, "gta6_rpc.exe"),
        [IO.Path]::Combine($tmp, "scripts", "discord_rpc.luau")
    ) $rpcHome $false)
    $page = @(Get-InstalledModsPageEntries $fakeApp)
    $pageNames = @($page | ForEach-Object { [string]$_.Name })
    Assert-True ($pageNames -contains "VISE Plugin Loader") "Installed Mods lists VISE as one managed install"
    Assert-True ($pageNames -contains "GTA VI Rich Presence") "Installed Mods lists GTA VI Rich Presence as one managed install"
    Assert-False ($pageNames -contains "vise-menu.asi") "Installed Mods does not list VISE's own plugin files as mods"
    Assert-True ($pageNames -contains "community-hook.asi") "a user plugin beside VISE still appears as an installed mod"
    Assert-Equal "3 installed." (Get-InstalledModsPageSummary $page $false) "the summary counts managed installs and user mods"
    $viseRow = @($page | Where-Object { [string]$_.Id -eq "vise" }) | Select-Object -First 1
    Assert-True ([bool]$viseRow.CanToggle) "a managed install can be turned off without uninstalling"
    [IO.File]::WriteAllText([IO.Path]::Combine($tmp, "plugins", "community-hook.ini"), "Enabled=1")
    $withIni = @(Get-InstalledModsPageEntries $fakeApp)
    $hookRow = @($withIni | Where-Object { [string]$_.Name -eq "community-hook.asi" }) | Select-Object -First 1
    Assert-True (@($hookRow.ConfigPaths) -contains ([IO.Path]::Combine($tmp, "plugins", "community-hook.ini"))) "a plugin config sits with that plugin"
    Assert-False (Test-ModUpdateAvailable "v1.2.0" "1.2.0") "a leading v does not count as a newer mod version"
    Assert-True (Test-ModUpdateAvailable "v1.2.0" "v1.3.0") "a newer release tag is an available update"
    [void](Set-ManagedModEnabled "vise" $false $fakeExe)
    Assert-True (Test-CatalogModInstalled $fakeApp "vise") "turning VISE off leaves it installed"
    $offPage = @(Get-InstalledModsPageEntries $fakeApp)
    $viseOff = @($offPage | Where-Object { [string]$_.Id -eq "vise" }) | Select-Object -First 1
    Assert-False ([bool]$viseOff.Enabled) "Installed Mods shows VISE as disabled"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine($tmp, "xinput1_4.dll.off")) -or [IO.File]::Exists([IO.Path]::Combine((Get-RebarViseStoreDir), "xinput1_4.dll.off"))) "disabling VISE parks its runtime file"
    [void](Set-ManagedModEnabled "vise" $true $fakeExe)
    $onPage = @(Get-InstalledModsPageEntries $fakeApp)
    $viseOn = @($onPage | Where-Object { [string]$_.Id -eq "vise" }) | Select-Object -First 1
    Assert-True ([bool]$viseOn.Enabled) "turning VISE back on restores it"
    $viseTargets = @(Get-InstalledModUpdateTargets $fakeApp | Where-Object { [string]$_.Id -eq "vise" })
    Assert-Equal 1 $viseTargets.Count "VISE is an installed mod the update check can refresh"
    Assert-Equal "vise" ([string]$viseTargets[0].Kind) "and its update uses the VISE release"
    $viseStore = Get-RebarViseStoreDir
    [void][IO.Directory]::CreateDirectory($viseStore)
    [IO.File]::WriteAllBytes([IO.Path]::Combine($viseStore, "xinput1_4.dll"), $bytes)
    [IO.File]::WriteAllBytes([IO.Path]::Combine($viseStore, "vise_core.dll"), $bytes)
    [IO.File]::WriteAllBytes([IO.Path]::Combine($viseStore, "ViceHook.dll"), $bytes)
    Assert-True (Test-RebarViseHostsViceHook) "VISE's own ViceHook.dll is the copy this install uses"
    $hookTargets = @(Get-InstalledModUpdateTargets $fakeApp | Where-Object { [string]$_.Id -eq "vicehook" })
    Assert-Equal 0 $hookTargets.Count "ViceHook that ships with VISE is updated with VISE, not as its own mod"
    Remove-Item -LiteralPath ([IO.Path]::Combine($viseStore, "xinput1_4.dll")), ([IO.Path]::Combine($viseStore, "vise_core.dll")), ([IO.Path]::Combine($viseStore, "ViceHook.dll")) -Force -ErrorAction SilentlyContinue
    $zipKeep = [IO.Path]::Combine($tmp, "keep-ini.zip")
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zipKeepOut = [System.IO.Compression.ZipFile]::Open($zipKeep, "Create")
    try {
        $dllEntry = $zipKeepOut.CreateEntry("keepcfg.dll")
        $dllStream = $dllEntry.Open()
        try { $dllStream.Write($bytes, 0, $bytes.Length) } finally { $dllStream.Dispose() }
        $iniEntry = $zipKeepOut.CreateEntry("keepcfg.ini")
        $iniWriter = New-Object System.IO.StreamWriter($iniEntry.Open())
        try { $iniWriter.Write("Enabled=0") } finally { $iniWriter.Dispose() }
    } finally { $zipKeepOut.Dispose() }
    $keepDirIni = [IO.Path]::Combine($tmp, "keep-ini")
    [void][IO.Directory]::CreateDirectory($keepDirIni)
    [IO.File]::WriteAllText([IO.Path]::Combine($keepDirIni, "keepcfg.ini"), "Enabled=1")
    [void](Install-ModArchiveOrFile $zipKeep $keepDirIni "keepcfg" "Keep Config" "v2" "unit" $false "" $false "" $true)
    Assert-Equal "Enabled=1" ([IO.File]::ReadAllText([IO.Path]::Combine($keepDirIni, "keepcfg.ini")).Trim()) "an update keeps the config the user already saved"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine($keepDirIni, "keepcfg.dll"))) "and still writes the updated mod file"

    # Managed installs survive a new version folder.
    $keepDir = [IO.Path]::Combine($tmp, "keep-a")
    $nextDir = [IO.Path]::Combine($tmp, "keep-b")
    [void][IO.Directory]::CreateDirectory($keepDir)
    [void][IO.Directory]::CreateDirectory($nextDir)
    $keepExe = [IO.Path]::Combine($keepDir, "rebar.exe")
    $nextExe = [IO.Path]::Combine($nextDir, "rebar.exe")
    [IO.File]::WriteAllText($keepExe, "rebar")
    [IO.File]::WriteAllText($nextExe, "rebar")
    [IO.File]::WriteAllBytes([IO.Path]::Combine($keepDir, "xinput1_4.dll"), $bytes)
    [IO.File]::WriteAllBytes([IO.Path]::Combine($keepDir, "vise_core.dll"), $bytes)
    [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($keepDir, "plugins"))
    [IO.File]::WriteAllText([IO.Path]::Combine($keepDir, "plugins", "vise-luau.asi"), "asi")
    [IO.File]::WriteAllText([IO.Path]::Combine($keepDir, "plugins", "community-hook.asi"), "asi")
    [void](Import-RebarModsFromExeDir $keepDir)
    Remove-Item -LiteralPath $keepDir -Recurse -Force
    $kept = Get-ModPrerequisitesStatus $nextExe
    Assert-True ([bool]$kept.ViseInstalled) "VISE stays installed after the previous build folder is gone"
    Sync-RebarManagedMods $nextExe
    Assert-True ([IO.File]::Exists([IO.Path]::Combine($nextDir, "xinput1_4.dll"))) "the next build receives VISE from Rebar\mods"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine($nextDir, "plugins", "community-hook.asi"))) "user plugins survive with the managed install"
    # The build folder holds real copies of Rebar\mods, not links to it.
    Assert-False (Test-NtfsJunction ([IO.Path]::Combine($nextDir, "plugins"))) "the build's plugins folder is a real folder"
    Assert-False (Test-NtfsJunction ([IO.Path]::Combine($nextDir, "scripts"))) "the build's scripts folder is a real folder"
    Assert-True ([IO.File]::Exists((Get-RebarModsCloneMarker $nextDir))) "the build records what it was given"
    # A folder that is still a link from an earlier version becomes a real copy and the store keeps its files.
    $linkDir = [IO.Path]::Combine($tmp, "keep-link")
    [void][IO.Directory]::CreateDirectory($linkDir)
    [IO.File]::WriteAllText([IO.Path]::Combine($linkDir, "rebar.exe"), "rebar")
    [void](New-NtfsJunction ([IO.Path]::Combine($linkDir, "plugins")) (Get-RebarPluginsStoreDir))
    Sync-RebarManagedMods ([IO.Path]::Combine($linkDir, "rebar.exe"))
    Assert-False (Test-NtfsJunction ([IO.Path]::Combine($linkDir, "plugins"))) "a leftover plugins link is replaced by a real folder"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine($linkDir, "plugins", "community-hook.asi"))) "and the real folder holds the plugins"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarPluginsStoreDir), "community-hook.asi"))) "while Rebar\mods keeps them"
    $storeXinput = [IO.Path]::Combine((Get-RebarViseStoreDir), "xinput1_4.dll")
    Assert-True ([IO.File]::ReadAllBytes([IO.Path]::Combine($nextDir, "xinput1_4.dll")).Length -eq [IO.File]::ReadAllBytes($storeXinput).Length) "the build's xinput1_4.dll matches Rebar\mods"
    Assert-True (Test-Pe64Binary ([IO.Path]::Combine($nextDir, "xinput1_4.dll"))) "the copied VISE runtime is a real DLL"
    $stubDir = [IO.Path]::Combine($tmp, "stub-build")
    [void][IO.Directory]::CreateDirectory($stubDir)
    $stubExe = [IO.Path]::Combine($stubDir, "rebar.exe")
    [IO.File]::WriteAllText($stubExe, "rebar")
    $heldXinput = [IO.Path]::Combine($tmp, "xinput1_4.dll.hold")
    $heldCore = [IO.Path]::Combine($tmp, "vise_core.dll.hold")
    if ([IO.File]::Exists([IO.Path]::Combine($tmp, "xinput1_4.dll"))) { [IO.File]::Move([IO.Path]::Combine($tmp, "xinput1_4.dll"), $heldXinput) }
    if ([IO.File]::Exists([IO.Path]::Combine($tmp, "vise_core.dll"))) { [IO.File]::Move([IO.Path]::Combine($tmp, "vise_core.dll"), $heldCore) }
    [IO.File]::WriteAllText([IO.Path]::Combine($stubDir, "xinput1_4.dll"), "vise")
    [IO.File]::WriteAllText([IO.Path]::Combine($stubDir, "vise_core.dll"), "vise")
    [IO.File]::WriteAllText([IO.Path]::Combine((Get-RebarViseStoreDir), "xinput1_4.dll"), "vise")
    [IO.File]::WriteAllText([IO.Path]::Combine((Get-RebarViseStoreDir), "vise_core.dll"), "vise")
    Assert-False (Test-RebarViseStore) "a short marker file is not a VISE install"
    Sync-RebarManagedMods $stubExe
    Assert-False ([IO.File]::Exists([IO.Path]::Combine($stubDir, "xinput1_4.dll"))) "sync removes a broken xinput1_4.dll beside the build"
    Assert-False ([IO.File]::Exists([IO.Path]::Combine($stubDir, "vise_core.dll"))) "sync removes a broken vise_core.dll beside the build"
    Assert-False (Test-RebarViseStore) "sync does not keep marker files as the VISE store"
    if ([IO.File]::Exists($heldXinput)) { [IO.File]::Move($heldXinput, [IO.Path]::Combine($tmp, "xinput1_4.dll")) }
    if ([IO.File]::Exists($heldCore)) { [IO.File]::Move($heldCore, [IO.Path]::Combine($tmp, "vise_core.dll")) }
    [IO.File]::WriteAllBytes([IO.Path]::Combine((Get-RebarViseStoreDir), "xinput1_4.dll"), $bytes)
    [IO.File]::WriteAllBytes([IO.Path]::Combine((Get-RebarViseStoreDir), "vise_core.dll"), $bytes)
    Sync-RebarManagedMods $nextExe
    # An .asi mod and its .ini belong in plugins, in Rebar\mods and in the build. One put loose in Rebar\mods is moved.
    $modsRootDir = Get-RebarModsRoot
    [IO.File]::WriteAllText([IO.Path]::Combine($modsRootDir, "loose-mod.asi"), "asi")
    [IO.File]::WriteAllText([IO.Path]::Combine($modsRootDir, "loose-mod.ini"), "Gear = 1")
    [IO.File]::WriteAllText([IO.Path]::Combine($modsRootDir, "plain-mod.dll"), "dll")
    [IO.File]::WriteAllText([IO.Path]::Combine($modsRootDir, "other.ini"), "X = 1")
    $oldBuildMods = [IO.Path]::Combine($nextDir, "mods")
    [void][IO.Directory]::CreateDirectory($oldBuildMods)
    [IO.File]::WriteAllText([IO.Path]::Combine($oldBuildMods, "leftover.dll"), "dll")
    [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($modsRootDir, "plain-mod"))
    [IO.File]::WriteAllText([IO.Path]::Combine($modsRootDir, "plain-mod", "patch.carpatch"), "patch")
    [IO.File]::WriteAllText([IO.Path]::Combine($nextDir, "SDL3.dll"), "sdl")
    Sync-RebarManagedMods $nextExe
    Assert-False ([IO.File]::Exists([IO.Path]::Combine($modsRootDir, "loose-mod.asi"))) "a loose .asi leaves Rebar\mods"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarPluginsStoreDir), "loose-mod.asi"))) "and lands in Rebar\mods\plugins"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarPluginsStoreDir), "loose-mod.ini"))) "with its .ini"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine($nextDir, "plugins", "loose-mod.asi"))) "the build's plugins folder has the .asi"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine($nextDir, "plugins", "loose-mod.ini"))) "and the .ini"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine($nextDir, "plain-mod.dll"))) "a plain .dll mod is copied beside rebar.exe"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine($nextDir, "plain-mod", "patch.carpatch"))) "and the folder that .dll reads beside itself"
    Assert-False ([IO.Directory]::Exists([IO.Path]::Combine($nextDir, "mods"))) "the build has no mods folder"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine($modsRootDir, "leftover.dll"))) "a file left in the old build mods folder is taken into Rebar\mods"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine($nextDir, "leftover.dll"))) "and stays beside rebar.exe"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine($modsRootDir, "plain-mod.dll"))) "a plain .dll mod stays in Rebar\mods"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine($modsRootDir, "other.ini"))) "an .ini with no .asi of its name stays put"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine($nextDir, "other.ini"))) "and the build folder gets that .ini"
    Assert-True ([IO.File]::Exists($nextExe)) "rebar.exe stays in the build"
    Assert-False ([IO.File]::Exists([IO.Path]::Combine($modsRootDir, "SDL3.dll"))) "a runtime DLL beside rebar.exe is not taken into Rebar\mods"
    Assert-False ([IO.File]::Exists([IO.Path]::Combine($modsRootDir, "rebar.exe"))) "rebar.exe is not taken into Rebar\mods"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine($nextDir, "vise_core.dll"))) "VISE's own files stay beside rebar.exe"
    # A new .asi install goes straight to plugins, its .ini beside it.
    $asiSrc = [IO.Path]::Combine($fixtureDir, "rebar-moddl-aaaa.asi")
    [IO.File]::Copy($goodDll, $asiSrc, $true)
    $asiInst = Install-ModArchiveOrFile $asiSrc $modsRootDir "asi-mod" "Asi Mod" "v1" "unit" $false "" $false "AsiMod.asi"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarPluginsStoreDir), "AsiMod.asi"))) "an .asi installs into plugins under its real name"
    Assert-Equal ((Get-RebarPluginsStoreDir).TrimEnd('\')) ([string]$asiInst.TargetDir).TrimEnd('\') "and reports plugins as where it landed"
    [void](Remove-InstalledModByManifest "asi-mod")
    $asiSkipSrc = [IO.Path]::Combine($fixtureDir, "rebar-moddl-skip.asi")
    [IO.File]::Copy($goodDll, $asiSkipSrc, $true)
    $asiSkip = Install-ModArchiveOrFile $asiSkipSrc $modsRootDir "asi-skip" "Asi Skip" "v1" "unit" $false "" $false "AsiSkip.asi" $false $true
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarPluginsStoreDir), "AsiSkip.asi"))) "a catalog install places the .asi before the layout repair"
    Assert-True (Test-CatalogModInstalled @{ Settings = @{ Exe = "" } } "asi-skip") "and records it as installed"
    [void](Remove-InstalledModByManifest "asi-skip")
    Assert-True ((Get-Command Install-VisePrerequisite).Parameters.ContainsKey("SkipSync")) "VISE prerequisite install can skip the full mods sync"
    Assert-True ((Get-Command Install-ViseFromBundle).Parameters.ContainsKey("SkipSync")) "a VISE bundle install can skip the full mods sync"
    $updateFn = [string](Get-Command Update-InstalledModFromRelease).Definition
    Assert-False ($updateFn -match 'Sync-RebarManagedMods') "a mod update leaves the full mods sync until the batch finishes"
    Assert-True ($updateFn -match 'Install-ViseFromBundle \$tmp \$Exe \(\[string\]\$info\.Tag\) -SkipSync') "a VISE update writes the store before that sync"
    # Leonida Exchange: the zip carries its own VISE runtime (xinput1_4.dll ...). Only the mod's files are placed.
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $lxZip = [IO.Path]::Combine($tmp, "lx.zip")
    if ([IO.File]::Exists($lxZip)) { [IO.File]::Delete($lxZip) }
    $lxOut = [System.IO.Compression.ZipFile]::Open($lxZip, "Create")
    try {
        foreach ($name in @("runtime/xinput1_4.dll", "runtime/vise_core.dll", "runtime/vise-luau.asi", "runtime/plugins/vise-mnk.asi", "runtime/plugins/LeonidaExchange.asi", "runtime/mods/LeonidaViseVodka.dll")) {
            $en = $lxOut.CreateEntry("Leonida-Exchange/$name")
            $st = $en.Open(); try { $st.Write($bytes, 0, $bytes.Length) } finally { $st.Dispose() }
        }
        foreach ($name in @("scripts/leonida_exchange.luau", "scripts/lib/lx_market.luau", "scripts/lib/lx_buy.wav", "scripts/leonida_exchange/icon.png", "docs/screens/chart.png", "runtime/profiles/1.0.2.1.json")) {
            $en = $lxOut.CreateEntry("Leonida-Exchange/$name")
            $w = New-Object IO.StreamWriter ($en.Open()); try { $w.Write("x") } finally { $w.Dispose() }
        }
    } finally { $lxOut.Dispose() }
    $lxInst = Install-ModArchiveOrFile $lxZip $modsRootDir "leonida-exchange" "Leonida Exchange" "v1.2.4" "unit" $false "" $false "Leonida-Exchange-1.2.4-win64.zip"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarPluginsStoreDir), "LeonidaExchange.asi"))) "Leonida Exchange's plugin goes into plugins"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarScriptsStoreDir), "leonida_exchange.luau"))) "its script goes into scripts"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarScriptsStoreDir), "lib", "lx_market.luau"))) "its modules merge into scripts\lib"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarScriptsStoreDir), "lib", "lx_buy.wav"))) "and its sounds"
    Assert-False ([IO.File]::Exists([IO.Path]::Combine($modsRootDir, "LeonidaExchange", "leonida_exchange.luau"))) "the script is not left in a root LeonidaExchange folder"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarScriptsStoreDir), "leonida_exchange", "icon.png"))) "its icon goes into scripts\leonida_exchange"
    Assert-False ([IO.File]::Exists([IO.Path]::Combine((Get-RebarPluginsStoreDir), "xinput1_4.dll"))) "the bundled xinput1_4.dll is not installed"
    Assert-False (@($lxInst.Files) -contains [IO.Path]::Combine($modsRootDir, "xinput1_4.dll")) "nor over VISE's own"
    Assert-False ([IO.File]::Exists([IO.Path]::Combine((Get-RebarPluginsStoreDir), "vise-mnk.asi"))) "VISE's own plugins in the zip are left alone"
    Assert-False (@($lxInst.Files) -contains [IO.Path]::Combine($modsRootDir, "vise_core.dll")) "and so is vise_core.dll"
    Assert-Equal 6 @($lxInst.Files).Count "the install records the mod files it placed"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine($modsRootDir, "LeonidaViseVodka.dll"))) "the Vodka adapter goes into Rebar\mods"
    # A package is installed from its own folders. Scripts stay with scripts, the plugin with plugins,
    # and a helper the package keeps in tools is not dumped beside the plugin.
    function New-LayoutZip([string]$Path, [string[]]$Files) {
        if ([IO.File]::Exists($Path)) { [IO.File]::Delete($Path) }
        $zipOut = [System.IO.Compression.ZipFile]::Open($Path, "Create")
        try {
            foreach ($name in $Files) {
                $en = $zipOut.CreateEntry($name)
                if ($name -match '(?i)\.(asi|dll|exe)$') {
                    $st = $en.Open(); try { $st.Write($bytes, 0, $bytes.Length) } finally { $st.Dispose() }
                } else {
                    $w = New-Object IO.StreamWriter ($en.Open()); try { $w.Write("x") } finally { $w.Dispose() }
                }
            }
        } finally { $zipOut.Dispose() }
    }
    $vhZip = [IO.Path]::Combine($tmp, "vicehustling-layout.zip")
    New-LayoutZip $vhZip @(
        "VICEHUSTLING/bin/plugins/drug-inv.asi",
        "VICEHUSTLING/bin/scripts/drug_dealer.luau",
        "VICEHUSTLING/bin/scripts/lib/drug_turf.luau",
        "VICEHUSTLING/bin/scripts/drug_sounds/call.wav",
        "VICEHUSTLING/tools/ViseLoader.dll",
        "VICEHUSTLING/README.txt"
    )
    $vhInst = Install-ModArchiveOrFile $vhZip $modsRootDir "vicehustling" "VICEHUSTLING" "1.7.1" "unit" $false "" $false "VICEHUSTLING-1.7.1.zip"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarPluginsStoreDir), "drug-inv.asi"))) "the drug plugin goes into plugins"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarScriptsStoreDir), "drug_dealer.luau"))) "its scripts go into scripts"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarScriptsStoreDir), "lib", "drug_turf.luau"))) "its script modules stay in scripts\lib"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarScriptsStoreDir), "drug_sounds", "call.wav"))) "its sounds stay with the scripts"
    Assert-False ([IO.File]::Exists([IO.Path]::Combine((Get-RebarPluginsStoreDir), "drug_dealer.luau"))) "a script is not dumped into plugins"
    Assert-False ([IO.File]::Exists([IO.Path]::Combine((Get-RebarPluginsStoreDir), "ViseLoader.dll"))) "ViseLoader.dll is not installed into plugins"
    Assert-False ([IO.File]::Exists([IO.Path]::Combine($modsRootDir, "ViseLoader.dll"))) "ViseLoader.dll stays out while VISE is already starting the game"
    [void](Remove-InstalledModByManifest "vicehustling")
    $radioZip = [IO.Path]::Combine($tmp, "radio-layout.zip")
    New-LayoutZip $radioZip @(
        "GTA6-Custom-Radio/plugins/gta6-custom-radio.asi",
        "GTA6-Custom-Radio/plugins/gta6-custom-radio/radio.ini",
        "GTA6-Custom-Radio/plugins/gta6-custom-radio/fonts/Barlow-SemiBold.ttf",
        "GTA6-Custom-Radio/plugins/gta6-custom-radio/Soloist.Native.exe"
    )
    [void](Install-ModArchiveOrFile $radioZip $modsRootDir "custom-radio" "Custom Radio" "v2" "unit" $false "" $true "GTA6-Custom-Radio.zip")
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarPluginsStoreDir), "gta6-custom-radio.asi"))) "Custom Radio's plugin lands in plugins"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarPluginsStoreDir), "gta6-custom-radio", "radio.ini"))) "its settings stay beside the plugin data"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarPluginsStoreDir), "gta6-custom-radio", "fonts", "Barlow-SemiBold.ttf"))) "its fonts are installed"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarPluginsStoreDir), "gta6-custom-radio", "Soloist.Native.exe"))) "its helper program is installed"
    Assert-False ([IO.Directory]::Exists([IO.Path]::Combine((Get-RebarPluginsStoreDir), "GTA6-Custom-Radio", "plugins"))) "the zip's wrapper folder is not kept"
    [void](Remove-InstalledModByManifest "custom-radio")
    $sceneZip = [IO.Path]::Combine($tmp, "scene-layout.zip")
    New-LayoutZip $sceneZip @(
        "VISE-Street-Scene/scripts/street_scene.luau",
        "VISE-Street-Scene/scripts/street_race/icon.png",
        "VISE-Street-Scene/scripts/street_race/sounds/go.wav"
    )
    [void](Install-ModArchiveOrFile $sceneZip $modsRootDir "vise-street-scene" "Street Scene" "v1" "unit")
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarScriptsStoreDir), "street_scene.luau"))) "a script mod lands in scripts"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarScriptsStoreDir), "street_race", "sounds", "go.wav"))) "its sound folder stays under scripts"
    Assert-False ([IO.File]::Exists([IO.Path]::Combine($modsRootDir, "street_scene.luau"))) "the script is not left loose in Rebar\mods"
    [void](Remove-InstalledModByManifest "vise-street-scene")
    $vaultZip = [IO.Path]::Combine($tmp, "vault-layout.zip")
    New-LayoutZip $vaultZip @("vault_sticky.luau", "vault_sticky/arm.wav", "vault_sticky/place.wav", "README.md")
    [void](Install-ModArchiveOrFile $vaultZip $modsRootDir "vault-sticky-bombs" "Vault Breach" "v2" "unit")
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarScriptsStoreDir), "vault_sticky.luau"))) "Vault Breach's script goes into scripts"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarScriptsStoreDir), "vault_sticky", "arm.wav"))) "and the sound folder that script reads goes beside it"
    Assert-False ([IO.Directory]::Exists([IO.Path]::Combine($modsRootDir, "vault_sticky"))) "the sound folder is not left in the mods root"
    [void](Remove-InstalledModByManifest "vault-sticky-bombs")
    $bowlZip = [IO.Path]::Combine($tmp, "fruitbowl-layout.zip")
    New-LayoutZip $bowlZip @(
        "FruitBowl/payload/plugins/ifruit-companion.asi",
        "FruitBowl/payload/scripts/fruitbowl.luau",
        "FruitBowl/payload/scripts/fruitbowl_icons/fruitbowl_icon.png",
        "FruitBowl/vodka-bridge/phone_companion.rs",
        "FruitBowl/portwatch.json",
        "FruitBowl/fruitbowl-logo.png"
    )
    [void](Install-ModArchiveOrFile $bowlZip $modsRootDir "fruitbowl" "FruitBowl" "v1" "unit")
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarPluginsStoreDir), "ifruit-companion.asi"))) "FruitBowl's plugin goes into plugins"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarScriptsStoreDir), "fruitbowl.luau"))) "its script goes into scripts"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarScriptsStoreDir), "fruitbowl_icons", "fruitbowl_icon.png"))) "payload\scripts is merged into scripts"
    Assert-False ([IO.Directory]::Exists([IO.Path]::Combine($modsRootDir, "payload"))) "the payload wrapper is not left in the mods root"
    Assert-False ([IO.File]::Exists([IO.Path]::Combine($modsRootDir, "vodka-bridge", "phone_companion.rs"))) "the Vodka source file is not installed as a mod"
    Assert-False ([IO.File]::Exists([IO.Path]::Combine((Get-RebarPluginsStoreDir), "portwatch.json"))) "the package manifest is not installed"
    [void](Remove-InstalledModByManifest "fruitbowl")
    $libZip = [IO.Path]::Combine($tmp, "lib-layout.zip")
    New-LayoutZip $libZip @("market.luau", "lib/market_data.luau", "lib/click.wav")
    [void](Install-ModArchiveOrFile $libZip $modsRootDir "lib-mod" "Lib Mod" "v1" "unit")
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarScriptsStoreDir), "market.luau"))) "a loose script still goes into scripts"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarScriptsStoreDir), "lib", "market_data.luau"))) "a lib folder beside that script merges into scripts\lib"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarScriptsStoreDir), "lib", "click.wav"))) "and the sounds that lib plays come with it"
    [void](Remove-InstalledModByManifest "lib-mod")
    [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($modsRootDir, "vault_sticky"))
    [IO.File]::WriteAllText([IO.Path]::Combine((Get-RebarScriptsStoreDir), "vault_sticky.luau"), "x")
    [IO.File]::WriteAllText([IO.Path]::Combine($modsRootDir, "vault_sticky", "arm.wav"), "x")
    [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($modsRootDir, "payload", "scripts", "fruitbowl_icons"))
    [IO.File]::WriteAllText([IO.Path]::Combine($modsRootDir, "payload", "scripts", "fruitbowl_icons", "fruitbowl_icon.png"), "x")
    [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($modsRootDir, "LeonidaExchange", "lib"))
    [IO.File]::WriteAllText([IO.Path]::Combine($modsRootDir, "LeonidaExchange", "leonida_exchange.luau"), "legacy")
    [IO.File]::WriteAllText([IO.Path]::Combine($modsRootDir, "LeonidaExchange", "lib", "lx_repair.luau"), "x")
    [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($modsRootDir, "vodka-bridge"))
    [IO.File]::WriteAllText([IO.Path]::Combine($modsRootDir, "vodka-bridge", "phone_companion.rs"), "x")
    [void](Repair-RebarInstalledModLayout)
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarScriptsStoreDir), "vault_sticky", "arm.wav"))) "repair moves a script's folder into scripts"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarScriptsStoreDir), "fruitbowl_icons", "fruitbowl_icon.png"))) "repair merges payload\scripts into scripts"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarScriptsStoreDir), "lib", "lx_repair.luau"))) "repair merges a leftover Leonida lib into scripts\lib"
    Assert-False ([IO.File]::Exists([IO.Path]::Combine($modsRootDir, "LeonidaExchange", "lib", "lx_repair.luau"))) "and does not leave that module in the root folder"
    Assert-False ([IO.Directory]::Exists([IO.Path]::Combine($modsRootDir, "vodka-bridge"))) "repair removes the Vodka source folder"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarScriptsStoreDir), "leonida_exchange.luau"))) "the installed Leonida script stays in scripts"
    [IO.File]::Delete([IO.Path]::Combine((Get-RebarScriptsStoreDir), "vault_sticky.luau"))
    Remove-Item -LiteralPath ([IO.Path]::Combine((Get-RebarScriptsStoreDir), "vault_sticky")) -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath ([IO.Path]::Combine((Get-RebarScriptsStoreDir), "fruitbowl_icons")) -Recurse -Force -ErrorAction SilentlyContinue
    [IO.File]::Delete([IO.Path]::Combine((Get-RebarScriptsStoreDir), "lib", "lx_repair.luau"))
    if ([IO.File]::Exists([IO.Path]::Combine($modsRootDir, "LeonidaExchange", "leonida_exchange.luau"))) {
        [IO.File]::Delete([IO.Path]::Combine($modsRootDir, "LeonidaExchange", "leonida_exchange.luau"))
    }
    $shopZip = [IO.Path]::Combine($tmp, "shops-layout.zip")
    New-LayoutZip $shopZip @(
        "ExtendedShops/bin/plugins/ExtendedShops.asi",
        "ExtendedShops/bin/plugins/ExtendedShops/logo.png",
        "ExtendedShops/bin/plugins/ExtendedShops/converter/esconvert.exe",
        "ExtendedShops/bin/scripts/ExtendedShops_pause_icon.luau",
        "ExtendedShops/bin/scripts/ExtendedShops/pause_icon.png"
    )
    [void](Install-ModArchiveOrFile $shopZip $modsRootDir "extendedshops" "ExtendedShops" "v1" "unit")
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarPluginsStoreDir), "ExtendedShops.asi"))) "ExtendedShops plugin goes into plugins"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarPluginsStoreDir), "ExtendedShops", "converter", "esconvert.exe"))) "its converter stays in the plugin folder"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarScriptsStoreDir), "ExtendedShops_pause_icon.luau"))) "its pause script goes into scripts"
    [void](Remove-InstalledModByManifest "extendedshops")
    $nativeZip = [IO.Path]::Combine($tmp, "native-layout.zip")
    New-LayoutZip $nativeZip @("mods/Achievements.dll", "mods/ViceHook.dll", "mods/Kerosene.asi", "mods/Kerosene/banner.png", "bin/xinput1_4.dll")
    [void](Install-ModArchiveOrFile $nativeZip $modsRootDir "native-pack" "Native Pack" "v1" "unit")
    Assert-True ([IO.File]::Exists([IO.Path]::Combine($modsRootDir, "Achievements.dll"))) "a mods-folder DLL stays in Rebar\mods"
    Assert-False ([IO.File]::Exists([IO.Path]::Combine($modsRootDir, "ViceHook.dll"))) "a package ViceHook.dll is left out while VISE already hosts ViceHook"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarPluginsStoreDir), "Kerosene.asi"))) "a ViceHook plugin lands in plugins, where VISE loads it"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarPluginsStoreDir), "Kerosene", "banner.png"))) "and its data folder stays beside the plugin"
    Assert-False ([IO.File]::Exists([IO.Path]::Combine($modsRootDir, "Kerosene.asi"))) "the plugin is not left in the mods folder"
    Assert-False (@((Get-InstalledModManifest "native-pack").Files) -contains [IO.Path]::Combine($modsRootDir, "xinput1_4.dll")) "a package xinput1_4.dll is not installed over VISE"
    Sync-RebarManagedMods $nextExe
    Assert-True ([IO.File]::Exists([IO.Path]::Combine($nextDir, "plugins", "Kerosene.asi"))) "the build receives the ViceHook plugin"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine($nextDir, "plugins", "Kerosene", "banner.png"))) "and the plugin data folder"
    [void](Remove-InstalledModByManifest "native-pack")
    if ([IO.File]::Exists([IO.Path]::Combine((Get-RebarPluginsStoreDir), "Kerosene.asi"))) { [IO.File]::Delete([IO.Path]::Combine((Get-RebarPluginsStoreDir), "Kerosene.asi")) }
    if ([IO.Directory]::Exists([IO.Path]::Combine((Get-RebarPluginsStoreDir), "Kerosene"))) { Remove-Item -LiteralPath ([IO.Path]::Combine((Get-RebarPluginsStoreDir), "Kerosene")) -Recurse -Force }
    # An older Rebar\mods had VISE in its own folder and a second ViceHook.dll in the root.
    $prevRoot = $env:REBAR_MODS_ROOT
    $env:REBAR_MODS_ROOT = [IO.Path]::Combine($tmp, "old-layout")
    try {
        $o = Get-RebarModsRoot
        foreach ($d in @("vise", "plugins", "phonemod-saves")) { [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($o, $d)) }
        foreach ($f in @("vise\xinput1_4.dll", "vise\vise_core.dll", "vise\ViceHook.dll", "phonemod-v7.dll")) { [IO.File]::WriteAllBytes([IO.Path]::Combine($o, $f), $bytes) }
        [IO.File]::WriteAllBytes([IO.Path]::Combine($o, "ViceHook.dll"), [byte[]](@($bytes) + @(1, 2, 3)))
        foreach ($f in @("vise\vise.ini", "phonemod-saves\state.txt", "plugins\p.asi")) { [IO.File]::WriteAllText([IO.Path]::Combine($o, $f), "keep") }
        $oldHook = [IO.Path]::Combine($o, "ViceHook.dll")
        [void](Save-ModManifest "vicehook" "ViceHook ASI Loader" "v1" "prerequisite" @($oldHook) $o $false)
        Sync-RebarManagedMods ""
        foreach ($f in @("xinput1_4.dll", "vise_core.dll", "ViceHook.dll", "vise.ini", "phonemod-v7.dll", "phonemod-saves\state.txt", "plugins\p.asi")) {
            Assert-True ([IO.File]::Exists([IO.Path]::Combine($o, $f))) "$f is in Rebar\mods as a build has it"
        }
        Assert-False ([IO.Directory]::Exists([IO.Path]::Combine($o, "vise"))) "there is no vise folder"
        Assert-Equal $bytes.Length ([IO.File]::ReadAllBytes($oldHook).Length) "the one ViceHook.dll is VISE's own"
        Assert-True ($null -eq (Get-InstalledModManifest "vicehook")) "the standalone one's record is gone"
        Assert-Equal "phonemod-v7.dll" (@(Get-ModEntries @(Get-ModFolders "") | ForEach-Object { $_.Name }) -join "|") "VISE's files are not listed as mods"
        Assert-True ([bool](Install-ViceHookPrerequisite $o $true).AlreadyInstalled) "a ViceHook install or update does not replace VISE's"
        [void](Remove-RebarViseStore)
        Assert-False ([IO.File]::Exists([IO.Path]::Combine($o, "vise_core.dll")) -or [IO.File]::Exists($oldHook)) "uninstalling VISE removes its files"
        foreach ($f in @("phonemod-v7.dll", "phonemod-saves\state.txt", "plugins\p.asi")) { Assert-True ([IO.File]::Exists([IO.Path]::Combine($o, $f))) "and leaves $f" }
    } finally { $env:REBAR_MODS_ROOT = $prevRoot }
    if ([IO.File]::Exists([IO.Path]::Combine($modsRootDir, "Achievements.dll"))) { [IO.File]::Delete([IO.Path]::Combine($modsRootDir, "Achievements.dll")) }
    $pandaZip = [IO.Path]::Combine($tmp, "pandamart-layout.zip")
    New-LayoutZip $pandaZip @("mods/phonemod-v7.dll", "mods/pandamart.ini", "mods/catalog/buildings/01c675fb.png", "README.txt")
    [void](Install-ModArchiveOrFile $pandaZip $modsRootDir "pandamart" "PandaMart" "v7" "unit")
    Assert-True ([IO.File]::Exists([IO.Path]::Combine($modsRootDir, "phonemod-v7.dll"))) "PandaMart's plugin stays in the mods folder"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine($modsRootDir, "catalog", "buildings", "01c675fb.png"))) "PandaMart photos stay under mods\catalog"
    Assert-False ([IO.File]::Exists([IO.Path]::Combine($modsRootDir, "01c675fb.png"))) "PandaMart photos are not flattened into the mods folder"
    [void](Remove-InstalledModByManifest "pandamart")
    if ([IO.Directory]::Exists([IO.Path]::Combine($modsRootDir, "catalog"))) { Remove-Item -LiteralPath ([IO.Path]::Combine($modsRootDir, "catalog")) -Recurse -Force }
    $menyooZip = [IO.Path]::Combine($tmp, "menyoo-layout.zip")
    New-LayoutZip $menyooZip @(
        "Menyoo-DX12/bins/both/MenyooDX12.dll",
        "Menyoo-DX12/bins/both/version.dll",
        "Menyoo-DX12/dxgi.dll",
        "Menyoo-DX12/scripts/install.ps1",
        "Menyoo-DX12/menyooStuff/menyooConfig.example.ini",
        "Menyoo-DX12/menyooStuff/languages/en-US.json"
    )
    [void](Install-ModArchiveOrFile $menyooZip $modsRootDir "menyoo-dx12" "Menyoo DX12" "v4" "unit")
    Assert-True ([IO.File]::Exists([IO.Path]::Combine($modsRootDir, "MenyooDX12.dll"))) "Menyoo's trainer DLL lands in the mods folder"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine($modsRootDir, "menyooStuff", "languages", "en-US.json"))) "Menyoo's data folder stays with the trainer"
    Assert-False ([IO.File]::Exists([IO.Path]::Combine($modsRootDir, "dxgi.dll"))) "Menyoo's dxgi proxy is not installed"
    Assert-False ([IO.File]::Exists([IO.Path]::Combine($modsRootDir, "bins", "both", "MenyooDX12.dll"))) "the kit's bins folder is not copied as-is"
    [void](Remove-InstalledModByManifest "menyoo-dx12")
    if ([IO.Directory]::Exists([IO.Path]::Combine($modsRootDir, "menyooStuff"))) { Remove-Item -LiteralPath ([IO.Path]::Combine($modsRootDir, "menyooStuff")) -Recurse -Force }
    $smithZip = [IO.Path]::Combine($tmp, "worldsmith-layout.zip")
    New-LayoutZip $smithZip @("worldsmith/worldsmith.asi", "worldsmith/worldsmith.dll", "worldsmith/winmm.dll")
    [void](Install-ModArchiveOrFile $smithZip $modsRootDir "world-smith" "World Smith" "v1" "unit")
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarPluginsStoreDir), "worldsmith.asi"))) "WorldSmith's ASI lands in plugins"
    Assert-False ([IO.File]::Exists([IO.Path]::Combine($modsRootDir, "worldsmith.dll"))) "the duplicate WorldSmith DLL is not installed beside the ASI"
    Assert-False ([IO.File]::Exists([IO.Path]::Combine((Get-RebarPluginsStoreDir), "worldsmith.dll"))) "and the DLL is not dumped into plugins"
    Assert-False ([IO.File]::Exists([IO.Path]::Combine($modsRootDir, "winmm.dll"))) "WorldSmith's winmm proxy is not installed"
    [void](Remove-InstalledModByManifest "world-smith")
    $logoZip = [IO.Path]::Combine($tmp, "car-logos.zip")
    New-LayoutZip $logoZip @("logos-installeur.exe", "logos.pak", "carswap.dll", "Installer.bat")
    Assert-True (Test-RebarCarLogosArchive @("logos-installeur.exe", "logos.pak", "carswap.dll")) "a Real Car Logos zip is recognized by its installer"
    $logoGame = [IO.Path]::Combine($tmp, "car-logos-game")
    [void][IO.Directory]::CreateDirectory($logoGame)
    [IO.File]::WriteAllText([IO.Path]::Combine($logoGame, "game_scarlett_master.exe"), "game")
    $prevGameDir = $env:REBAR_GAME_DIR
    $env:REBAR_GAME_DIR = $logoGame
    $logoFailed = $false
    try {
        [void](Install-ModArchiveOrFile $logoZip $modsRootDir "real-car-logo-and-brand" "Real Car Logo and Brand" "v1.9" "unit")
    } catch { $logoFailed = $true }
    if ($null -eq $prevGameDir -or [string]$prevGameDir -eq "") { Remove-Item Env:REBAR_GAME_DIR -ErrorAction SilentlyContinue } else { $env:REBAR_GAME_DIR = $prevGameDir }
    Assert-True $logoFailed "Real Car Logos is installed by its own installer, not by copying the zip"
    Assert-False ([IO.File]::Exists([IO.Path]::Combine($modsRootDir, "logos-installeur.exe"))) "the package installer is not left in the mods folder"
    Assert-True ($null -eq (Get-InstalledModManifest "real-car-logo-and-brand")) "a failed patch build is not recorded as installed"
    $tkDir = [IO.Path]::Combine($tmp, "truekeys-game")
    [void][IO.Directory]::CreateDirectory($tkDir)
    $tkZip = [IO.Path]::Combine($tmp, "truekeys-layout.zip")
    New-LayoutZip $tkZip @("truekeys-0.6.2/truekeys.exe", "truekeys-0.6.2/truekeys.dll", "truekeys-0.6.2/LICENSE.txt")
    [void](Install-ModArchiveOrFile $tkZip $tkDir "truekeys" "TrueKeys" "0.6.2" "unit" $false "" $true "truekeys.zip")
    Assert-True ([IO.File]::Exists([IO.Path]::Combine($tkDir, "truekeys.exe"))) "TrueKeys keeps the program the package ships"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine($tkDir, "truekeys.dll"))) "and its DLL"
    [void](Remove-InstalledModByManifest "truekeys")
    Sync-RebarManagedMods $nextExe
    Assert-True ([IO.File]::Exists([IO.Path]::Combine($nextDir, "scripts", "lib", "lx_market.luau"))) "the build gets Leonida Exchange's modules in scripts\lib"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine($nextDir, "scripts", "leonida_exchange.luau"))) "and its script in scripts"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine($nextDir, "plugins", "LeonidaExchange.asi"))) "and the plugin"
    [void](Remove-InstalledModByManifest "leonida-exchange")
    if ([IO.File]::Exists([IO.Path]::Combine($modsRootDir, "LeonidaViseVodka.dll"))) { [IO.File]::Delete([IO.Path]::Combine($modsRootDir, "LeonidaViseVodka.dll")) }
    Remove-Item -LiteralPath ([IO.Path]::Combine($modsRootDir, "LeonidaExchange")) -Recurse -Force -ErrorAction SilentlyContinue
    Sync-RebarManagedMods $nextExe
    Assert-False ([IO.File]::Exists([IO.Path]::Combine($nextDir, "scripts", "lib", "lx_market.luau"))) "removing the mod removes its copy in the build"
    # Saving in the config editor updates the build's copy at once.
    [void](Save-ModIniFile ([IO.Path]::Combine((Get-RebarPluginsStoreDir), "loose-mod.ini")) "Gear = 7" $nextExe)
    Assert-Equal "Gear = 7" ([IO.File]::ReadAllText([IO.Path]::Combine($nextDir, "plugins", "loose-mod.ini"))) "an .ini saved in the editor is mirrored into the build's plugins folder"
    [IO.File]::WriteAllText([IO.Path]::Combine((Get-RebarScriptsStoreDir), "tune.ini"), "A = 1")
    Sync-RebarManagedMods $nextExe
    [void](Save-ModIniFile ([IO.Path]::Combine((Get-RebarScriptsStoreDir), "tune.ini")) "A = 2" $nextExe)
    Assert-Equal "A = 2" ([IO.File]::ReadAllText([IO.Path]::Combine($nextDir, "scripts", "tune.ini"))) "an .ini in scripts is mirrored into the build's scripts folder"
    Assert-Equal "" (Copy-ModIniToBuild ([IO.Path]::Combine($nextDir, "plugins", "loose-mod.ini")) $nextExe) "a file already inside the build is left alone"
    [IO.File]::Delete([IO.Path]::Combine((Get-RebarScriptsStoreDir), "tune.ini"))
    # Removing a mod from Rebar\mods removes the copy; a file the user adds to the build is taken into Rebar\mods.
    [IO.File]::Delete([IO.Path]::Combine((Get-RebarPluginsStoreDir), "loose-mod.asi"))
    [IO.File]::Delete([IO.Path]::Combine((Get-RebarPluginsStoreDir), "loose-mod.ini"))
    [IO.File]::Delete([IO.Path]::Combine($modsRootDir, "plain-mod.dll"))
    if ([IO.Directory]::Exists([IO.Path]::Combine($modsRootDir, "plain-mod"))) { Remove-Item -LiteralPath ([IO.Path]::Combine($modsRootDir, "plain-mod")) -Recurse -Force }
    [IO.File]::Delete([IO.Path]::Combine($modsRootDir, "other.ini"))
    [IO.File]::Delete([IO.Path]::Combine((Get-RebarPluginsStoreDir), "community-hook.asi"))
    [IO.File]::WriteAllText([IO.Path]::Combine($nextDir, "plugins", "added-in-build.asi"), "asi")
    Sync-RebarManagedMods $nextExe
    Assert-False ([IO.File]::Exists([IO.Path]::Combine($nextDir, "plugins", "loose-mod.asi"))) "a mod removed from Rebar\mods is removed from the build"
    Assert-False ([IO.File]::Exists([IO.Path]::Combine($nextDir, "plain-mod.dll"))) "a removed .dll mod is removed from the build"
    Assert-False ([IO.File]::Exists([IO.Path]::Combine($nextDir, "plain-mod", "patch.carpatch"))) "and so is the folder that belonged to it"
    Assert-True ([IO.File]::Exists($nextExe)) "removing a mod leaves rebar.exe in the build"
    Assert-False ([IO.File]::Exists([IO.Path]::Combine($nextDir, "plugins", "community-hook.asi"))) "a removed plugin is removed from the build too"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarPluginsStoreDir), "added-in-build.asi"))) "a plugin added in the build folder lands in Rebar\mods"
    [IO.File]::WriteAllText([IO.Path]::Combine((Get-RebarPluginsStoreDir), "community-hook.asi"), "asi")
    Sync-RebarManagedMods $nextExe
    # A build folder from before (real copies, no record) keeps what only it had.
    $oldDir = [IO.Path]::Combine($tmp, "keep-old")
    [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($oldDir, "plugins"))
    [IO.File]::WriteAllText([IO.Path]::Combine($oldDir, "rebar.exe"), "rebar")
    [IO.File]::WriteAllText([IO.Path]::Combine($oldDir, "plugins", "only-in-old-build.asi"), "asi")
    Sync-RebarManagedMods ([IO.Path]::Combine($oldDir, "rebar.exe"))
    Assert-True ([IO.File]::Exists([IO.Path]::Combine((Get-RebarPluginsStoreDir), "only-in-old-build.asi"))) "a file only the old copy had is kept in Rebar\mods"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine($oldDir, "plugins", "community-hook.asi"))) "and the old folder receives the current plugins"
    foreach ($d in @($oldDir, $nextDir, $linkDir)) {
        foreach ($sub in @("plugins", "profiles", "scripts")) { [void](Remove-NtfsJunction ([IO.Path]::Combine($d, $sub))) }
    }
    $nextApp = @{ Settings = [pscustomobject]@{ Exe = $nextExe } }
    $nextPage = @(Get-InstalledModsPageEntries $nextApp | ForEach-Object { [string]$_.Name })
    Assert-True ($nextPage -contains "VISE Plugin Loader") "Installed Mods still lists VISE on the new build"
    Assert-False ($nextPage -contains "vise-luau.asi") "VISE plugin files stay hidden on the new build"
    Assert-True ($nextPage -contains "community-hook.asi") "a user plugin stays listed on the new build"

    $lockSrc = [IO.Path]::Combine($tmp, "lock-src.dll")
    $lockDest = [IO.Path]::Combine($tmp, "lock-dest.dll")
    [IO.File]::WriteAllText($lockSrc, "vise-lock")
    [IO.File]::WriteAllText($lockDest, "vise-lock")
    $lock = [IO.File]::Open($lockDest, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::None)
    try {
        Assert-True (Copy-RebarModFile $lockSrc $lockDest) "a locked VISE file that is already in place does not fail the install"
    } finally { $lock.Dispose() }
} finally {
    if ($null -eq $prevRpcHome) { Remove-Item Env:REBAR_GTA6_RPC_HOME -ErrorAction SilentlyContinue } else { $env:REBAR_GTA6_RPC_HOME = $prevRpcHome }
    if ($null -eq $prevRpcStart) { Remove-Item Env:REBAR_GTA6_RPC_STARTUP -ErrorAction SilentlyContinue } else { $env:REBAR_GTA6_RPC_STARTUP = $prevRpcStart }
}

} finally {
    if ($null -eq $script:PrevModLauncherHome -or [string]$script:PrevModLauncherHome -eq "") { Remove-Item Env:REBAR_LAUNCHER_HOME -ErrorAction SilentlyContinue }
    else { $env:REBAR_LAUNCHER_HOME = $script:PrevModLauncherHome }
}
