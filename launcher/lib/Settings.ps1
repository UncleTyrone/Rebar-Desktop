# lib/Settings.ps1: the launcher's settings model, layered on the live reference (Reference.ps1).
#
# A profile (a larp .bat file) is the recommendation. The launcher keeps only what the user changed
# against it:
#   Preset     the profile id (the .bat file's name without ".bat")
#   Console    the console the run uses ("" in the file = the profile's)
#   Overrides  name -> value: a switch (REBAR_*) or run flag (--name) set or changed by the user
#   Unset      names the profile recommends that the user removed
# In memory Settings.Switches is the effective list (recommendation + deltas) and Settings.Console
# the effective console; Save-RebarSettings writes the deltas and Read-RebarSettings rebuilds the
# effective list from the profile as it is NOW, so a changed larp recommendation reaches every user
# who did not override that switch. Functions only; ASCII only.

# ---------------------------------------------------------------- version, exe, folders

function ConvertFrom-RebarVersionStamp([string]$Raw) {
    # EMBED_STAMP / version.txt is `version` or `version+packhash`. Keep the full semver
    # (including -rc.N / -testN); drop only build metadata after '+'.
    $v = ([string]$Raw).Trim()
    if ($v -eq "") { return $null }
    $plus = $v.IndexOf('+')
    if ($plus -ge 0) { $v = $v.Substring(0, $plus).Trim() }
    if ($v -match '^\d+\.\d+') { return $v }
    $null
}

function Get-RebarVersion {
    # Rebar's version (status bar, logs bundle, run records). Preference: EMBED_STAMP.txt or version.txt written
    # into the launcher payload (rebar.exe's version), else the repository's Cargo.toml (running
    # from source), else 0.0.0.
    $roots = New-Object System.Collections.Generic.List[string]
    $here = $null
    try {
        $file = $MyInvocation.MyCommand.ScriptBlock.File
        if ($file) { $here = Split-Path -Parent $file }
    } catch { }
    if ($here) {
        [void]$roots.Add((Split-Path -Parent $here))   # launcher\
        [void]$roots.Add($here)                        # launcher\lib
    }
    if ($PSScriptRoot) { [void]$roots.Add($PSScriptRoot) }
    if ((Test-Path variable:script:RebarApp) -and $script:RebarApp -and $script:RebarApp.ContainsKey("AppRoot") -and [string]$script:RebarApp.AppRoot -ne "") {
        [void]$roots.Add([string]$script:RebarApp.AppRoot)
    }
    foreach ($root in $roots) {
        foreach ($name in @("EMBED_STAMP.txt", "version.txt")) {
            $stamp = [IO.Path]::Combine($root, $name)
            if ([IO.File]::Exists($stamp)) {
                $parsed = ConvertFrom-RebarVersionStamp ([IO.File]::ReadAllText($stamp))
                if ($null -ne $parsed) { return $parsed }
            }
        }
        foreach ($cargo in @(
                [IO.Path]::GetFullPath([IO.Path]::Combine($root, "..\apps\rebar\Cargo.toml")),
                [IO.Path]::Combine($root, "apps\rebar\Cargo.toml"),
                [IO.Path]::GetFullPath([IO.Path]::Combine($root, "..\Cargo.toml")),
                [IO.Path]::Combine($root, "Cargo.toml")
            )) {
            if (-not [IO.File]::Exists($cargo)) { continue }
            $text = [IO.File]::ReadAllText($cargo)
            $m = [regex]::Match($text, '(?ms)\[package\][^\[]*?^version\s*=\s*"([^"]+)"')
            if (-not $m.Success) { $m = [regex]::Match($text, '(?ms)\[workspace\.package\][^\[]*?^version\s*=\s*"([^"]+)"') }
            if (-not $m.Success) { $m = [regex]::Match($text, '(?m)^version\s*=\s*"([^"]+)"') }
            if ($m.Success) { return $m.Groups[1].Value }
        }
    }
    "0.0.0"
}

function Get-PortableHomeDir([string]$HintExe = "", [string]$AppRoot = "") {
    # Portable mode: if portable.txt sits beside rebar.exe or the launcher root, keep all
    # launcher data in <dir>\LauncherData\rebar instead of %LOCALAPPDATA%\rebar.
    $dirs = New-Object System.Collections.Generic.List[string]
    foreach ($cand in @($HintExe, [string]$env:REBAR_LAUNCHER_EXE, [string]$env:REBAR_BUILD_EXE)) {
        if ($cand -ne "" -and [IO.File]::Exists($cand)) {
            $d = [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($cand))
            if ($d -and -not $dirs.Contains($d)) { $dirs.Add($d) }
        }
    }
    if ($AppRoot -ne "" -and [IO.Directory]::Exists($AppRoot)) {
        $d = [IO.Path]::GetFullPath($AppRoot)
        if (-not $dirs.Contains($d)) { $dirs.Add($d) }
    }
    foreach ($d in $dirs) {
        if ([IO.File]::Exists([IO.Path]::Combine($d, "portable.txt"))) {
            return [IO.Path]::Combine($d, "LauncherData\rebar")
        }
    }
    ""
}

function Test-RebarPortableMode([string]$HintExe = "", [string]$AppRoot = "") {
    (Get-PortableHomeDir $HintExe $AppRoot) -ne ""
}

function Get-RebarHomeDir {
    # %LOCALAPPDATA%\rebar (or <dir>\LauncherData\rebar in portable.txt mode).
    # REBAR_LAUNCHER_HOME overrides it (the self-test points it at a temp folder).
    if ([string]$env:REBAR_LAUNCHER_HOME -ne "") { return [string]$env:REBAR_LAUNCHER_HOME }
    $portable = Get-PortableHomeDir
    if ($portable -ne "") { return $portable }
    [IO.Path]::Combine([Environment]::GetFolderPath("LocalApplicationData"), "rebar")
}

