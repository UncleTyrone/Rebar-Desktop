# lib/ModUpdates.ps1: installed-mod updates, per-mod disable, and per-mod config files.
# Pure PowerShell 5.1, ASCII only. Loaded after ModManager.ps1.

function Test-RebarStoredModFile([string]$Path) {
    # A managed file is still installed when it is parked as <name>.off.
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    if ([IO.File]::Exists($Path)) { return $true }
    if ($Path.EndsWith(".off", [StringComparison]::OrdinalIgnoreCase)) { return $false }
    [IO.File]::Exists($Path + ".off")
}

function Get-RebarStoredModPath([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path)) { return "" }
    if ([IO.File]::Exists($Path)) { return $Path }
    if (-not $Path.EndsWith(".off", [StringComparison]::OrdinalIgnoreCase) -and [IO.File]::Exists($Path + ".off")) { return ($Path + ".off") }
    ""
}

function Set-RebarModFileParked([string]$EnabledPath, [bool]$Enabled) {
    # Parks one file as <name>.off, or restores it. Missing files are left alone.
    if ([string]::IsNullOrWhiteSpace($EnabledPath)) { return "" }
    $live = $EnabledPath
    if ($live.EndsWith(".off", [StringComparison]::OrdinalIgnoreCase)) { $live = $live.Substring(0, $live.Length - 4) }
    $off = $live + ".off"
    if ($Enabled) {
        if ([IO.File]::Exists($live)) { return $live }
        if (-not [IO.File]::Exists($off)) { return "" }
        if ([IO.File]::Exists($live)) { throw "$([IO.Path]::GetFileName($live)) already exists; remove or rename one of the two first." }
        try { [IO.File]::Move($off, $live) } catch { throw "Could not enable $([IO.Path]::GetFileName($live)): $($_.Exception.Message)" }
        return $live
    }
    if ([IO.File]::Exists($off) -and -not [IO.File]::Exists($live)) { return $off }
    if (-not [IO.File]::Exists($live)) { return "" }
    if ([IO.File]::Exists($off)) { throw "$([IO.Path]::GetFileName($off)) already exists; remove or rename one of the two first." }
    try { [IO.File]::Move($live, $off) } catch { throw "Could not disable $([IO.Path]::GetFileName($live)): $($_.Exception.Message)" }
    $off
}

function Test-ManagedModLoadFile([string]$Path) {
    $leaf = [IO.Path]::GetFileName([string]$Path)
    if ($leaf.EndsWith(".off", [StringComparison]::OrdinalIgnoreCase)) { $leaf = $leaf.Substring(0, $leaf.Length - 4) }
    $ext = [IO.Path]::GetExtension($leaf).ToLowerInvariant()
    @(".dll", ".asi", ".luau", ".exe") -contains $ext
}

function Get-ManagedModTogglePaths([string]$Id) {
    $paths = New-Object System.Collections.Generic.List[string]
    $seen = @{}
    $add = {
        param([string]$Path)
        if ([string]::IsNullOrWhiteSpace($Path)) { return }
        $live = $Path
        if ($live.EndsWith(".off", [StringComparison]::OrdinalIgnoreCase)) { $live = $live.Substring(0, $live.Length - 4) }
        if (-not (Test-ManagedModLoadFile $live)) { return }
        $key = $live.ToLowerInvariant()
        if ($seen.ContainsKey($key)) { return }
        $seen[$key] = $true
        $paths.Add($live)
    }
    $man = Get-InstalledModManifest $Id
    if ($null -ne $man) {
        foreach ($fp in @($man.Files)) { & $add ([string]$fp) }
    }
    if ($Id -ieq "vise") {
        $store = Get-RebarViseStoreDir
        & $add ([IO.Path]::Combine($store, "xinput1_4.dll"))
        & $add ([IO.Path]::Combine($store, "vise_core.dll"))
        $plug = Get-RebarPluginsStoreDir
        if ([IO.Directory]::Exists($plug)) {
            foreach ($file in @([IO.Directory]::GetFiles($plug))) {
                if (Test-ViseRuntimePluginName $file) { & $add $file }
            }
        }
    }
    if ($Id -ieq "vicehook") {
        & $add ([IO.Path]::Combine((Get-RebarModsRoot), "ViceHook.dll"))
    }
    if ($Id -ieq "gta-vi-rich-presence") {
        & $add ([IO.Path]::Combine((Get-RebarScriptsStoreDir), "discord_rpc.luau"))
        & $add ([IO.Path]::Combine((Get-GtaViRichPresenceHome), "gta6_rpc.exe"))
    }
    $paths.ToArray()
}

function Test-ManagedModEnabled([string]$Id) {
    $man = Get-InstalledModManifest $Id
    if ($null -ne $man -and $null -ne $man.PSObject.Properties["Enabled"] -and -not [bool]$man.Enabled) { return $false }
    $paths = @(Get-ManagedModTogglePaths $Id)
    if ($paths.Count -eq 0) { return $true }
    $anyLive = $false
    $anyParked = $false
    foreach ($p in $paths) {
        if ([IO.File]::Exists($p)) { $anyLive = $true }
        elseif ([IO.File]::Exists($p + ".off")) { $anyParked = $true }
    }
    if ($anyLive) { return $true }
    if ($anyParked) { return $false }
    $true
}

