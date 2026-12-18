# lib/ModManager.ps1: Full pure-vodka Mods Manager ported from AmericasLauncher:
# - Security guards: PE64/AMD64 DLL header check, zip-slip & proxy DLL blocklist, SHA-256 verification
# - Automatic prerequisite manager: VISE (xinput1_4.dll + vise_core.dll + plugins\ + scripts\) & ViceHook.dll
# - 11 curated 1-click pure-vodka mods (incl. VarIable Weather REBAR_WEATHER_FIX=0 lock & opt-in TrueKeys)
# - Live PortWatch VI Mod Catalog (mods.json + api/lab/mods) with vodka >=75% filter & GitHub SHA-256 installs
# - Manifest tracking (%LOCALAPPDATA%\rebar\mod-manifests\), 1-click Uninstall, Drag-and-Drop archive install
# - Inline .ini Settings Editor across mods\, plugins\, scripts\, and exe folder.
# Pure PowerShell 5.1, ASCII only.

# ---------------------------------------------------------------- Security & PE64 validation

function Get-BlockedSystemProxyDlls {
    @(
        "version.dll", "winmm.dll", "d3d12.dll", "dxgi.dll", "d3d11.dll", "dinput8.dll",
        "ws2_32.dll", "kernel32.dll", "ntdll.dll", "user32.dll", "advapi32.dll", "dbghelp.dll",
        "dxcore.dll", "d3d12core.dll"
    )
}