function Get-RebarModsRoot {
    # Durable managed mods: <Rebar folder>\mods (C:\Rebar\mods by default).
    # REBAR_MODS_ROOT overrides it so tests never write the real folder.
    if ([string]$env:REBAR_MODS_ROOT -ne "") {
        try { return [IO.Path]::GetFullPath([string]$env:REBAR_MODS_ROOT).TrimEnd('\') } catch { return [string]$env:REBAR_MODS_ROOT }
    }
    $root = "C:\Rebar"
    try {
        if (Get-Command -Name Get-RebarApp -CommandType Function -ErrorAction SilentlyContinue) {
            $app = Get-RebarApp
            if ($null -ne $app -and $null -ne $app.Folders -and [string]$app.Folders.Root -ne "") {
                $root = [string]$app.Folders.Root
            }
        }
    } catch { }
    if ($root -eq "C:\Rebar") {
        try {
            if (Get-Command -Name Get-LauncherDir -CommandType Function -ErrorAction SilentlyContinue) {
                $cfg = Get-DefaultFoldersConfigPath (Get-LauncherDir)
                if ([IO.File]::Exists($cfg)) {
                    $saved = Read-RebarFolders $cfg
                    if ($null -ne $saved -and [string]$saved.Folders.Root -ne "") { $root = [string]$saved.Folders.Root }
                }
            }
        } catch { }
    }
    [IO.Path]::Combine($root, "mods")
}

# VISE's files sit in the root, as they do beside rebar.exe. rebar.exe does not load them from here (mods.rs).
function Get-RebarViseStoreDir { Get-RebarModsRoot }
function Get-RebarPluginsStoreDir { [IO.Path]::Combine((Get-RebarModsRoot), "plugins") }
function Get-RebarScriptsStoreDir { [IO.Path]::Combine((Get-RebarModsRoot), "scripts") }
function Get-RebarProfilesStoreDir { [IO.Path]::Combine((Get-RebarModsRoot), "profiles") }

function Test-EmbeddedLauncherAppRoot([string]$AppRoot) {
    # True when AppRoot is the extract tree (%LOCALAPPDATA%\rebar\launcher), which rebar.exe
    # deletes and rewrites whenever the embedded payload changes.
    if ([string]$env:REBAR_EMBEDDED_LAUNCHER -eq "1") { return $true }
    if ([string]$AppRoot -eq "") { return $false }
    try {
        $homeLaunch = [IO.Path]::GetFullPath([IO.Path]::Combine((Get-RebarHomeDir), "launcher")).TrimEnd('\')
        $app = [IO.Path]::GetFullPath($AppRoot).TrimEnd('\')
        return [string]::Equals($homeLaunch, $app, [StringComparison]::OrdinalIgnoreCase)
    } catch { return $false }
}

function Get-DefaultFoldersConfigPath([string]$AppRoot) {
    # Durable rebar-folders.json: never under the extract tree (wiped on every rebuild).
    if (Test-EmbeddedLauncherAppRoot $AppRoot) { return [IO.Path]::Combine((Get-RebarHomeDir), "rebar-folders.json") }
    [IO.Path]::Combine($AppRoot, "rebar-folders.json")
}

function Resolve-RebarExe([string]$AppRoot = "", [string]$Explicit = "") {
    # The rebar.exe this launcher belongs to: -RebarExe (Explicit), REBAR_LAUNCHER_EXE (set by the
    # process that started the launcher), the old REBAR_BUILD_EXE, then a rebar.exe beside the
    # launcher or in its parent folders (also under bin\). "" when there is none.
    if ($AppRoot -eq "") { $AppRoot = Get-LauncherDir }
    foreach ($cand in @($Explicit, [string]$env:REBAR_LAUNCHER_EXE, [string]$env:REBAR_BUILD_EXE)) {
        if ($cand -ne "" -and [IO.File]::Exists($cand)) { return [IO.Path]::GetFullPath($cand) }
    }
    $dir = $AppRoot
    for ($i = 0; $i -lt 4 -and $dir -ne "" -and $null -ne $dir; $i++) {
        foreach ($rel in @("rebar.exe", "bin\rebar.exe")) {
            $p = [IO.Path]::Combine($dir, $rel)
            if ([IO.File]::Exists($p)) { return $p }
        }
        $dir = [IO.Path]::GetDirectoryName($dir)
    }
    ""
}

function Get-PackageRootForExe([string]$Exe) {
    # X for X\bin\rebar.exe (the runtime folder layout), else "".
    if ($Exe -eq "") { return "" }
    $dir = [IO.Path]::GetDirectoryName($Exe)
    if ($null -eq $dir -or -not [string]::Equals([IO.Path]::GetFileName($dir), "bin", [StringComparison]::OrdinalIgnoreCase)) { return "" }
    $parent = [IO.Path]::GetDirectoryName($dir)
    if ($null -eq $parent) { "" } else { $parent }
}

function Get-DefaultFolders {
    # [IO.Path]::Combine, not Join-Path, for every folder here: Join-Path throws when the drive is
    # not there, and a missing folder is a normal case.
    $root = Get-PackageRootForExe (Resolve-RebarExe)
    if ($root -eq "" -or -not (Test-FullFolderPath $root)) { $root = "C:\Rebar" }
    $game = [IO.Path]::Combine([Environment]::GetFolderPath("Desktop"), "Game Files")
    $file = [IO.Path]::Combine($root, "game-dir.txt")   # the runtime folder's own record of the game folder
    if ([IO.File]::Exists($file)) {
        try {
            $line = Format-FolderPath (([IO.File]::ReadAllLines($file) | Select-Object -First 1))
            if (Test-FullFolderPath $line) { $game = $line }
        } catch { }
    }
    $folders = [ordered]@{ Root = $root; GameDir = $game; SourceDir = ""; FidelityFxDir = ""; DataDir = ""; CacheDir = "" }
    Resolve-FolderDefaults $folders
}

function Resolve-FolderDefaults($Folders) {
    # An empty DataDir or CacheDir is <Root>\data or <Root>\cache, as the larp launchers set them.
    if ([string]$Folders.DataDir -eq "") { $Folders.DataDir = [IO.Path]::Combine($Folders.Root, "data") }
    if ([string]$Folders.CacheDir -eq "") { $Folders.CacheDir = [IO.Path]::Combine($Folders.Root, "cache") }
    $Folders
}

function Get-FolderProblems($Folders) {
    # Every reason the folders cannot be used, as plain sentences; empty when they are fine.
    # SourceDir and FidelityFxDir may be empty (they are optional).
    $problems = New-Object System.Collections.Generic.List[string]
    $labels = @{ Root = "Rebar folder"; GameDir = "Game folder"; SourceDir = "Source folder"; FidelityFxDir = "FSR folder"; DataDir = "Data folder"; CacheDir = "Cache folder" }
    foreach ($key in Get-FolderKeys) {
        $value = [string]$Folders[$key]
        if ($value -eq "" -and $key -in "SourceDir", "FidelityFxDir") { continue }
        if (-not (Test-FullFolderPath $value)) { $problems.Add("$($labels[$key]) '$value' is not a full path on a drive (like C:\Rebar).") }
    }
    $problems
}

function Read-RebarFolders([string]$Path, [string]$LegacyPath = "") {
    # Never throws. Reads rebar-folders.json, or once an older launcher-folders.json when the new
    # file is missing. A missing or unusable value keeps its default. Returns Folders, Source
    # (file | legacy | defaults) and Notes (one sentence per value that fell back).
    $folders = Get-DefaultFolders
    $folders.DataDir = ""; $folders.CacheDir = ""
    $notes = New-Object System.Collections.Generic.List[string]
    $source = "defaults"
    $file = ""
    if ([IO.File]::Exists($Path)) { $file = $Path; $source = "file" }
    elseif ($LegacyPath -ne "" -and [IO.File]::Exists($LegacyPath)) { $file = $LegacyPath; $source = "legacy" }
    if ($file -ne "") {
        $saved = $null
        try { $saved = Read-JsonFile $file } catch { $notes.Add("Could not read $file ($($_.Exception.Message)); default folders used.") }
        if ($null -ne $saved) {
            foreach ($key in Get-FolderKeys) {
                $prop = $saved.PSObject.Properties[$key]
                if ($null -eq $prop -or $null -eq $prop.Value -or ([string]$prop.Value).Trim() -eq "") { continue }
                $value = Format-FolderPath ([string]$prop.Value)
                if (Test-FullFolderPath $value) { $folders[$key] = $value }
                else { $notes.Add("$key '$value' in $file is not a full path on a drive; the default is used.") }
            }
        }
    }
    [pscustomobject]@{ Folders = (Resolve-FolderDefaults $folders); Source = $source; Notes = $notes.ToArray() }
}

function Get-RebarPaths($Folders) {
    # The files and folders that follow from the configured folders. Creates nothing.
    [pscustomobject]@{
        BuildsDir          = [IO.Path]::Combine($Folders.Root, "builds")
        PackageExe         = [IO.Path]::Combine($Folders.Root, "bin", "rebar.exe")
        RunsDir            = [IO.Path]::Combine($Folders.Root, "runs")
        SettingsPath       = [IO.Path]::Combine($Folders.Root, "rebar-launcher-settings.json")
        LegacySettingsPath = [IO.Path]::Combine($Folders.Root, "launcher-settings.json")
        ConvertedSaveDir   = [IO.Path]::Combine($Folders.Root, "cgbj-save")
        SaveAsideDir       = [IO.Path]::Combine($Folders.Root, "save-aside")
        BackupsDir         = [IO.Path]::Combine($Folders.Root, "save-backups")
        OwnLock            = [IO.Path]::Combine($Folders.Root, "rebar.lock")
        GameExe            = [IO.Path]::Combine($Folders.GameDir, (Get-GameExeName))
        GameDirFile        = [IO.Path]::Combine($Folders.Root, "game-dir.txt")
    }
}

function Get-SuggestedLogsDir($Folders, $Settings = $null) {
    # Saved custom LogsDir when set, else <GameDir>\logs when GameDir exists, else <Root>\runs.
    if ($null -ne $Settings -and $Settings.Contains("LogsDir") -and [string]$Settings.LogsDir -ne "") { return [string]$Settings.LogsDir }
    if ($null -ne $Folders -and [string]$Folders.GameDir -ne "" -and [IO.Directory]::Exists([string]$Folders.GameDir)) {
        return [IO.Path]::Combine([string]$Folders.GameDir, "logs")
    }
    [IO.Path]::Combine([string]$Folders.Root, "runs")
}

function Get-RunsDir($Folders, $Settings = $null) {
    # Where run folders/logs are written and read: saved LogsDir when set, else <Root>\runs.
    if ($null -ne $Settings -and $Settings.Contains("LogsDir") -and [string]$Settings.LogsDir -ne "") { return [string]$Settings.LogsDir }
    (Get-RebarPaths $Folders).RunsDir
}

# ---------------------------------------------------------------- small lists

function Get-Consoles {
    # The --console values larp documents and its profiles use (live). Empty when no reference.
    @(Get-ConsoleChoices (Get-Reference))
}

function Get-LauncherConsoles {
    # Play-page console quality: Series S, Series X, and PS5 Pro (Series X plus the Pro detail set).
    @(@(Get-Consoles) + @("ps5-pro") | Select-Object -Unique)
}

function Get-EngineConsole([string]$Console) {
    # rebar.exe --console accepts series-s and series-x only. PS5 Pro launches as Series X.
    $c = ([string]$Console).Trim().ToLowerInvariant()
    if ($c -eq "ps5-pro") { return "series-x" }
    if ($c -eq "") { return "series-s" }
    $c
}

function Get-ProDetailIni {
    # vodka 0.8 PS5 Pro detail overrides, stored as Series X plus these settings.ini keys.
    [ordered]@{
        bvh_quality = "ultra"
        rt_directional_shadows = "low"
        rt_lod_light_shadows = "on"
        rt_dynamic_shadows = "on"
        global_illumination_quality = "high"
        reflection_quality = "high"
        mirror_quality = "high"
        directional_shadow_quality = "high"
        local_shadow_quality = "high"
        shadow_soft_shadows = "high"
        directional_screen_space_shadow_quality = "2"
        lighting_quality = "high"
        particle_quality = "high"
        subsurface_scatter_quality = "high"
        tessellation = "high"
        texture_quality = "high"
        volumetrics_quality = "medium"
        water_quality = "high"
        async_compute_enabled = "on"
        damage_models_enabled = "on"
        decal_quality = "high"
        decoration_resolution_shift = "0"
        deepsurface_quality = "high"
        fur_display_quality = "high"
        hair_gpu_memory_budget = "high"
        hair_simulation_quality = "high"
        texture_streaming_quality = "medium"
        ped_max_texture_quality = "high"
        ped_prop_max_texture_quality = "high"
        pom_quality = "high"
        shadow_alpha_shadow_quality = "high"
        shadow_alpha_tinted_shadows = "on"
        shadow_grass_shadows = "high"
        shadow_long_shadows = "on"
        shadow_particle_shadows = "on"
        tree_tessellation_enabled = "off"
        vehicle_max_texture_quality = "ultra"
        vehicle_hd_count = "2"
        volumetrics_lighting_quality = "medium"
        volumetrics_raymarch_resolution_unclamped = "on"
        water_lighting_quality = "high"
        water_simulation_quality = "high"
        water_surface_wave_sim_quality = "high"
        weapon_max_texture_quality = "medium"
        map_msaa = "on"
        vrs_enabled = "on"
        timecycle_quality = "medium"
    }
}

function Get-ConsoleQualityIniChanges([string]$Previous, [string]$Now, $IniValues, [bool]$Nvidia) {
    # Ini keys to write when the Play console chip changes to or from PS5 Pro.
    $prev = ([string]$Previous).Trim().ToLowerInvariant()
    $now = ([string]$Now).Trim().ToLowerInvariant()
    $changes = [ordered]@{}
    if ($prev -eq $now) { return $changes }
    $detail = Get-ProDetailIni
    if ($now -eq "ps5-pro") {
        foreach ($k in @($detail.Keys)) { $changes[$k] = [string]$detail[$k] }
        # Ray Reconstruction is the REBAR_RR switch (Get-ConsoleQualitySwitchChanges), never a hidden
        # settings.ini value: the game would show it on while the launcher shows it off. Clear any left.
        $changes["ray_reconstruction"] = "default"
        $changes["reflex"] = $(if ($Nvidia) { "boost" } else { "default" })
        return $changes
    }
    if ($prev -eq "ps5-pro") {
        foreach ($k in @($detail.Keys)) {
            $cur = if ($null -ne $IniValues -and $IniValues.ContainsKey($k)) { ([string]$IniValues[$k]).Trim().ToLowerInvariant() } else { "" }
            if ($cur -eq ([string]$detail[$k]).ToLowerInvariant()) { $changes[$k] = "default" }
        }
        foreach ($pair in @(@("reflex", $(if ($Nvidia) { "boost" } else { "default" })))) {
            $k = [string]$pair[0]; $want = [string]$pair[1]
            $cur = if ($null -ne $IniValues -and $IniValues.ContainsKey($k)) { ([string]$IniValues[$k]).Trim().ToLowerInvariant() } else { "" }
            if ($cur -eq $want) { $changes[$k] = "default" }
        }
    }
    $changes
}

function Get-ConsoleQualitySwitchChanges([string]$Previous, [string]$Now, $Settings, [bool]$Nvidia) {
    # Grid switches (name -> value, "" = back to the profile) to set when the Play console chip changes to
    # or from PS5 Pro: PS5 Pro turns Ray Reconstruction on for an NVIDIA card, where the launcher shows it,
    # and leaving PS5 Pro turns it off again only if it is still the value the chip set.
    $prev = ([string]$Previous).Trim().ToLowerInvariant()
    $now = ([string]$Now).Trim().ToLowerInvariant()
    $changes = [ordered]@{}
    if ($prev -eq $now) { return $changes }
    if ($now -eq "ps5-pro") {
        if ($Nvidia) { $changes["REBAR_RR"] = "1" }
    } elseif ($prev -eq "ps5-pro") {
        $cur = if ($null -ne $Settings) { (Get-SwitchValue $Settings "REBAR_RR").Trim().ToLowerInvariant() } else { "" }
        if ($cur -in @("1", "on", "true", "yes")) { $changes["REBAR_RR"] = "" }
    }
    $changes
}

function Get-Players { @("1", "2", "3", "4") }

function Get-LogLevels { @("warn", "info") }

function Get-SaveChoices {
    [ordered]@{
        keep  = "Keep current saves"
        reset = "Continue from the converted save (resets it first)"
    }
}

function Get-LauncherDefaultsVersion {
    # Bump when the launcher's own saved choices must be thrown away (a changed meaning of a field).
    # The live recommendation needs no bump: deltas follow it.
    2
}

function Get-DefaultDiscordAppId {
    # Rebar's own Discord application. Used only as the fallback when GTA VI Rich Presence is not installed.
    "1583976165687959585"
}

function Get-ReservedSwitches {
    # Names the grid may not set, because the launcher owns them.
    [ordered]@{
        REBAR_GAME_DIR     = "is the game folder (set in Settings, Folders)"
        REBAR_CACHE_DIR    = "is the cache folder (set in Settings, Folders)"
        REBAR_DATA_DIR     = "is the data folder (set in Settings, Folders or Player)"
        REBAR_LOG          = "is set by Advanced logging and the Log level list"
        REBAR_D3D12_DRED   = "is set by Advanced logging"
        REBAR_PERF_OVERLAY = "is set by the FPS overlay and F9 panel options"
        REBAR_PRELOAD      = "is a preload run: use Preload in Build & Tools"
    }
}

function Get-SwitchNamePattern { '^(REBAR_[A-Z0-9_]+|--[a-z][a-z0-9-]*)$' }

function Test-SwitchName([string]$Name) { $Name -cmatch (Get-SwitchNamePattern) }

function Get-OwnedPackCatalog {
    # Launcher-only rows (DLC Unlocker page + Game Settings > Startup) composed into REBAR_OWNED at launch.
    [ordered]@{
        REBAR_OWNED_PACK_ULTIMATE = [pscustomobject]@{
            StoreId = "9PN4LLBR8RCH"
            Help    = "Tell the store layer you own the Ultimate Edition add-on so its extra content unlocks."
        }
        REBAR_OWNED_PACK_VICE_CITY = [pscustomobject]@{
            StoreId = "9PLVSSH8849X"
            Help    = "Tell the store layer you own the Vice City story pack add-on so its content unlocks."
        }
    }
}

function Get-LauncherOnlySwitches {
    $m = [ordered]@{}
    foreach ($k in @(Get-OwnedPackCatalog).Keys) { $m[$k] = "is composed into REBAR_OWNED at launch" }
    $m
}

function Test-SwitchWordOn([string]$Value) {
    $v = ([string]$Value).Trim().ToLowerInvariant()
    $v -in @("1", "on", "true", "yes")
}

function Test-SwitchWordOff([string]$Value) {
    $v = ([string]$Value).Trim().ToLowerInvariant()
    $v -eq "" -or $v -in @("0", "off", "false", "no")
}

function Get-OwnedIdsFromOwnedValue([string]$Value) {
    @(($Value -split ',') | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne "" })
}

function Get-OwnedIdsFromPackRows($Grid) {
    $ids = New-Object System.Collections.Generic.List[string]
    foreach ($k in @(Get-OwnedPackCatalog).Keys) {
        if ($Grid.Contains($k) -and (Test-SwitchWordOn ([string]$Grid[$k]))) {
            [void]$ids.Add([string](Get-OwnedPackCatalog)[$k].StoreId)
        }
    }
    $ids.ToArray()
}

function Sync-OwnedPackRow($Settings) {
    # Keeps REBAR_OWNED in the grid aligned with the pack toggles when any pack row is set.
    $grid = Get-GridTable $Settings
    $packKeys = @(Get-OwnedPackCatalog).Keys
    $anyPackRow = @($packKeys | Where-Object { $grid.Contains($_) }).Count -gt 0
    if (-not $anyPackRow) { return }
    $ids = @(Get-OwnedIdsFromPackRows $grid)
    $value = if ($ids.Count -gt 0) { $ids -join "," } else { "" }
    $rows = New-Object System.Collections.Generic.List[object]
    $found = $false
    foreach ($r in @($Settings.Switches)) {
        $name = ([string]$r.Name).Trim()
        if ($name -ceq "REBAR_OWNED") {
            if ($value -ne "") { $rows.Add((New-SwitchRow $name $value)) }
            $found = $true
        } else { $rows.Add($r) }
    }
    if (-not $found -and $value -ne "") { $rows.Add((New-SwitchRow "REBAR_OWNED" $value)) }
    $Settings.Switches = $rows.ToArray()
}

# ---------------------------------------------------------------- profiles and the effective switch list

function Get-ProfileFlagMap($Reference) {
    # name -> catalog flag, for the run flags that take a value ([--stream-budget <MB>]).
    $map = @{}
    foreach ($f in @($Reference.Catalog.CliFlags)) { $map[[string]$f.name] = $f }
    $map
}

function Get-SystemRecommendations($Facts) {
    # What the launcher recommends for this PC, on top of the profile: Key, Value, Why. From the
    # GPU's name, VRAM, RAM and logical processors (Get-HardwareFacts); a fact it does not know
    # recommends nothing.
    $out = New-Object System.Collections.Generic.List[object]
    # AtLeast: a floor, not a value (a frame generation multiplier at or above it is met).
    $add = { param($k, $v, $why, $atLeast = $false) $out.Add([pscustomobject]@{ Key = $k; Value = $v; Why = $why; AtLeast = [bool]$atLeast }) }
    & $add "REBAR_FRAME_RATE" "1000" "No frame-rate cap in place of the title's 30."
    $gpu = [string]$Facts.Gpu
    $ram = [double]$Facts.RamGb
    $cores = 0
    if ($null -ne $Facts.PSObject.Properties["Cores"]) { $cores = [int]$Facts.Cores }
    if ($cores -ge 8 -and $ram -ge 32 -and $ram -ge 16 + 0.5 * [Math]::Min($cores, 32)) {
        & $add "REBAR_PRELOAD_THREADS" "full" "$cores logical processors and $ram GB of RAM: compile shaders on all of them (about 0.5 GB each)."
    } elseif ($ram -gt 0 -and $ram -lt 16) {
        & $add "REBAR_PRELOAD_THREADS" "medium" "Under 16 GB of RAM: half the processors compile shaders, to leave memory for the game."
    }
    if ($gpu -match 'NVIDIA.*RTX|GeForce RTX') {
        & $add "REBAR_UPSCALER" "dlss" "DLSS upscaling is sharper than the game's own upscaler, and it gives DLSS frame generation the depth and motion data it builds frames from."
        if ($gpu -match 'RTX\s*[45]0\d\d') {
            # DLSS frame generation needs an RTX 40 or 50 card; on RTX 20/30 the layer shows frames unchanged.
            & $add "REBAR_FRAME_GENERATOR" "dlss" "NVIDIA's own frame generation, which RTX 40 and 50 cards have the hardware for."
        }
        if ($gpu -match 'RTX\s*50\d\d') { & $add "REBAR_FRAME_GENERATION" "4x" "An RTX 50 card can generate three frames for every frame the game renders. 4x is the minimum worth running; higher is fine." $true }
        elseif ($gpu -match 'RTX\s*40\d\d') { & $add "REBAR_FRAME_GENERATION" "2x" "An RTX 40 card can generate one frame for every frame the game renders." $true }
    } elseif ($gpu -match 'AMD|Radeon') {
        & $add "REBAR_UPSCALER" "fsr" "An AMD card: FSR upscales."
    }
    $out.ToArray()
}

function Get-FrameGenerationMultiplier([string]$Value) {
    # REBAR_FRAME_GENERATION as the frames shown for each rendered one: 1 for off or unset, 2 to 6
    # for 2x..6x; the numbers as the switch reads them (0 off, 1 and 2 2x, n nx).
    $v = $Value.Trim().ToLowerInvariant()
    if ($v -match '^([0-9]+)x?$') { $n = [int]$Matches[1]; if ($n -le 0) { return 1 }; return [Math]::Min([Math]::Max($n, 2), 6) }
    1
}

function Test-SystemRecommendationMet($Rec, [string]$Now) {
    # Whether $Now already does what a Get-SystemRecommendations row asks: the same value, or for
    # a floor (AtLeast, the frame generation multiplier) as much or more.
    if ($Now -ceq [string]$Rec.Value) { return $true }
    if ($null -ne $Rec.PSObject.Properties["AtLeast"] -and [bool]$Rec.AtLeast) {
        return (Get-FrameGenerationMultiplier $Now) -ge (Get-FrameGenerationMultiplier ([string]$Rec.Value))
    }
    $false
}

function Get-CachedHardwareFacts {
    # Get-HardwareFacts once per launcher run ($Global:RebarHardwareFacts; tests set it).
    $f = Get-Variable -Name RebarHardwareFacts -Scope Global -ValueOnly -ErrorAction SilentlyContinue
    if ($null -eq $f) { $f = Get-HardwareFacts; Set-Variable -Name RebarHardwareFacts -Scope Global -Value $f }
    $f
}

function Get-LauncherRecommendations($Facts = $null) {
    # Name -> value: Get-SystemRecommendations for this PC. They win over the profile's value of
    # the same switch; what the user sets wins over both.
    if ($null -eq $Facts) { $Facts = Get-CachedHardwareFacts }
    $map = [ordered]@{}
    foreach ($r in @(Get-SystemRecommendations $Facts)) { $map[[string]$r.Key] = [string]$r.Value }
    foreach ($k in @((Get-LauncherDefaultSwitches).Keys)) { if (-not $map.Contains($k)) { $map[$k] = [string](Get-LauncherDefaultSwitches)[$k] } }
    $map
}

function Get-LauncherDefaultSwitches {
    # Exact vodka launch defaults (sources/vodka/launcher/src-tauri/src/config.rs + environment.rs):
    # REBAR_SUBRENDER_WORKERS is left unset so vodka auto-picks by CPU threads; REBAR_SL_BUFFERS is
    # left unset so vodka keeps its RTX 50 flip-metering default (2); REBAR_PERF_OVERLAY=0 is sent
    # by FpsOverlay/ShowPanel ($false by default).
    [ordered]@{
        REBAR_RT                  = "hardware"
        REBAR_LAZY_PIPELINES      = "0"
        REBAR_ULTRAWIDE           = "0"
        # Recommended: borderless stays in Composed Flip, which avoids the gray screen, dropped
        # monitors and freezes at start (frame generation, HDR). Only read in borderless, never on Wine.
        REBAR_BORDERLESS_COMPOSED = "1"
        REBAR_OVERLAY_THEME       = "rebar"
        REBAR_DS_TRIGGER_STRENGTH = "strong"
    }
}

function Get-ProfileRows($Profile, $Reference) {
    # The profile's recommendation as switch rows: its set lines (raw, %REBAR_ROOT% unresolved)
    # and its run flags that take a value (--stream-budget 2500), in file order.
    # The launcher's recommendations for this PC (Get-LauncherRecommendations) replace the
    # profile's value of the same switch, and are added where the profile has none.
    $rows = New-Object System.Collections.Generic.List[object]
    if ($null -eq $Profile) { return @() }
    $own = Get-LauncherRecommendations
    foreach ($k in @($Profile.Env.Keys)) { $v = if ($own.Contains($k)) { [string]$own[$k] } else { [string]$Profile.Env[$k] }; $rows.Add((New-SwitchRow $k $v)) }
    foreach ($k in @($own.Keys)) { if (-not $Profile.Env.Contains($k)) { $rows.Add((New-SwitchRow $k ([string]$own[$k]))) } }
    $flags = Get-ProfileFlagMap $Reference
    $a = @($Profile.Args)
    for ($i = 0; $i -lt $a.Count; $i++) {
        $t = [string]$a[$i]
        if ($t -ne "--console" -and $flags.ContainsKey($t) -and $flags[$t].takesValue -and $i + 1 -lt $a.Count) {
            $rows.Add((New-SwitchRow $t ([string]$a[$i + 1])))
            $i++
        }
    }
    $rows.ToArray()
}

function ConvertTo-RowTable($Rows) {
    $t = [ordered]@{}
    foreach ($r in @($Rows)) {
        $n = ([string]$r.Name).Trim()
        if ($n -ne "") { $t[$n] = ([string]$r.Value).Trim() }
    }
    $t
}

function Get-RecommendedTable($Settings) {
    # name -> value the current profile recommends. Empty when the profile is not known.
    $ref = Get-Reference
    $profile = Get-ReferenceProfile $ref ([string]$Settings.Preset)
    ConvertTo-RowTable (Get-ProfileRows $profile $ref)
}

function Get-OverrideDelta($Settings) {
    # Overrides (name -> value, in grid order: set or changed) and Unset (recommended names removed).
    $base = Get-RecommendedTable $Settings
    $grid = Get-GridTable $Settings
    $over = [ordered]@{}
    foreach ($k in @($grid.Keys)) { if (-not $base.Contains($k) -or [string]$base[$k] -cne [string]$grid[$k]) { $over[$k] = [string]$grid[$k] } }
    $unset = @($base.Keys | Where-Object { -not $grid.Contains($_) })
    [pscustomobject]@{ Overrides = $over; Unset = $unset }
}

function Get-DefaultPresetName {
    # The profile id used when nothing valid is saved.
    [string](Get-Reference).DefaultProfile
}

function Get-RebarPresets {
    # Profile id -> object (Label, Console, Switches (the recommendation as an ordered table), Note, Unrecognised).
    $ref = Get-Reference
    $presets = [ordered]@{}
    foreach ($p in @($ref.Profiles)) {
        $presets[[string]$p.Id] = [pscustomobject]@{
            Id = [string]$p.Id; Label = [string]$p.Label; Console = [string]$p.Console
            Switches = (ConvertTo-RowTable (Get-ProfileRows $p $ref)); Unrecognised = @($p.Unrecognised)
            Note = "$($p.Label) from $([IO.Path]::GetFileName([string]$p.File)) (larp's own recommendation)"
        }
    }
    $presets
}

function Get-PresetLabel([string]$Id) {
    $p = Get-RebarPresets
    if ($p.Contains($Id)) { return [string]$p[$Id].Label }
    $Id
}

function Get-PresetIdForLabel([string]$Label) {
    $p = Get-RebarPresets
    foreach ($k in @($p.Keys)) { if ([string]$p[$k].Label -ceq $Label) { return [string]$k } }
    ""
}

function Get-ProfileWarnings {
    # Everything the reference could not understand (batch lines, missing files), one sentence each.
    @((Get-Reference).Warnings)
}

function Set-SettingsPreset($Settings, [string]$Preset) {
    # Replaces the console and the whole grid with the profile's recommendation. Ask first if
    # Get-CustomSwitchRows is not empty.
    $presets = Get-RebarPresets
    if (-not $presets.Contains($Preset)) { throw "unknown preset '$Preset'" }
    $ref = Get-Reference
    $Settings.Preset = $Preset
    $Settings.Console = [string]$presets[$Preset].Console
    $Settings.Switches = @(Get-ProfileRows (Get-ReferenceProfile $ref $Preset) $ref)
}

function Get-CustomSwitchRows($Settings) {
    # The grid rows that are not the profile's recommendation as it is (added names or changed
    # values): what picking another profile would drop.
    $d = Get-OverrideDelta $Settings
    @($d.Overrides.Keys | ForEach-Object { New-SwitchRow $_ $d.Overrides[$_] })
}

function Test-PresetModified($Settings) {
    # True when the grid, or the console, differs from the profile's recommendation.
    $presets = Get-RebarPresets
    if (-not $presets.Contains([string]$Settings.Preset)) { return $true }
    $d = Get-OverrideDelta $Settings
    if ($d.Overrides.Count -gt 0 -or @($d.Unset).Count -gt 0) { return $true }
    [string]$Settings.Console -cne [string]$presets[[string]$Settings.Preset].Console
}

function Get-SwitchValue($Settings, [string]$Name) {
    $g = Get-GridTable $Settings
    $packs = Get-OwnedPackCatalog
    if ($packs.Contains($Name)) {
        if ($g.Contains($Name)) { return [string]$g[$Name] }
        if ($g.Contains("REBAR_OWNED")) {
            $id = [string]$packs[$Name].StoreId
            foreach ($part in @(Get-OwnedIdsFromOwnedValue ([string]$g["REBAR_OWNED"]))) {
                if ($part -ceq $id) { return "1" }
            }
        }
        return "0"
    }
    if ($g.Contains($Name)) { return [string]$g[$Name] }
    ""
}

function Set-SwitchValue($Settings, [string]$Name, [string]$Value) {
    # Sets one grid row. "" reverts it to the profile's recommendation (the recommended value, or
    # no row when the profile has none).
    $rows = New-Object System.Collections.Generic.List[object]
    $found = $false
    $base = Get-RecommendedTable $Settings
    $want = $Value
    if ($want -eq "") { if ($base.Contains($Name)) { $want = [string]$base[$Name] } }
    foreach ($r in @($Settings.Switches)) {
        if (([string]$r.Name).Trim() -ceq $Name) {
            if ($want -ne "") { $rows.Add((New-SwitchRow $Name $want)) }
            $found = $true
        } else { $rows.Add($r) }
    }
    if (-not $found -and $want -ne "") { $rows.Add((New-SwitchRow $Name $want)) }
    $Settings.Switches = $rows.ToArray()
    if ((Get-OwnedPackCatalog).Contains($Name)) { Sync-OwnedPackRow $Settings }
}

# ---------------------------------------------------------------- the settings record

function New-RebarSettings {
    # Defaults: the default profile's recommendation, saves kept, run logs off (so evidence too;
    # shots every 30 s once both are on), guard 0.6 GB, no machine locks configured, saves backed
    # up before each launch (newest 10 kept).
    $settings = [ordered]@{
        Exe = ""; Preset = ""; Console = ""; KeepLogs = $false; AdvancedLogging = $false; LogLevel = "info"
        # Player 1 keeps Folders.DataDir; 2-4 get <DataDir>-profileN.
        Player = "1"
        SaveChoice = "keep"; Evidence = $false; ShotEvery = 30; GuardOn = $true; GuardGB = 0.6
        LockFiles = (Get-DefaultLockFiles); BackupOn = $true; BackupKeep = 10
        # MetricsPrompted stays true: Rebar never pops a metrics/diagnostics opt-in.
        Switches = @(); DisclaimerAccepted = ""; MetricsPrompted = $true; IncludeScreenshots = $false; LogsDir = ""
        # Launcher version the recommended-settings prompt was answered for (empty: not yet).
        RecommendedFor = ""
        # Recommendations answered (Apply or Skip), by Id, "|"-separated: never asked again.
        SeenRecommendations = ""
        # Local-dev: allow launch without firewall containment (warn in UI).
        ContainmentBypass = $false
        # From the start (REBAR_PERF_OVERLAY): the FPS overlay (one painted line: the title's frame
        # rate and, with frame generation, the rate shown) or the full F9 panel; and the post-run log open.
        FpsOverlay = $false; ShowPanel = $false; AutoOpenLog = $false
        # The title's own start argument -skipToIIS (after "--" on the command line): straight past the
        # startup logos. On by default, as the downstream's launcher starts it.
        SkipToIIS = $true
        # REBAR_D3D12_DRED=1 without run logs: the driver's device-removed data for a GPU crash.
        GpuCrashDiagnostics = $false
        # The launcher window goes to the task bar while the game runs and comes back when it ends.
        AutoMinimize = $true
        ShowIntro = $true
        ShowIntroMusic = $true
        # The startup music's volume (0 to 1), as last set on the music panel's slider.
        IntroMusicVolume = 0.9
        # Pure vodka extras: custom Universal MFG-Unlocker DLL path, extra mods folder (REBAR_MODS_DIR),
        # and shader preparation mode (full | balanced | fast).
        MfgUnlockerPath = ""
        ModsDir = ""
        ShaderReplaceDir = ""
        PrepareMode = "balanced"
        # Launcher UX, theme, localization, social, display, gamepad, and backup preferences.
        Theme = "dark"
        Language = "en"
        UiScale = 100
        SidebarCollapsed = $false
        StartMaximized = $false
        RememberWindowState = $true
        WindowLeft = 0
        WindowTop = 0
        WindowWidth = 0
        WindowHeight = 0
        WindowMaximized = $false
        AutoRuntimes = $true
        WelcomeSetupDone = $false
        SeenNewTags = ""
        DiscordRpcEnabled = $false
        DiscordAppId = ""
        DiscordShowBuild = $true
        GamepadNavEnabled = $true
        PreferredMonitorId = ""
        HdrAutoCalibration = $true
        SaveBackupAuto = $true
        SaveBackupIntervalMin = 10
        SaveBackupPick = "progress"
        # Version of the launcher's own saved-choice layout (see Get-LauncherDefaultsVersion).
        DefaultsVersion = (Get-LauncherDefaultsVersion)
    }
    $id = Get-DefaultPresetName
    if ($id -ne "") { Set-SettingsPreset -Settings $settings -Preset $id }
    $settings
}

function Get-GameSettingKeys {
    # The saved fields that are choices of the game's run (the ones a defaults-version reset clears).
    @("Preset", "Console", "Switches")
}

function Reset-SettingsToDefaults($Settings) {
    $fresh = New-RebarSettings
    foreach ($key in (Get-GameSettingKeys)) { $Settings[$key] = $fresh[$key] }
    $Settings.DefaultsVersion = $fresh.DefaultsVersion
    $Settings
}

function Get-GridTable($Settings) {
    # The grid's non-empty rows as name -> value (trimmed). A repeated name keeps its last value,
    # as the environment would.
    $table = [ordered]@{}
    foreach ($s in @($Settings.Switches)) {
        $name = ([string]$s.Name).Trim()
        if ($name -ne "") { $table[$name] = ([string]$s.Value).Trim() }
    }
    $table
}

function Get-SettingsProblems($Settings) {
    # Every reason the settings cannot be launched, as plain sentences; empty when they are fine.
    $problems = New-Object System.Collections.Generic.List[string]
    $reserved = Get-ReservedSwitches
    $launcherOnly = Get-LauncherOnlySwitches
    $pattern = Get-SwitchNamePattern
    $ref = Get-Reference
    $flags = Get-ProfileFlagMap $ref
    $seen = @{}
    $row = 0
    foreach ($s in @($Settings.Switches)) {
        $row++
        $name = ([string]$s.Name).Trim(); $value = ([string]$s.Value).Trim()
        if ($name -eq "" -and $value -eq "") { continue }
        if ($name -eq "") { $problems.Add("Switch row ${row}: it has a value but no switch name."); continue }
        if (-not (Test-SwitchName $name)) {
            $problems.Add("Switch row ${row}: '$name' is not a switch name. Names are REBAR_ followed by capital letters, digits or _, or a run flag like --stream-budget (pattern $pattern).")
            continue
        }
        if ($reserved.Contains($name)) { $problems.Add("Switch row ${row}: $name $($reserved[$name]), so it cannot be set here."); continue }
        if ($launcherOnly.Contains($name) -and $value -ne "" -and -not (Test-SwitchWordOn $value) -and -not (Test-SwitchWordOff $value)) {
            $problems.Add("Switch row ${row}: $name is on or off.")
            continue
        }
        if ($seen.ContainsKey($name)) { $problems.Add("Switch row ${row}: $name is already set in row $($seen[$name])."); continue }
        $seen[$name] = $row
        if ($name.StartsWith("--")) {
            if (-not $flags.ContainsKey($name) -or -not $flags[$name].takesValue) { $problems.Add("Switch row ${row}: $name is not a run flag with a value that the reference documents ($((@($flags.Keys) | Sort-Object) -join ', '))."); continue }
            if ([string]$flags[$name].spec -match '<MB>' -and $value -notmatch '^[1-9][0-9]{0,6}$') { $problems.Add("Switch row ${row}: $name takes a number of MB.") }
            continue
        }
        if ($value -eq "") { $problems.Add("Switch row ${row}: $name has no value (delete the row to leave it unset).") }
    }
    if (@($ref.Profiles).Count -eq 0) { $problems.Add("No profile was found in the reference files (docs\launchers\*.bat), so there is no recommended command line.") }
    elseif (-not (Get-RebarPresets).Contains([string]$Settings.Preset)) { $problems.Add("Profile '$($Settings.Preset)' is not one of the reference profiles.") }
    $consoles = @(Get-LauncherConsoles)
    if ($consoles.Count -gt 0 -and $consoles -notcontains [string]$Settings.Console) { $problems.Add("Console '$($Settings.Console)' is not one of: $($consoles -join ', ').") }
    if ((Get-Players) -notcontains [string]$Settings.Player) { $problems.Add("Player '$($Settings.Player)' is not one of: $((Get-Players) -join ', ').") }
    if ((Get-LogLevels) -notcontains $Settings.LogLevel) { $problems.Add("Log level '$($Settings.LogLevel)' is not one of: $((Get-LogLevels) -join ', ').") }
    if (-not (Get-SaveChoices).Contains([string]$Settings.SaveChoice)) { $problems.Add("Save choice '$($Settings.SaveChoice)' is unknown.") }
    if ($Settings.ShotEvery -lt 1 -or $Settings.ShotEvery -gt 600) { $problems.Add("Screenshots every $($Settings.ShotEvery) s: pick 1 to 600 seconds.") }
    if ($Settings.GuardGB -lt 0.1 -or $Settings.GuardGB -gt 16) { $problems.Add("Memory guard $($Settings.GuardGB) GB: pick 0.1 to 16 GB.") }
    if ($Settings.BackupKeep -lt 1 -or $Settings.BackupKeep -gt 50) { $problems.Add("Keep $($Settings.BackupKeep) save backups: pick 1 to 50.") }
    foreach ($lock in @($Settings.LockFiles)) {
        if (-not (Test-FullFolderPath ([string]$lock))) { $problems.Add("Machine lock '$lock' is not a full path on a drive (like C:\jobs\busy.lock).") }
    }
    $problems
}

# ---------------------------------------------------------------- settings file

function Get-SettingRules {
    # How each plain loaded field is checked: Kind (bool | int | number | string | choice | path |
    # pathlist) and its range. A value of the wrong kind or out of range falls back to the default.
    # Preset, Console, Overrides and Unset have their own handling in Read-RebarSettings.
    [ordered]@{
        Exe                = @{ Kind = "path" }
        KeepLogs           = @{ Kind = "bool" }
        AdvancedLogging    = @{ Kind = "bool" }
        LogLevel           = @{ Kind = "choice"; Allowed = (Get-LogLevels) }
        Player             = @{ Kind = "choice"; Allowed = (Get-Players) }
        SaveChoice         = @{ Kind = "choice"; Allowed = @((Get-SaveChoices).Keys) }
        Evidence           = @{ Kind = "bool" }
        ShotEvery          = @{ Kind = "int"; Min = 1; Max = 600 }
        GuardOn            = @{ Kind = "bool" }
        GuardGB            = @{ Kind = "number"; Min = 0.1; Max = 16 }
        LockFiles          = @{ Kind = "pathlist"; Max = (Get-MaxLockFiles) }
        BackupOn           = @{ Kind = "bool" }
        BackupKeep         = @{ Kind = "int"; Min = 1; Max = 50 }
        DisclaimerAccepted = @{ Kind = "string" }
        RecommendedFor     = @{ Kind = "string" }
        SeenRecommendations = @{ Kind = "string" }
        MetricsPrompted    = @{ Kind = "bool" }
        IncludeScreenshots = @{ Kind = "bool" }
        LogsDir            = @{ Kind = "path" }
        ContainmentBypass  = @{ Kind = "bool" }
        FpsOverlay         = @{ Kind = "bool" }
        ShowPanel          = @{ Kind = "bool" }
        AutoOpenLog        = @{ Kind = "bool" }
        SkipToIIS          = @{ Kind = "bool" }
        GpuCrashDiagnostics = @{ Kind = "bool" }
        AutoMinimize       = @{ Kind = "bool" }
        ShowIntro          = @{ Kind = "bool" }
        ShowIntroMusic     = @{ Kind = "bool" }
        IntroMusicVolume   = @{ Kind = "number"; Min = 0; Max = 1 }
        MfgUnlockerPath    = @{ Kind = "path" }
        ModsDir            = @{ Kind = "path" }
        ShaderReplaceDir   = @{ Kind = "path" }
        PrepareMode        = @{ Kind = "choice"; Allowed = @("full", "balanced", "fast") }
        Theme              = @{ Kind = "choice"; Allowed = @("dark", "light", "system") }
        Language           = @{ Kind = "string" }
        UiScale            = @{ Kind = "int"; Min = 50; Max = 100 }
        SidebarCollapsed   = @{ Kind = "bool" }
        StartMaximized     = @{ Kind = "bool" }
        RememberWindowState = @{ Kind = "bool" }
        WindowLeft         = @{ Kind = "number"; Min = -100000; Max = 100000 }
        WindowTop          = @{ Kind = "number"; Min = -100000; Max = 100000 }
        WindowWidth        = @{ Kind = "number"; Min = 0; Max = 100000 }
        WindowHeight       = @{ Kind = "number"; Min = 0; Max = 100000 }
        WindowMaximized    = @{ Kind = "bool" }
        AutoRuntimes       = @{ Kind = "bool" }
        WelcomeSetupDone   = @{ Kind = "bool" }
        SeenNewTags        = @{ Kind = "string" }
        DiscordRpcEnabled  = @{ Kind = "bool" }
        DiscordAppId       = @{ Kind = "string" }
        DiscordShowBuild   = @{ Kind = "bool" }
        GamepadNavEnabled  = @{ Kind = "bool" }
        PreferredMonitorId = @{ Kind = "string" }
        HdrAutoCalibration = @{ Kind = "bool" }
        SaveBackupAuto     = @{ Kind = "bool" }
        SaveBackupIntervalMin = @{ Kind = "int"; Min = 0; Max = 60 }
        SaveBackupPick     = @{ Kind = "choice"; Allowed = @("progress", "latest") }
        DefaultsVersion    = @{ Kind = "int"; Min = 0; Max = 1000000 }
    }
}

function ConvertTo-CheckedSetting($Value, $Rule) {
    # @(ok, value): the value in the field's own type, or ok = $false when it does not fit.
    $isNumber = $Value -is [int] -or $Value -is [long] -or $Value -is [double] -or $Value -is [decimal]
    switch ($Rule.Kind) {
        "bool" { if ($Value -is [bool]) { return @($true, $Value) } }
        "int" {
            if ($isNumber -and [double]$Value -eq [math]::Floor([double]$Value) -and [double]$Value -ge $Rule.Min -and [double]$Value -le $Rule.Max) { return @($true, [int]$Value) }
        }
        "number" {
            if ($isNumber -and [double]$Value -ge $Rule.Min -and [double]$Value -le $Rule.Max) { return @($true, [double]$Value) }
        }
        "choice" { if ($Value -is [string] -and $Rule.Allowed -ccontains $Value) { return @($true, $Value) } }
        "string" { if ($Value -is [string]) { return @($true, $Value) } }
        "path" { if ($Value -is [string] -and ($Value -eq "" -or (Test-FullFolderPath $Value))) { return @($true, $Value) } }
        "pathlist" {
            # A JSON list of full paths (it may be empty); one bad entry refuses the whole list.
            if ($Value -isnot [array] -or $Value.Count -gt $Rule.Max) { break }
            $paths = New-Object System.Collections.Generic.List[string]
            foreach ($item in $Value) {
                if ($item -isnot [string] -or -not (Test-FullFolderPath $item)) { return @($false, $null) }
                $paths.Add($item)
            }
            return @($true, $paths.ToArray())
        }
    }
    @($false, $null)
}

function Read-RebarSettings([string]$Path, [string]$LegacyPath = "") {
    # Never throws. Reads rebar-launcher-settings.json, or once an old launcher-settings.json when
    # the new file is missing. Every field is range-checked; a bad one keeps its default. The grid
    # is rebuilt from the profile as it is now plus the saved deltas. A file of another
    # DefaultsVersion (every file of the old launcher) keeps the launcher's housekeeping and
    # gives the game choices back to the recommendation, the file kept as a .bak.
    # Returns Settings, Source (file | legacy | defaults), FellBack, Reset, Backup.
    $settings = New-RebarSettings
    $fellBack = New-Object System.Collections.Generic.List[string]
    $reset = $false
    $backup = ""
    $source = "defaults"
    $file = ""
    if ([IO.File]::Exists($Path)) { $file = $Path; $source = "file" }
    elseif ($LegacyPath -ne "" -and [IO.File]::Exists($LegacyPath)) { $file = $LegacyPath; $source = "legacy" }
    $saved = $null
    if ($file -ne "") {
        try { $saved = Read-JsonFile $file } catch { $fellBack.Add("Could not read $file ($($_.Exception.Message)); default settings used.") }
    }
    if ($null -ne $saved) {
        $props = $saved.PSObject.Properties
        $rules = Get-SettingRules
        foreach ($key in $rules.Keys) {
            $prop = $props[$key]
            if ($null -eq $prop) { continue }
            $checked = ConvertTo-CheckedSetting $prop.Value $rules[$key]
            if ($checked[0]) { $settings[$key] = $checked[1] }
            else { $fellBack.Add("$key '$($prop.Value)' is not valid; the default '$($settings[$key])' is used.") }
        }
        $savedVersion = -1
        if ($null -ne $props["DefaultsVersion"] -and $settings.DefaultsVersion -is [int]) { $savedVersion = [int]$settings.DefaultsVersion }
        if ($savedVersion -ne (Get-LauncherDefaultsVersion)) {
            # Another layout of the saved choices: housekeeping stays, the game choices are the recommendation's.
            if ($source -eq "file") { $backup = Backup-SettingsFile $Path }
            [void](Reset-SettingsToDefaults $settings)
            $reset = $true
        } else {
            $presets = Get-RebarPresets
            $id = ""
            if ($null -ne $props["Preset"] -and $props["Preset"].Value -is [string]) { $id = [string]$props["Preset"].Value }
            if ($presets.Contains($id)) {
                Set-SettingsPreset $settings $id
                if ($null -ne $props["Console"] -and $props["Console"].Value -is [string] -and [string]$props["Console"].Value -ne "") {
                    $c = [string]$props["Console"].Value
                    if ((Get-LauncherConsoles) -contains $c) { $settings.Console = $c } else { $fellBack.Add("Console '$c' is not one of: $((Get-LauncherConsoles) -join ', '); the profile's is used.") }
                }
                $table = ConvertTo-RowTable $settings.Switches
                if ($null -ne $props["Unset"]) {
                    foreach ($n in @($props["Unset"].Value)) { if ($n -is [string] -and $table.Contains($n)) { $table.Remove($n) } }
                }
                if ($null -ne $props["Overrides"] -and $null -ne $props["Overrides"].Value) {
                    foreach ($o in @($props["Overrides"].Value.PSObject.Properties)) {
                        if ((Test-SwitchName ([string]$o.Name)) -and $o.Value -is [string]) { $table[[string]$o.Name] = [string]$o.Value }
                        else { $fellBack.Add("Override '$($o.Name)' is not valid and was dropped.") }
                    }
                }
                $settings.Switches = @(ConvertTo-SwitchRows $table)
            } elseif ($id -ne "") {
                $fellBack.Add("Profile '$id' is not in the reference files any more; '$(Get-DefaultPresetName)' is used, with its recommendation.")
            }
        }
    }
    [pscustomobject]@{ Settings = $settings; Source = $source; FellBack = $fellBack.ToArray(); Reset = $reset; Backup = $backup }
}

function Save-RebarSettings($Settings, [string]$Path) {
    # Writes the plain fields and the deltas against the profile; the effective grid is not written.
    $out = [ordered]@{}
    foreach ($key in $Settings.Keys) { if ($key -notin "Switches", "Console") { $out[$key] = $Settings[$key] } }
    $presets = Get-RebarPresets
    $profileConsole = ""
    if ($presets.Contains([string]$Settings.Preset)) { $profileConsole = [string]$presets[[string]$Settings.Preset].Console }
    $out.Console = if ([string]$Settings.Console -cne $profileConsole) { [string]$Settings.Console } else { "" }
    $d = Get-OverrideDelta $Settings
    $out.Overrides = $d.Overrides
    $out.Unset = [string[]]@($d.Unset)
    $out.LockFiles = [string[]]@(@($Settings.LockFiles) | Where-Object { $null -ne $_ } | ForEach-Object { [string]$_ })
    Write-JsonFile $out $Path
}

# ---------------------------------------------------------------- the game process

function Resolve-RowValue([string]$Value, $Folders) {
    $Value.Replace("%REBAR_ROOT%", [string]$Folders.Root).Replace("%REBAR_GAME_DIR%", [string]$Folders.GameDir)
}

function Resolve-MfgUnlockerDllPath($Settings, $Folders) {
    # Resolves the concrete Universal MFG-Unlocker DLL path (pure vodka expects a file path in
    # REBAR_MFG_UNLOCKER, not "1"). Order: explicit MfgUnlockerPath, <exe>\mfg, <exe>\..\mfg,
    # <Root>\mfg, %LOCALAPPDATA%\rebar\mfg, %LOCALAPPDATA%\rebar\mfg-unlocker, <exe>\winmm.dll.
    if ($null -ne $Settings -and $Settings.Contains("MfgUnlockerPath") -and [string]$Settings.MfgUnlockerPath -ne "") {
        $p = [string]$Settings.MfgUnlockerPath
        if ([IO.File]::Exists($p)) { return $p }
    }
    $exe = if ($null -ne $Settings) { [string]$Settings.Exe } else { "" }
    $exeDir = if ($exe -ne "" -and [IO.File]::Exists($exe)) { [IO.Path]::GetDirectoryName($exe) } else { "" }
    $root = if ($null -ne $Folders) { [string]$Folders.Root } else { "" }
    $homeDir = Get-RebarHomeDir
    $dirs = New-Object System.Collections.Generic.List[string]
    if ($exeDir -ne "") {
        [void]$dirs.Add([IO.Path]::Combine($exeDir, "mfg"))
        $parent = [IO.Path]::GetDirectoryName($exeDir)
        if ($parent) { [void]$dirs.Add([IO.Path]::Combine($parent, "mfg")) }
    }
    if ($root -ne "") { [void]$dirs.Add([IO.Path]::Combine($root, "mfg")) }
    if ($homeDir -ne "") {
        [void]$dirs.Add([IO.Path]::Combine($homeDir, "mfg"))
        [void]$dirs.Add([IO.Path]::Combine($homeDir, "mfg-unlocker"))
    }
    foreach ($d in $dirs) {
        foreach ($name in @("MFGUnlocker.dll", "winmm.dll")) {
            $cand = [IO.Path]::Combine($d, $name)
            if ([IO.File]::Exists($cand)) { return $cand }
        }
    }
    if ($exeDir -ne "") {
        $proxy = [IO.Path]::Combine($exeDir, "winmm.dll")
        if ([IO.File]::Exists($proxy)) { return $proxy }
    }
    ""
}

function ConvertTo-EngineResolution([string]$Value) {
    # A resolution as the game reads it: WxH (the title's own sizes). The common names the launcher and
    # the environment document use (4k, 2160p, 1440p, 1080p, 936p, 720p, and the 16:10 ones) become their
    # size; a WxH is tidied (case, spaces); anything else is left as it is.
    $v = ([string]$Value).Trim().ToLowerInvariant() -replace '\s', ''
    $names = @{
        "4k" = "3840x2160"; "2160p" = "3840x2160"; "uhd" = "3840x2160"
        "1440p" = "2560x1440"; "qhd" = "2560x1440"
        "1080p" = "1920x1080"; "fhd" = "1920x1080"
        "936p" = "1664x936"; "720p" = "1280x720"
        "2400p" = "3840x2400"; "1600p" = "2560x1600"; "1200p" = "1920x1200"; "1050p" = "1680x1050"; "800p" = "1280x800"
    }
    if ($names.ContainsKey($v)) { return [string]$names[$v] }
    if ($v -match '^(\d+)[x\u00d7](\d+)$') { return "$($Matches[1])x$($Matches[2])" }
    [string]$Value
}

function Get-GameEnvironment($Settings, $Folders, [switch]$NoRuntimes) {
    # The child's environment: the launcher's own (paths, log, panel), then the grid's REBAR_* rows
    # (the profile's recommendation with the user's deltas), %REBAR_ROOT% / %REBAR_GAME_DIR%
    # resolved. Pure vodka launch wiring: REBAR_MFG_UNLOCKER carries the DLL file path (never "0"),
    # REBAR_XESS_FG tracks XeSS FG multiplier, REBAR_MODS_DIR carries extra mods, TrueKeys sets
    # REBAR_MOUSE_RAW_THREAD=0 when unset.
    $envs = [ordered]@{}
    if (-not $Settings.KeepLogs) { $envs["REBAR_LOG"] = "warn" }
    elseif ($Settings.AdvancedLogging) { $envs["REBAR_LOG"] = "info,rebar=debug" }
    else { $envs["REBAR_LOG"] = [string]$Settings.LogLevel }
    $envs["REBAR_GAME_DIR"] = [string]$Folders.GameDir
    $envs["REBAR_CACHE_DIR"] = [string]$Folders.CacheDir
    $envs["REBAR_DATA_DIR"] = [string]$Folders.DataDir
    $player = [string]$Settings.Player
    if ($player -eq "2" -or $player -eq "3" -or $player -eq "4") { $envs["REBAR_DATA_DIR"] = ([string]$Folders.DataDir) + "-profile$player" }
    if ($Settings.KeepLogs -and $Settings.AdvancedLogging) { $envs["REBAR_D3D12_DRED"] = "1" }
    # GPU crash details: DRED on its own, whether or not run logs are kept.
    elseif ($Settings.Contains("GpuCrashDiagnostics") -and [bool]$Settings.GpuCrashDiagnostics) { $envs["REBAR_D3D12_DRED"] = "1" }
    # One overlay at a time (F9 goes through them in game): the full panel when both are on. With
    # neither on the launcher says so (0), as the downstream's launcher does, instead of leaving it to a default.
    if ($Settings.Contains("ShowPanel") -and [bool]$Settings.ShowPanel) { $envs["REBAR_PERF_OVERLAY"] = "1" }
    elseif ($Settings.Contains("FpsOverlay") -and [bool]$Settings.FpsOverlay) { $envs["REBAR_PERF_OVERLAY"] = "mini" }
    else { $envs["REBAR_PERF_OVERLAY"] = "0" }
    # The FPS overlay is the rates alone, "60 FPS 120 FG": no frame time or 1 % low after them.
    if ($Settings.Contains("FpsOverlay") -and [bool]$Settings.FpsOverlay) { $envs["REBAR_PANEL_SMALL_DETAIL"] = "0" }
    if ($Settings.Contains("ModsDir") -and [string]$Settings.ModsDir -ne "") { $envs["REBAR_MODS_DIR"] = [string]$Settings.ModsDir }
    else { $envs["REBAR_MODS_DIR"] = Get-RebarModsRoot }
    $reserved = Get-ReservedSwitches
    $launcherOnly = Get-LauncherOnlySwitches
    $grid = Get-GridTable $Settings
    $packIds = @(Get-OwnedIdsFromPackRows $grid)
    $hasPackRows = @((Get-OwnedPackCatalog).Keys | Where-Object { $grid.Contains($_) }).Count -gt 0
    foreach ($r in @($Settings.Switches)) {
        $name = ([string]$r.Name).Trim(); $value = ([string]$r.Value).Trim()
        if ($name -eq "" -or $name.StartsWith("--") -or $reserved.Contains($name) -or $launcherOnly.Contains($name)) { continue }
        if ($name -ceq "REBAR_OWNED" -and $hasPackRows) { continue }
        if ($value -match '%REBAR_(ROOT|GAME_DIR)%') {
            $path = Resolve-RowValue $value $Folders
            if (-not ([IO.File]::Exists($path) -or [IO.Directory]::Exists($path))) { continue }
            $value = $path
        }
        $envs[$name] = $value
    }
    if ($packIds.Count -gt 0) { $envs["REBAR_OWNED"] = $packIds -join "," }
    if ([string]$Folders.FidelityFxDir -ne "") { $envs["REBAR_FSR_PATH"] = [string]$Folders.FidelityFxDir }

    # Pure vodka XeSS Frame Generation: when frame generator is xess and frame generation is 2x-4x, set REBAR_XESS_FG.
    $fgGen = if ($envs.Contains("REBAR_FRAME_GENERATOR")) { ([string]$envs["REBAR_FRAME_GENERATOR"]).Trim().ToLowerInvariant() } else { "" }
    $fgMult = if ($envs.Contains("REBAR_FRAME_GENERATION")) { Get-FrameGenerationMultiplier ([string]$envs["REBAR_FRAME_GENERATION"]) } else { 1 }
    if ($fgGen -eq "xess" -and $fgMult -ge 2 -and -not $envs.Contains("REBAR_XESS_FG")) {
        $envs["REBAR_XESS_FG"] = [string][Math]::Min($fgMult, 4)
    }

    # Pure vodka Universal MFG-Unlocker: expects a DLL file path in REBAR_MFG_UNLOCKER (never "0"/"off",
    # and skipped when XeSS FG or DLSS INT8 FG is active).
    $int8On = $envs.Contains("REBAR_DLSS_INT8") -and -not (Test-SwitchWordOff ([string]$envs["REBAR_DLSS_INT8"]))
    $int8FgOff = $envs.Contains("REBAR_DLSS_INT8_FG") -and (Test-SwitchWordOff ([string]$envs["REBAR_DLSS_INT8_FG"]))
    $mfgConflict = ($fgGen -eq "xess") -or ($int8On -and -not $int8FgOff)
    if ($envs.Contains("REBAR_MFG_UNLOCKER")) {
        $rawMfg = ([string]$envs["REBAR_MFG_UNLOCKER"]).Trim()
        if (Test-SwitchWordOff $rawMfg) {
            $envs.Remove("REBAR_MFG_UNLOCKER")
        } elseif ($mfgConflict) {
            $envs.Remove("REBAR_MFG_UNLOCKER")
        } elseif (Test-SwitchWordOn $rawMfg) {
            $dll = Resolve-MfgUnlockerDllPath $Settings $Folders
            if ($dll -ne "") { $envs["REBAR_MFG_UNLOCKER"] = $dll }
        }
    } elseif (-not $mfgConflict -and $Settings.Contains("MfgUnlockerPath") -and [string]$Settings.MfgUnlockerPath -ne "" -and [IO.File]::Exists([string]$Settings.MfgUnlockerPath)) {
        $envs["REBAR_MFG_UNLOCKER"] = [string]$Settings.MfgUnlockerPath
    }

    # Pure vodka TrueKeys compatibility: disable raw mouse thread if truekeys.ini sits in the game folder and user didn't override.
    if (-not $envs.Contains("REBAR_MOUSE_RAW_THREAD") -and [string]$Folders.GameDir -ne "") {
        if ([IO.File]::Exists([IO.Path]::Combine([string]$Folders.GameDir, "truekeys.ini"))) {
            $envs["REBAR_MOUSE_RAW_THREAD"] = "0"
        }
    }

    # VarIable Weather Everywhere compatibility: lock REBAR_WEATHER_FIX=0 while the mod is enabled.
    if ((Get-Command -Name Test-VariableWeatherEnabled -CommandType Function -ErrorAction SilentlyContinue)) {
        $extraMods = if ($null -ne $Settings.PSObject.Properties["ModsDir"]) { [string]$Settings.ModsDir } elseif ($Settings -is [Collections.IDictionary] -and $Settings.Contains("ModsDir")) { [string]$Settings["ModsDir"] } else { "" }
        $mFolders = Get-ModFolders ([string]$Settings.Exe) "" $extraMods
        if (Test-VariableWeatherEnabled $mFolders) { $envs["REBAR_WEATHER_FIX"] = "0" }
    }

    # A vendor runtime folder that exists where rebar.exe does not look (%LOCALAPPDATA%\rebar\dlss,
    # <Rebar folder>\bin\fsr, ...) gets its documented switch for this launch; a switch the profile,
    # the grid or the process already sets is left alone. Nothing is copied or downloaded.
    # Auto + Ultrawide: keep the primary display's native size instead of forcing 3440x1440.
    $uwOn = $envs.Contains("REBAR_ULTRAWIDE") -and -not (Test-SwitchWordOff ([string]$envs["REBAR_ULTRAWIDE"]))
    $resNow = if ($envs.Contains("REBAR_RESOLUTION")) { ([string]$envs["REBAR_RESOLUTION"]).Trim().ToLowerInvariant() } else { "" }
    if ($uwOn -and ($resNow -eq "" -or $resNow -eq "auto" -or $resNow -eq "default" -or $resNow -eq "the game's own")) {
        $native = ""
        if (Get-Command -Name Get-PrimaryDisplaySize -CommandType Function -ErrorAction SilentlyContinue) {
            $native = [string](Get-PrimaryDisplaySize)
        }
        if ($native -ne "") { $envs["REBAR_RESOLUTION"] = $native }
    }
    # What the game takes is a size (2560x1440); the launcher's choices and the document name the common
    # ones too (1440p, 4k). Send the size, or the game falls back to its own default (4K).
    if ($envs.Contains("REBAR_RESOLUTION")) { $envs["REBAR_RESOLUTION"] = ConvertTo-EngineResolution ([string]$envs["REBAR_RESOLUTION"]) }

    # vodka's shader replacements folder: a chosen folder wins unless the switch is 0 (every shader as translated).
    $srNow = if ($envs.Contains("REBAR_SHADER_REPLACE")) { ([string]$envs["REBAR_SHADER_REPLACE"]).Trim() } else { "" }
    $srDir = ""
    if ($null -ne $Settings -and $Settings.Contains("ShaderReplaceDir")) { $srDir = ([string]$Settings.ShaderReplaceDir).Trim() }
    if ($srNow -ne "0" -and $srDir -ne "" -and [IO.Directory]::Exists($srDir)) { $envs["REBAR_SHADER_REPLACE"] = $srDir }

    if ($NoRuntimes) { return $envs }   # the status panel asks for the switches before this step
    $status = Get-RuntimeSdkStatus -ExePath ([string]$Settings.Exe) -LaunchEnv $envs -Root ([string]$Folders.Root) -FidelityFxDir ([string]$Folders.FidelityFxDir)
    $auto = Get-RuntimeAutoEnvironment $status
    foreach ($k in @($auto.Keys)) { if (-not $envs.Contains($k)) { $envs[$k] = [string]$auto[$k] } }
    $envs
}

function Test-FpsLogged($Settings) {
    # True when the run's log carries the fps lines the Play page reads: run logs on, and the log
    # at info or above.
    [bool]$Settings.KeepLogs -and ($Settings.LogLevel -eq "info" -or [bool]$Settings.AdvancedLogging)
}

function Get-GameArgumentList($Settings, $Folders) {
    # The argument list after rebar.exe: "run <game exe>" and then the profile's own arguments as
    # parsed from its .bat line, with the console replaced by the effective one and value flags
    # (--stream-budget N) taken from the grid. Empty when there is no profile.
    $ref = Get-Reference
    $profile = Get-ReferenceProfile $ref ([string]$Settings.Preset)
    if ($null -eq $profile) { return @() }
    $flags = Get-ProfileFlagMap $ref
    $grid = Get-GridTable $Settings
    $list = New-Object System.Collections.Generic.List[string]
    [void]$list.Add("run")
    [void]$list.Add([IO.Path]::Combine($Folders.GameDir, (Get-GameExeName)))
    $used = @{}
    $a = @($profile.Args)
    for ($i = 0; $i -lt $a.Count; $i++) {
        $t = [string]$a[$i]
        if ($t -eq "--console" -and $i + 1 -lt $a.Count) {
            [void]$list.Add($t)
            $c = [string]$Settings.Console
            if ($c -eq "") { $c = [string]$a[$i + 1] }
            [void]$list.Add((Get-EngineConsole $c))
            $i++
        } elseif ($flags.ContainsKey($t) -and $flags[$t].takesValue -and $i + 1 -lt $a.Count) {
            $used[$t] = $true
            if ($grid.Contains($t)) { [void]$list.Add($t); [void]$list.Add([string]$grid[$t]) }
            $i++
        } else { [void]$list.Add($t) }
    }
    foreach ($k in @($grid.Keys)) {
        if ($k.StartsWith("--") -and -not $used.ContainsKey($k)) { [void]$list.Add($k); [void]$list.Add([string]$grid[$k]) }
    }
    # The title's own arguments come last, after "--".
    foreach ($t in @(Get-TitleArguments $Settings)) { [void]$list.Add($t) }
    $list.ToArray()
}

function Get-TitleArguments($Settings) {
    # What follows "--" on the command line: arguments for the title itself, not for rebar.exe.
    # -skipToIIS (the Skip title intro option, on by default) goes straight past the startup logos.
    if ($Settings.Contains("SkipToIIS") -and -not [bool]$Settings.SkipToIIS) { return @() }
    @("--", "-skipToIIS")
}

function Format-PlayArg([string]$Value) {
    # Quote empty values, whitespace, quotes, and bare drive roots (`D:\.`).
    if ($null -eq $Value) { return '""' }
    if ($Value -eq "" -or $Value -match '[\s"]' -or $Value -match '^[A-Za-z]:\\\.?$') {
        return '"' + ($Value -replace '"', '\"') + '"'
    }
    $Value
}

function Get-GameArguments($Settings, $Folders) {
    # The command line text Launch passes to rebar.exe.
    (@(Get-GameArgumentList $Settings $Folders) | ForEach-Object { Format-PlayArg ([string]$_) }) -join " "
}

function Get-LaunchEnvironmentText($Settings, $Folders) {
    # `set NAME=value` lines of the effective environment, for a batch file or to copy.
    $envs = Get-GameEnvironment $Settings $Folders
    (@($envs.Keys | ForEach-Object { 'set "{0}={1}"' -f $_, $envs[$_] }) -join "`r`n")
}

function Export-LaunchScript($Settings, $Folders, [string]$Path, [ValidateSet("cmd", "ps1")][string]$Kind = "cmd") {
    $exe = [string]$Settings.Exe
    if ($exe -eq "") { $exe = "rebar.exe" }
    $argv = Get-GameArguments $Settings $Folders
    $envs = Get-GameEnvironment $Settings $Folders
    if ($Kind -eq "ps1") {
        $lines = New-Object System.Collections.Generic.List[string]
        $lines.Add("# Generated by Rebar launcher")
        $lines.Add("`$ErrorActionPreference = 'Stop'")
        foreach ($k in $envs.Keys) { $lines.Add(("`$env:{0} = '{1}'" -f $k, ([string]$envs[$k]).Replace("'", "''"))) }
        $lines.Add("& $(Format-PlayArg $exe) $argv")
        $body = $lines -join "`r`n"
    } else {
        $lines = New-Object System.Collections.Generic.List[string]
        $lines.Add("@echo off")
        $lines.Add("REM Generated by Rebar launcher")
        foreach ($k in $envs.Keys) { $lines.Add(('set "{0}={1}"' -f $k, $envs[$k])) }
        $lines.Add("$(Format-PlayArg $exe) $argv")
        $body = $lines -join "`r`n"
    }
    [IO.File]::WriteAllText($Path, $body + "`r`n")
    $Path
}

function Export-SwitchPresetJson($Settings, [string]$Path) {
    $d = Get-OverrideDelta $Settings
    $payload = [ordered]@{
        schema = 2
        profile = [string]$Settings.Preset
        console = [string]$Settings.Console
        overrides = $d.Overrides
        unset = [string[]]@($d.Unset)
    }
    Write-JsonFile $payload $Path
}

# ---------------------------------------------------------------- the Game Settings page rows

function Format-SwitchLabel([string]$Key) {
    # REBAR_DISPLAY_MODE -> "Display mode"
    # Acronyms keep their capitals: REBAR_DS_HAPTICS -> "DS haptics".
    $t = ($Key -replace '^REBAR_', '').ToLowerInvariant() -replace '_', ' '
    $caps = @("hud", "hdr", "dlss", "fsr", "fg", "mfg", "ds", "cvv", "lmb", "ads", "rt", "pix", "gpu", "d3d12", "amd", "nvidia", "cpu", "ui")
    $t = (@($t -split ' ' | ForEach-Object { if ($caps -contains $_) { $_.ToUpperInvariant() } else { $_ } }) -join ' ')
    if ($t.Length -gt 0) { $t = $t.Substring(0, 1).ToUpperInvariant() + $t.Substring(1) }
    $t
}

function Get-ExtraSwitchChoices {
    # Choices the launcher adds to a documented switch whose document gives a numeric range
    # (`<1..1000>`) beside its literal values. Key -> list of value/label pairs, plus a note
    # appended to the row's description.
    @{
        "REBAR_FRAME_RATE" = [pscustomobject]@{
            choices = @(
                [pscustomobject]@{ value = "20"; label = "20" },
                [pscustomobject]@{ value = "90"; label = "90" },
                [pscustomobject]@{ value = "120"; label = "120" },
                [pscustomobject]@{ value = "144"; label = "144" },
                [pscustomobject]@{ value = "165"; label = "165" },
                [pscustomobject]@{ value = "240"; label = "240" },
                [pscustomobject]@{ value = "1000"; label = "Unlimited" }
            )
            note = "Unlimited sends 1000, the most the switch takes: no cap, as many frames as the PC renders. Frame generation multiplies what is rendered (3x of 30 is 90, of 60 is 180)."
        }
    }
}

function Get-SwitchChoiceSpec {
    # The Game Settings page's choices, one per meaning: Key -> Help (what it does, in plain words),
    # Default (what an unset switch does) and Choices (Value as stored, Label, Aliases (the other
    # spellings rebar.exe reads the same way), Tip). The document's values list every spelling
    # (0, off, false, no); this table shows each meaning once and reads a stored alias as its
    # choice. A documented switch not named here is shown by Get-GenericSwitchChoices.
    $c = { param([string]$v, [string]$l, [string]$aliases = "", [string]$tip = "") [pscustomobject]@{ value = $v; label = $l; aliases = @($aliases -split ',' | Where-Object { $_ -ne "" }); tip = $tip } }
    $off = & $c "0" "Off" "off,false,no"
    $on = & $c "1" "On" "on,true,yes"
    $s = { param([string]$help, [string]$default, $choices) [pscustomobject]@{ Help = $help; Default = $default; Choices = @($choices) } }
    [ordered]@{
        # Display
        REBAR_RESOLUTION = & $s "The size the game renders its window and picture at. Lower sizes use less video memory. With Ultrawide on and this left at the game's own, Play uses the primary display's native size." "the game's own" @(
            (& $c "2160p" "3840x2160 (4K)" "4k"), (& $c "1440p" "2560x1440"), (& $c "1080p" "1920x1080"), (& $c "936p" "1664x936"), (& $c "720p" "1280x720"),
            (& $c "3440x1440" "3440x1440"), (& $c "3840x2400" "3840x2400"), (& $c "2560x1600" "2560x1600"), (& $c "1920x1200" "1920x1200"),
            (& $c "1680x1050" "1680x1050"), (& $c "1280x800" "1280x800"),
            (& $c "5120x2160" "5120x2160 (21:9)"), (& $c "5120x1440" "5120x1440 (32:9)"), (& $c "3840x1600" "3840x1600 (21:9)"), (& $c "3840x1080" "3840x1080 (32:9)"), (& $c "2880x1920" "2880x1920 (3:2)"),
            (& $c "2880x1800" "2880x1800 (16:10)"), (& $c "2560x1080" "2560x1080 (21:9)"), (& $c "2160x1440" "2160x1440 (3:2)"), (& $c "1600x1200" "1600x1200 (4:3)"), (& $c "1600x900" "1600x900"),
            (& $c "1440x1080" "1440x1080 (4:3)"), (& $c "1440x900" "1440x900 (16:10)"), (& $c "1280x960" "1280x960 (4:3)"))
        REBAR_DISPLAY_MODE = & $s "Windowed, or a borderless window that covers the whole monitor. There is no separate exclusive full screen: it is the same as borderless." "windowed" @(
            (& $c "windowed" "Windowed"), (& $c "borderless" "Borderless full screen" "fullscreen,exclusive,borderless-fullscreen"))
        REBAR_FRAME_RATE = & $s "The most frames a second the game renders. Frame generation multiplies it: 60 with 3x shows 180." "the game's own (30)" @(
            (& $c "20" "20"), (& $c "30" "30"), (& $c "40" "40"), (& $c "60" "60"), (& $c "90" "90"), (& $c "120" "120"), (& $c "144" "144"), (& $c "165" "165"), (& $c "240" "240"), (& $c "1000" "Unlimited" "" "No cap: as many frames as the PC renders (sent as 1000)."))
        REBAR_FRAME_PACING = & $s "Keeps frames evenly spaced when the game runs below the frame-rate limit (CPU-bound). May add a little input delay. Frame generation, Reflex and the native cap are handled for you." "on" @(
            (& $c "0" "Off" "off,false,no"), (& $c "1" "On" "on,true,yes"))
        REBAR_SWAPCHAIN_BUFFERS = & $s "Back buffers the game's own swap chain uses. 3 (triple buffering) is the default and smooths presents; 2 saves a little memory, 4 adds depth." "3" @(
            (& $c "2" "2"), (& $c "3" "3 (default)"), (& $c "4" "4"))
        REBAR_NO_LETTERBOX = & $s "Removes the black bars at the top and bottom of cutscenes and the idle camera." "off" @($off, $on)
        REBAR_HDR = & $s "HDR10 output. Needs HDR turned on in Windows." "off" @($off, $on)
        REBAR_HDR_PAPER_WHITE = & $s "How bright the HUD and the menus are on an HDR10 output, in nits. F10 changes it while playing." "150" @(
            (& $c "80" "80"), (& $c "100" "100"), (& $c "120" "120"), (& $c "150" "150"), (& $c "203" "203"), (& $c "250" "250"), (& $c "300" "300"), (& $c "400" "400"), (& $c "500" "500"))
        REBAR_HDR_MAX_NITS = & $s "The display's peak brightness the game's HDR aims at, in nits. Takes effect at the next start." "what the display reports" @(
            (& $c "400" "400"), (& $c "600" "600"), (& $c "800" "800"), (& $c "1000" "1000"), (& $c "1500" "1500"), (& $c "2000" "2000"), (& $c "4000" "4000"), (& $c "10000" "10000"))
        REBAR_EXPOSURE = & $s "Brightness of the finished picture, in EV steps: below 0 is darker, above 0 brighter. F10 changes it while playing." "0.0" @(
            (& $c "-2.0" "-2.0"), (& $c "-1.5" "-1.5"), (& $c "-1.0" "-1.0"), (& $c "-0.75" "-0.75"), (& $c "-0.5" "-0.5"), (& $c "-0.25" "-0.25"), (& $c "0.0" "0.0" "0"),
            (& $c "0.25" "+0.25" "+0.25"), (& $c "0.5" "+0.5" "+0.5"), (& $c "0.75" "+0.75" "+0.75"), (& $c "1.0" "+1.0" "+1.0,1"), (& $c "1.5" "+1.5" "+1.5"), (& $c "2.0" "+2.0" "+2.0,2"))
        REBAR_NO_TEARING = & $s "Tearing is allowed by default, which variable refresh (G-Sync, FreeSync) needs. Turn it off only if you see a tear line." "allowed" @(
            (& $c "1" "Never tear" "on,true,yes"))
        REBAR_VSYNC = & $s "Locks presentation to monitor vertical sync (off allows unlocked / VRR presentation)." "off" @($off, $on)
        REBAR_STRETCH = & $s "On a window that is not 16:9, keep the picture's shape with black bars, or stretch it to fill." "keep shape (black bars)" @(
            (& $c "0" "Keep shape (black bars)"), (& $c "1" "Stretch to fill"))
        REBAR_BORDERLESS_STRETCH = & $s "In borderless mode under Wine (or when set), stretch the picture to fill the monitor instead of letterboxing." "letterbox (except Wine)" @(
            (& $c "1" "Stretch to fill" "on,true,yes"))
        REBAR_BORDERLESS_COMPOSED = & $s "In borderless mode, keep the window one pixel short of the monitor so Windows keeps compositing it (Composed Flip) instead of handing the screen straight to the game (Independent Flip). It avoids the gray screen, the monitors dropping out and the PC freezing for a while when the game starts in borderless, most often with frame generation or HDR, so it is on by default and recommended. The taskbar shows along the bottom row and the picture loses one row. Turn it off to cover the monitor exactly." "on (recommended)" @(
            (& $c "1" "Keep compositing (recommended)" "on,true,yes"), (& $c "0" "Cover the monitor exactly" "off,false,no"))
        REBAR_BORDERLESS_EXACT = & $s "In borderless mode, always cover the whole monitor, even with Keep compositing, Never tear or a picture larger than the monitor." "off" @($off, $on)
        REBAR_ULTRAWIDE = & $s "Native ultrawide camera and HUD aspect scaling for 21:9 and 32:9 monitors." "off" @($off, $on)
        REBAR_DARK_TITLE = & $s "The colour of the window's title bar." "follow Windows" @(
            (& $c "auto" "Follow Windows"), (& $c "1" "Dark"), (& $c "0" "Light"))
        # Upscaling
        REBAR_UPSCALER = & $s "What upscales the picture. DLSS is sharpest on NVIDIA RTX cards; FSR and Intel XeSS 3.0.2 work on any card. Frame generation needs one of them." "DLSS where it can run, else FSR" @(
            (& $c "dlss" "DLSS (NVIDIA RTX)" "1"), (& $c "fsr" "AMD FSR 3/4 (any card)" "2"), (& $c "xess" "Intel XeSS 3.0.2 (any card)" "3,4"), (& $c "off" "The game's own" "0" "No upscaler of the layer's: frame generation cannot run."))
        REBAR_UPSCALER_SCALE = & $s "How large the game renders before the upscaler: lower is faster, higher is sharper." "performance (50%)" @(
            (& $c "native" "Native (100%)"), (& $c "ultra quality" "Ultra quality (77%)"), (& $c "quality" "Quality (67%)"), (& $c "balanced" "Balanced (58%)"), (& $c "performance" "Performance (50%)"), (& $c "ultra performance" "Ultra performance (33%)"))
        REBAR_FSR_AUTO_EXPOSURE = & $s "AMD FSR only, experimental: turns FSR's automatic exposure off. Leave it at the default unless the picture's brightness pumps with FSR." "the game's choice" @(
            (& $c "0" "Off" "off,false,no"))
        REBAR_SHARPENING = & $s "Sharpening of the upscaled picture: FSR's own under FSR, NVIDIA Image Scaling under DLSS, none with the game's own upscaler. F10 changes it while playing." "0.2" @(
            (& $c "0" "Off" "off"), (& $c "0.1" "10%"), (& $c "0.2" "20%"), (& $c "0.3" "30%"), (& $c "0.4" "40%"), (& $c "0.5" "50%"), (& $c "0.6" "60%"), (& $c "0.7" "70%"), (& $c "0.8" "80%"), (& $c "0.9" "90%"), (& $c "1" "100%" "1.0"))
        REBAR_SHARPENER = & $s "Which sharpening filter runs after upscaling: RCAS avoids halos and damps RT grain (default); NIS is NVIDIA Image Scaling in linear HDR; CAS adds extra micro-contrast and needs DLSS." "RCAS" @(
            (& $c "rcas" "RCAS"), (& $c "nis" "NIS"), (& $c "cas" "CAS"))
        REBAR_RR = & $s "NVIDIA DLSS Ray Reconstruction in place of the title's spatial RT denoisers. Needs nvngx_dlssd.dll in the runtimes." "off" @($off, $on)
        REBAR_RR_PRESET = & $s "Which DLSS Ray Reconstruction model the game asks NVIDIA for (a preset letter), when Ray Reconstruction is on. F is what Rebar asks for on its own; default leaves the choice to NVIDIA. Read at start." "F" @(
            (& $c "default" "NVIDIA's default"), (& $c "A" "A"), (& $c "B" "B"), (& $c "C" "C"), (& $c "D" "D"), (& $c "E" "E"), (& $c "F" "F"), (& $c "G" "G"),
            (& $c "J" "J"), (& $c "K" "K"), (& $c "L" "L"), (& $c "M" "M"))
        REBAR_DLSS_PRESET = & $s "Which DLSS model the upscaler asks NVIDIA for. K is what Rebar asks for on its own; M is the newest transformer model, J and L are others. Read at start." "K" @(
            (& $c "J" "J"), (& $c "K" "K"), (& $c "L" "L"), (& $c "M" "M"), (& $c "A" "A"), (& $c "B" "B"), (& $c "C" "C"), (& $c "D" "D"), (& $c "E" "E"))
        REBAR_DLSS_INT8 = & $s "Hardware INT8 Tensor Core kernels for DLSS SR and Ray Reconstruction on RTX 20/30 (dlssg_sm86). Off keeps stock FP16." "off" @(
            (& $c "off" "Off (stock FP16)" "0,false,no"),
            (& $c "auto-precision" "Auto Precision (INT8)"),
            (& $c "auto-performance" "Auto Performance (INT8 2:4)"),
            (& $c "m-int8" "Preset M Precision (INT8)"),
            (& $c "m-perf" "Preset M Performance (INT8 2:4)"),
            (& $c "l-int8" "Preset L Precision (INT8)"),
            (& $c "l-perf" "Preset L Performance (INT8 2:4)"))
        REBAR_DLSS_INT8_FG = & $s "When DLSS INT8 is on, whether its package also does frame generation (the MFG Unlocker is then not loaded; the two crash together)." "automatic" @(
            (& $c "1" "On" "on,true,yes"), (& $c "0" "Off" "off,false,no"))
        REBAR_FSR_PRE_EXPOSURE = & $s "AMD FSR only, experimental: the exposure FSR is told the picture has. Leave it at the default unless FSR's picture is too dark or too bright." "the game's own" @(
            (& $c "0.25" "0.25"), (& $c "0.5" "0.5"), (& $c "1.0" "1.0"), (& $c "2.0" "2.0"))
        REBAR_MIP_BIAS = & $s "Optional texture LOD bias added to the title's samplers. Negative values make textures sharper; auto follows the render-to-display ratio." "off (the title's own)" @(
            (& $c "auto" "Auto"), (& $c "-1.5" "-1.5"), (& $c "-1.0" "-1.0"), (& $c "-0.5" "-0.5"), (& $c "0" "0"), (& $c "0.5" "+0.5"), (& $c "1.0" "+1.0"))
        # Frame generation
        REBAR_FRAME_GENERATION = & $s "How many frames are shown for each frame the game renders. Higher is smoother; needs an upscaler of the layer's (DLSS, FSR or XeSS). DLSS goes as high as the card and driver allow (6x on RTX 50); a card that takes fewer runs the most it takes. FSR is 2x and XeSS up to 4x." "off" @(
            (& $c "off" "Off" "0"), (& $c "2x" "2x" "1,2"), (& $c "3x" "3x" "3"), (& $c "4x" "4x" "4"), (& $c "5x" "5x" "5"), (& $c "6x" "6x" "6"))
        REBAR_FRAME_GENERATOR = & $s "What makes the generated frames: NVIDIA DLSS (Streamline; RTX 50 native MFG, RTX 20/30/40 via Universal MFG-Unlocker 1.7.3), AMD FSR (2x on any card), or Intel XeSS 3.0.2 (2x on NVIDIA/AMD, 2x-4x on Intel Arc)." "DLSS where it can, else FSR" @(
            (& $c "dlss" "DLSS (Streamline / MFG)" "1"), (& $c "fsr" "AMD FSR (2x, any card)" "2"), (& $c "xess" "Intel XeSS (2x any card, 2x-4x Arc)" "3,5"))
        REBAR_XESS_FG = & $s "Intel XeSS 3.0.2 Frame Generation multiplier (2x on NVIDIA/AMD/Intel, 3x-4x on Intel Arc). Requires Intel XeSS 3.0.2 downloaded." "off" @(
            (& $c "off" "Off" "0"), (& $c "2" "2x" "2x"), (& $c "3" "3x (Intel Arc)" "3x"), (& $c "4" "4x (Intel Arc)" "4x"))
        REBAR_REFLEX = & $s "NVIDIA Reflex lowers input latency. Boost also keeps the card at its highest clock. Streamline DLSS frame generation needs it on." "on" @(
            (& $c "off" "Off"), (& $c "on" "On"), (& $c "boost" "Boost"))
        REBAR_REFLEX_SLEEP = & $s "Reflex's wait before each frame. Turning it off can raise throughput a little at the cost of about one frame more latency; leave it on unless testing." "on" @(
            (& $c "0" "Off" "off,false,no"))
        REBAR_FRAME_WARP_MAX_DEG = & $s "Maximum camera rotation warp angle (degrees) for NVIDIA Reflex 2 Frame Warp. Under 2.0 deg keeps the clean single-pass gather kernel." "1.9" @(
            (& $c "0.8" "0.8 deg (subtle)"), (& $c "1.2" "1.2 deg"), (& $c "1.9" "1.9 deg (default)"), (& $c "2.5" "2.5 deg"), (& $c "3.5" "3.5 deg"))
        REBAR_FRAME_WARP_WITH_FG = & $s "Experimental: allow NVIDIA Reflex 2 Frame Warp to run alongside Frame Generation." "off" @($off, $on)
        REBAR_FG_HUDLESS = & $s "Keeps the HUD out of generated frames, so it does not smear. Turn it off only if the HUD looks wrong with frame generation." "on" @(
            (& $c "0" "Off" "off,false,no"))
        REBAR_SL_BUFFERS = & $s "Swap chain buffers while Streamline runs frame generation. Leave on Default unless testing pacing." "4" @(
            (& $c "2" "2 (RTX 50 default)"), (& $c "4" "4"), (& $c "6" "6"), (& $c "8" "8"))
        REBAR_MFG_UNLOCKER = & $s "Universal MFG-Unlocker 1.7.3 (MFGUnlocker.dll) unlocks Multi Frame Generation (3x-6x on RTX 40, 2x-6x on RTX 20/30) through NVIDIA Streamline. RTX 50 has native Blackwell MFG and does not need it. Do not combine with DLSS INT8 FG or XeSS FG." "off" @($off, (& $c "1" "On (auto-resolve DLL)" "on,true,yes"))
        REBAR_FG_PACE_MADE = & $s "Paces the shown frames from when the card made the first generated one, which removes the short-long judder of even multipliers. Turn it off only to compare." "on" @(
            (& $c "0" "Off" "off,false,no"))
        REBAR_STREAMLINE_VERIFY = & $s "Checks NVIDIA's signature on Streamline's files before loading them. Turn it off only for an unsigned test build of Streamline." "on" @(
            (& $c "0" "Off" "off,false,no"))
        REBAR_SLFG_NO_CAMERA = & $s "Streamline only, for comparing: gives the frame generator no camera. A driven car's bumper and wheels can flicker with it." "off" @($off, $on)
        # Picture
        REBAR_TEXTURE_DETAIL = & $s "Streamed texture detail. One or two levels lower saves video memory on a card that runs out." "full" @(
            (& $c "0" "Full" "full"), (& $c "1" "One level lower" "1 level down"), (& $c "2" "Two levels lower" "2 levels down"))
        REBAR_COLOR_FILTER = & $s "Reduces the yellow cast in the picture, live. 0% leaves the picture unchanged; 100% is the strongest correction." "0%" @(
            (& $c "0%" "0% (off)"), (& $c "25%" "25%"), (& $c "50%" "50%"), (& $c "75%" "75%"), (& $c "100%" "100%"))
        REBAR_FRAME_WAITABLE_TIMER = & $s "Waits for the next frame on a reusable high-resolution Windows timer instead of coarse sleeps. Turn it off only to compare." "on" @(
            (& $c "0" "Off" "off,false,no"), (& $c "1" "On" "on,true,yes"))
        REBAR_DRIVER_CACHE_WARM = & $s "Reads the NVIDIA driver's shader cache into memory at start. Auto skips it when free memory is short and the cache is not already mapped." "auto" @(
            (& $c "auto" "Auto"), (& $c "0" "Off" "off,false,no"), (& $c "1" "On" "on,true,yes"))
        REBAR_DSTORAGE_ZLIB_ROTATE = & $s "Keeps DirectStorage's decompressed zlib cache within its size limit by dropping the least recently used 256 MiB segments. Off by default on PCs with 16 GB of memory or less." "automatic" @(
            (& $c "0" "Off" "off,false,no"), (& $c "1" "On" "on,true,yes"))
        REBAR_DSTORAGE_TOPOLOGY_V2 = & $s "Picks DirectStorage worker counts from the PC's memory and cores (13 to 16 threads at most). Opt in." "off" @($off, $on)
        REBAR_TEXEVENTS_DEFER_BLOCKED = & $s "Texture reads settle one address at a time: unrelated textures keep landing while one waits (helps while driving)." "on" @(
            (& $c "0" "Off" "off,false,no"), (& $c "1" "On" "on,true,yes"))
        REBAR_TRANSIENT_KEEP_ON_STREAM = & $s "Keeps valid descriptor tables across texture streaming updates." "on" @(
            (& $c "0" "Off" "off,false,no"), (& $c "1" "On" "on,true,yes"))
        REBAR_STAND_PREFETCH = & $s "Prefetches staged descriptor entries before they are needed." "on" @(
            (& $c "0" "Off" "off,false,no"), (& $c "1" "On" "on,true,yes"))
        REBAR_DESCRIPTOR_COARSE_STRIPES = & $s "Groups descriptor sequence counters and sampler copies in larger stripes." "on" @(
            (& $c "0" "Off" "off,false,no"), (& $c "1" "On" "on,true,yes"))
        REBAR_THIN_EARLY_LARGE = & $s "Records the biggest pipelines first while the shaders are still being prepared." "on" @(
            (& $c "0" "Off" "off,false,no"), (& $c "1" "On" "on,true,yes"))
        REBAR_THIN_TAIL_BOOST = & $s "Boosts a single timed-out recording owner across 5 ms stalls." "on" @(
            (& $c "0" "Off" "off,false,no"), (& $c "1" "On" "on,true,yes"))
        REBAR_SUBRENDER_DEFER_WAKE = & $s "Recording workers wake only once the queue lock is released. Off wakes them at once." "on" @(
            (& $c "0" "Off" "off,false,no"), (& $c "1" "On" "on,true,yes"))
        REBAR_SUBRENDER_SKIP_YIELD = & $s "Skips the recording task's yield. Opt in, for testing." "off" @($off, $on)
        REBAR_MODS_DIR_ONLY = & $s "Loads mods only from the mods folder, with none of the game's own mod folders. For clean benchmark runs." "off" @($off, $on)
        REBAR_HUD_PLACEMENT = & $s "Experimental: where the radar sits on an ultrawide screen." "centered" @(
            (& $c "centered" "Centered"), (& $c "screen edges" "Screen edges"))
        REBAR_HUD_SCALE = & $s "Experimental: the radar's size." "100%" @(
            (& $c "50%" "50%"), (& $c "75%" "75%"), (& $c "100%" "100%"), (& $c "125%" "125%"), (& $c "150%" "150%"))
        REBAR_FIRST_PERSON = & $s "The game's own first-person view (F7 in game switches it too)." "off" @($off, $on)
        REBAR_DEPTH_OF_FIELD = & $s "Depth of field (circle of confusion). Off keeps distant scenes and backgrounds sharp. Applies on the next start for translated shaders." "on" @(
            (& $c "0" "Off" "off,false,no"), (& $c "1" "On" "on,true,yes"))
        REBAR_VIGNETTE = & $s "Corner darkening of the finished picture. Off removes it (translated composite on next start)." "on" @(
            (& $c "0" "Off" "off,false,no"), (& $c "1" "On" "on,true,yes"))
        REBAR_AIM_VIGNETTE = & $s "Extra dark vignette when aiming or driving fast (build 1.0.2.1). Off removes it." "on" @(
            (& $c "0" "Off" "off,false,no"), (& $c "1" "On" "on,true,yes"))
        REBAR_DARK_EDGES = & $s "Dark top/bottom/side screen gradients in the PostFX composite. Off removes them; re-enable if blocky artifacts appear." "on" @(
            (& $c "0" "Off" "off,false,no"), (& $c "1" "On" "on,true,yes"))
        REBAR_HEAT_HAZE = & $s "Heat shimmer distortion in early composite and scattering. Off skips it while keeping sky/atmosphere." "on" @(
            (& $c "0" "Off" "off,false,no"), (& $c "1" "On" "on,true,yes"))
        REBAR_OVERLAY_THEME = & $s "Colour theme of the in-game F9 / F10 overlay." "rebar" @(
            (& $c "rebar" "Rebar (the launcher's colours)"), (& $c "ember" "Ember"), (& $c "obsidian" "Obsidian"), (& $c "paper" "Paper"), (& $c "vice" "Vice"),
            (& $c "ocean" "Ocean"), (& $c "leonida" "Leonida"), (& $c "zinc" "Zinc"), (& $c "chalk" "Chalk"), (& $c "ink" "Ink"))
        REBAR_PANEL_POSITION = & $s "Which corner of the screen shows the F9 performance overlay." "top left" @(
            (& $c "top-left" "Top left"), (& $c "top-right" "Top right"), (& $c "bottom-left" "Bottom left"), (& $c "bottom-right" "Bottom right"))
        REBAR_MENU_SCALE = & $s "Size of the F10 settings menu and its text. The menu stays centered." "100%" @(
            (& $c "75%" "75%"), (& $c "80%" "80%"), (& $c "85%" "85%"), (& $c "90%" "90%"), (& $c "95%" "95%"),
            (& $c "100%" "100%"), (& $c "105%" "105%"), (& $c "110%" "110%"), (& $c "115%" "115%"))
        REBAR_OVERLAY_OPACITY = & $s "How solid the F9, F10 and notice backgrounds are. Lower values show more of the game. Text stays solid." "80%" @(
            (& $c "40%" "40%"), (& $c "50%" "50%"), (& $c "60%" "60%"), (& $c "70%" "70%"), (& $c "80%" "80%"),
            (& $c "90%" "90%"), (& $c "100%" "100%"))
        REBAR_DRAW_SCALE = & $s "World draw distance multiplier (higher draws farther objects at higher CPU/GPU cost)." "1.0" @(
            (& $c "0.6" "0.6x"), (& $c "0.8" "0.8x"), (& $c "1.0" "1.0x (default)"), (& $c "1.25" "1.25x"), (& $c "1.5" "1.5x (the most)"))
        REBAR_CROWD_DENSITY = & $s "Pedestrian crowd density multiplier." "1.0" @(
            (& $c "0.0" "0.0x (off)"), (& $c "0.5" "0.5x"), (& $c "0.75" "0.75x"), (& $c "1.0" "1.0x (default)"), (& $c "1.5" "1.5x (the most)"))
        REBAR_TRAFFIC_DENSITY = & $s "Vehicle traffic density multiplier." "1.0" @(
            (& $c "0.0" "0.0x (off)"), (& $c "0.5" "0.5x"), (& $c "0.75" "0.75x"), (& $c "1.0" "1.0x (default)"), (& $c "1.5" "1.5x (the most)"))
        REBAR_TITLE_DENOISERS = & $s "The title's own temporal reflection/GI denoisers. Off disables them (Ray Reconstruction usually replaces them); reflections keeps filter passes only." "on" @(
            (& $c "0" "Off" "off"), (& $c "reflections" "Reflections only"), (& $c "1" "On" "on"))
        # Controls
        REBAR_CONTROLS = & $s "Mouse and keyboard, a controller, or automatic (mouse and keyboard until a controller is used)." "automatic" @(
            (& $c "auto" "Automatic"), (& $c "mnk" "Mouse and keyboard"), (& $c "pad" "Controller"))
        REBAR_DUALSENSE = & $s "PlayStation DualSense/DS4 native HID reader: Automatic uses HID when no XInput pad is connected, On reads DualSense alongside XInput, Off disables native HID." "automatic" @(
            (& $c "1" "Native HID (always)" "on"), (& $c "0" "Off" "off,false,no"))
        REBAR_DS_SDL = & $s "Use SDL3 (requires SDL3.dll) for PlayStation controllers instead of native HID (no adaptive triggers/lightbar)." "off" @($off, $on)
        REBAR_MNK = & $s "Mouse and keyboard as a pad (bindings.ini). Off disables MnK even when Controls is Automatic or Mouse and keyboard." "on" @(
            (& $c "0" "Off" "off,false,no"), (& $c "1" "On" "on,true,yes"))
        REBAR_MNK_BINDINGS = & $s "Explicit bindings.ini for MnK. Default searches beside rebar.exe, under Data, and LocalAppData. Use Browse bindings.ini on this page to pick a file." "searched" @(
            (& $c "bindings.ini" "Beside rebar.exe"))
        REBAR_PROMPTS = & $s "Which button icons the game shows." "automatic" @(
            (& $c "auto" "Automatic"), (& $c "keys" "Keyboard keys"), (& $c "xbox" "Xbox"), (& $c "playstation" "PlayStation"))
        REBAR_MOUSE_SENS = & $s "Mouse look speed, as a multiplier." "1.0" @(
            (& $c "0.5" "0.5"), (& $c "0.75" "0.75"), (& $c "1.0" "1.0"), (& $c "1.25" "1.25"), (& $c "1.5" "1.5"), (& $c "2.0" "2.0"))
        REBAR_ADS_SENS = & $s "Look speed while aiming a weapon, as a multiplier." "1.0" @(
            (& $c "0.25" "0.25"), (& $c "0.5" "0.5"), (& $c "0.75" "0.75"), (& $c "1.0" "1.0"), (& $c "1.5" "1.5"), (& $c "2.0" "2.0"))
        REBAR_MOUSE_INVERT_Y = & $s "Inverts up and down mouse look." "off" @($off, $on)
        REBAR_MOUSE_CAMERA = & $s "Direct moves the camera 1:1 with the mouse, with no dead zone or smoothing. Stick turns the mouse into a right stick, as the game was made for." "direct 1:1" @(
            (& $c "direct" "Direct 1:1" "1,native"), (& $c "stick" "Stick emulation" "0,off"))
        REBAR_WALK_SCALE = & $s "How far the left stick goes while the walk key is held: lower is slower." "0.4" @(
            (& $c "0.25" "0.25"), (& $c "0.4" "0.4"), (& $c "0.6" "0.6"), (& $c "0.8" "0.8"), (& $c "0.95" "0.95"))
        REBAR_LMB_MELEE = & $s "On foot and unarmed, the left mouse button also punches." "off" @($off, $on)
        REBAR_WHEEL_SCROLL_INVERT = & $s "Reverses the mouse wheel when cycling weapons and radio stations." "off" @($off, $on)
        REBAR_MAP_MOUSE = & $s "The mouse on the world map: click for a waypoint, drag to pan, wheel to zoom. Wheel only keeps the cursor hidden and uses the wheel to zoom." "on" @(
            (& $c "wheel" "Wheel only"), (& $c "0" "Off"))
        REBAR_KEYBOARD_DRIVING = & $s "Drive with the keyboard: W and S for gas and brake, A and D to steer, Space for the handbrake." "on in Classic PC, else off" @($off, $on)
        REBAR_VEHICLE_AUTO_CENTER = & $s "Whether the car camera swings back behind the car. After 1.5 s waits that long after you move the mouse." "on" @(
            (& $c "1" "On" "on"), (& $c "auto" "After 1.5 s"), (& $c "0" "Off" "off"))
        REBAR_STICK_DRAG_RANGE = & $s "How far the mouse moves for a full stick in puzzles that drag a stick: lower is more sensitive." "400" @(
            (& $c "100" "100"), (& $c "200" "200"), (& $c "400" "400"), (& $c "800" "800"), (& $c "1600" "1600"))
        REBAR_WALK_KEY = & $s "A key to hold to walk: the left stick then goes only as far as Walk speed. A walk line in controls.ini wins over it." "none" @(
            (& $c "G" "G"), (& $c "C" "C"), (& $c "V" "V"), (& $c "X" "X"), (& $c "Z" "Z"))
        REBAR_FLIGHT_MOUSE = & $s "In an aircraft's pilot seat, with flight keys bound in controls.ini, the mouse flies pitch and roll instead of turning the camera. Game build 1.0.2.1." "off" @($off, $on)
        # DualSense
        REBAR_DS_TRIGGERS = & $s "PS5 adaptive triggers, light bar and rumble on a DualSense. Automatic turns them on while a PlayStation pad is connected." "automatic" @(
            (& $c "1" "On" "on"), (& $c "0" "Off" "off"), (& $c "2" "Test: fixed strong" "" "A test: a fixed strong trigger effect."), (& $c "3" "Test: PS5 demo" "" "A test: cycles PS5 trigger presets."))
        REBAR_DS_TRIGGER_STRENGTH = & $s "How strong the adaptive trigger effects are." "strong" @(
            (& $c "strong" "Strong"), (& $c "medium" "Medium"), (& $c "weak" "Weak"), (& $c "off" "Off"))
        REBAR_DS_HAPTICS = & $s "DualSense haptic rumble through its actuators (USB). Automatic starts it when a PlayStation pad is connected." "automatic" @(
            (& $c "1" "On" "on"), (& $c "0" "Off" "off"))
        REBAR_HAPTICS_GAIN_DB = & $s "How strong the DualSense haptic rumble is, in dB. F10 > Controls changes it while playing (0 to +14)." "+8 dB" @(
            (& $c "-12" "-12 dB"), (& $c "-6" "-6 dB"), (& $c "0" "0 dB"), (& $c "4" "+4 dB"), (& $c "8" "+8 dB" "8.0"), (& $c "12" "+12 dB"), (& $c "14" "+14 dB"), (& $c "18" "+18 dB"), (& $c "24" "+24 dB"))
        REBAR_DS_TRIGGER_RUMBLE = & $s "The trigger feel used where the game asks only for trigger rumble: a vibration, or a rigid wall." "vibration" @(
            (& $c "wall" "Rigid wall"))
        REBAR_DS_LIGHTBAR = & $s "The DualSense light bar's colour. By default it follows the game (police lights, character colours). A colour of your own (#RRGGBB) can be set in the switch list." "the game's colours" @(
            (& $c "blue" "Blue"), (& $c "red" "Red"), (& $c "amber" "Amber"), (& $c "magenta" "Magenta"), (& $c "white" "White"), (& $c "off" "Off"))
        REBAR_DS_TOUCHPAD = & $s "Touchpad gestures: pan and pinch-zoom on the map, and swipes as the D-pad in play. Split also makes a right-half click the Menu button." "map and swipes" @(
            (& $c "auto" "Map and swipes" "on,1"), (& $c "map" "Map only"), (& $c "split" "Map, swipes and split click"), (& $c "0" "Off" "off"))
        # Startup
        REBAR_SKIP_INTRO = & $s "Skips the intro movie and goes straight to the menu." "off" @($off, $on)
        REBAR_SKIP_BINK = & $s "Skips movies: the ones that play once (logos, intros), or all of them, which leaves the menu backgrounds dark." "off" @(
            (& $c "0" "Off"), (& $c "1" "Logos and intros"), (& $c "all" "All (menus go dark)"))
        REBAR_LANGUAGE = & $s "The language of the layer's menu, overlay and messages." "Windows' language" @(
            (& $c "auto" "Windows' language"), (& $c "en" "English"), (& $c "de" "German"), (& $c "fr" "French"), (& $c "es" "Spanish"), (& $c "it" "Italian"), (& $c "pl" "Polish"),
            (& $c "pt-BR" "Portuguese (Brazil)"), (& $c "ru" "Russian"), (& $c "tr" "Turkish"), (& $c "zh-CN" "Chinese (Simplified)"), (& $c "zh-TW" "Chinese (Traditional)"))
        REBAR_GAME_LANGUAGE = & $s "Override the in-game language (BCP-47 tag) given to the title instead of your Windows system language." "system language" @(
            (& $c "auto" "System language"), (& $c "en-US" "English (US)"), (& $c "en-GB" "English (UK)"), (& $c "fr-FR" "French"), (& $c "de-DE" "German"),
            (& $c "es-ES" "Spanish (Spain)"), (& $c "es-MX" "Spanish (Mexico)"), (& $c "it-IT" "Italian"), (& $c "pt-BR" "Portuguese (Brazil)"),
            (& $c "pl-PL" "Polish"), (& $c "ru-RU" "Russian"), (& $c "ja-JP" "Japanese"), (& $c "ko-KR" "Korean"), (& $c "zh-CN" "Chinese (Simplified)"), (& $c "zh-TW" "Chinese (Traditional)"))
        REBAR_NO_MODS = & $s "Loads the .dll and .asi files in the mods folder, or skips them." "load mods" @(
            (& $c "0" "Load mods"), (& $c "1" "Skip mods"))
        REBAR_OWNED_PACK_ULTIMATE = & $s (Get-OwnedPackCatalog)["REBAR_OWNED_PACK_ULTIMATE"].Help "off" @($off, $on)
        REBAR_OWNED_PACK_VICE_CITY = & $s (Get-OwnedPackCatalog)["REBAR_OWNED_PACK_VICE_CITY"].Help "off" @($off, $on)
        REBAR_TRAINER = & $s "Lets the Z-ROX trainer talk to the game." "off" @($off, $on)
        # Audio
        REBAR_DSP_REVERB = & $s "The game's convolution reverb. Off passes the sound through without it: for comparing audio stutter, but it changes the sound." "on" @(
            (& $c "0" "Off" "off,false,no"))
        REBAR_AUDIO_ASYNC = & $s "Opus decode and DSP convolution on dedicated threads (default on). Off puts that work back on the title's threads." "on" @(
            (& $c "0" "Off" "off,false,no"), (& $c "1" "On" "on,true,yes"))
        REBAR_AUDIO_PRIORITY = & $s "Raises the priority of the audio mixer thread." "on" @($off, $on)
        REBAR_AUDIO_BUFFER_MS = & $s "Audio lead buffer in milliseconds (60 to 500). Unset is 60. Off decodes only what the ring needs." "60" @(
            (& $c "0" "Off" "off"), (& $c "60" "60 ms"), (& $c "80" "80 ms"), (& $c "100" "100 ms"), (& $c "150" "150 ms"), (& $c "200" "200 ms"), (& $c "300" "300 ms"), (& $c "500" "500 ms"))
        REBAR_XMA_HOLD_MS = & $s "How long an XMA voice waits after its input goes dry before the tail is flushed." "50" @(
            (& $c "0" "Off" "off"), (& $c "50" "50 ms"), (& $c "100" "100 ms"), (& $c "200" "200 ms"), (& $c "500" "500 ms"))
        REBAR_XMA_REFILL = & $s "After an XMA voice has ended, a new input buffer starts it again." "on" @($off, $on)
        REBAR_XMA_PRIORITY = & $s "Priority of the XMA decoder threads when audio priority is off. Above normal is the default." "above normal" @(
            (& $c "2" "Highest"), (& $c "1" "Above normal"), (& $c "0" "Normal"), (& $c "-1" "Below normal"), (& $c "-2" "Lowest"))
        # Shaders
        REBAR_PRELOAD_THREADS = & $s "How many processors compile shaders in the background. More is faster but each uses about 0.5 GB of memory while compiling." "set by your processors and memory" @(
            (& $c "low" "Low (a quarter)"), (& $c "medium" "Medium (half)" "med"), (& $c "high" "High (three quarters)"), (& $c "full" "Full (all)" "max"))
        REBAR_LAZY_PIPELINES = & $s "Skip eager preloading of listed pipelines. A developer/benchmark shortcut: keep Off for normal play to avoid 2-8 s single-threaded compile freezes." "off" @($off, $on)
        REBAR_WAIT_PIPELINES = & $s "Force synchronous waits for pipelines even on depth-tested world draws." "off" @($off, $on)
        REBAR_PIPELINE_HOLD_PRIORITY = & $s "Priority of the shader compiling while the game waits at its menu the first time. Normal is about 3% faster but slows everything else on the PC." "below normal" @(
            (& $c "below" "Below normal"), (& $c "normal" "Normal"))
        REBAR_PIPELINE_BLOBS = & $s "Keeps compiled shaders on disk so later starts are fast. Off compiles everything again every run (a workaround for Linux with AMD)." "on" @(
            (& $c "1" "On"), (& $c "0" "Off"))
        REBAR_WARM_MANIFEST = & $s "Remembers which compiled shaders are on disk, so a start skips them without translating first. Verify translates them anyway and repairs wrong entries." "on" @(
            (& $c "0" "Off" "off,false,no"), (& $c "verify" "Verify"))
        REBAR_QUAD_PREWARM = & $s "Also compiles the fade-in version of every shader up front. Fewer hitches the first time things fade in, at the cost of memory." "off" @($off, $on)
        REBAR_KEEP_DRAWN_PIPELINES = & $s "Keeps the shaders that earlier runs drew in memory, so they cause no hitch the first time. Pauses itself when memory runs low." "on" @(
            (& $c "0" "Off" "off,false,no"))
        REBAR_KEEP_GRAPHICS_PIPELINES = & $s "Keeps every warmed shader in memory for even fewer hitches. Only with 64 GB of memory or more." "off" @($off, $on)
        REBAR_NVIDIA_SHADOW_REPLACE = & $s "NVIDIA only: how one shadow shader is compiled. Automatic picks what works for your card; change it only to work around a crash." "automatic" @(
            (& $c "auto" "Automatic"), (& $c "o3" "Optimized (-O3)" "1"), (& $c "od" "Unoptimized (-Od)"), (& $c "0" "Do not replace"))
        REBAR_PIPELINE_WAIT_MS = & $s "Waits up to this long each frame for new shaders being compiled, so driving into new areas hitches less, at some frame time." "off" @(
            (& $c "0" "Off"), (& $c "2" "2 ms"), (& $c "4" "4 ms"), (& $c "8" "8 ms"), (& $c "16" "16 ms"))
        REBAR_QUAD_VARIANT_WAIT = & $s "Waits for each fade-in shader to be compiled before drawing, as older versions did. Off draws with the base shader for a few frames instead of hitching for seconds." "off" @($off, $on)
        REBAR_PIPELINE_BLOBS_MEMORY_MB = & $s "When there is no folder for compiled shaders on disk, how much of them a run keeps in memory; the oldest go first." "1024 MB" @(
            (& $c "0" "None"), (& $c "512" "512 MB"), (& $c "1024" "1024 MB"), (& $c "2048" "2048 MB"), (& $c "4096" "4096 MB"))
        REBAR_HIDE_PIPELINE_BANNER = & $s "Hides the top-left shader compilation progress banner during play." "off" @($off, $on)
        REBAR_SHADER_REPLACE = & $s "Replacement shaders the layer draws for ray-traced shadows and reflections. Off runs every shader as translated, with no replacement folder." "the built-in folder" @(
            (& $c "0" "Off" "off,false,no" "Every shader runs as translated."))
        # Performance
        REBAR_ASYNC_COMPUTE = & $s "Runs async compute workloads on the separate D3D12 compute queue (off serializes onto graphics)." "on" @(
            (& $c "1" "On" "on,true,yes"), (& $c "0" "Off" "off,false,no"))
        REBAR_KEEP_WORLD_LOAD = & $s "Keeps the shaders the game makes while the world loads, which removes a long hitch at world entry." "off" @($off, $on)
        REBAR_TITLE_MEMORY = & $s "What the game is told it uses: everything the process uses, or only its own memory." "everything" @(
            (& $c "process" "Everything"), (& $c "title" "Only the game's own"))
        REBAR_RESIDENCY_PRIORITY = & $s "Tells Windows which video memory matters most, so it moves cold textures out first on 6 to 12 GB cards." "on" @(
            (& $c "0" "Off" "off,false,no"))
        REBAR_TEXTURE_AT_CACHE = & $s "Experimental: a small cache that cuts lock waiting on draws. Tested only on Linux." "off" @(
            (& $c "1" "On" "on,true,yes"))
        REBAR_COPY_MEMO = & $s "Experimental: remembers repeated lookups within a draw list. Tested only on Linux." "off" @(
            (& $c "1" "On" "on,true,yes"))
        REBAR_FAST_HEAP_TABLES = & $s "A faster check of descriptor heaps on each draw. Turn it off only to test." "on" @((& $c "0" "Off" "off"))
        REBAR_OPT_COPY_BATCH = & $s "Merges memory copies into fewer, larger ones. Turn it off only to test." "on" @((& $c "0" "Off" "off"))
        REBAR_OPT_VIEW_MIRROR = & $s "Skips repeated graphics calls that change nothing. Turn it off only to test." "on" @((& $c "0" "Off" "off"))
        REBAR_OPT_LIST_REUSE = & $s "Skips redundant work when command lists are reused. Turn it off only to test." "on" @((& $c "0" "Off" "off"))
        REBAR_OPT_RELEASE_HELD = & $s "Frees finished uploads on a background thread with less locking. Turn it off only to test." "on" @((& $c "0" "Off" "off"))
        REBAR_DESCRIPTOR_STRIPES = & $s "Experimental: how many locks guard descriptor writes. More can help when many threads write at once." "64 locks" @(
            (& $c "0" "64 locks"), (& $c "1" "Up to 1,024"), (& $c "2" "Up to 16,384"))
        REBAR_HEAP_SCATTER = & $s "Compute scatter path for disjoint heap-feed writes." "off" @(
            (& $c "1" "On" "on,true,yes"))
        REBAR_COLD_SKIP = & $s "Skip refreshing host shadow chunks with no title writes since the last walk." "on" @(
            (& $c "0" "Off" "off,false,no"), (& $c "1" "On" "on,true,yes"), (& $c "alt" "Alternate"))
        REBAR_SWEEP = & $s "Thread-local sweep-free retirement of GPU objects. Turn it off only to test." "on" @(
            (& $c "0" "Off" "off,false,no"))
        REBAR_VIEW_STRIPES = & $s "Striped descriptor-record locks instead of one mutex per heap." "off" @(
            (& $c "1" "On" "on,true,yes"))
        REBAR_BURY_LAG = & $s "How many frames deferred retirement waits before sweeping free GPU objects." "64 frames" @(
            (& $c "0" "0"), (& $c "16" "16"), (& $c "32" "32"), (& $c "64" "64"), (& $c "128" "128"), (& $c "256" "256"))
        REBAR_OPT_FENCE_WAIT = & $s "Replaces the game's busy wait for the card with one that sleeps, which frees a processor core. Game build 1.0.2.1; turn it off only to test." "on" @(
            (& $c "0" "Off" "off,false,no"))
        REBAR_RESIDENCY_ALIAS_POOL = & $s "On cards with less than 10 GB, keeps the game's render targets at high priority so Windows does not move them off the card (an 8 GB card fell to a few frames a second without it). Needs Video memory priorities on." "on" @(
            (& $c "0" "Off" "off,false,no"))
        REBAR_SUBRENDER_WORKERS = & $s "Extra recording threads the title can use for parallel render work (its build has five). Six to eight can help busy scenes; five leaves the title as compiled." "the title's own (5)" @(
            (& $c "5" "5 (title default)"), (& $c "6" "6"), (& $c "7" "7"), (& $c "8" "8"))
        REBAR_DSTORAGE_WORKERS = & $s "Threads that decompress the game's data. More loads faster but takes memory; the default is set by your processors and memory." "set by your PC" @(
            (& $c "4" "4"), (& $c "6" "6"), (& $c "8" "8"), (& $c "12" "12"), (& $c "16" "16"), (& $c "24" "24"))
        REBAR_DSTORAGE_STAGING_MB = & $s "The buffer the game's data is staged in, in MB. Larger can help fast NVMe drives." "32 MB" @(
            (& $c "32" "32 MB"), (& $c "64" "64 MB"), (& $c "128" "128 MB"), (& $c "256" "256 MB"))
        REBAR_DSTORAGE_CACHE_GB = & $s "The most decoded DirectStorage data kept on disk in the cache folder (GiB). Zero means no cap." "256 GiB" @(
            (& $c "0" "Unlimited"), (& $c "64" "64 GiB"), (& $c "128" "128 GiB"), (& $c "256" "256 GiB"), (& $c "512" "512 GiB"))
        REBAR_KEPT_MIPS_MB = & $s "Memory kept for texture levels not in use, so a revisited area does not read them again. Off keeps none." "set by your card" @(
            (& $c "0" "Off"), (& $c "128" "128 MB"), (& $c "256" "256 MB"), (& $c "512" "512 MB"), (& $c "1024" "1024 MB"))
        REBAR_HOST_RAM_FLOOR_MB = & $s "The least free system memory for making a new copy of game data on the card; below it the copy stays in system memory." "768 MB" @(
            (& $c "0" "Off"), (& $c "512" "512 MB"), (& $c "768" "768 MB"), (& $c "1024" "1024 MB"), (& $c "2048" "2048 MB"))
        REBAR_OWNERLESS_VIEWS = & $s "How many view-table entries with no owner are kept before the oldest are dropped. With no cap the frame time doubles after about an hour." "1,048,576" @(
            (& $c "0" "Keep all (old behaviour)"), (& $c "262144" "262,144"), (& $c "1048576" "1,048,576"), (& $c "4194304" "4,194,304"))
        REBAR_WAIT_SPIN_US = & $s "Spins this many microseconds before the game's waits go to sleep. Uses more processor time and can lengthen a wait." "off" @(
            (& $c "0" "Off"), (& $c "25" "25 us"), (& $c "50" "50 us"), (& $c "100" "100 us"), (& $c "200" "200 us"))
        REBAR_GUARD_HOT = & $s "Memory the game writes again within this many milliseconds stays unguarded and is copied at each refresh instead: far cheaper under Wine." "20 under Wine, off elsewhere" @(
            (& $c "0" "Off"), (& $c "10" "10 ms"), (& $c "20" "20 ms"), (& $c "40" "40 ms"))
        # Fixes
        REBAR_WEATHER_FIX = & $s "Experimental: fixes the game's stuck weather (expired weather holds, weather locks that scripts leave behind) and sets the season of the story chapter reached. Weather still changes slowly, on the game's own schedule. Game build 1.0.2.1 only; read at start. Also F10 and settings.ini (weather_fix); a value here wins." "off" @($off, $on)
        REBAR_RAIN_FIX = & $s "Restores missing rain in free roam without changing mission weather (also rain_fix in settings.ini). On by default." "on" @($off, $on)
        REBAR_ALLOW_NO_RT = & $s "Starts the game on a card without DirectX ray tracing, which rebar otherwise refuses (exit code 78). Expect stalls or a crash in 3D scenes." "off" @($off, $on)
        REBAR_RT = & $s "Host ray tracing. Off keeps DXR bindings valid against an empty TLAS (broken lighting / bloom); only for GPUs without DXR." "hardware" @(
            (& $c "hardware" "Hardware"), (& $c "off" "Off" "0"))
        REBAR_RT_FAST_TRACE = & $s "Faster host ray-trace path. Turn it off only to compare." "on" @(
            (& $c "0" "Off" "off"), (& $c "1" "On" "on"))
        REBAR_TITLE_WATCHDOG = & $s "Quiets the game's 30-second watchdog, so a long stall is not ended as a crash at +0x23cf683. A real hang then stays a hang. Game build 1.0.2.1." "left alone" @(
            (& $c "0" "Quiet the watchdog"))
        REBAR_HOST_FLOAT = & $s "NVIDIA only, opt-in: faster float forms in the translated shaders. Shaders are translated again once for it." "off" @($off, $on)
        REBAR_WORKER_STACK_MB = & $s "Wine: stack size of the shader compile threads; vkd3d-proton can need more than the 2 MB default." "64 MB under Wine" @(
            (& $c "0" "2 MB (default elsewhere)"), (& $c "16" "16 MB"), (& $c "64" "64 MB"), (& $c "128" "128 MB"))
        REBAR_CVV = & $s "NVIDIA: lets the processor write video memory directly through Resizable BAR, where Windows does not offer it (RTX 20, or Windows 10 and before 24H2)." "off" @(
            (& $c "0" "Off" "off"), (& $c "1" "On" "on"))
        REBAR_AMD_GLASS_PREPASS = & $s "AMD: keeps the breakable glass shader, which is skipped on AMD because it can crash the driver." "off" @($off, $on)
        REBAR_PS_KEEP_WATERFALL = & $s "AMD RDNA 1 on Windows: keeps the console's own bounded waterfall loops in pixel shaders instead of collapsing them (avoids driver hangs). On automatically on those cards; leave it alone elsewhere." "on on Windows AMD without native barycentrics (RDNA 1), off elsewhere" @($off, $on)
        REBAR_WINE_NO_SPARSE = & $s "Linux (Wine): makes tiled buffers whole, to avoid an NVIDIA driver fault that took the whole PC down." "on under Wine, off elsewhere" @($off, $on)
        REBAR_AUDIO_LOCK = & $s "Keeps audio memory in RAM, so sound does not stutter after a long session pages it out." "off" @(
            (& $c "0" "Off" "off"), (& $c "1" "On"))
        # Diagnostics
        REBAR_DLSS_LOG = & $s "Writes NVIDIA DLSS's own messages to the log." "off" @($off, $on)
        REBAR_HAPTICS_LOG = & $s "Logs DualSense haptics rates and levels every 5 seconds." "off" @($off, $on)
        REBAR_PAD_EFFECTS_LOG = & $s "Logs the DualSense throttle trigger's changes." "off" @($off, $on)
        REBAR_NO_ADVISOR = & $s "Hides the start-up warnings about the NVIDIA shader heap and memory speed." "show warnings" @(
            (& $c "0" "Show warnings"), (& $c "1" "Hide warnings"))
        REBAR_LOOP_REPORT = & $s "Diagnostics builds: logs shader loops that hit their limit." "off" @($off, (& $c "1" "On"))
        REBAR_GPU_TIMING = & $s "Waits for the card after every submission, which is slow; for finding faults." "off" @($off, $on)
        REBAR_STACKS_AT_KILL = & $s "Logs every thread's stack when the game's watchdog ends a stuck run." "off" @($off, $on)
        REBAR_MEMORY_ORPHANS = & $s "Experimental: frees copies of buffers the game no longer uses." "off" @($off, $on)
        REBAR_D3D12_DEBUG = & $s "Turns on Windows' D3D12 debug layer (needs the Graphics Tools feature). Slow; for finding faults." "off" @($off, $on)
        REBAR_NAME_OBJECTS = & $s "Names graphics objects, for crash reports taken with tools such as Nsight." "off" @($off, $on)
        REBAR_RT_WHOLE = & $s "Makes ray tracing memory whole buffers, for frame captures." "off" @($off, $on)
        REBAR_CAPTURE_WORLD = & $s "With frame capture on, also saves frames while the world loads." "off" @($off, $on)
        REBAR_DUMP_TARGETS = & $s "Diagnostics builds, with frame capture on: saves the render targets of the listed frames." "off" @($off, $on)
        REBAR_PIX = & $s "Loads Microsoft PIX so it can attach to the game." "off" @($off, $on)
        REBAR_PIX_MARKERS = & $s "Passes the game's debug markers to capture tools. Automatic does it when PIX is attached." "automatic" @(
            (& $c "1" "Forward" "on,true,yes"), (& $c "log" "Log only"), (& $c "all" "Forward and log"), (& $c "0" "Off" "off,false,no"))
        REBAR_CARD_TIMES = & $s "Records the card's time by kind of work in play.log. It can raise the frame time: leave it off when measuring frame rate." "off" @($off, $on)
        REBAR_STALL_S = & $s "Seconds without a new frame before the stall watcher logs what every thread waits on (with their stacks at three times that)." "20 s" @(
            (& $c "0" "Off"), (& $c "3" "3 s (stacks at 9 s, before the title gives up)"), (& $c "5" "5 s"), (& $c "10" "10 s"), (& $c "20" "20 s"), (& $c "40" "40 s"), (& $c "60" "60 s"))
        REBAR_SESSION_WATCH = & $s "A play.log line a minute with the frame rate, the wait for the card and memory by pool, and a warning when the wait jumps." "on" @(
            (& $c "0" "Off" "off,false,no"))
        REBAR_AGILITY = & $s "Runs on Windows' own D3D12 instead of the bundled Agility SDK, to track down 0x887A0005." "the bundled Agility SDK" @(
            (& $c "0" "Windows' own D3D12"))
        REBAR_BYTE_VIEWS = & $s "Makes every buffer view by element instead of by byte offset, to track down 0x887A0005." "by byte offset" @(
            (& $c "0" "By element"))
        REBAR_MESH_EDGE_FLAGS = & $s "For testing shader translation: reads each mesh corner as a 9-bit index plus an edge flag." "off" @($off, (& $c "1" "On"))
    }
}

function Get-NotRunSwitches {
    # Documented switches that do nothing in a game run (offline translation, the build), so the
    # Game Settings page leaves them out; the switch list still takes them.
    # The current overlay reads panel_position, menu_scale and overlay_opacity instead of the
    # older panel colour, corner, opacity and small-detail switches.
    @("REBAR_HOST_NVIDIA", "REBAR_DXC_JOBS", "REBAR_PANEL_OPACITY", "REBAR_PANEL_CORNER", "REBAR_PANEL_COLOR", "REBAR_PANEL_SMALL_DETAIL") + @(Get-UnreadSwitches)
}

function Get-UnreadSwitches {
    # Documented switches no code in this engine reads (rebar.exe never looks at the variable, or only
    # lists its name among the shader cache's key words), so a row for one would show a choice that
    # changes nothing in the game. The Game Settings page leaves them out; the switch list still takes
    # them. The Settings tests scan the engine's sources, so a name leaves this list the day the engine
    # reads it, and no unread switch can be offered unlisted. The launcher's own switches (the add-on
    # ownership rows composed into REBAR_OWNED) are not here: the launcher reads those itself.
    @(
        "REBAR_ADS_SENS", "REBAR_AGILITY", "REBAR_ALLOW_NO_RT", "REBAR_AUDIO_LOCK", "REBAR_BYTE_VIEWS", "REBAR_CONTROLS",
        "REBAR_COPY_MEMO", "REBAR_CVV", "REBAR_DARK_TITLE", "REBAR_DESCRIPTOR_STRIPES", "REBAR_DSP_REVERB",
        "REBAR_DSTORAGE_STAGING_MB", "REBAR_EXPOSURE", "REBAR_FAST_HEAP_TABLES", "REBAR_FG_HUDLESS", "REBAR_FG_PACE_MADE",
        "REBAR_FLIGHT_MOUSE", "REBAR_FSR_AUTO_EXPOSURE", "REBAR_FSR_PRE_EXPOSURE", "REBAR_HUD_PLACEMENT", "REBAR_HUD_SCALE",
        "REBAR_KEEP_DRAWN_PIPELINES", "REBAR_KEEP_WORLD_LOAD", "REBAR_KEYBOARD_DRIVING", "REBAR_LANGUAGE", "REBAR_LMB_MELEE",
        "REBAR_MAP_MOUSE", "REBAR_MEMORY_ORPHANS", "REBAR_MOUSE_CAMERA", "REBAR_MOUSE_INVERT_Y", "REBAR_MOUSE_SENS",
        "REBAR_NO_ADVISOR", "REBAR_NVIDIA_SHADOW_REPLACE", "REBAR_OPT_COPY_BATCH", "REBAR_OPT_LIST_REUSE", "REBAR_OWNERLESS_VIEWS",
        "REBAR_PIPELINE_BLOBS", "REBAR_PIPELINE_BLOBS_MEMORY_MB", "REBAR_PIPELINE_WAIT_MS", "REBAR_PIX_MARKERS",
        "REBAR_PS_KEEP_WATERFALL", "REBAR_QUAD_PREWARM", "REBAR_REFLEX_SLEEP", "REBAR_RESIDENCY_PRIORITY", "REBAR_SESSION_WATCH",
        "REBAR_SKIP_BINK", "REBAR_SKIP_INTRO", "REBAR_SLFG_NO_CAMERA", "REBAR_STACKS_AT_KILL", "REBAR_STICK_DRAG_RANGE",
        "REBAR_STREAMLINE_VERIFY", "REBAR_STRETCH", "REBAR_TITLE_MEMORY", "REBAR_TRAINER", "REBAR_VEHICLE_AUTO_CENTER",
        "REBAR_WAIT_SPIN_US", "REBAR_WALK_KEY", "REBAR_WALK_SCALE", "REBAR_WHEEL_SCROLL_INVERT", "REBAR_XMA_PRIORITY",
        "REBAR_EXPOSURE_WAIT", "REBAR_EVEN_PACING", "REBAR_FSR_VERSION", "REBAR_FG_MIDFRAME", "REBAR_FSR_FG_VERSION",
        "REBAR_ANTILAG2", "REBAR_WHEEL_RADIAL_PANELS", "REBAR_MAP_DRAG_SENS", "REBAR_SMOOTH_STEERING", "REBAR_WARM_BAD",
        "REBAR_PATCH_WAITS", "REBAR_PACK_COPIES", "REBAR_UMA", "REBAR_UMA_SINGLE_COPY", "REBAR_INLINE_SMALL_COPIES",
        "REBAR_SWEEP_SETTLE", "REBAR_DEFER_DISCARDS", "REBAR_TITLE_TEXTURES_IN_HEAPS", "REBAR_OPT_RECORD_PRIORITY",
        "REBAR_D3D12_BACKGROUND", "REBAR_ALLOCATOR_PER_LIST", "REBAR_COMMITTED_GUARD", "REBAR_MESH_REST",
        "REBAR_INTEL_DEPTH16_AS_32", "REBAR_HOST_INTEL", "REBAR_GROUP_SYNC", "REBAR_LDS_WAVE_FENCE", "REBAR_TABLE_ATOMICS",
        "REBAR_SAFE_MODE", "REBAR_SAFE_STRICT", "REBAR_CRASH_DUMP", "REBAR_OWNED_COPY_STATS", "REBAR_COMMITTED_RT_PLACED_TEST"
    )
}

function Get-SwitchRowNames {
    # Plain names for the Game Settings rows whose switch name reads badly as words.
    @{
        REBAR_NO_TEARING = "Tearing"; REBAR_STRETCH = "Picture shape"; REBAR_BORDERLESS_STRETCH = "Borderless stretch"
        REBAR_BORDERLESS_COMPOSED = "Borderless: keep compositing"; REBAR_BORDERLESS_EXACT = "Borderless: cover exactly"
        REBAR_ULTRAWIDE = "Ultrawide"; REBAR_DARK_TITLE = "Title bar"
        REBAR_UPSCALER_SCALE = "Upscaler quality"; REBAR_FSR_AUTO_EXPOSURE = "FSR auto exposure"
        REBAR_SHARPENER = "Sharpening filter"; REBAR_RR = "Ray Reconstruction"; REBAR_RR_PRESET = "Ray Reconstruction preset"
        REBAR_DLSS_INT8 = "DLSS INT8"; REBAR_DLSS_INT8_FG = "DLSS INT8 frame generation"; REBAR_MIP_BIAS = "Texture mip bias"
        REBAR_FG_HUDLESS = "HUD out of generated frames"; REBAR_SL_BUFFERS = "Streamline buffers"
        REBAR_MFG_UNLOCKER = "Universal MFG-Unlocker 1.7.3"; REBAR_XESS_FG = "Intel XeSS Frame Generation"
        REBAR_FRAME_WARP_MAX_DEG = "Reflex 2 Frame Warp max angle"; REBAR_FRAME_WARP_WITH_FG = "Reflex 2 Frame Warp with FG"
        REBAR_VSYNC = "VSync"; REBAR_RAIN_FIX = "Rain streak fix"; REBAR_HIDE_PIPELINE_BANNER = "Hide shader compile banner"
        REBAR_ASYNC_COMPUTE = "Async compute queue"; REBAR_DRAW_SCALE = "Draw distance scale"
        REBAR_CROWD_DENSITY = "Crowd density"; REBAR_TRAFFIC_DENSITY = "Traffic density"
        REBAR_DUALSENSE = "PlayStation native HID"; REBAR_DS_SDL = "PlayStation SDL3 mode"; REBAR_GAME_LANGUAGE = "In-game language"
        REBAR_PROMPTS = "Button prompts"; REBAR_MOUSE_SENS = "Mouse sensitivity"
        REBAR_ADS_SENS = "Aiming sensitivity"; REBAR_MOUSE_INVERT_Y = "Invert mouse Y"; REBAR_WALK_SCALE = "Walk speed"; REBAR_LMB_MELEE = "Left click punches"
        REBAR_WHEEL_SCROLL_INVERT = "Invert mouse wheel"; REBAR_MAP_MOUSE = "Mouse on the map"; REBAR_VEHICLE_AUTO_CENTER = "Car camera re-centers"
        REBAR_STICK_DRAG_RANGE = "Puzzle drag range"; REBAR_DS_TRIGGERS = "DualSense triggers"; REBAR_DS_TRIGGER_STRENGTH = "DualSense trigger strength"
        REBAR_DS_HAPTICS = "DualSense haptics"; REBAR_DS_LIGHTBAR = "DualSense light bar"; REBAR_DS_TOUCHPAD = "DualSense touchpad"
        REBAR_SKIP_BINK = "Skip movies"; REBAR_NO_MODS = "Mods"
        REBAR_OWNED_PACK_ULTIMATE = "Ultimate Edition add-on"; REBAR_OWNED_PACK_VICE_CITY = "Vice City story pack"
        REBAR_PRELOAD_THREADS = "Shader compile threads"
        REBAR_PIPELINE_HOLD_PRIORITY = "First compile priority"; REBAR_PIPELINE_BLOBS = "Keep compiled shaders on disk"; REBAR_WARM_MANIFEST = "Compiled shader index"
        REBAR_QUAD_PREWARM = "Prewarm fade-in shaders"; REBAR_KEEP_DRAWN_PIPELINES = "Keep drawn shaders in memory"; REBAR_KEEP_GRAPHICS_PIPELINES = "Keep all shaders in memory"
        REBAR_NVIDIA_SHADOW_REPLACE = "NVIDIA shadow shader"; REBAR_KEEP_WORLD_LOAD = "Keep world-load shaders"; REBAR_TITLE_MEMORY = "Memory the game sees"
        REBAR_RESIDENCY_PRIORITY = "Video memory priorities"; REBAR_TEXTURE_AT_CACHE = "Texture lookup cache"; REBAR_COPY_MEMO = "Copy lookup memo"
        REBAR_FAST_HEAP_TABLES = "Fast heap check"; REBAR_OPT_COPY_BATCH = "Batch copies"; REBAR_OPT_VIEW_MIRROR = "Skip redundant calls"
        REBAR_OPT_LIST_REUSE = "Command list reuse"; REBAR_OPT_RELEASE_HELD = "Background release"; REBAR_DESCRIPTOR_STRIPES = "Descriptor locks"
        REBAR_HEAP_SCATTER = "Heap scatter"; REBAR_COLD_SKIP = "Skip cold shadows"; REBAR_SWEEP = "Sweep-free retirement"
        REBAR_VIEW_STRIPES = "View stripes"; REBAR_BURY_LAG = "Burial lag (frames)"
        REBAR_CVV = "CPU-visible video memory (NVIDIA)"; REBAR_AMD_GLASS_PREPASS = "Glass shader (AMD)"; REBAR_PS_KEEP_WATERFALL = "Keep pixel-shader waterfalls (AMD)"; REBAR_WINE_NO_SPARSE = "Whole buffers (Wine)"
        REBAR_AUDIO_LOCK = "Keep audio in memory"; REBAR_NO_ADVISOR = "Start-up warnings"
        REBAR_HDR_PAPER_WHITE = "HDR paper white (nits)"; REBAR_HDR_MAX_NITS = "HDR peak brightness (nits)"; REBAR_EXPOSURE = "Brightness (EV)"
        REBAR_SHARPENING = "Sharpening"; REBAR_DLSS_PRESET = "DLSS model preset"; REBAR_FSR_PRE_EXPOSURE = "FSR pre-exposure"
        REBAR_FG_PACE_MADE = "Pace from the made frame"; REBAR_STREAMLINE_VERIFY = "Check Streamline's signature"; REBAR_SLFG_NO_CAMERA = "Streamline without camera"
        REBAR_WALK_KEY = "Walk key"; REBAR_FLIGHT_MOUSE = "Fly with the mouse"; REBAR_HAPTICS_GAIN_DB = "DualSense haptics strength"
        REBAR_DS_TRIGGER_RUMBLE = "DualSense trigger rumble"; REBAR_DSP_REVERB = "Reverb"; REBAR_AUDIO_ASYNC = "Async audio threads"
        REBAR_AUDIO_PRIORITY = "Audio thread priority"; REBAR_AUDIO_BUFFER_MS = "Audio buffer"; REBAR_XMA_HOLD_MS = "XMA hold"
        REBAR_XMA_REFILL = "XMA refill"; REBAR_XMA_PRIORITY = "XMA decoder priority"; REBAR_PIPELINE_WAIT_MS = "Wait for new shaders"
        REBAR_QUAD_VARIANT_WAIT = "Wait for fade-in shaders"; REBAR_PIPELINE_BLOBS_MEMORY_MB = "Shaders kept in memory"; REBAR_MESH_EDGE_FLAGS = "Mesh edge flags"
        REBAR_LAZY_PIPELINES = "Lazy pipeline compile"; REBAR_WAIT_PIPELINES = "Wait for pipelines"
        REBAR_OPT_FENCE_WAIT = "Sleeping wait for the card"; REBAR_RESIDENCY_ALIAS_POOL = "Render target priority"
        REBAR_SUBRENDER_WORKERS = "Recording threads"; REBAR_DSTORAGE_WORKERS = "Decompression threads"
        REBAR_DSTORAGE_STAGING_MB = "Staging buffer"; REBAR_DSTORAGE_CACHE_GB = "DirectStorage disk cache"
        REBAR_KEPT_MIPS_MB = "Unused texture levels"; REBAR_HOST_RAM_FLOOR_MB = "Free memory floor"
        REBAR_MNK_BINDINGS = "bindings.ini path"; REBAR_DLSS_INT8_DIR = "DLSS INT8 package folder"
        REBAR_OWNERLESS_VIEWS = "Ownerless view cap"; REBAR_WAIT_SPIN_US = "Spin before waits"; REBAR_GUARD_HOT = "Hot memory window"
        REBAR_WEATHER_FIX = "Weather fix"; REBAR_ALLOW_NO_RT = "Cards without ray tracing"; REBAR_RT = "Ray tracing"; REBAR_RT_FAST_TRACE = "Fast ray trace"
        REBAR_TITLE_WATCHDOG = "Game watchdog"; REBAR_MNK = "Mouse and keyboard pad"
        REBAR_DEPTH_OF_FIELD = "Depth of field"; REBAR_VIGNETTE = "Vignette (switch)"; REBAR_AIM_VIGNETTE = "Aim vignette"
        REBAR_DARK_EDGES = "Dark edges"; REBAR_HEAT_HAZE = "Heat haze"; REBAR_OVERLAY_THEME = "Overlay theme"
        REBAR_PANEL_POSITION = "Overlay position"; REBAR_MENU_SCALE = "Settings menu size"; REBAR_OVERLAY_OPACITY = "Overlay opacity"
        REBAR_FRAME_PACING = "Smooth frame pacing"; REBAR_COLOR_FILTER = "Colour filter"
        REBAR_SHADER_REPLACE = "Shader replacements"
        "--card-budget" = "VRAM limit"; "--stream-budget" = "Texture streaming budget"
        REBAR_TITLE_DENOISERS = "Title denoisers"
        REBAR_HOST_FLOAT = "NVIDIA float fast paths"; REBAR_WORKER_STACK_MB = "Compile thread stack (Wine)"; REBAR_CARD_TIMES = "GPU timings"
        REBAR_STALL_S = "Stall watcher"; REBAR_SESSION_WATCH = "Session watch"; REBAR_AGILITY = "D3D12 runtime"; REBAR_BYTE_VIEWS = "Buffer views"
    }
}

function Get-PortedSwitchKeys {
    # Switches the launcher exposes even if omitted from a shorter environment-variables.md.
    @(
        "REBAR_VSYNC", "REBAR_ULTRAWIDE", "REBAR_BORDERLESS_STRETCH", "REBAR_SHARPENER", "REBAR_RR", "REBAR_RR_PRESET",
        "REBAR_DLSS_INT8", "REBAR_DLSS_INT8_FG", "REBAR_MIP_BIAS",
        "REBAR_XESS_FG", "REBAR_FRAME_WARP_MAX_DEG", "REBAR_FRAME_WARP_WITH_FG",
        "REBAR_DRAW_SCALE", "REBAR_CROWD_DENSITY", "REBAR_TRAFFIC_DENSITY",
        "REBAR_DEPTH_OF_FIELD", "REBAR_VIGNETTE", "REBAR_AIM_VIGNETTE", "REBAR_DARK_EDGES", "REBAR_HEAT_HAZE",
        "REBAR_OVERLAY_THEME", "REBAR_TITLE_DENOISERS", "REBAR_MNK", "REBAR_DUALSENSE", "REBAR_DS_SDL",
        "REBAR_GAME_LANGUAGE", "REBAR_RAIN_FIX", "REBAR_HIDE_PIPELINE_BANNER", "REBAR_ASYNC_COMPUTE",
        "REBAR_AUDIO_ASYNC", "REBAR_AUDIO_PRIORITY", "REBAR_AUDIO_BUFFER_MS", "REBAR_XMA_HOLD_MS", "REBAR_XMA_REFILL", "REBAR_XMA_PRIORITY",
        "REBAR_LAZY_PIPELINES", "REBAR_WAIT_PIPELINES", "REBAR_RT", "REBAR_RT_FAST_TRACE",
        "REBAR_SUBRENDER_WORKERS", "REBAR_OWNED_PACK_ULTIMATE", "REBAR_OWNED_PACK_VICE_CITY",
        "REBAR_PANEL_POSITION", "REBAR_MENU_SCALE", "REBAR_OVERLAY_OPACITY", "REBAR_FRAME_PACING", "REBAR_COLOR_FILTER",
        "REBAR_NO_LETTERBOX", "REBAR_SWAPCHAIN_BUFFERS", "REBAR_FRAME_WAITABLE_TIMER", "REBAR_DRIVER_CACHE_WARM", "REBAR_DSTORAGE_ZLIB_ROTATE", "REBAR_DSTORAGE_TOPOLOGY_V2",
        "REBAR_TEXEVENTS_DEFER_BLOCKED", "REBAR_TRANSIENT_KEEP_ON_STREAM", "REBAR_STAND_PREFETCH", "REBAR_DESCRIPTOR_COARSE_STRIPES", "REBAR_THIN_EARLY_LARGE",
        "REBAR_THIN_TAIL_BOOST", "REBAR_SUBRENDER_DEFER_WAKE", "REBAR_SUBRENDER_SKIP_YIELD", "REBAR_MODS_DIR_ONLY",
        "REBAR_SHADER_REPLACE"
    )
}

function Get-GenericSwitchChoices($Choices) {
    # Choices for a documented switch the table above does not name: each meaning once (the
    # 0/off/false/no and 1/on/true/yes spellings become Off and On), without placeholders
    # (#RRGGBB) or the names of other switches the document lists among the values.
    $offWords = @("0", "off", "false", "no"); $onWords = @("1", "on", "true", "yes")
    $out = New-Object System.Collections.Generic.List[object]
    $listed = @($Choices | ForEach-Object { [string]$_ })
    $add = { param($v, $l, $a) $out.Add([pscustomobject]@{ value = $v; label = $l; aliases = @($a); tip = "" }) }
    $offs = @($listed | Where-Object { $offWords -contains $_.ToLowerInvariant() })
    $ons = @($listed | Where-Object { $onWords -contains $_.ToLowerInvariant() })
    if ($offs.Count -gt 0) { & $add $offs[0] "Off" @($offs | Select-Object -Skip 1) }
    if ($ons.Count -gt 0) { & $add $ons[0] "On" @($ons | Select-Object -Skip 1) }
    foreach ($v in $listed) {
        if ($offWords -contains $v.ToLowerInvariant() -or $onWords -contains $v.ToLowerInvariant()) { continue }
        if ($v -match '^REBAR_' -or $v -match '#') { continue }
        & $add $v $v @()
    }
    $out.ToArray()
}

function Get-GameSettingRows {
    # The rows of the Game Settings page: every documented switch that lists two or more literal
    # choices, grouped by the document's own sections. Switches the launcher owns are left out.
    # Each row: key, page, label, about (what it does, in plain words: Get-SwitchChoiceSpec's
    # Help, else the document's), tech (the document's text), values (the "" default first, then
    # one choice per meaning: value, label, aliases, tip), defaultText (what unset does).
    $ref = Get-Reference
    if ((Test-Path Variable:script:GameSettingRowsCache) -and (Test-Path Variable:script:GameSettingRowsRef) -and
        $null -ne $script:GameSettingRowsCache -and [object]::ReferenceEquals($ref, $script:GameSettingRowsRef)) {
        return $script:GameSettingRowsCache
    }
    $reserved = Get-ReservedSwitches
    $extras = Get-ExtraSwitchChoices
    $specs = Get-SwitchChoiceSpec
    $names = Get-SwitchRowNames
    $groupOf = @{}
    foreach ($g in @(Get-GameGroups)) { foreach ($k in @($g.keys)) { $groupOf[[string]$k] = [string]$g.id } }
    $rows = New-Object System.Collections.Generic.List[object]
    $notRun = @(Get-NotRunSwitches)
    foreach ($r in @($ref.Catalog.Rows)) {
        $key = [string]$r.key
        if ($reserved.Contains($key) -or $notRun -contains $key) { continue }
        $values = New-Object System.Collections.Generic.List[object]
        $values.Add([pscustomobject]@{ value = ""; label = "Default"; aliases = @(); tip = "" })
        $tech = [string]$r.about
        if ($specs.Contains($key)) {
            $spec = $specs[$key]
            foreach ($c in @($spec.Choices)) { $values.Add($c) }
            $about = [string]$spec.Help
            $defaultText = [string]$spec.Default
            # The choice that is what unset does ("strong" for Default: strong), when one is.
            $defaultValue = [string](@($spec.Choices | Where-Object { [string]$_.label -ieq $defaultText }) | Select-Object -First 1 | ForEach-Object { $_.value })
        } else {
            if (@($r.choices).Count -lt 2) { continue }
            $defaultValue = ""
            $seen = @{}
            foreach ($c in @(Get-GenericSwitchChoices @($r.choices))) { $seen[[string]$c.value] = $true; $values.Add($c) }
            $about = $tech
            if ($extras.ContainsKey($key)) {
                $extra = $extras[$key]
                foreach ($e in @($extra.choices)) { if (-not $seen.ContainsKey([string]$e.value)) { $seen[[string]$e.value] = $true; $values.Add([pscustomobject]@{ value = [string]$e.value; label = [string]$e.label; aliases = @(); tip = "" }) } }
                if ([string]$extra.note -ne "") { $about = ($about + " " + [string]$extra.note).Trim() }
            }
            $defaultText = ([string]$r.default) -replace '`', ''
        }
        if ($values.Count -lt 2) { continue }
        $rows.Add([pscustomobject]@{ key = $key; page = $(if ($groupOf.ContainsKey($key)) { $groupOf[$key] } else { "other" }); label = $(if ($names.Contains($key)) { [string]$names[$key] } else { Format-SwitchLabel $key }); about = $about; tech = $tech; values = $values.ToArray(); live = $false; defaultText = $defaultText; defaultValue = [string]$defaultValue; store = "switch" })
    }
    # Switches the launcher knows ahead of the environment-variables.md sync.
    $have = @{}
    foreach ($r in $rows) { $have[[string]$r.key] = $true }
    foreach ($key in @(Get-PortedSwitchKeys)) {
        if ($have.ContainsKey($key) -or $reserved.Contains($key) -or $notRun -contains $key) { continue }
        if (-not $specs.Contains($key)) { continue }
        $spec = $specs[$key]
        $values = New-Object System.Collections.Generic.List[object]
        $values.Add([pscustomobject]@{ value = ""; label = "Default"; aliases = @(); tip = "" })
        foreach ($c in @($spec.Choices)) { $values.Add($c) }
        if ($values.Count -lt 2) { continue }
        $defaultText = [string]$spec.Default
        $defaultValue = [string](@($spec.Choices | Where-Object { [string]$_.label -ieq $defaultText }) | Select-Object -First 1 | ForEach-Object { $_.value })
        $rows.Add([pscustomobject]@{
                key = $key; page = $(if ($groupOf.ContainsKey($key)) { $groupOf[$key] } else { "other" })
                label = $(if ($names.Contains($key)) { [string]$names[$key] } else { Format-SwitchLabel $key })
                about = [string]$spec.Help; tech = "Launcher-known switch (engine docs arrive via sync)."
                values = $values.ToArray(); live = $false; defaultText = $defaultText; defaultValue = [string]$defaultValue; store = "switch"
            })
        $have[$key] = $true
    }
    # vodka's Advanced memory limits: launch flags, not environment switches.
    foreach ($flag in @(
            [pscustomobject]@{ key = "--card-budget"; label = "VRAM limit"; about = "How much video memory the game may use, in MB. Default leaves the card's own budget."; choices = @("4096", "6144", "8192", "10240", "12288", "16384", "20480", "24576") },
            [pscustomobject]@{ key = "--stream-budget"; label = "Texture streaming budget"; about = "Caps memory for streamed textures and geometry, in MB. Default gives the best quality the card allows."; choices = @("1500", "2000", "2500", "3000", "3500", "4000", "5000", "6000") }
        )) {
        if ($have.ContainsKey([string]$flag.key)) { continue }
        $values = New-Object System.Collections.Generic.List[object]
        $values.Add([pscustomobject]@{ value = ""; label = "Default"; aliases = @(); tip = "" })
        foreach ($mb in @($flag.choices)) { $values.Add([pscustomobject]@{ value = [string]$mb; label = "$mb MB"; aliases = @(); tip = "" }) }
        $rows.Add([pscustomobject]@{
                key = [string]$flag.key; page = "performance"; label = [string]$flag.label; about = [string]$flag.about
                tech = "rebar.exe run flag $($flag.key) <MB>"; values = $values.ToArray(); live = $false
                defaultText = "the card's own"; defaultValue = ""; store = "switch"
            })
        $have[[string]$flag.key] = $true
    }
    # The in-game options no switch sets: rows of settings.ini, on the page vodka shows them.
    foreach ($r in @(Get-IniSettingRows)) { $rows.Add($r) }
    # By category, then in the category's own order (what you change most first).
    $order = @{}; $i = 0
    foreach ($g in @(Get-GameGroups)) { foreach ($k in @($g.keys)) { $order[[string]$k] = $i; $i++ } }
    $groupIndex = @{}; $j = 0
    foreach ($g in @(Get-GameGroups)) { $groupIndex[[string]$g.id] = $j; $j++ }
    $n = 0
    $sorted = @($rows.ToArray() | ForEach-Object { $n++; [pscustomobject]@{ row = $_; g = $groupIndex[[string]$_.page]; k = $(if ($order.ContainsKey([string]$_.key)) { $order[[string]$_.key] } else { 100000 + $n }) } } |
        Sort-Object g, k | ForEach-Object { $_.row })
    $script:GameSettingRowsRef = $ref
    $script:GameSettingRowsCache = $sorted
    $sorted
}

function Get-GameGroups {
    # The Game Settings categories, in the order of their chips, each with its switches in the
    # order they are shown. A documented switch named in no category goes to "other", last.
    @(
        [pscustomobject]@{ id = "display"; title = "Display"; blurb = "Output size, window, frame-rate cap, HDR, ultrawide and brightness."; keys = @(
                "REBAR_RESOLUTION", "REBAR_DISPLAY_MODE", "REBAR_ULTRAWIDE", "REBAR_FRAME_RATE", "REBAR_FRAME_PACING", "REBAR_SWAPCHAIN_BUFFERS", "REBAR_NO_LETTERBOX", "REBAR_HDR", "REBAR_HDR_PAPER_WHITE", "REBAR_HDR_MAX_NITS",
                "ini:hdr_peak_brightness", "ini:hdr_black_level", "ini:hdr_brightness", "ini:gamma",
                "REBAR_EXPOSURE", "REBAR_EXPOSURE_WAIT",
                "REBAR_NO_TEARING", "REBAR_STRETCH", "REBAR_BORDERLESS_STRETCH", "REBAR_BORDERLESS_COMPOSED", "REBAR_BORDERLESS_EXACT", "REBAR_DARK_TITLE",
                "REBAR_EVEN_PACING",
                "REBAR_VSYNC", "ini:sync_interval") },
        [pscustomobject]@{ id = "upscaling"; title = "Upscaling"; always = $true; blurb = "DLSS 5 Neural Rendering, NVIDIA DLSS, AMD FSR 3/4, Intel XeSS 3.0.2, Ray Reconstruction, sharpening, INT8 and mip bias."; keys = @(
                "REBAR_UPSCALER", "REBAR_UPSCALER_SCALE", "ini:neural_rendering", "ini:neural_rendering_scale", "ini:neural_rendering_passes", "ini:neural_rendering_style", "ini:neural_rendering_strength", "ini:neural_rendering_detail", "ini:neural_rendering_local_tone", "ini:neural_rendering_skin_detail", "ini:neural_rendering_auto_mask", "ini:neural_rendering_preset",
                "REBAR_SHARPENING", "REBAR_SHARPENER", "REBAR_RR", "REBAR_RR_PRESET", "REBAR_DLSS_PRESET",
                "ini:scaling_mode", "ini:taa",
                "REBAR_DLSS_INT8", "REBAR_DLSS_INT8_FG", "REBAR_DLSS_INT8_DIR", "REBAR_MIP_BIAS", "REBAR_FSR_AUTO_EXPOSURE", "REBAR_FSR_PRE_EXPOSURE", "REBAR_TITLE_DENOISERS",
                "REBAR_RR_CAMERA", "REBAR_RR_TRANSLATION", "REBAR_RR_HIT", "REBAR_RR_PROBE",
                "REBAR_FSR_VERSION", "REBAR_DLSS_KEEP_SR", "REBAR_RR_PREWARM_SR", "REBAR_RR_FRESH_FRAMES") },
        [pscustomobject]@{ id = "frame-generation"; title = "Frame gen"; always = $true; blurb = "Frame generation (DLSS via Streamline, AMD FSR, Intel XeSS 3.0.2), Universal MFG-Unlocker 1.7.3 (RTX 20/30/40), NVIDIA Reflex & Reflex 2 Frame Warp, and add-ons."; keys = @(
                "REBAR_FRAME_GENERATION", "REBAR_FRAME_GENERATOR", "REBAR_XESS_FG", "REBAR_MFG_UNLOCKER", "REBAR_REFLEX", "REBAR_REFLEX_SLEEP",
                "ini:frame_warp", "REBAR_FRAME_WARP_MAX_DEG", "REBAR_FRAME_WARP_WITH_FG", "REBAR_FRAME_WARP_INPUT_DELAY_MS",
                "REBAR_FG_HUDLESS", "REBAR_SL_BUFFERS", "REBAR_FG_PACE_MADE", "REBAR_STREAMLINE_VERIFY", "REBAR_SLFG_NO_CAMERA", "REBAR_FG_MIDFRAME", "REBAR_FSR_FG_VERSION",
                "REBAR_ANTILAG2", "REBAR_FSR_PROXY", "REBAR_FSR_PROXY_UI") },
        [pscustomobject]@{ id = "picture"; title = "Picture"; blurb = "Texture detail, draw distance, crowd & traffic density, HUD, first-person, postFX and overlay."; keys = @(
                "REBAR_TEXTURE_DETAIL", "ini:texture_sharpness", "ini:anisotropic_filtering", "ini:full_reflections", "REBAR_DRAW_SCALE", "REBAR_CROWD_DENSITY", "REBAR_TRAFFIC_DENSITY", "REBAR_HUD_PLACEMENT", "REBAR_HUD_SCALE", "REBAR_FIRST_PERSON",
                "ini:first_person_fov",
                "REBAR_DEPTH_OF_FIELD", "ini:motion_blur", "ini:motion_blur_scale", "ini:motion_blur_limit",
                "REBAR_COLOR_FILTER", "REBAR_VIGNETTE", "REBAR_AIM_VIGNETTE", "REBAR_DARK_EDGES", "REBAR_HEAT_HAZE", "REBAR_OVERLAY_THEME",
                "REBAR_PANEL_SCALE", "ini:panel_key", "REBAR_PANEL_POSITION", "REBAR_MENU_SCALE", "REBAR_OVERLAY_OPACITY", "ini:perf_alerts") },
        [pscustomobject]@{ id = "controls"; title = "Controls"; blurb = "Keyboard and mouse or a pad, button prompts, mouse feel and driving, and the DualSense: adaptive triggers, haptics, light bar and touchpad."; keys = @(
                "REBAR_CONTROLS", "REBAR_DUALSENSE", "REBAR_MNK", "REBAR_MNK_BINDINGS", "REBAR_PROMPTS", "REBAR_MOUSE_SENS", "REBAR_ADS_SENS", "REBAR_MOUSE_INVERT_Y", "REBAR_MOUSE_CAMERA", "REBAR_MOUSE_RAW_THREAD", "REBAR_TURN_LIMIT", "REBAR_WALK_SCALE",
                "REBAR_LMB_MELEE", "REBAR_WHEEL_SCROLL_INVERT", "REBAR_WHEEL_RADIAL_PANELS", "REBAR_MAP_MOUSE", "REBAR_MAP_DRAG_SENS", "REBAR_KEYBOARD_DRIVING", "REBAR_VEHICLE_AUTO_CENTER", "REBAR_STICK_DRAG_RANGE",
                "REBAR_WALK_KEY", "REBAR_FLIGHT_MOUSE",
                "REBAR_DS_TRIGGERS", "REBAR_DS_TRIGGER_STRENGTH", "REBAR_DS_TRIGGER_RUMBLE", "REBAR_DS_HAPTICS", "REBAR_HAPTICS_GAIN_DB", "REBAR_DS_LIGHTBAR", "REBAR_DS_TOUCHPAD",
                "REBAR_DS_SDL", "REBAR_SMOOTH_STEERING", "REBAR_HIDE_PAD_CURSOR",
                "ini:left_stick_sensitivity", "ini:left_stick_curve", "ini:right_stick_sensitivity", "ini:right_stick_curve") },
        [pscustomobject]@{ id = "startup"; title = "Startup"; blurb = "Intro and videos, language, store add-ons you own, mods and trainer."; keys = @(
                "REBAR_SKIP_INTRO", "REBAR_SKIP_BINK", "REBAR_LANGUAGE", "REBAR_OWNED_PACK_ULTIMATE", "REBAR_OWNED_PACK_VICE_CITY", "REBAR_NO_MODS", "REBAR_MODS_DIR_ONLY", "REBAR_TRAINER",
                "REBAR_GAME_LANGUAGE") },
        [pscustomobject]@{ id = "shaders"; title = "Shaders"; always = $true; blurb = "The NVIDIA driver's shader heap for rebar.exe (set in the driver once, with administrator rights; too small and runs end with 0x887A0005), then how shaders are compiled and kept."; keys = @(
                "REBAR_PRELOAD_THREADS", "REBAR_PIPELINE_HOLD_PRIORITY", "REBAR_PIPELINE_BLOBS", "REBAR_WARM_MANIFEST", "REBAR_QUAD_PREWARM",
                "REBAR_KEEP_DRAWN_PIPELINES", "REBAR_KEEP_GRAPHICS_PIPELINES", "REBAR_NVIDIA_SHADOW_REPLACE", "REBAR_PIPELINE_WAIT_MS", "REBAR_QUAD_VARIANT_WAIT",
                "REBAR_PIPELINE_BLOBS_MEMORY_MB", "REBAR_LAZY_PIPELINES", "REBAR_WAIT_PIPELINES", "REBAR_CATALOG_MMAP",
                "REBAR_DRIVER_CACHE_WARM", "REBAR_THIN_EARLY_LARGE", "REBAR_COMPILER_GUARD", "REBAR_WARM_BAD", "REBAR_SHED_DXIL", "REBAR_PRELOAD_NO_DEPTH", "REBAR_PIPELINE_BANNER", "REBAR_HIDE_PIPELINE_BANNER",
                "REBAR_SHADER_REPLACE") },
        [pscustomobject]@{ id = "performance"; title = "Performance"; blurb = "World loading, memory (the game's sound kept in memory too), streaming, waits and copy optimisations."; keys = @(
                "REBAR_KEEP_WORLD_LOAD", "REBAR_AUDIO_LOCK", "REBAR_TITLE_MEMORY", "REBAR_RESIDENCY_PRIORITY", "REBAR_RESIDENCY_ALIAS_POOL", "REBAR_OPT_FENCE_WAIT", "REBAR_PATCH_WAITS", "REBAR_PACK_COPIES", "REBAR_ASYNC_COMPUTE",
                "REBAR_SUBRENDER_WORKERS", "REBAR_SUBRENDER_DEFER_WAKE", "REBAR_SUBRENDER_SKIP_YIELD", "REBAR_THIN_TAIL_BOOST", "REBAR_FRAME_WAITABLE_TIMER", "--card-budget", "--stream-budget", "REBAR_DSTORAGE_WORKERS", "REBAR_DSTORAGE_ZLIB_ROTATE", "REBAR_DSTORAGE_TOPOLOGY_V2", "REBAR_TEXEVENTS_DEFER_BLOCKED", "REBAR_TRANSIENT_KEEP_ON_STREAM", "REBAR_STAND_PREFETCH", "REBAR_DESCRIPTOR_COARSE_STRIPES", "REBAR_DSTORAGE_STAGING_MB", "REBAR_DSTORAGE_CACHE_GB", "REBAR_KEPT_MIPS_MB", "REBAR_HOST_RAM_FLOOR_MB", "REBAR_OWNERLESS_VIEWS",
                "REBAR_ALIAS_SHARE", "REBAR_BURY_LAG", "REBAR_CARD_WAIT", "REBAR_COALESCE_SENDS", "REBAR_COLD_SKIP", "REBAR_CULL_FIRST", "REBAR_DIRTY_4K", "REBAR_DRIVER_CACHE_TRIM", "REBAR_FILLED_LEVELS",
                "REBAR_HEAP_COALESCE", "REBAR_HEAP_SCATTER", "REBAR_LIGHT_REFRESH", "REBAR_PLACE_MOVE", "REBAR_PRIORITY_BOOST", "REBAR_SEND_AS_PREPARED", "REBAR_SEND_AS_PREPARED_PARTS",
                "REBAR_SWEEP", "REBAR_VIEW_SHAPES", "REBAR_VIEW_STRIPES",
                "REBAR_TEXTURE_AT_CACHE", "REBAR_COPY_MEMO", "REBAR_FAST_HEAP_TABLES", "REBAR_OPT_COPY_BATCH", "REBAR_OPT_VIEW_MIRROR",
                "REBAR_OPT_LIST_REUSE", "REBAR_OPT_RELEASE_HELD", "REBAR_DESCRIPTOR_STRIPES", "REBAR_WAIT_SPIN_US", "REBAR_GUARD_HOT",
                "REBAR_CORES", "REBAR_UMA", "REBAR_UMA_SINGLE_COPY", "REBAR_INLINE_SMALL_COPIES", "REBAR_SWEEP_SETTLE", "REBAR_BG_ECORES", "REBAR_TITLE_PRIORITY_MAX", "REBAR_MMCSS_RELAY", "REBAR_THIN_PRIORITY", "REBAR_THIN_CORES", "REBAR_SUBMIT_AHEAD", "REBAR_GPU_DETILE", "REBAR_HEAP_DIRECT", "REBAR_OBJECT_DIRECT", "REBAR_DEFER_LISTS", "REBAR_DEFER_DISCARDS", "REBAR_TITLE_TEXTURES_IN_HEAPS",
                "REBAR_ALIAS_DIRECT", "REBAR_ARENA_KEEP", "REBAR_OPT_FEED_UNLOCKED", "REBAR_INFLATE", "REBAR_OPUS", "REBAR_THROTTLE_NV_COMPILER",
                "REBAR_OPT_RECORD_PRIORITY", "REBAR_OPT_SKIP_UNTOUCHED_LISTS", "REBAR_THIN_EARLY_PRIORITY", "REBAR_THIN_LARGEST_FIRST",
                "REBAR_UPLOAD_ARENA_SHARED", "REBAR_UPLOAD_ARENA_AHEAD", "REBAR_UPLOAD_HEAP_RETAIN", "REBAR_HEAP_GROW_ONE", "REBAR_ASYNC_RESIDENT", "REBAR_MIPS_READ_POOL",
                "REBAR_SHADOW_SLABS", "REBAR_TEXTURE_ALLOC_INFO_CACHE", "REBAR_TEXHEAP_FAST_SEARCH", "REBAR_ALIAS_LET_GO",
                "REBAR_D3D12_BACKGROUND", "REBAR_ALLOCATOR_PER_LIST", "REBAR_DSTORAGE_PRIORITY", "REBAR_COMMITTED_GUARD") },
        [pscustomobject]@{ id = "workarounds"; title = "Fixes"; blurb = "Fixes for the game (its stuck weather, rain streaks, reverb and audio, watchdog, ray tracing) and for particular cards and systems: NVIDIA, AMD, Wine."; keys = @(
                "REBAR_WEATHER_FIX", "REBAR_RAIN_FIX", "ini:rain_fix", "REBAR_DSP_REVERB", "REBAR_AUDIO_ASYNC", "REBAR_AUDIO_PRIORITY", "REBAR_AUDIO_BUFFER_MS", "REBAR_XMA_HOLD_MS", "REBAR_XMA_REFILL", "REBAR_XMA_PRIORITY",
                "REBAR_TITLE_WATCHDOG", "REBAR_CVV", "REBAR_HOST_FLOAT", "REBAR_AMD_GLASS_PREPASS", "REBAR_PS_KEEP_WATERFALL", "REBAR_ALLOW_NO_RT", "REBAR_RT", "REBAR_RT_FAST_TRACE",
                "REBAR_F16_NATIVE", "REBAR_INTERP_HIGH_HALF", "REBAR_MESH_EXACT", "REBAR_MESH_REST",
                "REBAR_INTEL_DEPTH16_AS_32", "REBAR_HOST_INTEL", "REBAR_GROUP_SYNC", "REBAR_LDS_WAVE_FENCE", "REBAR_TABLE_ATOMICS",
                "REBAR_WINE_NO_SPARSE", "REBAR_WORKER_STACK_MB",
                "REBAR_LOOP_EXIT", "REBAR_JOIN_EDGES", "REBAR_NO_LIVE_QUADS", "REBAR_COHERENT_VIEWS", "REBAR_BVH_FENCES", "REBAR_HOST_MAX_WAVE", "REBAR_HEAP_FIRST_LANE",
                "REBAR_SAFE_MODE", "REBAR_SAFE_STRICT", "REBAR_DROP_UNBUILT_RT", "REBAR_KILLS_GO_ON", "REBAR_PLAIN_INTS", "REBAR_TILES_AFTER_COPIES", "REBAR_VIEW_AGE", "REBAR_LOOP_SHAPE_OFF") },
        [pscustomobject]@{ id = "diagnostics"; title = "Debug"; blurb = "Logs, captures and debug layers for reports; leave them off to play."; keys = @(
                "REBAR_DLSS_LOG", "REBAR_HAPTICS_LOG", "REBAR_PAD_EFFECTS_LOG", "REBAR_NO_ADVISOR", "REBAR_SESSION_WATCH", "REBAR_STALL_S", "REBAR_CARD_TIMES",
                "REBAR_LOOP_REPORT", "REBAR_GPU_TIMING", "REBAR_STACKS_AT_KILL", "REBAR_MEMORY_ORPHANS", "REBAR_D3D12_DEBUG", "REBAR_AGILITY", "REBAR_BYTE_VIEWS",
                "REBAR_NAME_OBJECTS", "REBAR_RT_WHOLE", "REBAR_CAPTURE_WORLD", "REBAR_CAPTURE_SCENE", "REBAR_CAPTURE_FULLRES", "REBAR_DUMP_TARGETS", "REBAR_PIX", "REBAR_PIX_MARKERS", "REBAR_MESH_EDGE_FLAGS",
                "REBAR_CRASH_DUMP", "REBAR_OWNED_COPY_STATS", "REBAR_COMMITTED_RT_PLACED_TEST", "REBAR_MVFG_OFF") },
        [pscustomobject]@{ id = "other"; title = "Other"; blurb = "Documented switches not yet in a category."; keys = @() },
        [pscustomobject]@{ id = "ingame-view"; title = "In-game"; ini = $true; blurb = "Any remaining in-game menu option that no switch sets. Saved to settings.ini, as F10 saves them."; keys = @() },
        [pscustomobject]@{ id = "ingame-quality"; title = "Quality"; ini = $true; blurb = "The game's own quality settings (shadows, lighting, water, textures, ray tracing, detail distances), which the console build has no menu for. The game reads each, but what it changes on a PC is not tested yet. Saved to settings.ini."; keys = @() }
    )
}

function Test-IniGamePage([string]$Page) {
    # Whether a Game Settings page holds settings.ini rows (not switches).
    foreach ($g in @(Get-GameGroups)) { if ([string]$g.id -ceq $Page) { return ($null -ne $g.PSObject.Properties["ini"] -and [bool]$g.ini) } }
    $false
}

function Get-GameGroupOf([string]$Key) {
    foreach ($g in @(Get-GameGroups)) { if (@($g.keys) -contains $Key) { return [string]$g.id } }
    "other"
}

function Get-GamePages {
    # Category id -> title, in chip order, only those with rows.
    $ref = Get-Reference
    if ((Test-Path Variable:script:GamePagesCache) -and (Test-Path Variable:script:GamePagesRef) -and
        $null -ne $script:GamePagesCache -and [object]::ReferenceEquals($ref, $script:GamePagesRef)) {
        return $script:GamePagesCache
    }
    $have = @{}
    foreach ($r in @(Get-GameSettingRows)) { $have[[string]$r.page] = $true }
    $pages = [ordered]@{}
    foreach ($g in @(Get-GameGroups)) { if ($have.ContainsKey([string]$g.id) -or ($null -ne $g.PSObject.Properties["always"] -and $g.always)) { $pages[[string]$g.id] = [string]$g.title } }
    $script:GamePagesRef = $ref
    $script:GamePagesCache = $pages
    $pages
}

function Get-GamePageOrder { @((Get-GamePages).Keys) }
function Get-GamePageTitle([string]$Page) { $p = Get-GamePages; if ($p.Contains($Page)) { [string]$p[$Page] } else { $Page } }
function Get-GamePageBlurb([string]$Page) {
    $g = @(Get-GameGroups | Where-Object { [string]$_.id -ceq $Page })
    $lead = if ($g.Count -eq 1) { [string]$g[0].blurb } else { Get-GamePageTitle $Page }
    if (Test-IniGamePage $Page) { return "$lead A row on Default writes default: the game's own value. F10 shows and changes the same lines while playing." }
    $iniHere = @((Get-GameSettingRows) | Where-Object { [string]$_.page -ceq $Page -and [string](Get-CatalogProp $_ "store" "switch") -eq "ini" }).Count -gt 0
    if ($iniHere) { return "$lead A row on Default sends nothing of its own. Options saved to settings.ini are the same lines F10 changes while playing." }
    "$lead A row on Default sends nothing of its own; the profile's recommendation and the in-game F10 menu apply."
}

function Get-CatalogStems {
    # Every documented switch name (the catalog rows) plus the documented run flags.
    $ref = Get-Reference
    @(@($ref.Catalog.Rows | ForEach-Object { [string]$_.key }) + @($ref.Catalog.CliFlags | ForEach-Object { [string]$_.name }))
}

function Get-StemTiers {
    # Filter tiers of the switch grid: all, one per document section, then other.
    @("all") + @((Get-Reference).Catalog.Sections | ForEach-Object { [string]$_.id }) + @("other")
}

function Get-StemInfo([string]$Name) {
    # The catalog row of a switch (key, tier = its section id, default, about); $null when undocumented.
    foreach ($r in @((Get-Reference).Catalog.Rows)) {
        if ([string]$r.key -ceq $Name) {
            return [pscustomobject]@{ stem = [string]$r.key; tier = [string]$r.section; default = [string]$r.default; about = [string]$r.about }
        }
    }
    $null
}

function Get-GameSettingsIniPath($Folders) {
    # The F10 menu's file: <DataDir>\<title id>\settings.ini.
    $id = ""
    try { $id = Get-TitleId ([string]$Folders.GameDir) } catch { }
    if ($id -eq "") { $id = "7952987A" }
    [IO.Path]::Combine([string]$Folders.DataDir, $id, "settings.ini")
}

# ---------------------------------------------------------------- the in-game options (settings.ini)
# lib\GameSettings.json is made from rebar.exe's own table of the F10 menu's options by a test
# (apps\rebar\src\launcher_ui.rs, the_game_settings_catalog_is_current), so it is this build's.
# An option with a switch (env) is the switch's row; the others are rows that write settings.ini
# itself, with the line F10 would write: "key = value" under [picture] or [untested].

function Get-GameSettingsCatalogPath { Join-Path $PSScriptRoot "GameSettings.json" }

function Get-GameSettingsCatalog {
    # The options of GameSettings.json (key, section, label, about, choices, when, env); none when it
    # is missing. Read once (StrictMode-safe: the cache may not exist in the caller's scope yet).
    $cached = Get-Variable -Name RebarIniCatalogCache -Scope Global -ValueOnly -ErrorAction SilentlyContinue
    if ($null -ne $cached) { return $cached }
    $list = @()
    $path = Get-GameSettingsCatalogPath
    if (Test-Path -LiteralPath $path) {
        try { $list = @(([IO.File]::ReadAllText($path) | ConvertFrom-Json).settings) } catch { $list = @() }
    }
    Set-Variable -Name RebarIniCatalogCache -Scope Global -Value $list
    $list
}

function Get-IniRowPrefix { "ini:" }

function Test-IniRowKey([string]$Key) { $Key.StartsWith((Get-IniRowPrefix)) }

function Format-IniChoiceLabel([string]$Text) {
    # The file's spelling as a label: on -> On, ultra -> Ultra; numbers and sizes as they are.
    if ($Text -cmatch '^[a-z]') { return $Text.Substring(0, 1).ToUpperInvariant() + $Text.Substring(1) }
    $Text
}

function Get-IniSettingPage([string]$Key, [string]$Section) {
    # The Game Settings page vodka shows this in-game option on. Quality stays the untested list.
    if ($Section -eq "untested") { return "ingame-quality" }
    switch ($Key) {
        "neural_rendering" { return "upscaling" }
        "neural_rendering_scale" { return "upscaling" }
        "neural_rendering_passes" { return "upscaling" }
        "neural_rendering_style" { return "upscaling" }
        "neural_rendering_strength" { return "upscaling" }
        "neural_rendering_detail" { return "upscaling" }
        "neural_rendering_local_tone" { return "upscaling" }
        "neural_rendering_skin_detail" { return "upscaling" }
        "neural_rendering_auto_mask" { return "upscaling" }
        "neural_rendering_preset" { return "upscaling" }
        "texture_sharpness" { return "picture" }
        "anisotropic_filtering" { return "picture" }
        "full_reflections" { return "picture" }
        "panel_key" { return "picture" }
        "scaling_mode" { return "upscaling" }
        "taa" { return "upscaling" }
        "frame_warp" { return "frame-generation" }
        "hdr_peak_brightness" { return "display" }
        "hdr_black_level" { return "display" }
        "hdr_brightness" { return "display" }
        "gamma" { return "display" }
        "sync_interval" { return "display" }
        "first_person_fov" { return "picture" }
        "motion_blur" { return "picture" }
        "motion_blur_limit" { return "picture" }
        "motion_blur_scale" { return "picture" }
        "perf_alerts" { return "picture" }
        "rain_fix" { return "workarounds" }
        "left_stick_sensitivity" { return "controls" }
        "left_stick_curve" { return "controls" }
        "right_stick_sensitivity" { return "controls" }
        "right_stick_curve" { return "controls" }
        default { return "ingame-view" }
    }
}

function Get-IniSettingRows {
    # One Game Settings row per in-game option that no switch sets, on the page vodka shows it.
    $prefix = Get-IniRowPrefix
    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($o in @(Get-GameSettingsCatalog)) {
        if ($null -ne $o.env -and [string]$o.env -ne "") { continue }
        $values = New-Object System.Collections.Generic.List[object]
        $values.Add([pscustomobject]@{ value = ""; label = "Default"; aliases = @("default"); tip = "" })
        foreach ($ch in @($o.choices)) { $values.Add([pscustomobject]@{ value = [string]$ch; label = (Format-IniChoiceLabel ([string]$ch)); aliases = @(); tip = "" }) }
        if ($values.Count -lt 2) { continue }
        $section = [string]$o.section
        $about = ([string]$o.about + " " + [string]$o.when).Trim()
        $label = [string]$o.label
        if ([string]$o.key -eq "neural_rendering") {
            $label = "Neural Rendering"
            $about = "DLSS 5 Neural Rendering. Off by default. Needs an RTX GPU, DLSS, FSR or XeSS, and the Neural Rendering runtime from the download row above. Takes effect at once."
        } elseif ([string]$o.key -eq "neural_rendering_scale") {
            $label = "Neural Rendering resolution"
            $about = "Model resolution for DLSS 5 Neural Rendering. Lower values raise the frame rate, with softer lighting. The display resolution stays the same. Takes effect at once."
        }
        if ($section -eq "untested") { $about = "Untested: the game reads it, but what it changes on a PC is not known yet. " + $about }
        $rows.Add([pscustomobject]@{
                key = $prefix + [string]$o.key; iniKey = [string]$o.key; section = $section; store = "ini"
                page = (Get-IniSettingPage ([string]$o.key) $section)
                label = $label; about = $about; tech = "settings.ini [$section] $([string]$o.key)"
                values = $values.ToArray(); live = $false; defaultText = "the game's own"; defaultValue = ""
                topic = $(if ($section -eq "untested") { Get-IniRowTopic ([string]$o.key) } else { "" })
            })
    }
    $rows.ToArray()
}

function Get-GameTopics {
    # The topics a long page is split into (its second row of chips): id -> title, in order.
    # Only the Quality page's rows (about 80) carry one; a page without topics shows no second row.
    $t = [ordered]@{}
    $t["general"] = "General"
    $t["light"] = "Light & shadow"
    $t["raytracing"] = "Ray tracing"
    $t["textures"] = "Textures"
    $t["texture-distance"] = "Texture distance"
    $t["water"] = "Water"
    $t["detail"] = "Detail"
    $t
}

function Get-IniRowTopic([string]$Key) {
    # The topic of one of the game's quality options, from its settings.ini key; "general" for the rest.
    $k = $Key.ToLowerInvariant()
    if ($k.StartsWith("water_")) { return "water" }
    if ($k.StartsWith("rt_") -or $k -match '^(bvh_quality|reflection_quality|mirror_quality|ssro_sample_count)$') { return "raytracing" }
    if ($k.StartsWith("texture_distance_") -or $k.StartsWith("tex_lod_scale_")) { return "texture-distance" }
    if ($k -match 'texture|decal|pom_quality') { return "textures" }
    if ($k -match 'shadow|light|illumination|volumetric|subsurface|alpha_transmission|timecycle') { return "light" }
    if ($k -match 'lod|distance|detail|tree|grass|imposter|vehicle_|cull|fur_|hair_|particle|deepsurface|damage|tessellation') { return "detail" }
    "general"
}

function Read-GameSettingsIni([string]$Path) {
    # key -> value of a settings.ini (the last line of a key wins, as rebar.exe reads it; "default" is
    # returned as ""). Empty when the file is missing.
    $out = @{}
    if ([string]$Path -eq "" -or -not (Test-Path -LiteralPath $Path)) { return $out }
    $text = [IO.File]::ReadAllText($Path)
    foreach ($line in @($text.TrimStart([char]0xFEFF) -split "`r?`n")) {
        $t = $line.Trim()
        if ($t -eq "" -or $t.StartsWith(";") -or $t.StartsWith("#") -or $t.StartsWith("[")) { continue }
        $at = $t.IndexOf("=")
        if ($at -lt 1) { continue }
        $key = $t.Substring(0, $at).Trim()
        $value = ($t.Substring($at + 1) -split '[;#]', 2)[0].Trim()
        if ($value -ieq "default") { $value = "" }
        $out[$key] = $value
    }
    $out
}

function Set-GameSettingsIniText([string]$Text, $Changes, $SectionOf) {
    # settings.ini's text with each key of $Changes (key -> value; "" = default) set as rebar.exe's menu
    # sets it: the key's last line is replaced (its inline comment kept), else the line goes after the
    # last entry of its [section], else a new section is added at the end. Every other line stays.
    $nl = if ($Text.Contains("`r`n")) { "`r`n" } else { "`n" }
    $lines = New-Object System.Collections.Generic.List[string]
    if ($Text -ne "") { foreach ($l in @(($Text.TrimStart([char]0xFEFF) -replace "`r`n", "`n").TrimEnd("`n") -split "`n")) { $lines.Add($l) } }
    $keyOf = {
        param([string]$l)
        $t = $l.Trim()
        if ($t -eq "" -or $t.StartsWith(";") -or $t.StartsWith("#") -or $t.StartsWith("[")) { return $null }
        $at = $t.IndexOf("="); if ($at -lt 1) { return $null }
        $t.Substring(0, $at).Trim()
    }
    foreach ($key in @($Changes.Keys)) {
        $value = [string]$Changes[$key]
        $hadLine = $false
        for ($i = $lines.Count - 1; $i -ge 0; $i--) { if ((& $keyOf $lines[$i]) -ceq $key) { $hadLine = $true; break } }
        if ($value -eq "") {
            if (-not $hadLine) { continue }   # nothing to put back: no line is the default too
            $value = "default"
        }
        $line = "$key = $value"
        if ($hadLine) {
            $old = $lines[$i]
            $eq = $old.IndexOf("=")
            $rest = $old.Substring($eq + 1)
            $c = $rest.IndexOfAny([char[]]";#")
            if ($c -ge 0) { $line = $line + " " + $rest.Substring($c).TrimEnd() }
            $lines[$i] = $line
            continue
        }
        $header = "[" + [string]$SectionOf[$key] + "]"
        $start = -1
        for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i].Trim() -ceq $header) { $start = $i; break } }
        if ($start -lt 0) {
            if ($lines.Count -gt 0) { $lines.Add("") }
            $lines.Add($header); $lines.Add($line)
            continue
        }
        $end = $lines.Count
        for ($i = $start + 1; $i -lt $lines.Count; $i++) { if ($lines[$i].Trim().StartsWith("[")) { $end = $i; break } }
        $after = $start
        for ($i = $end - 1; $i -gt $start; $i--) { if ($null -ne (& $keyOf $lines[$i])) { $after = $i; break } }
        $lines.Insert($after + 1, $line)
    }
    if ($lines.Count -eq 0) { return "" }
    ($lines -join $nl) + $nl
}

