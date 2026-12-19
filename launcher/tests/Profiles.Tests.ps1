# tests/Profiles.Tests.ps1: Named & shareable settings profiles with machine-local / DLC isolation.

$dir = New-TempDir "profiles-test"
$storePath = Join-Path $dir "rebar-profiles.json"

# 1. Default store initializes cleanly
$store = Read-NamedProfiles $storePath
Assert-Equal "Default" $store.active "Default profile is active initially"
Assert-True $store.profiles.Contains("Default") "Default profile exists"

# 2. Create, rename, persist, reload
$s = New-RebarSettings
$s.Console = "series-x"
Set-SwitchValue $s "REBAR_RESOLUTION" "2160p"
Set-SwitchValue $s "REBAR_OWNED" "1"
Set-SwitchValue $s "REBAR_GAME_LANGUAGE" "es-mx"
$snap = Get-ProfileSnapshotFromSettings $s @{ neural_rendering = "on" }
Assert-True (-not $snap.overrides.Contains("REBAR_OWNED")) "snapshot excludes machine-local/DLC REBAR_OWNED"
Assert-True (-not $snap.overrides.Contains("REBAR_GAME_LANGUAGE")) "snapshot excludes REBAR_GAME_LANGUAGE"
Assert-Equal "2160p" $snap.overrides["REBAR_RESOLUTION"] "snapshot captures graphics switches"
Assert-Equal "on" $snap.ini["neural_rendering"] "snapshot captures settings.ini values"

$created = New-NamedProfile $store "4K Showcase" $snap
Assert-Equal "4K Showcase" $created "New-NamedProfile returns created name"
Assert-Equal "4K Showcase" $store.active "newly created profile becomes active"

$renamed = Rename-NamedProfile $store "4K Showcase" "4K DLSS5"
Assert-Equal "4K DLSS5" $renamed "Rename-NamedProfile returns new name"
Assert-Equal "4K DLSS5" $store.active "active profile follows rename"
Save-NamedProfiles $store $storePath
$reloaded = Read-NamedProfiles $storePath
Assert-Equal "4K DLSS5" $reloaded.active "active profile survives save/reload"
Assert-True $reloaded.profiles.Contains("4K DLSS5") "renamed profile survives save/reload"

# 3. Export / Import JSON + machine-local / DLC preservation on apply
$expPath = Join-Path $dir "shared.rebar-profile.json"
[void](Export-NamedProfileJson "4K DLSS5" $snap $expPath)
$imp = Import-NamedProfileJson $expPath
Assert-Equal "4K DLSS5" $imp.Name "imported profile preserves name"

$target = New-RebarSettings
$target.Console = "series-s"
Set-SwitchValue $target "REBAR_OWNED" "1"
Set-SwitchValue $target "REBAR_OWNED_PACK_ULTIMATE" "1"
Set-SwitchValue $target "REBAR_GAME_LANGUAGE" "fr-fr"
Set-SwitchValue $target "REBAR_NO_MODS" "1"
$iniBack = Apply-ProfileSnapshotToSettings $target $imp.Snapshot
Assert-Equal "series-x" $target.Console "applying profile updates console"
Assert-Equal "2160p" (Get-SwitchValue $target "REBAR_RESOLUTION") "applying profile updates graphics switches"
Assert-Equal "on" $iniBack["neural_rendering"] "applying profile returns ini updates"
Assert-Equal "9PN4LLBR8RCH" (Get-SwitchValue $target "REBAR_OWNED") "machine-local REBAR_OWNED is never overwritten"
Assert-Equal "1" (Get-SwitchValue $target "REBAR_OWNED_PACK_ULTIMATE") "DLC pack flag is never overwritten"
Assert-Equal "fr-fr" (Get-SwitchValue $target "REBAR_GAME_LANGUAGE") "language is never overwritten"
Assert-Equal "1" (Get-SwitchValue $target "REBAR_NO_MODS") "REBAR_NO_MODS is never overwritten"

# 4. Default cannot be renamed or deleted; user profile can be deleted
$threw = $false
try { Rename-NamedProfile $reloaded "Default" "Nope" } catch { $threw = $true }
Assert-True $threw "Default cannot be renamed"
$threw = $false
try { Remove-NamedProfile $reloaded "Default" } catch { $threw = $true }
Assert-True $threw "Default cannot be deleted"
Remove-NamedProfile $reloaded "4K DLSS5"
Assert-Equal "Default" $reloaded.active "deleting active profile falls back to Default"

# 5. Import names the profile from JSON and reports a bad console value
$namedPath = Join-Path $dir "named.rebar-profile.json"
[IO.File]::WriteAllText($namedPath, '{"name":"From JSON","console":"series-s","overrides":{}}')
$named = Import-NamedProfileJson $namedPath
Assert-Equal "From JSON" $named.Name "import uses the JSON name field"
$badPath = Join-Path $dir "bad.rebar-profile.json"
[IO.File]::WriteAllText($badPath, '{"name":"Bad","console":"ps5","overrides":{}}')
$badThrew = $false
$badMsg = ""
try { [void](Import-NamedProfileJson $badPath) } catch { $badThrew = $true; $badMsg = [string]$_.Exception.Message }
Assert-True $badThrew "an unknown console is refused"
Assert-True ($badMsg -match "console") "the refusal names the console field"
$proPath = Join-Path $dir "pro.rebar-profile.json"
[IO.File]::WriteAllText($proPath, '{"name":"Pro","console":"ps5-pro","overrides":{}}')
$proImp = Import-NamedProfileJson $proPath
Assert-Equal "ps5-pro" ([string]$proImp.Snapshot.console) "import accepts PS5 Pro as a launcher console quality"
