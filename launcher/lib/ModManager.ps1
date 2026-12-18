# lib/ModManager.ps1: Unified Mods Manager for Rebar:
# - Security guards: PE64/AMD64 DLL header check, zip-slip & proxy DLL blocklist, SHA-256 verification
# - Automatic prerequisite manager: VISE (letilav0/VISE) & ViceHook.dll
# - 11 curated 1-click mods with real AmericasLauncher endpoints (GitHub + Gitea)
# - Unified Catalog merging Curated + PortWatch VI (live) + gta6-mods.fr (live WordPress REST API)
# - Downloads folder auto-watcher for Turnstile-gated community zips (no WebView2)
# - Structured Visual + Raw inline .ini editor across mods\, plugins\, scripts\, and exe folder.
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

function Install-VisePrerequisite([string]$ExePath) {
    if ([string]::IsNullOrWhiteSpace($ExePath) -or -not [IO.File]::Exists($ExePath)) {
        throw "Select a Rebar build first so VISE knows where to install."
    }
    $exeDir = [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($ExePath))
    $st = Get-ModPrerequisitesStatus $ExePath
    if ($st.ViseInstalled) { return [pscustomobject]@{ AlreadyInstalled = $true; Version = "installed"; Files = @() } }
    if ($st.ProxyConflict) { throw "Another xinput1_4.dll already exists beside rebar.exe. Remove it before installing VISE." }

    $ua = @{ "User-Agent" = (Get-RebarUpdateUserAgent); "Accept" = "application/vnd.github+json" }
    $rel = Invoke-RestMethod -Uri "https://api.github.com/repos/letilav0/VISE/releases/latest" -Headers $ua -TimeoutSec 20 -ErrorAction Stop
    $tag = [string](Get-CatalogProp $rel "tag_name" "latest")
    $asset = $null
    foreach ($a in @(Get-CatalogProp $rel "assets" @())) {
        $nm = [string](Get-CatalogProp $a "name" "")
        if ($nm -match '(?i)^VISE-Runner-Bundle-.*-windows-x64\.zip$' -or $nm -match '(?i)^VISE.*windows.*x64.*\.zip$') {
            $asset = $a; break
        }
    }
    if ($null -eq $asset) {
        $asset = @(Get-CatalogProp $rel "assets" @() | Where-Object { ([string](Get-CatalogProp $_ "name" "")) -match '(?i)\.zip$' }) | Select-Object -First 1
    }
    if ($null -eq $asset) { throw "No Windows VISE runner bundle found in the latest release." }
    $url = [string](Get-CatalogProp $asset "browser_download_url" "")
    $digest = [string](Get-CatalogProp $asset "digest" "")
    $sha = if ($digest -match '(?i)^sha256:([0-9a-f]{64})$') { $Matches[1].ToLowerInvariant() } else { "" }

    $tmp = [IO.Path]::Combine([IO.Path]::GetTempPath(), "rebar-vise-" + [Guid]::NewGuid().ToString("N") + ".zip")
    $stage = [IO.Path]::Combine([IO.Path]::GetTempPath(), "rebar-vise-stage-" + [Guid]::NewGuid().ToString("N"))
    try {
        Invoke-WebRequest -Uri $url -OutFile $tmp -Headers @{ "User-Agent" = (Get-RebarUpdateUserAgent) } -UseBasicParsing -TimeoutSec 120 -ErrorAction Stop
        if ($sha -ne "") {
            $actual = Get-RebarFileSha256 $tmp
            if (-not $actual.Equals($sha, [StringComparison]::OrdinalIgnoreCase)) { throw "SHA-256 mismatch for VISE bundle." }
        }
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [System.IO.Compression.ZipFile]::OpenRead($tmp)
        [void][IO.Directory]::CreateDirectory($stage)
        $installed = New-Object System.Collections.Generic.List[string]
        try {
            foreach ($entry in $zip.Entries) {
                if ([string]::IsNullOrEmpty($entry.Name)) { continue }
                if (-not (Test-SafeZipEntryName $entry.FullName $true)) { continue }
                $leaf = $entry.Name.ToLowerInvariant()
                if ($leaf -eq "xinput1_4.dll" -or $leaf -eq "vise_core.dll" -or $leaf -match '^vise.*\.dll$' -or $leaf -eq "vise.ini") {
                    $tmpOut = [IO.Path]::Combine($stage, $entry.Name)
                    [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $tmpOut, $true)
                    if ($leaf.EndsWith(".dll") -and -not (Test-Pe64Binary $tmpOut)) { continue }
                    $dest = [IO.Path]::Combine($exeDir, $entry.Name)
                    [IO.File]::Copy($tmpOut, $dest, $true)
                    $installed.Add($dest)
                }
            }
        } finally { $zip.Dispose() }
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($exeDir, "plugins"))
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($exeDir, "scripts"))
        if ($installed.Count -eq 0) { throw "Could not find VISE binaries inside the downloaded bundle." }
        [void](Save-ModManifest "vise" "VISE Plugin Loader" $tag "prerequisite" $installed.ToArray() $exeDir $false)
        [pscustomobject]@{ AlreadyInstalled = $false; Version = $tag; Files = $installed.ToArray() }
    } finally {
        if ([IO.File]::Exists($tmp)) { try { [IO.File]::Delete($tmp) } catch { } }
        if ([IO.Directory]::Exists($stage)) { try { [IO.Directory]::Delete($stage, $true) } catch { } }
    }
}

function Install-ViceHookPrerequisite([string]$TargetModsDir) {
    if ([string]::IsNullOrWhiteSpace($TargetModsDir)) {
        $TargetModsDir = [IO.Path]::Combine((Get-RebarHomeDir), "mods")
    }
    $existing = [IO.Path]::Combine($TargetModsDir, "ViceHook.dll")
    if ([IO.File]::Exists($existing)) {
        return [pscustomobject]@{ AlreadyInstalled = $true; Version = "installed"; Files = @($existing) }
    }
    # Kerosene larp releases ship the verified ViceHook.dll alongside Kerosene.asi
    $ua = @{ "User-Agent" = (Get-RebarUpdateUserAgent); "Accept" = "application/vnd.github+json" }
    $rels = $null
    try { $rels = @(Invoke-RestMethod -Uri "https://api.github.com/repos/ACDevkit/Kerosene/releases?per_page=10" -Headers $ua -TimeoutSec 20 -ErrorAction Stop) }
    catch { $rels = @(Invoke-RestMethod -Uri "https://git.kerosene.gg/api/v1/repos/ACDevKit/Kerosene/releases?limit=10" -Headers $ua -TimeoutSec 20 -ErrorAction Stop) }

    $zipUrl = ""; $tag = ""
    foreach ($rel in @($rels)) {
        if ([bool](Get-CatalogProp $rel "draft" $false)) { continue }
        $t = [string](Get-CatalogProp $rel "tag_name" "")
        foreach ($a in @(Get-CatalogProp $rel "assets" @())) {
            $nm = [string](Get-CatalogProp $a "name" "")
            if ($nm -match '(?i)^Kerosene-.*-larp\.zip$') {
                $zipUrl = [string](Get-CatalogProp $a "browser_download_url" "")
                $tag = $t
                break
            }
        }
        if ($zipUrl -ne "") { break }
    }
    if ($zipUrl -eq "") { throw "Could not find a ViceHook package in the latest Kerosene release." }

    $tmp = [IO.Path]::Combine([IO.Path]::GetTempPath(), "rebar-vh-" + [Guid]::NewGuid().ToString("N") + ".zip")
    $stage = [IO.Path]::Combine([IO.Path]::GetTempPath(), "rebar-vh-stage-" + [Guid]::NewGuid().ToString("N"))
    try {
        Invoke-WebRequest -Uri $zipUrl -OutFile $tmp -Headers @{ "User-Agent" = (Get-RebarUpdateUserAgent) } -UseBasicParsing -TimeoutSec 120 -ErrorAction Stop
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [System.IO.Compression.ZipFile]::OpenRead($tmp)
        [void][IO.Directory]::CreateDirectory($stage)
        [void][IO.Directory]::CreateDirectory($TargetModsDir)
        $installed = New-Object System.Collections.Generic.List[string]
        try {
            foreach ($entry in $zip.Entries) {
                if ([string]::IsNullOrEmpty($entry.Name)) { continue }
                if ($entry.Name -ieq "ViceHook.dll" -and (Test-SafeZipEntryName $entry.FullName $false)) {
                    $tmpOut = [IO.Path]::Combine($stage, "ViceHook.dll")
                    [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $tmpOut, $true)
                    if (-not (Test-Pe64Binary $tmpOut)) { throw "ViceHook.dll failed PE64 verification." }
                    $dest = [IO.Path]::Combine($TargetModsDir, "ViceHook.dll")
                    [IO.File]::Copy($tmpOut, $dest, $true)
                    $installed.Add($dest)
                    break
                }
            }
        } finally { $zip.Dispose() }
        if ($installed.Count -eq 0) { throw "ViceHook.dll was not found inside the release package." }
        [void](Save-ModManifest "vicehook" "ViceHook ASI Loader" $tag "prerequisite" $installed.ToArray() $TargetModsDir $false)
        [pscustomobject]@{ AlreadyInstalled = $false; Version = $tag; Files = $installed.ToArray() }
    } finally {
        if ([IO.File]::Exists($tmp)) { try { [IO.File]::Delete($tmp) } catch { } }
        if ([IO.Directory]::Exists($stage)) { try { [IO.Directory]::Delete($stage, $true) } catch { } }
    }
}

# ---------------------------------------------------------------- 11 Curated 1-Click Mods