function Save-GameSettingsIni([string]$Path, $Changes, $SectionOf) {
    # Writes the changes into settings.ini (UTF-8 without a byte order mark, as rebar.exe writes it).
    # Returns the number of lines written; a change to the default of a key with no line writes none.
    $text = if (Test-Path -LiteralPath $Path) { [IO.File]::ReadAllText($Path) } else { "" }
    $new = Set-GameSettingsIniText $text $Changes $SectionOf
    if ($new -ceq $text) { return 0 }
    $dir = Split-Path -Parent $Path
    if ($dir -ne "" -and -not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Force -Path $dir) }
    [IO.File]::WriteAllText($Path, $new, (New-Object System.Text.UTF8Encoding $false))
    @($Changes.Keys).Count
}

# ---------------------------------------------------------------- this PC

function Get-HardwareFacts {
    # GPU name and dedicated memory (the display adapter class keys, which carry a 64-bit size),
    # RAM and the name of the first adapter. Best effort; never throws.
    $gpu = ""; $vram = 0.0
    try {
        $class = "HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}"
        foreach ($k in @(Get-ChildItem -Path $class -ErrorAction SilentlyContinue)) {
            $p = Get-ItemProperty -Path $k.PSPath -ErrorAction SilentlyContinue
            if ($null -eq $p -or $null -eq $p.PSObject.Properties["DriverDesc"]) { continue }
            $desc = [string]$p.DriverDesc
            if ($desc -match 'Basic|Remote|Virtual') { continue }
            $bytes = 0.0
            if ($null -ne $p.PSObject.Properties["HardwareInformation.qwMemorySize"]) { $bytes = [double]$p."HardwareInformation.qwMemorySize" }
            if ($bytes / 1GB -gt $vram) { $vram = $bytes / 1GB; $gpu = $desc }
            elseif ($gpu -eq "") { $gpu = $desc }
        }
    } catch { }
    $ram = 0.0
    try {
        Add-Type -AssemblyName Microsoft.VisualBasic
        $ram = (New-Object Microsoft.VisualBasic.Devices.ComputerInfo).TotalPhysicalMemory / 1GB
    } catch { }
    [pscustomobject]@{ Gpu = $gpu; VramGb = [Math]::Round($vram, 1); RamGb = [Math]::Round($ram, 1); Cores = [Environment]::ProcessorCount }
}