function Set-ManagedModManifestEnabled([string]$Id, [bool]$Enabled) {
    $safeId = ($Id -replace '[^A-Za-z0-9._-]', '_').ToLowerInvariant()
    $path = [IO.Path]::Combine((Get-ModManifestsDir), "$safeId.json")
    if (-not [IO.File]::Exists($path)) { return }
    try {
        $m = Read-JsonFile $path
        $rec = [ordered]@{
            Id = [string]$m.Id; Name = [string]$m.Name; Version = [string]$m.Version; Source = [string]$m.Source
            InstalledAt = [string]$m.InstalledAt; TargetDir = [string]$m.TargetDir; ModifiesGameDir = [bool]$m.ModifiesGameDir
            Enabled = [bool]$Enabled; Files = @($m.Files)
        }
        Write-JsonFile $rec $path
    } catch { }
}

function Set-ManagedModEnabled([string]$Id, [bool]$Enabled, [string]$Exe = "", [switch]$SkipSync) {
    if ([string]::IsNullOrWhiteSpace($Id)) { throw "No managed mod selected." }
    foreach ($p in @(Get-ManagedModTogglePaths $Id)) {
        [void](Set-RebarModFileParked $p $Enabled)
    }
    Set-ManagedModManifestEnabled $Id $Enabled
    if ($Id -ieq "gta-vi-rich-presence" -and -not $Enabled) {
        Stop-GtaViRichPresenceBridge
    }
    if ($SkipSync) {
        Apply-RebarDisabledMods $Exe
    } elseif ($Exe -ne "" -and [IO.File]::Exists($Exe)) {
        Sync-RebarManagedMods $Exe
    } else {
        Apply-RebarDisabledMods $Exe
    }
    if ($Id -ieq "gta-vi-rich-presence" -and $Enabled) {
        [void](Start-GtaViRichPresenceBridge)
    }
    $Enabled
}

function Apply-RebarDisabledMods([string]$Exe = "") {
    # After a sync, parked managed files must stay parked beside the build, and a restored
    # mod must have its build copies back under the live names.
    $exeDir = ""
    if ($Exe -ne "" -and [IO.File]::Exists($Exe)) { $exeDir = [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($Exe)) }
    foreach ($man in @(Get-InstalledModManifests)) {
        $id = [string]$man.Id
        if ($id -eq "") { continue }
        $on = Test-ManagedModEnabled $id
        foreach ($p in @(Get-ManagedModTogglePaths $id)) {
            [void](Set-RebarModFileParked $p $on)
            if ($exeDir -eq "") { continue }
            $leaf = [IO.Path]::GetFileName($p)
            $cands = New-Object System.Collections.Generic.List[string]
            $cands.Add([IO.Path]::Combine($exeDir, $leaf))
            $parent = [IO.Path]::GetFileName([IO.Path]::GetDirectoryName($p))
            if ($parent -ne "") { $cands.Add([IO.Path]::Combine($exeDir, $parent, $leaf)) }
            foreach ($c in $cands) {
                if ((Test-RebarStoredModFile $c) -or [IO.File]::Exists($c) -or [IO.File]::Exists($c + ".off")) {
                    try { [void](Set-RebarModFileParked $c $on) } catch { }
                }
            }
        }
        if ($id -ieq "gta-vi-rich-presence" -and -not $on) { Stop-GtaViRichPresenceBridge }
    }
}

