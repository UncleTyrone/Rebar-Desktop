# tests/OwnedPack.Tests.ps1: owned add-on toggles compose into REBAR_OWNED at launch.

$folders = [ordered]@{ Root = "C:\R"; GameDir = "D:\G"; SourceDir = ""; FidelityFxDir = ""; DataDir = "C:\D"; CacheDir = "C:\C" }
$s = New-RebarSettings
Set-SwitchValue $s "REBAR_OWNED_PACK_ULTIMATE" "1"
Set-SwitchValue $s "REBAR_OWNED_PACK_VICE_CITY" "on"
$env = Get-GameEnvironment $s $folders
Assert-True ($env.Contains("REBAR_OWNED")) "both pack toggles set REBAR_OWNED"
Assert-Equal "9PN4LLBR8RCH,9PLVSSH8849X" ([string]$env["REBAR_OWNED"]) "store ids are comma-joined"
Assert-False ($env.Contains("REBAR_OWNED_PACK_ULTIMATE")) "launcher-only rows are not sent to the game"

$s2 = New-RebarSettings
Set-SwitchValue $s2 "REBAR_OWNED" "9PN4LLBR8RCH"
Assert-Equal "1" (Get-SwitchValue $s2 "REBAR_OWNED_PACK_ULTIMATE") "REBAR_OWNED alone marks Ultimate as on in Game Settings"
Assert-Equal "0" (Get-SwitchValue $s2 "REBAR_OWNED_PACK_VICE_CITY") "a missing pack is off"

$s3 = New-RebarSettings
$rows = @(Get-GameSettingRows)
Assert-True (@($rows | Where-Object { $_.key -ceq "REBAR_SUBRENDER_WORKERS" }).Count -eq 1) "Game Settings shows subrender workers"
Assert-True (@($rows | Where-Object { $_.key -ceq "REBAR_DSTORAGE_CACHE_GB" }).Count -eq 1) "Game Settings shows DirectStorage cache cap"
Assert-True (@($rows | Where-Object { $_.key -ceq "REBAR_OWNED_PACK_ULTIMATE" }).Count -eq 1) "Game Settings shows Ultimate pack toggle"
$specs = Get-SwitchChoiceSpec
Assert-True ($specs.Contains("REBAR_SUBRENDER_WORKERS")) "subrender workers has choice spec"

Set-SwitchValue $s3 "--card-budget" "6144"
Assert-True ((Get-GameArguments $s3 $folders) -match '--card-budget 6144 -- -skipToIIS$') "card-budget is a run flag like stream-budget"