function Get-HwProbeText([string]$Exe) {
    # One status line about this PC (GPU, memory), no process started.
    $f = Get-HardwareFacts
    $gpu = if ($f.Gpu -ne "") { $f.Gpu } else { "GPU unknown" }
    $v = if ($f.VramGb -gt 0) { "$($f.VramGb) GB VRAM" } else { "VRAM unknown" }
    "$gpu  $(Get-Dot)  $v  $(Get-Dot)  $($f.RamGb) GB RAM"
}

function Get-ProfileMode([string]$Label) {
    # "Series X (Keyboard + Mouse)" -> "Keyboard + Mouse" (the text in the brackets).
    $m = [regex]::Match($Label, '\(([^)]*)\)')
    if ($m.Success) { $m.Groups[1].Value } else { "" }
}

function Get-RecommendedProfile($Reference, $Facts, [string]$CurrentId = "") {
    # The profile this PC suits: a Series X profile from 16 GB of VRAM (README: series-x is 16 GB+,
    # series-s 8-12 GB; a 16 GB card reports about 15.9, so the cut is 15), with the same input mode as the current one.
    # The console names come from the profiles themselves. "" when there is none to choose from.
    $profiles = @($Reference.Profiles)
    if ($profiles.Count -eq 0) { return "" }
    $wantConsole = if ($Facts.VramGb -ge 15 -or $Facts.VramGb -le 0) { "series-x" } else { "series-s" }
    $cur = Get-ReferenceProfile $Reference $CurrentId
    $mode = if ($null -ne $cur) { Get-ProfileMode ([string]$cur.Label) } else { "" }
    foreach ($p in $profiles) { if ($p.Console -eq $wantConsole -and (Get-ProfileMode ([string]$p.Label)) -eq $mode) { return [string]$p.Id } }
    foreach ($p in $profiles) { if ($p.Console -eq $wantConsole) { return [string]$p.Id } }
    [string]$profiles[0].Id
}