function Get-CuratedModsCatalog {
    @(
        [pscustomobject]@{
            Id = "world-smith"; Name = "World Smith Trainer VI"; Repo = "WorldSmith/WorldSmithTrainerVI"
            Host = "git.gtahub.st"; ApiType = "gitea"; AssetPattern = '(?i)^worldsmith\.dll$'
            Prereq = "none"; Category = "Menus"; TargetKind = "mods"; ModifiesGameDir = $false; LocksWeatherFix = $false
            Summary = "In-game trainer and sandbox toolkit with spawning, teleport, and world controls."
        }
        [pscustomobject]@{
            Id = "pandamart"; Name = "PandaMart"; Repo = "Leering/PandaMart"
            Host = "github.com"; ApiType = "github"; AssetPattern = '(?i)\.(zip|dll)$'
            Prereq = "none"; Category = "Fun"; TargetKind = "mods"; ModifiesGameDir = $false; LocksWeatherFix = $false
            Summary = "Story-mode shop mod with configurable items and pricing."
        }
        [pscustomobject]@{
            Id = "variable-weather"; Name = "VarIable Weather Everywhere"; Repo = "Adstar123/VarIable-Weather-Everywhere"
            Host = "github.com"; ApiType = "github"; AssetPattern = '(?i)(variableweather.*\.(zip|dll)|\.zip$)'
            Prereq = "none"; Category = "Graphics"; TargetKind = "mods"; ModifiesGameDir = $false; LocksWeatherFix = $true
            Summary = "Dynamic weather spells and storms. Automatically disables built-in Weather Fix while enabled."
        }
        [pscustomobject]@{
            Id = "fastermp"; Name = "FasterMP / SixM"; Repo = "traidy2222/sixm"
            Host = "github.com"; ApiType = "github"; AssetPattern = '(?i)^sixm-mod-.*\.zip$'
            Prereq = "none"; Category = "Multiplayer"; TargetKind = "mods"; ModifiesGameDir = $false; LocksWeatherFix = $false
            Summary = "Co-op multiplayer mod. Press F8 in-game to browse and join servers."
        }
        [pscustomobject]@{
            Id = "sumonoir-achievements"; Name = "SumoNoir Achievements"; Repo = "sumo1433/sumonoir-achievements"
            Host = "github.com"; ApiType = "github"; AssetPattern = '(?i)\.(zip|dll)$'
            Prereq = "none"; Category = "Fun"; TargetKind = "mods"; ModifiesGameDir = $false; LocksWeatherFix = $false
            Summary = "In-game achievement tracker and notification overlay."
        }
        [pscustomobject]@{
            Id = "kerosene"; Name = "Kerosene"; Repo = "ACDevkit/Kerosene"
            Host = "github.com"; ApiType = "kerosene"; AssetPattern = '(?i)^Kerosene-.*-larp\.zip$'
            Prereq = "vicehook"; Category = "Menus"; TargetKind = "mods"; ModifiesGameDir = $false; LocksWeatherFix = $false
            Summary = "Feature-rich ASI menu with outfits, bookmarks, and player options. Auto-installs ViceHook."
        }
        [pscustomobject]@{
            Id = "menyoo-dx12"; Name = "Menyoo DX12"; Repo = "joeplenty/menyoo-dx12"
            Host = "github.com"; ApiType = "github"; AssetPattern = '(?i)\.(zip|dll|asi)$'
            Prereq = "none"; Category = "Menus"; TargetKind = "mods"; ModifiesGameDir = $false; LocksWeatherFix = $false
            Summary = "Classic trainer menu rebuilt for DirectX 12."
        }
        [pscustomobject]@{
            Id = "custom-radio"; Name = "Custom Radio"; Repo = "kunaiss/GTA-6-Custom-Radio-Station"
            Host = "github.com"; ApiType = "github"; AssetPattern = '(?i)(GTA6-Custom-Radio\.zip|\.zip$)'
            Prereq = "vise"; Category = "Fun"; TargetKind = "plugins"; ModifiesGameDir = $false; LocksWeatherFix = $false
            Summary = "Add local music, YouTube, Plex, or Spotify stations to the in-game radio wheel. Auto-installs VISE."
        }
        [pscustomobject]@{
            Id = "leonida-exchange"; Name = "Leonida Exchange"; Repo = "Geovannisz/leonida-exchange"
            Host = "github.com"; ApiType = "github"; AssetPattern = '(?i)\.(zip|dll|asi)$'
            Prereq = "vise"; Category = "Fun"; TargetKind = "plugins"; ModifiesGameDir = $false; LocksWeatherFix = $false
            Summary = "In-game stock market and dynamic economy system. Auto-installs VISE."
        }
        [pscustomobject]@{
            Id = "modmee"; Name = "Modmee Character Editor"; Repo = "Modmee/modmee-character-editor"
            Host = "github.com"; ApiType = "github"; AssetPattern = '(?i)\.zip$'
            Prereq = "vise"; Category = "Fun"; TargetKind = "plugins"; ModifiesGameDir = $false; LocksWeatherFix = $false
            Summary = "Full character appearance and wardrobe editor. Auto-installs VISE."
        }
        [pscustomobject]@{
            Id = "truekeys"; Name = "TrueKeys"; Repo = "FiveNine/truekeys"
            Host = "github.com"; ApiType = "github"; AssetPattern = '(?i)\.zip$'
            Prereq = "none"; Category = "Fixes"; TargetKind = "gamedir"; ModifiesGameDir = $true; LocksWeatherFix = $false
            Summary = "Native keyboard and mouse input hook with PC button prompts. Modifies your game folder (opt-in)."
        }
    )
}

function Test-VariableWeatherEnabled($Folders) {
    foreach ($e in @(Get-ModEntries $Folders)) {
        if ($e.Enabled -and $e.Name -imatch 'variableweather') { return $true }
    }
    $false
}

# ---------------------------------------------------------------- Category Normalization & HTML Helpers

function Normalize-ModCategory([string]$Raw) {
    $c = ([string]$Raw).Trim().ToLowerInvariant()
    switch -Regex ($c) {
        '^(menu|menus|mod menu|mod menus|trainer|trainers)$'         { return "Menus" }
        '^(graphic|graphics|visual|visuals|weather|shader|shaders)$' { return "Graphics" }
        '^(fix|fixes|patch|patches|input|performance|qol|utility)$'  { return "Fixes" }
        '^(multiplayer|coop|co-op|online|mp)$'                       { return "Multiplayer" }
        '^(hook|hooks|loader|loaders|script|scripts|sdk|asi)$'       { return "Hooks" }
        '^(fun|gameplay|misc|audio|radio|character|economy|vehicle|vehicles|weapons|map|maps|player|peds)$' { return "Fun" }
        default { return "Other" }
    }
}

function ConvertFrom-HtmlToPlainText([string]$Html) {
    if ([string]::IsNullOrWhiteSpace($Html)) { return "" }
    $t = [regex]::Replace($Html, '<[^>]+>', ' ')
    $t = [System.Net.WebUtility]::HtmlDecode($t)
    $t = [regex]::Replace($t, '\s+', ' ').Trim()
    if ($t.Length -gt 200) { $t = $t.Substring(0, 197).Trim() + "..." }
    $t
}

