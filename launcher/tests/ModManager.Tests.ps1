# tests/ModManager.Tests.ps1: PE64 guard, zip-slip/proxy blocklist, curated catalog, PortWatch parser,
# manifest install/uninstall, TrueKeys bindings.ini toggle, and inline .ini editor.

# Security guards
Assert-True (Test-SafeZipEntryName "mods/example.dll" $false) "normal dll allowed"
Assert-False (Test-SafeZipEntryName "../escape.dll" $false) "zip-slip .. blocked"
Assert-False (Test-SafeZipEntryName "C:\evil.dll" $false) "drive-rooted path blocked"
Assert-False (Test-SafeZipEntryName "d3d12.dll" $false) "system proxy d3d12.dll blocked"
Assert-False (Test-SafeZipEntryName "version.dll" $false) "system proxy version.dll blocked"
Assert-False (Test-SafeZipEntryName "xinput1_4.dll" $false) "xinput1_4.dll blocked unless VISE allowlist"
Assert-True (Test-SafeZipEntryName "xinput1_4.dll" $true) "xinput1_4.dll allowed for VISE prerequisite"

# PE64 header check (synthetic minimal PE64 vs non-PE file)
$tmp = New-TempDir "modmgr"
$badDll = [IO.Path]::Combine($tmp, "bad.dll")
[IO.File]::WriteAllText($badDll, "not a dll")
Assert-False (Test-Pe64Binary $badDll) "plain text file rejected by PE64 check"

$goodDll = [IO.Path]::Combine($tmp, "good.dll")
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

# Curated 11 pure-vodka mods
$curated = @(Get-CuratedModsCatalog)
Assert-Equal 11 $curated.Count "all 11 curated pure-vodka mods present"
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

# Visual INI structured parser & round-trip writer
$iniRaw = "; Top comment`r`n[General]`r`nEnabled = true`r`nHotKey = F4 ; toggle menu`r`n"
$parsedIni = ConvertFrom-IniStructure $iniRaw
$pairs = @($parsedIni.Lines | Where-Object { $_.Kind -eq "pair" })
Assert-Equal 2 $pairs.Count "2 key/value settings parsed from INI"
Assert-True (Test-IniBooleanSetting "Enabled" "true").IsBool "boolean INI setting detected"
$pairs[0].Value = "false"
$rebuiltIni = ConvertTo-IniText $parsedIni
Assert-True ($rebuiltIni -match 'Enabled = false') "edited value written cleanly"
Assert-True ($rebuiltIni -match '; toggle menu') "inline comment preserved on save"

# Inline .ini save helper
$iniPath = [IO.Path]::Combine($tmp, "test.ini")
[void](Save-ModIniFile $iniPath "[Settings]`r`nKey=Val`r`n")
Assert-True ([IO.File]::Exists($iniPath)) "Save-ModIniFile writes .ini file"