function Get-RecommendedHeapChoice($Reference, [double]$VramGb) {
    # The shader heap choice (from the helper .bat's own menu) for this much VRAM: the largest
    # whose minimum VRAM fits, else the smallest. $null when the .bat has none.
    $choices = @($Reference.HeapChoices | Sort-Object MinVramGb)
    if ($choices.Count -eq 0) { return $null }
    $pick = $choices[0]
    foreach ($c in $choices) { if ($VramGb -ge $c.MinVramGb) { $pick = $c } }
    $pick
}

function Test-NvidiaGpu([string]$Gpu) { $Gpu -match 'NVIDIA|GeForce|RTX|GTX|Quadro' }

function ConvertFrom-NvProfileStatus([string]$Text) {
    # The shader heap `rebar.exe nv-profile` reports, in MiB: 0 for not set / needs admin,
    # -1 when unknown or non-NVIDIA. Recognizes vodka's flagless nv-profile output as well as
    # legacy `shader heap N MiB` text.
    $best = -1
    foreach ($line in ($Text -split "`r?`n")) {
        $mb = -1
        $m = [regex]::Match($line, 'shader heap (\d+) MiB')
        if ($m.Success) { $mb = [int]$m.Groups[1].Value }
        elseif ($line -match 'shader heap setting (?:is set|written)') { $mb = 2048 }
        elseif ($line -match 'shader heap not set|heap not set \(the driver|writing the shader heap setting needs administrator rights') { $mb = 0 }
        if ($mb -ge 0 -and ($best -lt 0 -or $mb -lt $best)) { $best = $mb }
    }
    $best
}

