# tests/Settings.Tests.ps1: the settings model. A profile (a larp .bat) is the recommendation; the
# launcher keeps only the user's differences from it (Overrides, Unset) and rebuilds the effective
# switch list from the profile as it is now. Also the launch environment and arguments, the checks,
# the Game page rows and the choice of a profile for this PC. Temp files only.

$ref = Get-Reference
$fdir = New-TempDir "settings [s]"
$folders = [ordered]@{ Root = (Join-Path $fdir "Rebar"); GameDir = (Join-Path $fdir "Game Files"); SourceDir = ""; FidelityFxDir = ""; DataDir = (Join-Path $fdir "Rebar\data"); CacheDir = (Join-Path $fdir "Rebar\cache") }
[void][IO.Directory]::CreateDirectory($folders.Root)
$oldHome = $env:REBAR_LAUNCHER_HOME
$env:REBAR_LAUNCHER_HOME = Join-Path $fdir "nohome"   # no %LOCALAPPDATA%\rebar\dlss of this PC
try {

# ---------------------------------------------------------------- defaults

$s = New-RebarSettings
Assert-Equal (Get-DefaultPresetName) ([string]$s.Preset) "the default profile is chosen"
Assert-Equal "series-s" ([string]$s.Console) "its console is the profile's own"
$kbm = Get-ReferenceProfile $ref $s.Preset
$ownRec = @(@((Get-LauncherRecommendations).Keys) | Where-Object { -not $kbm.Env.Contains($_) }).Count
Assert-Equal (@($kbm.Env.Keys).Count + $ownRec) @($s.Switches).Count "the switch list starts as the profile's set lines and the launcher's own recommendations"
Assert-Equal "1000" (Get-SwitchValue $s "REBAR_FRAME_RATE") "the launcher recommends no frame-rate cap (1000)"
Assert-False (Test-PresetModified $s) "which is part of the recommendation, not a change"

# recommendations for this PC (Get-SystemRecommendations): by GPU, RAM and logical processors
$recOf = { param($f) $m = @{}; foreach ($r in @(Get-SystemRecommendations $f)) { $m[[string]$r.Key] = [string]$r.Value }; $m }
$big = & $recOf ([pscustomobject]@{ Gpu = "NVIDIA GeForce RTX 5080"; VramGb = 15.9; RamGb = 61.7; Cores = 16 })
Assert-Equal "full" $big["REBAR_PRELOAD_THREADS"] "16 threads and 62 GB: shaders compile on every processor (full)"
Assert-True ($big["REBAR_UPSCALER"] -eq "dlss" -and $big["REBAR_FRAME_GENERATOR"] -eq "dlss" -and $big["REBAR_FRAME_GENERATION"] -eq "4x") "an RTX 50 card: DLSS upscaling and 4x DLSS frame generation"
Assert-Equal "1000" $big["REBAR_FRAME_RATE"] "and no frame-rate cap"
$ada = & $recOf ([pscustomobject]@{ Gpu = "NVIDIA GeForce RTX 4070"; VramGb = 12; RamGb = 31.9; Cores = 32 })
Assert-Equal "2x" $ada["REBAR_FRAME_GENERATION"] "an RTX 40 card: 2x"
Assert-False ($big.ContainsKey("REBAR_FG_BACKEND") -or $big.ContainsKey("REBAR_SL_BUFFERS")) "an RTX 50 card: vodka handles Streamline backend & buffers by default"
Assert-False ($ada.ContainsKey("REBAR_FG_BACKEND")) "an RTX 40 card too"
Assert-False ((Get-LauncherRecommendations ([pscustomobject]@{ Gpu = "NVIDIA GeForce GTX 1080"; VramGb = 8; RamGb = 12; Cores = 8 })).Contains("REBAR_SL_BUFFERS")) "REBAR_SL_BUFFERS stays unset at vodka default on any PC"
Assert-False ($ada.ContainsKey("REBAR_PRELOAD_THREADS")) "32 threads under 32 GB: not enough memory for full, the profile's count stays"
$old = & $recOf ([pscustomobject]@{ Gpu = "NVIDIA GeForce GTX 1080"; VramGb = 8; RamGb = 12; Cores = 8 })
Assert-True (-not $old.ContainsKey("REBAR_UPSCALER") -and -not $old.ContainsKey("REBAR_FRAME_GENERATION") -and -not $old.ContainsKey("REBAR_FG_BACKEND")) "a GTX card: no DLSS or Streamline recommended"
Assert-Equal "medium" $old["REBAR_PRELOAD_THREADS"] "under 16 GB of RAM: medium"
$amd = & $recOf ([pscustomobject]@{ Gpu = "AMD Radeon RX 7900 XTX"; VramGb = 24; RamGb = 32 })
Assert-True ($amd["REBAR_UPSCALER"] -eq "fsr" -and -not $amd.ContainsKey("REBAR_PRELOAD_THREADS")) "an AMD card: FSR; no processor count known, no thread recommendation"
$saved = Get-Variable -Name RebarHardwareFacts -Scope Global -ValueOnly -ErrorAction SilentlyContinue
$Global:RebarHardwareFacts = [pscustomobject]@{ Gpu = "NVIDIA GeForce RTX 5080"; VramGb = 15.9; RamGb = 61.7; Cores = 16 }
$s2 = New-RebarSettings
Assert-Equal "full" (Get-SwitchValue $s2 "REBAR_PRELOAD_THREADS") "this PC's recommendation replaces the profile's preload threads (high)"
Assert-Equal "4x" (Get-SwitchValue $s2 "REBAR_FRAME_GENERATION") "and adds what the profile leaves out"
Assert-True ((Get-SwitchValue $s2 "REBAR_FRAME_GENERATOR") -eq "dlss" -and (Get-SwitchValue $s2 "REBAR_SL_BUFFERS") -eq "") "DLSS frame generator with vodka's default buffer count is this PC's default"
Assert-False (Test-PresetModified $s2) "without counting as a change of the user's"
Set-SwitchValue $s2 "REBAR_PRELOAD_THREADS" "low"
Assert-Equal "low" (Get-SwitchValue $s2 "REBAR_PRELOAD_THREADS") "what the user sets still wins"
$t = Get-RecommendationText (Get-Reference) $Global:RebarHardwareFacts "" 2048
Assert-True ($t.Details -match 'REBAR_PRELOAD_THREADS=full' -and $t.Details -match 'REBAR_FRAME_GENERATION=4x') "the recommendation dialog lists them with the reason"
$fgRec = @(Get-SystemRecommendations $Global:RebarHardwareFacts | Where-Object { $_.Key -eq "REBAR_FRAME_GENERATION" })[0]
Assert-True $fgRec.AtLeast "the frame generation multiplier is a floor"
foreach ($v in "4x", "5x", "6x", "6") { Assert-True (Test-SystemRecommendationMet $fgRec $v) "a floor of 4x is met by $v" }
foreach ($v in "", "off", "0", "2x", "3x", "2") { Assert-False (Test-SystemRecommendationMet $fgRec $v) "a floor of 4x is not met by '$v'" }
Assert-False (Test-SystemRecommendationMet ([pscustomobject]@{ Key = "REBAR_PRELOAD_THREADS"; Value = "full"; AtLeast = $false }) "high") "a plain recommendation is met only by its value"
$Global:RebarHardwareFacts = $saved
Assert-False (Test-PresetModified $s) "an untouched profile is not modified"
Assert-Equal 0 @(Get-SettingsProblems $s).Count "the defaults are launchable ($(@(Get-SettingsProblems $s) -join ' | '))"
Assert-False $s.KeepLogs "run logs start off"
Assert-False ([bool]$s.DiscordRpcEnabled) "Discord Rich Presence starts off until the mod or the fallback is chosen"
Assert-Equal "" ([string]$s.DiscordAppId) "the fallback application id is offered in the window, not written until it is chosen"
Assert-Equal (Get-LauncherDefaultsVersion) $s.DefaultsVersion "the defaults carry the launcher's defaults version"
Assert-True ($s.GuardOn -and $s.GuardGB -eq 0.6) "the memory guard is on at 0.6 GB"
Assert-True ([bool]$s.RememberWindowState) "the launcher remembers its window size by default, as vodka does"
Assert-True ([bool]$s.AutoRuntimes) "runtimes install automatically by default, as vodka does"
Assert-Equal "" ([string]$s.ShaderReplaceDir) "shader replacements start in the built-in folder"
Assert-Equal @("series-x", "series-s") @(Get-Consoles | Sort-Object -Descending) "the consoles come from the profiles' own run lines"

# ---------------------------------------------------------------- environment

$envs = Get-GameEnvironment $s $folders
Assert-Equal "warn" $envs["REBAR_LOG"] "with run logs off the log stays at warn"
Assert-Equal $folders.GameDir $envs["REBAR_GAME_DIR"] "REBAR_GAME_DIR is the game folder"
Assert-Equal $folders.CacheDir $envs["REBAR_CACHE_DIR"] "REBAR_CACHE_DIR is the cache folder"
Assert-Equal $folders.DataDir $envs["REBAR_DATA_DIR"] "REBAR_DATA_DIR is the data folder"
foreach ($k in @($kbm.Env.Keys)) {
    if ([string]$kbm.Env[$k] -match '%REBAR_') { continue }
    Assert-Equal ([string]$kbm.Env[$k]) ([string]$envs[$k]) "the profile's $k reaches the environment"
}
Assert-False $envs.Contains("REBAR_DLSS_PATH") "a profile path under the package that does not exist is left out (rebar.exe finds dlss\ beside itself)"
$dlss = Join-Path $folders.Root "bin\dlss"
[void][IO.Directory]::CreateDirectory($dlss)
Assert-Equal $dlss ([string](Get-GameEnvironment $s $folders)["REBAR_DLSS_PATH"]) "and set, resolved against the Rebar folder, when it exists"
$s.KeepLogs = $true; $s.LogLevel = "info"
Assert-Equal "info" ((Get-GameEnvironment $s $folders)["REBAR_LOG"]) "run logs on use the chosen log level"
$s.AdvancedLogging = $true
$adv = Get-GameEnvironment $s $folders
Assert-Equal "info,rebar=debug" $adv["REBAR_LOG"] "advanced logging is the docs' diagnostics filter"
Assert-Equal "1" $adv["REBAR_D3D12_DRED"] "and DRED on"
$s.KeepLogs = $false; $s.AdvancedLogging = $false; $s.LogLevel = "warn"
$s.ShowPanel = $true
Assert-Equal "1" ((Get-GameEnvironment $s $folders)["REBAR_PERF_OVERLAY"]) "the F9 panel option sets REBAR_PERF_OVERLAY"
$s.ShowPanel = $false
Assert-Equal "0" ([string](Get-GameEnvironment $s $folders)["REBAR_PERF_OVERLAY"]) "no overlay option: REBAR_PERF_OVERLAY=0 is said outright"
$s.FpsOverlay = $true
Assert-Equal "mini" ((Get-GameEnvironment $s $folders)["REBAR_PERF_OVERLAY"]) "the FPS overlay option starts the painted FPS line"
Assert-Equal "0" ((Get-GameEnvironment $s $folders)["REBAR_PANEL_SMALL_DETAIL"]) "with the rates alone (no frame time or 1% low)"
$s.ShowPanel = $true
Assert-Equal "1" ((Get-GameEnvironment $s $folders)["REBAR_PERF_OVERLAY"]) "with both on, the full F9 panel"
$s.ShowPanel = $false; $s.FpsOverlay = $false
$s.Player = "2"
Assert-Equal "$($folders.DataDir)-profile2" ((Get-GameEnvironment $s $folders)["REBAR_DATA_DIR"]) "player 2 gets its own data folder"
$s.Player = "1"
$folders2 = [ordered]@{}; foreach ($k in @($folders.Keys)) { $folders2[$k] = $folders[$k] }; $folders2.FidelityFxDir = "Q:\fsr"
Assert-Equal "Q:\fsr" ((Get-GameEnvironment $s $folders2)["REBAR_FSR_PATH"]) "the FSR folder of the settings sets REBAR_FSR_PATH"
Assert-True ((Get-LaunchEnvironmentText $s $folders) -match 'set "REBAR_CONTROLS=mnk"') "the environment can be shown as set lines"

# ---------------------------------------------------------------- arguments

$exe = Join-Path $folders.GameDir "game_scarlett_master.exe"
Assert-Equal "run ""$exe"" --console series-s --execute -- -skipToIIS" (Get-GameArguments $s $folders) "the arguments are the profile's own run line (run <game exe> --console series-s --execute)"
$s.Console = "series-x"
Assert-Equal "run ""$exe"" --console series-x --execute -- -skipToIIS" (Get-GameArguments $s $folders) "only the console is replaced by the user's choice"
Assert-True (Test-PresetModified $s) "a console different from the profile's is a modification"
$s.Console = "series-s"
Assert-Equal 'run "D:\Games\Game Files\game_scarlett_master.exe" --console series-s --execute -- -skipToIIS' (Get-GameArguments $s ([ordered]@{ Root = "C:\R"; GameDir = "D:\Games\Game Files"; SourceDir = ""; FidelityFxDir = ""; DataDir = ""; CacheDir = "" })) "a path with spaces is quoted"
Set-SwitchValue $s "--stream-budget" "2500"
Assert-True ((Get-GameArguments $s $folders).EndsWith("--execute --stream-budget 2500 -- -skipToIIS")) "a run flag with a value (documented in the CLI table) is added to the command line"
Assert-False ((Get-GameEnvironment $s $folders).Contains("--stream-budget")) "and is not an environment variable"
Set-SwitchValue $s "--stream-budget" ""
Assert-False ((Get-GameArguments $s $folders).Contains("--stream-budget")) "reverting it removes it"

# ---------------------------------------------------------------- the delta model

$s = New-RebarSettings
Set-SwitchValue $s "REBAR_MOUSE_CAMERA" "smooth"
Set-SwitchValue $s "REBAR_FIXTURE_ONLY_HERE" "1"
$d = Get-OverrideDelta $s
Assert-Equal @("REBAR_MOUSE_CAMERA", "REBAR_FIXTURE_ONLY_HERE") @($d.Overrides.Keys) "a changed and an added switch are the overrides"
Assert-Equal 0 @($d.Unset).Count "nothing is unset"
Assert-True (Test-PresetModified $s) "the profile shows as modified"
Assert-Equal 2 @(Get-CustomSwitchRows $s).Count "and names the rows picking another profile would drop"
Set-SwitchValue $s "REBAR_VEHICLE_AUTO_CENTER" ""
Assert-Equal "0" (Get-SwitchValue $s "REBAR_VEHICLE_AUTO_CENTER") "an empty value reverts to the recommendation"
# removing a recommended row is an Unset
$s.Switches = @($s.Switches | Where-Object { $_.Name -ne "REBAR_KEYBOARD_DRIVING" })
$d = Get-OverrideDelta $s
Assert-Equal @("REBAR_KEYBOARD_DRIVING") @($d.Unset) "removing a recommended row is recorded as unset"
$path = Join-Path $fdir "launcher-settings.json"
Save-RebarSettings $s $path
$json = [IO.File]::ReadAllText($path) | ConvertFrom-Json
Assert-Equal $s.Preset $json.Preset "the file holds the profile id"
Assert-Equal "smooth" $json.Overrides.REBAR_MOUSE_CAMERA "and the override"
Assert-Equal @("REBAR_KEYBOARD_DRIVING") @($json.Unset) "and the unset"
Assert-True ($null -eq $json.PSObject.Properties["Switches"]) "but not the effective list: that is rebuilt from the profile"
Assert-Equal "" ([string]$json.Console) "the console is empty when it is the profile's"
Assert-Equal (Get-LauncherDefaultsVersion) $json.DefaultsVersion "and it is stamped with the defaults version"
$back = Read-RebarSettings $path
Assert-True ($back.Source -eq "file" -and -not $back.Reset -and @($back.FellBack).Count -eq 0) "it reads back without a reset or a note"
Assert-Equal (Get-GameArguments $s $folders) (Get-GameArguments $back.Settings $folders) "the same command line"
Assert-Equal ((Get-GameEnvironment $s $folders) | ConvertTo-Json) ((Get-GameEnvironment $back.Settings $folders) | ConvertTo-Json) "and the same environment"
$s.Console = "series-s"
Save-RebarSettings $s $path
Assert-Equal "series-s" ([string](Read-RebarSettings $path).Settings.Console) "a console that is not the profile's is saved and read back"
Assert-Equal 0.9 ([double](New-RebarSettings).IntroMusicVolume) "the music volume defaults to 90%"
$s.IntroMusicVolume = 0.35
Save-RebarSettings $s $path
Assert-Equal 0.35 ([double](Read-RebarSettings $path).Settings.IntroMusicVolume) "the music volume is saved and read back"
$s.IntroMusicVolume = 0
Save-RebarSettings $s $path
$mute = Read-RebarSettings $path
Assert-True ([double]$mute.Settings.IntroMusicVolume -eq 0 -and @($mute.FellBack).Count -eq 0) "a volume of 0 (muted) is kept, not refused"

# switching profile gives that profile's recommendation as it is
Set-SettingsPreset $s "4-Play-SeriesS-Gamepad-Xbox"
Assert-Equal "series-s" ([string]$s.Console) "another profile brings its console"
Assert-False (Test-PresetModified $s) "and is not modified"
$sEnv = (Get-ReferenceProfile $ref "4-Play-SeriesS-Gamepad-Xbox").Env
Assert-Equal (@($sEnv.Keys).Count + @(@((Get-LauncherRecommendations).Keys) | Where-Object { -not $sEnv.Contains($_) }).Count) @($s.Switches).Count "and its own set lines, with the launcher's own recommendations"
Assert-Throws { Set-SettingsPreset $s "9-Not-A-Profile" } "an unknown profile is refused"

# ---------------------------------------------------------------- reading a bad or old file

[IO.File]::WriteAllText($path, '{ "Preset": "3-Play-SeriesX-KBM", "GuardGB": 99, "LogLevel": "shout", "Player": "9", "ShotEvery": "x", "IntroMusicVolume": 1.5, "Overrides": { "bad name": "1", "REBAR_OK_X": "2" }, "DefaultsVersion": 2 }')
$bad = Read-RebarSettings $path
Assert-Equal 0.6 ([double]$bad.Settings.GuardGB) "an out-of-range guard falls back to the default"
Assert-Equal "info" ([string]$bad.Settings.LogLevel) "an unknown log level falls back"
Assert-Equal "1" ([string]$bad.Settings.Player) "an unknown player falls back"
Assert-Equal 30 ([int]$bad.Settings.ShotEvery) "a wrong type falls back"
Assert-Equal 0.9 ([double]$bad.Settings.IntroMusicVolume) "a music volume above 100% falls back to the default"
Assert-Equal "2" (Get-SwitchValue $bad.Settings "REBAR_OK_X") "a valid override is kept"
Assert-Equal "" (Get-SwitchValue $bad.Settings "bad name") "an invalid override name is dropped"
Assert-True (@($bad.FellBack).Count -ge 6) "each fallback is reported ($(@($bad.FellBack).Count))"
[IO.File]::WriteAllText($path, "{ not json")
$broken = Read-RebarSettings $path
Assert-True ($broken.Settings.Preset -eq (Get-DefaultPresetName) -and @($broken.FellBack).Count -eq 1) "an unreadable file gives the defaults and says so"
# a file of another defaults version (every file of the old launcher): housekeeping kept, game choices reset, file backed up
$old = Join-Path $fdir "old-settings.json"
[IO.File]::WriteAllText($old, '{ "Preset": "Series S (low memory)", "Console": "series-s", "Switches": [ { "Name": "REBAR_OLD", "Value": "1" } ], "GuardGB": 2.5, "KeepLogs": true, "DefaultsVersion": 1 }')
$res = Read-RebarSettings $old
Assert-True $res.Reset "a file of an older defaults version is reset"
Assert-Equal (Get-DefaultPresetName) ([string]$res.Settings.Preset) "to the live default profile"
Assert-Equal "" (Get-SwitchValue $res.Settings "REBAR_OLD") "the old switch rows are gone"
Assert-True ($res.Settings.KeepLogs -and [double]$res.Settings.GuardGB -eq 2.5) "the launcher's own choices (run logs, guard) are kept"
Assert-True ($res.Backup -ne "" -and [IO.File]::Exists($res.Backup)) "the old file is kept as a backup"
$legacy = Join-Path $fdir "legacy-launcher-settings.json"
[IO.File]::WriteAllText($legacy, '{ "GuardGB": 3, "DefaultsVersion": 2 }')
$lg = Read-RebarSettings (Join-Path $fdir "missing.json") $legacy
Assert-True ($lg.Source -eq "legacy" -and [double]$lg.Settings.GuardGB -eq 3) "the old launcher-settings.json is read once when the new file is missing"
$discordOld = Join-Path $fdir "discord-old.json"
[IO.File]::WriteAllText($discordOld, '{ "DiscordRpcEnabled": false, "DiscordAppId": "", "DefaultsVersion": 2 }')
$discordRead = Read-RebarSettings $discordOld
Assert-False ([bool]$discordRead.Settings.DiscordRpcEnabled) "an empty saved Discord choice stays off"
Assert-Equal "" ([string]$discordRead.Settings.DiscordAppId) "and does not write the fallback id until it is chosen"
$discordCustom = Join-Path $fdir "discord-custom.json"
[IO.File]::WriteAllText($discordCustom, '{ "DiscordRpcEnabled": false, "DiscordAppId": "123456789012345678", "DefaultsVersion": 2 }')
$discordKept = Read-RebarSettings $discordCustom
Assert-False ([bool]$discordKept.Settings.DiscordRpcEnabled) "a saved Discord choice stays off when the user turned it off"
Assert-Equal "123456789012345678" ([string]$discordKept.Settings.DiscordAppId) "and keeps the application id the user set"

# ---------------------------------------------------------------- checks

function Test-Problem($mutate, [string]$Pattern, [string]$What) {
    $x = New-RebarSettings
    & $mutate $x
    $all = (@(Get-SettingsProblems $x)) -join " | "
    Assert-True ($all -match $Pattern) "$What ($all)"
}
Test-Problem { param($x) Set-SwitchValue $x "REBAR_GAME_DIR" "Q:\x" } 'cannot be set here' "a switch the launcher owns is refused"
Test-Problem { param($x) Set-SwitchValue $x "rebar_lower" "1" } 'not a switch name' "a bad switch name is refused"
Test-Problem { param($x) $x.Switches = @($x.Switches) + @(New-SwitchRow "REBAR_MOUSE_CAMERA" "x") } 'already set in row' "a repeated name is refused"
Test-Problem { param($x) $x.Switches = @($x.Switches) + @(New-SwitchRow "REBAR_NEEDS_VALUE" "") } 'has no value' "a switch without a value is refused"
Test-Problem { param($x) Set-SwitchValue $x "--no-such-flag" "1" } 'not a run flag' "an undocumented run flag is refused"
Test-Problem { param($x) Set-SwitchValue $x "--stream-budget" "lots" } 'number of MB' "a run flag with a bad number is refused"
Test-Problem { param($x) $x.Console = "ps5" } "Console 'ps5'" "a console that is not one of the profiles' is refused"
$pro = New-RebarSettings
$pro.Console = "ps5-pro"
Assert-True ((@(Get-SettingsProblems $pro) -join " | ") -notmatch "Console 'ps5-pro'") "PS5 Pro is a launcher console quality"
Assert-Equal "series-x" (Get-EngineConsole "ps5-pro") "PS5 Pro launches as Series X"
Test-Problem { param($x) $x.Preset = "9-None" } 'not one of the reference profiles' "an unknown profile is refused"
Test-Problem { param($x) $x.GuardGB = 99 } 'Memory guard' "a guard out of range is refused"
Assert-True (Test-SwitchName "REBAR_ABC_1" -and (Test-SwitchName "--stream-budget") -and -not (Test-SwitchName "REBAR_abc")) "switch names are REBAR_ capitals, or a --flag"

# ---------------------------------------------------------------- exports

$ex = New-RebarSettings
$ex.Exe = "Q:\Rebar\bin\rebar.exe"
$cmd = Export-LaunchScript $ex $folders (Join-Path $fdir "go.cmd") "cmd"
$body = [IO.File]::ReadAllText($cmd)
Assert-True ($body -match 'set "REBAR_CONTROLS=mnk"' -and $body -match 'rebar\.exe run ' -and $body -match '--console series-s --execute') "the .cmd carries the environment and the run line"
$ps1 = Export-LaunchScript $ex $folders (Join-Path $fdir "go.ps1") "ps1"
Assert-True (([IO.File]::ReadAllText($ps1)) -match '\$env:REBAR_CONTROLS = ''mnk''') "the .ps1 sets the environment too"
$srDir = Join-Path $fdir "my-shaders"
[void][IO.Directory]::CreateDirectory($srDir)
$srSet = New-RebarSettings
$srSet.ShaderReplaceDir = $srDir
$srEnv = Get-GameEnvironment $srSet $folders -NoRuntimes
Assert-Equal $srDir ([string]$srEnv["REBAR_SHADER_REPLACE"]) "a chosen shader replacements folder is passed as REBAR_SHADER_REPLACE"
Set-SwitchValue $srSet "REBAR_SHADER_REPLACE" "0"
Assert-Equal "0" ([string](Get-GameEnvironment $srSet $folders -NoRuntimes)["REBAR_SHADER_REPLACE"]) "Off still wins over a chosen folder"
$jsonPath = Join-Path $fdir "preset.json"
Set-SwitchValue $ex "REBAR_MOUSE_CAMERA" "smooth"
Export-SwitchPresetJson $ex $jsonPath
$exported = [IO.File]::ReadAllText($jsonPath) | ConvertFrom-Json
Assert-True ($exported.profile -eq $ex.Preset -and $exported.overrides.REBAR_MOUSE_CAMERA -eq "smooth" -and $null -eq $exported.overrides.PSObject.Properties["REBAR_CONTROLS"]) "an exported preset is the profile id and the differences only"

# ---------------------------------------------------------------- the Game page rows (from the catalog)

$rows = @(Get-GameSettingRows)
Assert-True ($rows.Count -ge 10) "the catalog gives Game page rows ($($rows.Count))"
Assert-True (@($rows | Where-Object { $_.values[0].value -ne "" }).Count -eq 0) "every row starts with a 'recommended / default' choice that sends nothing"
Assert-True (@($rows | Where-Object { (Get-ReservedSwitches).Contains([string]$_.key) }).Count -eq 0) "switches the launcher owns are not rows"
Assert-True (@($rows | Where-Object { @($_.values).Count -lt 2 }).Count -eq 0) "a row has at least one choice besides the default"
$dupes = @(foreach ($row in $rows) { $labels = @($row.values | ForEach-Object { [string]$_.label }); if (@($labels | Sort-Object -Unique).Count -ne $labels.Count) { $row.key } })
Assert-Equal "" ($dupes -join ",") "no row shows one meaning twice"
$spellings = @(foreach ($row in $rows) { foreach ($v in @($row.values)) { if (@("true", "false", "yes", "no") -contains ([string]$v.value).ToLowerInvariant() -or [string]$v.value -match '^REBAR_|#') { "$($row.key)=$($v.value)" } } })
Assert-Equal "" ($spellings -join ",") "no choice is a second spelling (true, no), a placeholder (#RRGGBB) or another switch's name"
Assert-Equal "" (@($rows | Where-Object { [string]$_.about -eq "" } | ForEach-Object { $_.key }) -join ",") "every row says what it does"
$dsRow = @($rows | Where-Object { $_.key -eq "REBAR_DS_TOUCHPAD" })[0]
Assert-Equal "auto,map,split,0" (@($dsRow.values | Select-Object -Skip 1 | ForEach-Object { $_.value }) -join ",") "the DualSense touchpad: each meaning once (on and 1 are auto, off is 0)"
Assert-Equal "auto" (Resolve-GameSettingChoice $dsRow "On") "a stored alias is read as the choice it means"
Assert-Equal "1" (Resolve-GameSettingChoice @($rows | Where-Object { $_.key -eq "REBAR_HDR" })[0] "1") "and a choice as itself"
Assert-True ($null -eq (Resolve-GameSettingChoice $dsRow "sideways")) "a value none of them means is not taken for one"
$pages = Get-GamePages
Assert-Equal @($pages.Keys) @(Get-GamePageOrder) "the pages are the document's sections that have rows"
Assert-True ($pages.Count -ge 3) "the pages are the document's sections that have rows ($(@($pages.Values) -join ', '))"
Assert-True ((Get-StemTiers)[0] -eq "all" -and (Get-StemTiers)[-1] -eq "other") "the grid's filter is all, the sections, other"
Assert-True ($null -ne (Get-StemInfo "REBAR_MOUSE_CAMERA") -and $null -eq (Get-StemInfo "REBAR_NOT_DOCUMENTED")) "a switch's catalog row is found, an undocumented one is not"
Assert-True ((Get-GameSettingsIniPath $folders).EndsWith("settings.ini")) "the in-game menu's file is named for the info box"

# Every documented switch that does something in a run is in a category; the new ones by name.
Assert-Equal "" (@($rows | Where-Object { $_.page -eq "other" } | ForEach-Object { $_.key }) -join ",") "no switch is left in Other"
$pageOfRow = @{}; foreach ($r in $rows) { $pageOfRow[[string]$r.key] = [string]$r.page }
Assert-Equal "workarounds" $pageOfRow["REBAR_WEATHER_FIX"] "the weather fix is under Fixes"
Assert-Equal "Off,On" (@(@($rows | Where-Object { $_.key -eq "REBAR_WEATHER_FIX" })[0].values | Select-Object -Skip 1 | ForEach-Object { $_.label }) -join ",") "and is off or on"
Assert-Equal "performance" $pageOfRow["REBAR_RESIDENCY_ALIAS_POOL"] "the render target priority is under Performance"
Assert-Equal "diagnostics" $pageOfRow["REBAR_STALL_S"] "the stall watcher is under Debug"
Assert-Equal "display" $pageOfRow["REBAR_HDR_PAPER_WHITE"] "HDR paper white is a Display row with the menu's choices"
Assert-Equal "workarounds" $pageOfRow["REBAR_AUDIO_ASYNC"] "the async audio threads are under Fixes"
Assert-False ($pageOfRow.ContainsKey("REBAR_HOST_NVIDIA") -or $pageOfRow.ContainsKey("REBAR_DXC_JOBS")) "switches that do nothing in a run (offline translation, the build) are not rows"

# ---------------------------------------------------------------- the in-game options (settings.ini)

$catalog = @(Get-GameSettingsCatalog)
Assert-True ($catalog.Count -ge 50) "GameSettings.json gives the in-game options ($($catalog.Count))"
$iniRows = @($rows | Where-Object { [string]$_.store -eq "ini" })
$noSwitch = @($catalog | Where-Object { $null -eq $_.env -or [string]$_.env -eq "" })
Assert-Equal $noSwitch.Count $iniRows.Count "every option no switch sets is a settings.ini row"
$switchKeys = @($catalog | Where-Object { $null -ne $_.env -and [string]$_.env -ne "" } | ForEach-Object { [string]$_.key })
Assert-True ($switchKeys -contains "first_person") "first_person has a switch"
Assert-Equal "" (@($iniRows | Where-Object { $switchKeys -contains [string]$_.iniKey } | ForEach-Object { $_.iniKey }) -join ",") "an option with a switch is the switch's row only"
$fov = @($iniRows | Where-Object { $_.iniKey -eq "first_person_fov" })
Assert-True ($fov.Count -eq 1 -and $fov[0].page -eq "picture" -and $fov[0].section -eq "picture" -and $fov[0].key -eq "ini:first_person_fov") "the field of view is a Picture row, in [picture]"
$nr = @($iniRows | Where-Object { $_.iniKey -eq "neural_rendering" })
$nrScale = @($iniRows | Where-Object { $_.iniKey -eq "neural_rendering_scale" })
Assert-True ($nr.Count -eq 1 -and $nr[0].page -eq "upscaling") "Neural Rendering is on Upscaling"
Assert-Equal "Neural Rendering" ([string]$nr[0].label) "the Upscaling row is named Neural Rendering"
Assert-True ($nrScale.Count -eq 1 -and $nrScale[0].page -eq "upscaling") "Neural Rendering resolution is on Upscaling"
Assert-Equal 0 @($iniRows | Where-Object { $_.page -eq "ingame-view" }).Count "every mapped in-game option vodka shows has left the leftover In-game page"
Assert-Equal "shaders" $pageOfRow["REBAR_SHADER_REPLACE"] "shader replacements are on Shaders"
Assert-Equal "0" (@(@($rows | Where-Object { $_.key -eq "REBAR_SHADER_REPLACE" })[0].values | Where-Object { [string]$_.value -eq "0" })[0].value) "shader replacements can be turned off"
Assert-Equal "Off,On" (@($nr[0].values | Select-Object -Skip 1 | ForEach-Object { $_.label }) -join ",") "Neural Rendering can be turned off or on"
Assert-Equal "100%,75%,50%,25%" (@($nrScale[0].values | Select-Object -Skip 1 | ForEach-Object { $_.value }) -join ",") "Neural Rendering resolution offers the F10 scales"
Assert-Equal "frame-generation" (@($iniRows | Where-Object { $_.iniKey -eq "frame_warp" })[0].page) "Frame Warp is on Frame gen"
Assert-Equal "display" (@($iniRows | Where-Object { $_.iniKey -eq "gamma" })[0].page) "Gamma is on Display"
Assert-Equal "controls" (@($iniRows | Where-Object { $_.iniKey -eq "left_stick_sensitivity" })[0].page) "stick sensitivity is on Controls"
Assert-Equal "workarounds" (@($iniRows | Where-Object { $_.iniKey -eq "rain_fix" })[0].page) "the F10 rain fix is on Fixes"
Assert-Equal "performance" $pageOfRow["--card-budget"] "the VRAM limit is on Performance"
Assert-Equal "performance" $pageOfRow["--stream-budget"] "the texture streaming budget is on Performance"
Assert-Equal "picture" $pageOfRow["REBAR_OVERLAY_OPACITY"] "overlay opacity is on Picture"
Assert-Equal "picture" $pageOfRow["REBAR_MENU_SCALE"] "settings menu size is on Picture"
Assert-Equal "picture" $pageOfRow["REBAR_PANEL_POSITION"] "overlay position is on Picture"
Assert-False ($pageOfRow.ContainsKey("REBAR_PANEL_OPACITY") -or $pageOfRow.ContainsKey("REBAR_PANEL_CORNER")) "overlay rows use the switches the game reads"
Assert-True (@($iniRows | Where-Object { $_.page -eq "ingame-quality" }).Count -ge 20 -and @($iniRows | Where-Object { $_.page -eq "ingame-quality" -and [string]$_.about -notmatch '^Untested' }).Count -eq 0) "the untested options are on In-game: quality, said to be untested"
Assert-Equal "Off,On" (@(@($iniRows | Where-Object { $_.iniKey -eq "motion_blur" })[0].values | Select-Object -Skip 1 | ForEach-Object { $_.label }) -join ",") "a switch option shows Off and On"
Assert-True ((Test-IniGamePage "ingame-view") -and -not (Test-IniGamePage "display")) "the in-game pages are known as settings.ini pages"
# The Quality page (about 80 rows) is split into topics; every other row has none.
$qRows = @($iniRows | Where-Object { $_.page -eq "ingame-quality" })
$topicIds = @((Get-GameTopics).Keys)
Assert-Equal 0 @($qRows | Where-Object { $topicIds -notcontains [string]$_.topic }).Count "every Quality row has a topic"
Assert-Equal 0 @(@(Get-GameSettingRows) | Where-Object { $_.page -ne "ingame-quality" -and [string](Get-CatalogProp $_ "topic" "") -ne "" }).Count "no other page has topics"
foreach ($t in $topicIds) {
    $n = @($qRows | Where-Object { [string]$_.topic -eq $t }).Count
    Assert-True ($n -ge 1 -and $n -le 25) "topic $t has rows, and not too many ($n)"
}
Assert-Equal "water" (Get-IniRowTopic "water_lighting_quality") "water options go to Water, before Light"
Assert-Equal "raytracing" (Get-IniRowTopic "rt_local_shadows") "ray-traced shadows go to Ray tracing, before Light"
Assert-Equal "texture-distance" (Get-IniRowTopic "texture_distance_far_1") "texture distances have their own topic"
Assert-Equal "general" (Get-IniRowTopic "desired_fps") "the rest is General"
$order2 = @(Get-GamePageOrder)
Assert-True ($order2.IndexOf("ingame-quality") -eq $order2.Count - 1) "Quality stays last"
Assert-True ((Get-GamePageBlurb "upscaling") -match 'settings\.ini') "Upscaling says Neural Rendering is saved with the in-game lines"
Assert-True ((Get-GamePageBlurb "ingame-quality") -match 'settings\.ini' -and (Get-GamePageBlurb "ingame-quality") -notmatch 'profile') "their lede says where they are saved"

$iniDir = New-TempDir "settings ini [s]"
$iniFile = [IO.Path]::Combine($iniDir, "sub", "settings.ini")
$sections = @{ fov_third_on_foot = "picture"; film_grain = "picture"; water_quality = "untested"; vignette = "picture" }
Assert-Equal 0 (@((Read-GameSettingsIni $iniFile).Keys).Count) "a missing settings.ini holds nothing"
Assert-Equal 0 (Save-GameSettingsIni $iniFile ([ordered]@{ vignette = "" }) $sections) "putting a key with no line back to default writes nothing"
Assert-False ([IO.File]::Exists($iniFile)) "and makes no file"
[void](Save-GameSettingsIni $iniFile ([ordered]@{ fov_third_on_foot = "100"; water_quality = "high" }) $sections)
$written = [IO.File]::ReadAllText($iniFile)
Assert-Equal "[picture]`nfov_third_on_foot = 100`n`n[untested]`nwater_quality = high`n" $written "a new file gets each line under its section, LF as rebar.exe writes"
Assert-False ([IO.File]::ReadAllBytes($iniFile)[0] -eq 0xEF) "without a byte order mark"
$f10 = "; made by the menu`n[picture]`nfov_third_on_foot = 90 ; chosen in F10`nfilm_grain = default`n[untested]`nwater_quality = low`n"
[IO.File]::WriteAllText($iniFile, $f10)
$read = Read-GameSettingsIni $iniFile
Assert-True ($read["fov_third_on_foot"] -eq "90" -and $read["film_grain"] -eq "" -and $read["water_quality"] -eq "low") "settings.ini is read: an inline comment left out, default read as unset"
[void](Save-GameSettingsIni $iniFile ([ordered]@{ fov_third_on_foot = "110"; film_grain = "off"; water_quality = ""; vignette = "on" }) $sections)
$after = [IO.File]::ReadAllText($iniFile)
Assert-Equal "; made by the menu`n[picture]`nfov_third_on_foot = 110 ; chosen in F10`nfilm_grain = off`nvignette = on`n[untested]`nwater_quality = default`n" $after "lines are replaced in place (inline comment kept), a new one goes at the end of its section, default is written as default"
$crlf = Set-GameSettingsIniText "[picture]`r`nvignette = on`r`n" ([ordered]@{ vignette = "off" }) $sections
Assert-Equal "[picture]`r`nvignette = off`r`n" $crlf "a CRLF file stays CRLF"
$twice = Set-GameSettingsIniText "[picture]`nvignette = on`nvignette = off`n" ([ordered]@{ vignette = "on" }) $sections
Assert-Equal "[picture]`nvignette = on`nvignette = on`n" $twice "a key on two lines: the last one, which rebar.exe reads, is changed"

# ---------------------------------------------------------------- which profile suits this PC

$big = [pscustomobject]@{ Gpu = "NVIDIA GeForce RTX 5080"; VramGb = 15.9; RamGb = 64.0 }
$mid = [pscustomobject]@{ Gpu = "NVIDIA GeForce RTX 4060"; VramGb = 8.0; RamGb = 16.0 }
$none = [pscustomobject]@{ Gpu = ""; VramGb = 0.0; RamGb = 0.0 }
Assert-Equal "3-Play-SeriesX-KBM" (Get-RecommendedProfile $ref $big "") "a 16 GB card suits Series X (a 16 GB card reports about 15.9)"
Assert-Equal "3-Play-SeriesS-KBM" (Get-RecommendedProfile $ref $mid "") "an 8 GB card suits Series S"
Assert-Equal "4-Play-SeriesS-Gamepad-Xbox" (Get-RecommendedProfile $ref $mid "4-Play-SeriesX-Gamepad-Xbox") "the input mode of the current profile is kept"
Assert-Equal "3-Play-SeriesX-KBM" (Get-RecommendedProfile $ref $none "") "an unknown card keeps Series X"
Assert-Equal 2048 (Get-RecommendedHeapChoice $ref 15.9).Mb "a 16 GB card gets the larger shader heap the helper .bat offers"
Assert-Equal 1024 (Get-RecommendedHeapChoice $ref 8).Mb "an 8 GB card the smaller"
$txt = Get-RecommendationText $ref $big "3-Play-SeriesX-KBM"
Assert-True ($txt.Message -match 'RTX 5080' -and $txt.Details -match '2048') "the recommendation names the card and, for NVIDIA, the shader heap (from the helper .bat)"
Assert-Equal 0 (ConvertFrom-NvProfileStatus "rebar.exe: in no profile, shader heap not set (the driver's 512 MiB)") "nv-profile: no profile is the driver's default heap"
Assert-Equal 2048 (ConvertFrom-NvProfileStatus "rebar.exe: profile `"Rebar (shader heap)`", shader heap 2048 MiB (0x80000000)`r`n") "nv-profile: a set heap is read in MiB"
Assert-Equal 0 (ConvertFrom-NvProfileStatus "rebar.exe: profile `"Some game`", shader heap not set (the driver's 512 MiB)") "nv-profile: a profile without the heap setting is the default"
Assert-Equal 1024 (ConvertFrom-NvProfileStatus "a.exe: profile `"x`", shader heap 2048 MiB (0x80000000)`nb.exe: profile `"y`", shader heap 1024 MiB (0x40000000)") "nv-profile: with several exes, the smallest heap counts"
Assert-Equal -1 (ConvertFrom-NvProfileStatus "Error: NVAPI not available") "nv-profile: anything else is unknown"
Assert-Equal -1 (Get-NvHeapMb "") "no build: the heap is unknown"
$low = Get-RecommendationText $ref $big "3-Play-SeriesX-KBM" 0
Assert-True ($low.NeedsHeap -and $low.Details -match 'raises the driver shader heap to 2048 MiB' -and $low.Details -match '512 MiB') "a default heap on NVIDIA: Use recommended raises it, and the details say so and what it is now"
$set = Get-RecommendationText $ref $big "3-Play-SeriesX-KBM" 2048
Assert-True (-not $set.NeedsHeap -and $set.Details -match 'already 2048 MiB') "a heap already at the recommended size is left alone"
Assert-True ($txt.NeedsHeap -and $txt.Details -match 'raises' -and $txt.Details -notmatch '\(now ') "an unknown heap on NVIDIA is still raised, without a 'now' it cannot know"
$amd = Get-RecommendationText $ref ([pscustomobject]@{ Gpu = "AMD Radeon RX 7900 XTX"; VramGb = 24.0; RamGb = 32.0 }) "3-Play-SeriesX-KBM" 0
Assert-True (-not $amd.NeedsHeap -and $amd.Details -notmatch 'heap') "no shader heap step off NVIDIA"
$opts = @(Get-ShaderHeapOptions $ref 15.9)
Assert-Equal "2048,1024,0" ((@($opts | ForEach-Object { $_.Mb })) -join ",") "the shader heap sizes: the .bat's, largest first, then the driver default"
Assert-True ($opts[0].Recommended -and $opts[0].Label -match 'recommended' -and -not $opts[1].Recommended) "a 16 GB card: 2048 MiB is marked recommended"
Assert-True ((@(Get-ShaderHeapOptions $ref 8) | Where-Object { $_.Recommended }).Mb -eq 1024) "an 8 GB card: 1024 MiB"
Assert-Equal "2048,1024,0" ((@(Get-ShaderHeapOptions ([pscustomobject]@{ HeapChoices = @() }) 16) | ForEach-Object { $_.Mb }) -join ",") "without the .bat the sizes nv-profile takes are still offered"
$recOpt = $opts[0]
$v = Get-ShaderHeapView "NVIDIA GeForce RTX 5080" 15.9 0 $recOpt $true
Assert-True ($v.Kind -eq "warn" -and $v.Now -match "default 512 MiB" -and $v.Now -match 'too small' -and $v.Recommended -match '2048 MiB' -and $v.Note -match '0x887A0005' -and $v.CanApply) "a default heap on a 16 GB NVIDIA card is shown as too small, with the crash it causes"
$v = Get-ShaderHeapView "NVIDIA GeForce RTX 5080" 15.9 2048 $recOpt $true
Assert-True ($v.Kind -eq "ok" -and $v.Now -match '^2048 MiB - OK') "a heap at the recommended size is OK"
$v = Get-ShaderHeapView "NVIDIA GeForce RTX 5080" 15.9 -1 $recOpt $true
Assert-True ($v.Kind -eq "info" -and $v.Now -match 'Could not read' -and $v.CanApply) "an unreadable heap can still be set"
$v = Get-ShaderHeapView "NVIDIA GeForce RTX 5080" 15.9 -1 $recOpt $false
Assert-True (-not $v.CanApply -and $v.Note -match 'Select a rebar.exe build') "without a build nothing can be read or set"
$hw = Get-ShaderHeapWarning "NVIDIA GeForce RTX 5080" 0 $recOpt
Assert-True ($hw.Title -eq "NVIDIA shader heap too small" -and $hw.Message -match 'default 512 MiB' -and $hw.Message -match '2048 MiB' -and $hw.Message -match 'Possible issues' -and $hw.Message -match '0x887A0005') "the shader heap warning: now, needed, what can happen"
Assert-True ($null -eq (Get-ShaderHeapWarning "NVIDIA GeForce RTX 5080" 2048 $recOpt)) "no warning at the recommended size"
Assert-True ($null -ne (Get-ShaderHeapWarning "NVIDIA GeForce RTX 5080" 1024 $recOpt)) "a smaller size of one's own is warned of"
Assert-True ($null -eq (Get-ShaderHeapWarning "NVIDIA GeForce RTX 5080" -1 $recOpt)) "nor when the heap cannot be read"
Assert-True ($null -eq (Get-ShaderHeapWarning "AMD Radeon RX 7900 XTX" 0 $recOpt)) "nor off NVIDIA"
$v = Get-ShaderHeapView "AMD Radeon RX 7900 XTX" 24 -1 $null $true
Assert-True (-not $v.CanApply -and $v.Now -match 'Not an NVIDIA card') "off NVIDIA there is nothing to set"
Assert-True ($null -eq (Get-RecommendedSettingsLead "1.2.3" "1.2.3") -and (Get-RecommendedSettingsLead "" "1.2.3") -match 'ready') "the question is asked once per version"
Assert-True ((Get-HwProbeText "") -match '^HW: ') "the hardware line is read"

# The PS5 Pro chip sets Ray Reconstruction where the launcher shows it (the REBAR_RR switch), never as a hidden settings.ini value.
$cs = New-RebarSettings
$ini = Get-ConsoleQualityIniChanges "series-x" "ps5-pro" @{} $true
Assert-Equal "default" ([string]$ini["ray_reconstruction"]) "PS5 Pro leaves no hidden ray_reconstruction in the ini"
$sw = Get-ConsoleQualitySwitchChanges "series-x" "ps5-pro" $cs $true
Assert-Equal "1" ([string]$sw["REBAR_RR"]) "PS5 Pro on NVIDIA turns the REBAR_RR switch on"
Assert-Equal 0 @((Get-ConsoleQualitySwitchChanges "series-x" "ps5-pro" $cs $false).Keys).Count "and not on another card"
Set-SwitchValue $cs "REBAR_RR" "1"
$sw = Get-ConsoleQualitySwitchChanges "ps5-pro" "series-x" $cs $true
Assert-True ($sw.Contains("REBAR_RR") -and [string]$sw["REBAR_RR"] -eq "") "leaving PS5 Pro turns it back off while it is still the chip's value"
Set-SwitchValue $cs "REBAR_RR" "0"
Assert-Equal 0 @((Get-ConsoleQualitySwitchChanges "ps5-pro" "series-x" $cs $true).Keys).Count "and leaves a value the user set off alone"
Assert-Equal 0 @((Get-ConsoleQualitySwitchChanges "ps5-pro" "ps5-pro" $cs $true).Keys).Count "no change of console, no change"

} finally { $env:REBAR_LAUNCHER_HOME = $oldHome }