function Find-GitHubRepoInText([string]$Text) {
    if ([string]::IsNullOrWhiteSpace($Text)) { return "" }
    $m = [regex]::Match($Text, 'https?://github\.com/([A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9_][A-Za-z0-9._-]*)')
    if (-not $m.Success) { return "" }
    $repo = $m.Groups[1].Value.TrimEnd('.', ',', '/', ')')
    if ($repo -match '(?i)/(issues|pull|wiki|actions|discussions|sponsors)$') { return "" }
    $repo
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
                    $vodkaLabel = "Verified $yes/$total"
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

# ---------------------------------------------------------------- gta6-mods.fr Live WordPress REST Catalog

function ConvertFrom-Gta6ModsJson([string]$ModsJson, [string]$CategoriesJson = "") {
    if ([string]::IsNullOrWhiteSpace($ModsJson)) { return @() }
    $catMap = @{}
    if (-not [string]::IsNullOrWhiteSpace($CategoriesJson)) {
        try {
            $parsedCats = $CategoriesJson | ConvertFrom-Json
            foreach ($c in @($parsedCats)) {
                $cid = [int](Get-CatalogProp $c "id" 0)
                $cname = [System.Net.WebUtility]::HtmlDecode([string](Get-CatalogProp $c "name" ""))
                if ($cid -gt 0 -and $cname -ne "") { $catMap[$cid] = $cname }
            }
        } catch { }
    }
    $parsedMods = $ModsJson | ConvertFrom-Json
    $raw = @($parsedMods)
    $out = New-Object System.Collections.Generic.List[object]
    foreach ($row in $raw) {
        $wpId = [int](Get-CatalogProp $row "id" 0)
        $slug = [string](Get-CatalogProp $row "slug" "")
        $titleObj = Get-CatalogProp $row "title" $null
        $title = if ($null -ne $titleObj) { ConvertFrom-HtmlToPlainText ([string](Get-CatalogProp $titleObj "rendered" "")) } else { [string](Get-CatalogProp $row "name" "") }
        if ($title -eq "") { continue }
        $link = [string](Get-CatalogProp $row "link" "")
        $excObj = Get-CatalogProp $row "excerpt" $null
        $cntObj = Get-CatalogProp $row "content" $null
        $excHtml = if ($null -ne $excObj) { [string](Get-CatalogProp $excObj "rendered" "") } else { "" }
        $cntHtml = if ($null -ne $cntObj) { [string](Get-CatalogProp $cntObj "rendered" "") } else { "" }
        $summary = ConvertFrom-HtmlToPlainText $(if ($excHtml -ne "") { $excHtml } else { $cntHtml })
        if ($summary -eq "") { $summary = "Community mod." }
        $ghRepo = Find-GitHubRepoInText ($cntHtml + " " + $excHtml)
        $catIds = @(Get-CatalogProp $row "mod_category" @())
        $rawCat = "other"
        foreach ($cid in $catIds) {
            if ($catMap.ContainsKey([int]$cid)) { $rawCat = $catMap[[int]$cid]; break }
        }
        if ($rawCat -eq "other") {
            foreach ($cls in @(Get-CatalogProp $row "class_list" @())) {
                if ([string]$cls -match '^mod_category-(.+)$') { $rawCat = $Matches[1]; break }
            }
        }
        $normCat = Normalize-ModCategory $rawCat
        $id = if ($slug -ne "") { "g6m-$slug" } else { "g6m-$wpId" }
        $out.Add([pscustomobject]@{
            Id          = $id
            WpId        = $wpId
            Name        = $title
            Repo        = $ghRepo
            Host        = $(if ($ghRepo -ne "") { "github.com" } else { "gta6-mods.fr" })
            Category    = $normCat
            RawCategory = $rawCat
            Summary     = $summary
            ProjectUrl  = $link
            CanInstall  = ($ghRepo -ne "")
            InstallMode = $(if ($ghRepo -ne "") { "github" } else { "browser-watch" })
        })
    }
    $out.ToArray()
}

function Invoke-HttpGetText([string]$Uri, [int]$TimeoutSec = 15) {
    # Prefer Windows built-in curl.exe (uses Schannel TLS + modern ALPN, avoiding Cloudflare 403 on .NET HttpWebRequest).
    $curl = Get-Command "curl.exe" -ErrorAction SilentlyContinue
    if ($null -ne $curl) {
        try {
            $psi = New-Object System.Diagnostics.ProcessStartInfo
            $psi.FileName = $curl.Source
            $psi.Arguments = "-sS -L --fail --max-time $TimeoutSec -A `"Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36`" -H `"Accept: application/json`" `"$Uri`""
            $psi.UseShellExecute = $false
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError = $true
            $psi.CreateNoWindow = $true
            $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
            $proc = [System.Diagnostics.Process]::Start($psi)
            $out = $proc.StandardOutput.ReadToEnd()
            [void]$proc.WaitForExit(($TimeoutSec + 5) * 1000)
            if ($proc.ExitCode -eq 0 -and -not [string]::IsNullOrWhiteSpace($out)) { return $out }
        } catch { }
    }
    $ua = @{ "User-Agent" = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"; "Accept" = "application/json" }
    [string](Invoke-WebRequest -Uri $Uri -Headers $ua -UseBasicParsing -TimeoutSec $TimeoutSec -ErrorAction Stop).Content
}

function Get-Gta6ModsCatalogLive {
    $catsJson = ""
    try { $catsJson = Invoke-HttpGetText "https://gta6-mods.fr/wp-json/wp/v2/mod_category?per_page=50" 12 } catch { }
    $all = New-Object System.Collections.Generic.List[object]
    for ($page = 1; $page -le 3; $page++) {
        try {
            $uri = "https://gta6-mods.fr/wp-json/wp/v2/mods?per_page=100&page=$page&_fields=id,slug,link,title,excerpt,content,mod_category"
            $body = Invoke-HttpGetText $uri 15
            $batch = @(ConvertFrom-Gta6ModsJson $body $catsJson)
            foreach ($b in $batch) { $all.Add($b) }
            if ($batch.Count -lt 100) { break }
        } catch { break }
    }
    $all.ToArray()
}

# ---------------------------------------------------------------- Unified Catalog (Curated + PortWatch + gta6-mods.fr)

function Build-UnifiedModsCatalog($PortwatchCatalog = $null, $Gta6Mods = @()) {
    $byRepo = @{}
    $byName = @{}
    $list = New-Object System.Collections.Generic.List[object]

    # Build quick PortWatch lookup by repo so Curated mods inherit live Verified badges & likes
    $pwByRepo = @{}
    if ($null -ne $PortwatchCatalog) {
        foreach ($pm in @($PortwatchCatalog.Mods)) {
            $rk = ([string]$pm.Repo).ToLowerInvariant()
            if ($rk -ne "" -and -not $pwByRepo.ContainsKey($rk)) { $pwByRepo[$rk] = $pm }
        }
    }

    # 1. Curated 1-Click Mods (always featured)
    foreach ($cm in @(Get-CuratedModsCatalog)) {
        $rk = ([string]$cm.Repo).ToLowerInvariant()
        $nk = (($cm.Name -replace '[^A-Za-z0-9]', '').ToLowerInvariant())
        $pwMatch = if ($rk -ne "" -and $pwByRepo.ContainsKey($rk)) { $pwByRepo[$rk] } else { $null }
        $verified = if ($null -ne $pwMatch) { [bool]$pwMatch.VodkaVerified } else { $true }
        $vLabel = if ($null -ne $pwMatch -and $pwMatch.VodkaLabel -ne "") { $pwMatch.VodkaLabel } else { "Curated" }
        $likes = if ($null -ne $pwMatch) { [int]$pwMatch.Likes } else { 100 }
        $ver = if ($null -ne $pwMatch) { [string]$pwMatch.Version } else { "" }
        $item = [pscustomobject]@{
            Id              = $cm.Id
            Name            = $cm.Name
            Repo            = $cm.Repo
            Host            = $cm.Host
            ApiType         = $cm.ApiType
            AssetPattern    = $cm.AssetPattern
            Source          = "curated"
            SourceLabel     = "Curated"
            Featured        = $true
            Category        = (Normalize-ModCategory $cm.Category)
            Summary         = $cm.Summary
            Version         = $ver
            Likes           = $likes
            Verified        = $verified
            VerifiedLabel   = $vLabel
            Prereq          = $cm.Prereq
            TargetKind      = $cm.TargetKind
            ModifiesGameDir = [bool]$cm.ModifiesGameDir
            LocksWeatherFix = [bool]$cm.LocksWeatherFix
            InstallKind     = "direct"
            ProjectUrl      = "https://$($cm.Host)/$($cm.Repo)"
            WpId            = 0
        }
        $list.Add($item)
        if ($rk -ne "") { $byRepo[$rk] = $true }
        if ($nk -ne "") { $byName[$nk] = $true }
    }

    # 2. PortWatch VI Live Mods (deduplicated against Curated)
    if ($null -ne $PortwatchCatalog) {
        foreach ($pm in @($PortwatchCatalog.Mods)) {
            if ([string]$pm.Category -ieq "launchers") { continue }
            $rk = ([string]$pm.Repo).ToLowerInvariant()
            $nk = (($pm.Name -replace '[^A-Za-z0-9]', '').ToLowerInvariant())
            if (($rk -ne "" -and $byRepo.ContainsKey($rk)) -or ($nk -ne "" -and $byName.ContainsKey($nk))) { continue }
            $item = [pscustomobject]@{
                Id              = $pm.Id
                Name            = $pm.Name
                Repo            = $pm.Repo
                Host            = $pm.Host
                ApiType         = $(if ($pm.Host -eq "github.com") { "github" } else { "external" })
                AssetPattern    = '(?i)\.(zip|dll|asi|luau)$'
                Source          = "portwatch"
                SourceLabel     = "PortWatch"
                Featured        = $false
                Category        = (Normalize-ModCategory $pm.Category)
                Summary         = if ([string]$pm.Summary -ne "") { [string]$pm.Summary } else { "Community mod on PortWatch." }
                Version         = [string]$pm.Version
                Likes           = [int]$pm.Likes
                Verified        = [bool]$pm.VodkaVerified
                VerifiedLabel   = [string]$pm.VodkaLabel
                Prereq          = "none"
                TargetKind      = "mods"
                ModifiesGameDir = $false
                LocksWeatherFix = $false
                InstallKind     = $(if ([bool]$pm.CanInstall) { "direct" } else { "browser-watch" })
                ProjectUrl      = [string]$pm.ProjectUrl
                WpId            = 0
            }
            $list.Add($item)
            if ($rk -ne "") { $byRepo[$rk] = $true }
            if ($nk -ne "") { $byName[$nk] = $true }
        }
    }

    # 3. gta6-mods.fr Community Mods (deduplicated against Curated & PortWatch)
    foreach ($gm in @($Gta6Mods)) {
        if ($null -eq $gm) { continue }
        $rk = ([string]$gm.Repo).ToLowerInvariant()
        $nk = (($gm.Name -replace '[^A-Za-z0-9]', '').ToLowerInvariant())
        if (($rk -ne "" -and $byRepo.ContainsKey($rk)) -or ($nk -ne "" -and $byName.ContainsKey($nk))) { continue }
        $hasGh = ($rk -ne "")
        $item = [pscustomobject]@{
            Id              = [string]$gm.Id
            Name            = [string]$gm.Name
            Repo            = [string]$gm.Repo
            Host            = [string]$gm.Host
            ApiType         = $(if ($hasGh) { "github" } else { "gta6mods" })
            AssetPattern    = '(?i)\.(zip|dll|asi|luau)$'
            Source          = "community"
            SourceLabel     = "Community"
            Featured        = $false
            Category        = (Normalize-ModCategory ([string]$gm.Category))
            Summary         = [string]$gm.Summary
            Version         = ""
            Likes           = 0
            Verified        = $false
            VerifiedLabel   = ""
            Prereq          = "none"
            TargetKind      = "mods"
            ModifiesGameDir = $false
            LocksWeatherFix = $false
            InstallKind     = $(if ($hasGh) { "direct" } else { "browser-watch" })
            ProjectUrl      = [string]$gm.ProjectUrl
            WpId            = [int]$gm.WpId
        }
        $list.Add($item)
        if ($rk -ne "") { $byRepo[$rk] = $true }
        if ($nk -ne "") { $byName[$nk] = $true }
    }

    $sorted = @($list | Sort-Object -Property `
        @{ Expression = "Featured"; Descending = $true }, `
        @{ Expression = "Verified"; Descending = $true }, `
        @{ Expression = "Likes"; Descending = $true }, `
        @{ Expression = "Name"; Descending = $false })

    [pscustomobject]@{
        Mods          = $sorted
        CuratedCount  = @($sorted | Where-Object { $_.Source -eq "curated" }).Count
        PortwatchCount = @($sorted | Where-Object { $_.Source -eq "portwatch" }).Count
        CommunityCount = @($sorted | Where-Object { $_.Source -eq "community" }).Count
        LoadedAt      = (Get-Date)
    }
}

function Get-FilteredUnifiedMods($Catalog, [string]$Search = "", [string]$SourceFilter = "all", [string]$CategoryFilter = "all", [bool]$VerifiedOnly = $false) {
    if ($null -eq $Catalog) { return @() }
    $q = ([string]$Search).Trim()
    $sf = ([string]$SourceFilter).Trim().ToLowerInvariant()
    $cf = ([string]$CategoryFilter).Trim().ToLowerInvariant()
    $res = New-Object System.Collections.Generic.List[object]
    foreach ($m in @($Catalog.Mods)) {
        if ($VerifiedOnly -and -not [bool]$m.Verified) { continue }
        if ($sf -ne "" -and $sf -ne "all" -and ([string]$m.Source).ToLowerInvariant() -ne $sf) { continue }
        if ($cf -ne "" -and $cf -ne "all" -and ([string]$m.Category).ToLowerInvariant() -ne $cf) { continue }
        if ($q -ne "" -and ($m.Name -notlike "*$q*") -and ($m.Summary -notlike "*$q*") -and ($m.Category -notlike "*$q*") -and ($m.Repo -notlike "*$q*")) { continue }
        $res.Add($m)
    }
    $res.ToArray()
}

function Get-UnifiedModsCatalogLive {
    $ua = @{ "User-Agent" = (Get-RebarUpdateUserAgent) }
    $pwCat = $null
    try {
        $snap = ""; $live = ""
        try { $snap = [string](Invoke-WebRequest -Uri "https://portwatch-vi.xyz/data/mods.json" -Headers $ua -UseBasicParsing -TimeoutSec 15 -ErrorAction Stop).Content } catch { }
        try { $live = [string](Invoke-WebRequest -Uri "https://portwatch-vi.xyz/api/lab/mods" -Headers $ua -UseBasicParsing -TimeoutSec 15 -ErrorAction Stop).Content } catch { }
        if ($snap -ne "" -or $live -ne "") { $pwCat = ConvertFrom-PortwatchModsCatalog $snap $live }
    } catch { }
    $g6m = @()
    try { $g6m = @(Get-Gta6ModsCatalogLive) } catch { }
    Build-UnifiedModsCatalog $pwCat $g6m
}

# ---------------------------------------------------------------- Release Asset Resolution (GitHub + Gitea + Kerosene)

function Get-PortwatchGitHubAssets([string]$Repo, [bool]$IncludePrerelease = $false) {
    if ($Repo -notmatch '^[a-zA-Z0-9][a-zA-Z0-9._-]*/[a-zA-Z0-9_][a-zA-Z0-9._-]*$') { throw "Invalid repository '$Repo'." }
    $headers = @{ "User-Agent" = (Get-RebarUpdateUserAgent); "Accept" = "application/vnd.github+json" }
    $rel = $null
    if (-not $IncludePrerelease) {
        try {
            $rel = Invoke-RestMethod -Uri "https://api.github.com/repos/$Repo/releases/latest" -Headers $headers -TimeoutSec 15 -ErrorAction Stop
        } catch { $rel = $null }
    }
    if ($null -eq $rel) {
        $rels = @(Invoke-RestMethod -Uri "https://api.github.com/repos/$Repo/releases?per_page=10" -Headers $headers -TimeoutSec 15 -ErrorAction Stop)
        foreach ($cand in $rels) {
            if ([bool](Get-CatalogProp $cand "draft" $false)) { continue }
            if (-not $IncludePrerelease -and [bool](Get-CatalogProp $cand "prerelease" $false)) { continue }
            if (@(Get-CatalogProp $cand "assets" @()).Count -gt 0) { $rel = $cand; break }
        }
        if ($null -eq $rel -and $rels.Count -gt 0) {
            # Fallback to newest non-draft prerelease with assets when repo only ships prereleases
            foreach ($cand in $rels) {
                if ([bool](Get-CatalogProp $cand "draft" $false)) { continue }
                if (@(Get-CatalogProp $cand "assets" @()).Count -gt 0) { $rel = $cand; break }
            }
        }
    }
    if ($null -eq $rel) { return @() }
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

function Get-GiteaReleaseAssets([string]$HostName, [string]$Repo) {
    $headers = @{ "User-Agent" = (Get-RebarUpdateUserAgent) }
    $rel = Invoke-RestMethod -Uri "https://$HostName/api/v1/repos/$Repo/releases/latest" -Headers $headers -TimeoutSec 15 -ErrorAction Stop
    $tag = [string](Get-CatalogProp $rel "tag_name" "")
    $out = New-Object System.Collections.Generic.List[object]
    foreach ($a in @(Get-CatalogProp $rel "assets" @())) {
        $name = [string](Get-CatalogProp $a "name" "")
        $ext = [IO.Path]::GetExtension($name).ToLowerInvariant()
        if (@(".zip", ".dll", ".asi", ".luau") -notcontains $ext) { continue }
        $url = [string](Get-CatalogProp $a "browser_download_url" "")
        if ($url -eq "") { continue }
        $out.Add([pscustomobject]@{ Repo = $Repo; Tag = $tag; Name = $name; Size = [long](Get-CatalogProp $a "size" 0); Sha256 = ""; Url = $url })
    }
    $out.ToArray()
}

function Get-ModReleaseAsset($Mod) {
    $apiType = [string](Get-CatalogProp $Mod "ApiType" "github")
    $pat = [string](Get-CatalogProp $Mod "AssetPattern" '(?i)\.(zip|dll|asi|luau)$')
    $assets = @()
    if ($apiType -eq "gitea") {
        $assets = @(Get-GiteaReleaseAssets ([string]$Mod.Host) ([string]$Mod.Repo))
    } elseif ($apiType -eq "kerosene") {
        try { $assets = @(Get-PortwatchGitHubAssets ([string]$Mod.Repo) $true) }
        catch { $assets = @(Get-GiteaReleaseAssets "git.kerosene.gg" "ACDevKit/Kerosene") }
    } elseif ($apiType -eq "github") {
        $assets = @(Get-PortwatchGitHubAssets ([string]$Mod.Repo) $false)
    }
    if ($assets.Count -eq 0) { return $null }
    if ($pat -ne "") {
        $matched = @($assets | Where-Object { $_.Name -match $pat })
        if ($matched.Count -gt 0) { return $matched[0] }
    }
    # Prefer .zip, then .dll/.asi
    $zips = @($assets | Where-Object { $_.Name -match '(?i)\.zip$' })
    if ($zips.Count -gt 0) { return $zips[0] }
    $assets[0]
}

# ---------------------------------------------------------------- Unified Mod Archive / File Installer

function Install-ModArchiveOrFile([string]$SourcePath, [string]$TargetModsDir, [string]$ModId, [string]$ModName, [string]$Version = "", [string]$SourceLabel = "local", [bool]$AllowViseXinput = $false, [string]$ExpectedSha256 = "", [bool]$PreserveSubdirs = $false) {
    if (-not [IO.File]::Exists($SourcePath)) { throw "Mod package not found: $SourcePath" }
    if ($ExpectedSha256 -ne "") {
        $actual = Get-RebarFileSha256 $SourcePath
        if (-not $actual.Equals($ExpectedSha256, [StringComparison]::OrdinalIgnoreCase)) {
            throw "File verification failed for $ModName. Nothing was installed."
        }
    }
    [void][IO.Directory]::CreateDirectory($TargetModsDir)
    $installed = New-Object System.Collections.Generic.List[string]
    $ext = [IO.Path]::GetExtension($SourcePath).ToLowerInvariant()
    $allowedExts = @(".dll", ".asi", ".ini", ".json", ".toml", ".cfg", ".txt", ".luau", ".lua", ".gfx", ".mp3", ".wav", ".ogg", ".png")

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
                if ($allowedExts -notcontains $eExt) { continue }
                $tmpOut = [IO.Path]::Combine($stage, ([Guid]::NewGuid().ToString("N") + "-" + $entry.Name))
                [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $tmpOut, $true)
                if (($eExt -eq ".dll" -or $eExt -eq ".asi") -and -not (Test-Pe64Binary $tmpOut)) {
                    throw "Refused invalid binary inside archive: $($entry.Name)"
                }
                $dest = if ($PreserveSubdirs) {
                    $rel = $entry.FullName.Replace('/', '\').TrimStart('\')
                    # Strip leading plugins\ or mods\ if already targeting plugins\ or mods\
                    $leafTarget = [IO.Path]::GetFileName($TargetModsDir)
                    if ($rel -match ("(?i)^" + [regex]::Escape($leafTarget) + "\\(.+)$")) { $rel = $Matches[1] }
                    $d = [IO.Path]::Combine($TargetModsDir, $rel)
                    $dp = [IO.Path]::GetDirectoryName($d)
                    if ($dp -and -not [IO.Directory]::Exists($dp)) { [void][IO.Directory]::CreateDirectory($dp) }
                    $d
                } else {
                    [IO.Path]::Combine($TargetModsDir, $entry.Name)
                }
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
            throw "Refused invalid binary: $leaf"
        }
        $dest = [IO.Path]::Combine($TargetModsDir, $leaf)
        [IO.File]::Copy($SourcePath, $dest, $true)
        $installed.Add($dest)
    } else {
        throw "Unsupported mod package type '$ext'. Use .zip, .dll, .asi, .luau, or .ini."
    }

    if ($installed.Count -eq 0) { throw "No installable mod files were found in the package." }
    $manifest = Save-ModManifest $ModId $ModName $Version $SourceLabel $installed.ToArray() $TargetModsDir $false
    [pscustomobject]@{ Id = $ModId; Name = $ModName; Files = $installed.ToArray(); Manifest = $manifest }
}

# ---------------------------------------------------------------- Structured Visual + Raw INI Editor

function Get-ModIniFiles([string]$Exe, [string]$ExtraModsDir = "") {
    $dirs = New-Object System.Collections.Generic.List[object]
    $seen = @{}
    $addDir = {
        param([string]$DirPath, [string]$ShortLabel)
        if ([string]::IsNullOrWhiteSpace($DirPath) -or -not [IO.Directory]::Exists($DirPath)) { return }
        $norm = [IO.Path]::GetFullPath($DirPath).TrimEnd('\').ToLowerInvariant()
        if ($seen.ContainsKey($norm)) { return }
        $seen[$norm] = $true
        $dirs.Add([pscustomobject]@{ Path = $DirPath; Label = $ShortLabel })
    }
    foreach ($f in @(Get-ModFolders $Exe "" $ExtraModsDir)) {
        if ($f.Exists) { & $addDir $f.Path "mods" }
    }
    if ($Exe -ne "" -and [IO.File]::Exists($Exe)) {
        $exeDir = [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($Exe))
        & $addDir ([IO.Path]::Combine($exeDir, "plugins")) "plugins"
        & $addDir ([IO.Path]::Combine($exeDir, "scripts")) "scripts"
        & $addDir $exeDir "build"
    }
    $found = New-Object System.Collections.Generic.List[object]
    $seenFile = @{}
    foreach ($d in $dirs) {
        foreach ($f in @(Get-ChildItem -LiteralPath $d.Path -Filter "*.ini" -File -ErrorAction SilentlyContinue | Sort-Object Name)) {
            $fk = $f.FullName.ToLowerInvariant()
            if ($seenFile.ContainsKey($fk)) { continue }
            $seenFile[$fk] = $true
            $found.Add([pscustomobject]@{
                Name    = $f.Name
                Path    = $f.FullName
                Folder  = $d.Path
                Display = "$($f.Name)  ($($d.Label))"
            })
        }
    }
    $found.ToArray()
}

function Save-ModIniFile([string]$Path, [string]$Contents) {
    if ([string]::IsNullOrWhiteSpace($Path)) { throw "No config file selected." }
    if ([IO.Path]::GetExtension($Path).ToLowerInvariant() -ne ".ini") { throw "Only .ini files can be saved in the config editor." }
    $tmp = "$Path.tmp-$PID"
    [IO.File]::WriteAllText($tmp, $Contents, (New-Object System.Text.UTF8Encoding $false))
    if ([IO.File]::Exists($Path)) { [IO.File]::Replace($tmp, $Path, [NullString]::Value) } else { [IO.File]::Move($tmp, $Path) }
    $Path
}

function Format-IniKeyLabel([string]$Key) {
    if ([string]::IsNullOrWhiteSpace($Key)) { return "" }
    $s = $Key -replace '[_-]+', ' '
    $s = [regex]::Replace($s, '([a-z0-9])([A-Z])', '$1 $2')
    $s = [regex]::Replace($s, '\s+', ' ').Trim()
    if ($s.Length -gt 0) { $s = $s.Substring(0, 1).ToUpperInvariant() + $s.Substring(1) }
    $s
}

function Test-IniBooleanSetting([string]$Key, [string]$Value) {
    $v = ([string]$Value).Trim().ToLowerInvariant()
    if ($v -eq "true" -or $v -eq "false") { return [pscustomobject]@{ IsBool = $true; Style = "truefalse"; Checked = ($v -eq "true") } }
    if ($v -eq "yes" -or $v -eq "no") { return [pscustomobject]@{ IsBool = $true; Style = "yesno"; Checked = ($v -eq "yes") } }
    if ($v -eq "on" -or $v -eq "off") { return [pscustomobject]@{ IsBool = $true; Style = "onoff"; Checked = ($v -eq "on") } }
    if (($v -eq "0" -or $v -eq "1") -and ($Key -match '(?i)(enable|disable|toggle|allow|show|hide|use|auto|invert|active|flag|mode_on|is_|has_|lock|mute|loop|pause)')) {
        return [pscustomobject]@{ IsBool = $true; Style = "01"; Checked = ($v -eq "1") }
    }
    [pscustomobject]@{ IsBool = $false; Style = "text"; Checked = $false }
}

function Format-IniBooleanValue([bool]$Checked, [string]$Style) {
    switch ($Style) {
        "truefalse" { if ($Checked) { "true" } else { "false" } }
        "yesno"     { if ($Checked) { "yes" } else { "no" } }
        "onoff"     { if ($Checked) { "on" } else { "off" } }
        "01"        { if ($Checked) { "1" } else { "0" } }
        default     { if ($Checked) { "1" } else { "0" } }
    }
}

function ConvertFrom-IniStructure([string]$Text) {
    $lines = New-Object System.Collections.Generic.List[object]
    $section = "General"
    $pendingComment = ""
    $rawLines = if ([string]::IsNullOrEmpty($Text)) { @() } else { @($Text -split "`r?`n") }
    $idx = 0
    foreach ($line in $rawLines) {
        $t = $line.Trim()
        if ($t -eq "") {
            $lines.Add([pscustomobject]@{ Index = $idx; Kind = "blank"; Raw = $line; Section = $section; Key = ""; Value = ""; Comment = ""; BoolInfo = $null })
            $pendingComment = ""
        } elseif ($t.StartsWith("#") -or $t.StartsWith(";")) {
            $lines.Add([pscustomobject]@{ Index = $idx; Kind = "comment"; Raw = $line; Section = $section; Key = ""; Value = ""; Comment = ""; BoolInfo = $null })
            $cText = $t.TrimStart('#', ';').Trim()
            if ($cText -ne "") { $pendingComment = $cText }
        } elseif ($t -match '^\[([^\]]+)\]$') {
            $section = $Matches[1].Trim()
            $lines.Add([pscustomobject]@{ Index = $idx; Kind = "section"; Raw = $line; Section = $section; Key = ""; Value = ""; Comment = ""; BoolInfo = $null })
            $pendingComment = ""
        } elseif ($t.IndexOf("=") -gt 0) {
            $eq = $line.IndexOf("=")
            $k = $line.Substring(0, $eq).Trim()
            $v = $line.Substring($eq + 1).Trim()
            $inlineComment = ""
            if ($v -match '^(.*?)(\s+[#;]\s*(.+))$') {
                $v = $Matches[1].Trim()
                $inlineComment = $Matches[3].Trim()
            }
            $hint = if ($inlineComment -ne "") { $inlineComment } else { $pendingComment }
            $bInfo = Test-IniBooleanSetting $k $v
            $lines.Add([pscustomobject]@{
                Index    = $idx
                Kind     = "pair"
                Raw      = $line
                Section  = $section
                Key      = $k
                Value    = $v
                Comment  = $hint
                InlineComment = $inlineComment
                BoolInfo = $bInfo
            })
            $pendingComment = ""
        } else {
            $lines.Add([pscustomobject]@{ Index = $idx; Kind = "other"; Raw = $line; Section = $section; Key = ""; Value = ""; Comment = ""; BoolInfo = $null })
            $pendingComment = ""
        }
        $idx++
    }
    [pscustomobject]@{ Lines = $lines.ToArray() }
}

function ConvertTo-IniText($Structure) {
    $sb = New-Object System.Text.StringBuilder
    $all = @($Structure.Lines)
    for ($i = 0; $i -lt $all.Count; $i++) {
        $l = $all[$i]
        $outLine = if ($l.Kind -eq "pair") {
            $ic = if ($null -ne $l.PSObject.Properties["InlineComment"] -and [string]$l.InlineComment -ne "") { " ; $($l.InlineComment)" } else { "" }
            "$($l.Key) = $($l.Value)$ic"
        } else {
            [string]$l.Raw
        }
        if ($i -gt 0) { [void]$sb.Append("`r`n") }
        [void]$sb.Append($outLine)
    }
    $sb.ToString()
}

# ---------------------------------------------------------------- Downloads Folder Auto-Watcher

function Get-UserDownloadsDir {
    $p = [IO.Path]::Combine([Environment]::GetFolderPath("UserProfile"), "Downloads")
    if ([IO.Directory]::Exists($p)) { return $p }
    [Environment]::GetFolderPath("MyDocuments")
}

function Start-ModDownloadsWatch($App, $Mod) {
    $dlDir = Get-UserDownloadsDir
    $snap = @{}
    if ([IO.Directory]::Exists($dlDir)) {
        foreach ($f in @(Get-ChildItem -LiteralPath $dlDir -File -ErrorAction SilentlyContinue)) {
            $snap[$f.FullName.ToLowerInvariant()] = $f.LastWriteTimeUtc.Ticks
        }
    }
    $App.DownloadsWatch = [pscustomobject]@{
        Mod       = $Mod
        Dir       = $dlDir
        Snapshot  = $snap
        StartedAt = (Get-Date)
        ExpiresAt = (Get-Date).AddMinutes(5)
    }
    Update-DownloadsWatchBanner $App
}

function Stop-ModDownloadsWatch($App) {
    $App.DownloadsWatch = $null
    Update-DownloadsWatchBanner $App
}

function Update-DownloadsWatchBanner($App) {
    $e = $App.El
    if (-not $e.ContainsKey("ModsWatchBanner")) { return }
    $w = $App.DownloadsWatch
    if ($null -eq $w) {
        $e.ModsWatchBanner.Visibility = "Collapsed"
        return
    }
    if ($e.ContainsKey("ModsWatchText")) {
        $e.ModsWatchText.Text = "Waiting for '$($w.Mod.Name)' in Downloads... Save the file from your browser and Rebar will install it automatically."
    }
    $e.ModsWatchBanner.Visibility = "Visible"
}

function Update-ModDownloadsWatch($App) {
    $w = $App.DownloadsWatch
    if ($null -eq $w) { return }
    if ((Get-Date) -gt $w.ExpiresAt) {
        Stop-ModDownloadsWatch $App
        Set-Status $App "Download watcher timed out. You can still use Install Archive to install manually." "info"
        return
    }
    if (-not [IO.Directory]::Exists($w.Dir)) { return }
    $candidate = $null
    foreach ($f in @(Get-ChildItem -LiteralPath $w.Dir -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTimeUtc -Descending)) {
        $ext = $f.Extension.ToLowerInvariant()
        if (@(".zip", ".dll", ".asi", ".luau") -notcontains $ext) { continue }
        if ($f.Length -le 0) { continue }
        $key = $f.FullName.ToLowerInvariant()
        if ($w.Snapshot.ContainsKey($key) -and $w.Snapshot[$key] -eq $f.LastWriteTimeUtc.Ticks) { continue }
        # Ensure browser finished writing (not locked)
        $ready = $false
        try {
            $fs = [IO.File]::Open($f.FullName, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
            $fs.Dispose()
            $ready = $true
        } catch { $ready = $false }
        if ($ready) { $candidate = $f; break }
    }
    if ($null -eq $candidate) { return }

    $mod = $w.Mod
    Stop-ModDownloadsWatch $App
    $ans = Show-RebarDialog -Owner $App.Window -Title "Install Downloaded Mod" -Kind "info" `
        -Message "Detected '$($candidate.Name)' in your Downloads folder. Install it as '$($mod.Name)'?" `
        -Details "Rebar will verify the package for safety before installing." `
        -Buttons @("Install", "Cancel")
    if ($ans -ne "Install") { return }
    try {
        $target = [IO.Path]::Combine((Get-RebarHomeDir), "mods")
        $res = Install-ModArchiveOrFile $candidate.FullName $target $mod.Id $mod.Name "community" "community" $false "" $false
        Update-ModsView $App
        Update-ModsIniPicker $App
        Update-ModsCatalogList $App
        Set-Status $App "Installed $($mod.Name) ($($res.Files.Count) file(s))." "ok"
    } catch {
        Set-Status $App "Install blocked: $($_.Exception.Message)" "bad"
        [void](Show-RebarDialog -Owner $App.Window -Title "Mod Install Blocked" -Kind "warn" -Message $_.Exception.Message)
    }
}

function Invoke-UiModsWatchCancel($App, $Control, $Info) {
    Stop-ModDownloadsWatch $App
    Set-Status $App "Canceled download watch." "info"
}

# ---------------------------------------------------------------- UI Handlers: 2 Clean Sub-Pages (Installed + Catalog)

function Set-ModsTabButtonStyles($App, [string]$ActiveTab) {
    $e = $App.El
    foreach ($pair in @(
        @{ Key = "ModsTabBtnInstalled"; Tab = "Installed" },
        @{ Key = "ModsTabBtnCatalog";   Tab = "Catalog" }
    )) {
        if (-not $e.ContainsKey($pair.Key)) { continue }
        $btn = $e[$pair.Key]
        if ($pair.Tab -eq $ActiveTab) {
            $btn.Style = $App.Root.FindResource("Primary")
        } else {
            $btn.ClearValue([System.Windows.FrameworkElement]::StyleProperty)
        }
    }
}

function Show-ModsSubTab($App, [string]$TabName) {
    if ($TabName -ne "Installed" -and $TabName -ne "Catalog") { $TabName = "Installed" }
    $e = $App.El
    foreach ($t in "Installed", "Catalog") {
        $key = "ModsTab$t"
        if ($e.ContainsKey($key)) {
            $e[$key].Visibility = if ($t -eq $TabName) { "Visible" } else { "Collapsed" }
        }
    }
    $App.ModsSubTab = $TabName
    Set-ModsTabButtonStyles $App $TabName
    Update-ModsPrereqBanner $App
    Update-DownloadsWatchBanner $App
    if ($TabName -eq "Installed") {
        Update-ModsView $App
        Update-ModsIniPicker $App
    } elseif ($TabName -eq "Catalog") {
        Update-ModsCatalogList $App
        if (-not [bool]$App.ModsCatalogLoaded -and -not [bool]$App.ModsCatalogLoading -and -not [bool]$App.Headless) {
            Start-UiModsCatalogLoad $App
        }
    }
}

function Invoke-UiModsSubTab($App, $Control, $Info) {
    $tab = if ($null -ne $Control -and [string]$Control.Tag -ne "") { [string]$Control.Tag } else { "Installed" }
    Show-ModsSubTab $App $tab
}

function Update-ModsPrereqBanner($App) {
    $e = $App.El
    $st = Get-ModPrerequisitesStatus ([string]$App.Settings.Exe)
    if ($e.ContainsKey("ModsViseStatus")) {
        $e.ModsViseStatus.Text = if ($st.ViseInstalled) { "VISE: Ready" } elseif ($st.ProxyConflict) { "VISE: Conflict" } else { "VISE: Not installed" }
        $e.ModsViseStatus.Foreground = Get-UiBrush $App $(if ($st.ViseInstalled) { "Ok" } elseif ($st.ProxyConflict) { "Bad" } else { "Muted" })
    }
    if ($e.ContainsKey("ModsViseInstallBtn")) {
        $e.ModsViseInstallBtn.Visibility = if ($st.ViseInstalled) { "Collapsed" } else { "Visible" }
    }
    if ($e.ContainsKey("ModsViceHookStatus")) {
        $e.ModsViceHookStatus.Text = if ($st.ViceHookReady) { "ViceHook: Ready" } else { "ViceHook: Not installed" }
        $e.ModsViceHookStatus.Foreground = Get-UiBrush $App $(if ($st.ViceHookReady) { "Ok" } else { "Muted" })
    }
    if ($e.ContainsKey("ModsViceHookInstallBtn")) {
        $e.ModsViceHookInstallBtn.Visibility = if ($st.ViceHookReady) { "Collapsed" } else { "Visible" }
    }
    if ($e.ContainsKey("ModsPrereqStatus")) {
        $vise = if ($st.ViseInstalled) { "VISE: Ready" } elseif ($st.ProxyConflict) { "VISE: Conflict" } else { "VISE: Not installed" }
        $vh = if ($st.ViceHookReady) { "ViceHook: Ready" } else { "ViceHook: Not installed" }
        $e.ModsPrereqStatus.Text = "$vise   |   $vh"
    }
}

function Invoke-UiModsInstallVise($App, $Control, $Info) {
    $exe = [string]$App.Settings.Exe
    if ($exe -eq "" -or -not [IO.File]::Exists($exe)) {
        Set-Status $App "Select a build on the Play page before installing VISE." "warn"
        return
    }
    Set-Status $App "Installing VISE plugin loader..." "info"
    [void](Start-UiJob $App "install-vise" 'param($exePath) Install-VisePrerequisite $exePath' @($exe) "Complete-UiPrereqInstall")
}

function Invoke-UiModsInstallViceHook($App, $Control, $Info) {
    $target = [IO.Path]::Combine((Get-RebarHomeDir), "mods")
    Set-Status $App "Installing ViceHook ASI loader..." "info"
    [void](Start-UiJob $App "install-vicehook" 'param($dir) Install-ViceHookPrerequisite $dir' @($target) "Complete-UiPrereqInstall")
}

function Complete-UiPrereqInstall($App, $Result, [string]$ErrorText) {
    if ($ErrorText -ne "") {
        Set-Status $App "Prerequisite install failed: $ErrorText" "bad"
        [void](Show-RebarDialog -Owner $App.Window -Title "Install Failed" -Kind "warn" -Message $ErrorText)
        return
    }
    Update-ModsPrereqBanner $App
    Update-ModsView $App
    Set-Status $App "Mod loader installed and ready." "ok"
}

# ---------------------------------------------------------------- INI Editor UI Handlers (Visual + Raw)

function Update-ModsIniPicker($App) {
    $e = $App.El
    if (-not $e.ContainsKey("ModsIniPicker")) { return }
    $inis = @(Get-ModIniFiles ([string]$App.Settings.Exe) ([string]$App.Settings.ModsDir))
    $prev = [string]$App.ModsIniCurrentPath
    $wasLoading = $App.Loading
    $App.Loading = $true
    try {
        $e.ModsIniPicker.ItemsSource = $null
        $e.ModsIniPicker.Items.Clear()
        $e.ModsIniPicker.DisplayMemberPath = ""
        $e.ModsIniPicker.SelectedValuePath = ""
        if ($inis.Count -eq 0) {
            $cbi = New-Object System.Windows.Controls.ComboBoxItem
            $cbi.Content = "No config files found"
            $cbi.Tag = ""
            [void]$e.ModsIniPicker.Items.Add($cbi)
            $e.ModsIniPicker.SelectedIndex = 0
            $e.ModsIniPicker.IsEnabled = $false
            $App.ModsIniCurrentPath = ""
            $App.ModsIniOriginalText = ""
            if ($e.ContainsKey("ModsIniSave")) { $e.ModsIniSave.IsEnabled = $false }
            if ($e.ContainsKey("ModsIniRevert")) { $e.ModsIniRevert.IsEnabled = $false }
            if ($e.ContainsKey("ModsIniOpenFolder")) { $e.ModsIniOpenFolder.IsEnabled = $false }
            if ($e.ContainsKey("ModsIniEditor")) { $e.ModsIniEditor.Text = "" }
            Render-ModsIniVisual $App ""
            return
        }
        $e.ModsIniPicker.IsEnabled = $true
        $pick = $null
        foreach ($ini in $inis) {
            $cbi = New-Object System.Windows.Controls.ComboBoxItem
            $cbi.Content = [string]$ini.Display
            $cbi.Tag = [string]$ini.Path
            [void]$e.ModsIniPicker.Items.Add($cbi)
            if ($prev -ne "" -and [string]$ini.Path -ieq $prev) { $pick = $cbi }
        }
        if ($null -ne $pick) { $e.ModsIniPicker.SelectedItem = $pick }
        else { $e.ModsIniPicker.SelectedIndex = 0 }
        if ($e.ContainsKey("ModsIniSave")) { $e.ModsIniSave.IsEnabled = $true }
        if ($e.ContainsKey("ModsIniRevert")) { $e.ModsIniRevert.IsEnabled = $true }
        if ($e.ContainsKey("ModsIniOpenFolder")) { $e.ModsIniOpenFolder.IsEnabled = $true }
    } finally { $App.Loading = $wasLoading }
    Load-SelectedModIniIntoUi $App
}

function Set-ModsIniMode($App, [string]$Mode) {
    if ($Mode -ne "visual" -and $Mode -ne "raw") { $Mode = "visual" }
    $e = $App.El
    # Sync edits before switching views
    if ($App.ModsIniMode -eq "visual" -and $Mode -eq "raw") {
        $text = Read-ModsIniVisualText $App
        if ($null -ne $text -and $e.ContainsKey("ModsIniEditor")) { $e.ModsIniEditor.Text = $text }
    } elseif ($App.ModsIniMode -eq "raw" -and $Mode -eq "visual") {
        if ($e.ContainsKey("ModsIniEditor")) { Render-ModsIniVisual $App ([string]$e.ModsIniEditor.Text) }
    }
    $App.ModsIniMode = $Mode
    if ($e.ContainsKey("ModsIniVisualScroll")) { $e.ModsIniVisualScroll.Visibility = if ($Mode -eq "visual") { "Visible" } else { "Collapsed" } }
    if ($e.ContainsKey("ModsIniEditor")) { $e.ModsIniEditor.Visibility = if ($Mode -eq "raw") { "Visible" } else { "Collapsed" } }
    if ($e.ContainsKey("ModsIniModeVisual")) {
        if ($Mode -eq "visual") { $e.ModsIniModeVisual.Style = $App.Root.FindResource("Primary") }
        else { $e.ModsIniModeVisual.ClearValue([System.Windows.FrameworkElement]::StyleProperty) }
    }
    if ($e.ContainsKey("ModsIniModeRaw")) {
        if ($Mode -eq "raw") { $e.ModsIniModeRaw.Style = $App.Root.FindResource("Primary") }
        else { $e.ModsIniModeRaw.ClearValue([System.Windows.FrameworkElement]::StyleProperty) }
    }
}

function Invoke-UiModsIniMode($App, $Control, $Info) {
    $m = if ($null -ne $Control -and [string]$Control.Tag -ne "") { [string]$Control.Tag } else { "visual" }
    Set-ModsIniMode $App $m
}

function Load-SelectedModIniIntoUi($App) {
    $e = $App.El
    if (-not $e.ContainsKey("ModsIniPicker")) { return }
    $sel = $e.ModsIniPicker.SelectedItem
    $p = if ($null -ne $sel -and $null -ne $sel.Tag) { [string]$sel.Tag } else { "" }
    if ($p -eq "" -or -not [IO.File]::Exists($p)) {
        $App.ModsIniCurrentPath = ""
        Render-ModsIniVisual $App ""
        return
    }
    try {
        $text = [IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8)
        $App.ModsIniCurrentPath = $p
        $App.ModsIniOriginalText = $text
        if ($e.ContainsKey("ModsIniEditor")) { $e.ModsIniEditor.Text = $text }
        Render-ModsIniVisual $App $text
        Set-ModsIniMode $App ([string]$App.ModsIniMode)
    } catch {
        Set-Status $App "Could not read config file: $($_.Exception.Message)" "bad"
    }
}

function Render-ModsIniVisual($App, [string]$Text) {
    $e = $App.El
    if (-not $e.ContainsKey("ModsIniVisualRows")) { return }
    $hostPanel = $e.ModsIniVisualRows
    $hostPanel.Children.Clear()
    $App.ModsIniControls = @()

    if ([string]::IsNullOrWhiteSpace($Text) -and [string]$App.ModsIniCurrentPath -eq "") {
        $empty = New-Object System.Windows.Controls.TextBlock
        $empty.Text = "No mod configuration files found yet. Install a configurable mod to edit its settings here."
        $empty.Foreground = Get-UiBrush $App "Dim"
        $empty.FontSize = 12
        $empty.TextWrapping = [System.Windows.TextWrapping]::Wrap
        $empty.Margin = New-Object System.Windows.Thickness(4, 8, 4, 8)
        [void]$hostPanel.Children.Add($empty)
        return
    }

    $struct = ConvertFrom-IniStructure $Text
    $App["ModsIniStructure"] = $struct
    $pairs = @($struct.Lines | Where-Object { $_.Kind -eq "pair" })
    if ($pairs.Count -eq 0) {
        $empty = New-Object System.Windows.Controls.TextBlock
        $empty.Text = "This file has no key/value settings yet. Switch to Raw to edit it directly."
        $empty.Foreground = Get-UiBrush $App "Dim"
        $empty.FontSize = 12
        $empty.Margin = New-Object System.Windows.Thickness(4, 8, 4, 8)
        [void]$hostPanel.Children.Add($empty)
        return
    }

    $controls = New-Object System.Collections.Generic.List[object]
    $lastSec = ""
    $secPanel = $null
    foreach ($pair in $pairs) {
        if ($pair.Section -ne $lastSec) {
            $lastSec = $pair.Section
            $secHdr = New-Object System.Windows.Controls.TextBlock
            $secHdr.Text = $lastSec.ToUpperInvariant()
            $secHdr.FontSize = 10.5
            $secHdr.FontWeight = [System.Windows.FontWeights]::Bold
            $secHdr.Foreground = Get-UiBrush $App "Teal"
            $secHdr.Margin = New-Object System.Windows.Thickness(2, $(if ($hostPanel.Children.Count -eq 0) { 0 } else { 10 }), 0, 6)
            [void]$hostPanel.Children.Add($secHdr)

            $secCard = New-Object System.Windows.Controls.Border
            $secCard.Background = Get-UiBrush $App "Field"
            $secCard.BorderBrush = Get-UiBrush $App "Line"
            $secCard.BorderThickness = New-Object System.Windows.Thickness(1)
            $secCard.Padding = New-Object System.Windows.Thickness(12, 8, 12, 4)
            $secPanel = New-Object System.Windows.Controls.StackPanel
            $secCard.Child = $secPanel
            [void]$hostPanel.Children.Add($secCard)
        }

        $row = New-Object System.Windows.Controls.Grid
        $row.Margin = New-Object System.Windows.Thickness(0, 0, 0, 8)
        $c0 = New-Object System.Windows.Controls.ColumnDefinition; $c0.Width = New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star)
        $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = New-Object System.Windows.GridLength(190)
        [void]$row.ColumnDefinitions.Add($c0); [void]$row.ColumnDefinitions.Add($c1)

        $lblStack = New-Object System.Windows.Controls.StackPanel
        $lblStack.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
        $lblStack.Margin = New-Object System.Windows.Thickness(0, 0, 12, 0)
        $lbl = New-Object System.Windows.Controls.TextBlock
        $lbl.Text = Format-IniKeyLabel $pair.Key
        $lbl.FontSize = 12
        $lbl.FontWeight = [System.Windows.FontWeights]::SemiBold
        $lbl.Foreground = Get-UiBrush $App "Text"
        [void]$lblStack.Children.Add($lbl)
        if ([string]$pair.Comment -ne "") {
            $hint = New-Object System.Windows.Controls.TextBlock
            $hint.Text = [string]$pair.Comment
            $hint.FontSize = 10.5
            $hint.Foreground = Get-UiBrush $App "Dim"
            $hint.TextWrapping = [System.Windows.TextWrapping]::Wrap
            [void]$lblStack.Children.Add($hint)
        }
        [System.Windows.Controls.Grid]::SetColumn($lblStack, 0)
        [void]$row.Children.Add($lblStack)

        if ($null -ne $pair.BoolInfo -and [bool]$pair.BoolInfo.IsBool) {
            $cb = New-Object System.Windows.Controls.CheckBox
            $cb.IsChecked = [bool]$pair.BoolInfo.Checked
            $cb.Content = if ($pair.BoolInfo.Checked) { "Enabled" } else { "Disabled" }
            $cb.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
            $cb.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Right
            $cb.add_Checked({ param($s, $ev) $s.Content = "Enabled" })
            $cb.add_Unchecked({ param($s, $ev) $s.Content = "Disabled" })
            [System.Windows.Controls.Grid]::SetColumn($cb, 1)
            [void]$row.Children.Add($cb)
            $controls.Add([pscustomobject]@{ Line = $pair; Kind = "bool"; Style = $pair.BoolInfo.Style; Control = $cb })
        } else {
            $tb = New-Object System.Windows.Controls.TextBox
            $tb.Text = [string]$pair.Value
            $tb.Tag = "Enter value for $($pair.Key)..."
            $tb.Height = 28
            $tb.MinHeight = 28
            $tb.FontSize = 12
            $tb.VerticalContentAlignment = [System.Windows.VerticalAlignment]::Center
            [System.Windows.Controls.Grid]::SetColumn($tb, 1)
            [void]$row.Children.Add($tb)
            $controls.Add([pscustomobject]@{ Line = $pair; Kind = "text"; Style = "text"; Control = $tb })
        }
        [void]$secPanel.Children.Add($row)
    }
    $App.ModsIniControls = $controls.ToArray()
}

function Read-ModsIniVisualText($App) {
    if (-not $App.ContainsKey("ModsIniStructure") -or $null -eq $App["ModsIniStructure"]) { return $null }
    $struct = $App["ModsIniStructure"]
    foreach ($c in @($App.ModsIniControls)) {
        if ($c.Kind -eq "bool") {
            $c.Line.Value = Format-IniBooleanValue ([bool]$c.Control.IsChecked) ([string]$c.Style)
        } else {
            $c.Line.Value = ([string]$c.Control.Text).Trim()
        }
    }
    ConvertTo-IniText $struct
}

function Invoke-UiModsIniPicked($App, $Control, $Info) {
    if ($App.Loading) { return }
    Load-SelectedModIniIntoUi $App
}

function Invoke-UiModsIniSave($App, $Control, $Info) {
    $p = [string]$App.ModsIniCurrentPath
    if ($p -eq "") { Set-Status $App "No config file selected." "warn"; return }
    try {
        $text = if ($App.ModsIniMode -eq "visual") {
            $vt = Read-ModsIniVisualText $App
            if ($null -ne $vt) { $vt } else { [string]$App.El.ModsIniEditor.Text }
        } else {
            [string]$App.El.ModsIniEditor.Text
        }
        [void](Save-ModIniFile $p $text)
        $App.ModsIniOriginalText = $text
        if ($App.El.ContainsKey("ModsIniEditor")) { $App.El.ModsIniEditor.Text = $text }
        Set-Status $App "Saved $([IO.Path]::GetFileName($p))." "ok"
    } catch {
        Set-Status $App "Could not save config: $($_.Exception.Message)" "bad"
    }
}

function Invoke-UiModsIniRevert($App, $Control, $Info) {
    $p = [string]$App.ModsIniCurrentPath
    if ($p -eq "" -or -not [IO.File]::Exists($p)) { return }
    Load-SelectedModIniIntoUi $App
    Set-Status $App "Reverted unsaved changes." "info"
}

function Invoke-UiModsIniOpenFolder($App, $Control, $Info) {
    $p = [string]$App.ModsIniCurrentPath
    if ($p -eq "") { return }
    $dir = [IO.Path]::GetDirectoryName($p)
    if ($dir) { Open-UiFolder $App $dir -What "config folder" }
}

function Invoke-UiModsJumpToIni($App, $Control, $Info) {
    $path = [string]$Control.Tag
    if ($path -eq "" -or -not $App.El.ContainsKey("ModsIniPicker")) { return }
    foreach ($it in @($App.El.ModsIniPicker.Items)) {
        if ([string]$it.Tag -ieq $path) { $App.El.ModsIniPicker.SelectedItem = $it; break }
    }
    Load-SelectedModIniIntoUi $App
    if ($App.El.ContainsKey("PageModsScroll")) { $App.El.PageModsScroll.ScrollToEnd() }
}

function Invoke-UiModsInstallLocal($App, $Control, $Info) {
    $dlg = New-Object Microsoft.Win32.OpenFileDialog
    $dlg.Title = "Select a mod archive or file"
    $dlg.Filter = "Mod packages (*.zip;*.dll;*.asi;*.luau)|*.zip;*.dll;*.asi;*.luau|All files (*.*)|*.*"
    if ($dlg.ShowDialog($App.Window) -ne $true) { return }
    $target = [IO.Path]::Combine((Get-RebarHomeDir), "mods")
    $name = [IO.Path]::GetFileNameWithoutExtension($dlg.FileName)
    try {
        $res = Install-ModArchiveOrFile $dlg.FileName $target $name $name "local" "local" $false "" $false
        Update-ModsView $App
        Update-ModsIniPicker $App
        Update-ModsCatalogList $App
        Set-Status $App "Installed $($res.Name) ($($res.Files.Count) file(s))." "ok"
    } catch {
        Set-Status $App "Install blocked: $($_.Exception.Message)" "bad"
        [void](Show-RebarDialog -Owner $App.Window -Title "Mod Install Blocked" -Kind "warn" -Message $_.Exception.Message)
    }
}

# ---------------------------------------------------------------- Unified Catalog UI (Featured Strip + Search + Source/Category Pills)

function Start-UiModsCatalogLoad($App, [switch]$Force) {
    if ([bool]$App.ModsCatalogLoading) { return }
    if (-not $Force -and [bool]$App.ModsCatalogLoaded -and $null -ne $App.UnifiedModsCatalog -and $null -ne $App.UnifiedModsCatalog.PSObject.Properties["Mods"]) {
        Update-ModsCatalogList $App
        return
    }
    $App.ModsCatalogLoading = $true
    if ($App.El.ContainsKey("ModsCatalogCount")) { $App.El.ModsCatalogCount.Text = "Loading live mod catalog..." }
    if ($App.El.ContainsKey("ModsCatalogRefresh")) { $App.El.ModsCatalogRefresh.IsEnabled = $false }
    if ([bool]$App.Headless) {
        $App.UnifiedModsCatalog = Build-UnifiedModsCatalog $null @()
        $App.ModsCatalogLoading = $false
        $App.ModsCatalogLoaded = $true
        if ($App.El.ContainsKey("ModsCatalogRefresh")) { $App.El.ModsCatalogRefresh.IsEnabled = $true }
        Update-ModsCatalogList $App
        return
    }
    Set-Status $App "Loading mod catalog..." "info"
    [void](Start-UiJob $App "mods-catalog" 'param() Get-UnifiedModsCatalogLive' @() "Complete-UiModsCatalogLoad")
}

function Complete-UiModsCatalogLoad($App, $Result, [string]$ErrorText) {
    $App.ModsCatalogLoading = $false
    $App.ModsCatalogLoaded = $true
    if ($App.El.ContainsKey("ModsCatalogRefresh")) { $App.El.ModsCatalogRefresh.IsEnabled = $true }
    if ($ErrorText -ne "" -or $null -eq $Result -or $null -eq $Result.PSObject.Properties["Mods"]) {
        if ($null -eq $App.UnifiedModsCatalog -or $null -eq $App.UnifiedModsCatalog.PSObject.Properties["Mods"]) { $App.UnifiedModsCatalog = Build-UnifiedModsCatalog $null @() }
        Update-ModsCatalogList $App
        Set-Status $App "Showing curated mods (live catalog unreachable)." "warn"
        return
    }
    $App.UnifiedModsCatalog = $Result
    Update-ModsCatalogList $App
    Set-Status $App "Loaded $($Result.Mods.Count) mods." "ok"
}

function Invoke-UiModsCatalogRefresh($App, $Control, $Info) {
    Start-UiModsCatalogLoad $App -Force
}

function Invoke-UiModsCatalogSourceFilter($App, $Control, $Info) {
    $src = if ($null -ne $Control -and [string]$Control.Tag -ne "") { [string]$Control.Tag } else { "all" }
    $App.ModsCatalogSource = $src
    Update-ModsCatalogList $App
}

function Invoke-UiModsCatalogCategoryFilter($App, $Control, $Info) {
    $cat = if ($null -ne $Control -and [string]$Control.Tag -ne "") { [string]$Control.Tag } else { "all" }
    $App.ModsCatalogCategory = $cat
    Update-ModsCatalogList $App
}

function Invoke-UiModsCatalogFilter($App, $Control, $Info) {
    Update-ModsCatalogList $App
}

function Set-CatalogPillHighlights($App) {
    $e = $App.El
    $src = ([string]$App.ModsCatalogSource).ToLowerInvariant()
    if ($src -eq "") { $src = "all" }
    foreach ($p in @(
        @{ Key = "ModsSrcAll"; Val = "all" },
        @{ Key = "ModsSrcCurated"; Val = "curated" },
        @{ Key = "ModsSrcPortwatch"; Val = "portwatch" },
        @{ Key = "ModsSrcCommunity"; Val = "community" }
    )) {
        if (-not $e.ContainsKey($p.Key)) { continue }
        if ($p.Val -eq $src) { $e[$p.Key].Style = $App.Root.FindResource("Primary") }
        else { $e[$p.Key].ClearValue([System.Windows.FrameworkElement]::StyleProperty) }
    }
    $cat = ([string]$App.ModsCatalogCategory).ToLowerInvariant()
    if ($cat -eq "") { $cat = "all" }
    foreach ($p in @(
        @{ Key = "ModsCatAll"; Val = "all" },
        @{ Key = "ModsCatMenus"; Val = "menus" },
        @{ Key = "ModsCatGraphics"; Val = "graphics" },
        @{ Key = "ModsCatFun"; Val = "fun" },
        @{ Key = "ModsCatFixes"; Val = "fixes" },
        @{ Key = "ModsCatMultiplayer"; Val = "multiplayer" },
        @{ Key = "ModsCatHooks"; Val = "hooks" },
        @{ Key = "ModsCatOther"; Val = "other" }
    )) {
        if (-not $e.ContainsKey($p.Key)) { continue }
        if ($p.Val -eq $cat) { $e[$p.Key].Style = $App.Root.FindResource("Primary") }
        else { $e[$p.Key].ClearValue([System.Windows.FrameworkElement]::StyleProperty) }
    }
}

function New-ModBadgePill($App, [string]$Text, [string]$FgKey, [string]$BgKey) {
    $b = New-Object System.Windows.Controls.Border
    $b.Background = Get-UiBrush $App $BgKey
    $b.BorderBrush = Get-UiBrush $App $FgKey
    $b.BorderThickness = New-Object System.Windows.Thickness(1)
    $b.Padding = New-Object System.Windows.Thickness(6, 1, 6, 1)
    $b.Margin = New-Object System.Windows.Thickness(6, 0, 0, 0)
    $b.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
    $tb = New-Object System.Windows.Controls.TextBlock
    $tb.Text = $Text
    $tb.FontSize = 9.5
    $tb.FontWeight = [System.Windows.FontWeights]::Bold
    $tb.Foreground = Get-UiBrush $App $FgKey
    $b.Child = $tb
    $b
}

function New-CatalogModCard($App, $Mod, [bool]$IsInstalled, [bool]$Compact = $false) {
    $card = New-Object System.Windows.Controls.Border
    $card.Background = Get-UiBrush $App "Surface"
    $borderKey = if ($IsInstalled) { "Ok" } elseif ([bool]$Mod.ModifiesGameDir) { "Gold" } elseif ([bool]$Mod.Featured) { "LineHot" } else { "Line" }
    $card.BorderBrush = Get-UiBrush $App $borderKey
    $card.BorderThickness = New-Object System.Windows.Thickness(1)
    $card.Padding = New-Object System.Windows.Thickness(12, 9, 12, 9)
    $card.Margin = if ($Compact) { New-Object System.Windows.Thickness(0, 0, 8, 8) } else { New-Object System.Windows.Thickness(0, 0, 0, 7) }

    $dp = New-Object System.Windows.Controls.DockPanel
    $btns = New-Object System.Windows.Controls.StackPanel
    $btns.Orientation = [System.Windows.Controls.Orientation]::Horizontal
    $btns.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
    $btns.Margin = New-Object System.Windows.Thickness(10, 0, 0, 0)
    [System.Windows.Controls.DockPanel]::SetDock($btns, [System.Windows.Controls.Dock]::Right)

    $bAct = New-Object System.Windows.Controls.Button
    $bAct.Height = 28; $bAct.MinHeight = 28; $bAct.Padding = New-Object System.Windows.Thickness(12, 0, 12, 0); $bAct.FontSize = 11
    $bAct.Tag = $Mod.Id
    if ($IsInstalled) {
        $bAct.Content = "Reinstall"
    } elseif ($Mod.InstallKind -eq "direct") {
        $bAct.Content = "Install"
        $bAct.Style = $App.Root.FindResource("Primary")
    } else {
        $bAct.Content = "Get & Auto-Install"
    }
    Add-UiHandler $bAct "Click" "Invoke-UiCatalogModInstall"
    [void]$btns.Children.Add($bAct)

    if ($IsInstalled) {
        $bRem = New-Object System.Windows.Controls.Button
        $bRem.Content = "Uninstall"
        $bRem.Height = 28; $bRem.MinHeight = 28; $bRem.Padding = New-Object System.Windows.Thickness(10, 0, 10, 0); $bRem.FontSize = 11
        $bRem.Margin = New-Object System.Windows.Thickness(6, 0, 0, 0)
        $bRem.Tag = $Mod.Id
        Add-UiHandler $bRem "Click" "Invoke-UiCatalogModRemove"
        [void]$btns.Children.Add($bRem)
    }
    [void]$dp.Children.Add($btns)

    $info = New-Object System.Windows.Controls.StackPanel
    $titleRow = New-Object System.Windows.Controls.WrapPanel
    $title = New-Object System.Windows.Controls.TextBlock
    $title.Text = [string]$Mod.Name
    $title.FontSize = 12.5
    $title.FontWeight = [System.Windows.FontWeights]::SemiBold
    $title.Foreground = Get-UiBrush $App $(if ([bool]$Mod.ModifiesGameDir) { "Gold" } else { "Text" })
    [void]$titleRow.Children.Add($title)

    if ($IsInstalled) {
        [void]$titleRow.Children.Add((New-ModBadgePill $App "INSTALLED" "Ok" "OkSoft"))
    }
    if ([bool]$Mod.Verified -and [string]$Mod.Source -ne "curated") {
        [void]$titleRow.Children.Add((New-ModBadgePill $App "VERIFIED" "Ok" "OkSoft"))
    }
    if ([string]$Mod.Prereq -ne "none" -and [string]$Mod.Prereq -ne "") {
        [void]$titleRow.Children.Add((New-ModBadgePill $App ("AUTO-" + $Mod.Prereq.ToUpperInvariant()) "Teal" "TealSoft"))
    }
    if ([bool]$Mod.ModifiesGameDir) {
        [void]$titleRow.Children.Add((New-ModBadgePill $App "GAME FOLDER" "Gold" "GoldSoft"))
    }
    if (-not $Compact) {
        [void]$titleRow.Children.Add((New-ModBadgePill $App ([string]$Mod.Category).ToUpperInvariant() "Muted" "Surface2"))
        if ([string]$Mod.SourceLabel -ne "") {
            $srcFg = switch ([string]$Mod.Source) { "curated" { "Pink" } "portwatch" { "Teal" } default { "Muted" } }
            $srcBg = switch ([string]$Mod.Source) { "curated" { "PinkSoft" } "portwatch" { "TealSoft" } default { "Surface2" } }
            [void]$titleRow.Children.Add((New-ModBadgePill $App ([string]$Mod.SourceLabel).ToUpperInvariant() $srcFg $srcBg))
        }
    }
    [void]$info.Children.Add($titleRow)

    $desc = New-Object System.Windows.Controls.TextBlock
    $desc.Text = [string]$Mod.Summary
    $desc.FontSize = 11
    $desc.Foreground = Get-UiBrush $App "Dim"
    $desc.TextWrapping = [System.Windows.TextWrapping]::Wrap
    $desc.Margin = New-Object System.Windows.Thickness(0, 3, 0, 0)
    [void]$info.Children.Add($desc)
    [void]$dp.Children.Add($info)

    $card.Child = $dp
    $card
}

function Update-ModsCatalogList($App) {
    $e = $App.El
    if (-not $e.ContainsKey("ModsCatalogRows")) { return }
    Set-CatalogPillHighlights $App

    $cat = $App.UnifiedModsCatalog
    if ($null -eq $cat -or $null -eq $cat.PSObject.Properties["Mods"]) {
        $cat = Build-UnifiedModsCatalog $null @()
        $App.UnifiedModsCatalog = $cat
    }

    $installedIds = @((Get-InstalledModManifests) | ForEach-Object { ([string]$_.Id).ToLowerInvariant() })
    $q = if ($e.ContainsKey("ModsCatalogSearch")) { ([string]$e.ModsCatalogSearch.Text).Trim() } else { "" }
    $src = if ([string]$App.ModsCatalogSource -ne "") { [string]$App.ModsCatalogSource } else { "all" }
    $cf = if ([string]$App.ModsCatalogCategory -ne "") { [string]$App.ModsCatalogCategory } else { "all" }
    $vOnly = if ($e.ContainsKey("ModsCatalogVerifiedOnly")) { [bool]$e.ModsCatalogVerifiedOnly.IsChecked } else { $false }

    # Featured Curated strip: visible on clean default browse (All + All + no search)
    $showFeatured = ($q -eq "" -and $src -eq "all" -and $cf -eq "all" -and -not $vOnly)
    if ($e.ContainsKey("ModsFeaturedCard")) {
        $e.ModsFeaturedCard.Visibility = if ($showFeatured) { "Visible" } else { "Collapsed" }
    }
    if ($showFeatured -and $e.ContainsKey("ModsFeaturedGrid")) {
        $fg = $e.ModsFeaturedGrid
        $fg.Children.Clear()
        foreach ($fm in @($cat.Mods | Where-Object { $_.Featured } | Select-Object -First 6)) {
            $isInst = $installedIds -contains $fm.Id.ToLowerInvariant()
            [void]$fg.Children.Add((New-CatalogModCard $App $fm $isInst $true))
        }
    }

    $items = @(Get-FilteredUnifiedMods $cat $q $src $cf $vOnly)
    if ($e.ContainsKey("ModsCatalogCount")) {
        if ([bool]$App.ModsCatalogLoading) {
            $e.ModsCatalogCount.Text = "Loading live catalog... Showing $($items.Count) curated mods."
        } else {
            $e.ModsCatalogCount.Text = "Showing $($items.Count) of $($cat.Mods.Count) mods"
        }
    }

    $panel = $e.ModsCatalogRows
    $panel.Children.Clear()
    if ($items.Count -eq 0) {
        $none = New-Object System.Windows.Controls.TextBlock
        $none.Text = "No mods match your current search or filter."
        $none.Foreground = Get-UiBrush $App "Dim"
        $none.Margin = New-Object System.Windows.Thickness(2, 10, 2, 10)
        [void]$panel.Children.Add($none)
        return
    }

    $limit = if ($App.ContainsKey("ModsCatalogLimit") -and [int]$App["ModsCatalogLimit"] -gt 0) { [int]$App["ModsCatalogLimit"] } else { 80 }
    foreach ($m in ($items | Select-Object -First $limit)) {
        $isInst = $installedIds -contains $m.Id.ToLowerInvariant()
        [void]$panel.Children.Add((New-CatalogModCard $App $m $isInst $false))
    }
    if ($items.Count -gt $limit) {
        $more = New-Object System.Windows.Controls.Button
        $more.Content = "Show all $($items.Count) mods"
        $more.Height = 30; $more.MinHeight = 30; $more.Padding = New-Object System.Windows.Thickness(14, 0, 14, 0)
        $more.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Center
        $more.Margin = New-Object System.Windows.Thickness(0, 6, 0, 6)
        Add-UiHandler $more "Click" "Invoke-UiModsCatalogShowAll"
        [void]$panel.Children.Add($more)
    }
}

function Invoke-UiModsCatalogShowAll($App, $Control, $Info) {
    $App["ModsCatalogLimit"] = 1000
    Update-ModsCatalogList $App
}

function Invoke-UiCatalogModInstall($App, $Control, $Info) {
    $cat = $App.UnifiedModsCatalog
    if ($null -eq $cat) { return }
    $id = [string]$Control.Tag
    $mod = @($cat.Mods | Where-Object { $_.Id -eq $id }) | Select-Object -First 1
    if ($null -eq $mod) { return }

    if ([bool]$mod.ModifiesGameDir) {
        $ans = Show-RebarDialog -Owner $App.Window -Title "Modifies Game Folder" -Kind "warn" `
            -Message "$($mod.Name) installs files directly into your game folder and disables built-in keybindings." `
            -Details "You can revert cleanly at any time with Uninstall." `
            -Buttons @("Install $($mod.Name)", "Cancel")
        if ($ans -ne "Install $($mod.Name)") { return }
    }

    if ($mod.InstallKind -ne "direct") {
        # Open community page in default browser + arm automatic Downloads folder watcher!
        if ([string]$mod.ProjectUrl -match '^https?://') {
            try { [void][Diagnostics.Process]::Start([string]$mod.ProjectUrl) } catch { }
        }
        Start-ModDownloadsWatch $App $mod
        Set-Status $App "Opened $($mod.Name) in your browser. Waiting for download to auto-install..." "info"
        return
    }

    $exePath = [string]$App.Settings.Exe
    $gameDir = [string]$App.Folders.GameDir
    $dataDir = [string]$App.Folders.DataDir
    $homeDir = Get-RebarHomeDir
    if ([string]$mod.TargetKind -eq "plugins" -and ($exePath -eq "" -or -not [IO.File]::Exists($exePath))) {
        Set-Status $App "Select a build on the Play page before installing VISE plugins." "warn"
        return
    }
    if ([string]$mod.TargetKind -eq "gamedir" -and ($gameDir -eq "" -or -not [IO.Directory]::Exists($gameDir))) {
        Set-Status $App "Set your Game folder in Settings before installing $($mod.Name)." "warn"
        return
    }

    Set-Status $App "Downloading and installing $($mod.Name)..." "info"
    $script = @'
param($Mod, $ExePath, $GameDir, $DataDir, $HomeDir)
$modsDir = [IO.Path]::Combine($HomeDir, "mods")
if ([string]$Mod.Prereq -eq "vise") {
    [void](Install-VisePrerequisite $ExePath)
} elseif ([string]$Mod.Prereq -eq "vicehook") {
    [void](Install-ViceHookPrerequisite $modsDir)
}
$asset = Get-ModReleaseAsset $Mod
if ($null -eq $asset) {
    return [pscustomobject]@{ Ok = $false; FallbackBrowser = $true; Mod = $Mod; Message = "No direct release package found." }
}
$tmp = [IO.Path]::Combine([IO.Path]::GetTempPath(), "rebar-moddl-" + [Guid]::NewGuid().ToString("N") + [IO.Path]::GetExtension($asset.Name))
try {
    Invoke-WebRequest -Uri $asset.Url -OutFile $tmp -Headers @{ "User-Agent" = (Get-RebarUpdateUserAgent) } -UseBasicParsing -TimeoutSec 120 -ErrorAction Stop
    $target = switch ([string]$Mod.TargetKind) {
        "plugins" { [IO.Path]::Combine([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($ExePath)), "plugins") }
        "gamedir" { $GameDir }
        default   { $modsDir }
    }
    $preserve = ([string]$Mod.TargetKind -eq "plugins" -or [string]$Mod.TargetKind -eq "gamedir")
    $res = Install-ModArchiveOrFile $tmp $target $Mod.Id $Mod.Name $asset.Tag $Mod.Source $false $asset.Sha256 $preserve
    if ($Mod.Id -eq "truekeys" -and $DataDir -ne "") {
        [void](Set-VodkaBindingsEnabledForTrueKeys $DataDir $false)
    }
    return [pscustomobject]@{ Ok = $true; FallbackBrowser = $false; Mod = $Mod; Tag = $asset.Tag; FileCount = $res.Files.Count; Message = "" }
} finally {
    if ([IO.File]::Exists($tmp)) { try { [IO.File]::Delete($tmp) } catch { } }
}
'@
    [void](Start-UiJob $App "install-mod-$($mod.Id)" $script @($mod, $exePath, $gameDir, $dataDir, $homeDir) "Complete-UiCatalogModInstall")
}

function Complete-UiCatalogModInstall($App, $Result, [string]$ErrorText) {
    if ($ErrorText -ne "") {
        Set-Status $App "Install failed: $ErrorText" "bad"
        [void](Show-RebarDialog -Owner $App.Window -Title "Mod Install Failed" -Kind "warn" -Message $ErrorText)
        return
    }
    if ($null -eq $Result) { return }
    if (-not [bool]$Result.Ok) {
        if ([bool]$Result.FallbackBrowser -and [string]$Result.Mod.ProjectUrl -match '^https?://') {
            try { [void][Diagnostics.Process]::Start([string]$Result.Mod.ProjectUrl) } catch { }
            Start-ModDownloadsWatch $App $Result.Mod
            Set-Status $App "No direct asset found; opened $($Result.Mod.Name) in browser and watching Downloads." "info"
        } else {
            Set-Status $App "Install failed: $($Result.Message)" "bad"
        }
        return
    }
    Update-ModsPrereqBanner $App
    Update-ModsView $App
    Update-ModsIniPicker $App
    Update-ModsCatalogList $App
    Set-Status $App "Installed $($Result.Mod.Name) $($Result.Tag) ($($Result.FileCount) file(s))." "ok"
}

function Invoke-UiCatalogModRemove($App, $Control, $Info) {
    $id = [string]$Control.Tag
    $n = Remove-InstalledModByManifest $id ([string]$App.Folders.DataDir)
    Update-ModsPrereqBanner $App
    Update-ModsView $App
    Update-ModsIniPicker $App
    Update-ModsCatalogList $App
    Set-Status $App "Uninstalled mod ($n file(s) removed)." "ok"
}

function Invoke-UiInstalledModRemoveFile($App, $Control, $Info) {
    $tag = $Control.Tag
    if ($null -eq $tag) { return }
    $manifestId = [string]$tag.ManifestId
    $filePath = [string]$tag.Path
    $displayName = [string]$tag.Name
    $ans = Show-RebarDialog -Owner $App.Window -Title "Uninstall Mod" -Kind "warn" `
        -Message "Remove '$displayName' from your mods folder?" `
        -Buttons @("Uninstall", "Cancel")
    if ($ans -ne "Uninstall") { return }
    try {
        if ($manifestId -ne "") {
            [void](Remove-InstalledModByManifest $manifestId ([string]$App.Folders.DataDir))
        } elseif ([IO.File]::Exists($filePath)) {
            [IO.File]::Delete($filePath)
        }
        Update-ModsPrereqBanner $App
        Update-ModsView $App
        Update-ModsIniPicker $App
        Update-ModsCatalogList $App
        Set-Status $App "Uninstalled $displayName." "ok"
    } catch {
        Set-Status $App "Could not uninstall ${displayName}: $($_.Exception.Message)" "bad"
    }
}