function Get-NvHeapMb([string]$Exe) {
    # The NVIDIA driver shader heap status for rebar.exe, read with `rebar.exe nv-profile` (no
    # administrator rights needed to check). Exit 0 = set, exit 2 = needs admin (not set -> 0),
    # exit 3/1 = non-NVIDIA/error (-1).
    if ($Exe -eq "" -or -not [IO.File]::Exists($Exe)) { return -1 }
    try {
        if (Get-Command -Name Clear-RebarBrokenViseDlls -CommandType Function -ErrorAction SilentlyContinue) {
            [void](Clear-RebarBrokenViseDlls ([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($Exe))))
        }
        $r = Invoke-RebarToolCapture $Exe "nv-profile" "" 20000
        if ($r.TimedOut) { return -1 }
        if ($r.ExitCode -eq 2) { return 0 }
        if ($r.ExitCode -ne 0) { return -1 }
        return (ConvertFrom-NvProfileStatus ([string]$r.StdOut))
    } catch { return -1 }
}

function Get-NvHeapText([int]$Mb) {
    if ($Mb -eq 0) { return "the driver's default 512 MiB" }
    "$Mb MiB"
}

function Get-ShaderHeapPageKey { "shaders" }   # the Game Settings category that also shows the NVIDIA shader heap panel