function Test-SafeZipEntryName([string]$EntryName, [bool]$AllowViseXinput = $false) {
    if ([string]::IsNullOrWhiteSpace($EntryName)) { return $false }
    $norm = $EntryName.Replace('/', '\')
    if ($norm.StartsWith("\") -or $norm -match '^[A-Za-z]:' -or $norm -match '[\x00-\x1F]') { return $false }
    foreach ($seg in @($norm -split '\\')) {
        if ($seg -eq "..") { return $false }
    }
    $leaf = [IO.Path]::GetFileName($norm).ToLowerInvariant()
    if ((Get-BlockedSystemProxyDlls) -contains $leaf) { return $false }
    if ($leaf -eq "xinput1_4.dll" -and -not $AllowViseXinput) { return $false }
    $true
}

function Test-Pe64Binary([string]$Path) {
    # Checks MZ + PE\0\0 + IMAGE_FILE_MACHINE_AMD64 (0x8664) without loading the binary.
    if (-not [IO.File]::Exists($Path)) { return $false }
    $fs = $null
    try {
        $fs = [IO.File]::OpenRead($Path)
        if ($fs.Length -lt 64) { return $false }
        $hdr = New-Object byte[] 64
        [void]$fs.Read($hdr, 0, 64)
        if ($hdr[0] -ne 0x4D -or $hdr[1] -ne 0x5A) { return $false }
        $peOff = [BitConverter]::ToInt32($hdr, 60)
        if ($peOff -lt 64 -or ($peOff + 6) -gt $fs.Length) { return $false }
        [void]$fs.Seek($peOff, [IO.SeekOrigin]::Begin)
        $sig = New-Object byte[] 6
        [void]$fs.Read($sig, 0, 6)
        if ($sig[0] -ne 0x50 -or $sig[1] -ne 0x45 -or $sig[2] -ne 0 -or $sig[3] -ne 0) { return $false }
        $machine = [BitConverter]::ToUInt16($sig, 4)
        return ($machine -eq 0x8664)
    } catch { return $false }
    finally { if ($null -ne $fs) { $fs.Dispose() } }
}

function Get-RebarFileSha256([string]$Path) {
    if (-not [IO.File]::Exists($Path)) { return "" }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $fs = [IO.File]::OpenRead($Path)
    try {
        $bytes = $sha.ComputeHash($fs)
        ([BitConverter]::ToString($bytes) -replace '-', '').ToLowerInvariant()
    } finally { $fs.Dispose(); $sha.Dispose() }
}

function Test-Sha256Hex([string]$Hex) {
    ([string]$Hex) -match '^[0-9a-fA-F]{64}$'
}

# ---------------------------------------------------------------- Manifests & Prerequisites

function Get-ModManifestsDir {
    [IO.Path]::Combine((Get-RebarHomeDir), "mod-manifests")
}

function Get-InstalledModManifests {
    $dir = Get-ModManifestsDir
    if (-not [IO.Directory]::Exists($dir)) { return @() }
    $list = New-Object System.Collections.Generic.List[object]
    foreach ($f in @(Get-ChildItem -LiteralPath $dir -Filter "*.json" -File -ErrorAction SilentlyContinue | Sort-Object Name)) {
        try { $list.Add((Read-JsonFile $f.FullName)) } catch { }
    }
    $list.ToArray()
}

function Save-ModManifest([string]$Id, [string]$Name, [string]$Version, [string]$Source, [string[]]$Files, [string]$TargetDir, [bool]$ModifiesGameDir = $false) {
    $dir = Get-ModManifestsDir
    [void][IO.Directory]::CreateDirectory($dir)
    $safeId = ($Id -replace '[^A-Za-z0-9._-]', '_').ToLowerInvariant()
    $path = [IO.Path]::Combine($dir, "$safeId.json")
    $rec = [ordered]@{
        Id              = $Id
        Name            = $Name
        Version         = $Version
        Source          = $Source
        InstalledAt     = (Get-Date).ToString("o")
        TargetDir       = $TargetDir
        ModifiesGameDir = $ModifiesGameDir
        Files           = @($Files)
    }
    Write-JsonFile $rec $path
    $path
}

function Remove-InstalledModByManifest([string]$Id, [string]$GameDir = "") {
    $safeId = ($Id -replace '[^A-Za-z0-9._-]', '_').ToLowerInvariant()
    $path = [IO.Path]::Combine((Get-ModManifestsDir), "$safeId.json")
    if (-not [IO.File]::Exists($path)) { return 0 }
    $m = Read-JsonFile $path
    $removed = 0
    foreach ($fp in @($m.Files)) {
        $p = [string]$fp
        if ($p -eq "") { continue }
        foreach ($cand in @($p, "$p.off")) {
            if ([IO.File]::Exists($cand)) {
                try { [IO.File]::Delete($cand); $removed++ } catch { }
            }
        }
    }
    # Special cleanup for TrueKeys: re-enable pure vodka bindings.ini when removed
    if ($Id -ieq "truekeys" -and $GameDir -ne "") {
        [void](Set-VodkaBindingsEnabledForTrueKeys $GameDir $true)
    }
    try { [IO.File]::Delete($path) } catch { }
    $removed
}

function Get-ModPrerequisitesStatus([string]$Exe) {
    $exeDir = if ($Exe -ne "" -and [IO.File]::Exists($Exe)) { [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($Exe)) } else { "" }
    $modsDir = if ($exeDir -ne "") { [IO.Path]::Combine($exeDir, "mods") } else { [IO.Path]::Combine((Get-RebarHomeDir), "mods") }
    $localMods = [IO.Path]::Combine((Get-RebarHomeDir), "mods")
    $viseXinput = if ($exeDir -ne "") { [IO.File]::Exists([IO.Path]::Combine($exeDir, "xinput1_4.dll")) } else { $false }
    $viseCore = if ($exeDir -ne "") { [IO.File]::Exists([IO.Path]::Combine($exeDir, "vise_core.dll")) } else { $false }
    $viceHook = ([IO.File]::Exists([IO.Path]::Combine($modsDir, "ViceHook.dll"))) -or ([IO.File]::Exists([IO.Path]::Combine($localMods, "ViceHook.dll")))
    $proxyConflict = $viseXinput -and (-not $viseCore)
    [pscustomobject]@{
        ExeDir        = $exeDir
        ModsDir       = $modsDir
        ViseInstalled = ($viseXinput -and $viseCore)
        ViceHookReady = $viceHook
        ProxyConflict = $proxyConflict
        PluginsDir    = if ($exeDir -ne "") { [IO.Path]::Combine($exeDir, "plugins") } else { "" }
        ScriptsDir    = if ($exeDir -ne "") { [IO.Path]::Combine($exeDir, "scripts") } else { "" }
    }
}

function Set-VodkaBindingsEnabledForTrueKeys([string]$DataDirOrExeDir, [bool]$Enabled) {
    # Pure vodka bindings.ini toggle: TrueKeys sets Enabled = 0 on install and Enabled = 1 on uninstall.
    if ([string]::IsNullOrWhiteSpace($DataDirOrExeDir)) { return $false }
    $ini = [IO.Path]::Combine($DataDirOrExeDir, "bindings.ini")
    if (-not [IO.File]::Exists($ini)) { return $false }
    $val = if ($Enabled) { "1" } else { "0" }
    $text = [IO.File]::ReadAllText($ini, [System.Text.Encoding]::UTF8)
    if ($text -match '(?m)^\s*Enabled\s*=') {
        $text = [regex]::Replace($text, '(?m)^\s*Enabled\s*=.*$', "Enabled = $val")
    } else {
        $text = "Enabled = $val`r`n" + $text
    }
    [IO.File]::WriteAllText($ini, $text, (New-Object System.Text.UTF8Encoding $false))
    $true
}

# ---------------------------------------------------------------- 11 Curated 1-Click Pure-Vodka Mods

function Get-CuratedModsCatalog {
    @(
        [pscustomobject]@{ Id = "world-smith"; Name = "World Smith Trainer VI"; Repo = "worldsmithvi/worldsmithtrainervi"; Host = "gitlab.com"; Prereq = "none"; Category = "Mod menus"; ModifiesGameDir = $false; LocksWeatherFix = $false; Summary = "In-game trainer and sandbox toolkit (worldsmith.dll)." }
        [pscustomobject]@{ Id = "pandamart"; Name = "PandaMart"; Repo = "Leering/PandaMart"; Host = "github.com"; Prereq = "none"; Category = "Fun"; ModifiesGameDir = $false; LocksWeatherFix = $false; Summary = "Story-mode shop mod with configurable pandamart.ini." }
        [pscustomobject]@{ Id = "variable-weather"; Name = "VarIable Weather Everywhere"; Repo = "portwatch/variable-weather"; Host = "github.com"; Prereq = "none"; Category = "Graphics"; ModifiesGameDir = $false; LocksWeatherFix = $true; Summary = "Dynamic weather spells and storms (auto-locks REBAR_WEATHER_FIX=0 while enabled)." }
        [pscustomobject]@{ Id = "fastermp"; Name = "FasterMP / SixM"; Repo = "portwatch/fastermp"; Host = "github.com"; Prereq = "none"; Category = "Multiplayer"; ModifiesGameDir = $false; LocksWeatherFix = $false; Summary = "Press F8 in-game to browse and join co-op multiplayer servers." }
        [pscustomobject]@{ Id = "sumonoir-achievements"; Name = "SumoNoir Achievements"; Repo = "sumo1433/sumonoir-achievements"; Host = "github.com"; Prereq = "none"; Category = "Fun"; ModifiesGameDir = $false; LocksWeatherFix = $false; Summary = "Achievement tracker overlay (Achievements.dll)." }
        [pscustomobject]@{ Id = "kerosene"; Name = "Kerosene"; Repo = "ACDevkit/Kerosene"; Host = "github.com"; Prereq = "vicehook"; Category = "Mod menus"; ModifiesGameDir = $false; LocksWeatherFix = $false; Summary = "ASI menu with outfits & bookmarks (auto-installs ViceHook.dll)." }
        [pscustomobject]@{ Id = "menyoo-dx12"; Name = "Menyoo DX12"; Repo = "joeplenty/menyoo-dx12"; Host = "github.com"; Prereq = "none"; Category = "Mod menus"; ModifiesGameDir = $false; LocksWeatherFix = $false; Summary = "DX12 trainer extracted natively into mods\ for rebar.exe." }
        [pscustomobject]@{ Id = "custom-radio"; Name = "Custom Radio"; Repo = "kunaiss/gta-6-custom-radio-station"; Host = "github.com"; Prereq = "vise"; Category = "Fun"; ModifiesGameDir = $false; LocksWeatherFix = $false; Summary = "Add local music, YouTube, Plex, or Spotify to the radio wheel (auto-installs VISE)." }
        [pscustomobject]@{ Id = "leonida-exchange"; Name = "Leonida Exchange"; Repo = "Geovannisz/leonida-exchange"; Host = "github.com"; Prereq = "none"; Category = "Fun"; ModifiesGameDir = $false; LocksWeatherFix = $false; Summary = "In-game stock market and economy mod." }
        [pscustomobject]@{ Id = "modmee"; Name = "Modmee"; Repo = "portwatch/modmee"; Host = "github.com"; Prereq = "none"; Category = "Other"; ModifiesGameDir = $false; LocksWeatherFix = $false; Summary = "Community utility mod (discoverable via PortWatch catalog)." }
        [pscustomobject]@{ Id = "truekeys"; Name = "TrueKeys (Opt-In)"; Repo = "FiveNine/truekeys"; Host = "github.com"; Prereq = "none"; Category = "Fixes"; ModifiesGameDir = $true; LocksWeatherFix = $false; Summary = "Native keyboard & mouse input hook. WARNING: Modifies Game Folder and auto-toggles bindings.ini Enabled=0." }
    )
}

function Test-VariableWeatherEnabled($Folders) {
    foreach ($e in @(Get-ModEntries $Folders)) {
        if ($e.Enabled -and $e.Name -imatch 'variableweather') { return $true }
    }
    $false
}

# ---------------------------------------------------------------- PortWatch Live Mod Catalog

function ConvertFrom-PortwatchModsCatalog([string]$SnapshotJson, [string]$LiveJson = "") {
    $snapObj = $null
    $liveObj = $null
    if (-not [string]::IsNullOrWhiteSpace($SnapshotJson)) { try { $snapObj = $SnapshotJson | ConvertFrom-Json } catch { } }
    if (-not [string]::IsNullOrWhiteSpace($LiveJson)) { try { $liveObj = $LiveJson | ConvertFrom-Json } catch { } }
    $snapMods = if ($null -ne $snapObj) { @(Get-CatalogProp $snapObj "mods" @()) } else { @() }
    $liveMods = if ($null -ne $liveObj) { @(Get-CatalogProp $liveObj "mods" @()) } else { @() }
    $hasLive = ($liveMods.Count -gt 0)
    if (-not $hasLive -and $snapMods.Count -eq 0) { throw "Could not parse PortWatch mods catalog." }

    $saved = @{}
    foreach ($m in $snapMods) {
        $id = [string](Get-CatalogProp $m "id" "")
        if ($id -ne "") { $saved[$id.ToLowerInvariant()] = $m }
    }

    $source = if ($hasLive) { $liveMods } else { $snapMods }
    $seen = @{}
    $out = New-Object System.Collections.Generic.List[object]
    foreach ($row in $source) {
        $id = [string](Get-CatalogProp $row "id" "")
        if ($id -notmatch '^[a-zA-Z0-9][a-zA-Z0-9_.-]*$') { continue }
        $status = [string](Get-CatalogProp $row "status" "")
        if (($hasLive -or $status -ne "") -and $status -ne "listed") { continue }
        $orig = if ($saved.ContainsKey($id.ToLowerInvariant())) { $saved[$id.ToLowerInvariant()] } else { $null }
        $gh = if ($null -ne $orig) { Get-CatalogProp $orig "gh" $null } else { $null }
        if ([bool](Get-CatalogProp $row "hidden" $false) -or [bool](Get-CatalogProp $row "archived" $false) -or [bool](Get-CatalogProp $row "disabled" $false)) { continue }
        if ($null -ne $orig -and [bool](Get-CatalogProp $orig "hidden" $false)) { continue }
        if ($null -ne $gh -and ([bool](Get-CatalogProp $gh "archived" $false) -or [bool](Get-CatalogProp $gh "disabled" $false))) { continue }

        $repo = [string](Get-CatalogProp $row "repo" "")
        $name = [string](Get-CatalogProp $row "name" "")
        if ($repo -notmatch '^[a-zA-Z0-9][a-zA-Z0-9._-]*/[a-zA-Z0-9_][a-zA-Z0-9._-]*$' -or $name -eq "") { continue }
        if ($seen.ContainsKey($id.ToLowerInvariant())) { continue }
        $seen[$id.ToLowerInvariant()] = $true

        $forge = [string](Get-CatalogProp $row "forge" "")
        $hostName = switch ($forge.ToLowerInvariant()) {
            ""         { "github.com" }
            "github"   { "github.com" }
            "gitlab"   { "gitlab.com" }
            "codefloe" { "codefloe.com" }
            "codeberg" { "codeberg.org" }
            default    { "" }
        }
        if ($hostName -eq "") { continue }

        $cat = [string](Get-CatalogProp $row "category" "other")
        $works = @(Get-CatalogProp $row "works" @())
        $vodkaPositive = $false
        $vodkaLabel = ""
        foreach ($w in $works) {
            $bName = [string](Get-CatalogProp $w "build" "")
            $total = [int](Get-CatalogProp $w "n" 0)
            $yes = [int](Get-CatalogProp $w "yes" -1)
            if ($total -ge 1 -and $yes -ge 0 -and $yes -le $total) {
                if ($bName -imatch 'vodka') {
                    $pct = ($yes / [double]$total)
                    if ($pct -ge 0.75) { $vodkaPositive = $true }
                    $vodkaLabel = "vodka $yes/$total"
                }
            }
        }
        $summary = [string](Get-CatalogProp $row "summary" "")
        if ($summary -eq "" -and $null -ne $gh) { $summary = [string](Get-CatalogProp $gh "description" "") }
        $ver = ""
        if ($null -ne $gh) {
            $rel = Get-CatalogProp $gh "release" $null
            if ($null -ne $rel) { $ver = [string](Get-CatalogProp $rel "tag" "") }
        }
        $out.Add([pscustomobject]@{
            Id            = $id
            Name          = $name
            Repo          = $repo
            Host          = $hostName
            Category      = $cat
            Summary       = $summary
            Version       = $ver
            Likes         = [int](Get-CatalogProp $row "likes" 0)
            VodkaVerified = $vodkaPositive
            VodkaLabel    = $vodkaLabel
            CanInstall    = ($hostName -eq "github.com" -and $cat -ne "launchers" -and (-not $repo.Equals("letilav0/VISE", [StringComparison]::OrdinalIgnoreCase)))
            RepoUrl       = "https://$hostName/$repo"
            ProjectUrl    = "https://portwatch-vi.xyz/mods/#$id"
        })
    }
    [pscustomobject]@{
        Mods         = @($out | Sort-Object -Property @{ Expression = "VodkaVerified"; Descending = $true }, @{ Expression = "Likes"; Descending = $true }, @{ Expression = "Name"; Descending = $false })
        SnapshotOnly = (-not $hasLive)
    }
}

function Get-FilteredPortwatchMods($Catalog, [string]$Search = "", [string]$Category = "all", [bool]$VodkaOnly = $false) {
    if ($null -eq $Catalog) { return @() }
    $q = ([string]$Search).Trim()
    $c = ([string]$Category).Trim().ToLowerInvariant()
    $res = New-Object System.Collections.Generic.List[object]
    foreach ($m in @($Catalog.Mods)) {
        if ($VodkaOnly -and -not [bool]$m.VodkaVerified) { continue }
        if ($c -ne "" -and $c -ne "all" -and ([string]$m.Category).ToLowerInvariant() -ne $c) { continue }
        if ($q -ne "" -and ($m.Name -notlike "*$q*") -and ($m.Repo -notlike "*$q*") -and ($m.Summary -notlike "*$q*")) { continue }
        $res.Add($m)
    }
    $res.ToArray()
}

function Get-PortwatchGitHubAssets([string]$Repo) {
    if ($Repo -notmatch '^[a-zA-Z0-9][a-zA-Z0-9._-]*/[a-zA-Z0-9_][a-zA-Z0-9._-]*$') { throw "Invalid repository '$Repo'." }
    $uri = "https://api.github.com/repos/$Repo/releases/latest"
    $rel = Invoke-RestMethod -Uri $uri -Headers @{ "User-Agent" = (Get-RebarUpdateUserAgent); "Accept" = "application/vnd.github+json" } -TimeoutSec 15 -ErrorAction Stop
    if ([bool](Get-CatalogProp $rel "draft" $false) -or [bool](Get-CatalogProp $rel "prerelease" $false)) { return @() }
    $tag = [string](Get-CatalogProp $rel "tag_name" "")
    $out = New-Object System.Collections.Generic.List[object]
    foreach ($a in @(Get-CatalogProp $rel "assets" @())) {
        $name = [string](Get-CatalogProp $a "name" "")
        $ext = [IO.Path]::GetExtension($name).ToLowerInvariant()
        if (@(".zip", ".dll", ".asi", ".luau") -notcontains $ext) { continue }
        if ($name -match '(?i)(?:^|[-_.])(sdk|linux|macos|android|ps5|arm64|win32|x86|source|sources|src|symbols|debug|developer)(?:[-_.]|$)') { continue }
        $digest = [string](Get-CatalogProp $a "digest" "")
        $sha = if ($digest -match '(?i)^sha256:([0-9a-f]{64})$') { $Matches[1].ToLowerInvariant() } else { "" }
        $url = [string](Get-CatalogProp $a "browser_download_url" "")
        $size = [long](Get-CatalogProp $a "size" 0)
        if ($url -eq "" -or $size -le 0 -or $size -gt 134217728) { continue }
        $out.Add([pscustomobject]@{ Repo = $Repo; Tag = $tag; Name = $name; Size = $size; Sha256 = $sha; Url = $url })
    }
    $out.ToArray()
}

# ---------------------------------------------------------------- Unified Mod Archive / File Installer

function Install-ModArchiveOrFile([string]$SourcePath, [string]$TargetModsDir, [string]$ModId, [string]$ModName, [string]$Version = "", [string]$SourceLabel = "local", [bool]$AllowViseXinput = $false, [string]$ExpectedSha256 = "") {
    if (-not [IO.File]::Exists($SourcePath)) { throw "Mod package not found: $SourcePath" }
    if ($ExpectedSha256 -ne "") {
        $actual = Get-RebarFileSha256 $SourcePath
        if (-not $actual.Equals($ExpectedSha256, [StringComparison]::OrdinalIgnoreCase)) {
            throw "SHA-256 mismatch for $ModName (expected $ExpectedSha256, got $actual). Nothing was installed."
        }
    }
    [void][IO.Directory]::CreateDirectory($TargetModsDir)
    $installed = New-Object System.Collections.Generic.List[string]
    $ext = [IO.Path]::GetExtension($SourcePath).ToLowerInvariant()

    if ($ext -eq ".zip") {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [System.IO.Compression.ZipFile]::OpenRead($SourcePath)
        $stage = [IO.Path]::Combine([IO.Path]::GetTempPath(), "rebar-modstage-" + [Guid]::NewGuid().ToString("N"))
        [void][IO.Directory]::CreateDirectory($stage)
        try {
            foreach ($entry in $zip.Entries) {
                if ([string]::IsNullOrEmpty($entry.Name)) { continue }
                if (-not (Test-SafeZipEntryName $entry.FullName $AllowViseXinput)) {
                    throw "Blocked unsafe or system-proxy archive entry: $($entry.FullName)"
                }
                $eExt = [IO.Path]::GetExtension($entry.Name).ToLowerInvariant()
                if (@(".dll", ".asi", ".ini", ".json", ".toml", ".cfg", ".txt", ".luau", ".lua") -notcontains $eExt) { continue }
                $tmpOut = [IO.Path]::Combine($stage, $entry.Name)
                [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $tmpOut, $true)
                if (($eExt -eq ".dll" -or $eExt -eq ".asi") -and -not (Test-Pe64Binary $tmpOut)) {
                    throw "Refused non-PE64/AMD64 binary inside archive: $($entry.Name)"
                }
                $dest = [IO.Path]::Combine($TargetModsDir, $entry.Name)
                [IO.File]::Copy($tmpOut, $dest, $true)
                $installed.Add($dest)
            }
        } finally {
            $zip.Dispose()
            try { [IO.Directory]::Delete($stage, $true) } catch { }
        }
    } elseif (@(".dll", ".asi", ".luau", ".ini") -contains $ext) {
        $leaf = [IO.Path]::GetFileName($SourcePath)
        if (-not (Test-SafeZipEntryName $leaf $AllowViseXinput)) {
            throw "Blocked unsafe or system-proxy filename: $leaf"
        }
        if (($ext -eq ".dll" -or $ext -eq ".asi") -and -not (Test-Pe64Binary $SourcePath)) {
            throw "Refused non-PE64/AMD64 binary: $leaf"
        }
        $dest = [IO.Path]::Combine($TargetModsDir, $leaf)
        [IO.File]::Copy($SourcePath, $dest, $true)
        $installed.Add($dest)
    } else {
        throw "Unsupported mod package type '$ext'. Use .zip, .dll, .asi, .luau, or .ini."
    }

    if ($installed.Count -eq 0) { throw "No installable mod files (.dll/.asi/.ini/.luau) were found in $SourcePath." }
    $manifest = Save-ModManifest $ModId $ModName $Version $SourceLabel $installed.ToArray() $TargetModsDir $false
    [pscustomobject]@{ Id = $ModId; Name = $ModName; Files = $installed.ToArray(); Manifest = $manifest }
}

# ---------------------------------------------------------------- Inline .ini Settings Editor

function Get-ModIniFiles([string]$Exe, [string]$ExtraModsDir = "") {
    $dirs = New-Object System.Collections.Generic.List[string]
    foreach ($f in @(Get-ModFolders $Exe "" $ExtraModsDir)) {
        if ($f.Exists -and -not $dirs.Contains($f.Path)) { $dirs.Add($f.Path) }
    }
    if ($Exe -ne "" -and [IO.File]::Exists($Exe)) {
        $exeDir = [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($Exe))
        foreach ($sub in @($exeDir, [IO.Path]::Combine($exeDir, "plugins"), [IO.Path]::Combine($exeDir, "scripts"))) {
            if ([IO.Directory]::Exists($sub) -and -not $dirs.Contains($sub)) { $dirs.Add($sub) }
        }
    }
    $found = New-Object System.Collections.Generic.List[object]
    foreach ($d in $dirs) {
        foreach ($f in @(Get-ChildItem -LiteralPath $d -Filter "*.ini" -File -ErrorAction SilentlyContinue | Sort-Object Name)) {
            $found.Add([pscustomobject]@{ Name = $f.Name; Path = $f.FullName; Folder = $d; Display = "$($f.Name)  ($d)" })
        }
    }
    $found.ToArray()
}

function Save-ModIniFile([string]$Path, [string]$Contents) {
    if ([string]::IsNullOrWhiteSpace($Path)) { throw "No INI file selected." }
    if ([IO.Path]::GetExtension($Path).ToLowerInvariant() -ne ".ini") { throw "Only .ini files can be saved in the inline editor." }
    $tmp = "$Path.tmp-$PID"
    [IO.File]::WriteAllText($tmp, $Contents, (New-Object System.Text.UTF8Encoding $false))
    if ([IO.File]::Exists($Path)) { [IO.File]::Replace($tmp, $Path, [NullString]::Value) } else { [IO.File]::Move($tmp, $Path) }
    $Path
}

# ---------------------------------------------------------------- UI Handlers for PageMods Sub-Tabs

function Show-ModsSubTab($App, [string]$TabName) {
    $e = $App.El
    foreach ($t in "Installed", "Portwatch", "Curated", "Browser") {
        $key = "ModsTab$t"
        if ($e.ContainsKey($key)) {
            $e[$key].Visibility = if ($t -eq $TabName) { "Visible" } else { "Collapsed" }
        }
    }
    $App.ModsSubTab = $TabName
    if ($TabName -eq "Installed") { Update-ModsIniPicker $App; Update-ModsPrereqBanner $App }
    elseif ($TabName -eq "Curated") { Update-CuratedModsList $App; Update-ModsPrereqBanner $App }
    elseif ($TabName -eq "Portwatch") { Update-PortwatchModsList $App }
    elseif ($TabName -eq "Browser") { Initialize-ModsWebViewPane $App }
}

function Invoke-UiModsSubTab($App, $Control, $Info) {
    $tab = if ($null -ne $Control -and [string]$Control.Tag -ne "") { [string]$Control.Tag } else { "Installed" }
    Show-ModsSubTab $App $tab
}

function Update-ModsPrereqBanner($App) {
    $e = $App.El
    if (-not $e.ContainsKey("ModsPrereqStatus")) { return }
    $st = Get-ModPrerequisitesStatus ([string]$App.Settings.Exe)
    $vise = if ($st.ViseInstalled) { "VISE: Installed" } elseif ($st.ProxyConflict) { "VISE: Proxy conflict (unknown xinput1_4.dll)" } else { "VISE: Not installed" }
    $vh = if ($st.ViceHookReady) { "ViceHook: Installed" } else { "ViceHook: Not installed" }
    $e.ModsPrereqStatus.Text = "$vise   |   $vh   (auto-installed when a curated mod needs them)"
}

function Update-ModsIniPicker($App) {
    $e = $App.El
    if (-not $e.ContainsKey("ModsIniPicker")) { return }
    $inis = @(Get-ModIniFiles ([string]$App.Settings.Exe) ([string]$App.Settings.ModsDir))
    $e.ModsIniPicker.DisplayMemberPath = "Display"
    $e.ModsIniPicker.SelectedValuePath = "Path"
    $e.ModsIniPicker.ItemsSource = $inis
    if ($inis.Count -gt 0 -and $null -eq $e.ModsIniPicker.SelectedItem) {
        $e.ModsIniPicker.SelectedIndex = 0
    } elseif ($inis.Count -eq 0 -and $e.ContainsKey("ModsIniEditor")) {
        $e.ModsIniEditor.Text = "# No .ini files found yet in your mods\, plugins\, or scripts\ folders."
    }
}

function Invoke-UiModsIniPicked($App, $Control, $Info) {
    $e = $App.El
    $p = [string]$e.ModsIniPicker.SelectedValue
    if ($p -ne "" -and [IO.File]::Exists($p)) {
        try { $e.ModsIniEditor.Text = [IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8) }
        catch { Set-Status $App "Could not read $p : $($_.Exception.Message)" "bad" }
    }
}

function Invoke-UiModsIniSave($App, $Control, $Info) {
    $e = $App.El
    $p = [string]$e.ModsIniPicker.SelectedValue
    if ($p -eq "") { Set-Status $App "Pick a mod .ini file first." "warn"; return }
    try {
        [void](Save-ModIniFile $p ([string]$e.ModsIniEditor.Text))
        Set-Status $App "Saved $([IO.Path]::GetFileName($p))." "ok"
    } catch {
        Set-Status $App "Could not save INI: $($_.Exception.Message)" "bad"
    }
}

function Invoke-UiModsInstallLocal($App, $Control, $Info) {
    $dlg = New-Object Microsoft.Win32.OpenFileDialog
    $dlg.Title = "Select a mod archive or binary (.zip, .dll, .asi, .luau)"
    $dlg.Filter = "Mod packages (*.zip;*.dll;*.asi;*.luau)|*.zip;*.dll;*.asi;*.luau|All files (*.*)|*.*"
    if ($dlg.ShowDialog($App.Window) -ne $true) { return }
    $target = [IO.Path]::Combine((Get-RebarHomeDir), "mods")
    $name = [IO.Path]::GetFileNameWithoutExtension($dlg.FileName)
    try {
        $res = Install-ModArchiveOrFile $dlg.FileName $target $name $name "local" "local" $false ""
        Update-ModsView $App
        Update-ModsIniPicker $App
        Set-Status $App "Installed $($res.Name) ($($res.Files.Count) file(s)) to $target." "ok"
    } catch {
        Set-Status $App "Mod install blocked: $($_.Exception.Message)" "bad"
        [void](Show-RebarDialog -Owner $App.Window -Title "Mod install blocked" -Kind "warn" -Message $_.Exception.Message)
    }
}

function Update-CuratedModsList($App) {
    $e = $App.El
    if (-not $e.ContainsKey("ModsCuratedRows")) { return }
    $panel = $e.ModsCuratedRows
    $panel.Children.Clear()
    $installedIds = @((Get-InstalledModManifests) | ForEach-Object { ([string]$_.Id).ToLowerInvariant() })
    foreach ($m in @(Get-CuratedModsCatalog)) {
        $isInst = $installedIds -contains $m.Id.ToLowerInvariant()
        $card = New-Object System.Windows.Controls.Border
        $card.Background = Get-UiBrush $App "Surface"
        $card.BorderBrush = Get-UiBrush $App ($(if ($m.ModifiesGameDir) { "Gold" } else { "Line" }))
        $card.BorderThickness = New-Object System.Windows.Thickness(1)
        $card.Padding = New-Object System.Windows.Thickness(12, 8, 12, 8)
        $card.Margin = New-Object System.Windows.Thickness(0, 0, 0, 6)

        $dp = New-Object System.Windows.Controls.DockPanel
        $btns = New-Object System.Windows.Controls.StackPanel
        $btns.Orientation = [System.Windows.Controls.Orientation]::Horizontal
        $btns.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
        [System.Windows.Controls.DockPanel]::SetDock($btns, [System.Windows.Controls.Dock]::Right)

        $bInst = New-Object System.Windows.Controls.Button
        $bInst.Content = if ($isInst) { "Reinstall" } else { "Install" }
        $bInst.Height = 26; $bInst.MinHeight = 26; $bInst.Padding = New-Object System.Windows.Thickness(10, 0, 10, 0); $bInst.FontSize = 11
        $bInst.Tag = $m.Id
        Add-UiHandler $bInst "Click" "Invoke-UiCuratedModInstall"
        [void]$btns.Children.Add($bInst)

        if ($isInst) {
            $bRem = New-Object System.Windows.Controls.Button
            $bRem.Content = "Uninstall"
            $bRem.Height = 26; $bRem.MinHeight = 26; $bRem.Padding = New-Object System.Windows.Thickness(10, 0, 10, 0); $bRem.FontSize = 11
            $bRem.Margin = New-Object System.Windows.Thickness(6, 0, 0, 0)
            $bRem.Tag = $m.Id
            Add-UiHandler $bRem "Click" "Invoke-UiCuratedModRemove"
            [void]$btns.Children.Add($bRem)
        }
        [void]$dp.Children.Add($btns)

        $info = New-Object System.Windows.Controls.StackPanel
        $title = New-Object System.Windows.Controls.TextBlock
        $warn = if ($m.ModifiesGameDir) { "  [MODIFIES GAME FOLDER]" } elseif ($m.Prereq -ne "none") { "  [Auto-$($m.Prereq.ToUpperInvariant())]" } else { "" }
        $title.Text = "$($m.Name)$warn"
        $title.FontWeight = [System.Windows.FontWeights]::SemiBold
        $title.Foreground = Get-UiBrush $App ($(if ($m.ModifiesGameDir) { "Gold" } else { "Text" }))
        [void]$info.Children.Add($title)
        $desc = New-Object System.Windows.Controls.TextBlock
        $desc.Text = $m.Summary
        $desc.FontSize = 11
        $desc.Foreground = Get-UiBrush $App "Dim"
        $desc.TextWrapping = [System.Windows.TextWrapping]::Wrap
        [void]$info.Children.Add($desc)
        [void]$dp.Children.Add($info)

        $card.Child = $dp
        [void]$panel.Children.Add($card)
    }
}

function Invoke-UiCuratedModInstall($App, $Control, $Info) {
    $id = [string]$Control.Tag
    $mod = @(Get-CuratedModsCatalog | Where-Object { $_.Id -eq $id }) | Select-Object -First 1
    if ($null -eq $mod) { return }
    if ([bool]$mod.ModifiesGameDir) {
        $ans = Show-RebarDialog -Owner $App.Window -Title "Modifies Game Folder" -Kind "warn" `
            -Message "$($mod.Name) installs files into your game folder and sets bindings.ini Enabled=0." `
            -Details "Rebar leaves your game folder untouched unless you explicitly opt in. You can revert cleanly with Uninstall at any time." `
            -Buttons @("Install $($mod.Name)", "Cancel")
        if ($ans -ne "Install $($mod.Name)") { return }
    }
    Set-Status $App "Checking latest release for $($mod.Name)..." "info"
    try {
        if ($mod.Host -ne "github.com" -or $mod.Repo.StartsWith("portwatch/")) {
            [void][Diagnostics.Process]::Start("https://$($mod.Host)/$($mod.Repo)")
            Set-Status $App "Opened $($mod.Name) release page (drop the downloaded zip into Installed -> Install Archive)." "info"
            return
        }
        $assets = @(Get-PortwatchGitHubAssets $mod.Repo)
        if ($assets.Count -eq 0) {
            [void][Diagnostics.Process]::Start("https://github.com/$($mod.Repo)/releases")
            Set-Status $App "Opened $($mod.Name) releases page." "info"
            return
        }
        $asset = $assets[0]
        $tmp = [IO.Path]::Combine([IO.Path]::GetTempPath(), "rebar-dl-" + $asset.Name)
        Invoke-WebRequest -Uri $asset.Url -OutFile $tmp -Headers @{ "User-Agent" = (Get-RebarUpdateUserAgent) } -UseBasicParsing -TimeoutSec 120 -ErrorAction Stop
        $target = if ([bool]$mod.ModifiesGameDir -and [string]$App.Folders.GameDir -ne "") { [string]$App.Folders.GameDir } else { [IO.Path]::Combine((Get-RebarHomeDir), "mods") }
        $res = Install-ModArchiveOrFile $tmp $target $mod.Id $mod.Name $asset.Tag "curated" $false $asset.Sha256
        try { [IO.File]::Delete($tmp) } catch { }
        if ($mod.Id -eq "truekeys" -and [string]$App.Folders.DataDir -ne "") {
            [void](Set-VodkaBindingsEnabledForTrueKeys ([string]$App.Folders.DataDir) $false)
        }
        Update-ModsView $App
        Update-CuratedModsList $App
        Set-Status $App "Installed $($mod.Name) $($asset.Tag) ($($res.Files.Count) file(s))." "ok"
    } catch {
        Set-Status $App "Install failed for $($mod.Name): $($_.Exception.Message)" "bad"
    }
}

function Invoke-UiCuratedModRemove($App, $Control, $Info) {
    $id = [string]$Control.Tag
    $n = Remove-InstalledModByManifest $id ([string]$App.Folders.DataDir)
    Update-ModsView $App
    Update-CuratedModsList $App
    Set-Status $App "Removed $n file(s) for $id." "ok"
}

function Update-PortwatchModsList($App) {
    $e = $App.El
    if (-not $e.ContainsKey("ModsPwRows")) { return }
    $panel = $e.ModsPwRows
    $panel.Children.Clear()
    $cat = if ($App.ContainsKey("PortwatchModsCatalog")) { $App["PortwatchModsCatalog"] } else { $null }
    if ($null -eq $cat) {
        $tb = New-Object System.Windows.Controls.TextBlock
        $tb.Text = "Click Refresh Catalog to load live PortWatch VI mods (portwatch-vi.xyz)."
        $tb.Foreground = Get-UiBrush $App "Dim"
        [void]$panel.Children.Add($tb)
        return
    }
    $q = if ($e.ContainsKey("ModsPwSearch")) { [string]$e.ModsPwSearch.Text } else { "" }
    $vodkaOnly = if ($e.ContainsKey("ModsPwVodkaOnly")) { [bool]$e.ModsPwVodkaOnly.IsChecked } else { $false }
    $items = @(Get-FilteredPortwatchMods $cat $q "all" $vodkaOnly)
    if ($e.ContainsKey("ModsPwCount")) { $e.ModsPwCount.Text = "Showing $($items.Count) of $($cat.Mods.Count) listed mods" }
    foreach ($m in ($items | Select-Object -First 60)) {
        $card = New-Object System.Windows.Controls.Border
        $card.Background = Get-UiBrush $App "Surface"
        $card.BorderBrush = Get-UiBrush $App ($(if ($m.VodkaVerified) { "Ok" } else { "Line" }))
        $card.BorderThickness = New-Object System.Windows.Thickness(1)
        $card.Padding = New-Object System.Windows.Thickness(12, 8, 12, 8)
        $card.Margin = New-Object System.Windows.Thickness(0, 0, 0, 6)

        $dp = New-Object System.Windows.Controls.DockPanel
        $btn = New-Object System.Windows.Controls.Button
        $btn.Content = if ($m.CanInstall) { "Install" } else { "Open Page" }
        $btn.Height = 26; $btn.MinHeight = 26; $btn.Padding = New-Object System.Windows.Thickness(10, 0, 10, 0); $btn.FontSize = 11
        $btn.Tag = $m.Id
        Add-UiHandler $btn "Click" "Invoke-UiPortwatchModAction"
        [System.Windows.Controls.DockPanel]::SetDock($btn, [System.Windows.Controls.Dock]::Right)
        [void]$dp.Children.Add($btn)

        $info = New-Object System.Windows.Controls.StackPanel
        $title = New-Object System.Windows.Controls.TextBlock
        $badge = if ($m.VodkaVerified) { "  [Vodka Verified: $($m.VodkaLabel)]" } elseif ($m.VodkaLabel -ne "") { "  [$($m.VodkaLabel)]" } else { "" }
        $title.Text = "$($m.Name)  ($($m.Category))$badge"
        $title.FontWeight = [System.Windows.FontWeights]::SemiBold
        $title.Foreground = Get-UiBrush $App ($(if ($m.VodkaVerified) { "Ok" } else { "Text" }))
        [void]$info.Children.Add($title)
        $sub = New-Object System.Windows.Controls.TextBlock
        $sub.Text = "$($m.Repo)  -  $($m.Summary)"
        $sub.FontSize = 11; $sub.Foreground = Get-UiBrush $App "Dim"; $sub.TextWrapping = [System.Windows.TextWrapping]::Wrap
        [void]$info.Children.Add($sub)
        [void]$dp.Children.Add($info)

        $card.Child = $dp
        [void]$panel.Children.Add($card)
    }
}

function Invoke-UiPortwatchModsRefresh($App, $Control, $Info) {
    Set-Status $App "Fetching PortWatch VI mod catalog..." "info"
    try {
        $ua = @{ "User-Agent" = (Get-RebarUpdateUserAgent) }
        $snap = ""
        $live = ""
        try { $snap = [string](Invoke-WebRequest -Uri "https://portwatch-vi.xyz/data/mods.json" -Headers $ua -UseBasicParsing -TimeoutSec 15 -ErrorAction Stop).Content } catch { }
        try { $live = [string](Invoke-WebRequest -Uri "https://portwatch-vi.xyz/api/lab/mods" -Headers $ua -UseBasicParsing -TimeoutSec 15 -ErrorAction Stop).Content } catch { }
        $App.PortwatchModsCatalog = ConvertFrom-PortwatchModsCatalog $snap $live
        Update-PortwatchModsList $App
        Set-Status $App "Loaded $($App.PortwatchModsCatalog.Mods.Count) mods from PortWatch VI." "ok"
    } catch {
        Set-Status $App "PortWatch catalog failed: $($_.Exception.Message)" "bad"
    }
}

function Invoke-UiPortwatchModFilter($App, $Control, $Info) {
    Update-PortwatchModsList $App
}

function Invoke-UiPortwatchModAction($App, $Control, $Info) {
    if ($null -eq $App.PortwatchModsCatalog) { return }
    $id = [string]$Control.Tag
    $mod = @($App.PortwatchModsCatalog.Mods | Where-Object { $_.Id -eq $id }) | Select-Object -First 1
    if ($null -eq $mod) { return }
    if (-not [bool]$mod.CanInstall) {
        [void][Diagnostics.Process]::Start($mod.ProjectUrl)
        return
    }
    Set-Status $App "Checking SHA-256 verified release for $($mod.Name)..." "info"
    try {
        $assets = @(Get-PortwatchGitHubAssets $mod.Repo | Where-Object { Test-Sha256Hex $_.Sha256 })
        if ($assets.Count -eq 0) {
            [void][Diagnostics.Process]::Start($mod.RepoUrl)
            Set-Status $App "No SHA-256 verified asset found; opened $($mod.RepoUrl)." "warn"
            return
        }
        $asset = $assets[0]
        $ans = Show-RebarDialog -Owner $App.Window -Title "Install $($mod.Name)" -Kind "info" `
            -Message "Download and install $($asset.Name) ($($asset.Tag)) from $($mod.Repo)?" `
            -Details "SHA-256: $($asset.Sha256)`r`nTarget: $([IO.Path]::Combine((Get-RebarHomeDir), 'mods'))" `
            -Buttons @("Install", "Cancel")
        if ($ans -ne "Install") { return }
        $tmp = [IO.Path]::Combine([IO.Path]::GetTempPath(), "rebar-pw-" + $asset.Name)
        Invoke-WebRequest -Uri $asset.Url -OutFile $tmp -Headers @{ "User-Agent" = (Get-RebarUpdateUserAgent) } -UseBasicParsing -TimeoutSec 120 -ErrorAction Stop
        $target = [IO.Path]::Combine((Get-RebarHomeDir), "mods")
        $res = Install-ModArchiveOrFile $tmp $target $mod.Id $mod.Name $asset.Tag "portwatch" $false $asset.Sha256
        try { [IO.File]::Delete($tmp) } catch { }
        Update-ModsView $App
        Set-Status $App "Installed $($mod.Name) ($($res.Files.Count) file(s), SHA-256 verified)." "ok"
    } catch {
        Set-Status $App "PortWatch install failed: $($_.Exception.Message)" "bad"
    }
}