function Get-InstalledModToggleFolders($App) {
    $exe = Get-AppSelectedExe $App
    $extra = Get-AppExtraModsDir $App
    $list = New-Object System.Collections.Generic.List[object]
    $seen = @{}
    $add = {
        param([string]$Path, [string]$Label)
        if ([string]::IsNullOrWhiteSpace($Path) -or -not [IO.Directory]::Exists($Path)) { return }
        try { $full = [IO.Path]::GetFullPath($Path).TrimEnd('\') } catch { return }
        $key = $full.ToLowerInvariant()
        if ($seen.ContainsKey($key)) { return }
        $seen[$key] = $true
        $list.Add([pscustomobject]@{ Path = $full; Label = $Label; Exists = $true })
    }
    foreach ($f in @(Get-ModFolders $exe "" $extra)) { & $add ([string]$f.Path) ([string]$f.Label) }
    & $add (Get-RebarPluginsStoreDir) "VISE plugins"
    if ($exe -ne "" -and [IO.File]::Exists($exe)) {
        $exeDir = [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($exe))
        if ($exeDir) { & $add ([IO.Path]::Combine($exeDir, "plugins")) "VISE plugins" }
    }
    $list.ToArray()
}

function Set-InstalledFileModEnabled($App, [string]$Path, [bool]$Enabled, [switch]$SkipSync) {
    $folders = @(Get-InstalledModToggleFolders $App)
    $newPath = Set-ModEnabled $folders $Path $Enabled
    $exe = Get-AppSelectedExe $App
    if (-not $SkipSync -and $exe -ne "" -and [IO.File]::Exists($exe)) { try { Sync-RebarManagedMods $exe } catch { } }
    $newPath
}

function Normalize-ModVersion([string]$Version) {
    $s = ([string]$Version).Trim()
    if ($s.Length -ge 1 -and ($s[0] -eq 'v' -or $s[0] -eq 'V')) { $s = $s.Substring(1) }
    $s.ToLowerInvariant()
}

function Test-ModUpdateAvailable([string]$Installed, [string]$Latest) {
    $latest = Normalize-ModVersion $Latest
    if ($latest -eq "" -or $latest -eq "latest" -or $latest -eq "installed") { return $false }
    $have = Normalize-ModVersion $Installed
    if ($have -eq "" -or $have -eq "local" -or $have -eq "installed" -or $have -eq "unknown") { return $true }
    $have -ne $latest
}

function Get-InstalledModCatalogEntry($App, [string]$Id, [string]$Name = "") {
    $want = ([string]$Id).ToLowerInvariant()
    $wantName = ([string]$Name).Trim().ToLowerInvariant()
    foreach ($m in @(Get-CuratedModsCatalog)) {
        if (([string]$m.Id).ToLowerInvariant() -eq $want) { return $m }
    }
    $cat = $null
    if ($null -ne $App) { $cat = $App.UnifiedModsCatalog }
    if ($null -ne $cat -and $null -ne $cat.PSObject.Properties["Mods"]) {
        foreach ($m in @($cat.Mods)) {
            if ($want -ne "" -and ([string]$m.Id).ToLowerInvariant() -eq $want) { return $m }
        }
        if ($wantName -ne "") {
            foreach ($m in @($cat.Mods)) {
                if (([string]$m.Name).Trim().ToLowerInvariant() -eq $wantName) { return $m }
            }
        }
    }
    if ($want -eq "gta-vi-rich-presence") {
        return [pscustomobject]@{
            Id = "gta-vi-rich-presence"; Name = "GTA VI Rich Presence"; Repo = "michaelpopi1/GTA-VI-Rich-Presence"
            Host = "github.com"; ApiType = "github"; AssetPattern = '(?i)^gta6-discord-rpc-windows-x64\.zip$'
            TargetKind = "discord-rpc"; Source = "portwatch"; Prereq = "vise"
        }
    }
    $null
}

function Get-InstalledModUpdateTargets($App) {
    $list = New-Object System.Collections.Generic.List[object]
    foreach ($entry in @(Get-InstalledModsPageEntries $App)) {
        if ([string]$entry.Kind -ne "managed") { continue }
        $id = [string]$entry.Id
        if ($id -eq "") { continue }
        $kind = "catalog"
        $mod = $null
        if ($id -ieq "vise") { $kind = "vise" }
        elseif ($id -ieq "vicehook") { $kind = "vicehook" }
        else {
            $mod = Get-InstalledModCatalogEntry $App $id ([string]$entry.Name)
            if ($null -eq $mod) { continue }
            if ([string](Get-CatalogProp $mod "InstallKind" "direct") -ne "direct" -and [string](Get-CatalogProp $mod "Repo" "") -eq "") { continue }
        }
        $list.Add([pscustomobject]@{
            Id = $id
            Name = [string]$entry.Name
            Version = [string]$entry.Version
            Kind = $kind
            Mod = $mod
            Enabled = [bool]$entry.Enabled
        })
    }
    $list.ToArray()
}

function Get-ViseLatestReleaseInfo {
    $ua = @{ "User-Agent" = (Get-RebarUpdateUserAgent); "Accept" = "application/vnd.github+json" }
    $rel = Invoke-RestMethod -Uri "https://api.github.com/repos/letilav0/VISE/releases/latest" -Headers $ua -TimeoutSec 20 -ErrorAction Stop
    $tag = [string](Get-CatalogProp $rel "tag_name" "")
    $asset = Get-ViseWindowsRunnerAsset $rel
    if ($null -eq $asset) { throw "No Windows VISE runner bundle found in the latest release." }
    [pscustomobject]@{
        Tag = $tag
        Name = [string](Get-CatalogProp $asset "name" "")
        Url = [string](Get-CatalogProp $asset "browser_download_url" "")
        Sha256 = $(
            $digest = [string](Get-CatalogProp $asset "digest" "")
            if ($digest -match '(?i)^sha256:([0-9a-f]{64})$') { $Matches[1].ToLowerInvariant() } else { "" }
        )
    }
}

function Get-ViceHookLatestReleaseInfo {
    $ua = @{ "User-Agent" = (Get-RebarUpdateUserAgent); "Accept" = "application/vnd.github+json" }
    $rels = $null
    try { $rels = Invoke-RestMethod -Uri "https://api.github.com/repos/ACDevkit/Kerosene/releases?per_page=10" -Headers $ua -TimeoutSec 20 -ErrorAction Stop }
    catch { $rels = Invoke-RestMethod -Uri "https://git.kerosene.gg/api/v1/repos/ACDevKit/Kerosene/releases?limit=10" -Headers $ua -TimeoutSec 20 -ErrorAction Stop }
    foreach ($rel in @($rels)) {
        if ([bool](Get-CatalogProp $rel "draft" $false)) { continue }
        $tag = [string](Get-CatalogProp $rel "tag_name" "")
        foreach ($a in @(Get-CatalogProp $rel "assets" @())) {
            $nm = [string](Get-CatalogProp $a "name" "")
            if ($nm -match '(?i)^Kerosene-.*-larp\.zip$') {
                return [pscustomobject]@{ Tag = $tag; Name = $nm; Url = [string](Get-CatalogProp $a "browser_download_url" ""); Sha256 = "" }
            }
        }
    }
    throw "Could not find a ViceHook package in the latest Kerosene release."
}

function Get-InstalledModLatestInfo($Target) {
    if ([string]$Target.Kind -eq "vise") { return (Get-ViseLatestReleaseInfo) }
    if ([string]$Target.Kind -eq "vicehook") { return (Get-ViceHookLatestReleaseInfo) }
    $asset = Get-ModReleaseAsset $Target.Mod
    if ($null -eq $asset) { throw "No release package found for $($Target.Name)." }
    [pscustomobject]@{ Tag = [string]$asset.Tag; Name = [string]$asset.Name; Url = [string]$asset.Url; Sha256 = [string]$asset.Sha256; Asset = $asset }
}

function Invoke-InstalledModUpdateCheck($Targets) {
    $out = New-Object System.Collections.Generic.List[object]
    foreach ($t in @($Targets)) {
        $row = [pscustomobject]@{
            Id = [string]$t.Id; Name = [string]$t.Name; Version = [string]$t.Version
            Latest = ""; HasUpdate = $false; Error = ""; Kind = [string]$t.Kind
        }
        try {
            $info = Get-InstalledModLatestInfo $t
            $row.Latest = [string]$info.Tag
            $row.HasUpdate = Test-ModUpdateAvailable ([string]$t.Version) ([string]$info.Tag)
        } catch {
            $row.Error = $_.Exception.Message
        }
        $out.Add($row)
    }
    $out.ToArray()
}

function Get-ModsUpdateSummary($Results, [bool]$Checking, [int]$Updating = 0, [string]$UpdatingName = "") {
    if ($Updating -gt 0) {
        if ($UpdatingName -ne "") {
            if ($Updating -eq 1) { return "Updating $UpdatingName..." }
            return "Updating $UpdatingName. $Updating mods left."
        }
        if ($Updating -eq 1) { return "Updating 1 mod..." }
        return "Updating $Updating mods..."
    }
    if ($Checking) { return "Checking installed mods for updates..." }
    $all = @($Results)
    if ($all.Count -eq 0) { return "No installed mods have an update source yet." }
    $updates = @($all | Where-Object { [bool]$_.HasUpdate }).Count
    $failed = @($all | Where-Object { [string]$_.Error -ne "" }).Count
    $text = if ($updates -eq 0) { "Installed mods are up to date." } elseif ($updates -eq 1) { "1 mod update is available." } else { "$updates mod updates are available." }
    if ($failed -gt 0) { $text += " $failed could not be checked." }
    $text
}

function Save-InstalledModUserConfigs([string]$Id) {
    # Keep the user's .ini/.cfg/.toml bytes so an update can put them back.
    $saved = @{}
    $man = Get-InstalledModManifest $Id
    if ($null -eq $man) { return $saved }
    foreach ($fp in @($man.Files)) {
        $p = [string]$fp
        $live = Get-RebarStoredModPath $p
        if ($live -eq "") { $live = $p }
        $ext = [IO.Path]::GetExtension(($live -replace '\.off$', '')).ToLowerInvariant()
        if (@(".ini", ".cfg", ".toml") -notcontains $ext) { continue }
        if (-not [IO.File]::Exists($live)) { continue }
        try { $saved[$live.ToLowerInvariant()] = [IO.File]::ReadAllBytes($live) } catch { }
    }
    if ($Id -ieq "vise") {
        foreach ($ini in @(
                [IO.Path]::Combine((Get-RebarViseStoreDir), "vise.ini"),
                [IO.Path]::Combine((Get-RebarProfilesStoreDir), "vise.ini")
            )) {
            if ([IO.File]::Exists($ini)) { try { $saved[$ini.ToLowerInvariant()] = [IO.File]::ReadAllBytes($ini) } catch { } }
        }
        $prof = Get-RebarProfilesStoreDir
        if ([IO.Directory]::Exists($prof)) {
            foreach ($f in @([IO.Directory]::GetFiles($prof, "*.ini", [IO.SearchOption]::AllDirectories))) {
                try { $saved[$f.ToLowerInvariant()] = [IO.File]::ReadAllBytes($f) } catch { }
            }
        }
    }
    $saved
}

function Restore-InstalledModUserConfigs($Saved) {
    if ($null -eq $Saved) { return }
    foreach ($key in @($Saved.Keys)) {
        try {
            $dir = [IO.Path]::GetDirectoryName($key)
            if ($dir -ne "" -and -not [IO.Directory]::Exists($dir)) { [void][IO.Directory]::CreateDirectory($dir) }
            [IO.File]::WriteAllBytes($key, [byte[]]$Saved[$key])
        } catch { }
    }
}

function Update-InstalledModFromRelease($Target, [string]$Exe, [string]$GameDir, [string]$DataDir) {
    $id = [string]$Target.Id
    $wasOn = $true
    try { $wasOn = Test-ManagedModEnabled $id } catch { $wasOn = [bool]$Target.Enabled }
    $saved = Save-InstalledModUserConfigs $id
    if (-not $wasOn) {
        try { [void](Set-ManagedModEnabled $id $true "") } catch { }
    }
    $tag = ""
    $count = 0
    if ([string]$Target.Kind -eq "vise") {
        if ($Exe -eq "" -or -not [IO.File]::Exists($Exe)) { throw "Select a Rebar build first so VISE knows where to install." }
        $info = Get-ViseLatestReleaseInfo
        $tmp = [IO.Path]::Combine([IO.Path]::GetTempPath(), "rebar-vise-" + [Guid]::NewGuid().ToString("N") + ".zip")
        try {
            Invoke-WebRequest -Uri $info.Url -OutFile $tmp -Headers @{ "User-Agent" = (Get-RebarUpdateUserAgent) } -UseBasicParsing -TimeoutSec 120 -ErrorAction Stop
            if ([string]$info.Sha256 -ne "") {
                $actual = Get-RebarFileSha256 $tmp
                if (-not $actual.Equals([string]$info.Sha256, [StringComparison]::OrdinalIgnoreCase)) { throw "SHA-256 mismatch for VISE bundle." }
            }
            $res = Install-ViseFromBundle $tmp $Exe ([string]$info.Tag) -SkipSync
            $tag = [string]$info.Tag
            $count = @($res.Files).Count
        } finally {
            if ([IO.File]::Exists($tmp)) { try { [IO.File]::Delete($tmp) } catch { } }
        }
    } elseif ([string]$Target.Kind -eq "vicehook") {
        if (Test-RebarViseHostsViceHook) {
            # VISE ships the ViceHook.dll this install loads. Updating VISE replaces that copy.
            $viseTarget = [pscustomobject]@{ Id = "vise"; Name = "VISE Plugin Loader"; Version = [string]$Target.Version; Kind = "vise"; Mod = $null; Enabled = $true }
            $viseDone = Update-InstalledModFromRelease $viseTarget $Exe $GameDir $DataDir
            $tag = [string]$viseDone.Tag
            $count = [int]$viseDone.FileCount
        } else {
            $res = Install-ViceHookPrerequisite (Get-RebarModsRoot) $true
            $tag = [string]$res.Version
            $count = @($res.Files).Count
        }
    } elseif ($id -ieq "gta-vi-rich-presence") {
        $rpc = Install-GtaViRichPresence $Exe $DataDir
        $tag = [string]$rpc.Version
        $count = @($rpc.Files).Count
    } else {
        $mod = $Target.Mod
        if ($null -eq $mod) { throw "No update source for $($Target.Name)." }
        $asset = Get-ModReleaseAsset $mod
        if ($null -eq $asset) { throw "No release package found for $($Target.Name)." }
        $tmp = [IO.Path]::Combine([IO.Path]::GetTempPath(), "rebar-modup-" + [Guid]::NewGuid().ToString("N") + [IO.Path]::GetExtension($asset.Name))
        try {
            $ProgressPreference = "SilentlyContinue"
            Invoke-WebRequest -Uri $asset.Url -OutFile $tmp -Headers @{ "User-Agent" = (Get-RebarUpdateUserAgent) } -UseBasicParsing -TimeoutSec 3600 -ErrorAction Stop
            $modsDir = Get-RebarModsRoot
            $targetDir = switch ([string](Get-CatalogProp $mod "TargetKind" "mods")) {
                "plugins" { Get-RebarPluginsStoreDir }
                "gamedir" { $GameDir }
                default { $modsDir }
            }
            if ([string]$targetDir -eq "") { throw "Set the folder this mod installs into before updating $($Target.Name)." }
            $preserve = ([string](Get-CatalogProp $mod "TargetKind" "") -eq "plugins" -or [string](Get-CatalogProp $mod "TargetKind" "") -eq "gamedir")
            $source = [string](Get-CatalogProp $mod "Source" "catalog")
            if ($source -eq "") { $source = "catalog" }
            $res = Install-ModArchiveOrFile $tmp $targetDir $id ([string]$Target.Name) $asset.Tag $source $false $asset.Sha256 $preserve $asset.Name $true $true
            $landed = if ($res.TargetDir) { [string]$res.TargetDir } else { $targetDir }
            $extra = @(Install-ModCompanionFiles $asset $landed)
            if ($extra.Count -gt 0) {
                $res.Files = @($res.Files) + $extra
                [void](Save-ModManifest $id ([string]$Target.Name) $asset.Tag $source @($res.Files) $landed $false)
            }
            $tag = [string]$asset.Tag
            $count = @($res.Files).Count
        } finally {
            if ([IO.File]::Exists($tmp)) { try { [IO.File]::Delete($tmp) } catch { } }
        }
    }
    Restore-InstalledModUserConfigs $saved
    if (-not $wasOn) { [void](Set-ManagedModEnabled $id $false $Exe) }
    # The page syncs once after the batch, so each update can finish as soon as the store has the new files.
    [pscustomobject]@{ Ok = $true; Id = $id; Name = [string]$Target.Name; Tag = $tag; FileCount = $count }
}

function Update-InstalledModsFromRelease($Targets, [string]$Exe, [string]$GameDir, [string]$DataDir) {
    $done = New-Object System.Collections.Generic.List[object]
    $fail = New-Object System.Collections.Generic.List[string]
    foreach ($t in @($Targets)) {
        try { $done.Add((Update-InstalledModFromRelease $t $Exe $GameDir $DataDir)) }
        catch { $fail.Add("$($t.Name): $($_.Exception.Message)") }
    }
    [pscustomobject]@{ Updated = $done.ToArray(); Failed = $fail.ToArray() }
}

function Get-InstalledModConfigKey($Entry) {
    if ([string]$Entry.Kind -eq "managed" -and [string]$Entry.Id -ne "") { return ("managed:" + ([string]$Entry.Id).ToLowerInvariant()) }
    if ([string]$Entry.Path -ne "") { return ("file:" + ([string]$Entry.Path).ToLowerInvariant()) }
    ("name:" + ([string]$Entry.Name).ToLowerInvariant())
}

function Get-ModIniStem([string]$Name) {
    $leaf = [IO.Path]::GetFileName([string]$Name)
    if ($leaf.EndsWith(".off", [StringComparison]::OrdinalIgnoreCase)) { $leaf = $leaf.Substring(0, $leaf.Length - 4) }
    [IO.Path]::GetFileNameWithoutExtension($leaf).ToLowerInvariant()
}

function Test-IniBelongsToMod($Ini, $Entry) {
    $stem = Get-ModIniStem ([string]$Ini.Name)
    if ($stem -eq "") { return $false }
    if (@("settings", "bindings", "rebar") -contains $stem) { return $false }
    $id = ([string]$Entry.Id).ToLowerInvariant()
    $nameStem = (([string]$Entry.Name) -replace '[^A-Za-z0-9]+', '').ToLowerInvariant()
    if ($id -ne "" -and ($stem -eq $id -or $stem.StartsWith($id + "-") -or $stem.StartsWith($id + "_"))) { return $true }
    if ($id -eq "vise" -and ($stem -eq "vise" -or $stem.StartsWith("vise-") -or $stem.StartsWith("vise_"))) { return $true }
    if ($id -eq "gta-vi-rich-presence" -and ($stem -eq "discord_rpc" -or $stem -eq "gta6_rpc" -or $stem.StartsWith("discord_rpc"))) { return $true }
    $man = $null
    if ($id -ne "") { $man = Get-InstalledModManifest $id }
    if ($null -ne $man) {
        foreach ($fp in @($man.Files)) {
            $live = Get-RebarStoredModPath ([string]$fp)
            if ($live -eq "") { $live = [string]$fp }
            if ([string]$Ini.Path -ieq $live) { return $true }
            if ((Get-ModIniStem $live) -eq $stem -and [IO.Path]::GetExtension($live).ToLowerInvariant() -ne ".ini") { return $true }
            if ((Get-ModIniStem ([string]$fp)) -eq $stem) { return $true }
        }
        $target = [string]$man.TargetDir
        if ($target -ne "" -and ([string]$Ini.Path).StartsWith($target.TrimEnd('\') + "\", [StringComparison]::OrdinalIgnoreCase)) {
            if ($id -ne "" -and $stem.Contains($id.Replace("-", ""))) { return $true }
        }
    }
    if ([string]$Entry.Kind -eq "file") {
        $modStem = Get-ModIniStem ([string]$Entry.Name)
        if ($modStem -ne "" -and ($stem -eq $modStem -or $stem.StartsWith($modStem + "-") -or $stem.StartsWith($modStem + "_"))) { return $true }
        $modDir = ""
        try { $modDir = [IO.Path]::GetDirectoryName([string]$Entry.Path) } catch { }
        if ($modDir -ne "" -and [string]$Ini.Folder -ieq $modDir -and $stem -eq $modStem) { return $true }
    }
    if ($nameStem -ne "" -and $stem.Replace("-", "").Replace("_", "") -eq $nameStem) { return $true }
    $false
}

function Add-InstalledModConfigPaths($App, $Entries) {
    $inis = @(Get-ModIniFiles (Get-AppSelectedExe $App) (Get-AppExtraModsDir $App))
    $claimed = @{}
    foreach ($entry in @($Entries)) {
        $paths = New-Object System.Collections.Generic.List[string]
        foreach ($ini in $inis) {
            $key = ([string]$ini.Path).ToLowerInvariant()
            if ($claimed.ContainsKey($key)) { continue }
            if (-not (Test-IniBelongsToMod $ini $entry)) { continue }
            $claimed[$key] = $true
            $paths.Add([string]$ini.Path)
        }
        $first = if ($paths.Count -gt 0) { [string]$paths[0] } else { [string]$entry.IniPath }
        if ($first -ne "" -and -not [IO.File]::Exists($first)) { $first = "" }
        $entry | Add-Member -NotePropertyName ConfigPaths -NotePropertyValue @($paths.ToArray()) -Force
        if ([string]$entry.IniPath -eq "" -and $first -ne "") { $entry.IniPath = $first }
    }
    $Entries
}


function Get-InstalledModUpdateRow($App, [string]$Id) {
    if ($null -eq $App -or -not $App.ContainsKey("ModsUpdateMap") -or $null -eq $App.ModsUpdateMap) { return $null }
    $key = ([string]$Id).ToLowerInvariant()
    if ($key -eq "" -or -not $App.ModsUpdateMap.ContainsKey($key)) { return $null }
    $App.ModsUpdateMap[$key]
}

function Read-InstalledModCardIniText($App) {
    if ([string]$App.ModsCardIniMode -eq "raw") { return [string]$App.ModsCardIniRawText }
    if ($null -eq $App.ModsCardIniStructure) { return [string]$App.ModsCardIniRawText }
    foreach ($c in @($App.ModsCardIniControls)) {
        if ($c.Kind -eq "bool") {
            $c.Line.Value = Format-IniBooleanValue ([bool]$c.Control.IsChecked) ([string]$c.Style)
        } else {
            $c.Line.Value = ([string]$c.Control.Text).Trim()
        }
    }
    ConvertTo-IniText $App.ModsCardIniStructure
}

function Add-InstalledModConfigPanel($App, $HostPanel, $Entry) {
    $paths = @()
    if ($null -ne $Entry.PSObject.Properties["ConfigPaths"]) { $paths = @($Entry.ConfigPaths | Where-Object { $_ -ne "" -and [IO.File]::Exists($_) }) }
    if ($paths.Count -eq 0 -and [string]$Entry.IniPath -ne "" -and [IO.File]::Exists([string]$Entry.IniPath)) { $paths = @([string]$Entry.IniPath) }
    if ($paths.Count -eq 0) { return }

    $panel = New-Object System.Windows.Controls.StackPanel
    $panel.Margin = New-Object System.Windows.Thickness 0, 8, 0, 0

    $bar = New-Object System.Windows.Controls.DockPanel
    $bar.Margin = New-Object System.Windows.Thickness 0, 0, 0, 8
    $btns = New-Object System.Windows.Controls.StackPanel
    $btns.Orientation = "Horizontal"
    [System.Windows.Controls.DockPanel]::SetDock($btns, "Right")

    $visual = New-Object System.Windows.Controls.Button
    $visual.Content = "Visual"; $visual.Tag = "visual"; $visual.MinHeight = 24; $visual.Height = 24; $visual.Padding = New-Object System.Windows.Thickness 8, 0, 8, 0; $visual.FontSize = 11
    $visual.Margin = New-Object System.Windows.Thickness 0, 0, 4, 0
    Add-UiHandler $visual "Click" "Invoke-UiInstalledModConfigMode"
    $raw = New-Object System.Windows.Controls.Button
    $raw.Content = "Raw"; $raw.Tag = "raw"; $raw.MinHeight = 24; $raw.Height = 24; $raw.Padding = New-Object System.Windows.Thickness 8, 0, 8, 0; $raw.FontSize = 11
    $raw.Margin = New-Object System.Windows.Thickness 0, 0, 8, 0
    Add-UiHandler $raw "Click" "Invoke-UiInstalledModConfigMode"
    $revert = New-Object System.Windows.Controls.Button
    $revert.Content = "Revert"; $revert.MinHeight = 24; $revert.Height = 24; $revert.Padding = New-Object System.Windows.Thickness 8, 0, 8, 0; $revert.FontSize = 11
    $revert.Margin = New-Object System.Windows.Thickness 0, 0, 4, 0
    Add-UiHandler $revert "Click" "Invoke-UiInstalledModConfigRevert"
    $save = New-Object System.Windows.Controls.Button
    $save.Content = "Save"; $save.MinHeight = 24; $save.Height = 24; $save.Padding = New-Object System.Windows.Thickness 10, 0, 10, 0; $save.FontSize = 11
    try { $save.Style = $App.Root.FindResource("Primary") } catch { }
    Add-UiHandler $save "Click" "Invoke-UiInstalledModConfigSave"
    [void]$btns.Children.Add($visual); [void]$btns.Children.Add($raw); [void]$btns.Children.Add($revert); [void]$btns.Children.Add($save)
    [void]$bar.Children.Add($btns)

    $pick = New-Object System.Windows.Controls.ComboBox
    $pick.MinHeight = 28; $pick.Height = 28; $pick.VerticalAlignment = "Center"
    $want = [string]$App.ModsCardIniPath
    $chosen = $null
    foreach ($p in $paths) {
        $item = New-Object System.Windows.Controls.ComboBoxItem
        $item.Content = Get-RebarFriendlyName ([IO.Path]::GetFileName($p))
        $item.ToolTip = [IO.Path]::GetFileName($p)
        $item.Tag = $p
        [void]$pick.Items.Add($item)
        if ($want -ne "" -and $p -ieq $want) { $chosen = $item }
    }
    if ($null -eq $chosen) { $chosen = $pick.Items[0] }
    $pick.SelectedItem = $chosen
    Add-UiHandler $pick "SelectionChanged" "Invoke-UiInstalledModConfigPicked"
    [void]$bar.Children.Add($pick)
    [void]$panel.Children.Add($bar)

    $path = [string]$chosen.Tag
    $App.ModsCardIniPath = $path
    $text = ""
    try { $text = [IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8) } catch { $text = "" }
    $App.ModsCardIniOriginal = $text
    $App.ModsCardIniRawText = $text

    if ([string]$App.ModsCardIniMode -eq "raw") {
        $box = New-Object System.Windows.Controls.TextBox
        $box.AcceptsReturn = $true
        $box.Text = $text
        $box.FontFamily = "Consolas"
        $box.FontSize = 11.5
        $box.MinHeight = 120
        $box.MaxHeight = 260
        $box.VerticalScrollBarVisibility = "Auto"
        $box.TextWrapping = "NoWrap"
        $App.ModsCardIniBox = $box
        $App.ModsCardIniControls = @()
        $App.ModsCardIniStructure = $null
        [void]$panel.Children.Add($box)
    } else {
        $scroll = New-Object System.Windows.Controls.ScrollViewer
        $scroll.MaxHeight = 260
        $scroll.VerticalScrollBarVisibility = "Auto"
        $rows = New-Object System.Windows.Controls.StackPanel
        $scroll.Content = $rows
        $struct = ConvertFrom-IniStructure $text
        $App.ModsCardIniStructure = $struct
        $controls = New-Object System.Collections.Generic.List[object]
        $pairs = @($struct.Lines | Where-Object { $_.Kind -eq "pair" })
        if ($pairs.Count -eq 0) {
            $empty = New-Object System.Windows.Controls.TextBlock
            $empty.Text = "This file has no key/value settings yet. Switch to Raw to edit it directly."
            $empty.Foreground = Get-UiBrush $App "Muted"
            $empty.FontSize = 11.5
            $empty.TextWrapping = "Wrap"
            [void]$rows.Children.Add($empty)
        }
        foreach ($pair in $pairs) {
            $row = New-Object System.Windows.Controls.Grid
            $row.Margin = New-Object System.Windows.Thickness 0, 0, 0, 6
            $c0 = New-Object System.Windows.Controls.ColumnDefinition; $c0.Width = New-Object System.Windows.GridLength 1, ([System.Windows.GridUnitType]::Star)
            $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = New-Object System.Windows.GridLength 180
            [void]$row.ColumnDefinitions.Add($c0); [void]$row.ColumnDefinitions.Add($c1)
            $lbl = New-Object System.Windows.Controls.TextBlock
            $lbl.Text = Format-IniKeyLabel $pair.Key
            $lbl.FontSize = 12
            $lbl.VerticalAlignment = "Center"
            $lbl.Foreground = Get-UiBrush $App "Text"
            [System.Windows.Controls.Grid]::SetColumn($lbl, 0)
            [void]$row.Children.Add($lbl)
            if ($null -ne $pair.BoolInfo -and [bool]$pair.BoolInfo.IsBool) {
                $cb = New-Object System.Windows.Controls.CheckBox
                $cb.IsChecked = [bool]$pair.BoolInfo.Checked
                $cb.Content = if ($pair.BoolInfo.Checked) { "Enabled" } else { "Disabled" }
                $cb.VerticalAlignment = "Center"
                $cb.HorizontalAlignment = "Right"
                $cb.add_Checked({ param($s, $ev) $s.Content = "Enabled" })
                $cb.add_Unchecked({ param($s, $ev) $s.Content = "Disabled" })
                [System.Windows.Controls.Grid]::SetColumn($cb, 1)
                [void]$row.Children.Add($cb)
                $controls.Add([pscustomobject]@{ Line = $pair; Kind = "bool"; Style = $pair.BoolInfo.Style; Control = $cb })
            } else {
                $tb = New-Object System.Windows.Controls.TextBox
                $tb.Text = [string]$pair.Value
                $tb.Height = 32
                $tb.MinHeight = 32
                $tb.FontSize = 12
                $tb.VerticalContentAlignment = "Center"
                [System.Windows.Controls.Grid]::SetColumn($tb, 1)
                [void]$row.Children.Add($tb)
                $controls.Add([pscustomobject]@{ Line = $pair; Kind = "text"; Style = "text"; Control = $tb })
            }
            [void]$rows.Children.Add($row)
        }
        $App.ModsCardIniControls = $controls.ToArray()
        $App.ModsCardIniBox = $null
        [void]$panel.Children.Add($scroll)
        try {
            $shown = Read-InstalledModCardIniText $App
            if ($null -ne $shown) { $App.ModsCardIniOriginal = [string]$shown }
        } catch { }
    }
    [void]$HostPanel.Children.Add($panel)
}