function Get-ShaderHeapOptions($Reference, [double]$VramGb) {
    # The sizes the Shader heap category offers: each one larp's shader heap .bat lists (the sizes
    # `nv-profile --mb` takes), largest first, the one for this card marked, then the driver default
    # (Mb 0: removes Rebar's driver profile). Each: Mb, Label, Recommended.
    $choices = @($Reference.HeapChoices | Sort-Object Mb -Descending)
    if ($choices.Count -eq 0) {
        $choices = @([pscustomobject]@{ Mb = 2048; MinVramGb = 12 }, [pscustomobject]@{ Mb = 1024; MinVramGb = 8 })
    }
    $rec = Get-RecommendedHeapChoice ([pscustomobject]@{ HeapChoices = $choices }) $VramGb
    $out = New-Object System.Collections.Generic.List[object]
    foreach ($c in $choices) {
        $isRec = ($null -ne $rec -and [int]$c.Mb -eq [int]$rec.Mb)
        $label = "$($c.Mb) MiB (cards of $($c.MinVramGb) GB VRAM or more)"
        if ($isRec) { $label += " - recommended" }
        $out.Add([pscustomobject]@{ Mb = [int]$c.Mb; Label = $label; Recommended = $isRec })
    }
    $out.Add([pscustomobject]@{ Mb = 0; Label = "512 MiB (the driver's default; removes Rebar's driver profile)"; Recommended = $false })
    $out.ToArray()
}

