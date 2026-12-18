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

# Inline .ini save helper
$iniPath = [IO.Path]::Combine($tmp, "test.ini")
[void](Save-ModIniFile $iniPath "[Settings]`r`nKey=Val`r`n")
Assert-True ([IO.File]::Exists($iniPath)) "Save-ModIniFile writes .ini file"
