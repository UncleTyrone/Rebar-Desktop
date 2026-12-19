# lib/Profiles.ps1: Named & Shareable Settings Profiles, ported from pure vodka v0.7.7
# (sources/vodka/launcher/src-tauri/src/profiles.rs). Machine-local and DLC settings are never
# overwritten when switching or importing profiles. Pure functions, ASCII only.

function Get-ProfileIsolatedSwitchKeys {
    # Switches that belong to this PC or account and are never overwritten by profile switch/import.
    @(
        "REBAR_OWNED",
        "REBAR_OWNED_PACK_ULTIMATE",
        "REBAR_OWNED_PACK_VICE_CITY",
        "REBAR_GAME_LANGUAGE",
        "REBAR_NO_MODS",
        "REBAR_MODS_DIR",
        "REBAR_MFG_UNLOCKER_DLL"
    )
}

function Get-ProfilesFilePath($Folders) {
    [IO.Path]::Combine([string]$Folders.Root, "rebar-profiles.json")
}

function New-DefaultProfilesStore {
    [ordered]@{
        schema   = 1
        active   = "Default"
        profiles = [ordered]@{
            Default = $null
        }
    }
}

function Read-NamedProfiles([string]$Path) {
    # Returns @{ schema; active; profiles (ordered hashtable: name -> snapshot or $null) }.
    $store = New-DefaultProfilesStore
    if ([string]$Path -eq "" -or -not [IO.File]::Exists($Path)) { return $store }
    try {
        $raw = Read-JsonFile $Path
        if ($null -eq $raw) { return $store }
        if ($null -ne $raw.PSObject.Properties["active"] -and [string]$raw.active -ne "") {
            $store.active = [string]$raw.active
        }
        if ($null -ne $raw.PSObject.Properties["profiles"] -and $null -ne $raw.profiles) {
            $map = [ordered]@{}
            foreach ($p in @($raw.profiles.PSObject.Properties)) {
                $name = ([string]$p.Name).Trim()
                if ($name -eq "") { continue }
                $map[$name] = $p.Value
            }
            if (-not $map.Contains("Default")) { $map["Default"] = $null }
            $store.profiles = $map
        }
        if (-not $store.profiles.Contains([string]$store.active)) { $store.active = "Default" }
    } catch { }
    $store
}

function Save-NamedProfiles($Store, [string]$Path) {
    if ([string]$Path -eq "") { return }
    $dir = [IO.Path]::GetDirectoryName($Path)
    if ($dir -and -not [IO.Directory]::Exists($dir)) { [void][IO.Directory]::CreateDirectory($dir) }
    Write-JsonFile $Store $Path
}

function Get-ProfileSnapshotFromSettings($Settings, $IniValues = $null) {
    # Captures shareable gameplay/graphics settings (excluding machine-local & DLC keys).
    $isolated = Get-ProfileIsolatedSwitchKeys
    $d = Get-OverrideDelta $Settings
    $over = [ordered]@{}
    foreach ($k in @($d.Overrides.Keys)) {
        if ($isolated -contains $k) { continue }
        $over[$k] = [string]$d.Overrides[$k]
    }
    $unset = @($d.Unset | Where-Object { $isolated -notcontains $_ })
    $ini = [ordered]@{}
    if ($null -ne $IniValues) {
        foreach ($k in @($IniValues.Keys | Sort-Object)) {
            $v = [string]$IniValues[$k]
            if ($v -ne "") { $ini[$k] = $v }
        }
    }
    [ordered]@{
        schema    = 1
        preset    = [string]$Settings.Preset
        console   = [string]$Settings.Console
        overrides = $over
        unset     = [string[]]@($unset)
        ini       = $ini
    }
}

function Apply-ProfileSnapshotToSettings($Settings, $Snapshot) {
    # Applies a saved/imported profile snapshot to $Settings while keeping machine-local/DLC keys intact.
    # Returns an ordered hashtable of settings.ini changes to persist.
    $iniChanges = [ordered]@{}
    if ($null -eq $Snapshot) { return $iniChanges }
    $isolated = Get-ProfileIsolatedSwitchKeys
    $prevGrid = Get-GridTable $Settings
    $kept = [ordered]@{}
    foreach ($k in $isolated) {
        if ($prevGrid.Contains($k)) { $kept[$k] = [string]$prevGrid[$k] }
    }

    $preset = ""
    if ($Snapshot -is [System.Collections.IDictionary] -and $Snapshot.Contains("preset")) { $preset = [string]$Snapshot["preset"] }
    elseif ($null -ne $Snapshot.PSObject.Properties["preset"]) { $preset = [string]$Snapshot.preset }
    if ($preset -ne "" -and (Get-RebarPresets).Contains($preset)) {
        Set-SettingsPreset $Settings $preset
    }

    $console = ""
    if ($Snapshot -is [System.Collections.IDictionary] -and $Snapshot.Contains("console")) { $console = [string]$Snapshot["console"] }
    elseif ($null -ne $Snapshot.PSObject.Properties["console"]) { $console = [string]$Snapshot.console }
    if ($console -ne "" -and ((Get-Consoles) -contains $console)) {
        $Settings.Console = $console
    }

    $table = ConvertTo-RowTable $Settings.Switches
    $unsetList = if ($Snapshot -is [System.Collections.IDictionary] -and $Snapshot.Contains("unset")) { @($Snapshot["unset"]) }
        elseif ($null -ne $Snapshot.PSObject.Properties["unset"]) { @($Snapshot.unset) } else { @() }
    foreach ($u in $unsetList) {
        $un = [string]$u
        if ($isolated -contains $un) { continue }
        if ($table.Contains($un)) { $table.Remove($un) }
    }

    $overObj = if ($Snapshot -is [System.Collections.IDictionary] -and $Snapshot.Contains("overrides")) { $Snapshot["overrides"] }
        elseif ($null -ne $Snapshot.PSObject.Properties["overrides"]) { $Snapshot.overrides } else { $null }
    if ($null -ne $overObj) {
        if ($overObj -is [System.Collections.IDictionary]) {
            foreach ($k in @($overObj.Keys)) {
                if ($isolated -contains [string]$k) { continue }
                if (Test-SwitchName ([string]$k)) { $table[[string]$k] = [string]$overObj[$k] }
            }
        } else {
            foreach ($p in @($overObj.PSObject.Properties)) {
                if ($isolated -contains [string]$p.Name) { continue }
                if (Test-SwitchName ([string]$p.Name)) { $table[[string]$p.Name] = [string]$p.Value }
            }
        }
    }

    # Restore isolated local/DLC switches untouched
    foreach ($k in @($kept.Keys)) { $table[$k] = [string]$kept[$k] }
    $Settings.Switches = @(ConvertTo-SwitchRows $table)

    $iniObj = if ($Snapshot -is [System.Collections.IDictionary] -and $Snapshot.Contains("ini")) { $Snapshot["ini"] }
        elseif ($null -ne $Snapshot.PSObject.Properties["ini"]) { $Snapshot.ini } else { $null }
    if ($null -ne $iniObj) {
        if ($iniObj -is [System.Collections.IDictionary]) {
            foreach ($k in @($iniObj.Keys)) { $iniChanges[[string]$k] = [string]$iniObj[$k] }
        } else {
            foreach ($p in @($iniObj.PSObject.Properties)) { $iniChanges[[string]$p.Name] = [string]$p.Value }
        }
    }
    $iniChanges
}