function Get-ShaderHeapView([string]$Gpu, [double]$VramGb, [int]$NowMb, $Recommended, [bool]$HasExe) {
    # What the Shader heap category shows. NowMb from Get-NvHeapMb (0 default, -1 unknown).
    # Kind: ok (at least the recommended size), warn (smaller), info (cannot tell / not NVIDIA).
    $recMb = if ($null -ne $Recommended) { [int]$Recommended.Mb } else { 0 }
    $recText = if ($recMb -gt 0) { "$recMb MiB for this card ($Gpu, $VramGb GB VRAM)" } else { "-" }
    if (-not (Test-NvidiaGpu $Gpu)) {
        $gpuText = if ($Gpu -ne "") { $Gpu } else { "no GPU found" }
        return [pscustomobject]@{ Now = "Not an NVIDIA card ($gpuText)"; Recommended = "-"; Kind = "info"; CanApply = $false
            Note = "The shader heap is an NVIDIA driver setting. Nothing to set on this card." }
    }
    if (-not $HasExe) {
        return [pscustomobject]@{ Now = "Unknown"; Recommended = $recText; Kind = "info"; CanApply = $false
            Note = "Select a build on Play first." }
    }
    if ($NowMb -lt 0) {
        return [pscustomobject]@{ Now = "Could not read it"; Recommended = $recText; Kind = "info"; CanApply = $true
            Note = "rebar.exe nv-profile gave no answer (is the NVIDIA driver installed?). Apply still tries; Windows asks for administrator rights." }
    }
    $nowText = Get-NvHeapText $NowMb
    if ($recMb -gt 0 -and $NowMb -lt $recMb) {
        return [pscustomobject]@{ Now = "$nowText - too small"; Recommended = $recText; Kind = "warn"; CanApply = $true
            Note = "Once the game has loaded its ray-tracing pipelines a small heap fills, and the run ends with 0x887A0005 (device removed). Apply sets the size chosen above (Windows asks for administrator rights once); it stays set for later builds." }
    }
    [pscustomobject]@{ Now = "$nowText - OK"; Recommended = $recText; Kind = "ok"; CanApply = $true
        Note = "Set for rebar.exe in the NVIDIA driver; it stays set for later builds. Any other size can be chosen above." }
}

function Get-ShaderHeapWarning([string]$Gpu, [int]$NowMb, $Recommended) {
    # The before-launch warning for a shader heap below the size for this card; $null when there is
    # nothing to warn of (not NVIDIA, no recommendation, heap unknown, or big enough).
    if (-not (Test-NvidiaGpu $Gpu) -or $null -eq $Recommended -or $NowMb -lt 0 -or $NowMb -ge [int]$Recommended.Mb) { return $null }
    [pscustomobject]@{
        Id = "shader-heap"
        Title = "NVIDIA shader heap too small"
        Message = "The NVIDIA driver gives rebar.exe $(Get-NvHeapText $NowMb) of shader heap; this card ($Gpu) needs $($Recommended.Mb) MiB.`r`n`r`nPossible issues: once the game has loaded its ray-tracing pipelines the heap fills, and the game crashes with 0x887A0005 (device removed), usually a few minutes in.`r`n`r`nTo fix it: Game Settings > Shader heap > Apply, or Use recommended (Windows asks for administrator rights once)."
        Details = "Now: $(Get-NvHeapText $NowMb). Recommended: $($Recommended.Mb) MiB. Same as: rebar.exe nv-profile --mb $($Recommended.Mb) from an administrator PowerShell."
    }
}

function Get-RecommendedSettingsLead([string]$SavedFor, [string]$Version) {
    # The opening line of the once-per-version recommended-settings question; $null when it was
    # already answered for this version.
    if ($SavedFor -ceq $Version) { return $null }
    if ($SavedFor -eq "") { return "Recommended settings for this PC are ready." }
    "Rebar was updated. Recommended settings for this PC are ready again."
}

function Get-RecommendationText($Reference, $Facts, [string]$CurrentId, [int]$HeapMb = -1) {
    # Message and details for the recommended-settings dialog. $HeapMb: the NVIDIA shader heap now
    # (Get-NvHeapMb; -1 unknown). NeedsHeap: Use recommended also raises it to Heap.Mb.
    $id = Get-RecommendedProfile $Reference $Facts $CurrentId
    $label = if ($id -ne "") { (Get-ReferenceProfile $Reference $id).Label } else { "(none found)" }
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add("This PC: $($Facts.Gpu), $($Facts.VramGb) GB VRAM, $($Facts.RamGb) GB RAM.")
    $lines.Add("Profile: $label (larp's own recommendation, read from its batch file).")
    $heap = Get-RecommendedHeapChoice $Reference $Facts.VramGb
    $details = New-Object System.Collections.Generic.List[string]
    $needsHeap = $false
    if ($null -ne $heap -and (Test-NvidiaGpu $Facts.Gpu)) {
        if ($HeapMb -ge $heap.Mb) {
            $details.Add("NVIDIA shader heap: already $HeapMb MiB.")
        } else {
            $needsHeap = $true
            $now = if ($HeapMb -ge 0) { " (now $(Get-NvHeapText $HeapMb))" } else { "" }
            $details.Add("NVIDIA: Use recommended also raises the driver shader heap to $($heap.Mb) MiB$now; Windows asks for administrator rights once. Too small a heap ends the game with 0x887A0005 (device removed). $($heap.Text)")
        }
    }
    foreach ($r in @(Get-SystemRecommendations $Facts)) { $details.Add("$($r.Key)=$($r.Value): $($r.Why)") }
    if ($Facts.RamGb -gt 0 -and $Facts.RamGb -lt 16) { $details.Add("Under 16 GB of RAM: close other programs before the first long start.") }
    [pscustomobject]@{ ProfileId = $id; Message = ($lines -join "`r`n"); Details = ($details -join "`r`n"); Heap = $heap; NeedsHeap = $needsHeap }
}