function Get-ValidProfileName([string]$Name) {
    $clean = ([string]$Name).Trim()
    if ($clean -eq "") { throw "Enter a profile name." }
    if ($clean.Length -gt 48) { throw "Profile name must be 48 characters or fewer." }
    $clean
}

function New-NamedProfile($Store, [string]$Name, $Snapshot) {
    $clean = Get-ValidProfileName $Name
    if ($Store.profiles.Contains($clean)) { throw "A profile named '$clean' already exists." }
    $Store.profiles[$clean] = $Snapshot
    $Store.active = $clean
    $clean
}

function Rename-NamedProfile($Store, [string]$OldName, [string]$NewName) {
    if ($OldName -ceq "Default") { throw "The Default profile cannot be renamed." }
    $clean = Get-ValidProfileName $NewName
    if (-not $Store.profiles.Contains($OldName)) { throw "Profile '$OldName' not found." }
    if ($Store.profiles.Contains($clean)) { throw "A profile named '$clean' already exists." }
    $snap = $Store.profiles[$OldName]
    $next = [ordered]@{}
    foreach ($k in @($Store.profiles.Keys)) {
        if ($k -ceq $OldName) { $next[$clean] = $snap } else { $next[$k] = $Store.profiles[$k] }
    }
    $Store.profiles = $next
    if ($Store.active -ceq $OldName) { $Store.active = $clean }
    $clean
}

function Remove-NamedProfile($Store, [string]$Name) {
    if ($Name -ceq "Default") { throw "The Default profile cannot be deleted." }
    if (-not $Store.profiles.Contains($Name)) { throw "Profile '$Name' not found." }
    $Store.profiles.Remove($Name)
    if ($Store.active -ceq $Name) { $Store.active = "Default" }
}

function Export-NamedProfileJson([string]$Name, $Snapshot, [string]$Path) {
    $payload = [ordered]@{
        schema   = 1
        name     = $Name
        exported = (Get-Date -Format "yyyy-MM-ddTHH:mm:ss")
        profile  = $Snapshot
    }
    Write-JsonFile $payload $Path
    $Path
}

function Import-NamedProfileJson([string]$Path) {
    if (-not [IO.File]::Exists($Path)) { throw "File not found: $Path" }
    $raw = Read-JsonFile $Path
    if ($null -eq $raw) { throw "The profile JSON file is empty." }
    $name = ""
    $snap = $null
    if ($null -ne $raw.PSObject.Properties["profile"] -and $null -ne $raw.profile) {
        $snap = $raw.profile
        if ($null -ne $raw.PSObject.Properties["name"]) { $name = ([string]$raw.name).Trim() }
    } elseif ($null -ne $raw.PSObject.Properties["overrides"] -or $null -ne $raw.PSObject.Properties["console"]) {
        $snap = $raw
        if ($null -ne $raw.PSObject.Properties["name"]) { $name = ([string]$raw.name).Trim() }
    } else {
        throw "Unrecognized Rebar profile JSON format."
    }
    if ($null -eq $snap) { throw "The profile JSON has no profile object." }
    if ($null -ne $snap.PSObject.Properties["console"] -and $null -ne $snap.console) {
        $console = ([string]$snap.console).Trim().ToLowerInvariant()
        if ($console -ne "" -and $console -ne "series-s" -and $console -ne "series-x" -and $console -ne "ps5-pro") {
            throw "Invalid profile field console: '$($snap.console)'."
        }
    }
    if ($null -ne $snap.PSObject.Properties["overrides"] -and $null -ne $snap.overrides -and $snap.overrides -isnot [System.Management.Automation.PSCustomObject] -and $snap.overrides -isnot [hashtable] -and $snap.overrides -isnot [System.Collections.IDictionary]) {
        throw "Invalid profile field overrides: expected an object, got $($snap.overrides.GetType().Name)."
    }
    if ($name -eq "") { $name = [IO.Path]::GetFileNameWithoutExtension($Path) }
    [pscustomobject]@{ Name = $name; Snapshot = $snap }
}
